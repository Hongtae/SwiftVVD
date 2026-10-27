import Foundation
import VVD
import XCTest
@testable import VUI

final class GraphicsContextJoinedNonlinearPaintTests: XCTestCase {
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
        return (path, StrokeStyle(
            lineWidth: 6 / factor, lineCap: .round,
            lineJoin: [CGLineJoin.miter, .round, .bevel][variant / 8]))
    }

    private func draw(_ context: inout GraphicsContext, scene: Int, factor: CGFloat) {
        context.scaleBy(x: factor, y: factor)
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: x / factor, y: y / factor)
        }
        let (path, style) = geometry(scene, factor: factor)
        let shading: GraphicsContext.Shading
        switch (scene - 2) / 2 % 4 {
        case 0:
            context.opacity = 0.5
            shading = .color(.white)
        case 1:
            shading = .color(Color(.sRGB, red: 0.2, green: 0.7, blue: 0.9, opacity: 0.375))
        case 2:
            shading = .linearGradient(Gradient(colors: [.red, .blue]),
                startPoint: p(8, 0), endPoint: p(56, 0))
        default:
            shading = .linearGradient(Gradient(colors: [.white.opacity(0.25), .blue.opacity(0.75)]),
                startPoint: p(8, 0), endPoint: p(56, 0))
        }
        context.stroke(path, with: shading, style: style)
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
        let done = expectation(description: "joined nonlinear paint readback")
        commands.addCompletedHandler { _ in done.fulfill() }
        XCTAssertNoThrow(try commands.commit())
        wait(for: [done], timeout: 10)
        let pixels = try readGraphicsRGBA8(context.backdrop, device: device)
        if let directory = ProcessInfo.processInfo.environment["VUI_JOINED_NONLINEAR_PAINT_CAPTURE_DIRECTORY"] {
            try Data(pixels).write(to: URL(fileURLWithPath: directory).appendingPathComponent(
                "scene-\(scene)-factor-\(factor)-scale-\(scale)-recorded-\(recorded).rgba"))
        }
        return pixels
    }

    private func nativeReference(scene: Int, scale: Int) throws -> [UInt8] {
        let compressed = try XCTUnwrap(Data(base64Encoded:
            GraphicsContextJoinedNonlinearPaintReferences.rgba[(scene - 2) * 2 + scale - 1]))
        let stream = OutputStream.toMemory()
        guard case .success = decompress(input: InputStream(data: compressed),
                                         output: stream, algorithm: .zstd) else {
            XCTFail("Invalid joined nonlinear paint reference")
            return []
        }
        let data = try XCTUnwrap(stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data)
        XCTAssertEqual(data.count, 64 * 64 * scale * scale * 4)
        return Array(data)
    }

    @MainActor
    func testCompleteJoinedNonlinearPaintOutput() async throws {
        try await withGraphicsTestDeviceContext { device in
            defer { retainedDeviceResources = nil }
            for scene in 2..<26 {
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
                            "complete joined nonlinear paint scene=\(scene) factor=\(factor) scale=\(scale)")
                    }
                }
            }
        }
    }
}
