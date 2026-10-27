import Foundation
import VVD
import XCTest
@testable import VUI


final class GraphicsContextShaderOutputRangeTests: XCTestCase {
    private var retainedDeviceResources: AnyObject?

    override func tearDownWithError() throws {
        retainedDeviceResources = nil
    }

    func testCompletePublicShaderOutputRangeAndFollowingColorFilters() throws {
        let device = try makeGraphicsTestDeviceContext()
        let selected = ProcessInfo.processInfo.environment[
            "VUI_SHADER_OUTPUT_RANGE_SCENE"].flatMap(Int.init)
        for scene in selected.map({ [$0] }) ?? Array(0..<256) {
            let stream = OutputStream.toMemory()
            let compressed = try XCTUnwrap(Data(base64Encoded: outputRangeReferences[scene]))
            guard case .success = decompress(input: InputStream(data: compressed),
                                             output: stream,
                                             algorithm: .zstd) else {
                return XCTFail("Invalid complete reference")
            }
            let native = Array(try XCTUnwrap(stream.property(
                forKey: .dataWrittenToMemoryStreamKey) as? Data))
            XCTAssertEqual(native.count, 4608)
            let immediate = try render(scene, recorded: false, device: device)
            let recorded = try render(scene, recorded: true, device: device)
            XCTAssertEqual(recorded, immediate, "Replay scene \(scene)")
            for build in 0..<2 {
                let expected = native[(build * 2304)..<((build + 1) * 2304)]
                let maximum = zip(immediate, expected).map {
                    abs(Int($0) - Int($1))
                }.max() ?? 0
                XCTAssertLessThanOrEqual(maximum, 2,
                                        "Scene \(scene), native build \(build), max \(maximum)")
            }
        }
    }

    private func render(_ scene: Int, recorded: Bool,
                        device: GraphicsDeviceContext) throws -> [UInt8] {
        let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
        let size = CGSize(width: 24, height: 24)
        var context = try XCTUnwrap(GraphicsContext(
            sceneResources: SceneResources(),
            environment: .init(),
            viewport: CGRect(origin: .zero, size: size),
            contentOffset: .zero,
            contentScaleFactor: 1,
            resolution: size,
            commandBuffer: commands))
        retainedDeviceResources = context.deviceResources
        context.clear(with: .clear)
        if recorded {
            var recorder = context.recordingContext(size: size)
            try draw(&recorder, scene: scene)
            recorder.recording!.moveContents().draw(in: context)
        } else {
            try draw(&context, scene: scene)
        }
        context.finish()
        let completed = expectation(description: "output-range readback")
        commands.addCompletedHandler { _ in completed.fulfill() }
        XCTAssertNoThrow(try commands.commit())
        wait(for: [completed], timeout: 10)
        let pixels = try readGraphicsRGBA8(context.backdrop,
                                          device: device,
                                          clampsRGBToAlpha: false)
        XCTAssertEqual(pixels.count, 2304)
        if let folder = ProcessInfo.processInfo.environment[
            "VUI_SHADER_OUTPUT_RANGE_CAPTURE_DIRECTORY"] {
            let directory = URL(fileURLWithPath: folder)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data(pixels).write(to: directory.appendingPathComponent(
                "vui-\(scene)-\(recorded).rgba"))
        }
        return pixels
    }

    private func draw(_ context: inout GraphicsContext, scene: Int) throws {
        let linear = scene % 2 == 1
        let group = (scene / 2) % 2
        let profile = (scene / 4) % 4
        let payload = (scene / 16) % 4
        let use = scene / 64
        let value: SIMD4<Float> = switch payload {
        case 0: SIMD4(0.25, 0.5, 0.75, 1)
        case 1: SIMD4(-0.5, 2, 4, 1)
        case 2: SIMD4(-0.25, 1, 2, 0.5)
        default: SIMD4(2, 8, -1, 0.75)
        }
        let name = "custom_shading_output_range"
        let bundleURL = Bundle.module.bundleURL.deletingLastPathComponent()
            .appendingPathComponent(Bundle.module.bundleURL.lastPathComponent
                .replacingOccurrences(of: "VUITests", with: "VUI"))
        let bundle = try XCTUnwrap(Bundle(url: bundleURL))
        let url = try XCTUnwrap(bundle.url(forResource: name + ".frag",
                                          withExtension: "spv",
                                          subdirectory: "SPIRV"))
        let function = ShaderFunction(library: ShaderLibrary(url: url), name: name)
        var shader = Shader(function: function,
                            arguments: [.float4(value.x, value.y, value.z, value.w)])
        shader.dithersColor = false
        if use >= 2 {
            context.addFilter(use == 2 ? .colorShader(shader)
                : .layerShader(shader, maxSampleOffset: .zero))
        }
        let options: GraphicsContext.FilterOptions = linear ? .linearColor : []
        var matrix = ColorMatrix()
        matrix.r1 = 0.0625
        matrix.g2 = 0.0625
        matrix.b3 = 0.0625
        matrix.r5 = 0.125
        matrix.g5 = 0.25
        matrix.b5 = 0.125
        switch profile {
        case 1: context.addFilter(.colorMatrix(matrix, isPremultiplied: true), options: options)
        case 2: context.addFilter(.colorMatrix(matrix), options: options)
        case 3:
            context.addFilter(.contrast(0.125), options: options)
            context.addFilter(.brightness(0.25), options: options)
        default: break
        }
        let shading: GraphicsContext.Shading = use == 1 ? .style(shader) : .shader(shader)
        let draw: (inout GraphicsContext) -> Void = { target in
            for x in [4.0, 14.0] {
                target.fill(Path(CGRect(x: x, y: 5, width: 6, height: 9)),
                            with: use < 2 ? shading : .color(.white),
                            style: .init(antialiased: false))
            }
        }
        if group == 1 {
            context.drawLayer(content: draw)
        } else {
            draw(&context)
        }
    }
}

private let outputRangeReferences: [String] = [
    "KLUv/WAAES0BAGAAQIC//wAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAQIC//wAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAQIC//wAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAQIC//wAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAJEgs/wAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAZIxv/wAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAESUBAFAAJEgs/yBAIAAACAANDwT+0Bn8YHAMFbzKLbUCMIhLE7sKrg==",
    "KLUv/WAAES0BAGAAZIxv/wAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAJEgs/wAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAZIxv/wAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAJEgs/wAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAZIxv/wAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAgIeP/wAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAt7vB/wAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAgIeP/wAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAt7vB/wAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAEU0BAJAA////AAAAAAAAAAAAAAAAAAAGAAwPBP7QmfuBwRFXxqUi437TroIr",
    "KLUv/WAAEU0BAJAA////AAAAAAAAAAAAAAAAAAAGAAwPBP7QmfuBwRFXxqUi437TroIr",
    "KLUv/WAAEU0BAJAA////AAAAAAAAAAAAAAAAAAAGAAwPBP7QmfuBwRFXxqUi437TroIr",
    "KLUv/WAAEU0BAJAA////AAAAAAAAAAAAAAAAAAAGAAwPBP7QmfuBwRFXxqUi437TroIr",
    "KLUv/WAAES0BAGAAIFAw/wAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAY5h4/wAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAER0BAEgAIFAw/0AgAAAIAA0PBP7QGfxgcAwVvMottQIwhvsRuwqu",
    "KLUv/WAAES0BAGAAY5h4/wAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAIFAw/wAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAY5h4/wAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAIFAw/wAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAY5h4/wAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAeJeX/wAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAtsvL/wAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAeJeX/wAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAtsvL/wAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAEU0BAJAA//+AAAAAAAAAAAAAAAAAAAAGAAwPBP7QmfuBwRFXxqUi437TroIr",
    "KLUv/WAAEU0BAJAA//+AAAAAAAAAAAAAAAAAAAAGAAwPBP7QmfuBwRFXxqUi437TroIr",
    "KLUv/WAAEU0BAJAA//+AAAAAAAAAAAAAAAAAAAAGAAwPBP7QmfuBwRFXxqUi437TroIr",
    "KLUv/WAAEU0BAJAA//+AAAAAAAAAAAAAAAAAAAAGAAwPBP7QmfuBwRFXxqUi437TroIr",
    "KLUv/WAAES0BAGAAIFAwgAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAARXRjgAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAER0BAEgAIFAwgEAgAAAIAA0PBP7QGfxgcAwVvMottQIwhvsRuwqu",
    "KLUv/WAAES0BAGAARXRjgAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAEDAggAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAJFhSgAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAEDAggAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAJFhSgAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAPFxcgAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAQ3d3gAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAPFxcgAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAQ3d3gAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAEVUBAJgA//8AvwAAAAAAAAAAAAAAAAAABgANDwT+0Jn7gcERV8alIuPSxK6CKw==",
    "KLUv/WAAEVUBAJgA//8AvwAAAAAAAAAAAAAAAAAABgANDwT+0Jn7gcERV8alIuPSxK6CKw==",
    "KLUv/WAAEVUBAJgA//8AvwAAAAAAAAAAAAAAAAAABgANDwT+0Jn7gcERV8alIuPSxK6CKw==",
    "KLUv/WAAEVUBAJgA//8AvwAAAAAAAAAAAAAAAAAABgANDwT+0Jn7gcERV8alIuPSxK6CKw==",
    "KLUv/WAAES0BAGAAMFAgvwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAboZVvwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAESUBAFAAMFAgvyBAIAAACAANDwT+0Bn8YHAMFbzKLbUCMIhLE7sKrg==",
    "KLUv/WAAES0BAGAAboZVvwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAKEAYvwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAYHFBvwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAKEAYvwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAYHFBvwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAeXlavwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAl5d4vwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAeXlavwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAl5d4vwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAQIC//wAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAQIC//wAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAQIC//wAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAQIC//wAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAJEgs/wAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAZIxv/wAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAESUBAFAAJEgs/yBAIAAACAANDwT+0Bn8YHAMFbzKLbUCMIhLE7sKrg==",
    "KLUv/WAAES0BAGAAZIxv/wAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAJEgs/wAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAZIxv/wAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAJEgs/wAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAZIxv/wAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAgIeP/wAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAt7vB/wAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAgIeP/wAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAt7vB/wAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAEU0BAJAA////AAAAAAAAAAAAAAAAAAAGAAwPBP7QmfuBwRFXxqUi437TroIr",
    "KLUv/WAAEU0BAJAA////AAAAAAAAAAAAAAAAAAAGAAwPBP7QmfuBwRFXxqUi437TroIr",
    "KLUv/WAAEU0BAJAA////AAAAAAAAAAAAAAAAAAAGAAwPBP7QmfuBwRFXxqUi437TroIr",
    "KLUv/WAAEU0BAJAA////AAAAAAAAAAAAAAAAAAAGAAwPBP7QmfuBwRFXxqUi437TroIr",
    "KLUv/WAAES0BAGAAIFAw/wAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAY5h4/wAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAER0BAEgAIFAw/0AgAAAIAA0PBP7QGfxgcAwVvMottQIwhvsRuwqu",
    "KLUv/WAAES0BAGAAY5h4/wAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAIFAw/wAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAY5h4/wAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAIFAw/wAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAY5h4/wAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAeJeX/wAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAtsvL/wAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAeJeX/wAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAtsvL/wAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAEU0BAJAA//+AAAAAAAAAAAAAAAAAAAAGAAwPBP7QmfuBwRFXxqUi437TroIr",
    "KLUv/WAAEU0BAJAA//+AAAAAAAAAAAAAAAAAAAAGAAwPBP7QmfuBwRFXxqUi437TroIr",
    "KLUv/WAAEU0BAJAA//+AAAAAAAAAAAAAAAAAAAAGAAwPBP7QmfuBwRFXxqUi437TroIr",
    "KLUv/WAAEU0BAJAA//+AAAAAAAAAAAAAAAAAAAAGAAwPBP7QmfuBwRFXxqUi437TroIr",
    "KLUv/WAAES0BAGAAIFAwgAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAARXRjgAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAER0BAEgAIFAwgEAgAAAIAA0PBP7QGfxgcAwVvMottQIwhvsRuwqu",
    "KLUv/WAAES0BAGAARXRjgAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAEDAggAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAJFhSgAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAEDAggAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAJFhSgAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAPFxcgAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAQ3d3gAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAPFxcgAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAQ3d3gAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAEVUBAJgA//8AvwAAAAAAAAAAAAAAAAAABgANDwT+0Jn7gcERV8alIuPSxK6CKw==",
    "KLUv/WAAEVUBAJgA//8AvwAAAAAAAAAAAAAAAAAABgANDwT+0Jn7gcERV8alIuPSxK6CKw==",
    "KLUv/WAAEVUBAJgA//8AvwAAAAAAAAAAAAAAAAAABgANDwT+0Jn7gcERV8alIuPSxK6CKw==",
    "KLUv/WAAEVUBAJgA//8AvwAAAAAAAAAAAAAAAAAABgANDwT+0Jn7gcERV8alIuPSxK6CKw==",
    "KLUv/WAAES0BAGAAMFAgvwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAboZVvwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAESUBAFAAMFAgvyBAIAAACAANDwT+0Bn8YHAMFbzKLbUCMIhLE7sKrg==",
    "KLUv/WAAES0BAGAAboZVvwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAKEAYvwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAYHFBvwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAKEAYvwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAYHFBvwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAeXlavwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAl5d4vwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAeXlavwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAl5d4vwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAQIC//wAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAQIC//wAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAEeUAADAAQIC//wAGAA0PBP7QGfxgcAwVuMqNKxG7Cq4=",
    "KLUv/WAAEeUAADAAQIC//wAGAA0PBP7QGfxgcAwVuMqNKxG7Cq4=",
    "KLUv/WAAES0BAGAAQIC//wAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAQIC//wAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAEeUAADAAQIC//wAGAA0PBP7QGfxgcAwVuMqNKxG7Cq4=",
    "KLUv/WAAEeUAADAAQIC//wAGAA0PBP7QGfxgcAwVuMqNKxG7Cq4=",
    "KLUv/WAAES0BAGAAQIC//wAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAQIC//wAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAEeUAADAAQIC//wAGAA0PBP7QGfxgcAwVuMqNKxG7Cq4=",
    "KLUv/WAAEeUAADAAQIC//wAGAA0PBP7QGfxgcAwVuMqNKxG7Cq4=",
    "KLUv/WAAES0BAGAAQIC//wAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAQIC//wAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAEeUAADAAQIC//wAGAA0PBP7QGfxgcAwVuMqNKxG7Cq4=",
    "KLUv/WAAEeUAADAAQIC//wAGAA0PBP7QGfxgcAwVuMqNKxG7Cq4=",
    "KLUv/WAAEU0BAJAA////AAAAAAAAAAAAAAAAAAAGAAwPBP7QmfuBwRFXxqUi437TroIr",
    "KLUv/WAAEU0BAJAA////AAAAAAAAAAAAAAAAAAAGAAwPBP7QmfuBwRFXxqUi437TroIr",
    "KLUv/WAAEdUAACAA////BgAMDwT+0Bn8YHAMFYAayJWmXQVX",
    "KLUv/WAAEdUAACAA////BgAMDwT+0Bn8YHAMFYAayJWmXQVX",
    "KLUv/WAAEU0BAJAA////AAAAAAAAAAAAAAAAAAAGAAwPBP7QmfuBwRFXxqUi437TroIr",
    "KLUv/WAAEU0BAJAA////AAAAAAAAAAAAAAAAAAAGAAwPBP7QmfuBwRFXxqUi437TroIr",
    "KLUv/WAAEdUAACAA////BgAMDwT+0Bn8YHAMFYAayJWmXQVX",
    "KLUv/WAAEdUAACAA////BgAMDwT+0Bn8YHAMFYAayJWmXQVX",
    "KLUv/WAAEU0BAJAA////AAAAAAAAAAAAAAAAAAAGAAwPBP7QmfuBwRFXxqUi437TroIr",
    "KLUv/WAAEU0BAJAA////AAAAAAAAAAAAAAAAAAAGAAwPBP7QmfuBwRFXxqUi437TroIr",
    "KLUv/WAAEdUAACAA////BgAMDwT+0Bn8YHAMFYAayJWmXQVX",
    "KLUv/WAAEdUAACAA////BgAMDwT+0Bn8YHAMFYAayJWmXQVX",
    "KLUv/WAAEU0BAJAA////AAAAAAAAAAAAAAAAAAAGAAwPBP7QmfuBwRFXxqUi437TroIr",
    "KLUv/WAAEU0BAJAA////AAAAAAAAAAAAAAAAAAAGAAwPBP7QmfuBwRFXxqUi437TroIr",
    "KLUv/WAAEdUAACAA////BgAMDwT+0Bn8YHAMFYAayJWmXQVX",
    "KLUv/WAAEdUAACAA////BgAMDwT+0Bn8YHAMFYAayJWmXQVX",
    "KLUv/WAAEU0BAJAA//+AAAAAAAAAAAAAAAAAAAAGAAwPBP7QmfuBwRFXxqUi437TroIr",
    "KLUv/WAAEU0BAJAA//+AAAAAAAAAAAAAAAAAAAAGAAwPBP7QmfuBwRFXxqUi437TroIr",
    "KLUv/WAAEdUAACAA//+ABgAMDwT+0Bn8YHAMFYAayJWmXQVX",
    "KLUv/WAAEdUAACAA//+ABgAMDwT+0Bn8YHAMFYAayJWmXQVX",
    "KLUv/WAAEU0BAJAA//+AAAAAAAAAAAAAAAAAAAAGAAwPBP7QmfuBwRFXxqUi437TroIr",
    "KLUv/WAAEU0BAJAA//+AAAAAAAAAAAAAAAAAAAAGAAwPBP7QmfuBwRFXxqUi437TroIr",
    "KLUv/WAAEdUAACAA//+ABgAMDwT+0Bn8YHAMFYAayJWmXQVX",
    "KLUv/WAAEdUAACAA//+ABgAMDwT+0Bn8YHAMFYAayJWmXQVX",
    "KLUv/WAAEU0BAJAA//+AAAAAAAAAAAAAAAAAAAAGAAwPBP7QmfuBwRFXxqUi437TroIr",
    "KLUv/WAAEU0BAJAA//+AAAAAAAAAAAAAAAAAAAAGAAwPBP7QmfuBwRFXxqUi437TroIr",
    "KLUv/WAAEdUAACAA//+ABgAMDwT+0Bn8YHAMFYAayJWmXQVX",
    "KLUv/WAAEdUAACAA//+ABgAMDwT+0Bn8YHAMFYAayJWmXQVX",
    "KLUv/WAAEU0BAJAA//+AAAAAAAAAAAAAAAAAAAAGAAwPBP7QmfuBwRFXxqUi437TroIr",
    "KLUv/WAAEU0BAJAA//+AAAAAAAAAAAAAAAAAAAAGAAwPBP7QmfuBwRFXxqUi437TroIr",
    "KLUv/WAAEdUAACAA//+ABgAMDwT+0Bn8YHAMFYAayJWmXQVX",
    "KLUv/WAAEdUAACAA//+ABgAMDwT+0Bn8YHAMFYAayJWmXQVX",
    "KLUv/WAAEVUBAJgA//8AvwAAAAAAAAAAAAAAAAAABgANDwT+0Jn7gcERV8alIuPSxK6CKw==",
    "KLUv/WAAEVUBAJgA//8AvwAAAAAAAAAAAAAAAAAABgANDwT+0Jn7gcERV8alIuPSxK6CKw==",
    "KLUv/WAAEeUAADAA//8AvwAGAA0PBP7QGfxgcAwVuMqNKxG7Cq4=",
    "KLUv/WAAEeUAADAA//8AvwAGAA0PBP7QGfxgcAwVuMqNKxG7Cq4=",
    "KLUv/WAAEVUBAJgA//8AvwAAAAAAAAAAAAAAAAAABgANDwT+0Jn7gcERV8alIuPSxK6CKw==",
    "KLUv/WAAEVUBAJgA//8AvwAAAAAAAAAAAAAAAAAABgANDwT+0Jn7gcERV8alIuPSxK6CKw==",
    "KLUv/WAAEeUAADAA//8AvwAGAA0PBP7QGfxgcAwVuMqNKxG7Cq4=",
    "KLUv/WAAEeUAADAA//8AvwAGAA0PBP7QGfxgcAwVuMqNKxG7Cq4=",
    "KLUv/WAAEVUBAJgA//8AvwAAAAAAAAAAAAAAAAAABgANDwT+0Jn7gcERV8alIuPSxK6CKw==",
    "KLUv/WAAEVUBAJgA//8AvwAAAAAAAAAAAAAAAAAABgANDwT+0Jn7gcERV8alIuPSxK6CKw==",
    "KLUv/WAAEeUAADAA//8AvwAGAA0PBP7QGfxgcAwVuMqNKxG7Cq4=",
    "KLUv/WAAEeUAADAA//8AvwAGAA0PBP7QGfxgcAwVuMqNKxG7Cq4=",
    "KLUv/WAAEVUBAJgA//8AvwAAAAAAAAAAAAAAAAAABgANDwT+0Jn7gcERV8alIuPSxK6CKw==",
    "KLUv/WAAEVUBAJgA//8AvwAAAAAAAAAAAAAAAAAABgANDwT+0Jn7gcERV8alIuPSxK6CKw==",
    "KLUv/WAAEeUAADAA//8AvwAGAA0PBP7QGfxgcAwVuMqNKxG7Cq4=",
    "KLUv/WAAEeUAADAA//8AvwAGAA0PBP7QGfxgcAwVuMqNKxG7Cq4=",
    "KLUv/WAAES0BAGAAQIC//wAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAQIC//wAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAEeUAADAAQIC//wAGAA0PBP7QGfxgcAwVuMqNKxG7Cq4=",
    "KLUv/WAAEeUAADAAQIC//wAGAA0PBP7QGfxgcAwVuMqNKxG7Cq4=",
    "KLUv/WAAES0BAGAAQIC//wAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAQIC//wAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAEeUAADAAQIC//wAGAA0PBP7QGfxgcAwVuMqNKxG7Cq4=",
    "KLUv/WAAEeUAADAAQIC//wAGAA0PBP7QGfxgcAwVuMqNKxG7Cq4=",
    "KLUv/WAAES0BAGAAQIC//wAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAQIC//wAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAEeUAADAAQIC//wAGAA0PBP7QGfxgcAwVuMqNKxG7Cq4=",
    "KLUv/WAAEeUAADAAQIC//wAGAA0PBP7QGfxgcAwVuMqNKxG7Cq4=",
    "KLUv/WAAES0BAGAAQIC//wAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAQIC//wAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAEeUAADAAQIC//wAGAA0PBP7QGfxgcAwVuMqNKxG7Cq4=",
    "KLUv/WAAEeUAADAAQIC//wAGAA0PBP7QGfxgcAwVuMqNKxG7Cq4=",
    "KLUv/WAAEU0BAJAA////AAAAAAAAAAAAAAAAAAAGAAwPBP7QmfuBwRFXxqUi437TroIr",
    "KLUv/WAAEU0BAJAA////AAAAAAAAAAAAAAAAAAAGAAwPBP7QmfuBwRFXxqUi437TroIr",
    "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",
    "KLUv/WAAEeUAADAA//8AvwAGAA0PBP7QGfxgcAwVuMqNKxG7Cq4=",
    "KLUv/WAAEVUBAJgA//8AvwAAAAAAAAAAAAAAAAAABgANDwT+0Jn7gcERV8alIuPSxK6CKw==",
    "KLUv/WAAEVUBAJgA//8AvwAAAAAAAAAAAAAAAAAABgANDwT+0Jn7gcERV8alIuPSxK6CKw==",
    "KLUv/WAAEeUAADAA//8AvwAGAA0PBP7QGfxgcAwVuMqNKxG7Cq4=",
    "KLUv/WAAEeUAADAA//8AvwAGAA0PBP7QGfxgcAwVuMqNKxG7Cq4=",
    "KLUv/WAAEVUBAJgA//8AvwAAAAAAAAAAAAAAAAAABgANDwT+0Jn7gcERV8alIuPSxK6CKw==",
    "KLUv/WAAEVUBAJgA//8AvwAAAAAAAAAAAAAAAAAABgANDwT+0Jn7gcERV8alIuPSxK6CKw==",
    "KLUv/WAAEeUAADAA//8AvwAGAA0PBP7QGfxgcAwVuMqNKxG7Cq4=",
    "KLUv/WAAEeUAADAA//8AvwAGAA0PBP7QGfxgcAwVuMqNKxG7Cq4=",
]
