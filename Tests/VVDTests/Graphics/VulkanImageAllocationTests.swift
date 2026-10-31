#if ENABLE_VULKAN
import Dispatch
import Foundation
import Vulkan
import XCTest
@testable import VVD

final class VulkanImageAllocationTests: XCTestCase {
    @MainActor
    private func withDevice(
        _ body: (VulkanGraphicsDevice) async throws -> Void
    ) async throws {
        let existingTasks = Set(detachedServiceTasks.keys)
        let instance = try XCTUnwrap(VulkanInstance(
            enableValidation: true, enableDebugUtils: true))
        var device: VulkanGraphicsDevice? = try XCTUnwrap(VulkanGraphicsDevice(
            instance: instance, physicalDevice: XCTUnwrap(instance.physicalDevices.first),
            requiredExtensions: [], optionalExtensions: []))
        weak let weakDevice = device
        let registrationDeadline = ContinuousClock.now.advanced(by: .seconds(3))
        while Set(detachedServiceTasks.keys).subtracting(existingTasks).isEmpty &&
              ContinuousClock.now < registrationDeadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        let taskIDs = Set(detachedServiceTasks.keys).subtracting(existingTasks)
        XCTAssertFalse(taskIDs.isEmpty)
        var failure: Error?
        do {
            try await body(XCTUnwrap(device))
        } catch {
            failure = error
        }
        device = nil
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while !Set(detachedServiceTasks.keys).isDisjoint(with: taskIDs) &&
              ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(Set(detachedServiceTasks.keys).isDisjoint(with: taskIDs))
        XCTAssertNil(weakDevice)
        if let failure { throw failure }
    }

    @MainActor
    func testLastViewReleasesImageBeforeAllocationLease() async throws {
        try await withDevice { device in
            var texture: VulkanImageView? = try XCTUnwrap(device.makeTexture(descriptor: .init(
                textureType: .type2D, pixelFormat: .rgba8Unorm, width: 64, height: 16,
                usage: [.renderTarget, .sampled, .pixelFormatView])) as? VulkanImageView)
            var view: VulkanImageView? = try XCTUnwrap(texture?.makeTextureView(pixelFormat: .rgba8Unorm)
                as? VulkanImageView)
            weak let image = texture?.image
            var lease: VulkanMemoryAllocation? = try XCTUnwrap(image?.allocation)
            weak let allocation = lease
            let pool = try XCTUnwrap(lease?.block.chunk?.pool)
            let allocatedCount = pool.numAllocations
            XCTAssertGreaterThan(allocatedCount, 0)
            XCTAssertTrue(view?.image === image)
            XCTAssertTrue(view?.image?.allocation === lease)

            texture = nil
            XCTAssertNotNil(image)
            XCTAssertEqual(pool.numAllocations, allocatedCount)
            view = nil
            XCTAssertNil(image)
            XCTAssertNotNil(allocation)
            XCTAssertEqual(pool.numAllocations, allocatedCount)

            lease = nil
            XCTAssertNil(allocation)
            XCTAssertEqual(pool.numAllocations, allocatedCount - 1)
        }
    }

    @MainActor
    func testTransientTargetReleasesImageBeforeAllocationLease() async throws {
        try await withDevice { device in
            var texture: VulkanImageView? = try XCTUnwrap(device.makeTransientRenderTarget(
                type: .type2D, pixelFormat: .rgba8Unorm, width: 64, height: 16,
                depth: 1, sampleCount: 1) as? VulkanImageView)
            XCTAssertTrue(texture?.isTransient == true)
            weak let image = texture?.image
            var lease: VulkanMemoryAllocation? = try XCTUnwrap(image?.allocation)
            weak let allocation = lease
            let pool = try XCTUnwrap(lease?.block.chunk?.pool)
            let allocatedCount = pool.numAllocations

            texture = nil
            XCTAssertNil(image)
            XCTAssertNotNil(allocation)
            XCTAssertEqual(pool.numAllocations, allocatedCount)
            lease = nil
            XCTAssertNil(allocation)
            XCTAssertEqual(pool.numAllocations, allocatedCount - 1)
        }
    }

    @MainActor
    func testPendingSubmissionRetainsImageAndAllocationThroughReadback() async throws {
        try await withDevice { device in
            let queue = try XCTUnwrap(device.makeCommandQueue(flags: .render))
            let gate = try XCTUnwrap(device.makeSemaphore() as? VulkanTimelineSemaphore)
            var gateReleased = false
            defer { if !gateReleased { gate.signal(1) } }
            let readback = try XCTUnwrap(device.makeBuffer(
                length: 8192, storageMode: .shared, cpuCacheMode: .defaultCache))
            let bytes = try XCTUnwrap(readback.contents())
            bytes.initializeMemory(as: UInt8.self, repeating: 0, count: 8192)
            readback.flush()
            var texture: VulkanImageView? = try XCTUnwrap(device.makeTexture(descriptor: .init(
                textureType: .type2D, pixelFormat: .rgba8Unorm, width: 64, height: 16,
                usage: [.renderTarget, .copySource])) as? VulkanImageView)
            weak let image = texture?.image
            weak let allocation = image?.allocation
            var commands: CommandBuffer? = try XCTUnwrap(queue.makeCommandBuffer())
            commands?.encodeWaitSemaphore(gate, value: 1)
            do {
                let render = try XCTUnwrap(commands?.makeRenderCommandEncoder(descriptor: .init(
                    colorAttachments: [.init(renderTarget: try XCTUnwrap(texture),
                        loadAction: .clear, storeAction: .store,
                        clearColor: AnyColor(1, 0, 0, 1, colorSpace: SRGB.descriptor))])))
                render.endEncoding()
                let copy = try XCTUnwrap(commands?.makeCopyCommandEncoder())
                copy.copy(from: try XCTUnwrap(texture),
                          sourceOffset: .init(layer: 0, level: 0, x: 0, y: 0, z: 0),
                          to: readback,
                          destinationOffset: .init(offset: 0, imageWidth: 64, imageHeight: 16),
                          size: .init(width: 64, height: 16, depth: 1))
                copy.endEncoding()
            }
            let completed = DispatchSemaphore(value: 0)
            commands?.addCompletedHandler { _ in completed.signal() }
            do {
                try XCTUnwrap(commands).commit()
            } catch {
                XCTFail("Submission failed")
                return
            }
            texture = nil
            commands = nil
            XCTAssertEqual(gate.value, 0)
            XCTAssertEqual(completed.wait(timeout: .now() + 0.05), .timedOut)
            XCTAssertNotNil(image)
            XCTAssertNotNil(allocation)

            gate.signal(1)
            gateReleased = true
            let completionResult = completed.wait(timeout: .now() + 30)
            XCTAssertEqual(completionResult, .success)
            // A timeout does not cancel GPU work or permit early resource retirement.
            if completionResult != .success { completed.wait() }
            let expected = Array(repeating: [UInt8(255), 0, 0, 255], count: 1024).flatMap { $0 }
                + Array(repeating: UInt8(0), count: 4096)
            XCTAssertEqual(Array(UnsafeRawBufferPointer(start: bytes, count: 8192)), expected)
            let deadline = ContinuousClock.now.advanced(by: .seconds(3))
            while allocation != nil && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertNil(image)
            XCTAssertNil(allocation)
        }
    }
}
#endif
