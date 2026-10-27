import Foundation
import VVD
import XCTest
@testable import VUI

final class GraphicsContextRoundedStrokePaintTests: XCTestCase {
    private var retainedResources: RenderDeviceResources?
    override func tearDownWithError() throws { retainedResources = nil }

    @MainActor
    func testCompleteRoundedStrokePaintOutputs() async throws {
        let settings = ProcessInfo.processInfo.environment
        let output = settings["VUI_ROUNDED_PAINT_EXPORT"].map { URL(fileURLWithPath: $0) }
        if let output { try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true) }
        let referenceURL = try XCTUnwrap(Bundle.module.url(forResource: "rounded_stroke_paint", withExtension: "zst"))
        let stream = OutputStream.toMemory()
        guard case .success = decompress(input: InputStream(url: referenceURL)!, output: stream, algorithm: .zstd) else {
            return XCTFail("Invalid rounded stroke paint reference")
        }
        let native = try XCTUnwrap(stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data)
        XCTAssertEqual(native.count, 54 * 2304)
        let url = Bundle.module.bundleURL
        let bundle = try XCTUnwrap(Bundle(url: url.deletingLastPathComponent()
            .appendingPathComponent(url.lastPathComponent.replacingOccurrences(of: "VUITests", with: "VUI"))))
        let library = ShaderLibrary(url: try XCTUnwrap(bundle.url(forResource: "custom_filter_dither.frag",
            withExtension: "spv", subdirectory: "SPIRV")))
        let shader = Shader(function: ShaderFunction(library: library, name: "custom_filter_dither"),
                            arguments: [.float4(1, 0, 0, 1)])
        try await withGraphicsTestDeviceContext { device in
            defer { retainedResources = nil }
            for scene in 0..<54 {
                let original = native[scene*2304..<(scene+1)*2304]
                XCTAssertEqual(original.count, 2304)
                var expected: [UInt8]?
                for recorded in [false, true] {
                    let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
                    var drawing = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                        viewport: CGRect(x: 0, y: 0, width: 24, height: 24), contentOffset: .zero,
                        contentScaleFactor: 1, resolution: CGSize(width: 24, height: 24), commandBuffer: commands))
                    retainedResources = drawing.deviceResources
                    drawing.clear(with: .clear)
                    func draw(_ context: inout GraphicsContext) {
                        context.clip(to: Path(CGRect(x: 0, y: 0, width: 24, height: 24)),
                                     style: .init(antialiased: false))
                        if scene / 27 == 1 {
                            context.fill(Path(CGRect(x: 30, y: 30, width: 2, height: 2)),
                                         with: .color(.clear), style: .init(antialiased: true))
                        }
                        let geometry = scene % 9
                        let radius: CGFloat = geometry == 2 ? 20 : geometry == 3 ? 0 : geometry == 4 ? -2 : 3
                        let width: CGFloat = geometry == 5 ? 20 : geometry == 7 ? 0 : geometry == 8 ? -1 : 3
                        let path = Path(roundedRect: CGRect(x: 4, y: 5, width: 16, height: 14),
                                        cornerRadius: radius, style: geometry == 1 ? .circular : .continuous)
                        let shading: GraphicsContext.Shading
                        switch scene / 9 % 3 {
                        case 0: shading = .color(.red)
                        case 1:
                            shading = .linearGradient(Gradient(colors: [.red, .blue]),
                                startPoint: .zero, endPoint: CGPoint(x: 24, y: 24))
                        default: shading = .shader(shader)
                        }
                        context.stroke(path, with: shading,
                            style: .init(lineWidth: width, dash: geometry == 6 ? [2, 3] : [],
                                         dashPhase: geometry == 6 ? 1 : 0))
                    }
                    if recorded {
                        var recording = drawing.recordingContext(size: CGSize(width: 24, height: 24))
                        draw(&recording)
                        recording.recording!.moveContents().draw(in: drawing)
                    } else { draw(&drawing) }
                    drawing.finish()
                    let done = expectation(description: "Rounded stroke paint")
                    commands.addCompletedHandler { @Sendable _ in done.fulfill() }
                    XCTAssertNoThrow(try commands.commit())
                    wait(for: [done], timeout: 15)
                    let pixels = try readGraphicsRGBA8(drawing.backdrop, device: device, clampsRGBToAlpha: false)
                    if let output { try Data(pixels).write(to: output.appendingPathComponent("\(scene)-\(recorded).rgba")) }
                    let maximum = zip(pixels, original).map { abs(Int($0)-Int($1)) }.max() ?? 0
                    XCTAssertLessThanOrEqual(maximum, 2, "scene=\(scene) recorded=\(recorded)")
                    if let expected { XCTAssertEqual(pixels, expected, "scene=\(scene) replay") }
                    else { expected = pixels }
                    withExtendedLifetime(drawing) {}
                }
            }
        }
    }
}
