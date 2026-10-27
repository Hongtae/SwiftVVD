import Foundation
import VVD
import XCTest
@testable import VUI

final class GraphicsContextImagePreparedLevelsTests: XCTestCase {
    private final class Provider: AnyImageProviderBox, @unchecked Sendable {
        let image: GraphicsImage
        init(_ image: GraphicsImage) { self.image = image }
        override func resolveImage(in context: GraphicsContext) -> VUI.Image.Resolved {
            VUI.Image.Resolved(image: image, decorative: true)
        }
    }

    @MainActor
    func testSuppliedGPUPreparedLevelsDirect() async throws {
        try await checkPreparedLevels(recorded: false)
    }

    @MainActor
    func testSuppliedGPUPreparedLevelsRecorded() async throws {
        try await checkPreparedLevels(recorded: true)
    }

    @MainActor
    func testPreparedLevelFrameOwnersSurviveCachePruning() async throws {
        final class WeakTexture {
            weak var resource: RBTexture?
            init(_ resource: RBTexture) { self.resource = resource }
        }
        try await withGraphicsTestDeviceContext { device in
            let queue = try XCTUnwrap(device.renderQueue())
            let source = try makeSource(width: 64, height: 64, queue: queue, device: device)
            var graphics = GraphicsImage(texture: source, scale: 1)
            graphics.interpolation = .high
            let image = VUI.Image(provider: Provider(graphics))
            let commands = try XCTUnwrap(queue.makeCommandBuffer())
            let size = CGSize(width: 256, height: 256)
            var environment = EnvironmentValues()
            environment.disableMSAA = true
            var context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(),
                environment: environment, viewport: CGRect(origin: .zero, size: size),
                contentOffset: .zero, contentScaleFactor: 1, resolution: size,
                commandBuffer: commands))
            context.clear(with: .clear)
            for (slot, scale) in [0.125, 0.25, 0.5, 1].enumerated() {
                context.draw(image, in: CGRect(x: Double(slot * 64), y: 4,
                    width: 64 * scale, height: 64 * scale))
            }
            _ = context.backdrop
            let completed = expectation(description: "Prepared level owners")
            commands.addCompletedHandler { _ in completed.fulfill() }
            XCTAssertNoThrow(try commands.commit())
            wait(for: [completed], timeout: 10)
            let frame = context.drawingBackend.renderFrame
            let owner = context.drawingBackend.device
            try owner.withQueueContext {
                let table = frame.textureSnapshot
                let state = RBRenderQueue.EncoderState(device: owner, textures: table)
                let resources = (1..<table.count).compactMap { state.texture(at: UInt32($0)) }
                    .filter { $0.texture.pixelFormat == .bgra8Unorm }
                XCTAssertEqual(resources.map { $0.texture.width }.sorted(), [16, 32, 64],
                    "The Frame must register separate selected levels and the retained original")
                XCTAssertTrue(resources.allSatisfy { $0.texture.width == $0.texture.height })
                XCTAssertEqual(resources.filter { $0.texture === source }.count, 1)
                let observed = resources.map(WeakTexture.init)
                let cache = try XCTUnwrap(owner.textureCache(source, create: false))
                var next = UInt32.max
                XCTAssertTrue(cache.prune(completed: frame.frameID, recent: frame.age,
                                         expired: frame.age, nextCollection: &next))
                // The list above is scoped independently so it cannot supply
                // the ownership being checked after cache retirement.
                withExtendedLifetime(resources) {}
                return observed
            }.forEach {
                XCTAssertNotNil($0.resource)
                XCTAssertGreaterThan($0.resource?.ownerCount ?? 0, 0,
                    "A submitted Frame retains each registered prepared level")
            }
            XCTAssertFalse(frame.hasInvalidResults)
            withExtendedLifetime((context, source)) {}
        }
    }

    @MainActor
    private func checkPreparedLevels(recorded: Bool) async throws {
        try await withGraphicsTestDeviceContext { device in
            let queue = try XCTUnwrap(device.renderQueue())
            let dimensions = [(16, 16), (17, 17), (32, 32), (33, 33),
                              (34, 34), (64, 64), (64, 32)]
            let modes: [(String, VUI.Image.Interpolation)] = [
                ("none", .none), ("low", .low), ("medium", .medium), ("high", .high)]
            let size = CGSize(width: 256, height: 256)
            let references = try GraphicsContextImagePreparedLevelsFixtures.decode()
            let output = ProcessInfo.processInfo.environment["VUI_IMAGE_PREPARED_LEVELS_CAPTURE_DIRECTORY"]
            let preparedOutput = ProcessInfo.processInfo.environment["VUI_IMAGE_PREPARED_TEXTURES_CAPTURE_DIRECTORY"]
            var ordinal = 0
            var retainedDeviceResources: AnyObject?

            for (width, height) in dimensions {
                // Keep each source identity alive through both authored histories.
                var sources: [Texture] = []
                for warm in [false, true] {
                    let shared = warm ? try makeSource(width: width, height: height,
                                                       queue: queue, device: device) : nil
                    if let shared { sources.append(shared) }
                    for (mode, interpolation) in modes {
                        let source = try shared ?? makeSource(width: width, height: height,
                                                              queue: queue, device: device)
                        if !warm { sources.append(source) }
                        // Supply the existing internal interpolation input without
                        // requiring an Image modifier at the public boundary.
                        var graphics = GraphicsImage(texture: source, scale: 1)
                        graphics.interpolation = interpolation
                        let image = VUI.Image(provider: Provider(graphics))
                        for reverse in [false, true] {
                            let scales: [Double] = reverse ? [1, 0.5, 0.25, 0.125] : [0.125, 0.25, 0.5, 1]
                            let commands = try XCTUnwrap(queue.makeCommandBuffer())
                            var environment = EnvironmentValues()
                            environment.disableMSAA = true
                            var context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(),
                                environment: environment, viewport: CGRect(origin: .zero, size: size),
                                contentOffset: .zero, contentScaleFactor: 1, resolution: size,
                                commandBuffer: commands))
                            retainedDeviceResources = context.deviceResources
                            context.clear(with: .clear)
                            func draw(_ context: inout GraphicsContext) {
                                for (slot, scale) in scales.enumerated() {
                                    context.draw(image, in: CGRect(x: Double(slot * 64), y: 4,
                                        width: Double(width) * scale, height: Double(height) * scale))
                                }
                            }
                            if recorded {
                                var recorder = context.recordingContext(size: size)
                                draw(&recorder)
                                recorder.recording!.moveContents().draw(in: context)
                            } else {
                                draw(&context)
                            }
                            // Submit pending drawing before recording readbacks.
                            // Completion can make cached storage volatile; an
                            // observer must not begin a new copy afterward.
                            context.finish()
                            var preparedReadbacks: [(dimensions: String, buffer: GPUBuffer,
                                                     width: Int, height: Int, stride: Int)] = []
                            if preparedOutput != nil {
                                let frame = context.drawingBackend.renderFrame
                                let resources = frame.device.withQueueContext {
                                    let state = RBRenderQueue.EncoderState(device: frame.device,
                                                                          textures: frame.textureSnapshot)
                                    return (1..<frame.textureSnapshot.count).compactMap {
                                        state.texture(at: UInt32($0))
                                    }.filter { $0.texture.pixelFormat == .bgra8Unorm }
                                }
                                var sizes = Set<String>()
                                for resource in resources {
                                    let texture = resource.texture
                                    let dimensions = "\(texture.width)x\(texture.height)"
                                    XCTAssertTrue(sizes.insert(dimensions).inserted)
                                    let stride = (texture.width * 4 + 255) & ~255
                                    let buffer = try XCTUnwrap(device.device.makeBuffer(length: stride * texture.height,
                                        storageMode: .shared, cpuCacheMode: .defaultCache))
                                    try XCTUnwrap(buffer.contents()).initializeMemory(as: UInt8.self,
                                        repeating: 0, count: buffer.length)
                                    buffer.flush()
                                    let encoder = try XCTUnwrap(commands.makeCopyCommandEncoder())
                                    encoder.copy(from: texture,
                                        sourceOffset: TextureOrigin(layer: 0, level: 0, x: 0, y: 0, z: 0),
                                        to: buffer, destinationOffset: BufferImageOrigin(offset: 0,
                                            imageWidth: stride / 4, imageHeight: texture.height),
                                        size: TextureSize(width: texture.width, height: texture.height, depth: 1))
                                    encoder.endEncoding()
                                    preparedReadbacks.append((dimensions, buffer, texture.width, texture.height, stride))
                                }
                            }
                            let completed = expectation(description: "Prepared image \(ordinal)")
                            commands.addCompletedHandler { _ in completed.fulfill() }
                            XCTAssertNoThrow(try commands.commit())
                            wait(for: [completed], timeout: 10)
                            let pixels = try readGraphicsRGBA8(context.backdrop, device: device)
                            if let preparedOutput {
                                for readback in preparedReadbacks {
                                    let bytes = UnsafeRawBufferPointer(start: try XCTUnwrap(readback.buffer.contents()),
                                                                      count: readback.buffer.length)
                                    var packed = Data()
                                    for y in 0..<readback.height {
                                        let start = y * readback.stride
                                        packed.append(contentsOf: bytes[start..<(start + readback.width * 4)])
                                        XCTAssertTrue(bytes[(start + readback.width * 4)..<(start + readback.stride)]
                                            .allSatisfy { $0 == 0 }, "Prepared readback padding must remain zero")
                                    }
                                    try packed.write(to: URL(fileURLWithPath: preparedOutput).appendingPathComponent(
                                        "frame-\(ordinal)-\(recorded)-\(readback.dimensions).bgra"))
                                }
                            }
                            let reference = references[GraphicsContextImagePreparedLevelsFixtures.indices[ordinal]]
                            XCTAssertEqual(pixels.count, reference.count)
                            let maximum = zip(pixels, reference).reduce(0) { max($0, abs(Int($1.0) - Int($1.1))) }
                            XCTAssertLessThanOrEqual(maximum, 2,
                                "frame \(ordinal), \(width)x\(height), warm \(warm), \(mode), reverse \(reverse), recorded \(recorded)")
                            if let output {
                                try Data(pixels).write(to: URL(fileURLWithPath: output)
                                    .appendingPathComponent("frame-\(ordinal)-\(recorded).rgba"))
                            }
                            ordinal += 1
                        }
                    }
                }
                XCTAssertEqual(sources.count, 5)
                withExtendedLifetime(sources) {}
            }
            XCTAssertEqual(ordinal, 112)
            withExtendedLifetime(retainedDeviceResources) {}
        }
    }

    private func makeSource(width: Int, height: Int, queue: CommandQueue,
                            device: GraphicsDeviceContext) throws -> Texture {
        let rowStride = (width * 4 + 255) & ~255
        var bytes = [UInt8](repeating: 0, count: rowStride * height)
        var packed: [UInt8] = []
        for y in 0..<height {
            for x in 0..<width {
                let pixel = [UInt8((71 * x + 7 * y + 43) % 256),
                             UInt8((11 * x + 53 * y + 29) % 256),
                             UInt8((37 * x + 17 * y + 13) % 256), 255]
                bytes.replaceSubrange((y * rowStride + x * 4)..<(y * rowStride + x * 4 + 4), with: pixel)
                packed += pixel
            }
        }
        let texture = try XCTUnwrap(device.device.makeTexture(descriptor: TextureDescriptor(
            textureType: .type2D, pixelFormat: .bgra8Unorm, width: width, height: height,
            usage: [.sampled, .copySource, .copyDestination])))
        let buffer = try XCTUnwrap(device.device.makeBuffer(length: bytes.count,
            storageMode: .shared, cpuCacheMode: .writeCombined))
        let contents = try XCTUnwrap(buffer.contents())
        bytes.withUnsafeBytes { contents.copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
        buffer.flush()
        let commands = try XCTUnwrap(queue.makeCommandBuffer())
        let encoder = try XCTUnwrap(commands.makeCopyCommandEncoder())
        encoder.copy(from: buffer,
                     sourceOffset: BufferImageOrigin(offset: 0, imageWidth: rowStride / 4, imageHeight: height),
                     to: texture,
                     destinationOffset: TextureOrigin(layer: 0, level: 0, x: 0, y: 0, z: 0),
                     size: TextureSize(width: width, height: height, depth: 1))
        encoder.endEncoding()
        let completed = expectation(description: "Supplied image upload")
        commands.addCompletedHandler { _ in completed.fulfill() }
        XCTAssertNoThrow(try commands.commit())
        wait(for: [completed], timeout: 10)
        let readback = try XCTUnwrap(device.makeCPUAccessible(texture: texture))
        let mapped = try XCTUnwrap(readback.contents())
        XCTAssertEqual(Array(UnsafeRawBufferPointer(start: mapped, count: packed.count)), packed)
        withExtendedLifetime(buffer) {}
        return texture
    }
}
