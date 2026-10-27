import Foundation
import VVD
import XCTest
@testable import VUI

final class GraphicsContextMultiContourStrokeTests: XCTestCase {
    private var retainedDeviceResources: AnyObject?

    private let scenes = Array(2..<38)

    private func logicalSize(_ scene: Int) -> CGSize {
        CGSize(width: 64, height: 64)
    }

    private func geometry(_ scene: Int, factor: CGFloat) -> (Path, StrokeStyle) {
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: x / factor, y: y / factor)
        }
        let variant = scene - 2
        let family = variant / 9
        let dash = variant % 3
        var first = Path()
        first.move(to: p(8, 16))
        first.addLine(to: p(24, 8))
        first.addLine(to: p(40, 16))
        if family >= 2 { first.closeSubpath() }
        var second = Path()
        second.move(to: p(12, 44))
        second.addLine(to: p(28, 36))
        second.addLine(to: p(44, 44))
        if family % 2 == 1 { second.closeSubpath() }
        var path = first
        path.addPath(second)
        let style = StrokeStyle(
            lineWidth: 6 / factor,
            lineCap: [CGLineCap.butt, .round, .square][variant / 3 % 3],
            lineJoin: .miter,
            dash: dash == 0 ? [] : [7 / factor, 5 / factor],
            dashPhase: dash == 0 ? 0 : (dash == 1 ? 1 : 8) / factor)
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
        if let directory = ProcessInfo.processInfo.environment["VUI_MULTI_CONTOUR_STROKE_CAPTURE_DIRECTORY"] {
            try Data(pixels).write(to: URL(fileURLWithPath: directory).appendingPathComponent(
                "scene-\(scene)-factor-\(factor)-scale-\(scale)-recorded-\(recorded).rgba"))
        }
        return pixels
    }

    private func nativeReference(scene: Int, scale: Int) throws -> [UInt8] {
        let reference = GraphicsContextMultiContourStrokeReferences.rgba[(scene - 2) * 2 + scale - 1]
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

    private func compareCompletePointRecords(smooth: Bool) throws {
        for scene in scenes {
            for scale in 1...2 {
                let reference = GraphicsContextMultiContourStrokeReferences.points[(scene - 2) * 2 + scale - 1]
                let native = try XCTUnwrap(Data(base64Encoded: reference))
                for factor: CGFloat in [0.25, 1, 2, 16, 128] {
                    let (path, style) = geometry(scene, factor: factor)
                    guard let points = RBStroke.polyline(
                        path, style: style, nonlinear: smooth, pixelScale: Float(factor) * Float(scale),
                        dashBounds: CGRect(x: 0, y: 0, width: 64 / factor, height: 64 / factor)) else {
                        XCTFail("Missing points scene=\(scene) factor=\(factor) scale=\(scale) smooth=\(smooth)")
                        continue
                    }
                    var actual = Data()
                    for point in points {
                        for value in [point.position.x * Float(factor),
                                      point.position.y * Float(factor), point.radius * Float(factor)] {
                            withUnsafeBytes(of: value) { actual.append(contentsOf: $0) }
                        }
                        withUnsafeBytes(of: point.alpha) { actual.append(contentsOf: $0) }
                        withUnsafeBytes(of: point.join) { actual.append(contentsOf: $0) }
                    }
                    XCTAssertEqual(actual, native,
                        "point bytes scene=\(scene) factor=\(factor) scale=\(scale) smooth=\(smooth)")
                }
            }
        }
    }

    func testCompleteMultiContourStrokePointRecords() throws {
        try compareCompletePointRecords(smooth: false)
    }

    func testCompleteSmoothMultiContourStrokePointRecords() throws {
        try compareCompletePointRecords(smooth: true)
    }

    @MainActor
    func testCompleteMultiContourStrokeOutput() async throws {
        try await withGraphicsTestDeviceContext { device in
            defer { retainedDeviceResources = nil }
            for scale: CGFloat in [1, 2] {
                for scene in scenes {
                    let native = try nativeReference(scene: scene, scale: Int(scale))
                    for factor: CGFloat in [0.25, 1, 2, 16, 128] {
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

    func testMultipleContourAdmissionRetainsUnverifiedBoundaries() throws {
        let (path, style) = geometry(3, factor: 1)
        let bounds = CGRect(x: 0, y: 0, width: 64, height: 64)
        var third = path
        third.move(to: CGPoint(x: 8, y: 56))
        third.addLine(to: CGPoint(x: 24, y: 52))
        third.addLine(to: CGPoint(x: 40, y: 56))
        var longer = path
        longer.addLine(to: CGPoint(x: 52, y: 52))
        var nonlinear = path
        nonlinear.addQuadCurve(to: CGPoint(x: 52, y: 52), control: CGPoint(x: 48, y: 40))
        var moveOnly = path
        moveOnly.move(to: CGPoint(x: 8, y: 56))
        var multipleMoveOnly = moveOnly
        multipleMoveOnly.move(to: CGPoint(x: 48, y: 56))
        var fourthMoveOnly = third
        fourthMoveOnly.move(to: CGPoint(x: 48, y: 56))
        var singleOutgoing = moveOnly
        singleOutgoing.addLine(to: CGPoint(x: 24, y: 52))
        var coincident = singleOutgoing
        coincident.addLine(to: CGPoint(x: 24, y: 52))
        var longerCoincident = coincident
        longerCoincident.addLine(to: CGPoint(x: 40, y: 56))
        var curvedCoincident = Path()
        curvedCoincident.move(to: CGPoint(x: 8, y: 56))
        curvedCoincident.addLine(to: CGPoint(x: 8, y: 56))
        curvedCoincident.addQuadCurve(to: CGPoint(x: 24, y: 52),
                                     control: CGPoint(x: 16, y: 48))
        curvedCoincident.move(to: CGPoint(x: 8, y: 16))
        curvedCoincident.addLine(to: CGPoint(x: 24, y: 8))
        curvedCoincident.addLine(to: CGPoint(x: 40, y: 16))
        var multipleCoincident = Path()
        multipleCoincident.move(to: CGPoint(x: 8, y: 56))
        multipleCoincident.addLine(to: CGPoint(x: 8, y: 56))
        multipleCoincident.addLine(to: CGPoint(x: 24, y: 52))
        multipleCoincident.move(to: CGPoint(x: 8, y: 16))
        multipleCoincident.addLine(to: CGPoint(x: 8, y: 16))
        multipleCoincident.addLine(to: CGPoint(x: 24, y: 8))
        multipleCoincident.addLine(to: CGPoint(x: 40, y: 16))
        var moveOnlyAndCoincident = Path()
        moveOnlyAndCoincident.move(to: CGPoint(x: 48, y: 56))
        moveOnlyAndCoincident.move(to: CGPoint(x: 8, y: 56))
        moveOnlyAndCoincident.addLine(to: CGPoint(x: 8, y: 56))
        moveOnlyAndCoincident.addLine(to: CGPoint(x: 24, y: 52))
        var zeroEndCurve = Path()
        zeroEndCurve.move(to: CGPoint(x: 8, y: 56))
        zeroEndCurve.addCurve(to: CGPoint(x: 8, y: 56),
                             control1: CGPoint(x: 10, y: 52),
                             control2: CGPoint(x: 14, y: 52))
        zeroEndCurve.move(to: CGPoint(x: 8, y: 16))
        zeroEndCurve.addLine(to: CGPoint(x: 24, y: 8))
        zeroEndCurve.addLine(to: CGPoint(x: 40, y: 16))
        var fractionalOutgoing = Path()
        let fractionalStart = CGPoint(x: 8.3, y: 56)
        fractionalOutgoing.move(to: fractionalStart)
        fractionalOutgoing.addQuadCurve(to: fractionalStart, control: fractionalStart)
        fractionalOutgoing.addLine(to: CGPoint(x: 24, y: 52))
        fractionalOutgoing.move(to: CGPoint(x: 8, y: 16))
        fractionalOutgoing.addLine(to: CGPoint(x: 24, y: 8))
        fractionalOutgoing.addLine(to: CGPoint(x: 40, y: 16))
        var overflowingConstant = Path()
        let hugeStart = CGPoint(x: CGFloat(Float(2e38)), y: 56)
        overflowingConstant.move(to: hugeStart)
        overflowingConstant.addQuadCurve(to: hugeStart, control: hugeStart)
        overflowingConstant.move(to: CGPoint(x: 8, y: 16))
        overflowingConstant.addLine(to: CGPoint(x: 24, y: 8))
        overflowingConstant.addLine(to: CGPoint(x: 40, y: 16))
        var underflowingEdge = Path()
        underflowingEdge.move(to: CGPoint(x: 0, y: 0.5))
        underflowingEdge.addLine(to: CGPoint(x: 1e-30, y: 0.5))
        XCTAssertEqual(underflowingEdge.currentPoint,
                       CGPoint(x: CGFloat(Float(1e-30)), y: 0.5))
        underflowingEdge.move(to: CGPoint(x: 8, y: 16))
        underflowingEdge.addLine(to: CGPoint(x: 24, y: 8))
        underflowingEdge.addLine(to: CGPoint(x: 40, y: 16))
        var afterClose = path
        afterClose.closeSubpath()
        afterClose.addLine(to: CGPoint(x: 52, y: 52))

        // Every outgoing edge is finite, but the complete closing edge's
        // squared length overflows. Validate the actual final endpoint.
        var overflowingClose = Path()
        overflowingClose.move(to: CGPoint(x: -1e19, y: 0))
        for x: CGFloat in [-1e18, 1e18, 1e19] {
            overflowingClose.addLine(to: CGPoint(x: x, y: 0))
        }
        overflowingClose.closeSubpath()
        overflowingClose.move(to: CGPoint(x: 8, y: 16))
        overflowingClose.addLine(to: CGPoint(x: 24, y: 8))
        overflowingClose.addLine(to: CGPoint(x: 40, y: 16))
        var solidStyle = style
        solidStyle.dash = []
        for smooth in [false, true] {
            XCTAssertNotNil(RBStroke.polyline(third, style: style, nonlinear: smooth, dashBounds: bounds))
            XCTAssertNotNil(RBStroke.polyline(longer, style: style, nonlinear: smooth, dashBounds: bounds))
            XCTAssertNotNil(RBStroke.polyline(singleOutgoing, style: style,
                nonlinear: smooth, dashBounds: bounds))
            XCTAssertNotNil(RBStroke.polyline(moveOnly, style: style,
                nonlinear: smooth, dashBounds: bounds))
            XCTAssertNotNil(RBStroke.polyline(coincident, style: style,
                nonlinear: smooth, dashBounds: bounds))
            if smooth {
                XCTAssertNotNil(RBStroke.polyline(nonlinear, style: style,
                    nonlinear: smooth, dashBounds: bounds))
            } else {
                XCTAssertNil(RBStroke.polyline(nonlinear, style: style,
                    nonlinear: smooth, dashBounds: bounds))
            }
            func compareBoundary(_ path: Path, reference: String) throws {
                let points = try XCTUnwrap(RBStroke.polyline(path, style: style,
                    nonlinear: smooth, dashBounds: bounds))
                var bytes = Data()
                for point in points {
                    for value in [point.position.x, point.position.y, point.radius] {
                        withUnsafeBytes(of: value) { bytes.append(contentsOf: $0) }
                    }
                    withUnsafeBytes(of: point.alpha) { bytes.append(contentsOf: $0) }
                    withUnsafeBytes(of: point.join) { bytes.append(contentsOf: $0) }
                }
                let native = try XCTUnwrap(Data(base64Encoded: reference))
                XCTAssertEqual(bytes, native)
            }
            try compareBoundary(longerCoincident, reference: "AAAAwQAAwEEAAEBAADz9/wAAAEEAAIBBAABAQAA8AQBx3VVBSBFVQQAAQEAAPAEAuO7qQZAiqkAAAEBAADz9/4Ba6z8spZhBAABAQAA8/f+otY5BWEoxQQAAQEAAPAEAAADAQQAAAEEAAEBAADwAACrMwEEqzABBAABAQAA8AQAVZiBCFWaAQQAAQEAAPP3/MiZJQWRMEkAAAEBAADz9/xmT5EEZkyRBAABAQAA8AQDOVAtCm6lWQQAAQEAAPAEAzlRLQs5Uq0EAAEBAADz9/4pwukEU4fRAAABAQAA8/f9FOB1CinB6QQAAQEAAPAEAAAAgQgAAgEEAAEBAADwBAAAAYEIAAMBBAABAQAA8/f8AAIDAAABQQgAAQEAAPP3/AABAQQAAMEIAAEBAADwBALjuikFSRCVCAABAQAA8AQBcdwVCUkQFQgAAQEAAPP3/oNa6QJZSPEIAAEBAADz9/6i1rkGWUhxCAABAQAA8AQAAAOBBAAAQQgAAQEAAPAAAKszgQQozEEIAAEBAADwBABVmMEIKMzBCAABAQAA8/f8Yk4RBjEnyQQAAQEAAPP3/jEkCQsYkGUIAAEBAADwBAM5UG0JnqiVCAABAQAA8AQDOVFtCZ6pFQgAAQEAAPP3/inDaQSOcDkIAAEBAADz9/0U4LUIjnC5CAABAQAA8AQAAADBCAAAwQgAAQEAAPAEAAABwQgAAUEIAAEBAADz9/wAAAMEAAHBCAABAQAA8/f8AAABBAABgQgAAQEAAPAEAOSJdQdwtWkIAAEBAADwBAByR7kHcLUpCAABAQAA8/f/4+ipAFFRlQgAAQEAAPP3/X1+VQRRUVUIAAEBAADwBAAAAwEEAAFBCAABAQAA8AABWs8tBa3ZRQgAAQEAAPAEAq9klQmt2YUIAAEBAADz9/zADZUEzUEZCAABAQAA8/f+YgfJBM1BWQgAAQEAAPAEAx2oUQrIaXUIAAEBAADwBAMdqVEKyGm1CAABAQAA8/f8=")
            if smooth {
                try compareBoundary(curvedCoincident, reference: "qKoqQFVVdUIAAEBAADz9/wAAAEEAAGBCAABAQAA8/v+T2gNBmjdfQgAAQEAAPAIAAABAQQAAU0IAAEBAADwBACBnTEG4pFFCAABAQAA8AQCQM4ZBuKRKQgAAQEAAPP3/gKJXQXahTEIAAEBAADz9/0DRi0F2oUtCAABAQAA8AQAAAKBBAABLQgAAQEAAPAEAAADAQQAAUEIAAEBAADwBAAAA4EEAAFVCAABAQAA8/f8AAADBAADAQQAAQEAAPP3/AAAAQQAAgEEAAEBAADwBAHHdVUFIEVVBAABAQAA8AQC47upBkCKqQAAAQEAAPP3/gFrrPyylmEEAAEBAADz9/6i1jkFYSjFBAABAQAA8AQAAAMBBAAAAQQAAQEAAPAAAKszAQSrMAEEAAEBAADwBABVmIEIVZoBBAABAQAA8/f8yJklBZEwSQAAAQEAAPP3/GZPkQRmTJEEAAEBAADwBAM5UC0KbqVZBAABAQAA8AQDOVEtCzlSrQQAAQEAAPP3/inC6QRTh9EAAAEBAADz9/0U4HUKKcHpBAABAQAA8AQAAACBCAACAQQAAQEAAPAEAVVU1QlRVlUEAAEBAADz9/w==")
            } else {
                XCTAssertNil(RBStroke.polyline(curvedCoincident, style: style,
                    nonlinear: smooth, dashBounds: bounds))
            }
            for (name, unverified) in [("multiple move-only contours", multipleMoveOnly),
                                       ("fourth move-only contour", fourthMoveOnly),
                                       ("multiple coincident contours", multipleCoincident),
                                       ("move-only and coincident contours", moveOnlyAndCoincident),
                                       ("zero endpoint with distinct controls", zeroEndCurve),
                                       ("fractional constant quadratic with outgoing edge", fractionalOutgoing),
                                       ("constant quadratic with overflowing conversion", overflowingConstant),
                                       ("underflowing nonzero edge", underflowingEdge),
                                       ("line after close", afterClose)] {
                XCTAssertNil(RBStroke.polyline(unverified, style: style,
                    nonlinear: smooth, dashBounds: bounds), name)
            }
            XCTAssertNil(RBStroke.polyline(overflowingClose, style: solidStyle,
                nonlinear: smooth, dashBounds: bounds))
            XCTAssertNil(RBStroke.polyline(path, style: style, nonlinear: smooth))
            for join: CGLineJoin in [.round, .bevel] {
                var joined = style
                joined.lineJoin = join
                XCTAssertNotNil(RBStroke.polyline(path, style: joined,
                    nonlinear: smooth, dashBounds: bounds))
                XCTAssertNil(RBStroke.polyline(moveOnly, style: joined,
                    nonlinear: smooth, dashBounds: bounds))
                XCTAssertNil(RBStroke.polyline(coincident, style: joined,
                    nonlinear: smooth, dashBounds: bounds))
            }
            for scale: Float in [0, -1, .infinity, .nan] {
                XCTAssertNil(RBStroke.polyline(path, style: style,
                    nonlinear: smooth, pixelScale: scale, dashBounds: bounds))
            }
            for rejected in [CGRect.null, .infinite, .zero, CGRect(x: 20, y: 20, width: 8, height: 8)] {
                XCTAssertNil(RBStroke.polyline(path, style: style,
                    nonlinear: smooth, dashBounds: rejected))
            }
            for pattern: [CGFloat] in [[7], [7, 0], [7, -5], [7, .infinity], [7, .nan]] {
                var invalid = style
                invalid.dash = pattern
                XCTAssertNil(RBStroke.polyline(path, style: invalid,
                    nonlinear: smooth, dashBounds: bounds))
            }
        }
    }
}
