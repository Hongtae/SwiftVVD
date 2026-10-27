import Foundation
import VVD
import XCTest
@testable import VUI

final class GraphicsContextClosedLineEndpointTests: XCTestCase {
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
        let dashed = variant / 9 % 2 != 0
        let singleLine = variant / 18 != 0
        var path = Path()
        path.move(to: p(8, 32))
        if singleLine {
            path.addLine(to: p(56, 32))
        } else {
            path.addLine(to: p(32, 8))
            path.addLine(to: p(56, 32))
            path.addLine(to: p(8, 32))
        }
        path.closeSubpath()
        let style = StrokeStyle(
            lineWidth: 6 / factor,
            lineCap: [CGLineCap.butt, .round, .square][variant / 3 % 3],
            lineJoin: [CGLineJoin.miter, .round, .bevel][variant % 3],
            dash: dashed ? [6 / factor, 4 / factor] : [],
            dashPhase: dashed ? 2 / factor : 0)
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
        let done = expectation(description: "closed endpoint readback")
        commands.addCompletedHandler { _ in done.fulfill() }
        XCTAssertNoThrow(try commands.commit())
        wait(for: [done], timeout: 10)
        let pixels = try readGraphicsRGBA8(context.backdrop, device: device)
        if let directory = ProcessInfo.processInfo.environment["VUI_CLOSED_LINE_ENDPOINT_CAPTURE_DIRECTORY"] {
            try Data(pixels).write(to: URL(fileURLWithPath: directory).appendingPathComponent(
                "scene-\(scene)-factor-\(factor)-scale-\(scale)-recorded-\(recorded).rgba"))
        }
        return pixels
    }

    private func nativeReference(scene: Int, scale: Int) throws -> [UInt8] {
        let reference = GraphicsContextClosedLineEndpointReferences.rgba[(scene - 2) * 2 + scale - 1]
        let compressed = try XCTUnwrap(Data(base64Encoded: reference))
        let stream = OutputStream.toMemory()
        guard case .success = decompress(input: InputStream(data: compressed),
                                         output: stream, algorithm: .zstd) else {
            XCTFail("Invalid closed endpoint reference")
            return []
        }
        let data = try XCTUnwrap(stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data)
        XCTAssertEqual(data.count, Int(logicalSize(scene).width * logicalSize(scene).height) * scale * scale * 4)
        return Array(data)
    }

    func testClosedLineEndpointInputsRespectSupportedContourBoundary() {
        let (path, style) = geometry(11, factor: 1)
        let bounds = CGRect(x: 0, y: 0, width: 64, height: 64)
        var multiple = path
        multiple.move(to: CGPoint(x: 12, y: 12))
        multiple.addLine(to: CGPoint(x: 24, y: 12))
        var thinner = style
        thinner.lineWidth = 0.5
        var nonlinear = Path()
        nonlinear.move(to: CGPoint(x: 8, y: 32))
        nonlinear.addQuadCurve(to: CGPoint(x: 20, y: 16), control: CGPoint(x: 12, y: 16))
        nonlinear.addQuadCurve(to: CGPoint(x: 36, y: 48), control: CGPoint(x: 28, y: 48))
        nonlinear.addQuadCurve(to: CGPoint(x: 56, y: 32), control: CGPoint(x: 48, y: 32))
        nonlinear.closeSubpath()
        var empty = Path()
        empty.move(to: CGPoint(x: 8, y: 32))
        empty.closeSubpath()
        var coincident = Path()
        coincident.move(to: CGPoint(x: 8, y: 32))
        coincident.addLine(to: CGPoint(x: 8, y: 32))
        coincident.closeSubpath()
        var open = Path()
        open.move(to: CGPoint(x: 8, y: 32))
        open.addLine(to: CGPoint(x: 56, y: 32))
        for smooth in [false, true] {
            XCTAssertNil(RBStroke.polyline(empty, style: style, nonlinear: smooth, dashBounds: bounds))
            XCTAssertNil(RBStroke.polyline(coincident, style: style, nonlinear: smooth, dashBounds: bounds))
            XCTAssertNil(RBStroke.polyline(open, style: StrokeStyle(lineWidth: 6, lineCap: .round),
                nonlinear: smooth))
            XCTAssertNil(RBStroke.polyline(path, style: style, nonlinear: smooth))
            XCTAssertNotNil(RBStroke.polyline(multiple, style: style, nonlinear: smooth, dashBounds: bounds))
            for pixelScale: Float in [0, -1, .infinity, .nan] {
                XCTAssertNil(RBStroke.polyline(path, style: style, nonlinear: smooth,
                    pixelScale: pixelScale, dashBounds: bounds))
            }
            XCTAssertNil(RBStroke.polyline(nonlinear, style: style, nonlinear: smooth, dashBounds: bounds))
            XCTAssertNil(RBStroke.polyline(nonlinear, style: style, nonlinear: smooth,
                pixelScale: 0.5, dashBounds: bounds))
            XCTAssertNil(RBStroke.polyline(path, style: thinner, nonlinear: smooth, dashBounds: bounds))
            for rejected in [CGRect.null, .infinite, .zero, CGRect(x: 16, y: 16, width: 16, height: 16)] {
                XCTAssertNil(RBStroke.polyline(path, style: style, nonlinear: smooth, dashBounds: rejected))
            }
            for pattern: [CGFloat] in [[6], [6, 0], [6, -4], [6, .nan], [6, .infinity]] {
                var invalid = style
                invalid.dash = pattern
                XCTAssertNil(RBStroke.polyline(path, style: invalid, nonlinear: smooth, dashBounds: bounds))
            }
            for phase: CGFloat in [.nan, .infinity] {
                var invalid = style
                invalid.dashPhase = phase
                XCTAssertNil(RBStroke.polyline(path, style: invalid, nonlinear: smooth, dashBounds: bounds))
            }
        }
    }

    @MainActor
    func testCompleteClosedLineEndpointOutput() async throws {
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
                            "closed endpoint scene=\(scene) factor=\(factor) scale=\(scale)")
                        XCTAssertTrue(immediate == replayed, "closed endpoint scene=\(scene) replay differs")
                    }
                }
            }
        }
    }
}
