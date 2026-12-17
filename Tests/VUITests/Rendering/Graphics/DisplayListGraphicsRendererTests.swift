import XCTest
import VVD
@testable import VUI

private struct DisplayListEnvironmentProbeKey: EnvironmentKey {
    static let defaultValue = 0
}

private extension EnvironmentValues {
    var displayListEnvironmentProbe: Int {
        get { self[DisplayListEnvironmentProbeKey.self] }
        set { self[DisplayListEnvironmentProbeKey.self] = newValue }
    }
}

final class DisplayListGraphicsRendererTests: XCTestCase {
    func testSurfaceRetainsPreparedDestinationAfterFrontendStorageRetires() throws {
        let bounds = CGRect(x: 0, y: 0, width: 24, height: 24)
        let inputs = GraphicsContext.DrawingInputs(sceneResources: SceneResources(),
            viewport: bounds, contentScaleFactor: 1, resourceCommandQueue: nil)
        var environment = EnvironmentValues()
        environment.displayListEnvironmentProbe = 37
        weak var storage: GraphicsContext.Storage?
        weak var recordedRoot: RBDisplayList.Layer?
        var recordedItems: [ObjectIdentifier] = []
        let surface = RenderBackend.Surface(inputs: inputs, environment: environment) { context in
            storage = context.storage
            XCTAssertNil(context.storage.backend)
            XCTAssertNotNil(context.recording)
            XCTAssertEqual(context.storage.destinationList.builder.profile.rawValue, 2)
            XCTAssertNil(context.storage.destinationList.builder.contents)
            XCTAssertEqual(context.environment.displayListEnvironmentProbe, 37)
            var child = context
            child.opacity = 0.375
            child.translateBy(x: 2, y: 1)
            child.fill(Path(CGRect(x: 1, y: 2, width: 20, height: 18)), with: .color(.red))
            child.fill(Path(CGRect(x: 4, y: 5, width: 15, height: 12)), with: .color(.blue))
            XCTAssertTrue(child.storage.shared === context.storage.shared)
            XCTAssertEqual(context.opacity, 1)
            XCTAssertEqual(context.transform, .identity)
            recordedRoot = context.storage.destinationList.builder.contents?.rootLayer
            recordedItems = recordedRoot!.items.map(ObjectIdentifier.init)
        }
        XCTAssertNil(storage)
        let contents = try XCTUnwrap(surface.displayList.builder.contents)
        XCTAssertEqual(contents.profile.rawValue, 2)
        XCTAssertTrue(contents.rootLayer === recordedRoot)
        XCTAssertEqual(contents.rootLayer.items.map(ObjectIdentifier.init), recordedItems)
        XCTAssertEqual(contents.rootLayer.items.map(\.alpha), [0.375, 0.375])
        let second = RenderBackend.Surface(inputs: inputs, environment: environment) { context in
            context.fill(Path(bounds), with: .color(.green))
        }
        XCTAssertFalse(surface.displayList === second.displayList)
        XCTAssertFalse(contents.rootLayer === second.displayList.builder.contents?.rootLayer)
        XCTAssertEqual(contents.rootLayer.items.map(ObjectIdentifier.init), recordedItems)
    }

    func testSurfaceExecutionPreservesSceneAndOverlayPixels() throws {
        let device = try makeGraphicsTestDeviceContext()
        let queue = try XCTUnwrap(device.renderQueue())
        // Use the same device lifetime as a window. The first generated
        // image must be visible in both draws, even on a cold device.
        XCTAssertTrue(RenderDeviceResources.cache(in: device, requiredForWindow: true))
        let resources = SceneResources()
        let previous = appContext
        appContext = StyleTestAppContext(graphicsDeviceContext: device)
        defer { appContext = previous }
        var environment = EnvironmentValues()
        environment.defaultFontRenderingMode = .vector()
        environment.font = .system(size: 12)
        let bytes = Data([255, 0, 0, 255, 0, 255, 0, 255, 0, 0, 255, 255, 255, 255, 255, 255])
        let texture = try XCTUnwrap(VVD.Image(width: 2, height: 2, pixelFormat: .rgba8,
            data: bytes).makeTexture(commandQueue: queue))
        let image = VUI.Image(decorative: texture, scale: 1)
        let generated = VUI.Image(size: CGSize(width: 12, height: 8)) { child in
            XCTAssertNil(child.storage.backend)
            child.fill(Path(CGRect(x: 0, y: 0, width: 12, height: 8)), with: .color(.blue))
            child.fill(Path(CGRect(x: 4, y: 2, width: 4, height: 3)), with: .color(.green))
        }
        let size = CGSize(width: 32, height: 32)
        func paint(_ context: GraphicsContext, scene: Int) {
            var context = context
            context.fill(Path(CGRect(x: 1, y: 1, width: 27, height: 27)), with: .color(.red))
            context.opacity = 0.375
            context.translateBy(x: 2, y: 1)
            if scene == 1 { context.clip(to: Path(ellipseIn: CGRect(x: 1, y: 2, width: 19, height: 17))) }
            if scene == 2 { context.addFilter(.blur(radius: 1)) }
            if scene == 4 || scene == 6 {
                context.draw(scene == 4 ? image : generated,
                             in: CGRect(x: 2, y: 3, width: 19, height: 17))
            } else if scene == 5 {
                let text = context.resolve(Text(verbatim: "Abc").foregroundColor(.blue))
                context.draw(text, in: CGRect(x: 2, y: 3, width: 26, height: 24))
            } else if scene == 3 {
                context.drawLayer { layer in
                    layer.fill(Path(CGRect(x: 2, y: 3, width: 12, height: 11)), with: .color(.blue))
                    layer.fill(Path(CGRect(x: 6, y: 7, width: 12, height: 11)), with: .color(.green))
                }
            } else {
                context.fill(Path(CGRect(x: 2, y: 3, width: 19, height: 17)), with: .linearGradient(
                    Gradient(colors: [.blue, .green]), startPoint: .zero, endPoint: CGPoint(x: 24, y: 20)))
            }
        }
        for scale: CGFloat in [1, 2] {
            environment.displayScale = scale
            for scene in 0..<7 {
                func render(recording: Bool) throws -> [UInt8] {
                    let commands = try XCTUnwrap(queue.makeCommandBuffer())
                    let bounds = CGRect(origin: .zero, size: size * scale)
                    let receiver = try XCTUnwrap(GraphicsContext(sceneResources: resources,
                        environment: environment, viewport: bounds, contentOffset: .zero,
                        contentScaleFactor: scale, resolution: bounds.size, commandBuffer: commands))
                    receiver.clear(with: .white)
                    let inputs = GraphicsContext.DrawingInputs(sceneResources: resources, viewport: bounds,
                        contentScaleFactor: scale, resourceCommandQueue: queue)
                    if recording {
                        let surface = RenderBackend.Surface(inputs: inputs, environment: environment) {
                            paint($0, scene: scene)
                        }
                        let root = try XCTUnwrap(surface.displayList.builder.contents?.rootLayer)
                        let items = root.items.map(ObjectIdentifier.init)
                        surface.draw(in: receiver)
                        XCTAssertTrue(root === surface.displayList.builder.contents?.rootLayer)
                        XCTAssertEqual(root.items.map(ObjectIdentifier.init), items)
                        let overlay = RenderBackend.Surface(inputs: inputs, environment: environment) {
                            $0.fill(Path(CGRect(x: 18, y: 18, width: 8, height: 8)), with: .color(.yellow))
                        }
                        overlay.draw(in: receiver)
                    } else {
                        paint(receiver, scene: scene)
                        receiver.fill(Path(CGRect(x: 18, y: 18, width: 8, height: 8)), with: .color(.yellow))
                    }
                    let texture = receiver.backdrop
                    let completed = expectation(description: "Surface image completed")
                    commands.addCompletedHandler { _ in completed.fulfill() }
                    XCTAssertNoThrow(try commands.commit())
                    wait(for: [completed], timeout: 10)
                    let pixels = try readGraphicsRGBA8(texture, device: device)
                    if let directory = ProcessInfo.processInfo.environment["VUI_SURFACE_EXECUTION_CAPTURE_DIRECTORY"] {
                        try Data(pixels).write(to: URL(fileURLWithPath: directory).appendingPathComponent(
                            "scene-\(scene)-scale-\(Int(scale))-recording-\(recording).rgba"))
                    }
                    if scene == 6 {
                        // A missing backing leaves the entire source red.
                        // Check the two generated paints before comparing paths.
                        let width = Int(bounds.width)
                        func component(_ x: Int, _ y: Int, _ channel: Int) -> UInt8 {
                            pixels[4 * Int(scale) * (y * width + x) + channel]
                        }
                        XCTAssertGreaterThan(component(6, 5, 2), component(6, 5, 1))
                        XCTAssertGreaterThan(component(14, 11, 1), component(14, 11, 2))
                    }
                    return pixels
                }
                XCTAssertEqual(try render(recording: true), try render(recording: false),
                               "Surface scene \(scene), scale \(scale)")
            }
        }
    }

    func testRendererRecordsIntoTheSuppliedSurfaceWithoutMovingItsContents() throws {
        for scale: CGFloat in [1, 2] {
            for mode in 0..<3 {
                let effect = mode != 0
                let bounds = CGRect(x: 0, y: 0, width: 24, height: 24)
                weak var storage: GraphicsContext.Storage?
                func produce() throws -> RBDisplayList {
                    let destination = RBDisplayList(viewport: bounds)
                    var environment = EnvironmentValues()
                    environment.displayListEnvironmentProbe = 37
                    var context = GraphicsContext(recording: destination, environment: environment,
                        inputs: .init(sceneResources: SceneResources(), viewport: bounds,
                                      contentScaleFactor: scale, resourceCommandQueue: nil))
                    context.scaleBy(x: scale, y: scale)
                    storage = context.storage
                    let sourceState = context.storage.state
                    let baseTransform = context.transform
                    let expectedTransform = effect ? baseTransform.translatedBy(x: 2, y: 1) : baseTransform
                    var calls = 0
                    var list = DisplayList()
                    let rectangles = [CGRect(x: 1, y: 2, width: 20, height: 18),
                                      CGRect(x: 4, y: 5, width: 15, height: 12)]
                    for (index, rectangle) in rectangles.enumerated() {
                        list.appendItem(bounds: rectangle) { receiving in
                            XCTAssertNil(receiving.storage.backend)
                            XCTAssertTrue(receiving.recording === destination)
                            XCTAssertTrue(receiving.storage.shared === context.storage.shared)
                            XCTAssertEqual(receiving.storage.state == sourceState, !effect)
                            XCTAssertEqual(receiving.environment.displayListEnvironmentProbe, 37)
                            XCTAssertEqual(receiving.transform, expectedTransform)
                            XCTAssertEqual(receiving.opacity, effect ? 0.375 : 1)
                            XCTAssertEqual(destination.items.count, index)
                            receiving.fill(Path(rectangle), with: .color(index == 0 ? .red : .blue))
                            calls += 1
                        }
                    }
                    if effect {
                        var opacity = DisplayList()
                        if mode == 1 {
                            opacity.appendEffect(.opacity(0.375), contents: list, frame: bounds)
                        } else {
                            opacity.appendOpacityItem(opacity: 0.375, contents: list)
                        }
                        list = DisplayList()
                        list.appendEffect(.transform(ProjectionTransform(
                            CGAffineTransform(translationX: 2, y: 1))), contents: opacity, frame: bounds)
                    }
                    DisplayList.GraphicsRenderer().render(list: list, at: .zero, in: context)
                    XCTAssertEqual(calls, 2)
                    XCTAssertEqual(context.opacity, 1)
                    XCTAssertEqual(context.transform, baseTransform)
                    XCTAssertEqual(context.storage.state, sourceState)
                    let contents = try XCTUnwrap(destination.builder.contents)
                    XCTAssertEqual(contents.rootLayer.items.count, 2)
                    for item in contents.rootLayer.items {
                        XCTAssertEqual(item.state.opacity, effect ? 0.375 : 1)
                        XCTAssertEqual(item.state.transform, expectedTransform)
                    }
                    return destination
                }
                let first = try produce()
                XCTAssertNil(storage)
                let second = try produce()
                XCTAssertNil(storage)
                XCTAssertFalse(first === second)
                let firstContents = try XCTUnwrap(first.builder.contents)
                let secondContents = try XCTUnwrap(second.builder.contents)
                XCTAssertFalse(firstContents === secondContents)
                XCTAssertFalse(firstContents.rootLayer === secondContents.rootLayer)
                XCTAssertEqual(first.items.count, 2)
                XCTAssertEqual(second.items.count, 2)
                XCTAssertFalse(first.items[0] === second.items[0])
            }
        }
    }

    func testOpacityPreservesIndividualPaintsUntilAnExplicitCompositingGroup() throws {
        #if canImport(Metal)
        let device = try XCTUnwrap(makeGraphicsDeviceContext(api: .metal))
        #else
        throw XCTSkip("Metal is required for image readback")
        #endif
        #if canImport(Metal)
        let queue = try XCTUnwrap(device.renderQueue())
        let bounds = CGRect(x: 0, y: 0, width: 24, height: 24)
        let rectangles = [CGRect(x: 1, y: 2, width: 20, height: 18),
                          CGRect(x: 4, y: 5, width: 15, height: 12)]
        func render(mode: Int, grouped: Bool) throws -> [UInt8] {
            let commands = try XCTUnwrap(queue.makeCommandBuffer())
            var context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(),
                environment: EnvironmentValues(), viewport: bounds, contentOffset: .zero,
                contentScaleFactor: 1, resolution: bounds.size, commandBuffer: commands))
            context.clear(with: .clear)
            func paint(_ receiving: GraphicsContext) {
                for (index, rectangle) in rectangles.enumerated() {
                    receiving.fill(Path(rectangle), with: .color(index == 0 ? .red : .blue))
                }
            }
            if mode == 0 {
                context.opacity = 0.375
                if grouped {
                    context.drawLayer { paint($0) }
                } else {
                    paint(context)
                }
            } else {
                var list = DisplayList()
                for (index, rectangle) in rectangles.enumerated() {
                    list.appendShapeItem(path: Path(rectangle), role: .fill,
                                         style: index == 0 ? VUI.Color.red : .blue, bounds: rectangle)
                }
                if grouped {
                    let child = list
                    list = DisplayList()
                    list.appendEffect(.compositingGroup, contents: child, frame: bounds)
                }
                var opacity = DisplayList()
                if mode == 1 {
                    opacity.appendEffect(.opacity(0.375), contents: list, frame: bounds)
                } else {
                    opacity.appendOpacityItem(bounds: bounds, opacity: 0.375, contents: list)
                }
                DisplayList.GraphicsRenderer().render(list: opacity, at: .zero, in: context)
            }
            let texture = context.backdrop
            let completed = expectation(description: "Opacity image completed")
            commands.addCompletedHandler { _ in completed.fulfill() }
            XCTAssertNoThrow(try commands.commit())
            wait(for: [completed], timeout: 10)
            let staging = try XCTUnwrap(device.makeCPUAccessible(texture: texture))
            return Array(UnsafeRawBufferPointer(start: try XCTUnwrap(staging.contents()), count: 24 * 24 * 4))
        }
        let individual = try render(mode: 0, grouped: false)
        let grouped = try render(mode: 0, grouped: true)
        let overlap = (10 * 24 + 10) * 4 + 3
        XCTAssertGreaterThan(individual[overlap], grouped[overlap])
        for group in [false, true] {
            let expected = group ? grouped : individual
            for mode in [1, 2] {
                let pixels = try render(mode: mode, grouped: group)
                XCTAssertTrue(pixels == expected, "Opacity route \(mode), explicit group \(group)")
                if let directory = ProcessInfo.processInfo.environment["VUI_SURFACE_OPACITY_CAPTURE_DIRECTORY"] {
                    try Data(pixels).write(to: URL(fileURLWithPath: directory)
                        .appendingPathComponent("opacity-\(mode)-group-\(group).rgba"))
                }
            }
        }
        #endif
    }

    func testOffscreenTypedFillReplayDoesNotEncodeSourcePasses() throws {
        guard let device = makeGraphicsDeviceContext() else { throw XCTSkip("Graphics device unavailable") }
        let queue = try XCTUnwrap(device.renderQueue())
        let buffer = RenderPassCountingCommandBuffer(try XCTUnwrap(queue.makeCommandBuffer()))
        var context = try XCTUnwrap(GraphicsContext(
            sceneResources: SceneResources(), environment: EnvironmentValues(),
            viewport: CGRect(x: 0, y: 0, width: 32, height: 32), contentOffset: .zero,
            contentScaleFactor: 1, resolution: CGSize(width: 32, height: 32), commandBuffer: buffer))
        context.clip(to: Path(CGRect(x: 0, y: 0, width: 8, height: 8)))
        let before = buffer.descriptors.count
        var list = DisplayList()
        list.appendShapeItem(path: Path(CGRect(x: 20, y: 20, width: 8, height: 8)),
                             role: .fill, style: VUI.Color.red,
                             bounds: CGRect(x: 20, y: 20, width: 8, height: 8))
        list.draw(in: context)
        XCTAssertEqual(buffer.descriptors.count, before)
        list.items[0](context)
        XCTAssertEqual(buffer.descriptors.count, before)

        let recording = context.recordingContext(size: CGSize(width: 32, height: 32))
        recording.fill(Path(CGRect(x: 20, y: 20, width: 8, height: 8)), with: .color(.red))
        let recorded = try XCTUnwrap(recording.recording)
        XCTAssertEqual(recorded.items.count, 1)
        recorded.draw(in: context)
        XCTAssertEqual(buffer.descriptors.count, before)
        recorded.moveContents().draw(in: context)
        XCTAssertEqual(buffer.descriptors.count, before)
    }

    func testOffscreenBackendCallbackStillExecutesWithUnknownCoverage() throws {
        let recording = GraphicsContext(recording: RBDisplayList(viewport: CGRect(x: 0, y: 0, width: 32, height: 32)),
            environment: EnvironmentValues(), inputs: .init(sceneResources: SceneResources(),
                viewport: CGRect(x: 0, y: 0, width: 32, height: 32), contentScaleFactor: 1,
                resourceCommandQueue: nil))
        var calls = 0
        var list = DisplayList()
        list.appendItem(bounds: CGRect(x: 100, y: 100, width: 5, height: 5)) { _ in calls += 1 }
        list.draw(in: recording)
        XCTAssertEqual(calls, 1)
    }

    func testTypedTextKeepsOutlyingInkAndLogicalFrameBounds() throws {
        guard let device = makeGraphicsDeviceContext() else { throw XCTSkip("Graphics device unavailable") }
        let queue = try XCTUnwrap(device.renderQueue())
        let buffer = RenderPassCountingCommandBuffer(try XCTUnwrap(queue.makeCommandBuffer()))
        let context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(),
            environment: EnvironmentValues(), viewport: CGRect(x: 0, y: 0, width: 32, height: 32),
            contentOffset: .zero, contentScaleFactor: 1, resolution: CGSize(width: 32, height: 32),
            commandBuffer: buffer))
        let ink = Path(CGRect(x: -25, y: 2, width: 5, height: 8))
        func drawing(at x: CGFloat) -> GraphicsContext.TextDrawing {
            .init(contents: .vectorGlyphs([ink]), origin: .zero, scale: 1,
                frame: CGRect(x: x, y: 0, width: 10, height: 12), snapOrigin: true,
                snappingOrigin: nil, clipBounds: false)
        }
        context.draw(drawing(at: 40), shading: .color(.red))
        XCTAssertGreaterThan(buffer.descriptors.count, 0)
        let before = buffer.descriptors.count
        context.draw(drawing(at: 80), shading: .color(.red))
        XCTAssertEqual(buffer.descriptors.count, before)
        // Metadata follows the logical frame rather than outlying glyph ink.
        XCTAssertEqual(context.contentBoundingRect, .null)
    }

    func testTypedReplayPreservesPixelsWithClipsTransformsAndExpandedEffects() throws {
        let device = try makeGraphicsTestDeviceContext()
        let queue = try XCTUnwrap(device.renderQueue())
        let resources = try XCTUnwrap(RenderDeviceResources.sharedInstance(commandQueue: queue))
        defer { withExtendedLifetime(resources) {} }
        func render(mode: Int, transform: CGAffineTransform, variant: Int, layerClip: Bool) throws -> [UInt8] {
            let buffer = try XCTUnwrap(queue.makeCommandBuffer())
            var context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(),
                environment: EnvironmentValues(), viewport: CGRect(x: 0, y: 0, width: 32, height: 32),
                contentOffset: .zero, contentScaleFactor: 1, resolution: CGSize(width: 32, height: 32),
                commandBuffer: buffer))
            context.clear(with: .white)
            let hard = variant == 3 || variant == 6
            let style = FillStyle(antialiased: !hard)
            let color = VUI.Color.red.opacity(variant == 2 ? 1 : variant == 5 ? 0.125 : 0.4)
            if variant != 6 {
                context.clip(to: Path(CGRect(x: 2, y: 2, width: 16, height: 24)))
            }
            if layerClip {
                context.clipToLayer { layer in
                    layer.addFilter(.shadow(color: .black, radius: 2, x: -20, y: 0))
                    layer.fill(Path(CGRect(x: 24, y: 4, width: 8, height: 16)), with: .color(.white))
                }
            }
            context.concatenate(transform)
            if variant != 0 {
                let offset: CGFloat = variant == 4 ? 2.5 : -20
                let radius: CGFloat = variant == 2 ? 0.75 : variant == 5 ? 5.5 : 3
                context.addFilter(.shadow(color: .black, radius: radius,
                                          x: offset, y: variant == 4 ? 1 : 0))
            }
            let rectangles = [CGRect(x: 4.25, y: 4, width: 6, height: 5),
                              CGRect(x: 16.5, y: 10, width: 8, height: 5),
                              CGRect(x: 30, y: 8, width: 6, height: 7)]
            var list = DisplayList()
            let recording = context.recordingContext(size: CGSize(width: 64, height: 32))
            for rect in rectangles {
                switch mode {
                case 0:
                    // Compare the two replay paths against the public fill.
                    // A multisampled stencil uses a different edge rasterizer.
                    context.fill(Path(rect), with: .color(color), style: style)
                case 1:
                    list.appendShapeItem(path: Path(rect), role: .fill,
                        style: color, bounds: rect, fillStyle: style)
                default:
                    recording.fill(Path(rect), with: .color(color), style: style)
                }
            }
            if mode == 1 { list.draw(in: context) }
            if mode == 2 { recording.recording!.moveContents().draw(in: context) }
            context.finish()
            let completed = expectation(description: "GPU completed")
            buffer.addCompletedHandler { _ in completed.fulfill() }
            XCTAssertNoThrow(try buffer.commit())
            wait(for: [completed], timeout: 10)
            return try readGraphicsRGBA8(context.backdrop, device: device)
        }
        let transforms = [CGAffineTransform.identity,
            CGAffineTransform(translationX: -16, y: 0),
            CGAffineTransform(translationX: 32, y: 0),
            CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 30, ty: 0),
            CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: 32, ty: 0),
            CGAffineTransform(a: 1, b: 0.25, c: -0.4, d: 1, tx: 8, ty: -4)]
        // The two replay paths must be identical, including mask samples
        // outside the foreground. Check all three against independent images.
        let packed = try XCTUnwrap(Data(base64Encoded: Self.shadowImages, options: .ignoreUnknownCharacters))
        let stream = OutputStream.toMemory()
        guard case .success = decompress(input: InputStream(data: packed), output: stream, algorithm: .zstd)
        else { return XCTFail("Invalid rectangle shadow images") }
        let data = try XCTUnwrap(stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data)
        let stride = 32 * 32 * 4
        XCTAssertEqual(data.count, transforms.count * 7 * 2 * stride)
        let capture = ProcessInfo.processInfo.environment["VUI_RECTANGLE_SHADOW_CAPTURE_DIRECTORY"]
        var offset = 0
        for (index, transform) in transforms.enumerated() {
            for variant in 0...6 {
                for layerClip in [false, true] {
                    let label = "typed-\(index)-\(variant)-\(layerClip)"
                    let expected = data.dropFirst(offset).prefix(stride)
                    offset += stride
                    var direct: [UInt8]?
                    for mode in 0...2 {
                        let pixels = try render(mode: mode, transform: transform,
                                                variant: variant, layerClip: layerClip)
                        XCTAssertEqual(pixels.count, stride, label)
                        if let capture {
                            let file = URL(fileURLWithPath: capture)
                                .appendingPathComponent("\(label)-\(mode).rgba")
                            try Data(pixels).write(to: file)
                        }
                        if let direct {
                            XCTAssertTrue(direct == pixels, "Replay \(mode) differs for \(label)")
                        } else {
                            let peak = zip(pixels, expected).reduce(0) {
                                max($0, abs(Int($1.0) - Int($1.1)))
                            }
                            XCTAssertLessThanOrEqual(peak, 2, label)
                            if transform == CGAffineTransform(translationX: 32, y: 0), variant <= 1 {
                                // Only the shadow can reach this destination.
                                XCTAssertEqual(pixels.allSatisfy { $0 == 255 }, variant == 0, label)
                            }
                            direct = pixels
                        }
                    }
                }
            }
        }
    }

    func testMaskCoverageSurvivesCopiesAndDoesNotUseLayerContentBounds() throws {
        guard let device = makeGraphicsDeviceContext() else { throw XCTSkip("Graphics device unavailable") }
        let queue = try XCTUnwrap(device.renderQueue())
        let buffer = RenderPassCountingCommandBuffer(try XCTUnwrap(queue.makeCommandBuffer()))
        var context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(),
            environment: EnvironmentValues(), viewport: CGRect(x: 0, y: 0, width: 32, height: 32),
            contentOffset: .zero, contentScaleFactor: 1, resolution: CGSize(width: 32, height: 32),
            commandBuffer: buffer))
        context.clipToLayer { layer in
            layer.addFilter(.shadow(color: .black, radius: 2, x: -20, y: 0))
            layer.fill(Path(CGRect(x: 24, y: 4, width: 8, height: 16)), with: .color(.white))
        }
        let shadowInk = CGRect(x: 4, y: 4, width: 8, height: 16)
        XCTAssertTrue(context.clipBoundingRect.intersects(shadowInk))
        // Culling must remain independent of public metadata, even if narrowed.
        context.clipBoundingRect = CGRect(x: 24, y: 4, width: 8, height: 16)
        XCTAssertFalse(context.clipBoundingRect.intersects(shadowInk))
        XCTAssertNil(context.storage.state.pointee.maskCoverageRect)
        XCTAssertFalse(context.isSourceBoundsOutsideDestination(shadowInk))
        var clipped = context
        clipped.clip(to: Path(CGRect(x: 0, y: 0, width: 4, height: 32)))
        XCTAssertNil(context.storage.state.pointee.maskCoverageRect)
        XCTAssertNotNil(clipped.storage.state.pointee.maskCoverageRect)
        XCTAssertTrue(clipped.isSourceBoundsOutsideDestination(CGRect(x: 20, y: 4, width: 4, height: 4)))
        clipped.maskTexture = context.maskTexture
        XCTAssertNil(clipped.storage.state.pointee.maskCoverageRect)
    }

    func testReplayDoesNotTreatUnenforcedLayerBoundsOrCopyBlendAsCoverage() throws {
        let device = try makeGraphicsTestDeviceContext()
        let queue = try XCTUnwrap(device.renderQueue())
        let buffer = RenderPassCountingCommandBuffer(try XCTUnwrap(queue.makeCommandBuffer()))
        var context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(),
            environment: EnvironmentValues(), viewport: CGRect(x: 0, y: 0, width: 32, height: 32),
            contentOffset: .zero, contentScaleFactor: 1, resolution: CGSize(width: 32, height: 32),
            commandBuffer: buffer))
        let red = VUI.Color(.sRGB, red: 1, green: 0, blue: 0, opacity: 0.4)
        context.clear(with: .blue)
        let afterClear = buffer.descriptors.count
        context.clipBoundingRect = CGRect(x: 0, y: 0, width: 8, height: 8)
        context.fill(Path(CGRect(x: 20, y: 20, width: 4, height: 4)), with: .color(red))
        XCTAssertGreaterThan(buffer.descriptors.count, afterClear)

        // Source culling is disabled for copy, even though the rasterizer
        // can discard an empty intersection without starting a new pass.
        context.blendMode = .copy
        let outside = CGRect(x: 100, y: 100, width: 4, height: 4)
        XCTAssertFalse(context.isSourceBoundsOutsideDestination(outside))
        context.fill(Path(outside), with: .color(red))
        context.fill(Path(CGRect(x: 31, y: 31, width: 4, height: 4)), with: .color(.clear))
        context.finish()

        let completed = expectation(description: "Copy frame completed")
        buffer.addCompletedHandler { _ in completed.fulfill() }
        XCTAssertNoThrow(try buffer.commit())
        wait(for: [completed], timeout: 10)
        let pixels = try readGraphicsRGBA8(context.backdrop, device: device)
        var expected = [UInt8]()
        for y in 0..<32 {
            for x in 0..<32 {
                if x == 31 && y == 31 {
                    expected += [0, 0, 0, 0]
                } else if (20..<24).contains(x) && (20..<24).contains(y) {
                    expected += [102, 0, 153, 255]
                } else {
                    expected += [0, 0, 255, 255]
                }
            }
        }
        XCTAssertEqual(pixels, expected)
    }

    func testOffscreenTextBackgroundPreservesInkAndFrameBoundsBookkeeping() throws {
        guard let device = makeGraphicsDeviceContext() else { throw XCTSkip("Graphics device unavailable") }
        let queue = try XCTUnwrap(device.renderQueue())
        let buffer = RenderPassCountingCommandBuffer(try XCTUnwrap(queue.makeCommandBuffer()))
        var context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(),
            environment: EnvironmentValues(), viewport: CGRect(x: 0, y: 0, width: 32, height: 32),
            contentOffset: .zero, contentScaleFactor: 1, resolution: CGSize(width: 32, height: 32),
            commandBuffer: buffer))
        context.clipBoundingRect = .infinite
        let drawing = GraphicsContext.TextDrawing(
            contents: .background(CGRect(x: 0, y: 20, width: 4, height: 4)), origin: .zero, scale: 1,
            frame: CGRect(x: 80, y: 0, width: 10, height: 12), snapOrigin: false,
            snappingOrigin: nil, clipBounds: false)
        context.draw(drawing, shading: .color(.red))
        XCTAssertEqual(buffer.descriptors.count, 0)
        XCTAssertEqual(context.contentBoundingRect, CGRect(x: 80, y: 0, width: 10, height: 24))
    }

    func testTextRendererCarrierShapesAndLayoutCollectionsMatchObservedSurface() throws {
        let face = TextRendererTestTypeface()
        var first = ResolvedTextSource.Glyph(
            scalar: "A".unicodeScalars.first!,
            face: face
        )
        first.advance.width = 10
        first.ascender = 8
        first.descender = -2
        var attributes = _TextAttributeValues()
        attributes.set(_AnyTextAttribute(TextRendererTestAttribute(value: 7)))
        first.attributes = attributes

        var second = ResolvedTextSource.Glyph(
            scalar: "B".unicodeScalars.first!,
            face: face
        )
        second.advance.width = 10
        second.ascender = 8
        second.descender = -2
        second.attributes = attributes

        let resolved = ResolvedTextSource(runs: [], scaleFactor: 2)
        let layout = resolved.makeLayout(
            lineGlyphs: [ResolvedTextSource.LineGlyphs(
                glyphs: [first, second],
                ascender: 8,
                descender: -2,
                width: 20
            )],
            layoutDirection: .leftToRight
        )

        XCTAssertEqual(layout.count, 1)
        XCTAssertFalse(layout.isTruncated)
        let line = try XCTUnwrap(layout.first)
        XCTAssertEqual(line.origin, CGPoint(x: 0, y: 4))
        XCTAssertEqual(line.typographicBounds.width, 10)
        XCTAssertEqual(line.count, 1)
        let run = try XCTUnwrap(line.first)
        XCTAssertEqual(run.count, 2)
        XCTAssertEqual(run.characterIndices.count, 2)
        XCTAssertEqual(run[TextRendererTestAttribute.self]?.value, 7)
        XCTAssertEqual(run.layoutDirection, .leftToRight)
        XCTAssertEqual(run.typographicBounds.width, 10)
        let slice = run[0..<1]
        XCTAssertEqual(slice.characterIndices.count, 1)
        XCTAssertEqual(slice[TextRendererTestAttribute.self]?.value, 7)
        XCTAssertEqual(slice.typographicBounds.width, 5)

        XCTAssertEqual(
            Mirror(reflecting: layout).children.compactMap(\.label),
            ["lines", "isTruncated", "numberOfLines"]
        )
        XCTAssertEqual(
            Mirror(reflecting: line).children.compactMap(\.label),
            ["_line", "origin", "drawingOptions"]
        )
        XCTAssertEqual(
            Mirror(reflecting: run).children.compactMap(\.label),
            ["line", "index", "lineOrigin", "baseDrawingOptions", "layoutRenderer"]
        )
    }

    func testCustomRendererTextUsesDisplayPaddingAndBypassesStaticDrawingCache() throws {
        let resolved = ResolvedTextSource(runs: [], scaleFactor: 1)
        let styledText = ResolvedStyledText.StringDrawing(resolvedText: resolved, version: 1)
        let box = TextRendererTestBox()
        let view = StyledTextContentView(text: styledText, renderer: box)
        let seed = DisplayList.Seed(DisplayList.Version(forUpdate: ()))
        let frame = CGRect(x: 20, y: 30, width: 40, height: 15)
        let displayBounds = CGRect(x: 13, y: 25, width: 58, height: 27)
        var list = DisplayList()
        list.appendTextItem(
            view,
            size: frame.size,
            foreground: .color(.red),
            bounds: frame,
            displayBounds: displayBounds,
            seed: seed
        )

        let item = try XCTUnwrap(list.items.first)
        guard case let .content(content) = item.value,
              case let .text(text) = content.value else {
            return XCTFail("missing typed text content")
        }
        XCTAssertEqual(text.frame, frame)
        XCTAssertEqual(text.command.bounds, displayBounds)
        XCTAssertNil(text.makeDrawing())

        let renderer = DisplayList.GraphicsRenderer()
        renderer.beginPass(at: .zero)
        XCTAssertNil(renderer.resolveTextCallback(text, seed: seed, scale: 1))
        renderer.endPass()
        XCTAssertEqual(renderer.textCallbackCount, 0)
    }

    func testDynamicTextProducesPlaceholderAndBypassesStaticDrawingCache() throws {
        let face = TextRendererTestTypeface()
        let resolved = ResolvedTextSource(
            runs: [.text([face], "dynamic")],
            scaleFactor: 1
        )
        let storage = NSMutableAttributedString(attributedString: resolved.attributedStorage)
        storage.addAttribute(
            .updateSchedule,
            value: true,
            range: NSRange(location: 0, length: storage.length)
        )
        let styledText = ResolvedStyledText.StringDrawing(
            storage: storage,
            resolvedText: resolved,
            version: 1
        )
        let view = StyledTextContentView(text: styledText, renderer: nil)
        let seed = DisplayList.Seed(DisplayList.Version(forUpdate: ()))
        var list = DisplayList()
        list.appendTextItem(
            view,
            size: CGSize(width: 80, height: 20),
            foreground: .color(.red),
            bounds: CGRect(x: 0, y: 0, width: 80, height: 20),
            seed: seed
        )
        let item = try XCTUnwrap(list.items.first)
        guard case let .content(content) = item.value,
              case let .text(text) = content.value else {
            return XCTFail("missing typed text content")
        }

        let renderer = DisplayList.GraphicsRenderer()
        renderer.beginPass(at: .zero)
        let placeholder = try XCTUnwrap(renderer.resolveDynamicTextPlaceholder(text))
        XCTAssertTrue(placeholder.text === styledText)
        XCTAssertEqual(placeholder.size, CGSize(width: 80, height: 20))
        XCTAssertNil(renderer.resolveTextCallback(text, seed: seed, scale: 2))
        renderer.endPass()
        XCTAssertEqual(renderer.textCallbackCount, 0)
    }

    func testDisplayListVersionAllocatesMonotonicUpdateTokens() {
        let first = DisplayList.Version(forUpdate: ())
        let second = DisplayList.Version(forUpdate: ())
        XCTAssertGreaterThan(second.value, first.value)

        let decoded = DisplayList.Version(decodedValue: second.value + 100)
        let afterDecoded = DisplayList.Version(forUpdate: ())
        XCTAssertGreaterThan(afterDecoded.value, decoded.value)
    }

    func testTypedTextContentSurvivesAffineTransformation() {
        let styledText = ResolvedStyledText(version: 7, needsDrawingGroup: true)
        let view = StyledTextContentView(
            text: styledText,
            renderer: nil,
            needsDrawingGroup: true
        )
        let seed = DisplayList.Seed(DisplayList.Version(forUpdate: ()))
        let frame = CGRect(x: 5, y: 7, width: 80, height: 20)
        var source = DisplayList()
        source.appendTextItem(
            view,
            size: frame.size,
            foreground: .color(.red),
            bounds: frame,
            seed: seed
        )

        XCTAssertFalse(StyledTextContentView.animatesSize)
        XCTAssertEqual(source.items.count, 1)
        guard case let .content(sourceContent) = source.items[0].value,
              case let .text(sourceText) = sourceContent.value else {
            return XCTFail("text producer should emit typed text content")
        }
        XCTAssertTrue(sourceText.view.text === styledText)
        XCTAssertNil(sourceText.view.renderer)
        XCTAssertTrue(sourceText.view.needsDrawingGroup)
        XCTAssertEqual(sourceText.size, frame.size)
        XCTAssertTrue(sourceText.transform.isIdentity)

        let transform = CGAffineTransform(translationX: 11, y: 13)
        var transformed = DisplayList()
        transformed.appendTransformedItem(
            source.items[0],
            affineTransform: transform
        )

        guard case let .content(transformedContent) = transformed.items[0].value,
              case let .text(transformedText) = transformedContent.value else {
            return XCTFail("affine transformation should preserve typed text content")
        }
        XCTAssertEqual(transformedContent.seed, seed)
        XCTAssertEqual(transformedText.transform, transform)
        XCTAssertEqual(
            transformedText.command.bounds,
            frame.applying(transform).standardized
        )
    }

    func testGraphicsRendererPromotesReusesAndEvictsTextCallbacks() throws {
        let resolved = ResolvedTextSource(runs: [], scaleFactor: 1)
        let styledText = ResolvedStyledText.StringDrawing(
            resolvedText: resolved,
            version: 1
        )
        let view = StyledTextContentView(
            text: styledText,
            renderer: nil
        )
        let seed = DisplayList.Seed(DisplayList.Version(forUpdate: ()))
        var list = DisplayList()
        list.appendTextItem(
            view,
            size: CGSize(width: 40, height: 20),
            foreground: .color(.red),
            bounds: CGRect(x: 0, y: 0, width: 40, height: 20),
            seed: seed
        )
        let item = try XCTUnwrap(list.items.first)
        guard case let .content(content) = item.value,
              case let .text(text) = content.value else {
            return XCTFail("missing typed text content")
        }

        let renderer = DisplayList.GraphicsRenderer()
        renderer.beginPass(at: .zero)
        let first = try XCTUnwrap(renderer.resolveTextCallback(
            text,
            seed: seed,
            scale: 1
        ))
        renderer.endPass()
        XCTAssertEqual(renderer.textCallbackCount, 1)

        renderer.beginPass(at: Time(seconds: 1))
        let reused = try XCTUnwrap(renderer.resolveTextCallback(
            text,
            seed: seed,
            scale: 1
        ))
        renderer.endPass()
        XCTAssertTrue(first === reused)
        XCTAssertEqual(renderer.textCallbackCount, 1)

        renderer.beginPass(at: Time(seconds: 2))
        let replaced = try XCTUnwrap(renderer.resolveTextCallback(
            text,
            seed: DisplayList.Seed(DisplayList.Version(forUpdate: ())),
            scale: 1
        ))
        renderer.endPass()
        XCTAssertFalse(reused === replaced)
        XCTAssertEqual(renderer.textCallbackCount, 1)

        renderer.beginPass(at: Time(seconds: 3))
        renderer.endPass()
        XCTAssertEqual(renderer.textCallbackCount, 0)
    }

    func testTextCallbackReplaysThroughCurrentStateWithinRoundedScaleBucket() throws {
        let resolved = ResolvedTextSource(runs: [], scaleFactor: 1)
        let styledText = ResolvedStyledText.StringDrawing(resolvedText: resolved, version: 1)
        let view = StyledTextContentView(text: styledText, renderer: nil)
        let seed = DisplayList.Seed(DisplayList.Version(forUpdate: ()))
        var list = DisplayList()
        list.appendTextItem(
            view,
            size: CGSize(width: 40, height: 20),
            foreground: .color(.red),
            bounds: CGRect(x: 0, y: 0, width: 40, height: 20),
            seed: seed
        )
        let item = try XCTUnwrap(list.items.first)
        guard case let .content(content) = item.value,
              case let .text(text) = content.value else {
            return XCTFail("missing typed text content")
        }

        var replayState = text
        replayState.frame.origin = CGPoint(x: 80, y: 30)
        replayState.shading = .color(.blue)
        replayState.transform = CGAffineTransform(
            translationX: 11,
            y: 13
        ).scaledBy(x: 1.2, y: 0.8)

        let renderer = DisplayList.GraphicsRenderer()
        renderer.beginPass(at: .zero)
        let firstBucket = try XCTUnwrap(renderer.resolveTextCallback(
            text,
            seed: seed,
            scale: 1.49
        ))
        renderer.endPass()

        renderer.beginPass(at: Time(seconds: 1))
        let replayedWithCurrentState = try XCTUnwrap(renderer.resolveTextCallback(
            replayState,
            seed: seed,
            scale: 0.2
        ))
        renderer.endPass()
        XCTAssertTrue(firstBucket === replayedWithCurrentState)

        renderer.beginPass(at: Time(seconds: 2))
        let secondBucket = try XCTUnwrap(renderer.resolveTextCallback(
            replayState,
            seed: seed,
            scale: 1.5
        ))
        renderer.endPass()
        XCTAssertFalse(replayedWithCurrentState === secondBucket)

        renderer.beginPass(at: Time(seconds: 3))
        let reusedSecondBucket = try XCTUnwrap(renderer.resolveTextCallback(
            text,
            seed: seed,
            scale: 2.49
        ))
        renderer.endPass()
        XCTAssertTrue(secondBucket === reusedSecondBucket)
    }

    func testTransformedContentPreservesCacheIdentityAndChangeTokens() {
        let identity = _DisplayList_Identity(decodedValue: 37)
        let version = DisplayList.Version(value: 0x12345)
        let seed = DisplayList.Seed(version)
        let item = DisplayList.Item(
            command: .closure(bounds: CGRect(x: 2, y: 3, width: 4, height: 5)),
            identity: identity,
            version: version,
            seed: seed
        ) { _ in }
        let transform = CGAffineTransform(translationX: 11, y: 13)

        var list = DisplayList()
        list.appendTransformedItem(item, affineTransform: transform)
        list.appendTransformedDebugItem(item, affineTransform: transform)

        XCTAssertEqual(list.items.count, 1)
        XCTAssertEqual(list.debugItems.count, 1)
        for transformed in [list.items[0], list.debugItems[0]] {
            XCTAssertEqual(transformed.identity, identity)
            XCTAssertEqual(transformed.version.value, version.value)
            guard case let .content(content) = transformed.value else {
                return XCTFail("transformed item should remain content")
            }
            XCTAssertEqual(content.seed, seed)
            XCTAssertEqual(
                content.command.bounds,
                CGRect(x: 13, y: 16, width: 4, height: 5)
            )
        }
    }

    func testTransformedContentPreservesDetachedRenderEnvironment() throws {
        var trackedEnvironment = EnvironmentValues.tracking()
        trackedEnvironment.displayListEnvironmentProbe = 37
        let renderEnvironment = trackedEnvironment.untrackedCopy()
        let bounds = CGRect(x: 2, y: 3, width: 4, height: 5)

        var source = DisplayList()
        source.appendItem(
            bounds: bounds,
            environment: renderEnvironment
        ) { _ in }

        let sourceItem = try XCTUnwrap(source.items.first)
        guard case let .content(sourceContent) = sourceItem.value else {
            return XCTFail("source item should carry content")
        }
        XCTAssertEqual(sourceContent.environment?.displayListEnvironmentProbe, 37)
        XCTAssertNil(sourceContent.environment?.tracker)

        var transformed = DisplayList()
        transformed.appendTransformedItem(
            sourceItem,
            affineTransform: CGAffineTransform(translationX: 11, y: 13)
        )

        let transformedItem = try XCTUnwrap(transformed.items.first)
        guard case let .content(transformedContent) = transformedItem.value else {
            return XCTFail("transformed item should carry content")
        }
        XCTAssertEqual(transformedContent.environment?.displayListEnvironmentProbe, 37)
        XCTAssertNil(transformedContent.environment?.tracker)
    }

    func testDisplayListPreservesUnifiedContentAndEffectOrder() {
        var nested = DisplayList()
        nested.appendItem(bounds: CGRect(x: 2, y: 3, width: 4, height: 5)) { _ in }

        var list = DisplayList()
        list.appendItem(bounds: CGRect(x: 0, y: 0, width: 1, height: 1)) { _ in }
        list.appendEffect(.opacity(0.5), contents: nested)
        list.appendItem(bounds: CGRect(x: 6, y: 7, width: 8, height: 9)) { _ in }

        XCTAssertEqual(list.items.count, 3)
        guard case .content = list.items[0].value else {
            return XCTFail("first item should remain content")
        }
        guard case .effect(.opacity(0.5), _) = list.items[1].value else {
            return XCTFail("second item should remain the opacity effect")
        }
        guard case .content = list.items[2].value else {
            return XCTFail("third item should remain content")
        }
        XCTAssertEqual(list.renderItems.count, 2)
        XCTAssertEqual(list.effects.count, 1)
    }

    func testGraphicsRendererReusesAnimatorByItemIndexUntilCompletion() {
        let renderer = DisplayList.GraphicsRenderer()
        let list = animationList(
            identity: _DisplayList_Identity(decodedValue: 41),
            from: 0,
            to: 1
        )

        let initial = renderer.sample(list: list, at: Time(seconds: 0))
        XCTAssertEqual(opacity(in: initial), 0, accuracy: 0.0001)
        XCTAssertEqual(renderer.animatorCount, 1)
        XCTAssertEqual(renderer.nextTime.seconds, 0, accuracy: 0.0001)

        let firstStateSample = renderer.sample(list: list, at: Time(seconds: 0.1))
        XCTAssertEqual(opacity(in: firstStateSample), 0, accuracy: 0.0001)
        XCTAssertEqual(renderer.animatorCount, 1)
        XCTAssertEqual(renderer.nextTime.seconds, 0.1, accuracy: 0.0001)

        let delayedStateSample = renderer.sample(list: list, at: Time(seconds: 0.2))
        XCTAssertEqual(opacity(in: delayedStateSample), 0, accuracy: 0.0001)

        let running = renderer.sample(list: list, at: Time(seconds: 0.3))
        XCTAssertGreaterThan(opacity(in: running), 0)
        XCTAssertLessThan(opacity(in: running), 1)

        let completed = renderer.sample(list: list, at: Time(seconds: 1.4))
        XCTAssertEqual(opacity(in: completed), 1, accuracy: 0.0001)
        XCTAssertEqual(renderer.animatorCount, 1)
        XCTAssertEqual(renderer.nextTime.seconds, .infinity)

        _ = renderer.sample(list: DisplayList(), at: Time(seconds: 1.5))
        XCTAssertEqual(renderer.animatorCount, 0)
    }

    func testGraphicsRendererSamplesAnimationsInsideTypedStyleContents() throws {
        let nested = animationList(
            identity: _DisplayList_Identity(decodedValue: 47),
            from: 0,
            to: 1
        )
        var list = DisplayList()
        list.appendOpacityItem(
            bounds: CGRect(x: 0, y: 0, width: 20, height: 10),
            opacity: 0.5,
            contents: nested
        )

        let renderer = DisplayList.GraphicsRenderer()
        for time in [0.0, 0.1, 0.2] {
            _ = renderer.sample(list: list, at: Time(seconds: time))
        }
        let running = renderer.sample(list: list, at: Time(seconds: 0.3))

        let item = try XCTUnwrap(running.items.first)
        guard case let .content(content) = item.value,
              case let .style(style) = content.value else {
            return XCTFail("sampled item should remain typed style content")
        }
        let nestedItem = try XCTUnwrap(style.contents.items.first)
        guard case let .effect(.opacity(value), _) = nestedItem.value else {
            return XCTFail("typed style contents should contain the sampled animation effect")
        }
        XCTAssertGreaterThan(value, 0)
        XCTAssertLessThan(value, 1)
        XCTAssertEqual(renderer.animatorCount, 1)
        XCTAssertEqual(renderer.nextTime.seconds, 0.3, accuracy: 0.0001)
    }

    func testGraphicsRendererSamplesAnimationsInsideTypedCrossFadeBranches() throws {
        let bounds = CGRect(x: 0, y: 0, width: 20, height: 10)
        let source = animationList(
            identity: _DisplayList_Identity(decodedValue: 49),
            from: 0,
            to: 1
        )
        var list = DisplayList()
        list.appendCrossFadeItem(
            sourceItems: source.items,
            sourceBounds: bounds,
            sourceOutputBounds: bounds,
            targetItems: [],
            targetBounds: nil,
            targetOutputBounds: nil,
            bounds: bounds,
            sourceFraction: 0.5,
            targetFraction: 0
        )

        let renderer = DisplayList.GraphicsRenderer()
        for time in [0.0, 0.1, 0.2] {
            _ = renderer.sample(list: list, at: Time(seconds: time))
        }
        let running = renderer.sample(list: list, at: Time(seconds: 0.3))

        let item = try XCTUnwrap(running.items.first)
        guard case let .content(content) = item.value,
              case let .crossFade(crossFade) = content.value else {
            return XCTFail("sampled item should remain typed cross-fade content")
        }
        let sourceItem = try XCTUnwrap(crossFade.source?.contents.items.first)
        guard case let .effect(.opacity(value), _) = sourceItem.value else {
            return XCTFail("typed cross-fade branch should contain the sampled animation effect")
        }
        XCTAssertGreaterThan(value, 0)
        XCTAssertLessThan(value, 1)
        XCTAssertNil(crossFade.target)
        XCTAssertEqual(renderer.animatorCount, 1)
        XCTAssertEqual(renderer.nextTime.seconds, 0.3, accuracy: 0.0001)
    }

    func testGraphicsRendererSeparatesAnimatorsByExplicitItemIdentity() {
        let first = animationItem(
            identity: _DisplayList_Identity(decodedValue: 51),
            from: 0,
            to: 1
        )
        let second = animationItem(
            identity: _DisplayList_Identity(decodedValue: 52),
            from: 1,
            to: 0
        )
        var list = DisplayList()
        list.items = [first, second]

        let renderer = DisplayList.GraphicsRenderer()
        let sampled = renderer.sample(list: list, at: Time(seconds: 0))

        XCTAssertEqual(renderer.animatorCount, 2)
        XCTAssertEqual(sampled.items.count, 2)
        XCTAssertEqual(opacity(in: sampled, item: 0), 0, accuracy: 0.0001)
        XCTAssertEqual(opacity(in: sampled, item: 1), 1, accuracy: 0.0001)
    }

    private func animationList(
        identity: _DisplayList_Identity,
        from: Double,
        to: Double
    ) -> DisplayList {
        var list = DisplayList()
        list.items = [animationItem(identity: identity, from: from, to: to)]
        return list
    }

    private func animationItem(
        identity: _DisplayList_Identity,
        from: Double,
        to: Double
    ) -> DisplayList.Item {
        var contents = DisplayList()
        contents.appendItem(bounds: CGRect(x: 0, y: 0, width: 20, height: 10)) { _ in }
        let animation = DisplayList.OpacityAnimation(
            from: _OpacityEffect(opacity: from),
            to: _OpacityEffect(opacity: to),
            animation: .linear(duration: 1)
        )
        return DisplayList.Item(
            effect: .animation(animation),
            contents: contents,
            identity: identity
        )
    }

    private func opacity(in list: DisplayList, item: Int = 0) -> Float {
        guard list.items.indices.contains(item),
              case let .effect(.opacity(value), _) = list.items[item].value
        else {
            XCTFail("sampled animation item should carry an opacity effect")
            return .nan
        }
        return value
    }
}

private struct TextRendererTestAttribute: TextAttribute {
    var value: Int
}

private final class TextRendererTestTypeface: Typeface {
    func glyph(for c: UnicodeScalar) -> TypefaceGlyph? { nil }
    func kernAdvance(left: UnicodeScalar, right: UnicodeScalar) -> CGPoint { .zero }
    func hasGlyph(for: UnicodeScalar) -> Bool { true }
    var lineHeight: CGFloat { 10 }
    var ascender: CGFloat { 8 }
    var descender: CGFloat { -2 }
    var identifier: String { "text-renderer-test" }
    func isEqual(to other: any Typeface) -> Bool { self === (other as AnyObject) }
    func hashIdentity(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(self)) }
    func purgeResources(reason: ResourcePurgeReason) {}
}

private final class TextRendererTestBox: TextRendererBoxBase {
    override var environment: EnvironmentValues { EnvironmentValues() }
    override func draw(layout: Text.Layout, in context: inout GraphicsContext) {}
    override func textLayoutBounds(size: CGSize, text: TextProxy) -> CGRect {
        CGRect(origin: .zero, size: size)
    }
    override func sizeThatFits(proposal: ProposedViewSize, text: TextProxy) -> CGSize {
        text.sizeThatFits(proposal)
    }
    override var displayPadding: EdgeInsets {
        EdgeInsets(top: 5, leading: 7, bottom: 7, trailing: 11)
    }
}

private extension DisplayListGraphicsRendererTests {
    // RGBA8 in transform, variant and layer-clip order.
    static let shadowImages = """
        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
        """
}
