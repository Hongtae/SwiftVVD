import Foundation
import Synchronization
import XCTest
@testable import VVD
@testable import VUI

final class RBFrameCompletionOrderTests: XCTestCase {
    private func capture(_ value: [String: Any], name: String) throws {
        guard let path = ProcessInfo.processInfo.environment["VUI_FRAME_COMPLETION_ORDER_CAPTURE_DIRECTORY"] else { return }
        let directory = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .prettyPrinted])
        try data.write(to: directory.appendingPathComponent(name + ".json"))
    }

    private func submit(_ commands: CommandBuffer) throws {
        let done = DispatchSemaphore(value: 0)
        let error = Mutex<CommandBufferError?>(nil)
        commands.addCompletedHandler { _, failure in
            error.withLock { $0 = failure }
            done.signal()
        }
        try commands.commit()
        XCTAssertEqual(done.wait(timeout: .now() + 10), .success)
        XCTAssertNil(error.withLock { $0 })
    }

    @MainActor
    func testLaterSubmissionDoesNotCollectAnEarlierUnsubmittedFrame() async throws {
        // An external caller can submit Frame IDs in a different order even
        // on one physical GPU queue. Collection must protect the earlier use.
        try await withGraphicsTestDeviceContext { graphics in
            let queue = try XCTUnwrap(graphics.renderQueue())
            let owner = RBDevice(device: graphics.device)
            let logical = owner.rbDevice
            let first = try XCTUnwrap(queue.makeCommandBuffer())
            let second = try XCTUnwrap(queue.makeCommandBuffer())
            var firstFrame: RBRenderFrame? = RBRenderFrame(device: logical, commandBuffer: first)
            let firstID = firstFrame!.frameID
            let firstAge = firstFrame!.age
            let preparation = RBRenderFrame(device: logical)
            let secondFrame = RBRenderFrame(device: logical, commandBuffer: second)
            let resources = try XCTUnwrap(RenderDeviceResources.sharedInstance(
                commandQueue: queue, renderDevice: logical))
            var allocation = logical.withQueueContext {
                logical.allocateSharedTexture(format: .rgba8Unorm, size: SIMD2(32, 32),
                    mipLevels: 1, colorSpace: .sRGB, usage: 1)
            }
            let target = try XCTUnwrap(allocation?.resource.texture)
            weak var resource = allocation?.resource
            try logical.withQueueContext {
                let pass = try XCTUnwrap(RBRenderPass(frame: firstFrame!, commandBuffer: first,
                    backdrop: target, viewport: CGRect(x: 0, y: 0, width: 32, height: 32),
                    deviceResources: resources, uploadBufferArena: RenderUploadBufferArena(frame: firstFrame!),
                    initialState: .clear, colorSpace: .sRGB, backdropResource: resource))
                pass.descriptor.value.colorAttachments[0].clearColor = AnyColor(1, 0, 0, 1,
                    colorSpace: SRGB.descriptor)
                _ = firstFrame!.textureID(resource)
                pass.finish()
                allocation = nil
            }
            firstFrame!.endEncoding()
            firstFrame = nil
            let pooled = logical.withQueueContext { logical.texturePool.count }
            XCTAssertGreaterThanOrEqual(pooled, 1)
            try XCTUnwrap(second.makeCopyCommandEncoder()).endEncoding()
            try submit(second)
            XCTAssertLessThan(firstID, secondFrame.frameID)
            let pendingCompleted = logical.completedBufferFrameID
            XCTAssertEqual(pendingCompleted, 0,
                           "A later completion cannot retire an outstanding earlier Frame")
            logical.withQueueContext {
                var next = UInt32.max
                logical.pruneTextures(completed: logical.completedBufferFrameID,
                    now: firstAge &+ 1000, nextCollection: &next)
                XCTAssertNotNil(resource, "The earlier recorded use still owns its collection boundary")
                XCTAssertEqual(logical.texturePool.count, pooled)
            }
            try submit(first)
            XCTAssertEqual(logical.completedBufferFrameID, secondFrame.frameID)
            let pixels = try readGraphicsRGBA8(target, device: graphics)
            XCTAssertEqual(pixels, Array(repeating: [UInt8(255), 0, 0, 255], count: 32 * 32).flatMap { $0 })
            logical.withQueueContext {
                var next = UInt32.max
                logical.pruneTextures(completed: logical.completedBufferFrameID,
                    now: firstAge &+ 1000, nextCollection: &next)
                XCTAssertNil(resource)
            }
            if let path = ProcessInfo.processInfo.environment["VUI_FRAME_COMPLETION_ORDER_CAPTURE_DIRECTORY"] {
                let directory = URL(fileURLWithPath: path)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try Data(pixels).write(to: directory.appendingPathComponent("deferred-first.rgba"))
            }
            try capture(["firstFrameID": firstID, "preparationFrameID": preparation.frameID,
                         "laterFrameID": secondFrame.frameID, "pendingCompletedID": pendingCompleted,
                         "finalCompletedID": logical.completedBufferFrameID, "pooledTextures": pooled],
                        name: "deferred-first")
            withExtendedLifetime((owner, preparation, secondFrame)) {}
        }
    }

    @MainActor
    func testDiscardedUploadsAreReusableWithoutInventingACompletion() async throws {
        try await withGraphicsTestDeviceContext { graphics in
            let queue = try XCTUnwrap(graphics.renderQueue())
            let owner = RBDevice(device: graphics.device)
            let device = owner.rbDevice
            // Keep an older recording live. Its storage must remain pinned even
            // when later frames from the same logical device are abandoned.
            let commands = try XCTUnwrap(queue.makeCommandBuffer())
            let pinned = RBRenderFrame(device: device, commandBuffer: commands)
            let first = try XCTUnwrap(pinned.allocateBufferRegion(length: 64, alignment: 4))
            func discard() throws -> ObjectIdentifier {
                let frame = RBRenderFrame(device: device, commandBuffer: try XCTUnwrap(queue.makeCommandBuffer()))
                let region = try XCTUnwrap(frame.allocateBufferRegion(length: 64, alignment: 4))
                XCTAssertFalse(region.resource === first.resource)
                frame.endEncoding()
                return ObjectIdentifier(region.resource)
            }
            var buffers = Set<ObjectIdentifier>()
            for _ in 0..<32 {
                buffers.insert(try discard())
            }
            device.withQueueContext {
                device.recycleBuffers()
                XCTAssertEqual(buffers.count, 1)
                XCTAssertEqual(device.allocatedBufferBytes, 2 * device.sharedBufferCapacity)
                XCTAssertEqual(device.busyBuffers.count, 1)
                XCTAssertEqual(device.completedBufferFrameID, 0)
            }
            try XCTUnwrap(commands.makeCopyCommandEncoder()).endEncoding()
            try submit(commands)
            XCTAssertEqual(device.completedBufferFrameID, pinned.frameID)
            withExtendedLifetime((owner, pinned)) {}
        }
    }

    @MainActor
    func testRetiredUploadsDoNotWaitForAnUnrelatedOlderRecording() async throws {
        try await withGraphicsTestDeviceContext { graphics in
            let queue = try XCTUnwrap(graphics.renderQueue())
            let owner = RBDevice(device: graphics.device)
            let device = owner.rbDevice
            let first = try XCTUnwrap(queue.makeCommandBuffer())
            let pinned = RBRenderFrame(device: device, commandBuffer: first)
            let pending = try XCTUnwrap(pinned.allocateBufferRegion(length: 64, alignment: 4))

            func upload(submitCommands: Bool) throws -> RBBuffer {
                let commands = submitCommands ? try XCTUnwrap(queue.makeCommandBuffer()) : nil
                let frame = RBRenderFrame(device: device, commandBuffer: commands)
                let region = try XCTUnwrap(frame.allocateBufferRegion(length: 64, alignment: 4))
                let resource = region.resource
                XCTAssertFalse(resource === pending.resource)
                if let commands {
                    try XCTUnwrap(commands.makeCopyCommandEncoder()).endEncoding()
                    try submit(commands)
                    // A completed recording is still resubmittable.
                    device.withQueueContext {
                        _ = device.recycleBuffers()
                        XCTAssertEqual(device.busyBuffers.count, 2)
                    }
                }
                return resource
            }

            for submitted in [true, false] {
                let resource = try upload(submitCommands: submitted)
                // The completion signal can arrive before the backend drops
                // its final command reference.
                let deadline = ContinuousClock.now.advanced(by: .seconds(3))
                while device.withQueueContext({ resource.ownerCount > 1 }), ContinuousClock.now < deadline {
                    Thread.sleep(forTimeInterval: 0.001)
                }
                device.withQueueContext {
                    XCTAssertEqual(resource.ownerCount, 1)
                    _ = device.recycleBuffers()
                    XCTAssertEqual(device.busyBuffers.count, 1)
                    XCTAssertEqual(resource.frameID, 0)
                    XCTAssertEqual(device.completedBufferFrameID, 0)
                }
            }
            try XCTUnwrap(first.makeCopyCommandEncoder()).endEncoding()
            try submit(first)
            withExtendedLifetime((owner, pinned)) {}
        }
    }

    @MainActor
    func testDiscardedRecordingClosesItsOutstandingCollectionBoundary() async throws {
        try await withGraphicsTestDeviceContext { graphics in
            let queue = try XCTUnwrap(graphics.renderQueue())
            let owner = RBDevice(device: graphics.device)
            // The software Vulkan device exposes one queue. Exercise separate
            // queues when available and allocation/submission reordering on both.
            let otherQueue = graphics.device.makeCommandQueue(flags: .render) ?? queue
            var first = try XCTUnwrap(queue.makeCommandBuffer()) as CommandBuffer?
            var firstFrame = RBRenderFrame(device: owner.rbDevice, commandBuffer: first)
                as RBRenderFrame?
            weak var recording = first as AnyObject?
            let second = try XCTUnwrap(otherQueue.makeCommandBuffer())
            let secondFrame = RBRenderFrame(device: owner.rbDevice, commandBuffer: second)
            try XCTUnwrap(second.makeCopyCommandEncoder()).endEncoding()
            try submit(second)
            let pendingCompleted = owner.rbDevice.completedBufferFrameID
            XCTAssertEqual(pendingCompleted, 0)
            firstFrame = nil
            first = nil
            XCTAssertNil(recording)
            XCTAssertEqual(owner.rbDevice.completedBufferFrameID, secondFrame.frameID,
                           "An abandoned recording cannot leave collection permanently blocked")
            // Discarding a newer recording must not invent a GPU completion.
            var last = try XCTUnwrap(queue.makeCommandBuffer()) as CommandBuffer?
            var lastFrame: RBRenderFrame? = RBRenderFrame(device: owner.rbDevice, commandBuffer: last)
            let discardedID = lastFrame!.frameID
            lastFrame = nil
            last = nil
            XCTAssertEqual(owner.rbDevice.completedBufferFrameID, secondFrame.frameID)
            try capture(["separateQueue": (otherQueue as AnyObject) !== (queue as AnyObject),
                         "pendingCompletedID": pendingCompleted, "laterFrameID": secondFrame.frameID,
                         "discardedFrameID": discardedID,
                         "finalCompletedID": owner.rbDevice.completedBufferFrameID], name: "discarded")
            withExtendedLifetime((owner, firstFrame, secondFrame)) {}
        }
    }
}
