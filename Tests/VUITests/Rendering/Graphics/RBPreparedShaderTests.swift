import Foundation
import XCTest
@testable import VUI
import VVD

private extension RBDevice.Device {
    func compileShader(_ closure: RBCustomShader.Closure,
                       usage: VUI.Shader.UsageType) throws -> RBFunction {
        try RBFunctionLibrary.compileShader(device: self, closure: closure, usage: usage)
    }
}

extension RBPreparedShaderTests {
    private final class LastPipelineDevice: @unchecked Sendable {
        // Only the release worker mutates this after publication.
        var owner: RBDevice?
        init(_ owner: RBDevice) { self.owner = owner }
    }

    @inline(never)
    private func preparePipelineForDeviceRetirement(graphics: GraphicsDeviceContext)
        throws -> (LastPipelineDevice, DispatchQueue, WeakModule) {
        let owner = RBDevice(device: graphics.device)
        owner.rbDevice.queue.sync {}
        let resources = try XCTUnwrap(RenderDeviceResources.sharedInstance(
            commandQueue: XCTUnwrap(graphics.renderQueue()), renderDevice: owner.rbDevice))
        let pipeline = try XCTUnwrap(resources.renderState(shader: .vertexColor,
            colorFormat: .rgba8Unorm, depthFormat: .invalid, blendState: .opaque, sampleCount: 1))
        return (LastPipelineDevice(owner), owner.rbDevice.encoderQueue, WeakModule(pipeline as AnyObject))
    }

    @MainActor
    func testDeviceRetirementKeepsActualPipelineUntilPriorEncoderWorkReturns() async throws {
        try await withGraphicsTestDeviceContext { graphics in
            let (lease, encoderQueue, pipeline) = try preparePipelineForDeviceRetirement(graphics: graphics)
            let entered = DispatchSemaphore(value: 0)
            let releaseEncoder = DispatchSemaphore(value: 0)
            let releaseStarted = DispatchSemaphore(value: 0)
            let releaseReturned = DispatchSemaphore(value: 0)
            encoderQueue.async {
                entered.signal()
                releaseEncoder.wait()
            }
            XCTAssertEqual(entered.wait(timeout: .now() + 5), .success)
            defer { releaseEncoder.signal() }
            DispatchQueue.global().async {
                releaseStarted.signal()
                lease.owner = nil
                releaseReturned.signal()
            }
            XCTAssertEqual(releaseStarted.wait(timeout: .now() + 5), .success)
            let early = releaseReturned.wait(timeout: .now() + 0.1)
            XCTAssertEqual(early, .timedOut)
            XCTAssertNotNil(pipeline.value, "Earlier encoding must finish before the Device's pipeline storage retires")
            releaseEncoder.signal()
            if early == .timedOut {
                XCTAssertEqual(releaseReturned.wait(timeout: .now() + 5), .success)
            }
            XCTAssertNil(pipeline.value)
        }
    }

    private final class PipelineCountingDevice: GraphicsDeviceFeatureMask, @unchecked Sendable {
        struct Created {
            weak var state: AnyObject?
            let fragment: String
        }
        private let pipelineLock = NSLock()
        private var created: [Created] = []
        var pipelines: [Created] { pipelineLock.withLock { created } }

        override func makeRenderPipelineState(descriptor: RenderPipelineDescriptor,
                                             reflection: UnsafeMutablePointer<PipelineReflection>?) -> RenderPipelineState? {
            let state = super.makeRenderPipelineState(descriptor: descriptor, reflection: reflection)
            if let state {
                pipelineLock.withLock {
                    created.append(Created(state: state as AnyObject, fragment: descriptor.fragmentFunction!.functionName))
                }
            }
            return state
        }
    }

    @MainActor
    func testImageStoreSelectionUsesTheWrittenAttachment() async throws {
        try await withGraphicsTestDeviceContext { base in
            let device = PipelineCountingDevice(base.device,
                features: base.device.features.subtracting(.float16InputOutput),
                enforceHalfStageIO: true)
            let queue = try XCTUnwrap(device.makeCommandQueue(flags: .render))
            let resources = try XCTUnwrap(RenderDeviceResources.sharedInstance(commandQueue: queue))
            func fragment(_ shader: _Shader, _ color: PixelFormat, _ blend: BlendState,
                          layer: PixelFormat? = nil, samples: Int = 1) throws -> String {
                let state = try XCTUnwrap(resources.renderState(shader: shader,
                    colorFormat: color, depthFormat: .invalid, blendState: blend, sampleCount: samples,
                    hasPassAttachments: layer != nil || shader == .primitiveMaskedColor,
                    layerFormat: layer ?? .rgba8Unorm,
                    colorOutput: layer == nil ? 0 : 2))
                return try XCTUnwrap(device.pipelines.last { $0.state === (state as AnyObject) }).fragment
            }
            for format in [PixelFormat.rgba8Unorm, .bgra8Unorm] {
                XCTAssertEqual(try fragment(.imagePrimitive, format, .opaque), "primitive_image_unorm8")
            }
            for format in [PixelFormat.rgba16Float, .rgba8Unorm_srgb, .bgra8Unorm_srgb, .r16Float] {
                XCTAssertEqual(try fragment(.imagePrimitive, format, .opaque), "primitive_image")
            }
            XCTAssertEqual(try fragment(.imagePrimitive, .rgba8Unorm, .opaque, samples: 4),
                           "primitive_image")
            if device.features.contains(.colorAttachmentInput) {
                // The fragment sees logical RGBA in either byte layout. The
                // written attachment can differ from the root color format.
                for format in [PixelFormat.rgba8Unorm, .bgra8Unorm] {
                    XCTAssertEqual(try fragment(.imagePrimitive, format, .premultipliedAlphaBlend),
                                   "primitive_image_source_over")
                    XCTAssertEqual(try fragment(.primitiveMaskedColor, format, .premultipliedAlphaBlend),
                                   "primitive_masked_color_source_over")
                    XCTAssertEqual(try fragment(.primitiveMaskedColor, format, .alphaBlend),
                                   "primitive_masked_color")
                    XCTAssertEqual(try fragment(.primitiveMaskedColor, format, .premultipliedAlphaBlend,
                                                layer: .rgba16Float), "primitive_masked_color_layer")
                    XCTAssertEqual(try fragment(.primitiveMaskedColor, .rgba16Float, .premultipliedAlphaBlend,
                                                layer: format), "primitive_masked_color_layer_clear_store")
                    XCTAssertEqual(try fragment(.taskImage, .rgba16Float, .premultipliedAlphaBlend,
                                                layer: format), "task_image_layer_clear_store")
                    XCTAssertEqual(try fragment(.taskImage, format, .premultipliedAlphaBlend,
                                                layer: .rgba16Float), "task_image_layer")
                    XCTAssertEqual(try fragment(.taskImage, format, .opaque, layer: format),
                                   "task_image_layer")
                }
                for format: PixelFormat in [.rgba16Float, .rgba8Unorm_srgb, .bgra8Unorm_srgb] {
                    XCTAssertEqual(try fragment(.primitiveMaskedColor, format, .premultipliedAlphaBlend),
                                   "primitive_masked_color")
                    XCTAssertEqual(try fragment(.imagePrimitive, format, .premultipliedAlphaBlend),
                                   "primitive_image")
                }
            } else {
                for format in [PixelFormat.rgba8Unorm, .bgra8Unorm] {
                    XCTAssertEqual(try fragment(.imagePrimitive, format, .premultipliedAlphaBlend),
                                   "primitive_image")
                }
            }
            XCTAssertTrue(device.rejectedHalfStageIOShaders.isEmpty)
        }
    }

    @MainActor
    @inline(never)
    private func drawCollectionPipelines(_ shader: VUI.Shader, graphics: GraphicsDeviceContext,
                                         name: String, owner: RBDevice.Device? = nil) throws -> (RenderDeviceResources, [UInt8]) {
        let commands = try XCTUnwrap(graphics.renderQueue()?.makeCommandBuffer())
        let frame = owner.map { RBRenderFrame(device: $0, commandBuffer: commands) }
        var context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
            viewport: CGRect(x: 0, y: 0, width: 24, height: 24), contentOffset: .zero,
            contentScaleFactor: 1, resolution: CGSize(width: 24, height: 24), commandBuffer: commands,
            renderFrame: frame))
        let request = shader.makeRBShader(in: nil)
        _ = try RBFunctionLibrary.compileShader(device: context.drawingBackend.device,
            closure: request.closure, usage: .shapeStyle)
        context.clear(with: .clear)
        context.fill(Path(CGRect(x: 2, y: 2, width: 4, height: 4)), with: .color(.red),
                     style: .init(antialiased: false))
        context.fill(Path(CGRect(x: 8, y: 8, width: 8, height: 8)), with: .shader(shader),
                     style: .init(antialiased: false))
        context.finish()
        context.drawingBackend.device.encoderQueue.sync {
            XCTAssertTrue(context.drawingBackend.device.renderPipelines.values.allSatisfy {
                $0.frameID == context.drawingBackend.renderFrame.frameID &&
                    $0.age == context.drawingBackend.renderFrame.age
            }, "Each receiver must report the actual drawing Frame")
        }
        let done = expectation(description: "pipeline collection drawing")
        commands.addCompletedHandler { _, error in
            if let error { XCTFail("Drawing failed: \(error)") }
            done.fulfill()
        }
        try commands.commit()
        wait(for: [done], timeout: 10)
        let pixels = try readGraphicsRGBA8(context.backdrop, device: graphics, clampsRGBToAlpha: false)
        XCTAssertEqual(pixels.count, 24 * 24 * 4)
        for y in 0..<24 {
            for x in 0..<24 where !(2..<6).contains(x) || !(2..<6).contains(y) {
                if (8..<16).contains(x) && (8..<16).contains(y) { continue }
                XCTAssertEqual(Array(pixels[(y * 24 + x) * 4..<(y * 24 + x + 1) * 4]), [0, 0, 0, 0])
            }
        }
        if let folder = ProcessInfo.processInfo.environment["VUI_PIPELINE_COLLECTION_CAPTURE_DIRECTORY"] {
            let directory = URL(fileURLWithPath: folder)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data(pixels).write(to: directory.appendingPathComponent(name + ".rgba"))
        }
        return (context.deviceResources, pixels)
    }

    @MainActor
    func testAutomaticPipelineCollectionRetiresStatesIndependentlyOfProtectedFunctions() async throws {
        try await withGraphicsTestDeviceContext { base in
            let counted = PipelineCountingDevice(base.device, features: base.device.features)
            let graphics = GraphicsDeviceContext(device: counted)
            let source = ShaderLibrary(data: try Data(contentsOf: fixtureURL()))
            var shader = shader(source, .float(0.25))
            shader.dithersColor = false
            let (resources, pixels) = try drawCollectionPipelines(shader, graphics: graphics, name: "cold")
            let initial = counted.pipelines
            XCTAssertTrue(initial.contains { $0.fragment == fixtureName })
            XCTAssertTrue(initial.contains { $0.fragment != fixtureName })
            XCTAssertTrue(initial.allSatisfy { $0.state != nil })
            let prepared = try XCTUnwrap(resources.renderDevice.withQueueContext {
                resources.renderDevice.functionLibraries[source.rbLibrary.library.identifier]?.library
            })
            let backend = try XCTUnwrap(resources.renderDevice.withQueueContext {
                prepared.functions.values.first?.backend
            })
            let (_, warm) = try drawCollectionPipelines(shader, graphics: graphics, name: "warm")
            XCTAssertEqual(warm, pixels)
            XCTAssertEqual(counted.pipelines.count, initial.count)
            // Use the real collector's clock and scheduling. Keeping the source,
            // prepared Function and resources alive must not pin idle pipelines.
            Thread.sleep(forTimeInterval: 21)
            resources.renderDevice.requestBufferCollection()
            resources.renderDevice.queue.sync {}
            XCTAssertTrue(initial.allSatisfy { $0.state == nil },
                          "Completed idle pipelines must retire independently of their source parents")
            let (_, recreated) = try drawCollectionPipelines(shader, graphics: graphics, name: "recreated")
            XCTAssertEqual(recreated, pixels)
            XCTAssertEqual(counted.pipelines.count, initial.count * 2)
            withExtendedLifetime((source, shader, resources, prepared, backend)) {}
        }
    }

    @MainActor
    @inline(never)
    private func drawTemporaryPipelineSource(graphics: GraphicsDeviceContext, owner: RBDevice.Device,
                                              name: String) throws -> (RenderDeviceResources, RetiredOwners) {
        let source = ShaderLibrary(data: try Data(contentsOf: fixtureURL()))
        var shader = shader(source, .float(0.25))
        shader.dithersColor = false
        let (resources, _) = try drawCollectionPipelines(shader, graphics: graphics, name: name, owner: owner)
        let watched = RetiredOwners()
        owner.withQueueContext {
            let library = owner.functionLibraries[source.rbLibrary.library.identifier]!.library!
            watched.source = source.rbLibrary.library
            watched.library = library
            watched.function = library.functions.values.first
            watched.backend = watched.function?.backend
        }
        return (resources, watched)
    }

    @MainActor
    func testPipelineCollectionJoinsEncoderAndProtectsUncompletedFramesOnSeparateLogicalDevices() async throws {
        try await withGraphicsTestDeviceContext { base in
            let counted = PipelineCountingDevice(base.device, features: base.device.features)
            let graphics = GraphicsDeviceContext(device: counted)
            let first = RBDevice(device: counted)
            let second = RBDevice(device: counted)
            let (resources, watched) = try drawTemporaryPipelineSource(graphics: graphics,
                owner: first.rbDevice, name: "first-device")
            for _ in 0..<500 where watched.source != nil { Thread.sleep(forTimeInterval: 0.01) }
            XCTAssertNil(watched.source)
            XCTAssertNil(watched.library)
            XCTAssertNil(watched.function)
            XCTAssertNil(watched.backend)
            let initial = counted.pipelines
            XCTAssertTrue(initial.allSatisfy { $0.state != nil }, "Pipeline membership outlives source parents")
            let (other, _) = try drawTemporaryPipelineSource(graphics: graphics,
                owner: second.rbDevice, name: "second-device")
            XCTAssertEqual(counted.pipelines.count, initial.count * 2)
            let key = try first.rbDevice.withEncoderContext {
                try XCTUnwrap(first.rbDevice.renderPipelines.keys.first {
                    if case .builtin = $0 { return true }
                    return false
                })
            }
            second.rbDevice.withEncoderContext {
                XCTAssertNotNil(second.rbDevice.renderPipelines[key])
            }
            let commands = try XCTUnwrap(graphics.renderQueue()?.makeCommandBuffer())
            let pending = RBRenderFrame(device: first.rbDevice, commandBuffer: commands)
            first.rbDevice.withEncoderContext {
                for entry in first.rbDevice.renderPipelines.values {
                    entry.markUse(frameID: pending.frameID, age: RBDevice.Device.currentAge &- 1201)
                }
                if case .builtin(let descriptor) = key {
                    let count = first.rbDevice.renderPipelines[key]!.useCount
                    let state = resources.renderState(descriptor, frame: pending)
                    XCTAssertNotNil(state)
                    XCTAssertEqual(first.rbDevice.renderPipelines[key]!.useCount, count,
                                   "A repeated same-Frame lookup must reuse its entry")
                }
            }
            let entered = DispatchSemaphore(value: 0)
            let release = DispatchSemaphore(value: 0)
            let collected = DispatchSemaphore(value: 0)
            first.rbDevice.encoderQueue.async {
                entered.signal()
                release.wait()
            }
            XCTAssertEqual(entered.wait(timeout: .now() + 5), .success)
            defer { release.signal() }
            first.rbDevice.requestBufferCollection()
            first.rbDevice.queue.async { collected.signal() }
            XCTAssertEqual(collected.wait(timeout: .now() + 0.1), .timedOut)
            release.signal()
            XCTAssertEqual(collected.wait(timeout: .now() + 5), .success)
            first.rbDevice.withEncoderContext {
                XCTAssertEqual(first.rbDevice.renderPipelines.count, initial.count)
            }
            XCTAssertTrue(initial.allSatisfy { $0.state != nil })
            let encoder = try XCTUnwrap(commands.makeCopyCommandEncoder())
            encoder.endEncoding()
            let completed = expectation(description: "pending pipeline Frame")
            commands.addCompletedHandler { _, error in
                XCTAssertNil(error)
                completed.fulfill()
            }
            try commands.commit()
            wait(for: [completed], timeout: 10)
            first.rbDevice.queue.sync {}
            XCTAssertTrue(initial.allSatisfy { $0.state == nil })
            XCTAssertTrue(counted.pipelines.suffix(initial.count).allSatisfy { $0.state != nil },
                          "The same physical GPU does not merge logical Device memberships")
            withExtendedLifetime((first, second, pending, resources, other)) {}
        }
    }
}

extension RBPreparedShaderTests {
    private final class WeakModule {
        weak var value: AnyObject?
        init(_ value: AnyObject?) { self.value = value }
    }

    private final class ModuleCountingDevice: GraphicsDevice, @unchecked Sendable {
        let base: GraphicsDevice
        private let lock = NSLock()
        private var made: [WeakModule] = []
        var name: String { base.name }
        var features: GraphicsDeviceFeatures { base.features }
        var modules: [WeakModule] {
            lock.lock()
            defer { lock.unlock() }
            return made
        }
        func resetMeasurements() {
            lock.lock()
            defer { lock.unlock() }
            made.removeAll()
        }
        init(_ base: GraphicsDevice) { self.base = base }
        func makeShaderModule(from shader: VVD.SPIRVModule) -> ShaderModule? {
            let module = base.makeShaderModule(from: shader)
            lock.lock()
            made.append(WeakModule(module as AnyObject?))
            lock.unlock()
            return module
        }
        func makeCommandQueue(flags: CommandQueueFlags) -> CommandQueue? { base.makeCommandQueue(flags: flags) }
        func makeShaderBindingSet(layout: ShaderBindingSetLayout) -> ShaderBindingSet? { base.makeShaderBindingSet(layout: layout) }
        func makeRenderPipelineState(descriptor: RenderPipelineDescriptor,
                                     reflection: UnsafeMutablePointer<PipelineReflection>?) -> RenderPipelineState? {
            base.makeRenderPipelineState(descriptor: descriptor, reflection: reflection)
        }
        func makeComputePipelineState(descriptor: ComputePipelineDescriptor,
                                      reflection: UnsafeMutablePointer<PipelineReflection>?) -> ComputePipelineState? {
            base.makeComputePipelineState(descriptor: descriptor, reflection: reflection)
        }
        func makeDepthStencilState(descriptor: DepthStencilDescriptor) -> DepthStencilState? { base.makeDepthStencilState(descriptor: descriptor) }
        func makeBuffer(length: Int, storageMode: StorageMode, cpuCacheMode: CPUCacheMode) -> GPUBuffer? {
            base.makeBuffer(length: length, storageMode: storageMode, cpuCacheMode: cpuCacheMode)
        }
        func makeTexture(descriptor: TextureDescriptor) -> Texture? { base.makeTexture(descriptor: descriptor) }
        func makeTransientRenderTarget(type: TextureType, pixelFormat: PixelFormat,
                                       width: Int, height: Int, depth: Int, sampleCount: Int) -> Texture? {
            base.makeTransientRenderTarget(type: type, pixelFormat: pixelFormat,
                width: width, height: height, depth: depth, sampleCount: sampleCount)
        }
        func makeSamplerState(descriptor: SamplerDescriptor) -> SamplerState? { base.makeSamplerState(descriptor: descriptor) }
        func makeEvent() -> GPUEvent? { base.makeEvent() }
        func makeSemaphore() -> GPUSemaphore? { base.makeSemaphore() }
    }

    private func resourceBundle(_ root: URL, files: [String: Data]) throws -> Bundle {
        let contents = root.appendingPathComponent("Contents")
        let resources = contents.appendingPathComponent("Resources")
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        for (name, data) in files {
            let url = resources.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url)
        }
        let info = ["CFBundleIdentifier": "tests.prepared." + UUID().uuidString,
                    "CFBundlePackageType": "BNDL", "CFBundleDevelopmentRegion": "en"]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: contents.appendingPathComponent("Info.plist"))
        return try XCTUnwrap(Bundle(url: root))
    }

    @inline(never)
    private func compileResource(_ library: ShaderLibrary, on device: RBDevice,
                                 usage: VUI.Shader.UsageType = .shapeStyle,
                                 argument: VUI.Shader.Argument = .float(0.25),
                                 name: String? = nil) throws {
        let resolved = shader(library, argument, name: name).makeRBShader(in: nil)
        _ = try device.rbDevice.compileShader(resolved.closure, usage: usage)
    }

    func testResourcePreparationOwnsModulesBeforeValidationAndReusesThem() throws {
        let graphics = try graphicsContext()
        let counted = ModuleCountingDevice(graphics.device)
        var first: RBDevice? = RBDevice(device: counted)
        let second = RBDevice(device: counted)
        // Measure the explicit source preparation after both independent
        // default-library initialization workers have finished.
        first!.rbDevice.queue.sync {}
        second.rbDevice.queue.sync {}
        counted.resetMeasurements()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".bundle")
        defer { try? FileManager.default.removeItem(at: root) }
        let other = "custom_shading_scalar_color"
        let bundle = try resourceBundle(root, files: [
            "SPIRV/\(fixtureName).frag.spv": Data(contentsOf: fixtureURL()),
            "SPIRV/\(other).frag.spv": Data(contentsOf: fixtureURL(other)),
        ])
        let source = RBShaderLibrary(source: .bundle(bundle))
        let library = ShaderLibrary(rbLibrary: source)
        XCTAssertThrowsError(try compileResource(library, on: first!, argument: .float2(1, 2)))
        XCTAssertEqual(counted.modules.count, 2)
        XCTAssertTrue(counted.modules.allSatisfy { $0.value != nil })
        XCTAssertEqual(first!.rbDevice.functionLibraries[source.library.identifier]?.library?.functions.count, 0)
        try compileResource(library, on: first!)
        try compileResource(library, on: first!, usage: .colorEffect)
        try compileResource(library, on: first!)
        XCTAssertEqual(counted.modules.count, 2)
        XCTAssertThrowsError(try compileResource(library, on: first!, name: "missing"))
        XCTAssertEqual(counted.modules.count, 2)
        XCTAssertThrowsError(try compileResource(library, on: second, argument: .float2(1, 2)))
        XCTAssertEqual(counted.modules.count, 4)
        XCTAssertTrue(counted.modules.allSatisfy { $0.value != nil })
        XCTAssertEqual(source.library.observerCount, 2)
        first = nil
        XCTAssertTrue(counted.modules.prefix(2).allSatisfy { $0.value == nil })
        XCTAssertTrue(counted.modules.suffix(2).allSatisfy { $0.value != nil })
        XCTAssertEqual(source.library.observerCount, 1)
        withExtendedLifetime((source, second)) {}
    }

    @inline(never)
    private func prepareResourceForRetirement(_ bundle: Bundle, on device: RBDevice,
                                              counted: ModuleCountingDevice) throws -> RetiredOwners {
        let source = RBShaderLibrary(source: .bundle(bundle))
        let library = ShaderLibrary(rbLibrary: source)
        XCTAssertThrowsError(try compileResource(library, on: device, argument: .float2(1, 2)))
        XCTAssertEqual(counted.modules.count, 1)
        XCTAssertNotNil(counted.modules.first?.value)
        let result = RetiredOwners()
        result.source = source.library
        result.library = device.rbDevice.functionLibraries[source.library.identifier]?.library
        return result
    }

    func testResourceSourceRetirementReleasesModulesWithoutRetiringDevice() async throws {
        let graphics = try graphicsContext()
        let counted = ModuleCountingDevice(graphics.device)
        let device = RBDevice(device: counted)
        device.rbDevice.queue.sync {}
        counted.resetMeasurements()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".bundle")
        defer { try? FileManager.default.removeItem(at: root) }
        let bundle = try resourceBundle(root, files: ["SPIRV/\(fixtureName).frag.spv": Data(contentsOf: fixtureURL())])
        let owners = try prepareResourceForRetirement(bundle, on: device, counted: counted)
        for _ in 0..<500 where owners.source != nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertNil(owners.source)
        XCTAssertNil(owners.library)
        XCTAssertEqual(counted.modules.count, 1)
        XCTAssertTrue(counted.modules.allSatisfy { $0.value == nil })
        XCTAssertEqual(device.rbDevice.queue.sync { device.rbDevice.functionLibraries.count }, 0)
    }

    func testEmptyAndInvalidResourceSourcesPublishOnlyANullEntry() throws {
        try checkInvalidResourceSources(device: nil)
    }

    func testEmptyAndInvalidResourceSourcesPublishOnlyANullEntryOnGPU() throws {
        try checkInvalidResourceSources(device: graphicsContext().device)
    }

    private func checkInvalidResourceSources(device graphics: GraphicsDevice?) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let bundles = [try resourceBundle(root.appendingPathComponent("empty.bundle"), files: [:]),
            try resourceBundle(root.appendingPathComponent("invalid.bundle"), files: ["\(fixtureName).frag.spv": Data([0, 1, 2, 3])])]
        for bundle in bundles {
            let source = RBShaderLibrary(source: .bundle(bundle))
            let library = ShaderLibrary(rbLibrary: source)
            let device = RBDevice(device: graphics)
            for _ in 0..<3 {
                XCTAssertThrowsError(try compileResource(library, on: device)) { error in
                    XCTAssertEqual((error as NSError).code, 1)
                    XCTAssertNil((error as NSError).userInfo[NSUnderlyingErrorKey])
                }
                XCTAssertNotNil(device.rbDevice.functionLibraries[source.library.identifier])
                XCTAssertNil(device.rbDevice.functionLibraries[source.library.identifier]?.library)
                XCTAssertEqual(source.library.observerCount, 1)
            }
        }
    }

    func testResourceCatalogKeepsExistingFilenameAndDirectoryPrecedence() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let bytes = try Data(contentsOf: fixtureURL())
        let tagged = try resourceBundle(root.appendingPathComponent("tagged.bundle"), files: [
            "\(fixtureName).shape.frag.spv": Data([0, 1, 2, 3]),
            "SPIRV/\(fixtureName).frag.spv": bytes,
        ])
        let library = ShaderLibrary.bundle(tagged)
        let device = RBDevice(device: nil)
        XCTAssertThrowsError(try compileResource(library, on: device, usage: .shapeStyle))
        try compileResource(library, on: device, usage: .colorEffect)
        let firstDirectory = try resourceBundle(root.appendingPathComponent("directory.bundle"), files: [
            "\(fixtureName).frag.spv": Data([0, 1, 2, 3]),
            "SPIRV/\(fixtureName).frag.spv": bytes,
        ])
        XCTAssertThrowsError(try compileResource(ShaderLibrary.bundle(firstDirectory), on: device))
        let fallback = try resourceBundle(root.appendingPathComponent("fallback.bundle"), files: [
            "default.shape.frag.spv": bytes,
            "SPIRV/\(fixtureName).frag.spv": Data([0, 1, 2, 3]),
        ])
        let defaults = ShaderLibrary.bundle(fallback)
        try compileResource(defaults, on: device)
        XCTAssertThrowsError(try compileResource(defaults, on: device, usage: .colorEffect))
        let qualified = try resourceBundle(root.appendingPathComponent("qualified.bundle"), files: [
            "Nested/\(fixtureName).frag.spv": bytes,
            "en.lproj/localized.frag.spv": bytes,
        ])
        let catalog = try RBFunctionLibrary.Resources(bundle: qualified, device: nil)
        XCTAssertEqual(try catalog.source(named: "Nested/\(fixtureName)", usage: .shapeStyle)
            .shader.spirvData.map(\.littleEndian).withUnsafeBytes { Data($0) }, bytes)
        XCTAssertEqual(try catalog.source(named: "localized", usage: .shapeStyle)
            .shader.spirvData.map(\.littleEndian).withUnsafeBytes { Data($0) }, bytes)
    }
}

final class RBPreparedShaderTests: XCTestCase {
    private let fixtureName = "custom_shading_scalar_float"

    private func graphicsContext() throws -> GraphicsDeviceContext {
        let api: GraphicsAPI = ProcessInfo.processInfo.environment["VUI_GRAPHICS_TEST_API"] == "vulkan"
            ? .vulkan : .auto
        guard let graphics = makeGraphicsDeviceContext(api: api) else {
            throw XCTSkip("Graphics device unavailable")
        }
        return graphics
    }

    private func fixtureURL(_ name: String? = nil) throws -> URL {
        let bundleName = Bundle.module.bundleURL.lastPathComponent
            .replacingOccurrences(of: "VUITests", with: "VUI")
        let bundle = try XCTUnwrap(Bundle(url: Bundle.module.bundleURL
            .deletingLastPathComponent().appendingPathComponent(bundleName)))
        return try XCTUnwrap(bundle.url(forResource: "\(name ?? fixtureName).frag",
                                        withExtension: "spv", subdirectory: "SPIRV"))
    }

    private func shader(_ library: ShaderLibrary, _ argument: VUI.Shader.Argument,
                        name: String? = nil) -> VUI.Shader {
        VUI.Shader(function: ShaderFunction(library: library, name: name ?? fixtureName),
                   arguments: [argument])
    }

    private func expectCompileFailure(_ shader: VUI.Shader, usage: VUI.Shader.UsageType,
                                      file: StaticString = #filePath, line: UInt = #line) async {
        do {
            try await shader.compile(as: usage)
            XCTFail("Expected a cold compilation failure", file: file, line: line)
        } catch {}
    }

    func testPublicCompileValidatesColdArgumentsAndReusesWarmSignature() async throws {
        try await checkPublicCompile(graphics: nil)
    }

    private final class FunctionLoad: @unchecked Sendable {
        let function: RBFunction
        let device: RBDevice.Device
        // Written only on Encoder and read after its completion semaphore.
        var results: [Result<RBFunction.Backend, any Error>] = []

        init(function: RBFunction, device: RBDevice.Device) {
            self.function = function
            self.device = device
        }

        func run() {
            results = (0..<2).map { _ in Result { try function.loadFunction(on: device) } }
        }
    }

    func testArgumentInterfacePreparationLeavesGPUFunctionLazy() throws {
        let device = RBDevice(device: try graphicsContext().device)
        let frame = RBRenderFrame(device: device.rbDevice)
        let source = ShaderLibrary(url: try fixtureURL())
        let request = shader(source, .float(0.25)).makeRBShader(in: EnvironmentValues())
        let function = try request.closure.function.function(in: frame, closure: request.closure, usage: .shapeStyle)
        let first = try device.rbDevice.queue.sync { try function.argumentInterface(on: device.rbDevice) }
        XCTAssertNil(function.backend)
        let arguments = try request.closure.marshalArguments(for: first.shader, boundingRect: .zero,
            drawingContext: RBShader.DrawingContext(vectors: Array(repeating: .zero, count: 8)),
            info: function.info, interface: first.info)
        XCTAssertEqual(arguments.pushConstants.prefix(4), withUnsafeBytes(of: Float(0.25)) { Data($0) })
        XCTAssertNil(function.backend, "Transport preparation must not create the GPU function")
        XCTAssertEqual(frame.functionSnapshot.count, 1)
        let backend = try device.rbDevice.encoderQueue.sync { try function.loadFunction(on: device.rbDevice) }
        let warmed = try device.rbDevice.queue.sync { try function.argumentInterface(on: device.rbDevice) }
        XCTAssertTrue(function.backend === backend)
        XCTAssertEqual(warmed.shader.spirvData, first.shader.spirvData)
        XCTAssertEqual(warmed.info.params.map(\.rawValue), first.info.params.map(\.rawValue))
        withExtendedLifetime((source, request)) {}
    }

    func testFunctionFrameTableBorrowsOwnersAndPreservesPublishedPrefixes() throws {
        let owner = RBDevice(device: nil)
        var frame: RBRenderFrame? = RBRenderFrame(device: owner.rbDevice)
        var functions = (0..<40).map { index in
            RBFunction(signature: .init(functionIdentifier: UInt32(index + 1), type: 0, variant: 0),
                info: .init(name: "function_\(index)", usage: .shapeStyle))
        }
        weak var firstOwner = functions.first
        weak var lastOwner = functions.last
        var snapshots: [RBSharedVector<Unmanaged<RBFunction>?>.Snapshot] = []
        owner.rbDevice.queue.sync {
            for (index, function) in functions.enumerated() {
                XCTAssertEqual(frame!.functionID(function), UInt32(index + 1))
                XCTAssertEqual(frame!.functionID(function), UInt32(index + 1))
                snapshots.append(frame!.functionSnapshot)
            }
        }
        for (index, snapshot) in snapshots.enumerated() {
            XCTAssertEqual(snapshot.count, index + 2)
            XCTAssertNil(snapshot[0])
            XCTAssertTrue(snapshot[1]!.takeUnretainedValue() === functions[0])
            XCTAssertTrue(snapshot[index + 1]!.takeUnretainedValue() === functions[index])
        }
        let next = RBRenderFrame(device: owner.rbDevice)
        owner.rbDevice.queue.sync { XCTAssertEqual(next.functionID(functions[0]), 1) }
        XCTAssertEqual(functions[0].frameID, next.frameID)
        XCTAssertEqual(functions[0].age, next.age)
        XCTAssertEqual(frame!.functionSnapshot.count, 41)
        functions.removeAll()
        XCTAssertNil(firstOwner)
        XCTAssertNil(lastOwner, "Frame entries and copied prefixes must not retain Functions")
        frame = nil
        withExtendedLifetime((snapshots, next, owner)) {}
    }

    func testNormalFunctionLoadingDoesNotWaitForPreparationQueue() throws {
        let graphics = try graphicsContext()
        for validArguments in [true, false] {
            let device = RBDevice(device: graphics.device)
            let frame = RBRenderFrame(device: device.rbDevice)
            let source = ShaderLibrary(url: try fixtureURL())
            let request = shader(source, validArguments ? .float(0.25) : .float2(0.25, 0.5))
                .makeRBShader(in: EnvironmentValues())
            let function = try request.closure.function.function(in: frame,
                closure: request.closure, usage: .shapeStyle)
            let load = FunctionLoad(function: function, device: device.rbDevice)
            let entered = DispatchSemaphore(value: 0)
            let release = DispatchSemaphore(value: 0)
            let completed = DispatchSemaphore(value: 0)
            device.rbDevice.queue.async {
                entered.signal()
                release.wait()
            }
            XCTAssertEqual(entered.wait(timeout: .now() + 5), .success)
            device.rbDevice.encoderQueue.async {
                load.run()
                completed.signal()
            }
            let finished = completed.wait(timeout: .now() + 5)
            // Always unblock preparation, including on regression, so failure
            // is reported without leaving the test process deadlocked.
            release.signal()
            if finished != .success {
                XCTAssertEqual(completed.wait(timeout: .now() + 5), .success)
                XCTFail("Encoder loading synchronously waited for the preparation queue")
                continue
            }
            device.rbDevice.queue.sync {}
            XCTAssertEqual(load.results.count, 2)
            if validArguments {
                let first = try load.results[0].get()
                XCTAssertTrue(try load.results[1].get() === first)
                XCTAssertTrue(function.backend === first)
            } else {
                for result in load.results { XCTAssertThrowsError(try result.get()) }
                XCTAssertNil(function.backend)
            }
            XCTAssertFalse(function.explicitlyCompiled)
            XCTAssertFalse(function.isProtected)
            withExtendedLifetime((source, request, frame, device)) {}
        }
    }

    @MainActor
    func testOrdinaryFunctionPreservesNormalOnFailureAndInfoOnPromotion() async throws {
        try await withGraphicsTestDeviceContext { graphics in
            let device = RBDevice(device: graphics.device)
            let frame = RBRenderFrame(device: device.rbDevice)
            let source = ShaderLibrary(url: try fixtureURL())
            let valid = shader(source, .float(0.25)).makeRBShader(in: EnvironmentValues())
            let wrong = shader(source, .float2(0.25, 0.5)).makeRBShader(in: EnvironmentValues())
            let function = try valid.closure.function.function(in: frame, closure: valid.closure, usage: .shapeStyle)
            let parent = try XCTUnwrap(function.library)
            let normal = try function.loadFunction(on: device.rbDevice)
            for _ in 0..<2 {
                XCTAssertThrowsError(try RBFunctionLibrary.compileShader(device: device.rbDevice,
                    closure: wrong.closure, usage: .shapeStyle))
                XCTAssertTrue(function.backend === normal)
                XCTAssertTrue(function.isProtected)
                XCTAssertFalse(function.explicitlyCompiled)
            }
            let promoted = try RBFunctionLibrary.compileShader(device: device.rbDevice,
                closure: valid.closure, usage: .shapeStyle)
            XCTAssertTrue(promoted === function)
            XCTAssertTrue(promoted.library === parent)
            XCTAssertFalse(promoted.backend === normal)
            XCTAssertTrue(try function.loadFunction(on: device.rbDevice) === promoted.backend)
            XCTAssertEqual(promoted.backend?.function.functionName, normal.function.functionName)
            XCTAssertEqual(promoted.info.params.map(\.type), [.float])
            XCTAssertTrue(promoted.explicitlyCompiled)
            XCTAssertNoThrow(try RBFunctionLibrary.compileShader(device: device.rbDevice,
                closure: wrong.closure, usage: .shapeStyle))
        }
    }

    func testSingleEntryRequestedNamesInReflectionCompile() async throws {
        try await checkSingleEntryRequestedNames(graphics: nil)
    }

    func testSingleEntryRequestedNamesInDeviceCompile() async throws {
        try await checkSingleEntryRequestedNames(graphics: graphicsContext())
    }

    private func checkSingleEntryRequestedNames(graphics: GraphicsDeviceContext?) async throws {
        let previous = appContext
        appContext = StyleTestAppContext(graphicsDeviceContext: graphics)
        defer { appContext = previous }
        let url = try fixtureURL()
        let data = try Data(contentsOf: url)
        XCTAssertEqual(try XCTUnwrap(VVD.SPIRVModule(data: data)).functions.count, 1)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".bundle")
        defer { try? FileManager.default.removeItem(at: root) }
        let bundle = try resourceBundle(root, files: ["default.spv": data])
        for library in [ShaderLibrary(data: data), ShaderLibrary(url: url), ShaderLibrary.bundle(bundle)] {
            for name in [fixtureName, "absent", fixtureName.uppercased(), "main", fixtureName + " ", "absent", fixtureName] {
                do {
                    try await shader(library, .float(0.25), name: name).compile(as: .shapeStyle)
                    XCTAssertEqual(name, fixtureName)
                } catch {
                    XCTAssertNotEqual(name, fixtureName)
                    let error = error as NSError
                    XCTAssertEqual(error.domain, "com.apple.RenderBox.RBShaderError")
                    XCTAssertEqual(error.code, 1)
                    XCTAssertNil(error.userInfo[NSUnderlyingErrorKey])
                }
            }
        }
    }

    func testPublicCompileUsesTheGraphicsDeviceOwnerWhenAvailable() async throws {
        let graphics = try graphicsContext()
        try await checkPublicCompile(graphics: graphics)
    }

    private func checkPublicCompile(graphics: GraphicsDeviceContext?) async throws {
        let previous = appContext
        appContext = StyleTestAppContext(graphicsDeviceContext: graphics)
        defer { appContext = previous }
        let url = try fixtureURL()
        for usage in [VUI.Shader.UsageType.shapeStyle, .colorEffect, .distortionEffect, .layerEffect] {
            for library in [ShaderLibrary(data: try Data(contentsOf: url)), ShaderLibrary(url: url)] {
                await expectCompileFailure(shader(library, .float2(1, 2)), usage: usage)
                try await shader(library, .float(0.25)).compile(as: usage)
                try await shader(library, .float(0.75)).compile(as: usage)
                try await shader(library, .float2(1, 2)).compile(as: usage)
                for _ in 0..<2 {
                    await expectCompileFailure(shader(library, .float(1), name: "missing"), usage: usage)
                }
                try await shader(library, .float(0.5)).compile(as: usage)
            }
        }
    }

    func testFailedURLSourceStaysNegativeUntilANewLibraryIsCreated() async throws {
        try await checkFailedURL(graphics: nil)
    }

    func testFailedURLSourceStaysNegativeOnTheGraphicsDevice() async throws {
        try await checkFailedURL(graphics: graphicsContext())
    }

    private func checkFailedURL(graphics: GraphicsDeviceContext?) async throws {
        let previous = appContext
        appContext = StyleTestAppContext(graphicsDeviceContext: graphics)
        defer { appContext = previous }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("source.spv")
        let library = ShaderLibrary(url: url)
        await expectCompileFailure(shader(library, .float(1)), usage: .colorEffect)
        try Data(contentsOf: fixtureURL()).write(to: url)
        await expectCompileFailure(shader(library, .float(1)), usage: .colorEffect)
        await expectCompileFailure(shader(library, .float(1)), usage: .colorEffect)
        try await shader(ShaderLibrary(url: url), .float(1)).compile(as: .colorEffect)
    }

    func testExplicitDevicesOnOneGPUHaveIndependentPreparedOwners() throws {
        let graphics = try graphicsContext()
        let first = RBDevice(device: graphics.device)
        let second = RBDevice(device: graphics.device)
        XCTAssertEqual(ObjectIdentifier(first.rbDevice.graphicsDevice! as AnyObject),
                       ObjectIdentifier(second.rbDevice.graphicsDevice! as AnyObject))
        XCTAssertFalse(first.rbDevice === second.rbDevice)
        XCTAssertTrue(RBDevice.sharedDevice(graphics.device) === RBDevice.sharedDevice(graphics.device))
        XCTAssertFalse(first === RBDevice.sharedDevice(graphics.device))
        let source = ShaderLibrary(url: try fixtureURL())
        let resolved = shader(source, .float(0.25)).makeRBShader(in: nil)
        let references = resolved.closure.function.library.referenceCount
        let a = try first.rbDevice.compileShader(resolved.closure, usage: .colorEffect)
        let b = try second.rbDevice.compileShader(resolved.closure, usage: .colorEffect)
        let warm = try first.rbDevice.compileShader(resolved.closure, usage: .colorEffect)
        XCTAssertTrue(a === warm)
        XCTAssertFalse(a === b)
        XCTAssertNotEqual(a.identifier, b.identifier)
        XCTAssertTrue(a.explicitlyCompiled && b.explicitlyCompiled)
        XCTAssertFalse(a.backend === b.backend)
        XCTAssertNotNil(a.backend)
        XCTAssertEqual(resolved.closure.function.library.referenceCount, references)
        XCTAssertEqual(resolved.closure.function.library.observerCount, 2)
    }

    func testDeviceRetirementRemovesOnlyItsObserverAndKeepsOtherCacheWarm() throws {
        let graphics = try graphicsContext()
        var first: RBDevice? = RBDevice(device: graphics.device)
        let second = RBDevice(device: graphics.device)
        let source = ShaderLibrary(data: try Data(contentsOf: fixtureURL()))
        let resolved = shader(source, .float(0.25)).makeRBShader(in: nil)
        weak var retired = first?.rbDevice
        _ = try first!.rbDevice.compileShader(resolved.closure, usage: .colorEffect)
        let saved = try second.rbDevice.compileShader(resolved.closure, usage: .colorEffect)
        XCTAssertEqual(resolved.closure.function.library.observerCount, 2)
        first = nil
        XCTAssertNil(retired)
        XCTAssertEqual(resolved.closure.function.library.observerCount, 1)
        let warm = try second.rbDevice.compileShader(resolved.closure, usage: .colorEffect)
        XCTAssertTrue(saved === warm)
    }

    func testInvalidSourceCachesANullEntryWithoutPublishingFunctions() throws {
        let device = RBDevice(device: nil)
        let source = ShaderLibrary(data: Data([0, 1, 2, 3]))
        let resolved = shader(source, .float(1)).makeRBShader(in: nil)
        let identifier = resolved.closure.function.library.identifier
        for _ in 0..<3 {
            XCTAssertThrowsError(try device.rbDevice.compileShader(resolved.closure, usage: .colorEffect))
            XCTAssertNotNil(device.rbDevice.functionLibraries[identifier])
            XCTAssertNil(device.rbDevice.functionLibraries[identifier]?.library)
            XCTAssertEqual(resolved.closure.function.library.observerCount, 1)
        }
        XCTAssertEqual(device.rbDevice.functionLibraries.count, 1)
    }

    func testPortableResourceLibraryLoadsMoreThanOneNamedModule() async throws {
        let bundle = try XCTUnwrap(Bundle(url: fixtureURL().deletingLastPathComponent()
            .deletingLastPathComponent()))
        let library = ShaderLibrary.bundle(bundle)
        try await shader(library, .float(1)).compile(as: .shapeStyle)
        let second = VUI.Shader(function: ShaderFunction(library: library, name: "custom_passthrough"),
            arguments: [.float4(1, 1, 1, 1), .boundingRect])
        try await second.compile(as: .layerEffect)
    }

    private final class RetiredOwners {
        weak var source: RBCustomShader.Library?
        weak var library: RBFunctionLibrary?
        weak var function: RBFunction?
        weak var backend: RBFunction.Backend?
        weak var module: AnyObject?
        weak var backendFunction: AnyObject?
    }

    private func observerIdentifiers(_ library: RBCustomShader.Library) -> [ObjectIdentifier] {
        let storage = Mirror(reflecting: library).children.first { $0.label == "observers" }!.value
        return Mirror(reflecting: storage).children.map { child in
            Mirror(reflecting: child.value).children.first { $0.label == "identifier" }!.value
                as! ObjectIdentifier
        }
    }

    private func observerLock(_ library: RBCustomShader.Library) -> NSLock {
        Mirror(reflecting: library).children.first { $0.label == "lock" }!.value as! NSLock
    }

    private func isLocked(_ lock: NSLock) -> Bool {
        guard lock.try() else { return true }
        lock.unlock()
        return false
    }

    private func unlockedObserverIdentifiers(_ library: RBCustomShader.Library,
                                             lock: NSLock) -> [ObjectIdentifier]? {
        guard lock.try() else { return nil }
        defer { lock.unlock() }
        return observerIdentifiers(library)
    }

    func testRemovingDeviceUsesTailSwapObserverOrder() throws {
        var first: RBDevice? = RBDevice(device: nil)
        let second = RBDevice(device: nil)
        let third = RBDevice(device: nil)
        let source = ShaderLibrary(data: try Data(contentsOf: fixtureURL()))
        let resolved = shader(source, .float(0.25)).makeRBShader(in: nil)
        let identifiers = [ObjectIdentifier(first!.rbDevice),
                           ObjectIdentifier(second.rbDevice), ObjectIdentifier(third.rbDevice)]
        _ = try first!.rbDevice.compileShader(resolved.closure, usage: .colorEffect)
        _ = try second.rbDevice.compileShader(resolved.closure, usage: .colorEffect)
        _ = try third.rbDevice.compileShader(resolved.closure, usage: .colorEffect)
        XCTAssertEqual(observerIdentifiers(resolved.closure.function.library), identifiers)
        weak var retired = first?.rbDevice
        first = nil
        XCTAssertNil(retired)
        XCTAssertEqual(observerIdentifiers(resolved.closure.function.library),
                       [identifiers[2], identifiers[1]])
        withExtendedLifetime((second, third)) {}
    }

    func testLibraryKeepsObserverLockAndEntriesUntilCallbacksComplete() async throws {
        let device = RBDevice(device: nil)
        var wrapper: RBShaderLibrary? = RBShaderLibrary(source: .data(try Data(contentsOf: fixtureURL())))
        let library = wrapper!.library
        var closure: RBCustomShader.Closure? = RBCustomShader.Closure(library: library, name: fixtureName,
            arguments: [.init(type: .float, floats: [0.25])])
        _ = try device.rbDevice.compileShader(closure!, usage: .colorEffect)
        let entered = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        device.rbDevice.queue.async {
            entered.signal()
            release.wait()
        }
        XCTAssertEqual(entered.wait(timeout: .now() + 5), .success)
        defer { release.signal() }
        closure = nil
        wrapper = nil
        let lock = observerLock(library)
        var held = false
        for _ in 0..<500 {
            if isLocked(lock) {
                held = true
                break
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(held, "Source cleanup must hold the observer lock through receiving callbacks")
        if held {
            XCTAssertEqual(observerIdentifiers(library), [ObjectIdentifier(device.rbDevice)])
        }
        release.signal()
        var finished = false
        for _ in 0..<500 {
            if let identifiers = unlockedObserverIdentifiers(library, lock: lock) {
                finished = identifiers.isEmpty
                if finished { break }
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(finished)
    }

    @inline(never)
    private func prepareForSourceRetirement(_ device: RBDevice) throws -> RetiredOwners {
        let source = ShaderLibrary(data: try Data(contentsOf: fixtureURL()))
        let resolved = shader(source, .float(0.25)).makeRBShader(in: nil)
        defer { withExtendedLifetime((source, resolved)) {} }
        let result = RetiredOwners()
        result.source = resolved.closure.function.library
        let function = try device.rbDevice.compileShader(resolved.closure, usage: .colorEffect)
        result.function = function
        result.backend = function.backend
        result.module = function.backend?.module as AnyObject?
        result.backendFunction = function.backend?.function as AnyObject?
        result.library = device.rbDevice.functionLibraries[result.source!.identifier]?.library
        XCTAssertNotNil(result.function)
        XCTAssertNotNil(result.library)
        return result
    }

    func testSourceRetirementRemovesPreparedOwnersFromTheLiveDevice() async throws {
        let device = RBDevice(device: nil)
        let owners = try prepareForSourceRetirement(device)
        for _ in 0..<500 where owners.source != nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertNil(owners.source)
        XCTAssertNil(owners.library)
        XCTAssertNil(owners.function)
        XCTAssertEqual(device.rbDevice.queue.sync { device.rbDevice.functionLibraries.count }, 0)
    }

    func testSourceRetirementReleasesGPUFunctionsAndModulesBeforeDeviceRetirement() async throws {
        let graphics = try graphicsContext()
        let device = RBDevice(device: graphics.device)
        let owners = try prepareForSourceRetirement(device)
        for _ in 0..<500 where owners.source != nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertNil(owners.source)
        XCTAssertNil(owners.library)
        XCTAssertNil(owners.function)
        XCTAssertNil(owners.backend)
        XCTAssertNil(owners.module)
        XCTAssertNil(owners.backendFunction)
        XCTAssertEqual(device.rbDevice.queue.sync { device.rbDevice.functionLibraries.count }, 0)
    }

    func testProtectedSourceRetirementWaitsForEncoderWithoutGraphicsDevice() throws {
        try checkEncoderRetirement(graphics: nil, explicitlyCompiled: true)
    }

    @MainActor
    func testProtectedSourceRetirementWaitsForEncoderWithGraphicsDevice() async throws {
        try await withGraphicsTestDeviceContext { graphics in
            try checkEncoderRetirement(graphics: graphics, explicitlyCompiled: true)
        }
    }

    func testUnprotectedSourceRetirementDoesNotWaitForUnrelatedEncoderWork() throws {
        try checkEncoderRetirement(graphics: nil, explicitlyCompiled: false)
    }

    private func checkEncoderRetirement(graphics: GraphicsDeviceContext?,
                                        explicitlyCompiled: Bool) throws {
        let device = RBDevice(device: graphics?.device)
        var wrapper: RBShaderLibrary? = RBShaderLibrary(source: .data(try Data(contentsOf: fixtureURL())))
        let source = wrapper!.library
        var closure: RBCustomShader.Closure? = RBCustomShader.Closure(library: source, name: fixtureName,
            arguments: [.init(type: .float, floats: [0.25])])
        let started = DispatchSemaphore(value: 0)
        let finished = DispatchSemaphore(value: 0)
        let beforeDevice = NSObject()
        let afterDevice = NSObject()
        source.addObserver(beforeDevice) { _, _ in started.signal() }
        let owners = RetiredOwners()
        if explicitlyCompiled {
            let function = try device.rbDevice.compileShader(closure!, usage: .colorEffect)
            owners.function = function
            owners.backend = function.backend
            owners.module = function.backend?.module as AnyObject?
            owners.backendFunction = function.backend?.function as AnyObject?
        } else {
            owners.function = try device.rbDevice.queue.sync {
                try device.rbDevice.functionLibrary(source, name: fixtureName, usage: .colorEffect)!
                    .function(closure!, usage: .colorEffect)
            }
        }
        owners.library = device.rbDevice.functionLibraries[source.identifier]?.library
        XCTAssertEqual(owners.library?.isProtected, explicitlyCompiled)
        source.addObserver(afterDevice) { _, _ in finished.signal() }
        let encoderEntered = DispatchSemaphore(value: 0)
        let releaseEncoder = DispatchSemaphore(value: 0)
        device.rbDevice.encoderQueue.async {
            encoderEntered.signal()
            releaseEncoder.wait()
        }
        XCTAssertEqual(encoderEntered.wait(timeout: .now() + 5), .success)
        defer {
            releaseEncoder.signal()
            withExtendedLifetime((beforeDevice, afterDevice, source, device)) {}
        }
        closure = nil
        wrapper = nil
        XCTAssertEqual(started.wait(timeout: .now() + 5), .success)
        XCTAssertEqual(source.referenceCount, 0)
        if explicitlyCompiled {
            // Device's observer must stay between these two callbacks until the
            // earlier Encoder work completes, keeping its prepared owners alive.
            XCTAssertEqual(finished.wait(timeout: .now() + 0.2), .timedOut)
            XCTAssertNotNil(owners.library)
            XCTAssertNotNil(owners.function)
            if graphics != nil {
                XCTAssertNotNil(owners.backend)
                XCTAssertNotNil(owners.module)
                XCTAssertNotNil(owners.backendFunction)
            }
            releaseEncoder.signal()
            // Use the queue drain as the final join even when the assertion above
            // fails and has already consumed the completion semaphore.
            device.rbDevice.encoderQueue.sync {}
        } else {
            XCTAssertEqual(finished.wait(timeout: .now() + 5), .success)
            releaseEncoder.signal()
        }
        device.rbDevice.queue.sync {}
        XCTAssertNil(owners.library)
        XCTAssertNil(owners.function)
        XCTAssertNil(owners.backend)
        XCTAssertNil(owners.module)
        XCTAssertNil(owners.backendFunction)
        XCTAssertEqual(device.rbDevice.queue.sync { device.rbDevice.functionLibraries.count }, 0)
    }

    @MainActor
    func testDeferredErrorOutlivesDeviceAndReleasesSourceAndErrorAfterDelivery() async throws {
        var owner: RBDevice? = RBDevice(device: nil)
        var source: RBShaderLibrary? = RBShaderLibrary(source: .data(Data([0])))
        var underlying: NSError? = NSError(domain: "prepared-owner-test", code: 1,
                                          userInfo: [NSLocalizedDescriptionKey: "Source load failed"])
        var diagnostic: NSError? = RBShaderError.libraryLoadFailed(underlying: underlying!)
        XCTAssertEqual(diagnostic?.domain, "com.apple.RenderBox.RBShaderError")
        XCTAssertEqual(diagnostic?.code, 0)
        XCTAssertEqual(diagnostic?.localizedDescription, underlying?.localizedDescription)
        XCTAssertTrue(diagnostic?.userInfo[NSUnderlyingErrorKey] as? NSError === underlying)
        weak var weakSource = source?.library
        weak var weakError = diagnostic
        weak var weakUnderlying = underlying
        weak var weakDevice = owner?.rbDevice
        do {
            let closure = RBCustomShader.Closure(library: source!.library, name: fixtureName,
                                                 arguments: [.init(type: .float, floats: [1])])
            XCTAssertThrowsError(try owner!.rbDevice.compileShader(closure, usage: .colorEffect))
        }
        owner!.rbDevice.functionLibraryError(sourceIdentifier: source!.library.identifier, error: diagnostic!)
        owner!.rbDevice.queue.sync {}
        diagnostic = nil
        underlying = nil
        source = nil
        owner = nil
        XCTAssertNil(weakDevice)
        XCTAssertNotNil(weakError)
        XCTAssertNotNil(weakUnderlying)
        XCTAssertNotNil(weakSource)
        for _ in 0..<500 where weakSource != nil || weakError != nil || weakUnderlying != nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertNil(weakSource)
        XCTAssertNil(weakError)
        XCTAssertNil(weakUnderlying)

        // A missing entry during ordinary deferred loading uses the same
        // diagnostic owner, while preparation and explicit compile do not.
        owner = RBDevice(device: nil)
        source = RBShaderLibrary(source: .data(try Data(contentsOf: fixtureURL())))
        weakSource = source?.library
        weakDevice = owner?.rbDevice
        do {
            let closure = RBCustomShader.Closure(library: source!.library,
                name: "missing_queue_function", arguments: [.init(type: .float, floats: [1])])
            let device = owner!.rbDevice
            let function = try device.withQueueContext {
                try XCTUnwrap(device.functionLibrary(source!.library,
                    name: closure.function.name, usage: .colorEffect))
                    .function(closure, usage: .colorEffect)
            }
            XCTAssertThrowsError(try function.argumentInterface(on: device))
            XCTAssertThrowsError(try device.compileShader(closure, usage: .colorEffect))
            device.withQueueContext {}
            XCTAssertEqual(source!.library.referenceCount, 2,
                "Preparation and explicit compile must not enqueue a source diagnostic")
            XCTAssertThrowsError(try device.withEncoderContext { try function.loadFunction(on: device) })
            device.withQueueContext {}
            XCTAssertEqual(source!.library.referenceCount, 3,
                "Deferred failure must retain its source until main-queue diagnostic delivery")
        }
        source = nil
        owner = nil
        XCTAssertNil(weakDevice)
        XCTAssertNotNil(weakSource)
        for _ in 0..<500 where weakSource != nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertNil(weakSource)

        // Matching the cached plan is distinct from loading a compatible GPU
        // entry. First-use type/count failures also own deferred diagnostics.
        let argumentPlans: [[RBCustomShader.Value]] = [
            [.init(type: .float2, floats: [1, 0.25], count: 2), .init(type: .float, floats: [0.25])],
            [.init(type: .float, floats: [1])],
            [.init(type: .float, floats: [1]), .init(type: .float, floats: [0.25]),
             .init(type: .float, floats: [0.75])],
        ]
        let signatureData = try Data(contentsOf: XCTUnwrap(Bundle.module.url(
            forResource: "promoted_values", withExtension: "spv")))
        for arguments in argumentPlans {
            owner = RBDevice(device: nil)
            source = RBShaderLibrary(source: .data(signatureData))
            weakSource = source?.library
            weakDevice = owner?.rbDevice
            do {
                let closure = RBCustomShader.Closure(library: source!.library,
                    name: "promoted_values", arguments: arguments)
                let device = owner!.rbDevice
                let function = try device.withQueueContext {
                    try XCTUnwrap(device.functionLibrary(source!.library,
                        name: closure.function.name, usage: .shapeStyle))
                        .function(closure, usage: .shapeStyle)
                }
                XCTAssertNoThrow(try function.info.prepareArguments(arguments))
                XCTAssertThrowsError(try function.argumentInterface(on: device))
                device.withQueueContext {}
                XCTAssertEqual(source!.library.referenceCount, 2)
                XCTAssertThrowsError(try device.withEncoderContext { try function.loadFunction(on: device) })
                device.withQueueContext {}
                XCTAssertEqual(source!.library.referenceCount, 3)
            }
            source = nil
            owner = nil
            XCTAssertNil(weakDevice)
            XCTAssertNotNil(weakSource)
            for _ in 0..<500 where weakSource != nil {
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertNil(weakSource)
        }
    }

    func testColdTextureLimitPrecedesSourceAndFunctionFailures() throws {
        let bytes = try Data(contentsOf: fixtureURL())
        for usage in [VUI.Shader.UsageType.shapeStyle, .colorEffect, .layerEffect, .distortionEffect] {
            for data in [bytes, Data([0, 1, 2, 3])] {
                for name in [fixtureName, "missing"] {
                    let library = RBShaderLibrary(source: .data(data))
                    let device = RBDevice(device: nil)
                    var image = RBCustomShader.Value()
                    image.type = .image
                    image.count = 1
                    let count = usage == .layerEffect || usage == .distortionEffect ? 3 : 4
                    let closure = RBCustomShader.Closure(library: library.library, name: name,
                        arguments: Array(repeating: image, count: count))
                    XCTAssertThrowsError(try device.rbDevice.compileShader(closure, usage: usage)) { error in
                        let value = error as NSError
                        XCTAssertEqual(value.domain, "com.apple.RenderBox.RBShaderError")
                        XCTAssertEqual(value.code, 3)
                        XCTAssertNil(value.userInfo[NSUnderlyingErrorKey])
                    }
                }
            }
        }
    }

    func testReflectionCompileFailureCategoriesRetainUnderlyingErrorOnlyForCompilation() async throws {
        try await checkCompileFailureCategories(graphics: nil)
    }

    func testDeviceCompileFailureCategoriesRetainUnderlyingErrorOnlyForCompilation() async throws {
        try await checkCompileFailureCategories(graphics: graphicsContext())
    }

    private func checkCompileFailureCategories(graphics: GraphicsDeviceContext?) async throws {
        let previous = appContext
        appContext = StyleTestAppContext(graphicsDeviceContext: graphics)
        defer { appContext = previous }
        let url = try fixtureURL()
        let bytes = try Data(contentsOf: url)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        func resources(_ name: String, data: Data?) throws -> ShaderLibrary {
            let folder = root.appendingPathComponent(name + ".bundle/Contents")
            let destination = folder.appendingPathComponent("Resources/SPIRV")
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
            let info = ["CFBundleIdentifier": "tests.shader." + name,
                        "CFBundlePackageType": "BNDL"]
            try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
                .write(to: folder.appendingPathComponent("Info.plist"))
            if let data {
                try data.write(to: destination.appendingPathComponent(fixtureName + ".frag.spv"))
            }
            let bundle = try XCTUnwrap(Bundle(url: folder.deletingLastPathComponent()))
            return ShaderLibrary.bundle(bundle)
        }
        let goodResources = try resources("valid", data: bytes)
        let missingResources = try resources("missing", data: nil)
        let invalidResources = try resources("invalid", data: Data([0, 1, 2, 3]))
        for usage in [VUI.Shader.UsageType.shapeStyle, .colorEffect, .layerEffect, .distortionEffect] {
            let sources: [(ShaderLibrary, Bool)] = [
                (ShaderLibrary(data: bytes), true), (ShaderLibrary(url: url), true),
                (ShaderLibrary(data: Data([0, 1, 2, 3])), false),
                (goodResources, true), (missingResources, false), (invalidResources, false),
            ]
            for (source, validSource) in sources {
                for missingName in [false, true] {
                    let request = shader(source, .float2(1, 2), name: missingName ? "missing" : nil)
                    do {
                        try await request.compile(as: usage)
                        XCTFail("Expected a cold compilation failure")
                    } catch {
                        let value = error as NSError
                        let code = missingName || !validSource ? 1 : 2
                        XCTAssertEqual(value.domain, "com.apple.RenderBox.RBShaderError")
                        XCTAssertEqual(value.code, code)
                        XCTAssertEqual(value.userInfo[NSUnderlyingErrorKey] != nil, code == 2)
                    }
                }
            }
        }
    }

    func testPreparedInfoBuildsCallerParametersAndOwnsInlineOrHeapStorage() throws {
        var bounds = RBCustomShader.Value()
        bounds.type = .boundsRect
        bounds.count = 1
        var image = RBCustomShader.Value()
        image.type = .image
        image.count = 1
        var data = RBCustomShader.Value()
        data.flags = 3
        data.data = Data([1, 2, 3])
        data.count = 3
        let values: [RBCustomShader.Value] = [
            .init(type: .float, floats: [0.25]),
            .init(type: .float2, floats: [0.25, 0.5]),
            .init(type: .float3, floats: [0, 0.25, 0.5]),
            .init(type: .float4, floats: [0, 0.25, 0.5, 1]),
            .init(type: .color, floats: [0, 0, 0, 1]), bounds,
            .init(type: .float, floats: [], count: 0, flags: 3),
            .init(type: .color, floats: [], count: 0, flags: 3), data, image,
        ]
        for usage in [VUI.Shader.UsageType.shapeStyle, .colorEffect, .layerEffect, .distortionEffect] {
            let layer = usage == .layerEffect || usage == .distortionEffect
            var info = RBFunction.Info(name: "parameters", usage: usage)
            try info.makeParams(values)
            XCTAssertEqual(info.params.map(\.rawValue),
                [6, 263, 776, 1801, 2818, 3337, 4550, 5058, 5568, 5893])
            XCTAssertEqual(info.byteCount, layer ? 132 : 92)
            XCTAssertEqual(info.layerOffset, layer ? 23 : 0)
            XCTAssertEqual((0..<3).map { info.textures[$0] },
                           layer ? [.max, 9, -1] : [9, -1, -1])
            XCTAssertTrue(info.params.usesHeap)
            XCTAssertEqual(info.resultType.rawValue, usage == .distortionEffect ? 7 : 2)

            for count in [0, 8, 9, 13] {
                var scalars = RBFunction.Info(name: "scalars", usage: usage)
                try scalars.makeParams(Array(repeating: values[0], count: count))
                XCTAssertEqual(scalars.params.map(\.rawValue),
                               (0..<count).map { UInt32($0 * 256 + 6) })
                XCTAssertEqual(scalars.params.usesHeap, count > 8)
                XCTAssertEqual(scalars.byteCount, UInt32(count * 4 + (layer ? 40 : 0)))
            }
        }
    }

    private final class AsyncOwners: @unchecked Sendable {
        weak var shader: RBShader?
        weak var source: RBShaderLibrary?
        weak var device: RBDevice?
        var callbacks = 0
    }

    private func waitForRequestRetirement(_ owners: AsyncOwners) {
        for _ in 0..<500 where owners.shader != nil || owners.device != nil {
            Thread.sleep(forTimeInterval: 0.01)
        }
    }

    @MainActor
    func testCompilationWorkerReleasesRequestOwnersBeforeMainCompletion() async throws {
        for fails in [false, true] {
            let owners = AsyncOwners()
            let blocked = DispatchSemaphore(value: 0)
            let release = DispatchSemaphore(value: 0)
            let completion = expectation(description: "main compilation completion")
            do {
                let source = ShaderLibrary(data: try Data(contentsOf: fixtureURL()))
                let request = shader(source, fails ? .float2(1, 2) : .float(0.25))
                    .makeRBShader(in: nil)
                request.type = .colorEffect
                let device = RBDevice(device: nil)
                owners.shader = request
                owners.source = request.library
                owners.device = device
                device.rbDevice.queue.async {
                    blocked.signal()
                    release.wait()
                }
                XCTAssertEqual(blocked.wait(timeout: .now() + 5), .success)
                device.compileShader(request) { error in
                    XCTAssertTrue(Thread.isMainThread)
                    XCTAssertNil(owners.shader)
                    XCTAssertNil(owners.source)
                    XCTAssertNil(owners.device)
                    XCTAssertEqual((error as NSError?)?.code, fails ? 2 : nil)
                    XCTAssertEqual((error as NSError?)?.userInfo[NSUnderlyingErrorKey] != nil, fails)
                    owners.callbacks += 1
                    completion.fulfill()
                }
            }
            XCTAssertNotNil(owners.shader)
            XCTAssertNotNil(owners.source)
            XCTAssertNotNil(owners.device)
            release.signal()
            // Occupy the main thread until the worker has retired its request;
            // completion must own only the handler and optional error.
            waitForRequestRetirement(owners)
            XCTAssertNil(owners.shader)
            XCTAssertNil(owners.source)
            XCTAssertNil(owners.device)
            XCTAssertEqual(owners.callbacks, 0)
            await fulfillment(of: [completion], timeout: 5)
            XCTAssertEqual(owners.callbacks, 1)
        }
    }

    func testShaderTypeIsCopiedComparedAndRequiredForDirectCompilation() throws {
        let source = ShaderLibrary(data: try Data(contentsOf: fixtureURL()))
        let request = shader(source, .float(0.25)).makeRBShader(in: nil)
        let device = RBDevice(device: nil)
        XCTAssertNil(request.type)
        XCTAssertThrowsError(try device.compileShader(request)) { error in
            XCTAssertEqual((error as NSError).code, 5)
            XCTAssertNil((error as NSError).userInfo[NSUnderlyingErrorKey])
        }
        XCTAssertTrue(device.rbDevice.functionLibraries.isEmpty)
        request.type = .colorEffect
        let copy = request.copy()
        XCTAssertEqual(copy, request)
        XCTAssertTrue(copy.closure === request.closure)
        copy.type = .layerEffect
        XCTAssertNotEqual(copy, request)
        XCTAssertEqual(request.type, .colorEffect)
        XCTAssertNoThrow(try device.compileShader(request))
    }

    private final class ImageCalls: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        func append() {
            lock.lock()
            value += 1
            lock.unlock()
        }
        var count: Int {
            lock.lock()
            defer { lock.unlock() }
            return value
        }
    }

    private func generatedImage(_ calls: ImageCalls) -> VUI.Image {
        VUI.Image(size: CGSize(width: 2, height: 2)) { drawing in
            calls.append()
            drawing.fill(Path(CGRect(x: 0, y: 0, width: 2, height: 2)), with: .color(.red))
        }
    }

    func testNilCompileEnvironmentBuildsOnlyArgumentDescriptors() {
        let calls = ImageCalls()
        let request = VUI.Shader(function: ShaderFunction(library: .init(data: Data()), name: "metadata"),
            arguments: [.color(.primary), .colorArray([.primary, .red]), .data(Data(0..<32)),
                        .floatArray((0..<7).map { Float($0) }), .image(generatedImage(calls))])
        let resolved = request.makeRBShader(in: nil)
        XCTAssertEqual(calls.count, 0)
        XCTAssertEqual(resolved.arguments.count, 5)
        guard resolved.arguments.count == 5 else { return }
        let values = resolved.arguments
        XCTAssertEqual(values[0].type, .color)
        XCTAssertEqual(values[0].count, 1)
        XCTAssertEqual(values[0].floats, [0, 0, 0, 0])
        XCTAssertEqual(values[0].colorSpace, .linearSRGB)
        XCTAssertEqual(values[0].headroom, 0)
        for index in [1, 2] {
            XCTAssertEqual(values[index].count, 0)
            XCTAssertEqual(values[index].flags, 3)
            XCTAssertTrue(values[index].data.isEmpty)
        }
        XCTAssertEqual(values[1].type, .color)
        XCTAssertEqual(values[2].type, .data)
        XCTAssertEqual(values[3].count, 7)
        XCTAssertEqual(values[3].floats, (0..<7).map { Float($0) })
        XCTAssertEqual(values[4].type, .image)
        XCTAssertEqual(values[4].count, 1)
        XCTAssertNil(values[4].image)
    }

    func testReflectionCompileUsesMetadataWithoutResolvingResources() async throws {
        try await checkCompileMetadata(graphics: nil)
    }

    func testGPUCompileUsesMetadataWithoutResolvingResources() async throws {
        try await checkCompileMetadata(graphics: graphicsContext())
    }

    private func checkCompileMetadata(graphics: GraphicsDeviceContext?) async throws {
        let previous = appContext
        appContext = StyleTestAppContext(graphicsDeviceContext: graphics)
        defer { appContext = previous }
        let calls = ImageCalls()
        let imageURL = try fixtureURL("custom_image")
        for library in [ShaderLibrary(data: try Data(contentsOf: imageURL)), ShaderLibrary(url: imageURL)] {
            let request = VUI.Shader(function: ShaderFunction(library: library, name: "custom_image"),
                arguments: [.image(generatedImage(calls))])
            try await request.compile(as: .shapeStyle)
            try await request.compile(as: .shapeStyle)
        }
        XCTAssertEqual(calls.count, 0)
        for count in [0, 2] {
            let request = VUI.Shader(function: ShaderFunction(library: .init(url: imageURL), name: "custom_image"),
                arguments: (0..<count).map { _ in .image(generatedImage(calls)) })
            do {
                try await request.compile(as: .shapeStyle)
                XCTFail("Expected a cold image-arity failure: \(count)")
            } catch {
                XCTAssertEqual((error as NSError).code, 2)
                XCTAssertNotNil((error as NSError).userInfo[NSUnderlyingErrorKey])
            }
        }
        for suffix in ["single_array_float", "single_array_color", "variable_float", "variable_color", "variable_data"] {
            let name = "custom_shading_" + suffix
            let url = try fixtureURL(name)
            for count in [0, 1, 257] {
                let arguments: [VUI.Shader.Argument] = [
                    .colorArray(Array(repeating: .red, count: count)),
                    .data(Data(repeating: 1, count: count)),
                    .floatArray(Array(repeating: 0.25, count: count)),
                ]
                for (kind, argument) in arguments.enumerated() {
                    for library in [ShaderLibrary(data: try Data(contentsOf: url)), ShaderLibrary(url: url)] {
                        let request = VUI.Shader(function: ShaderFunction(library: library, name: name),
                            arguments: [argument])
                        do { try await request.compile(as: .shapeStyle) }
                        catch { XCTFail("Cold metadata \(suffix)/\(kind)/\(count): \(error)") }
                    }
                }
            }
        }
        let flatDataURL = try fixtureURL("custom_arguments")
        for library in [ShaderLibrary(data: try Data(contentsOf: flatDataURL)), ShaderLibrary(url: flatDataURL)] {
            let request = VUI.Shader(function: ShaderFunction(library: library, name: "custom_arguments"),
                arguments: [.floatArray([]), .colorArray([]), .data(Data([1])), .boundingRect])
            try await request.compile(as: .shapeStyle)
        }
        let scalarArguments: [VUI.Shader.Argument] = [
            .float4(0.25, 0.5, 0.75, 1), .boundingRect, .color(.red), .data(Data([1])),
        ]
        for (name, color) in [("custom_shading_scalar_color", true), ("custom_shape", false)] {
            let url = try fixtureURL(name)
            for (index, argument) in scalarArguments.enumerated() {
                let succeeds = color ? index == 2 : index < 2
                for library in [ShaderLibrary(data: try Data(contentsOf: url)), ShaderLibrary(url: url)] {
                    let request = VUI.Shader(function: ShaderFunction(library: library, name: name),
                        arguments: color ? [argument] : [argument, .boundingRect])
                    do {
                        try await request.compile(as: .shapeStyle)
                        XCTAssertTrue(succeeds, "Cold scalar \(name)/\(index)")
                    } catch {
                        XCTAssertFalse(succeeds, "Cold scalar \(name)/\(index): \(error)")
                        XCTAssertEqual((error as NSError).code, 2)
                        XCTAssertNotNil((error as NSError).userInfo[NSUnderlyingErrorKey])
                    }
                }
            }
        }
        XCTAssertEqual(calls.count, 0)
    }

}


extension RBPreparedShaderTests {
    @MainActor
    func testAutomaticCollectionRetiresOrdinaryFunctionsButKeepsProtectedAndRecentOwners() async throws {
        try await withGraphicsTestDeviceContext { graphics in
            let owner = RBDevice(device: graphics.device)
            let device = owner.rbDevice
            device.queue.sync {}
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".bundle")
            defer { try? FileManager.default.removeItem(at: root) }
            let other = "custom_shading_scalar_color"
            let bundle = try resourceBundle(root, files: [
                "SPIRV/\(fixtureName).frag.spv": Data(contentsOf: fixtureURL()),
                "SPIRV/\(other).frag.spv": Data(contentsOf: fixtureURL(other)),
            ])
            let library = ShaderLibrary.bundle(bundle)
            let ordinarySource = ShaderLibrary(url: try fixtureURL())
            let negativeSource = ShaderLibrary(data: Data([0]))
            let frame = RBRenderFrame(device: device)
            let requests = [shader(library, .float(0.25)), shader(library, .float(0.25)),
                shader(library, .color(.red), name: other), shader(library, .float(0.25), name: "missing"),
                shader(library, .color(.red), name: other)]
                .map { $0.makeRBShader(in: nil) }
            let usages: [VUI.Shader.UsageType] = [.shapeStyle, .colorEffect, .shapeStyle, .shapeStyle, .colorEffect]
            let ordinaryRequest = shader(ordinarySource, .float(0.25)).makeRBShader(in: nil)
            let negativeRequest = shader(negativeSource, .float(0.25)).makeRBShader(in: nil)
            let watched = requests.map { _ in RetiredOwners() }
            let old = RBDevice.Device.currentAge &- 1201
            var identifiers: [UInt32] = []
            for (index, request) in requests.enumerated() {
                let function = try request.closure.function.function(in: frame, closure: request.closure,
                    usage: usages[index])
                device.withQueueContext { _ = frame.functionID(function) }
                let prepared = try XCTUnwrap(device.functionLibraries[library.rbLibrary.library.identifier]?.library)
                XCTAssertEqual(prepared.frameID, frame.frameID)
                XCTAssertEqual(prepared.age, frame.age, "Frame lookup must stamp the Library before receiving")
                if index != 3 {
                    _ = try device.encoderQueue.sync { try function.loadFunction(on: device) }
                }
                if index == 0 {
                    _ = try device.compileShader(request.closure, usage: usages[index])
                } else if index == 1 {
                    let wrong = shader(library, .float2(1, 2)).makeRBShader(in: nil)
                    let previous = function.backend
                    XCTAssertThrowsError(try device.compileShader(wrong.closure, usage: usages[index]))
                    XCTAssertTrue(function.isProtected)
                    XCTAssertFalse(function.explicitlyCompiled)
                    XCTAssertTrue(function.backend === previous)
                }
                device.withQueueContext {
                    function.setFrameID(frame.frameID &+ 1, age: index == 4 ? frame.age : old)
                }
                identifiers.append(function.identifier)
                watched[index].function = function
                watched[index].backend = function.backend
                watched[index].library = prepared
            }
            let ordinaryOwners = RetiredOwners()
            try device.withQueueContext {
                let function = try ordinaryRequest.closure.function.function(in: frame,
                    closure: ordinaryRequest.closure, usage: .shapeStyle)
                _ = frame.functionID(function)
                function.setFrameID(frame.frameID &+ 1, age: old)
                let prepared = try XCTUnwrap(device.functionLibraries[ordinarySource.rbLibrary.library.identifier]?.library)
                prepared.setFrameID(frame.frameID, age: old)
                ordinaryOwners.function = function
                ordinaryOwners.library = prepared
                ordinaryOwners.backend = try device.encoderQueue.sync { try function.loadFunction(on: device) }
                XCTAssertThrowsError(try negativeRequest.closure.function.function(in: frame,
                    closure: negativeRequest.closure, usage: .shapeStyle))
                watched[0].library!.setFrameID(frame.frameID, age: old)
            }
            device.queue.sync {} // Finish queuing the negative source's deferred error.
            let encoderEntered = DispatchSemaphore(value: 0)
            let releaseEncoder = DispatchSemaphore(value: 0)
            let collected = DispatchSemaphore(value: 0)
            device.encoderQueue.async {
                encoderEntered.signal()
                releaseEncoder.wait()
            }
            XCTAssertEqual(encoderEntered.wait(timeout: .now() + 5), .success)
            defer { releaseEncoder.signal() }
            device.requestBufferCollection()
            device.queue.async { collected.signal() }
            XCTAssertEqual(collected.wait(timeout: .now() + 0.1), .timedOut,
                "Collection must drain earlier CPU encoding before retiring borrowed Functions")
            XCTAssertNotNil(watched[2].function)
            XCTAssertNotNil(ordinaryOwners.library)
            releaseEncoder.signal()
            XCTAssertEqual(collected.wait(timeout: .now() + 5), .success)
            for index in [0, 1, 4] { XCTAssertNotNil(watched[index].function) }
            for index in [2, 3] {
                XCTAssertNil(watched[index].function)
                XCTAssertNil(watched[index].backend)
            }
            XCTAssertNil(ordinaryOwners.library)
            XCTAssertNil(ordinaryOwners.function)
            XCTAssertNil(ordinaryOwners.backend)
            XCTAssertEqual(ordinarySource.rbLibrary.library.observerCount, 0)
            XCTAssertEqual(library.rbLibrary.library.observerCount, 1)
            XCTAssertEqual(negativeSource.rbLibrary.library.observerCount, 1)
            device.withQueueContext {
                XCTAssertNotNil(device.functionLibraries[negativeSource.rbLibrary.library.identifier])
                XCTAssertNil(device.functionLibraries[negativeSource.rbLibrary.library.identifier]?.library)
            }
            let next = RBRenderFrame(device: device)
            for index in requests.indices {
                let request = requests[index]
                let function = try request.closure.function.function(in: next, closure: request.closure,
                    usage: usages[index])
                if [0, 1, 4].contains(index) { XCTAssertEqual(function.identifier, identifiers[index]) }
                else { XCTAssertNotEqual(function.identifier, identifiers[index]) }
            }
            _ = try ordinaryRequest.closure.function.function(in: next, closure: ordinaryRequest.closure,
                usage: .shapeStyle)
            XCTAssertEqual(ordinarySource.rbLibrary.library.observerCount, 1)
            withExtendedLifetime((library, ordinarySource, negativeSource, requests, ordinaryRequest,
                                  negativeRequest, frame, next, owner)) {}
        }
    }

    func testCollectionCanRetireAFunctionLibraryDuringSourceFinalization() async throws {
        let owner = RBDevice(device: nil)
        let device = owner.rbDevice
        var wrapper: RBShaderLibrary? = RBShaderLibrary(source: .data(try Data(contentsOf: fixtureURL())))
        let source = wrapper!.library
        var request: RBCustomShader.Closure? = .init(library: source, name: fixtureName,
            arguments: [.init(type: .float, floats: [0.25])])
        let frame = RBRenderFrame(device: device)
        weak var prepared: RBFunctionLibrary?
        try device.withQueueContext {
            _ = try request!.function.function(in: frame, closure: request!, usage: .shapeStyle)
            prepared = device.functionLibraries[source.identifier]?.library
            prepared!.setFrameID(frame.frameID, age: RBDevice.Device.currentAge &- 1201)
        }
        let entered = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        device.queue.async {
            entered.signal()
            release.wait()
        }
        XCTAssertEqual(entered.wait(timeout: .now() + 5), .success)
        defer { release.signal() }
        device.requestBufferCollection()
        request = nil
        wrapper = nil
        let lock = observerLock(source)
        var held = false
        for _ in 0..<500 {
            if isLocked(lock) {
                held = true
                break
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(held)
        XCTAssertEqual(source.referenceCount, 0)
        release.signal()
        let drained = DispatchSemaphore(value: 0)
        device.queue.async { drained.signal() }
        let completed = { drained.wait(timeout: .now() + 5) }()
        XCTAssertEqual(completed, .success, "Collection and source callback must finish without a lock cycle")
        guard completed == .success else { return }
        XCTAssertNil(prepared)
        XCTAssertEqual(source.observerCount, 0)
        XCTAssertTrue(device.withQueueContext { device.functionLibraries.isEmpty })
        withExtendedLifetime((source, owner)) {}
    }
}
