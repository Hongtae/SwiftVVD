import Foundation
import VVD
import XCTest
@testable import VUI

final class GraphicsContextCustomLineClipTests: XCTestCase {
    private var retainedDeviceResources: AnyObject?

    func testCustomLineClipPrimitiveModes() throws {
        for density in [CGFloat(1), 2] { for cap in [CGLineCap.butt, .round] {
            for width in [CGFloat(0.25), 6] { for antialiased in [false, true] {
                var path = Path()
                path.move(to: CGPoint(x: 6, y: 12))
                path.addLine(to: CGPoint(x: 18, y: 12))
                var primitive = try XCTUnwrap(FilledPrimitive(stroke: path,
                    style: StrokeStyle(lineWidth: width, lineCap: cap),
                    color: Color.white.resolve(in: .init())))
                primitive.isAntialiased = antialiased
                let lowering = try XCTUnwrap(primitive.lowering(
                    pixelTransform: CGAffineTransform(scaleX: density, y: density),
                    clipBounds: CGRect(x: 0, y: 0, width: 24 * density, height: 24 * density)))
                let kind: UInt32 = antialiased && width == 0.25 ? 11 : cap == .round ? 3 : 1
                XCTAssertEqual(lowering.kind, kind)
                XCTAssertEqual(lowering.mode, antialiased ? 0 : 1)
                XCTAssertEqual(lowering.alpha, width == 0.25 ? Float(0.25 * density) : 1)
                if kind == 11 { XCTAssertEqual(lowering.cornerRadii, .zero) }
            }}
        }}
    }

    @MainActor
    func testCompleteCustomLineClipOutput() async throws {
        try await withGraphicsTestDeviceContext { device in
            defer { retainedDeviceResources = nil }
            let compressed = try XCTUnwrap(Data(base64Encoded: customLineClipReferences,
                                                options: .ignoreUnknownCharacters))
            let output = OutputStream.toMemory()
            guard case .success = decompress(input: InputStream(data: compressed),
                                             output: output, algorithm: .zstd) else {
                XCTFail("Invalid custom line clip references")
                return
            }
            let references = Array(try XCTUnwrap(output.property(
                forKey: .dataWrittenToMemoryStreamKey) as? Data))
            XCTAssertEqual(references.count, 2_949_120)
            let resources = SceneResources()
            let bundleURL = Bundle.module.bundleURL.deletingLastPathComponent()
                .appendingPathComponent(Bundle.module.bundleURL.lastPathComponent
                    .replacingOccurrences(of: "VUITests", with: "VUI"))
            let bundle = try XCTUnwrap(Bundle(url: bundleURL))
            let names = ["custom_shading_output_range", "custom_line_position"]
            let functions = try names.map { name -> VUI.ShaderFunction in
                let url = try XCTUnwrap(bundle.url(forResource: name + ".frag",
                                                  withExtension: "spv", subdirectory: "SPIRV"))
                return ShaderFunction(library: ShaderLibrary(url: url), name: name)
            }
            var offset = 0
            for scene in 0..<512 {
                let program = scene / 256
                let dither = (scene / 128) % 2 == 1
                let density = CGFloat((scene / 64) % 2 + 1)
                let cap: CGLineCap = (scene / 32) % 2 == 0 ? .butt : .round
                let width: CGFloat = (scene / 16) % 2 == 0 ? 0.25 : 6
                let copy = (scene / 8) % 2 == 1
                let profile = scene % 8
                var shader = VUI.Shader(function: functions[program],
                                        arguments: [.float4(0.75, 0.125, 0.375, 1)])
                shader.dithersColor = dither
                let count = Int(24 * density) * Int(24 * density) * 4
                let reference = Array(references[offset..<offset + count])
                var immediate: [UInt8]?
                for recorded in [false, true] {
                    let actual = try render(density: density, recorded: recorded,
                        device: device, resources: resources) {
                        self.draw(&$0, shading: .shader(shader), cap: cap,
                                  width: width, copy: copy, profile: profile)
                    }
                    if let directory = ProcessInfo.processInfo.environment["VUI_CUSTOM_LINE_CLIP_CAPTURE_DIRECTORY"] {
                        let folder = URL(fileURLWithPath: directory)
                        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                        try Data(actual).write(to: folder.appendingPathComponent("\(scene)-\(recorded).rgba"))
                    }
                    let maximum = zip(actual, reference).map { abs(Int($0) - Int($1)) }.max()!
                    XCTAssertLessThanOrEqual(maximum, 2,
                        "custom line clip \(scene), program \(program), dither \(dither), copy \(copy), profile \(profile), recorded \(recorded), max \(maximum)")
                    if recorded {
                        XCTAssertEqual(actual, immediate, "custom line clip \(scene), replay differs")
                    } else { immediate = actual }
                }
                offset += count
            }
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
        let done = expectation(description: "custom line clip readback")
        commands.addCompletedHandler { _ in done.fulfill() }
        XCTAssertNoThrow(try commands.commit())
        wait(for: [done], timeout: 10)
        return try readGraphicsRGBA8(context.backdrop, device: device)
    }

    private func draw(_ context: inout GraphicsContext, shading: GraphicsContext.Shading,
                      cap: CGLineCap, width: CGFloat, copy: Bool, profile: Int) {
        context.fill(Path(CGRect(x: 0, y: 0, width: 24, height: 24)),
                     with: .color(.blue), style: .init(antialiased: false))
        let rect = Path(CGRect(x: 8.25, y: 10.125, width: 8, height: 3.5))
        let ellipse = Path(ellipseIn: CGRect(x: 8, y: 2, width: 8, height: 20))
        switch profile {
        case 0: context.clip(to: rect, style: .init(antialiased: false))
        case 1: context.clip(to: rect)
        case 2: context.clip(to: ellipse, style: .init(antialiased: false))
        case 3: context.clip(to: ellipse)
        case 4: context.clip(to: rect, style: .init(antialiased: false), options: .inverse)
        case 5: context.clip(to: rect, options: .inverse)
        case 6:
            context.clip(to: rect, style: .init(antialiased: false))
            context.clip(to: ellipse)
        default:
            context.clipToLayer(opacity: 0.5) {
                $0.fill(rect, with: .color(.white), style: .init(antialiased: false))
            }
        }
        if copy { context.blendMode = .copy }
        var path = Path()
        path.move(to: CGPoint(x: 6, y: 12))
        path.addLine(to: CGPoint(x: 18, y: 12))
        context.stroke(path, with: shading, style: StrokeStyle(lineWidth: width, lineCap: cap))
    }
}

private let customLineClipReferences = """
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
"""
