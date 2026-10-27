import Foundation
import VVD
import XCTest
@testable import VUI

final class GraphicsContextRectStrokeCoverageTests: XCTestCase {
    private var retainedDeviceResources: AnyObject?
    private let size = CGSize(width: 32, height: 24)

    private func draw(_ context: inout GraphicsContext, profile: Int, scene: Int, image: Texture) {
        context.fill(Path(CGRect(origin: .zero, size: size)),
                     with: .color(Color(.sRGB, red: 0, green: 1, blue: 0)),
                     style: FillStyle(antialiased: profile == 0))
        context.blendMode = scene / 2 == 0 ? .copy : .clear
        let rect = CGRect(x: 8, y: 4, width: 8, height: 8)
        if scene % 2 == 0 {
            context.stroke(Path(rect), with: .color(.clear), lineWidth: 2)
        } else {
            context.draw(context.resolve(VUI.Image(decorative: image, scale: 1)), in: rect)
        }
    }

    private func render(profile: Int, scene: Int, recorded: Bool, image: Texture,
                        device: GraphicsDeviceContext) throws -> [UInt8] {
        let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
        let viewport = CGRect(origin: .zero, size: size)
        var context = try XCTUnwrap(GraphicsContext(
            sceneResources: SceneResources(), environment: .init(),
            viewport: viewport, contentOffset: .zero, contentScaleFactor: 1,
            resolution: size, commandBuffer: commands))
        retainedDeviceResources = context.deviceResources
        context.clear(with: .clear)
        if recorded {
            var recorder = context.recordingContext(size: size)
            draw(&recorder, profile: profile, scene: scene, image: image)
            recorder.recording!.moveContents().draw(in: context)
        } else {
            draw(&context, profile: profile, scene: scene, image: image)
        }
        let done = expectation(description: "rectangular stroke receiving readback")
        commands.addCompletedHandler { _ in done.fulfill() }
        XCTAssertNoThrow(try commands.commit())
        wait(for: [done], timeout: 10)
        let pixels = try readGraphicsRGBA8(context.backdrop, device: device)
        if let directory = ProcessInfo.processInfo.environment["VUI_RECT_STROKE_COVERAGE_CAPTURE_DIRECTORY"] {
            try Data(pixels).write(to: URL(fileURLWithPath: directory).appendingPathComponent(
                "profile-\(profile)-scene-\(scene)-recorded-\(recorded).rgba"))
        }
        return pixels
    }

    private func reference(profile: Int, scene: Int) throws -> [UInt8] {
        let pool = [
            "KLUv/WAAC80BAFAA/ygAKAD/1wDXEICQtw0cDM2veWRWD5LL1cGCGiSa5qCOoWl33mzrB/HBm3BLoHeOasttBDPV2Q==",
            "KLUv/WAAC60AABgA//8FANzBD4cHpgJxpwN44FDlsA==",
            "KLUv/WAAC7UAABgA//8FAOTAD4cNzA/ioheIAkWqwwI=",
        ]
        // Share only byte-identical whole images, retaining both prior modes
        // and every stroke/image/copy/clear input independently.
        let indices = [0, 1, 0, 1, 2, 1, 2, 1]
        let input = try XCTUnwrap(Data(base64Encoded: pool[indices[profile * 4 + scene]]))
        let output = OutputStream.toMemory()
        guard case .success = decompress(input: InputStream(data: input), output: output, algorithm: .zstd) else {
            XCTFail("Invalid rectangular stroke receiving reference")
            return []
        }
        let bytes = Array(try XCTUnwrap(output.property(forKey: .dataWrittenToMemoryStreamKey) as? Data))
        XCTAssertEqual(bytes.count, 3072)
        return bytes
    }

    @MainActor
    func testCompleteRectStrokeCoverageAfterAAAndHardFill() async throws {
        try await withGraphicsTestDeviceContext { base in
            let device = ProcessInfo.processInfo.environment["VUI_RECT_STROKE_FORCE_FLOAT_OUTPUT"] == "1"
                ? GraphicsDeviceContext(device: GraphicsDeviceFeatureMask(base.device,
                    features: base.device.features.subtracting([.float16Arithmetic, .float16InputOutput]))) : base
            defer { retainedDeviceResources = nil }
            let queue = try XCTUnwrap(device.renderQueue())
            let image = try XCTUnwrap(VVD.Image(width: 1, height: 1, pixelFormat: .rgba8,
                data: Data([0, 0, 0, 0])).makeTexture(commandQueue: queue))
            for profile in 0...1 {
                for scene in 0..<4 {
                    let native = try reference(profile: profile, scene: scene)
                    let immediate = try render(profile: profile, scene: scene, recorded: false,
                                               image: image, device: device)
                    let replayed = try render(profile: profile, scene: scene, recorded: true,
                                              image: image, device: device)
                    XCTAssertTrue(immediate == replayed, "profile=\(profile) scene=\(scene) replay")
                    for (actual, recorded) in [(immediate, false), (replayed, true)] {
                        XCTAssertEqual(actual.count, native.count)
                        let maximum = zip(actual, native).map { abs(Int($0) - Int($1)) }.max() ?? 0
                        XCTAssertLessThanOrEqual(maximum, 2,
                            "profile=\(profile) scene=\(scene) recorded=\(recorded)")
                    }
                }
            }
        }
    }
}
