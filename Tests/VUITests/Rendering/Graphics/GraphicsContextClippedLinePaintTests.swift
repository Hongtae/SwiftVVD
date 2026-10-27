import Foundation
import VVD
import XCTest
@testable import VUI

final class GraphicsContextClippedLinePaintTests: XCTestCase {
    private var retainedDeviceResources: AnyObject?

    override func tearDown() {
        retainedDeviceResources = nil
        super.tearDown()
    }

    @MainActor
    func testClippedGradientLinesCompleteRasterOutput() async throws {
        try await verifyClippedGradientLines(inverseOnly: false)
    }

    @MainActor
    func testInverseClippedGradientLinesCompleteRasterOutput() async throws {
        try await verifyClippedGradientLines(inverseOnly: true)
    }

    @MainActor
    private func verifyClippedGradientLines(inverseOnly: Bool) async throws {
        try await withGraphicsTestDeviceContext { inputDevice in
            defer { retainedDeviceResources = nil }
            let compressed = try XCTUnwrap(Data(base64Encoded: clippedLinePaintReferences,
                                                options: .ignoreUnknownCharacters))
            let stream = OutputStream.toMemory()
            guard case .success = decompress(input: InputStream(data: compressed),
                                             output: stream, algorithm: .zstd) else {
                XCTFail("Invalid clipped gradient line references")
                return
            }
            let references = Array(try XCTUnwrap(stream.property(
                forKey: .dataWrittenToMemoryStreamKey) as? Data))
            XCTAssertEqual(references.count, 1_244_160)
            var device = inputDevice
            if ProcessInfo.processInfo.environment["VUI_LINE_PAINT_FORCE_FLOAT_OUTPUT"] == "1" {
                device = GraphicsDeviceContext(device: GraphicsDeviceFeatureMask(device.device,
                    features: device.device.features.subtracting([.float16Arithmetic, .float16InputOutput])))
            }
            let resources = SceneResources()
            var scene = 0
            var offset = 0
            for density: CGFloat in [1, 2] {
                let count = Int(24 * density) * Int(24 * density) * 4
                for paint in 0..<3 {
                    for width: CGFloat in [0.25, 1, 6] {
                        for profile in 0..<12 {
                            defer {
                                scene += 1
                                offset += count
                            }
                            // Keep inverse masks independently selectable as a
                            // strict hard-boundary regression surface.
                            guard (profile == 11) == inverseOnly else { continue }
                            let reference = Array(references[offset..<offset + count])
                            var immediate: [UInt8]?
                            for recorded in [false, true] {
                                let actual = try render(scene: scene, density: density,
                                    recorded: recorded, device: device, resources: resources) {
                                    self.draw(&$0, width: width, profile: profile, paint: paint)
                                }
                                let maximum = zip(actual, reference)
                                    .map { abs(Int($0) - Int($1)) }.max()!
                                XCTAssertLessThanOrEqual(maximum, 2,
                                    "clipped gradient line scene \(scene), recorded \(recorded), maximum \(maximum)")
                                if recorded {
                                    XCTAssertEqual(actual, immediate,
                                        "clipped gradient line scene \(scene), replay differs")
                                } else {
                                    immediate = actual
                                }
                            }
                        }
                    }
                }
            }
            XCTAssertEqual(scene, 216)
            XCTAssertEqual(offset, references.count)
        }
    }

    private func render(scene: Int, density: CGFloat, recorded: Bool,
                        device: GraphicsDeviceContext, resources: SceneResources,
                        draw: (inout GraphicsContext) -> Void) throws -> [UInt8] {
        let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
        let size = CGSize(width: 24, height: 24)
        let resolution = CGSize(width: 24 * density, height: 24 * density)
        var context = try XCTUnwrap(GraphicsContext(
            sceneResources: resources, environment: .init(),
            viewport: CGRect(origin: .zero, size: resolution), contentOffset: .zero,
            contentScaleFactor: density, resolution: resolution, commandBuffer: commands))
        retainedDeviceResources = context.deviceResources
        context.clear(with: .clear)
        if recorded {
            var recorder = context.recordingContext(size: size)
            draw(&recorder)
            recorder.recording!.moveContents().draw(in: context)
        } else {
            draw(&context)
        }
        context.finish()
        let done = expectation(description: "clipped gradient line readback")
        commands.addCompletedHandler { _ in done.fulfill() }
        XCTAssertNoThrow(try commands.commit())
        wait(for: [done], timeout: 10)
        let bytes = try readGraphicsRGBA8(context.backdrop, device: device)
        if let directory = ProcessInfo.processInfo.environment["VUI_CLIPPED_LINE_PAINT_CAPTURE_DIRECTORY"] {
            let folder = URL(fileURLWithPath: directory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data(bytes).write(to: folder.appendingPathComponent("vui-\(scene)-\(recorded).rgba"))
        }
        return bytes
    }


    private func draw(_ context: inout GraphicsContext, width: CGFloat, profile: Int, paint: Int) {
        context.fill(Path(CGRect(x: 0, y: 0, width: 24, height: 24)),
                     with: .color(.blue), style: .init(antialiased: false))
        switch profile {
        case 1:
            context.clip(to: Path(CGRect(x: 0, y: 0, width: 24, height: 24)),
                         style: .init(antialiased: false))
        case 2:
            context.clip(to: Path(CGRect(x: 2, y: 2, width: 20, height: 20)),
                         style: .init(antialiased: false))
        case 3:
            context.clip(to: Path(CGRect(x: 2.25, y: 2.25, width: 19.5, height: 19.5)),
                         style: .init(antialiased: false))
        case 4:
            context.clip(to: Path(ellipseIn: CGRect(x: 0, y: 0, width: 24, height: 24)))
        case 5:
            context.addFilter(.brightness(0))
        case 6:
            context.clip(to: Path(CGRect(x: 9, y: 2, width: 6, height: 20)),
                         style: .init(antialiased: false))
        case 7:
            context.clip(to: Path(CGRect(x: 9.25, y: 2.25, width: 5.5, height: 19.5)),
                         style: .init(antialiased: false))
        case 8:
            context.clip(to: Path(ellipseIn: CGRect(x: 8, y: 2, width: 8, height: 20)))
        case 9:
            context.clip(to: Path(ellipseIn: CGRect(x: 8, y: 2, width: 8, height: 20)),
                         style: .init(antialiased: false))
        case 10:
            context.clip(to: Path(CGRect(x: 9.25, y: 2.25, width: 5.5, height: 19.5)))
        case 11:
            context.clip(to: Path(CGRect(x: 9, y: 2, width: 6, height: 20)),
                         style: .init(antialiased: false), options: .inverse)
        default: break
        }
        var path = Path()
        path.move(to: CGPoint(x: 6, y: 12))
        path.addLine(to: CGPoint(x: 18, y: 12))
        let gradient = Gradient(colors: [.white, .red])
        let shading: GraphicsContext.Shading
        switch paint {
        case 0:
            shading = .linearGradient(gradient, startPoint: .zero, endPoint: CGPoint(x: 24, y: 24))
        case 1:
            shading = .radialGradient(gradient, center: CGPoint(x: 12, y: 12), startRadius: 0, endRadius: 12)
        default:
            shading = .conicGradient(gradient, center: CGPoint(x: 12, y: 12))
        }
        context.stroke(path, with: shading, style: StrokeStyle(lineWidth: width, lineCap: .butt))
    }
}

private let clippedLinePaintReferences = """
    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
    8tmD6Y8Z/tiZAW7GDEj4MiDkGySJ1yA31/y+NmrEJPAQBnxNs2PA0favA6Tu2lYRI5QRABaQOTRQMVUAKc/zPPzHkaKkuAUQwY6o
    NtntQmgR4CKLHI3uJljk7o2s5kKCgrqu67qu67quX4gBLAAsACsAm53Bs4tCTxo9xMMPcA8dlEcrZzSdhv90HvQZfYn0EaUluAqA
    WE1wVYCxCggft4NkZIQEy2k6J+R5UWi7xTtkNMvdKRfLcjwvAj1p5DEcoBjuKcGgr4DZBIytUW5lckE/vazHCr5m2+Pbx7CEvBk5
    D9DKahZeaHujWU52NPOadHfYtA0KgZ8UFoXtFdu9QUqmgaemTKsdeVIEX1XNljPwum/RPC3qL+uK/VYPgICgkJAVJgIKgQVEEKSS
    LBpS2AFNogFi6vTr7YEPPfPzMXvI/J7s02e9LuVGMcaT/8L9ENNva2I3zGdwjZ5+E5A9qfZbA9FJ5TgPlgCcbXeCgZh37XsAiXvD
    +adq38hrXr5PIvencL3ho/wwx++t+XUFN2owryV703ndwuPpYM9F+CFNDv7HwRu6Yj9Hfhibd7Py30zcN8CXCnEJookRXlSngAcJ
    85T/94lHw7RaN1jQD55m46fOMIlrZfdGerylc2x7a+RF4cE+fGQ/Eup9Du+R03Szz8ED/J3rDz35tp+PHxqkoSuCcy7m9sZEEZ8a
    lYs4N/U7cK7f3H402KlXHlbUL2G0zkXBFcrjHf2Y33QtOvhQjDNg3h45R2TUev7TASxQ9kK+QHWkKljCfuNek+qV0gF2iTrDTgNT
    MEAcDG9JoGgEIGzlXph8EgD0DcCsyb+Us9yuwNyUpfGwuPGTm/mvs/mRlv6L+aap+ofxo6vwhY7cn7Dcg8CZucCCon+d2YCSzoCc
    2ICQm9iAkMya1n+Py5nVgI7KgJbSgICV0YCAlNCAiMWTz4CSzn+GgFBRgIBUVF1dgH9gYYB/ZGWAgGlpgH9tbYB/cXGAgHV1gH95
    eYCAfXyAf319gIB5eYB/dXWAgHFxZGWAf2FhgIBcXYCAWFlQUZDplO7/QJbw/0CY8v9AmvT/QJz2/0Cf+P9AoPqk/f9ApP6h+v9A
    nvia9JbwkuyO6Oqeov6i/OqAm6iBltsELR0JIQYAgDEHQjAEwwASAEBQAEDwAIFA4BAABAHBlwQ4jxMAljYIqAFBGTgCbrgaIOdD
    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
    """
