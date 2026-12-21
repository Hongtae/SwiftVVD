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
    "KLUv/WAAEWULAOJHBwfwAYAQDYIEHP4PT958nodz/s9lYObyz2E53xAHgJ2oAJkYACBGQBAiyhoSaAAwGIbhYxwLZk6ywbAFSf8L/RjI610Zz34UBp6im0vthj/7RvQks535hh6iwQH7yf/bW6d5AMzXYIDAMs5wjlR8lflVMt6ScwZtxVrLTVjQx61AF63X+cR6wwa4ZayfMRDPudv4bLCXjd5Q3vYRY5Gynix3eoWx7kdFvPSvh9tcLEJr4yZ6L7VT9zcb5SvMw9Itul7rJ5Hcknwib+t0mphznV/MJtqZwhyKv/9wZyU/qWAu957C8wG1CnYW6TfQOFbu6c5tuHQ0lgeh+PnCK7Kupl9mbzS/4xFmkeiUbzB/+Z/rK4UPpI+7av/rxeW83krK1/BX2nzzz6wajn9YtOIFmq85yfGvvAmjVoDF+r/+2XZA1/23twes/oVZMN8sS7uFvvv42IDrz2MmsbLxY+IrK8QP06oQvU6yzgc=",
    "KLUv/WAAEb0DAAQCAGBfYL9gYGC/X2Bfv2AAYGBfX79fX19gX19fX19fX2AloCCZgAJQVkyiAw0PpH/lW2lfS/WdD2MeFz3fe0aY5olzJgfscMQq6IQvQDkO+le8MR3RDV1//3hlQbgNfmWzyDWgsHAU/fbOVtl6p6Ns0I+AXXUs",
    "KLUv/WAAES0GAMQCAGBfYL9gYGC/X2Bfv2BfX19fAGBgX19fX2BfX2BfX2BgX18AX19fYF9gX2BGoEC1RQFAxpCSqwMND6T/tqDaPplX95zz+7Hl/HTesbEBgeNDr8U6g/aDREZafB9OLU3y7mvAExO8clBCb7yPRFyLmMQhs+Eh13M4xHnlcNt0xLGOj53soVpBHNoML5/0faU/lZwybEZouMKhC/tHFvL1vpL4gOBYSQvvTcZEdqdc7h1GjR8Ox+V4ongfti2DnwnZVaAD",
    "KLUv/WAAEb0DAAQCAG9Qb79vb2+/UG9Qv28Ab29QUL9QUFBvUFBQUFBQUG8loCCZgAJQVkyiAw0PpH/lW2lfS/WdD2MeFz3fe0aY5olzJgfscMQq6IQvQDkO+le8MR3RDV1//3hlQbgNfmWzyDWgsHAU/fbOVtl6p6Ns0I+AXXUs",
    "KLUv/WAAEV0AACAgICBAAQD5ob9E",
    "KLUv/WAAEeUAADAAICAgQAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEeUAADAAICAgQAAGAA0PBP7QE/xgdgwVuMqNKxG7Cq4=",
    "KLUv/WAAEeUAADAAICAgQAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEV0AACABAQEDAQD5ob9E",
    "KLUv/WAAEeUAADAAAQEBAwAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEeUAADAAAQEBAwAGAA0PBP7QE/xgdgwVuMqNKxG7Cq4=",
    "KLUv/WAAEcUAABAAAwaAUB8KDwT+PcHP7BgqBlL3866CHQ==",
    "KLUv/WAAEWUMADKHBwfwAQCENEBM7DEPZAB4/nCYTABmSPYEYVI+kWBAHICvqMG22voFMEBAkEJVZRJoUCgkiArSXI7VWAVgSdH/A/0YiLdesbDxSL0cHUeOjV6wIXs/X4ku/YNp9eFuM2HRuJFnZzuc5kfZt+lNowelEV6AI9CeggvttHLbxvWHox/9sxf+fMfm+2p8DR6gc8P79Jy/t1NvSbpDSNuwv8adnj9CbkS6A16nmaiH+EDyG7ejpTDajrnDLv24U9sL+4GcyduJP5CHZOvie2m/vJcWz1F4Mb9K4CfBYdYLysvbN7NvAZuqxfIPG35u59fkTc+pWc5L9Yz2yj3VIyCHfnd5VeEqLvB/5m4vzwRP/KpdA3vySMPvvK09dL+fIzu3C3j8pYPFHIuZ08Gmxkm3Bz9v8auD8j9gfrGAGOmneLf2XN/bzInAF/zTE5Lz3nV7NUtRNx+6PxsvMgOUmvpfmKGd5ctLbSlssuU0N4d+vbrfTrM5T5nJp/zhjGOfWZ9D4Tr/R18CqzMZ6qfuDw==",
    "KLUv/WAAEU0EAAQDAIB/gP+AgH//f39/gP9/gH8AgH+AgP+Af4B/gH9/f/9/f4B/gICAf3+Af3+Af4CAI6AAz8Y6UBIABEkUDQ9Ev8q32r7WqsQc2CCeoR3t/UGYgszCDmnDFPL92cFYD0NXhv/EtQ1iy/UCO434MmEEAwNdy+0RN20ckW/8m9loQDcJKQCzq/cE",
    "KLUv/WAAEW0GAOQCAIB/gP+AgH//f39//4CAgP9/gH+AgIAAf4CAgIB/gICAgIB/f39/gICAf3+Af0yg0W73H1CITFERCw0PxH/bW22f7Goaszenhjv30xJLgzxicGnw0uHHdehlBEYJkieDvPnDIWI4xOOW5UQ8Wzr3L4g18jAYr+PT/2wvj5VJB6+1x7m4ZhySAYg3Yj3Zdk3gNsSrGXYO5RPaYddIOca7IOuKNzlHWF5pHnVOuBzPcecMVDTVT1vjQ0LS3u7eksESPTg3dxPU2TC7Wvw=",
    "KLUv/WAAEU0EAAQDAI9wj/+Pj3D/cHBwj/9wj3AAj3CPj/+PcI9wj3BwcP9wcI9wj4+PcHCPcHCPcI+PI6AAz8Y6UBIABEkUDQ9Ev8q32r7WqsQc2CCeoR3t/UGYgszCDmnDFPL92cFYD0NXhv/EtQ1iy/UCO434MmEEAwNdy+0RN20ckW/8m9loQDcJKQCzq/cE",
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
    "KLUv/WAAEaUHALIFCAjgAf9P9vgrDkV3412sFosOtQ2jAKsGqEIPwUAQMgACX6Cw9AIKMIzATJltAPsYiP05jC2RI3ZjP/mwPDkkbxgPmHQi+/L+zp1unXwQ7FTzfdJDRv5+3dtJcSzw8oY5e/du5kJ+pX5tpikh3XnAoUSeDHpSJm8mf+GSHaT7suJR+uIOuAUCw60gpILv36MpGe6+3ifsY16F6wrIfzrmI/f/iBTaPYsccPyJDrOXcH2maQnHOumeAH2lyOHk7So6/7jtJS3ebdn2qeDTwGHzKR/LPWhY1x2W3ePwxmlfrHJwyEVAe9cewTTa9rCuC9nB8wc=",
    "KLUv/WAAES0CAHgAYGBgvwBfX19hX19fYWEUgMB6DQ0PBP4qg8r2tbIKcApMK0uu7gyKCOjI8jxA1nh5cCd/dmgNDQWHP4YJuSi5dHYVjA==",
    "KLUv/WAAEZUDAPgAYGBgvwBhAF9gX19hX2C/YV9gX2FfXwBfYWFhYWFfJ6DgNgzQLoCARgYND4RfW1Npn6zVq8IjVGOgIzg+KtHQWJv+yt8MnBFv3N5HdAxmBaHhRrwhRWMwdTdodsgZDpoOKMP1SHRt7g/XB3AjOrtaVg==",
    "KLUv/WAAES0CAHgAb29vvwBQUFCPUFBQj48UgMB6DQ0PBP4qg8r2tbIKcApMK0uu7gyKCOjI8jxA1nh5cCd/dmgNDQWHP4YJuSi5dHYVjA==",
    "KLUv/WAAEV0AACAgICBAAQD5ob9E",
    "KLUv/WAAEeUAADAAICAgQAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAES0BAGAAICAgQAAAAAAAAAAHAA0PBP7QE/xgdgwVuApYyjEuTewquAI=",
    "KLUv/WAAEeUAADAAICAgQAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEV0AACABAQEDAQD5ob9E",
    "KLUv/WAAEeUAADAAAQEBAwAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAES0BAGAAAQEBAwAAAAAAAAAHAA0PBP7QE/xgdgwVuApYyjEuTewquAI=",
    "KLUv/WAAEcUAABAAAwaAUB8KDwT+PcHP7BgqBlL3866CHQ==",
    "KLUv/WAAEd0LAIKLDQngAf8/jJ+qDgt9oVoWK2ErttXcasxWbwrdgewPK9YDKrI10YEBGIMOKqABDqQCsaJdgEgIMICaqMBcpQBACghNWVUS4AAQi+HoBCwDUEgyjYgoLDDQrKMX/RiIrwUEHpcabo1cl+NM/4cNiEmr04ivEKN86uoYD0p9ovh/az+J6kXwvf5om7FRXNwGfE5RcZF1Jzxq7qHnlwe3r+hdFcrlxSsVggMk2CpfrHXSe7cBftv+dFfZD8jH/C/qq89u/xDhtj2r9R/JO7nHeipb2I3qaJ3EchBp+fYOxhfRyTfj6Gc9xMVv9075merRAwvjFbf6j93hztW3vPS8RTf+Ldwx+Skm/h/7oP04Y7Wr6GtZfX7WvROXBVy1+2qaL7rBvK6aL19vX7qsobOK+6MOf3ylNwU8+Hcu8h3FcOGl4G8veFf0F34R+DDRBNmR4DTUo+bJwbBG+0p/+TAA67OMfvEYEj/F2l8YXv0XCJc88v6xh4lHDkSq8xQ=",
    "KLUv/WAAEW0DACQCAICAgP+BgIH/f3//AH//gH9/gX+Bf4F/f3+B/4GBf3+A/x6g8Ji4AZCYSCJVBw0PpF/lUrV9LamdmIzHgXbq4xsy74VfBEeRcHjn+CguGDJ7Q4Y3UMIFHOiCoYy4oG3i2CZpkD0iSciughE=",
    "KLUv/WAAEb0EAEKEBwvQAQAAFHcaADD+AbF0reo+zVuRnZjI3MQgjlIkgTqgAFMdAJCSTDCzCg0PxF9bvYr2yb6af83LO7LdFeZFhRbwbE51WLmFjNPh6Z0gf8BrdAZ2RE0fepGU4CnCa0t/I0QaMeRgrTaAzBYwjZkhsOsba2bsnDkcCSK2iwYkpgHeVDg61zz8AHx8XW+UJb89X9nVEAM=",
    "KLUv/WAAEW0DACQCAI+Pj/+vj6//cHD/AHD/j3Bwr3CvcK9wcHCv/6+vcHCP/x6g8Ji4AZCYSCJVBw0PpF/lUrV9LamdmIzHgXbq4xsy74VfBEeRcHjn+CguGDJ7Q4Y3UMIFHOiCoYy4oG3i2CZpkD0iSciughE=",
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
    "KLUv/WAAEWULAOJHBwfwAYAQDYIEHP4PT958nodz/s9lYObyz2E53xAHgJ2oAJkYACBGQBAiyhoSaAAwGIbhYxwLZk6ywbAFSf8L/RjI610Zz34UBp6im0vthj/7RvQks535hh6iwQH7yf/bW6d5AMzXYIDAMs5wjlR8lflVMt6ScwZtxVrLTVjQx61AF63X+cR6wwa4ZayfMRDPudv4bLCXjd5Q3vYRY5Gynix3eoWx7kdFvPSvh9tcLEJr4yZ6L7VT9zcb5SvMw9Itul7rJ5Hcknwib+t0mphznV/MJtqZwhyKv/9wZyU/qWAu957C8wG1CnYW6TfQOFbu6c5tuHQ0lgeh+PnCK7Kupl9mbzS/4xFmkeiUbzB/+Z/rK4UPpI+7av/rxeW83krK1/BX2nzzz6wajn9YtOIFmq85yfGvvAmjVoDF+r/+2XZA1/23twes/oVZMN8sS7uFvvv42IDrz2MmsbLxY+IrK8QP06oQvU6yzgc=",
    "KLUv/WAAEVUGAHQCAF9fX79gYGC/X2BgXwBfYF+/YF9fYF9gX19fX19fX19fX19fX19fSaBwbw0JQIbMCM4y2Q/EfzJTKiE3puIT4b7JablnXR8kneMPhZ1b5xlHSOeR4fnwz912W+u8Y87RLT3Bj+zoy5xx5+aF3Y/oZLX7fOfxORZC96f2NLcOO95xptd5oxv5QIUhz93pb1BnrjWHLHZY/t2nbC+uwbbjSOdNN/Xh2b6t48ZF2yvuSjUU1ijHQ6x7c2H7ZgMmhrm/nO97N4OoDgU=",
    "KLUv/WAAEe0HADKEBQjgAf9SSlXnD5/1r9f767m/Z2uqHAFvqFBvowVAiAhNmRUiEAgCdAzDSRaGVIOBKbD/3znZD8RboYA25Msz5x8av+icq+A3nzy9JzkquF18tPm6WFyb5zC4NYjDZu2BcH/K2tQHfvOiIRlLtWh/jwYFRyIamD4e7TA8Qay73oFc0AbK+w3iRuq618XpPR7BfgRB4YPAqsg0H9M4xlHtk6U9e44yOZfwg3Dn6gk/uzu4WdFKbMjehP3qiK3F/R/AhXm+HZaoogXg3yBhyLzK4Bzjgfs+dFXz+mKVDTpe49LypsU88advsw9wqBlmlKHm/tm9DL7taBCaQwE=",
    "KLUv/WAAEVUGAHQCAFBQUL9vb2+/UG9vUABQb1C/b1BQb1BvUFBQUFBQUFBQUFBQUFBQSaBwbw0JQIbMCM4y2Q/EfzJTKiE3puIT4b7JablnXR8kneMPhZ1b5xlHSOeR4fnwz912W+u8Y87RLT3Bj+zoy5xx5+aF3Y/oZLX7fOfxORZC96f2NLcOO95xptd5oxv5QIUhz93pb1BnrjWHLHZY/t2nbC+uwbbjSOdNN/Xh2b6t48ZF2yvuSjUU1ijHQ6x7c2H7ZgMmhrm/nO97N4OoDgU=",
    "KLUv/WAAEV0AACAgICBAAQD5ob9E",
    "KLUv/WAAEeUAADAAICAgQAAGANkPBP7QGyowZww/dJ+baxKICq4=",
    "KLUv/WAAEdUAACgAICAgQAUA2Q8E/tAbKihnDD8IdyIQFVwB",
    "KLUv/WAAEeUAADAAICAgQAAGANkPBP7QGyowZww/dJ+baxKICq4=",
    "KLUv/WAAEV0AACABAQEDAQD5ob9E",
    "KLUv/WAAEeUAADAAAQEBAwAGANkPBP7QGyowZww/dJ+baxKICq4=",
    "KLUv/WAAEdUAACgAAQEBAwUA2Q8E/tAbKihnDD8IdyIQFVwB",
    "KLUv/WAAEcUAABAAAwaAUB/WDwT+vaFizhh+AFTXNKKCHQ==",
    "KLUv/WAAEWUMADKHBwfwAQCENEBM7DEPZAB4/nCYTABmSPYEYVI+kWBAHICvqMG22voFMEBAkEJVZRJoUCgkiArSXI7VWAVgSdH/A/0YiLdesbDxSL0cHUeOjV6wIXs/X4ku/YNp9eFuM2HRuJFnZzuc5kfZt+lNowelEV6AI9CeggvttHLbxvWHox/9sxf+fMfm+2p8DR6gc8P79Jy/t1NvSbpDSNuwv8adnj9CbkS6A16nmaiH+EDyG7ejpTDajrnDLv24U9sL+4GcyduJP5CHZOvie2m/vJcWz1F4Mb9K4CfBYdYLysvbN7NvAZuqxfIPG35u59fkTc+pWc5L9Yz2yj3VIyCHfnd5VeEqLvB/5m4vzwRP/KpdA3vySMPvvK09dL+fIzu3C3j8pYPFHIuZ08Gmxkm3Bz9v8auD8j9gfrGAGOmneLf2XN/bzInAF/zTE5Lz3nV7NUtRNx+6PxsvMgOUmvpfmKGd5ctLbSlssuU0N4d+vbrfTrM5T5nJp/zhjGOfWZ9D4Tr/R18CqzMZ6qfuDw==",
    "KLUv/WAAESUHAGQDAH9/f/+AgH//f4CA/4B/gH//f3+A/4CAgH//f4CAf39/gH//f4CAf39/gIB/f39/gIB/f3//T6CAizW0AEAIzARXOwDZD6T/ZEq1ITdafQG5UX47f7Bh9MxDw3mweC9Pg3FM3afgTmeT+1vn4dElovMyC/OJbAd9hsRz4gTF7mlcj3TqUOUOoQu5Ve6M7HlAZzWXZZesI8UpD7Nz9kzZO0PSaHZiZjCDXdaOICeTV+3HZVbOiI/ddw9PAoL779r4mZ/cAn6ys9NO31wrRykxU3SNPWizkBXizb8Ng9lvVhDV7Q==",
    "KLUv/WAAEYUIAAIEBgngAf9vjFSVzg9r9XN9tfw1q9LZUrNyBICAqIBNNLQAQAgMUVkHEoAAFFLFkkTFBQZcQJb+vwHZD6T1ocAe8qVrK//+czuMKfRScfNU46ngWJEfYLu91tHIOW40YjSmvfFOU+CnnPnyS4c49ujv2i/N00u0L9kG+7tVM3o3VM7RxOpTaawbtC25cyM10vfDph3poq+mI+RvX5QlaPE199+VxlGPcD8852Iwznp4znP9rh8pPCee8bgTmu/7JhypTXVo/lIyQk/qmh0twD1Ctn++3GnYVH5ikDuMEbH3O6Df+v9XEay/xpwQdQiWFbIO94QnXISvcjPhFyOPb3XG4gzduai7fgzH++MVpAVk",
    "KLUv/WAAESUHAGQDAHBwcP+Pj3D/cI+P/49wj3D/cHCP/4+Pj3D/cI+PcHBwj3D/cI+PcHBwj49wcHBwj49wcHD/T6CAizW0AEAIzARXOwDZD6T/ZEq1ITdafQG5UX47f7Bh9MxDw3mweC9Pg3FM3afgTmeT+1vn4dElovMyC/OJbAd9hsRz4gTF7mlcj3TqUOUOoQu5Ve6M7HlAZzWXZZesI8UpD7Nz9kzZO0PSaHZiZjCDXdaOICeTV+3HZVbOiI/ddw9PAoL779r4mZ/cAn6ys9NO31wrRykxU3SNPWizkBXizb8Ng9lvVhDV7Q==",
]
