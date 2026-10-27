import Foundation
import VVD
import XCTest
@testable import VUI

final class GraphicsContextMultiContourMixedTests: XCTestCase {
    private var retainedDeviceResources: AnyObject?

    private let scenes = Array(2..<18)

    private func logicalSize(_ scene: Int) -> CGSize {
        CGSize(width: 64, height: 64)
    }

    private func geometry(_ scene: Int, factor: CGFloat) -> (Path, StrokeStyle) {
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: x / factor, y: y / factor)
        }
        let variant = scene - 2
        let family = variant / 2
        let dashed = variant % 2 == 1
        let longFirst: [(CGFloat, CGFloat)] = [(8, 16), (24, 8), (40, 16)]
        let longSecond: [(CGFloat, CGFloat)] = [(12, 44), (28, 36), (44, 44)]
        let shortFirst: [(CGFloat, CGFloat)] = [(8, 16), (40, 16)]
        let shortSecond: [(CGFloat, CGFloat)] = [(12, 44), (56, 56)]
        let positions: [[(CGFloat, CGFloat)]]
        var closedFirst = [2, 3, 5].contains(family)
        var style = StrokeStyle(
            lineWidth: 6 / factor, lineCap: .butt, lineJoin: .miter,
            dash: dashed ? [7 / factor, 5 / factor] : [],
            dashPhase: dashed ? 1 / factor : 0)
        switch scene {
        case 14, 16, 17:
            let lineCount = scene == 14 ? 4 : 8
            var vertices: [(CGFloat, CGFloat)] = [(8, 32)]
            for index in 1...lineCount {
                let x = 8 + CGFloat(index) * 48 / CGFloat(lineCount)
                let y: CGFloat = index == lineCount ? 32 : (index % 2 == 0 ? 48 : 16)
                vertices.append((x, y))
            }
            positions = [vertices, [(12, 12), (24, 12)]]
            closedFirst = scene != 17
            style = StrokeStyle(lineWidth: 6 / factor, lineCap: .butt,
                                lineJoin: scene == 14 ? .miter : .round,
                                dash: scene == 14 ? [6 / factor, 4 / factor] : [],
                                dashPhase: scene == 14 ? 2 / factor : 0)
        case 15:
            positions = [[(8, 32), (32, 8), (56, 32), (8, 32)],
                         [(12, 12), (24, 12)]]
            closedFirst = true
            style = StrokeStyle(lineWidth: 6 / factor, lineCap: .butt,
                                lineJoin: .miter, dash: [6 / factor, 4 / factor],
                                dashPhase: 2 / factor)
        default:
            switch family {
            case 0, 2:
                positions = [shortFirst, longSecond]
            case 1, 3:
                positions = [longFirst, shortSecond]
            case 4:
                positions = [longFirst, longSecond, [(8, 56), (24, 52)]]
            case 5:
                positions = [[(8, 10), (40, 10)],
                             [(12, 30), (28, 22), (44, 30)],
                             [(8, 50), (24, 42), (40, 50)]]
            default:
                preconditionFailure("Unknown mixed-contour input")
            }
        }
        var contours: [Path] = []
        for (index, vertices) in positions.enumerated() {
            var path = Path()
            path.move(to: p(vertices[0].0, vertices[0].1))
            for vertex in vertices.dropFirst() {
                path.addLine(to: p(vertex.0, vertex.1))
            }
            if index == 0 && closedFirst {
                path.closeSubpath()
            }
            contours.append(path)
        }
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
        if let directory = ProcessInfo.processInfo.environment["VUI_MULTI_CONTOUR_MIXED_CAPTURE_DIRECTORY"] {
            try Data(pixels).write(to: URL(fileURLWithPath: directory).appendingPathComponent(
                "scene-\(scene)-factor-\(factor)-scale-\(scale)-recorded-\(recorded).rgba"))
        }
        return pixels
    }

    private func nativeReference(scene: Int, factor: CGFloat, scale: Int) throws -> [UInt8] {
        let factorIndex = try XCTUnwrap([CGFloat(0.25), 1, 2, 16, 128].firstIndex(of: factor))
        let index = GraphicsContextMultiContourMixedReferences.rgbaIndices[
            (scene - 2) * 10 + (scale - 1) * 5 + factorIndex]
        let reference = GraphicsContextMultiContourMixedReferences.rgba[index]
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
    func testCompleteMultiContourMixedOutput() async throws {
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
