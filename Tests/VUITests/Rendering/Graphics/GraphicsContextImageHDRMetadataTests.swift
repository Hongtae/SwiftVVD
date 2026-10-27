import Foundation
import Synchronization
import XCTest
@testable import VVD
@testable import VUI

final class GraphicsContextImageHDRMetadataTests: XCTestCase {
    private struct Reference: Decodable {
        let kind: Int
        let offset: Int
        let length: Int
        let bits: Int
    }

    @MainActor
    func testPublicHDRPaintAndBitmapMetadataSurviveCopies() async throws {
        let (bundle, folder) = try sourceBundle()
        defer { try? FileManager.default.removeItem(at: folder) }
        let viewport = CGRect(x: 0, y: 0, width: 24, height: 20)
        for bitmap in [false, true] {
            let list = RBDisplayList(viewport: viewport)
            list.builder.setProfile(.init(rawValue: 1))
            let context = GraphicsContext(recording: list, environment: .init(),
                inputs: .init(sceneResources: SceneResources(), viewport: viewport,
                              contentScaleFactor: 1, resourceCommandQueue: nil))
            if bitmap {
                context.draw(VUI.Image("source.png", bundle: bundle),
                             in: CGRect(x: 4, y: 4, width: 16, height: 12))
            } else {
                context.fill(Path(CGRect(x: 4, y: 4, width: 16, height: 12)),
                    with: .color(Self.hdrColor), style: .init(antialiased: false))
            }
            let contents = list.moveContents()
            let root = try XCTUnwrap(contents.rootLayer)
            let expected = RBColorInfo(headroom: bitmap ? 1 : 4, flags: bitmap ? 1 : 0)
            XCTAssertEqual(root.colorInfo, expected)
            let builder = RBDisplayList.Builder()
            builder.setProfile(.init(rawValue: 2))
            let copy = root.copy(using: builder)
            XCTAssertEqual(copy.colorInfo, expected)
            XCTAssertFalse(copy.firstItem === root.firstItem)
            XCTAssertEqual(root.colorInfo, expected)
            withExtendedLifetime((contents, builder)) {}
        }
    }

    @MainActor
    func testGeneratedImageHeadersAndBackingKeepNativeMetadata() async throws {
        try await withGraphicsTestDeviceContext { device in
            let queue = try XCTUnwrap(device.renderQueue())
            let renderDevice = RBDevice(device: queue.device)
            let commands = try XCTUnwrap(queue.makeCommandBuffer())
            let frame = RBRenderFrame(device: renderDevice.rbDevice, commandBuffer: commands)
            let size = CGSize(width: 24, height: 20)
            let parent = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                viewport: CGRect(origin: .zero, size: size), contentOffset: .zero,
                contentScaleFactor: 1, resolution: size, commandBuffer: commands, renderFrame: frame))
            parent.clear(with: .clear)
            let (bundle, folder) = try self.sourceBundle()
            defer { try? FileManager.default.removeItem(at: folder) }
            let refs = try JSONDecoder().decode([Reference].self, from: Data(contentsOf:
                XCTUnwrap(Bundle.module.url(forResource: "image_hdr_metadata", withExtension: "json"))))
            let compressed = try Data(contentsOf: XCTUnwrap(Bundle.module.url(
                forResource: "image_hdr_metadata", withExtension: "zst")))
            let stream = OutputStream.toMemory()
            guard case .success = decompress(input: InputStream(data: compressed), output: stream, algorithm: .zstd) else {
                return XCTFail("Invalid complete metadata image reference")
            }
            let bank = try XCTUnwrap(stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data)
            XCTAssertEqual(bank.count, 11520)
            let library = ShaderLibrary(data: try Data(contentsOf: XCTUnwrap(Bundle.module.url(
                forResource: "metadata_image", withExtension: "spv"))))
            var retained: [VUI.Image] = []
            for reference in refs {
                let kind = reference.kind
                let hdr = VUI.Image(size: size) { context in
                    context.fill(Path(CGRect(x: 4, y: 4, width: 16, height: 12)),
                        with: .color(Self.hdrColor), style: .init(antialiased: false))
                }
                retained.append(hdr)
                let image: VUI.Image
                switch kind {
                case 1:
                    image = hdr
                case 2:
                    image = VUI.Image(size: size) { context in
                        context.draw(VUI.Image("source.png", bundle: bundle),
                                     in: CGRect(x: 4, y: 4, width: 16, height: 12))
                    }
                case 3:
                    image = VUI.Image(size: size) { context in
                        context.fill(Path(CGRect(x: 4, y: 4, width: 16, height: 12)),
                            with: .shader(VUI.Shader(function: ShaderFunction(library: library, name: "metadata_image"),
                                                    arguments: [.image(hdr)])), style: .init(antialiased: false))
                        XCTAssertEqual(context.recording?.builder.contents?.rootLayer.colorInfo, RBColorInfo())
                    }
                default:
                    image = VUI.Image(size: size) { context in
                        context.fill(Path(CGRect(x: 4, y: 4, width: 16, height: 12)),
                            with: .color(VUI.Color(VUI.Color.Resolved(colorSpace: .sRGBLinear,
                                red: 0.25, green: 0.125, blue: 0.125, opacity: 0.5))),
                            style: .init(antialiased: false))
                    }
                }
                retained.append(image)
                let resolved = parent.resolve(image)
                let paint = RBFill.Image(image: resolved.resolved, transform: .identity,
                    tint: SIMD4(repeating: 1), usesImageAlpha: false)
                XCTAssertEqual(paint.colorInfo, RBColorInfo(headroom: kind == 1 ? 4 : 1, flags: 0))
                guard case let .texture(source)? = resolved.resolved.contents else {
                    return XCTFail("Generated image lost its source header")
                }
                let texture = try XCTUnwrap(source.texture)
                XCTAssertEqual(texture.pixelFormat, reference.bits == 16 ? .rgba16Float : .rgba8Unorm)
                let raw = try self.read(texture, queue: queue)
                let bytesPerPixel = texture.pixelFormat.bytesPerPixel
                XCTAssertTrue(texture.pixelFormat == .rgba8Unorm || texture.pixelFormat == .rgba16Float)
                let expected = bank.subdata(in: reference.offset..<(reference.offset + reference.length))
                var maximum: Float = 0
                var rgba = Data(count: raw.count)
                for y in 0..<20 {
                    for x in 0..<24 {
                        for channel in 0..<4 {
                            let i = (y * 24 + x) * 4 + channel
                            let actual: Float
                            if texture.pixelFormat == .rgba16Float {
                                let offset = y * 256 + x * 8 + channel * 2
                                actual = Float(Float16(bitPattern: UInt16(raw[offset]) | UInt16(raw[offset+1]) << 8))
                            } else {
                                actual = Float(raw[y * 256 + x * 4 + channel]) / 255
                            }
                            let original = reference.bits == 16
                                ? Float(Float16(bitPattern: UInt16(expected[i*2]) | UInt16(expected[i*2+1]) << 8))
                                : Float(expected[i]) / 255
                            maximum = max(maximum, abs(actual-original))
                            rgba[y * 256 + x * 4 + channel] = UInt8((min(max(actual, 0), 1) * 255).rounded())
                        }
                    }
                    XCTAssertEqual(raw.subdata(in: (y * 256 + 24 * bytesPerPixel)..<((y+1) * 256)),
                                   Data(count: 256-24*bytesPerPixel))
                }
                XCTAssertEqual(raw.subdata(in: 5120..<raw.count), Data(count: raw.count-5120))
                XCTAssertLessThanOrEqual(maximum, Float(2)/255, "kind=\(kind)")
                if let path = ProcessInfo.processInfo.environment["VUI_IMAGE_HDR_CAPTURE_DIRECTORY"] {
                    let folder = URL(fileURLWithPath: path)
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    try raw.write(to: folder.appendingPathComponent("\(kind).raw"))
                    try rgba.write(to: folder.appendingPathComponent("\(kind).rgba"))
                    try JSONSerialization.data(withJSONObject: ["kind": kind,
                        "format": String(describing: texture.pixelFormat), "maximum": maximum,
                        "width": 24, "height": 20, "pitch": 256], options: [.sortedKeys])
                        .write(to: folder.appendingPathComponent("\(kind).json"))
                }
            }
            parent.finish()
            try self.complete(commands)
            withExtendedLifetime(retained) {}
        }
    }

    private static var hdrColor: VUI.Color {
        VUI.Color(VUI.Color.ResolvedHDR(VUI.Color.Resolved(colorSpace: .sRGBLinear,
            red: 0.25, green: 0.125, blue: 0.125, opacity: 0.5), headroom: 4))
    }

    private func sourceBundle() throws -> (Bundle, URL) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("metadata-\(UUID().uuidString).bundle")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let source = try Data(contentsOf: XCTUnwrap(Bundle.module.url(forResource: "image_hdr_source16", withExtension: "png")))
        try source.write(to: folder.appendingPathComponent("source.png"))
        return (try XCTUnwrap(Bundle(url: folder)), folder)
    }

    private func complete(_ commands: CommandBuffer) throws {
        let done = DispatchSemaphore(value: 0)
        let failure = Mutex<CommandBufferError?>(nil)
        commands.addCompletedHandler { _, error in
            failure.withLock { $0 = error }
            done.signal()
        }
        try commands.commit()
        XCTAssertEqual(done.wait(timeout: .now()+15), .success)
        XCTAssertNil(failure.withLock { $0 })
    }

    private func read(_ texture: Texture, queue: CommandQueue) throws -> Data {
        let output = try XCTUnwrap(queue.device.makeBuffer(length: 256*texture.height+4096,
            storageMode: .shared, cpuCacheMode: .defaultCache))
        let pointer = try XCTUnwrap(output.contents())
        pointer.initializeMemory(as: UInt8.self, repeating: 0, count: output.length)
        output.flush()
        let commands = try XCTUnwrap(queue.makeCommandBuffer())
        let copy = try XCTUnwrap(commands.makeCopyCommandEncoder())
        copy.copy(from: texture, sourceOffset: .init(layer: 0, level: 0, x: 0, y: 0, z: 0),
            to: output, destinationOffset: .init(offset: 0, imageWidth: 256/texture.pixelFormat.bytesPerPixel,
                                               imageHeight: texture.height),
            size: .init(width: texture.width, height: texture.height, depth: 1))
        copy.endEncoding()
        try complete(commands)
        return Data(bytes: pointer, count: output.length)
    }
}
