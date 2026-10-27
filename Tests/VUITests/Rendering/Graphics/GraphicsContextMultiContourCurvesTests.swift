import Foundation
import VVD
import XCTest
@testable import VUI

final class GraphicsContextMultiContourCurvesTests: XCTestCase {
    private var retainedDeviceResources: AnyObject?

    private let scenes = Array(2..<8)

    private func logicalSize(_ scene: Int) -> CGSize {
        CGSize(width: 64, height: 64)
    }

    private func geometry(_ scene: Int, factor: CGFloat) -> (Path, StrokeStyle) {
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: x / factor, y: y / factor)
        }
        let variant = scene - 2
        let cubic = variant / 3 != 0
        let dash = variant % 3
        let positions: [[(CGFloat, CGFloat)]] = [
            [(8, 16), (40, 16)],
            [(12, 44), (56, 56)]
        ]
        var contours: [Path] = []
        for (index, vertices) in positions.enumerated() {
            var path = Path()
            path.move(to: p(vertices[0].0, vertices[0].1))
            let end = p(vertices[1].0, vertices[1].1)
            if cubic {
                let controls: [(CGFloat, CGFloat)] = index == 0
                    ? [(16, 0), (32, 32)] : [(20, 28), (40, 64)]
                path.addCurve(to: end,
                              control1: p(controls[0].0, controls[0].1),
                              control2: p(controls[1].0, controls[1].1))
            } else {
                let control = index == 0 ? p(24, 0) : p(28, 28)
                path.addQuadCurve(to: end, control: control)
            }
            contours.append(path)
        }
        let style = StrokeStyle(
            lineWidth: 6 / factor, lineCap: .butt, lineJoin: .miter,
            dash: dash == 0 ? [] : [7 / factor, 5 / factor],
            dashPhase: dash == 0 ? 0 : (dash == 1 ? 1 : 8) / factor)
        var path = Path()
        for contour in contours { path.addPath(contour) }
        return (path, style)
    }

    private func draw(_ context: inout GraphicsContext, scene: Int, factor: CGFloat) {
        context.scaleBy(x: factor, y: factor)
        let (path, style) = geometry(scene, factor: factor)
        context.stroke(path, with: .color(.white), style: style)
    }

    private func render(_ scene: Int, factor: CGFloat, scale: CGFloat,
                        recorded: Bool, device: GraphicsDeviceContext) throws -> [UInt8] {
        let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
        let size = logicalSize(scene)
        let resolution = CGSize(width: size.width * scale, height: size.height * scale)
        var context = try XCTUnwrap(GraphicsContext(
            sceneResources: SceneResources(), environment: .init(),
            viewport: CGRect(origin: .zero, size: resolution), contentOffset: .zero,
            contentScaleFactor: scale, resolution: resolution, commandBuffer: commands))
        retainedDeviceResources = context.deviceResources
        context.clear(with: .clear)
        if recorded {
            var recorder = context.recordingContext(size: size)
            draw(&recorder, scene: scene, factor: factor)
            recorder.recording!.moveContents().draw(in: context)
        } else {
            draw(&context, scene: scene, factor: factor)
        }
        let done = expectation(description: "multi-contour stroke readback")
        commands.addCompletedHandler { _ in done.fulfill() }
        XCTAssertNoThrow(try commands.commit())
        wait(for: [done], timeout: 10)
        let pixels = try readGraphicsRGBA8(context.backdrop, device: device)
        if let directory = ProcessInfo.processInfo.environment["VUI_MULTI_CONTOUR_CURVES_CAPTURE_DIRECTORY"] {
            try Data(pixels).write(to: URL(fileURLWithPath: directory).appendingPathComponent(
                "scene-\(scene)-factor-\(factor)-scale-\(scale)-recorded-\(recorded).rgba"))
        }
        return pixels
    }

    private func nativeReference(scene: Int, factor: CGFloat, scale: Int) throws -> [UInt8] {
        let factorIndex = try XCTUnwrap([CGFloat(0.25), 1, 2, 16, 128].firstIndex(of: factor))
        let index = GraphicsContextMultiContourCurvesReferences.rgbaIndices[
            (scene - 2) * 10 + (scale - 1) * 5 + factorIndex]
        let reference = GraphicsContextMultiContourCurvesReferences.rgba[index]
        let compressed = try XCTUnwrap(Data(base64Encoded: reference))
        let stream = OutputStream.toMemory()
        guard case .success = decompress(input: InputStream(data: compressed),
                                         output: stream, algorithm: .zstd) else {
            XCTFail("Invalid multi-contour stroke reference")
            return []
        }
        let data = try XCTUnwrap(stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data)
        XCTAssertEqual(data.count, Int(logicalSize(scene).width * logicalSize(scene).height) * scale * scale * 4)
        return Array(data)
    }

    func testCompleteMultiContourCurvesPointRecords() throws {
        for scene in scenes {
            for scale in 1...2 {
                for (factorIndex, factor) in [CGFloat(0.25), 1, 2, 16, 128].enumerated() {
                    let index = GraphicsContextMultiContourCurvesReferences.pointIndices[
                        (scene - 2) * 10 + (scale - 1) * 5 + factorIndex]
                    let native = try XCTUnwrap(Data(base64Encoded:
                        GraphicsContextMultiContourCurvesReferences.points[index]))
                    let (path, style) = geometry(scene, factor: factor)
                    guard let points = RBStroke.polyline(
                        path, style: style, nonlinear: true,
                        pixelScale: Float(factor) * Float(scale),
                        dashBounds: CGRect(x: 0, y: 0, width: 64 / factor, height: 64 / factor)) else {
                        XCTFail("Missing points scene=\(scene) factor=\(factor) scale=\(scale)")
                        continue
                    }
                    var actual = Data()
                    for point in points {
                        for value in [point.position.x * Float(factor),
                                      point.position.y * Float(factor),
                                      point.radius * Float(factor)] {
                            withUnsafeBytes(of: value) { actual.append(contentsOf: $0) }
                        }
                        withUnsafeBytes(of: point.alpha) { actual.append(contentsOf: $0) }
                        withUnsafeBytes(of: point.join) { actual.append(contentsOf: $0) }
                    }
                    if let directory = ProcessInfo.processInfo.environment["VUI_MULTI_CONTOUR_CURVES_POINT_DIRECTORY"] {
                        try actual.write(to: URL(fileURLWithPath: directory).appendingPathComponent(
                            "scene-\(scene)-factor-\(factor)-scale-\(scale).0.points"))
                    }
                    XCTAssertEqual(actual, native,
                        "point bytes scene=\(scene) factor=\(factor) scale=\(scale)")
                }
            }
        }
    }

    func testUnsampledMultipleCurveInputsRetainGeneralRoute() {
        let (path, style) = geometry(2, factor: 1)
        let bounds = CGRect(x: 0, y: 0, width: 64, height: 64)
        XCTAssertNil(RBStroke.polyline(path, style: style, nonlinear: false, dashBounds: bounds))
        XCTAssertNil(RBStroke.polyline(path, style: style, offset: SIMD2(1, 0),
                                      nonlinear: true, dashBounds: bounds))
        for join in [CGLineJoin.round, .bevel] {
            var alternate = style
            alternate.lineJoin = join
            XCTAssertNil(RBStroke.polyline(path, style: alternate, nonlinear: true, dashBounds: bounds))
        }
        for pixelScale: Float in [0, -1, .infinity, .nan, 0.125] {
            XCTAssertNil(RBStroke.polyline(path, style: style, nonlinear: true,
                                          pixelScale: pixelScale, dashBounds: bounds))
        }
        var closed = path
        closed.closeSubpath()
        XCTAssertNotNil(RBStroke.polyline(closed, style: style, nonlinear: true, dashBounds: bounds))
        for cap in [CGLineCap.round, .square] {
            var alternate = style
            alternate.lineCap = cap
            XCTAssertNotNil(RBStroke.polyline(path, style: alternate, nonlinear: true, dashBounds: bounds))
            XCTAssertNotNil(RBStroke.polyline(closed, style: alternate, nonlinear: true, dashBounds: bounds))
        }
        var mixed = path
        mixed.addLine(to: CGPoint(x: 60, y: 60))
        XCTAssertNotNil(RBStroke.polyline(mixed, style: style, nonlinear: true, dashBounds: bounds))
        var extra = path
        extra.addPath(path)
        XCTAssertNil(RBStroke.polyline(extra, style: style, nonlinear: true, dashBounds: bounds))
        var thirdCurve = path
        thirdCurve.move(to: CGPoint(x: 8, y: 56))
        thirdCurve.addQuadCurve(to: CGPoint(x: 32, y: 52),
                               control: CGPoint(x: 20, y: 44))
        XCTAssertNil(RBStroke.polyline(thirdCurve, style: style,
                                      nonlinear: true, dashBounds: bounds))
        var thirdMove = path
        thirdMove.move(to: CGPoint(x: 48, y: 56))
        XCTAssertNil(RBStroke.polyline(thirdMove, style: style,
                                      nonlinear: true, dashBounds: bounds))
        var thick = style
        thick.lineWidth = 26
        XCTAssertNil(RBStroke.polyline(path, style: thick, nonlinear: true, dashBounds: bounds))
        let (dashedPath, dashedStyle) = geometry(3, factor: 1)
        XCTAssertNil(RBStroke.polyline(dashedPath, style: dashedStyle, nonlinear: true))
        XCTAssertNil(RBStroke.polyline(dashedPath, style: dashedStyle, nonlinear: true,
                                      dashBounds: CGRect(x: 16, y: 16, width: 32, height: 32)))
    }

    @MainActor
    func testCompleteMultiContourCurvesOutput() async throws {
        try await withGraphicsTestDeviceContext { device in
            defer { retainedDeviceResources = nil }
            for scale: CGFloat in [1, 2] {
                for scene in scenes {
                    for factor: CGFloat in [0.25, 1, 2, 16, 128] {
                        let native = try nativeReference(scene: scene, factor: factor, scale: Int(scale))
                        let immediate = try render(scene, factor: factor, scale: scale,
                            recorded: false, device: device)
                        let replayed = try render(scene, factor: factor, scale: scale,
                            recorded: true, device: device)
                        XCTAssertEqual(immediate.count, native.count)
                        XCTAssertEqual(replayed.count, native.count)
                        let maximum = zip(immediate, native).map { abs(Int($0) - Int($1)) }.max() ?? 0
                        XCTAssertLessThanOrEqual(maximum, 2,
                            "multi-contour stroke scene=\(scene) factor=\(factor) scale=\(scale)")
                        XCTAssertTrue(immediate == replayed, "multi-contour stroke scene=\(scene) replay differs")
                    }
                }
            }
        }
    }

}
