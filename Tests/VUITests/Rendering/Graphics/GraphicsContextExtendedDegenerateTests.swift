import Foundation
import VVD
import XCTest
@testable import VUI

final class GraphicsContextExtendedDegenerateTests: XCTestCase {
    private var retainedDeviceResources: AnyObject?
    private let scenes = Array(2..<3458)
    private func logicalSize(_ scene: Int) -> CGSize { CGSize(width: 64, height: 64) }

    private func geometry(_ scene: Int, factor: CGFloat) -> (Path, Path, StrokeStyle, Bool) {
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: x / factor, y: y / factor)
        }
        let singleEdge = scene >= 1730
        let variant = (scene - 2) % 1728
        let shape = variant / 288
        let companionKind = variant / 72 % 4
        let reversed = variant / 36 % 2 != 0
        let closure = variant / 9 % 4
        let cap = variant / 3 % 3
        let dash = variant % 3
        let start = p(8, 56)
        let end = p(24, 52)
        var degenerate = Path()
        degenerate.move(to: start)
        switch shape {
        case 0:
            degenerate.addLine(to: start)
            degenerate.addLine(to: end)
            degenerate.addLine(to: p(40, 60))
            degenerate.addLine(to: p(56, 52))
        case 1:
            degenerate.addLine(to: end)
            degenerate.addLine(to: end)
            degenerate.addLine(to: p(40, 60))
            degenerate.addLine(to: p(40, 60))
            degenerate.addLine(to: p(56, 52))
        case 2:
            degenerate.addQuadCurve(to: start, control: start)
            degenerate.addLine(to: end)
        case 3:
            degenerate.addLine(to: start)
            degenerate.addQuadCurve(to: p(56, 52), control: p(32, 40))
        case 4:
            degenerate.addQuadCurve(to: end, control: p(12, 40))
            degenerate.addLine(to: end)
        case 5:
            degenerate.addCurve(to: start, control1: start, control2: start)
            degenerate.addCurve(to: p(56, 52),
                                control1: p(20, 36), control2: p(44, 64))
            degenerate.addCurve(to: p(56, 52),
                                control1: p(56, 52), control2: p(56, 52))
        default: preconditionFailure("Unknown extended degenerate contour")
        }
        if closure & 1 != 0 { degenerate.closeSubpath() }
        var companion = Path()
        companion.move(to: p(8, 16))
        if singleEdge {
            if companionKind == 0 || companionKind == 3 {
                companion.addLine(to: p(40, 16))
            }
        } else {
            companion.addLine(to: p(24, 8))
            companion.addLine(to: p(40, 16))
        }
        if companionKind == 1 {
            companion.addQuadCurve(to: p(52, 24), control: p(48, 12))
        } else if companionKind == 2 {
            companion.addCurve(to: p(52, 24),
                               control1: p(42, 14), control2: p(48, 20))
        }
        if closure & 2 != 0 { companion.closeSubpath() }
        if companionKind == 3 {
            companion.move(to: p(12, 44))
            if !singleEdge { companion.addLine(to: p(28, 36)) }
            companion.addLine(to: p(44, 44))
            if closure & 2 != 0 { companion.closeSubpath() }
        }
        let style = StrokeStyle(
            lineWidth: 6 / factor,
            lineCap: [CGLineCap.butt, .round, .square][cap],
            lineJoin: .miter,
            dash: dash == 0 ? [] : [7 / factor, 5 / factor],
            dashPhase: dash == 0 ? 0 : (dash == 1 ? 1 : 8) / factor)
        return (degenerate, companion, style, reversed)
    }

    private func combined(_ degenerate: Path, _ companion: Path, reversed: Bool) -> Path {
        var path = reversed ? companion : degenerate
        path.addPath(reversed ? degenerate : companion)
        return path
    }

    private func draw(_ context: inout GraphicsContext, scene: Int, factor: CGFloat) {
        context.scaleBy(x: factor, y: factor)
        let (degenerate, companion, style, reversed) = geometry(scene, factor: factor)
        context.stroke(combined(degenerate, companion, reversed: reversed),
                       with: .color(.white), style: style)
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
        if let directory = ProcessInfo.processInfo.environment["VUI_EXTENDED_DEGENERATE_CAPTURE_DIRECTORY"] {
            try Data(pixels).write(to: URL(fileURLWithPath: directory).appendingPathComponent(
                "scene-\(scene)-factor-\(factor)-scale-\(scale)-recorded-\(recorded).rgba"))
        }
        return pixels
    }

    private func nativeReference(scene: Int, factor: CGFloat, scale: Int) throws -> [UInt8] {
        precondition(factor == 1 && scale == 1)
        let index = GraphicsContextExtendedDegenerateReferences.rgbaIndices[scene - 2]
        let reference = GraphicsContextExtendedDegenerateReferences.rgba[index]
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
    func testCompleteExtendedDegeneratePointRecords() async throws {
        for (ordinal, scene) in GraphicsContextExtendedDegenerateReferences.pointScenes.enumerated() {
            let index = GraphicsContextExtendedDegenerateReferences.pointIndices[ordinal]
            let native = try XCTUnwrap(Data(base64Encoded:
                GraphicsContextExtendedDegenerateReferences.points[index]))
            let (degenerate, companion, style, reversed) = geometry(scene, factor: 1)
            let path = combined(degenerate, companion, reversed: reversed)
            guard let points = RBStroke.polyline(path, style: style, nonlinear: true,
                dashBounds: CGRect(x: 0, y: 0, width: 64, height: 64)) else {
                XCTFail("Missing points scene=\(scene)")
                continue
            }
            var actual = Data()
            for point in points {
                for value in [point.position.x, point.position.y, point.radius] {
                    withUnsafeBytes(of: value) { actual.append(contentsOf: $0) }
                }
                withUnsafeBytes(of: point.alpha) { actual.append(contentsOf: $0) }
                withUnsafeBytes(of: point.join) { actual.append(contentsOf: $0) }
            }
            if let directory = ProcessInfo.processInfo.environment["VUI_EXTENDED_DEGENERATE_POINT_DIRECTORY"] {
                try actual.write(to: URL(fileURLWithPath: directory).appendingPathComponent(
                    "scene-\(scene)-factor-1.0-scale-1.0.points"))
            }
            XCTAssertEqual(actual, native, "point bytes scene=\(scene)")
        }
    }

    @MainActor
    func testCompleteExtendedDegenerateOutput() async throws {
        try await withGraphicsTestDeviceContext { device in
            defer { retainedDeviceResources = nil }
            for scale: CGFloat in [1] {
                for scene in scenes {
                    for factor: CGFloat in [1] {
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
