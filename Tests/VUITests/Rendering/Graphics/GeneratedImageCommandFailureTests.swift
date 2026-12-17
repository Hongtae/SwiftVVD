import Foundation
import Synchronization
import XCTest
@testable import VVD
@testable import VUI

final class GeneratedImageCommandFailureTests: XCTestCase {
    private final class CommandQueueControl: CommandQueue, @unchecked Sendable {
        let base: CommandQueue
        private let failure = Mutex((armed: false, rejected: 0, requests: 0))

        init(_ base: CommandQueue) { self.base = base }
        var device: GraphicsDevice { base.device }
        var flags: CommandQueueFlags { base.flags }
        var rejectionCount: Int { failure.withLock { $0.rejected } }
        var requestCount: Int { failure.withLock { $0.requests } }

        func rejectNextBuffer() { failure.withLock { $0.armed = true } }

        func makeCommandBuffer() -> CommandBuffer? {
            let reject = failure.withLock { state in
                state.requests += 1
                guard state.armed else { return false }
                state.armed = false
                state.rejected += 1
                return true
            }
            return reject ? nil : base.makeCommandBuffer()
        }

        @MainActor
        func makeSwapChain(target: any VVD.Window) -> SwapChain? {
            base.makeSwapChain(target: target)
        }
    }

    private final class CompletionQueue: CommandQueue, @unchecked Sendable {
        let base: CommandQueue
        let errors: [CommandBufferError?]
        let arrived = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let delivered = DispatchSemaphore(value: 0)
        let factoryEntered = DispatchSemaphore(value: 0)
        let allowFactory = DispatchSemaphore(value: 0)
        let observesCopy: Bool
        private let holdFirstFactory: Bool
        private let holdCompletion: Bool
        private let factories = Mutex(0)
        private let requests = Mutex(0)
        let deliveryFailures = Mutex(0)
        var requestCount: Int { requests.withLock { $0 } }
        var device: GraphicsDevice { base.device }
        var flags: CommandQueueFlags { base.flags }

        init(_ base: CommandQueue, errors: [CommandBufferError?], holdFirstFactory: Bool = false,
             holdCompletion: Bool = true, observesCopy: Bool = false) {
            self.observesCopy = observesCopy
            self.base = base
            self.errors = errors
            self.holdFirstFactory = holdFirstFactory
            self.holdCompletion = holdCompletion
        }

        func makeCommandBuffer() -> CommandBuffer? {
            let index = factories.withLock { count in
                defer { count += 1 }
                return count
            }
            if holdFirstFactory && index == 0 {
                factoryEntered.signal()
                if allowFactory.wait(timeout: .now() + 10) != .success {
                    deliveryFailures.withLock { $0 += 1 }
                }
            }
            guard let commands = base.makeCommandBuffer() else { return nil }
            return Buffer(base: commands, queue: self)
        }

        @MainActor
        func makeSwapChain(target: any VVD.Window) -> SwapChain? { base.makeSwapChain(target: target) }

        private final class Buffer: CommandBuffer, @unchecked Sendable {
            let base: CommandBuffer
            let queue: CompletionQueue
            private var rendered = false
            var commandQueue: CommandQueue { queue }
            var device: GraphicsDevice { base.device }
            var status: CommandBufferStatus { base.status }

            init(base: CommandBuffer, queue: CompletionQueue) {
                self.base = base
                self.queue = queue
            }

            func makeRenderCommandEncoder(descriptor: RenderPassDescriptor) -> RenderCommandEncoder? {
                rendered = true
                return base.makeRenderCommandEncoder(descriptor: descriptor)
            }
            func makeComputeCommandEncoder() -> ComputeCommandEncoder? { base.makeComputeCommandEncoder() }
            func makeCopyCommandEncoder() -> CopyCommandEncoder? { base.makeCopyCommandEncoder() }
            func encodeWaitEvent(_ event: GPUEvent) { base.encodeWaitEvent(event) }
            func encodeSignalEvent(_ event: GPUEvent) { base.encodeSignalEvent(event) }
            func encodeWaitSemaphore(_ semaphore: GPUSemaphore, value: UInt64) {
                base.encodeWaitSemaphore(semaphore, value: value)
            }
            func encodeSignalSemaphore(_ semaphore: GPUSemaphore, value: UInt64) {
                base.encodeSignalSemaphore(semaphore, value: value)
            }
            func addCompletedHandler(_ handler: @escaping @Sendable (CommandBuffer) -> Void) {
                base.addCompletedHandler(handler)
            }
            func addCompletedHandler(_ handler: @escaping @Sendable (CommandBuffer, CommandBufferError?) -> Void) {
                // Inject the result into the operation under test. A generated
                // image may also initialize its device's mask on this queue.
                guard rendered || queue.observesCopy else {
                    base.addCompletedHandler(handler)
                    return
                }
                let index = queue.requests.withLock { value in
                    defer { value += 1 }
                    return value
                }
                base.addCompletedHandler { [weak self, queue, index] commands, error in
                    if error != nil { queue.deliveryFailures.withLock { $0 += 1 } }
                    queue.arrived.signal()
                    if queue.holdCompletion && queue.release.wait(timeout: .now() + 10) != .success {
                        queue.deliveryFailures.withLock { $0 += 1 }
                    }
                    let result = queue.errors.indices.contains(index) ? queue.errors[index] : nil
                    handler(self ?? Buffer(base: commands, queue: queue), result)
                    queue.delivered.signal()
                }
            }
            func commit() throws(CommandBufferError) { try base.commit() }
        }
    }

    @MainActor
    func testFailedBitmapTransferInvalidatesDerivedTexturesAndRetriesOriginal() async throws {
        final class StagingDevice: GraphicsDeviceFeatureMask, @unchecked Sendable {
            override func makeTextureBuffer(pixelFormat: PixelFormat, width: Int, height: Int) -> TextureBuffer? {
                nil
            }
        }

        try await withGraphicsTestDeviceContext { backend in
            let device = StagingDevice(backend.device, features: backend.device.features)
            let base = device.wrapping(try XCTUnwrap(backend.renderQueue()))
            let queue = CompletionQueue(base, errors: [.executionFailed(message: "bitmap transfer"), nil],
                                        observesCopy: true)
            let commands = try XCTUnwrap(queue.makeCommandBuffer())
            let consumer = try XCTUnwrap(base.makeCommandBuffer())
            let logical = RBDevice(device: device).rbDevice
            let frame = RBRenderFrame(device: logical, commandBuffer: commands)
            let bitmap = try XCTUnwrap(VVD.Image(width: 1, height: 1, pixelFormat: .rgb8, data: Data([255, 0, 0])))
            let header = ImageTexture(bitmap: bitmap, colorSpace: .sRGB)
            let cache = RBTextureCache(source: header, device: logical)
            try withExtendedLifetime(header) {
                let original = try logical.withQueueContext {
                    try XCTUnwrap(cache.prepareBitmap(in: frame, commands: commands))
                }
                XCTAssertEqual(queue.arrived.wait(timeout: .now() + 10), .success)
                let view = RBTexture(texture: original.texture, parent: original)
                let derived = RBTexture(texture: original.texture)
                _ = derived.setPreparation(on: consumer, source: view)
                XCTAssertTrue(derived.canSample(on: consumer))
                queue.release.signal()
                XCTAssertEqual(queue.delivered.wait(timeout: .now() + 10), .success)
                for texture in [original, view, derived] {
                    XCTAssertFalse(texture.canSample(on: consumer))
                    XCTAssertFalse(texture.prepareForSampling(on: consumer))
                }

                let retry = try logical.withQueueContext {
                    try XCTUnwrap(cache.prepareBitmap(in: frame, commands: commands))
                }
                XCTAssertFalse(original === retry)
                queue.release.signal()
                XCTAssertEqual(queue.delivered.wait(timeout: .now() + 10), .success)
                XCTAssertTrue(retry.prepareForSampling(on: consumer))
                XCTAssertEqual(queue.deliveryFailures.withLock { $0 }, 0)
            }
        }
    }

    @MainActor
    func testCPUImageRejectsFailedExecutionAndAllowsFreshRendering() async throws {
        // The controlled result is delivered only after real GPU completion.
        // It checks the portable CPU-image adapter, not a physical device fault.
        try await withGraphicsTestDeviceContext { deviceContext in
            let base = try XCTUnwrap(deviceContext.renderQueue())
            let bounds = CGRect(x: 0, y: 0, width: 8, height: 8)
            let ink = CGRect(x: 2, y: 1, width: 4, height: 6)
            let errors: [CommandBufferError?] = [nil,
                .executionFailed(message: "controlled CPU image failure"),
                .deviceLost(message: "controlled CPU image failure"),
                .timeout(message: "controlled CPU image failure"), nil]
            let expected = (0..<8).flatMap { y in
                (0..<8).flatMap { x -> [UInt8] in
                    ink.contains(CGPoint(x: CGFloat(x) + 0.5, y: CGFloat(y) + 0.5))
                        ? [255, 0, 0, 255] : [0, 0, 0, 0]
                }
            }
            for profile in 0...1 {
                for (index, error) in errors.enumerated() {
                    let queue = CompletionQueue(base, errors: [error], holdCompletion: false)
                    let inputs = GraphicsContext.DrawingInputs(sceneResources: SceneResources(),
                        viewport: bounds, contentScaleFactor: 1, resourceCommandQueue: queue)
                    let list = RBDisplayList(viewport: bounds)
                    list.builder.setProfile(.init(rawValue: UInt8(profile)))
                    let drawing = GraphicsContext(recording: list, environment: .init(), inputs: inputs)
                    drawing.fill(Path(ink), with: .color(Color(.sRGB, red: 1, green: 0, blue: 0)),
                                 style: .init(antialiased: false))
                    let image = RenderBackend.readImage(list.moveContents(), inputs: inputs,
                        environment: .init(), commandQueue: queue,
                        deviceContext: deviceContext, timeout: 5)
                    if error == nil {
                        let image = try XCTUnwrap(image)
                        XCTAssertEqual(Array(image.data), expected)
                        try Self.capture(image.data, name: "cpu-completion-\(profile)-\(index)")
                    } else {
                        XCTAssertNil(image, "Failed execution must not publish CPU pixels")
                    }
                    XCTAssertEqual(queue.requestCount, 1)
                    XCTAssertEqual(queue.deliveryFailures.withLock { $0 }, 0)
                }
            }
        }
    }

    @MainActor
    func testCompletedProviderRetriesOnceWithOriginalBackingAndRecording() async throws {
        try await withGraphicsTestDeviceContext { deviceContext in
            let base = try XCTUnwrap(deviceContext.renderQueue())
            let bounds = CGRect(x: 0, y: 0, width: 8, height: 8)
            let ink = CGRect(x: 2, y: 1, width: 4, height: 6)
            let cases: [[CommandBufferError?]] = [
                [.internalError(message: "controlled"), nil],
                [.timeout(message: "controlled"), nil],
                [.internalError(message: "controlled"), .internalError(message: "controlled")],
                [.pageFault(message: "controlled")],
                [.executionFailed(message: "controlled")]
            ]
            for profile in 0...1 {
                for mask in [false, true] {
                    var fixtures = cases.map { (errors: $0, options: Optional<RasterizationOptions>.none) }
                    if profile == 1 && !mask {
                        // A linear 8-bit output resolves into its own published texture.
                        fixtures.append(([.timeout(message: "bitmap resolve retry"), nil], .init(colorMode: .linear)))
                    }
                    for (caseIndex, fixture) in fixtures.enumerated() {
                        let errors = fixture.errors
                        let queue = CompletionQueue(base, errors: errors)
                        let inputs = GraphicsContext.DrawingInputs(sceneResources: SceneResources(),
                            viewport: bounds, contentScaleFactor: 1, resourceCommandQueue: queue)
                        let list = RBDisplayList(viewport: bounds)
                        list.builder.setProfile(.init(rawValue: UInt8(profile)))
                        let drawing = GraphicsContext(recording: list, environment: .init(), inputs: inputs)
                        drawing.fill(Path(ink), with: .color(.white), style: .init(antialiased: false))
                        var contents = list.moveContents() as RBMovedDisplayListContents?
                        weak let retiredContents = contents
                        var owner: RBDevice? = RBDevice(device: queue.device)
                        weak let retainedDevice = owner
                        var provider: RBImageProvider? = try XCTUnwrap(RBImageProvider(
                            contents: contents!, size: bounds.size, device: owner!, options: fixture.options))
                        weak let retainedProvider = provider
                        let header = try XCTUnwrap(provider!.makeImage())
                        contents = nil
                        owner = nil
                        provider!.startRendering(inputs: inputs, environment: .init(),
                                                 commandQueue: queue, prefersMask: mask)
                        let backing = try XCTUnwrap(header.texture)
                        provider = nil
                        XCTAssertEqual(queue.arrived.wait(timeout: .now() + 10), .success)
                        XCTAssertNotNil(retiredContents)
                        for attempt in errors.indices {
                            if attempt > 0 {
                                XCTAssertEqual(queue.arrived.wait(timeout: .now() + 10), .success)
                                XCTAssertNotNil(retiredContents, "Retry must preserve the recording")
                                XCTAssertTrue(header.texture === backing, "Retry must preserve the backing")
                            }
                            queue.release.signal()
                            XCTAssertEqual(queue.delivered.wait(timeout: .now() + 10), .success)
                        }
                        retainedProvider?.wait(for: .completed)
                        let deadline = Date(timeIntervalSinceNow: 5)
                        while retiredContents != nil && Date() < deadline { Thread.sleep(forTimeInterval: 0.001) }
                        XCTAssertNil(retiredContents)
                        XCTAssertEqual(queue.requestCount, errors.count)
                        XCTAssertEqual(queue.deliveryFailures.withLock { $0 }, 0)
                        XCTAssertNotNil(retainedDevice)
                        XCTAssertTrue(header.texture === backing, "Terminal errors do not discard existing backing")
                        XCTAssertEqual(retainedProvider?.makeImage() == nil, errors.last! != nil,
                            "A terminal failure rejects a newly requested header")
                        let expected = (0..<8).flatMap { y in
                            (0..<8).flatMap { x -> [UInt8] in
                                let alpha: UInt8 = ink.contains(CGPoint(x: CGFloat(x)+0.5, y: CGFloat(y)+0.5)) ? 255 : 0
                                return [alpha, alpha, alpha, alpha]
                            }
                        }
                        let pixels: [UInt8]
                        if mask {
                            XCTAssertEqual(backing.pixelFormat, .r8Unorm)
                            let commands = try XCTUnwrap(base.makeCommandBuffer())
                            let receiver = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(),
                                environment: .init(), viewport: bounds, contentOffset: .zero,
                                contentScaleFactor: 1, resolution: bounds.size, commandBuffer: commands))
                            let target = receiver.backdrop
                            let pass = try XCTUnwrap(receiver.beginRenderPass(viewport: bounds,
                                renderTarget: target, loadAction: .clear, clearColor: .clear,
                                useStencil: false, useMSAA: false))
                            XCTAssertTrue(receiver.drawingBackend.encodeMaskQuad(renderPass: pass,
                                texture: backing, shader: .rcImage, opacity: 1, blendState: .alphaBlend))
                            pass.end()
                            let completed = DispatchSemaphore(value: 0)
                            commands.addCompletedHandler { _ in completed.signal() }
                            try commands.commit()
                            XCTAssertEqual(completed.wait(timeout: .now() + 10), .success)
                            pixels = try readGraphicsRGBA8(target, device: deviceContext)
                        } else {
                            pixels = try readGraphicsRGBA8(backing, device: deviceContext)
                        }
                        try Self.capture(Data(pixels), name: "completion-\(profile)-\(mask)-\(caseIndex)")
                        XCTAssertEqual(pixels, expected, "profile=\(profile), mask=\(mask), attempts=\(errors.count)")
                        header.purgeResources(reason: .appTermination)
                        let retirement = Date(timeIntervalSinceNow: 5)
                        while retainedProvider != nil && Date() < retirement { Thread.sleep(forTimeInterval: 0.001) }
                        XCTAssertNil(retainedProvider, "Terminal pending/job owners must retire")
                        XCTAssertNil(retainedDevice)
                    }
                }
            }
        }
    }

    @MainActor
    func testPreparationTimeoutKeepsHeaderAndPendingRecording() async throws {
        try await withGraphicsTestDeviceContext { deviceContext in
            let base = try XCTUnwrap(deviceContext.renderQueue())
            let queue = CompletionQueue(base, errors: [nil], holdFirstFactory: true)
            let bounds = CGRect(x: 0, y: 0, width: 8, height: 8)
            let inputs = GraphicsContext.DrawingInputs(sceneResources: SceneResources(),
                viewport: bounds, contentScaleFactor: 1, resourceCommandQueue: queue)
            let list = RBDisplayList(viewport: bounds)
            let drawing = GraphicsContext(recording: list, environment: .init(), inputs: inputs)
            drawing.fill(Path(bounds), with: .color(Color(.sRGBLinear, red: 1, green: 0, blue: 0)), style: .init(antialiased: false))
            var contents: RBMovedDisplayListContents? = list.moveContents()
            weak let retiredContents = contents
            let owner = RBDevice(device: queue.device)
            let provider = try XCTUnwrap(RBImageProvider(contents: contents!, size: bounds.size, device: owner))
            let header = try XCTUnwrap(provider.makeImage())
            contents = nil
            // This gate delays the first image command. Finish the
            // independent library load on the same device queue first.
            let logical = owner.rbDevice
            XCTAssertNotNil(logical.withQueueContext { logical.defaultLibrary })
            provider.startRendering(inputs: inputs, environment: .init(), commandQueue: queue,
                                    prefersMask: false, asynchronous: true)
            XCTAssertEqual(queue.factoryEntered.wait(timeout: .now() + 10), .success)
            let start = ContinuousClock.now
            XCTAssertNil(header.texture, "Unavailable preparation must return within its wait budget")
            XCTAssertGreaterThanOrEqual(start.duration(to: .now), .milliseconds(200))
            XCTAssertNotNil(provider.makeImage(), "Timeout does not reject a header")
            XCTAssertNotNil(retiredContents, "Timeout must retain pending production")
            queue.allowFactory.signal()
            XCTAssertEqual(queue.arrived.wait(timeout: .now() + 10), .success)
            XCTAssertNotNil(header.texture)
            queue.release.signal()
            XCTAssertEqual(queue.delivered.wait(timeout: .now() + 10), .success)
            XCTAssertTrue(provider.wait(for: .completed))
            XCTAssertNil(retiredContents)
            XCTAssertEqual(queue.deliveryFailures.withLock { $0 }, 0)
            let pixels = try readGraphicsRGBA8(XCTUnwrap(header.texture), device: deviceContext)
            XCTAssertEqual(pixels, Array(repeating: [UInt8(255), 0, 0, 255], count: 64).flatMap { $0 })
            try Self.capture(Data(pixels), name: "wait-preparation")
        }
    }

    @MainActor
    func testRetryWaitUsesCurrentLogicalFrameWithoutRetiringTimedOutWork() async throws {
        try await withGraphicsTestDeviceContext { deviceContext in
            let base = try XCTUnwrap(deviceContext.renderQueue())
            let queue = CompletionQueue(base, errors: [.internalError(message: "controlled"), nil])
            let bounds = CGRect(x: 0, y: 0, width: 8, height: 8)
            let inputs = GraphicsContext.DrawingInputs(sceneResources: SceneResources(),
                viewport: bounds, contentScaleFactor: 1, resourceCommandQueue: queue)
            let list = RBDisplayList(viewport: bounds)
            let drawing = GraphicsContext(recording: list, environment: .init(), inputs: inputs)
            drawing.fill(Path(bounds), with: .color(Color(.sRGBLinear, red: 1, green: 0, blue: 0)), style: .init(antialiased: false))
            var contents: RBMovedDisplayListContents? = list.moveContents()
            weak let retiredContents = contents
            let owner = RBDevice(device: queue.device)
            let other = RBDevice(device: queue.device)
            let provider = try XCTUnwrap(RBImageProvider(contents: contents!, size: bounds.size, device: owner))
            let header = try XCTUnwrap(provider.makeImage())
            contents = nil
            provider.startRendering(inputs: inputs, environment: .init(), commandQueue: queue, prefersMask: false)
            let backing = try XCTUnwrap(header.texture)
            XCTAssertEqual(queue.arrived.wait(timeout: .now() + 10), .success)
            let receiver = RBRenderFrame(device: owner.rbDevice)
            let nested = RBRenderFrame(device: owner.rbDevice)
            let foreign = RBRenderFrame(device: other.rbDevice)
            owner.rbDevice.withQueueContext {
                XCTAssertNil(RBRenderFrame.current)
                queue.release.signal()
                XCTAssertEqual(queue.delivered.wait(timeout: .now() + 10), .success)
                XCTAssertFalse(provider.wait(for: .scheduled), "A Device queue without a Frame does not bypass retry")
                XCTAssertNotNil(retiredContents)
                receiver.withQueueContext {
                    XCTAssertTrue(RBRenderFrame.current === receiver)
                    XCTAssertTrue(provider.wait(for: .scheduled))
                    XCTAssertTrue(provider.wait(for: .completed), "Retry receiving in its own Frame must not deadlock")
                    nested.withQueueContext { XCTAssertTrue(RBRenderFrame.current === nested) }
                    XCTAssertTrue(RBRenderFrame.current === receiver)
                    foreign.withQueueContext {
                        XCTAssertTrue(RBRenderFrame.current === foreign)
                        XCTAssertFalse(provider.wait(for: .scheduled), "The same physical GPU does not identify a logical Device")
                    }
                    XCTAssertTrue(RBRenderFrame.current === receiver)
                }
                XCTAssertNil(RBRenderFrame.current)
            }
            XCTAssertEqual(queue.arrived.wait(timeout: .now() + 10), .success)
            XCTAssertFalse(provider.wait(for: .completed), "Terminal CPU receiving has its separate time budget")
            XCTAssertNotNil(retiredContents)
            XCTAssertNotNil(provider.makeImage())
            XCTAssertTrue(header.texture === backing)
            queue.release.signal()
            XCTAssertEqual(queue.delivered.wait(timeout: .now() + 10), .success)
            XCTAssertTrue(provider.wait(for: .completed))
            XCTAssertNil(retiredContents)
            withExtendedLifetime((owner, other, receiver, nested, foreign)) {}
            XCTAssertEqual(queue.requestCount, 2)
            XCTAssertEqual(queue.deliveryFailures.withLock { $0 }, 0)
            let pixels = try readGraphicsRGBA8(backing, device: deviceContext)
            XCTAssertEqual(pixels, Array(repeating: [UInt8(255), 0, 0, 255], count: 64).flatMap { $0 })
            try Self.capture(Data(pixels), name: "wait-retry")
        }
    }

    @MainActor
    func testInlineImageLayoutKeepsHeaderExtentWhileProductionIsPending() async throws {
        try await withGraphicsTestDeviceContext { deviceContext in
            let previous = appContext
            appContext = StyleTestAppContext(graphicsDeviceContext: deviceContext)
            defer { appContext = previous }
            let bundleURL = Bundle.module.bundleURL.deletingLastPathComponent().appendingPathComponent(
                Bundle.module.bundleURL.lastPathComponent.replacingOccurrences(of: "VUITests", with: "VUI"))
            let bundle = try XCTUnwrap(Bundle(url: bundleURL))
            let fontURL = try XCTUnwrap(bundle.url(forResource: "Roboto-VariableFont_wdth,wght",
                withExtension: "ttf", subdirectory: "Fonts/Roboto"))
            let font = VUI.Font.file(fontURL, size: 12)
            let base = try XCTUnwrap(deviceContext.renderQueue())
            let bounds = CGRect(x: 0, y: 0, width: 20, height: 20)
            // Only image production is gated here. Wait for the logical
            // device's independent preload before timing the first command.
            let logical = RBDevice.sharedDevice(base.device).rbDevice
            XCTAssertNotNil(logical.withQueueContext { logical.defaultLibrary })
            var controlMetrics: CGSize?
            var controlPixels: Data?
            for delayed in [false, true] {
                let queue = CompletionQueue(base, errors: [nil], holdFirstFactory: delayed)
                let inputs = GraphicsContext.DrawingInputs(sceneResources: SceneResources(),
                    viewport: bounds, contentScaleFactor: 1, resourceCommandQueue: queue)
                let drawing = GraphicsContext(recording: RBDisplayList(viewport: bounds),
                    environment: .init(), inputs: inputs)
                let image = VUI.Image(size: CGSize(width: 8, height: 8)) { target in
                    target.fill(Path(CGRect(x: 2, y: 1, width: 4, height: 6)),
                        with: .color(.white), style: .init(antialiased: false))
                }
                let text = drawing.resolve(VUI.Text(image).font(font))
                let metrics = text.measure(in: bounds.size)
                if delayed {
                    XCTAssertEqual(queue.factoryEntered.wait(timeout: .now() + 10), .success)
                    XCTAssertEqual(metrics, controlMetrics)
                    queue.allowFactory.signal()
                }
                XCTAssertEqual(queue.arrived.wait(timeout: .now() + 10), .success)
                queue.release.signal()
                XCTAssertEqual(queue.delivered.wait(timeout: .now() + 10), .success)
                drawing.draw(text, at: CGPoint(x: 2, y: 2), anchor: .topLeading)
                let pixels = try XCTUnwrap(RenderBackend.readImage(drawing.recording!.moveContents(),
                    inputs: inputs, environment: .init(), commandQueue: base,
                    deviceContext: deviceContext, timeout: 5)).data
                XCTAssertTrue(pixels.contains { $0 != 0 })
                if delayed {
                    XCTAssertEqual(pixels, controlPixels, "Layout must not freeze unavailable backing into zero UV extent")
                } else {
                    controlMetrics = metrics
                    controlPixels = pixels
                }
                XCTAssertEqual(queue.deliveryFailures.withLock { $0 }, 0)
                try Self.capture(pixels, name: delayed ? "wait-text-delayed" : "wait-text-control")
                withExtendedLifetime((image, text)) {}
            }
        }
    }

    @MainActor
    func testImageRendererReplacementKeepsEachDestinationsPixels() async throws {
        try await withGraphicsTestDeviceContext { device in
            let queue = try XCTUnwrap(device.renderQueue())
            let bounds = CGRect(x: 0, y: 0, width: 8, height: 8)
            let inputs = GraphicsContext.DrawingInputs(sceneResources: SceneResources(), viewport: bounds,
                                                      contentScaleFactor: 1, resourceCommandQueue: queue)
            let red = Color(.sRGB, red: 1, green: 0, blue: 0)
            let blue = Color(.sRGB, red: 0, green: 0, blue: 1)
            let redPixels: [UInt8] = Array(repeating: [UInt8(255), 0, 0, 255], count: 64).flatMap { $0 }
            let bluePixels: [UInt8] = Array(repeating: [UInt8(0), 0, 255, 255], count: 64).flatMap { $0 }
            for recording in [false, true] {
                let commands = try XCTUnwrap(queue.makeCommandBuffer())
                let parent = recording
                    ? GraphicsContext(recording: RBDisplayList(viewport: bounds), environment: .init(), inputs: inputs)
                    : try XCTUnwrap(GraphicsContext(sceneResources: inputs.sceneResources, environment: .init(),
                        viewport: bounds, contentOffset: .zero, contentScaleFactor: 1,
                        resolution: bounds.size, commandBuffer: commands))
                parent.fill(Path(bounds), with: .color(blue))
                func paint(_ child: inout GraphicsContext) {
                    child.fill(Path(bounds), with: .color(red))
                    child = parent
                }
                let generated = parent.resolve(VUI.Image(size: bounds.size, renderer: paint))
                let raster = parent.rasterizeImage(size: bounds.size, imageScale: 1, prefersMask: false,
                                                  renderer: paint)
                // Both producers have queued their work. Observe the completed recordings
                // independently of shader compilation time on a cold device.
                let producer = parent.storage.inputs.renderDevice ?? RBDevice.sharedDevice(queue.device)
                producer.rbDevice.withQueueContext {}
                let textures = try [XCTUnwrap(generated.texture), XCTUnwrap(raster?.texture)]
                if !recording { parent.finish() }
                let completed = DispatchSemaphore(value: 0)
                commands.addCompletedHandler { _ in completed.signal() }
                try commands.commit()
                XCTAssertEqual(completed.wait(timeout: .now() + 10), .success)
                for texture in textures {
                    XCTAssertEqual(try readGraphicsRGBA8(texture, device: device), redPixels)
                }
                if let list = parent.recording {
                    let image = try XCTUnwrap(RenderBackend.readImage(list.moveContents(), inputs: inputs,
                        environment: .init(), commandQueue: queue, deviceContext: device, timeout: 5))
                    XCTAssertEqual(Array(image.data), bluePixels)
                } else {
                    XCTAssertEqual(try readGraphicsRGBA8(parent.backdrop, device: device), bluePixels)
                }
            }
        }
    }

    @MainActor
    func testCommandFactoryFailureRetainsGeneratedImageHeader() async throws {
        try await withGraphicsTestDeviceContext { deviceContext in
            let base = try XCTUnwrap(deviceContext.renderQueue())
            let bounds = CGRect(x: 0, y: 0, width: 8, height: 8)
            for reject in [false, true] {
                let queue = CommandQueueControl(base)
                let inputs = GraphicsContext.DrawingInputs(sceneResources: SceneResources(),
                    viewport: bounds, contentScaleFactor: 1, resourceCommandQueue: queue)
                var calls = 0
                let image = VUI.Image(size: bounds.size) { context in
                    calls += 1
                    let dark = context.environment.colorScheme == .dark
                    context.fill(Path(bounds), with: .color(dark
                        ? Color(.sRGBLinear, red: 0, green: 1, blue: 0)
                        : Color(.sRGBLinear, red: 1, green: 0, blue: 0)),
                        style: .init(antialiased: false))
                }
                if reject { queue.rejectNextBuffer() }
                var retained: [ImageTexture] = []
                var observations: [[String: Any]] = []
                for index in 0..<5 {
                    var environment = EnvironmentValues()
                    environment.colorScheme = index < 3 ? .light : .dark
                    let drawing = GraphicsContext(recording: RBDisplayList(viewport: bounds),
                        environment: environment, inputs: inputs)
                    let resolved = drawing.resolve(image)
                    observations.append(["phase": index, "calls": calls,
                        "width": Double(resolved.size.width), "height": Double(resolved.size.height),
                        "baseline": Double(resolved.baseline), "hasHeader": resolved.resolved.contents != nil,
                        "hasTexture": Self.preparedTexture(resolved.resolved, on: queue) != nil, "rejections": queue.rejectionCount])
                    try Self.capture(observations, name: reject ? "command" : "normal")
                    XCTAssertEqual(queue.rejectionCount, reject ? 1 : 0)
                    // A failed producer still publishes an image header. Its
                    // backing availability does not determine cache admission.
                    guard case let .texture(resource)? = resolved.resolved.contents else {
                        XCTFail("Generated image lost its header after command creation (rejected=\(reject))")
                        break
                    }
                    XCTAssertEqual(resolved.size, bounds.size)
                    XCTAssertEqual(resolved.baseline, 8)
                    XCTAssertEqual(resource.pixelSize, bounds.size)
                    XCTAssertEqual(calls, index < 3 ? 1 : 2)
                    XCTAssertEqual(Self.preparedTexture(resource, on: queue) == nil, reject && index < 3)
                    if index == 1 || index == 2 || index == 4 {
                        XCTAssertTrue(resource === retained.last)
                    } else if index == 3 {
                        XCTAssertFalse(resource === retained[0])
                    }
                    retained.append(resource)
                    if index == 4 {
                        drawing.draw(resolved, in: bounds, style: .init(antialiased: false))
                        let pixels = try XCTUnwrap(RenderBackend.readImage(
                            drawing.recording!.moveContents(), inputs: inputs, environment: environment,
                            commandQueue: base, deviceContext: deviceContext, timeout: 5))
                        XCTAssertEqual(Array(pixels.data), Array(repeating: [UInt8(0), 255, 0, 255], count: 64).flatMap { $0 })
                        try Self.capture(pixels.data, name: reject ? "command" : "normal")
                    }
                }
                withExtendedLifetime((image, retained)) {}
            }
            try self.verifyConsumedCustomPublication(deviceContext)
        }
    }

    @MainActor
    private func verifyConsumedCustomPublication(_ deviceContext: GraphicsDeviceContext) throws {
        // A consumed Custom draw rejection still produces a valid image.
        // Backing/encoder failures have their own preparation result instead.
        let queue = try XCTUnwrap(deviceContext.renderQueue())
        let bounds = CGRect(x: 0, y: 0, width: 8, height: 8)
        let inputs = GraphicsContext.DrawingInputs(sceneResources: SceneResources(),
            viewport: bounds, contentScaleFactor: 1, resourceCommandQueue: queue)
        let url = try XCTUnwrap(Bundle.module.url(forResource: "promoted_values", withExtension: "spv"))
        for kind in 0..<3 {
            let library = ShaderLibrary(url: url)
            let function = ShaderFunction(library: library, name: "promoted_values")
            if kind == 2 {
                // The warm draw must prepare on the same provider Device.
                // A standalone CPU image has its own root outside an app.
                let warm = VUI.Image(size: bounds.size) { context in
                    context.fill(Path(bounds), with: .shader(Shader(function: function,
                        arguments: [.float(0), .float(1)])), style: .init(antialiased: false))
                }
                let drawing = GraphicsContext(recording: RBDisplayList(viewport: bounds),
                    environment: .init(), inputs: inputs)
                let texture = try XCTUnwrap(Self.preparedTexture(drawing.resolve(warm).resolved, on: queue))
                let pixels = try readGraphicsRGBA8(texture, device: deviceContext, clampsRGBToAlpha: false)
                XCTAssertEqual(pixels, Array(repeating: [UInt8(0), 255, 128, 255], count: 64).flatMap { $0 })
                try Self.capture(Data(pixels), name: "custom-warm")
            }
            var calls = 0
            let image = VUI.Image(size: bounds.size) { context in
                calls += 1
                let dark = context.environment.colorScheme == .dark
                let shader = Shader(function: kind == 1
                    ? ShaderFunction(library: library, name: "missing_publication_color") : function,
                    arguments: kind == 2 ? [.float2(0, 1), .float(1)]
                        : [.float(dark ? 1 : 0), .float(1)])
                context.fill(Path(bounds), with: .shader(shader), style: .init(antialiased: false))
            }
            var headers: [ImageTexture] = []
            var observations: [[String: Any]] = []
            for step in 0..<5 {
                var environment = EnvironmentValues()
                environment.colorScheme = step < 3 ? .light : .dark
                let drawing = GraphicsContext(recording: RBDisplayList(viewport: bounds),
                    environment: environment, inputs: inputs)
                let resolved = drawing.resolve(image)
                guard case let .texture(header)? = resolved.resolved.contents else {
                    XCTFail("A consumed Custom draw lost its generated header (case \(kind), step \(step))")
                    continue
                }
                let texture = try XCTUnwrap(Self.preparedTexture(header, on: queue))
                let pixels = try readGraphicsRGBA8(texture, device: deviceContext, clampsRGBToAlpha: false)
                let color: [UInt8] = kind == 0
                    ? [step < 3 ? 0 : 255, 255, 128, 255] : [0, 0, 0, 0]
                let expected = Array(repeating: color, count: 64).flatMap { $0 }
                XCTAssertEqual(pixels, expected, "case \(kind), step \(step)")
                XCTAssertEqual(calls, step < 3 ? 1 : 2)
                XCTAssertEqual(resolved.size, bounds.size)
                XCTAssertEqual(resolved.baseline, 8)
                if step == 1 || step == 2 || step == 4 {
                    XCTAssertTrue(header === headers.last)
                } else if step == 3 {
                    XCTAssertFalse(header === headers[0])
                }
                observations.append(["case": kind, "step": step, "calls": calls,
                    "width": Double(resolved.size.width), "height": Double(resolved.size.height),
                    "baseline": Double(resolved.baseline), "hasHeader": true, "hasTexture": true,
                    "samePreviousHeader": headers.last.map { $0 === header } ?? false])
                headers.append(header)
                try Self.capture(Data(pixels), name: "custom-\(kind)-\(step)")
                drawing.draw(resolved, in: bounds, style: .init(antialiased: false))
                let outer = try XCTUnwrap(RenderBackend.readImage(drawing.recording!.moveContents(),
                    inputs: inputs, environment: environment, commandQueue: queue,
                    deviceContext: deviceContext, timeout: 5))
                XCTAssertEqual(Array(outer.data), expected)
                try Self.capture(outer.data, name: "custom-\(kind)-\(step)-outer")
            }
            try Self.capture(observations, name: "custom-\(kind)")
            withExtendedLifetime((image, library, headers)) {}
        }
    }

    @MainActor
    func testGeneratedHeaderRetainsDeviceButRetiresCompletedContents() async throws {
        try await withGraphicsTestDeviceContext { deviceContext in
            let base = try XCTUnwrap(deviceContext.renderQueue())
            let bounds = CGRect(x: 0, y: 0, width: 8, height: 8)
            for reject in [false, true] {
                let queue = CommandQueueControl(base)
                let inputs = GraphicsContext.DrawingInputs(sceneResources: SceneResources(),
                    viewport: bounds, contentScaleFactor: 1, resourceCommandQueue: queue)
                let drawing = GraphicsContext(recording: RBDisplayList(viewport: bounds),
                    environment: .init(), inputs: inputs)
                drawing.fill(Path(bounds), with: .color(.red), style: .init(antialiased: false))
                var contents = drawing.recording!.moveContents() as RBMovedDisplayListContents?
                weak let retiredContents = contents
                var owner: RBDevice? = RBDevice(device: queue.device)
                weak let retainedDevice = owner
                var provider = try XCTUnwrap(RBImageProvider(contents: contents!, size: bounds.size,
                                                            device: owner!)) as RBImageProvider?
                weak let retainedProvider = provider
                let header = ImageTexture(provider: provider!)
                contents = nil
                owner = nil
                XCTAssertNotNil(retiredContents)
                if reject { queue.rejectNextBuffer() }
                provider!.startRendering(inputs: inputs, environment: .init(),
                                         commandQueue: queue, prefersMask: false)
                provider = nil

                let completed = DispatchSemaphore(value: 0)
                var fence = try XCTUnwrap(base.makeCommandBuffer()) as CommandBuffer?
                fence!.addCompletedHandler { _ in completed.signal() }
                XCTAssertNoThrow(try fence!.commit())
                XCTAssertEqual(completed.wait(timeout: .now() + 5), .success)
                fence = nil
                let completionDeadline = Date(timeIntervalSinceNow: 5)
                while retiredContents != nil && Date() < completionDeadline {
                    Thread.sleep(forTimeInterval: 0.001)
                }
                XCTAssertNil(retiredContents, "Completed/failed production must retire its recording")
                XCTAssertNotNil(retainedProvider)
                XCTAssertNotNil(retainedDevice, "The header keeps the original Device wrapper")
                XCTAssertEqual(header.pixelSize, bounds.size)
                XCTAssertEqual(header.texture == nil, reject)
                XCTAssertTrue(header.isReusable(with: queue))

                header.purgeResources(reason: .appTermination)
                let retirementDeadline = Date(timeIntervalSinceNow: 5)
                while retainedProvider != nil && Date() < retirementDeadline {
                    Thread.sleep(forTimeInterval: 0.001)
                }
                XCTAssertNil(retainedProvider, "The completed pending-list owner must retire")
                XCTAssertNil(retainedDevice)
                XCTAssertFalse(header.isReusable(with: queue))
            }
        }
    }


    @MainActor
    func testNestedGeneratedImagesPreserveHeadersAndSeparateComposedJobs() async throws {
        try await withGraphicsTestDeviceContext { deviceContext in
            let base = try XCTUnwrap(deviceContext.renderQueue())
            let innerBounds = CGRect(x: 0, y: 0, width: 8, height: 8)
            for composed in [false, true] {
                let outerSize = composed ? CGSize(width: 16, height: 12) : innerBounds.size
                let outerBounds = CGRect(origin: .zero, size: outerSize)
                let imageBounds = CGRect(x: composed ? 4 : 0, y: composed ? 2 : 0,
                                         width: 8, height: 8)
                for reject in [false, true] {
                    let queue = CommandQueueControl(base)
                    let inputs = GraphicsContext.DrawingInputs(sceneResources: SceneResources(),
                        viewport: outerBounds, contentScaleFactor: 1, resourceCommandQueue: queue)
                    var innerCalls = 0
                    var outerCalls = 0
                    let inner = VUI.Image(size: innerBounds.size) { context in
                        innerCalls += 1
                        let dark = context.environment.colorScheme == .dark
                        context.fill(Path(innerBounds), with: .color(dark
                            ? Color(.sRGBLinear, red: 0, green: 1, blue: 0)
                            : Color(.sRGBLinear, red: 1, green: 0, blue: 0)),
                            style: .init(antialiased: false))
                    }
                    let outer = VUI.Image(size: outerSize) { context in
                        outerCalls += 1
                        let resolved = context.resolve(inner)
                        if composed {
                            context.fill(Path(outerBounds),
                                with: .color(Color(.sRGBLinear, red: 0, green: 0, blue: 1)),
                                style: .init(antialiased: false))
                        }
                        context.draw(resolved, in: imageBounds, style: .init(antialiased: false))
                    }
                    if reject { queue.rejectNextBuffer() }
                    var retainedInner: [ImageTexture] = []
                    var retainedOuter: [ImageTexture] = []
                    var observations: [[String: Any]] = []
                    let name = "nested-\(composed ? "composed" : "matching")-\(reject ? "command" : "normal")"
                    for index in 0..<5 {
                        var environment = EnvironmentValues()
                        environment.colorScheme = index < 3 ? .light : .dark
                        let drawing = GraphicsContext(recording: RBDisplayList(viewport: outerBounds),
                            environment: environment, inputs: inputs)
                        let source = drawing.resolve(inner)
                        let result = drawing.resolve(outer)
                        guard case let .texture(sourceHeader)? = source.resolved.contents,
                              case let .texture(resultHeader)? = result.resolved.contents else {
                            XCTFail("Nested generation lost a sized header: \(name), phase=\(index)")
                            break
                        }
                        let sourceTexture = Self.preparedTexture(sourceHeader, on: queue)
                        let resultTexture = Self.preparedTexture(resultHeader, on: queue)
                        let generations = index < 3 ? 1 : 2
                        let unavailable = reject && index < 3
                        XCTAssertEqual(innerCalls, generations, "\(name), phase=\(index)")
                        XCTAssertEqual(outerCalls, generations, "\(name), phase=\(index)")
                        XCTAssertEqual(queue.rejectionCount, reject ? 1 : 0)
                        XCTAssertEqual(queue.requestCount, generations * (composed ? 2 : 1),
                            "A directly forwarded header must not dispatch another producer")
                        XCTAssertEqual(source.size, innerBounds.size)
                        XCTAssertEqual(source.baseline, 8)
                        XCTAssertEqual(result.size, outerSize)
                        XCTAssertEqual(result.baseline, outerSize.height)
                        XCTAssertEqual(sourceHeader.pixelSize, innerBounds.size)
                        XCTAssertEqual(resultHeader.pixelSize, outerSize)
                        XCTAssertEqual(sourceHeader === resultHeader, !composed)
                        XCTAssertEqual(sourceTexture == nil, unavailable)
                        XCTAssertEqual(resultTexture == nil, unavailable && !composed)
                        if index == 1 || index == 2 || index == 4 {
                            XCTAssertTrue(sourceHeader === retainedInner.last)
                            XCTAssertTrue(resultHeader === retainedOuter.last)
                        } else if index == 3 {
                            XCTAssertFalse(sourceHeader === retainedInner[0])
                            XCTAssertFalse(resultHeader === retainedOuter[0])
                        }
                        retainedInner.append(sourceHeader)
                        retainedOuter.append(resultHeader)
                        observations.append(["phase": index, "innerCalls": innerCalls,
                            "outerCalls": outerCalls, "requests": queue.requestCount,
                            "rejections": queue.rejectionCount, "sameHeader": sourceHeader === resultHeader,
                            "innerHasTexture": sourceTexture != nil,
                            "outerHasTexture": resultTexture != nil,
                            "innerWidth": Double(source.size.width), "innerHeight": Double(source.size.height),
                            "outerWidth": Double(result.size.width), "outerHeight": Double(result.size.height)])
                        try Self.capture(observations, name: name)
                        // A matched failed header has no source pixels to read.
                        // A composed result still owns its valid blue background.
                        if composed || !unavailable {
                            drawing.draw(result, in: outerBounds, style: .init(antialiased: false))
                            let pixels = try XCTUnwrap(RenderBackend.readImage(
                                drawing.recording!.moveContents(), inputs: inputs, environment: environment,
                                commandQueue: base, deviceContext: deviceContext, timeout: 5))
                            let color: [UInt8] = index < 3 ? [255, 0, 0, 255] : [0, 255, 0, 255]
                            var expected = [UInt8]()
                            for y in 0..<Int(outerSize.height) {
                                for x in 0..<Int(outerSize.width) {
                                    let receivesSource = !unavailable && (!composed ||
                                        (x >= 4 && x < 12 && y >= 2 && y < 10))
                                    expected.append(contentsOf: receivesSource ? color : [0, 0, 255, 255])
                                }
                            }
                            XCTAssertEqual(Array(pixels.data), expected, "\(name), phase=\(index)")
                            try Self.capture(pixels.data, name: "\(name)-\(index)")
                        }
                    }
                    withExtendedLifetime((inner, outer, retainedInner, retainedOuter)) {}
                }
            }
        }
    }


    @MainActor
    func testHeaderForwardingSeparatesInterpolationFromSuppliedTextureSources() async throws {
        try await withGraphicsTestDeviceContext { deviceContext in
            let base = try XCTUnwrap(deviceContext.renderQueue())
            let queue = CommandQueueControl(base)
            let bounds = CGRect(x: 0, y: 0, width: 8, height: 8)
            let inputs = GraphicsContext.DrawingInputs(sceneResources: SceneResources(),
                viewport: bounds, contentScaleFactor: 1, resourceCommandQueue: queue)
            let environment = EnvironmentValues()
            let drawing = GraphicsContext(recording: RBDisplayList(viewport: bounds),
                environment: environment, inputs: inputs)
            var calls = 0
            let generated = VUI.Image(size: bounds.size) { context in
                calls += 1
                context.fill(Path(bounds), with: .color(Color(.sRGBLinear, red: 1, green: 0, blue: 0)),
                    style: .init(antialiased: false))
            }
            let first = drawing.resolve(generated)
            guard case let .texture(header)? = first.resolved.contents else {
                return XCTFail("Generated source lost its header")
            }
            let fence = try XCTUnwrap(base.makeCommandBuffer())
            let receiving = RBRenderFrame(device: RBDevice.sharedDevice(queue.device).rbDevice,
                                          commandBuffer: fence)
            let texture = try XCTUnwrap(receiving.withQueueContext { header.texture(for: fence) })
            let completed = DispatchSemaphore(value: 0)
            fence.addCompletedHandler { _ in completed.signal() }
            XCTAssertNoThrow(try fence.commit())
            XCTAssertEqual(completed.wait(timeout: .now() + 5), .success)
            // Wrap exactly the same completed backing through the supplied-GPU
            // producer. Source provenance changes while its pixels stay fixed.
            let supplied = VUI.Image(decorative: texture, scale: 1)
            let interpolations: [VUI.Image.Interpolation] = [.none, .low, .medium, .high]
            for isSupplied in [false, true] {
                for (index, interpolation) in interpolations.enumerated() {
                    let source = isSupplied ? supplied : generated
                    var resolvedSource = drawing.resolve(source)
                    // The existing resolved-image sampling field is controlled
                    // independently of source provenance; no modifier API is needed.
                    resolvedSource.resolved.interpolation = interpolation
                    guard case let .texture(sourceHeader)? = resolvedSource.resolved.contents else {
                        XCTFail("Source lost its header")
                        continue
                    }
                    let before = queue.requestCount
                    let outer = VUI.Image(size: bounds.size) { context in
                        context.draw(resolvedSource, in: bounds, style: .init(antialiased: false))
                    }
                    let result = drawing.resolve(outer)
                    guard case let .texture(resultHeader)? = result.resolved.contents else {
                        XCTFail("Outer image lost its header")
                        continue
                    }
                    XCTAssertEqual(calls, 1)
                    XCTAssertEqual(sourceHeader === resultHeader, !isSupplied,
                        "supplied=\(isSupplied), interpolation=\(index)")
                    XCTAssertNotNil(Self.preparedTexture(resultHeader, on: queue))
                    XCTAssertEqual(queue.requestCount - before, isSupplied ? 1 : 0,
                        "Interpolation does not reject an otherwise eligible image header")
                    let receiver = GraphicsContext(recording: RBDisplayList(viewport: bounds),
                        environment: environment, inputs: inputs)
                    receiver.draw(result, in: bounds, style: .init(antialiased: false))
                    let pixels = try XCTUnwrap(RenderBackend.readImage(
                        receiver.recording!.moveContents(), inputs: inputs, environment: environment,
                        commandQueue: base, deviceContext: deviceContext, timeout: 5))
                    XCTAssertEqual(Array(pixels.data), Array(repeating: [UInt8(255), 0, 0, 255], count: 64).flatMap { $0 })
                    let name = "source-\(isSupplied ? "gpu" : "header")-interpolation-\(index)"
                    try Self.capture([["supplied": isSupplied, "interpolation": index,
                        "sameHeader": sourceHeader === resultHeader, "requests": queue.requestCount - before]],
                        name: name)
                    try Self.capture(pixels.data, name: name)
                    withExtendedLifetime((source, sourceHeader, outer, resultHeader)) {}
                }
            }
            withExtendedLifetime((generated, header, texture, supplied)) {}
        }
    }

    @MainActor
    func testDirectHeaderAdmissionPreservesCoverageAndAffineOperands() async throws {
        try await withGraphicsTestDeviceContext { deviceContext in
            let queue = try XCTUnwrap(deviceContext.renderQueue())
            let bounds = CGRect(x: 0, y: 0, width: 8, height: 8)
            let drawing = GraphicsContext(recording: RBDisplayList(viewport: bounds),
                environment: .init(), inputs: .init(sceneResources: SceneResources(),
                    viewport: bounds, contentScaleFactor: 1, resourceCommandQueue: queue))
            let source = VUI.Image(size: bounds.size) { context in
                context.fill(Path(bounds), with: .color(.red), style: .init(antialiased: false))
            }
            let resolved = drawing.resolve(source)
            // Header queries are independent of backing preparation.
            // Drain the producer after checking them, before releasing the device.
            defer { RBDevice.sharedDevice(queue.device).rbDevice.withQueueContext {} }
            guard case let .texture(header)? = resolved.resolved.contents else {
                return XCTFail("Generated source lost its header")
            }
            typealias Item = RBDisplayList.GenericItem<RBCoverage.Primitive, RBFill.Image>
            func item() throws -> Item {
                let coverage = try XCTUnwrap(RBCoverage.Primitive(path: Path(bounds)))
                let fill = RBFill.Image(image: resolved.resolved,
                    transform: CGAffineTransform(scaleX: 8, y: 8),
                    tint: SIMD4(repeating: 1), usesImageAlpha: false)
                return Item(coverage: coverage, fill: fill, transform: .identity, clip: nil)
            }
            func query(_ item: RBDisplayList.Item, flags: UInt32 = 0, scale: Float = 0,
                       extra: RBDisplayList.Item? = nil) -> ImageTexture? {
                let layer = RBDisplayList.Layer(taking: [item] + (extra.map { [$0] } ?? []),
                    flags: flags, scale: scale)
                return RBDisplayList.Contents(rootLayer: layer).getImage(
                    size: bounds.size, colorSpace: .sRGB)
            }
            XCTAssertTrue(query(try item()) === header)
            // Nonidentity operands cancel in the original affine evaluation.
            // An identity/size shortcut cannot admit this equivalent placement.
            let transformed = try item()
            transformed.coverage.rect = RBRect(CGRect(x: 2, y: -1, width: 4, height: 4))
            transformed.transform = CGAffineTransform(a: 2, b: 0, c: 0, d: 2, tx: -4, ty: 2)
            transformed.fill.transform = CGAffineTransform(a: 4, b: 0, c: 0, d: 4, tx: 2, ty: -1)
            XCTAssertTrue(query(transformed) === header)
            let narrowed = try item()
            narrowed.fill.transform.a = CGFloat(Double(8).nextUp)
            XCTAssertTrue(query(narrowed) === header)
            let changed = try item()
            changed.fill.transform.a = CGFloat(Float(8).nextUp)
            XCTAssertNil(query(changed))
            let translated = try item()
            translated.fill.transform.tx = 0.125
            XCTAssertNil(query(translated))
            let partial = try item()
            partial.coverage.rect.size.x = 7
            XCTAssertNil(query(partial))
            let nearWhite = try item()
            nearWhite.fill.tint.x = Float16(1).nextDown
            XCTAssertTrue(query(nearWhite) === header)
            let tinted = try item()
            tinted.fill.tint.x = Float16(0.99853515625)
            XCTAssertNil(query(tinted))
            let alpha = try item()
            alpha.alpha = Float16(1).nextDown
            XCTAssertNil(query(alpha))
            let coloredAlpha = try item()
            coloredAlpha.fill.usesImageAlpha = true
            XCTAssertNil(query(coloredAlpha))
            let window = try item()
            window.fill.window.size.x = 0.5
            XCTAssertNil(query(window))
            for mode: UInt8 in [2, 5, 6] {
                let tiled = try item()
                tiled.fill.sourceCoordinateMode = mode
                XCTAssertNil(query(tiled))
            }
            for flags: UInt32 in [1, 0x1000] { XCTAssertNil(query(try item(), flags: flags)) }
            XCTAssertNil(query(try item(), scale: 1))
            XCTAssertNil(query(try item(), extra: try item()))
            let blend = try item()
            blend.blendMode = .copy
            XCTAssertNil(query(blend))
            let color = RBDisplayList.GenericItem(coverage: try item().coverage,
                fill: RBFill.Color(value: RecordedColor(SIMD4(repeating: 1), colorSpace: .sRGB)),
                transform: .identity, clip: nil)
            XCTAssertNil(query(color))

            // A receiving Image copy registers the source header, independently
            // of the prepared GPU resource and of the copied paint value.
            let heap = RBHeap.Storage.make(inlineCapacity: 64)
            _ = try item().fill.copy(in: heap)
            let sourceAddress = Unmanaged.passUnretained(header).toOpaque()
            let ownsHeader = heap.withUnsafeMutablePointerToHeader {
                var entry = $0.pointee.head
                while let node = entry {
                    if node.pointee.kind == .resource, node.pointee.value == sourceAddress { return true }
                    entry = node.pointee.next
                }
                return false
            }
            XCTAssertTrue(ownsHeader)
            withExtendedLifetime((source, resolved, header, heap)) {}
        }
    }

    @MainActor
    func testHeaderAliasesRetireIndependentlyOfPreparedCacheAndFrame() async throws {
        try await withGraphicsTestDeviceContext { deviceContext in
            func source(_ resolved: GraphicsContext.ResolvedImage) -> ImageTexture? {
                guard case let .texture(image)? = resolved.resolved.contents else { return nil }
                return image
            }
            let base = try XCTUnwrap(deviceContext.renderQueue())
            let bounds = CGRect(x: 0, y: 0, width: 8, height: 8)
            for order in ["pending-last", "header-last", "cache-last"] {
                let queue = CompletionQueue(base, errors: [nil])
                var owner: RBDevice? = RBDevice(device: queue.device)
                weak let retiredOwner = owner
                let logical = owner!.rbDevice
                // Measure the pending command after the independent device
                // preload has completed. The producer itself remains gated.
                XCTAssertNotNil(logical.withQueueContext { logical.defaultLibrary })
                var context: GraphicsContext? = GraphicsContext(recording: RBDisplayList(viewport: bounds),
                    environment: .init(), inputs: .init(sceneResources: SceneResources(), viewport: bounds,
                        contentScaleFactor: 1, resourceCommandQueue: queue, renderDevice: owner))
                var calls = 0
                var image: VUI.Image? = VUI.Image(size: bounds.size) { drawing in
                    calls += 1
                    drawing.fill(Path(bounds), with: .color(Color(.sRGBLinear, red: 1, green: 0, blue: 0)),
                        style: .init(antialiased: false))
                }
                var imageAlias = image
                var header = try XCTUnwrap(source(context!.resolve(image!))) as ImageTexture?
                var alias = header
                weak let retiredHeader = header
                XCTAssertTrue(source(context!.resolve(imageAlias!)) === header)
                XCTAssertEqual(calls, 1)
                XCTAssertEqual(queue.arrived.wait(timeout: .now() + 10), .success)
                defer { queue.release.signal() }
                let commands = try XCTUnwrap(base.makeCommandBuffer())
                var frame: RBRenderFrame? = RBRenderFrame(device: logical, commandBuffer: commands)
                let frameID = frame!.frameID
                let backing = try XCTUnwrap(frame!.withQueueContext { header!.texture(for: commands) })
                let cache = try XCTUnwrap(logical.withQueueContext { logical.textureCache(header!, create: true) })
                weak var cachedResource: RBTexture?
                frame!.withQueueContext {
                    cachedResource = cache.prepare(backing)
                    _ = frame!.textureID(cachedResource!)
                }
                let target = try XCTUnwrap(queue.device.makeTexture(descriptor: TextureDescriptor(
                    textureType: .type2D, pixelFormat: backing.pixelFormat, width: 8, height: 8,
                    usage: [.copySource, .copyDestination, .shaderRead])))
                let copy = try XCTUnwrap(commands.makeCopyCommandEncoder())
                copy.copy(from: backing, sourceOffset: .init(layer: 0, level: 0, x: 0, y: 0, z: 0),
                    to: target, destinationOffset: .init(layer: 0, level: 0, x: 0, y: 0, z: 0),
                    size: .init(width: 8, height: 8, depth: 1))
                copy.endEncoding()
                context = nil
                owner = nil
                if order == "cache-last" {
                    header = nil
                    alias = nil
                    withExtendedLifetime((image, imageAlias)) { XCTAssertNotNil(retiredHeader) }
                } else {
                    image = nil
                    imageAlias = nil
                    header = nil
                    withExtendedLifetime(alias) { XCTAssertNotNil(retiredHeader) }
                    if order == "pending-last" { alias = nil }
                }
                XCTAssertNotNil(retiredOwner, "Pending completion or an admitted header owns Device")
                if order == "pending-last" { XCTAssertNil(retiredHeader) }
                queue.release.signal()
                XCTAssertEqual(queue.delivered.wait(timeout: .now() + 10), .success)
                if order == "cache-last" {
                    withExtendedLifetime((image, imageAlias)) { XCTAssertNotNil(retiredOwner) }
                    image = nil
                    withExtendedLifetime(imageAlias) { XCTAssertNotNil(retiredHeader) }
                    imageAlias = nil
                } else if order == "header-last" {
                    withExtendedLifetime(alias) { XCTAssertNotNil(retiredOwner) }
                    alias = nil
                }
                let deadline = Date(timeIntervalSinceNow: 2)
                while retiredOwner != nil && Date() < deadline { Thread.sleep(forTimeInterval: 0.001) }
                XCTAssertNil(retiredHeader)
                XCTAssertNil(retiredOwner, "Prepared backing/cache/Frame must not retain the source provider wrapper")
                frame!.withQueueContext {
                    XCTAssertNil(cache.source)
                    var next = UInt32.max
                    XCTAssertFalse(cache.prune(completed: frameID &- 1, recent: .max, expired: .max,
                        nextCollection: &next), "A prepared future Frame still owns the entry")
                    XCTAssertNotNil(cachedResource)
                }
                let finished = DispatchSemaphore(value: 0)
                commands.addCompletedHandler { _ in finished.signal() }
                XCTAssertNoThrow(try commands.commit())
                XCTAssertEqual(finished.wait(timeout: .now() + 10), .success)
                let pixels = try readGraphicsRGBA8(target, device: deviceContext)
                XCTAssertEqual(pixels, Array(repeating: [UInt8(255), 0, 0, 255], count: 64).flatMap { $0 })
                try Self.capture(Data(pixels), name: "retirement-" + order)
                frame = nil
                logical.withQueueContext {
                    var next = UInt32.max
                    XCTAssertTrue(cache.prune(completed: frameID, recent: .max, expired: .max,
                        nextCollection: &next))
                }
                XCTAssertNil(cachedResource)
                XCTAssertEqual(queue.requestCount, 1)
                XCTAssertEqual(queue.deliveryFailures.withLock { $0 }, 0)
            }
        }
    }

    // These observations ask for GPU backing, as preparation in a receiving
    // Frame does. Header resolution itself does not wait for that preparation.
    private static func preparedTexture(_ image: ImageTexture, on queue: CommandQueue) -> Texture? {
        let frame = RBRenderFrame(device: RBDevice.sharedDevice(queue.device).rbDevice)
        return frame.withQueueContext { image.texture }
    }

    private static func preparedTexture(_ image: GraphicsImage, on queue: CommandQueue) -> Texture? {
        guard case let .texture(resource)? = image.contents else { return nil }
        return preparedTexture(resource, on: queue)
    }

    private static func capture(_ observations: [[String: Any]], name: String) throws {
        guard let path = ProcessInfo.processInfo.environment["VUI_GENERATED_COMMAND_CAPTURE_DIRECTORY"] else { return }
        let root = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: observations, options: [.sortedKeys])
            .write(to: root.appendingPathComponent(name + ".json"))
    }

    private static func capture(_ pixels: Data, name: String) throws {
        guard let path = ProcessInfo.processInfo.environment["VUI_GENERATED_COMMAND_CAPTURE_DIRECTORY"] else { return }
        let root = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try pixels.write(to: root.appendingPathComponent(name + ".rgba"))
    }
}
