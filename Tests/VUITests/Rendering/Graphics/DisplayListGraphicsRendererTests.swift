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
        #if canImport(Metal)
        let device = try XCTUnwrap(makeGraphicsDeviceContext(api: .metal))
        let queue = try XCTUnwrap(device.renderQueue())
        let resources = SceneResources()
        let previous = appContext
        appContext = StyleTestAppContext()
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
                    XCTAssertTrue(commands.commit())
                    wait(for: [completed], timeout: 10)
                    let staging = try XCTUnwrap(device.makeCPUAccessible(texture: texture))
                    let pixels = Array(UnsafeRawBufferPointer(start: try XCTUnwrap(staging.contents()),
                        count: Int(bounds.width * bounds.height) * 4))
                    if let directory = ProcessInfo.processInfo.environment["VUI_SURFACE_EXECUTION_CAPTURE_DIRECTORY"] {
                        try Data(pixels).write(to: URL(fileURLWithPath: directory).appendingPathComponent(
                            "scene-\(scene)-scale-\(Int(scale))-recording-\(recording).rgba"))
                    }
                    return pixels
                }
                XCTAssertEqual(try render(recording: true), try render(recording: false),
                               "Surface scene \(scene), scale \(scale)")
            }
        }
        #else
        throw XCTSkip("Metal is required for image readback")
        #endif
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
            XCTAssertTrue(commands.commit())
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
        guard let device = makeGraphicsDeviceContext() else { throw XCTSkip("Graphics device unavailable") }
        let queue = try XCTUnwrap(device.renderQueue())
        func render(mode: Int, transform: CGAffineTransform, shadow: Bool, layerClip: Bool) throws -> [UInt8] {
            let buffer = try XCTUnwrap(queue.makeCommandBuffer())
            var context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(),
                environment: EnvironmentValues(), viewport: CGRect(x: 0, y: 0, width: 32, height: 32),
                contentOffset: .zero, contentScaleFactor: 1, resolution: CGSize(width: 32, height: 32),
                commandBuffer: buffer))
            context.clear(with: .white)
            context.clip(to: Path(CGRect(x: 2, y: 2, width: 16, height: 24)))
            if layerClip {
                context.clipToLayer { layer in
                    layer.addFilter(.shadow(color: .black, radius: 2, x: -20, y: 0))
                    layer.fill(Path(CGRect(x: 24, y: 4, width: 8, height: 16)), with: .color(.white))
                }
            }
            context.concatenate(transform)
            if shadow {
                context.addFilter(.shadow(color: .black, radius: 3, x: -20, y: 0))
            }
            let rectangles = [CGRect(x: 4.25, y: 4, width: 6, height: 5),
                              CGRect(x: 16.5, y: 10, width: 8, height: 5),
                              CGRect(x: 30, y: 8, width: 6, height: 7)]
            var list = DisplayList()
            let recording = context.recordingContext(size: CGSize(width: 64, height: 32))
            for rect in rectangles {
                switch mode {
                case 0:
                    if shadow {
                        context.fill(Path(rect), with: .color(.red.opacity(0.4)))
                    } else {
                        // Execute the original source/composition path even when
                        // a later visibility gate would reject this geometry.
                        let pass = try XCTUnwrap(context.beginRenderPass(enableStencil: true, enableMSAA: true))
                        XCTAssertTrue(context.encodeStencilPathFillCommand(renderPass: pass, path: Path(rect)))
                        context.encodeShadingBoxCommand(renderPass: pass, shading: .color(.red.opacity(0.4)),
                            stencil: .testNonZero, blendState: .opaque, bounds: rect)
                        pass.end()
                        context.drawSource()
                    }
                case 1:
                    list.appendShapeItem(path: Path(rect), role: .fill,
                        style: VUI.Color.red.opacity(0.4), bounds: rect)
                default:
                    recording.fill(Path(rect), with: .color(.red.opacity(0.4)))
                }
            }
            if mode == 1 { list.draw(in: context) }
            if mode == 2 { recording.recording!.moveContents().draw(in: context) }
            let completed = expectation(description: "GPU completed")
            buffer.addCompletedHandler { _ in completed.fulfill() }
            XCTAssertTrue(buffer.commit())
            wait(for: [completed], timeout: 10)
            let staging = try XCTUnwrap(device.makeCPUAccessible(texture: context.backdrop))
            return Array(UnsafeRawBufferPointer(start: try XCTUnwrap(staging.contents()), count: 32 * 32 * 4))
        }
        let transforms = [CGAffineTransform.identity,
            CGAffineTransform(translationX: -16, y: 0),
            CGAffineTransform(translationX: 32, y: 0),
            CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 30, ty: 0),
            CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: 32, ty: 0),
            CGAffineTransform(a: 1, b: 0.25, c: -0.4, d: 1, tx: 8, ty: -4)]
        for transform in transforms {
            for shadow in [false, true] {
                for layerClip in [false, true] {
                    let reference = try render(mode: 0, transform: transform, shadow: shadow, layerClip: layerClip)
                    XCTAssertEqual(try render(mode: 1, transform: transform, shadow: shadow, layerClip: layerClip), reference)
                    XCTAssertEqual(try render(mode: 2, transform: transform, shadow: shadow, layerClip: layerClip), reference)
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
        guard let device = makeGraphicsDeviceContext() else { throw XCTSkip("Graphics device unavailable") }
        let queue = try XCTUnwrap(device.renderQueue())
        let buffer = RenderPassCountingCommandBuffer(try XCTUnwrap(queue.makeCommandBuffer()))
        var context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(),
            environment: EnvironmentValues(), viewport: CGRect(x: 0, y: 0, width: 32, height: 32),
            contentOffset: .zero, contentScaleFactor: 1, resolution: CGSize(width: 32, height: 32),
            commandBuffer: buffer))
        context.clipBoundingRect = CGRect(x: 0, y: 0, width: 8, height: 8)
        context.fill(Path(CGRect(x: 20, y: 20, width: 4, height: 4)), with: .color(.red.opacity(0.4)))
        XCTAssertGreaterThan(buffer.descriptors.count, 0)
        let before = buffer.descriptors.count
        context.blendMode = .copy
        context.fill(Path(CGRect(x: 100, y: 100, width: 4, height: 4)), with: .color(.red))
        XCTAssertGreaterThan(buffer.descriptors.count, before)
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
        XCTAssertEqual(MemoryLayout<TextProxy>.size, 8)
        XCTAssertEqual(MemoryLayout<Text.Layout>.size, 24)
        XCTAssertEqual(MemoryLayout<Text.Layout.Line>.size, 44)
        XCTAssertEqual(MemoryLayout<Text.Layout.Run>.size, 48)
        XCTAssertEqual(MemoryLayout<Text.Layout.RunSlice>.size, 64)
        XCTAssertEqual(MemoryLayout<Text.Layout.CharacterIndex>.size, 8)
        XCTAssertEqual(MemoryLayout<Text.Layout.TypographicBounds>.size, 48)
        XCTAssertEqual(MemoryLayout<Text.Layout.DrawingOptions>.size, 4)
        XCTAssertEqual(Text.Layout.DrawingOptions.disablesSubpixelQuantization.rawValue, 1)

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
