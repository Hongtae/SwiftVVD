import Foundation
import VVD
import XCTest
@testable import VUI

final class RBCustomCommandOperandsTests: XCTestCase {
    private var retainedResources: RenderDeviceResources?
    override func tearDownWithError() throws { retainedResources = nil }

    private func arguments(_ input: Int, image: Texture, warm: Bool = false) -> [Shader.Argument] {
        [.float2(warm ? 0.25 : 0.125, 0.5), .float3(0.25, 0.5, 0.75),
         .color(Color(.sRGB, white: 1, opacity: 0.5)), .boundingRect,
         .floatArray((0..<[0, 1, 3, 5][input]).map { Float($0 + 1) / 8 }),
         .data(Data((0..<[0, 3, 17, 1][input]).map { UInt8($0 + 9) })),
         .colorArray((0..<[0, 1, 2, 3][input]).map { _ in Color(.sRGB, white: 1, opacity: 0.5) }),
         .image(Image(decorative: image, scale: 1))]
    }

    func testMixedArgumentsReachThePathGPU() throws {
        let device = try makeGraphicsTestDeviceContext()
        let url = try XCTUnwrap(Bundle.module.url(forResource: "argument_storage", withExtension: "spv"))
        let module = try XCTUnwrap(VVD.SPIRVModule(data: Data(contentsOf: url)))
        XCTAssertTrue(module.validate())
        let library = ShaderLibrary(data: try Data(contentsOf: url))
        let image = try XCTUnwrap(device.device.makeTexture(descriptor: .init(textureType: .type2D,
            pixelFormat: .rgba8Unorm, width: 1, height: 1, usage: [.sampled, .copyDestination])))
        let upload = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
        try write([32, 64, 128, 255], to: image, commands: upload, device: device)
        complete(upload)
        let urlReference = try XCTUnwrap(Bundle.module.url(forResource: "argument_storage", withExtension: "zst"))
        let output = OutputStream.toMemory()
        guard case .success = decompress(input: InputStream(url: urlReference)!, output: output, algorithm: .zstd) else {
            return XCTFail("Unable to decode complete image fixtures")
        }
        let reference = try XCTUnwrap(output.property(forKey: .dataWrittenToMemoryStreamKey) as? Data)
        var offset = 0
        for scene in 0..<12 {
            let shader = Shader(function: ShaderFunction(library: library,
                name: (4..<8).contains(scene) ? "missing_storage" : "argument_storage"),
                arguments: arguments(scene % 4, image: image, warm: scene >= 8))
            let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
            let size = CGSize(width: 144, height: 144)
            let context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                viewport: CGRect(origin: .zero, size: size), contentOffset: .zero,
                contentScaleFactor: 6, resolution: size, commandBuffer: commands))
            retainedResources = context.deviceResources
            context.clear(with: .clear)
            var recorder = context.recordingContext(size: CGSize(width: 24, height: 24))
            recorder.fill(Self.path(), with: .shader(shader))
            let contents = recorder.recording!.moveContents()
            contents.draw(in: context)
            context.finish()
            complete(commands)
            let pixels = try readGraphicsRGBA8(context.backdrop, device: device, clampsRGBToAlpha: false)
            let count = reference.withUnsafeBytes { Int($0.loadUnaligned(fromByteOffset: offset, as: UInt32.self).littleEndian) }
            offset += 4
            let expected = reference.subdata(in: offset..<(offset + count))
            offset += count
            XCTAssertEqual(pixels.count, expected.count)
            XCTAssertLessThanOrEqual(zip(pixels, expected).map { abs(Int($0) - Int($1)) }.max() ?? 0, 2, "scene \(scene)")
            if let folder = ProcessInfo.processInfo.environment["VUI_CUSTOM_ARGUMENT_STORAGE_CAPTURE_DIRECTORY"] {
                let directory = URL(fileURLWithPath: folder)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try Data(pixels).write(to: directory.appendingPathComponent("\(scene).rgba"))
            }
            withExtendedLifetime(contents) {}
        }
        XCTAssertEqual(offset, reference.count)
        withExtendedLifetime(library) {}
    }

    func testMissingPathPublishesRegionsAndResetsOnlyCustomSlots() throws {
        let device = try makeGraphicsTestDeviceContext()
        let library = try ShaderLibrary(url: XCTUnwrap(Bundle.module.url(forResource: "argument_storage", withExtension: "spv")))
        let image = try XCTUnwrap(device.device.makeTexture(descriptor: .init(textureType: .type2D,
            pixelFormat: .rgba8Unorm, width: 1, height: 1, usage: [.sampled, .copyDestination])))
        for input in 0..<4 {
            let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(device.renderQueue()?.makeCommandBuffer()))
            commands.captureVertices = true
            let size = CGSize(width: 24, height: 24)
            let context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                viewport: CGRect(origin: .zero, size: size), contentOffset: .zero,
                contentScaleFactor: 1, resolution: size, commandBuffer: commands))
            retainedResources = context.deviceResources
            let frame = context.drawingBackend.renderFrame
            let pass = try XCTUnwrap(RBRenderPass(frame: frame, commandBuffer: commands,
                backdrop: context.backdrop, viewport: context.viewport, deviceResources: context.deviceResources,
                uploadBufferArena: context.uploadBufferArena, initialState: .clear, extraAttachments: [.coverage, .stencil]))
            let shader = Shader(function: ShaderFunction(library: library, name: "missing_storage"),
                arguments: arguments(input, image: image)).makeRBShader(in: EnvironmentValues())
            let custom = RBFill.Custom(closure: shader.closure, bounds: RBRect(CGRect.zero))
            let images = context.drawingBackend.prepareCustomImages(shader.closure)
            let result = frame.recordCustomShader(.init(
                target: .task(pass),
                deviceResources: context.deviceResources,
                uploadBufferArena: context.uploadBufferArena,
                paint: .init(
                    closure: shader.closure,
                    dithersColor: false,
                    usage: .shapeStyle,
                    preparedImages: images,
                    customFill: custom),
                geometry: .init(
                    boundingRect: context.viewport,
                    vertices: [],
                    primitiveIndexDraws: frame.device.primitiveIndexDraws(hasInnerMesh: false),
                    pathGlobals: Data(count: 64)),
                accumulatorCoverage: .nonZero,
                taskStencil: .pathReset,
                sourceTexture: nil,
                stencil: .ignore,
                blendState: pass.colorBlend))
            guard case .queued = result else { return XCTFail("Missing entry must remain queued") }
            let operation = try XCTUnwrap(pass.queue?.operations.first)
            XCTAssertEqual(operation.state.x, 65622)
            XCTAssertEqual(operation.state.y >> 16, 2)
            let index = operation.state.y & 0x3fff
            XCTAssertNotEqual(index, 0)
            XCTAssertEqual(frame.functionSnapshot[Int(index)]?.takeUnretainedValue().info.name, "missing_storage")
            XCTAssertEqual(operation.buffers.count, 4)
            XCTAssertEqual(operation.buffers.map(\.length), [136, 0, 0, [0, 40, 64, 72][input]])
            XCTAssertEqual(Array(operation.bufferIDs[1...2]), [0, 0])
            XCTAssertNotEqual(operation.buffers[3].identifier, 0)
            func bytes(_ slot: Int) throws -> Data {
                let operand = operation.buffers[slot]
                let resource = try XCTUnwrap(frame.bufferSnapshot[Int(operand.identifier)]?.takeUnretainedValue())
                return Data(bytes: resource.contents.advanced(by: operand.offset), count: operand.length)
            }
            let globals = try bytes(0)
            let pointers = try bytes(3)
            let offsets = [[0, 0, 0], [0, 16, 32], [0, 16, 48], [0, 32, 48]][input]
            let counts = [[0, 1, 3, 5][input], [0, 3, 17, 1][input], [0, 1, 2, 3][input]]
            for i in 0..<3 {
                XCTAssertEqual(globals.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 112 + i * 8, as: UInt32.self) }, UInt32(offsets[i]))
                XCTAssertEqual(globals.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 116 + i * 8, as: UInt32.self) }, UInt32(counts[i]))
            }
            XCTAssertEqual(pointers.subdata(in: offsets[1]..<(offsets[1] + counts[1])), Data((0..<counts[1]).map { UInt8($0 + 9) }))
            XCTAssertEqual(pass.bufferBindings[0].identifier, operation.buffers[0].identifier)
            XCTAssertEqual(pass.bufferBindings[3].identifier, 0)
            XCTAssertTrue((0..<3).allSatisfy { pass.textureBindings[$0].identifier == 0 })
            XCTAssertEqual(operation.textures.count, 1)
            pass.finish()
            complete(commands)
            XCTAssertTrue(commands.encoders.allSatisfy { $0.indexDraws.isEmpty })
            withExtendedLifetime(shader) {}
        }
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
