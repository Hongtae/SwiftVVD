import Foundation
import VVD
import XCTest
@testable import VUI

final class GraphicsContextShaderArgumentShapeTests: XCTestCase {
    private var retainedDeviceResources: AnyObject?
    override func tearDownWithError() throws { retainedDeviceResources = nil }

    func testFixedArgumentsPreserveScalarAndSingletonArrayShape() throws {
        let drawing = RBShader.DrawingContext(vectors: Array(repeating: .zero, count: 8))
        for color in [false, true] {
            let suffix = color ? "color" : "float"
            let scalar: VUI.Shader.Argument = color ? .color(.red) : .float(0.0625)
            let array: VUI.Shader.Argument = color ? .colorArray([.red]) : .floatArray([0.0625])
            for isArray in [false, true] {
                let name = "custom_shading_" + (isArray ? "single_array_" : "scalar_") + suffix
                let url = try shaderURL(name)
                let backend = try XCTUnwrap(VVD.SPIRVModule(data: Data(contentsOf: url)))
                XCTAssertTrue(backend.validate())
                let function = ShaderFunction(library: ShaderLibrary(url: url), name: name)
                let valid = Shader(function: function, arguments: [isArray ? array : scalar]).makeRBShader(in: EnvironmentValues())
                XCTAssertNoThrow(try valid.backendArguments(for: backend, boundingRect: .zero, drawingContext: drawing))
                let invalid = Shader(function: function, arguments: [isArray ? scalar : array]).makeRBShader(in: EnvironmentValues())
                XCTAssertThrowsError(try invalid.backendArguments(for: backend, boundingRect: .zero, drawingContext: drawing))
            }
        }
    }

    func testCompletePublicScalarAndArrayArgumentShape() throws {
        let device = try makeGraphicsTestDeviceContext()
        let selected = ProcessInfo.processInfo.environment["VUI_SHADER_ARGUMENT_SHAPE_SCENE"].flatMap(Int.init)
        var mismatches: [String] = []
        for scene in selected.map({ [$0] }) ?? Array(0..<264) {
            let output = OutputStream.toMemory()
            let data = try XCTUnwrap(Data(base64Encoded: shaderArgumentShapeReferences[scene]))
            guard case .success = decompress(input: InputStream(data: data), output: output, algorithm: .zstd) else {
                return XCTFail("Invalid complete reference")
            }
            let native = Array(try XCTUnwrap(output.property(forKey: .dataWrittenToMemoryStreamKey) as? Data))
            XCTAssertEqual(native.count, 4608)
            for variant in 0..<2 {
                let immediate = try render(scene, variant: variant, recorded: false, device: device)
                let recorded = try render(scene, variant: variant, recorded: true, device: device)
                XCTAssertEqual(recorded, immediate, "Replay scene \(scene)/\(variant)")
                for build in 0..<2 {
                    let expected = native[(build * 2304)..<((build + 1) * 2304)]
                    let maximum = zip(immediate, expected).map { abs(Int($0) - Int($1)) }.max() ?? 0
                    if maximum > 2 { mismatches.append("\(scene)/\(variant)/\(build):\(maximum)") }
                }
            }
        }
        XCTAssertTrue(mismatches.isEmpty,
                      "\(mismatches.count) complete-image mismatches: \(mismatches.prefix(30))")
    }

    private func render(_ scene: Int, variant: Int, recorded: Bool,
                        device: GraphicsDeviceContext) throws -> [UInt8] {
        let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
        let size = CGSize(width: 24, height: 24)
        var context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
            viewport: CGRect(origin: .zero, size: size), contentOffset: .zero, contentScaleFactor: 1,
            resolution: size, commandBuffer: commands))
        retainedDeviceResources = context.deviceResources
        context.clear(with: .clear)
        if recorded {
            var recorder = context.recordingContext(size: size)
            try draw(&recorder, scene: scene, variant: variant)
            recorder.recording!.moveContents().draw(in: context)
        } else { try draw(&context, scene: scene, variant: variant) }
        context.finish()
        let completed = expectation(description: "shader argument-shape readback")
        commands.addCompletedHandler { _ in completed.fulfill() }
        XCTAssertNoThrow(try commands.commit())
        wait(for: [completed], timeout: 10)
        let result = try readGraphicsRGBA8(context.backdrop, device: device, clampsRGBToAlpha: false)
        XCTAssertEqual(result.count, 2304)
        if let folder = ProcessInfo.processInfo.environment["VUI_SHADER_ARGUMENT_SHAPE_CAPTURE_DIRECTORY"] {
            let directory = URL(fileURLWithPath: folder)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data(result).write(to: directory.appendingPathComponent("vui-\(scene)-\(variant)-\(recorded).rgba"))
        }
        return result
    }

    private func argument(_ kind: Int) -> VUI.Shader.Argument {
        let color = VUI.Color(.sRGB, red: 0.0625, green: 0.25, blue: 0.5, opacity: 0.75)
        switch kind {
        case 0, 9: return .color(color)
        case 1, 10: return .float(0.0625)
        case 2: return .float2(0.0625, 0.25)
        case 3: return .float3(0.0625, 0.25, 0.5)
        case 4: return .float4(0.0625, 0.25, 0.5, 0.5)
        case 5, 7: return .colorArray([color])
        default: return .floatArray([0.0625])
        }
    }

    private func shaderURL(_ name: String) throws -> URL {
        let bundleURL = Bundle.module.bundleURL.deletingLastPathComponent()
            .appendingPathComponent(Bundle.module.bundleURL.lastPathComponent.replacingOccurrences(of: "VUITests", with: "VUI"))
        let bundle = try XCTUnwrap(Bundle(url: bundleURL))
        return try XCTUnwrap(bundle.url(forResource: name + ".frag", withExtension: "spv", subdirectory: "SPIRV"))
    }

    private func draw(_ context: inout GraphicsContext, scene: Int, variant: Int) throws {
        let profile = scene % 6
        let producer = (scene / 6) % 2
        let saved = (scene / 12) % 2
        let kind = scene / 24
        let role: String
        switch kind {
        case 0, 5: role = (variant == 0 ? "variable_" : "single_array_") + "color"
        case 1, 6: role = (variant == 0 ? "variable_" : "single_array_") + "float"
        case 2, 3, 4: role = "variable_float\(kind)"
        case 7, 9: role = "scalar_color"
        default: role = "scalar_float"
        }
        let name = "custom_shading_" + role
        let url = try shaderURL(name)
        let shader = Shader(function: ShaderFunction(library: ShaderLibrary(url: url), name: name),
                            arguments: [argument(kind)])
        var shading: GraphicsContext.Shading = producer == 0 ? .shader(shader) : .style(shader)
        let filter: GraphicsContext.Filter = profile >= 4 ?
            .layerShader(shader, maxSampleOffset: .zero) : .colorShader(shader)
        let options: GraphicsContext.FilterOptions = profile == 3 || profile == 5 ? .linearColor : []
        if saved == 1 {
            if profile < 2 { shading = context.resolve(shading) }
            else { context.addFilter(filter, options: options) }
        }
        var environment = context.environment
        environment.colorScheme = .dark
        context.environment = environment
        if saved == 0, profile >= 2 { context.addFilter(filter, options: options) }
        let draw: (inout GraphicsContext) -> Void = { target in
            for x in [4.0, 14.0] {
                target.fill(Path(CGRect(x: x, y: 5, width: 6, height: 9)),
                    with: profile >= 2 ? .color(.white) : shading,
                    style: .init(antialiased: false))
            }
        }
        if profile == 1 { context.drawLayer(content: draw) } else { draw(&context) }
    }
}

// Complete RGBA8 buffers for Debug and optimized builds.
private let shaderArgumentShapeReferences: [String] = [
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAES0BAGAAIyw4nwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAIyw4nwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAIyw4nwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAIyw4nwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAIyw4nwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAIyw4nwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAIyw4nwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAIyw4nwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAIyw4nwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAIyw4nwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAIyw4nwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAIyw4nwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAIyw4nwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAIyw4nwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAIyw4nwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAIyw4nwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAIyw4nwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAIyw4nwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAIyw4nwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAIyw4nwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAIyw4nwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAIyw4nwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAIyw4nwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAIyw4nwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAJDBAgAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAJDBAgAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAJDBAgAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAJDBAgAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAJDBAgAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAJDBAgAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAJDBAgAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAJDBAgAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAJDBAgAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAJDBAgAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAJDBAgAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAJDBAgAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAJDBAgAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAJDBAgAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAJDBAgAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAJDBAgAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAJDBAgAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAJDBAgAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAJDBAgAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAJDBAgAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAJDBAgAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAJDBAgAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAJDBAgAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAJDBAgAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAEUUAAAgAAQD80QMh",
    "KLUv/WAAES0BAGAAIyw4nwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAIyw4nwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAIyw4nwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAIyw4nwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAIyw4nwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAIyw4nwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAIyw4nwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAIyw4nwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAIyw4nwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAIyw4nwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAIyw4nwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAIyw4nwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAIyw4nwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAIyw4nwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAIyw4nwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAIyw4nwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAIyw4nwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAIyw4nwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAIyw4nwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAIyw4nwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAIyw4nwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAIyw4nwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAIyw4nwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAIyw4nwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAJDBAgAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAJDBAgAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAJDBAgAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAJDBAgAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAJDBAgAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAJDBAgAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAJDBAgAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAJDBAgAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAJDBAgAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAJDBAgAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAJDBAgAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAJDBAgAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAJDBAgAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAJDBAgAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAJDBAgAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAJDBAgAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAJDBAgAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAJDBAgAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAJDBAgAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAJDBAgAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAJDBAgAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAJDBAgAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAJDBAgAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAJDBAgAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
]
