import Foundation
import XCTest
@testable import VVD

final class CommandBufferSubmissionTests: XCTestCase {
    @MainActor
    func testEmptySubmissionCompletesAfterEarlierQueueWork() async throws {
        let before = Set(detachedServiceTasks.keys)
        var tasks: Set<UUID> = []
        weak var releasedDevice: AnyObject?
        do {
            let context = try XCTUnwrap(makeGraphicsDeviceContext(api: .auto))
            releasedDevice = context.device as AnyObject
            #if DEBUG || ENABLE_VULKAN
                try await waitUntil { !Set(detachedServiceTasks.keys).subtracting(before).isEmpty }
                tasks = Set(detachedServiceTasks.keys).subtracting(before)
            #endif
            let queue = try XCTUnwrap(context.device.makeCommandQueue(flags: [.render, .copy]))
            for _ in 0..<3 {
                let commands = try XCTUnwrap(queue.makeCommandBuffer())
                let done = expectation(description: "empty submission completed")
                commands.addCompletedHandler { _ in done.fulfill() }
                var submitted = false
                do {
                    try commands.commit()
                    submitted = true
                } catch {
                    XCTFail("Submission failed: \(error)")
                }
                XCTAssertTrue(submitted)
                if submitted { await fulfillment(of: [done], timeout: 10) }
            }

            let memory = try XCTUnwrap(context.device.makeBuffer(length: 4096,
                storageMode: .shared, cpuCacheMode: .defaultCache))
            try XCTUnwrap(memory.contents()).initializeMemory(as: UInt8.self, repeating: 0, count: memory.length)
            memory.flush()
            let commands = try XCTUnwrap(queue.makeCommandBuffer())
            let copy = try XCTUnwrap(commands.makeCopyCommandEncoder())
            copy.fill(buffer: memory, offset: 0, length: memory.length, value: 0x63)
            copy.endEncoding()
            let copied = expectation(description: "earlier copy completed")
            commands.addCompletedHandler { _ in copied.fulfill() }
            XCTAssertNoThrow(try commands.commit())
            let marker = try XCTUnwrap(queue.makeCommandBuffer())
            let done = expectation(description: "queue marker completed")
            marker.addCompletedHandler { _ in done.fulfill() }
            var submitted = false
            do {
                try marker.commit()
                submitted = true
            } catch {
                XCTFail("Submission failed: \(error)")
            }
            XCTAssertTrue(submitted)
            if submitted {
                await fulfillment(of: [done], timeout: 10)
                let bytes = try XCTUnwrap(memory.contents()).assumingMemoryBound(to: UInt8.self)
                XCTAssertEqual(Array(UnsafeBufferPointer(start: bytes, count: memory.length)),
                               Array(repeating: 0x63, count: memory.length))
            }
            await fulfillment(of: [copied], timeout: 10)
            withExtendedLifetime((context, queue, memory, commands, marker)) {}
        }
        try await waitUntil { releasedDevice == nil }
        XCTAssertNil(releasedDevice)
        try await waitUntil { Set(detachedServiceTasks.keys).isDisjoint(with: tasks) }
    }

    @MainActor
    private func waitUntil(_ predicate: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while !predicate() && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(predicate(), "The graphics device service must follow device lifetime")
    }
}
