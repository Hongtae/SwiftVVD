import Foundation
import VVD
import XCTest
@testable import VUI

final class GraphicsContextShadingResolutionTests: XCTestCase {
    private final class Counter: @unchecked Sendable { var calls = 0 }
    private struct ChangingStyle: ShapeStyle {
        let counter: Counter
        func resolve(in environment: EnvironmentValues) -> VUI.Color {
            counter.calls += 1
            return environment.colorScheme == .dark ? .white : .black
        }
        func _apply(to shape: inout _ShapeStyle_Shape) {
            resolve(in: shape.environment)._apply(to: &shape)
        }
    }

    private var device: GraphicsDeviceContext!
    private var retainedDeviceResources: AnyObject?
    private var deviceServices: GraphicsTestDeviceServiceScope!

    override func setUp() async throws {
        deviceServices = await GraphicsTestDeviceServiceScope()
        device = try makeGraphicsTestDeviceContext()
        try await deviceServices.register(device)
    }

    override func tearDown() async throws {
        retainedDeviceResources = nil
        device = nil
        try await deviceServices.finish()
        deviceServices = nil
    }

    private func render(_ scene: Int, recorded: Bool) throws -> [UInt8] {
        let queue = try XCTUnwrap(device.renderQueue())
        let commands = try XCTUnwrap(queue.makeCommandBuffer())
        let size = CGSize(width: 16, height: 16)
        var context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
            viewport: CGRect(origin: .zero, size: size), contentOffset: .zero,
            contentScaleFactor: 1, resolution: size, commandBuffer: commands))
        retainedDeviceResources = context.deviceResources
        context.clear(with: .clear)
        let counter = Counter()
        func paint(_ context: inout GraphicsContext) {
            var light = EnvironmentValues()
            light.colorScheme = .light
            context.environment = light
            let path = Path(CGRect(origin: .zero, size: size))
            if scene < 4 || (8..<16).contains(scene) {
                let source: GraphicsContext.Shading
                switch scene {
                case 0: source = .color(.primary)
                case 1: source = .style(ChangingStyle(counter: counter))
                case 2: source = .linearGradient(Gradient(colors: [.primary, .primary]),
                    startPoint: .zero, endPoint: CGPoint(x: 16, y: 0))
                case 8:
                    let image = VUI.Image(size: CGSize(width: 4, height: 4)) { drawing in
                        counter.calls += 1
                        let color: VUI.Color = drawing.environment.colorScheme == .dark ? .white : .black
                        drawing.fill(Path(CGRect(x: 0, y: 0, width: 4, height: 4)), with: .color(color))
                    }
                    source = .tiledImage(image)
                case 10:
                    source = .style(LinearGradient(colors: [.primary, .primary], startPoint: .leading, endPoint: .trailing))
                case 11:
                    source = .style(MeshGradient(width: 2, height: 2,
                        points: [.init(0, 0), .init(1, 0), .init(0, 1), .init(1, 1)],
                        colors: [.primary, .primary, .primary, .primary]))
                case 12:
                    source = .palette([.color(.primary), .style(ChangingStyle(counter: counter))])
                case 13:
                    source = .palette([.palette([.color(.primary), .style(ChangingStyle(counter: counter))]), .color(.red)])
                case 14:
                    source = .radialGradient(Gradient(colors: [.primary, .primary]),
                        center: CGPoint(x: 8, y: 8), startRadius: 0, endRadius: 16)
                case 15:
                    source = .conicGradient(Gradient(colors: [.primary, .primary]), center: CGPoint(x: 8, y: 8))
                case 9:
                    source = .meshGradient(MeshGradient(width: 2, height: 2,
                        points: [.init(0, 0), .init(1, 0), .init(0, 1), .init(1, 1)],
                        colors: [.primary, .primary, .primary, .primary]))
                default: source = .palette([.palette([.style(ChangingStyle(counter: counter)), .color(.red)]), .color(.blue)])
                }
                let saved = context.resolve(source)
                let again = context.resolve(saved)
                if scene == 13 { XCTAssertEqual(counter.calls, 0) }
                if scene == 1 || scene == 3 || scene == 8 || scene == 12 { XCTAssertEqual(counter.calls, 1) }
                var dark = EnvironmentValues()
                dark.colorScheme = .dark
                context.environment = dark
                context.fill(path, with: again, style: FillStyle(antialiased: false))
                if !recorded, scene == 1 || scene == 3 || scene == 8 || scene == 12 { XCTAssertEqual(counter.calls, 1) }
            } else {
                context.fill(path, with: .color(.sRGB, red: 1, green: 0, blue: 0,
                    opacity: scene == 23 ? 0.5 : 1), style: FillStyle(antialiased: false))
                let mode = scene < 8 ? scene : (scene < 20 ? scene - 12 : (scene == 23 ? 7 : 6))
                if mode == 5 { context.blendMode = .copy }
                if mode == 6 { context.blendMode = .difference }
                if mode == 7 { context.opacity = 0.5; context.blendMode = .copy }
                if scene == 21 { context.translateBy(x: 2, y: 0) }
                if scene == 22 {
                    context.clip(to: Path(CGRect(x: 0, y: 0, width: 8, height: 16)), style: FillStyle(antialiased: false))
                }
                let backdrop: GraphicsContext.Shading = (16..<20).contains(scene) ? context.resolve(.backdrop) : .backdrop
                let inner = Path(CGRect(x: 4, y: 4, width: 8, height: 8))
                if scene == 20 {
                    var line = Path()
                    line.move(to: CGPoint(x: 4, y: 8))
                    line.addLine(to: CGPoint(x: 12, y: 8))
                    context.stroke(line, with: backdrop, style: StrokeStyle(lineWidth: 2))
                } else {
                    context.fill(inner, with: backdrop, style: FillStyle(antialiased: false))
                }
            }
        }
        if recorded {
            var recorder = context.recordingContext(size: size)
            paint(&recorder)
            recorder.recording!.moveContents().draw(in: context)
        } else {
            paint(&context)
        }
        if scene == 1 || scene == 3 || scene == 8 || scene == 12 { XCTAssertEqual(counter.calls, 1) }
        let done = expectation(description: "shading resolution readback")
        commands.addCompletedHandler { _ in done.fulfill() }
        XCTAssertNoThrow(try commands.commit())
        wait(for: [done], timeout: 10)
        return try readGraphicsRGBA8(context.backdrop, device: device)
    }

    private func expected(_ scene: Int) -> [UInt8] {
        (0..<256).flatMap { index -> [UInt8] in
            let x = index % 16, y = index / 16
            switch scene {
            case 0, 2, 10, 11, 12, 13, 14, 15: return [0, 0, 0, 216]
            case 1, 3, 8: return [0, 0, 0, 255]
            case 9: return index == 0 ? [0, 0, 0, 216] : [0, 0, 0, 0]
            case 20:
                let covered = (y == 7 && (4..<13).contains(x)) || (y == 8 && (3..<12).contains(x))
                return covered ? [0, 0, 0, 255] : [255, 0, 0, 255]
            case 21: return (6..<14).contains(x) && (4..<12).contains(y) ? [0, 0, 0, 255] : [255, 0, 0, 255]
            case 22: return (4..<8).contains(x) && (4..<12).contains(y) ? [0, 0, 0, 255] : [255, 0, 0, 255]
            default:
                let inside = (4..<12).contains(x) && (4..<12).contains(y)
                if scene == 23 { return inside ? [64, 0, 0, 64] : [128, 0, 0, 128] }
                if inside && (scene == 6 || scene == 18) { return [0, 0, 0, 255] }
                if inside && (scene == 7 || scene == 19) { return [128, 0, 0, 128] }
                return [255, 0, 0, 255]
            }
        }
    }

    func testRecordedFillKeepsTheSelectedConstantGradientPaint() throws {
        let rect = CGRect(x: 0, y: 0, width: 16, height: 16)
        let colors = [VUI.Color.primary, .primary]
        let gradient = GraphicsContext.Shading.linearGradient(Gradient(colors: colors),
            startPoint: .zero, endPoint: CGPoint(x: rect.width, y: 0))
        for resolved in [false, true] {
            let list = RBDisplayList(viewport: rect)
            let context = GraphicsContext(recording: list, environment: .init(), inputs: .init(
                sceneResources: SceneResources(), viewport: rect, contentScaleFactor: 1,
                resourceCommandQueue: nil))
            context.fill(Path(rect), with: resolved ? context.resolve(gradient) : gradient)
            let contents = list.moveContents()
            let item = try XCTUnwrap(contents.rootLayer?.singleItem)
            if resolved {
                guard case .color = context.storage.shared.fill.contents else {
                    return XCTFail("Expected the resolved stops to select a solid color")
                }
                XCTAssertFalse(item is RBDisplayList.GenericItem<RBCoverage.Primitive, RBFill.Gradient>)
            } else {
                XCTAssertTrue(item is RBDisplayList.GenericItem<RBCoverage.Primitive, RBFill.Gradient>)
            }
        }
    }

    func testResolvedResourcesRetainResolutionEnvironment() throws {
        for scene in [0, 1, 2, 3, 8, 9, 10, 11, 12, 13, 14, 15] {
            for recorded in [false, true] {
                let pixels = try render(scene, recorded: recorded)
                let reference = expected(scene)
                let maximumError = zip(pixels, reference).map { abs(Int($0) - Int($1)) }.max()!
                XCTAssertLessThanOrEqual(maximumError, scene == 11 ? 1 : 0,
                    "Scene \(scene), recorded \(recorded), center \(Array(pixels[(8 * 16 + 8) * 4..<(8 * 16 + 8) * 4 + 4]))")
            }
        }
    }

    func testBackdropRetainsTheClippedDestinationWithCallerComposition() throws {
        for scene in Array(4..<8) + Array(16..<20) + Array(21..<24) {
            for recorded in [false, true] {
                let pixels = try render(scene, recorded: recorded)
                let reference = expected(scene)
                let mismatches = (0..<256).filter { index in
                    let range = index * 4..<index * 4 + 4
                    return pixels[range] != reference[range]
                }.prefix(8).map { index in
                    "(\(index % 16), \(index / 16)): \(Array(pixels[index * 4..<index * 4 + 4]))"
                }
                XCTAssertTrue(pixels == reference,
                    "Scene \(scene), recorded \(recorded), mismatches \(mismatches)")
            }
        }
    }

    func testBackdropStrokePreservesInteriorCompositionAndRecordedOutput() throws {
        let immediate = try render(20, recorded: false)
        let recorded = try render(20, recorded: true)
        XCTAssertEqual(immediate, recorded)
        let reference = expected(20)
        for y in 0..<16 {
            for x in 0..<16 {
                // Endpoint clip coverage remains a separate open boundary.
                // This guard checks the stroke interior and distant exterior.
                let interior = (5..<11).contains(x) && (7..<9).contains(y)
                let exterior = x < 2 || x > 13 || y < 6 || y > 9
                if interior || exterior {
                    let start = (y * 16 + x) * 4
                    XCTAssertEqual(immediate[start..<start + 4], reference[start..<start + 4],
                        "Stroke composition at (\(x), \(y))")
                }
            }
        }
    }
}
