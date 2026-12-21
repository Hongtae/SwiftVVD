import Foundation
import VVD
import XCTest
@testable import VUI

final class GraphicsContextShaderShadingDitherTests: XCTestCase {
    private var retainedDeviceResources: AnyObject?
    override func tearDownWithError() throws { retainedDeviceResources = nil }

    func testCompletePublicShaderShadingOpacityDitherAndGroups() throws {
        let device = try makeGraphicsTestDeviceContext()
        for scene in 0..<192 {
            let output = OutputStream.toMemory()
            let data = try XCTUnwrap(Data(base64Encoded: shaderShadingDitherReferences[scene]))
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
            try draw(&recorder, scene: scene)
            recorder.recording!.moveContents().draw(in: context)
        } else { try draw(&context, scene: scene) }
        context.finish()
        let completed = expectation(description: "shader shading dither readback")
        commands.addCompletedHandler { _ in completed.fulfill() }
        XCTAssertNoThrow(try commands.commit())
        wait(for: [completed], timeout: 10)
        let result = try readGraphicsRGBA8(context.backdrop, device: device, clampsRGBToAlpha: false)
        if let folder = ProcessInfo.processInfo.environment["VUI_SHADER_SHADING_DITHER_CAPTURE_DIRECTORY"] {
            let directory = URL(fileURLWithPath: folder)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data(result).write(to: directory.appendingPathComponent("vui-\(scene)-\(recorded).rgba"))
        }
        return result
    }

    private func draw(_ context: inout GraphicsContext, scene: Int) throws {
        let profile = scene % 3
        let opacity = [0.25, 0.5, 0.75, 1][(scene / 3) % 4]
        let paint = (scene / 12) % 4
        let dither = (scene / 48) % 2
        let source = scene / 96
        let alpha: Float = [0.75, 0.25, 0.01, 1][paint]
        context.opacity = opacity
        let name = "custom_filter_dither"
        let bundleURL = Bundle.module.bundleURL.deletingLastPathComponent()
            .appendingPathComponent(Bundle.module.bundleURL.lastPathComponent.replacingOccurrences(of: "VUITests", with: "VUI"))
        let bundle = try XCTUnwrap(Bundle(url: bundleURL))
        let url = try XCTUnwrap(bundle.url(forResource: name + ".frag", withExtension: "spv", subdirectory: "SPIRV"))
        var shader = Shader(function: ShaderFunction(library: ShaderLibrary(url: url), name: name),
                            arguments: [.float4(alpha * 0.5, alpha * 0.5, alpha * 0.5, alpha)])
        shader.dithersColor = dither == 1
        if profile == 2 { context.addFilter(.contrast(32)) }
        let shading: GraphicsContext.Shading = source == 0 ? .shader(shader) : .style(shader)
        let draw: (inout GraphicsContext) -> Void = { target in
            for x in (profile == 1 ? [4.0, 14.0] : [4.0]) {
                target.fill(Path(CGRect(x: x, y: 5, width: 6, height: 10)), with: shading,
                            style: .init(antialiased: false))
            }
        }
        if profile == 1 { context.drawLayer(content: draw) } else { draw(&context) }
    }
}

// Complete RGBA8 buffers for Debug and optimized builds.
private let shaderShadingDitherReferences: [String] = [
    "KLUv/WAAEeUAADAAGBgYMAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAES0BAGAAGBgYMAAAAAAAAAAHAA0PBP7QE/xgdgwVuApYyjEuTewquAI=",
    "KLUv/WAAEeUAADAAHBwcMAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEeUAADAAMDAwYAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAES0BAGAAMDAwYAAAAAAAAAAHAA0PBP7QE/xgdgwVuApYyjEuTewquAI=",
    "KLUv/WAAEeUAADAAODg4YAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEeUAADAASEhIjwAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAES0BAGAASEhIjwAAAAAAAAAHAA0PBP7QE/xgdgwVuApYyjEuTewquAI=",
    "KLUv/WAAEeUAADAAU1NTjwAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEeUAADAAYGBgvwAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAES0BAGAAYGBgvwAAAAAAAAAHAA0PBP7QE/xgdgwVuApYyjEuTewquAI=",
    "KLUv/WAAEeUAADAAb29vvwAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEeUAADAACAgIEAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAES0BAGAACAgIEAAAAAAAAAAHAA0PBP7QE/xgdgwVuApYyjEuTewquAI=",
    "KLUv/WAAEeUAADAACAgIEAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEeUAADAAEBAQIAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAES0BAGAAEBAQIAAAAAAAAAAHAA0PBP7QE/xgdgwVuApYyjEuTewquAI=",
    "KLUv/WAAEeUAADAAEBAQIAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEeUAADAAGBgYMAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAES0BAGAAGBgYMAAAAAAAAAAHAA0PBP7QE/xgdgwVuApYyjEuTewquAI=",
    "KLUv/WAAEeUAADAAGBgYMAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEeUAADAAICAgQAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAES0BAGAAICAgQAAAAAAAAAAHAA0PBP7QE/xgdgwVuApYyjEuTewquAI=",
    "KLUv/WAAEeUAADAAICAgQAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEcUAABAAAQaAUB8KDwT+PcHP7BgqBlL3866CHQ==",
    "KLUv/WAAET0BAIAAAQAAAAAAAAAAAAAAAAAABgAKDwT+0JP7gdkRV8alInPre1cBGw==",
    "KLUv/WAAEcUAABAAAQaAUB8KDwT+PcHP7BgqBlL3866CHQ==",
    "KLUv/WAAEc0AABgAAQAGgNA+DQ8E/nqCn9kxVAakoGZXgQ4=",
    "KLUv/WAAET0BAIAAAQAAAAAAAAAAAAAAAAAABgAKDwT+0JP7gdkRV8alInPre1cBGw==",
    "KLUv/WAAEcUAABAAAQaAUB8KDwT+PcHP7BgqBlL3866CHQ==",
    "KLUv/WAAEeUAADAAAQEBAgAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAES0BAGAAAQEBAgAAAAAAAAAHAA0PBP7QE/xgdgwVuApYyjEuTewquAI=",
    "KLUv/WAAEcUAABAAAgaAUB8KDwT+PcHP7BgqBlL3866CHQ==",
    "KLUv/WAAEeUAADAAAQEBAwAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAES0BAGAAAQEBAwAAAAAAAAAHAA0PBP7QE/xgdgwVuApYyjEuTewquAI=",
    "KLUv/WAAEcUAABAAAwaAUB8KDwT+PcHP7BgqBlL3866CHQ==",
    "KLUv/WAAEeUAADAAICAgQAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAES0BAGAAICAgQAAAAAAAAAAHAA0PBP7QE/xgdgwVuApYyjEuTewquAI=",
    "KLUv/WAAEeUAADAAJCQkQAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEeUAADAAQEBAgAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAES0BAGAAQEBAgAAAAAAAAAAHAA0PBP7QE/xgdgwVuApYyjEuTewquAI=",
    "KLUv/WAAEeUAADAAR0dHgAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEeUAADAAYGBgvwAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAES0BAGAAYGBgvwAAAAAAAAAHAA0PBP7QE/xgdgwVuApYyjEuTewquAI=",
    "KLUv/WAAEeUAADAAa2trvwAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEeUAADAAgICA/wAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAES0BAGAAgICA/wAAAAAAAAAHAA0PBP7QE/xgdgwVuApYyjEuTewquAI=",
    "KLUv/WAAEeUAADAAj4+P/wAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEeUAADAAGBgYMAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAES0BAGAAGBgYMAAAAAAAAAAHAA0PBP7QE/xgdgwVuApYyjEuTewquAI=",
    "KLUv/WAAEb0DAAQCABwUHDAcHBwwFBwUMBwAHBwUFDAUFBQcFBQUFBQUFBwloCCZgAJQVkyiAw0PpH/lW2lfS/WdD2MeFz3fe0aY5olzJgfscMQq6IQvQDkO+le8MR3RDV1//3hlQbgNfmWzyDWgsHAU/fbOVtl6p6Ns0I+AXXUs",
    "KLUv/WAAES0BAEAAMDAwYAAvLwgADQ8E/tCT+wPHKKHewsTnY1BtrsRcOtlVwAY=",
    "KLUv/WAAES0BAGAAMDAwYAAAAAAAAAAHAA0PBP7QE/xgdgwVuApYyjEuTewquAI=",
    "KLUv/WAAEb0DAAQCADgoOGA4ODhgKDgoYDgAODgoKGAoKCg4KCgoKCgoKDgloCCZgAJQVkyiAw0PpH/lW2lfS/WdD2MeFz3fe0aY5olzJgfscMQq6IQvQDkO+le8MR3RDV1//3hlQbgNfmWzyDWgsHAU/fbOVtl6p6Ns0I+AXXUs",
    "KLUv/WAAET0DACQCAEhISI9HR0ePAEhIR0dHSEdIR0dHSEdHR0dIR0hHSEdHjxuggO46wHCCBNN0DQ/kT2VcVftaqjI618sBvRwkk00fpogx705UEnkoOOrkHlQhQ+N1xzHIC33bGCAqOoiZ05VdVSY=",
    "KLUv/WAAER0GAGQDAEhHSI9ISEiPR0hHj0gASEhIR0dHRwBISEdHR0dIR0hHSEhIj0dHR0dHSEdHSEhHR0dHSEhHQKAAlwsKUAzAUFUHDQ+Ev7a32j5Zq1v4KSTcbpP6Yd9ARJ9vIu83vIARRnfD08pXvBuYdJfbwUF/K2Zkt4m43nh/L5CcJoPFB7IxcpC2HQjibT0RGQwvn2vJvomT5A0IhihW3p3CT+HyV24PEB4Zac5/Ejx9+XeWtvrGtw+NPpldL6NDD/4QsqsgBg==",
    "KLUv/WAAEb0DAAQCAFM8U49TU1OPPFM8j1MAU1M8PI88PDxTPDw8PDw8PFMloCCZgAJQVkyiAw0PpH/lW2lfS/WdD2MeFz3fe0aY5olzJgfscMQq6IQvQDkO+le8MR3RDV1//3hlQbgNfmWzyDWgsHAU/fbOVtl6p6Ns0I+AXXUs",
    "KLUv/WAAEb0DAAQCAGBfYL9gYGC/X2Bfv2AAYGBfX79fX19gX19fX19fX2AloCCZgAJQVkyiAw0PpH/lW2lfS/WdD2MeFz3fe0aY5olzJgfscMQq6IQvQDkO+le8MR3RDV1//3hlQbgNfmWzyDWgsHAU/fbOVtl6p6Ns0I+AXXUs",
    "KLUv/WAAER0GAGQDAGBfYL9gYGC/X2Bfv2AAYGBgX19fXwBgYF9fX19gX2BfYGBgv19fX19fYF9fYGBfX19fYGBfQKAAlwsKUAzAUFUHDQ+Ev7a32j5Zq1v4KSTcbpP6Yd9ARJ9vIu83vIARRnfD08pXvBuYdJfbwUF/K2Zkt4m43nh/L5CcJoPFB7IxcpC2HQjibT0RGQwvn2vJvomT5A0IhihW3p3CT+HyV24PEB4Zac5/Ejx9+XeWtvrGtw+NPpldL6NDD/4QsqsgBg==",
    "KLUv/WAAEb0DAAQCAG9Qb79vb2+/UG9Qv28Ab29QUL9QUFBvUFBQUFBQUG8loCCZgAJQVkyiAw0PpH/lW2lfS/WdD2MeFz3fe0aY5olzJgfscMQq6IQvQDkO+le8MR3RDV1//3hlQbgNfmWzyDWgsHAU/fbOVtl6p6Ns0I+AXXUs",
    "KLUv/WAAEeUAADAACAgIEAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAES0BAGAACAgIEAAAAAAAAAAHAA0PBP7QE/xgdgwVuApYyjEuTewquAI=",
    "KLUv/WAAEeUAADAACAgIEAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEeUAADAAEBAQIAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAES0BAGAAEBAQIAAAAAAAAAAHAA0PBP7QE/xgdgwVuApYyjEuTewquAI=",
    "KLUv/WAAEeUAADAAEBAQIAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEeUAADAAGBgYMAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAES0BAGAAGBgYMAAAAAAAAAAHAA0PBP7QE/xgdgwVuApYyjEuTewquAI=",
    "KLUv/WAAEeUAADAAGBgYMAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEeUAADAAICAgQAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAES0BAGAAICAgQAAAAAAAAAAHAA0PBP7QE/xgdgwVuApYyjEuTewquAI=",
    "KLUv/WAAEeUAADAAICAgQAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEcUAABAAAQaAUB8KDwT+PcHP7BgqBlL3866CHQ==",
    "KLUv/WAAET0BAIAAAQAAAAAAAAAAAAAAAAAABgAKDwT+0JP7gdkRV8alInPre1cBGw==",
    "KLUv/WAAEcUAABAAAQaAUB8KDwT+PcHP7BgqBlL3866CHQ==",
    "KLUv/WAAEc0AABgAAQAGgNA+DQ8E/nqCn9kxVAakoGZXgQ4=",
    "KLUv/WAAET0BAIAAAQAAAAAAAAAAAAAAAAAABgAKDwT+0JP7gdkRV8alInPre1cBGw==",
    "KLUv/WAAEcUAABAAAQaAUB8KDwT+PcHP7BgqBlL3866CHQ==",
    "KLUv/WAAEeUAADAAAQEBAgAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAES0BAGAAAQEBAgAAAAAAAAAHAA0PBP7QE/xgdgwVuApYyjEuTewquAI=",
    "KLUv/WAAEcUAABAAAgaAUB8KDwT+PcHP7BgqBlL3866CHQ==",
    "KLUv/WAAEeUAADAAAQEBAwAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAES0BAGAAAQEBAwAAAAAAAAAHAA0PBP7QE/xgdgwVuApYyjEuTewquAI=",
    "KLUv/WAAEcUAABAAAwaAUB8KDwT+PcHP7BgqBlL3866CHQ==",
    "KLUv/WAAEeUAADAAICAgQAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAES0BAGAAICAgQAAAAAAAAAAHAA0PBP7QE/xgdgwVuApYyjEuTewquAI=",
    "KLUv/WAAEU0EAAQDACQcJEAkJBxAHBwcJEAcJBwAJBwkJEAkHCQcJBwcHEAcHCQcJCQkHBwkHBwkHCQkI6AAz8Y6UBIABEkUDQ9Ev8q32r7WqsQc2CCeoR3t/UGYgszCDmnDFPL92cFYD0NXhv/EtQ1iy/UCO434MmEEAwNdy+0RN20ckW/8m9loQDcJKQCzq/cE",
    "KLUv/WAAEaUCAKAAQEBAgD8/gAA/gEA/QEA/P0BAPxmgIDl00EzCqoYDDQ/kX/lW2teSclQghz6ZwU7fy7nIYaDRbui1x3jTXxwz5UIxDBLHin749vEokRMMLrvqfA==",
    "KLUv/WAAES0BAGAAQEBAgAAAAAAAAAAHAA0PBP7QE/xgdgwVuApYyjEuTewquAI=",
    "KLUv/WAAEU0EAAQDAEc4R4BHRziAODg4R4A4RzgARzhHR4BHOEc4Rzg4OIA4OEc4R0dHODhHODhHOEdHI6AAz8Y6UBIABEkUDQ9Ev8q32r7WqsQc2CCeoR3t/UGYgszCDmnDFPL92cFYD0NXhv/EtQ1iy/UCO434MmEEAwNdy+0RN20ckW/8m9loQDcJKQCzq/cE",
    "KLUv/WAAEb0DAAQCAGBfYL9gYGC/X2Bfv2AAYGBfX79fX19gX19fX19fX2AloCCZgAJQVkyiAw0PpH/lW2lfS/WdD2MeFz3fe0aY5olzJgfscMQq6IQvQDkO+le8MR3RDV1//3hlQbgNfmWzyDWgsHAU/fbOVtl6p6Ns0I+AXXUs",
    "KLUv/WAAEWUFAMJEBgjgAf9SRjXrD1/dqrtl27XrprfmaFmlswhAoNAWUQQJMFAAUFVVAA0PhH9tb6V9sq4e45OkjxbYNqW5jjFi06PmwLe50MEeKa/W/sc4k7ogc02MSZ7dN+Sw+bCwHYvJ4F2zjZeu4E6XYASJb9gFM+b5wWmO4Q8Fryeu92k/zhFyGe9ajhos4JC/VhiPZI3VYecHSrhP97A3Mn2ZOO4jC8K417j9A4hdBTA=",
    "KLUv/WAAEU0EAAQDAGtUa79ra1S/VFRUa79Ua1QAa1Rra79rVGtUa1RUVL9UVGtUa2trVFRrVFRrVGtrI6AAz8Y6UBIABEkUDQ9Ev8q32r7WqsQc2CCeoR3t/UGYgszCDmnDFPL92cFYD0NXhv/EtQ1iy/UCO434MmEEAwNdy+0RN20ckW/8m9loQDcJKQCzq/cE",
    "KLUv/WAAEU0EAAQDAIB/gP+AgH//f39/gP9/gH8AgH+AgP+Af4B/gH9/f/9/f4B/gICAf3+Af3+Af4CAI6AAz8Y6UBIABEkUDQ9Ev8q32r7WqsQc2CCeoR3t/UGYgszCDmnDFPL92cFYD0NXhv/EtQ1iy/UCO434MmEEAwNdy+0RN20ckW/8m9loQDcJKQCzq/cE",
    "KLUv/WAAEW0FAMKEBgngAf9vTFR10g9f3aq7Zdu166a35mhZpbMIQKDQFlEECTBQAFBVVQAND4R/bW+lfbKuHuOTpI8W2DaluY4xYtOj5sC3udDBHimv1v7HOJO6IHNNjEme3TfksPmwsB2LyeBds42XruBOl2AEiW/YBTPm+cFpjuEPBa8nrvdpP84RchnvWo4aLOCQv1YYj2SN1WHnB0q4T/ewNzJ9mTjuIwvCuNe4/QOIXQUw",
    "KLUv/WAAEU0EAAQDAI9wj/+Pj3D/cHBwj/9wj3AAj3CPj/+PcI9wj3BwcP9wcI9wj4+PcHCPcHCPcI+PI6AAz8Y6UBIABEkUDQ9Ev8q32r7WqsQc2CCeoR3t/UGYgszCDmnDFPL92cFYD0NXhv/EtQ1iy/UCO434MmEEAwNdy+0RN20ckW/8m9loQDcJKQCzq/cE",
    "KLUv/WAAEeUAADAAGBgYMAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAES0BAGAAGBgYMAAAAAAAAAAHAA0PBP7QE/xgdgwVuApYyjEuTewquAI=",
    "KLUv/WAAEeUAADAAHBwcMAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEeUAADAAMDAwYAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAES0BAGAAMDAwYAAAAAAAAAAHAA0PBP7QE/xgdgwVuApYyjEuTewquAI=",
    "KLUv/WAAEeUAADAAODg4YAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEeUAADAASEhIjwAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAES0BAGAASEhIjwAAAAAAAAAHAA0PBP7QE/xgdgwVuApYyjEuTewquAI=",
    "KLUv/WAAEeUAADAAU1NTjwAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEeUAADAAYGBgvwAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAES0BAGAAYGBgvwAAAAAAAAAHAA0PBP7QE/xgdgwVuApYyjEuTewquAI=",
    "KLUv/WAAEeUAADAAb29vvwAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEeUAADAACAgIEAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAES0BAGAACAgIEAAAAAAAAAAHAA0PBP7QE/xgdgwVuApYyjEuTewquAI=",
    "KLUv/WAAEeUAADAACAgIEAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEeUAADAAEBAQIAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAES0BAGAAEBAQIAAAAAAAAAAHAA0PBP7QE/xgdgwVuApYyjEuTewquAI=",
    "KLUv/WAAEeUAADAAEBAQIAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEeUAADAAGBgYMAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAES0BAGAAGBgYMAAAAAAAAAAHAA0PBP7QE/xgdgwVuApYyjEuTewquAI=",
    "KLUv/WAAEeUAADAAGBgYMAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEeUAADAAICAgQAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAES0BAGAAICAgQAAAAAAAAAAHAA0PBP7QE/xgdgwVuApYyjEuTewquAI=",
    "KLUv/WAAEeUAADAAICAgQAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEcUAABAAAQaAUB8KDwT+PcHP7BgqBlL3866CHQ==",
    "KLUv/WAAET0BAIAAAQAAAAAAAAAAAAAAAAAABgAKDwT+0JP7gdkRV8alInPre1cBGw==",
    "KLUv/WAAEcUAABAAAQaAUB8KDwT+PcHP7BgqBlL3866CHQ==",
    "KLUv/WAAEc0AABgAAQAGgNA+DQ8E/nqCn9kxVAakoGZXgQ4=",
    "KLUv/WAAET0BAIAAAQAAAAAAAAAAAAAAAAAABgAKDwT+0JP7gdkRV8alInPre1cBGw==",
    "KLUv/WAAEcUAABAAAQaAUB8KDwT+PcHP7BgqBlL3866CHQ==",
    "KLUv/WAAEeUAADAAAQEBAgAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAES0BAGAAAQEBAgAAAAAAAAAHAA0PBP7QE/xgdgwVuApYyjEuTewquAI=",
    "KLUv/WAAEcUAABAAAgaAUB8KDwT+PcHP7BgqBlL3866CHQ==",
    "KLUv/WAAEeUAADAAAQEBAwAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAES0BAGAAAQEBAwAAAAAAAAAHAA0PBP7QE/xgdgwVuApYyjEuTewquAI=",
    "KLUv/WAAEcUAABAAAwaAUB8KDwT+PcHP7BgqBlL3866CHQ==",
    "KLUv/WAAEeUAADAAICAgQAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAES0BAGAAICAgQAAAAAAAAAAHAA0PBP7QE/xgdgwVuApYyjEuTewquAI=",
    "KLUv/WAAEeUAADAAJCQkQAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEeUAADAAQEBAgAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAES0BAGAAQEBAgAAAAAAAAAAHAA0PBP7QE/xgdgwVuApYyjEuTewquAI=",
    "KLUv/WAAEeUAADAAR0dHgAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEeUAADAAYGBgvwAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAES0BAGAAYGBgvwAAAAAAAAAHAA0PBP7QE/xgdgwVuApYyjEuTewquAI=",
    "KLUv/WAAEeUAADAAa2trvwAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEeUAADAAgICA/wAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAES0BAGAAgICA/wAAAAAAAAAHAA0PBP7QE/xgdgwVuApYyjEuTewquAI=",
    "KLUv/WAAEeUAADAAj4+P/wAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEeUAADAAGBgYMAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAES0BAGAAGBgYMAAAAAAAAAAHAA0PBP7QE/xgdgwVuApYyjEuTewquAI=",
    "KLUv/WAAEb0DAAQCABwUHDAcHBwwFBwUMBwAHBwUFDAUFBQcFBQUFBQUFBwloCCZgAJQVkyiAw0PpH/lW2lfS/WdD2MeFz3fe0aY5olzJgfscMQq6IQvQDkO+le8MR3RDV1//3hlQbgNfmWzyDWgsHAU/fbOVtl6p6Ns0I+AXXUs",
    "KLUv/WAAES0BAEAAMDAwYAAvLwgADQ8E/tCT+wPHKKHewsTnY1BtrsRcOtlVwAY=",
    "KLUv/WAAES0BAGAAMDAwYAAAAAAAAAAHAA0PBP7QE/xgdgwVuApYyjEuTewquAI=",
    "KLUv/WAAEb0DAAQCADgoOGA4ODhgKDgoYDgAODgoKGAoKCg4KCgoKCgoKDgloCCZgAJQVkyiAw0PpH/lW2lfS/WdD2MeFz3fe0aY5olzJgfscMQq6IQvQDkO+le8MR3RDV1//3hlQbgNfmWzyDWgsHAU/fbOVtl6p6Ns0I+AXXUs",
    "KLUv/WAAET0DACQCAEhISI9HR0ePAEhIR0dHSEdIR0dHSEdHR0dIR0hHSEdHjxuggO46wHCCBNN0DQ/kT2VcVftaqjI618sBvRwkk00fpogx705UEnkoOOrkHlQhQ+N1xzHIC33bGCAqOoiZ05VdVSY=",
    "KLUv/WAAER0GAGQDAEhHSI9ISEiPR0hHj0gASEhIR0dHRwBISEdHR0dIR0hHSEhIj0dHR0dHSEdHSEhHR0dHSEhHQKAAlwsKUAzAUFUHDQ+Ev7a32j5Zq1v4KSTcbpP6Yd9ARJ9vIu83vIARRnfD08pXvBuYdJfbwUF/K2Zkt4m43nh/L5CcJoPFB7IxcpC2HQjibT0RGQwvn2vJvomT5A0IhihW3p3CT+HyV24PEB4Zac5/Ejx9+XeWtvrGtw+NPpldL6NDD/4QsqsgBg==",
    "KLUv/WAAEb0DAAQCAFM8U49TU1OPPFM8j1MAU1M8PI88PDxTPDw8PDw8PFMloCCZgAJQVkyiAw0PpH/lW2lfS/WdD2MeFz3fe0aY5olzJgfscMQq6IQvQDkO+le8MR3RDV1//3hlQbgNfmWzyDWgsHAU/fbOVtl6p6Ns0I+AXXUs",
    "KLUv/WAAEb0DAAQCAGBfYL9gYGC/X2Bfv2AAYGBfX79fX19gX19fX19fX2AloCCZgAJQVkyiAw0PpH/lW2lfS/WdD2MeFz3fe0aY5olzJgfscMQq6IQvQDkO+le8MR3RDV1//3hlQbgNfmWzyDWgsHAU/fbOVtl6p6Ns0I+AXXUs",
    "KLUv/WAAER0GAGQDAGBfYL9gYGC/X2Bfv2AAYGBgX19fXwBgYF9fX19gX2BfYGBgv19fX19fYF9fYGBfX19fYGBfQKAAlwsKUAzAUFUHDQ+Ev7a32j5Zq1v4KSTcbpP6Yd9ARJ9vIu83vIARRnfD08pXvBuYdJfbwUF/K2Zkt4m43nh/L5CcJoPFB7IxcpC2HQjibT0RGQwvn2vJvomT5A0IhihW3p3CT+HyV24PEB4Zac5/Ejx9+XeWtvrGtw+NPpldL6NDD/4QsqsgBg==",
    "KLUv/WAAEb0DAAQCAG9Qb79vb2+/UG9Qv28Ab29QUL9QUFBvUFBQUFBQUG8loCCZgAJQVkyiAw0PpH/lW2lfS/WdD2MeFz3fe0aY5olzJgfscMQq6IQvQDkO+le8MR3RDV1//3hlQbgNfmWzyDWgsHAU/fbOVtl6p6Ns0I+AXXUs",
    "KLUv/WAAEeUAADAACAgIEAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAES0BAGAACAgIEAAAAAAAAAAHAA0PBP7QE/xgdgwVuApYyjEuTewquAI=",
    "KLUv/WAAEeUAADAACAgIEAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEeUAADAAEBAQIAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAES0BAGAAEBAQIAAAAAAAAAAHAA0PBP7QE/xgdgwVuApYyjEuTewquAI=",
    "KLUv/WAAEeUAADAAEBAQIAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEeUAADAAGBgYMAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAES0BAGAAGBgYMAAAAAAAAAAHAA0PBP7QE/xgdgwVuApYyjEuTewquAI=",
    "KLUv/WAAEeUAADAAGBgYMAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEeUAADAAICAgQAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAES0BAGAAICAgQAAAAAAAAAAHAA0PBP7QE/xgdgwVuApYyjEuTewquAI=",
    "KLUv/WAAEeUAADAAICAgQAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEcUAABAAAQaAUB8KDwT+PcHP7BgqBlL3866CHQ==",
    "KLUv/WAAET0BAIAAAQAAAAAAAAAAAAAAAAAABgAKDwT+0JP7gdkRV8alInPre1cBGw==",
    "KLUv/WAAEcUAABAAAQaAUB8KDwT+PcHP7BgqBlL3866CHQ==",
    "KLUv/WAAEc0AABgAAQAGgNA+DQ8E/nqCn9kxVAakoGZXgQ4=",
    "KLUv/WAAET0BAIAAAQAAAAAAAAAAAAAAAAAABgAKDwT+0JP7gdkRV8alInPre1cBGw==",
    "KLUv/WAAEcUAABAAAQaAUB8KDwT+PcHP7BgqBlL3866CHQ==",
    "KLUv/WAAEeUAADAAAQEBAgAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAES0BAGAAAQEBAgAAAAAAAAAHAA0PBP7QE/xgdgwVuApYyjEuTewquAI=",
    "KLUv/WAAEcUAABAAAgaAUB8KDwT+PcHP7BgqBlL3866CHQ==",
    "KLUv/WAAEeUAADAAAQEBAwAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAES0BAGAAAQEBAwAAAAAAAAAHAA0PBP7QE/xgdgwVuApYyjEuTewquAI=",
    "KLUv/WAAEcUAABAAAwaAUB8KDwT+PcHP7BgqBlL3866CHQ==",
    "KLUv/WAAEeUAADAAICAgQAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAES0BAGAAICAgQAAAAAAAAAAHAA0PBP7QE/xgdgwVuApYyjEuTewquAI=",
    "KLUv/WAAEU0EAAQDACQcJEAkJBxAHBwcJEAcJBwAJBwkJEAkHCQcJBwcHEAcHCQcJCQkHBwkHBwkHCQkI6AAz8Y6UBIABEkUDQ9Ev8q32r7WqsQc2CCeoR3t/UGYgszCDmnDFPL92cFYD0NXhv/EtQ1iy/UCO434MmEEAwNdy+0RN20ckW/8m9loQDcJKQCzq/cE",
    "KLUv/WAAEaUCAKAAQEBAgD8/gAA/gEA/QEA/P0BAPxmgIDl00EzCqoYDDQ/kX/lW2teSclQghz6ZwU7fy7nIYaDRbui1x3jTXxwz5UIxDBLHin749vEokRMMLrvqfA==",
    "KLUv/WAAES0BAGAAQEBAgAAAAAAAAAAHAA0PBP7QE/xgdgwVuApYyjEuTewquAI=",
    "KLUv/WAAEU0EAAQDAEc4R4BHRziAODg4R4A4RzgARzhHR4BHOEc4Rzg4OIA4OEc4R0dHODhHODhHOEdHI6AAz8Y6UBIABEkUDQ9Ev8q32r7WqsQc2CCeoR3t/UGYgszCDmnDFPL92cFYD0NXhv/EtQ1iy/UCO434MmEEAwNdy+0RN20ckW/8m9loQDcJKQCzq/cE",
    "KLUv/WAAEb0DAAQCAGBfYL9gYGC/X2Bfv2AAYGBfX79fX19gX19fX19fX2AloCCZgAJQVkyiAw0PpH/lW2lfS/WdD2MeFz3fe0aY5olzJgfscMQq6IQvQDkO+le8MR3RDV1//3hlQbgNfmWzyDWgsHAU/fbOVtl6p6Ns0I+AXXUs",
    "KLUv/WAAEWUFAMJEBgjgAf9SRjXrD1/dqrtl27XrprfmaFmlswhAoNAWUQQJMFAAUFVVAA0PhH9tb6V9sq4e45OkjxbYNqW5jjFi06PmwLe50MEeKa/W/sc4k7ogc02MSZ7dN+Sw+bCwHYvJ4F2zjZeu4E6XYASJb9gFM+b5wWmO4Q8Fryeu92k/zhFyGe9ajhos4JC/VhiPZI3VYecHSrhP97A3Mn2ZOO4jC8K417j9A4hdBTA=",
    "KLUv/WAAEU0EAAQDAGtUa79ra1S/VFRUa79Ua1QAa1Rra79rVGtUa1RUVL9UVGtUa2trVFRrVFRrVGtrI6AAz8Y6UBIABEkUDQ9Ev8q32r7WqsQc2CCeoR3t/UGYgszCDmnDFPL92cFYD0NXhv/EtQ1iy/UCO434MmEEAwNdy+0RN20ckW/8m9loQDcJKQCzq/cE",
    "KLUv/WAAEU0EAAQDAIB/gP+AgH//f39/gP9/gH8AgH+AgP+Af4B/gH9/f/9/f4B/gICAf3+Af3+Af4CAI6AAz8Y6UBIABEkUDQ9Ev8q32r7WqsQc2CCeoR3t/UGYgszCDmnDFPL92cFYD0NXhv/EtQ1iy/UCO434MmEEAwNdy+0RN20ckW/8m9loQDcJKQCzq/cE",
    "KLUv/WAAEW0FAMKEBgngAf9vTFR10g9f3aq7Zdu166a35mhZpbMIQKDQFlEECTBQAFBVVQAND4R/bW+lfbKuHuOTpI8W2DaluY4xYtOj5sC3udDBHimv1v7HOJO6IHNNjEme3TfksPmwsB2LyeBds42XruBOl2AEiW/YBTPm+cFpjuEPBa8nrvdpP84RchnvWo4aLOCQv1YYj2SN1WHnB0q4T/ewNzJ9mTjuIwvCuNe4/QOIXQUw",
    "KLUv/WAAEU0EAAQDAI9wj/+Pj3D/cHBwj/9wj3AAj3CPj/+PcI9wj3BwcP9wcI9wj4+PcHCPcHCPcI+PI6AAz8Y6UBIABEkUDQ9Ev8q32r7WqsQc2CCeoR3t/UGYgszCDmnDFPL92cFYD0NXhv/EtQ1iy/UCO434MmEEAwNdy+0RN20ckW/8m9loQDcJKQCzq/cE",
]
