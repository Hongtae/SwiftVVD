import Foundation
import VVD
import XCTest
@testable import VUI

final class GraphicsContextStrokeTessellationTests: XCTestCase {
    private let size = CGSize(width: 64, height: 64)
    private var retainedDeviceResources: AnyObject?

    private func dashGeometry(_ scene: Int, factor: CGFloat,
                              multiplePieces: Bool) -> (Path, StrokeStyle) {
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: x / factor, y: y / factor)
        }
        let variant = scene - 2
        let cap = variant / 9
        let boundary = variant / 3 % 3
        let segment = variant % 3
        var path = Path()
        path.move(to: p(12, 24))
        path.addLine(to: p(32, 24))
        switch segment {
        case 0: path.addLine(to: p(32, 44))
        case 1: path.addQuadCurve(to: p(32, 44), control: p(32, 34))
        default:
            path.addCurve(to: p(32, 44), control1: p(32, 29), control2: p(32, 39))
        }
        var style = StrokeStyle(lineWidth: 8 / factor,
                                lineCap: [CGLineCap.butt, .round, .square][cap])
        if multiplePieces {
            style.miterLimit = [CGFloat(10), 2, 0.5][boundary]
            style.dash = [CGFloat(6), 4].map { $0 / factor }
            style.dashPhase = [CGFloat(2), -2, 22][boundary] / factor
        } else {
            style.dash = (boundary == 2 ? [CGFloat(24), 20] : [20, 20]).map { $0 / factor }
            style.dashPhase = boundary == 1 ? 20 / factor : 0
        }
        return (path, style)
    }

    private func render(_ scene: Int, factor: CGFloat, scale: CGFloat,
                        recorded: Bool, device: GraphicsDeviceContext,
                        multiplePieces: Bool = false) throws -> [UInt8] {
        let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
        let resolution = CGSize(width: size.width * scale, height: size.height * scale)
        var context = try XCTUnwrap(GraphicsContext(
            sceneResources: SceneResources(), environment: .init(),
            viewport: CGRect(origin: .zero, size: resolution), contentOffset: .zero,
            contentScaleFactor: scale, resolution: resolution, commandBuffer: commands))
        retainedDeviceResources = context.deviceResources
        context.clear(with: .clear)
        func paint(_ context: inout GraphicsContext) {
            context.scaleBy(x: factor, y: factor)
            func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                CGPoint(x: x / factor, y: y / factor)
            }
            var path = Path()
            var style = StrokeStyle(lineWidth: 6 / factor)
            if scene == 0 {
                path.move(to: p(8, 48))
                path.addQuadCurve(to: p(56, 48), control: p(32, 0))
            } else if scene == 1 {
                path.move(to: p(16, 48))
                path.addCurve(to: p(48, 48), control1: p(16, 4), control2: p(48, 4))
            } else {
                (path, style) = dashGeometry(scene, factor: factor, multiplePieces: multiplePieces)
            }
            context.stroke(path, with: .color(.white), style: style)
        }
        if recorded {
            var recorder = context.recordingContext(size: size)
            paint(&recorder)
            recorder.recording!.moveContents().draw(in: context)
        } else { paint(&context) }
        let done = expectation(description: "stroke tessellation readback")
        commands.addCompletedHandler { _ in done.fulfill() }
        XCTAssertNoThrow(try commands.commit())
        wait(for: [done], timeout: 10)
        let pixels = try readGraphicsRGBA8(context.backdrop, device: device)
        if let directory = ProcessInfo.processInfo.environment["VUI_STROKE_TESSELLATION_CAPTURE_DIRECTORY"] {
            try Data(pixels).write(to: URL(fileURLWithPath: directory).appendingPathComponent(
                "\(multiplePieces ? "pieces-" : "")scene-\(scene)-factor-\(factor)-scale-\(scale)-recorded-\(recorded).rgba"))
        }
        return pixels
    }

    private func alpha(_ pixels: [UInt8], x: Int, y: Int, scale: Int) -> UInt8 {
        pixels[(y * scale * 64 * scale + x * scale) * 4 + 3]
    }

    private func nativeReference(scene: Int, scale: Int,
                                 multiplePieces: Bool = false) throws -> [UInt8] {
        let reference = multiplePieces
            ? GraphicsContextStrokeDashReferences.rgba[(scene - 2) * 2 + scale - 1]
            : scene < 2
            ? GraphicsContextStrokeTessellationReferences.curves[scene * 2 + scale - 1]
            : GraphicsContextStrokeTessellationReferences.rgba[(scene - 2) * 2 + scale - 1]
        let compressed = try XCTUnwrap(Data(base64Encoded: reference))
        let stream = OutputStream.toMemory()
        guard case .success = decompress(input: InputStream(data: compressed),
                                         output: stream, algorithm: .zstd) else {
            XCTFail("Invalid stroke tessellation reference")
            return []
        }
        let bytes = Array(try XCTUnwrap(stream.property(
            forKey: .dataWrittenToMemoryStreamKey) as? Data))
        XCTAssertEqual(bytes.count, 64 * 64 * scale * scale * 4)
        return bytes
    }

    func testDashProducerRetainsCompletePointRecords() throws {
        for multiplePieces in [false, true] {
            for scene in 2..<29 {
                for scale in 1...2 {
                    let references = multiplePieces ? GraphicsContextStrokeDashReferences.points
                        : GraphicsContextStrokeDashReferences.boundaryPoints
                    let original = try XCTUnwrap(Data(base64Encoded:
                        references[(scene - 2) * 2 + scale - 1]))
                    for factor: CGFloat in [1, 2, 16, 128] {
                        let (path, style) = dashGeometry(scene, factor: factor,
                                                       multiplePieces: multiplePieces)
                        let points = try XCTUnwrap(RBStroke.polyline(
                            path, style: style, pixelScale: Float(factor) * Float(scale),
                            dashBounds: CGRect(x: 0, y: 0, width: 64 / factor, height: 64 / factor)))
                        var actual = Data()
                        for point in points {
                            for value in [point.position.x * Float(factor),
                                          point.position.y * Float(factor), point.radius * Float(factor)] {
                                withUnsafeBytes(of: value) { actual.append(contentsOf: $0) }
                            }
                            withUnsafeBytes(of: point.alpha) { actual.append(contentsOf: $0) }
                            withUnsafeBytes(of: point.join) { actual.append(contentsOf: $0) }
                        }
                        XCTAssertEqual(actual, original,
                            "dash points scene=\(scene) factor=\(factor) scale=\(scale) pieces=\(multiplePieces)")
                    }
                }
            }
        }
    }

    func testUnobservedDashInputsRetainGeneralConsumer() {
        var (path, style) = dashGeometry(11, factor: 1, multiplePieces: false)
        let bounds = CGRect(x: 0, y: 0, width: 64, height: 64)
        XCTAssertNil(RBStroke.polyline(path, style: style))
        for pattern: [CGFloat] in [[6], [6, 0], [6, -4], [6, .infinity]] {
            style.dash = pattern
            XCTAssertNil(RBStroke.polyline(path, style: style, dashBounds: bounds))
        }
        style.dash = [20, 20]
        XCTAssertNil(RBStroke.polyline(path, style: style,
            dashBounds: CGRect(x: 0, y: 0, width: 16, height: 16)))
        path.closeSubpath()
        XCTAssertNotNil(RBStroke.polyline(path, style: style, dashBounds: bounds))
        path = Path()
        path.move(to: CGPoint(x: 8, y: 48))
        path.addQuadCurve(to: CGPoint(x: 56, y: 48), control: CGPoint(x: 32, y: 0))
        XCTAssertNil(RBStroke.polyline(path, style: style, dashBounds: bounds))
    }

    @MainActor
    func testMultipleDashPiecesCompleteCoverage() async throws {
        try await withGraphicsTestDeviceContext { device in
            defer { retainedDeviceResources = nil }
            for scene in 2..<29 {
                for scale: CGFloat in [1, 2] {
                    let native = try nativeReference(scene: scene, scale: Int(scale), multiplePieces: true)
                    for factor: CGFloat in [1, 2, 16, 128] {
                        let immediate = try render(scene, factor: factor, scale: scale,
                                                   recorded: false, device: device, multiplePieces: true)
                        let replayed = try render(scene, factor: factor, scale: scale,
                                                  recorded: true, device: device, multiplePieces: true)
                        XCTAssertEqual(immediate, replayed)
                        let maximum = zip(immediate, native).map { abs(Int($0) - Int($1)) }.max() ?? 0
                        XCTAssertLessThanOrEqual(maximum, 2,
                            "complete dash pieces scene=\(scene) factor=\(factor) scale=\(scale)")
                    }
                }
            }
        }
    }

    func testNonlinearCurveProducerRetainsCompletePointRecords() throws {
        for scene in 0..<2 {
            for scale in 1...2 {
                let original = try XCTUnwrap(Data(base64Encoded:
                    GraphicsContextStrokeTessellationReferences.curvePoints[scene * 2 + scale - 1]))
                for factor: CGFloat in [1, 2, 16, 128] {
                    var path = Path()
                    func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                        CGPoint(x: x / factor, y: y / factor)
                    }
                    if scene == 0 {
                        path.move(to: p(8, 48))
                        path.addQuadCurve(to: p(56, 48), control: p(32, 0))
                    } else {
                        path.move(to: p(16, 48))
                        path.addCurve(to: p(48, 48), control1: p(16, 4), control2: p(48, 4))
                    }
                    let points = try XCTUnwrap(RBStroke.polyline(
                        path, style: StrokeStyle(lineWidth: 6 / factor), nonlinear: true,
                        pixelScale: Float(factor) * Float(scale)))
                    var actual = Data()
                    for point in points {
                        for value in [point.position.x * Float(factor),
                                      point.position.y * Float(factor), point.radius * Float(factor)] {
                            withUnsafeBytes(of: value) { actual.append(contentsOf: $0) }
                        }
                        withUnsafeBytes(of: point.alpha) { actual.append(contentsOf: $0) }
                        withUnsafeBytes(of: point.join) { actual.append(contentsOf: $0) }
                    }
                    XCTAssertEqual(actual, original,
                        "point bytes scene=\(scene) factor=\(factor) scale=\(scale)")
                }
            }
        }
    }

    @MainActor
    func testNonlinearCurveCompleteCoverage() async throws {
        try await withGraphicsTestDeviceContext { device in
            defer { retainedDeviceResources = nil }
            for scene in 0..<2 {
                for scale: CGFloat in [1, 2] {
                    let native = try nativeReference(scene: scene, scale: Int(scale))
                    for factor: CGFloat in [1, 2, 16, 128] {
                        let immediate = try render(scene, factor: factor, scale: scale,
                                                   recorded: false, device: device)
                        let replayed = try render(scene, factor: factor, scale: scale,
                                                  recorded: true, device: device)
                        XCTAssertEqual(immediate, replayed)
                        let maximum = zip(immediate, native).map {
                            abs(Int($0) - Int($1))
                        }.max() ?? 0
                        XCTAssertLessThanOrEqual(maximum, 2,
                            "complete native scene=\(scene) factor=\(factor) scale=\(scale)")
                    }
                }
            }
        }
    }

    @MainActor
    func testRoundDashCompleteCoverage() async throws {
        try await withGraphicsTestDeviceContext { device in
            defer { retainedDeviceResources = nil }
            for scene in 11..<20 {
                for scale: CGFloat in [1, 2] {
                    let native = try nativeReference(scene: scene, scale: Int(scale))
                    for factor: CGFloat in [1, 2, 16, 128] {
                        let immediate = try render(scene, factor: factor, scale: scale,
                                                   recorded: false, device: device)
                        let replayed = try render(scene, factor: factor, scale: scale,
                                                  recorded: true, device: device)
                        XCTAssertEqual(immediate, replayed)
                        let maximum = zip(immediate, native).map {
                            abs(Int($0) - Int($1))
                        }.max() ?? 0
                        XCTAssertLessThanOrEqual(maximum, 2,
                            "complete round dash scene=\(scene) factor=\(factor) scale=\(scale)")
                    }
                }
            }
        }
    }

    @MainActor
    func testCurveStrokeKeepsItsGeometryUnderUniformScale() async throws {
        try await withGraphicsTestDeviceContext { device in
            defer { retainedDeviceResources = nil }
            for scene in 0..<2 {
                for scale: CGFloat in [1, 2] {
                    let reference = try render(scene, factor: 1, scale: scale,
                                               recorded: false, device: device)
                    XCTAssertEqual(alpha(reference, x: 32, y: scene == 0 ? 24 : 15,
                                         scale: Int(scale)), 255)
                    XCTAssertEqual(alpha(reference, x: 32, y: 48, scale: Int(scale)), 0)
                    for factor: CGFloat in [1, 16, 128] {
                        for recorded in [false, true] {
                            let actual = try render(scene, factor: factor, scale: scale,
                                                    recorded: recorded, device: device)
                            XCTAssertEqual(actual, reference,
                                "scene=\(scene) factor=\(factor) scale=\(scale) recorded=\(recorded)")
                        }
                    }
                }
            }
        }
    }

    @MainActor
    func testDashTransitionsDoNotCreateAJoinAtTheCorner() async throws {
        try await withGraphicsTestDeviceContext { device in
            defer { retainedDeviceResources = nil }
            for scene in 2..<29 {
                let variant = scene - 2
                let cap = variant / 9
                let boundary = variant / 3 % 3
                for scale: CGFloat in [1, 2] {
                    let native = try nativeReference(scene: scene, scale: Int(scale))
                    let reference = try render(scene, factor: 1, scale: scale,
                                               recorded: false, device: device)
                    for factor: CGFloat in [1, 16, 128] {
                        for recorded in [false, true] {
                            let actual = try render(scene, factor: factor, scale: scale,
                                                    recorded: recorded, device: device)
                            XCTAssertEqual(actual, reference,
                                "scene=\(scene) factor=\(factor) scale=\(scale) recorded=\(recorded)")
                            let point = boundary == 1 ? (28, 20) : (35, 20)
                            let expected: UInt8 = boundary == 2 || cap == 2 ? 255 : 0
                            XCTAssertEqual(alpha(actual, x: point.0, y: point.1, scale: Int(scale)), expected,
                                "scene=\(scene) factor=\(factor) scale=\(scale) recorded=\(recorded)")
                            XCTAssertEqual(alpha(native, x: point.0, y: point.1,
                                                 scale: Int(scale)), expected)
                            // Round cap edge coverage remains a separate raster boundary.
                            if cap != 1 {
                                let maximum = zip(actual, native).map {
                                    abs(Int($0) - Int($1))
                                }.max() ?? 0
                                XCTAssertLessThanOrEqual(maximum, 2,
                                    "native scene=\(scene) factor=\(factor) scale=\(scale) recorded=\(recorded)")
                            }
                        }
                    }
                }
            }
        }
    }
}
