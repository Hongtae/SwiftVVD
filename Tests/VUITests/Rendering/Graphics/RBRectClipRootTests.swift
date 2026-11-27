import Foundation
import XCTest
import VVD
@testable import VUI

final class RBRectClipRootTests: XCTestCase {
    private struct Reference: Decodable {
        let scene: Int
        let rgba: [UInt8]
        let scissor: [Int]
    }

    private func references() throws -> [Reference] {
        let output = OutputStream.toMemory()
        let input = InputStream(data: try XCTUnwrap(Data(base64Encoded: records)))
        guard case .success = decompress(input: input, output: output, algorithm: .zstd) else {
            throw NSError(domain: "Fixture", code: 1)
        }
        return try JSONDecoder().decode([Reference].self,
            from: XCTUnwrap(output.property(forKey: .dataWrittenToMemoryStreamKey) as? Data))
    }

    private func source() throws -> RBMovedDisplayListContents {
        let viewport = CGRect(x: 0, y: 0, width: 32, height: 32)
        let list = RBDisplayList(viewport: viewport)
        var context = GraphicsContext(recording: list, environment: .init(),
            inputs: .init(sceneResources: SceneResources(), viewport: viewport,
                          contentScaleFactor: 1, resourceCommandQueue: nil))
        let hard = FillStyle(antialiased: false)
        context.clip(to: Path(viewport), style: hard)
        context.clip(to: Path(CGRect(x: 5.75, y: 1.25, width: 8.5, height: 9.5)), style: hard)
        context.clip(to: Path(CGRect(x: 3.25, y: 3.75, width: 10.25, height: 10.5)), style: hard)
        context.fill(Path(ellipseIn: CGRect(x: 1.25, y: 2.5, width: 12.5, height: 10.25)),
                     with: .color(.sRGB, red: 0, green: 0, blue: 1, opacity: 0.625))
        return list.moveContents()
    }

    private func receiving(_ scene: Int, split: Bool) -> (VUI.CGAffineTransform, VUI.CGAffineTransform) {
        let matrix: VUI.CGAffineTransform
        switch scene % 8 {
        case 1: matrix = .init(translationX: 3.25, y: 2.5)
        case 3: matrix = .init(translationX: 4, y: 5)
        case 4: matrix = .init(scaleX: 2, y: 2)
        case 5: matrix = .init(a: 2, b: 0, c: 0, d: 2, tx: 6.5, ty: 5)
        case 6, 7: matrix = .init(a: 1.5, b: 0, c: 0, d: 1.5, tx: 5.875, ty: 6.125)
        default: matrix = .identity
        }
        if !split { return (matrix, .identity) }
        switch scene % 8 {
        case 5: return (.init(translationX: 3.25, y: 2.5), .init(scaleX: 2, y: 2))
        case 6, 7:
            return (.init(translationX: 1.25, y: 0.75),
                    .init(a: 1.5, b: 0, c: 0, d: 1.5, tx: 4, ty: 5))
        default: return (.identity, matrix)
        }
    }

    private func complete(_ commands: CommandBuffer) {
        let done = expectation(description: "clipped root completion after CPU scope")
        commands.addCompletedHandler { _ in done.fulfill() }
        XCTAssertNoThrow(try commands.commit())
        wait(for: [done], timeout: 10)
    }

    private func rgba(_ texture: Texture, device: GraphicsDeviceContext) throws -> [UInt8] {
        if texture.pixelFormat == .rgba16Float {
            return try readGraphicsRGBA8(texture, device: device, clampsRGBToAlpha: false)
        }
        let staging = try XCTUnwrap(device.makeCPUAccessible(texture: texture))
        let data = try XCTUnwrap(staging.contents())
        var bytes = Array(UnsafeRawBufferPointer(start: data, count: 32 * 32 * 4))
        if texture.pixelFormat != .rgba8Unorm {
            for index in stride(from: 0, to: bytes.count, by: 4) { bytes.swapAt(index, index + 2) }
        }
        return bytes
    }

    @MainActor
    func testCompleteRectangularRootReceivingAndPixelOutput() async throws {
        let refs = try references()
        XCTAssertEqual(refs.count, 64)
        try await withGraphicsTestDeviceContext { device in
            let queue = try XCTUnwrap(device.renderQueue())
            let owner = try source()
            defer { withExtendedLifetime(owner) {} }
            let layer = try XCTUnwrap(owner.rootLayer)
            let original = try XCTUnwrap(layer.firstItem as?
                RBDisplayList.GenericItem<RBCoverage.Primitive, RBFill.Color>)
            let originalClip = original.clip
            let originalTransform = original.transform
            let originalBounds = original.bounds
            for reference in refs {
                let scene = reference.scene
                let partial = [2, 3, 6, 7].contains(scene % 8)
                let input = partial ? CGRect(x: 4, y: 5, width: 24, height: 20)
                                    : CGRect(x: 0, y: 0, width: 32, height: 32)
                let destination: SIMD2<Int32> = scene % 8 == 7 ? SIMD2(1, 2)
                    : partial ? SIMD2(4, 5) : .zero
                let formats: [PixelFormat] = [.bgra8Unorm, .rgba8Unorm, .rgba16Float, .bgra8Unorm_srgb]
                let format = formats[(scene / 8) % 4]
                var paired: [UInt8]?
                for split in [false, true] {
                    let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(queue.makeCommandBuffer()))
                    let targets = try XCTUnwrap(RenderTargetSet(device: queue.device, width: 32, height: 32,
                                                              colorFormat: format))
                    let context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                        viewport: CGRect(x: 0, y: 0, width: 32, height: 32), contentOffset: .zero,
                        contentScaleFactor: 1, renderTargets: targets, commandBuffer: commands))
                    context.clear(with: .red)
                    context.finish()
                    let count = commands.descriptors.count
                    let basis = receiving(scene, split: split)
                    let params = RBRenderParams(frame: context.drawingBackend.renderFrame, commandBuffer: commands,
                        deviceResources: context.deviceResources, uploadBufferArena: context.uploadBufferArena,
                        format: format, size: SIMD2(32, 32))
                    let result = RBDisplayList.render(.init(layer: layer,
                        options: .init(transform: basis.0, pixels: basis.1, opacity: 1, viewport: input),
                        bounds: RBBounds(RBRect(input)), origin: destination, initialState: .clear),
                        params: params, textureFactory: { targets.backdrop })
                    XCTAssertEqual(result, .rendered, "scene=\(scene), split=\(split)")
                    XCTAssertEqual(commands.descriptors.count - count, 1)
                    let scissors = try XCTUnwrap(commands.encoders.last).drawScissors
                    XCTAssertEqual(scissors.count, partial ? 2 : 1)
                    if let scissor = scissors.last {
                        XCTAssertEqual([scissor.x, scissor.y, scissor.width, scissor.height], reference.scissor)
                    }
                    XCTAssertTrue(original.clip === originalClip)
                    XCTAssertEqual(original.transform, originalTransform)
                    XCTAssertEqual(original.bounds, originalBounds)
                    XCTAssertTrue(layer.firstItem === original && layer.lastItem === original)
                    complete(commands)
                    let bytes = try rgba(targets.backdrop, device: device)
                    var expected = reference.rgba
                    var outsidePreserved = true
                    for y in 0..<32 {
                        for x in 0..<32 where !(Int(destination.x)..<(Int(destination.x) + Int(input.width))).contains(x)
                            || !(Int(destination.y)..<(Int(destination.y) + Int(input.height))).contains(y) {
                            let offset = (y * 32 + x) * 4
                            outsidePreserved = outsidePreserved &&
                                Array(bytes[offset..<(offset + 4)]) == [255, 0, 0, 255]
                            expected.replaceSubrange(offset..<(offset + 4), with: [255, 0, 0, 255])
                        }
                    }
                    XCTAssertTrue(outsidePreserved, "Outside assigned Root must remain byte-exact")
                    let maximum = zip(bytes, expected).map { abs(Int($0) - Int($1)) }.max() ?? 0
                    XCTAssertLessThanOrEqual(maximum, 1, "scene=\(scene), split=\(split), format=\(format)")
                    if let paired { XCTAssertEqual(bytes, paired, "Logical/pixel receiving must agree") }
                    paired = bytes
                    if let output = ProcessInfo.processInfo.environment["VUI_RECT_CLIP_ROOT_CAPTURE"] {
                        try FileManager.default.createDirectory(atPath: output, withIntermediateDirectories: true)
                        try Data(bytes).write(to: URL(fileURLWithPath: output)
                            .appendingPathComponent("root-\(scene)-\(split).rgba"))
                    }
                }
            }
        }
    }

    func testIntegerIntersectionKeepsEmptyOperandsAndResetsDisjointResults() {
        let empty = RBBounds(origin: SIMD2(7, 9), size: SIMD2(0, 3))
        let region = RBBounds(origin: SIMD2(4, 5), size: SIMD2(24, 20))
        var first = empty
        first.intersect(region)
        XCTAssertEqual(first.origin, empty.origin)
        XCTAssertEqual(first.size, empty.size)
        first = region
        first.intersect(empty)
        XCTAssertEqual(first.origin, empty.origin)
        XCTAssertEqual(first.size, empty.size)
        first = region
        first.intersect(.init(origin: SIMD2(28, 5), size: SIMD2(3, 20)))
        XCTAssertEqual(first.origin, .zero)
        XCTAssertEqual(first.size, .zero)
        first = region
        first.intersect(.init(origin: SIMD2(5, 3), size: SIMD2(9, 8)))
        XCTAssertEqual(first.origin, SIMD2(5, 5))
        XCTAssertEqual(first.size, SIMD2(9, 6))
    }

    private let records = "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"
}
