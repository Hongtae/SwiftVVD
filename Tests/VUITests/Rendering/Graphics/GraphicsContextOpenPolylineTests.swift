import Foundation
import VVD
import XCTest
@testable import VUI

final class GraphicsContextOpenPolylineTests: XCTestCase {
    private var retainedDeviceResources: AnyObject?

    private let scenes = Array(2..<29)

    private func logicalSize(_ scene: Int) -> CGSize {
        CGSize(width: 64, height: 64)
    }

    private func geometry(_ scene: Int, factor: CGFloat) -> (Path, StrokeStyle) {
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: x / factor, y: y / factor)
        }
        let variant = scene - 2
        let lineCount = [4, 8, 16][variant / 9]
        var path = Path()
        path.move(to: p(8, 32))
        for index in 1...lineCount {
            let x = 8 + CGFloat(index) * 48 / CGFloat(lineCount)
            let y: CGFloat = index == lineCount ? 32 : (index % 2 == 0 ? 48 : 16)
            path.addLine(to: p(x, y))
        }
        let style = StrokeStyle(
            lineWidth: 6 / factor,
            lineCap: [CGLineCap.butt, .round, .square][variant / 3 % 3],
            lineJoin: [CGLineJoin.miter, .round, .bevel][variant % 3])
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
        let done = expectation(description: "open polyline readback")
        commands.addCompletedHandler { _ in done.fulfill() }
        XCTAssertNoThrow(try commands.commit())
        wait(for: [done], timeout: 10)
        let pixels = try readGraphicsRGBA8(context.backdrop, device: device)
        if let directory = ProcessInfo.processInfo.environment["VUI_OPEN_POLYLINE_CAPTURE_DIRECTORY"] {
            try Data(pixels).write(to: URL(fileURLWithPath: directory).appendingPathComponent(
                "scene-\(scene)-factor-\(factor)-scale-\(scale)-recorded-\(recorded).rgba"))
        }
        return pixels
    }

    private func nativeReference(scene: Int, scale: Int) throws -> [UInt8] {
        let reference = GraphicsContextOpenPolylineReferences.rgba[(scene - 2) * 2 + scale - 1]
        let compressed = try XCTUnwrap(Data(base64Encoded: reference))
        let stream = OutputStream.toMemory()
        guard case .success = decompress(input: InputStream(data: compressed),
                                         output: stream, algorithm: .zstd) else {
            XCTFail("Invalid open polyline reference")
            return []
        }
        let data = try XCTUnwrap(stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data)
        XCTAssertEqual(data.count, Int(logicalSize(scene).width * logicalSize(scene).height) * scale * scale * 4)
        return Array(data)
    }

    private func compareCompletePointRecords(smooth: Bool) throws {
        for scene in scenes {
            for scale in 1...2 {
                let reference = GraphicsContextOpenPolylineReferences.points[(scene - 2) * 2 + scale - 1]
                let native = try XCTUnwrap(Data(base64Encoded: reference))
                for factor: CGFloat in [0.25, 1, 2, 16, 128] {
                    let (path, style) = geometry(scene, factor: factor)
                    guard let points = RBStroke.polyline(
                        path, style: style, nonlinear: smooth, pixelScale: Float(factor) * Float(scale)) else {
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

    func testCompleteOpenPolylinePointRecords() throws {
        try compareCompletePointRecords(smooth: false)
    }

    func testCompleteSmoothOpenPolylinePointRecords() throws {
        try compareCompletePointRecords(smooth: true)
    }

    func testOpenPolylineInputsRespectSupportedContourBoundary() {
        let (path, style) = geometry(12, factor: 1)
        var closed = path
        closed.closeSubpath()
        var multiple = path
        multiple.move(to: CGPoint(x: 12, y: 12))
        multiple.addLine(to: CGPoint(x: 24, y: 12))
        var dashed = style
        dashed.dash = [6, 4]
        var thinner = style
        thinner.lineWidth = 0.5
        var nonlinear = Path()
        nonlinear.move(to: CGPoint(x: 8, y: 32))
        nonlinear.addQuadCurve(to: CGPoint(x: 20, y: 16), control: CGPoint(x: 12, y: 16))
        nonlinear.addQuadCurve(to: CGPoint(x: 36, y: 48), control: CGPoint(x: 28, y: 48))
        nonlinear.addQuadCurve(to: CGPoint(x: 56, y: 32), control: CGPoint(x: 48, y: 32))
        for smooth in [false, true] {
            XCTAssertNotNil(RBStroke.polyline(closed, style: style, nonlinear: smooth))
            XCTAssertNotNil(RBStroke.polyline(multiple, style: style, nonlinear: smooth))
            XCTAssertNil(RBStroke.polyline(path, style: dashed, nonlinear: smooth))
            for pixelScale: Float in [0, -1, .infinity, .nan] {
                XCTAssertNil(RBStroke.polyline(path, style: style, nonlinear: smooth, pixelScale: pixelScale))
            }
            XCTAssertNil(RBStroke.polyline(nonlinear, style: style, nonlinear: smooth))
            XCTAssertNil(RBStroke.polyline(nonlinear, style: style, nonlinear: smooth, pixelScale: 0.5))
            XCTAssertNil(RBStroke.polyline(path, style: thinner, nonlinear: smooth))
        }
    }

    @MainActor
    func testCompleteOpenPolylineOutput() async throws {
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
