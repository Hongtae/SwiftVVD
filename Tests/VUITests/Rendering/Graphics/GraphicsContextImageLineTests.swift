import Foundation
import VVD
import XCTest
@testable import VUI

final class GraphicsContextImageLineTests: XCTestCase {
    private var retainedDeviceResources: AnyObject?

    @MainActor
    func testRepeatedImageLineCompleteRasterOutput() async throws {
        try await withGraphicsTestDeviceContext { device in
            defer { retainedDeviceResources = nil }
            let compressed = try XCTUnwrap(Data(base64Encoded: imageLineReferences,
                                                options: .ignoreUnknownCharacters))
            let output = OutputStream.toMemory()
            guard case .success = decompress(input: InputStream(data: compressed),
                                             output: output, algorithm: .zstd) else {
                XCTFail("Invalid image line references")
                return
            }
            let references = Array(try XCTUnwrap(output.property(
                forKey: .dataWrittenToMemoryStreamKey) as? Data))
            XCTAssertEqual(references.count, 622_080)
            let image = Image(size: CGSize(width: 4, height: 4)) { target in
                target.fill(Path(CGRect(x: 0, y: 0, width: 2, height: 4)),
                            with: .color(.white), style: .init(antialiased: false))
                target.fill(Path(CGRect(x: 2, y: 0, width: 2, height: 4)),
                            with: .color(.red), style: .init(antialiased: false))
            }
            let shading = GraphicsContext.Shading.tiledImage(image)
            let resources = SceneResources()
            var scene = 0
            var offset = 0
            for density: CGFloat in [1, 2] {
                let count = Int(24 * density) * Int(24 * density) * 4
                for cap in [CGLineCap.butt, .square, .round] {
                    for width: CGFloat in [0.25, 1, 6] {
                        for profile in 0..<6 {
                            let reference = Array(references[offset..<offset + count])
                            var immediate: [UInt8]?
                            for recorded in [false, true] {
                                let actual = try render(density: density, recorded: recorded,
                                    device: device, resources: resources) {
                                    self.draw(&$0, shading: shading, cap: cap,
                                              width: width, profile: profile)
                                }
                                if let directory = ProcessInfo.processInfo.environment["VUI_IMAGE_LINE_CAPTURE_DIRECTORY"] {
                                    let folder = URL(fileURLWithPath: directory)
                                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                                    try Data(actual).write(to: folder.appendingPathComponent("vui-\(scene)-\(recorded).rgba"))
                                }
                                let maximum = zip(actual, reference)
                                    .map { abs(Int($0) - Int($1)) }.max()!
                                XCTAssertLessThanOrEqual(maximum, 2,
                                    "image line scene \(scene), recorded \(recorded), maximum \(maximum)")
                                if recorded {
                                    XCTAssertEqual(actual, immediate,
                                                   "image line scene \(scene), replay differs")
                                } else { immediate = actual }
                            }
                            scene += 1
                            offset += count
                        }
                    }
                }
            }
            XCTAssertEqual(scene, 108)
            XCTAssertEqual(offset, references.count)
        }
    }

    private func render(density: CGFloat, recorded: Bool,
                        device: GraphicsDeviceContext, resources: SceneResources,
                        draw: (inout GraphicsContext) -> Void) throws -> [UInt8] {
        let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
        let size = CGSize(width: 24, height: 24)
        let resolution = CGSize(width: 24 * density, height: 24 * density)
        var context = try XCTUnwrap(GraphicsContext(
            sceneResources: resources, environment: .init(),
            viewport: CGRect(origin: .zero, size: resolution), contentOffset: .zero,
            contentScaleFactor: density, resolution: resolution, commandBuffer: commands))
        retainedDeviceResources = context.deviceResources
        context.clear(with: .clear)
        if recorded {
            var recorder = context.recordingContext(size: size)
            draw(&recorder)
            recorder.recording!.moveContents().draw(in: context)
        } else { draw(&context) }
        context.finish()
        let done = expectation(description: "image line readback")
        commands.addCompletedHandler { _ in done.fulfill() }
        XCTAssertNoThrow(try commands.commit())
        wait(for: [done], timeout: 10)
        let bytes = try readGraphicsRGBA8(context.backdrop, device: device)
        XCTAssertEqual(bytes.count, Int(24 * density) * Int(24 * density) * 4)
        return bytes
    }

    private func draw(_ context: inout GraphicsContext, shading: GraphicsContext.Shading,
                      cap: CGLineCap, width: CGFloat, profile: Int) {
        context.fill(Path(CGRect(x: 0, y: 0, width: 24, height: 24)),
                     with: .color(.blue), style: .init(antialiased: false))
        switch profile {
        case 1:
            context.concatenate(.init(a: 0.8, b: 0.2, c: -0.15, d: 0.9, tx: 3, ty: 1))
        case 2:
            context.clip(to: Path(CGRect(x: 8.25, y: 10.125, width: 8, height: 3.5)),
                         style: .init(antialiased: false))
        case 3: context.addFilter(.blur(radius: 0.75))
        case 4: context.blendMode = .copy
        case 5: context.opacity = 0.375
        default: break
        }
        var path = Path()
        path.move(to: CGPoint(x: 6, y: 12))
        path.addLine(to: CGPoint(x: 18, y: 12))
        context.stroke(path, with: shading,
                       style: StrokeStyle(lineWidth: width, lineCap: cap))
    }
}

private let imageLineReferences = """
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
DRFqkPAheLNQUSn8c3A=
"""
