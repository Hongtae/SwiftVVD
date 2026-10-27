import Foundation
import VVD
import XCTest
@testable import VUI

final class GraphicsContextLineInputTests: XCTestCase {
    private var retainedDeviceResources: AnyObject?

    @MainActor
    func testImageAndCustomLineCapsCompleteRasterOutput() async throws {
        try await withGraphicsTestDeviceContext { device in
            defer { retainedDeviceResources = nil }
            let compressed = try XCTUnwrap(Data(base64Encoded: lineInputReferences,
                                                options: .ignoreUnknownCharacters))
            let output = OutputStream.toMemory()
            guard case .success = decompress(input: InputStream(data: compressed),
                                             output: output, algorithm: .zstd) else {
                XCTFail("Invalid line input references")
                return
            }
            let references = Array(try XCTUnwrap(output.property(
                forKey: .dataWrittenToMemoryStreamKey) as? Data))
            XCTAssertEqual(references.count, 1_244_160)
            let image = Image(size: CGSize(width: 4, height: 4)) { target in
                target.fill(Path(CGRect(x: 0, y: 0, width: 2, height: 4)),
                            with: .color(.white), style: .init(antialiased: false))
                target.fill(Path(CGRect(x: 2, y: 0, width: 2, height: 4)),
                            with: .color(.red), style: .init(antialiased: false))
            }
            let name = "custom_shading_output_range"
            let bundleURL = Bundle.module.bundleURL.deletingLastPathComponent()
                .appendingPathComponent(Bundle.module.bundleURL.lastPathComponent
                    .replacingOccurrences(of: "VUITests", with: "VUI"))
            let bundle = try XCTUnwrap(Bundle(url: bundleURL))
            let url = try XCTUnwrap(bundle.url(forResource: name + ".frag",
                                              withExtension: "spv", subdirectory: "SPIRV"))
            let function = ShaderFunction(library: ShaderLibrary(url: url), name: name)
            var shader = Shader(function: function,
                                arguments: [.float4(0.75, 0.125, 0.375, 1)])
            shader.dithersColor = false
            let resources = SceneResources()
            var scene = 0
            var offset = 0
            for density: CGFloat in [1, 2] {
                let pixels = Int(24 * density)
                let count = pixels * pixels * 4
                for paint in 0..<2 {
                    let shading: GraphicsContext.Shading = paint == 0
                        ? .tiledImage(image) : .shader(shader)
                    for cap in [CGLineCap.butt, .square, .round] {
                        for width: CGFloat in [0.25, 1, 6] {
                            for profile in 0..<6 {
                                let reference = Array(references[offset..<offset + count])
                                var immediate: [UInt8]?
                                for recorded in [false, true] {
                                    let actual = try render(scene: scene, density: density,
                                        recorded: recorded, device: device, resources: resources) {
                                        self.draw(&$0, shading: shading, cap: cap,
                                                  width: width, profile: profile)
                                    }
                                    let maximum = zip(actual, reference)
                                        .map { abs(Int($0) - Int($1)) }.max()!
                                    XCTAssertLessThanOrEqual(maximum, 2,
                                        "line input scene \(scene), recorded \(recorded), maximum \(maximum)")
                                    if recorded {
                                        XCTAssertEqual(actual, immediate, "line input scene \(scene), replay differs")
                                    } else {
                                        immediate = actual
                                    }
                                }
                                scene += 1
                                offset += count
                            }
                        }
                    }
                }
            }
            XCTAssertEqual(scene, 216)
            XCTAssertEqual(offset, references.count)
        }
    }

    private func render(scene: Int, density: CGFloat, recorded: Bool,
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
        } else {
            draw(&context)
        }
        context.finish()
        let done = expectation(description: "line input readback")
        commands.addCompletedHandler { _ in done.fulfill() }
        XCTAssertNoThrow(try commands.commit())
        wait(for: [done], timeout: 10)
        let bytes = try readGraphicsRGBA8(context.backdrop, device: device)
        XCTAssertEqual(bytes.count, Int(24 * density) * Int(24 * density) * 4)
        if let directory = ProcessInfo.processInfo.environment["VUI_LINE_INPUT_CAPTURE_DIRECTORY"] {
            let folder = URL(fileURLWithPath: directory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data(bytes).write(to: folder.appendingPathComponent("vui-\(scene)-\(recorded).rgba"))
        }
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
        case 3:
            context.addFilter(.blur(radius: 0.75))
        case 4:
            context.blendMode = .copy
        case 5:
            context.opacity = 0.375
        default: break
        }
        var path = Path()
        path.move(to: CGPoint(x: 6, y: 12))
        path.addLine(to: CGPoint(x: 18, y: 12))
        context.stroke(path, with: shading,
                       style: StrokeStyle(lineWidth: width, lineCap: cap))
    }
}

private let lineInputReferences = """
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
KCMz0J0K0xIw
"""
