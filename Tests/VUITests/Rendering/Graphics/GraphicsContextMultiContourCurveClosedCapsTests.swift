import Foundation
import VVD
import XCTest
@testable import VUI

final class GraphicsContextMultiContourCurveClosedCapsTests: XCTestCase {
    private var retainedDeviceResources: AnyObject?

    private let scenes = Array(2..<74)

    private func logicalSize(_ scene: Int) -> CGSize {
        CGSize(width: 64, height: 64)
    }

    private func geometry(_ scene: Int, factor: CGFloat) -> (Path, StrokeStyle) {
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: x / factor, y: y / factor)
        }
        let variant = (scene - 2) % 6
        let closure = ((scene - 2) % 24) / 6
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
            if closure & (1 << index) != 0 { path.closeSubpath() }
            contours.append(path)
        }
        let style = StrokeStyle(
            lineWidth: 6 / factor,
            lineCap: [CGLineCap.butt, .round, .square][(scene - 2) / 24],
            lineJoin: .miter,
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
        if let directory = ProcessInfo.processInfo.environment["VUI_MULTI_CONTOUR_CURVE_CLOSED_CAPS_CAPTURE_DIRECTORY"] {
            try Data(pixels).write(to: URL(fileURLWithPath: directory).appendingPathComponent(
                "scene-\(scene)-factor-\(factor)-scale-\(scale)-recorded-\(recorded).rgba"))
        }
        return pixels
    }

    private func nativeReference(scene: Int, factor: CGFloat, scale: Int) throws -> [UInt8] {
        let factorIndex = try XCTUnwrap([CGFloat(0.25), 1, 2, 16, 128].firstIndex(of: factor))
        let index = GraphicsContextMultiContourCurveClosedCapsReferences.rgbaIndices[
            (scene - 2) * 10 + (scale - 1) * 5 + factorIndex]
        let reference = GraphicsContextMultiContourCurveClosedCapsReferences.rgba[index]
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

    @MainActor
    func testCompleteMultiContourCurveClosedCapsOutput() async throws {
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
