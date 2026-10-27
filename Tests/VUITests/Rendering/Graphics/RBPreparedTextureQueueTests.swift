import Foundation
import Synchronization
import XCTest
@testable import VVD
@testable import VUI
#if os(macOS)
import Metal
#endif

final class RBPreparedTextureQueueTests: XCTestCase {
    private struct HostSignal {
        let semaphore: GPUSemaphore
        let value: () -> UInt64
        let release: () -> Void
    }

    private func signal(_ device: GraphicsDevice) throws -> HostSignal {
#if os(macOS)
        let metal = try XCTUnwrap(device as? MetalGraphicsDevice)
        let event = try XCTUnwrap(metal.device.makeSharedEvent())
        return HostSignal(semaphore: MetalSemaphore(device: metal, event: event),
                          value: { event.signaledValue }, release: { event.signaledValue = 1 })
#else
        let timeline = try XCTUnwrap(device.makeSemaphore() as? VulkanTimelineSemaphore)
        return HostSignal(semaphore: timeline, value: { timeline.value }, release: { timeline.signal(1) })
#endif
    }

    private func wait(_ condition: () -> Bool, seconds: Double = 15) -> Bool {
        let deadline = ContinuousClock.now.advanced(by: .seconds(seconds))
        while !condition(), ContinuousClock.now < deadline {
            Thread.sleep(forTimeInterval: 0.002)
        }
        return condition()
    }

    private func submitAndWait(_ commands: CommandBuffer) throws {
        let result = Mutex((done: false, error: Optional<CommandBufferError>.none))
        commands.addCompletedHandler { _, error in result.withLock { $0 = (true, error) } }
        try commands.commit()
        XCTAssertTrue(wait { result.withLock { $0.done } })
        XCTAssertNil(result.withLock { $0.error })
    }

    private func copy(_ texture: Texture, commands: CommandBuffer, output: GPUBuffer,
                      offset: Int, pitch: Int) throws {
        let encoder = try XCTUnwrap(commands.makeCopyCommandEncoder())
        encoder.copy(from: texture, sourceOffset: .init(layer: 0, level: 0, x: 0, y: 0, z: 0),
                     to: output, destinationOffset: .init(offset: offset,
                         imageWidth: pitch / texture.pixelFormat.bytesPerPixel, imageHeight: texture.height),
                     size: .init(width: texture.width, height: texture.height, depth: 1))
        encoder.endEncoding()
    }

    @MainActor
    private func check(level: Bool) async throws {
        try await withGraphicsTestDeviceContext { context in
            let firstQueue = try XCTUnwrap(context.renderQueue())
            let otherQueue = context.device.makeCommandQueue(flags: .render)
            let dimension = level ? 128 : 16
            let format: PixelFormat = level ? .rgba8Unorm : .rgba16Unorm
            let bytesPerPixel = format.bytesPerPixel
            let inputPitch = (dimension * bytesPerPixel + 255) & ~255
            let outputSize = level ? 64 : 16
            let pitch = 256
            let block = pitch * outputSize
            var input = Data(count: inputPitch * dimension)
            var expected = Data(count: block)
            input.withUnsafeMutableBytes { bytes in
                for y in 0..<dimension {
                    for x in 0..<dimension {
                        if level {
                            let pixel: [UInt8] = [255, 0, 0, 255]
                            pixel.withUnsafeBytes { bytes.baseAddress!.advanced(by: y * inputPitch + x * 4)
                                .copyMemory(from: $0.baseAddress!, byteCount: 4) }
                        } else {
                            let values = [(13*x + 7*y + 11) % 256, (3*x + 17*y + 29) % 256,
                                          (19*x + 5*y + 47) % 256, 255]
                            for (channel, value) in values.enumerated() {
                                bytes.storeBytes(of: UInt16(value * 257),
                                    toByteOffset: y * inputPitch + x * 8 + channel * 2, as: UInt16.self)
                            }
                        }
                    }
                }
            }
            expected.withUnsafeMutableBytes { bytes in
                for y in 0..<outputSize {
                    for x in 0..<outputSize {
                        if level {
                            let pixel: [UInt8] = [255, 0, 0, 255]
                            pixel.withUnsafeBytes { bytes.baseAddress!.advanced(by: y * pitch + x * 4)
                                .copyMemory(from: $0.baseAddress!, byteCount: 4) }
                        } else {
                            let values = [(13*x + 7*y + 11) % 256, (3*x + 17*y + 29) % 256,
                                          (19*x + 5*y + 47) % 256, 255]
                            for (channel, value) in values.enumerated() {
                                let half: Float16 = channel == 3 ? 1 : RBColorTransferTables.shared.transfer(
                                    Float16(Float(value) / 255), linear: true)
                                let stored = UInt16((Double(half) * 65535).rounded(.toNearestOrEven))
                                bytes.storeBytes(of: stored, toByteOffset: y * pitch + x * 8 + channel * 2,
                                                 as: UInt16.self)
                            }
                        }
                    }
                }
            }
            let source = try XCTUnwrap(context.device.makeTexture(descriptor: .init(textureType: .type2D,
                pixelFormat: format, width: dimension, height: dimension,
                usage: [.sampled, .copySource, .copyDestination])))
            let staging = try XCTUnwrap(context.device.makeBuffer(length: input.count, storageMode: .shared,
                                                                 cpuCacheMode: .writeCombined))
            let sourcePointer = try XCTUnwrap(staging.contents())
            input.withUnsafeBytes { sourcePointer.copyMemory(from: $0.baseAddress!, byteCount: input.count) }
            staging.flush()
            let upload = try XCTUnwrap(firstQueue.makeCommandBuffer())
            let encoder = try XCTUnwrap(upload.makeCopyCommandEncoder())
            encoder.copy(from: staging, sourceOffset: .init(offset: 0,
                imageWidth: inputPitch / bytesPerPixel, imageHeight: dimension),
                to: source, destinationOffset: .init(layer: 0, level: 0, x: 0, y: 0, z: 0),
                size: .init(width: dimension, height: dimension, depth: 1))
            encoder.endEncoding()
            try submitAndWait(upload)
            let image = ImageTexture(source, colorSpace: .sRGB, sourceKind: .gpuTexture)
            let graphics = GraphicsImage(contents: .texture(image), scale: 1,
                                         unrotatedPixelSize: CGSize(width: dimension, height: dimension),
                                         interpolation: level ? .high : .low)
            let paint = RBFill.Image(image: graphics,
                transform: level ? CGAffineTransform(scaleX: 32, y: 32) : .identity,
                tint: SIMD4(repeating: 1), usesImageAlpha: false)
            // 0: unsubmitted; 1: submitted on this queue; 2: another queue;
            // 3: completed; 4: abandoned; 5: injected execution failure.
            for mode in otherQueue == nil ? [0, 1, 3, 4, 5] : [0, 1, 2, 3, 4, 5] {
                let queue = mode == 2 ? otherQueue! : firstQueue
                let owner = RBDevice(device: context.device)
                let resources = try XCTUnwrap(RenderDeviceResources.sharedInstance(
                    commandQueue: firstQueue, renderDevice: owner.rbDevice))
                var producer = RenderPassCountingCommandBuffer(try XCTUnwrap(firstQueue.makeCommandBuffer())) as RenderPassCountingCommandBuffer?
                producer!.completionError = mode == 5 ? .executionFailed(message: "Injected prepared-image failure") : nil
                weak var producerIdentity = producer
                let consumer = RenderPassCountingCommandBuffer(try XCTUnwrap(queue.makeCommandBuffer()))
                let gate = try signal(context.device)
                let ready = try signal(context.device)
                var released = false
                defer { if !released { gate.release() } }
                if mode == 1 || mode == 2 {
                    producer!.encodeSignalSemaphore(ready.semaphore, value: 1)
                    producer!.encodeWaitSemaphore(gate.semaphore, value: 1)
                }
                var producerFrame = RBRenderFrame(device: owner.rbDevice, commandBuffer: producer!) as RBRenderFrame?
                weak var frameIdentity = producerFrame
                func prepare(_ frame: RBRenderFrame, commands: CommandBuffer) throws -> RBTexture.Owner {
                    try frame.withQueueContext {
                        let params = RBRenderParams(frame: frame, commandBuffer: commands,
                            deviceResources: resources, uploadBufferArena: RenderUploadBufferArena(frame: frame),
                            format: .rgba8Unorm, size: SIMD2(Int32(outputSize), Int32(outputSize)),
                            workingColorSpace: level ? .sRGB : .linearSRGB)
                        return try XCTUnwrap(paint.prepare(params, receiving: .identity, conversion: level ? 0 : 3))
                    }
                }
                let a = try prepare(producerFrame!, commands: producer!)
                XCTAssertTrue(try prepare(producerFrame!, commands: producer!).resource === a.resource)
                producerFrame!.endEncoding()
                guard a.resource.texture.width == outputSize, a.resource.texture.height == outputSize else {
                    return XCTFail("Input did not reach the requested prepared extent")
                }
                let prelude = try XCTUnwrap(queue.makeCommandBuffer())
                let clear = try XCTUnwrap(prelude.makeRenderCommandEncoder(descriptor: .init(
                    colorAttachments: [.init(renderTarget: a.resource.texture, loadAction: .clear,
                        storeAction: .store, clearColor: AnyColor(0, 0, 0, 0, colorSpace: SRGB.descriptor))])))
                clear.endEncoding()
                try submitAndWait(prelude)
                let output = try XCTUnwrap(context.device.makeBuffer(length: block * 2 + 4096,
                    storageMode: .shared, cpuCacheMode: .defaultCache))
                let pointer = try XCTUnwrap(output.contents())
                pointer.initializeMemory(as: UInt8.self, repeating: 0, count: output.length)
                output.flush()
                // Direct readback still belongs to this Frame. Register the
                // resource just as an ordinary prepared-image draw does.
                producerFrame!.withQueueContext { _ = producerFrame!.textureID(a.resource) }
                try copy(a.resource.texture, commands: producer!, output: output, offset: 0, pitch: pitch)
                let completion = Mutex((a: false, b: false, errors: [CommandBufferError]()))
                producer!.addCompletedHandler { _, error in
                    completion.withLock {
                        $0.a = true
                        if let error { $0.errors.append(error) }
                    }
                }
                consumer.addCompletedHandler { _, error in
                    completion.withLock {
                        $0.b = true
                        if let error { $0.errors.append(error) }
                    }
                }
                if mode == 1 || mode == 2 {
                    try producer!.commit()
                    XCTAssertTrue(wait { ready.value() >= 1 })
                    XCTAssertFalse(completion.withLock { $0.a })
                }
                let producerDraws = producer!.descriptors.count
                if mode == 3 || mode == 5 {
                    try producer!.commit()
                    XCTAssertTrue(wait { completion.withLock { $0.a } })
                } else if mode == 4 {
                    producerFrame = nil
                    producer = nil
                    XCTAssertNil(frameIdentity)
                    XCTAssertNil(producerIdentity)
                }
                let consumerFrame = RBRenderFrame(device: owner.rbDevice, commandBuffer: consumer)
                let b = try prepare(consumerFrame, commands: consumer)
                consumerFrame.endEncoding()
                let same = b.resource === a.resource
                consumerFrame.withQueueContext { _ = consumerFrame.textureID(b.resource) }
                try copy(b.resource.texture, commands: consumer, output: output, offset: block, pitch: pitch)
                try consumer.commit()
                let early = wait({ completion.withLock { $0.b } }, seconds: mode == 1 ? 0.1 : 15)
                XCTAssertEqual(completion.withLock { $0.a }, mode == 3 || mode == 5)
                if mode == 0 { try producer!.commit() }
                XCTAssertEqual(gate.value(), 0)
                gate.release()
                released = true
                XCTAssertTrue(wait { completion.withLock { ($0.a || mode == 4) && $0.b } })
                XCTAssertEqual(completion.withLock { $0.errors.count }, mode == 5 ? 1 : 0)
                XCTAssertEqual(same, mode == 1 || mode == 3)
                XCTAssertEqual(consumer.descriptors.count, same ? 0 : 1)
                XCTAssertEqual(early, mode != 1)
                let actual = Data(bytes: pointer, count: output.length)
                let reference = (mode == 4 ? Data(count: block) : expected) + expected + Data(count: 4096)
                let changed = zip(actual, reference).filter { $0 != $1 }.count
                if let path = ProcessInfo.processInfo.environment["VUI_PREPARED_QUEUE_CAPTURE_DIRECTORY"] {
                    let root = URL(fileURLWithPath: path)
                    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                    let name = "\(level ? "level" : "copy")-\(mode)"
                    try actual.write(to: root.appendingPathComponent(name + ".rgba"))
                    let record: [String: Any] = ["mode": mode, "level": level, "sameResource": same,
                        "producerDraws": producerDraws, "consumerDraws": consumer.descriptors.count,
                        "earlyConsumer": early, "changedBytes": changed, "blockSize": block,
                        "abandoned": mode == 4, "executionFailureInjected": mode == 5]
                    try JSONSerialization.data(withJSONObject: record, options: [.sortedKeys, .prettyPrinted])
                        .write(to: root.appendingPathComponent(name + ".json"))
                }
                XCTAssertEqual(actual, reference, "level=\(level) mode=\(mode) changed=\(changed)")
                withExtendedLifetime((owner, producerFrame, consumerFrame, a, b)) {}
            }
        }
    }

    @MainActor
    func testConvertedImagesRespectProducerRecordingAndQueue() async throws {
        try await check(level: false)
    }

    @MainActor
    func testReducedImagesRespectProducerRecordingAndQueue() async throws {
        try await check(level: true)
    }
}
