import Foundation
import VVD
import XCTest
@testable import VUI

final class RBCustomPathFailureOrderTests: XCTestCase {
    private var retainedResources: RenderDeviceResources?
    override func tearDownWithError() throws { retainedResources = nil }

    func testCustomPathFailureOrder() throws {
        try render(kinds: [0])
    }

    func testMixedPaintFailureOrder() throws {
        try render(kinds: [1, 2, 3, 4])
    }

    private func render(kinds: [Int]) throws {
        let device = try makeGraphicsTestDeviceContext()
        let library = try ShaderLibrary(url: XCTUnwrap(Bundle.module.url(forResource: "custom_task", withExtension: "spv")))
        let image = try XCTUnwrap(device.device.makeTexture(descriptor: .init(textureType: .type2D,
            pixelFormat: .rgba8Unorm, width: 1, height: 1, usage: [.sampled, .copyDestination])))
        let upload = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
        try write([32, 64, 128, 255], to: image, commands: upload, device: device)
        complete(upload)
        let arguments: [Shader.Argument] = [.floatArray([0.25, 0.5, 0.75]), .image(Image(decorative: image, scale: 1))]
        let shader = Shader(function: ShaderFunction(library: library, name: "custom_task"), arguments: arguments)
        let rejected = Shader(function: shader.function, arguments: [.float2(0.25, 0.75), arguments[1]])
        let missing = Shader(function: ShaderFunction(library: library, name: "missing_path_function"), arguments: arguments)
        let reference = try references()
        for scale in [6, 32] {
            for input in [0] + (1..<41).filter({ kinds.contains(($0 - 1) / 8) }) {
                let scene = (scale == 6 ? 0 : 41) + input
                let size = CGSize(width: 24 * scale, height: 24 * scale)
                let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(device.renderQueue()?.makeCommandBuffer()))
                commands.captureVertices = true
                var context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                    viewport: CGRect(origin: .zero, size: size), contentOffset: .zero,
                    contentScaleFactor: CGFloat(scale), resolution: size, commandBuffer: commands))
                retainedResources = context.deviceResources
                context.clear(with: .clear)
                var recorder = context.recordingContext(size: CGSize(width: 24, height: 24))
                Self.draw(&recorder, input: input, shader: shader, rejected: rejected, missing: missing)
                let contents = recorder.recording!.moveContents()
                contents.draw(in: context)
                context.finish()
                complete(commands)
                let result = try readGraphicsRGBA8(context.backdrop, device: device, clampsRGBToAlpha: false)
                let expected = try XCTUnwrap(reference[scene])
                XCTAssertEqual(result.count, expected.count)
                let maximum = zip(result, expected).map { abs(Int($0) - Int($1)) }.max() ?? 0
                XCTAssertLessThanOrEqual(maximum, 2, "scene \(scene), scale \(scale)")
                print("FAILURE_ORDER scene=\(scene) max=\(maximum) draws=\(commands.encoders.map { $0.indexDraws.map(\.count) })")
                if let folder = ProcessInfo.processInfo.environment["VUI_CUSTOM_PATH_FAILURE_ORDER_CAPTURE_DIRECTORY"] {
                    let directory = URL(fileURLWithPath: folder)
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    try Data(result).write(to: directory.appendingPathComponent("\(scene).rgba"))
                }
                withExtendedLifetime(contents) {}
            }
        }
        withExtendedLifetime((library, shader, rejected, missing)) {}
    }

    private static func path() -> Path {
        var path = Path()
        path.move(to: CGPoint(x: 2, y: 3))
        path.addCurve(to: CGPoint(x: 21, y: 20),
            control1: CGPoint(x: 22, y: 1), control2: CGPoint(x: 1, y: 23))
        path.addLine(to: CGPoint(x: 3, y: 21))
        path.closeSubpath()
        return path
    }

    private static func draw(_ context: inout GraphicsContext, input: Int, shader: Shader,
                             rejected: Shader, missing: Shader) {
        let shape = path().applying(CGAffineTransform(a: 0.4, b: 0, c: 0, d: 0.4, tx: 1, ty: 1))
        if input == 0 {
            context.fill(path(), with: .shader(shader))
            return
        }
        let kind = (input - 1) / 8
        let disjoint = (input - 1) / 4 % 2 == 1
        let sequence = (input - 1) % 4
        if sequence == 1 || sequence == 3 {
            context.fill(shape, with: .shader(sequence == 1 ? missing : rejected))
        }
        var following = context
        if disjoint { following.translateBy(x: 12, y: 0) }
        switch kind {
        case 0: following.fill(shape, with: .shader(shader))
        case 1: following.fill(shape, with: .color(.init(.sRGB, red: 0.25, green: 0.5, blue: 0.75, opacity: 0.5)))
        case 2, 4:
            following.fill(Path(CGRect(x: 1, y: 1, width: 9, height: 9)),
                with: .color(.init(.sRGB, red: 0.25, green: 0.5, blue: 0.75, opacity: kind == 4 ? 1 : 0.5)))
        default:
            following.fill(shape, with: .linearGradient(Gradient(colors: [
                .init(.sRGB, red: 0.25, green: 0.5, blue: 0.75, opacity: 0.5),
                .init(.sRGB, red: 0.75, green: 0.25, blue: 0.5, opacity: 0.5)]),
                startPoint: CGPoint(x: 1, y: 1), endPoint: CGPoint(x: 10, y: 10)))
        }
        if sequence == 2 { context.fill(shape, with: .shader(missing)) }
    }

    private func references() throws -> [Int: [UInt8]] {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "custom_path_failure_order", withExtension: "zst"))
        let output = OutputStream.toMemory()
        guard case .success = decompress(input: InputStream(url: url)!, output: output, algorithm: .zstd) else {
            throw NSError(domain: "PathReceivingFixture", code: 1)
        }
        let data = try XCTUnwrap(output.property(forKey: .dataWrittenToMemoryStreamKey) as? Data)
        var result: [Int: [UInt8]] = [:]
        var offset = 0
        for scene in 0..<82 {
            let length = data.withUnsafeBytes { Int($0.loadUnaligned(fromByteOffset: offset, as: UInt32.self).littleEndian) }
            offset += 4
            result[scene] = Array(data[offset..<(offset + length)])
            offset += length
        }
        XCTAssertEqual(offset, data.count)
        return result
    }

    private func write(_ bytes: [UInt8], to texture: Texture, commands: CommandBuffer,
                       device: GraphicsDeviceContext) throws {
        let buffer = try XCTUnwrap(device.device.makeBuffer(length: bytes.count, storageMode: .shared, cpuCacheMode: .writeCombined))
        bytes.withUnsafeBytes { try! XCTUnwrap(buffer.contents()).copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
        buffer.flush()
        let copy = try XCTUnwrap(commands.makeCopyCommandEncoder())
        copy.copy(from: buffer, sourceOffset: .init(offset: 0, imageWidth: texture.width, imageHeight: texture.height),
            to: texture, destinationOffset: .init(layer: 0, level: 0, x: 0, y: 0, z: 0),
            size: .init(width: texture.width, height: texture.height, depth: 1))
        copy.endEncoding()
    }

    private func complete(_ commands: CommandBuffer) {
        let done = expectation(description: "Path receiving GPU completion")
        commands.addCompletedHandler { _ in done.fulfill() }
        XCTAssertNoThrow(try commands.commit())
        wait(for: [done], timeout: 15)
    }
}
