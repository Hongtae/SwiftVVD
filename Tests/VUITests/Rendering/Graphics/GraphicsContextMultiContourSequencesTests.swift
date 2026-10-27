import Foundation
import VVD
import XCTest
@testable import VUI

final class GraphicsContextMultiContourSequencesTests: XCTestCase {
    private var retainedDeviceResources: AnyObject?

    private let scenes = Array(2..<146)

    private func logicalSize(_ scene: Int) -> CGSize {
        CGSize(width: 64, height: 64)
    }

    private func geometry(_ scene: Int, factor: CGFloat) -> (Path, StrokeStyle) {
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: x / factor, y: y / factor)
        }
        let kind = ((scene - 2) % 12) / 3
        let closure = ((scene - 2) % 48) / 12
        let dash = (scene - 2) % 3
        let sequences = [[0, 1], [0, 2], [1, 2], [0, 1, 2]]
        let positions: [[(CGFloat, CGFloat)]] = kind == 3 ? [
            [(8, 18), (20, 10), (36, 22), (54, 14)],
            [(10, 42), (22, 52), (38, 40), (54, 48)]
        ] : [
            [(8, 18), (28, 10), (52, 22)],
            [(10, 42), (30, 52), (54, 40)]
        ]
        var contours: [Path] = []
        for (index, vertices) in positions.enumerated() {
            var path = Path()
            path.move(to: p(vertices[0].0, vertices[0].1))
            let commands = index == 0 ? sequences[kind] : Array(sequences[kind].reversed())
            for segment in commands.indices {
                let start = vertices[segment]
                let end = vertices[segment + 1]
                let dx = end.0 - start.0
                let dy = end.1 - start.1
                switch commands[segment] {
                case 0:
                    path.addLine(to: p(end.0, end.1))
                case 1:
                    path.addQuadCurve(to: p(end.0, end.1),
                                      control: p(start.0 + dx * 0.5 - dy * 0.5,
                                                 start.1 + dy * 0.5 + dx * 0.5))
                default:
                    path.addCurve(to: p(end.0, end.1),
                                  control1: p(start.0 + dx * 0.25 - dy * 0.25,
                                              start.1 + dy * 0.25 + dx * 0.25),
                                  control2: p(start.0 + dx * 0.75 + dy * 0.25,
                                              start.1 + dy * 0.75 - dx * 0.25))
                }
            }
            if closure & (1 << index) != 0 { path.closeSubpath() }
            contours.append(path)
        }
        let style = StrokeStyle(
            lineWidth: 6 / factor,
            lineCap: [CGLineCap.butt, .round, .square][(scene - 2) / 48],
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
        if let directory = ProcessInfo.processInfo.environment["VUI_MULTI_CONTOUR_SEQUENCES_CAPTURE_DIRECTORY"] {
            try Data(pixels).write(to: URL(fileURLWithPath: directory).appendingPathComponent(
                "scene-\(scene)-factor-\(factor)-scale-\(scale)-recorded-\(recorded).rgba"))
        }
        return pixels
    }

    private func nativeReference(scene: Int, factor: CGFloat, scale: Int) throws -> [UInt8] {
        let factorIndex = try XCTUnwrap([CGFloat(0.25), 1, 2, 16, 128].firstIndex(of: factor))
        let index = GraphicsContextMultiContourSequencesReferences.rgbaIndices[
            (scene - 2) * 10 + (scale - 1) * 5 + factorIndex]
        let reference = GraphicsContextMultiContourSequencesReferences.rgba[index]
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
    func testCompleteMultiContourSequencesOutput() async throws {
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
