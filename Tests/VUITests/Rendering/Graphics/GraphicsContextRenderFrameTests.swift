import Foundation
import VVD
import XCTest
@testable import VUI

final class GraphicsContextRenderFrameTests: XCTestCase {
    private var device: GraphicsDeviceContext!
    private var deviceServices: GraphicsTestDeviceServiceScope!
    private let size = CGSize(width: 24, height: 20)

    override func setUp() async throws {
        deviceServices = await GraphicsTestDeviceServiceScope()
        device = try makeGraphicsTestDeviceContext()
        try await deviceServices.register(device)
    }

    override func tearDown() async throws {
        device = nil
        try await deviceServices.finish()
        deviceServices = nil
    }

    private func context(frame: RBRenderFrame? = nil) throws -> GraphicsContext {
        let queue = try XCTUnwrap(device.renderQueue())
        let commands = try XCTUnwrap(frame?.commandBuffer ?? queue.makeCommandBuffer())
        let context = try XCTUnwrap(GraphicsContext(
            sceneResources: SceneResources(), environment: .init(),
            viewport: CGRect(origin: .zero, size: size), contentOffset: .zero,
            contentScaleFactor: 1, resolution: size, commandBuffer: commands,
            renderFrame: frame))
        context.clear(with: .clear)
        return context
    }

    private func frame(_ owner: RBDevice.Device) throws -> RBRenderFrame {
        let queue = try XCTUnwrap(device.renderQueue())
        return RBRenderFrame(device: owner, commandBuffer: try XCTUnwrap(queue.makeCommandBuffer()))
    }

    private func complete(_ commands: CommandBuffer) {
        let done = expectation(description: "frame submission completes")
        commands.addCompletedHandler { _ in done.fulfill() }
        XCTAssertNoThrow(try commands.commit())
        wait(for: [done], timeout: 10)
    }

    func testQueuedPassDefersEncoderCreationReusesChunksAndClosesOnEncoderQueue() throws {
        let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(device.renderQueue()?.makeCommandBuffer()))
        let context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
            viewport: CGRect(origin: .zero, size: size), contentOffset: .zero,
            contentScaleFactor: 1, resolution: size, commandBuffer: commands))
        let frame = context.drawingBackend.renderFrame
        let key = DispatchSpecificKey<Int>()
        frame.device.encoderQueue.setSpecific(key: key, value: 1)
        var phases: [String] = []
        commands.onCreateRenderEncoder = {
            XCTAssertEqual(DispatchQueue.getSpecific(key: key), 1)
            phases.append("create")
        }
        commands.onEndRenderEncoding = {
            XCTAssertEqual(DispatchQueue.getSpecific(key: key), 1)
            phases.append("end")
        }
        var pass: RBRenderPass? = try XCTUnwrap(RBRenderPass(frame: frame, commandBuffer: commands,
            backdrop: context.renderTargets.backdrop, viewport: context.viewport,
            deviceResources: context.deviceResources, uploadBufferArena: context.uploadBufferArena,
            initialState: .clear))
        weak let descriptor = pass?.descriptor
        XCTAssertTrue(commands.encoders.isEmpty)
        for _ in 0..<1024 {
            XCTAssertTrue(pass!.fill(SIMD4(1, 1, 1, 1), bounds: RBBounds(RBRect(context.viewport))))
        }
        XCTAssertTrue(commands.encoders.isEmpty)
        XCTAssertTrue(pass!.fill(SIMD4(1, 1, 1, 1), bounds: RBBounds(RBRect(context.viewport))))
        frame.device.encoderQueue.sync {}
        XCTAssertEqual(phases, ["create"])
        XCTAssertEqual(commands.encoders.count, 1)
        XCTAssertFalse(commands.encoders[0].isCompleted)
        XCTAssertEqual(commands.descriptors[0].colorAttachments[0].loadAction, .clear)
        XCTAssertEqual(descriptor?.value.colorAttachments[0].loadAction, .load)
        pass!.finish()
        frame.endEncoding()
        XCTAssertEqual(phases, ["create", "end"])
        XCTAssertEqual(commands.encoders.count, 1)
        XCTAssertTrue(commands.encoders[0].isCompleted)
        pass!.finish()
        XCTAssertEqual(phases, ["create", "end"])
        pass = nil
        XCTAssertNil(descriptor)
        let recycled = frame.acquireQueue()
        XCTAssertTrue(recycled.operations.isEmpty)
        XCTAssertNil(recycled.encoderData)
        frame.encode(recycled)
        complete(commands)
        XCTAssertEqual(try readGraphicsRGBA8(context.renderTargets.backdrop, device: device),
                       [UInt8](repeating: 255, count: Int(size.width * size.height) * 4))
    }

    private final class PendingFrame: @unchecked Sendable {
        var frame: RBRenderFrame?
        var pass: RBRenderPass?
        init(frame: RBRenderFrame, pass: RBRenderPass) {
            self.frame = frame
            self.pass = pass
        }
    }

    @inline(never)
    private func pendingFrame() throws -> (RBDevice, PendingFrame, RenderPassCountingCommandBuffer) {
        let owner = RBDevice(device: device.device)
        let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(device.renderQueue()?.makeCommandBuffer()))
        let resources = try XCTUnwrap(RenderDeviceResources.sharedInstance(commandQueue: commands.commandQueue,
                                                                           renderDevice: owner.rbDevice))
        let targets = try XCTUnwrap(RenderTargetSet(device: device.device, resolution: size, colorFormat: .rgba8Unorm))
        let frame = RBRenderFrame(device: owner.rbDevice, commandBuffer: commands)
        let pass = try XCTUnwrap(RBRenderPass(frame: frame, commandBuffer: commands,
            backdrop: targets.backdrop, viewport: CGRect(origin: .zero, size: size),
            deviceResources: resources, uploadBufferArena: RenderUploadBufferArena(frame: frame),
            initialState: .clear))
        for _ in 0..<1024 {
            XCTAssertTrue(pass.fill(SIMD4(1, 1, 1, 1), bounds: RBBounds(RBRect(pass.viewport))))
        }
        return (owner, PendingFrame(frame: frame, pass: pass), commands)
    }

    func testThresholdFlushReturnsWhileEncoderWaitsAndLastFrameReleaseDrains() throws {
        let (owner, pending, commands) = try pendingFrame()
        let entered = DispatchSemaphore(value: 0)
        let releaseEncoder = DispatchSemaphore(value: 0)
        let flushed = DispatchSemaphore(value: 0)
        let releasing = DispatchSemaphore(value: 0)
        let released = DispatchSemaphore(value: 0)
        owner.rbDevice.encoderQueue.async {
            entered.signal()
            releaseEncoder.wait()
        }
        XCTAssertEqual(entered.wait(timeout: .now() + 5), .success)
        defer { releaseEncoder.signal() }
        DispatchQueue.global().async {
            pending.frame!.flushPass(pending.pass!, final: false)
            flushed.signal()
            pending.pass!.finish() // Empty final must queue its close after the chunk.
            pending.pass = nil
            releasing.signal()
            pending.frame = nil
            released.signal()
        }
        let returned = flushed.wait(timeout: .now() + 1)
        XCTAssertEqual(returned, .success, "A threshold flush must not join the waiting Encoder")
        if returned == .success {
            XCTAssertEqual(releasing.wait(timeout: .now() + 5), .success)
            XCTAssertEqual(released.wait(timeout: .now() + 0.1), .timedOut,
                           "Last Frame release must join its borrowed callback, not leave a hidden Frame retain")
        }
        releaseEncoder.signal()
        XCTAssertEqual(released.wait(timeout: .now() + 10), .success)
        XCTAssertEqual(commands.encoders.count, 1)
        XCTAssertTrue(commands.encoders.allSatisfy(\.isCompleted))
        complete(commands)
        withExtendedLifetime(owner) {}
    }

    func testFreshAttachmentPreparationDoesNotJoinAnEarlierAsyncPass() throws {
        let (owner, pending, commands) = try pendingFrame()
        let frame = pending.frame!
        let resources = try XCTUnwrap(RenderDeviceResources.sharedInstance(
            commandQueue: commands.commandQueue, renderDevice: owner.rbDevice))
        func target() throws -> Texture {
            try XCTUnwrap(device.device.makeTexture(descriptor: .init(textureType: .type2D,
                pixelFormat: .rgba8Unorm, width: 24, height: 20,
                usage: [.renderTarget, .copySource])))
        }
        let backdrop = try target()
        let layer = try target()
        let pass = try XCTUnwrap(RBRenderPass(frame: frame, commandBuffer: commands,
            backdrop: backdrop, viewport: pending.pass!.viewport, deviceResources: resources,
            uploadBufferArena: RenderUploadBufferArena(frame: frame), initialState: .clear))
        let resource = RBTexture(texture: layer, colorSpace: .sRGB)
        resource.ownerContext = owner.rbDevice
        let entered = DispatchSemaphore(value: 0)
        let releaseEncoder = DispatchSemaphore(value: 0)
        let returned = DispatchSemaphore(value: 0)
        owner.rbDevice.encoderQueue.async {
            entered.signal()
            releaseEncoder.wait()
        }
        XCTAssertEqual(entered.wait(timeout: .now() + 5), .success)
        defer { releaseEncoder.signal() }
        let work = UnsafeSendableBox((pass, resource, frame))
        DispatchQueue.global().async {
            owner.rbDevice.withQueueContext {
                work.value.2.flushPass(pending.pass!, final: false)
                pending.pass!.finish()
                work.value.0.setAttachment(.layer, texture: work.value.1)
            }
            returned.signal()
        }
        let result = returned.wait(timeout: .now() + 1)
        XCTAssertEqual(result, .success, "A fresh descriptor has no Encoder reader to join")
        releaseEncoder.signal()
        if result != .success { XCTAssertEqual(returned.wait(timeout: .now() + 10), .success) }
        owner.rbDevice.withQueueContext {
            pass.descriptor.value.colorAttachments[2].storeAction = .store
            XCTAssertTrue(pass.fill(SIMD4(0, 1, 0, 1), bounds: pass.bounds))
            pass.pushLayer()
            XCTAssertTrue(pass.fill(SIMD4(1, 0, 0, 1), bounds: pass.bounds))
            pass.popLayer()
            pass.finish()
        }
        frame.endEncoding()
        XCTAssertEqual(commands.encoders.count, 2)
        XCTAssertTrue(commands.encoders.allSatisfy(\.isCompleted))
        complete(commands)
        try checkAttachmentTarget(pending.pass!.backdropResource.texture,
                                  color: SIMD4(repeating: 255), name: "fresh_source")
        try checkAttachmentTarget(backdrop, color: SIMD4(0, 255, 0, 255), name: "fresh_backdrop")
        try checkAttachmentTarget(layer, color: SIMD4(255, 0, 0, 255), name: "fresh_layer")
    }

    func testAttachmentReplacementAfterFinalFlushJoinsItsEarlierDescriptorReader() throws {
        let (owner, pending, commands) = try pendingFrame()
        let frame = pending.frame!
        let pass = pending.pass!
        let oldTarget = pass.descriptor.value.colorAttachments[2].renderTarget
        let layer = try XCTUnwrap(device.device.makeTexture(descriptor: .init(textureType: .type2D,
            pixelFormat: .rgba8Unorm, width: 24, height: 20,
            usage: [.renderTarget, .copySource])))
        let resource = RBTexture(texture: layer, colorSpace: .sRGB)
        resource.ownerContext = owner.rbDevice
        let entered = DispatchSemaphore(value: 0)
        let releaseEncoder = DispatchSemaphore(value: 0)
        let replacing = DispatchSemaphore(value: 0)
        let replaced = DispatchSemaphore(value: 0)
        owner.rbDevice.encoderQueue.async {
            entered.signal()
            releaseEncoder.wait()
        }
        XCTAssertEqual(entered.wait(timeout: .now() + 5), .success)
        defer { releaseEncoder.signal() }
        let work = UnsafeSendableBox((pass, resource, frame))
        DispatchQueue.global().async {
            owner.rbDevice.withQueueContext {
                work.value.2.flushPass(work.value.0, final: false)
                work.value.2.flushPass(work.value.0, final: true)
                XCTAssertFalse(work.value.0.hasPendingEncoding)
                replacing.signal()
                work.value.0.setAttachment(.layer, texture: work.value.1)
            }
            replaced.signal()
        }
        XCTAssertEqual(replacing.wait(timeout: .now() + 5), .success)
        XCTAssertEqual(replaced.wait(timeout: .now() + 0.1), .timedOut,
                       "A final flush can still have a reader after its producer pending bit clears")
        releaseEncoder.signal()
        XCTAssertEqual(replaced.wait(timeout: .now() + 10), .success)
        owner.rbDevice.withQueueContext {
            pass.descriptor.value.colorAttachments[2].storeAction = .store
            pass.pushLayer()
            XCTAssertTrue(pass.fill(SIMD4(1, 0, 0, 1), bounds: pass.bounds))
            pass.popLayer()
            pass.finish()
        }
        frame.endEncoding()
        XCTAssertEqual(commands.encoders.count, 2)
        XCTAssertTrue(commands.descriptors[0].colorAttachments[2].renderTarget === oldTarget)
        XCTAssertTrue(commands.descriptors[1].colorAttachments[2].renderTarget === layer)
        XCTAssertTrue(commands.encoders.allSatisfy(\.isCompleted))
        complete(commands)
        try checkAttachmentTarget(pass.backdropResource.texture,
                                  color: SIMD4(repeating: 255), name: "replaced_backdrop")
        try checkAttachmentTarget(layer, color: SIMD4(255, 0, 0, 255), name: "replaced_layer")
    }

    private func checkAttachmentTarget(_ texture: Texture, color: SIMD4<UInt8>, name: String) throws {
        let pixels = try readGraphicsRGBA8(texture, device: device)
        XCTAssertEqual(pixels, Array(repeating: [color.x, color.y, color.z, color.w],
            count: texture.width * texture.height).flatMap { $0 })
        if let folder = ProcessInfo.processInfo.environment["VUI_FRAME_ATTACHMENT_CAPTURE_DIRECTORY"] {
            let directory = URL(fileURLWithPath: folder)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data(pixels).write(to: directory.appendingPathComponent(name + ".rgba"))
        }
    }

    func testLargeRecordedCustomSourceSurvivesAsyncTailAndRetiresBeforeFrame() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "frame_owner_color.frag", withExtension: "spv"))
        for count in [8, 1025] {
            let extent = CGSize(width: count + 8, height: 20)
            let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
            let context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                viewport: CGRect(origin: .zero, size: extent), contentOffset: .zero,
                contentScaleFactor: 1, resolution: extent, commandBuffer: commands))
            context.clear(with: .clear)
            let lifetime = CustomSourceLifetime()
            var contents: RBMovedDisplayListContents? = recordCustomStrips(in: context, count: count,
                                                                         url: url, lifetime: lifetime)
            XCTAssertNotNil(lifetime.source)
            weak let published = contents
            consumeCustomContents(&contents, in: context)
            let frame = context.drawingBackend.renderFrame
            XCTAssertEqual(frame.encodesAsynchronously, count > 1024)
            context.finish()
            contents = nil
            XCTAssertNil(published)
            XCTAssertEqual(lifetime.source?.referenceCount ?? 0, 0,
                           "The longer-lived Frame must leave no source lease after recorded Contents retire")
            complete(commands)
            let pixels = try readGraphicsRGBA8(context.backdrop, device: device, clampsRGBToAlpha: false)
            var expected = [UInt8](repeating: 0, count: Int(extent.width * extent.height) * 4)
            for y in 4..<16 {
                for x in 4..<(count + 4) {
                    let index = (y * (count + 8) + x) * 4
                    expected.replaceSubrange(index..<(index + 4), with: [UInt8((x - 4) & 1) * 255, 64, 128, 255])
                }
            }
            XCTAssertEqual(pixels, expected)
            if let directory = ProcessInfo.processInfo.environment["VUI_FRAME_ASYNC_CAPTURE_DIRECTORY"] {
                try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
                try Data(pixels).write(to: URL(fileURLWithPath: directory).appendingPathComponent("custom-\(count).rgba"))
            }
        }
    }

    func testRecordedChildAndGaussianFilterShareFrameAcrossAsyncPasses() throws {
        let shaderURL = try XCTUnwrap(Bundle.module.url(forResource: "frame_owner_color.frag", withExtension: "spv"))
        let referenceURL = try XCTUnwrap(Bundle.module.url(forResource: "frame_group_async", withExtension: "zst"))
        let output = OutputStream.toMemory()
        guard case .success = decompress(input: InputStream(data: try Data(contentsOf: referenceURL)),
                                        output: output, algorithm: .zstd) else {
            return XCTFail("Invalid complete child/filter reference")
        }
        let reference = Array(try XCTUnwrap(output.property(forKey: .dataWrittenToMemoryStreamKey) as? Data))
        var offset = 0
        for (scene, input) in [(8, false), (1025, false), (8, true), (1025, true)].enumerated() {
            let (count, blur) = input
            let extent = CGSize(width: count + 16, height: 32)
            let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(device.renderQueue()?.makeCommandBuffer()))
            let context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                viewport: CGRect(origin: .zero, size: extent), contentOffset: .zero,
                contentScaleFactor: 1, resolution: extent, commandBuffer: commands))
            context.clear(with: .clear)
            let recording = context.recordingContext(size: extent)
            recording.drawLayer { child in
                if blur { child.addFilter(.blur(radius: 2)) }
                let library = ShaderLibrary(url: shaderURL)
                for column in 0..<count {
                    let shader = Shader(function: ShaderFunction(library: library, name: "frame_owner_color"),
                                        arguments: [.float(Float(column & 1))])
                    child.fill(Path(CGRect(x: column + 8, y: 10, width: 1, height: 12)),
                               with: .shader(shader), style: .init(antialiased: false))
                }
            }
            recording.fill(Path(CGRect(x: 2, y: 2, width: 2, height: 2)),
                           with: .color(Color(.sRGB, red: 0, green: 1, blue: 0, opacity: 1)),
                           style: .init(antialiased: false))
            recording.recording!.moveContents().draw(in: context)
            context.finish()
            XCTAssertEqual(context.drawingBackend.renderFrame.encodesAsynchronously, count > 1024)
            XCTAssertEqual(commands.encoders.count, blur ? 5 : 2,
                           "One explicit clear precedes the child/filter and parent passes")
            XCTAssertTrue(commands.encoders.allSatisfy(\.isCompleted))
            complete(commands)
            let pixels = try readGraphicsRGBA8(context.backdrop, device: device, clampsRGBToAlpha: false)
            let length = Int(extent.width * extent.height) * 4
            XCTAssertEqual(pixels.count, length)
            for build in 0..<2 {
                let original = reference[(offset + build * length)..<(offset + (build + 1) * length)]
                let maximum = zip(pixels, original).map { abs(Int($0) - Int($1)) }.max() ?? 0
                XCTAssertLessThanOrEqual(maximum, 2, "Child/filter scene \(scene), native build \(build), max \(maximum)")
            }
            offset += 2 * length
            for row in [0, 1, 30, 31] {
                let start = row * (count + 16) * 4
                XCTAssertTrue(pixels[start..<(start + (count + 16) * 4)].allSatisfy { $0 == 0 })
            }
            if let folder = ProcessInfo.processInfo.environment["VUI_FRAME_GROUP_CAPTURE_DIRECTORY"] {
                let directory = URL(fileURLWithPath: folder)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try Data(pixels).write(to: directory.appendingPathComponent("child-filter-\(scene).rgba"))
                let report: [String: Any] = ["scene": scene, "count": count, "blur": blur,
                    "async": context.drawingBackend.renderFrame.encodesAsynchronously,
                    "encoders": commands.encoders.count,
                    "targets": commands.descriptors.map { descriptor in
                        descriptor.colorAttachments.map { attachment in
                            ["width": attachment.renderTarget?.width ?? 0,
                             "height": attachment.renderTarget?.height ?? 0]
                        }
                    }]
                try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
                    .write(to: directory.appendingPathComponent("child-filter-\(scene).json"))
            }
        }
        XCTAssertEqual(offset, reference.count)
    }

    func testPreparedOpaqueGaussianPreservesGroupAlphaPlacementAndWholeRGBA() throws {
        try checkGaussianOptions(dithers: false)
    }

    func testPreparedGaussianDitherReachesFinalImageAfterBlur() throws {
        try checkGaussianOptions(dithers: true)
    }

    func testPreparedReducedGaussianPreservesScaleAndSamplingPasses() throws {
        // This cohort checks receiving, not catalog retirement. Keep one
        // Device library alive rather than recompile it for every input.
        let resources = try XCTUnwrap(RenderDeviceResources.sharedInstance(
            commandQueue: try XCTUnwrap(device.renderQueue())))
        defer { withExtendedLifetime(resources) {} }
        let url = try XCTUnwrap(Bundle.module.url(forResource: "gaussian_reduced", withExtension: "zst"))
        let output = OutputStream.toMemory()
        guard case .success = decompress(input: InputStream(data: try Data(contentsOf: url)),
                                        output: output, algorithm: .zstd) else {
            return XCTFail("Invalid complete reduced Gaussian reference")
        }
        let reference = try XCTUnwrap(output.property(forKey: .dataWrittenToMemoryStreamKey) as? Data)
        let selected = ProcessInfo.processInfo.environment["VUI_GAUSSIAN_REDUCED_CASE_INDICES"].map {
            Set($0.split(separator: ",").compactMap { Int($0) })
        }
        if let selected { XCTAssertFalse(selected.isEmpty) }
        for recorded in [false, true] {
            var offset = 0
            var index = 0
            for radius in [5.25, 7.0] {
                for density in [1.0, 1.25, 2.0, 4.0] {
                    for source in 0..<2 {
                        for linear in [false, true] {
                            for bits in UInt32(0)..<4 {
                                let current = index
                                index += 1
                                let header = reference.withUnsafeBytes { bytes in
                                    (0..<3).map { UInt32(littleEndian: bytes.loadUnaligned(
                                        fromByteOffset: offset + $0 * 4, as: UInt32.self)) }
                                }
                                offset += 12
                                let expected = reference.subdata(in: offset..<(offset + Int(header[2])))
                                offset += expected.count
                                if selected?.contains(current) == false { continue }
                                let width = Int(header[0]), height = Int(header[1])
                                XCTAssertEqual(width, Int(64 * density))
                                XCTAssertEqual(height, Int(48 * density))
                                let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(device.renderQueue()?.makeCommandBuffer()))
                                commands.captureVertices = true
                                let extent = CGSize(width: width, height: height)
                                let context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                                    viewport: CGRect(origin: .zero, size: extent), contentOffset: .zero,
                                    contentScaleFactor: density, resolution: extent, commandBuffer: commands))
                                context.clear(with: .clear)
                                var recording = recorded ? context.recordingContext(size: CGSize(width: 64, height: 48)) : context
                                recording.addFilter(.blur(radius: radius, options: .init(rawValue: bits)),
                                                    options: linear ? .linearColor : [])
                                if source == 0 {
                                    recording.fill(Path(CGRect(x: 16, y: 12, width: 32, height: 24)),
                                        with: .color(Color(.sRGB, red: 1, green: 0, blue: 0, opacity: 0.5)),
                                        style: .init(antialiased: false))
                                } else {
                                    recording.drawLayer { child in
                                        child.fill(Path(CGRect(x: 0, y: 0, width: 32, height: 48)),
                                            with: .color(Color(.sRGB, red: 1, green: 0, blue: 0, opacity: 0.25)),
                                            style: .init(antialiased: false))
                                        child.fill(Path(CGRect(x: 32, y: 0, width: 32, height: 48)),
                                            with: .color(Color(.sRGB, red: 0, green: 0, blue: 1)),
                                            style: .init(antialiased: false))
                                    }
                                }
                                if recorded { recording.recording!.moveContents().draw(in: context) }
                                context.finish()
                                complete(commands)
                                let updates = commands.encoders.flatMap(\.drawFragmentConstantUpdates).compactMap { $0 }
                                let kernels = updates.indices.filter { updates[$0].count == 104 }
                                XCTAssertEqual(kernels.count, 2, "Reduced case \(current), recorded \(recorded)")
                                let resamples = updates.indices.filter { updates[$0].count == 32 }
                                XCTAssertEqual(resamples.count, density >= 2 ? 2 : 0,
                                               "Reduced case \(current), recorded \(recorded)")
                                if resamples.count == 2 {
                                    let first = updates[resamples[0]]
                                    let encoder = try XCTUnwrap(commands.encoders.firstIndex {
                                        $0.drawFragmentConstantUpdates.contains(first)
                                    })
                                    let temporary = try XCTUnwrap(commands.descriptors[encoder]
                                        .colorAttachments[0].renderTarget)
                                    let expected = first.withUnsafeBytes { bytes in
                                        (0..<2).map { axis in
                                            let minimum = bytes.loadUnaligned(fromByteOffset: 16 + axis * 4, as: Float.self)
                                            let maximum = bytes.loadUnaligned(fromByteOffset: 24 + axis * 4, as: Float.self)
                                            return Int(((maximum - minimum + 1) / Float(density)).rounded(.up))
                                        }
                                    }
                                    XCTAssertEqual(temporary.width, expected[0])
                                    XCTAssertEqual(temporary.height, expected[1])
                                    for (operation, scale) in zip(resamples, [Float(density), 1 / Float(density)]) {
                                        let actual = updates[operation].withUnsafeBytes {
                                            $0.loadUnaligned(as: Float.self)
                                        }
                                        XCTAssertEqual(actual, scale)
                                    }
                                }
                                if kernels.count == 2 {
                                    for (axis, operation) in kernels.enumerated() {
                                        let options = updates[operation].withUnsafeBytes {
                                            $0.loadUnaligned(fromByteOffset: 100, as: UInt32.self)
                                        }
                                        XCTAssertEqual(options & 8, axis == 1 && bits & 1 != 0 ? 8 : 0)
                                    }
                                }
                                XCTAssertFalse(updates.contains { $0.count == 100 }, "Reduced case \(current) must use retained tasks")
                                let pixels = try readGraphicsRGBA8(context.backdrop, device: device, clampsRGBToAlpha: false)
                                XCTAssertEqual(pixels.count, expected.count)
                                let maximum = zip(pixels, expected).map { abs(Int($0) - Int($1)) }.max() ?? 0
                                XCTAssertLessThanOrEqual(maximum, 2, "Reduced case \(current), recorded \(recorded), maximum \(maximum)")
                                if source == 0, radius == 5.25, density == 1 {
                                    for y in 0..<height {
                                        for x in [0, width - 1] {
                                            let start = (y * width + x) * 4
                                            XCTAssertTrue(pixels[start..<(start + 4)].allSatisfy { $0 == 0 })
                                        }
                                    }
                                }
                                if let folder = ProcessInfo.processInfo.environment["VUI_GAUSSIAN_REDUCED_CAPTURE_DIRECTORY"] {
                                    let directory = URL(fileURLWithPath: folder)
                                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                                    let name = "\(recorded ? "recorded" : "direct")-\(current)"
                                    try Data(pixels).write(to: directory.appendingPathComponent(name + ".rgba"))
                                    let report: [String: Any] = ["width": width, "height": height,
                                        "payloadLengths": updates.map(\.count), "kernels": kernels,
                                        "samplingConstants": (kernels + resamples).sorted().map {
                                            updates[$0].base64EncodedString()
                                        },
                                        "targets": commands.descriptors.map { descriptor in
                                            descriptor.colorAttachments.map { attachment in
                                                [attachment.renderTarget?.width ?? 0, attachment.renderTarget?.height ?? 0]
                                            }
                                        }]
                                    try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
                                        .write(to: directory.appendingPathComponent(name + ".json"))
                                }
                            }
                        }
                    }
                }
            }
            XCTAssertEqual(index, 128)
            XCTAssertEqual(offset, reference.count)
        }
    }


    func testPreparedImageGaussianPreservesReducedInputsAndReceiving() throws {
        try checkPreparedImageGaussian(disableHalf: false)
    }

    func testPreparedImageGaussianPreservesReducedInputsAndReceivingWithoutHalfFeatures() throws {
        try checkPreparedImageGaussian(disableHalf: true)
    }

    private func checkPreparedImageGaussian(disableHalf: Bool) throws {
        let device = disableHalf ? GraphicsDeviceContext(device: GraphicsDeviceFeatureMask(self.device.device,
            features: self.device.device.features.subtracting([.float16Arithmetic, .float16InputOutput]))) : self.device!
        let queue = try XCTUnwrap(device.renderQueue())
        let resources = try XCTUnwrap(RenderDeviceResources.sharedInstance(commandQueue: queue))
        defer { withExtendedLifetime(resources) {} }
        let bytes = (0..<8).flatMap { index -> [UInt8] in
            let channels = [32 + (index % 4) * 60, 24 + (index / 4) * 128,
                            224 - (index % 4) * 32 - (index / 4) * 64]
            let alpha = [0, 1, 17, 64, 127, 192, 254, 255][index]
            return channels.map { UInt8(($0 * alpha + 127) / 255) } + [UInt8(alpha)]
        }
        let texture = try XCTUnwrap(VVD.Image(width: 4, height: 2, pixelFormat: .rgba8,
            data: Data(bytes)).makeTexture(commandQueue: queue))
        let image = VUI.Image(decorative: texture, scale: 1, orientation: .up)
        let url = try XCTUnwrap(Bundle.module.url(forResource: "image_gaussian_reduced", withExtension: "zst"))
        let output = OutputStream.toMemory()
        guard case .success = decompress(input: InputStream(data: try Data(contentsOf: url)),
                                        output: output, algorithm: .zstd) else {
            return XCTFail("Invalid complete Image Gaussian reference")
        }
        let reference = try XCTUnwrap(output.property(forKey: .dataWrittenToMemoryStreamKey) as? Data)
        let selected = ProcessInfo.processInfo.environment["VUI_IMAGE_GAUSSIAN_CASE_INDICES"].map {
            Set($0.split(separator: ",").compactMap { Int($0) })
        }
        if let selected { XCTAssertFalse(selected.isEmpty) }
        for recorded in [false, true] {
            var offset = 0
            var index = 0
            for radius in [5.25, 7.0] {
                for density in [1.0, 1.25, 2.0, 4.0] {
                    for route in 0..<2 {
                        for antialiased in [false, true] {
                            for linear in [false, true] {
                                for bits in UInt32(0)..<4 {
                                    let current = index
                                    index += 1
                                    let header = reference.withUnsafeBytes { data in
                                        (0..<6).map { UInt32(littleEndian: data.loadUnaligned(
                                            fromByteOffset: offset + $0 * 4, as: UInt32.self)) }
                                    }
                                    offset += 24
                                    let expected = reference.subdata(in: offset..<(offset + Int(header[2])))
                                    offset += expected.count
                                    if selected?.contains(current) == false { continue }
                                    let width = Int(header[0]), height = Int(header[1])
                                    let divisor = Int(header[3])
                                    XCTAssertEqual(width, Int(32 * density))
                                    XCTAssertEqual(height, width)
                                    let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(queue.makeCommandBuffer()))
                                    commands.captureVertices = true
                                    let size = CGSize(width: width, height: height)
                                    let context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                                        viewport: CGRect(origin: .zero, size: size), contentOffset: .zero,
                                        contentScaleFactor: density, resolution: size, commandBuffer: commands))
                                    context.clear(with: .clear)
                                    var drawing = recorded ? context.recordingContext(size: CGSize(width: 32, height: 32)) : context
                                    drawing.fill(Path(CGRect(x: 0, y: 0, width: 32, height: 32)),
                                        with: .color(Color(.sRGB, red: 0.15, green: 0.4, blue: 0.7, opacity: 0.8)),
                                        style: .init(antialiased: false))
                                    drawing.translateBy(x: 0.5, y: 0.25)
                                    drawing.opacity = 0.73
                                    func drawImage(_ child: inout GraphicsContext) {
                                        child.concatenate(CGAffineTransform(a: 0.9, b: 0.125, c: -0.15, d: 0.8, tx: 4, ty: 2))
                                        child.opacity = 0.61
                                        child.addFilter(.blur(radius: radius, options: .init(rawValue: bits)),
                                                        options: linear ? .linearColor : [])
                                        child.draw(child.resolve(image), in: CGRect(x: 6.25, y: 5.75, width: 18.5, height: 15.25),
                                                   style: .init(antialiased: antialiased))
                                    }
                                    if route == 0 { drawImage(&drawing) }
                                    else { drawing.drawLayer { drawImage(&$0) } }
                                    if recorded { drawing.recording!.moveContents().draw(in: context) }
                                    context.finish()
                                    complete(commands)
                                    let updates = commands.encoders.flatMap(\.drawFragmentConstantUpdates).compactMap { $0 }
                                    let kernels = updates.indices.filter { updates[$0].count == 104 }
                                    let resamples = updates.indices.filter { updates[$0].count == 32 }
                                    XCTAssertEqual(kernels.count, 2, "Image case \(current), recorded \(recorded)")
                                    XCTAssertFalse(updates.contains { $0.count == 100 }, "Image case \(current) must use retained tasks")
                                    XCTAssertEqual(resamples.count, divisor == 1 ? 0 : 2, "Image case \(current), recorded \(recorded)")
                                    if resamples.count == 2 {
                                        for (operation, scale) in zip(resamples, [Float(divisor), 1 / Float(divisor)]) {
                                            XCTAssertEqual(updates[operation].withUnsafeBytes { $0.loadUnaligned(as: Float.self) }, scale)
                                        }
                                    }
                                    if let first = (resamples + kernels).sorted().first {
                                        let encoder = try XCTUnwrap(commands.encoders.firstIndex {
                                            $0.drawFragmentConstantUpdates.contains(updates[first])
                                        })
                                        let temporary = try XCTUnwrap(commands.descriptors[encoder]
                                            .colorAttachments[0].renderTarget)
                                        XCTAssertEqual(temporary.width, Int(header[4]))
                                        XCTAssertEqual(temporary.height, Int(header[5]))
                                    }
                                    for (axis, operation) in kernels.enumerated() {
                                        let options = updates[operation].withUnsafeBytes {
                                            $0.loadUnaligned(fromByteOffset: 100, as: UInt32.self)
                                        }
                                        XCTAssertEqual(options & 8, axis == 1 && bits & 1 != 0 ? 8 : 0)
                                    }
                                    let pixels = try readGraphicsRGBA8(context.backdrop, device: device, clampsRGBToAlpha: false)
                                    XCTAssertEqual(pixels.count, expected.count)
                                    let maximum = zip(pixels, expected).map { abs(Int($0) - Int($1)) }.max() ?? 0
                                    XCTAssertLessThanOrEqual(maximum, 2, "Image case \(current), recorded \(recorded), maximum \(maximum)")
                                    if let folder = ProcessInfo.processInfo.environment["VUI_IMAGE_GAUSSIAN_CAPTURE_DIRECTORY"] {
                                        let directory = URL(fileURLWithPath: folder)
                                        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                                        let name = "\(disableHalf ? "float" : "half")-\(recorded ? "recorded" : "direct")-\(current)"
                                        try Data(pixels).write(to: directory.appendingPathComponent(name + ".rgba"))
                                        let report: [String: Any] = ["width": width, "height": height,
                                            "payloadLengths": updates.map(\.count), "kernels": kernels,
                                            "samplingConstants": (kernels + resamples).sorted().map { updates[$0].base64EncodedString() },
                                            "targets": commands.descriptors.map { descriptor in
                                                descriptor.colorAttachments.map { attachment in
                                                    [attachment.renderTarget?.width ?? 0, attachment.renderTarget?.height ?? 0]
                                                }
                                            }]
                                        try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
                                            .write(to: directory.appendingPathComponent(name + ".json"))
                                    }
                                }
                            }
                        }
                    }
                }
            }
            XCTAssertEqual(index, 256)
            XCTAssertEqual(offset, reference.count)
        }
    }

    func testGaussianDitherChainsKeepOneFinalImageReceiver() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "gaussian_dither_chains", withExtension: "zst"))
        let output = OutputStream.toMemory()
        guard case .success = decompress(input: InputStream(data: try Data(contentsOf: url)),
                                        output: output, algorithm: .zstd) else {
            return XCTFail("Invalid complete Gaussian chain reference")
        }
        let reference = try XCTUnwrap(output.property(forKey: .dataWrittenToMemoryStreamKey) as? Data)
        for recorded in [false, true] {
            var offset = 0
            for index in 0..<16 {
                let chain = index % 8
                let header = reference.withUnsafeBytes { bytes in
                    (0..<3).map { UInt32(littleEndian: bytes.loadUnaligned(
                        fromByteOffset: offset + $0 * 4, as: UInt32.self)) }
                }
                offset += 12
                let expected = reference.subdata(in: offset..<(offset + Int(header[2])))
                offset += expected.count
                XCTAssertEqual(header[1], 64 * header[0] / 2)
                let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(device.renderQueue()?.makeCommandBuffer()))
                commands.captureVertices = true
                let extent = CGSize(width: 64, height: 48)
                let context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                    viewport: CGRect(origin: .zero, size: extent), contentOffset: .zero,
                    contentScaleFactor: 1, resolution: extent, commandBuffer: commands))
                context.clear(with: .clear)
                var recording = recorded ? context.recordingContext(size: extent) : context
                let plain = GraphicsContext.Filter.blur(radius: 2)
                let dither = GraphicsContext.Filter.blur(radius: 2, options: .dithersResult)
                var matrix = ColorMatrix()
                matrix.r1 = 3
                matrix.g2 = 2
                matrix.b3 = 0.5
                let color = GraphicsContext.Filter.colorMatrix(matrix)
                let filters: [GraphicsContext.Filter]
                switch chain {
                case 0: filters = [dither, plain]
                case 1: filters = [plain, dither]
                case 2: filters = [dither, dither]
                case 3: filters = [plain, plain]
                case 4: filters = [dither, color]
                case 5: filters = [color, dither]
                case 6: filters = [plain, color]
                default: filters = [color, plain]
                }
                for filter in filters { recording.addFilter(filter, options: index >= 8 ? .linearColor : []) }
                recording.drawLayer { child in
                    child.fill(Path(CGRect(x: 0, y: 0, width: 32, height: 48)),
                        with: .color(Color(.sRGB, red: 1, green: 0, blue: 0, opacity: 0.25)),
                        style: .init(antialiased: false))
                    child.fill(Path(CGRect(x: 32, y: 0, width: 32, height: 48)),
                        with: .color(Color(.sRGB, red: 0, green: 0, blue: 1)),
                        style: .init(antialiased: false))
                }
                if recorded { recording.recording!.moveContents().draw(in: context) }
                context.finish()
                complete(commands)
                let updates = commands.encoders.flatMap(\.drawFragmentConstantUpdates).compactMap { $0 }
                let kernels = updates.indices.filter { updates[$0].count == 104 }
                XCTAssertFalse(kernels.isEmpty, "Chain \(index) must reach retained task rendering")
                XCTAssertFalse(updates.contains { $0.count == 100 }, "Chain \(index) retained Gaussian must own execution")
                let noise = updates.indices.filter { i in
                    updates[i].count == 36 && updates[i].withUnsafeBytes {
                        $0.loadUnaligned(fromByteOffset: 24, as: UInt32.self) & 4 != 0
                    }
                }
                if [0, 1, 2, 4, 5].contains(chain) {
                    XCTAssertEqual(noise.count, 1, "Chain \(index) must have one dither Image")
                    if let image = noise.last, let kernel = kernels.last {
                        XCTAssertGreaterThan(image, kernel, "The final Image follows every Gaussian")
                    }
                } else { XCTAssertTrue(noise.isEmpty) }
                let pixels = try readGraphicsRGBA8(context.backdrop, device: device, clampsRGBToAlpha: false)
                let staging = try XCTUnwrap(device.makeCPUAccessible(texture: context.backdrop))
                let pointer = try XCTUnwrap(staging.contents())
                let raw = Data(bytes: pointer, count: 64 * 48 * context.backdrop.pixelFormat.bytesPerPixel)
                if header[0] == 8 {
                    let maximum = zip(pixels, expected).map { abs(Int($0) - Int($1)) }.max() ?? 0
                    XCTAssertLessThanOrEqual(maximum, 2, "Chain \(index), recorded \(recorded), maximum \(maximum)")
                } else {
                    XCTAssertEqual(header[0], 16)
                    XCTAssertEqual(context.backdrop.pixelFormat, .rgba16Float)
                    let values: [Double] = context.backdrop.pixelFormat == .rgba16Float
                        ? raw.withUnsafeBytes { Array($0.bindMemory(to: Float16.self)).map(Double.init) }
                        : pixels.map { Double($0) / 255 }
                    let original = expected.withUnsafeBytes { bytes in
                        (0..<(64 * 48 * 4)).map { Double(Float16(bitPattern: UInt16(littleEndian:
                            bytes.loadUnaligned(fromByteOffset: $0 * 2, as: UInt16.self)))) }
                    }
                    let maximum = zip(values, original).map { abs($0 - $1) }.max() ?? 0
                    XCTAssertLessThanOrEqual(maximum, 2.0 / 255.0,
                                            "Half chain \(index), recorded \(recorded), maximum \(maximum)")
                }
                if let folder = ProcessInfo.processInfo.environment["VUI_GAUSSIAN_CHAIN_CAPTURE_DIRECTORY"] {
                    let directory = URL(fileURLWithPath: folder)
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    let name = "\(recorded ? "recorded" : "direct")-\(index)"
                    try Data(pixels).write(to: directory.appendingPathComponent(name + ".rgba"))
                    try raw.write(to: directory.appendingPathComponent(name + ".raw"))
                    let report: [String: Any] = ["format": String(describing: context.backdrop.pixelFormat),
                        "nativeComponentBits": header[0], "payloadLengths": updates.map(\.count),
                        "kernels": kernels, "noise": noise]
                    try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
                        .write(to: directory.appendingPathComponent(name + ".json"))
                }
            }
            XCTAssertEqual(offset, reference.count)
        }
    }

    private func checkGaussianOptions(dithers: Bool) throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: dithers ? "gaussian_dither" : "gaussian_opaque", withExtension: "zst"))
        let output = OutputStream.toMemory()
        guard case .success = decompress(input: InputStream(data: try Data(contentsOf: url)),
                                        output: output, algorithm: .zstd) else {
            return XCTFail("Invalid complete Gaussian reference")
        }
        let reference = Array(try XCTUnwrap(output.property(forKey: .dataWrittenToMemoryStreamKey) as? Data))
        let extent = CGSize(width: 64, height: 48)
        let length = 64 * 48 * 4
        for recorded in [false, true] {
            var index = 0
            for source in 0..<2 {
                for linear in [false, true] {
                    for opaque in [false, true] {
                        let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(device.renderQueue()?.makeCommandBuffer()))
                        commands.captureVertices = true
                        let context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                            viewport: CGRect(origin: .zero, size: extent), contentOffset: .zero,
                            contentScaleFactor: 1, resolution: extent, commandBuffer: commands))
                        context.clear(with: .clear)
                        var recording = recorded ? context.recordingContext(size: extent) : context
                        var options: GraphicsContext.BlurOptions = opaque ? .opaque : []
                        if dithers { options.insert(.dithersResult) }
                        recording.addFilter(.blur(radius: 2, options: options),
                                            options: linear ? .linearColor : [])
                        if source == 0 {
                            recording.fill(Path(CGRect(x: 16, y: 12, width: 32, height: 24)),
                                with: .color(Color(.sRGB, red: 1, green: 0, blue: 0, opacity: 0.5)),
                                style: .init(antialiased: false))
                        } else {
                            recording.drawLayer { child in
                                child.fill(Path(CGRect(x: 0, y: 0, width: 32, height: 48)),
                                    with: .color(Color(.sRGB, red: 1, green: 0, blue: 0, opacity: 0.25)),
                                    style: .init(antialiased: false))
                                child.fill(Path(CGRect(x: 32, y: 0, width: 32, height: 48)),
                                    with: .color(Color(.sRGB, red: 0, green: 0, blue: 1)),
                                    style: .init(antialiased: false))
                            }
                        }
                        if recorded {
                            let root = try XCTUnwrap(recording.recording?.builder.contents?.rootLayer)
                            let style = root.singleItem?.style as? RBDisplayList.FilterStyle<RBFilter.GaussianBlur>
                            XCTAssertEqual(style?.canPreparePrimitiveLayerFilter, true,
                                           "Case \(index) must admit the typed Gaussian receiver")
                            recording.recording!.moveContents().draw(in: context)
                        }
                        context.finish()
                        complete(commands)
                        let updates = commands.encoders.flatMap(\.drawFragmentConstantUpdates).compactMap { $0 }
                        let imageOptions = updates.last(where: { $0.count == 36 }).map {
                            $0.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 24, as: UInt32.self) }
                        }
                        let blurOptions = updates.filter { $0.count == 100 }.map {
                            $0.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 84, as: UInt32.self) }
                        }
                        if recorded || dithers {
                            XCTAssertNotNil(imageOptions, "Case \(index) must submit the final Image payload")
                            if let flags = imageOptions { XCTAssertEqual(flags & 4, dithers ? 4 : 0) }
                        }
                        if dithers {
                            XCTAssertTrue(blurOptions.allSatisfy { $0 & 4 == 0 },
                                          "Dither must reach the Image after blur storage")
                        }
                        let pixels = try readGraphicsRGBA8(context.backdrop, device: device, clampsRGBToAlpha: false)
                        XCTAssertEqual(pixels.count, length)
                        let expected = reference[(index * length)..<((index + 1) * length)]
                        let maximum = zip(pixels, expected).map { abs(Int($0) - Int($1)) }.max() ?? 0
                        XCTAssertLessThanOrEqual(maximum, 2, "Case \(index), maximum \(maximum)")
                        if source == 0 {
                            for y in 0..<48 {
                                for x in 0..<64 where x < 10 || x >= 54 || y < 6 || y >= 42 {
                                    let start = (y * 64 + x) * 4
                                    XCTAssertTrue(pixels[start..<(start + 4)].allSatisfy { $0 == 0 },
                                                  "Case \(index) padding \(x),\(y)")
                                }
                            }
                        }
                        if let folder = ProcessInfo.processInfo.environment[dithers
                            ? "VUI_GAUSSIAN_DITHER_CAPTURE_DIRECTORY" : "VUI_GAUSSIAN_OPAQUE_CAPTURE_DIRECTORY"] {
                            let directory = URL(fileURLWithPath: folder)
                            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                            try Data(pixels).write(to: directory.appendingPathComponent("\(recorded ? "recorded" : "direct")-\(index).rgba"))
                            let report: [String: Any] = ["imagePayloads": updates.filter { $0.count == 36 }.map {
                                Array($0).map { Int($0) }
                            }, "targets": commands.descriptors.map { descriptor in
                                descriptor.colorAttachments.map { attachment in
                                    [attachment.renderTarget?.width ?? 0, attachment.renderTarget?.height ?? 0]
                                }
                            }]
                            try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
                                .write(to: directory.appendingPathComponent("\(recorded ? "recorded" : "direct")-\(index).json"))
                        }
                        index += 1
                    }
                }
            }
            XCTAssertEqual(reference.count, length * index)
        }
    }

    func testPreparedLinearGaussianReopensSharedViewForOpaqueAndFractionalSources() throws {
        let referenceURL = try XCTUnwrap(Bundle.module.url(forResource: "linear_filter_pass", withExtension: "zst"))
        let output = OutputStream.toMemory()
        guard case .success = decompress(input: InputStream(data: try Data(contentsOf: referenceURL)),
                                        output: output, algorithm: .zstd) else {
            return XCTFail("Invalid complete linear-filter reference")
        }
        let reference = Array(try XCTUnwrap(output.property(forKey: .dataWrittenToMemoryStreamKey) as? Data))
        let count = 1025
        let extent = CGSize(width: count + 16, height: 32)
        let length = Int(extent.width * extent.height) * 4
        for (variant, name) in ["frame_owner_color.frag", "frame_owner_color_half.frag"].enumerated() {
            let shaderURL = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: "spv"))
            let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(device.renderQueue()?.makeCommandBuffer()))
            let context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                viewport: CGRect(origin: .zero, size: extent), contentOffset: .zero,
                contentScaleFactor: 1, resolution: extent, commandBuffer: commands))
            context.clear(with: .clear)
            let recording = context.recordingContext(size: extent)
            recording.drawLayer { child in
                child.addFilter(.blur(radius: 2), options: .linearColor)
                let library = ShaderLibrary(url: shaderURL)
                for column in 0..<count {
                    let shader = Shader(function: ShaderFunction(library: library, name: "frame_owner_color"),
                                        arguments: [.float(Float(column & 1))])
                    child.fill(Path(CGRect(x: column + 8, y: 10, width: 1, height: 12)),
                               with: .shader(shader), style: .init(antialiased: false))
                }
            }
            recording.fill(Path(CGRect(x: 2, y: 2, width: 2, height: 2)),
                           with: .color(Color(.sRGB, red: 0, green: 1, blue: 0, opacity: 1)),
                           style: .init(antialiased: false))
            recording.recording!.moveContents().draw(in: context)
            context.finish()
            let frame = context.drawingBackend.renderFrame
            XCTAssertTrue(frame.encodesAsynchronously)
            XCTAssertTrue(commands.encoders.allSatisfy(\.isCompleted))
            XCTAssertTrue(commands.descriptors.contains { descriptor in
                descriptor.colorAttachments.first?.renderTarget?.pixelFormat == .rgba8Unorm_srgb ||
                    descriptor.colorAttachments.first?.renderTarget?.pixelFormat == .bgra8Unorm_srgb
            }, "The prepared filter must use its shared view and scratch passes")
            complete(commands)
            let pixels = try readGraphicsRGBA8(context.backdrop, device: device, clampsRGBToAlpha: false)
            XCTAssertEqual(pixels.count, length)
            for build in 0..<2 {
                let start = (variant * 2 + build) * length
                let original = reference[start..<(start + length)]
                let maximum = zip(pixels, original).map { abs(Int($0) - Int($1)) }.max() ?? 0
                XCTAssertLessThanOrEqual(maximum, 2, "Source \(variant), native build \(build), max \(maximum)")
            }
            for row in [0, 1, 30, 31] {
                let start = row * (count + 16) * 4
                XCTAssertTrue(pixels[start..<(start + (count + 16) * 4)].allSatisfy { $0 == 0 })
            }
            if let folder = ProcessInfo.processInfo.environment["VUI_LINEAR_FILTER_CAPTURE_DIRECTORY"] {
                let directory = URL(fileURLWithPath: folder)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try Data(pixels).write(to: directory.appendingPathComponent("linear-filter-\(variant).rgba"))
            }
        }
        XCTAssertEqual(reference.count, length * 4)
    }

    @MainActor
    func testCanvasColorModesPreservePreparedGaussianAndParentReceiving() async throws {
        try await withCallbackDevice {
            func reference(_ name: String) throws -> [UInt8] {
                let url = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: "zst"))
                let output = OutputStream.toMemory()
                guard case .success = decompress(input: InputStream(data: try Data(contentsOf: url)),
                                                output: output, algorithm: .zstd) else {
                    XCTFail("Invalid complete Gaussian reference")
                    return []
                }
                return Array(try XCTUnwrap(output.property(forKey: .dataWrittenToMemoryStreamKey) as? Data))
            }
            let linearReference = try reference("linear_filter_pass")
            let ordinaryReference = try reference("frame_group_async")
            let shaderURL = try XCTUnwrap(Bundle.module.url(forResource: "frame_owner_color.frag", withExtension: "spv"))
            let count = 1025
            let extent = CGSize(width: count + 16, height: 32)
            let length = Int(extent.width * extent.height) * 4
            guard linearReference.count == length * 4, ordinaryReference.count >= length * 2 else {
                return XCTFail("Incomplete Gaussian reference bodies")
            }
            let cases: [(ColorRenderingMode, Bool)] = [
                (.nonLinear, true), (.linear, false), (.linear, true),
                (.extendedLinear, false), (.extendedLinear, true)]
            for (index, input) in cases.enumerated() {
                let (mode, linearFilter) = input
                let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(device.renderQueue()?.makeCommandBuffer()))
                let receiver = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                    viewport: CGRect(origin: .zero, size: extent), contentOffset: .zero,
                    contentScaleFactor: 1, resolution: extent, commandBuffer: commands))
                receiver.clear(with: .clear)
                let initialEncoders = commands.encoders.count
                var callbacks = 0
                let canvas = Canvas(colorMode: mode) { recording, proposedSize in
                    callbacks += 1
                    XCTAssertEqual(proposedSize, extent)
                    XCTAssertNil(recording.storage.backend)
                    recording.drawLayer { child in
                        child.addFilter(.blur(radius: 2), options: linearFilter ? .linearColor : [])
                        let library = ShaderLibrary(url: shaderURL)
                        for column in 0..<count {
                            let shader = Shader(function: ShaderFunction(library: library, name: "frame_owner_color"),
                                                arguments: [.float(Float(column & 1))])
                            child.fill(Path(CGRect(x: column + 8, y: 10, width: 1, height: 12)),
                                       with: .shader(shader), style: .init(antialiased: false))
                        }
                    }
                    recording.fill(Path(CGRect(x: 2, y: 2, width: 2, height: 2)),
                        with: .color(Color(.sRGB, red: 0, green: 1, blue: 0, opacity: 1)),
                        style: .init(antialiased: false))
                }
                let rendererHost = TestViewRendererHost()
                let host = ViewGraph(rootViewType: type(of: canvas), content: canvas,
                    rendererHost: rendererHost, features: [FrameCanvasProfile()])
                host.setSize(extent)
                host.instantiateIfNeeded()
                try host.data.withCurrent {
                    host.data.rootSubgraph.update()
                    let list = try XCTUnwrap(host.rootDisplayList).value
                    XCTAssertEqual(callbacks, 1)
                    XCTAssertEqual(commands.encoders.count, initialEncoders)
                    DisplayList.GraphicsRenderer().render(list: list, at: .zero, in: receiver)
                }
                receiver.finish()
                XCTAssertTrue(receiver.drawingBackend.renderFrame.encodesAsynchronously)
                XCTAssertTrue(commands.encoders.allSatisfy(\.isCompleted))
                let usesView = commands.descriptors.contains { descriptor in
                    [.rgba8Unorm_srgb, .bgra8Unorm_srgb].contains(
                        descriptor.colorAttachments.first?.renderTarget?.pixelFormat ?? .invalid)
                }
                XCTAssertEqual(usesView, linearFilter, "Canvas case \(index)")
                complete(commands)
                let pixels = try readGraphicsRGBA8(receiver.backdrop, device: device, clampsRGBToAlpha: false)
                XCTAssertEqual(pixels.count, length)
                for build in 0..<2 {
                    let source = linearFilter ? linearReference : ordinaryReference
                    let start = linearFilter ? build * length : source.count - (2 - build) * length
                    let original = source[start..<(start + length)]
                    let maximum = zip(pixels, original).map { abs(Int($0) - Int($1)) }.max() ?? 0
                    XCTAssertLessThanOrEqual(maximum, 2, "Canvas case \(index), native build \(build), max \(maximum)")
                }
                for row in [0, 1, 30, 31] {
                    let start = row * (count + 16) * 4
                    XCTAssertTrue(pixels[start..<(start + (count + 16) * 4)].allSatisfy { $0 == 0 })
                }
                if let folder = ProcessInfo.processInfo.environment["VUI_CANVAS_COLOR_CAPTURE_DIRECTORY"] {
                    let directory = URL(fileURLWithPath: folder)
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    try Data(pixels).write(to: directory.appendingPathComponent("canvas-\(index).rgba"))
                }
                withExtendedLifetime(host) {}
            }
        }
    }

    private final class CustomSourceLifetime {
        weak var source: RBCustomShader.Library?
    }

    func testOneCustomFillSharesBindingsAcrossTheThresholdSplit() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "frame_owner_color.frag", withExtension: "spv"))
        let library = ShaderLibrary(url: url)
        let closure = Shader(function: ShaderFunction(library: library, name: "frame_owner_color"),
                             arguments: [.float(0.25)]).makeRBShader(in: EnvironmentValues()).closure
        let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(device.renderQueue()?.makeCommandBuffer()))
        commands.captureVertices = true
        let context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
            viewport: CGRect(origin: .zero, size: size), contentOffset: .zero,
            contentScaleFactor: 1, resolution: size, commandBuffer: commands))
        let frame = context.drawingBackend.renderFrame
        let pass = try XCTUnwrap(RBRenderPass(frame: frame, commandBuffer: commands,
            backdrop: context.renderTargets.backdrop, viewport: context.viewport,
            deviceResources: context.deviceResources, uploadBufferArena: context.uploadBufferArena,
            initialState: .clear))
        for _ in 0..<1023 {
            pass.draw(.init(bounds: .zero, state: .zero, scissor: nil,
                            indexBufferID: 0, read: 0, write: 0, encode: { _ in }))
        }
        let vertices: [_Vertex] = [
            .init(position: (-1, 1), texcoord: (0, 0), color: (1, 1, 1, 1)),
            .init(position: (1, 1), texcoord: (1, 0), color: (1, 1, 1, 1)),
            .init(position: (1, -1), texcoord: (1, 1), color: (1, 1, 1, 1)),
            .init(position: (-1, -1), texcoord: (0, 1), color: (1, 1, 1, 1))]
        // This direct Custom entry uses triangle topology, unlike the Shape
        // primitive's strip pipeline. Supply a complete two-triangle quad.
        let indices: [UInt16] = [0, 1, 2, 0, 2, 3]
        let indexBuffer = try XCTUnwrap(device.device.makeBuffer(length: indices.count * 2,
            storageMode: .shared, cpuCacheMode: .writeCombined))
        let resource = try XCTUnwrap(RBBuffer(buffer: indexBuffer))
        indices.withUnsafeBytes { resource.contents.copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
        indexBuffer.flush()
        let index = (region: RBBufferRegion(resource: resource, offset: 0, size: indices.count * 2),
                     count: indices.count)
        XCTAssertTrue(frame.recordCustomShader(.init(
            target: .task(pass),
            deviceResources: context.deviceResources,
            uploadBufferArena: context.uploadBufferArena,
            paint: .init(
                closure: closure,
                dithersColor: false,
                usage: .shapeStyle,
                preparedImages: []),
            geometry: .init(
                boundingRect: context.viewport,
                vertices: vertices,
                drawingContext: .init(vectors: Array(repeating: .zero, count: 8)),
                primitiveIndexDraws: [index, index]),
            sourceTexture: nil,
            stencil: .ignore,
            blendState: .opaque)).handled)
        XCTAssertTrue(frame.encodesAsynchronously)
        XCTAssertEqual(pass.queue?.operations.count, 1)
        pass.finish()
        frame.endEncoding()
        let bindings = commands.encoders.flatMap(\.drawBindings)
        XCTAssertEqual(bindings.count, 2)
        XCTAssertEqual(bindings.first, bindings.last)
        complete(commands)
        let pixels = try readGraphicsRGBA8(context.backdrop, device: device)
        XCTAssertEqual(pixels, (0..<Int(size.width * size.height)).flatMap { _ in [64, 64, 128, 255] })
        if let directory = ProcessInfo.processInfo.environment["VUI_FRAME_ASYNC_CAPTURE_DIRECTORY"] {
            try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
            try Data(pixels).write(to: URL(fileURLWithPath: directory).appendingPathComponent("custom-split.rgba"))
        }
        withExtendedLifetime((closure, library)) {}
    }

    @inline(never)
    private func consumeCustomContents(_ contents: inout RBMovedDisplayListContents?, in context: GraphicsContext) {
        let owned = contents!
        contents = nil
        owned.draw(in: context)
    }

    @inline(never)
    private func recordCustomStrips(in context: GraphicsContext, count: Int, url: URL,
                                    lifetime: CustomSourceLifetime) -> RBMovedDisplayListContents {
        // End the frontend/Shared paint scope just as the original Canvas
        // callback returns. Only the published Contents leave this function.
        let recorder = context.recordingContext(size: CGSize(width: count + 8, height: 20))
        let library = ShaderLibrary(url: url)
        lifetime.source = library.rbLibrary.library
        for column in 0..<count {
            let shader = Shader(function: ShaderFunction(library: library, name: "frame_owner_color"),
                                arguments: [.float(Float(column & 1))])
            recorder.fill(Path(CGRect(x: column + 4, y: 4, width: 1, height: 12)),
                          with: .shader(shader), style: .init(antialiased: false))
        }
        return recorder.recording!.moveContents()
    }

    func testEmptyQueuedPassStillClearsItsAttachment() throws {
        let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(device.renderQueue()?.makeCommandBuffer()))
        let context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
            viewport: CGRect(origin: .zero, size: size), contentOffset: .zero,
            contentScaleFactor: 1, resolution: size, commandBuffer: commands))
        context.clear(with: .red)
        XCTAssertEqual(commands.encoders.count, 1)
        let pass = try XCTUnwrap(RBRenderPass(frame: context.drawingBackend.renderFrame,
            commandBuffer: commands, backdrop: context.renderTargets.backdrop, viewport: context.viewport,
            deviceResources: context.deviceResources, uploadBufferArena: context.uploadBufferArena,
            initialState: .clear))
        XCTAssertEqual(commands.encoders.count, 1)
        pass.finish()
        XCTAssertEqual(commands.encoders.count, 2)
        XCTAssertTrue(commands.encoders.allSatisfy(\.isCompleted))
        complete(commands)
        XCTAssertEqual(try readGraphicsRGBA8(context.renderTargets.backdrop, device: device),
                       [UInt8](repeating: 0, count: Int(size.width * size.height) * 4))
    }

    func testRecordedScissorOmitsOnlyTheFullAttachmentAndPreservesGPUClipping() throws {
        let regions = [CGRect(origin: .zero, size: size),
                       CGRect(x: 3, y: 4, width: 12, height: 10),
                       CGRect(x: 0, y: 0, width: 12, height: 10)]
        for (index, region) in regions.enumerated() {
            let context = try context()
            let commands = try XCTUnwrap(context.drawingBackend.renderFrame.commandBuffer)
            let pass = try XCTUnwrap(RBRenderPass(frame: context.drawingBackend.renderFrame,
                commandBuffer: commands, backdrop: context.backdrop, viewport: context.viewport,
                deviceResources: context.deviceResources, uploadBufferArena: context.uploadBufferArena,
                initialState: .clear))
            pass.bounds = RBBounds(RBRect(region))
            let vertices = [SIMD2<Float>(-1, 1), SIMD2(1, 1), SIMD2(1, -1), SIMD2(-1, -1)].map {
                _Vertex(position: ($0.x, $0.y), texcoord: (0, 0), color: (1, 1, 1, 1))
            }
            XCTAssertTrue(pass.append(shader: .passPlane, vertices: vertices, blend: .opaque,
                constants: withUnsafeBytes(of: SIMD4<Float>(repeating: 1)) { Data($0) },
                state: SIMD2(2, 0), bounds: context.viewport, scissor: pass.scissor, read: 0, write: 2))
            let operation = try XCTUnwrap(pass.queue?.operations.first)
            if index == 0 {
                XCTAssertNil(operation.scissor)
            } else {
                XCTAssertEqual(operation.scissor, SIMD4(UInt32(region.minX), UInt32(region.minY),
                                                        UInt32(region.width), UInt32(region.height)))
            }
            pass.finish()
            complete(commands)
            let pixels = try readGraphicsRGBA8(context.backdrop, device: device)
            let expected = (0..<Int(size.height)).flatMap { y in
                (0..<Int(size.width)).flatMap { x in
                    [UInt8](repeating: region.contains(CGPoint(x: Double(x) + 0.5, y: Double(y) + 0.5)) ? 255 : 0,
                            count: 4)
                }
            }
            XCTAssertEqual(pixels, expected, "region \(region)")
        }
    }

    func testOrdinaryDrawUsesCapturedBufferTableAcrossLaterGrowth() throws {
        let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(device.renderQueue()?.makeCommandBuffer()))
        commands.captureVertices = true
        let context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
            viewport: CGRect(origin: .zero, size: size), contentOffset: .zero,
            contentScaleFactor: 1, resolution: size, commandBuffer: commands))
        let frame = context.drawingBackend.renderFrame
        let unrelated = try XCTUnwrap(device.device.makeBuffer(length: 64, storageMode: .shared,
                                                                cpuCacheMode: .defaultCache))
        _ = frame.bufferID(try XCTUnwrap(RBBuffer(buffer: unrelated)))
        let pass = try XCTUnwrap(RBRenderPass(frame: frame, commandBuffer: commands,
            backdrop: context.backdrop, viewport: context.viewport,
            deviceResources: context.deviceResources, uploadBufferArena: context.uploadBufferArena,
            initialState: .clear))
        XCTAssertTrue(pass.fill(SIMD4(0, 1, 0, 1), bounds: RBBounds(RBRect(context.viewport))))
        let queue = try XCTUnwrap(pass.queue)
        let vertexID = try XCTUnwrap(queue.operations.first?.bufferIDs.first)
        let indexID = try XCTUnwrap(queue.operations.first?.indexBufferID)
        XCTAssertEqual(indexID, 3, "The index buffer uses its actual table position")
        let snapshot = frame.bufferSnapshot
        let vertex = try XCTUnwrap(snapshot[Int(vertexID)]).takeUnretainedValue()
        XCTAssertTrue(snapshot[Int(indexID)]!.takeUnretainedValue() === frame.device.indexBuffer)
        if pass.depthFormat.isDepthFormat {
            let stored = vertex.contents.assumingMemoryBound(to: _ProjectiveVertex.self)
            XCTAssertEqual((0..<4).map { stored[$0].position.0 }, [-1, 1, 1, -1])
            XCTAssertEqual((0..<4).map { stored[$0].position.1 }, [1, 1, -1, -1])
            XCTAssertEqual((0..<4).map { stored[$0].position.2 }, Array(repeating: 0x1p-32, count: 4))
            XCTAssertEqual((0..<4).map { stored[$0].position.3 }, Array(repeating: 1, count: 4))
        } else {
            let stored = vertex.contents.assumingMemoryBound(to: _Vertex.self)
            XCTAssertEqual((0..<4).map { stored[$0].position.0 }, [-1, 1, 1, -1])
            XCTAssertEqual((0..<4).map { stored[$0].position.1 }, [1, 1, -1, -1])
        }
        var received = false
        queue.operations.append(.init(bounds: .zero, state: .zero, scissor: nil,
            indexBufferID: 0, bufferIDs: [], read: 0, write: 0, encode: { state in
                received = true
                XCTAssertEqual(state.buffers?.count, snapshot.count)
                XCTAssertTrue(state.buffer(at: vertexID) === vertex)
                XCTAssertTrue(state.buffer(at: indexID) === frame.device.indexBuffer)
                XCTAssertNil(state.buffer(at: 0))
                XCTAssertGreaterThan(frame.bufferSnapshot.count, snapshot.count)
            }))
        // Encoder creation follows snapshot capture. Grow the table here so the
        // actual draw must still receive its earlier allocation/count pair.
        commands.onCreateRenderEncoder = { [unowned frame] in
            for _ in 0..<32 {
                guard let gpu = commands.device.makeBuffer(length: 64, storageMode: .shared,
                                                           cpuCacheMode: .defaultCache),
                      let buffer = RBBuffer(buffer: gpu) else {
                    XCTFail("Expected a mapped test buffer")
                    return
                }
                _ = frame.bufferID(buffer)
            }
        }
        pass.finish()
        commands.onCreateRenderEncoder = nil
        XCTAssertTrue(received)
        XCTAssertEqual(commands.encoders.last?.indexDraws, [[1, 0, 2, 3]])
        XCTAssertEqual(commands.encoders.last?.indexBindings.first?.buffer,
                       ObjectIdentifier(frame.device.indexBuffer!.buffer))
        XCTAssertEqual(commands.encoders.last?.indexBindings.first?.offset, 256)
        complete(commands)
        let pixels = try readGraphicsRGBA8(context.backdrop, device: device)
        XCTAssertEqual(pixels, (0..<Int(size.width * size.height)).flatMap { _ in [0, 255, 0, 255] })
    }

    func testPlanePaintRemainsIndependentOfVertexColors() async throws {
        let paints: [SIMD4<Float>] = [SIMD4(-65504, -65504, -65504, 1),
                                      SIMD4(65504, 65504, 65504, 1),
                                      SIMD4(0.25, 0, 0, 0.25)]
        for paint in paints {
            let context = try context()
            XCTAssertTrue(context.preserveExtendedColor())
            XCTAssertEqual(context.backdrop.pixelFormat, .rgba16Float)
            let commands = try XCTUnwrap(context.drawingBackend.renderFrame.commandBuffer)
            let pass = try XCTUnwrap(RBRenderPass(frame: context.drawingBackend.renderFrame,
                commandBuffer: commands, backdrop: context.backdrop, viewport: context.viewport,
                deviceResources: context.deviceResources, uploadBufferArena: context.uploadBufferArena,
                initialState: .clear))
            // The geometry's unrelated varying must not supply a uniform paint.
            let vertices = [SIMD2<Float>(-1, 1), SIMD2(1, 1), SIMD2(1, -1), SIMD2(-1, -1)].map {
                _Vertex(position: ($0.x, $0.y), texcoord: (0, 0), color: (0, 0, 0, 0))
            }
            XCTAssertTrue(pass.append(shader: .passPlane, vertices: vertices, blend: .opaque,
                constants: withUnsafeBytes(of: paint) { Data($0) },
                state: SIMD2(2, pass.blendStateBits(opaque: true)), bounds: context.viewport,
                scissor: nil, read: 0, write: 2))
            pass.finish()
            complete(commands)
            let staging = try XCTUnwrap(device.makeCPUAccessible(texture: context.backdrop))
            let bytes = try XCTUnwrap(staging.contents()).assumingMemoryBound(to: UInt16.self)
            let expected = SIMD4<Float16>(paint)
            for pixel in 0..<Int(size.width * size.height) {
                XCTAssertEqual((0..<4).map { bytes[pixel * 4 + $0] },
                               (0..<4).map { expected[$0].bitPattern }, "pixel \(pixel)")
            }
        }
        // A nested scope must preserve this test's already live Device.
        let nestedServices = await GraphicsTestDeviceServiceScope()
        try await nestedServices.finish()
        let afterCollection = try context()
        afterCollection.finish()
        complete(afterCollection.commandBuffer)
        XCTAssertEqual(try readGraphicsRGBA8(afterCollection.backdrop, device: device),
                       [UInt8](repeating: 0, count: Int(size.width * size.height) * 4))
    }

    func testOneToOneCompositionPreservesHalfTexelsAndRestoresScaledSampling() throws {
        let width = 64
        let height = 48
        let viewport = CGRect(x: 0, y: 0, width: width, height: height)
        let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
        let context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
            viewport: viewport, contentOffset: .zero, contentScaleFactor: 2,
            resolution: viewport.size, commandBuffer: commands))
        var words = [UInt16](repeating: 0, count: width * height * 4)
        let paint = [Float16(-65504), -65504, -65504, 1].map(\.bitPattern)
        for y in 0..<16 {
            for x in 0..<16 {
                words.replaceSubrange((y * width + x) * 4..<(y * width + x + 1) * 4, with: paint)
            }
        }
        let sourceData = words.withUnsafeBytes { Data($0) }
        let source = try XCTUnwrap(device.device.makeTexture(descriptor: .init(textureType: .type2D,
            pixelFormat: .rgba16Float, width: width, height: height, usage: [.sampled, .copyDestination])))
        let backdrop = try XCTUnwrap(device.device.makeTexture(descriptor: .init(textureType: .type2D,
            pixelFormat: .rgba16Float, width: width, height: height, usage: [.sampled, .copyDestination])))
        let upload = try XCTUnwrap(commands.makeCopyCommandEncoder())
        var uploads: [GPUBuffer] = []
        for (texture, data) in [(source, sourceData), (backdrop, Data(count: sourceData.count))] {
            let buffer = try XCTUnwrap(device.device.makeBuffer(length: data.count,
                storageMode: .shared, cpuCacheMode: .defaultCache))
            let pointer = try XCTUnwrap(buffer.contents())
            data.withUnsafeBytes { pointer.copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
            buffer.flush()
            upload.copy(from: buffer, sourceOffset: .init(offset: 0, imageWidth: width, imageHeight: height),
                to: texture, destinationOffset: .init(layer: 0, level: 0, x: 0, y: 0, z: 0),
                size: .init(width: width, height: height, depth: 1))
            uploads.append(buffer)
        }
        upload.endEncoding()
        func composite(_ textureFrame: CGRect) throws -> Texture {
            let target = try XCTUnwrap(device.device.makeTexture(descriptor: .init(textureType: .type2D,
                pixelFormat: .rgba16Float, width: width, height: height, usage: [.renderTarget, .copySource])))
            let pass = try XCTUnwrap(context.beginRenderPass(viewport: viewport, renderTarget: target,
                loadAction: .dontCare, clearColor: .clear, useStencil: false, useMSAA: false))
            XCTAssertTrue(context.drawingBackend.encodeBlendTexturesCommand(renderPass: pass,
                source: source, backdrop: backdrop, textureFrame: textureFrame,
                shader: .blendNormalExtended, color: BackendColor.white.float4))
            pass.end()
            return target
        }
        let scaledFrame = CGRect(x: 0, y: 0, width: width / 2, height: height / 2)
        let scaledBefore = try composite(scaledFrame)
        let identity = try composite(viewport)
        let scaledAfter = try composite(scaledFrame)
        context.finish()
        complete(commands)
        func read(_ texture: Texture) throws -> Data {
            let buffer = try XCTUnwrap(device.makeCPUAccessible(texture: texture))
            return Data(bytes: try XCTUnwrap(buffer.contents()), count: sourceData.count)
        }
        XCTAssertEqual(try read(identity), sourceData, "Identity source-over must preserve every original Half word")
        let scaled = try read(scaledBefore)
        XCTAssertEqual(try read(scaledAfter), scaled)
        let boundaryAlpha = scaled.withUnsafeBytes { Float16(bitPattern: $0.load(fromByteOffset: (31 * 4 + 3) * 2, as: UInt16.self)) }
        XCTAssertGreaterThan(boundaryAlpha, 0)
        XCTAssertLessThan(boundaryAlpha, 1)
        withExtendedLifetime(uploads) {}
    }

    func testRingAndInteriorRecordSeparateDrawsWithSharedOperands() throws {
        let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(device.renderQueue()?.makeCommandBuffer()))
        commands.captureVertices = true
        let context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
            viewport: CGRect(origin: .zero, size: size), contentOffset: .zero,
            contentScaleFactor: 1, resolution: size, commandBuffer: commands))
        let frame = context.drawingBackend.renderFrame
        let pass = try XCTUnwrap(RBRenderPass(frame: frame, commandBuffer: commands,
            backdrop: context.backdrop, viewport: context.viewport,
            deviceResources: context.deviceResources, uploadBufferArena: context.uploadBufferArena,
            initialState: .clear))
        let positions: [Float2] = [
            (-1, 1), (1, 1), (1, -1), (-1, -1),
            (-0.5, 0.5), (0.5, 0.5), (0.5, -0.5), (-0.5, -0.5)
        ]
        let vertices = positions.map { _Vertex(position: $0, texcoord: (0, 0), color: (0, 1, 0, 1)) }
        XCTAssertTrue(pass.append(shader: .passPlane, vertices: vertices, blend: .opaque,
            constants: withUnsafeBytes(of: SIMD4<Float>(0, 1, 0, 1)) { Data($0) },
            state: SIMD2(2, pass.blendStateBits(opaque: true)), bounds: context.viewport,
            scissor: nil, read: 0, write: 2,
            indexDraws: frame.device.primitiveIndexDraws(hasInnerMesh: true)))
        let operations = try XCTUnwrap(pass.queue).operations
        XCTAssertEqual(operations.count, 2)
        XCTAssertEqual(operations.first?.bufferIDs, operations.last?.bufferIDs)
        XCTAssertEqual(operations.first?.indexBufferID, operations.last?.indexBufferID)
        XCTAssertTrue(commands.encoders.isEmpty)
        pass.finish()
        XCTAssertEqual(commands.encoders.last?.indexBindings.map(\.offset), [384, 404])
        XCTAssertEqual(commands.encoders.last?.indexDraws,
                       [[4, 0, 5, 1, 6, 2, 7, 3, 4, 0], [5, 4, 6, 7]])
        complete(commands)
        XCTAssertEqual(try readGraphicsRGBA8(context.backdrop, device: device),
                       (0..<Int(size.width * size.height)).flatMap { _ in [0, 255, 0, 255] })
    }

    func testCustomFillRegistersOnlySuccessfulArgumentsAndSharesPreparedDrawOperands() throws {
        let name = "custom_shading_variable_float"
        let bundleName = Bundle.module.bundleURL.lastPathComponent.replacingOccurrences(of: "VUITests", with: "VUI")
        let bundle = try XCTUnwrap(Bundle(url: Bundle.module.bundleURL.deletingLastPathComponent()
            .appendingPathComponent(bundleName)))
        let url = try XCTUnwrap(bundle.url(forResource: name + ".frag", withExtension: "spv", subdirectory: "SPIRV"))
        let source = ShaderLibrary(url: url)
        let function = ShaderFunction(library: source, name: name)
        let owner = RBDevice(device: device.device)
        weak var preparedFunction: RBFunction?
        var validPixels: [[UInt8]] = []
        let extent = CGSize(width: 128, height: 96)
        for valid in [true, false, true] {
            let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(device.renderQueue()?.makeCommandBuffer()))
            commands.captureVertices = true
            let frame = RBRenderFrame(device: owner.rbDevice, commandBuffer: commands)
            let context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                viewport: CGRect(origin: .zero, size: extent), contentOffset: .zero,
                contentScaleFactor: 1, resolution: extent, commandBuffer: commands, renderFrame: frame))
            context.clear(with: .clear)
            let path = UnevenRoundedRectangle(topLeadingRadius: 2, bottomLeadingRadius: 3,
                bottomTrailingRadius: 4, topTrailingRadius: 1, style: .circular)
                .path(in: CGRect(x: 1, y: 1, width: 126, height: 94))
            let shader = Shader(function: function, arguments: valid ? [.floatArray([0.25, 0.5, 0.75])] : [.float2(1, 2)])
            context.fill(path, with: .shader(shader))
            context.finish()
            let customEncoders = commands.encoders.filter { $0.drawBindings.contains { $0[2] != nil } }
            let draws = customEncoders.flatMap(\.indexBindings)
            if valid {
                XCTAssertEqual(frame.functionSnapshot.count, 2)
                let received = try XCTUnwrap(frame.functionSnapshot[1]).takeUnretainedValue()
                if let preparedFunction { XCTAssertTrue(received === preparedFunction) }
                else { preparedFunction = received }
                XCTAssertEqual(received.index, 1)
                XCTAssertEqual(received.frameID, frame.frameID)
                XCTAssertEqual(draws.map(\.offset), [384, 404])
                XCTAssertEqual(draws.map(\.instances), [1, 1])
                XCTAssertTrue(draws.allSatisfy { $0.buffer == ObjectIdentifier(frame.device.indexBuffer!.buffer) })
                let bindings = try XCTUnwrap(customEncoders.first).drawBindings
                XCTAssertEqual(bindings.count, 2)
                XCTAssertNotNil(bindings[0][2], "Pointer arguments must reach the storage-buffer descriptor set")
                XCTAssertEqual(bindings[0], bindings[1], "Both draws consume one fill's prepared bindings")
            } else {
                XCTAssertEqual(frame.functionSnapshot.count, 1)
                XCTAssertTrue(draws.isEmpty)
            }
            complete(commands)
            let pixels = try readGraphicsRGBA8(context.backdrop, device: device)
            if valid {
                XCTAssertTrue(pixels.contains { $0 != 0 })
                validPixels.append(pixels)
            } else { XCTAssertEqual(pixels, [UInt8](repeating: 0, count: Int(extent.width * extent.height) * 4)) }
        }
        XCTAssertEqual(validPixels.count, 2)
        XCTAssertEqual(validPixels.first, validPixels.last)
        withExtendedLifetime((source, function, owner)) {}
    }

    func testImagePreparationFailureKeepsFirstInfoAndSkipsFrameRegistration() throws {
        // Preserve portable resource-failure precedence while moving preparation.
        let context = try context()
        let name = "custom_image"
        let bundleName = Bundle.module.bundleURL.lastPathComponent.replacingOccurrences(of: "VUITests", with: "VUI")
        let bundle = try XCTUnwrap(Bundle(url: Bundle.module.bundleURL.deletingLastPathComponent()
            .appendingPathComponent(bundleName)))
        let url = try XCTUnwrap(bundle.url(forResource: name + ".frag", withExtension: "spv", subdirectory: "SPIRV"))
        let shader = RBShader(function: ShaderFunction(library: ShaderLibrary(url: url), name: name), options: [])
        let image = ImageTexture(context.backdrop)
        var value = RBCustomShader.Value()
        value.type = .image
        value.image = image
        value.count = 1
        shader.setArgument(value, at: 0)
        image.purgeResources(reason: .appTermination)
        let frame = context.drawingBackend.renderFrame
        let vertices = [(-1 as Float, -1 as Float), (-1, 1), (1, -1), (1, -1), (-1, 1), (1, 1)]
            .map { _Vertex(position: $0, texcoord: (0, 0), color: (1, 1, 1, 1)) }
        func encode() throws -> RenderBackend.CustomShaderResult {
            let images = context.drawingBackend.prepareCustomImages(shader.closure)
            let pass = try XCTUnwrap(context.beginRenderPass(enableStencil: false, enableMSAA: false))
            defer { pass.end() }
            return context.drawingBackend.encodeCustomShaderCommand(renderPass: pass, closure: shader.closure,
                preparedImages: images,
                options: [], usage: .shapeStyle, boundingRect: context.viewport, sourceTexture: nil,
                stencil: .ignore, vertices: vertices, blendState: .opaque)
        }
        XCTAssertEqual(try encode(), .failed)
        let library = try XCTUnwrap(frame.device.queue.sync {
            frame.device.functionLibraries[shader.library.library.identifier]?.library
        })
        let function = try XCTUnwrap(library.functions.values.first)
        XCTAssertEqual(function.info.params.first?.type, .texture)
        XCTAssertNil(function.backend)
        XCTAssertEqual(frame.functionSnapshot.count, 1)
        XCTAssertEqual(frame.textureSnapshot.count, 1)
        shader.setArgument(.init(type: .float, floats: [0.25]), at: 0)
        XCTAssertEqual(try encode(), .rejectedArguments, "A failed image cannot replace the first argument signature")
        XCTAssertEqual(frame.functionSnapshot.count, 1)
        XCTAssertEqual(frame.textureSnapshot.count, 1)
        value.image = ImageTexture(context.backdrop)
        shader.setArgument(value, at: 0)
        XCTAssertEqual(try encode(), .encoded)
        XCTAssertEqual(frame.functionSnapshot.count, 2)
        XCTAssertTrue(frame.functionSnapshot[1]?.takeUnretainedValue() === function)
        XCTAssertEqual(frame.textureSnapshot.count, 2)
        let state = RBRenderQueue.EncoderState(device: frame.device, textures: frame.textureSnapshot)
        XCTAssertTrue(state.texture(at: 1)?.texture === context.backdrop)
        complete(context.commandBuffer)
        withExtendedLifetime(shader) {}
    }

    func testPathAndStrokeInstancesUseTheSameDeviceIndexBuffer() throws {
        let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(device.renderQueue()?.makeCommandBuffer()))
        commands.captureVertices = true
        let context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
            viewport: CGRect(origin: .zero, size: size), contentOffset: .zero,
            contentScaleFactor: 1, resolution: size, commandBuffer: commands))
        let frame = context.drawingBackend.renderFrame
        let shared = try XCTUnwrap(frame.device.indexBuffer)
        var path = Path()
        path.move(to: CGPoint(x: 2, y: 2))
        path.addLine(to: CGPoint(x: 20, y: 8))
        path.addLine(to: CGPoint(x: 3, y: 17))
        let points = try XCTUnwrap(RBStroke.polyline(path, style: .init(lineWidth: 2)))
        XCTAssertEqual(points.count, 5)
        path.closeSubpath()
        let buffer = try XCTUnwrap(RBPathAccumulator.buffer(
            for: path, transform: .identity, clip: context.viewport))
        let mask = try XCTUnwrap(RBPathMaskRenderer(context: context).renderCoverage(
            buffer, style: .init(), inverse: false, opacity: 1))
        let pass = try XCTUnwrap(context.beginRenderPass(viewport: context.viewport,
            renderTarget: mask, loadAction: .clear, clearColor: .clear,
            useStencil: false, useMSAA: false))
        XCTAssertTrue(context.encodeAnalyticStroke(renderPass: pass, points: points,
                                                   lineCap: .butt, smooth: true))
        pass.end()
        let bindings = commands.encoders.flatMap(\.indexBindings)
        let ordered = context.deviceResources.usesOrderedPathAccumulation
        let pathInstances = ordered ? Array(repeating: 1, count: buffer.edges) : [(buffer.edges + 12) / 13]
        let pathCounts = ordered ? Array(repeating: 4, count: buffer.edges) : [64]
        XCTAssertEqual(bindings.map(\.buffer),
                       Array(repeating: ObjectIdentifier(shared.buffer), count: pathInstances.count + 2))
        XCTAssertEqual(bindings.map(\.offset), Array(repeating: 256, count: pathInstances.count + 2))
        XCTAssertEqual(bindings.map(\.instances), pathInstances + [2, 3])
        XCTAssertEqual(commands.encoders.flatMap(\.indexDraws).map(\.count), pathCounts + [4, 4])
        let registered = (0..<frame.bufferSnapshot.count).compactMap { frame.bufferSnapshot[$0] }
        XCTAssertEqual(registered.filter { $0.takeUnretainedValue() === shared }.count, 1)
        complete(commands)
    }

    func testBackendCommandsKeepBufferAliveAfterFrameRetiresAndOnResubmission() throws {
        let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
        var context: GraphicsContext? = try XCTUnwrap(GraphicsContext(
            sceneResources: SceneResources(), environment: .init(),
            viewport: CGRect(origin: .zero, size: size), contentOffset: .zero,
            contentScaleFactor: 1, resolution: size, commandBuffer: commands))
        context!.clear(with: .green)
        context!.finish()
        let target = context!.backdrop
        weak var frame = context!.drawingBackend.renderFrame
        let owner = frame!.device
        weak var wrapper = frame!.bufferSnapshot[1]!.takeUnretainedValue()
        weak var buffer = wrapper!.buffer
        context = nil
        XCTAssertNil(frame)
        owner.withQueueContext {
            XCTAssertEqual(wrapper?.ownerCount, 2, "Device pool and recording retain the shared Buffer")
        }
        XCTAssertNotNil(buffer)
        let completed = DispatchSemaphore(value: 0)
        commands.addCompletedHandler { _ in completed.signal() }
        let expected: [UInt8] = (0..<Int(size.width * size.height)).flatMap { _ in [0, 255, 0, 255] }
        for _ in 0..<2 {
            XCTAssertNoThrow(try commands.commit())
            XCTAssertEqual(completed.wait(timeout: .now() + 10), .success)
            XCTAssertEqual(try readGraphicsRGBA8(target, device: device), expected)
            XCTAssertNotNil(buffer)
            owner.withQueueContext {
                XCTAssertEqual(wrapper?.ownerCount, 2, "Submission completion preserves the reusable recording")
            }
        }
    }

    func testReusedTargetsCreateIndependentRootExecutionOwners() throws {
        let queue = try XCTUnwrap(device.renderQueue())
        let firstCommands = try XCTUnwrap(queue.makeCommandBuffer())
        let first = try XCTUnwrap(RenderBackend.makeRoot(resolution: size, commandBuffer: firstCommands))
        first.clear(color: .blue)
        complete(firstCommands)

        let secondCommands = try XCTUnwrap(queue.makeCommandBuffer())
        let second = try XCTUnwrap(RenderBackend.makeRoot(renderTargets: first.renderTargets,
                                                         commandBuffer: secondCommands))
        XCTAssertTrue(first.renderTargets === second.renderTargets)
        XCTAssertTrue(first.device === second.device)
        XCTAssertFalse(first.renderFrame === second.renderFrame)
        XCTAssertFalse(first.uploadBufferArena === second.uploadBufferArena)
        XCTAssertTrue(second.uploadBufferArena.frame === second.renderFrame)
        XCTAssertFalse(first.pathGeometryScratch === second.pathGeometryScratch)
        XCTAssertFalse(first.colorInfo === second.colorInfo)
        XCTAssertFalse((first.bindingSet1 as AnyObject) === (second.bindingSet1 as AnyObject))
        XCTAssertFalse((first.bindingSet2 as AnyObject) === (second.bindingSet2 as AnyObject))
        XCTAssertNil(second.renderPass)
        XCTAssertTrue((second.commandBuffer as AnyObject) === (secondCommands as AnyObject))

        // Reusing the destination neither clears it nor carries pending work
        // into the next submission. The new root explicitly selects its clear.
        let previous = try readGraphicsRGBA8(second.renderTargets.backdrop, device: device)
        XCTAssertEqual(previous, Array(repeating: [UInt8(0), 0, 255, 255],
                                       count: Int(size.width * size.height)).flatMap { $0 })
        second.clear(color: .green)
        complete(secondCommands)
        let following = try readGraphicsRGBA8(second.renderTargets.backdrop, device: device)
        XCTAssertEqual(following, Array(repeating: [UInt8(0), 255, 0, 255],
                                        count: Int(size.width * size.height)).flatMap { $0 })
    }

    func testColorPromotionCopiesLiveInputsAndKeepsDestinationOwners() throws {
        let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(device.renderQueue()?.makeCommandBuffer()))
        let backend = try XCTUnwrap(RenderBackend.makeRoot(resolution: size, commandBuffer: commands))
        var context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
            viewport: CGRect(origin: .zero, size: size), contentOffset: .zero,
            contentScaleFactor: 1, backend: backend))
        context.opacity = 0.5
        context.translateBy(x: 3, y: 4)
        let alias = context
        let state = context.storage.state
        let contents = context.storage.destinationList
        let targets = backend.renderTargets
        let stencil = targets.stencilBuffer
        XCTAssertEqual(targets.multisampleColorTarget(for: targets.source)?.pixelFormat, .rgba8Unorm)
        let stencilMSAA = try XCTUnwrap(targets.multisampleStencilTarget(for: targets.source))
        let source = targets.source
        let backdrop = targets.backdrop
        let frame = backend.renderFrame
        let arena = backend.uploadBufferArena
        let colorInfo = backend.colorInfo
        let sourcePass = try XCTUnwrap(backend.beginRenderPass(viewport: context.viewport,
            renderTarget: source, loadAction: .clear, clearColor: .red,
            useStencil: false, useMSAA: false))
        sourcePass.end()
        let pending = try XCTUnwrap(backend.queuedRenderPass(viewport: context.viewport))
        XCTAssertTrue(pending.fill(SIMD4(0, 0, 1, 1), bounds: RBBounds(RBRect(context.viewport))))
        XCTAssertTrue(backend.renderPass === pending)

        XCTAssertTrue(context.preserveExtendedColor())
        XCTAssertNil(backend.renderPass)
        XCTAssertTrue(backend.renderTargets === targets)
        XCTAssertFalse(targets.source === source)
        XCTAssertFalse(targets.backdrop === backdrop)
        XCTAssertTrue(targets.stencilBuffer === stencil)
        XCTAssertTrue(targets.stencilBufferMSAA === stencilMSAA)
        XCTAssertEqual(targets.colorFormat, .rgba16Float)
        XCTAssertNil(targets.renderTargetMSAA)
        XCTAssertEqual(targets.multisampleColorTarget(for: targets.source)?.pixelFormat, .rgba16Float)
        XCTAssertEqual(targets.colorSpace, .sRGB)
        XCTAssertEqual(backend.initialColorFormat, .rgba8Unorm)
        XCTAssertTrue(backend.renderFrame === frame)
        XCTAssertTrue(backend.uploadBufferArena === arena)
        XCTAssertTrue(backend.colorInfo === colorInfo)
        XCTAssertEqual(context.storage.state, state)
        XCTAssertTrue(context.storage.destinationList === contents)
        XCTAssertEqual(context.opacity, 0.5)
        XCTAssertEqual(context.transform, CGAffineTransform(translationX: 3, y: 4))
        XCTAssertTrue(alias.renderTargets === targets)
        XCTAssertEqual(alias.colorFormat, .rgba16Float)
        XCTAssertTrue(commands.encoders.allSatisfy(\.isCompleted))
        let encoderCount = commands.encoders.count
        XCTAssertTrue(backend.preserveExtendedColor())
        XCTAssertEqual(commands.encoders.count, encoderCount)
        complete(commands)

        let pixels = Int(size.width * size.height)
        XCTAssertEqual(try readGraphicsRGBA8(targets.source, device: device),
                       Array(repeating: [UInt8(255), 0, 0, 255], count: pixels).flatMap { $0 })
        XCTAssertEqual(try readGraphicsRGBA8(targets.backdrop, device: device),
                       Array(repeating: [UInt8(0), 0, 255, 255], count: pixels).flatMap { $0 })
    }

    func testBackendRejectsAFrameFromAnotherCommandBufferOnTheSameGPU() throws {
        let root = try context()
        let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
        XCTAssertNil(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
            viewport: root.viewport, contentOffset: .zero, contentScaleFactor: 1,
            resolution: size, commandBuffer: commands, renderFrame: root.drawingBackend.renderFrame))
        root.finish()
        complete(root.commandBuffer)
    }

    func testQueuesReceiveDistinctLogicalDevicesOnTheSameGPU() throws {
        let owners = [RBDevice(device: device.device), RBDevice(device: device.device)]
        let queueKey = DispatchSpecificKey<Int>()
        for (index, owner) in owners.enumerated() {
            owner.rbDevice.queue.setSpecific(key: queueKey, value: index + 100)
            owner.rbDevice.encoderQueue.setSpecific(key: queueKey, value: index)
        }
        let frames = owners.map { RBRenderFrame(device: $0.rbDevice) }
        var received: [ObjectIdentifier] = []
        for (index, frame) in frames.enumerated() {
            let queue = frame.acquireQueue()
            queue.operations.append(.init(
                bounds: CGRect(x: 0, y: 0, width: 1, height: 1), state: .zero,
                scissor: nil, indexBufferID: 2, bufferIDs: [], read: 0, write: 0,
                encode: { state in
                    XCTAssertEqual(DispatchQueue.getSpecific(key: queueKey), index)
                    received.append(ObjectIdentifier(state.device))
                }))
            frame.encode(queue)
            XCTAssertNil(DispatchQueue.getSpecific(key: queueKey))
            XCTAssertTrue(frame.acquireQueue() === queue)
            XCTAssertTrue(queue.operations.isEmpty)
        }
        XCTAssertEqual(received, owners.map { ObjectIdentifier($0.rbDevice) })
        XCTAssertNotEqual(received[0], received[1])
        withExtendedLifetime(owners) {}
    }

    func testEncodingReleasesCommandCapturesBeforeReturningQueueToPool() {
        final class Payload {
            let released: () -> Void
            init(released: @escaping () -> Void) { self.released = released }
            deinit { released() }
        }
        let owner = RBDevice(device: device.device)
        let queueKey = DispatchSpecificKey<Int>()
        owner.rbDevice.encoderQueue.setSpecific(key: queueKey, value: 1)
        let frame = RBRenderFrame(device: owner.rbDevice)
        var events: [String] = []
        var payload: Payload? = Payload {
            XCTAssertEqual(DispatchQueue.getSpecific(key: queueKey), 1)
            events.append("released")
        }
        weak let retained = payload
        let queue = frame.acquireQueue()
        queue.operations.append(.init(
            bounds: .zero, state: .zero, scissor: nil, indexBufferID: 2,
            bufferIDs: [], read: 0, write: 0, encode: { [payload] state in
                XCTAssertTrue(state.device === owner.rbDevice)
                XCTAssertEqual(DispatchQueue.getSpecific(key: queueKey), 1)
                XCTAssertNotNil(payload)
                events.append("encoded")
            }))
        payload = nil
        XCTAssertNotNil(retained)
        frame.encode(queue)
        events.append("returned")
        XCTAssertNil(retained)
        XCTAssertEqual(events, ["encoded", "released", "returned"])
        let reused = frame.acquireQueue()
        XCTAssertTrue(reused === queue)
        XCTAssertTrue(reused.operations.isEmpty)
        frame.encode(reused)
        XCTAssertEqual(events, ["encoded", "released", "returned"])
        withExtendedLifetime(owner) {}
    }

    func testFrameAndEncoderStateBorrowTheLogicalDevice() {
        var owner: RBDevice? = RBDevice(device: device.device)
        weak let logical = owner?.rbDevice
        let frame = RBRenderFrame(device: owner!.rbDevice)
        let state = RBRenderQueue.EncoderState(device: owner!.rbDevice)
        XCTAssertTrue(frame.device === logical)
        XCTAssertTrue(state.device === logical)
        owner = nil
        XCTAssertNil(logical)
        withExtendedLifetime((frame, state)) {}
    }

    func testBackendRetainsAnExplicitLogicalDeviceWithoutItsWrapper() throws {
        var owner: RBDevice? = RBDevice(device: device.device)
        weak let wrapper = owner
        weak let logical = owner?.rbDevice
        let frame = try frame(owner!.rbDevice)
        var root: GraphicsContext? = try context(frame: frame)
        let backend = root!.drawingBackend
        var child = try XCTUnwrap(root!.makeLayerContext()) as GraphicsContext?
        let childBackend = child!.drawingBackend
        owner = nil
        XCTAssertNotNil(wrapper, "Frontend inputs retain their caller for generated image production")
        XCTAssertNotNil(logical)
        XCTAssertTrue(backend.device === logical)
        XCTAssertTrue(childBackend.device === logical)
        XCTAssertTrue(childBackend.renderFrame === frame)
        root = nil
        child = nil
        // Join any running collection's separate temporary wrapper lease after
        // the frontends retire. Only Backend/recording Device owners remain.
        backend.device.queue.sync {}
        XCTAssertNil(wrapper)
        XCTAssertNotNil(logical)
        childBackend.finish()
        complete(childBackend.commandBuffer)
        withExtendedLifetime((backend, childBackend)) {}
    }

    @MainActor
    func testApplicationDrawingSharesTheCompileOwnerAndPreservesExplicitOwners() async throws {
        // A preexisting standalone resource adapter must not select the
        // application's logical owner by the physical GPU alone.
        let standalone = try context()
        let previous = appContext
        appContext = StyleTestAppContext(graphicsDeviceContext: device)
        defer { appContext = previous }
        let application = try context()
        let shared = RBDevice.sharedDevice(device.device)
        XCTAssertTrue(application.drawingBackend.device === shared.rbDevice)
        XCTAssertFalse(standalone.drawingBackend.device === shared.rbDevice)
        let explicit = RBDevice(device: device.device)
        let selected = try context(frame: frame(explicit.rbDevice))
        XCTAssertTrue(selected.drawingBackend.device === explicit.rbDevice)
        XCTAssertFalse(selected.drawingBackend.device === shared.rbDevice)
        for drawing in [standalone, application, selected] {
            drawing.finish()
            complete(drawing.commandBuffer)
        }
    }

    func testDetachedPassRetainsTheExplicitDeviceUntilEncodingFinishes() throws {
        weak var logical: RBDevice.Device?
        weak var wrapper: RBDevice?
        weak var storage: GraphicsContext.Storage?
        func prepare() throws -> (RBRenderPass, CommandBuffer, Texture) {
            let owner = RBDevice(device: device.device)
            wrapper = owner
            logical = owner.rbDevice
            var root = try context(frame: frame(owner.rbDevice))
            storage = root.storage
            root.addFilter(.alphaThreshold(min: 0.25, max: 0.75, color: .red))
            root.fill(Path(CGRect(x: 2, y: 2, width: 6, height: 5)),
                      with: .color(.white.opacity(0.5)), style: .init(antialiased: false))
            return (try XCTUnwrap(root.drawingBackend.renderPass), root.commandBuffer,
                    root.renderTargets.backdrop)
        }
        var (pass, commands, target): (RBRenderPass?, CommandBuffer?, Texture) = try prepare()
        XCTAssertNil(wrapper)
        XCTAssertNil(storage)
        XCTAssertNotNil(logical)
        XCTAssertTrue(pass!.device === logical)
        XCTAssertTrue(pass!.frame.device === logical)
        pass!.finish()
        complete(commands!)
        let pixels = try readGraphicsRGBA8(target, device: device)
        XCTAssertTrue(pixels.contains { $0 != 0 })
        pass = nil
        // The retained portable command buffer keeps its completion callback
        // for recommit. Its logical Device capture is distinct from the pass.
        XCTAssertNotNil(logical)
        commands = nil
        XCTAssertNil(logical)
    }

    func testNestedChildTargetsShareResourceIDsAndQueuePool() throws {
        let root = try context()
        let layer = try XCTUnwrap(root.makeLayerContext())
        let sized = try XCTUnwrap(root.makeLayerContext(CGSize(width: 12, height: 10)))
        let nested = try XCTUnwrap(layer.makeLayerContext(pixelExtent: CGRect(x: 1, y: 2, width: 9, height: 7)))
        let independent = try context()
        let frame = root.drawingBackend.renderFrame
        XCTAssertTrue(frame.device === root.drawingBackend.device)
        XCTAssertTrue(frame.device === root.deviceResources.renderDevice)
        let first = try XCTUnwrap(root.makeBuffer([UInt32(1)]))
        let separate = try XCTUnwrap(RBBuffer(buffer: try XCTUnwrap(device.device.makeBuffer(
            length: 32, storageMode: .shared, cpuCacheMode: .defaultCache))))
        let firstID = frame.bufferID(first.resource)
        for child in [layer, sized, nested] {
            let childFrame = child.drawingBackend.renderFrame
            XCTAssertTrue(frame === childFrame)
            XCTAssertFalse(root.drawingBackend === child.drawingBackend)
            XCTAssertFalse(root.renderTargets === child.renderTargets)
            XCTAssertTrue(root.uploadBufferArena === child.uploadBufferArena)
            XCTAssertTrue(root.pathGeometryScratch === child.pathGeometryScratch)
            XCTAssertTrue(root.drawingBackend.colorInfo === child.drawingBackend.colorInfo)
            XCTAssertFalse((root.bindingSet1 as AnyObject) === (child.bindingSet1 as AnyObject))
            XCTAssertFalse((root.bindingSet2 as AnyObject) === (child.bindingSet2 as AnyObject))
            XCTAssertNotEqual(root.storage.state, child.storage.state)
            XCTAssertFalse(root.storage.destinationList === child.storage.destinationList)
            XCTAssertEqual(childFrame.bufferID(first.resource), firstID)
            let otherID = childFrame.bufferID(separate)
            XCTAssertNotEqual(otherID, firstID)
            XCTAssertEqual(frame.bufferID(separate), otherID)
            let queued = frame.acquireQueue()
            frame.encode(queued)
            let reused = childFrame.acquireQueue()
            XCTAssertTrue(queued === reused)
            XCTAssertTrue(reused.operations.isEmpty)
            childFrame.encode(reused)
        }
        XCTAssertFalse(frame === independent.drawingBackend.renderFrame)
        let independentFrame = independent.drawingBackend.renderFrame
        // This context has already uploaded its clear. A new resource gets the
        // next table index, independently of the root's registered resources.
        let nextIndex = UInt32(independentFrame.bufferSnapshot.count)
        XCTAssertEqual(independentFrame.bufferID(separate), nextIndex)
        XCTAssertTrue(independentFrame.bufferSnapshot[Int(nextIndex)]!.takeUnretainedValue() === separate)
        root.finish()
        independent.finish()
        complete(root.commandBuffer)
        complete(independent.commandBuffer)
    }

    func testFilterInputCopiesPreserveQueuedSourceWork() throws {
        for blur in [false, true] {
            var expected: [UInt8]?
            for explicitlyFinished in [true, false] {
                let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(device.renderQueue()?.makeCommandBuffer()))
                var root = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                    viewport: CGRect(origin: .zero, size: size), contentOffset: .zero,
                    contentScaleFactor: 1, resolution: size, commandBuffer: commands))
                root.clear(with: .blue)
                if blur { root.addFilter(.blur(radius: 1)) }
                else { root.addFilter(.shadow(color: .red, radius: 1, x: -3, y: 1)) }
                let parent = try XCTUnwrap(root.drawingBackend.queuedRenderPass(viewport: root.viewport))
                XCTAssertTrue(parent.fill(SIMD4(1, 0, 0, 1), bounds: RBBounds(RBRect(root.viewport))))
                if explicitlyFinished { root.finish() }
                var states: [CommandBufferStatus] = []
                commands.onCreateRenderEncoder = { states.append(commands.status) }
                XCTAssertTrue(root.drawWithExtendedFilterInput(
                    bounds: CGRect(x: -4, y: 2, width: 12, height: 8),
                    minimumScale: blur ? 1 : nil, requiresInputLayer: true,
                    preparesStyle: false
                ) { input in
                    if blur {
                        guard let pass = input.drawingBackend.queuedRenderPass(viewport: input.viewport)
                        else { return XCTFail("Missing input pass") }
                        XCTAssertTrue(pass.fill(SIMD4(0, 1, 0, 1), bounds: RBBounds(RBRect(input.viewport))))
                        if explicitlyFinished { input.finish() }
                    }
                })
                root.finish()
                commands.onCreateRenderEncoder = nil
                XCTAssertTrue(states.allSatisfy { $0 == .ready },
                              "blur: \(blur), explicit: \(explicitlyFinished)")
                XCTAssertTrue(commands.encoders.allSatisfy(\.isCompleted))
                complete(commands)
                let pixels = try readGraphicsRGBA8(root.backdrop, device: device)
                // Both routes must actually receive the queued paint.
                let sample = (4 * Int(size.width) + 3) * 4
                XCTAssertEqual(Array(pixels[sample..<(sample + 4)]),
                               blur ? [0, 255, 0, 255] : [255, 0, 0, 255])
                if let expected {
                    XCTAssertEqual(pixels, expected, "Deferred source work, blur: \(blur)")
                } else {
                    expected = pixels
                }
            }
        }
    }

    func testLayerCopiesFinishOpenSourceEncodersBeforePromotion() throws {
        for projective in [false, true] {
            var expected: [UInt8]?
            for explicitlyFinished in [true, false] {
                let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(device.renderQueue()?.makeCommandBuffer()))
                let root = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                    viewport: CGRect(origin: .zero, size: size), contentOffset: .zero,
                    contentScaleFactor: 1, resolution: size, commandBuffer: commands))
                root.clear(with: .blue)
                var states: [CommandBufferStatus] = []
                commands.onCreateRenderEncoder = { states.append(commands.status) }
                var sourceBackend: RenderBackend?
                let content: (GraphicsContext) -> Void = { input in
                    sourceBackend = input.drawingBackend
                    XCTAssertTrue(input.preserveExtendedColor())
                    guard let pass = input.drawingBackend.queuedRenderPass(viewport: input.viewport)
                    else { return XCTFail("Missing layer pass") }
                    for _ in 0..<1025 {
                        XCTAssertTrue(pass.fill(SIMD4(0, 1, 0, 1), bounds: RBBounds(RBRect(input.viewport))))
                    }
                    input.drawingBackend.renderFrame.device.encoderQueue.sync {}
                    XCTAssertEqual(commands.encoders.last?.isCompleted, false)
                    if explicitlyFinished { input.finish() }
                }
                if projective {
                    root.drawProjectiveLayer(transform: .init(), contentBounds: root.viewport, content: content)
                } else {
                    root.rasterizeLayer(in: root.viewport) { input, _ in content(input) }
                }
                // Preserve the failure observation, then drain retained source
                // work so a regression cannot trap during Frame retirement.
                XCTAssertTrue(commands.encoders.allSatisfy(\.isCompleted))
                sourceBackend?.finish()
                root.finish()
                commands.onCreateRenderEncoder = nil
                XCTAssertTrue(states.allSatisfy { $0 == .ready },
                              "projective: \(projective), explicit: \(explicitlyFinished)")
                XCTAssertTrue(commands.encoders.allSatisfy(\.isCompleted))
                complete(commands)
                let pixels = try readGraphicsRGBA8(root.backdrop, device: device)
                if let expected {
                    XCTAssertEqual(pixels, expected, "Deferred source encoder, projective: \(projective)")
                } else {
                    expected = pixels
                    XCTAssertEqual(pixels, Array(repeating: [UInt8(0), 255, 0, 255],
                                                 count: Int(size.width * size.height)).flatMap { $0 })
                }
            }
        }
    }

    func testPaddedBlurAndFilterInputsUseTheReceivingFrame() throws {
        for blur in [true, false] {
            var root = try context()
            if blur { root.addFilter(.blur(radius: 1)) }
            else { root.addFilter(.shadow(color: .red, radius: 1, x: -3, y: 1)) }
            let frame = root.drawingBackend.renderFrame
            var calls = 0
            XCTAssertTrue(root.drawWithExtendedFilterInput(
                bounds: CGRect(x: -4, y: 2, width: 12, height: 8),
                minimumScale: blur ? 1 : nil, requiresInputLayer: true,
                preparesStyle: false
            ) { input in
                calls += 1
                XCTAssertTrue(input.drawingBackend.hasExtendedFilterInput)
                XCTAssertTrue(input.drawingBackend.renderFrame === frame)
                XCTAssertFalse(input.drawingBackend === root.drawingBackend)
                XCTAssertFalse(input.renderTargets === root.renderTargets)
                XCTAssertTrue(input.uploadBufferArena === root.uploadBufferArena)
                XCTAssertTrue(input.pathGeometryScratch === root.pathGeometryScratch)
                XCTAssertTrue(input.drawingBackend.colorInfo === root.drawingBackend.colorInfo)
                XCTAssertFalse((input.bindingSet1 as AnyObject) === (root.bindingSet1 as AnyObject))
                XCTAssertFalse((input.bindingSet2 as AnyObject) === (root.bindingSet2 as AnyObject))
                XCTAssertNotEqual(input.storage.state, root.storage.state)
                let nested = input.makeLayerContext()
                XCTAssertNotNil(nested)
                XCTAssertTrue(nested?.drawingBackend.renderFrame === frame)
                input.fill(Path(CGRect(x: 0, y: 3, width: 4, height: 4)), with: .color(.white))
            })
            XCTAssertEqual(calls, 1)
            root.finish()
            complete(root.commandBuffer)
        }
    }

    func testChildDestinationsKeepSeparateStateAndExecutionFlags() throws {
        var root = try context()
        root.opacity = 0.4
        root.translateBy(x: 2, y: 3)
        root.addFilter(.brightness(0.2))
        root.clip(to: Path(ellipseIn: CGRect(x: 1, y: 1, width: 12, height: 10)))
        root.drawingBackend.hasExtendedFilterInput = true
        root.drawingBackend.fragmentOutputOffset = CGPoint(x: 7, y: 9)
        let originalState = root.storage.state
        let originalOpacity = root.opacity
        let originalClip = root.storage.state.pointee.clip
        let originalStyle = root.storage.state.pointee.style
        XCTAssertNotNil(originalClip)
        XCTAssertNotNil(originalStyle)

        var mask = try XCTUnwrap(root.makeLayerContext(copiesLayerContents: false,
            discardsColor: true, sharingResourcesFrom: root.storage))
        let layer = try XCTUnwrap(root.makeLayerContext())
        XCTAssertTrue(mask.storage.shared === root.storage.shared)
        XCTAssertFalse(layer.storage.shared === root.storage.shared)
        XCTAssertFalse(mask.storage.destinationList === root.storage.destinationList)
        XCTAssertNotEqual(mask.storage.state, originalState)
        XCTAssertNil(mask.storage.state.pointee.clip)
        XCTAssertNil(mask.storage.state.pointee.style)
        XCTAssertEqual(mask.deviceClipBoundingRect, root.deviceClipBoundingRect)
        XCTAssertEqual(mask.transform, .identity)
        XCTAssertEqual(mask.opacity, 1)
        XCTAssertEqual(mask.colorFormat, .rgba16Float)
        XCTAssertEqual(layer.colorFormat, .rgba8Unorm)
        XCTAssertTrue(mask.drawingBackend.discardsColor)
        XCTAssertFalse(layer.drawingBackend.discardsColor)
        XCTAssertFalse(mask.drawingBackend.copiesLayerContents)
        XCTAssertTrue(layer.drawingBackend.copiesLayerContents)
        for child in [mask, layer] {
            XCTAssertFalse(child.drawingBackend.hasExtendedFilterInput)
            XCTAssertEqual(child.drawingBackend.fragmentOutputOffset, .zero)
            XCTAssertNil(child.drawingBackend.customFilterReceiver)
            XCTAssertTrue(child.drawingBackend.renderFrame === root.drawingBackend.renderFrame)
        }
        mask.clip(to: Path(CGRect(x: 2, y: 2, width: 4, height: 4)))
        mask.addFilter(.contrast(0.5))
        mask.opacity = 0.2
        XCTAssertEqual(root.storage.state, originalState)
        XCTAssertTrue(root.storage.state.pointee.clip === originalClip)
        XCTAssertTrue(root.storage.state.pointee.style === originalStyle)
        XCTAssertEqual(root.opacity, originalOpacity)
        XCTAssertNil(layer.storage.state.pointee.clip)
        XCTAssertNil(layer.storage.state.pointee.style)
        XCTAssertEqual(layer.opacity, 1)
        complete(root.commandBuffer)
    }

    func testRejectedChildExtentLeavesParentPassPending() throws {
        var root = try context()
        root.addFilter(.alphaThreshold(min: 0.25, max: 0.75, color: .red))
        root.fill(Path(CGRect(x: 1, y: 1, width: 4, height: 4)),
                  with: .color(.white.opacity(0.5)), style: .init(antialiased: false))
        let pending = try XCTUnwrap(root.drawingBackend.renderPass)
        let targets = root.renderTargets
        let state = root.storage.state
        XCTAssertNil(root.makeLayerContext(CGSize(width: 0.4, height: 4)))
        XCTAssertNil(root.makeLayerContext(pixelExtent: CGRect(x: 0, y: 0, width: 0.75, height: 4)))
        XCTAssertTrue(root.drawingBackend.renderPass === pending)
        XCTAssertFalse(pending.isFinished)
        XCTAssertTrue(root.renderTargets === targets)
        XCTAssertEqual(root.storage.state, state)
        let child = try XCTUnwrap(root.makeLayerContext())
        XCTAssertTrue(pending.isFinished)
        XCTAssertNil(root.drawingBackend.renderPass)
        XCTAssertTrue(child.drawingBackend.renderFrame === pending.frame)
        complete(root.commandBuffer)
        let pixels = try readGraphicsRGBA8(targets.backdrop, device: device)
        XCTAssertTrue(pixels.contains { $0 != 0 })
    }

    func testChildPendingPassRetainsSharedFrameAfterBothContextsRelease() throws {
        let reference = try retainedChild(releaseContexts: false)
        let released = try retainedChild(releaseContexts: true)
        XCTAssertEqual(reference, released)
        XCTAssertTrue(released.contains { $0 != 0 })
    }

    private func retainedChild(releaseContexts: Bool) throws -> [UInt8] {
        weak var parentStorage: GraphicsContext.Storage?
        weak var childStorage: GraphicsContext.Storage?
        weak var weakFrame: RBRenderFrame?
        func prepare() throws -> (CommandBuffer, RBRenderPass, Texture, [GraphicsContext]) {
            var parent = try context()
            parentStorage = parent.storage
            parent.addFilter(.alphaThreshold(min: 0.25, max: 0.75, color: .red))
            parent.fill(Path(CGRect(x: 1, y: 1, width: 4, height: 4)),
                        with: .color(.white.opacity(0.5)), style: .init(antialiased: false))
            let parentPass = try XCTUnwrap(parent.drawingBackend.renderPass)
            XCTAssertFalse(parentPass.isFinished)
            var child = try XCTUnwrap(parent.makeLayerContext())
            XCTAssertTrue(parentPass.isFinished)
            XCTAssertNil(parent.drawingBackend.renderPass)
            childStorage = child.storage
            weakFrame = parent.drawingBackend.renderFrame
            XCTAssertTrue(child.drawingBackend.renderFrame === weakFrame)
            child.addFilter(.alphaThreshold(min: 0.25, max: 0.75, color: .red))
            child.fill(Path(CGRect(x: 2, y: 2, width: 6, height: 5)),
                       with: .color(.white.opacity(0.5)), style: .init(antialiased: false))
            return (parent.commandBuffer, try XCTUnwrap(child.drawingBackend.renderPass),
                    child.renderTargets.backdrop, releaseContexts ? [] : [parent, child])
        }
        let (commands, retainedPass, target, contexts) = try prepare()
        XCTAssertFalse(retainedPass.isFinished)
        if releaseContexts {
            XCTAssertNil(parentStorage)
            XCTAssertNil(childStorage)
        }
        XCTAssertNotNil(weakFrame)
        XCTAssertTrue(retainedPass.frame === weakFrame)
        retainedPass.finish()
        XCTAssertTrue(retainedPass.isFinished)
        complete(commands)
        let pixels = try readGraphicsRGBA8(target, device: device)
        withExtendedLifetime(contexts) {}
        return pixels
    }

    func testCompleteSurfaceStylePreparationPreservesSourcesAndReceivingFilters() throws {
        for scene in [4, 5] {
            let receiver = try context()
            var submitted = false
            defer {
                if !submitted {
                    _ = receiver.backdrop
                    complete(receiver.commandBuffer)
                }
            }
            let surface = RenderBackend.Surface(inputs: receiver.storage.inputs, environment: .init()) { context in
                XCTAssertNil(context.storage.backend)
                var context = context
                framePaint(&context, scene: scene)
            }
            let source = try XCTUnwrap(surface.displayList.builder.contents?.rootLayer)
            try assertPreparedFrameRoot(source, scene: scene)
            func allItems(_ layer: RBDisplayList.Layer) -> [RBDisplayList.Item] {
                layer.items.flatMap { item in
                    [item] + ((item as? RBDisplayList.LayerItem)?.layer.map(allItems) ?? [])
                }
            }
            let sourceItems = allItems(source)
            let sourceAlpha = sourceItems.map(\.alpha)
            let sourceStyles = sourceItems.map { $0.style.map(ObjectIdentifier.init) }
            let sourceBounds = sourceItems.map { $0.recording?.geometryBounds }
            let sourceRecordings = sourceItems.map { $0.recording != nil }
            let logicalBuilder = RBDisplayList.Builder()
            let logical = source.copy(using: logicalBuilder)
            func discardCommands(_ layer: RBDisplayList.Layer) {
                for item in layer.items {
                    item.recording = nil
                    if let child = (item as? RBDisplayList.LayerItem)?.layer { discardCommands(child) }
                }
            }
            discardCommands(logical)
            let preparing = RBDisplayList.Builder()
            preparing.setProfile(.init(rawValue: 2))
            let prepared = logical.copy(using: preparing)

            func filteredItems(_ layer: RBDisplayList.Layer) -> [RBDisplayList.LayerItem] {
                layer.items.flatMap { item -> [RBDisplayList.LayerItem] in
                    guard let group = item as? RBDisplayList.LayerItem, let child = group.layer else { return [] }
                    return child.firstFilter != nil ? [group] : filteredItems(child)
                }
            }
            func assertConsumedStyles(_ layer: RBDisplayList.Layer) {
                for item in layer.items {
                    XCTAssertNil(item.style, "scene \(scene)")
                    XCTAssertNil(item.recording)
                    if let child = (item as? RBDisplayList.LayerItem)?.layer { assertConsumedStyles(child) }
                }
            }
            assertConsumedStyles(prepared)
            let filtered = filteredItems(prepared)
            XCTAssertEqual(filtered.count, 2, "scene \(scene)")
            guard filtered.count == 2 else { continue }
            for (index, item) in filtered.enumerated() {
                let child = try XCTUnwrap(item.layer)
                XCTAssertEqual(item.alpha, scene == 4 ? Float16(0.6) : 1)
                XCTAssertEqual(child.flags, 0x480)
                XCTAssertEqual(child.scale, 0)
                let threshold = try XCTUnwrap(child.firstFilter as? RBDisplayList.GenericFilter<RBAlphaThresholdEffect>)
                let blur = try XCTUnwrap(threshold.next as? RBDisplayList.GenericFilter<RBFilter.GaussianBlur>)
                XCTAssertEqual(blur.filter.radii,
                    SIMD2(repeating: scene == 4 && index == 0 ? Float(2).squareRoot() : 1))
                XCTAssertNil(blur.next)
            }

            let receivingBuilder = RBDisplayList.Builder()
            receivingBuilder.setProfile(.init(rawValue: 2))
            let receiving = prepared.copy(using: receivingBuilder)
            let received = filteredItems(receiving)
            XCTAssertEqual(received.count, 2)
            for (index, item) in received.enumerated() {
                XCTAssertFalse(item === filtered[index])
                let threshold = try XCTUnwrap(item.layer?.firstFilter as? RBDisplayList.GenericFilter<RBAlphaThresholdEffect>)
                let blur = try XCTUnwrap(threshold.next as? RBDisplayList.GenericFilter<RBFilter.GaussianBlur>)
                XCTAssertEqual(blur.filter.radii, SIMD2(repeating: scene == 4 && index == 0 ? Float(2).squareRoot() : 1))
                XCTAssertNil(blur.next)
                let rootBounds = RBBounds(RBRect(CGRect(origin: .zero, size: size)))
                var input = rootBounds
                var output = RBBounds(origin: .zero, size: .zero)
                var flags: RBDisplayList.Layer.TaskFlag = []
                XCTAssertTrue(item.layer!.computeROI(effect: item.effect, input: &input,
                    output: &output, flags: &flags, root: rootBounds))
                let combined = scene == 4 && index == 0
                XCTAssertEqual(input.origin, SIMD2(index == 0 ? -2 : 4, -2))
                XCTAssertEqual(input.size, combined ? SIMD2(22, 21) : SIMD2(21, 20))
                XCTAssertEqual(output.origin, SIMD2(index == 0 ? 0 : 6, 0))
                XCTAssertEqual(output.size, combined ? SIMD2(18, 17) : SIMD2(17, 16))
                XCTAssertTrue(flags.isEmpty)
            }
            let retainedItems = allItems(source)
            XCTAssertEqual(retainedItems.count, sourceItems.count)
            XCTAssertEqual(retainedItems.map(\.alpha), sourceAlpha)
            XCTAssertEqual(retainedItems.map { $0.style.map(ObjectIdentifier.init) }, sourceStyles)
            XCTAssertEqual(retainedItems.map { $0.recording?.geometryBounds }, sourceBounds)
            XCTAssertEqual(retainedItems.map { $0.recording != nil }, sourceRecordings)
            for (original, retained) in zip(sourceItems, retainedItems) {
                XCTAssertTrue(original === retained)
            }
            XCTAssertNil(source.firstFilter)
            let target = receiver.backdrop
            let backend = receiver.drawingBackend
            let params = RBRenderParams(frame: backend.renderFrame, commandBuffer: receiver.commandBuffer,
                deviceResources: receiver.deviceResources, uploadBufferArena: receiver.uploadBufferArena,
                format: target.pixelFormat, size: SIMD2(24, 20),
                colorSpace: .sRGB, workingColorSpace: .sRGB)
            let bounds = RBBounds(origin: .zero, size: SIMD2(24, 20))
            let options = RBDisplayList.RenderingOptions(transform: .identity, pixels: .identity,
                opacity: 1, viewport: CGRect(origin: .zero, size: size))
            let renderable = RBDisplayList.Renderable(layer: receiving, options: options,
                bounds: bounds, origin: .zero, initialState: .clear)
            let state = RBDisplayList.RenderState(frame: backend.renderFrame)
            do {
                defer { XCTAssertTrue(state.finish()) }
                XCTAssertTrue(state.addTexture(params: params, factory: { target }, renderable: renderable))
                let root = try XCTUnwrap(state.rootTasks.first)
                var children: [RBDisplayList.LayerTask] = []
                var current = root.children
                while let node = current {
                    children.append(try XCTUnwrap(node.task as? RBDisplayList.LayerTask))
                    current = node.next
                }
                children.sort { $0.inputOrigin.x < $1.inputOrigin.x }
                XCTAssertEqual(children.count, 2)
                if children.count == 2 {
                    XCTAssertEqual(children[0].inputOrigin, SIMD2(-2, -2))
                    XCTAssertEqual(children[0].size, scene == 4 ? SIMD2(22, 21) : SIMD2(21, 20))
                    XCTAssertEqual(children[1].inputOrigin, SIMD2(4, -2))
                    XCTAssertEqual(children[1].size, SIMD2(21, 20))
                }
            }
            complete(receiver.commandBuffer)
            submitted = true
            let pixels = try readGraphicsRGBA8(target, device: device)
            let compressed = try XCTUnwrap(Data(base64Encoded: frameInitializedReferences[scene] ?? frameReferences[scene]))
            let stream = OutputStream.toMemory()
            guard case .success = decompress(input: InputStream(data: compressed), output: stream, algorithm: .zstd)
            else { return XCTFail("Invalid frame reference") }
            let reference = Array(try XCTUnwrap(stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data))
            XCTAssertEqual(pixels.count, reference.count)
            let maximum = zip(pixels, reference).map { abs(Int($0) - Int($1)) }.max()!
            XCTAssertLessThanOrEqual(maximum, 2, "prepared scene \(scene)")
            if let folder = ProcessInfo.processInfo.environment["VUI_FRAME_PREPARED_CAPTURE_DIRECTORY"] {
                let directory = URL(fileURLWithPath: folder)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try Data(pixels).write(to: directory.appendingPathComponent("\(scene).rgba"))
            }
            withExtendedLifetime((surface, logicalBuilder, preparing, receivingBuilder, prepared, receiving)) {}
        }
    }

    @MainActor
    func testCanvasPublishesPreparedFrameFiltersBeforeReplay() async throws {
        try await withCallbackDevice { try checkCanvasFrameFilters(disableHalf: false) }
    }

    @MainActor
    func testCanvasPublishesPreparedFrameFiltersWithoutHalfFeatures() async throws {
        try await withCallbackDevice { try checkCanvasFrameFilters(disableHalf: true) }
    }

    @MainActor
    func testScaledCanvasAndSurfaceFrameCallbacksPreserveOutput() async throws {
        try await withCallbackDevice { try checkScaledFrameCallbacks(disableHalf: false) }
    }

    @MainActor
    func testScaledCanvasAndSurfaceFrameCallbacksWithoutHalfFeatures() async throws {
        try await withCallbackDevice { try checkScaledFrameCallbacks(disableHalf: true) }
    }

    @MainActor
    private func withCallbackDevice(_ body: () throws -> Void) async throws {
        // Use the same service lifetime as the other portable GPU fixtures.
        // The synchronous setup device has not recorded any callback work.
        device = nil
        try await withGraphicsTestDeviceContext { context in
            device = context
            defer { device = nil }
            try body()
        }
    }

    private func checkScaledFrameCallbacks(disableHalf: Bool) throws {
        if disableHalf {
            device = GraphicsDeviceContext(device: GraphicsDeviceFeatureMask(device.device,
                features: device.device.features.subtracting([.float16Arithmetic, .float16InputOutput])))
        }
        for scale in [1, 2] {
            for throughSurface in [false, true] {
                if scale == 1 && !throughSurface { continue }
                for scene in 0..<6 {
                    let data = try XCTUnwrap(Data(base64Encoded:
                        FrameCallbackScaleReferences.images[(scale - 1) * 6 + scene]))
                    let stream = OutputStream.toMemory()
                    guard case .success = decompress(input: InputStream(data: data),
                        output: stream, algorithm: .zstd) else { return XCTFail("Invalid callback reference") }
                    let reference = Array(try XCTUnwrap(
                        stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data))
                    var first: [UInt8]?
                    for msaa in [false, true] {
                        let key = "scaled-callback-\(scene)-scale-\(scale)-surface-\(throughSurface)-msaa-\(msaa)-float-\(disableHalf)"
                        let commands = RenderPassCountingCommandBuffer(
                            try XCTUnwrap(device.renderQueue()?.makeCommandBuffer()))
                        var environment = EnvironmentValues()
                        environment.disableMSAA = !msaa
                        let physicalSize = size * CGFloat(scale)
                        let receiver = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(),
                            environment: environment, viewport: CGRect(origin: .zero, size: physicalSize),
                            contentOffset: .zero, contentScaleFactor: throughSurface ? 1 : CGFloat(scale),
                            resolution: physicalSize, commandBuffer: commands))
                        receiver.clear(with: .clear)
                        let initialEncoders = commands.encoders.count
                        var callbacks = 0
                        var source: RBDisplayList.Layer?
                        let canvas = Canvas { recording, proposedSize in
                            callbacks += 1
                            XCTAssertEqual(proposedSize, self.size, key)
                            XCTAssertEqual(recording.transform, .identity, key)
                            XCTAssertNil(recording.storage.backend, key)
                            XCTAssertEqual(recording.recording?.builder.profile.rawValue, 1, key)
                            framePaint(&recording, scene: scene)
                            source = recording.recording?.builder.contents?.rootLayer
                            XCTAssertEqual(commands.encoders.count, initialEncoders, key)
                        }
                        let rendererHost = TestViewRendererHost()
                        let host = ViewGraph(rootViewType: type(of: canvas), content: canvas,
                            rendererHost: rendererHost, features: [FrameCanvasProfile()])
                        host.setSize(size)
                        host.instantiateIfNeeded()
                        var surface: RenderBackend.Surface?
                        try host.data.withCurrent {
                            host.data.rootSubgraph.update()
                            let list = try XCTUnwrap(host.rootDisplayList).value
                            let original = try XCTUnwrap(source)
                            try assertPreparedFrameRoot(original, scene: scene)
                            let identities = original.items.map(ObjectIdentifier.init)
                            let alphas = original.items.map(\.alpha)
                            let styles = original.items.map { $0.style.map(ObjectIdentifier.init) }
                            if throughSurface {
                                let inputs = GraphicsContext.DrawingInputs(sceneResources: receiver.sceneResources,
                                    viewport: receiver.viewport, contentScaleFactor: CGFloat(scale),
                                    resourceCommandQueue: receiver.commandQueue)
                                surface = RenderBackend.Surface(inputs: inputs,
                                    environment: environment) { context in
                                    XCTAssertNil(context.storage.backend, key)
                                    XCTAssertEqual(context.recording?.builder.profile.rawValue, 2, key)
                                    var context = context
                                    context.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
                                    DisplayList.GraphicsRenderer().render(list: list, at: .zero, in: context)
                                    XCTAssertEqual(commands.encoders.count, initialEncoders, key)
                                }
                                surface!.draw(in: receiver)
                            } else {
                                DisplayList.GraphicsRenderer().render(list: list, at: .zero, in: receiver)
                            }
                            XCTAssertEqual(original.items.map(ObjectIdentifier.init), identities, key)
                            XCTAssertEqual(original.items.map(\.alpha), alphas, key)
                            XCTAssertEqual(original.items.map { $0.style.map(ObjectIdentifier.init) }, styles, key)
                            host.data.rootSubgraph.update()
                            _ = host.rootDisplayList?.value
                            XCTAssertEqual(callbacks, 1, key)
                        }
                        let target = receiver.backdrop
                        complete(commands)
                        let pixels = try readGraphicsRGBA8(target, device: device)
                        XCTAssertEqual(pixels.count, reference.count, key)
                        XCTAssertLessThanOrEqual(zip(pixels, reference)
                            .map { abs(Int($0) - Int($1)) }.max()!, 2, key)
                        if let first { XCTAssertEqual(pixels, first, key) } else { first = pixels }
                        if let folder = ProcessInfo.processInfo.environment["VUI_FRAME_CANVAS_CAPTURE_DIRECTORY"] {
                            let directory = URL(fileURLWithPath: folder)
                            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                            try Data(pixels).write(to: directory.appendingPathComponent(key + ".rgba"))
                        }
                        withExtendedLifetime((host, rendererHost, surface)) {}
                    }
                }
            }
        }
    }

    func testRecordingProfilesPrepareTheSameThresholdAndGaussianLayers() throws {
        let inputs = GraphicsContext.DrawingInputs(sceneResources: SceneResources(),
            viewport: CGRect(origin: .zero, size: size), contentScaleFactor: 1,
            resourceCommandQueue: nil)
        for profile: UInt8 in [1, 2] {
            for scene in 0..<6 {
                let list = RBDisplayList(viewport: inputs.viewport)
                list.builder.setProfile(.init(rawValue: profile))
                var context = GraphicsContext(recording: list, environment: .init(), inputs: inputs)
                context.contentOffset = .zero
                context.clip(to: Path(inputs.viewport), style: .init(antialiased: false))
                framePaint(&context, scene: scene)
                let contents = list.moveContents()
                XCTAssertEqual(contents.profile.rawValue, profile)
                do {
                    let root = try XCTUnwrap(contents.rootLayer)
                    try assertPreparedFrameRoot(root, scene: scene)
                    let groups = root.items.compactMap { $0 as? RBDisplayList.LayerItem }
                    if scene == 0 {
                        XCTAssertNil(groups.first?.clip)
                    } else if scene != 3 {
                        let clip = try XCTUnwrap(groups.first?.clip)
                        XCTAssertTrue(clip.isRectangular)
                        for group in groups { XCTAssertTrue(group.clip === clip) }
                    }
                } catch {
                    XCTFail("profile \(profile), scene \(scene): \(error)")
                }
            }
        }
    }

    func testRecordingReceiversPreserveProfileSpecificFilterPreparation() throws {
        for sourceProfile: UInt8 in [0, 1] {
            for destinationProfile: UInt8 in [1, 2] {
                for scale: CGFloat in [1, 2] {
                    for scene in 0..<6 {
                        let sourceInputs = GraphicsContext.DrawingInputs(sceneResources: SceneResources(),
                            viewport: CGRect(origin: .zero, size: size), contentScaleFactor: 1,
                            resourceCommandQueue: nil)
                        let sourceList = RBDisplayList(viewport: sourceInputs.viewport)
                        sourceList.builder.setProfile(.init(rawValue: sourceProfile))
                        var source = GraphicsContext(recording: sourceList, environment: .init(), inputs: sourceInputs)
                        source.contentOffset = .zero
                        source.clip(to: Path(sourceInputs.viewport), style: .init(antialiased: false))
                        framePaint(&source, scene: scene)
                        let contents = sourceList.moveContents()
                        let originals = contents.items
                        let originalStyles = originals.map { $0.style.map(ObjectIdentifier.init) }
                        let originalAlpha = originals.map(\.alpha)
                        let inputs = GraphicsContext.DrawingInputs(sceneResources: sourceInputs.sceneResources,
                            viewport: CGRect(origin: .zero, size: size * scale), contentScaleFactor: 1,
                            resourceCommandQueue: nil)
                        let destination = RBDisplayList(viewport: inputs.viewport)
                        destination.builder.setProfile(.init(rawValue: destinationProfile))
                        var receiver = GraphicsContext(recording: destination, environment: .init(), inputs: inputs)
                        receiver.contentOffset = .zero
                        receiver.clip(to: Path(inputs.viewport), style: .init(antialiased: false))
                        receiver.scaleBy(x: scale, y: scale)
                        contents.draw(in: receiver)
                        let key = "source \(sourceProfile), receiver \(destinationProfile), scale \(scale), scene \(scene)"
                        let root = try XCTUnwrap(destination.builder.contents?.rootLayer, key)
                        XCTAssertEqual(root.items.count, scene == 4 || scene == 5 ? 3 : 2, key)
                        XCTAssertTrue(root.items.allSatisfy { $0.style == nil }, key)
                        let groups = root.items.compactMap { $0 as? RBDisplayList.LayerItem }
                        XCTAssertEqual(groups.count, scene == 3 ? 0 : scene == 4 || scene == 5 ? 2 : 1, key)
                        for (index, group) in groups.enumerated() {
                            let child = try XCTUnwrap(group.layer, key)
                            let clipped = sourceProfile == 0 ? scene != 0 : scene == 4 && index == 0
                            XCTAssertEqual(group.clip != nil, clipped, key)
                            XCTAssertEqual(group.alpha, Float16(scene == 2 ? 0.7 : scene == 4 ? 0.6 : 1), key)
                            XCTAssertEqual(child.flags, scene < 2 ? 0x80 : 0x480, key)
                            XCTAssertEqual(child.scale, scene < 2 ? 0 : 1, key)
                            let threshold = try XCTUnwrap(child.firstFilter as? RBDisplayList.GenericFilter<RBAlphaThresholdEffect>, key)
                            if scene < 2 {
                                XCTAssertNil(threshold.next, key)
                            } else {
                                let blur = try XCTUnwrap(threshold.next as? RBDisplayList.GenericFilter<RBFilter.GaussianBlur>, key)
                                let combines = sourceProfile == 1 && scene == 4 && index == 0
                                XCTAssertEqual(blur.filter.radii,
                                    SIMD2(repeating: Float(scale) * (combines ? Float(2).squareRoot() : 1)), key)
                                if sourceProfile == 0 && scene == 4 && index == 0 {
                                    let outer = try XCTUnwrap(blur.next as? RBDisplayList.GenericFilter<RBFilter.GaussianBlur>, key)
                                    XCTAssertEqual(outer.filter.radii, SIMD2(repeating: Float(scale)), key)
                                    XCTAssertNil(outer.next, key)
                                } else {
                                    XCTAssertNil(blur.next, key)
                                }
                            }
                        }
                        XCTAssertEqual(contents.items.map { ObjectIdentifier($0) }, originals.map { ObjectIdentifier($0) }, key)
                        XCTAssertEqual(contents.items.map { $0.style.map(ObjectIdentifier.init) }, originalStyles, key)
                        XCTAssertEqual(contents.items.map(\.alpha), originalAlpha, key)
                    }
                }
            }
        }
    }

    func testCompleteContentsReceivingPreservesSourcesAcrossScaleAndReuse() throws {
        func items(_ layer: RBDisplayList.Layer) -> [RBDisplayList.Item] {
            layer.items.flatMap { item in
                [item] + ((item as? RBDisplayList.LayerItem)?.layer.map(items) ?? [])
            }
        }
        func filters(_ layer: RBDisplayList.Layer) -> [RBDisplayList.LayerFilter] {
            var result: [RBDisplayList.LayerFilter] = []
            var current = layer.firstFilter
            while let filter = current {
                result.append(filter)
                current = filter.next
            }
            for item in layer.items {
                if let child = (item as? RBDisplayList.LayerItem)?.layer {
                    result += filters(child)
                }
            }
            return result
        }
        for profile: UInt8 in [0, 1] {
            for scale: CGFloat in [1, 2] {
                for scene in 0..<6 {
                    let inputs = GraphicsContext.DrawingInputs(sceneResources: SceneResources(),
                        viewport: CGRect(origin: .zero, size: size), contentScaleFactor: 1,
                        resourceCommandQueue: device.renderQueue())
                    let list = RBDisplayList(viewport: inputs.viewport)
                    list.builder.setProfile(.init(rawValue: profile))
                    var source = GraphicsContext(recording: list, environment: .init(), inputs: inputs)
                    source.contentOffset = .zero
                    source.clip(to: Path(inputs.viewport), style: .init(antialiased: false))
                    framePaint(&source, scene: scene)
                    let moved = list.moveContents()
                    let contents = try XCTUnwrap(moved.contents)
                    let root = contents.rootLayer
                    let originals = items(root)
                    let identities = originals.map(ObjectIdentifier.init)
                    let styles = originals.map { $0.style.map(ObjectIdentifier.init) }
                    let clips = originals.map { $0.clip.map(ObjectIdentifier.init) }
                    let alphas = originals.map(\.alpha)
                    let recordings = originals.map { $0.recording?.geometryBounds }
                    let originalFilters = filters(root)
                    let filterIDs = originalFilters.map(ObjectIdentifier.init)
                    let radii = originalFilters.map { ($0 as? RBDisplayList.GenericFilter<RBFilter.GaussianBlur>)?.filter.radii }
                    let encoded = scale == 1 ? frameInitializedReferences[scene] ?? frameReferences[scene] : generatedScaleReferences[scene]
                    let data = try XCTUnwrap(Data(base64Encoded: encoded))
                    let stream = OutputStream.toMemory()
                    guard case .success = decompress(input: InputStream(data: data), output: stream, algorithm: .zstd)
                    else { return XCTFail("Invalid frame reference") }
                    let reference = Array(try XCTUnwrap(stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data))
                    var first: [UInt8]?
                    for repeatIndex in 0..<2 {
                        let key = "contents-profile-\(profile)-scale-\(Int(scale))-scene-\(scene)-repeat-\(repeatIndex)"
                        let pixelSize = size * scale
                        let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
                        let receiver = try XCTUnwrap(GraphicsContext(sceneResources: inputs.sceneResources,
                            environment: .init(), viewport: CGRect(origin: .zero, size: pixelSize),
                            contentOffset: .zero, contentScaleFactor: scale, resolution: pixelSize,
                            commandBuffer: commands))
                        receiver.clear(with: .clear)
                        moved.draw(in: receiver)
                        let target = receiver.backdrop
                        complete(commands)
                        let retained = items(root)
                        XCTAssertEqual(retained.map(ObjectIdentifier.init), identities, key)
                        XCTAssertEqual(retained.map { $0.style.map(ObjectIdentifier.init) }, styles, key)
                        XCTAssertEqual(retained.map { $0.clip.map(ObjectIdentifier.init) }, clips, key)
                        XCTAssertEqual(retained.map(\.alpha), alphas, key)
                        XCTAssertEqual(retained.map { $0.recording?.geometryBounds }, recordings, key)
                        let retainedFilters = filters(root)
                        XCTAssertEqual(retainedFilters.map(ObjectIdentifier.init), filterIDs, key)
                        XCTAssertEqual(retainedFilters.map { ($0 as? RBDisplayList.GenericFilter<RBFilter.GaussianBlur>)?.filter.radii }, radii, key)
                        let pixels = try readGraphicsRGBA8(target, device: device)
                        XCTAssertEqual(pixels.count, reference.count, key)
                        XCTAssertLessThanOrEqual(zip(pixels, reference).map { abs(Int($0) - Int($1)) }.max()!, 2, key)
                        if let first { XCTAssertEqual(pixels, first, key) } else { first = pixels }
                        if let folder = ProcessInfo.processInfo.environment["VUI_FRAME_PREPARED_CAPTURE_DIRECTORY"] {
                            try Data(pixels).write(to: URL(fileURLWithPath: folder).appendingPathComponent(key + ".rgba"))
                        }
                    }
                    withExtendedLifetime(moved) {}
                }
            }
        }
    }

    func testCanvasContentsPreserveSurfacePreparationAndSourceOwners() throws {
        for scene in 0..<6 {
            let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(device.renderQueue()?.makeCommandBuffer()))
            let inputs = GraphicsContext.DrawingInputs(sceneResources: SceneResources(),
                viewport: CGRect(x: 0, y: 0, width: 48, height: 40),
                contentScaleFactor: 2, resourceCommandQueue: commands.commandQueue)
            var source: RBDisplayList.Layer?
            var callbacks = 0
            let canvas = Canvas { context, _ in
                callbacks += 1
                XCTAssertNil(context.storage.backend)
                XCTAssertEqual(context.recording?.builder.profile.rawValue, 1)
                XCTAssertEqual(context.transform, .identity)
                framePaint(&context, scene: scene)
                source = context.recording?.builder.contents?.rootLayer
            }
            let rendererHost = TestViewRendererHost()
            let host = ViewGraph(rootViewType: type(of: canvas), content: canvas,
                rendererHost: rendererHost, features: [FrameCanvasProfile()])
            host.setSize(size)
            host.instantiateIfNeeded()
            try host.data.withCurrent {
                host.data.rootSubgraph.update()
                let list = try XCTUnwrap(host.rootDisplayList).value
                let original = try XCTUnwrap(source)
                try assertPreparedFrameRoot(original, scene: scene)
                let items = original.items.map(ObjectIdentifier.init)
                let sourceGroups = original.items.compactMap { $0 as? RBDisplayList.LayerItem }
                var callbackRoot: RBDisplayList.Layer?
                let surface = RenderBackend.Surface(inputs: inputs, environment: .init()) { context in
                    XCTAssertNil(context.storage.backend)
                    XCTAssertEqual(context.recording?.builder.profile.rawValue, 2)
                    XCTAssertNil(context.recording?.builder.contents)
                    var context = context
                    context.scaleBy(x: 2, y: 2)
                    DisplayList.GraphicsRenderer().render(list: list, at: .zero, in: context)
                    callbackRoot = context.recording?.builder.contents?.rootLayer
                    XCTAssertTrue(commands.encoders.isEmpty)
                }
                let received = try XCTUnwrap(surface.displayList.builder.contents?.rootLayer)
                XCTAssertTrue(received === callbackRoot)
                XCTAssertFalse(received === original)
                XCTAssertEqual(received.flags, 0x100)
                XCTAssertEqual(received.items.count, original.items.count)
                XCTAssertTrue(received.items.allSatisfy { $0.style == nil })
                let groups = received.items.compactMap { $0 as? RBDisplayList.LayerItem }
                XCTAssertEqual(groups.count, sourceGroups.count)
                for (index, pair) in zip(sourceGroups, groups).enumerated() {
                    let child = try XCTUnwrap(pair.1.layer)
                    XCTAssertFalse(pair.0 === pair.1)
                    XCTAssertFalse(pair.0.layer === child)
                    XCTAssertEqual(pair.0.alpha, pair.1.alpha)
                    let threshold = try XCTUnwrap(child.firstFilter as? RBDisplayList.GenericFilter<RBAlphaThresholdEffect>)
                    XCTAssertFalse(pair.0.layer?.firstFilter === threshold)
                    if scene == 0 || scene == 1 {
                        XCTAssertEqual(child.scale, 0)
                        XCTAssertNil(threshold.next)
                    } else {
                        XCTAssertEqual(child.scale, 1)
                        let blur = try XCTUnwrap(threshold.next as? RBDisplayList.GenericFilter<RBFilter.GaussianBlur>)
                        let radius: Float = scene == 4 && index == 0 ? Float(2).squareRoot() * 2 : 2
                        XCTAssertEqual(blur.filter.radii, SIMD2(repeating: radius))
                        XCTAssertNil(blur.next)
                    }
                }
                XCTAssertEqual(original.items.map(ObjectIdentifier.init), items)
                try assertPreparedFrameRoot(original, scene: scene)
                XCTAssertTrue(commands.encoders.isEmpty)
                host.data.rootSubgraph.update()
                _ = host.rootDisplayList?.value
                XCTAssertEqual(callbacks, 1)
                withExtendedLifetime(surface) {}
            }
            withExtendedLifetime(host) {}
        }
    }

    private func checkCanvasFrameFilters(disableHalf: Bool) throws {
        if disableHalf {
            device = GraphicsDeviceContext(device: GraphicsDeviceFeatureMask(device.device,
                features: device.device.features.subtracting([.float16Arithmetic, .float16InputOutput])))
        }
        for scene in 0..<6 {
            var first: [UInt8]?
            let data = try XCTUnwrap(Data(base64Encoded: frameInitializedReferences[scene] ?? frameReferences[scene]))
            let stream = OutputStream.toMemory()
            guard case .success = decompress(input: InputStream(data: data), output: stream, algorithm: .zstd)
            else { return XCTFail("Invalid frame reference") }
            let reference = Array(try XCTUnwrap(stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data))
            for msaa in [false, true] {
                let key = "canvas-\(scene)-msaa-\(msaa)" + (disableHalf ? "-float" : "")
                let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(device.renderQueue()?.makeCommandBuffer()))
                var environment = EnvironmentValues()
                environment.disableMSAA = !msaa
                let receiver = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: environment,
                    viewport: CGRect(origin: .zero, size: size), contentOffset: .zero,
                    contentScaleFactor: 1, resolution: size, commandBuffer: commands))
                receiver.clear(with: .clear)
                let initialEncoders = commands.encoders.count
                var callbacks = 0
                var source: RBDisplayList.Layer?
                let canvas = Canvas { recording, proposedSize in
                    callbacks += 1
                    XCTAssertEqual(proposedSize, self.size, key)
                    XCTAssertEqual(recording.transform, .identity, key)
                    XCTAssertNil(recording.storage.backend, key)
                    XCTAssertEqual(recording.recording?.builder.profile.rawValue, 1, key)
                    framePaint(&recording, scene: scene)
                    source = recording.recording?.builder.contents?.rootLayer
                    do { try self.assertPreparedFrameRoot(XCTUnwrap(source), scene: scene) }
                    catch { XCTFail("\(key): \(error)") }
                    XCTAssertEqual(commands.encoders.count, initialEncoders, key)
                }
                let rendererHost = TestViewRendererHost()
                let host = ViewGraph(rootViewType: type(of: canvas), content: canvas,
                    rendererHost: rendererHost, features: [FrameCanvasProfile()])
                host.setSize(size)
                host.instantiateIfNeeded()
                try host.data.withCurrent {
                    host.data.rootSubgraph.update()
                    let list = try XCTUnwrap(host.rootDisplayList).value
                    XCTAssertEqual(callbacks, 1, key)
                    XCTAssertEqual(commands.encoders.count, initialEncoders, key)
                    let items = try XCTUnwrap(source).items
                    let identities = items.map(ObjectIdentifier.init)
                    let alphas = items.map(\.alpha)
                    let styles = items.map { $0.style.map(ObjectIdentifier.init) }
                    DisplayList.GraphicsRenderer().render(list: list, at: .zero, in: receiver)
                    XCTAssertEqual(source?.items.map(ObjectIdentifier.init), identities, key)
                    XCTAssertEqual(source?.items.map(\.alpha), alphas, key)
                    XCTAssertEqual(source?.items.map { $0.style.map(ObjectIdentifier.init) }, styles, key)
                    host.data.rootSubgraph.update()
                    _ = host.rootDisplayList?.value
                    XCTAssertEqual(callbacks, 1, key)
                }
                let target = receiver.backdrop
                complete(commands)
                let pixels = try readGraphicsRGBA8(target, device: device)
                XCTAssertEqual(pixels.count, reference.count, key)
                XCTAssertLessThanOrEqual(zip(pixels, reference).map { abs(Int($0) - Int($1)) }.max()!, 2, key)
                if let first { XCTAssertEqual(pixels, first, key) } else { first = pixels }
                if let folder = ProcessInfo.processInfo.environment["VUI_FRAME_CANVAS_CAPTURE_DIRECTORY"] {
                    let directory = URL(fileURLWithPath: folder)
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    try Data(pixels).write(to: directory.appendingPathComponent(key + ".rgba"))
                }
                withExtendedLifetime(host) {}
            }
        }
    }

    private func assertPreparedFrameRoot(_ root: RBDisplayList.Layer, scene: Int, scale: Float = 1) throws {
        XCTAssertEqual(root.flags, 0x100, "scene \(scene)")
        XCTAssertEqual(root.items.count, scene >= 4 ? 3 : 2, "scene \(scene)")
        XCTAssertTrue(root.items.allSatisfy { $0.style == nil }, "scene \(scene)")
        let groups = root.items.compactMap { $0 as? RBDisplayList.LayerItem }
        XCTAssertEqual(groups.count, scene == 3 ? 0 : scene >= 4 ? 2 : 1, "scene \(scene)")
        for (index, item) in groups.enumerated() {
            let child = try XCTUnwrap(item.layer)
            XCTAssertEqual(item.alpha, scene == 2 ? Float16(0.7) : scene == 4 ? Float16(0.6) : 1)
            XCTAssertEqual(child.flags, scene == 0 || scene == 1 ? 0x80 : 0x480)
            XCTAssertEqual(child.scale, 0)
            XCTAssertTrue(child.items.allSatisfy { $0.style == nil })
            let threshold = try XCTUnwrap(child.firstFilter as? RBDisplayList.GenericFilter<RBAlphaThresholdEffect>)
            if scene == 0 || scene == 1 {
                XCTAssertNil(threshold.next)
            } else {
                let blur = try XCTUnwrap(threshold.next as? RBDisplayList.GenericFilter<RBFilter.GaussianBlur>)
                XCTAssertEqual(blur.filter.radii, SIMD2(repeating: scale))
                if scene == 4 && index == 0 {
                    let outer = try XCTUnwrap(blur.next as? RBDisplayList.GenericFilter<RBFilter.GaussianBlur>)
                    XCTAssertEqual(outer.filter.radii, SIMD2(repeating: scale))
                    XCTAssertNil(outer.next)
                } else {
                    XCTAssertNil(blur.next)
                }
            }
        }
    }

    func testSingleThresholdBeforeBlurUsesPreparedFrameTasks() throws {
        try checkSingleThresholdBeforeBlur(disableHalf: false)
    }

    func testGeneratedImagesPreserveCompleteFrameFilters() throws {
        try checkGeneratedImageFrameFilters(disableHalf: false)
    }

    func testGeneratedImagesPreserveCompleteFrameFiltersWithoutHalfFeatures() throws {
        try checkGeneratedImageFrameFilters(disableHalf: true)
    }

    private func checkGeneratedImageFrameFilters(disableHalf: Bool) throws {
        if disableHalf {
            device = GraphicsDeviceContext(device: GraphicsDeviceFeatureMask(device.device,
                features: device.device.features.subtracting([.float16Arithmetic, .float16InputOutput])))
        }
        for (scene, scale) in (0..<6).flatMap({ scene in [CGFloat(1), 2].map { (scene, $0) } }) {
            var first: [UInt8]?
            let encoded = scale == 1 ? frameInitializedReferences[scene] ?? frameReferences[scene] : generatedScaleReferences[scene]
            let data = try XCTUnwrap(Data(base64Encoded: encoded))
            let stream = OutputStream.toMemory()
            guard case .success = decompress(input: InputStream(data: data), output: stream, algorithm: .zstd)
            else { return XCTFail("Invalid frame reference") }
            let reference = Array(try XCTUnwrap(stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data))
            for msaa in [false, true] {
                let key = "generated-\(scene)-msaa-\(msaa)" + (disableHalf ? "-float" : "") + (scale == 1 ? "" : "-scale-2")
                var environment = EnvironmentValues()
                environment.disableMSAA = !msaa
                environment.displayScale = scale
                let pixelsSize = size * scale
                let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
                let receiver = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: environment,
                    viewport: CGRect(origin: .zero, size: pixelsSize), contentOffset: .zero,
                    contentScaleFactor: scale, resolution: pixelsSize, commandBuffer: commands))
                receiver.clear(with: .clear)
                var callbacks = 0
                var contents: RBDisplayList.Contents?
                var source: RBDisplayList.Layer?
                var itemIdentities: [ObjectIdentifier] = []
                let image = Image(size: size) { drawing in
                    callbacks += 1
                    XCTAssertNil(drawing.storage.backend, key)
                    XCTAssertEqual(drawing.recording?.builder.profile.rawValue, 1, key)
                    XCTAssertEqual(drawing.transform, CGAffineTransform(scaleX: scale, y: scale), key)
                    XCTAssertEqual(drawing.clipBoundingRect, CGRect(origin: .zero, size: self.size), key)
                    framePaint(&drawing, scene: scene)
                    contents = drawing.recording?.builder.contents
                    source = contents?.rootLayer
                    itemIdentities = source?.items.map(ObjectIdentifier.init) ?? []
                    do { try self.assertPreparedFrameRoot(XCTUnwrap(source), scene: scene, scale: Float(scale)) }
                    catch { XCTFail("\(key): \(error)") }
                }
                let resolved = receiver.resolve(image)
                XCTAssertEqual(callbacks, 1, key)
                // Inspect the published backing after the asynchronous producer has encoded it.
                let producer = receiver.storage.inputs.renderDevice ?? RBDevice.sharedDevice(device.device)
                producer.rbDevice.withQueueContext {}
                let texture = resolved.texture
                XCTAssertNotNil(texture, key)
                XCTAssertTrue(receiver.resolve(image).texture === texture, key)
                XCTAssertEqual(callbacks, 1, key)
                receiver.draw(resolved, in: CGRect(origin: .zero, size: size))
                let target = receiver.backdrop
                complete(commands)
                // Contents owns retirement; a bare Layer does not keep its items alive.
                try withExtendedLifetime(contents) {
                    XCTAssertEqual(source?.items.map(ObjectIdentifier.init), itemIdentities, key)
                    try assertPreparedFrameRoot(XCTUnwrap(source), scene: scene, scale: Float(scale))
                }
                let pixels = try readGraphicsRGBA8(target, device: device)
                XCTAssertEqual(pixels.count, reference.count, key)
                XCTAssertLessThanOrEqual(zip(pixels, reference).map { abs(Int($0) - Int($1)) }.max()!, 2, key)
                if let first { XCTAssertEqual(pixels, first, key) } else { first = pixels }
                if let folder = ProcessInfo.processInfo.environment["VUI_FRAME_GENERATED_IMAGE_CAPTURE_DIRECTORY"] {
                    let directory = URL(fileURLWithPath: folder)
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    try Data(pixels).write(to: directory.appendingPathComponent(key + ".rgba"))
                }
            }
        }
    }

    func testPublishedImageRootPreservesFilterStagesAndClearsReusedTarget() throws {
        for scale: CGFloat in [1, 2] {
            let pixelSize = size * scale
            let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(device.renderQueue()?.makeCommandBuffer()))
            var environment = EnvironmentValues()
            environment.disableMSAA = true
            let receiver = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: environment,
                viewport: CGRect(origin: .zero, size: pixelSize), contentOffset: .zero,
                contentScaleFactor: 1, resolution: pixelSize, commandBuffer: commands))
            var source = receiver.recordingContext(size: size)
            source.recording!.builder.setProfile(.init(rawValue: 1))
            source.scaleBy(x: scale, y: scale)
            framePaint(&source, scene: 4)
            let contents = try XCTUnwrap(source.recording!.moveContents().contents)
            let items = contents.rootLayer.items.map(ObjectIdentifier.init)
            let group = try XCTUnwrap(contents.rootLayer.items[1] as? RBDisplayList.LayerItem)
            let child = try XCTUnwrap(group.layer)
            let filters = [child.firstFilter, child.firstFilter?.next, child.firstFilter?.next?.next]
                .map { $0.map(ObjectIdentifier.init) }
            let backend = receiver.drawingBackend
            let target = backend.renderTargets.backdrop
            let params = RBRenderParams(frame: backend.renderFrame, commandBuffer: commands,
                deviceResources: backend.deviceResources, uploadBufferArena: backend.uploadBufferArena,
                format: target.pixelFormat, size: SIMD2(Int32(target.width), Int32(target.height)),
                colorSpace: .sRGB, workingColorSpace: .sRGB)
            for _ in 0..<2 {
                receiver.clear(with: .green)
                receiver.finish()
                let firstPass = commands.descriptors.count
                XCTAssertEqual(RBDisplayList.render(contents, params: params, textureFactory: { target }), .rendered)
                let expected = scale == 1 ? SIMD2(45, 23) : SIMD2(82, 42)
                XCTAssertTrue(commands.descriptors.dropFirst(firstPass).contains { pass in
                    guard let texture = pass.colorAttachments.first?.renderTarget else { return false }
                    return SIMD2(texture.width, texture.height) == expected
                })
                XCTAssertEqual(contents.rootLayer.items.map(ObjectIdentifier.init), items)
                XCTAssertEqual([child.firstFilter, child.firstFilter?.next, child.firstFilter?.next?.next]
                    .map { $0.map(ObjectIdentifier.init) }, filters)
                try assertPreparedFrameRoot(contents.rootLayer, scene: 4, scale: Float(scale))
            }
            complete(commands)
            let encoded = scale == 1 ? frameInitializedReferences[4]! : generatedScaleReferences[4]
            let stream = OutputStream.toMemory()
            guard case .success = decompress(input: InputStream(data: try XCTUnwrap(Data(base64Encoded: encoded))),
                                            output: stream, algorithm: .zstd)
            else { return XCTFail("Invalid generated image reference") }
            let reference = Array(try XCTUnwrap(stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data))
            let pixels = try readGraphicsRGBA8(target, device: device)
            XCTAssertEqual(pixels.count, reference.count)
            XCTAssertLessThanOrEqual(zip(pixels, reference).map { abs(Int($0) - Int($1)) }.max()!, 2)
            if let folder = ProcessInfo.processInfo.environment["VUI_FRAME_GENERATED_IMAGE_CAPTURE_DIRECTORY"] {
                let directory = URL(fileURLWithPath: folder)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try Data(pixels).write(to: directory.appendingPathComponent("root-4-scale-\(Int(scale)).rgba"))
            }
            withExtendedLifetime(contents) {}
        }
    }

    func testPublishedThresholdMaskUsesScalarTaskCoordinates() throws {
        for scale: CGFloat in [1, 2] {
            let pixelSize = size * scale
            let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(device.renderQueue()?.makeCommandBuffer()))
            var environment = EnvironmentValues()
            environment.disableMSAA = true
            let receiver = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: environment,
                viewport: CGRect(origin: .zero, size: pixelSize), contentOffset: .zero,
                contentScaleFactor: 1, resolution: pixelSize, commandBuffer: commands))
            var source = receiver.recordingContext(size: size)
            source.recording!.builder.setProfile(.init(rawValue: 1))
            source.scaleBy(x: scale, y: scale)
            framePaint(&source, scene: 3)
            let contents = try XCTUnwrap(source.recording!.moveContents().contents)
            let backend = receiver.drawingBackend
            let target = backend.renderTargets.backdrop
            let params = RBRenderParams(frame: backend.renderFrame, commandBuffer: commands,
                deviceResources: backend.deviceResources, uploadBufferArena: backend.uploadBufferArena,
                format: target.pixelFormat, size: SIMD2(Int32(target.width), Int32(target.height)),
                colorSpace: .sRGB, workingColorSpace: .sRGB)
            let rendered = RBDisplayList.render(contents, params: params, textureFactory: { target })
            complete(commands)
            XCTAssertEqual(rendered, .rendered)
            let mask = commands.descriptors.compactMap { $0.colorAttachments.first?.renderTarget }
                .first { $0.pixelFormat == .r16Float }
            XCTAssertNotNil(mask)
            guard rendered == .rendered, let mask else { continue }
            let extent = scale == 1 ? SIMD2(13, 12) : SIMD2(24, 22)
            XCTAssertEqual(SIMD2(mask.width, mask.height), extent)
            let staging = try XCTUnwrap(device.makeCPUAccessible(texture: mask))
            let pointer = try XCTUnwrap(staging.contents())
            let data = Data(bytes: pointer, count: mask.width * mask.height * 2)
            let actual = Array(data.withUnsafeBytes { $0.bindMemory(to: Float16.self) })
            let expected: [Float16] = (0..<(mask.width * mask.height)).map { index in
                let x = index % mask.width
                let y = index / mask.width
                if x == 0 || y == 0 || x == mask.width - 1 || y == mask.height - 1 { return 0 }
                if (y == 1 || y == mask.height - 2) &&
                    (x == 1 || (scale == 2 && x == mask.width - 2)) { return 0.5625 }
                return 1
            }
            XCTAssertEqual(actual, expected)
            let encoded = scale == 1 ? (frameInitializedReferences[3] ?? frameReferences[3]) : generatedScaleReferences[3]
            let stream = OutputStream.toMemory()
            guard case .success = decompress(input: InputStream(data: try XCTUnwrap(Data(base64Encoded: encoded))),
                                            output: stream, algorithm: .zstd)
            else { return XCTFail("Invalid generated image reference") }
            let reference = Array(try XCTUnwrap(stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data))
            let pixels = try readGraphicsRGBA8(target, device: device)
            XCTAssertEqual(pixels.count, reference.count)
            XCTAssertLessThanOrEqual(zip(pixels, reference).map { abs(Int($0) - Int($1)) }.max()!, 2)
            if let folder = ProcessInfo.processInfo.environment["VUI_FRAME_GENERATED_IMAGE_CAPTURE_DIRECTORY"] {
                let directory = URL(fileURLWithPath: folder)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                let name = "mask-3-scale-\(Int(scale))"
                try Data(pixels).write(to: directory.appendingPathComponent(name + ".rgba"))
                try data.write(to: directory.appendingPathComponent(name + ".r16"))
            }
            withExtendedLifetime(contents) {}
        }
    }

    func testSingleThresholdBeforeBlurUsesPreparedFrameTasksWithoutHalfFeatures() throws {
        try checkSingleThresholdBeforeBlur(disableHalf: true)
    }

    private func checkSingleThresholdBeforeBlur(disableHalf: Bool) throws {
        if disableHalf {
            device = GraphicsDeviceContext(device: GraphicsDeviceFeatureMask(device.device,
                features: device.device.features.subtracting([.float16Arithmetic, .float16InputOutput])))
        }
        let data = try XCTUnwrap(Data(base64Encoded: frameInitializedReferences[2]!))
        let stream = OutputStream.toMemory()
        guard case .success = decompress(input: InputStream(data: data), output: stream, algorithm: .zstd)
        else { return XCTFail("Invalid frame reference") }
        let reference = Array(try XCTUnwrap(stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data))
        for msaa in [false, true] {
            var first: [UInt8]?
            for replay in [false, true] {
                let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(device.renderQueue()?.makeCommandBuffer()))
                var environment = EnvironmentValues()
                environment.disableMSAA = !msaa
                var receiver = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: environment,
                    viewport: CGRect(origin: .zero, size: size), contentOffset: .zero,
                    contentScaleFactor: 1, resolution: size, commandBuffer: commands))
                receiver.clear(with: .clear)
                if replay {
                    var source = receiver.recordingContext(size: size)
                    framePaint(&source, scene: 2)
                    let contents = source.recording!.moveContents()
                    let original = contents.items
                    let alpha = original.map(\.alpha)
                    let styles = original.map { $0.style.map(ObjectIdentifier.init) }
                    contents.draw(in: receiver)
                    XCTAssertEqual(contents.items.map(\.alpha), alpha)
                    XCTAssertEqual(contents.items.map { $0.style.map(ObjectIdentifier.init) }, styles)
                    for (before, after) in zip(original, contents.items) { XCTAssertTrue(before === after) }
                } else {
                    framePaint(&receiver, scene: 2)
                }
                let target = receiver.backdrop
                complete(commands)
                let key = "scene-2-msaa-\(msaa)-replay-\(replay)" + (disableHalf ? "-float" : "")
                let passes = Array(commands.descriptors.suffix(4))
                XCTAssertEqual(commands.descriptors.count, replay ? 5 : 6, key)
                for (index, pass) in passes.enumerated() {
                    let texture = try XCTUnwrap(pass.colorAttachments.first?.renderTarget)
                    XCTAssertEqual(SIMD2(texture.width, texture.height), index < 3 ? SIMD2(21, 20) : SIMD2(24, 20), key)
                }
                let blurPasses = commands.encoders.suffix(4).dropFirst().dropLast()
                XCTAssertEqual(blurPasses.map { $0.drawScissors.count }, [1, 1], key)
                let pixels = try readGraphicsRGBA8(target, device: device)
                XCTAssertEqual(pixels.count, reference.count)
                XCTAssertLessThanOrEqual(zip(pixels, reference).map { abs(Int($0) - Int($1)) }.max()!, 2, key)
                if let first { XCTAssertEqual(pixels, first, key) } else { first = pixels }
                if let folder = ProcessInfo.processInfo.environment["VUI_FRAME_SINGLE_THRESHOLD_CAPTURE_DIRECTORY"] {
                    let directory = URL(fileURLWithPath: folder)
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    try Data(pixels).write(to: directory.appendingPathComponent(key + ".rgba"))
                }
            }
        }
    }

    func testSurfaceCallbacksPreserveNativeLayerAndFilterOutputs() throws {
        for scene in 0..<6 {
            let compressed = try XCTUnwrap(Data(base64Encoded: frameInitializedReferences[scene] ?? frameReferences[scene]))
            let stream = OutputStream.toMemory()
            guard case .success = decompress(input: InputStream(data: compressed), output: stream, algorithm: .zstd)
            else { return XCTFail("Invalid frame reference") }
            let reference = Array(try XCTUnwrap(stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data))
            let receiver = try context()
            let surface = RenderBackend.Surface(inputs: receiver.storage.inputs, environment: .init()) { context in
                XCTAssertNil(context.storage.backend)
                var context = context
                framePaint(&context, scene: scene)
            }
            surface.draw(in: receiver)
            let target = receiver.backdrop
            complete(receiver.commandBuffer)
            let pixels = try readGraphicsRGBA8(target, device: device)
            XCTAssertEqual(pixels.count, reference.count)
            let maximum = zip(pixels, reference).map { abs(Int($0) - Int($1)) }.max()!
            XCTAssertLessThanOrEqual(maximum, 2, "surface scene \(scene)")
            if let folder = ProcessInfo.processInfo.environment["VUI_FRAME_SURFACE_CAPTURE_DIRECTORY"] {
                let directory = URL(fileURLWithPath: folder)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try Data(pixels).write(to: directory.appendingPathComponent("\(scene).rgba"))
            }
            withExtendedLifetime(surface) {}
        }
    }

    func testNativeLayerAndFilterOutputsAcrossReplayAndMSAA() throws {
        for scene in 0..<6 {
            func reference(_ encoded: String) throws -> Data {
                let compressed = try XCTUnwrap(Data(base64Encoded: encoded))
                let stream = OutputStream.toMemory()
                guard case .success = decompress(input: InputStream(data: compressed),
                                                  output: stream, algorithm: .zstd) else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                return try XCTUnwrap(stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data)
            }
            let shared = try reference(frameInitializedReferences[scene] ?? frameReferences[scene])
            // Each direct child of scene 5 has its own attachment. The
            // recorded siblings share one attachment with different quad origins.
            let direct = scene == 5 ? try reference(frameSeparateSiblingReference) : shared
            var first: [Bool: [UInt8]] = [:]
            for msaa in [false, true] {
                for recorded in [false, true] {
                    var root = try context()
                    root.environment.disableMSAA = !msaa
                    if recorded {
                        var recording = root.recordingContext(size: size)
                        framePaint(&recording, scene: scene)
                        recording.recording!.moveContents().draw(in: root)
                    } else { framePaint(&root, scene: scene) }
                    let target = root.backdrop
                    complete(root.commandBuffer)
                    let pixels = try readGraphicsRGBA8(target, device: device)
                    let reference = recorded ? shared : direct
                    XCTAssertEqual(pixels.count, reference.count)
                    let maximum = zip(pixels, reference).map { abs(Int($0) - Int($1)) }.max()!
                    XCTAssertLessThanOrEqual(maximum, 2, "scene \(scene), recorded \(recorded), msaa \(msaa)")
                    if let prior = first[recorded] {
                        XCTAssertEqual(pixels, prior, "scene \(scene), recorded \(recorded)")
                    } else {
                        first[recorded] = pixels
                    }
                    if let folder = ProcessInfo.processInfo.environment["VUI_RENDER_FRAME_CAPTURE_DIRECTORY"] {
                        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
                        try Data(pixels).write(to: URL(fileURLWithPath: folder).appendingPathComponent(
                            "scene-\(scene)-recorded-\(recorded)-msaa-\(msaa).rgba"))
                    }
                }
            }
            if scene != 5 {
                XCTAssertEqual(first[false], first[true], "scene \(scene)")
            }
        }
    }
}

private final class FrameCanvasProfile: ViewGraphFeature {
    func modifyViewInputs(inputs: inout _ViewInputs, graph: ViewGraph) {
        inputs[UsingGraphicsRenderer.self] = true
    }
}

private func frameThreshold(_ context: inout GraphicsContext, x: CGFloat = 3) {
    context.addFilter(.alphaThreshold(min: 0.25, max: 0.75, color: .red))
    context.fill(Path(CGRect(x: x, y: 3, width: 11, height: 10)),
                 with: .color(.white.opacity(0.5)), style: .init(antialiased: false))
}

private func framePaint(_ context: inout GraphicsContext, scene: Int) {
    context.fill(Path(CGRect(x: 0, y: 0, width: 24, height: 20)),
                 with: .color(.blue.opacity(0.3)), style: .init(antialiased: false))
    switch scene {
    case 0:
        frameThreshold(&context)
    case 1:
        context.drawLayer { layer in frameThreshold(&layer) }
    case 2:
        context.drawLayer { layer in
            layer.opacity = 0.7
            layer.addFilter(.blur(radius: 1))
            frameThreshold(&layer)
        }
    case 3:
        context.clipToLayer { layer in frameThreshold(&layer) }
        context.fill(Path(CGRect(x: 1, y: 1, width: 22, height: 18)), with: .color(.green))
    case 4:
        context.drawLayer { outer in
            outer.opacity = 0.6
            outer.addFilter(.blur(radius: 1))
            outer.drawLayer { inner in
                inner.addFilter(.blur(radius: 1))
                frameThreshold(&inner)
            }
            frameThreshold(&outer, x: 9)
        }
    case 5:
        context.drawLayer { layer in
            layer.addFilter(.blur(radius: 1))
            frameThreshold(&layer)
        }
        context.drawLayer { layer in
            layer.addFilter(.blur(radius: 1))
            frameThreshold(&layer, x: 9)
        }
    default: fatalError()
    }
}


// Scene 5's independently submitted children, source-over in draw order.
private let frameSeparateSiblingReference = "KLUv/WCABl0NACQSAClNTQEpTU4CKU1PAypNTwgqTVMMKkxVDipMVw8QKkxYEitMWRcrTFwaK0tfHCtLYBwrTGEYKkxeEypMWg8KKUxUBClNUCsrSmtBLUh6Si1JgUwuSIJOLkiDVy9HimovRpd6MEWigDFFpn8xRaVxMEacXC5HjU8uSIRILUh/NSxKchcqS10qLEpqay9GmJ0zQ7uvM0HHsjNBybQzQcu/NUDS0jU/4OE3PurnNj7u5TY+7dg1P+TCNEDUtTNBzMqxNELJqDNCwn0wRKQLKU1VDSpMVkEuSXqdMkO72zY/5u03PfLwNz718Tc+9vQ4Pvj5Nz37/Tg9/v44PP76OD379Dg99/HvOD704jc/6w4qTVdKLkmB7jc98zk9/v84PP/+PbM6qKFWlElTkpI6OUBgCCDlHFGUIlISTWhBQUrK/8o1iVfFaEl/nKQfIdEeu+lHLeXHm9aMV/PC9vnuy9ny9fdPNDqrx564F7rnuXbvcZc8/oiegh0aAmNUy/Rz1gwcinLT8d4qT7HHFXaxfpzPKUALX74GVr7E/WrECKDe3sSj0QvCUa/Y+M0="

// These scenes read derivative helpers at the packed attachment boundary.
// Use the explicitly zero-initialized result, independent of allocation history.
// Keep the original first-call images below for initialization diagnostics.
private let frameInitializedReferences: [Int: String] = [
    2: "KLUv/WCABmUIAJQJAClNTQEAAilNTwYpTVEIKk1TCipMVAspTQcpTFIDKU1PCypMVR4qS2IuK0ptNCxKcTUsSnIyLEpwJStLZxAqTFgdK0thSy1IgW4wRpp7MEWifTBFpHwwRaN2MEafWC5HiggpTVIBCSpMUy4sSm1uL0aamTJDuKYzQsGoM0LCp54zQ7wKKk1UNC1KccGxNEHJsgspszRByqilLKARognQTJhImTUGQAgJZrS2AaSHyqPlqY+TKR4hJz2WJj6KJh3viaYVR0Zra4ufxRXGTXEW2GPBF5un9gS7t8AkDwB2GrcMeCRdxnbXGrAEUcZon1zFwLsH/yZ41ipOv9h6hfJfaXy2QgrNsIGX5wE=",
    4: "KLUv/WCABvURAMQZAClNTQEpTU0CKU1OAylNTwQqTVAFKVEGAylNTgIATwYpTFELKk1VESpMWRQqTFsVKktcFhcqS10ZKktfHCtLYWAbKkxgFypMXVgMKU1VCilNUwkIKUxTEB8rS2MsLEpsMyxKcTYsSXM4LEp0Py1KeEstSYFWLkiIWC5Ii1RKLkiBPi1JeDQtSXEvLEpuLixKbSssSmsgDipMVzosSXVQLkiFXC9HjmEvR5BlL0aTcjBFnIkxQ62cM0K6oDJCvZwyQrqPMkSxfzBFpp1tL0aZay9Gl2UvR5NLLUiBBylNUgQpTFAsLEtsUC1HhW4vRpp9MESlgzFEqIcxRKyWMkO2sTNBycM1QdXGNEDYwTRB1LU0QcukM0LAmDJDt5IyRLOQiAgpTVN9MEWljjFEsKczQsHANEDTzzU/3tE1QN/LNUDbvjVB0q4zQcagM0O9mjJDuZgJURQrTFs2LEpzgjFFqJecMkO6qjNCxMM0QNXSNj/g1DY/4c01P92vM0LHoTJCvpuZsjdiL0aRqZQyQ7SdMkO7qzNCxcQ0QNbOAEWo4bHoTASEMBFpi8VACACQKjsCgqEQC42Qinfiv4nhxkCg9auVao+W0I+T1o+Q6sdK9KO0gXHYjxD6TSHzi9aNPm4vREBxnDMeZ5gllN/IxccIfoEv6ZUPFxlgtsO7uXDm4CvXUS53pvPSeu5eQPDI53nu8PVxu3yBMhqnR0MedW5myHbvHK7suQ8zmv2K0IkAHxWQzKKfPsS9gK3A5xk=",
]

private let frameReferences = [
    "KLUv/WCABn0BAIAAKU1NjzFEsf44PP7/ODz/CQCZrgopu2QVGismRBtDBb5EW1fI1TpBQPIS6iUC",
    "KLUv/WCABn0BAIAAKU1NjzFEsf44PP7/ODz/CQCZrgopu2QVGismRBtDBb5EW1fI1TpBQPIS6iUC",
    "KLUv/WCABnUIALQJAClNTQEDKU1PAilNTwYpTVEIKk1TCipMVAspTQcpTFIBCypMVR4qS2IuK0ptNCxKcTUsSnIyLEpwJStLZxAqTFgBKU1NHStLYUstSIFuMEaaezBFon0wRaR8MEWjdjBGn1guR4oIKU1SBAkqTFMuLEptbi9GmpkyQ7imM0LBqDNCwqeeM0O8CipNVDQtSnHBsTRBybKzNEHKqKUwoGGiaEk5ZuQYMA7BTHIOlZtaoyW6j5MpHiFNPXZPfdROOt6nmlAaBy1ZWPw8VgkiTIPjlC37hevZnrW3V22Tx2G7CFsFPgJdsp71B3CGVMZJzq3eR+4cFAqxyJBPtkbLTdd3XetnBv//ibtGUuBVZg==",
    "KLUv/WCABk0BAGAAKU1NHYJUsTTHWf8IgHCjxQOZrpqyS1Y1Vsx8Y6hbrVyt8wFJCfX+",
    "KLUv/WCABv0TAHQbAClNTQECKU1OAylNTwQqTVAFKVEGAylNTgIAAilNT08GKUxRCypNVREqTFkUKkxbFSpLXBYXKktdGSpLXxwrS2FgGypMYBcqTF1YDClNVQopTVMJCClMU04QHytLYywsSmwzLEpxNixJczgsSnQ/LUp4Sy1JgVYuSIhYLkiLVEouSIE+LUl4NC1JcS8sSm4uLEptKyxKayAOKkxXOixJdVAuSIVcL0eOYS9HkGUvRpNyMEWciTFDrZwzQrqgMkK9nDJCuo8yRLF/MEWmnW0vRplrL0aXZS9Hk0stSIEHKU1SAwQpTFAsLEtsUC1HhW4vRpp9MESlgzFEqIcxRKyWMkO2sTNBycM1QdXGNEDYwTRB1LU0QcukM0LAmDJDt5IyRLOQiAgpTVN9MEWljjFEsKczQsHANEDTzzU/3tE1QN/LNUDbvjVB0q4zQcagM0O9mjJDuWsvRpgJURQrTFs2LEpzgjFFqJecMkO6qjNCxMM0QNXSNj/g1DY/4c01P92vM0LHoTJCvpuZsjdiL0aRqZQyQ7SdMkO7qzNCxcQ0QNbODClMFxgaHR0qSmFUCgFRBylMUggETFuowT2Aq4QhKCBQGMZwiIAQrjpCeqFAUREJyCSUGErKq6w5BjH0TJ/nOvKL660yWtYA9+ObE6dtvMlZPDKX5mfhfSLv99nlDFYzjr3zPBLzR9jlxxLkR3EX49D8SJXPtIx5WbYBhfuCKRrHX9fYidmS8ZG7KD8WvESuOuM6A5z31m5doHPttfZYLRWn6MHSs/XCQ6OZT7EOLz9ut7kgjOiXoQYB1b3O5Wu7sq76OB/KIflqaElR5Yc/MF3/TsafX3RjFxOfAQ==",
    "KLUv/WCABpULADQNAClNTQEpTU4CKU1PBClNUAopTFQOKkxXDypNWBAqTVkSKk1aFytNXRorTGAbK0tgXxIrTVkQFypLXTUsSnJILUh/TC5Igk4uSINXL0iKai9Gl3owRaJ/MEamejFFolcuR4oLKU1VfTBEpKgzQsKxNEHJsjNBybQzQcu/NUDS0jU/4OE3PurmNj3t4TY+6r80QNK0NEHLyg4qTVfiNz/r7zg+9PA3PvXxNz729Dg++Pk3Pfv9OD3+/jg8/vk4Pfv0OD338Tc99f45Pf7/ODz//rM9/kyowV5kCEBEXBAEACDAGIOYMGJ4BshYI2RCFFo4+d/pGom7jtFS+XGS/wjp9th+P6ofdlwuZ+zhbv4N+Lyn0OVXT6T9NsecLDFgn78HIMBy950nHr7RWR7SHzu1ZJitqbsMj/UxHIgxm0wuNbD3eTnX6zGKr/ubiZdDbOrhj5AYre2cWWXB8C3rbtf/0QRZbcu29eR6NAd8Ah2BLwU=",
]

private let generatedScaleReferences = [
    "KLUv/WAAHeUAAEAAKU1N/zg8/wUAZXI+ZHn4PuT2QkGAiUTiv0Q=",
    "KLUv/WAAHeUAAEAAKU1N/zg8/wUAZXI+ZHn4PuT2QkGAiUTiv0Q=",
    "KLUv/WAAHZURACQOAClNTQEATgIpTU8DKU1PBClMUAYpTVEGKUwHKUxSAwILKUxVDipMVxEqTFkSWlkJKkxTECpMWBgrS14fK0tiJCtLZicrSmgoLEppHStLYSssSms3LEp0QC1JekUtSH1HLUh+f34BCypMVSsrSmtTLkeHYC9GkGcvRpVqL0aXajBGl2swRphsL0aYfTBFpIUxRKqJMUStiosxRK4kLEtmkDFDsZoyQ7meMkK8oDJDQr0nLEpoZzBGlYUwRKqlM0LAqTNCw6szQsSsM0LFWokwRK2uM0HHsDNByLE0QcmyszRByoCzqCEXQiHREJADMMCISiMOATLQCgBKCIQgXoifEkAgIAFWtQBQAvxD1/x3tRuu7iAMUW92WDodYCh6+8NPtPuQ0/mHmRz8oaUjh5OcEENIrYd1YWtDPhzz8+aL9K9NfKAJ8mxZvCoMnfi9fHDYz40vKInLJJ6oBXJsH95/8PfxE0O+nH9efBzw7w7zaV/oPqJh8t6lgzz05vvEx+WDQ39ueuEDrz4IfWt7wU/ajyE/7q9PPi48HPzy6qnoQvn//TcGVni7PcGfbo0hN+9OHy4eHvrx5kXqUFLf/BezTk7JsYuHkHHo28nHy0OHft54YRRe1qcTDsK/N71OfFw+HC4/PAjkJz/+h9l2vNai3qc/Lh4cajvYHVD8ds97lrzk/MvlwRwyQQLhfPtnvVMPP7x66uVBDcL2ACG9xrvo9vQmYhhXvT0fl4YXDDhi/6k=",
    "KLUv/WAAHX0BAGAAKU1NHYJUsTTHWf8KgJBj8zW6fyUzc/4aMkxLOnx+7HMOq2xvXmFNAnSR+O8P",
    "KLUv/WAAHR0yACY75TUAXIMBGHvBzVLNdY3NB4fA6WLqmtjYoNORmpzoKVa0KIqiKErk/39iWZZlaX1BvbCM+DVFF9QA0gDYAPZVftJU+WmkkZ8eZOimC0M31xe6mZqnk16aTbpZkku7yYPgCGn/DiAo7eWFJd3kcaGXHJr08pNMuvlb7CWHpb3UoKSXF1TsZYUUe0lhggQUexkBxf4jnNhLCEn73zGxlw6EeLKAz4iepKnx4QkM8aSBI0/mEO0/QdH+FxjtX2f/DY74z8CI/zoLivivgCjBkf85Jfh/YIj/BoT4TyCoJ3F+etKGZkZmpsanJ21++n8DxH+coBsgnuT/gJ/+2/jwZI0MAJleAA2JnhQwMyKACJm+JwEETm22GvVWr1dy9Jp1hF550NEsWB3Nio3ZzasY3bx+zdHr1lutXq3VaQwyG8nrRouOPG50iOtGhbRw9CcLR0XcUzF0k03ayx2gnrxB4v+DKN3sIJWfH2rkJogQU7lprMpNWMbCzTsHfvJb9/nTdaNEYnd6osxOlc7S7NRJzVaf0mr1Cc1OmcruVAnsTk1w4WhQDhzlb+RWOX7GVfkJU0nl5geo3HxRHhkjvtRJ4ssdCyuUWOglhgxLermB6SkqNz1M5WcIqxyVbdxY+Ilj4Sh+Az8DLdzgYezi+V2BXyhb4LfQsAv8HmqBXcLF2AU0jF07ODsj9bpjhg4kSei166tuXsPwZrZsb2bXAGV2SKBh3NpRiV09xdj9W3RiBXabJMJu32Hc3j2R2zi9mUVTQq9ecrSaFVerWFZUMMhmaAqA3ehRk1utSgWp1RpCanVqCFyt2ihSqzi46ug1LG9mz/xm1s2JzMYJyq0RQrk9Qhi3SQblFkmg3Mr9yayQJfNaNkerWlVstgqlZqcvzOzURQ8QQf3H4bm1bvRo9HWnR2F3mjR2pynK7JRFmq0GYwChyG0RN768mR2DO8pEBv2k9CyOMb5XxBh7rESpa7sqIYFsjU+W5+7cw0QrXGC3sArs/tER6ZNbth/nWd7MqvHNLBC/uXUTTIzdPizwG/gFfhHDwD1VxBjfxTDGniqIWuCXULHwjU9ugfhw0k0zx+tOjdzqVMosb09m1/pkti1u5aLEbR0i7O5tMb6FXozvFDDGV/GL8U30Ar9SssCuIJX41ROM2zk/uQ2SJ7dodzQ7poRmv7ZuFGjFblroutMjm51C0dErmA88miVbMrM/mMysWVrf3LY1kQOBXajBuZECCAYAkABAAKGQAQAwsG0FEsKJVERAACACAIEAACLJg4CkgIDgAMwAZMYY+Z85YKT5A/7jXr1DfVZ5VFDg0PE0dbj4mxsiXs8NC9/2hoK/ueFXem/IVRscZnV7Q6v033CqdjiEur5hlZ4cim1hOIephuzFyLHLldFwzht0LiD0D3zX7bIYp7k8gg2ePPdlO36R7IgEXtqdlkPwohOzarwz3Xf08VsG/kicqZx+NjtPDqFd6V8/sPeRc47wobSYs5//36g76YqL++R3tU/q7/fmBD4ar41rkEeSD3DYNKbqCH4dd8yLPYG0SXTUDnPbEq8sEn4b71DfWeuJn8GN4N3/fG+9oeeh1+AvUH1HojuFcCjbhNt1tujsrOGQXTBeFlQtek+SVezP0PKGbvlH9lQ3tl8g11CdRP7BO6RXxN9E6d/VkVJ3IvPf+XLS5SrQmDCmfsAI3XHejhNwpk/gF/b0xnzIvvY156gj7SXFKR/uI/VEdegtynGe8FW9XTidUIPfz4T2G/J7t2bJF/jUehBeoD/Yi2/4Heo13od/wCoyhEb2alsEHOfjEV4uD6PG1OLd2kqa+iPqh5wAX8o82cMbc4d9LV88XPCHyeI4ysvAw8Z5LBd+/Gnyn9W3/y84njI3IT4oHMb9gXsYreki7hh3lY0Q9P/ew4DWOObrcGY1SFrhU7ZGFsi3WVf6/fbM4Tj9Knjmmq5tZxwgdOprPxSs2d/4D93H+ecP+wO33JU5/W335ud5fQQv7/WP8uFnVJ6LhwUbgPuIPgVPcZl93UtbvDOHk8rIvjr9ITxksQRxch3dLI1h9VV1vy+xLVl1dOAaBiqA+a2ihFTIannizHVAxn9dWsBbMwrNY6nlH3PuyMVo0mH7G6PLaZcjgr3DVxQcXl9zctE=",
    "KLUv/WAAHY0jAIQnAClNTQEpTU4CKU1PAClNTUxNTgMqTU8EKk1QBSpMTVAGKk1RBQIEKU1QBilMUQgqTVMJKkwKKUxUCylMVQwpS1UOKUxXEClLWBIqTFkTKktaFClLW1oQKUxYFCpMWxgqTF4ZK0tfGhsrS2AdK0thHytKYyMrSmUoK0ppLCxKbDAsSm4wLUpvMS1JMB0sS2ENKkxWFypLXSIsS2UsLEtsMyxKcTcsSXM4LEl0OS1JdTotSXY7LUh2Pi1IeEMuSHxLLkeBUy9Hh1svR41hL0aRZC9Gk5IpK0tqPS1JeE8tSIRcLkeNYmVmL0aUZ2gvRpZsL0WYdDBFnn8wRaWLMkOulTFDtZ0yQ7uhM0K9ozJCvqEyQr2LMUSupnQvRZ5sL0aYlSpNECpMWD0sSXh3MEWgiTFErZMxRLSXMkK2mDNDt5kyQ7iaM0O5mzJCup8zQ72nM0LBsTNByb40QdLJNUDZ0DU/3tQ1P+HVNj7i1TY/4tQ2P+HQNj/evjRA0bE0QcmnNELBnzNCvLm4FCtMW5oxQrmyxDRA1sU0QNfGNUDXyDRA2Mo1QNrYNT/j4TY+6ug2Pe/uNz3z8Dc99fI3PfbyNz728Dc+9e42PvPoNj7v0DVA3tkzLUpxWy5Ijc01P9zcNj/n4jY+6+Q2PuzlNj7t5jY+7ufqNz7x7jc+8/M3Pff3Nz36+jg8/Ps3Pf38Nzz9/Dg9/fs4PP36Nzz75+Y3LUlzYi5GkZMyRLS+M0HS7Dc+8vQ4Pff1OD349jg9+fc5Pfr5Nz37+zk9/P3+ODz+/jg9//84PP///v09/Pk4Pfv3OD36OC1JdJczQ7bEM0DW+fv9Nzc3O8aBFaiBGoACBAAICFAgCAhRDAQgRqpFHLLojsAwAYBEMBANRBBOlIQIICG4AB0CtDF0RXPrweGq9NwQVU1uWKrrDUWl5Yavtt6Q1Rscpqr1hqa24HDUQxyCqhXD2lrAhnL3xYlvL+Lq1ThB48inubWqDHWJRwf+cf/VqU/4YFjeFLayT+f6yK4wHTXOH227uzRcTR/wXUaLQ3/q0qMP+Xnv1amfYbAPw2cvvRQeFrD/zJVjG3gbP0F130LDF64c4ebBxbFLJ8NoGuoUny79yIE/7r1+6hP4uPe38jncNIGjW+47W6plp6ya8v80JuJQr5zyw4UeOPCn+9dOPzMPPxcOdz8epyT4Ks9eb14WOxBXz/vjY6Shp/rkggcf+PHeq1OfGTtdx8n/rwSc5dmIb9Y/POhP3Ko5s2xot7xywg8XenDAH+5fOf20lyGPQcSpmDeO6R3ONBb/9JUTP7zgAQf8vP/6lHpzPDaHW9/z0y8nBgy0WT5e6YBO3uQqujFb1E8veODAH+69Ov2bHzv8n9v3n+IT58GTZsbtqueeT/nwwgce8OP+K3TTD3v/q/P+uKSHiQ4W83mZyz3PX26Zjw70g+aJl/1/6z2cep8wDkwlRoJXHWw3YU/wHvDe4BOgP+pJITw4nCpAts/D/TnfN+ktgJ4AnugvKg==",
]
