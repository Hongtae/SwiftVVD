import Foundation
import VVD
import XCTest
@testable import VUI

final class GraphicsContextShaderOpacityTests: XCTestCase {
    private var retainedDeviceResources: AnyObject?
    override func tearDownWithError() throws { retainedDeviceResources = nil }

    func testCompletePublicOpacityShaderDitherAndFollowingContrast() throws {
        let device = try makeGraphicsTestDeviceContext()
        for scene in 0..<192 {
            let output = OutputStream.toMemory()
            let data = try XCTUnwrap(Data(base64Encoded: shaderOpacityReferences[scene]))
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
        let completed = expectation(description: "shader opacity readback")
        commands.addCompletedHandler { _ in completed.fulfill() }
        XCTAssertNoThrow(try commands.commit())
        wait(for: [completed], timeout: 10)
        let result = try readGraphicsRGBA8(context.backdrop, device: device, clampsRGBToAlpha: false)
        if let folder = ProcessInfo.processInfo.environment["VUI_SHADER_OPACITY_CAPTURE_DIRECTORY"] {
            let directory = URL(fileURLWithPath: folder)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data(result).write(to: directory.appendingPathComponent("vui-\(scene)-\(recorded).rgba"))
        }
        return result
    }

    private func draw(_ context: inout GraphicsContext, scene: Int) throws {
        let profile = scene % 2
        let opacity = [0.25, 0.5, 0.75, 1][(scene / 2) % 4]
        let paint = (scene / 8) % 4
        let dither = (scene / 32) % 2
        let factory = scene / 64
        let alpha: Float = [0.75, 0.25, 0.01, 1][paint]
        context.opacity = opacity
        let name = factory == 1 ? "custom_filter_dither_distortion" : "custom_filter_dither"
        let bundleURL = Bundle.module.bundleURL.deletingLastPathComponent()
            .appendingPathComponent(Bundle.module.bundleURL.lastPathComponent.replacingOccurrences(of: "VUITests", with: "VUI"))
        let bundle = try XCTUnwrap(Bundle(url: bundleURL))
        let url = try XCTUnwrap(bundle.url(forResource: name + ".frag", withExtension: "spv", subdirectory: "SPIRV"))
        var shader = Shader(function: ShaderFunction(library: ShaderLibrary(url: url), name: name),
                            arguments: [.float4(alpha * 0.5, alpha * 0.5, alpha * 0.5, alpha)])
        shader.dithersColor = dither == 1
        let filter: GraphicsContext.Filter = switch factory {
        case 0: .colorShader(shader)
        case 1: .distortionShader(shader, maxSampleOffset: CGSize(width: 3, height: 2))
        default: .layerShader(shader, maxSampleOffset: CGSize(width: 3, height: 2))
        }
        if profile == 1 { context.addFilter(.contrast(32)) }
        context.addFilter(filter)
        context.fill(Path(CGRect(x: 4, y: 5, width: 6, height: 10)),
            with: .color(Color(.sRGB, red: 0.5, green: 0.5, blue: 0.5, opacity: Double(alpha))),
            style: .init(antialiased: false))
    }
}

// Complete RGBA8 buffers for Debug and optimized builds.
private let shaderOpacityReferences: [String] = [
    "KLUv/WAAEeUAADAAGBgYMAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEeUAADAAHBwcMAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEeUAADAAMDAwYAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEeUAADAAODg4YAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEeUAADAASEhIjwAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEeUAADAAU1NTjwAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEeUAADAAYGBgvwAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEeUAADAAb29vvwAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEeUAADAACAgIEAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEeUAADAACAgIEAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEeUAADAAEBAQIAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEeUAADAAEBAQIAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEeUAADAAGBgYMAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEeUAADAAGBgYMAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEeUAADAAICAgQAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEeUAADAAICAgQAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEcUAABAAAQaAUB8KDwT+PcHP7BgqBlL3866CHQ==",
    "KLUv/WAAEcUAABAAAQaAUB8KDwT+PcHP7BgqBlL3866CHQ==",
    "KLUv/WAAEcUAABAAAQaAUB8KDwT+PcHP7BgqBlL3866CHQ==",
    "KLUv/WAAEcUAABAAAQaAUB8KDwT+PcHP7BgqBlL3866CHQ==",
    "KLUv/WAAEeUAADAAAQEBAgAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEcUAABAAAgaAUB8KDwT+PcHP7BgqBlL3866CHQ==",
    "KLUv/WAAEeUAADAAAQEBAwAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEcUAABAAAwaAUB8KDwT+PcHP7BgqBlL3866CHQ==",
    "KLUv/WAAEeUAADAAICAgQAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEeUAADAAJCQkQAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEeUAADAAQEBAgAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEeUAADAAR0dHgAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEeUAADAAYGBgvwAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEeUAADAAa2trvwAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEeUAADAAgICA/wAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEeUAADAAj4+P/wAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEeUAADAAGBgYMAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEb0DAAQCABwUHDAcHBwwFBwUMBwAHBwUFDAUFBQcFBQUFBQUFBwloCCZgAJQVkyiAw0PpH/lW2lfS/WdD2MeFz3fe0aY5olzJgfscMQq6IQvQDkO+le8MR3RDV1//3hlQbgNfmWzyDWgsHAU/fbOVtl6p6Ns0I+AXXUs",
    "KLUv/WAAEeUAADAAMDAwYAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEb0DAAQCADgoOGA4ODhgKDgoYDgAODgoKGAoKCg4KCgoKCgoKDgloCCZgAJQVkyiAw0PpH/lW2lfS/WdD2MeFz3fe0aY5olzJgfscMQq6IQvQDkO+le8MR3RDV1//3hlQbgNfmWzyDWgsHAU/fbOVtl6p6Ns0I+AXXUs",
    "KLUv/WAAEb0DAAQCAEhHSI9ISEiPR0hHj0gASEhHR49HR0dIR0dHR0dHR0gloCCZgAJQVkyiAw0PpH/lW2lfS/WdD2MeFz3fe0aY5olzJgfscMQq6IQvQDkO+le8MR3RDV1//3hlQbgNfmWzyDWgsHAU/fbOVtl6p6Ns0I+AXXUs",
    "KLUv/WAAEb0DAAQCAFM8U49TU1OPPFM8j1MAU1M8PI88PDxTPDw8PDw8PFMloCCZgAJQVkyiAw0PpH/lW2lfS/WdD2MeFz3fe0aY5olzJgfscMQq6IQvQDkO+le8MR3RDV1//3hlQbgNfmWzyDWgsHAU/fbOVtl6p6Ns0I+AXXUs",
    "KLUv/WAAEb0DAAQCAGBfYL9gYGC/X2Bfv2AAYGBfX79fX19gX19fX19fX2AloCCZgAJQVkyiAw0PpH/lW2lfS/WdD2MeFz3fe0aY5olzJgfscMQq6IQvQDkO+le8MR3RDV1//3hlQbgNfmWzyDWgsHAU/fbOVtl6p6Ns0I+AXXUs",
    "KLUv/WAAEb0DAAQCAG9Qb79vb2+/UG9Qv28Ab29QUL9QUFBvUFBQUFBQUG8loCCZgAJQVkyiAw0PpH/lW2lfS/WdD2MeFz3fe0aY5olzJgfscMQq6IQvQDkO+le8MR3RDV1//3hlQbgNfmWzyDWgsHAU/fbOVtl6p6Ns0I+AXXUs",
    "KLUv/WAAEeUAADAACAgIEAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEeUAADAACAgIEAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEeUAADAAEBAQIAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEeUAADAAEBAQIAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEeUAADAAGBgYMAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEeUAADAAGBgYMAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEeUAADAAICAgQAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEeUAADAAICAgQAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEcUAABAAAQaAUB8KDwT+PcHP7BgqBlL3866CHQ==",
    "KLUv/WAAEcUAABAAAQaAUB8KDwT+PcHP7BgqBlL3866CHQ==",
    "KLUv/WAAEcUAABAAAQaAUB8KDwT+PcHP7BgqBlL3866CHQ==",
    "KLUv/WAAEcUAABAAAQaAUB8KDwT+PcHP7BgqBlL3866CHQ==",
    "KLUv/WAAEeUAADAAAQEBAgAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEcUAABAAAgaAUB8KDwT+PcHP7BgqBlL3866CHQ==",
    "KLUv/WAAEeUAADAAAQEBAwAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEcUAABAAAwaAUB8KDwT+PcHP7BgqBlL3866CHQ==",
    "KLUv/WAAEeUAADAAICAgQAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEU0EAAQDACQcJEAkJBxAHBwcJEAcJBwAJBwkJEAkHCQcJBwcHEAcHCQcJCQkHBwkHBwkHCQkI6AAz8Y6UBIABEkUDQ9Ev8q32r7WqsQc2CCeoR3t/UGYgszCDmnDFPL92cFYD0NXhv/EtQ1iy/UCO434MmEEAwNdy+0RN20ckW/8m9loQDcJKQCzq/cE",
    "KLUv/WAAEeUAADAAQEBAgAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEU0EAAQDAEc4R4BHRziAODg4R4A4RzgARzhHR4BHOEc4Rzg4OIA4OEc4R0dHODhHODhHOEdHI6AAz8Y6UBIABEkUDQ9Ev8q32r7WqsQc2CCeoR3t/UGYgszCDmnDFPL92cFYD0NXhv/EtQ1iy/UCO434MmEEAwNdy+0RN20ckW/8m9loQDcJKQCzq/cE",
    "KLUv/WAAEU0EAAQDAGBfYL9gYF+/X19fYL9fYF8AYF9gYL9gX2BfYF9fX79fX2BfYGBgX19gX19gX2BgI6AAz8Y6UBIABEkUDQ9Ev8q32r7WqsQc2CCeoR3t/UGYgszCDmnDFPL92cFYD0NXhv/EtQ1iy/UCO434MmEEAwNdy+0RN20ckW/8m9loQDcJKQCzq/cE",
    "KLUv/WAAEU0EAAQDAGtUa79ra1S/VFRUa79Ua1QAa1Rra79rVGtUa1RUVL9UVGtUa2trVFRrVFRrVGtrI6AAz8Y6UBIABEkUDQ9Ev8q32r7WqsQc2CCeoR3t/UGYgszCDmnDFPL92cFYD0NXhv/EtQ1iy/UCO434MmEEAwNdy+0RN20ckW/8m9loQDcJKQCzq/cE",
    "KLUv/WAAEU0EAAQDAIB/gP+AgH//f39/gP9/gH8AgH+AgP+Af4B/gH9/f/9/f4B/gICAf3+Af3+Af4CAI6AAz8Y6UBIABEkUDQ9Ev8q32r7WqsQc2CCeoR3t/UGYgszCDmnDFPL92cFYD0NXhv/EtQ1iy/UCO434MmEEAwNdy+0RN20ckW/8m9loQDcJKQCzq/cE",
    "KLUv/WAAEU0EAAQDAI9wj/+Pj3D/cHBwj/9wj3AAj3CPj/+PcI9wj3BwcP9wcI9wj4+PcHCPcHCPcI+PI6AAz8Y6UBIABEkUDQ9Ev8q32r7WqsQc2CCeoR3t/UGYgszCDmnDFPL92cFYD0NXhv/EtQ1iy/UCO434MmEEAwNdy+0RN20ckW/8m9loQDcJKQCzq/cE",
    "KLUv/WAAEeUAADAAGBgYMAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEeUAADAAHBwcMAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEeUAADAAMDAwYAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEeUAADAAODg4YAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEeUAADAASEhIjwAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEeUAADAAU1NTjwAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEeUAADAAYGBgvwAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEeUAADAAb29vvwAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEeUAADAACAgIEAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEeUAADAACAgIEAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEeUAADAAEBAQIAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEeUAADAAEBAQIAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEeUAADAAGBgYMAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEeUAADAAGBgYMAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEeUAADAAICAgQAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEeUAADAAICAgQAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEcUAABAAAQaAUB8KDwT+PcHP7BgqBlL3866CHQ==",
    "KLUv/WAAEcUAABAAAQaAUB8KDwT+PcHP7BgqBlL3866CHQ==",
    "KLUv/WAAEcUAABAAAQaAUB8KDwT+PcHP7BgqBlL3866CHQ==",
    "KLUv/WAAEcUAABAAAQaAUB8KDwT+PcHP7BgqBlL3866CHQ==",
    "KLUv/WAAEeUAADAAAQEBAgAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEcUAABAAAgaAUB8KDwT+PcHP7BgqBlL3866CHQ==",
    "KLUv/WAAEeUAADAAAQEBAwAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEcUAABAAAwaAUB8KDwT+PcHP7BgqBlL3866CHQ==",
    "KLUv/WAAEeUAADAAICAgQAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEeUAADAAJCQkQAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEeUAADAAQEBAgAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEeUAADAAR0dHgAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEeUAADAAYGBgvwAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEeUAADAAa2trvwAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEeUAADAAgICA/wAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEeUAADAAj4+P/wAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEeUAADAAGBgYMAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAES0CAHgAHBwcMAAUFBQkFBQUJCQUgMB6DQ0PBP4qg8r2tbIKcApMK0uu7gyKCOjI8jxA1nh5cCd/dmgNDQWHP4YJuSi5dHYVjA==",
    "KLUv/WAAEeUAADAAMDAwYAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAES0CAHgAODg4YAAoKChHKCgoR0cUgMB6DQ0PBP4qg8r2tbIKcApMK0uu7gyKCOjI8jxA1nh5cCd/dmgNDQWHP4YJuSi5dHYVjA==",
    "KLUv/WAAES0BAEAASEhIjwBHRwgADQ8E/tCT+wPHKKHewsTnY1BtrsRcOtlVwAY=",
    "KLUv/WAAES0CAHgAU1NTjwA8PDxrPDw8a2sUgMB6DQ0PBP4qg8r2tbIKcApMK0uu7gyKCOjI8jxA1nh5cCd/dmgNDQWHP4YJuSi5dHYVjA==",
    "KLUv/WAAES0CAHgAYGBgvwBfX19hX19fYWEUgMB6DQ0PBP4qg8r2tbIKcApMK0uu7gyKCOjI8jxA1nh5cCd/dmgNDQWHP4YJuSi5dHYVjA==",
    "KLUv/WAAES0CAHgAb29vvwBQUFCPUFBQj48UgMB6DQ0PBP4qg8r2tbIKcApMK0uu7gyKCOjI8jxA1nh5cCd/dmgNDQWHP4YJuSi5dHYVjA==",
    "KLUv/WAAEeUAADAACAgIEAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEeUAADAACAgIEAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEeUAADAAEBAQIAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEeUAADAAEBAQIAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEeUAADAAGBgYMAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEeUAADAAGBgYMAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEeUAADAAICAgQAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEeUAADAAICAgQAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEcUAABAAAQaAUB8KDwT+PcHP7BgqBlL3866CHQ==",
    "KLUv/WAAEcUAABAAAQaAUB8KDwT+PcHP7BgqBlL3866CHQ==",
    "KLUv/WAAEZ0DANAAAQABAAEAAAABAAEAAAAAAAEAAAAAAQEBACagQJMrYMxQhMQBDQ/Ef2VXbV/rFSgeYWwTdyQK8OuKHRIU96FadhioRzywFGXUWtI02ku0wTVmlI4yGjaCgY5EBvZSiUejLHorhlHFcSSEQc3+gOxqsQE=",
    "KLUv/WAAEcUAABAAAQaAUB8KDwT+PcHP7BgqBlL3866CHQ==",
    "KLUv/WAAEeUAADAAAQEBAgAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEcUAABAAAgaAUB8KDwT+PcHP7BgqBlL3866CHQ==",
    "KLUv/WAAEeUAADAAAQEBAwAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEcUAABAAAwaAUB8KDwT+PcHP7BgqBlL3866CHQ==",
    "KLUv/WAAEeUAADAAICAgQAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEW0DACQCACQkJEAsJCxAHBxAABxAJBwcLBwsHCwcHBwsQCwsHBwkQB6g8Ji4AZCYSCJVBw0PpF/lUrV9LamdmIzHgXbq4xsy74VfBEeRcHjn+CguGDJ7Q4Y3UMIFHOiCoYy4oG3i2CZpkD0iSciughE=",
    "KLUv/WAAEeUAADAAQEBAgAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEW0DACQCAEdHR4BXR1eAODiAADiARzg4VzhXOFc4ODhXgFdXODhHgB6g8Ji4AZCYSCJVBw0PpF/lUrV9LamdmIzHgXbq4xsy74VfBEeRcHjn+CguGDJ7Q4Y3UMIFHOiCoYy4oG3i2CZpkD0iSciughE=",
    "KLUv/WAAEW0CAJAAYGBgv2EAYF9fYV9hX19fYWEXoLB6DfAskERsOA0P5K+yq25fixocApMVsuhEucCiR/YwICs1Huzk95zWEOUINDFe2yzfom7Y1YUC",
    "KLUv/WAAEW0DACQCAGtra7+Da4O/VFS/AFS/a1RUg1SDVINUVFSDv4ODVFRrvx6g8Ji4AZCYSCJVBw0PpF/lUrV9LamdmIzHgXbq4xsy74VfBEeRcHjn+CguGDJ7Q4Y3UMIFHOiCoYy4oG3i2CZpkD0iSciughE=",
    "KLUv/WAAEW0DACQCAICAgP+BgIH/f3//AH//gH9/gX+Bf4F/f3+B/4GBf3+A/x6g8Ji4AZCYSCJVBw0PpF/lUrV9LamdmIzHgXbq4xsy74VfBEeRcHjn+CguGDJ7Q4Y3UMIFHOiCoYy4oG3i2CZpkD0iSciughE=",
    "KLUv/WAAEW0DACQCAI+Pj/+vj6//cHD/AHD/j3Bwr3CvcK9wcHCv/6+vcHCP/x6g8Ji4AZCYSCJVBw0PpF/lUrV9LamdmIzHgXbq4xsy74VfBEeRcHjn+CguGDJ7Q4Y3UMIFHOiCoYy4oG3i2CZpkD0iSciughE=",
    "KLUv/WAAEeUAADAAGBgYMAAGANkPBP7QGyowZww/dJ+baxKICq4=",
    "KLUv/WAAEeUAADAAHBwcMAAGANkPBP7QGyowZww/dJ+baxKICq4=",
    "KLUv/WAAEeUAADAAMDAwYAAGANkPBP7QGyowZww/dJ+baxKICq4=",
    "KLUv/WAAEeUAADAAODg4YAAGANkPBP7QGyowZww/dJ+baxKICq4=",
    "KLUv/WAAEeUAADAASEhIjwAGANkPBP7QGyowZww/dJ+baxKICq4=",
    "KLUv/WAAEeUAADAAU1NTjwAGANkPBP7QGyowZww/dJ+baxKICq4=",
    "KLUv/WAAEeUAADAAYGBgvwAGANkPBP7QGyowZww/dJ+baxKICq4=",
    "KLUv/WAAEeUAADAAb29vvwAGANkPBP7QGyowZww/dJ+baxKICq4=",
    "KLUv/WAAEeUAADAACAgIEAAGANkPBP7QGyowZww/dJ+baxKICq4=",
    "KLUv/WAAEeUAADAACAgIEAAGANkPBP7QGyowZww/dJ+baxKICq4=",
    "KLUv/WAAEeUAADAAEBAQIAAGANkPBP7QGyowZww/dJ+baxKICq4=",
    "KLUv/WAAEeUAADAAEBAQIAAGANkPBP7QGyowZww/dJ+baxKICq4=",
    "KLUv/WAAEeUAADAAGBgYMAAGANkPBP7QGyowZww/dJ+baxKICq4=",
    "KLUv/WAAEeUAADAAGBgYMAAGANkPBP7QGyowZww/dJ+baxKICq4=",
    "KLUv/WAAEeUAADAAICAgQAAGANkPBP7QGyowZww/dJ+baxKICq4=",
    "KLUv/WAAEeUAADAAICAgQAAGANkPBP7QGyowZww/dJ+baxKICq4=",
    "KLUv/WAAEcUAABAAAQaAUB/WDwT+vaFizhh+AFTXNKKCHQ==",
    "KLUv/WAAEcUAABAAAQaAUB/WDwT+vaFizhh+AFTXNKKCHQ==",
    "KLUv/WAAEc0AABgAAQAGgNA+2Q8E/npDxZwx/IInIAJRgQ4=",
    "KLUv/WAAEcUAABAAAQaAUB/WDwT+vaFizhh+AFTXNKKCHQ==",
    "KLUv/WAAEeUAADAAAQEBAgAGANkPBP7QGyowZww/dJ+baxKICq4=",
    "KLUv/WAAEcUAABAAAgaAUB/WDwT+vaFizhh+AFTXNKKCHQ==",
    "KLUv/WAAEeUAADAAAQEBAwAGANkPBP7QGyowZww/dJ+baxKICq4=",
    "KLUv/WAAEcUAABAAAwaAUB/WDwT+vaFizhh+AFTXNKKCHQ==",
    "KLUv/WAAEeUAADAAICAgQAAGANkPBP7QGyowZww/dJ+baxKICq4=",
    "KLUv/WAAEeUAADAAJCQkQAAGANkPBP7QGyowZww/dJ+baxKICq4=",
    "KLUv/WAAEeUAADAAQEBAgAAGANkPBP7QGyowZww/dJ+baxKICq4=",
    "KLUv/WAAEeUAADAAR0dHgAAGANkPBP7QGyowZww/dJ+baxKICq4=",
    "KLUv/WAAEeUAADAAYGBgvwAGANkPBP7QGyowZww/dJ+baxKICq4=",
    "KLUv/WAAEeUAADAAa2trvwAGANkPBP7QGyowZww/dJ+baxKICq4=",
    "KLUv/WAAEeUAADAAgICA/wAGANkPBP7QGyowZww/dJ+baxKICq4=",
    "KLUv/WAAEeUAADAAj4+P/wAGANkPBP7QGyowZww/dJ+baxKICq4=",
    "KLUv/WAAEeUAADAAGBgYMAAGANkPBP7QGyowZww/dJ+baxKICq4=",
    "KLUv/WAAEVUGAHQCABQUFDAcHBwwFBwcFAAUHBQwHBQUHBQcFBQUFBQUFBQUFBQUFBQUSaBwbw0JQIbMCM4y2Q/EfzJTKiE3puIT4b7JablnXR8kneMPhZ1b5xlHSOeR4fnwz912W+u8Y87RLT3Bj+zoy5xx5+aF3Y/oZLX7fOfxORZC96f2NLcOO95xptd5oxv5QIUhz93pb1BnrjWHLHZY/t2nbC+uwbbjSOdNN/Xh2b6t48ZF2yvuSjUU1ijHQ6x7c2H7ZgMmhrm/nO97N4OoDgU=",
    "KLUv/WAAEd0BAHAAMDAwYAAvLy8vLy8wYA2AkHLgAdkPBH6SmbhCyI1ZDWS4UAF8gmndFDR86nhwKVDGoO4+zzWDqKAG",
    "KLUv/WAAEVUGAHQCACgoKGA4ODhgKDg4KAAoOChgOCgoOCg4KCgoKCgoKCgoKCgoKCgoSaBwbw0JQIbMCM4y2Q/EfzJTKiE3puIT4b7JablnXR8kneMPhZ1b5xlHSOeR4fnwz912W+u8Y87RLT3Bj+zoy5xx5+aF3Y/oZLX7fOfxORZC96f2NLcOO95xptd5oxv5QIUhz93pb1BnrjWHLHZY/t2nbC+uwbbjSOdNN/Xh2b6t48ZF2yvuSjUU1ijHQ6x7c2H7ZgMmhrm/nO97N4OoDgU=",
    "KLUv/WAAEU0FADQCAEdISI9ISEcASEdHSEdHR0dHR0dHAEdIR0dHR0dHSEdHR0g9oBAdBFCOzARUVgDZD8S/ZFQl5MarxutkZFzKbxvuTjPEkB2MkLQaLhcihnFjZCUddLI+xXm3bwamPG5+hbxvNG5pXJv1yEdCeBynGRAbfEM/4sqybQHnXzol98VDR3i+jrgIMkIeqWEc/Mp7OOTR8RFssLET9zkc4BiGI9LIRCAQ9Z4=",
    "KLUv/WAAEVUGAHQCADw8PI9TU1OPPFNTPAA8UzyPUzw8UzxTPDw8PDw8PDw8PDw8PDw8SaBwbw0JQIbMCM4y2Q/EfzJTKiE3puIT4b7JablnXR8kneMPhZ1b5xlHSOeR4fnwz912W+u8Y87RLT3Bj+zoy5xx5+aF3Y/oZLX7fOfxORZC96f2NLcOO95xptd5oxv5QIUhz93pb1BnrjWHLHZY/t2nbC+uwbbjSOdNN/Xh2b6t48ZF2yvuSjUU1ijHQ6x7c2H7ZgMmhrm/nO97N4OoDgU=",
    "KLUv/WAAEVUGAHQCAF9fX79gYGC/X2BgXwBfYF+/YF9fYF9gX19fX19fX19fX19fX19fSaBwbw0JQIbMCM4y2Q/EfzJTKiE3puIT4b7JablnXR8kneMPhZ1b5xlHSOeR4fnwz912W+u8Y87RLT3Bj+zoy5xx5+aF3Y/oZLX7fOfxORZC96f2NLcOO95xptd5oxv5QIUhz93pb1BnrjWHLHZY/t2nbC+uwbbjSOdNN/Xh2b6t48ZF2yvuSjUU1ijHQ6x7c2H7ZgMmhrm/nO97N4OoDgU=",
    "KLUv/WAAEVUGAHQCAFBQUL9vb2+/UG9vUABQb1C/b1BQb1BvUFBQUFBQUFBQUFBQUFBQSaBwbw0JQIbMCM4y2Q/EfzJTKiE3puIT4b7JablnXR8kneMPhZ1b5xlHSOeR4fnwz912W+u8Y87RLT3Bj+zoy5xx5+aF3Y/oZLX7fOfxORZC96f2NLcOO95xptd5oxv5QIUhz93pb1BnrjWHLHZY/t2nbC+uwbbjSOdNN/Xh2b6t48ZF2yvuSjUU1ijHQ6x7c2H7ZgMmhrm/nO97N4OoDgU=",
    "KLUv/WAAEeUAADAACAgIEAAGANkPBP7QGyowZww/dJ+baxKICq4=",
    "KLUv/WAAEeUAADAACAgIEAAGANkPBP7QGyowZww/dJ+baxKICq4=",
    "KLUv/WAAEeUAADAAEBAQIAAGANkPBP7QGyowZww/dJ+baxKICq4=",
    "KLUv/WAAEeUAADAAEBAQIAAGANkPBP7QGyowZww/dJ+baxKICq4=",
    "KLUv/WAAEeUAADAAGBgYMAAGANkPBP7QGyowZww/dJ+baxKICq4=",
    "KLUv/WAAEeUAADAAGBgYMAAGANkPBP7QGyowZww/dJ+baxKICq4=",
    "KLUv/WAAEeUAADAAICAgQAAGANkPBP7QGyowZww/dJ+baxKICq4=",
    "KLUv/WAAEeUAADAAICAgQAAGANkPBP7QGyowZww/dJ+baxKICq4=",
    "KLUv/WAAEcUAABAAAQaAUB/WDwT+vaFizhh+AFTXNKKCHQ==",
    "KLUv/WAAEcUAABAAAQaAUB/WDwT+vaFizhh+AFTXNKKCHQ==",
    "KLUv/WAAEc0AABgAAQAGgNA+2Q8E/npDxZwx/IInIAJRgQ4=",
    "KLUv/WAAEcUAABAAAQaAUB/WDwT+vaFizhh+AFTXNKKCHQ==",
    "KLUv/WAAEeUAADAAAQEBAgAGANkPBP7QGyowZww/dJ+baxKICq4=",
    "KLUv/WAAEcUAABAAAgaAUB/WDwT+vaFizhh+AFTXNKKCHQ==",
    "KLUv/WAAEeUAADAAAQEBAwAGANkPBP7QGyowZww/dJ+baxKICq4=",
    "KLUv/WAAEcUAABAAAwaAUB/WDwT+vaFizhh+AFTXNKKCHQ==",
    "KLUv/WAAEeUAADAAICAgQAAGANkPBP7QGyowZww/dJ+baxKICq4=",
    "KLUv/WAAESUHAGQDABwcHEAkJBxAHCQkQCQcJBxAHBwkQCQkJBxAHCQkHBwcJBxAHCQkHBwcJCQcHBwcJCQcHBxAT6CAizW0AEAIzARXOwDZD6T/ZEq1ITdafQG5UX47f7Bh9MxDw3mweC9Pg3FM3afgTmeT+1vn4dElovMyC/OJbAd9hsRz4gTF7mlcj3TqUOUOoQu5Ve6M7HlAZzWXZZesI8UpD7Nz9kzZO0PSaHZiZjCDXdaOICeTV+3HZVbOiI/ddw9PAoL779r4mZ/cAn6ys9NO31wrRykxU3SNPWizkBXizb8Ng9lvVhDV7Q==",
    "KLUv/WAAEV0EAAQCAEBAQIA/QABAPz9APz8/Pz8/PwA/Pz8/Pz8/Pz8/Pz8woNA6AZCOCARGVdkPxF8yXgm5MSkW98fq3d8om53YFGVsp7yGSPQp3Z5zbRwp2QtqT4pnSL5Zx9w4EpRPcxhJrsyD8ZNMlfvCwUYquWitQ8k/8zeyVxOIj5wO/nAHxgERmddvDQuIems=",
    "KLUv/WAAESUHAGQDADg4OIBHRziAOEdHgEc4RziAODhHgEdHRziAOEdHODg4RziAOEdHODg4R0c4ODg4R0c4ODiAT6CAizW0AEAIzARXOwDZD6T/ZEq1ITdafQG5UX47f7Bh9MxDw3mweC9Pg3FM3afgTmeT+1vn4dElovMyC/OJbAd9hsRz4gTF7mlcj3TqUOUOoQu5Ve6M7HlAZzWXZZesI8UpD7Nz9kzZO0PSaHZiZjCDXdaOICeTV+3HZVbOiI/ddw9PAoL779r4mZ/cAn6ys9NO31wrRykxU3SNPWizkBXizb8Ng9lvVhDV7Q==",
    "KLUv/WAAEX0FADKEBQjgAf9SSlXnD/d86+/n9/afCqupcgQ+oMBcRwswCoAAIq0A2Q+Ev2SmqAy5McrJDTsnfeSPC3Cnx4nPRQSNEDnTKm7i0Q/vB+3pGx215YHy/PrZ4jvIW0UciWO76xDO5xAetycuiC88mjBDhiDtD/2Vd8kKdnxOAHYbPyh89WOG8DCq/24nOBosd3TpCsBDOBhxnIX6LKuIw4eNP6+ALuOyYVuMisdA1i2ICk4=",
    "KLUv/WAAESUHAGQDAFRUVL9ra1S/VGtrv2tUa1S/VFRrv2tra1S/VGtrVFRUa1S/VGtrVFRUa2tUVFRUa2tUVFS/T6CAizW0AEAIzARXOwDZD6T/ZEq1ITdafQG5UX47f7Bh9MxDw3mweC9Pg3FM3afgTmeT+1vn4dElovMyC/OJbAd9hsRz4gTF7mlcj3TqUOUOoQu5Ve6M7HlAZzWXZZesI8UpD7Nz9kzZO0PSaHZiZjCDXdaOICeTV+3HZVbOiI/ddw9PAoL779r4mZ/cAn6ys9NO31wrRykxU3SNPWizkBXizb8Ng9lvVhDV7Q==",
    "KLUv/WAAESUHAGQDAH9/f/+AgH//f4CA/4B/gH//f3+A/4CAgH//f4CAf39/gH//f4CAf39/gIB/f39/gIB/f3//T6CAizW0AEAIzARXOwDZD6T/ZEq1ITdafQG5UX47f7Bh9MxDw3mweC9Pg3FM3afgTmeT+1vn4dElovMyC/OJbAd9hsRz4gTF7mlcj3TqUOUOoQu5Ve6M7HlAZzWXZZesI8UpD7Nz9kzZO0PSaHZiZjCDXdaOICeTV+3HZVbOiI/ddw9PAoL779r4mZ/cAn6ys9NO31wrRykxU3SNPWizkBXizb8Ng9lvVhDV7Q==",
    "KLUv/WAAESUHAGQDAHBwcP+Pj3D/cI+P/49wj3D/cHCP/4+Pj3D/cI+PcHBwj3D/cI+PcHBwj49wcHBwj49wcHD/T6CAizW0AEAIzARXOwDZD6T/ZEq1ITdafQG5UX47f7Bh9MxDw3mweC9Pg3FM3afgTmeT+1vn4dElovMyC/OJbAd9hsRz4gTF7mlcj3TqUOUOoQu5Ve6M7HlAZzWXZZesI8UpD7Nz9kzZO0PSaHZiZjCDXdaOICeTV+3HZVbOiI/ddw9PAoL779r4mZ/cAn6ys9NO31wrRykxU3SNPWizkBXizb8Ng9lvVhDV7Q==",
]
