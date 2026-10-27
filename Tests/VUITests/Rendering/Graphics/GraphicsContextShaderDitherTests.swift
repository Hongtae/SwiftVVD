import Foundation
import VVD
import XCTest
@testable import VUI

final class GraphicsContextShaderDitherTests: XCTestCase {
    private var retainedDeviceResources: AnyObject?
    override func tearDownWithError() throws { retainedDeviceResources = nil }

    func testFragmentOutputWrapperSupportsLegacyModulesWithoutAnImport() throws {
        func instruction(_ op: UInt32, _ operands: [UInt32]) -> [UInt32] {
            [UInt32(operands.count + 1) << 16 | op] + operands
        }
        // Minimal float4 fragment, without any extended instructions. This
        // exercises both buffer representations and insertion of the import.
        for version: UInt32 in [0x00010000, 0x00010600] {
            var words: [UInt32] = [0x07230203, version, 0, 11, 0]
            words += instruction(17, [1])
            words += instruction(14, [0, 1])
            words += instruction(15, [4, 9, 0x6e69616d, 0, 8])
            words += instruction(16, [9, 7])
            words += instruction(71, [8, 30, 0])
            words += instruction(19, [1])
            words += instruction(22, [2, 32])
            words += instruction(23, [3, 2, 4])
            words += instruction(32, [4, 3, 3])
            words += instruction(33, [5, 1])
            words += instruction(43, [2, 6, Float(0.375).bitPattern])
            words += instruction(44, [3, 7, 6, 6, 6, 6])
            words += instruction(59, [4, 8, 3])
            words += instruction(54, [1, 9, 0, 5])
            words += instruction(248, [10])
            words += instruction(62, [8, 7])
            words += instruction(253, [])
            words += instruction(56, [])
            let wrapped = try ShaderFragmentOutput.dithering(words, entryPoint: "main")
            let shader = try XCTUnwrap(VVD.SPIRVModule(words: wrapped))
            XCTAssertTrue(shader.validate())
            XCTAssertEqual(shader.functions.map(\.name), ["main"])
            XCTAssertEqual(shader.descriptors.map(\.set), [1, 1])
            XCTAssertThrowsError(try ShaderFragmentOutput.dithering(words, entryPoint: "missing"))
            if let folder = ProcessInfo.processInfo.environment["VUI_SHADER_DITHER_CAPTURE_DIRECTORY"] {
                let directory = URL(fileURLWithPath: folder)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try wrapped.map(\.littleEndian).withUnsafeBytes { Data($0) }
                    .write(to: directory.appendingPathComponent("minimal-\(version)-dither.frag.spv"))
            }
        }
    }

    func testFragmentOutputWrapperPreservesUserResourcesAndArguments() throws {
        let bundleURL = Bundle.module.bundleURL.deletingLastPathComponent()
            .appendingPathComponent(Bundle.module.bundleURL.lastPathComponent.replacingOccurrences(of: "VUITests", with: "VUI"))
        let bundle = try XCTUnwrap(Bundle(url: bundleURL))
        let names = ["custom_filter_color", "custom_filter_color_position", "custom_filter_distortion",
            "custom_filter_distortion_position", "custom_filter_layer", "custom_filter_layer_position",
            "custom_filter_dither", "custom_filter_dither_distortion", "custom_filter_domain"]
        for name in names {
            let url = try XCTUnwrap(bundle.url(forResource: name + ".frag", withExtension: "spv",
                                               subdirectory: "SPIRV"))
            let original = try XCTUnwrap(VVD.SPIRVModule(data: Data(contentsOf: url), name: name))
            let entryPoint = try XCTUnwrap(original.functions.map(\.name).first)
            let words = try ShaderFragmentOutput.dithering(original.spirvData, entryPoint: entryPoint)
            let wrapped = try XCTUnwrap(VVD.SPIRVModule(words: words, name: name))
            XCTAssertTrue(wrapped.validate())
            XCTAssertEqual(wrapped.functions.map(\.name), original.functions.map(\.name))
            XCTAssertEqual(wrapped.pushConstantLayouts.map(\.size), original.pushConstantLayouts.map(\.size))
            XCTAssertEqual(wrapped.pushConstantLayouts.map(\.offset), original.pushConstantLayouts.map(\.offset))
            let user = wrapped.descriptors.filter { $0.set == 0 }
            XCTAssertEqual(user.map(\.binding), original.descriptors.map(\.binding))
            XCTAssertEqual(user.map(\.type), original.descriptors.map(\.type))
            XCTAssertEqual(user.map(\.count), original.descriptors.map(\.count))
            let owned = wrapped.descriptors.filter { $0.set == 1 }
            XCTAssertEqual(owned.count, 2)
            XCTAssertEqual(owned.first?.binding, 0)
            XCTAssertEqual(owned.first?.type, .storageBuffer)
            if let folder = ProcessInfo.processInfo.environment["VUI_SHADER_DITHER_CAPTURE_DIRECTORY"] {
                let directory = URL(fileURLWithPath: folder)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try words.map(\.littleEndian).withUnsafeBytes { Data($0) }
                    .write(to: directory.appendingPathComponent(name + "-dither.frag.spv"))
            }
        }
        XCTAssertThrowsError(try ShaderFragmentOutput.dithering([], entryPoint: "main"))
    }

    func testCompleteShaderDitherAndFollowingContrast() throws {
        let device = try makeGraphicsTestDeviceContext()
        for scene in 0..<96 {
            let output = OutputStream.toMemory()
            let data = try XCTUnwrap(Data(base64Encoded: shaderDitherReferences[scene]))
            guard case .success = decompress(input: InputStream(data: data), output: output, algorithm: .zstd) else {
                return XCTFail("Invalid complete reference")
            }
            let native = Array(try XCTUnwrap(output.property(forKey: .dataWrittenToMemoryStreamKey) as? Data))
            XCTAssertEqual(native.count, 4608)
            let immediate = try render(scene, recorded: false, device: device)
            let recorded = try render(scene, recorded: true, device: device)
            XCTAssertEqual(recorded, immediate, "Replay scene \(scene)")
            for build in 0..<2 {
                let expected = native[(build * 2304)..<((build + 1) * 2304)]
                let maximum = zip(immediate, expected).map { abs(Int($0) - Int($1)) }.max() ?? 0
                XCTAssertLessThanOrEqual(maximum, 2, "Scene \(scene), native build \(build), max \(maximum)")
            }
        }
    }

    func testDitherOptionChangesOutputBeforeFollowingContrast() throws {
        let device = try makeGraphicsTestDeviceContext()
        for factory in 0..<3 {
            for paint in [0, 3] {
                let off = factory * 32 + paint * 4 + 3
                let disabled = try render(off, recorded: false, device: device)
                let enabled = try render(off + 16, recorded: false, device: device)
                // A tolerated per-channel error must not turn this option
                // into a metadata-only no-op. Alpha remains unchanged.
                let maximum = zip(disabled, enabled).map { abs(Int($0) - Int($1)) }.max() ?? 0
                XCTAssertGreaterThanOrEqual(maximum, 27, "Factory \(factory), paint \(paint)")
                XCTAssertEqual(stride(from: 3, to: 2304, by: 4).map { disabled[$0] },
                               stride(from: 3, to: 2304, by: 4).map { enabled[$0] })
            }
        }
    }

    private func render(_ scene: Int, recorded: Bool, device: GraphicsDeviceContext) throws -> [UInt8] {
        let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
        let size = CGSize(width: 24, height: 24)
        var context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
            viewport: CGRect(origin: .zero, size: size), contentOffset: .zero, contentScaleFactor: 1,
            resolution: size, commandBuffer: commands))
        retainedDeviceResources = context.deviceResources
        context.clear(with: .clear)
        if recorded {
            var recorder = context.recordingContext(size: size)
            try drawDither(&recorder, scene: scene)
            recorder.recording!.moveContents().draw(in: context)
        } else { try drawDither(&context, scene: scene) }
        context.finish()
        let completed = expectation(description: "shader dither readback")
        commands.addCompletedHandler { _ in completed.fulfill() }
        XCTAssertNoThrow(try commands.commit())
        wait(for: [completed], timeout: 10)
        let result = try readGraphicsRGBA8(context.backdrop, device: device, clampsRGBToAlpha: false)
        if let folder = ProcessInfo.processInfo.environment["VUI_SHADER_DITHER_CAPTURE_DIRECTORY"] {
            let directory = URL(fileURLWithPath: folder)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data(result).write(to: directory.appendingPathComponent("vui-\(scene)-\(recorded).rgba"))
        }
        return result
    }
}

private func drawDither(_ context: inout GraphicsContext, scene: Int) throws {
    let profile = scene % 4
    let paint = (scene / 4) % 4
    let dither = (scene / 16) % 2
    let factory = scene / 32
    let alpha: Float = [0.75, 0.25, 0.01, 1][paint]
    let name = factory == 1 ? "custom_filter_dither_distortion" : "custom_filter_dither"
    let bundleURL = Bundle.module.bundleURL.deletingLastPathComponent()
        .appendingPathComponent(Bundle.module.bundleURL.lastPathComponent.replacingOccurrences(of: "VUITests", with: "VUI"))
    let bundle = try XCTUnwrap(Bundle(url: bundleURL))
    let url = try XCTUnwrap(bundle.url(forResource: name + ".frag", withExtension: "spv",
                                      subdirectory: "SPIRV"))
    var shader = Shader(function: ShaderFunction(library: ShaderLibrary(url: url), name: name),
                        arguments: [.float4(alpha * 0.5, alpha * 0.5, alpha * 0.5, alpha)])
    shader.dithersColor = dither == 1
    let filter: GraphicsContext.Filter = switch factory {
    case 0: .colorShader(shader)
    case 1: .distortionShader(shader, maxSampleOffset: CGSize(width: 3, height: 2))
    default: .layerShader(shader, maxSampleOffset: CGSize(width: 3, height: 2))
    }
    // Styles execute in reverse addition order; contrast receives shader output.
    if profile == 3 { context.addFilter(.contrast(32)) }
    context.addFilter(filter)
    let draw: (inout GraphicsContext) -> Void = { target in
        for x in (profile == 2 ? [4.0, 14.0] : [profile == 0 ? 0.0 : 4.0]) {
            let rect = profile == 0 ? CGRect(x: 0, y: 0, width: 24, height: 24)
                : CGRect(x: x, y: 5, width: 6, height: 10)
            target.fill(Path(rect), with: .color(Color(.sRGB, red: 0.5, green: 0.5, blue: 0.5,
                        opacity: Double(alpha))), style: .init(antialiased: false))
        }
    }
    if profile == 2 { context.drawLayer(content: draw) } else { draw(&context) }
}

// Complete RGBA8 buffers for Debug and optimized builds.
private let shaderDitherReferences: [String] = [
    "KLUv/WAAEV0AACBgYGC/AQD5ob9E",
    "KLUv/WAAEeUAADAAYGBgvwAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEeUAADAAYGBgvwAGAA0PBP7QE/xgdgwVuMqNKxG7Cq4=",
    "KLUv/WAAEeUAADAAb29vvwAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEV0AACAgICBAAQD5ob9E",
    "KLUv/WAAEeUAADAAICAgQAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEeUAADAAICAgQAAGAA0PBP7QE/xgdgwVuMqNKxG7Cq4=",
    "KLUv/WAAEeUAADAAICAgQAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEV0AACABAQEDAQD5ob9E",
    "KLUv/WAAEeUAADAAAQEBAwAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEeUAADAAAQEBAwAGAA0PBP7QE/xgdgwVuMqNKxG7Cq4=",
    "KLUv/WAAEcUAABAAAwaAUB8KDwT+PcHP7BgqBlL3866CHQ==",
    "KLUv/WAAEV0AACCAgID/AQD5ob9E",
    "KLUv/WAAEeUAADAAgICA/wAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEeUAADAAgICA/wAGAA0PBP7QE/xgdgwVuMqNKxG7Cq4=",
    "KLUv/WAAEeUAADAAj4+P/wAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEa0LAOJJCQfwAYAQDYIEJ19mOPkTT+ZhnCGfFL7PBOR0QjgFgA4QCtkEhziAnajgGIUkQAjIDFnVABIIQBgcCIZzKImC0Cva3P9/AP0YiN0dydgGn8h24fB9lfIYZP6YXeq0H984VcCque9tauMacXOZyXNi0eA/Hm3jmeWHTOOQoY5bwXIZey+pC9kfwqE/9u0S5OtcURl/r/IrzYVkAr3ZkPxW12+08Za2MXfhDLdFEtgNpfDvbTMxtyTPBYyw2BzwR8BOwqFx1xCBgf3Q3E5dqb3DKAv33kuwzQJrm+5ln1eEtZINb/u9C97Rub8Krf4pQv/k9z1f9YLzz8nh7RfREpotf4JPQw2czoc3o18WmU9+Lno/jb2zEXNr2HUj5B77ufoH3yizFLeSz3kD/R/6HpaXZwpcjKP3JneFqXV8LByvCS9SHjQrFySSLqDXsc8cKuA9+Sn6+Rpkjg2f/FFGPmQX83zp+GvjqP8jZBDsDxNXO58oFx8=",
    "KLUv/WAAEfUDAHQCAF9gYL9gX2BfAGBgX19gX18AX19gv19fX19fYGBfYGBfAF9gX2BfJaDgWFcDcNRAZNUADQ+kv8ql0r6WKmI8mQ0jO6+EcEMjcdCfwfbC9RX9dDdAZ3Zc6GMXAZlo5qUXPVBCnjwvlww520EUR6GWE3uVIaMdNBIy2dUyAg==",
    "KLUv/WAAEW0GAIQDAF9gYL9gX2BfX79gX19fAGBfYF9fX19fAF9gYF9fYGBfYF9fX19fXwBfX2BfX19fYF9fYF9fYL9GoPDaRgBgigCJGQcND6S/tnBV7ZO5ao24i4m7Fe/PEkdavq6mo/wn2S1mjZLnenK4Q7mfH2DUkVCkuTTu4OcqRjHLNw6IjHd0t81xsgT8sUwnZ//IaaPFGtmQfc4yw9RsYHE6P1qskEHO59HQFvkw6AptefNofhxtzbxk2FPrzuAVGd5SDnUXi/DzGzqyMtnViwI=",
    "KLUv/WAAEfUDAHQCAFBvb79vUG9QAG9vUFBvUFAAUFBvv1BQUFBQb29Qb29QAFBvUG9QJaDgWFcDcNRAZNUADQ+kv8ql0r6WKmI8mQ0jO6+EcEMjcdCfwfbC9RX9dDdAZ3Zc6GMXAZlo5qUXPVBCnjwvlww520EUR6GWE3uVIaMdNBIy2dUyAg==",
    "KLUv/WAAEV0AACAgICBAAQD5ob9E",
    "KLUv/WAAEeUAADAAICAgQAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEeUAADAAICAgQAAGAA0PBP7QE/xgdgwVuMqNKxG7Cq4=",
    "KLUv/WAAEeUAADAAICAgQAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEV0AACABAQEDAQD5ob9E",
    "KLUv/WAAEeUAADAAAQEBAwAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEeUAADAAAQEBAwAGAA0PBP7QE/xgdgwVuMqNKxG7Cq4=",
    "KLUv/WAAEcUAABAAAwaAUB8KDwT+PcHP7BgqBlL3866CHQ==",
    "KLUv/WAAEdUMADLPDQfwAQCENEBMIWR8huAkIQTSBAKaAIEmC8ABwgkMeEgwyb4skwA7H0x2Sgjk/oCUL1M2BfYhwjiAoajQ0AaNAkAGwMzUmQESCHAwGMlRKQ3TUirbWP//Af0YSNs94/QLD4fuBzth5jjBb91//jk+YODk/n4DtX3/QTCxVKEwlRww7ye99coCO0DNWroex49IfZu9TDwo3vAWKE3j6R0Z4NlafNXt2zygvLI3kZ/UNpoDI7yUtwb+wOlH7Z9v4GsFqSxYvR5+9Szog3Ibc3uxg9JPW2eS/Jogi0y+UfgI+eX64yXOoq5msV+ZizS21ek9I5+BDDLG9C7+l4QznlTG+TxKbDC0unaKVyc+hHY+11CfcBwIMAZ8DzDe6Wj3YLO2ol4ED0ktHs5Ex+2rmhoDNYashaEjeP3rfQ7kxxs/sdpz2WvsvOHU7wouZYzaX6fNvzHydU4tZnxp+36wJP7D+Tc5Wsge4Unn+7mHYY7OegV7s78XlaeEDn+8ZE6BpAp+jZ1NuALBki7DzbwM6H739Z/IDEOAZCop",
    "KLUv/WAAEVUEAMQCAH+AgP9/f4D/gIB//wCAgH//gH9//3+Af4CAf4B/f39/f4CAf3+AgH+Af38mgCCR7QYNDwT+lUGlfa2srAi9BLYK50OD7tgVCOeQFb/7+scXWVznZMEvG/mQ3+teLCGHhr6B/1jUGzhfNIhrDI3sQIcGBxZ/htExoAHWXSbhUG+ulw13jV0FMQ==",
    "KLUv/WAAEQUHAKQDAH+AgP9/f4D/gIB//3+Af3//gACAgH+Af4CAgP+AgH//gACAgH9/f4CAgIB/f39/gH+AgH9/gICAgEmgQI+CBDDGGJoyKwAND8T/trfSPtmrV8H9RRW/JdZMMyibI4R2mXti+BUOjvEPLXJUHkNwzRi/JPemAgMaJ3OSY2ES86Xbj8QrGLUwjsfiwI1ndDFr8QWMfTgvveJczExho8YXi1H8ujiU85o/VKN3yxUTsXaH3LPL8/8q5tm08+KByxHvhczVBL2V68A82csYYBjcWD3fpO798+YRUwVlVwEK",
    "KLUv/WAAEVUEAMQCAHCPj/9wcI//j49w/wCPj3D/j3Bw/3CPcI+PcI9wcHBwcI+PcHCPj3CPcHAmgCCR7QYNDwT+lUGlfa2srAi9BLYK50OD7tgVCOeQFb/7+scXWVznZMEvG/mQ3+teLCGHhr6B/1jUGzhfNIhrDI3sQIcGBxZ/htExoAHWXSbhUG+ulw13jV0FMQ==",
    "KLUv/WAAEV0AACBgYGC/AQD5ob9E",
    "KLUv/WAAEeUAADAAYGBgvwAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAES0BAGAAYGBgvwAAAAAAAAAHAA0PBP7QE/xgdgwVuApYyjEuTewquAI=",
    "KLUv/WAAEeUAADAAb29vvwAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEV0AACAgICBAAQD5ob9E",
    "KLUv/WAAEeUAADAAICAgQAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAES0BAGAAICAgQAAAAAAAAAAHAA0PBP7QE/xgdgwVuApYyjEuTewquAI=",
    "KLUv/WAAEeUAADAAICAgQAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEV0AACABAQEDAQD5ob9E",
    "KLUv/WAAEeUAADAAAQEBAwAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAES0BAGAAAQEBAwAAAAAAAAAHAA0PBP7QE/xgdgwVuApYyjEuTewquAI=",
    "KLUv/WAAEcUAABAAAwaAUB8KDwT+PcHP7BgqBlL3866CHQ==",
    "KLUv/WAAEV0AACCAgID/AQD5ob9E",
    "KLUv/WAAEeUAADAAgICA/wAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAES0BAGAAgICA/wAAAAAAAAAHAA0PBP7QE/xgdgwVuApYyjEuTewquAI=",
    "KLUv/WAAEeUAADAAj4+P/wAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEc0HAEKHCQjgAf9PdvkrDgHKEYhiHI97g4RSiKZQCG1MXSmASqgb4SpYCmeqV6DAGI3RACDIGCKq6gD9GMh9axrx1fU7p5mKhff8AW86q+z15Ofk7kjTtC6dIw1nEO2yXbLkVmgTzPtFhRqWHMyTR2Z/J9GrseH7WDnafGLXY1Lbn4W1xrlh70eMX/r8XYnZxR7ZzI0zYADvgmKwQyxa1lGGcpyJ1By9ZF7x2XHcXSKp/CWngc+lLmYwzurn4qUPAzeOris8ft30uVTX65Ifz5PmdkjxlfH2ceSVzJExLJo3XQrlAsNbzad/9S97/Fc5OBozwgv77MPiZ3nlBw==",
    "KLUv/WAAEb0CANgAX2Bhv2BfYL9gYABgYF9hYb9fYV9hYV9hYV8VgNDatm4NDwT+KoNK+1qpMkLPG6LoBooBLNpFAZkCyhoOOzfxQToFMB/NwAgT7RjTLSCQi64rZ1dBDQ==",
    "KLUv/WAAETUEAPQCAF9gYb9gX2C/YGAAYGFhYGFfX19hYb9fYV9hX19gYGFhX2FhYV9gYWFfX2FfYL8soMA0owOwVgAGbAAND8RfW1V5+2SrZcRyhMYbaYLeeGDUan8yaLkMK75WgOV+Z5hBeValNDdFJstJN3quqQlHwtjtyhi3EGT2uxBuHYsAHYKcXTU6",
    "KLUv/WAAEb0CANgAUG+Pv29Qb79vbwBvb1CPj79Qj1CPj1CPj1AVgNDatm4NDwT+KoNK+1qpMkLPG6LoBooBLNpFAZkCyhoOOzfxQToFMB/NwAgT7RjTLSCQi64rZ1dBDQ==",
    "KLUv/WAAEV0AACAgICBAAQD5ob9E",
    "KLUv/WAAEeUAADAAICAgQAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAES0BAGAAICAgQAAAAAAAAAAHAA0PBP7QE/xgdgwVuApYyjEuTewquAI=",
    "KLUv/WAAEeUAADAAICAgQAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEV0AACABAQEDAQD5ob9E",
    "KLUv/WAAEeUAADAAAQEBAwAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAES0BAGAAAQEBAwAAAAAAAAAHAA0PBP7QE/xgdgwVuApYyjEuTewquAI=",
    "KLUv/WAAEcUAABAAAwaAUB8KDwT+PcHP7BgqBlL3866CHQ==",
    "KLUv/WAAEZUMAIaQFAfgA/DgDyAEEQARABEAmoXU1pQT5dAZEXoh2MohexWXrBUKNSp0mRAc2NFiUzVgFBWBHBNkebioRHZml2JyKgIUAFfqBZBFegEFao0UatuGZB2Ai6iAlJEGAQBAiADVkHUAEmhwMByLYQ1F8RDQTiGrUAEIULT0Af0YiJF5a9NI3yfAObM4hkA+1v5W5/gci2ERvCqwjIZ9b/l0/7fZrBWxVR1PZjX/HRo35N6MgVMva+dGjGtXpQ/b/MM+O5wZCn7rW9LirJIubWC/scNIEGv/uRaneg5v8E3rk2qLE2ehV6S7MinsTVRXpTi6Vn9P/i3gizDk06RdSo9GW24Edg0nPLeiP2x4A6uxpFkzrkNZY70+NmfV99NZcG22Eeg2eq45pedeMKzxsYCtbGk3wBkSWQf7IX8JMD3AcGrUzPavkf2AyaH+BdQhRX6VA87Neo9z0HbkAtEGHNA3RnSN/gQwp8U3EJMfD3v2hIf2d9C1cAUD/Kq+bydOif0311zpjsKprNVAk/I/Qge+CGFPEg==",
    "KLUv/WAAEWUDADQCAH+Agf+Af4CAAICAf3+AgYH/f4F/f39/gf+BgYB/f4GBgX8doMC0FIsB0DJIIlUHDQ/kr/KtbF9LqhXPK5jZWc5RRwhXhux8fchh4bewVg8e/Rg7z+OxAoLTO8h0FJ04bxsIVIiAZVfBCg==",
    "KLUv/WAAEcUFAOQDAH+Agf+Af4CAAICBgP+Bf4CAAICAf39/gICAf4CBgYF/gX9/gICB/4GBgP9/gIF/gX+Bf4GBgYB/gX9/gf85oPCaSg2AjgAYjQIND4S/tqAq7ZNVfcYOiZufC4cjkLuwHlY+MO7riEievb8MuNkI3IVakW1ILfRbQbhzckw/ZSit28QwkUK2+X2sCIDGRI4ssdcYI15X86Zlu8rqKFL0B4R9+iM2bSAd4HKG2MMiCDo29JBdVTY=",
    "KLUv/WAAEWUDADQCAHCPr/+PcI+PAI+PcHCPr6//cK9wcHBwr/+vr49wcK+vr3AdoMC0FIsB0DJIIlUHDQ/kr/KtbF9LqhXPK5jZWc5RRwhXhux8fchh4bewVg8e/Rg7z+OxAoLTO8h0FJ04bxsIVIiAZVfBCg==",
    "KLUv/WAAEV0AACBgYGC/AQD5ob9E",
    "KLUv/WAAEeUAADAAYGBgvwAGANkPBP7QGyowZww/dJ+baxKICq4=",
    "KLUv/WAAEdUAACgAYGBgvwUA2Q8E/tAbKihnDD8IdyIQFVwB",
    "KLUv/WAAEeUAADAAb29vvwAGANkPBP7QGyowZww/dJ+baxKICq4=",
    "KLUv/WAAEV0AACAgICBAAQD5ob9E",
    "KLUv/WAAEeUAADAAICAgQAAGANkPBP7QGyowZww/dJ+baxKICq4=",
    "KLUv/WAAEdUAACgAICAgQAUA2Q8E/tAbKihnDD8IdyIQFVwB",
    "KLUv/WAAEeUAADAAICAgQAAGANkPBP7QGyowZww/dJ+baxKICq4=",
    "KLUv/WAAEV0AACABAQEDAQD5ob9E",
    "KLUv/WAAEeUAADAAAQEBAwAGANkPBP7QGyowZww/dJ+baxKICq4=",
    "KLUv/WAAEdUAACgAAQEBAwUA2Q8E/tAbKihnDD8IdyIQFVwB",
    "KLUv/WAAEcUAABAAAwaAUB/WDwT+vaFizhh+AFTXNKKCHQ==",
    "KLUv/WAAEV0AACCAgID/AQD5ob9E",
    "KLUv/WAAEeUAADAAgICA/wAGANkPBP7QGyowZww/dJ+baxKICq4=",
    "KLUv/WAAEdUAACgAgICA/wUA2Q8E/tAbKihnDD8IdyIQFVwB",
    "KLUv/WAAEeUAADAAj4+P/wAGANkPBP7QGyowZww/dJ+baxKICq4=",
    "KLUv/WAAEa0LAOJJCQfwAYAQDYIEJ19mOPkTT+ZhnCGfFL7PBOR0QjgFgA4QCtkEhziAnajgGIUkQAjIDFnVABIIQBgcCIZzKImC0Cva3P9/AP0YiN0dydgGn8h24fB9lfIYZP6YXeq0H984VcCque9tauMacXOZyXNi0eA/Hm3jmeWHTOOQoY5bwXIZey+pC9kfwqE/9u0S5OtcURl/r/IrzYVkAr3ZkPxW12+08Za2MXfhDLdFEtgNpfDvbTMxtyTPBYyw2BzwR8BOwqFx1xCBgf3Q3E5dqb3DKAv33kuwzQJrm+5ln1eEtZINb/u9C97Rub8Krf4pQv/k9z1f9YLzz8nh7RfREpotf4JPQw2czoc3o18WmU9+Lno/jb2zEXNr2HUj5B77ufoH3yizFLeSz3kD/R/6HpaXZwpcjKP3JneFqXV8LByvCS9SHjQrFySSLqDXsc8cKuA9+Sn6+Rpkjg2f/FFGPmQX83zp+GvjqP8jZBDsDxNXO58oFx8=",
    "KLUv/WAAEcUFAKIFBwjgAf9SSlXnD9kvbX273XpqnjrXXq6RKt2mSkVCoNCyOIIEUMjMAFIH2Q+kv2S3UsiNrn4K9w9zTtkOhkT6p+qVGzEi7pj/boPZhczRHw5u6hurLRg3CV/OhezGzjPQeyl+adhIxWqfSvTZIONxnn542ODmVV0cO/sCZ37RfRtBuCODfTie32BGPPmn6xJ20RrodqwoA05vSheEo8PHxJvNvh9ax+D/DQFjnmh6O1ubbSDqzQE=",
    "KLUv/WAAEQ0IAHLFBgjgAf9SSlXnD+l7+zfXvu6pcCW87PSVblOlIm+oEHnSAlCIjJBVFRJAYAhwJESJaZIY5NAtbP3/zQHZD8S3hCJoIOTLp/9O2zV3NvQZ+DBkYiH44HsR/qPv3Gw87y3+XxVWE/rcPsE7ow4f36HMlPzbDfmmeedH8Trq+ifbQbAt25/nQQjJQIXYGdbYxb6CwQhDzBX5wySfCotxjxOus17QLH7ADcynuKMgJ/3meUIdcs/7rxYkxmhPtlR+gotxBb32yv9rSLmBX/WXRIo/CIbocoAPO/+fbDlv8+RRB5F7+LmLzXjdv3Hc/ykwinvQPeJtKnXe28zGfJ8pyMGx",
    "KLUv/WAAEcUFAKIFBwjgAT9OtprfD9kvbX273XpqnjrXXq6RKt2mSkVCoNCyOIIEUMjMAFIH2Q+kv2S3UsiNrn4K9w9zTtkOhkT6p+qVGzEi7pj/boPZhczRHw5u6hurLRg3CV/OhezGzjPQeyl+adhIxWqfSvTZIONxnn542ODmVV0cO/sCZ37RfRtBuCODfTie32BGPPmn6xJ20RrodqwoA05vSheEo8PHxJvNvh9ax+D/DQFjnmh6O1ubbSDqzQE=",
    "KLUv/WAAEV0AACAgICBAAQD5ob9E",
    "KLUv/WAAEeUAADAAICAgQAAGANkPBP7QGyowZww/dJ+baxKICq4=",
    "KLUv/WAAEdUAACgAICAgQAUA2Q8E/tAbKihnDD8IdyIQFVwB",
    "KLUv/WAAEeUAADAAICAgQAAGANkPBP7QGyowZww/dJ+baxKICq4=",
    "KLUv/WAAEV0AACABAQEDAQD5ob9E",
    "KLUv/WAAEeUAADAAAQEBAwAGANkPBP7QGyowZww/dJ+baxKICq4=",
    "KLUv/WAAEdUAACgAAQEBAwUA2Q8E/tAbKihnDD8IdyIQFVwB",
    "KLUv/WAAEcUAABAAAwaAUB/WDwT+vaFizhh+AFTXNKKCHQ==",
    "KLUv/WAAEdUMADLPDQfwAQCENEBMIWR8huAkIQTSBAKaAIEmC8ABwgkMeEgwyb4skwA7H0x2Sgjk/oCUL1M2BfYhwjiAoajQ0AaNAkAGwMzUmQESCHAwGMlRKQ3TUirbWP//Af0YSNs94/QLD4fuBzth5jjBb91//jk+YODk/n4DtX3/QTCxVKEwlRww7ye99coCO0DNWroex49IfZu9TDwo3vAWKE3j6R0Z4NlafNXt2zygvLI3kZ/UNpoDI7yUtwb+wOlH7Z9v4GsFqSxYvR5+9Szog3Ibc3uxg9JPW2eS/Jogi0y+UfgI+eX64yXOoq5msV+ZizS21ek9I5+BDDLG9C7+l4QznlTG+TxKbDC0unaKVyc+hHY+11CfcBwIMAZ8DzDe6Wj3YLO2ol4ED0ktHs5Ex+2rmhoDNYashaEjeP3rfQ7kxxs/sdpz2WvsvOHU7wouZYzaX6fNvzHydU4tZnxp+36wJP7D+Tc5Wsge4Unn+7mHYY7OegV7s78XlaeEDn+8ZE6BpAp+jZ1NuALBki7DzbwM6H739Z/IDEOAZCop",
    "KLUv/WAAEY0HAPQDAH+AgP+AgID/f4B//4B/gH9/f4CA/wB/f4CAgACAf3+Af39/gICAgH+AgH8AgID/f39/f4CAf39/gIB/gH9/VKgwd/YHUMrIgJEVYgiIEJoFGmeZMeL/97RluAHZD6RtsnuE3Ohruwh0bnfuDeqo8G/iDLhHJ0V4GfdN75l/nhAOCV+yMQ7nfJ2qsdI7ivEyezA23jE5AfGc0BD5661VOS8JMxH8IdFHjve25TM1OP7UkFaLJM9/zwjc/GIyY7NEPd0wAur48j4+5bifC+PRs19CE/ci1xw+s/by1mZwi/yyfyMkb/GyyKxB/yCOEgM=",
    "KLUv/WAAEeUIAGJFBwngAf9vjFSVzg+X6+7W3YXhZrlrK4Ve01s2VSoCgIKoQHMr+gBQQKaKqgoSgECIaAIKr6hHU8b+/2cA2Q+k/lD3H/Kl9ZX4ZyPzx3+aPeEOHPNx9MCjC76uYX1jH3uPqEHcx366I8TbjqEtYz6zz5NhGLh7rc/9Kx8e4x+U9z3OwD7pq16gcz17W+rAMSNmrOp2rb4UB/HEyXlpyKrjuaINvi19mA3/oHY0ZD/eKbnARWOG966fPF1rRNysHVgvcv0P4SLpxHMd+KtwENvt/CuTZwuuw+jguISx173nF1S/0HwHM5Uv5eM5TN8St9wm4QHc4+q1HODj9XS5TuUTz6jc1yTrqX24cP1joSuyy4Mh9h+T4aJBWncE",
    "KLUv/WAAEY0HAPQDAHCPj/+Pj4//cI9w/49wj3BwcI+P/wBwcI+PjwCPcHCPcHBwj4+Pj3CPj3AAj4//cHBwcI+PcHBwj49wj3BwVKgwd/YHUMrIgJEVYgiIEJoFGmeZMeL/97RluAHZD6RtsnuE3Ohruwh0bnfuDeqo8G/iDLhHJ0V4GfdN75l/nhAOCV+yMQ7nfJ2qsdI7ivEyezA23jE5AfGc0BD5661VOS8JMxH8IdFHjve25TM1OP7UkFaLJM9/zwjc/GIyY7NEPd0wAur48j4+5bifC+PRs19CE/ci1xw+s/by1mZwi/yyfyMkb/GyyKxB/yCOEgM=",
]
