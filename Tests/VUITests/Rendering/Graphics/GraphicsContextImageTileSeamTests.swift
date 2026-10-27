import Foundation
import VVD
import XCTest
@testable import VUI

final class GraphicsContextImageTileSeamTests: XCTestCase {
    @MainActor
    func testCapTileAtExactBinaryPeriodBoundaries() async throws {
        try await withGraphicsTestDeviceContext { device in
            let queue = try XCTUnwrap(device.renderQueue())
            var bytes: [UInt8] = []
            for index in 0..<8 {
                let x = index % 4
                let y = index / 4
                bytes += [UInt8(32 + x * 60), UInt8(24 + y * 128),
                          UInt8(224 - x * 32 - y * 64), 255]
            }
            let texture = try XCTUnwrap(VVD.Image(width: 4, height: 2,
                pixelFormat: .rgba8, data: Data(bytes)).makeTexture(commandQueue: queue))
            let image = VUI.Image(decorative: texture, scale: 1, orientation: .up)
                .resizable(capInsets: EdgeInsets(top: 0.5, leading: 1,
                    bottom: 0.5, trailing: 1), resizingMode: .tile)
            let compressed = try XCTUnwrap(Data(base64Encoded: "KLUv/WAAD6UBABQCICjK8TYov/FhKKeNKJDxH1KPzCBWs/E2VqfxYVaQjVZ4BQD9ww98Hph/6EY+r8QdXS8="))
            let stream = OutputStream.toMemory()
            guard case .success = decompress(input: InputStream(data: compressed),
                                             output: stream, algorithm: .zstd) else {
                XCTFail("Unable to decode exact-period image reference")
                return
            }
            let reference = Array(try XCTUnwrap(stream.property(
                forKey: .dataWrittenToMemoryStreamKey) as? Data))
            XCTAssertEqual(reference.count, 4096)
            let output = ProcessInfo.processInfo.environment["VUI_IMAGE_TILE_SEAM_CAPTURE_DIRECTORY"]
            let size = CGSize(width: 32, height: 32)
            var first: [UInt8]?
            var retainedDeviceResources: AnyObject?
            func draw(_ context: inout GraphicsContext) {
                context.fill(Path(CGRect(origin: .zero, size: size)),
                    with: .color(VUI.Color(.sRGB, red: 0.15, green: 0.4,
                        blue: 0.7, opacity: 0.8)), style: FillStyle(antialiased: false))
                context.opacity = 0.73
                context.draw(image, in: CGRect(x: 0.5, y: 0.5, width: 16, height: 16),
                             style: FillStyle(antialiased: false))
            }
            for msaa in [false, true] {
                for recorded in [false, true] {
                    let commands = try XCTUnwrap(queue.makeCommandBuffer())
                    var environment = EnvironmentValues()
                    environment.disableMSAA = !msaa
                    var context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(),
                        environment: environment, viewport: CGRect(origin: .zero, size: size),
                        contentOffset: .zero, contentScaleFactor: 1, resolution: size,
                        commandBuffer: commands))
                    retainedDeviceResources = context.deviceResources
                    context.clear(with: .clear)
                    if recorded {
                        var recorder = context.recordingContext(size: size)
                        draw(&recorder)
                        recorder.recording!.moveContents().draw(in: context)
                    } else {
                        draw(&context)
                    }
                    let completed = expectation(description: "Exact tile period readback")
                    commands.addCompletedHandler { _ in completed.fulfill() }
                    XCTAssertNoThrow(try commands.commit())
                    wait(for: [completed], timeout: 10)
                    let pixels = try readGraphicsRGBA8(context.backdrop, device: device)
                    XCTAssertEqual(pixels.count, reference.count)
                    let maximum = zip(pixels, reference).map { abs(Int($0) - Int($1)) }.max() ?? 0
                    XCTAssertLessThanOrEqual(maximum, 2,
                        "MSAA \(msaa), recorded \(recorded), max \(maximum)")
                    if let first {
                        XCTAssertTrue(first == pixels, "Exact tile period replay/MSAA row")
                    } else {
                        first = pixels
                    }
                    if let output {
                        try Data(pixels).write(to: URL(fileURLWithPath: output)
                            .appendingPathComponent("vui-10000-\(msaa)-\(recorded).rgba"))
                    }
                    withExtendedLifetime(retainedDeviceResources) {}
                }
            }
        }
    }
}
