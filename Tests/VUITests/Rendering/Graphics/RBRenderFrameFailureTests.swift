import Foundation
import Synchronization
import XCTest
@testable import VVD
@testable import VUI

final class RBRenderFrameFailureTests: XCTestCase {
    private final class AttachmentPolicyDevice: GraphicsDeviceFeatureMask, @unchecked Sendable {
        struct Request: Equatable {
            let transient: Bool
            let format: PixelFormat
        }
        private let requests = Mutex<[Request]>([])
        var attachmentRequests: [Request] { requests.withLock { $0 } }
        func resetRequests() { requests.withLock { $0.removeAll() } }

        override func makeTexture(descriptor: TextureDescriptor) -> Texture? {
            if descriptor.usage == .renderTarget {
                requests.withLock { $0.append(.init(transient: false, format: descriptor.pixelFormat)) }
                XCTAssertEqual(descriptor.width, 8)
                XCTAssertEqual(descriptor.height, 8)
                XCTAssertEqual(descriptor.mipmapLevels, 1)
            }
            return super.makeTexture(descriptor: descriptor)
        }

        override func makeTransientRenderTarget(type: TextureType, pixelFormat: PixelFormat,
                                               width: Int, height: Int, depth: Int,
                                               sampleCount: Int) -> Texture? {
            requests.withLock { $0.append(.init(transient: true, format: pixelFormat)) }
            XCTAssertEqual(width, 8)
            XCTAssertEqual(height, 8)
            XCTAssertEqual(sampleCount, 1)
            return super.makeTransientRenderTarget(type: type, pixelFormat: pixelFormat,
                width: width, height: height, depth: depth, sampleCount: sampleCount)
        }
    }

    @MainActor
    func testDeviceAttachmentPolicySeparatesDefaultsRequestsAndStorage() async throws {
        try await withGraphicsTestDeviceContext { real in
            let sharedQueue = try XCTUnwrap(real.device.makeCommandQueue(flags: .render))
            for restricted in [false, true] {
                let features = restricted
                    ? real.device.features.subtracting(.transientAttachmentMemory) : real.device.features
                let gpu = AttachmentPolicyDevice(real.device, features: features)
                let specialized = features.contains(.transientAttachmentMemory)
                let queue = gpu.wrapping(sharedQueue)
                let owner = RBDevice(device: gpu)
                let resources = try XCTUnwrap(RenderDeviceResources.sharedInstance(
                    commandQueue: queue, renderDevice: owner.rbDevice))
                var observations: [[String: Any]] = []
                for mask: UInt8 in 0..<16 {
                    let commands = try XCTUnwrap(queue.makeCommandBuffer())
                    let frame = RBRenderFrame(device: owner.rbDevice, commandBuffer: commands)
                    let target = try XCTUnwrap(gpu.makeTexture(descriptor: .init(textureType: .type2D,
                        pixelFormat: .rgba8Unorm, width: 8, height: 8, usage: [.renderTarget, .copySource])))
                    let expectedFormats: [PixelFormat] = [
                        specialized || mask & 1 != 0 ? .rg16Float : nil,
                        specialized || mask & 2 != 0 ? .rgba8Unorm : nil,
                        // Common depth ordering uses ordinary storage when
                        // transient attachment memory is unavailable.
                        .depth32Float_stencil8
                    ].compactMap { $0 }
                    let label = "restricted=\(restricted) mask=\(mask)"
                    try owner.rbDevice.withQueueContext {
                        // Each mask must reach the allocation receiver, independently
                        // of compatible resources retained by the preceding pass.
                        while let first = owner.rbDevice.texturePool.first {
                            _ = owner.rbDevice.texturePool.remove(first)
                        }
                        gpu.resetRequests()
                        let pass = try XCTUnwrap(RBRenderPass(frame: frame, commandBuffer: commands,
                            backdrop: target, viewport: CGRect(x: 0, y: 0, width: 8, height: 8),
                            deviceResources: resources, uploadBufferArena: RenderUploadBufferArena(frame: frame),
                            initialState: .clear, extraAttachments: .init(rawValue: mask)))
                        XCTAssertEqual(gpu.attachmentRequests, expectedFormats.map {
                            AttachmentPolicyDevice.Request(transient: specialized, format: $0)
                        }, label)
                        let attached = (1..<4).compactMap { pass.attachments[$0].owner?.resource }
                        XCTAssertEqual(attached.map { $0.texture.pixelFormat }, expectedFormats, label)
                        for resource in attached {
                            XCTAssertEqual(resource.texture.isTransient, specialized, label)
                            XCTAssertEqual(resource.canPurge, !specialized, label)
                            XCTAssertEqual(resource.allocatedSize,
                                specialized ? 0 : UInt32(resource.texture.allocatedSize), label)
                            XCTAssertEqual(resource.ownerCount, 1, label)
                            XCTAssertEqual(resource.frameID, frame.frameID, label)
                        }
                        XCTAssertFalse(frame.hasInvalidResults, label)
                        XCTAssertTrue(pass.fill(SIMD4(0, 1, 0, 1),
                            bounds: RBBounds(origin: .zero, size: SIMD2(8, 8))), label)
                        pass.finish()
                    }
                    let pixels = try XCTUnwrap(Self.readback([target], device: gpu, commands: commands) {
                        // A completed command buffer can be submitted again after
                        // its released scratch attachments reach collection age.
                        owner.rbDevice.withQueueContext {
                            var next = UInt32.max
                            owner.rbDevice.pruneTextures(completed: owner.rbDevice.completedBufferFrameID,
                                                        now: frame.age &+ 2, nextCollection: &next)
                        }
                    }.first)
                    XCTAssertEqual(Array(pixels), Self.greenPixels, label)
                    try Self.capture(pixels, name: "policy-\(restricted)-\(mask)")
                    observations.append(["mask": mask, "specialized": specialized,
                        "formats": gpu.attachmentRequests.map { String(describing: $0.format) },
                        "transient": gpu.attachmentRequests.map(\.transient),
                        "invalid": frame.hasInvalidResults])
                    withExtendedLifetime((frame, target)) {}
                }
                try Self.captureMetadata(observations, name: "policy-\(restricted)")
                withExtendedLifetime((owner, resources)) {}
            }
        }
    }

    private final class FailingAttachmentDevice: GraphicsDeviceFeatureMask, @unchecked Sendable {
        // This is a synthetic optional-allocation policy input. It preserves
        // the failure branch on GPUs without specialized attachment memory;
        // actual capability and storage are checked by AttachmentPolicyDevice.
        override var features: GraphicsDeviceFeatures { super.features.union(.transientAttachmentMemory) }
        let format: PixelFormat
        private let failure = Mutex(false)
        private let requests = Mutex<[PixelFormat]>([])
        struct PipelineRequest {
            let colorIndices: [Int]
            let depthFormat: PixelFormat
        }
        private let pipelines = Mutex<[PipelineRequest]>([])

        init(_ base: GraphicsDevice, format: PixelFormat) {
            self.format = format
            super.init(base, features: base.features)
        }

        var didFail: Bool { failure.withLock { $0 } }
        var requestedFormats: [PixelFormat] { requests.withLock { $0 } }
        var requestedPipelines: [PipelineRequest] { pipelines.withLock { $0 } }

        override func makeRenderPipelineState(descriptor: RenderPipelineDescriptor,
                                             reflection: UnsafeMutablePointer<PipelineReflection>?) -> RenderPipelineState? {
            pipelines.withLock {
                $0.append(.init(colorIndices: descriptor.colorAttachments.map(\.index),
                                depthFormat: descriptor.depthStencilAttachmentPixelFormat))
            }
            return super.makeRenderPipelineState(descriptor: descriptor, reflection: reflection)
        }

        override func makeTransientRenderTarget(type: TextureType, pixelFormat: PixelFormat,
                                               width: Int, height: Int, depth: Int,
                                               sampleCount: Int) -> Texture? {
            requests.withLock { $0.append(pixelFormat) }
            if pixelFormat == format && sampleCount == 1 {
                let reject = failure.withLock { failed in
                    if failed { return false }
                    failed = true
                    return true
                }
                if reject { return nil }
            }
            return super.makeTransientRenderTarget(type: type, pixelFormat: pixelFormat,
                width: width, height: height, depth: depth, sampleCount: sampleCount)
        }
    }

    @MainActor
    func testGeneratedImageKeepsFailedHeaderUntilUsedEnvironmentChanges() async throws {
        try await withGraphicsTestDeviceContext { real in
            let sharedQueue = try XCTUnwrap(real.renderQueue())
            for format in [PixelFormat.rg16Float, .rgba8Unorm, .depth32Float_stencil8] {
                let device = FailingAttachmentDevice(real.device, format: format)
                let context = GraphicsDeviceContext(device: device)
                // These independent allocation policies share one physical
                // queue; the scenario does not require a queue per format.
                context.cachedQueues = [device.wrapping(sharedQueue)]
                let queue = try XCTUnwrap(context.renderQueue())
                let owner = RBDevice(device: device)
                let viewport = CGRect(x: 0, y: 0, width: 8, height: 8)
                let inputs = GraphicsContext.DrawingInputs(sceneResources: SceneResources(),
                    viewport: viewport, contentScaleFactor: 1, resourceCommandQueue: queue,
                    renderDevice: owner)
                var light = EnvironmentValues()
                light.colorScheme = .light
                let drawing = GraphicsContext(recording: RBDisplayList(viewport: viewport),
                    environment: light, inputs: inputs)
                var draws = 0
                let image = VUI.Image(size: viewport.size) { target in
                    draws += 1
                    let dark = target.environment.colorScheme == .dark
                    target.fill(Path(viewport),
                        with: .color(dark ? Color(.sRGBLinear, red: 0, green: 1, blue: 0)
                            : Color(.sRGBLinear, red: 1, green: 0, blue: 0)),
                        style: .init(antialiased: false))
                }
                let producerEntered = DispatchSemaphore(value: 0)
                let allowProducer = DispatchSemaphore(value: 0)
                let gateExpired = Mutex(false)
                owner.rbDevice.queue.async {
                    producerEntered.signal()
                    if allowProducer.wait(timeout: .now() + 15) != .success {
                        gateExpired.withLock { $0 = true }
                    }
                }
                XCTAssertEqual(producerEntered.wait(timeout: .now() + 15), .success)
                defer { allowProducer.signal() }
                // Select header-before-failure without depending on compiler
                // speed or the provider's short backing wait budget.
                let failed = drawing.resolve(image)
                let rejectedAtHeader = device.didFail
                XCTAssertFalse(rejectedAtHeader)
                allowProducer.signal()
                // Header publication can precede rendering. Join the actual
                // producer before interpreting unavailable data as failure.
                owner.rbDevice.withQueueContext {}
                XCTAssertFalse(gateExpired.withLock { $0 })
                XCTAssertNil(failed.texture)
                XCTAssertEqual(failed.size, viewport.size)
                XCTAssertEqual(failed.baseline, 8)
                XCTAssertTrue(device.didFail)
                XCTAssertNotNil(failed.resolved.contents)
                var observations: [[String: Any]] = []
                for index in 0..<3 {
                    let cached = index == 0 ? failed : drawing.resolve(image)
                    XCTAssertNil(cached.texture)
                    XCTAssertEqual(cached.resolved, failed.resolved)
                    XCTAssertEqual(draws, 1, "Unavailable data does not invalidate its producer")
                    observations.append(["calls": draws, "available": cached.texture != nil,
                        "width": Double(cached.size.width), "height": Double(cached.size.height),
                        "baseline": Double(cached.baseline), "sameFailedHeader": cached.resolved == failed.resolved,
                        "allocationRejectedAtHeader": rejectedAtHeader,
                        "allocationRejected": device.didFail, "producerEncodingJoined": true])
                }
                var dark = light
                dark.colorScheme = .dark
                let changed = GraphicsContext(recording: RBDisplayList(viewport: viewport),
                    environment: dark, inputs: inputs)
                let recovered = changed.resolve(image)
                owner.rbDevice.withQueueContext {}
                let texture = try XCTUnwrap(recovered.texture)
                XCTAssertEqual(draws, 2)
                XCTAssertTrue(changed.resolve(image).texture === texture)
                XCTAssertEqual(draws, 2)
                observations.append(["calls": draws, "available": recovered.texture != nil,
                    "width": Double(recovered.size.width), "height": Double(recovered.size.height),
                    "baseline": Double(recovered.baseline), "sameFailedHeader": recovered.resolved == failed.resolved,
                    "allocationRejectedAtHeader": rejectedAtHeader,
                    "allocationRejected": device.didFail, "producerEncodingJoined": true])
                try Self.captureMetadata(observations, name: "generated-\(format)")
                changed.draw(recovered, in: viewport, style: .init(antialiased: false))
                let pixels = try XCTUnwrap(RenderBackend.readImage(changed.recording!.moveContents(),
                    inputs: inputs, environment: dark, commandQueue: queue,
                    deviceContext: context, timeout: 5))
                XCTAssertEqual(Array(pixels.data), Self.greenPixels)
                try Self.capture(pixels.data, name: "generated-\(format)")
            }
        }
    }

    @MainActor
    func testCPUImageRejectsFailedClearEvenWhenLaterDrawingSucceeds() async throws {
        try await withGraphicsTestDeviceContext { real in
            for format in [PixelFormat.rg16Float, .rgba8Unorm] {
                let device = FailingAttachmentDevice(real.device, format: format)
                let context = GraphicsDeviceContext(device: device)
                let queue = try XCTUnwrap(context.renderQueue())
                let viewport = CGRect(x: 0, y: 0, width: 8, height: 8)
                let inputs = GraphicsContext.DrawingInputs(sceneResources: SceneResources(),
                    viewport: viewport, contentScaleFactor: 1, resourceCommandQueue: queue)
                for attempt in 0..<2 {
                    let drawing = GraphicsContext(recording: RBDisplayList(viewport: viewport),
                        environment: .init(), inputs: inputs)
                    drawing.fill(Path(viewport),
                        with: .color(Color(.sRGBLinear, red: 0, green: 1, blue: 0)),
                        style: .init(antialiased: false))
                    let image = RenderBackend.readImage(drawing.recording!.moveContents(),
                        inputs: inputs, environment: .init(), commandQueue: queue,
                        deviceContext: context, timeout: 5)
                    if attempt == 0 {
                        XCTAssertNil(image, "Failed frame: \(format)")
                        XCTAssertTrue(device.didFail)
                    } else {
                        let pixels = try XCTUnwrap(image)
                        XCTAssertEqual(Array(pixels.data), Self.greenPixels)
                        try Self.capture(pixels.data, name: "cpu-\(format)")
                    }
                }
            }
        }
    }

    private final class FailingTaskDevice: GraphicsDeviceFeatureMask, @unchecked Sendable {
        var reject = true

        override func textureHeapRequirements(descriptor: TextureDescriptor) -> TextureHeapRequirements? { nil }

        override func makeTexture(descriptor: TextureDescriptor) -> Texture? {
            if reject { return nil }
            return super.makeTexture(descriptor: descriptor)
        }
    }

    @MainActor
    func testTaskAttachmentRequirementsUseTheHeadLevelAndFlagBits() async throws {
        try await withGraphicsTestDeviceContext { real in
            let owner = RBDevice(device: real.device)
            let state = RBDisplayList.RenderState(frame: RBRenderFrame(device: owner.rbDevice))
            defer { XCTAssertTrue(state.finish()) }
            let viewport = CGRect(x: 0, y: 0, width: 8, height: 8)
            func task() throws -> RBDisplayList.LayerTask {
                try XCTUnwrap(RBDisplayList.LayerTask(heap: state.heap,
                    layer: RBDisplayList.Layer(flags: 0),
                    options: .init(transform: .identity, pixels: .identity,
                                   opacity: 1, viewport: viewport),
                    bounds: RBBounds(RBRect(viewport))))
            }
            let texture = RBRenderTaskTexture(heap: state.heap)
            XCTAssertEqual(texture.extraAttachments().rawValue, 0)
            let head = try task(), next = try task(), cutoff = try task(), after = try task()
            let parent = try task()
            parent.addChild(.init(task: head))
            parent.addChild(.init(task: next))
            parent.addChild(.init(task: after))
            texture.tasks = head
            head.nextTextureTask = next
            next.nextTextureTask = cutoff
            cutoff.nextTextureTask = after
            cutoff.flags = 0x18
            after.flags = 0x18
            for (flags, expected): (UInt8, UInt8) in [(0, 5), (8, 7), (16, 13), (24, 15), (128, 5), (152, 15)] {
                head.flags = flags
                next.flags = 0
                XCTAssertEqual(texture.extraAttachments().rawValue, expected)
            }
            head.flags = 8
            next.flags = 16
            XCTAssertEqual(texture.extraAttachments().rawValue, 15)
            withExtendedLifetime((parent, head, next, cutoff, after, texture)) {}
        }
    }

    @MainActor
    func testOptionalCoverageAndDepthFailuresEncodeSurvivingTargets() async throws {
        try await withGraphicsTestDeviceContext { real in
            let sharedQueue = try XCTUnwrap(real.device.makeCommandQueue(flags: .render))
            var observations: [[String: Any]] = []
            for format in [PixelFormat.rg16Float, .depth32Float_stencil8] {
                for required in [false, true] {
                    let gpu = FailingAttachmentDevice(real.device, format: format)
                    let queue = gpu.wrapping(sharedQueue)
                    let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(queue.makeCommandBuffer()))
                    commands.deviceOverride = gpu
                    let owner = RBDevice(device: gpu)
                    let resources = try XCTUnwrap(RenderDeviceResources.sharedInstance(
                        commandQueue: queue, renderDevice: owner.rbDevice))
                    let frame = RBRenderFrame(device: owner.rbDevice, commandBuffer: commands)
                    let viewport = CGRect(x: 0, y: 0, width: 8, height: 8)
                    let target = try XCTUnwrap(gpu.makeTexture(descriptor: .init(textureType: .type2D,
                        pixelFormat: .rgba8Unorm, width: 8, height: 8, usage: [.renderTarget, .copySource])))
                    try owner.rbDevice.withQueueContext {
                        let pass = RBRenderPass(frame: frame, commandBuffer: commands,
                            backdrop: target, viewport: viewport, deviceResources: resources,
                            uploadBufferArena: RenderUploadBufferArena(frame: frame),
                            initialState: .clear,
                            extraAttachments: .init(rawValue: required ? 5 : 0))
                        XCTAssertTrue(frame.hasInvalidResults)
                        if required {
                            XCTAssertNil(pass)
                        } else {
                            let pass = try XCTUnwrap(pass)
                            XCTAssertEqual(pass.descriptor.value.colorAttachments[1].renderTarget == nil, format == .rg16Float)
                            XCTAssertEqual(pass.depthFormat == .invalid, format == .depth32Float_stencil8)
                            XCTAssertTrue(pass.fill(SIMD4(0, 1, 0, 1), bounds: RBBounds(RBRect(viewport))))
                            pass.finish()
                            XCTAssertEqual(commands.encoders.count, 1)
                            let depthStencil = try XCTUnwrap(commands.descriptors.first).depthStencilAttachment
                            if depthStencil.renderTarget == nil {
                                XCTAssertNil(depthStencil.stencilLoadAction)
                            } else {
                                XCTAssertEqual(depthStencil.depthLoadAction ?? depthStencil.loadAction, .clear)
                                XCTAssertEqual(depthStencil.stencilLoadAction ?? depthStencil.loadAction, .dontCare)
                            }
                            let pipeline = try XCTUnwrap(gpu.requestedPipelines.last)
                            XCTAssertEqual(pipeline.colorIndices, format == .rg16Float ? [0, 2] : [0, 1, 2])
                            XCTAssertEqual(pipeline.depthFormat,
                                format == .depth32Float_stencil8 ? .invalid : .depth32Float_stencil8)
                            XCTAssertTrue(frame.hasInvalidResults)
                        }
                        XCTAssertFalse(RBRenderFrame(device: owner.rbDevice, commandBuffer: commands).hasInvalidResults)
                    }
                    let formats: [PixelFormat] = required && format == .rg16Float
                        ? [.rg16Float] : [.rg16Float, .rgba8Unorm, .depth32Float_stencil8]
                    XCTAssertEqual(gpu.requestedFormats, formats)
                    if !required {
                        let pixels = try XCTUnwrap(Self.readback([target], device: gpu, commands: commands).first)
                        XCTAssertEqual(Array(pixels), Self.greenPixels)
                        try Self.capture(pixels, name: "optional-\(format)")
                    }
                    observations.append(["format": String(describing: format), "required": required,
                        "invalid": frame.hasInvalidResults, "encoders": commands.encoders.count,
                        "requests": gpu.requestedFormats.map { String(describing: $0) }])
                    withExtendedLifetime((frame, owner, resources)) {}
                }
            }
            try Self.captureMetadata(observations, name: "optional-coverage-depth")
        }
    }

    @MainActor
    func testOptionalLayerFailurePreservesTaskEncodingAndLateTargetInstallation() async throws {
        try await withGraphicsTestDeviceContext { real in
            let sharedQueue = try XCTUnwrap(real.device.makeCommandQueue(flags: .render))
            var observations: [[String: Any]] = []
            for scenario in ["normal", "optional-nil", "replacement", "replace-existing"] {
                let fails = scenario == "optional-nil" || scenario == "replacement"
                let gpu = FailingAttachmentDevice(real.device,
                    format: fails ? .rgba8Unorm : .invalid)
                let queue = gpu.wrapping(sharedQueue)
                let commands = try XCTUnwrap(queue.makeCommandBuffer())
                let owner = RBDevice(device: gpu)
                let resources = try XCTUnwrap(RenderDeviceResources.sharedInstance(
                    commandQueue: queue, renderDevice: owner.rbDevice))
                let frame = RBRenderFrame(device: owner.rbDevice, commandBuffer: commands)
                let viewport = CGRect(x: 0, y: 0, width: 8, height: 8)
                func target() throws -> Texture {
                    try XCTUnwrap(gpu.makeTexture(descriptor: .init(textureType: .type2D,
                        pixelFormat: .rgba8Unorm, width: 8, height: 8,
                        usage: [.renderTarget, .copySource])))
                }
                let backdrop = try target()
                let replacement = scenario == "replacement" || scenario == "replace-existing"
                    ? try target() : nil
                try owner.rbDevice.withQueueContext {
                    let pass = try XCTUnwrap(RBRenderPass(frame: frame, commandBuffer: commands,
                        backdrop: backdrop, viewport: viewport, deviceResources: resources,
                        uploadBufferArena: RenderUploadBufferArena(frame: frame),
                        initialState: .clear, extraAttachments: .coverage))
                    XCTAssertEqual(frame.hasInvalidResults, fails)
                    XCTAssertEqual(pass.descriptor.layerFormat, fails ? .invalid : .rgba8Unorm)
                    XCTAssertNotNil(pass.descriptor.value.colorAttachments[1].renderTarget)
                    XCTAssertNotNil(pass.descriptor.value.depthStencilAttachment.renderTarget)
                    if let replacement {
                        let original = pass.attachments[2].owner?.resource
                        let resource = RBTexture(texture: replacement, colorSpace: .sRGB)
                        resource.ownerContext = owner.rbDevice
                        pass.setAttachment(.layer, texture: resource)
                        pass.descriptor.value.colorAttachments[2].loadAction = .clear
                        pass.descriptor.value.colorAttachments[2].storeAction = .store
                        XCTAssertEqual(resource.ownerCount, 1)
                        XCTAssertEqual(resource.frameID, frame.frameID)
                        XCTAssertEqual(resource.age, frame.age)
                        let token = ObjectIdentifier(try XCTUnwrap(pass.attachments[2].owner))
                        pass.setAttachment(.layer, texture: resource)
                        XCTAssertEqual(ObjectIdentifier(try XCTUnwrap(pass.attachments[2].owner)), token)
                        XCTAssertEqual(resource.ownerCount, 1)
                        if let original {
                            XCTAssertEqual(original.ownerCount, 1, "The old pass owner transfers to its Device pool")
                            XCTAssertNil(original.recyclingDevice)
                            XCTAssertTrue(owner.rbDevice.texturePool.first?.owner?.resource === original)
                        }
                        XCTAssertEqual(pass.descriptor.layerFormat, .rgba8Unorm)
                    }
                    XCTAssertTrue(pass.fill(SIMD4(0, 1, 0, 1), bounds: RBBounds(RBRect(viewport))))
                    pass.pushLayer()
                    XCTAssertTrue(pass.fill(SIMD4(1, 0, 0, 1), bounds: RBBounds(RBRect(viewport))))
                    pass.popLayer()
                    pass.finish()
                    XCTAssertTrue(pass.isFinished)
                    XCTAssertEqual(frame.hasInvalidResults, fails)
                    observations.append(["scenario": scenario, "invalid": frame.hasInvalidResults,
                        "layerAvailable": pass.descriptor.value.colorAttachments[2].renderTarget != nil,
                        "layerFormat": String(describing: pass.descriptor.layerFormat)])
                }
                XCTAssertEqual(gpu.requestedFormats, [.rg16Float, .rgba8Unorm, .depth32Float_stencil8])
                var outputs: [(Texture, String, [UInt8])] = [
                    (backdrop, "optional-layer-"+scenario, Self.greenPixels)
                ]
                if let replacement {
                    let red: [UInt8] = Array(repeating: [255, 0, 0, 255], count: 64).flatMap { $0 }
                    outputs.append((replacement, "optional-layer-installed", red))
                }
                let pixels = try Self.readback(outputs.map { $0.0 }, device: gpu, commands: commands)
                for (output, bytes) in zip(outputs, pixels) {
                    XCTAssertEqual(Array(bytes), output.2)
                    try Self.capture(bytes, name: output.1)
                }
                withExtendedLifetime((frame, owner, resources)) {}
            }
            try Self.captureMetadata(observations, name: "optional-layer-continuation")
        }
    }

    @MainActor
    func testRequiredLayerFailureStopsBeforeDepthAllocation() async throws {
        try await withGraphicsTestDeviceContext { real in
            let gpu = FailingAttachmentDevice(real.device, format: .rgba8Unorm)
            let queue = try XCTUnwrap(gpu.makeCommandQueue(flags: .render))
            let commands = try XCTUnwrap(queue.makeCommandBuffer())
            let owner = RBDevice(device: gpu)
            let resources = try XCTUnwrap(RenderDeviceResources.sharedInstance(
                commandQueue: queue, renderDevice: owner.rbDevice))
            let frame = RBRenderFrame(device: owner.rbDevice, commandBuffer: commands)
            let target = try XCTUnwrap(gpu.makeTexture(descriptor: .init(textureType: .type2D,
                pixelFormat: .rgba8Unorm, width: 8, height: 8, usage: [.renderTarget])))
            owner.rbDevice.withQueueContext {
                XCTAssertNil(RBRenderPass(frame: frame, commandBuffer: commands, backdrop: target,
                    viewport: CGRect(x: 0, y: 0, width: 8, height: 8), deviceResources: resources,
                    uploadBufferArena: RenderUploadBufferArena(frame: frame),
                    initialState: .clear, extraAttachments: [.coverage, .layer]))
                XCTAssertTrue(frame.hasInvalidResults)
                XCTAssertEqual(gpu.requestedFormats, [.rg16Float, .rgba8Unorm])
            }
        }
    }

    private static func readback(_ textures: [Texture], device: GraphicsDevice,
                                 commands: CommandBuffer,
                                 afterFirstSubmission: (() -> Void)? = nil) throws -> [Data] {
        let buffers = try textures.map { _ in
            try XCTUnwrap(device.makeBuffer(length: 256*8, storageMode: .shared, cpuCacheMode: .defaultCache))
        }
        let copy = try XCTUnwrap(commands.makeCopyCommandEncoder())
        for (texture, buffer) in zip(textures, buffers) {
            try XCTUnwrap(buffer.contents()).initializeMemory(as: UInt8.self, repeating: 0, count: 256*8)
            copy.copy(from: texture, sourceOffset: .init(layer: 0, level: 0, x: 0, y: 0, z: 0),
                      to: buffer, destinationOffset: .init(offset: 0, imageWidth: 64, imageHeight: 8),
                      size: .init(width: 8, height: 8, depth: 1))
        }
        copy.endEncoding()
        let completed = DispatchSemaphore(value: 0)
        commands.addCompletedHandler { _ in completed.signal() }
        var result: [Data] = []
        for submission in 0..<3 {
            do {
                try commands.commit()
            } catch { throw NSError(domain: "OptionalLayerSubmission", code: submission) }
            guard completed.wait(timeout: .now()+30) == .success else {
                throw NSError(domain: "OptionalLayerCompletion", code: submission)
            }
            let actual = try buffers.map { buffer -> Data in
                let memory = try XCTUnwrap(buffer.contents()).assumingMemoryBound(to: UInt8.self)
                for y in 0..<8 {
                    XCTAssertTrue(UnsafeBufferPointer(start: memory+y*256+32, count: 224).allSatisfy { $0 == 0 })
                }
                return Data((0..<8).flatMap { Array(UnsafeBufferPointer(start: memory+$0*256, count: 32)) })
            }
            if submission == 0 { afterFirstSubmission?() }
            else { XCTAssertEqual(actual, result) }
            result = actual
        }
        return result
    }

    @MainActor
    func testNilEncoderDropsCommandsAndPreservesTargetOnRetry() async throws {
        try await withGraphicsTestDeviceContext { real in
            let gpu = real.device
            let queue = try XCTUnwrap(gpu.makeCommandQueue(flags: .render))
            let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(queue.makeCommandBuffer()))
            let owner = RBDevice(device: gpu)
            let resources = try XCTUnwrap(RenderDeviceResources.sharedInstance(
                commandQueue: queue, renderDevice: owner.rbDevice))
            let frame = RBRenderFrame(device: owner.rbDevice, commandBuffer: commands)
            let viewport = CGRect(x: 0, y: 0, width: 8, height: 8)
            let target = try XCTUnwrap(gpu.makeTexture(descriptor: .init(textureType: .type2D,
                pixelFormat: .rgba8Unorm, width: 8, height: 8,
                usage: [.renderTarget, .copySource, .copyDestination])))
            let background = try XCTUnwrap(gpu.makeBuffer(length: 256*8,
                storageMode: .shared, cpuCacheMode: .defaultCache))
            let memory = try XCTUnwrap(background.contents())
            memory.initializeMemory(as: UInt8.self, repeating: 0, count: 256*8)
            let bytes = memory.assumingMemoryBound(to: UInt8.self)
            for y in 0..<8 {
                for x in 0..<8 {
                    bytes[y*256+x*4+1] = 255
                    bytes[y*256+x*4+3] = 255
                }
            }
            background.flush()
            let copy = try XCTUnwrap(commands.makeCopyCommandEncoder())
            copy.copy(from: background, sourceOffset: .init(offset: 0, imageWidth: 64, imageHeight: 8),
                to: target, destinationOffset: .init(layer: 0, level: 0, x: 0, y: 0, z: 0),
                size: .init(width: 8, height: 8, depth: 1))
            copy.endEncoding()
            try owner.rbDevice.withQueueContext {
                let pass = try XCTUnwrap(RBRenderPass(frame: frame, commandBuffer: commands,
                    backdrop: target, viewport: viewport, deviceResources: resources,
                    uploadBufferArena: RenderUploadBufferArena(frame: frame), initialState: .clear))
                XCTAssertTrue(pass.fill(SIMD4(0, 0, 1, 1), bounds: RBBounds(RBRect(viewport))))
                commands.rejectNextRenderEncoder = true
                frame.flushPass(pass, final: false)
                XCTAssertNil(pass.queue)
                XCTAssertFalse(frame.hasInvalidResults)
                XCTAssertEqual(commands.descriptors.map(\.colorAttachments).map { $0[0].loadAction }, [.clear])
                XCTAssertEqual(pass.descriptor.value.colorAttachments[0].loadAction, .load)
                let left = CGRect(x: 0, y: 0, width: 4, height: 8)
                XCTAssertTrue(pass.fill(SIMD4(1, 0, 0, 1), bounds: RBBounds(RBRect(left))))
                pass.finish()
                XCTAssertFalse(frame.hasInvalidResults)
                XCTAssertEqual(commands.descriptors.map(\.colorAttachments).map { $0[0].loadAction }, [.clear, .load])
                XCTAssertEqual(commands.encoders.count, 1)
            }
            let pixels: Data = try XCTUnwrap(Self.readback([target], device: gpu, commands: commands).first)
            let expected: [UInt8] = (0..<8).flatMap { _ in
                (0..<8).flatMap { x in x < 4 ? [UInt8(255), 0, 0, 255] : [UInt8(0), 255, 0, 255] }
            }
            XCTAssertEqual(Array(pixels), expected)
            try Self.capture(pixels, name: "encoder-retry")
            try Self.captureMetadata([["invalid": frame.hasInvalidResults,
                "attempts": commands.descriptors.count, "encoders": commands.encoders.count,
                "loads": commands.descriptors.map { String(describing: $0.colorAttachments[0].loadAction) }]],
                name: "encoder-retry")
            withExtendedLifetime((frame, owner, resources, background)) {}
        }
    }

    @MainActor
    func testTaskAllocationFailureStaysInItsFrameAfterSuccessfulRequests() async throws {
        try await withGraphicsTestDeviceContext { real in
            let gpu = FailingTaskDevice(real.device, features: real.device.features)
            let queue = try XCTUnwrap(gpu.makeCommandQueue(flags: .render))
            let commands = try XCTUnwrap(queue.makeCommandBuffer())
            let owner = RBDevice(device: gpu)
            let frame = RBRenderFrame(device: owner.rbDevice, commandBuffer: commands)
            XCTAssertFalse(frame.hasInvalidResults)
            XCTAssertNil(frame.allocateTaskTexture(format: .rgba8Unorm, size: SIMD2(8, 8),
                mipLevels: 1, colorSpace: .sRGB, commandBuffer: commands))
            XCTAssertTrue(frame.hasInvalidResults)
            gpu.reject = false
            let task = try XCTUnwrap(frame.allocateTaskTexture(format: .rgba8Unorm, size: SIMD2(8, 8),
                mipLevels: 1, colorSpace: .sRGB, commandBuffer: commands))
            let attachment = try XCTUnwrap(frame.allocatePassAttachment(format: .rg16Float,
                size: SIMD2(8, 8), colorSpace: .linearSRGB, usage: 4))
            XCTAssertTrue(frame.hasInvalidResults)
            let next = RBRenderFrame(device: owner.rbDevice, commandBuffer: commands)
            XCTAssertFalse(next.hasInvalidResults)
            withExtendedLifetime((task, attachment, next)) {}
        }
    }

    private static func captureMetadata(_ values: [[String: Any]], name: String) throws {
        guard let path = ProcessInfo.processInfo.environment["VUI_RENDER_FRAME_FAILURE_CAPTURE_DIRECTORY"] else { return }
        let root = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: values, options: [.sortedKeys])
            .write(to: root.appendingPathComponent(name+".json"))
    }

    private static func capture(_ data: Data, name: String) throws {
        guard let path = ProcessInfo.processInfo.environment["VUI_RENDER_FRAME_FAILURE_CAPTURE_DIRECTORY"] else { return }
        let root = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try data.write(to: root.appendingPathComponent(name+".rgba"))
    }

    private static var greenPixels: [UInt8] {
        Array(repeating: [UInt8(0), 255, 0, 255], count: 64).flatMap { $0 }
    }
}
