import Foundation
import Dispatch
import XCTest
@testable import VVD

#if ENABLE_VULKAN
import Vulkan

final class VulkanImageOwnershipTests: XCTestCase {
    private let origin = TextureOrigin(layer: 0, level: 0, x: 0, y: 0, z: 0)
    private let bufferOrigin = BufferImageOrigin(offset: 0, imageWidth: 2, imageHeight: 2)
    private let size = TextureSize(width: 2, height: 2, depth: 1)
    private let pixels: [UInt8] = [3, 19, 71, 255, 83, 5, 211, 127,
                                   29, 149, 7, 63, 251, 199, 37, 0]

    private func queues(_ device: GraphicsDevice) throws -> [VulkanCommandQueue] {
        guard device is VulkanGraphicsDevice else { throw XCTSkip("Requires Vulkan") }
        let queues = try (0..<3).map { _ in
            try XCTUnwrap(device.makeCommandQueue(flags: .render) as? VulkanCommandQueue)
        }
        guard Set(queues.map { $0.family.familyIndex }).count == 3 else {
            throw XCTSkip("Requires three distinct graphics queue families")
        }
        return queues
    }

    private func texture(_ device: GraphicsDevice) throws -> Texture {
        try XCTUnwrap(device.makeTexture(descriptor: .init(textureType: .type2D,
            pixelFormat: .rgba8Unorm, width: 2, height: 2,
            usage: [.copySource, .copyDestination, .sampled])))
    }

    private func upload(_ texture: Texture, on queue: CommandQueue,
                        waitingFor gate: GPUSemaphore? = nil) throws {
        let staging = try XCTUnwrap(queue.device.makeBuffer(length: pixels.count,
            storageMode: .shared, cpuCacheMode: .defaultCache))
        let pointer = try XCTUnwrap(staging.contents())
        pixels.withUnsafeBytes { pointer.copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
        staging.flush()
        let commands = try XCTUnwrap(queue.makeCommandBuffer())
        if let gate { commands.encodeWaitSemaphore(gate, value: 1) }
        let encoder = try XCTUnwrap(commands.makeCopyCommandEncoder())
        encoder.copy(from: staging, sourceOffset: bufferOrigin,
                     to: texture, destinationOffset: origin, size: size)
        encoder.endEncoding()
        XCTAssertNoThrow(try commands.commit())
    }

    private func read(_ texture: Texture, on queue: CommandQueue,
                      signaling gate: GPUSemaphore? = nil) throws -> [UInt8] {
        let output = try XCTUnwrap(queue.device.makeBuffer(length: pixels.count,
            storageMode: .shared, cpuCacheMode: .defaultCache))
        let commands = try XCTUnwrap(queue.makeCommandBuffer())
        // This signal must remain before the ownership wait. The previous
        // queue may be waiting for it before it can execute its release.
        if let gate { commands.encodeSignalSemaphore(gate, value: 1) }
        let encoder = try XCTUnwrap(commands.makeCopyCommandEncoder())
        encoder.copy(from: texture, sourceOffset: origin,
                     to: output, destinationOffset: bufferOrigin, size: size)
        encoder.endEncoding()
        let finished = DispatchSemaphore(value: 0)
        commands.addCompletedHandler { _ in finished.signal() }
        XCTAssertNoThrow(try commands.commit())
        let result = finished.wait(timeout: .now() + 10)
        if result != .success, let gate = gate as? VulkanTimelineSemaphore {
            // Unblock teardown after a failed ordering assertion.
            gate.signal(1)
            _ = finished.wait(timeout: .now() + 10)
        }
        XCTAssertEqual(result, .success)
        let pointer = try XCTUnwrap(output.contents())
        return Array(UnsafeRawBufferPointer(start: pointer, count: pixels.count))
    }

    @MainActor
    func testRepeatedFamilyTransfersPreserveContentsAndFullOverwrite() async throws {
        try await withGraphicsTestDeviceContext { context in
            let queues = try queues(context.device)
            let image = try texture(context.device)
            try upload(image, on: queues[0])
            for queue in [queues[1], queues[2], queues[0], queues[0], queues[2]] {
                XCTAssertEqual(try read(image, on: queue), pixels)
            }
            // A full overwrite discards contents, but still needs both halves
            // of an exclusive image ownership transfer.
            try upload(image, on: queues[1])
            XCTAssertEqual(try read(image, on: queues[0]), pixels)
        }
    }

    @MainActor
    func testConsumerSignalBeforeAcquireUnblocksSourceRelease() async throws {
        try await withGraphicsTestDeviceContext { context in
            let queues = try queues(context.device)
            let image = try texture(context.device)
            let gate = try XCTUnwrap(context.device.makeSemaphore())
            try upload(image, on: queues[0], waitingFor: gate)
            XCTAssertEqual(try read(image, on: queues[1], signaling: gate), pixels)
        }
    }

    @MainActor
    func testConcurrentCommitsPublishSubmittedImageOwners() async throws {
        try await withGraphicsTestDeviceContext { context in
            let queues = try queues(context.device)
            let image = try texture(context.device)
            try upload(image, on: queues[0])
            var commands: [VulkanCommandBuffer] = []
            var outputs: [GPUBuffer] = []
            let completed = DispatchGroup()
            for index in 0..<18 {
                let output = try XCTUnwrap(context.device.makeBuffer(length: pixels.count,
                    storageMode: .shared, cpuCacheMode: .defaultCache))
                let buffer = try XCTUnwrap(queues[index % 3].makeCommandBuffer() as? VulkanCommandBuffer)
                let encoder = try XCTUnwrap(buffer.makeCopyCommandEncoder())
                encoder.copy(from: image, sourceOffset: origin,
                             to: output, destinationOffset: bufferOrigin, size: size)
                encoder.endEncoding()
                completed.enter()
                buffer.addCompletedHandler { _ in completed.leave() }
                commands.append(buffer)
                outputs.append(output)
            }
            let submitted = commands
            DispatchQueue.concurrentPerform(iterations: submitted.count) { index in
                do {
                    try submitted[index].commit()
                } catch {
                    XCTFail("Concurrent image submission failed")
                    completed.leave()
                }
            }
            XCTAssertEqual(completed.wait(timeout: .now() + 10), .success)
            for output in outputs {
                let pointer = try XCTUnwrap(output.contents())
                XCTAssertEqual(Array(UnsafeRawBufferPointer(start: pointer, count: pixels.count)), pixels)
            }
        }
    }

    @MainActor
    func testImageKeepsSourceQueueUntilTransferAndReleasesItAfterward() async throws {
        try await withGraphicsTestDeviceContext { context in
            let image = try texture(context.device)
            weak var producer: VulkanCommandQueue?
            var consumer: VulkanCommandQueue?
            do {
                let queues = try queues(context.device)
                producer = queues[0]
                consumer = queues[1]
                try upload(image, on: queues[0])
            }
            XCTAssertNotNil(producer)
            XCTAssertEqual(try read(image, on: XCTUnwrap(consumer)), pixels)
            let deadline = Date().addingTimeInterval(3)
            while producer != nil && Date() < deadline { Thread.sleep(forTimeInterval: 0.01) }
            XCTAssertNil(producer)
        }
    }

    private final class RejectedEncoder: VulkanCommandEncoder {
        let image: VulkanImage
        let queue: VulkanCommandQueue
        let releaseBeforeReject: Bool

        init(image: VulkanImage, queue: VulkanCommandQueue, releaseBeforeReject: Bool) {
            self.image = image
            self.queue = queue
            self.releaseBeforeReject = releaseBeforeReject
        }

        override func encode(commandBuffer: VkCommandBuffer) -> Bool {
            for layout in [VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL, VK_IMAGE_LAYOUT_GENERAL] {
                image.setLayout(layout, discardOldLayout: false,
                    accessMask: VK_ACCESS_2_TRANSFER_READ_BIT,
                    stageBegin: VK_PIPELINE_STAGE_2_TRANSFER_BIT,
                    stageEnd: VK_PIPELINE_STAGE_2_TRANSFER_BIT,
                    queueFamilyIndex: queue.family.familyIndex, commandBuffer: commandBuffer)
            }
            // Exercise the recovery window after a real source release was
            // submitted, without adding a production submission-failure hook.
            if releaseBeforeReject {
                XCTAssertNoThrow(try XCTUnwrap(VulkanCommandBuffer.imageOwnership).prepare())
            }
            return false
        }
    }

    @MainActor
    func testEncodingFailureRestoresTransitionsBeforeRelease() async throws {
        try await withGraphicsTestDeviceContext { context in
            let queues = try queues(context.device)
            let texture = try texture(context.device)
            let image = try XCTUnwrap((texture as? VulkanImageView)?.image)
            try upload(texture, on: queues[0])
            let rejected = try XCTUnwrap(queues[1].makeCommandBuffer() as? VulkanCommandBuffer)
            rejected.endEncoder(RejectedEncoder(image: image, queue: queues[1], releaseBeforeReject: false))
            XCTAssertThrowsError(try rejected.commit())
            XCTAssertEqual(image.layout(), VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL)
            XCTAssertEqual(try read(texture, on: queues[2]), pixels)
        }
    }

    @MainActor
    func testReleasedOwnershipCanRetryOrRedirectAfterConsumerFailure() async throws {
        try await withGraphicsTestDeviceContext { context in
            let queues = try queues(context.device)
            for retryIndex in [1, 2] {
                let texture = try texture(context.device)
                let image = try XCTUnwrap((texture as? VulkanImageView)?.image)
                try upload(texture, on: queues[0])
                let rejected = try XCTUnwrap(queues[1].makeCommandBuffer() as? VulkanCommandBuffer)
                rejected.endEncoder(RejectedEncoder(image: image, queue: queues[1], releaseBeforeReject: true))
                XCTAssertThrowsError(try rejected.commit())
                XCTAssertEqual(image.layout(), VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL)
                XCTAssertEqual(try read(texture, on: queues[retryIndex]), pixels)
                XCTAssertEqual(try read(texture, on: queues[0]), pixels)
            }
        }
    }
}
#endif
