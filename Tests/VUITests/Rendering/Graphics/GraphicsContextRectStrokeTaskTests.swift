import Foundation
import VVD
import XCTest
@testable import VUI

final class GraphicsContextRectStrokeTaskTests: XCTestCase {
    private var retainedResources: RenderDeviceResources?
    override func tearDownWithError() throws { retainedResources = nil }

    @MainActor
    func testCompleteRectStrokeTaskOutputs() async throws {
        let settings = ProcessInfo.processInfo.environment
        let rasterCases: [(Float, Float)] = [
            (-4.001953125, -4.00390625),
            (-0.001953125, -0.00390625),
            (0.001953125, 0.00390625),
            (4.001953125, 4.00390625)
        ]
        for origin in [Float(0), Float(1) / 4096] {
            let viewport = CGRect(x: CGFloat(origin), y: CGFloat(origin), width: 32, height: 32)
            for (pixel, expected) in rasterCases {
                let position = ((pixel - (origin + 16)) / 16, (pixel - (origin + 16)) / -16)
                let actual = RBPrimitiveRaster.position(position, viewport: viewport)
                XCTAssertEqual(actual.0, (expected - (origin + 16)) / 16)
                XCTAssertEqual(actual.1, (expected - (origin + 16)) / -16)
            }
        }
        let output = settings["VUI_RECT_TASK_EXPORT"].map { URL(fileURLWithPath: $0) }
        if let output { try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true) }
        let referenceURL = try XCTUnwrap(Bundle.module.url(forResource: "rect_stroke_task", withExtension: "zst"))
        let stream = OutputStream.toMemory()
        guard case .success = decompress(input: InputStream(url: referenceURL)!, output: stream, algorithm: .zstd) else {
            return XCTFail("Invalid rounded stroke paint reference")
        }
        let native = try XCTUnwrap(stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data)
        XCTAssertEqual(native.count, 72 * 2304)
        let url = Bundle.module.bundleURL
        let bundle = try XCTUnwrap(Bundle(url: url.deletingLastPathComponent()
            .appendingPathComponent(url.lastPathComponent.replacingOccurrences(of: "VUITests", with: "VUI"))))
        let library = ShaderLibrary(url: try XCTUnwrap(bundle.url(forResource: "custom_filter_dither.frag",
            withExtension: "spv", subdirectory: "SPIRV")))
        let shader = Shader(function: ShaderFunction(library: library, name: "custom_filter_dither"),
                            arguments: [.float4(1, 0, 0, 1)])
        try await withGraphicsTestDeviceContext { device in
            defer { retainedResources = nil }
            for scene in 0..<72 {
                let paint = scene % 3
                let mode = scene / 3 % 2
                let basis = scene / 6 % 4
                let blend = scene / 24
                let original = native[scene*2304..<(scene+1)*2304]
                XCTAssertEqual(original.count, 2304)
                var expected: [UInt8]?
                for recorded in [false, true] {
                    let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(device.renderQueue()?.makeCommandBuffer()))
                    commands.captureIndexedVertices = true
                    var drawing = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                        viewport: CGRect(x: 0, y: 0, width: 24, height: 24), contentOffset: .zero,
                        contentScaleFactor: 1, resolution: CGSize(width: 24, height: 24), commandBuffer: commands))
                    retainedResources = drawing.deviceResources
                    drawing.clear(with: .clear)
                    func draw(_ context: inout GraphicsContext) {
                        context.clip(to: Path(CGRect(x: 0, y: 0, width: 24, height: 24)),
                                     style: .init(antialiased: false))
                        context.fill(Path(CGRect(x: 0, y: 0, width: 24, height: 24)),
                            with: .color(.green), style: .init(antialiased: mode == 0))
                        context.blendMode = [GraphicsContext.BlendMode.normal, .copy, .clear][blend]
                        let draw: (inout GraphicsContext) -> Void = { target in
                            if basis == 1 { target.translateBy(x: 0.25, y: -0.375) }
                            if basis >= 2 {
                                target.concatenate(CGAffineTransform(a: 0.9, b: 0.2, c: -0.15, d: 0.8, tx: 3, ty: 1))
                            }
                            let shading: GraphicsContext.Shading
                            switch paint {
                            case 0: shading = .color(.red)
                            case 1: shading = .linearGradient(Gradient(colors: [.red, .blue]),
                                startPoint: .zero, endPoint: CGPoint(x: 24, y: 24))
                            default: shading = .shader(shader)
                            }
                            target.stroke(Path(CGRect(x: 6, y: 5, width: 10, height: 9)), with: shading, lineWidth: 2)
                        }
                        if basis == 3 { context.drawLayer { child in draw(&child) } }
                        else { draw(&context) }
                    }
                    if recorded {
                        var recording = drawing.recordingContext(size: CGSize(width: 24, height: 24))
                        draw(&recording)
                        let contents = recording.recording!.moveContents()
                        contents.draw(in: drawing)
                    } else { draw(&drawing) }
                    drawing.finish()
                    // A primitive's raster viewport must not escape into the
                    // following command on the same render encoder.
                    for encoder in commands.encoders where encoder.viewports.count > 1 {
                        let first = encoder.viewports.first!, last = encoder.viewports.last!
                        XCTAssertEqual([last.x, last.y, last.width, last.height, last.nearZ, last.farZ],
                                       [first.x, first.y, first.width, first.height, first.nearZ, first.farZ],
                                       "scene=\(scene) recorded=\(recorded) viewport restoration")
                    }
                    let done = expectation(description: "Rect stroke task")
                    commands.addCompletedHandler { @Sendable _ in done.fulfill() }
                    XCTAssertNoThrow(try commands.commit())
                    wait(for: [done], timeout: 15)
                    let pixels = try readGraphicsRGBA8(drawing.backdrop, device: device, clampsRGBToAlpha: false)
                    if let output { try Data(pixels).write(to: output.appendingPathComponent("\(scene)-\(recorded).rgba")) }
                    let maximum = zip(pixels, original).map { abs(Int($0)-Int($1)) }.max() ?? 0
                    XCTAssertLessThanOrEqual(maximum, 2, "scene=\(scene) recorded=\(recorded)")
                    if let expected { XCTAssertTrue(pixels == expected, "scene=\(scene) replay") }
                    else { expected = pixels }
                    withExtendedLifetime(drawing) {}
                }
            }
        }
    }
}
