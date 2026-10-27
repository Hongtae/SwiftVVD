import Foundation
import VVD
import XCTest
@testable import VUI

final class GraphicsContextJoinedNonlinearStrokeTests: XCTestCase {
    private var retainedDeviceResources: AnyObject?

    private func geometry(_ scene: Int, factor: CGFloat) -> (Path, StrokeStyle) {
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: x / factor, y: y / factor)
        }
        let variant = scene - 2
        var path = Path()
        path.move(to: p(8, 48))
        if variant % 2 == 0 {
            path.addQuadCurve(to: p(32, 24), control: p(8, 8))
            path.addQuadCurve(to: p(56, 48), control: p(56, 8))
        } else {
            path.addCurve(to: p(32, 24), control1: p(8, 8), control2: p(16, 8))
            path.addCurve(to: p(56, 48), control1: p(48, 8), control2: p(56, 8))
        }
        let style = StrokeStyle(
            lineWidth: 6 / factor,
            lineCap: [CGLineCap.butt, .round, .square][variant / 6],
            lineJoin: [CGLineJoin.miter, .round, .bevel][variant / 2 % 3])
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
        let resolution = CGSize(width: 64 * scale, height: 64 * scale)
        var context = try XCTUnwrap(GraphicsContext(
            sceneResources: SceneResources(), environment: .init(),
            viewport: CGRect(origin: .zero, size: resolution), contentOffset: .zero,
            contentScaleFactor: scale, resolution: resolution, commandBuffer: commands))
        retainedDeviceResources = context.deviceResources
        context.clear(with: .clear)
        if recorded {
            var recorder = context.recordingContext(size: CGSize(width: 64, height: 64))
            draw(&recorder, scene: scene, factor: factor)
            recorder.recording!.moveContents().draw(in: context)
        } else {
            draw(&context, scene: scene, factor: factor)
        }
        let done = expectation(description: "joined nonlinear curve readback")
        commands.addCompletedHandler { _ in done.fulfill() }
        XCTAssertNoThrow(try commands.commit())
        wait(for: [done], timeout: 10)
        let pixels = try readGraphicsRGBA8(context.backdrop, device: device)
        if let directory = ProcessInfo.processInfo.environment["VUI_JOINED_NONLINEAR_STROKE_CAPTURE_DIRECTORY"] {
            try Data(pixels).write(to: URL(fileURLWithPath: directory).appendingPathComponent(
                "scene-\(scene)-factor-\(factor)-scale-\(scale)-recorded-\(recorded).rgba"))
        }
        return pixels
    }

    private func nativeReference(scene: Int, scale: Int) throws -> [UInt8] {
        let compressed = try XCTUnwrap(Data(base64Encoded:
            GraphicsContextJoinedNonlinearStrokeReferences.rgba[(scene - 2) * 2 + scale - 1]))
        let stream = OutputStream.toMemory()
        guard case .success = decompress(input: InputStream(data: compressed),
                                         output: stream, algorithm: .zstd) else {
            XCTFail("Invalid joined nonlinear stroke reference")
            return []
        }
        let data = try XCTUnwrap(stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data)
        XCTAssertEqual(data.count, 64 * 64 * scale * scale * 4)
        return Array(data)
    }

    func testCompleteJoinedNonlinearPointRecords() throws {
        for scene in 2..<20 {
            for scale in 1...2 {
                let native = try XCTUnwrap(Data(base64Encoded:
                    GraphicsContextJoinedNonlinearStrokeReferences.points[(scene - 2) * 2 + scale - 1]))
                for factor: CGFloat in [1, 2, 16, 128] {
                    let (path, style) = geometry(scene, factor: factor)
                    let points = try XCTUnwrap(RBStroke.polyline(
                        path, style: style, nonlinear: true, pixelScale: Float(factor) * Float(scale)))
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
                        "point bytes scene=\(scene) factor=\(factor) scale=\(scale)")
                }
            }
        }
    }

    func testJoinedInputsRespectSupportedContourBoundary() {
        let (curves, style) = geometry(2, factor: 1)
        var closed = curves
        closed.closeSubpath()
        XCTAssertNil(RBStroke.polyline(closed, style: style, nonlinear: true))

        var mixed = Path()
        mixed.move(to: CGPoint(x: 8, y: 48))
        mixed.addQuadCurve(to: CGPoint(x: 32, y: 24), control: CGPoint(x: 8, y: 8))
        mixed.addLine(to: CGPoint(x: 56, y: 48))
        XCTAssertNotNil(RBStroke.polyline(mixed, style: style, nonlinear: true))

        var threeCurves = curves
        threeCurves.addQuadCurve(to: CGPoint(x: 40, y: 56), control: CGPoint(x: 48, y: 56))
        XCTAssertNil(RBStroke.polyline(threeCurves, style: style, nonlinear: true))

        var dashed = style
        dashed.dash = [6, 4]
        XCTAssertNil(RBStroke.polyline(
            curves, style: dashed, nonlinear: true, dashBounds: CGRect(x: 0, y: 0, width: 64, height: 64)))
    }

    @MainActor
    func testCompleteJoinedNonlinearOutput() async throws {
        try await withGraphicsTestDeviceContext { device in
            defer { retainedDeviceResources = nil }
            for scene in 2..<20 {
                for scale: CGFloat in [1, 2] {
                    let native = try nativeReference(scene: scene, scale: Int(scale))
                    for factor: CGFloat in [1, 2, 16, 128] {
                        let immediate = try render(scene, factor: factor, scale: scale,
                                                   recorded: false, device: device)
                        let replayed = try render(scene, factor: factor, scale: scale,
                                                  recorded: true, device: device)
                        XCTAssertEqual(immediate, replayed)
                        let maximum = zip(immediate, native).map { abs(Int($0) - Int($1)) }.max() ?? 0
                        XCTAssertLessThanOrEqual(maximum, 2,
                            "complete joined nonlinear stroke scene=\(scene) factor=\(factor) scale=\(scale)")
                    }
                }
            }
        }
    }
}
