import Foundation
import XCTest
import VVD
@testable import VUI

final class ShaderPointerArgumentsTests: XCTestCase {
    private let drawing = RBShader.DrawingContext(vectors: Array(repeating: .zero, count: 8))
    private var retainedDeviceResources: AnyObject?

    override func tearDownWithError() throws { retainedDeviceResources = nil }

    private func bytes(_ hex: String) -> Data {
        Data(stride(from: 0, to: hex.count, by: 2).map { offset in
            let start = hex.index(hex.startIndex, offsetBy: offset)
            return UInt8(hex[start..<hex.index(start, offsetBy: 2)], radix: 16)!
        })
    }

    private var sources: [(VUI.Shader.Argument, UInt32, Data, Data)] {
        [(.floatArray([0.25, 0.5, 0.75, 1, 0.25, 0.5, 0.75, 1]), 8,
          bytes("0000803e0000003f0000403f0000803f0000803e0000003f0000403f0000803f"),
          bytes("000000000000d03f000000000000e03f000000000000e83f000000000000f03f000000000000d03f000000000000e03f000000000000e83f000000000000f03f")),
         (.colorArray([
             .init(.sRGBLinear, red: 0.8, green: 0.25, blue: 0.5, opacity: 0.75),
             .init(.sRGB, red: 0.125, green: 0.5, blue: 0.25, opacity: 0.5)]), 2,
          bytes("6f3975366c38003a012c013400300038"),
          bytes("00e02d3f00a0ce3e00800d3f0000403f0020803d0020803e0000003e0000003f")),
         (.data(bytes("00340038003a003c00340038003a003c")), 16,
          bytes("00340038003a003c00340038003a003c"),
          bytes("0000803e0000003f0000403f0000803f0000803e0000003f0000403f0000803f"))]
    }

    private func pack(_ source: VUI.Shader.Argument, data: Data,
                      shader: VVD.SPIRVModule, name: String) throws -> RBShader.BackendArguments {
        let request = VUI.Shader(function: ShaderFunction(library: ShaderLibrary(data: data), name: name),
                                 arguments: [source]).makeRBShader(in: EnvironmentValues())
        try request.closure.validateArguments(for: shader, usage: .shapeStyle)
        return try request.backendArguments(for: shader, boundingRect: .zero, drawingContext: drawing)
    }

    private func fixture(_ target: String) throws -> (Data, VVD.SPIRVModule) {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "pointer_" + target, withExtension: "spv"))
        let data = try Data(contentsOf: url)
        let shader = try XCTUnwrap(VVD.SPIRVModule(data: data))
        XCTAssertTrue(shader.validate())
        return (data, shader)
    }

    func testNaturalPointerBuffersPreserveSourceBytesAndCounts() throws {
        for target in ["float", "float4", "half4", "data"] {
            let (data, shader) = try fixture(target)
            XCTAssertEqual(shader.resources.first?.members.first?.stride,
                           ["float": 4, "float4": 16, "half4": 8, "data": 4][target])
            for (index, source) in sources.enumerated() {
                do {
                    let packed = try pack(source.0, data: data, shader: shader, name: "pointer_transport")
                    XCTAssertEqual(packed.buffers[0], source.2, "\(target)/\(index)")
                    XCTAssertEqual(packed.pushConstants, withUnsafeBytes(of: source.1) { Data($0) },
                                   "\(target)/\(index)")
                } catch { XCTFail("\(target)/\(index): \(error)") }
            }
        }
    }

    func testWidenedColorCarrierTransportsHalfValuesFromEverySource() throws {
        let name = "custom_shading_variable_color"
        let bundleURL = Bundle.module.bundleURL.deletingLastPathComponent()
            .appendingPathComponent(Bundle.module.bundleURL.lastPathComponent.replacingOccurrences(of: "VUITests", with: "VUI"))
        let bundle = try XCTUnwrap(Bundle(url: bundleURL))
        let url = try XCTUnwrap(bundle.url(forResource: name + ".frag", withExtension: "spv", subdirectory: "SPIRV"))
        let data = try Data(contentsOf: url)
        let shader = try XCTUnwrap(VVD.SPIRVModule(data: data))
        XCTAssertEqual(shader.resources.first { $0.set == 2 }?.name, "_color_values")
        for (index, source) in sources.enumerated() {
            do {
                let packed = try pack(source.0, data: data, shader: shader, name: name)
                XCTAssertEqual(packed.buffers[0], source.3, "source \(index)")
                XCTAssertEqual(packed.pushConstants.prefix(4), withUnsafeBytes(of: source.1) { Data($0) })
            } catch { XCTFail("source \(index): \(error)") }
        }
    }

    func testEmptyPointerBuffersKeepZeroCountAndValidStorage() throws {
        let empty: [VUI.Shader.Argument] = [.floatArray([]), .colorArray([]), .data(Data())]
        for (target, size) in [("float", 4), ("float4", 16), ("half4", 8), ("data", 4)] {
            let (data, shader) = try fixture(target)
            for (index, source) in empty.enumerated() {
                do {
                    let packed = try pack(source, data: data, shader: shader, name: "pointer_transport")
                    XCTAssertEqual(packed.buffers[0], Data(repeating: 0, count: size))
                    XCTAssertEqual(packed.pushConstants, Data(repeating: 0, count: 4))
                } catch { XCTFail("\(target)/\(index): \(error)") }
            }
        }
    }

    func testCompletePublicPointerInvocationForNaturalBuffers() throws {
        let device = try makeGraphicsTestDeviceContext()
        let colors: [[UInt8]] = [
            [48, 64, 32, 255], [32, 64, 8, 255], [32, 64, 64, 255],
            [48, 64, 32, 255], [32, 32, 8, 255], [32, 32, 64, 255],
            [32, 135, 32, 255], [75, 58, 8, 255], [48, 64, 64, 255],
            [32, 32, 32, 255], [87, 60, 8, 255], [32, 58, 64, 255]
        ]
        for (target, name) in ["float", "float4", "half4", "data"].enumerated() {
            let (data, _) = try fixture(name)
            for (index, source) in sources.enumerated() {
                let expected = (0..<24).flatMap { y in
                    (0..<24).flatMap { x in
                        4..<20 ~= x && 4..<20 ~= y ? colors[target * 3 + index] : [UInt8](repeating: 0, count: 4)
                    }
                }
                for usage in 0..<3 {
                    for recorded in [false, true] {
                        let output = try render(data, source: source.0, usage: usage,
                                                recorded: recorded, device: device)
                        XCTAssertEqual(output, expected, "\(name)/\(index)/\(usage)/\(recorded)")
                    }
                }
            }
        }
    }

    func testWarmPointerFunctionsKeepTheFirstSourceFamily() throws {
        let device = try makeGraphicsTestDeviceContext()
        let first = VUI.Color(.sRGBLinear, red: 0.8, green: 0.25, blue: 0.5, opacity: 0.75)
        let second = VUI.Color(.sRGB, red: 0.125, green: 0.5, blue: 0.25, opacity: 0.5)
        let arguments: [VUI.Shader.Argument] = [
            .floatArray(Array(repeating: [Float(0.25), 0.5, 0.75, 1], count: 4).flatMap { $0 }),
            .colorArray(Array(repeating: [first, second], count: 8).flatMap { $0 }),
            sources[2].0
        ]
        let colors: [[[UInt8]]] = [
            [[48, 64, 64, 255], [32, 64, 64, 255], [32, 64, 64, 255]],
            [[32, 135, 64, 255], [75, 58, 64, 255], [48, 64, 64, 255]],
            [[32, 32, 64, 255], [87, 60, 64, 255], [32, 58, 64, 255]]
        ]
        for recorded in [false, true] {
            for (target, name) in ["float", "half4", "data"].enumerated() {
                let (data, _) = try fixture(name)
                for sequence in [[2, 0, 1], [0, 1, 2], [1, 2, 0]] {
                    let library = ShaderLibrary(data: data)
                    for source in sequence {
                        for usage in 0..<3 {
                            let output = try render(data, source: arguments[source], usage: usage,
                                                    recorded: recorded, device: device, library: library)
                            let color = source == sequence[0] ? colors[target][source] :
                                usage == 1 ? [UInt8](repeating: 255, count: 4) : [UInt8](repeating: 0, count: 4)
                            let expected = (0..<24).flatMap { y in
                                (0..<24).flatMap { x in
                                    4..<20 ~= x && 4..<20 ~= y ? color : [UInt8](repeating: 0, count: 4)
                                }
                            }
                            XCTAssertEqual(output, expected, "\(name)/\(sequence)/\(source)/\(usage)/\(recorded)")
                        }
                    }
                }
            }
        }
    }

    func testFailedOrdinaryLoadAndPromotionPreserveReceivingOffsets() throws {
        let graphics = try makeGraphicsTestDeviceContext()
        let logical = RBDevice(device: graphics.device)
        let frame = RBRenderFrame(device: logical.rbDevice)
        let url = try XCTUnwrap(Bundle.module.url(forResource: "promoted_values", withExtension: "spv"))
        let data = try Data(contentsOf: url)
        let usages: [VUI.Shader.UsageType] = [.shapeStyle, .colorEffect, .layerEffect]
        func expected(_ color: [UInt8]) -> [UInt8] {
            (0..<24).flatMap { y in (0..<24).flatMap { x in
                4..<20 ~= x && 4..<20 ~= y ? color : [UInt8](repeating: 0, count: 4)
            }}
        }
        for recorded in [false, true] {
            for usage in 0..<3 {
                let library = ShaderLibrary(data: data)
                func request(_ first: VUI.Shader.Argument) -> RBShader {
                    VUI.Shader(function: ShaderFunction(library: library, name: "promoted_values"),
                               arguments: [first, .float(0.875)]).makeRBShader(in: EnvironmentValues())
                }
                func draw(_ first: VUI.Shader.Argument) throws -> [UInt8] {
                    try render(data, source: first, usage: usage, recorded: recorded, device: graphics,
                               library: library, frame: frame, functionName: "promoted_values",
                               extraArguments: [.float(0.875)])
                }
                for _ in 0..<2 {
                    XCTAssertEqual(try draw(.float2(0.25, 0.5)), expected([0, 0, 0, 0]))
                }
                let first = request(.float2(0.25, 0.5))
                let function = try first.closure.function.function(in: frame, closure: first.closure, usage: usages[usage])
                XCTAssertNil(function.backend)
                XCTAssertFalse(function.explicitlyCompiled)
                XCTAssertFalse(function.isProtected)
                let parent = try XCTUnwrap(function.library)
                XCTAssertEqual(function.info.params.map(\.byteOffset), [0, 8])
                XCTAssertEqual(try draw(.float(0.25)), expected(usage == 1 ? [255, 255, 255, 255] : [0, 0, 0, 0]))
                XCTAssertThrowsError(try RBFunctionLibrary.compileShader(device: logical.rbDevice,
                    closure: first.closure, usage: usages[usage]))
                XCTAssertTrue(function.isProtected)
                XCTAssertTrue(parent.isProtected)
                XCTAssertNil(function.backend)
                XCTAssertFalse(function.explicitlyCompiled)
                let valid = request(.float(0.25))
                let promoted = try RBFunctionLibrary.compileShader(device: logical.rbDevice,
                    closure: valid.closure, usage: usages[usage])
                XCTAssertTrue(promoted === function)
                XCTAssertTrue(promoted.library === parent)
                XCTAssertEqual(promoted.info.params.map(\.byteOffset), [0, 8])
                XCTAssertEqual(promoted.backend?.parameterInfo.params.map(\.byteOffset), [0, 4])
                XCTAssertEqual(try draw(.float(0.25)), expected(usage == 1 ? [255, 255, 255, 255] : [0, 0, 0, 0]))
                // Compiled offset four reads the second component of the
                // current float2, rather than the second argument at offset eight.
                XCTAssertEqual(try draw(.float2(0.75, 0.125)), expected([191, 32, 128, 255]))
                XCTAssertNoThrow(try RBFunctionLibrary.compileShader(device: logical.rbDevice,
                    closure: first.closure, usage: usages[usage]))
            }
        }
    }

    private func render(_ data: Data, source: VUI.Shader.Argument, usage: Int,
                        recorded: Bool, device: GraphicsDeviceContext,
                        library: ShaderLibrary? = nil, frame: RBRenderFrame? = nil,
                        functionName: String = "pointer_transport",
                        extraArguments: [VUI.Shader.Argument] = []) throws -> [UInt8] {
        let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
        let bounds = CGRect(x: 0, y: 0, width: 24, height: 24)
        var context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
            viewport: bounds, contentOffset: .zero, contentScaleFactor: 1, resolution: bounds.size,
            commandBuffer: commands,
            renderFrame: frame.map { RBRenderFrame(device: $0.device, commandBuffer: commands) }))
        retainedDeviceResources = context.deviceResources
        context.clear(with: .clear)
        var shader = VUI.Shader(function: ShaderFunction(library: library ?? ShaderLibrary(data: data), name: functionName),
                                arguments: [source] + extraArguments)
        shader.dithersColor = false
        let draw: (inout GraphicsContext) -> Void = { drawing in
            if usage == 1 { drawing.addFilter(.colorShader(shader)) }
            if usage == 2 { drawing.addFilter(.layerShader(shader, maxSampleOffset: .zero)) }
            drawing.fill(Path(CGRect(x: 4, y: 4, width: 16, height: 16)),
                         with: usage == 0 ? .shader(shader) : .color(.white),
                         style: .init(antialiased: false))
        }
        if recorded {
            var recorder = context.recordingContext(size: bounds.size)
            draw(&recorder)
            recorder.recording!.moveContents().draw(in: context)
        } else { draw(&context) }
        context.finish()
        let completed = expectation(description: "pointer argument readback")
        commands.addCompletedHandler { _ in completed.fulfill() }
        XCTAssertNoThrow(try commands.commit())
        wait(for: [completed], timeout: 10)
        return try readGraphicsRGBA8(context.backdrop, device: device, clampsRGBToAlpha: false)
    }
}
