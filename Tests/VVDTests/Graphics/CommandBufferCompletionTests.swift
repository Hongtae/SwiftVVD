import Foundation
import Synchronization
import XCTest
@testable import VVD

#if ENABLE_VULKAN
import Vulkan
#endif

final class CommandBufferCompletionTests: XCTestCase {
    @MainActor
    func testReusableSubmissionsReportSuccessToBothHandlerForms() async throws {
        try await withDevice { device in
            let queue = try XCTUnwrap(device.makeCommandQueue(flags: [.render, .copy]))
            let memory = try XCTUnwrap(device.makeBuffer(length: 4096,
                storageMode: .shared, cpuCacheMode: .defaultCache))
            try XCTUnwrap(memory.contents()).initializeMemory(as: UInt8.self, repeating: 0, count: memory.length)
            memory.flush()
            let commands = try XCTUnwrap(queue.makeCommandBuffer())
            let encoder = try XCTUnwrap(commands.makeCopyCommandEncoder())
            encoder.fill(buffer: memory, offset: 0, length: memory.length, value: 0xa7)
            encoder.endEncoding()
            let counts = Mutex((legacy: 0, result: 0))
            commands.addCompletedHandler { @Sendable _ in counts.withLock { $0.legacy += 1 } }
            commands.addCompletedHandler { buffer, error in
                XCTAssertNil(error)
                XCTAssertEqual(buffer.status, .ready)
                counts.withLock { $0.result += 1 }
            }
            for index in 1...3 {
                XCTAssertNoThrow(try commands.commit())
                try await waitUntil { counts.withLock { $0.result == index && $0.legacy == index } }
                let bytes = try XCTUnwrap(memory.contents()).assumingMemoryBound(to: UInt8.self)
                XCTAssertEqual(Array(UnsafeBufferPointer(start: bytes, count: memory.length)),
                               Array(repeating: 0xa7, count: memory.length))
            }
        }
    }

    @MainActor
    func testCompletionCanRecommitWithoutChangingEarlierResultDelivery() async throws {
        try await withDevice { device in
            let queue = try XCTUnwrap(device.makeCommandQueue(flags: [.render, .copy]))
            let commands = try XCTUnwrap(queue.makeCommandBuffer())
            let counts = Mutex((first: 0, second: 0, legacy: 0))
            commands.addCompletedHandler { buffer, error in
                XCTAssertNil(error)
                let repeatSubmission = counts.withLock {
                    $0.first += 1
                    return $0.first == 1
                }
                if repeatSubmission {
                    do { try buffer.commit() }
                    catch { XCTFail("Resubmission failed: \(error)") }
                }
            }
            commands.addCompletedHandler { _, error in
                XCTAssertNil(error)
                counts.withLock { $0.second += 1 }
            }
            commands.addCompletedHandler { @Sendable _ in counts.withLock { $0.legacy += 1 } }
            XCTAssertNoThrow(try commands.commit())
            try await waitUntil {
                counts.withLock { $0.first == 2 && $0.second == 2 && $0.legacy == 2 }
            }
        }
    }

    @MainActor
    func testRejectedCommitDoesNotDeliverCompletion() async throws {
        try await withDevice { device in
            let queue = try XCTUnwrap(device.makeCommandQueue(flags: [.render, .copy]))
            let commands = try XCTUnwrap(queue.makeCommandBuffer())
            let counts = Mutex((legacy: 0, result: 0))
            commands.addCompletedHandler { @Sendable _ in counts.withLock { $0.legacy += 1 } }
            commands.addCompletedHandler { _, error in
                XCTAssertNil(error)
                counts.withLock { $0.result += 1 }
            }
            let encoder = try XCTUnwrap(commands.makeCopyCommandEncoder())
            XCTAssertThrowsError(try commands.commit()) { error in
                guard let failure = error as? CommandBufferError,
                      case .invalidState = failure else {
                    return XCTFail("Expected an invalid recording state, received \(error)")
                }
                XCTAssertFalse(failure.description.isEmpty)
            }
            XCTAssertTrue(counts.withLock { $0.legacy == 0 && $0.result == 0 })
            XCTAssertEqual(commands.status, .encoding)
            let memory = try XCTUnwrap(device.makeBuffer(length: 64,
                storageMode: .shared, cpuCacheMode: .defaultCache))
            encoder.fill(buffer: memory, offset: 0, length: memory.length, value: 0x55)
            encoder.endEncoding()
            try commands.commit()
            try await waitUntil { counts.withLock { $0.legacy == 1 && $0.result == 1 } }
        }
    }


    #if ENABLE_VULKAN
    @MainActor
    func testControlledLossReachesHandlersWithoutRewritingEarlierSubmission() async throws {
        // This controls the observed-loss latch on an otherwise healthy device.
        // Real fence completion still gates cleanup; it is not a GPU fault test.
        try await withDevice { graphicsDevice in
            let device = try XCTUnwrap(graphicsDevice as? VulkanGraphicsDevice)
            let queue = try XCTUnwrap(device.makeCommandQueue(flags: [.render, .copy]))
            let commands = try XCTUnwrap(queue.makeCommandBuffer())
            let calls = Mutex((first: 0, results: [String]()))
            commands.addCompletedHandler { buffer, error in
                let first = calls.withLock {
                    $0.first += 1
                    return $0.first == 1
                }
                if first {
                    XCTAssertNil(error)
                    device.noteDeviceLost()
                    do { try buffer.commit() }
                    catch { XCTFail("Resubmission failed: \(error)") }
                } else {
                    guard case .deviceLost? = error else {
                        return XCTFail("The observed loss must reach the completed submission")
                    }
                }
            }
            commands.addCompletedHandler { _, error in
                calls.withLock { $0.results.append(error == nil ? "completed" : "deviceLost") }
            }
            XCTAssertNoThrow(try commands.commit())
            try await waitUntil { calls.withLock { $0.first == 2 && $0.results.count == 2 } }
            XCTAssertEqual(calls.withLock { $0.results.sorted() }, ["completed", "deviceLost"])
        }
    }

    func testVulkanSubmissionErrorsPreserveCauseAndOperation() {
        let samples: [(VkResult, CommandBufferError)] = [
            (VK_ERROR_DEVICE_LOST, .deviceLost(message: "")),
            (VK_ERROR_OUT_OF_HOST_MEMORY, .outOfMemory(message: "")),
            (VK_ERROR_OUT_OF_DEVICE_MEMORY, .outOfMemory(message: "")),
            (VK_ERROR_UNKNOWN, .submissionFailed(message: "")),
        ]
        for (result, expected) in samples {
            let error = result.toSubmissionError("vkQueueSubmit2")
            XCTAssertTrue(error.description.contains("vkQueueSubmit2"))
            XCTAssertTrue(error.description.contains(String(describing: result)))
            switch (error, expected) {
            case (.deviceLost, .deviceLost), (.outOfMemory, .outOfMemory),
                 (.submissionFailed, .submissionFailed): break
            default: XCTFail("Unexpected error classification: \(error)")
            }
        }
    }

    func testVulkanPollingKeepsPendingWorkAndDeliversDeviceLossOnce() throws {
        let calls = Mutex<[Int]>([])
        let fences = (1...3).map { VkFence(bitPattern: $0)! }
        var pending = fences.enumerated().map { index, fence in
            VulkanGraphicsDevice.FenceCallback(fence: fence) { _ in
                calls.withLock { $0.append(index) }
            }
        }
        var lost = false
        for result in [VK_TIMEOUT, VK_ERROR_OUT_OF_HOST_MEMORY, VK_ERROR_UNKNOWN] {
            let completed = VulkanGraphicsDevice.collectCompletedFences(
                &pending, waitResult: result, deviceLost: &lost) { _ in
                    XCTFail("A failed wait must not establish execution completion")
                    return VK_SUCCESS
                }
            XCTAssertTrue(completed.isEmpty)
            XCTAssertEqual(pending.count, 3)
            XCTAssertFalse(lost)
        }
        let success = VulkanGraphicsDevice.collectCompletedFences(
            &pending, waitResult: VK_SUCCESS, deviceLost: &lost) {
                $0 == fences[1] ? VK_SUCCESS : VK_NOT_READY
            }
        XCTAssertEqual(success.count, 1)
        XCTAssertNil(success.first?.error)
        XCTAssertEqual(pending.count, 2)
        let failure = VulkanGraphicsDevice.collectCompletedFences(
            &pending, waitResult: VK_ERROR_DEVICE_LOST, deviceLost: &lost) {
                $0 == fences[2] ? VK_ERROR_DEVICE_LOST : VK_NOT_READY
            }
        XCTAssertTrue(lost)
        XCTAssertEqual(pending.count, 1)
        guard case .deviceLost? = try XCTUnwrap(failure.first).error else {
            return XCTFail("Terminal device loss must reach the callback")
        }
        // An aggregate zero-time wait may time out after loss is known. Keep
        // checking each remaining fence until its own terminal status arrives.
        let afterLoss = VulkanGraphicsDevice.collectCompletedFences(
            &pending, waitResult: VK_TIMEOUT, deviceLost: &lost) { _ in VK_SUCCESS }
        guard case .deviceLost? = try XCTUnwrap(afterLoss.first).error else {
            return XCTFail("Known device loss must survive a later successful fence query")
        }
        XCTAssertTrue(pending.isEmpty)
        XCTAssertNil(success.first?.error, "Later submissions must not rewrite an earlier result")
        XCTAssertTrue(calls.withLock { $0.isEmpty })
        for entry in success + failure + afterLoss { entry.callback.operation(entry.error) }
        XCTAssertEqual(calls.withLock { $0 }, [1, 2, 0])
        XCTAssertTrue(VulkanGraphicsDevice.collectCompletedFences(
            &pending, waitResult: VK_ERROR_DEVICE_LOST, deviceLost: &lost) { _ in
                XCTFail("A retired fence must not be queried again")
                return VK_SUCCESS
            }.isEmpty)
    }

    private final class Lease: @unchecked Sendable {}

    func testVulkanNonterminalWaitFailureKeepsCallbackOwners() {
        var owner: Lease? = Lease()
        weak var retained = owner
        var pending = [VulkanGraphicsDevice.FenceCallback(fence: VkFence(bitPattern: 1)!) {
            [lease = owner!] _ in withExtendedLifetime(lease) {}
        }]
        owner = nil
        var lost = false
        XCTAssertTrue(VulkanGraphicsDevice.collectCompletedFences(
            &pending, waitResult: VK_ERROR_OUT_OF_DEVICE_MEMORY, deviceLost: &lost) { _ in
                VK_SUCCESS
            }.isEmpty)
        XCTAssertNotNil(retained)
        var completed = VulkanGraphicsDevice.collectCompletedFences(
            &pending, waitResult: VK_ERROR_DEVICE_LOST, deviceLost: &lost) { _ in
                VK_ERROR_DEVICE_LOST
            }
        XCTAssertTrue(pending.isEmpty)
        XCTAssertNotNil(retained)
        for entry in completed { entry.callback.operation(entry.error) }
        completed.removeAll()
        XCTAssertNil(retained)
    }
    #endif

    @MainActor
    private func withDevice(_ body: (GraphicsDevice) async throws -> Void) async throws {
        let before = Set(detachedServiceTasks.keys)
        var tasks: Set<Foundation.UUID> = []
        weak var releasedDevice: AnyObject?
        do {
            let context = try XCTUnwrap(makeGraphicsDeviceContext(api: .auto))
            releasedDevice = context.device as AnyObject
            #if DEBUG || ENABLE_VULKAN
            try await waitUntil { !Set(detachedServiceTasks.keys).subtracting(before).isEmpty }
            tasks = Set(detachedServiceTasks.keys).subtracting(before)
            #endif
            try await body(context.device)
        }
        try await waitUntil { releasedDevice == nil }
        try await waitUntil { Set(detachedServiceTasks.keys).isDisjoint(with: tasks) }
    }

    @MainActor
    private func waitUntil(_ predicate: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while !predicate() && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(predicate(), "Completion and its owners must retire")
    }
}
