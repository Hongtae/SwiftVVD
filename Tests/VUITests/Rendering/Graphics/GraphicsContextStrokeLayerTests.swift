import Foundation
import VVD
import XCTest
@testable import VUI

final class GraphicsContextStrokeLayerTests: XCTestCase {
    private var retainedDeviceResources: AnyObject?
    @MainActor
    private func withDevice(_ body: (GraphicsDeviceContext) throws -> Void) async throws {
        try await withGraphicsTestDeviceContext { device in
            let previous = appContext
            appContext = StrokeLayerTestAppContext(device)
            defer {
                retainedDeviceResources = nil
                appContext = previous
            }
            try body(device)
        }
    }

    @MainActor
    func testEllipseStrokePaintsPreserveDirectReplayAndRetainedPathOutput() async throws {
        try await withDevice { device in
            let rect = CGRect(x: 4, y: 5, width: 16, height: 14)
            for paint in 0..<2 {
                var expected: [UInt8]?
                for boxed in [false, true] {
                    for recorded in [false, true] {
                        let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
                        var drawing = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                            viewport: CGRect(x: 0, y: 0, width: 24, height: 24), contentOffset: .zero,
                            contentScaleFactor: 1, resolution: CGSize(width: 24, height: 24), commandBuffer: commands))
                        retainedDeviceResources = drawing.deviceResources
                        drawing.clear(with: .clear)
                        func draw(_ context: inout GraphicsContext) {
                            context.clip(to: Path(CGRect(x: 0, y: 0, width: 24, height: 24)),
                                         style: .init(antialiased: false))
                            let ellipse = Path(ellipseIn: rect)
                            var path = ellipse
                            if boxed {
                                path = Path()
                                path.addPath(ellipse)
                            }
                            let shading: GraphicsContext.Shading = paint == 0 ? .color(.red)
                                : .linearGradient(Gradient(colors: [.red, .blue]),
                                    startPoint: .zero, endPoint: CGPoint(x: 24, y: 24))
                            context.stroke(path, with: shading, style: .init(lineWidth: 3))
                        }
                        if recorded {
                            var recording = drawing.recordingContext(size: CGSize(width: 24, height: 24))
                            draw(&recording)
                            recording.recording!.moveContents().draw(in: drawing)
                        } else { draw(&drawing) }
                        drawing.finish()
                        let done = expectation(description: "Ellipse stroke paint")
                        commands.addCompletedHandler { @Sendable _ in done.fulfill() }
                        XCTAssertNoThrow(try commands.commit())
                        wait(for: [done], timeout: 15)
                        let pixels = try readGraphicsRGBA8(drawing.backdrop, device: device, clampsRGBToAlpha: false)
                        XCTAssertTrue(pixels.contains { $0 != 0 })
                        if let expected { XCTAssertEqual(pixels, expected) }
                        else { expected = pixels }
                        if let directory = ProcessInfo.processInfo.environment["VUI_STROKE_SHAPE_PAINT_EXPORT"] {
                            let folder = URL(fileURLWithPath: directory)
                            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                            try Data(pixels).write(to: folder.appendingPathComponent("\(paint)-\(boxed)-\(recorded).rgba"))
                        }
                        withExtendedLifetime(drawing) {}
                    }
                }
            }
        }
    }

    @MainActor
    func testLineAndCircleStrokeCompleteBuffers() async throws {
        try await checkScenes(Array(50..<54) + Array(58..<62) + Array(140..<143))
    }

    @MainActor
    func testGradientPaintCoversTheWholeStroke() async throws {
        try await withDevice { device in
            for shape in 0..<6 {
                let solidScene = 42 + shape * 4
                let nativeSolid = try reference(solidScene)
                let nativePixels = pixels(nativeSolid)
                for recorded in [false, true] {
                    let solid = try render(solidScene, recorded: recorded, device: device)
                    let solidPixels = pixels(solid)
                    let coverage = solidPixels.map { $0 != [0, 136, 255, 255] }
                    for paint in 1...3 {
                        let scene = solidScene + paint
                        let expected = try reference(scene)
                        // Coverage is invariant across these opaque paints.
                        XCTAssertEqual(pixels(expected).map { $0 != [0, 136, 255, 255] },
                                       nativePixels.map { $0 != [0, 136, 255, 255] })
                        let actual = try render(scene, recorded: recorded, device: device)
                        XCTAssertEqual(pixels(actual).map { $0 != [0, 136, 255, 255] },
                                       coverage, "scene \(scene), recorded \(recorded)")
                        // Stroke edge tessellation is a separate open contract.
                        // Compare every shared opaque interior pixel to the full
                        // reference image, including ink beyond the centerline.
                        var checked = 0
                        for index in 0..<1024 where
                            nativePixels[index] == [255, 255, 255, 255] &&
                            solidPixels[index] == [255, 255, 255, 255] {
                            let start = index * 4
                            let maximum = zip(actual[start..<start + 4], expected[start..<start + 4])
                                .map { abs(Int($0) - Int($1)) }.max()!
                            XCTAssertLessThanOrEqual(maximum, 2,
                                "scene \(scene), pixel \(index), recorded \(recorded)")
                            checked += 1
                        }
                        XCTAssertGreaterThan(checked, 20)
                    }
                }
            }
        }
    }

    @MainActor
    func testAcuteMiterSurvivesPublicLayerBoundsSelection() async throws {
        try await withDevice { device in
            XCTAssertEqual(try reference(1), try reference(5))
            for recorded in [false, true] {
                let direct = try render(1, recorded: recorded, device: device)
                let layer = try render(5, recorded: recorded, device: device)
                XCTAssertTrue(pixels(direct).contains { $0 != [0, 136, 255, 255] })
                XCTAssertEqual(layer, direct, "recorded \(recorded)")
            }
        }
    }

    @MainActor
    func testTransparentLayerCommandsAndRetainedWhitePrefix() async throws {
        try await checkScenes(Array(16..<24) + Array(66..<82) + Array(108..<112))
    }

    @MainActor
    func testDestructiveLayerBlendsAndDisjointText() async throws {
        try await checkScenes(Array(82..<90) + [29, 32, 35, 38, 41])
    }

    @MainActor
    func testEmptyZeroOpacityAndNestedLayerSelection() async throws {
        try await checkScenes(Array(90..<108) + Array(112..<140))
    }

    private func pixels(_ buffer: [UInt8]) -> [[UInt8]] {
        stride(from: 0, to: buffer.count, by: 4).map { Array(buffer[$0..<$0 + 4]) }
    }

    private func reference(_ scene: Int) throws -> [UInt8] {
        let compressed = try XCTUnwrap(Data(base64Encoded: strokeLayerReferences[scene]))
        let output = OutputStream.toMemory()
        guard case .success = decompress(input: InputStream(data: compressed),
                                         output: output, algorithm: .zstd) else {
            XCTFail("Invalid reference")
            return []
        }
        let value = Array(try XCTUnwrap(
            output.property(forKey: .dataWrittenToMemoryStreamKey) as? Data))
        XCTAssertEqual(value.count, 4096)
        return value
    }

    @MainActor
    private func checkScenes(_ scenes: [Int]) async throws {
        try await withDevice { device in
            for scene in scenes {
                let expected = try reference(scene)
                var immediate: [UInt8] = []
                for recorded in [false, true] {
                    let actual = try render(scene, recorded: recorded, device: device)
                    let maximum = zip(actual, expected).map { abs(Int($0) - Int($1)) }.max()!
                    XCTAssertLessThanOrEqual(maximum, 2,
                        "scene \(scene), recorded \(recorded), maximum \(maximum)")
                    if recorded { XCTAssertEqual(actual, immediate, "scene \(scene), replay differs") }
                    else { immediate = actual }
                }
            }
        }
    }

    private func render(_ scene: Int, recorded: Bool,
                        device: GraphicsDeviceContext) throws -> [UInt8] {
        let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
        let size = CGSize(width: 32, height: 32)
        var context = try XCTUnwrap(GraphicsContext(
            sceneResources: SceneResources(), environment: .init(),
            viewport: CGRect(origin: .zero, size: size), contentOffset: .zero,
            contentScaleFactor: 1, resolution: size, commandBuffer: commands))
        retainedDeviceResources = context.deviceResources
        context.clear(with: .clear)
        if recorded {
            var recorder = context.recordingContext(size: size)
            strokeLayerScene(&recorder, scene: scene)
            recorder.recording!.moveContents().draw(in: context)
        } else {
            strokeLayerScene(&context, scene: scene)
        }
        context.finish()
        let done = expectation(description: "stroke layer readback")
        commands.addCompletedHandler { _ in done.fulfill() }
        XCTAssertNoThrow(try commands.commit())
        wait(for: [done], timeout: 10)
        let actual = try readGraphicsRGBA8(context.backdrop, device: device)
        if let directory = ProcessInfo.processInfo.environment["VUI_STROKE_LAYER_CAPTURE_DIRECTORY"] {
            let folder = URL(fileURLWithPath: directory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data(actual).write(to: folder.appendingPathComponent("vui-\(scene)-\(recorded).rgba"))
        }
        // Pipeline resources can be released only after the command completes.
        withExtendedLifetime(context.deviceResources) {}
        return actual
    }
}

func strokeLayerScene(_ context: inout GraphicsContext, scene: Int) {
    let plain = FillStyle(antialiased: false)
    context.fill(Path(CGRect(x: 0, y: 0, width: 32, height: 32)), with: .color(.blue), style: plain)
    if scene >= 140 {
        // A diameter-wide stroke fills its disk. Signed and zero extents
        // still define a circle center for a positive-width stroke.
        let rectangles = [CGRect(x: 8, y: 8, width: 16, height: 16),
                          CGRect(x: 8, y: 8, width: -16, height: -16),
                          CGRect(x: 12, y: 12, width: 0, height: 0)]
        context.stroke(Path(ellipseIn: rectangles[scene - 140]), with: .color(.white),
                       style: .init(lineWidth: scene == 140 ? 16 : 6, lineCap: .square))
        return
    }
    if scene >= 134 {
        context.blendMode = .copy
        context.drawLayer { layer in
            if scene == 139 {
                layer.fill(Path(CGRect(x: 4, y: 4, width: 8, height: 8)), with: .color(.white), style: plain)
            }
            layer.blendMode = [GraphicsContext.BlendMode.sourceIn, .sourceOut,
                .destinationIn, .destinationAtop, .clear, .clear][scene - 134]
            layer.opacity = scene < 138 ? 0 : 1
            layer.fill(Path(CGRect(x: 8, y: 8, width: 8, height: 8)), with: .color(.white), style: plain)
        }
        return
    }
    if scene >= 130 {
        context.blendMode = .copy
        context.drawLayer { layer in
            layer.opacity = 0
            if scene == 130 || scene == 132 { layer.blendMode = .copy }
            if scene == 131 { layer.blendMode = .clear }
            let fill: (inout GraphicsContext) -> Void = {
                $0.fill(Path(CGRect(x: 8, y: 8, width: 8, height: 8)), with: .color(.white), style: plain)
            }
            if scene == 132 { layer.drawLayer(content: fill) }
            else { fill(&layer) }
        }
        return
    }
    if scene >= 126 {
        context.blendMode = .copy
        context.drawLayer { layer in
            layer.opacity = [1e-8, 1e-6, 3e-8, 2e-8][scene - 126]
            layer.fill(Path(CGRect(x: 8, y: 8, width: 8, height: 8)), with: .color(.white), style: plain)
        }
        return
    }
    if scene >= 108 {
        let full = CGRect(x: 0, y: 0, width: 32, height: 24)
        context.blendMode = .copy
        context.fill(Path(CGRect(x: 0, y: 0, width: 32, height: 32)), with: .color(.clear), style: plain)
        context.blendMode = .normal
        context.fill(Path(full), with: .color(Color(.sRGB, red: 0, green: 1, blue: 0)), style: plain)
        context.clip(to: Path(full), style: plain)
        context.blendMode = (scene < 112 ? (scene - 108) / 2 : (scene - 112) / 7) == 0 ? .copy : .clear
        context.drawLayer { layer in
            if scene < 112 {
                layer.fill(Path(CGRect(x: 8, y: 4, width: 8, height: 8)),
                           with: .color(Color(.sRGB, red: 1, green: 0, blue: 0,
                                               opacity: scene % 2 == 0 ? 0.5 : 0)))
            } else {
                switch (scene - 112) % 7 {
                case 0: break
                case 1:
                    layer.opacity = 0
                    layer.fill(Path(full), with: .color(.red))
                case 2:
                    layer.stroke(Path(CGRect(x: 8, y: 4, width: 8, height: 8)), with: .color(.clear), lineWidth: 2)
                case 3:
                    layer.fill(Path(full), with: .linearGradient(Gradient(colors: [.clear, .clear]),
                        startPoint: .zero, endPoint: CGPoint(x: 32, y: 0)))
                case 4: layer.draw(Text("M").foregroundStyle(.clear), in: full)
                case 5:
                    layer.fill(Path(CGRect(x: 80, y: 4, width: 8, height: 8)), with: .color(.red))
                default:
                    layer.clip(to: Path())
                    layer.fill(Path(full), with: .color(.red))
                }
            }
        }
        return
    }
    if scene >= 98 {
        context.blendMode = .copy
        context.drawLayer { layer in
            let rect = CGRect(x: 8, y: 8, width: 8, height: 8)
            switch scene - 98 {
            case 0: layer.drawLayer { _ in }
            case 1:
                layer.drawLayer { inner in
                    inner.fill(Path(rect), with: .color(.clear), style: plain)
                }
            case 2:
                layer.drawLayer { inner in
                    inner.opacity = 0
                    inner.fill(Path(rect), with: .color(.white), style: plain)
                }
            case 3: layer.fill(Path(), with: .color(.clear), style: plain)
            case 4: layer.draw(Text(""), at: rect.origin, anchor: .topLeading)
            case 5: layer.stroke(Path(), with: .color(.clear), lineWidth: 2)
            case 6:
                layer.opacity = 0
                layer.addFilter(.brightness(0.01))
                layer.fill(Path(rect), with: .color(.white), style: plain)
            case 7:
                layer.addFilter(.brightness(0))
                layer.fill(Path(rect), with: .color(.clear), style: plain)
            case 8:
                layer.opacity = 0
                var matrix = ColorMatrix()
                matrix.a5 = 1
                layer.addFilter(.colorMatrix(matrix))
                layer.fill(Path(rect), with: .color(.white), style: plain)
            default:
                layer.blendMode = .copy
                layer.drawLayer { _ in }
            }
        }
        return
    }
    if scene >= 66 {
        let rect = CGRect(x: 8, y: 8, width: 8, height: 8)
        let drawTransparent: (inout GraphicsContext, Int) -> Void = { target, kind in
            switch kind {
            case 0: target.fill(Path(rect), with: .color(.clear), style: plain)
            case 1: target.fill(Path(rect), with: .color(.clear))
            case 2: target.fill(Path(ellipseIn: rect), with: .color(.clear), style: plain)
            case 3:
                target.fill(Path(roundedRect: rect, cornerRadius: 2), with: .color(.clear), style: plain)
            case 4:
                var triangle = Path()
                triangle.move(to: rect.origin)
                triangle.addLine(to: CGPoint(x: 16, y: 8))
                triangle.addLine(to: CGPoint(x: 12, y: 16))
                triangle.closeSubpath()
                target.fill(triangle, with: .color(.clear), style: plain)
            case 5: target.stroke(Path(rect), with: .color(.clear), lineWidth: 2)
            case 6:
                target.draw(Text("A").font(.system(size: 8)).foregroundStyle(Color.clear),
                            at: rect.origin, anchor: .topLeading)
            default:
                target.fill(Path(rect),
                            with: .linearGradient(Gradient(colors: [.clear, .clear]),
                                                  startPoint: rect.origin,
                                                  endPoint: CGPoint(x: 16, y: 16)),
                            style: plain)
            }
        }
        if scene < 82 {
            let index = scene - 66
            context.blendMode = .copy
            context.drawLayer { layer in
                if index >= 8 {
                    layer.fill(Path(CGRect(x: 4, y: 4, width: 8, height: 8)),
                               with: .color(.white), style: plain)
                }
                drawTransparent(&layer, index % 8)
            }
        } else if scene < 90 {
            let modes: [GraphicsContext.BlendMode] = [.normal, .copy, .sourceIn, .sourceAtop,
                .destinationOver, .destinationIn, .destinationAtop, .xor]
            context.blendMode = modes[scene - 82]
            context.drawLayer { drawTransparent(&$0, 0) }
        } else {
            context.blendMode = .copy
            context.drawLayer { layer in
                switch scene - 90 {
                case 0: break
                case 1:
                    layer.opacity = 0
                    layer.fill(Path(rect), with: .color(.white), style: plain)
                case 2:
                    layer.fill(Path(CGRect(x: 8, y: 8, width: 0, height: 8)), with: .color(.clear), style: plain)
                case 3:
                    layer.clip(to: Path(CGRect(x: 20, y: 20, width: 8, height: 8)), style: plain)
                    drawTransparent(&layer, 0)
                case 4: drawTransparent(&layer, 5)
                case 5: drawTransparent(&layer, 6)
                case 6:
                    layer.draw(Image(size: rect.size) { image in
                        image.fill(Path(CGRect(origin: .zero, size: rect.size)),
                                   with: .color(.clear), style: plain)
                    }, in: rect)
                default:
                    layer.opacity = 0.5
                    drawTransparent(&layer, 0)
                }
            }
        }
        return
    }
    if scene >= 42 {
        let shape = (scene - 42) / 4
        let paint = (scene - 42) % 4
        var path = Path()
        switch shape {
        case 0, 5: path = Path(CGRect(x: 8, y: 8, width: 16, height: 16))
        case 1:
            path.move(to: CGPoint(x: 8, y: 8))
            path.addLine(to: CGPoint(x: 24, y: 24))
        case 2:
            path.move(to: CGPoint(x: 8, y: 16))
            path.addLine(to: CGPoint(x: 24, y: 16))
        case 3:
            path.move(to: CGPoint(x: 4, y: 8))
            path.addLine(to: CGPoint(x: 18, y: 16))
            path.addLine(to: CGPoint(x: 4, y: 20))
        default: path = Path(ellipseIn: CGRect(x: 8, y: 8, width: 16, height: 16))
        }
        if shape == 5 {
            context.translateBy(x: 16, y: 16)
            context.rotate(by: .degrees(20))
            context.translateBy(x: -16, y: -16)
        }
        let shading: GraphicsContext.Shading
        let gradient = Gradient(colors: [.white, .red])
        switch paint {
        case 1: shading = .linearGradient(gradient, startPoint: .zero, endPoint: CGPoint(x: 32, y: 32))
        case 2: shading = .radialGradient(gradient, center: CGPoint(x: 16, y: 16), startRadius: 0, endRadius: 16)
        case 3: shading = .conicGradient(gradient, center: CGPoint(x: 16, y: 16))
        default: shading = .color(.white)
        }
        context.stroke(path, with: shading, style: StrokeStyle(lineWidth: 6, lineCap: .square, miterLimit: 10))
        return
    }
    if scene < 16 {
        let kind = scene / 4
        let mode = scene % 4
        var path = Path()
        path.move(to: CGPoint(x: 1, y: 9))
        path.addLine(to: CGPoint(x: 5, y: 11))
        path.addLine(to: CGPoint(x: 1, y: 11.5))
        func stroke(_ target: inout GraphicsContext) {
            target.clip(to: Path(CGRect(x: 8, y: 0, width: 16, height: 32)), style: plain)
            if mode == 1 { target.addFilter(.brightness(0)) }
            if mode == 2 { target.addFilter(.brightness(0.01)) }
            target.stroke(path, with: .color(.white), style: StrokeStyle(lineWidth: 2, miterLimit: 10))
        }
        if kind == 0 { stroke(&context) }
        if kind == 1 { context.drawLayer(content: stroke) }
        if kind == 2 {
            context.addFilter(.brightness(0))
            context.drawLayer(content: stroke)
        }
        if kind == 3 {
            context.addFilter(.blur(radius: 0.25))
            context.drawLayer(content: stroke)
        }
        return
    }
    if scene < 24 {
        context.blendMode = .copy
        let color: VUI.Color = (scene % 4 == 0 || scene % 4 == 1) ? .clear : .white
        let draw: (inout GraphicsContext) -> Void = { inner in
            if scene % 4 == 1 || scene % 4 == 3 { inner.opacity = 0 }
            inner.fill(Path(CGRect(x: 8, y: 8, width: 8, height: 8)), with: .color(color), style: plain)
        }
        if scene < 20 { context.drawLayer(content: draw) }
        else { draw(&context) }
        return
    }
    let index = scene - 24
    context.blendMode = .copy
    context.clip(to: Path(CGRect(x: 20, y: 20, width: 10, height: 10)), style: plain)
    switch index / 3 {
    case 0: context.addFilter(.brightness(0))
    case 1: context.addFilter(.brightness(0.01))
    case 2: context.addFilter(.blur(radius: 0.25))
    case 3: context.addFilter(.projectionTransform(ProjectionTransform(.identity)))
    case 4:
        var matrix = ColorMatrix()
        matrix.a5 = 1
        context.addFilter(.colorMatrix(matrix))
    default: break
    }
    let text = Text("A").font(.system(size: 4)).foregroundStyle(Color.white)
    if index % 3 == 0 { context.draw(text, at: CGPoint(x: 2, y: 2), anchor: .topLeading) }
    else if index % 3 == 1 { context.draw(text, in: CGRect(x: 2, y: 2, width: 8, height: 8)) }
    else {
        context.drawLayer { layer in
            layer.draw(text, at: CGPoint(x: 2, y: 2), anchor: .topLeading)
        }
    }
}

private final class StrokeLayerTestAppContext: AppContext {
    let graphicsDeviceContext: GraphicsDeviceContext?
    let audioDeviceContext: AudioDeviceContext? = nil
    let appWindowsController: AppWindowsController? = nil

    init(_ device: GraphicsDeviceContext) { graphicsDeviceContext = device }
    func resourceData(forURL: URL) -> (any DataProtocol)? { nil }
    func setResource(data: (any DataProtocol)?, forURL: URL) {}
}

private let strokeLayerReferences = [
    "KLUv/WAAD6UAADAAiP////8DBC69ALDZaBln5hIB",
    "KLUv/WAADzUBADAAiP//AIgKgJBD4+mB//+EWbXDSzvnLj4dByYFyZybwMv+qrsD",
    "KLUv/WAAD6UAADAAiP////8DBC69ALDZaBln5hIB",
    "KLUv/WAAD6UAADAAiP////8DBC69ALDZaBln5hIB",
    "KLUv/WAAD6UAADAAiP////8DBC69ALDZaBln5hIB",
    "KLUv/WAADzUBADAAiP//AIgKgJBD4+mB//+EWbXDSzvnLj4dByYFyZybwMv+qrsD",
    "KLUv/WAAD6UAADAAiP////8DBC69ALDZaBln5hIB",
    "KLUv/WAAD6UAADAAiP////8DBC69ALDZaBln5hIB",
    "KLUv/WAAD6UAADAAiP////8DBC69ALDZaBln5hIB",
    "KLUv/WAADzUBADAAiP//AIgKgJBD4+mB//+EWbXDSzvnLj4dByYFyZybwMv+qrsD",
    "KLUv/WAAD6UAADAAiP////8DBC69ALDZaBln5hIB",
    "KLUv/WAAD6UAADAAiP////8DBC69ALDZaBln5hIB",
    "KLUv/WAAD6UAADAAiP////8DBC69ALDZaBln5hIB",
    "KLUv/WAADzUBADAAiP//AIgKgJBD4+mB//+EWbXDSzvnLj4dByYFyZybwMv+qrsD",
    "KLUv/WAAD6UAADAAiP////8DBC69ALDZaBln5hIB",
    "KLUv/WAAD6UAADAAiP////8DBC69ALDZaBln5hIB",
    "KLUv/WAAD0UAAAgAAQD894EQ",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD60AABgA/wAFgJA+3cOP4YGpBkygycEPUA==",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD90AACAAiP//BgC8QQUdjAB+SDz4CuRgJgAN0MB/iQ==",
    "KLUv/WAAD90AACAAiP//BgC8QQUdjAB+SDz4CuRgJgAN0MB/iQ==",
    "KLUv/WAAD6UAACAAiP//BADdux++D14FQAQZ+C8R",
    "KLUv/WAAD90AACAAiP//BgC8QQUdjAB+SDz4CuRgJgAN0MB/iQ==",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAADzUBAFgAE64AbKofAIw6dA2gQD7g9R3hg4/CSyoQAMIUAACaAgOEqigB",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD8UAACAAiP//BQCsLShIZGA/6M+gAJRASfxLBA==",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD8UAACAAiP//BQCsLShIZGA/6M+gAJRASfxLBA==",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD8UAACAAiP//BQCsLShIZGA/6M+gAJRASfxLBA==",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD90AAEAAiP//AACI/wUALKAgkYH5wQEUBw9WEv8SAQ==",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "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",
    "KLUv/WAAD0UAAAgAAQD894EQ",
    "KLUv/WAAD0UAAAgAAQD894EQ",
    "KLUv/WAAD0UAAAgAAQD894EQ",
    "KLUv/WAAD0UAAAgAAQD894EQ",
    "KLUv/WAAD0UAAAgAAQD894EQ",
    "KLUv/WAAD0UAAAgAAQD894EQ",
    "KLUv/WAAD0UAAAgAAQD894EQ",
    "KLUv/WAAD0UAAAgAAQD894EQ",
    "KLUv/WAAD60AABgA/wAFgJA+7QEfwwNTDZhAk0EFUA==",
    "KLUv/WAAD60AABgA/wAFgJA+7QEfwwNTDZhAk0EFUA==",
    "KLUv/WAAD60AABgA/wAFgJA+7QEfwwNTDZhAk0EFUA==",
    "KLUv/WAAD60AABgA/wAFgJA+7QEfwwNTDZhAk0EFUA==",
    "KLUv/WAAD60AABgA/wAFgJA+7QEfwwNTDZhAk0EFUA==",
    "KLUv/WAAD60AABgA/wAFgJA+7QEfwwNTDZhAk0EFUA==",
    "KLUv/WAAD60AABgA/wAFgJA+7QEfwwNTDZhAk0EFUA==",
    "KLUv/WAAD60AABgA/wAFgJA+7QEfwwNTDZhAk0EFUA==",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD0UAAAgAAQD894EQ",
    "KLUv/WAAD0UAAAgAAQD894EQ",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD0UAAAgAAQD894EQ",
    "KLUv/WAAD0UAAAgAAQD894EQ",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD0UAAAgAAQD894EQ",
    "KLUv/WAAD0UAAAgAAQD894EQ",
    "KLUv/WAAD0UAAAgAAQD894EQ",
    "KLUv/WAAD0UAAAgAAQD894EQ",
    "KLUv/WAAD0UAAAgAAQD894EQ",
    "KLUv/WAAD0UAAAgAAQD894EQ",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD0UAAAgAAQD894EQ",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD0UAAAgAAQD894EQ",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD0UAAAgAAQD894EQ",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD0UAAAgAAQD894EQ",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD8UAADAAgAAAgAAFAN0BHwwPTAXjTtdliEMFrg==",
    "KLUv/WAAD0UAAAgAAQD894EQ",
    "KLUv/WAAD0UAAAgAAQD894EQ",
    "KLUv/WAAD0UAAAgAAQD894EQ",
    "KLUv/WAAD2UAABAA/wIA/EEF+JfvsA==",
    "KLUv/WAAD2UAABAA/wIA/EEF+JfvsA==",
    "KLUv/WAAD0UAAAgAAQD894EQ",
    "KLUv/WAAD0UAAAgAAQD894EQ",
    "KLUv/WAAD0UAAAgAAQD894EQ",
    "KLUv/WAAD0UAAAgAAQD894EQ",
    "KLUv/WAAD0UAAAgAAQD894EQ",
    "KLUv/WAAD2UAABAA/wIA/EEF+JfvsA==",
    "KLUv/WAAD2UAABAA/wIA/EEF+JfvsA==",
    "KLUv/WAAD0UAAAgAAQD894EQ",
    "KLUv/WAAD0UAAAgAAQD894EQ",
    "KLUv/WAAD0UAAAgAAQD894EQ",
    "KLUv/WAAD0UAAAgAAQD894EQ",
    "KLUv/WAAD0UAAAgAAQD894EQ",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD0UAAAgAAQD894EQ",
    "KLUv/WAAD0UAAAgAAQD894EQ",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD0UAAAgAAQD894EQ",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD0UAAAgAAQD894EQ",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD0UAAAgAAQD894EQ",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD0UAAAgAAQD894EQ",
    "KLUv/WAAD10AACAAiP//AQD5518i",
    "KLUv/WAAD90AACAA/wAAB6CwPnAtd+3xdVsNHcuBakwaBlWVAQ==",
    "KLUv/WAAD10CACgAiP///xmg8FkDYBSFZUkHt3/6kPagkyYPCpXkH1zTdjg9GIhU7wNLVf/8/6T2qWIAhTGVpnDcJnlA+s/ICfqLTNorTXVQBCBDCg==",
    "KLUv/WAADx0DAHAAiP//////////AIj//x6A8KUxN4YLqzoxSC8e9BsMUPHw0hk8TycDZpVwk3GwoO6kP0jp6oDU8Tn71fQwLcF5mH5CFEAGk2pgKHZoefj0eyPZSWrxae9h4splji9NNVRXBg==",
    "KLUv/WAADzUBACAAiP//C4Dg5QEhgP+E2fNfoN7XAKF2kEIjHhgKamwPCbwtwX9l",
]
