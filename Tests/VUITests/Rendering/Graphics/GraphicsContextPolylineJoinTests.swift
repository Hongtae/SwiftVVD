import Foundation
import VVD
import XCTest
@testable import VUI

final class GraphicsContextPolylineJoinTests: XCTestCase {
    private var retainedDeviceResources: AnyObject?

    private let scenes = Array(2..<20) + [26]

    private func logicalSize(_ scene: Int) -> CGSize {
        CGSize(width: 64, height: scene == 26 ? 48 : 64)
    }

    private func geometry(_ scene: Int, factor: CGFloat) -> (Path, StrokeStyle) {
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: x / factor, y: y / factor)
        }
        let variant = scene - 2
        var path = Path()
        if scene == 26 {
            path.move(to: p(16, 24))
            path.addLine(to: p(48, 24))
            path.addLine(to: p(48, 40))
            return (path, StrokeStyle(lineWidth: 8 / factor, lineCap: .round, lineJoin: .round))
        }
        path.move(to: p(8, 24))
        path.addLine(to: p(32, 24))
        path.addLine(to: variant % 2 == 0 ? p(32, 48) : p(16, 44))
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
        let done = expectation(description: "polyline join readback")
        commands.addCompletedHandler { _ in done.fulfill() }
        XCTAssertNoThrow(try commands.commit())
        wait(for: [done], timeout: 10)
        let pixels = try readGraphicsRGBA8(context.backdrop, device: device)
        if let directory = ProcessInfo.processInfo.environment["VUI_POLYLINE_JOIN_CAPTURE_DIRECTORY"] {
            try Data(pixels).write(to: URL(fileURLWithPath: directory).appendingPathComponent(
                "scene-\(scene)-factor-\(factor)-scale-\(scale)-recorded-\(recorded).rgba"))
        }
        return pixels
    }

    private func nativeReference(scene: Int, scale: Int) throws -> [UInt8] {
        let reference = scene == 26 ? GraphicsContextPolylineJoinReferences.legacyRGBA[scale - 1] :
            GraphicsContextPolylineJoinReferences.rgba[(scene - 2) * 2 + scale - 1]
        let compressed = try XCTUnwrap(Data(base64Encoded: reference))
        let stream = OutputStream.toMemory()
        guard case .success = decompress(input: InputStream(data: compressed),
                                         output: stream, algorithm: .zstd) else {
            XCTFail("Invalid polyline join reference")
            return []
        }
        let data = try XCTUnwrap(stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data)
        XCTAssertEqual(data.count, Int(logicalSize(scene).width * logicalSize(scene).height) * scale * scale * 4)
        return Array(data)
    }

    func testPolylineInputsRespectSupportedContourBoundary() {
        let (path, style) = geometry(10, factor: 1)
        var closed = path
        closed.closeSubpath()
        var larger = path
        larger.addLine(to: CGPoint(x: 56, y: 48))
        larger.addLine(to: CGPoint(x: 56, y: 56))
        var dashed = style
        dashed.dash = [6, 4]
        var thinner = style
        thinner.lineWidth = 0.5
        for smooth in [false, true] {
            XCTAssertNotNil(RBStroke.polyline(closed, style: style, nonlinear: smooth))
            XCTAssertNotNil(RBStroke.polyline(larger, style: style, nonlinear: smooth))
            XCTAssertNil(RBStroke.polyline(path, style: dashed, nonlinear: smooth))
            for pixelScale: Float in [0, -1, .infinity, .nan] {
                XCTAssertNil(RBStroke.polyline(path, style: style, nonlinear: smooth, pixelScale: pixelScale))
            }
            var butt = style
            butt.lineCap = .butt
            XCTAssertNotNil(RBStroke.polyline(larger, style: butt, nonlinear: smooth, pixelScale: 0.5))
            var curve = Path()
            curve.move(to: CGPoint(x: 8, y: 24))
            curve.addCurve(to: CGPoint(x: 48, y: 40), control1: CGPoint(x: 20, y: 8),
                           control2: CGPoint(x: 36, y: 48))
            XCTAssertNil(RBStroke.polyline(curve, style: style, nonlinear: smooth, pixelScale: 0.5))
            XCTAssertNil(RBStroke.polyline(path, style: thinner, nonlinear: smooth))
        }
    }

    @MainActor
    func testCompletePolylineJoinOutput() async throws {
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
                            "join scene=\(scene) factor=\(factor) scale=\(scale)")
                        XCTAssertTrue(immediate == replayed, "join scene=\(scene) replay differs")
                    }
                }
            }
        }
    }
}
