import Foundation
import XCTest
@testable import VVD
@testable import VUI

final class RBGlyphMaskRenderingTests: XCTestCase {
    private final class TestAppContext: AppContext {
        let graphicsDeviceContext: GraphicsDeviceContext?
        let audioDeviceContext: AudioDeviceContext? = nil
        var appWindowsController: AppWindowsController? { nil }
        init(_ device: GraphicsDeviceContext) { graphicsDeviceContext = device }
        func resourceData(forURL url: URL) -> (any DataProtocol)? { nil }
        func setResource(data: (any DataProtocol)?, forURL url: URL) {}
    }
    private struct Reference: Decodable {
        let scene: Int
        let side: Int
        let rgba: Data
        let planes: [Data]?
        let stencilMarks: Int?
        let colorGlobals: Data?
        let pathFlags: [UInt32]?

        func pixels() throws -> [UInt8] {
            let output = OutputStream.toMemory()
            guard case .success = decompress(input: InputStream(data: rgba), output: output, algorithm: .zstd),
                  let data = output.property(forKey: .dataWrittenToMemoryStreamKey) as? Data else {
                throw NSError(domain: "Glyph fixture", code: 1)
            }
            return Array(data)
        }
    }

    private struct GradientOperand: Decodable {
        let scene: Int
        let mask: [Int]
        let globals: Data
        let stopMask: [Int]
        let stops: Data
    }

    private var fontURL: URL {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { root.deleteLastPathComponent() }
        return root.appendingPathComponent("Sources/VUI/Resources/Fonts/NotoSans/NotoSans-VariableFont_wdth,wght.ttf")
    }

    private let viewport = CGRect(x: 0, y: 0, width: 64, height: 64)

    private func recording(_ list: RBDisplayList) -> GraphicsContext {
        GraphicsContext(recording: list, environment: .init(), inputs: .init(
            sceneResources: SceneResources(), viewport: viewport,
            contentScaleFactor: 1, resourceCommandQueue: nil))
    }

    private func draw(_ scene: Int, in context: inout GraphicsContext) {
        context.clipToLayer(opacity: scene & 2 != 0 ? 0.73 : 1,
                            options: scene & 1 != 0 ? .inverse : []) { mask in
            mask.opacity = 0.75
            let value = scene >= 44 ? "AAAA" : scene & 16 != 0 ? "A" : "Clip"
            let text = Text(value).font(.file(fontURL, size: 23))
                .kerning(scene >= 44 ? -14.697 : 0).foregroundColor(.red.opacity(0.6))
            mask.draw(text, at: CGPoint(x: 2.25, y: 12.5), anchor: .topLeading)
        }
        context.fill(Path(viewport), with: .color(.blue), style: .init(antialiased: false))
    }

    private func source(_ scene: Int) -> RBMovedDisplayListContents {
        let list = RBDisplayList(viewport: viewport)
        var context = recording(list)
        context.clip(to: Path(viewport), style: .init(antialiased: false))
        if scene & 4 != 0 {
            context.concatenate(.init(a: 0.875, b: 0.125, c: -0.125, d: 1, tx: 2.5, ty: -1.25))
        }
        if scene & 8 != 0 {
            let child = RBDisplayList(viewport: viewport)
            var recorded = recording(child)
            draw(scene, in: &recorded)
            child.moveContents().draw(in: context)
        } else {
            draw(scene, in: &context)
        }
        let source = list.moveContents()
        let receiver = RBDisplayList(viewport: viewport)
        receiver.builder.setProfile(.init(rawValue: 2))
        source.draw(in: recording(receiver))
        return receiver.moveContents()
    }

    private func drawCompound(_ scene: Int, in context: inout GraphicsContext) {
        let kind = scene & 3
        func glyph(_ target: inout GraphicsContext, second: Bool, inverse: Bool) {
            target.clipToLayer(opacity: second ? 0.61 : 0.73, options: inverse ? .inverse : []) { mask in
                mask.opacity = 0.75
                mask.draw(Text("Clip").font(.file(fontURL, size: 23)).foregroundColor(.red.opacity(0.6)),
                          at: second ? CGPoint(x: 8.75, y: 14.25) : CGPoint(x: 2.25, y: 12.5),
                          anchor: .topLeading)
            }
        }
        func primitive(_ target: inout GraphicsContext, inverse: Bool) {
            target.clip(to: Path(ellipseIn: CGRect(x: 8.5, y: 17.25, width: 29, height: 26)),
                        options: inverse ? .inverse : [])
        }
        if kind == 1 { primitive(&context, inverse: scene & 4 != 0) }
        else { glyph(&context, second: false, inverse: scene & 4 != 0) }
        if kind == 3 {
            context.fill(Path(viewport), with: .color(.green), style: .init(antialiased: false))
        }
        if kind == 2 { primitive(&context, inverse: scene & 8 != 0) }
        else { glyph(&context, second: true, inverse: scene & 8 != 0) }
        context.fill(Path(viewport), with: .color(.blue), style: .init(antialiased: false))
    }

    private func compoundSource(_ scene: Int) -> RBMovedDisplayListContents {
        let list = RBDisplayList(viewport: viewport)
        var context = recording(list)
        context.clip(to: Path(viewport), style: .init(antialiased: false))
        if scene & 16 != 0 {
            context.concatenate(.init(a: 0.875, b: 0.125, c: -0.125, d: 1, tx: 2.5, ty: -1.25))
        }
        if scene & 32 != 0 {
            let child = RBDisplayList(viewport: viewport)
            var recorded = recording(child)
            drawCompound(scene, in: &recorded)
            child.moveContents().draw(in: context)
        } else {
            drawCompound(scene, in: &context)
        }
        let receiver = RBDisplayList(viewport: viewport)
        receiver.builder.setProfile(.init(rawValue: 2))
        list.moveContents().draw(in: recording(receiver))
        return receiver.moveContents()
    }

    private func drawConsumer(_ scene: Int, in context: inout GraphicsContext) {
        context.clipToLayer(opacity: 0.73, options: scene & 1 != 0 ? .inverse : []) { mask in
            mask.opacity = 0.75
            mask.draw(Text("Clip").font(.file(fontURL, size: 23)).foregroundColor(.red.opacity(0.6)),
                      at: CGPoint(x: 2.25, y: 12.5), anchor: .topLeading)
        }
        let path = Path(viewport)
        switch scene >> 3 {
        case 1: context.blendMode = .multiply
        case 2: context.blendMode = .screen
        case 3: context.blendMode = .difference
        case 4: context.blendMode = .copy
        default: break
        }
        switch scene >> 3 {
        case 5:
            context.stroke(Path(CGRect(x: 7.25, y: 19.5, width: 35, height: 19)),
                           with: .color(.blue), lineWidth: 5.5)
        case 6:
            context.fill(path, with: .linearGradient(Gradient(colors: [.red, .blue]),
                startPoint: CGPoint(x: 0, y: 0), endPoint: CGPoint(x: 64, y: 64)),
                style: .init(antialiased: false))
        case 7:
            context.draw(Text("Ink").font(.file(fontURL, size: 21)).foregroundColor(.blue.opacity(0.8)),
                         at: CGPoint(x: 4, y: 14), anchor: .topLeading)
        default:
            context.fill(path, with: .color(.blue), style: .init(antialiased: false))
        }
    }

    @MainActor
    func testImmediateAndRecordedPublicGlyphMasksPreserveCompletePixels() async throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "glyph_mask_compound", withExtension: "json"))
        let references = try JSONDecoder().decode([Reference].self, from: Data(contentsOf: url))
        try await withGraphicsTestDeviceContext { device in
            let previous = appContext
            appContext = TestAppContext(device)
            defer { appContext = previous }
            let queue = try XCTUnwrap(device.renderQueue())
            var captures: [Int: [UInt8]] = [:]
            for reference in references {
                let scene = reference.scene
                let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(queue.makeCommandBuffer()))
                commands.captureVertices = true
                let targets = try XCTUnwrap(RenderTargetSet(device: queue.device, width: 64, height: 64,
                                                          colorFormat: .rgba8Unorm))
                var target = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                    viewport: viewport, contentOffset: .zero, contentScaleFactor: 1,
                    renderTargets: targets, commandBuffer: commands))
                target.clear(with: .clear)
                target.clip(to: Path(viewport), style: .init(antialiased: false))
                if scene & 16 != 0 {
                    target.concatenate(.init(a: 0.875, b: 0.125, c: -0.125, d: 1, tx: 2.5, ty: -1.25))
                }
                if scene & 32 != 0 {
                    let child = RBDisplayList(viewport: viewport)
                    var recorded = recording(child)
                    drawCompound(scene, in: &recorded)
                    child.moveContents().draw(in: target)
                } else {
                    drawCompound(scene, in: &target)
                }
                target.finish()
                let done = expectation(description: "Public compound mask completion")
                commands.addCompletedHandler { _ in done.fulfill() }
                XCTAssertNoThrow(try commands.commit())
                wait(for: [done], timeout: 10)
                let staging = try XCTUnwrap(device.makeCPUAccessible(texture: target.backdrop))
                let actual = Array(UnsafeRawBufferPointer(start: try XCTUnwrap(staging.contents()), count: 64 * 64 * 4))
                let expected = try reference.pixels()
                let maximum = zip(actual, expected).map { abs(Int($0) - Int($1)) }.max()!
                XCTAssertEqual(actual.count, expected.count)
                XCTAssertLessThanOrEqual(maximum, 2, "scene=\(scene)")
                if scene >= 32 { XCTAssertEqual(actual, captures[scene - 32], "replay scene=\(scene)") }
                captures[scene] = actual
                let planes = commands.encoders.flatMap(\.drawFragmentConstantUpdates).compactMap { $0 }.filter {
                    $0.count == 44 && $0[28..<36] == Data([255, 255, 255, 127, 4, 0, 0, 0])
                }
                print("GLYPH_PUBLIC_RENDER scene=\(scene) max=\(maximum) passes=\(commands.descriptors.count) planes=\(planes.count)")
                if let folder = ProcessInfo.processInfo.environment["VUI_GLYPH_PUBLIC_EXPORT"] {
                    let output = URL(fileURLWithPath: folder)
                    try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
                    try Data(actual).write(to: output.appendingPathComponent("\(scene).rgba"))
                }
            }
        }
    }

    @MainActor
    func testGlyphMaskPaintConsumersPreserveCompletePixels() async throws {
        try await checkGlyphMaskConsumers(text: false)
    }

    @MainActor
    func testOrdinaryGlyphColorConsumersPreserveCompletePixels() async throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "glyph_color", withExtension: "json"))
        let references = try JSONDecoder().decode([Reference].self, from: Data(contentsOf: url))
        XCTAssertEqual(references.count, 96)
        try await withGraphicsTestDeviceContext { device in
            let previous = appContext
            appContext = TestAppContext(device)
            defer { appContext = previous }
            let queue = try XCTUnwrap(device.renderQueue())
            var captures: [Int: Data] = [:]
            for reference in references {
                let scene = reference.scene
                let seed = scene / 3
                let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(queue.makeCommandBuffer()))
                commands.captureVertices = true
                let targets = try XCTUnwrap(RenderTargetSet(device: queue.device, width: 64, height: 64,
                                                          colorFormat: .rgba8Unorm))
                var target = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                    viewport: viewport, contentOffset: .zero, contentScaleFactor: 1,
                    renderTargets: targets, commandBuffer: commands))
                target.clear(with: .clear)
                target.clip(to: Path(viewport), style: .init(antialiased: false))
                if seed & 4 != 0 {
                    target.concatenate(.init(a: 0.875, b: 0.125, c: -0.125, d: 1, tx: 2.5, ty: -1.25))
                }
                func draw(_ context: inout GraphicsContext) {
                    if seed & 16 != 0 {
                        context.fill(Path(viewport), with: .color(.green.opacity(0.4)),
                                     style: .init(antialiased: false))
                    }
                    if scene % 3 != 0 {
                        context.clipToLayer(opacity: 0.73, options: scene % 3 == 2 ? .inverse : []) { mask in
                            mask.opacity = 0.75
                            mask.draw(Text("Clip").font(.file(fontURL, size: 23)).foregroundColor(.red.opacity(0.6)),
                                      at: CGPoint(x: 2.25, y: 12.5), anchor: .topLeading)
                        }
                    }
                    context.draw(Text(seed & 1 == 0 ? "I" : "Ink").font(.file(fontURL, size: 21))
                        .foregroundColor(.blue.opacity(seed & 2 == 0 ? 1 : 0.8)),
                        at: CGPoint(x: 4, y: 14), anchor: .topLeading)
                }
                if seed & 8 != 0 {
                    let child = RBDisplayList(viewport: viewport)
                    var recorded = recording(child)
                    draw(&recorded)
                    child.moveContents().draw(in: target)
                } else {
                    draw(&target)
                }
                target.finish()
                let constants = try XCTUnwrap(commands.encoders.flatMap(\.drawFragmentConstantUpdates)
                    .compactMap { $0 }.last)
                let globals = try XCTUnwrap(reference.colorGlobals)
                XCTAssertEqual(constants.count, globals.count + 4, "Color transport scene=\(scene)")
                XCTAssertEqual(constants.prefix(24), globals.prefix(24), "Color geometry scene=\(scene)")
                XCTAssertEqual(constants[28..<globals.count], globals[28...], "Color paint scene=\(scene)")
                // Immediate commands have separate receiving passes. Recorded
                // backdrop + text share a pass and therefore use depth two.
                let depth = constants.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 24, as: Float.self) }
                XCTAssertEqual(depth, seed & 24 == 24 ? 2 : 1, "Color pass depth scene=\(scene)")
                XCTAssertEqual(constants.suffix(4), Data([scene % 3 == 0 ? 0 : 1, 0, 0, 0]),
                               "Color mask flag scene=\(scene)")
                let done = expectation(description: "Glyph Color completion")
                commands.addCompletedHandler { _ in done.fulfill() }
                XCTAssertNoThrow(try commands.commit())
                wait(for: [done], timeout: 10)
                let staging = try XCTUnwrap(device.makeCPUAccessible(texture: target.backdrop))
                let actual = Array(UnsafeRawBufferPointer(start: try XCTUnwrap(staging.contents()), count: 64 * 64 * 4))
                let expected = try reference.pixels()
                let maximum = zip(actual, expected).map { abs(Int($0) - Int($1)) }.max()!
                XCTAssertEqual(actual.count, expected.count)
                XCTAssertLessThanOrEqual(maximum, 2, "scene=\(scene)")
                if seed & 8 != 0 {
                    XCTAssertEqual(Data(actual), captures[(seed & ~8) * 3 + scene % 3], "replay scene=\(scene)")
                }
                captures[scene] = Data(actual)
                print("GLYPH_COLOR_RENDER scene=\(scene) max=\(maximum) passes=\(commands.descriptors.count)")
                if let folder = ProcessInfo.processInfo.environment["VUI_GLYPH_COLOR_EXPORT"] {
                    let output = URL(fileURLWithPath: folder)
                    try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
                    try Data(actual).write(to: output.appendingPathComponent("\(scene).rgba"))
                    try constants.write(to: output.appendingPathComponent("\(scene).globals"))
                }
            }
        }
    }

    @MainActor
    func testShapeClippedGlyphColorPreservesCompletePixels() async throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "glyph_color_shape_clip", withExtension: "json"))
        let references = try JSONDecoder().decode([Reference].self, from: Data(contentsOf: url))
        XCTAssertEqual(references.count, 192)
        try await withGraphicsTestDeviceContext { device in
            let previous = appContext
            appContext = TestAppContext(device)
            defer { appContext = previous }
            let queue = try XCTUnwrap(device.renderQueue())
            var captures: [Int: Data] = [:]
            for reference in references {
                let scene = reference.scene
                let seed = scene / 6
                let kind = scene % 6
                let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(queue.makeCommandBuffer()))
                commands.captureVertices = true
                let targets = try XCTUnwrap(RenderTargetSet(device: queue.device, width: 64, height: 64,
                                                          colorFormat: .rgba8Unorm))
                var target = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                    viewport: viewport, contentOffset: .zero, contentScaleFactor: 1,
                    renderTargets: targets, commandBuffer: commands))
                target.clear(with: .clear)
                target.clip(to: Path(viewport), style: .init(antialiased: false))
                if seed & 4 != 0 {
                    target.concatenate(.init(a: 0.875, b: 0.125, c: -0.125, d: 1, tx: 2.5, ty: -1.25))
                }
                func draw(_ context: inout GraphicsContext) {
                    if kind != 0 {
                        let rectangle = kind < 3 ? CGRect(x: 5, y: 25, width: 23, height: 11)
                            : CGRect(x: 5.25, y: 25.25, width: 23.5, height: 10.5)
                        var path = Path()
                        if kind == 5 {
                            path = Path(ellipseIn: rectangle)
                        } else if kind == 1 || kind == 3 {
                            path = Path(rectangle)
                        } else {
                            path.move(to: CGPoint(x: rectangle.minX, y: rectangle.minY))
                            path.addLine(to: CGPoint(x: rectangle.maxX, y: rectangle.minY))
                            path.addLine(to: CGPoint(x: rectangle.maxX, y: rectangle.maxY))
                            path.addLine(to: CGPoint(x: rectangle.minX, y: rectangle.maxY))
                            path.closeSubpath()
                        }
                        context.clip(to: path, options: seed & 16 != 0 ? .inverse : [])
                    }
                    context.draw(Text(seed & 1 == 0 ? "I" : "Ink").font(.file(fontURL, size: 21))
                        .foregroundColor(.blue.opacity(seed & 2 == 0 ? 1 : 0.8)),
                        at: CGPoint(x: 4, y: 14), anchor: .topLeading)
                }
                if seed & 8 != 0 {
                    let child = RBDisplayList(viewport: viewport)
                    var recorded = recording(child)
                    draw(&recorded)
                    child.moveContents().draw(in: target)
                } else {
                    draw(&target)
                }
                target.finish()
                let payloads = commands.encoders.flatMap(\.drawFragmentConstantUpdates).compactMap { $0 }
                let constants = try XCTUnwrap(payloads.last)
                let globals = try XCTUnwrap(reference.colorGlobals)
                XCTAssertEqual(constants.count, globals.count + 4, "Color payload scene=\(scene)")
                XCTAssertEqual(constants.prefix(globals.count), globals, "Color globals scene=\(scene)")
                let masked = kind != 0 && !(kind == 1 && seed & 20 == 0)
                XCTAssertEqual(constants.suffix(4), Data([masked ? 1 : 0, 0, 0, 0]), "Color mask scene=\(scene)")
                var pathConstants: Data?
                if let plane = reference.planes?.first {
                    pathConstants = try XCTUnwrap(payloads.first { $0.count == plane.count + 4 })
                    XCTAssertEqual(pathConstants!.prefix(38), plane.prefix(38), "Path globals scene=\(scene)")
                    XCTAssertEqual(pathConstants!.suffix(4), Data([seed & 16 != 0 ? 1 : 0, 0, 0, 0]),
                                   "Path flags scene=\(scene)")
                }
                let done = expectation(description: "Shape clipped Glyph Color completion")
                commands.addCompletedHandler { _ in done.fulfill() }
                XCTAssertNoThrow(try commands.commit())
                wait(for: [done], timeout: 10)
                let staging = try XCTUnwrap(device.makeCPUAccessible(texture: target.backdrop))
                let actual = Array(UnsafeRawBufferPointer(start: try XCTUnwrap(staging.contents()), count: 64 * 64 * 4))
                let expected = try reference.pixels()
                let maximum = zip(actual, expected).map { abs(Int($0) - Int($1)) }.max()!
                XCTAssertEqual(actual.count, expected.count)
                XCTAssertLessThanOrEqual(maximum, 2, "scene=\(scene)")
                if seed & 8 != 0 {
                    XCTAssertEqual(Data(actual), captures[(seed & ~8) * 6 + kind], "replay scene=\(scene)")
                }
                captures[scene] = Data(actual)
                print("GLYPH_SHAPE_CLIP_RENDER scene=\(scene) max=\(maximum) passes=\(commands.descriptors.count)")
                if let folder = ProcessInfo.processInfo.environment["VUI_GLYPH_SHAPE_CLIP_EXPORT"] {
                    let output = URL(fileURLWithPath: folder)
                    try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
                    try Data(actual).write(to: output.appendingPathComponent("\(scene).rgba"))
                    try constants.write(to: output.appendingPathComponent("\(scene).globals"))
                    try pathConstants?.write(to: output.appendingPathComponent("\(scene).path"))
                }
            }
        }
    }

    private func glyphClipPath(_ secondary: Bool = false) -> Path {
        var path = Path()
        func contour(_ points: [CGPoint]) {
            path.move(to: points[0])
            for point in points.dropFirst() { path.addLine(to: point) }
            path.closeSubpath()
        }
        if secondary {
            contour([.init(x: 8.25, y: 19.5), .init(x: 33.5, y: 23.75),
                     .init(x: 29.5, y: 41.25), .init(x: 6.5, y: 37.25)])
        } else {
            contour([.init(x: 5.25, y: 24.25), .init(x: 29.75, y: 24.25),
                     .init(x: 29.75, y: 38.75), .init(x: 5.25, y: 38.75)])
            contour([.init(x: 10.25, y: 27.75), .init(x: 18.75, y: 27.75),
                     .init(x: 18.75, y: 34.25), .init(x: 10.25, y: 34.25)])
        }
        return path
    }

    private func drawGlyphShapeModes(_ scene: Int, context: inout GraphicsContext) {
        let profile = scene % 4
        let seed = scene / 4
        let style = FillStyle(eoFill: profile & 1 != 0, antialiased: profile & 2 == 0)
        let chain = (seed >> 1) & 3
        if chain == 3 { context.clip(to: glyphClipPath(true), style: style) }
        let options: GraphicsContext.ClipOptions = seed & 16 != 0 ? .inverse : []
        if seed & 1 != 0 {
            context.clipToLayer(opacity: 0.73, options: options) { mask in
                mask.opacity = 0.75
                mask.fill(glyphClipPath(), with: .color(.red.opacity(0.6)), style: style)
            }
        } else {
            context.clip(to: glyphClipPath(), style: style, options: options)
        }
        if chain == 1 || chain == 2 {
            context.clip(to: glyphClipPath(true), style: style,
                         options: chain == 2 ? .inverse : [])
        }
        context.draw(Text("Ink").font(.file(fontURL, size: 21)).foregroundColor(.blue.opacity(0.8)),
                     at: CGPoint(x: 4, y: 14), anchor: .topLeading)
    }


    @MainActor
    func testPathClipModesAlphaAndIntersectionsPreserveCompleteGlyphPixels() async throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "glyph_shape_modes", withExtension: "json"))
        let references = try JSONDecoder().decode([Reference].self, from: Data(contentsOf: url))
        XCTAssertEqual(references.count, 256)
        try await withGraphicsTestDeviceContext { device in
            let previous = appContext
            appContext = TestAppContext(device)
            defer { appContext = previous }
            let queue = try XCTUnwrap(device.renderQueue())
            var captures: [Int: Data] = [:]
            for reference in references {
                let scene = reference.scene
                let seed = scene / 4
                let side = reference.side
                let bounds = CGRect(x: 0, y: 0, width: side, height: side)
                let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(queue.makeCommandBuffer()))
                commands.captureVertices = true
                let targets = try XCTUnwrap(RenderTargetSet(device: queue.device, width: side, height: side,
                                                          colorFormat: .rgba8Unorm))
                var target = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                    viewport: bounds, contentOffset: .zero, contentScaleFactor: 1,
                    renderTargets: targets, commandBuffer: commands))
                target.clear(with: .clear)
                target.clip(to: Path(bounds), style: .init(antialiased: false))
                if seed & 8 != 0 { target.scaleBy(x: 6, y: 6) }
                if seed & 32 != 0 {
                    let child = RBDisplayList(viewport: bounds)
                    var recorded = GraphicsContext(recording: child, environment: .init(), inputs: .init(
                        sceneResources: SceneResources(), viewport: bounds,
                        contentScaleFactor: 1, resourceCommandQueue: nil))
                    drawGlyphShapeModes(scene, context: &recorded)
                    child.moveContents().draw(in: target)
                } else {
                    drawGlyphShapeModes(scene, context: &target)
                }
                target.finish()
                let payloads = commands.encoders.flatMap(\.drawFragmentConstantUpdates).compactMap { $0 }
                if let color = reference.colorGlobals {
                    XCTAssertEqual(payloads.last, color + Data([1, 0, 0, 0]), "Color scene=\(scene)")
                }
                if let planes = reference.planes, let flags = reference.pathFlags {
                    // Immediate layer masks may have an earlier Color paint
                    // payload of the same size. Select the coverage flag transport.
                    let paths = payloads.filter {
                        $0.count == 44 && $0[40] <= 7 && $0[41..<44] == Data([0, 0, 0])
                    }
                    XCTAssertEqual(paths.count, planes.count, "Path count scene=\(scene)")
                    for (index, pair) in zip(paths, planes).enumerated() {
                        XCTAssertEqual(pair.0.prefix(38), pair.1.prefix(38), "Path scene=\(scene) index=\(index)")
                        XCTAssertEqual(pair.0.suffix(4), Data([UInt8(flags[index]), 0, 0, 0]),
                                       "Path flags scene=\(scene) index=\(index)")
                    }
                }
                let done = expectation(description: "Glyph Path clip modes completion")
                commands.addCompletedHandler { _ in done.fulfill() }
                XCTAssertNoThrow(try commands.commit())
                wait(for: [done], timeout: 10)
                let staging = try XCTUnwrap(device.makeCPUAccessible(texture: target.backdrop))
                let actual = Array(UnsafeRawBufferPointer(start: try XCTUnwrap(staging.contents()), count: side * side * 4))
                let expected = try reference.pixels()
                let maximum = zip(actual, expected).map { abs(Int($0) - Int($1)) }.max()!
                XCTAssertEqual(actual.count, expected.count)
                XCTAssertLessThanOrEqual(maximum, 2, "scene=\(scene)")
                if seed & 32 != 0 {
                    XCTAssertEqual(Data(actual), captures[scene & ~128], "replay scene=\(scene)")
                }
                captures[scene] = Data(actual)
                print("GLYPH_SHAPE_MODES_RENDER scene=\(scene) max=\(maximum) passes=\(commands.descriptors.count)")
                if let folder = ProcessInfo.processInfo.environment["VUI_GLYPH_SHAPE_MODES_EXPORT"] {
                    let output = URL(fileURLWithPath: folder)
                    try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
                    try Data(actual).write(to: output.appendingPathComponent("\(scene).rgba"))
                    try JSONEncoder().encode(payloads).write(to: output.appendingPathComponent("\(scene).payloads.json"))
                }
            }
        }
    }

    @MainActor
    func testGlyphMaskTextConsumersPreserveCompletePixels() async throws {
        try await checkGlyphMaskConsumers(text: true)
    }

    @MainActor
    private func checkGlyphMaskConsumers(text: Bool) async throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "glyph_mask_consumers", withExtension: "json"))
        let references = try JSONDecoder().decode([Reference].self, from: Data(contentsOf: url))
        XCTAssertEqual(references.count, 64)
        try await withGraphicsTestDeviceContext { device in
            let previous = appContext
            appContext = TestAppContext(device)
            defer { appContext = previous }
            let queue = try XCTUnwrap(device.renderQueue())
            var captures: [Int: [UInt8]] = [:]
            for reference in references where (reference.scene >> 3 == 7) == text {
                let scene = reference.scene
                let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(queue.makeCommandBuffer()))
                commands.captureVertices = true
                let targets = try XCTUnwrap(RenderTargetSet(device: queue.device, width: 64, height: 64,
                                                          colorFormat: .rgba8Unorm))
                var target = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                    viewport: viewport, contentOffset: .zero, contentScaleFactor: 1,
                    renderTargets: targets, commandBuffer: commands))
                target.clear(with: .clear)
                target.clip(to: Path(viewport), style: .init(antialiased: false))
                if scene & 2 != 0 {
                    target.concatenate(.init(a: 0.875, b: 0.125, c: -0.125, d: 1, tx: 2.5, ty: -1.25))
                }
                if scene & 4 != 0 {
                    let child = RBDisplayList(viewport: viewport)
                    var recorded = recording(child)
                    drawConsumer(scene, in: &recorded)
                    child.moveContents().draw(in: target)
                } else {
                    drawConsumer(scene, in: &target)
                }
                target.finish()
                let done = expectation(description: "Glyph mask consumer completion")
                commands.addCompletedHandler { _ in done.fulfill() }
                XCTAssertNoThrow(try commands.commit())
                wait(for: [done], timeout: 10)
                let staging = try XCTUnwrap(device.makeCPUAccessible(texture: target.backdrop))
                let actual = Array(UnsafeRawBufferPointer(start: try XCTUnwrap(staging.contents()), count: 64 * 64 * 4))
                let expected = try reference.pixels()
                let maximum = zip(actual, expected).map { abs(Int($0) - Int($1)) }.max()!
                XCTAssertEqual(actual.count, expected.count)
                XCTAssertLessThanOrEqual(maximum, 2, "scene=\(scene)")
                if scene & 4 != 0 && scene >> 3 != 5 {
                    XCTAssertEqual(Data(actual), captures[scene & ~4].map { Data($0) }, "replay scene=\(scene)")
                }
                captures[scene] = actual
                let planes = commands.encoders.flatMap(\.drawFragmentConstantUpdates).compactMap { $0 }.filter {
                    $0.count == 44 && $0[28..<36] == Data([255, 255, 255, 127, 4, 0, 0, 0])
                }
                XCTAssertFalse(planes.isEmpty, "Glyph Clip renderer scene=\(scene)")
                if scene == 41 {
                    XCTAssertTrue(commands.encoders.flatMap(\.drawScissors).contains {
                        $0.x == 4 && $0.y == 16 && $0.width == 41 && $0.height == 26
                    }, "The inverse rectangle stroke must retain its receiving bounds")
                }
                print("GLYPH_CONSUMER_RENDER scene=\(scene) max=\(maximum) passes=\(commands.descriptors.count) planes=\(planes.count)")
                if let folder = ProcessInfo.processInfo.environment["VUI_GLYPH_CONSUMER_EXPORT"] {
                    let output = URL(fileURLWithPath: folder)
                    try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
                    try Data(actual).write(to: output.appendingPathComponent("\(scene).rgba"))
                }
            }
        }
    }

    @MainActor
    func testCompoundGlyphMasksPreserveCompletePixels() async throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "glyph_mask_compound", withExtension: "json"))
        let references = try JSONDecoder().decode([Reference].self, from: Data(contentsOf: url))
        XCTAssertEqual(references.count, 64)
        try await withGraphicsTestDeviceContext { device in
            let previous = appContext
            appContext = TestAppContext(device)
            defer { appContext = previous }
            let queue = try XCTUnwrap(device.renderQueue())
            var captures: [Int: [UInt8]] = [:]
            for reference in references {
                let scene = reference.scene
                let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(queue.makeCommandBuffer()))
                commands.captureVertices = true
                let targets = try XCTUnwrap(RenderTargetSet(device: queue.device, width: 64, height: 64,
                                                          colorFormat: .rgba8Unorm))
                let context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                    viewport: viewport, contentOffset: .zero, contentScaleFactor: 1,
                    renderTargets: targets, commandBuffer: commands))
                context.clear(with: .clear)
                context.finish()
                let owner = compoundSource(scene)
                let layer = try XCTUnwrap(owner.rootLayer)
                var glyphClips = 0
                for item in layer.items {
                    var node = item.clip
                    while let current = node {
                        if let clip = current.clip as? RBDisplayList.GenericClip<RBCoverage.Glyphs> {
                            glyphClips += 1
                            XCTAssertTrue(clip.canRenderCoverage(), "scene=\(scene)")
                        }
                        node = current.next
                    }
                }
                XCTAssertGreaterThan(glyphClips, 0, "scene=\(scene)")
                let params = RBRenderParams(frame: context.drawingBackend.renderFrame, commandBuffer: commands,
                    deviceResources: context.deviceResources, uploadBufferArena: context.uploadBufferArena,
                    format: .rgba8Unorm, size: SIMD2(64, 64))
                XCTAssertEqual(RBDisplayList.render(.init(layer: layer,
                    options: .init(transform: .identity, pixels: .identity, opacity: 1, viewport: viewport),
                    bounds: RBBounds(RBRect(viewport)), origin: .zero, initialState: .clear),
                    params: params, textureFactory: { targets.backdrop }), .rendered, "scene=\(scene)")
                let encoders = commands.encoders
                let planes = encoders.flatMap(\.drawFragmentConstantUpdates).compactMap { value -> Data? in
                    guard let value, value.count == 44,
                          value[28..<36] == Data([255, 255, 255, 127, 4, 0, 0, 0]) else { return nil }
                    return Data(value.prefix(40))
                }
                XCTAssertEqual(planes, reference.planes, "coverage planes scene=\(scene)")
                let markingStates = try Set([RBDepthState.none, .read].map { depth in
                    ObjectIdentifier(try XCTUnwrap(context.deviceResources.depthStencilState(
                        depth: depth, stencil: .pathMark)) as AnyObject)
                })
                let inactiveStates = try Set([RBDepthState.none, .read, .write].map { depth in
                    ObjectIdentifier(try XCTUnwrap(context.deviceResources.depthStencilState(
                        depth: depth, stencil: .none)) as AnyObject)
                })
                var markingDraws = 0
                var inactiveReferences = 0
                for encoder in encoders {
                    XCTAssertEqual(encoder.drawStencilReferences.count, encoder.drawDepthStencilStates.count)
                    for (value, state) in zip(encoder.drawStencilReferences, encoder.drawDepthStencilStates)
                        where value == 1 {
                        let state = try XCTUnwrap(state)
                        if markingStates.contains(state) {
                            markingDraws += 1
                        } else {
                            // Reference values persist when a draw disables stencil testing.
                            XCTAssertTrue(inactiveStates.contains(state), "stencil state scene=\(scene)")
                            inactiveReferences += 1
                        }
                    }
                }
                XCTAssertEqual(markingDraws, reference.stencilMarks, "stencil marks scene=\(scene)")
                print("GLYPH_COMPOUND_STENCIL scene=\(scene) marks=\(markingDraws) inactiveReferences=\(inactiveReferences)")
                let done = expectation(description: "Compound mask completion")
                commands.addCompletedHandler { _ in done.fulfill() }
                XCTAssertNoThrow(try commands.commit())
                wait(for: [done], timeout: 10)
                let staging = try XCTUnwrap(device.makeCPUAccessible(texture: targets.backdrop))
                let actual = Array(UnsafeRawBufferPointer(start: try XCTUnwrap(staging.contents()), count: 64 * 64 * 4))
                let expected = try reference.pixels()
                XCTAssertEqual(actual.count, expected.count)
                let maximum = zip(actual, expected).map { abs(Int($0) - Int($1)) }.max()!
                XCTAssertLessThanOrEqual(maximum, 2, "scene=\(scene)")
                if scene >= 32 { XCTAssertEqual(actual, captures[scene - 32], "replay scene=\(scene)") }
                captures[scene] = actual
                print("GLYPH_COMPOUND_RENDER scene=\(scene) max=\(maximum)")
                if let folder = ProcessInfo.processInfo.environment["VUI_GLYPH_COMPOUND_EXPORT"] {
                    let output = URL(fileURLWithPath: folder)
                    try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
                    try Data(actual).write(to: output.appendingPathComponent("\(scene).rgba"))
                }
                withExtendedLifetime(owner) {}
            }
        }
    }

    @MainActor
    func testPublicGlyphMasksUseGroupedTasksAndPreserveCompletePixels() async throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "glyph_mask_rendering", withExtension: "json"))
        let references = try JSONDecoder().decode([Reference].self, from: Data(contentsOf: url))
        XCTAssertEqual(references.count, 48)
        try await withGraphicsTestDeviceContext { device in
            let previous = appContext
            appContext = TestAppContext(device)
            defer { appContext = previous }
            let queue = try XCTUnwrap(device.renderQueue())
            for reference in references where reference.scene < 32 || reference.scene >= 44 {
                let scene = reference.scene
                let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(queue.makeCommandBuffer()))
                commands.captureVertices = true
                let targets = try XCTUnwrap(RenderTargetSet(device: queue.device, width: 64, height: 64,
                                                          colorFormat: .rgba8Unorm))
                let context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                    viewport: viewport, contentOffset: .zero, contentScaleFactor: 1,
                    renderTargets: targets, commandBuffer: commands))
                context.clear(with: .clear)
                context.finish()
                let passCount = commands.descriptors.count
                let owner = source(scene)
                let layer = try XCTUnwrap(owner.rootLayer)
                let clips = Array(layer.items).flatMap { item in
                    var clips: [RBDisplayList.GenericClip<RBCoverage.Glyphs>] = []
                    var node = item.clip
                    while let current = node {
                        if let glyph = current.clip as? RBDisplayList.GenericClip<RBCoverage.Glyphs> { clips.append(glyph) }
                        node = current.next
                    }
                    return clips
                }
                XCTAssertEqual(clips.count, 1, "scene=\(scene)")
                XCTAssertTrue(try XCTUnwrap(clips.first).canRenderCoverage())
                if scene == 0, let clip = clips.first {
                    XCTAssertEqual(clip.transform, CGAffineTransform(a: 23, b: 0, c: 0, d: -23, tx: 2.25, ty: 37.5))
                    XCTAssertEqual(Array(clip.coverage.positions), [.zero, SIMD2(0.632, 0), SIMD2(0.89, 0), SIMD2(1.148, 0)])
                }
                let params = RBRenderParams(frame: context.drawingBackend.renderFrame, commandBuffer: commands,
                    deviceResources: context.deviceResources, uploadBufferArena: context.uploadBufferArena,
                    format: .rgba8Unorm, size: SIMD2(64, 64))
                let result = RBDisplayList.render(.init(layer: layer,
                    options: .init(transform: .identity, pixels: .identity, opacity: 1, viewport: viewport),
                    bounds: RBBounds(RBRect(viewport)), origin: .zero, initialState: .clear),
                    params: params, textureFactory: { targets.backdrop })
                XCTAssertEqual(result, .rendered, "scene=\(scene)")
                XCTAssertEqual(commands.descriptors.count - passCount, 1, "scene=\(scene)")
                let encoder = try XCTUnwrap(commands.encoders.last)
                XCTAssertEqual(encoder.indexBindings.count, 3, "mask, coverage and paint scene=\(scene)")
                XCTAssertEqual(encoder.indexBindings.first?.instances, scene & 16 != 0 && scene < 44 ? 1 : 4)
                let done = expectation(description: "Glyph grouped task GPU completion")
                commands.addCompletedHandler { _ in done.fulfill() }
                XCTAssertNoThrow(try commands.commit())
                wait(for: [done], timeout: 10)
                let staging = try XCTUnwrap(device.makeCPUAccessible(texture: targets.backdrop))
                let actual = Array(UnsafeRawBufferPointer(start: try XCTUnwrap(staging.contents()), count: 64 * 64 * 4))
                let expected = try reference.pixels()
                XCTAssertEqual(actual.count, expected.count)
                let maximum = zip(actual, expected).map { abs(Int($0)-Int($1)) }.max()!
                XCTAssertLessThanOrEqual(maximum, 2, "scene=\(scene)")
                print("GLYPH_MASK_RENDER scene=\(scene) max=\(maximum)")
                if let folder = ProcessInfo.processInfo.environment["VUI_GLYPH_MASK_EXPORT"] {
                    let url = URL(fileURLWithPath: folder)
                    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
                    try Data(actual).write(to: url.appendingPathComponent("\(scene).rgba"))
                }
                withExtendedLifetime(owner) {}
            }
        }
    }

    @MainActor
    func testColorBufferGroupsRetainOperandsThroughRetirement() async throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "glyph_color", withExtension: "json"))
        let references = try JSONDecoder().decode([Reference].self, from: Data(contentsOf: url))
        let expected = try references[3].pixels()
        try await withGraphicsTestDeviceContext { device in
            let previous = appContext
            appContext = TestAppContext(device)
            defer { appContext = previous }
            let queue = try XCTUnwrap(device.renderQueue())
            // Nonoverlapping glyphs distinguish Buffer grouping and retirement
            // in both receivers without introducing an overlap-order policy.
            for grouped in [false, true] {
                let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(queue.makeCommandBuffer()))
                commands.captureVertices = true
                let targets = try XCTUnwrap(RenderTargetSet(device: queue.device, width: 64, height: 64,
                                                          colorFormat: .rgba8Unorm))
                weak var font: RBGlyphFont?
                weak var frame: RBRenderFrame?
                weak var firstBuffer: RBBuffer?
                func encode() throws {
                    let context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                        viewport: viewport, contentOffset: .zero, contentScaleFactor: 1,
                        renderTargets: targets, commandBuffer: commands))
                    context.finish()
                    let list = RBDisplayList(viewport: viewport)
                    let recorded = recording(list)
                    recorded.draw(Text("Ink").font(.file(fontURL, size: 21)).foregroundColor(.blue),
                                  at: CGPoint(x: 4, y: 14), anchor: .topLeading)
                    let owner = list.moveContents()
                    let item = try XCTUnwrap(owner.rootLayer?.singleItem
                        as? RBDisplayList.GenericItem1<RBCoverage.Glyphs, RBFill.Color>)
                    XCTAssertEqual(Array(item.coverage.glyphs), [44, 81, 78])
                    XCTAssertEqual(item.transform, CGAffineTransform(a: 21, b: 0, c: 0, d: -21, tx: 4, ty: 36))
                    font = item.coverage.font
                    let rbFrame = context.drawingBackend.renderFrame
                    frame = rbFrame
                    let arena = context.uploadBufferArena
                    try rbFrame.device.withGlyphAccess(font: try XCTUnwrap(font), linear: SIMD4(21, 0, 0, 21),
                        translation: SIMD2(4, -36), dilation: SIMD2(repeating: Double(item.coverage.dilationVector.x))) { lock in
                            let bitmaps = try XCTUnwrap(lock.lockBitmaps([44, 81, 78]))
                            let a = try XCTUnwrap(rbFrame.glyphBitmapRegion(bitmaps[0], using: arena))
                            let c = try XCTUnwrap(rbFrame.glyphBitmapRegion(bitmaps[2], using: arena))
                            XCTAssertTrue(a.resource === c.resource)
                            firstBuffer = a.resource
                            let remainder = try XCTUnwrap(rbFrame.allocateBufferRegion(
                                length: 1, alignment: 1, reserve: true))
                            XCTAssertTrue(remainder.resource === a.resource)
                            _ = rbFrame.commitBufferRegion(remainder, size: remainder.size)
                            let b = try XCTUnwrap(rbFrame.glyphBitmapRegion(bitmaps[1], using: arena))
                            XCTAssertFalse(a.resource === b.resource)
                        }
                    let pass = try XCTUnwrap(RBRenderPass(frame: rbFrame, commandBuffer: commands,
                        backdrop: targets.backdrop, viewport: viewport, deviceResources: context.deviceResources,
                        uploadBufferArena: arena, initialState: .clear, extraAttachments: [.coverage, .depthStencil]))
                    defer { pass.finish() }
                    let params = RBRenderParams(frame: rbFrame, commandBuffer: commands,
                        deviceResources: context.deviceResources, uploadBufferArena: arena,
                        format: .rgba8Unorm, size: SIMD2(64, 64))
                    XCTAssertTrue(RBGlyphColorRenderer(pass: pass, params: params,
                        color: item.fill.prepare(in: pass.colorSpace), masked: false)
                        .render(item.coverage, transform: item.transform, grouped: grouped))
                    let operations = try XCTUnwrap(pass.queue).operations
                    let firstOperation = try XCTUnwrap(operations.first)
                    let secondOperation = try XCTUnwrap(operations.dropFirst().first)
                    XCTAssertEqual(operations.map(\.state.x), grouped ? [9, 9, 18] : [11, 11])
                    XCTAssertEqual(operations.map(\.read), grouped ? [40, 40, 43] : [2, 2])
                    XCTAssertEqual(operations.map(\.write), grouped ? [9, 9, 11] : [2, 2])
                    XCTAssertEqual(operations.map(\.flags), grouped ? [65, 65, 65] : [64, 64])
                    XCTAssertEqual(operations.map(\.stencilReference), grouped ? [1, 1, 0] : [0, 0])
                    XCTAssertEqual(operations.map(\.stencil), grouped ? [.pathMark, .pathMark, .pathReset] : [.none, .none])
                    XCTAssertEqual(operations.prefix(2).map { $0.buffers[1].length }, [32, 16])
                    XCTAssertNotEqual(firstOperation.buffers[2].identifier, secondOperation.buffers[2].identifier)
                    let rectangles: [[SIMD4<Int16>]] = [
                        [SIMD4(4, 20, 7, 16), SIMD4(25, 19, 11, 17)], [SIMD4(12, 24, 11, 12)]]
                    let byteCounts: [[UInt32]] = [[112, 187], [132]]
                    for (group, operation) in operations.prefix(2).enumerated() {
                        let operand = operation.buffers[1]
                        let buffer = try XCTUnwrap(rbFrame.bufferSnapshot[Int(operand.identifier)]?.takeUnretainedValue())
                        let cells = UnsafeBufferPointer(start: buffer.contents.advanced(by: operand.offset)
                            .assumingMemoryBound(to: RBGlyphRenderer.Instance.self), count: operand.length / 16)
                        XCTAssertEqual(cells.map(\.rectangle), rectangles[group])
                        XCTAssertEqual(cells.map(\.size), byteCounts[group])
                    }
                    for operation in operations {
                        XCTAssertEqual(operation.bounds, CGRect(x: 4, y: 19, width: 32, height: 17))
                        XCTAssertNil(operation.scissor)
                        XCTAssertTrue(operation.textures.isEmpty)
                        if operation.state.x != 9 {
                            XCTAssertEqual(operation.state.y, 131072)
                            let operand = operation.buffers[0]
                            let buffer = try XCTUnwrap(rbFrame.bufferSnapshot[Int(operand.identifier)]?.takeUnretainedValue())
                            let bytes = Data(bytes: buffer.contents.advanced(by: operand.offset), count: operand.length)
                            let globals = try XCTUnwrap(references[grouped ? 3 : 0].colorGlobals)
                            XCTAssertEqual(bytes.count, globals.count + 4)
                            XCTAssertEqual(Data(bytes.prefix(globals.count)), globals)
                        }
                    }
                    XCTAssertEqual(pass.bufferBindings[1].identifier, 0)
                    XCTAssertEqual(pass.bufferBindings[2].identifier, 0)
                    commands.onCreateRenderEncoder = {
                        rbFrame.device.withQueueContext { XCTAssertNil(rbFrame.device.glyphLock().builder) }
                    }
                    defer { commands.onCreateRenderEncoder = nil }
                    pass.finish()
                    XCTAssertEqual(commands.encoders.last?.indexBindings.map(\.instances), grouped ? [2, 1, 1] : [2, 1])
                    withExtendedLifetime(owner) {}
                }
                try encode()
                let deadline = Date().addingTimeInterval(5)
                while font != nil && Date() < deadline { Thread.sleep(forTimeInterval: 0.001) }
                XCTAssertNil(font)
                XCTAssertNil(frame)
                try XCTUnwrap(firstBuffer).withRecyclingContext {
                    XCTAssertEqual(firstBuffer?.ownerCount, 2, "Pool and recording outlive Frame")
                }
                let done = DispatchSemaphore(value: 0)
                commands.addCompletedHandler { _ in done.signal() }
                for _ in 0..<2 {
                    XCTAssertNoThrow(try commands.commit())
                    XCTAssertEqual(done.wait(timeout: .now() + 10), .success)
                    let buffer = try XCTUnwrap(device.makeCPUAccessible(texture: targets.backdrop))
                    let actual = Array(UnsafeRawBufferPointer(start: try XCTUnwrap(buffer.contents()), count: 64 * 64 * 4))
                    XCTAssertLessThanOrEqual(zip(actual, expected).map { abs(Int($0) - Int($1)) }.max()!, 2)
                }
            }
        }
    }

    @MainActor
    func testNoncontiguousBufferGroupsSurviveCPUAndFrameRetirement() async throws {
        try await withGraphicsTestDeviceContext { device in
            let previous = appContext
            appContext = TestAppContext(device)
            defer { appContext = previous }
            let queue = try XCTUnwrap(device.renderQueue())
            let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(queue.makeCommandBuffer()))
            commands.captureVertices = true
            let targets = try XCTUnwrap(RenderTargetSet(device: queue.device, width: 64, height: 64, colorFormat: .rgba8Unorm))
            weak var font: RBGlyphFont?
            weak var frame: RBRenderFrame?
            weak var firstBuffer: RBBuffer?
            func encode() throws {
                let context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                    viewport: viewport, contentOffset: .zero, contentScaleFactor: 1,
                    renderTargets: targets, commandBuffer: commands))
                context.clear(with: .clear)
                context.finish()
                let owner = source(0)
                let layer = try XCTUnwrap(owner.rootLayer)
                var node = try XCTUnwrap(layer.items.first).clip
                while node != nil && !(node!.clip is RBDisplayList.GenericClip<RBCoverage.Glyphs>) { node = node!.next }
                let clip = try XCTUnwrap(node?.clip as? RBDisplayList.GenericClip<RBCoverage.Glyphs>)
                font = clip.coverage.font
                frame = context.drawingBackend.renderFrame
                let arena = context.uploadBufferArena
                let rbFrame = context.drawingBackend.renderFrame
                try rbFrame.device.withGlyphAccess(font: try XCTUnwrap(font), linear: SIMD4(23, 0, 0, 23),
                    translation: SIMD2(2.25, -37.5), dilation: SIMD2(repeating: Double(clip.coverage.dilationVector.x))) { lock in
                    let bitmaps = try XCTUnwrap(lock.lockBitmaps([38, 65615, 65612, 65619]))
                    let a = try XCTUnwrap(rbFrame.glyphBitmapRegion(bitmaps[0], using: arena))
                    let c = try XCTUnwrap(rbFrame.glyphBitmapRegion(bitmaps[2], using: arena))
                    XCTAssertTrue(a.resource === c.resource)
                    firstBuffer = a.resource
                    let remainder = try XCTUnwrap(rbFrame.allocateBufferRegion(
                        length: 1, alignment: 1, reserve: true))
                    XCTAssertTrue(remainder.resource === a.resource)
                    _ = rbFrame.commitBufferRegion(remainder, size: remainder.size)
                    let b = try XCTUnwrap(rbFrame.glyphBitmapRegion(bitmaps[1], using: arena))
                    let d = try XCTUnwrap(rbFrame.glyphBitmapRegion(bitmaps[3], using: arena))
                    XCTAssertTrue(b.resource === d.resource)
                    XCTAssertFalse(a.resource === b.resource)
                }
                commands.onCreateRenderEncoder = {
                    rbFrame.device.withQueueContext { XCTAssertNil(rbFrame.device.glyphLock().builder) }
                }
                defer { commands.onCreateRenderEncoder = nil }
                let params = RBRenderParams(frame: rbFrame, commandBuffer: commands,
                    deviceResources: context.deviceResources, uploadBufferArena: arena,
                    format: .rgba8Unorm, size: SIMD2(64, 64))
                XCTAssertEqual(RBDisplayList.render(.init(layer: layer,
                    options: .init(transform: .identity, pixels: .identity, opacity: 1, viewport: viewport),
                    bounds: RBBounds(RBRect(viewport)), origin: .zero, initialState: .clear),
                    params: params, textureFactory: { targets.backdrop }), .rendered)
                XCTAssertEqual(commands.encoders.last?.indexBindings.map(\.instances), [2, 2, 1, 1])
                withExtendedLifetime(owner) {}
            }
            try encode()
            let deadline = Date().addingTimeInterval(5)
            while font != nil && Date() < deadline { Thread.sleep(forTimeInterval: 0.001) }
            XCTAssertNil(font)
            XCTAssertNil(frame)
            try XCTUnwrap(firstBuffer).withRecyclingContext {
                XCTAssertEqual(firstBuffer?.ownerCount, 2, "Pool and recording outlive Frame")
            }
            let url = try XCTUnwrap(Bundle.module.url(forResource: "glyph_mask_rendering", withExtension: "json"))
            let references = try JSONDecoder().decode([Reference].self, from: Data(contentsOf: url))
            let expected = try references[0].pixels()
            let done = DispatchSemaphore(value: 0)
            commands.addCompletedHandler { _ in done.signal() }
            for _ in 0..<2 {
                XCTAssertNoThrow(try commands.commit())
                XCTAssertEqual(done.wait(timeout: .now() + 10), .success)
                let buffer = try XCTUnwrap(device.makeCPUAccessible(texture: targets.backdrop))
                let actual = Array(UnsafeRawBufferPointer(start: try XCTUnwrap(buffer.contents()), count: 64 * 64 * 4))
                XCTAssertLessThanOrEqual(zip(actual, expected).map { abs(Int($0)-Int($1)) }.max()!, 2)
            }
        }
    }
    private func glyphGradientPalette(_ index: Int) -> Gradient {
        let count = [2, 3, 3, 7][index]
        return Gradient(stops: (0..<count).map { i in
            let t = Double(i) / Double(count - 1)
            let location = index == 2 ? [0.15, 0.4, 0.85][i]
                : index == 3 ? [0.05, 0.1, 0.3, 0.4, 0.6, 0.85, 0.95][i] : t
            return .init(color: Color(.sRGB, red: 0.25 + 0.5 * t,
                                     green: 0.5 - 0.25 * t, blue: 0.75 - 0.25 * t,
                                     opacity: index == 0 ? 1 : 0.5 - 0.25 * t), location: location)
        })
    }

    private func drawGlyphGradient(_ scene: Int, context: inout GraphicsContext) {
        let seed = scene / 3
        if scene % 3 == 1 {
            var path = Path()
            path.move(to: CGPoint(x: 5.25, y: 24.25))
            path.addLine(to: CGPoint(x: 29.75, y: 24.25))
            path.addLine(to: CGPoint(x: 29.75, y: 38.75))
            path.addLine(to: CGPoint(x: 5.25, y: 38.75))
            path.closeSubpath()
            context.clip(to: path)
        } else if scene % 3 == 2 {
            context.clipToLayer(opacity: 0.73) { mask in
                mask.opacity = 0.75
                mask.draw(Text("Clip").font(.file(fontURL, size: 23)).foregroundColor(.red.opacity(0.6)),
                          at: CGPoint(x: 2.25, y: 12.5), anchor: .topLeading)
            }
        }
        let palette = seed % 4
        context.opacity = palette == 0 ? 1 : 0.625
        var text = context.resolve(Text(seed & 16 == 0 ? "I" : "Ink").font(.file(fontURL, size: 21)))
        let options: [GraphicsContext.GradientOptions] = [[], .linearColor, .repeat, .mirror]
        text.shading = .linearGradient(glyphGradientPalette(palette),
                                      startPoint: CGPoint(x: 5.25, y: 25.5),
                                      endPoint: CGPoint(x: 22.75, y: 33.25),
                                      options: options[seed / 4 % 4])
        context.draw(text, at: CGPoint(x: 4, y: 14), anchor: .topLeading)
    }


    func testGradientTextPalettesRemainInFrameAfterRecordingRetires() throws {
        let device = try makeGraphicsTestDeviceContext()
        let previous = appContext
        appContext = TestAppContext(device)
        defer { appContext = previous }
        let url = try XCTUnwrap(Bundle.module.url(forResource: "glyph_gradient_operands", withExtension: "json"))
        let operands = try JSONDecoder().decode([GradientOperand].self, from: Data(contentsOf: url))
        for scene in stride(from: 0, to: 192, by: 3) {
            let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
            let context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                viewport: viewport, contentOffset: .zero, contentScaleFactor: 1,
                resolution: viewport.size, commandBuffer: commands))
            let frame = context.drawingBackend.renderFrame
            let pass = try XCTUnwrap(RBRenderPass(frame: frame, commandBuffer: commands,
                backdrop: context.backdrop, viewport: viewport, deviceResources: context.deviceResources,
                uploadBufferArena: context.uploadBufferArena, initialState: .clear,
                extraAttachments: [.coverage, .depthStencil]))
            let params = RBRenderParams(frame: frame, commandBuffer: commands,
                deviceResources: context.deviceResources, uploadBufferArena: context.uploadBufferArena,
                format: context.backdrop.pixelFormat, size: SIMD2(64, 64))
            func prepare() throws -> Data {
                let list = RBDisplayList(viewport: viewport)
                var recorder = recording(list)
                if scene / 3 & 32 != 0 {
                    recorder.concatenate(.init(a: 0.875, b: 0.125, c: -0.125, d: 1, tx: 2.5, ty: -1.25))
                }
                drawGlyphGradient(scene, context: &recorder)
                let contents = list.moveContents()
                let layer = try XCTUnwrap(contents.rootLayer?.singleItem as? RBDisplayList.LayerItem)
                let item = try XCTUnwrap(layer.layer?.singleItem as?
                    RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Gradient>)
                var globals = RBShader.GradientGlobals()
                XCTAssertTrue(item.fill.setGradient(&globals, transform: RBAffineTransform(item.transform),
                    alpha: Float(layer.alpha * item.alpha), in: pass, params: params))
                return globals.data
            }
            let globals = try prepare()
            let expected = operands[scene]
            let defined = Data(globals.enumerated().map { expected.mask.contains($0.offset + 84) ? $0.element : 0 })
            XCTAssertEqual(defined, expected.globals[84..<140], "paint scene=\(scene)")
            let stops = pass.bufferBindings[3]
            if expected.stops.isEmpty {
                XCTAssertEqual(stops.identifier, 0)
            } else {
                let resource = try XCTUnwrap(frame.bufferSnapshot[Int(stops.identifier)]?.takeUnretainedValue())
                let values = Data(bytes: resource.contents.advanced(by: Int(stops.offset)), count: Int(stops.length))
                let defined = Data(values.enumerated().map { expected.stopMask.contains($0.offset) ? $0.element : 0 })
                XCTAssertEqual(defined, expected.stops, "palette scene=\(scene)")
            }
            pass.finish()
            let done = expectation(description: "Gradient Frame completion")
            commands.addCompletedHandler { _ in done.fulfill() }
            XCTAssertNoThrow(try commands.commit())
            wait(for: [done], timeout: 10)
        }
    }

    @MainActor
    func testGradientTextPreservesCompletePixels() async throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "glyph_gradient", withExtension: "json"))
        let references = try JSONDecoder().decode([Reference].self, from: Data(contentsOf: url))
        let operandURL = try XCTUnwrap(Bundle.module.url(forResource: "glyph_gradient_operands", withExtension: "json"))
        let operands = try JSONDecoder().decode([GradientOperand].self, from: Data(contentsOf: operandURL))
        XCTAssertEqual(references.count, 384)
        XCTAssertEqual(operands.count, 384)
        try await withGraphicsTestDeviceContext { device in
            let previous = appContext
            appContext = TestAppContext(device)
            defer { appContext = previous }
            let queue = try XCTUnwrap(device.renderQueue())
            var captures: [Int: Data] = [:]
            for reference in references {
                let scene = reference.scene
                let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(queue.makeCommandBuffer()))
                commands.captureVertices = true
                let targets = try XCTUnwrap(RenderTargetSet(device: queue.device, width: 64, height: 64,
                                                          colorFormat: .rgba8Unorm))
                var target = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                    viewport: viewport, contentOffset: .zero, contentScaleFactor: 1,
                    renderTargets: targets, commandBuffer: commands))
                target.clear(with: .clear)
                target.clip(to: Path(viewport), style: .init(antialiased: false))
                if scene / 3 & 32 != 0 {
                    target.concatenate(.init(a: 0.875, b: 0.125, c: -0.125, d: 1, tx: 2.5, ty: -1.25))
                }
                if scene / 3 & 64 != 0 {
                    let child = RBDisplayList(viewport: viewport)
                    var recorded = recording(child)
                    drawGlyphGradient(scene, context: &recorded)
                    child.moveContents().draw(in: target)
                } else {
                    drawGlyphGradient(scene, context: &target)
                }
                target.finish()
                let constants = try XCTUnwrap(commands.encoders.flatMap(\.drawFragmentConstantUpdates)
                    .compactMap { $0 }.last)
                let operand = operands[scene]
                XCTAssertEqual(operand.scene, scene)
                XCTAssertEqual(constants.count, 148, "Gradient transport scene=\(scene)")
                let defined = Data(constants.enumerated().map {
                    operand.mask.contains($0.offset) ? $0.element : 0
                })
                XCTAssertEqual(defined, operand.globals, "Gradient operands scene=\(scene)")
                let done = expectation(description: "Gradient text completion")
                commands.addCompletedHandler { _ in done.fulfill() }
                XCTAssertNoThrow(try commands.commit())
                wait(for: [done], timeout: 10)
                let staging = try XCTUnwrap(device.makeCPUAccessible(texture: target.backdrop))
                let actual = Data(bytes: try XCTUnwrap(staging.contents()), count: 64 * 64 * 4)
                let expected = try reference.pixels()
                let maximum = zip(actual, expected).map { abs(Int($0) - Int($1)) }.max()!
                XCTAssertLessThanOrEqual(maximum, 2, "scene=\(scene)")
                let direct = ((scene / 3) & ~64) * 3 + scene % 3
                if direct != scene { XCTAssertEqual(actual, captures[direct], "replay scene=\(scene)") }
                captures[scene] = actual
                print("GLYPH_GRADIENT_RENDER scene=\(scene) max=\(maximum) passes=\(commands.descriptors.count)")
                if let folder = ProcessInfo.processInfo.environment["VUI_GLYPH_GRADIENT_EXPORT"] {
                    let output = URL(fileURLWithPath: folder)
                    try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
                    try actual.write(to: output.appendingPathComponent("\(scene).rgba"))
                    try constants.write(to: output.appendingPathComponent("\(scene).globals"))
                }
            }
        }
    }

}
