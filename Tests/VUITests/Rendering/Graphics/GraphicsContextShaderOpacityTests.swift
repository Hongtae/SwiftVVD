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
    "KLUv/WAAEfUDAHQCABQcHDAcFBwUABwcFBQcFBQAFBQcMBQUFBQUHBwUHBwUABQcFBwUJaDgWFcDcNRAZNUADQ+kv8ql0r6WKmI8mQ0jO6+EcEMjcdCfwfbC9RX9dDdAZ3Zc6GMXAZlo5qUXPVBCnjwvlww520EUR6GWE3uVIaMdNBIy2dUyAg==",
    "KLUv/WAAEeUAADAAMDAwYAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEfUDAHQCACg4OGA4KDgoADg4KCg4KCgAKCg4YCgoKCgoODgoODgoACg4KDgoJaDgWFcDcNRAZNUADQ+kv8ql0r6WKmI8mQ0jO6+EcEMjcdCfwfbC9RX9dDdAZ3Zc6GMXAZlo5qUXPVBCnjwvlww520EUR6GWE3uVIaMdNBIy2dUyAg==",
    "KLUv/WAAEfUDAHQCAEdISI9IR0hHAEhIR0dIR0cAR0dIj0dHR0dHSEhHSEhHAEdIR0hHJaDgWFcDcNRAZNUADQ+kv8ql0r6WKmI8mQ0jO6+EcEMjcdCfwfbC9RX9dDdAZ3Zc6GMXAZlo5qUXPVBCnjwvlww520EUR6GWE3uVIaMdNBIy2dUyAg==",
    "KLUv/WAAEfUDAHQCADxTU49TPFM8AFNTPDxTPDwAPDxTjzw8PDw8U1M8U1M8ADxTPFM8JaDgWFcDcNRAZNUADQ+kv8ql0r6WKmI8mQ0jO6+EcEMjcdCfwfbC9RX9dDdAZ3Zc6GMXAZlo5qUXPVBCnjwvlww520EUR6GWE3uVIaMdNBIy2dUyAg==",
    "KLUv/WAAEfUDAHQCAF9gYL9gX2BfAGBgX19gX18AX19gv19fX19fYGBfYGBfAF9gX2BfJaDgWFcDcNRAZNUADQ+kv8ql0r6WKmI8mQ0jO6+EcEMjcdCfwfbC9RX9dDdAZ3Zc6GMXAZlo5qUXPVBCnjwvlww520EUR6GWE3uVIaMdNBIy2dUyAg==",
    "KLUv/WAAEfUDAHQCAFBvb79vUG9QAG9vUFBvUFAAUFBvv1BQUFBQb29Qb29QAFBvUG9QJaDgWFcDcNRAZNUADQ+kv8ql0r6WKmI8mQ0jO6+EcEMjcdCfwfbC9RX9dDdAZ3Zc6GMXAZlo5qUXPVBCnjwvlww520EUR6GWE3uVIaMdNBIy2dUyAg==",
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
    "KLUv/WAAEVUEAMQCABwkJEAcHCRAJCQcQAAkJBxAJBwcQBwkHCQkHCQcHBwcHCQkHBwkJBwkHBwmgCCR7QYNDwT+lUGlfa2srAi9BLYK50OD7tgVCOeQFb/7+scXWVznZMEvG/mQ3+teLCGHhr6B/1jUGzhfNIhrDI3sQIcGBxZ/htExoAHWXSbhUG+ulw13jV0FMQ==",
    "KLUv/WAAEeUAADAAQEBAgAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEVUEAMQCADhHR4A4OEeAR0c4gABHRziARzg4gDhHOEdHOEc4ODg4OEdHODhHRzhHODgmgCCR7QYNDwT+lUGlfa2srAi9BLYK50OD7tgVCOeQFb/7+scXWVznZMEvG/mQ3+teLCGHhr6B/1jUGzhfNIhrDI3sQIcGBxZ/htExoAHWXSbhUG+ulw13jV0FMQ==",
    "KLUv/WAAEVUEAMQCAF9gYL9fX2C/YGBfvwBgYF+/YF9fv19gX2BgX2BfX19fX2BgX19gYF9gX18mgCCR7QYNDwT+lUGlfa2srAi9BLYK50OD7tgVCOeQFb/7+scXWVznZMEvG/mQ3+teLCGHhr6B/1jUGzhfNIhrDI3sQIcGBxZ/htExoAHWXSbhUG+ulw13jV0FMQ==",
    "KLUv/WAAEVUEAMQCAFRra79UVGu/a2tUvwBra1S/a1RUv1RrVGtrVGtUVFRUVGtrVFRra1RrVFQmgCCR7QYNDwT+lUGlfa2srAi9BLYK50OD7tgVCOeQFb/7+scXWVznZMEvG/mQ3+teLCGHhr6B/1jUGzhfNIhrDI3sQIcGBxZ/htExoAHWXSbhUG+ulw13jV0FMQ==",
    "KLUv/WAAEVUEAMQCAH+AgP9/f4D/gIB//wCAgH//gH9//3+Af4CAf4B/f39/f4CAf3+AgH+Af38mgCCR7QYNDwT+lUGlfa2srAi9BLYK50OD7tgVCOeQFb/7+scXWVznZMEvG/mQ3+teLCGHhr6B/1jUGzhfNIhrDI3sQIcGBxZ/htExoAHWXSbhUG+ulw13jV0FMQ==",
    "KLUv/WAAEVUEAMQCAHCPj/9wcI//j49w/wCPj3D/j3Bw/3CPcI+PcI9wcHBwcI+PcHCPj3CPcHAmgCCR7QYNDwT+lUGlfa2srAi9BLYK50OD7tgVCOeQFb/7+scXWVznZMEvG/mQ3+teLCGHhr6B/1jUGzhfNIhrDI3sQIcGBxZ/htExoAHWXSbhUG+ulw13jV0FMQ==",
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
    "KLUv/WAAEb0CANgAFBwkMBwUHDAcHAAcHBQkJDAUJBQkJBQkJBQVgNDatm4NDwT+KoNK+1qpMkLPG6LoBooBLNpFAZkCyhoOOzfxQToFMB/NwAgT7RjTLSCQi64rZ1dBDQ==",
    "KLUv/WAAEeUAADAAMDAwYAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEb0CANgAKDhHYDgoOGA4OAA4OChHR2AoRyhHRyhHRygVgNDatm4NDwT+KoNK+1qpMkLPG6LoBooBLNpFAZkCyhoOOzfxQToFMB/NwAgT7RjTLSCQi64rZ1dBDQ==",
    "KLUv/WAAEZ0BAGgAR0hIj0gASEdHSEdJDIBweB4NDwT+VAaV7WtllQvoXAoSUOwmsuFTcAwpclG7CXYVjA==",
    "KLUv/WAAEb0CANgAPFNrj1M8U49TUwBTUzxra488azxrazxrazwVgNDatm4NDwT+KoNK+1qpMkLPG6LoBooBLNpFAZkCyhoOOzfxQToFMB/NwAgT7RjTLSCQi64rZ1dBDQ==",
    "KLUv/WAAEb0CANgAX2Bhv2BfYL9gYABgYF9hYb9fYV9hYV9hYV8VgNDatm4NDwT+KoNK+1qpMkLPG6LoBooBLNpFAZkCyhoOOzfxQToFMB/NwAgT7RjTLSCQi64rZ1dBDQ==",
    "KLUv/WAAEb0CANgAUG+Pv29Qb79vbwBvb1CPj79Qj1CPj1CPj1AVgNDatm4NDwT+KoNK+1qpMkLPG6LoBooBLNpFAZkCyhoOOzfxQToFMB/NwAgT7RjTLSCQi64rZ1dBDQ==",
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
    "KLUv/WAAEUUEAEQDAAEBAQAAAAEBAAEAAAABAAEAAQAAAAEAAQAAAQEAAAEBAAAAAAAAAAABAQEAAQABAAABAR+AEFHb0gEMDwT+KoMK97VSTeJZ+wGMrxm7jQHyuDAZMDu+0BUXJdyCSONrlhPk0KCSeYBPu3roKOQGxC7Zi6wcoWllx4DiRRx+bwAkgVC7CmA=",
    "KLUv/WAAEcUAABAAAQaAUB8KDwT+PcHP7BgqBlL3866CHQ==",
    "KLUv/WAAEeUAADAAAQEBAgAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEcUAABAAAgaAUB8KDwT+PcHP7BgqBlL3866CHQ==",
    "KLUv/WAAEeUAADAAAQEBAwAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEcUAABAAAwaAUB8KDwT+PcHP7BgqBlL3866CHQ==",
    "KLUv/WAAEeUAADAAICAgQAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEWUDADQCABwkLEAkHCQkACQkHBwkLCxAHCwcHBwcLEAsLCQcHCwsLBwdoMC0FIsB0DJIIlUHDQ/kr/KtbF9LqhXPK5jZWc5RRwhXhux8fchh4bewVg8e/Rg7z+OxAoLTO8h0FJ04bxsIVIiAZVfBCg==",
    "KLUv/WAAEeUAADAAQEBAgAAGAA0PBP7QE/xgdgwVzJWuSxO7Cq4=",
    "KLUv/WAAEWUDADQCADhHV4BHOEdHAEdHODhHV1eAOFc4ODg4V4BXV0c4OFdXVzgdoMC0FIsB0DJIIlUHDQ/kr/KtbF9LqhXPK5jZWc5RRwhXhux8fchh4bewVg8e/Rg7z+OxAoLTO8h0FJ04bxsIVIiAZVfBCg==",
    "KLUv/WAAEbUCAOAAX2Bhv2BfYL9gYABgYF9hYb9fYV9hYV9hYWFfFaDA3LZusC7GhtsND6RfZahsX4uqkW5d6cBGFm0UuQ5l5dDTEx9kAmA+HgA/7Y6c3EYSooCMXb0+",
    "KLUv/WAAEWUDADQCAFRrg79rVGtrAGtrVFRrg4O/VINUVFRUg7+Dg2tUVIODg1QdoMC0FIsB0DJIIlUHDQ/kr/KtbF9LqhXPK5jZWc5RRwhXhux8fchh4bewVg8e/Rg7z+OxAoLTO8h0FJ04bxsIVIiAZVfBCg==",
    "KLUv/WAAEWUDADQCAH+Agf+Af4CAAICAf3+AgYH/f4F/f39/gf+BgYB/f4GBgX8doMC0FIsB0DJIIlUHDQ/kr/KtbF9LqhXPK5jZWc5RRwhXhux8fchh4bewVg8e/Rg7z+OxAoLTO8h0FJ04bxsIVIiAZVfBCg==",
    "KLUv/WAAEWUDADQCAHCPr/+PcI+PAI+PcHCPr6//cK9wcHBwr/+vr49wcK+vr3AdoMC0FIsB0DJIIlUHDQ/kr/KtbF9LqhXPK5jZWc5RRwhXhux8fchh4bewVg8e/Rg7z+OxAoLTO8h0FJ04bxsIVIiAZVfBCg==",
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
    "KLUv/WAAEbUFAKKFBgbgATh0Tj/ZL219u916ap46116ukSrdpkpFQqDQsjiCBFDIzABSB9kPpL9kt1LIja5+CvcPc07ZDoZE+qfqlRsxIu6Y/26D2YXM0R8Obuobqy0YNwlfzoXsxs4z0HspfmnYSMVqn0r02SDjcZ5+eNjg5lVdHDv7Amd+0X0bQbgjg304nt9gRjz5p+sSdtEa6HasKANOb0oXhKPDx8Sbzb4fWsfg/w0BY55oejtbm20g6s0B",
    "KLUv/WAAEQUCAHAAMDAwYAAvLy8vMC8vLxKAwHoN2Q8E/pKBypAbs+rOG6Ag5hhZKiSgsDuVvdRzp3eHhma6gDoGpwt9rglEBSw=",
    "KLUv/WAAEb0FAKLFBgfgAePo5voD2S9tfbvdemqeOtderpEq3aZKRUKg0LI4ggRQyMwAUgfZD6S/ZLdSyI2ufgr3D3NO2Q6GRPqn6pUbMSLumP9ug9mFzNEfDm7qG6stGDcJX86F7MbOM9B7KX5p2EjFap9K9Nkg43GefnjY4OZVXRw7+wJnftF9G0G4I4N9OJ7fYEY8+afrEnbRGuh2rCgDTm9KF4Sjw8fEm82+H1rH4P8NAWOeaHo7W5ttIOrNAQ==",
    "KLUv/WAAEe0FABQDAEdISI9IRwBHR0dHR0iPR0gASEdIR0dHR0dHR0dHR0dHR0dHR0dHRwBHR0dHR0dHR0CgAJ1rUAoNBVYcANkPxL9ktxpy49Wtxk+dFWhf0fN48gkMbaxQ94+NGtMK4PE7hCNZ3x2kFO1jPmWHCKLjlCx2d0TTCCX/+Ys5svHn/MWBzJ95nRFmY4dw+GCWHKYzc+ft4/Hbbf8uBhfteBjnin3kZY4j4RHWeMlvvMS24oCjf9QkTmTYBlFvDQ==",
    "KLUv/WAAEb0FAKLFBgfgAY8TrHn82S9tfbvdemqeOtderpEq3aZKRUKg0LI4ggRQyMwAUgfZD6S/ZLdSyI2ufgr3D3NO2Q6GRPqn6pUbMSLumP9ug9mFzNEfDm7qG6stGDcJX86F7MbOM9B7KX5p2EjFap9K9Nkg43GefnjY4OZVXRw7+wJnftF9G0G4I4N9OJ7fYEY8+afrEnbRGuh2rCgDTm9KF4Sjw8fEm82+H1rH4P8NAWOeaHo7W5ttIOrNAQ==",
    "KLUv/WAAEcUFAKIFBwjgAf9SSlXnD9kvbX273XpqnjrXXq6RKt2mSkVCoNCyOIIEUMjMAFIH2Q+kv2S3UsiNrn4K9w9zTtkOhkT6p+qVGzEi7pj/boPZhczRHw5u6hurLRg3CV/OhezGzjPQeyl+adhIxWqfSvTZIONxnn542ODmVV0cO/sCZ37RfRtBuCODfTie32BGPPmn6xJ20RrodqwoA05vSheEo8PHxJvNvh9ax+D/DQFjnmh6O1ubbSDqzQE=",
    "KLUv/WAAEcUFAKIFBwjgAT9OtprfD9kvbX273XpqnjrXXq6RKt2mSkVCoNCyOIIEUMjMAFIH2Q+kv2S3UsiNrn4K9w9zTtkOhkT6p+qVGzEi7pj/boPZhczRHw5u6hurLRg3CV/OhezGzjPQeyl+adhIxWqfSvTZIONxnn542ODmVV0cO/sCZ37RfRtBuCODfTie32BGPPmn6xJ20RrodqwoA05vSheEo8PHxJvNvh9ax+D/DQFjnmh6O1ubbSDqzQE=",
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
    "KLUv/WAAEY0HAPQDABwkJEAkJCRAHCQcQCQcJBwcHCQkQAAcHCQkJAAkHBwkHBwcJCQkJBwkJBwAJCRAHBwcHCQkHBwcJCQcJBwcVKgwd/YHUMrIgJEVYgiIEJoFGmeZMeL/97RluAHZD6RtsnuE3Ohruwh0bnfuDeqo8G/iDLhHJ0V4GfdN75l/nhAOCV+yMQ7nfJ2qsdI7ivEyezA23jE5AfGc0BD5661VOS8JMxH8IdFHjve25TM1OP7UkFaLJM9/zwjc/GIyY7NEPd0wAur48j4+5bifC+PRs19CE/ci1xw+s/by1mZwi/yyfyMkb/GyyKxB/yCOEgM=",
    "KLUv/WAAEYUEAAQCAEBAQIA/AD8/P0A/AEA/QAA/QD9APz8/Pz8/Pz8/Pz8xoCDZAWAOyQRzFdkPxH8yphJy41cN72NpyDGW5PJdHtJFQc8BhpK8YTTRAUeY80OCWilTI02aQ1Yjwy7SDxrnbB0+UjuR2CCld6cDhxxLwy8kYpFXHNnjyEDxywblgNGlEGFFLn+w22A0DKICFg==",
    "KLUv/WAAEY0HAPQDADhHR4BHR0eAOEc4gEc4Rzg4OEdHgAA4OEdHRwBHODhHODg4R0dHRzhHRzgAR0eAODg4OEdHODg4R0c4Rzg4VKgwd/YHUMrIgJEVYgiIEJoFGmeZMeL/97RluAHZD6RtsnuE3Ohruwh0bnfuDeqo8G/iDLhHJ0V4GfdN75l/nhAOCV+yMQ7nfJ2qsdI7ivEyezA23jE5AfGc0BD5661VOS8JMxH8IdFHjve25TM1OP7UkFaLJM9/zwjc/GIyY7NEPd0wAur48j4+5bifC+PRs19CE/ci1xw+s/by1mZwi/yyfyMkb/GyyKxB/yCOEgM=",
    "KLUv/WAAEdUFADKFBgjgAf9SSlXnD93W2222r9enrr1cI1W6TZWKRKDAWJGgAUDICMAyCtkPhH/JQGXIjSkrjm1wH6fgL8Fr2NOP+ivHMV7cYvz7NgxjU+whIj8c31D3RQ5gfEv9Mq6yjRzOQ1Ov+2kGOsLTCZxK9DYjbzvsyRXvXbGyy/HJl7Dz8Cs344hf1CB178ybbWbE4c/ZD/kQPuh0TIRBR7fSFeH48FEUM9nvozWPfd8s4Pj/VLmZX7ttIKpjAQ==",
    "KLUv/WAAEY0HAPQDAFRra79ra2u/VGtUv2tUa1RUVGtrvwBUVGtrawBrVFRrVFRUa2tra1Rra1QAa2u/VFRUVGtrVFRUa2tUa1RUVKgwd/YHUMrIgJEVYgiIEJoFGmeZMeL/97RluAHZD6RtsnuE3Ohruwh0bnfuDeqo8G/iDLhHJ0V4GfdN75l/nhAOCV+yMQ7nfJ2qsdI7ivEyezA23jE5AfGc0BD5661VOS8JMxH8IdFHjve25TM1OP7UkFaLJM9/zwjc/GIyY7NEPd0wAur48j4+5bifC+PRs19CE/ci1xw+s/by1mZwi/yyfyMkb/GyyKxB/yCOEgM=",
    "KLUv/WAAEY0HAPQDAH+AgP+AgID/f4B//4B/gH9/f4CA/wB/f4CAgACAf3+Af39/gICAgH+AgH8AgID/f39/f4CAf39/gIB/gH9/VKgwd/YHUMrIgJEVYgiIEJoFGmeZMeL/97RluAHZD6RtsnuE3Ohruwh0bnfuDeqo8G/iDLhHJ0V4GfdN75l/nhAOCV+yMQ7nfJ2qsdI7ivEyezA23jE5AfGc0BD5661VOS8JMxH8IdFHjve25TM1OP7UkFaLJM9/zwjc/GIyY7NEPd0wAur48j4+5bifC+PRs19CE/ci1xw+s/by1mZwi/yyfyMkb/GyyKxB/yCOEgM=",
    "KLUv/WAAEY0HAPQDAHCPj/+Pj4//cI9w/49wj3BwcI+P/wBwcI+PjwCPcHCPcHBwj4+Pj3CPj3AAj4//cHBwcI+PcHBwj49wj3BwVKgwd/YHUMrIgJEVYgiIEJoFGmeZMeL/97RluAHZD6RtsnuE3Ohruwh0bnfuDeqo8G/iDLhHJ0V4GfdN75l/nhAOCV+yMQ7nfJ2qsdI7ivEyezA23jE5AfGc0BD5661VOS8JMxH8IdFHjve25TM1OP7UkFaLJM9/zwjc/GIyY7NEPd0wAur48j4+5bifC+PRs19CE/ci1xw+s/by1mZwi/yyfyMkb/GyyKxB/yCOEgM=",
]
