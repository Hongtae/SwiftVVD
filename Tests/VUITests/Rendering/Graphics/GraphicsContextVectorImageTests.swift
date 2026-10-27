import Foundation
import VVD
import XCTest
@testable import VUI

final class GraphicsContextVectorImageTests: XCTestCase {
    @MainActor
    func testSVGAfterBitmapUsesVectorContentsInImmediateAndRecordedDrawing() async throws {
        try await withGraphicsTestDeviceContext { device in
            let queue = try XCTUnwrap(device.renderQueue())
            let texture = try XCTUnwrap(VVD.Image(
                width: 1, height: 1, pixelFormat: .rgba8,
                data: Data([0, 255, 0, 255])
            ).makeTexture(commandQueue: queue))
            let bitmap = VUI.Image(decorative: texture, scale: 1, orientation: .up)
            let svg = try SVG(source: """
            <svg viewBox="0 0 8 8">
              <path d="M1 1H7V7H1Z" fill="#ff0000" />
              <path d="M3 3H5V5H3Z" fill="#0000ff" fill-opacity="0.5" />
            </svg>
            """)
            let vector = VUI.Image(svg: svg).resizable()
            let width = 24
            let height = 12
            let size = CGSize(width: width, height: height)
            var expected = [UInt8](repeating: 0, count: width * height * 4)
            for y in 0..<height {
                for x in 0..<width {
                    let pixel: [UInt8]
                    if (2..<10).contains(x), (2..<10).contains(y) {
                        pixel = [0, 255, 0, 255]
                    } else if (17..<19).contains(x), (5..<7).contains(y) {
                        pixel = [128, 0, 128, 255]
                    } else if (15..<21).contains(x), (3..<9).contains(y) {
                        pixel = [255, 0, 0, 255]
                    } else {
                        pixel = [0, 0, 0, 0]
                    }
                    let offset = (y * width + x) * 4
                    expected.replaceSubrange(offset..<offset + 4, with: pixel)
                }
            }

            func drawImages(in context: GraphicsContext) {
                context.draw(context.resolve(bitmap),
                             in: CGRect(x: 2, y: 2, width: 8, height: 8))
                context.draw(context.resolve(vector),
                             in: CGRect(x: 14, y: 2, width: 8, height: 8))
            }

            for recorded in [false, true] {
                let commands = try XCTUnwrap(queue.makeCommandBuffer())
                let context = try XCTUnwrap(GraphicsContext(
                    sceneResources: SceneResources(),
                    environment: EnvironmentValues(),
                    viewport: CGRect(origin: .zero, size: size),
                    contentOffset: .zero,
                    contentScaleFactor: 1,
                    resolution: size,
                    commandBuffer: commands))
                context.clear(with: .clear)
                if recorded {
                    let recorder = context.recordingContext(size: size)
                    drawImages(in: recorder)
                    try XCTUnwrap(recorder.recording).moveContents().draw(in: context)
                } else {
                    drawImages(in: context)
                }
                let completed = expectation(description: "Vector image drawing completed")
                commands.addCompletedHandler { _ in completed.fulfill() }
                try commands.commit()
                wait(for: [completed], timeout: 10)

                XCTAssertEqual(context.backdrop.pixelFormat, .rgba8Unorm)
                let pixels = try readGraphicsRGBA8(context.backdrop, device: device)
                XCTAssertEqual(pixels.count, expected.count)
                let mismatches = pixels.indices.filter { index in
                    let tolerance = expected[index] == 128 ? 1 : 0
                    return abs(Int(pixels[index]) - Int(expected[index])) > tolerance
                }
                XCTAssertEqual(mismatches.count, 0,
                               "recorded=\(recorded), first differing byte=\(String(describing: mismatches.first))")
            }
        }
    }
}
