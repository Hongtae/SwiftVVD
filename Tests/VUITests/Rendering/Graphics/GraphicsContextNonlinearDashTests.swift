import Foundation
import VVD
import XCTest
@testable import VUI

final class GraphicsContextNonlinearDashTests: XCTestCase {
    private var retainedDeviceResources: AnyObject?

    private func geometry(_ scene: Int, factor: CGFloat) -> (Path, StrokeStyle) {
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: x / factor, y: y / factor)
        }
        let variant = scene - 2
        let cap = variant / 6
        let phase = variant / 2 % 3
        var path = Path()
        if variant % 2 == 0 {
            path.move(to: p(8, 48))
            path.addQuadCurve(to: p(56, 48), control: p(32, 0))
        } else {
            path.move(to: p(16, 48))
            path.addCurve(to: p(48, 48), control1: p(16, 4), control2: p(48, 4))
        }
        let style = StrokeStyle(lineWidth: 6 / factor,
            lineCap: [CGLineCap.butt, .round, .square][cap],
            dash: [CGFloat(6), 4].map { $0 / factor },
            dashPhase: [CGFloat(2), -2, 22][phase] / factor)
        return (path, style)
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
        func paint(_ context: inout GraphicsContext) {
            context.scaleBy(x: factor, y: factor)
            let (path, style) = geometry(scene, factor: factor)
            context.stroke(path, with: .color(.white), style: style)
        }
        if recorded {
            var recorder = context.recordingContext(size: CGSize(width: 64, height: 64))
            paint(&recorder)
            recorder.recording!.moveContents().draw(in: context)
        } else { paint(&context) }
        let done = expectation(description: "nonlinear dash readback")
        commands.addCompletedHandler { _ in done.fulfill() }
        XCTAssertNoThrow(try commands.commit())
        wait(for: [done], timeout: 10)
        let pixels = try readGraphicsRGBA8(context.backdrop, device: device)
        if let directory = ProcessInfo.processInfo.environment["VUI_NONLINEAR_DASH_CAPTURE_DIRECTORY"] {
            try Data(pixels).write(to: URL(fileURLWithPath: directory).appendingPathComponent(
                "scene-\(scene)-factor-\(factor)-scale-\(scale)-recorded-\(recorded).rgba"))
        }
        return pixels
    }

    private func nativeReference(scene: Int, scale: Int) throws -> [UInt8] {
        let compressed = try XCTUnwrap(Data(base64Encoded:
            GraphicsContextNonlinearDashReferences.rgba[(scene - 2) * 2 + scale - 1]))
        let stream = OutputStream.toMemory()
        guard case .success = decompress(input: InputStream(data: compressed),
                                         output: stream, algorithm: .zstd) else {
            XCTFail("Invalid nonlinear dash reference")
            return []
        }
        let data = try XCTUnwrap(stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data)
        XCTAssertEqual(data.count, 64 * 64 * scale * scale * 4)
        return Array(data)
    }

    func testCompleteNonlinearDashPointRecords() throws {
        for scene in 2..<20 {
            for scale in 1...2 {
                let native = try XCTUnwrap(Data(base64Encoded:
                    GraphicsContextNonlinearDashReferences.points[(scene - 2) * 2 + scale - 1]))
                for factor: CGFloat in [1, 2, 16, 128] {
                    let (path, style) = geometry(scene, factor: factor)
                    let points = try XCTUnwrap(RBStroke.polyline(
                        path, style: style, nonlinear: true, pixelScale: Float(factor) * Float(scale),
                        dashBounds: CGRect(x: 0, y: 0, width: 64 / factor, height: 64 / factor)))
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

    @MainActor
    func testCompleteNonlinearDashCoverage() async throws {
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
                            "complete nonlinear dash scene=\(scene) factor=\(factor) scale=\(scale)")
                    }
                }
            }
        }
    }
}
