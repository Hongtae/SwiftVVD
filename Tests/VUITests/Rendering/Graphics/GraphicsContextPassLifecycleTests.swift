import Foundation
import Synchronization
@testable import VVD
import XCTest
@testable import VUI

final class GraphicsContextPassLifecycleTests: XCTestCase {
    private let size = CGSize(width: 32, height: 16)
    private let left = CGRect(x: 2, y: 2, width: 8, height: 12)
    private let right = CGRect(x: 20, y: 2, width: 8, height: 12)
    private let red = Color(.sRGB, red: 1, green: 0, blue: 0)
    private let green = Color(.sRGB, red: 0, green: 1, blue: 0)

    private func expectedPixels(includesGreen: Bool) -> [UInt8] {
        (0..<16).flatMap { y in
            (0..<32).flatMap { x -> [UInt8] in
                let point = CGPoint(x: CGFloat(x) + 0.5, y: CGFloat(y) + 0.5)
                if left.contains(point) { return [255, 0, 0, 255] }
                if includesGreen && right.contains(point) { return [0, 255, 0, 255] }
                return [0, 0, 0, 0]
            }
        }
    }

    private func drawThreshold(in context: GraphicsContext) {
        var filtered = context
        filtered.addFilter(.alphaThreshold(min: 0.5, color: red))
        filtered.fill(Path(left), with: .color(.white), style: .init(antialiased: false))
    }

    func testSmoothStrokeExecutesAfterFrontendStorageRetires() throws {
        let device = try makeGraphicsTestDeviceContext()
        let queue = try XCTUnwrap(device.renderQueue())
        let bounds = CGRect(origin: .zero, size: size)
        let blue = Color(.sRGB, red: 0.2, green: 0.7, blue: 0.9, opacity: 0.375)
        let style = StrokeStyle(lineWidth: 6, lineCap: .round)
        var path = Path()
        path.move(to: CGPoint(x: 4, y: 12))
        path.addLine(to: CGPoint(x: 16, y: 4))
        path.addLine(to: CGPoint(x: 28, y: 12))
        for profile in 0..<4 {
            let commands = try XCTUnwrap(queue.makeCommandBuffer())
            let control = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(),
                environment: .init(), viewport: bounds, contentOffset: .zero,
                contentScaleFactor: 1, resolution: size, commandBuffer: commands))
            control.clear(with: .clear)
            let gradient = Gradient(colors: profile == 2 ? [blue] :
                (profile == 3 ? [] : [.white.opacity(0.25), blue]))
            let shading: GraphicsContext.Shading = profile == 0 ? .color(blue) :
                .linearGradient(gradient, startPoint: .zero, endPoint: CGPoint(x: 32, y: 0))
            XCTAssertTrue(control.drawSmoothStroke(path, style: style, shading: shading))
            weak var storage: GraphicsContext.Storage?
            func prepare() throws -> (RenderBackend, RenderBackend.DrawingCoordinates,
                                      [RBStroke.LinePoint], RenderBackend.SmoothStrokePaint) {
                let context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(),
                    environment: .init(), viewport: bounds, contentOffset: .zero,
                    contentScaleFactor: 1, resolution: size, commandBuffer: commands))
                storage = context.storage
                context.clear(with: .clear)
                let points = try XCTUnwrap(context.analyticStrokePoints(path, style: style, smooth: true))
                let paint: RenderBackend.SmoothStrokePaint
                if profile == 0 {
                    paint = .color(Color(blue.resolve(in: context.environment))
                        .backendColor(in: context.environment).float4)
                } else {
                    var resolved = gradient.resolve(in: context.environment)
                    resolved.colorSpace = .device
                    switch try XCTUnwrap(context.resolvedGradientPaint(resolved, options: [])) {
                    case let .color(color):
                        let value = Color(Color(color).resolve(in: context.environment))
                        paint = .constantGradient(context.solidColorVertices(
                            context.solidShadingColor(value), bounds: nil))
                    case let .gradient(value):
                        paint = .gradient(value, .axial(.zero, CGPoint(x: 32, y: 0)))
                    }
                }
                return (context.drawingBackend, context.drawingCoordinates, points, paint)
            }
            let (backend, coordinates, points, paint) = try prepare()
            XCTAssertNil(storage)
            let mask = try XCTUnwrap(backend.makeSmoothStrokeCoverage(points: points,
                lineCap: style.lineCap, coordinates: coordinates))
            XCTAssertTrue(backend.paintSmoothStroke(mask: mask, paint: paint,
                coordinates: coordinates, scissor: nil))
            backend.finish()
            let done = DispatchSemaphore(value: 0)
            commands.addCompletedHandler { _ in done.signal() }
            XCTAssertTrue(commands.commit())
            XCTAssertEqual(done.wait(timeout: .now() + 10), .success)
            let expected = try readGraphicsRGBA8(control.sourceTexture, device: device)
            let actual = try readGraphicsRGBA8(backend.renderTargets.source, device: device)
            XCTAssertEqual(actual, expected, "profile \(profile)")
            XCTAssertEqual(actual.contains { $0 != 0 }, profile != 3)
            XCTAssertNil(storage)
        }
    }

    func testShadowGroupExecutesAfterFrontendStorageRetires() throws {
        let device = try makeGraphicsTestDeviceContext()
        let queue = try XCTUnwrap(device.renderQueue())
        let bounds = CGRect(origin: .zero, size: size)
        for primitive in [false, true] {
            for above in [false, true] {
                for mode: GraphicsContext.BlendMode in [.normal, .sourceIn] {
                    let commands = try XCTUnwrap(queue.makeCommandBuffer())
                    weak var storage: GraphicsContext.Storage?
                    func prepare() throws -> (RenderBackend, RenderBackend.DrawingCoordinates,
                                              RenderBackend.ShadowSource) {
                        let context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(),
                            environment: .init(), viewport: bounds, contentOffset: .zero,
                            contentScaleFactor: 1, resolution: size, commandBuffer: commands))
                        storage = context.storage
                        context.clear(with: .green)
                        let pass = try XCTUnwrap(context.beginRenderPass(viewport: bounds,
                            renderTarget: context.sourceTexture, loadAction: .clear,
                            clearColor: .red, useStencil: false, useMSAA: false))
                        pass.end()
                        let frame = bounds.offsetBy(dx: 8, dy: 0)
                        let source: RenderBackend.ShadowSource
                        if primitive {
                            var shape = try XCTUnwrap(FilledPrimitive(path: Path(frame),
                                color: Color(.sRGB, red: 0, green: 0, blue: 1).resolve(in: context.environment)))
                            shape.isAntialiased = false
                            source = .primitive(shape, transform: .identity,
                                clipBounds: nil, mayDiscardAlpha: mode.mayDiscardAlpha)
                        } else {
                            var matrix = ColorMatrix.zero
                            matrix.b5 = 1
                            matrix.a4 = 1
                            source = .image(frame: frame, textureFrame: bounds,
                                colorMatrix: matrix, inverted: false)
                        }
                        return (context.drawingBackend, context.drawingCoordinates, source)
                    }
                    let (backend, coordinates, source) = try prepare()
                    XCTAssertNil(storage)
                    let backdrop = backend.renderTargets.backdrop
                    XCTAssertTrue(backend.makeShadowSource(source, coordinates: coordinates))
                    backend.composeShadowGroup(blendMode: mode, shadowAbove: above,
                        coordinates: coordinates)
                    XCTAssertTrue(backend.renderTargets.backdrop === backdrop)
                    backend.finish()
                    let done = DispatchSemaphore(value: 0)
                    commands.addCompletedHandler { _ in done.signal() }
                    XCTAssertTrue(commands.commit())
                    XCTAssertEqual(done.wait(timeout: .now() + 10), .success)
                    let expected = (0..<16).flatMap { _ in
                        (0..<32).flatMap { x -> [UInt8] in
                            if !above { return [255, 0, 0, 255] }
                            if x >= 8 { return [0, 0, 255, 255] }
                            return mode == .sourceIn ? [0, 0, 0, 0] : [255, 0, 0, 255]
                        }
                    }
                    XCTAssertTrue(try readGraphicsRGBA8(backend.renderTargets.source, device: device) == expected,
                        "primitive \(primitive), above \(above), mode \(mode.rawValue)")
                    XCTAssertEqual(try readGraphicsRGBA8(backdrop, device: device),
                        Array(repeating: [UInt8](arrayLiteral: 0, 255, 0, 255), count: 32 * 16).flatMap { $0 })
                    XCTAssertNil(storage)
                }
            }
        }
    }

    func testIndependentShadowInputsSurviveFilterScratchRotation() throws {
        let device = try makeGraphicsTestDeviceContext()
        let queue = try XCTUnwrap(device.renderQueue())
        let commands = try XCTUnwrap(queue.makeCommandBuffer())
        let bounds = CGRect(origin: .zero, size: size)
        let context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(),
            environment: .init(), viewport: bounds, contentOffset: .zero,
            contentScaleFactor: 1, resolution: size, commandBuffer: commands))
        let backend = context.drawingBackend
        let foreground = context.sourceTexture
        let pass = try XCTUnwrap(context.beginRenderPass(viewport: bounds,
            renderTarget: foreground, loadAction: .clear, clearColor: .red,
            useStencil: false, useMSAA: false))
        pass.end()
        var blue = ColorMatrix.zero
        blue.b5 = 1
        blue.a4 = 1
        XCTAssertTrue(backend.makeShadowSource(.image(frame: bounds, textureFrame: bounds,
            colorMatrix: blue, inverted: false), coordinates: context.drawingCoordinates))
        let shadow = backend.renderTargets.source
        XCTAssertTrue(backend.isolateFilterBranchInputs())
        XCTAssertFalse(backend.renderTargets.temporary === foreground)
        XCTAssertFalse(backend.renderTargets.temporary === shadow)
        // Repeated remaining filters rotate both destination and source slots.
        // The second branch must still see its original input pixels.
        var outputs: [Texture] = []
        for source in [shadow, foreground] {
            backend.selectFilterSource(source)
            for _ in 0..<3 {
                XCTAssertTrue(backend.applyColorMatrixFilter(.identity, viewport: bounds,
                    frame: bounds, viewTransform: context.viewTransform, scissor: nil,
                    linearColor: false, normalized: false, layerInput: false,
                    isPremultiplied: false, preservesZeroAlphaColor: false))
            }
            let output = try XCTUnwrap(commands.device.makeTexture(descriptor: TextureDescriptor(
                textureType: .type2D, pixelFormat: .rgba8Unorm, width: 32, height: 16,
                usage: [.renderTarget, .sampled, .copySource])))
            XCTAssertTrue(backend.copyTexture(backend.renderTargets.source, to: output,
                viewport: bounds, frame: bounds, transform: context.viewTransform,
                textureFrame: bounds))
            outputs.append(output)
        }
        backend.finish()
        let done = DispatchSemaphore(value: 0)
        commands.addCompletedHandler { _ in done.signal() }
        XCTAssertTrue(commands.commit())
        XCTAssertEqual(done.wait(timeout: .now() + 10), .success)
        for (texture, pixel): (Texture, [UInt8]) in [
            (outputs[0], [0, 0, 255, 255]), (outputs[1], [255, 0, 0, 255])
        ] {
            XCTAssertEqual(try readGraphicsRGBA8(texture, device: device),
                Array(repeating: pixel, count: 32 * 16).flatMap { $0 })
        }
    }

    func testCoverageAndMaskExecuteAfterFrontendStorageRetires() throws {
        let device = try makeGraphicsTestDeviceContext()
        let queue = try XCTUnwrap(device.renderQueue())
        let bounds = CGRect(origin: .zero, size: size)
        let clipped = CGRect(x: 4, y: 4, width: 4, height: 8)
        for primitive in [false, true] {
            let commands = try XCTUnwrap(queue.makeCommandBuffer())
            weak var storage: GraphicsContext.Storage?
            func prepare() throws -> (RenderBackend, RenderBackend.DrawingCoordinates,
                                      GraphicsContext.SourceCoverage) {
                let context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(),
                    environment: .init(), viewport: bounds, contentOffset: .zero,
                    contentScaleFactor: 1, resolution: size, commandBuffer: commands))
                storage = context.storage
                let coverage: GraphicsContext.SourceCoverage
                if primitive {
                    var shape = try XCTUnwrap(FilledPrimitive(path: Path(left),
                        color: Color.white.resolve(in: context.environment)))
                    shape.isAntialiased = false
                    coverage = .primitive(shape)
                } else {
                    coverage = .fill(Path(left), FillStyle(antialiased: false))
                }
                return (context.drawingBackend, context.drawingCoordinates, coverage)
            }
            let (backend, coordinates, coverage) = try prepare()
            XCTAssertNil(storage)
            let texture = try XCTUnwrap(backend.makeSourceCoverage(coverage,
                antialiased: false, coordinates: coordinates))
            XCTAssertTrue(backend.applyMask(to: texture,
                mask: backend.deviceResources.defaultMaskTexture,
                viewport: coordinates.viewport, filteredClip: clipped))
            backend.finish()
            let completed = DispatchSemaphore(value: 0)
            commands.addCompletedHandler { _ in completed.signal() }
            XCTAssertTrue(commands.commit())
            XCTAssertEqual(completed.wait(timeout: .now() + 10), .success)
            let expected = (0..<16).flatMap { y in
                (0..<32).flatMap { x -> [UInt8] in
                    let point = CGPoint(x: CGFloat(x) + 0.5, y: CGFloat(y) + 0.5)
                    return clipped.contains(point) ? [255, 255, 255, 255] : [0, 0, 0, 0]
                }
            }
            XCTAssertEqual(try readGraphicsRGBA8(texture, device: device), expected)
            XCTAssertNil(storage)
        }
    }

    func testGeneratedImageFinishesPassBeforeSignalingProduction() throws {
        let device = try makeGraphicsTestDeviceContext()
        for threshold in [false, true] {
            let queue = SignalObservingQueue(try XCTUnwrap(device.renderQueue()))
            let viewport = CGRect(origin: .zero, size: size)
            let context = GraphicsContext(
                recording: RBDisplayList(viewport: viewport), environment: .init(),
                inputs: .init(sceneResources: SceneResources(), viewport: viewport,
                              contentScaleFactor: 1, resourceCommandQueue: queue))
            let image = VUI.Image(size: size) { child in
                if threshold {
                    self.drawThreshold(in: child)
                } else {
                    child.fill(Path(self.left), with: .color(self.red),
                               style: .init(antialiased: false))
                }
            }
            let resolved = context.resolve(image)
            XCTAssertEqual(queue.signalStates.withLock { $0 }, [.ready], "Threshold: \(threshold)")
            XCTAssertEqual(queue.completed.wait(timeout: .now() + 10), .success)
            let texture = try XCTUnwrap(resolved.texture)
            XCTAssertTrue(try readGraphicsRGBA8(texture, device: device) == expectedPixels(includesGreen: false),
                          "Generated image pixels, threshold: \(threshold)")
        }
    }

    func testCPUImageReadbackFinishesBeforeSubmission() throws {
        let device = try makeGraphicsTestDeviceContext()
        let baseQueue = try XCTUnwrap(device.renderQueue())
        let resources = try XCTUnwrap(RenderDeviceResources.sharedInstance(commandQueue: baseQueue))
        defer { withExtendedLifetime(resources) {} }
        for threshold in [false, true] {
            let queue = SignalObservingQueue(baseQueue)
            let viewport = CGRect(origin: .zero, size: size)
            let inputs = GraphicsContext.DrawingInputs(sceneResources: SceneResources(),
                viewport: viewport, contentScaleFactor: 1, resourceCommandQueue: queue)
            let drawing = GraphicsContext(recording: RBDisplayList(viewport: viewport),
                                          environment: .init(), inputs: inputs)
            if threshold {
                drawThreshold(in: drawing)
            } else {
                drawing.fill(Path(left), with: .color(red), style: .init(antialiased: false))
            }
            let image = try XCTUnwrap(RenderBackend.readImage(drawing.recording!.moveContents(),
                inputs: inputs, environment: .init(), commandQueue: queue,
                deviceContext: device, timeout: 5))
            XCTAssertEqual(queue.commitStates.withLock { $0 }, [.ready])
            XCTAssertTrue(Array(image.data) == expectedPixels(includesGreen: false))
        }
    }

    func testCPUImageReadbackRejectsFailedAndTimedOutSubmission() throws {
        let device = try makeGraphicsTestDeviceContext()
        let baseQueue = try XCTUnwrap(device.renderQueue())
        let resources = try XCTUnwrap(RenderDeviceResources.sharedInstance(commandQueue: baseQueue))
        defer { withExtendedLifetime(resources) {} }
        for behavior in [SignalObservingQueue.Behavior.fail, .omitCompletion] {
            let queue = SignalObservingQueue(baseQueue, behavior: behavior)
            let viewport = CGRect(origin: .zero, size: size)
            let inputs = GraphicsContext.DrawingInputs(sceneResources: SceneResources(),
                viewport: viewport, contentScaleFactor: 1, resourceCommandQueue: queue)
            let drawing = GraphicsContext(recording: RBDisplayList(viewport: viewport),
                                          environment: .init(), inputs: inputs)
            drawThreshold(in: drawing)
            let image = RenderBackend.readImage(drawing.recording!.moveContents(),
                inputs: inputs, environment: .init(), commandQueue: queue,
                deviceContext: device, timeout: 0.01)
            XCTAssertNil(image)
            XCTAssertEqual(queue.commitStates.withLock { $0 }, [.ready])
            if behavior == .omitCompletion {
                XCTAssertEqual(queue.completed.wait(timeout: .now() + 10), .success)
            }
        }
    }

    func testCancelledCPUImageReadbackDoesNotPublishPixels() async throws {
        let task = Task { () throws -> Bool in
            let device = try makeGraphicsTestDeviceContext()
            let baseQueue = try XCTUnwrap(device.renderQueue())
            let resources = try XCTUnwrap(RenderDeviceResources.sharedInstance(commandQueue: baseQueue))
            defer { withExtendedLifetime(resources) {} }
            let queue = SignalObservingQueue(baseQueue)
            let viewport = CGRect(x: 0, y: 0, width: 8, height: 8)
            let inputs = GraphicsContext.DrawingInputs(sceneResources: SceneResources(),
                viewport: viewport, contentScaleFactor: 1, resourceCommandQueue: queue)
            let drawing = GraphicsContext(recording: RBDisplayList(viewport: viewport),
                                          environment: .init(), inputs: inputs)
            drawing.fill(Path(viewport), with: .color(.red), style: .init(antialiased: false))
            withUnsafeCurrentTask { $0?.cancel() }
            let image = RenderBackend.readImage(drawing.recording!.moveContents(),
                inputs: inputs, environment: .init(), commandQueue: queue,
                deviceContext: device, timeout: 5)
            return image == nil && queue.commitStates.withLock { $0 == [.ready] }
        }
        let rejected = try await task.value
        XCTAssertTrue(rejected)
    }

    private func checkLayer(_ draw: (inout GraphicsContext) -> Void,
                            file: StaticString = #filePath, line: UInt = #line) throws {
        let device = try makeGraphicsTestDeviceContext()
        var retainedDeviceResources: AnyObject?
        defer { withExtendedLifetime(retainedDeviceResources) {} }
        for recorded in [false, true] {
            let queue = try XCTUnwrap(device.renderQueue())
            let commands = try XCTUnwrap(queue.makeCommandBuffer())
            var context = try XCTUnwrap(GraphicsContext(
                sceneResources: SceneResources(), environment: .init(),
                viewport: CGRect(origin: .zero, size: size), contentOffset: .zero,
                contentScaleFactor: 1, resolution: size, commandBuffer: commands))
            retainedDeviceResources = context.deviceResources
            context.clear(with: .clear)
            if recorded {
                var recorder = context.recordingContext(size: size)
                draw(&recorder)
                recorder.recording!.moveContents().draw(in: context)
            } else {
                draw(&context)
            }
            let texture = context.backdrop
            let done = expectation(description: "Layer passes completed")
            commands.addCompletedHandler { _ in done.fulfill() }
            XCTAssertTrue(commands.commit(), file: file, line: line)
            wait(for: [done], timeout: 10)
            XCTAssertTrue(try readGraphicsRGBA8(texture, device: device) == expectedPixels(includesGreen: true),
                          "Complete layer pixels, recorded: \(recorded)", file: file, line: line)
        }
    }

    func testThresholdThenPublicLayer() throws {
        try checkLayer { context in
            self.drawThreshold(in: context)
            context.drawLayer { child in
                child.fill(Path(self.right), with: .color(self.green), style: .init(antialiased: false))
            }
        }
    }

    func testThresholdThenSizedLayer() throws {
        try checkLayer { context in
            self.drawThreshold(in: context)
            context.drawLayer(in: self.right) { child, size in
                child.fill(Path(CGRect(origin: .zero, size: size)), with: .color(self.green),
                           style: .init(antialiased: false))
            }
        }
    }

    func testThresholdThenClipLayer() throws {
        try checkLayer { context in
            self.drawThreshold(in: context)
            context.clipToLayer { child in
                child.fill(Path(self.right), with: .color(.white), style: .init(antialiased: false))
            }
            context.fill(Path(CGRect(origin: .zero, size: self.size)), with: .color(self.green),
                         style: .init(antialiased: false))
        }
    }

    func testThresholdThenNestedLayer() throws {
        try checkLayer { context in
            context.drawLayer { child in
                self.drawThreshold(in: child)
                child.drawLayer { nested in
                    nested.fill(Path(self.right), with: .color(self.green), style: .init(antialiased: false))
                }
            }
        }
    }

    private final class SignalObservingQueue: CommandQueue {
        let base: CommandQueue
        let signalStates = Mutex<[CommandBufferStatus]>([])
        let commitStates = Mutex<[CommandBufferStatus]>([])
        enum Behavior { case normal, fail, omitCompletion }
        let behavior: Behavior
        let completed = DispatchSemaphore(value: 0)
        var device: GraphicsDevice { base.device }
        var flags: CommandQueueFlags { base.flags }

        init(_ base: CommandQueue, behavior: Behavior = .normal) {
            self.base = base
            self.behavior = behavior
        }

        func makeCommandBuffer() -> CommandBuffer? {
            guard let commands = base.makeCommandBuffer() else { return nil }
            commands.addCompletedHandler { [completed] _ in completed.signal() }
            return Buffer(base: commands, queue: self)
        }

        @MainActor
        func makeSwapChain(target: any VVD.Window) -> SwapChain? { base.makeSwapChain(target: target) }

        private final class Buffer: CommandBuffer {
            let base: CommandBuffer
            let queue: SignalObservingQueue
            var deferredSignals: [(GPUSemaphore, UInt64)] = []
            var device: GraphicsDevice { base.device }
            var commandQueue: CommandQueue { queue }
            var status: CommandBufferStatus { base.status }

            init(base: CommandBuffer, queue: SignalObservingQueue) {
                self.base = base
                self.queue = queue
            }

            func makeRenderCommandEncoder(descriptor: RenderPassDescriptor) -> RenderCommandEncoder? {
                base.makeRenderCommandEncoder(descriptor: descriptor)
            }
            func makeComputeCommandEncoder() -> ComputeCommandEncoder? { base.makeComputeCommandEncoder() }
            func makeCopyCommandEncoder() -> CopyCommandEncoder? { base.makeCopyCommandEncoder() }
            func encodeWaitEvent(_ event: GPUEvent) { base.encodeWaitEvent(event) }
            func encodeSignalEvent(_ event: GPUEvent) { base.encodeSignalEvent(event) }
            func encodeWaitSemaphore(_ semaphore: GPUSemaphore, value: UInt64) {
                base.encodeWaitSemaphore(semaphore, value: value)
            }
            func encodeSignalSemaphore(_ semaphore: GPUSemaphore, value: UInt64) {
                queue.signalStates.withLock { $0.append(status) }
                if status == .ready {
                    base.encodeSignalSemaphore(semaphore, value: value)
                } else {
                    // Preserve the invalid state as a test failure, but defer
                    // forwarding so the backend assertion cannot kill XCTest.
                    deferredSignals.append((semaphore, value))
                }
            }
            func addCompletedHandler(_ handler: @escaping CommandBufferHandler) {
                base.addCompletedHandler { [weak self, queue] commands in
                    if queue.behavior != .omitCompletion {
                        handler(self ?? Buffer(base: commands, queue: queue))
                    }
                }
            }
            func commit() -> Bool {
                queue.commitStates.withLock { $0.append(status) }
                guard status == .ready, queue.behavior != .fail else { return false }
                for (semaphore, value) in deferredSignals {
                    base.encodeSignalSemaphore(semaphore, value: value)
                }
                deferredSignals.removeAll()
                return base.commit()
            }
        }
    }
}
