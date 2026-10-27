import Foundation
import VVD
import XCTest
@testable import VUI

final class GraphicsContextLimitedMiterStrokeTests: XCTestCase {
    private var retainedDeviceResources: AnyObject?

    private func geometry(_ scene: Int, order: Int, factor: CGFloat) -> (Path, StrokeStyle) {
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: x / factor, y: y / factor)
        }
        let variant = scene - 2
        var path = Path()
        if order == 0 {
            path.move(to: p(8, 48))
            path.addLine(to: p(32, 48))
            if variant % 2 == 0 {
                path.addQuadCurve(to: p(56, 16), control: p(32, 24))
            } else {
                path.addCurve(to: p(56, 16), control1: p(32, 24), control2: p(48, 16))
            }
        } else {
            path.move(to: p(8, 16))
            if variant % 2 == 0 {
                path.addQuadCurve(to: p(32, 48), control: p(32, 24))
            } else {
                path.addCurve(to: p(32, 48), control1: p(16, 16), control2: p(32, 24))
            }
            path.addLine(to: p(56, 48))
        }
        return (path, StrokeStyle(
            lineWidth: 6 / factor,
            lineCap: [CGLineCap.butt, .round, .square][variant / 8],
            lineJoin: .miter,
            miterLimit: [CGFloat(10), 2, 1.4, 0.5][variant / 2 % 4]))
    }

    private func draw(_ context: inout GraphicsContext, scene: Int, order: Int, factor: CGFloat) {
        context.scaleBy(x: factor, y: factor)
        let (path, style) = geometry(scene, order: order, factor: factor)
        context.stroke(path, with: .color(.white), style: style)
    }

    private func render(_ scene: Int, order: Int, factor: CGFloat, scale: CGFloat,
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
            draw(&recorder, scene: scene, order: order, factor: factor)
            recorder.recording!.moveContents().draw(in: context)
        } else {
            draw(&context, scene: scene, order: order, factor: factor)
        }
        let done = expectation(description: "limited miter stroke readback")
        commands.addCompletedHandler { _ in done.fulfill() }
        XCTAssertNoThrow(try commands.commit())
        wait(for: [done], timeout: 10)
        let pixels = try readGraphicsRGBA8(context.backdrop, device: device)
        if let directory = ProcessInfo.processInfo.environment["VUI_LIMITED_MITER_STROKE_CAPTURE_DIRECTORY"] {
            try Data(pixels).write(to: URL(fileURLWithPath: directory).appendingPathComponent(
                "order-\(order)-scene-\(scene)-factor-\(factor)-scale-\(scale)-recorded-\(recorded).rgba"))
        }
        return pixels
    }

    private func nativeReference(scene: Int, order: Int, scale: Int) throws -> [UInt8] {
        let index = order * 48 + (scene - 2) * 2 + scale - 1
        let compressed = try XCTUnwrap(Data(base64Encoded:
            GraphicsContextLimitedMiterStrokeReferences.rgba[index]))
        let stream = OutputStream.toMemory()
        guard case .success = decompress(input: InputStream(data: compressed),
                                         output: stream, algorithm: .zstd) else {
            XCTFail("Invalid limited miter stroke reference")
            return []
        }
        let data = try XCTUnwrap(stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data)
        XCTAssertEqual(data.count, 64 * 64 * scale * scale * 4)
        return Array(data)
    }

    func testLimitedMiterInputsRespectSupportedContourBoundary() {
        for order in 0...1 {
            let (path, style) = geometry(2, order: order, factor: 1)
            var closed = path
            closed.closeSubpath()
            XCTAssertNil(RBStroke.polyline(closed, style: style, nonlinear: true))
            var longer = path
            longer.addLine(to: CGPoint(x: 60, y: 56))
            XCTAssertNil(RBStroke.polyline(longer, style: style, nonlinear: true))
            var dashed = style
            dashed.dash = [6, 4]
            XCTAssertNil(RBStroke.polyline(
                path, style: dashed, nonlinear: true, dashBounds: CGRect(x: 0, y: 0, width: 64, height: 64)))
        }
        var curves = Path()
        curves.move(to: CGPoint(x: 8, y: 48))
        curves.addQuadCurve(to: CGPoint(x: 32, y: 24), control: CGPoint(x: 8, y: 8))
        curves.addQuadCurve(to: CGPoint(x: 56, y: 48), control: CGPoint(x: 56, y: 8))
        XCTAssertNotNil(RBStroke.polyline(
            curves, style: StrokeStyle(lineWidth: 6, miterLimit: 0.5), nonlinear: true))
    }

    @MainActor
    func testCompleteLimitedMiterOutput() async throws {
        try await withGraphicsTestDeviceContext { device in
            defer { retainedDeviceResources = nil }
            for order in 0...1 {
                for scene in 2..<26 {
                    for scale: CGFloat in [1, 2] {
                        let native = try nativeReference(scene: scene, order: order, scale: Int(scale))
                        for factor: CGFloat in [1, 2, 16, 128] {
                            let immediate = try render(scene, order: order, factor: factor, scale: scale,
                                                       recorded: false, device: device)
                            let replayed = try render(scene, order: order, factor: factor, scale: scale,
                                                      recorded: true, device: device)
                            XCTAssertEqual(immediate, replayed)
                            let maximum = zip(immediate, native).map { abs(Int($0) - Int($1)) }.max() ?? 0
                            XCTAssertLessThanOrEqual(maximum, 2,
                                "complete limited miter stroke order=\(order) scene=\(scene) factor=\(factor) scale=\(scale)")
                        }
                    }
                }
            }
        }
    }
}
