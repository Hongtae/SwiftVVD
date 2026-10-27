import Foundation
import VVD
import XCTest

final class GraphicsDeviceFeatureMaskTests: XCTestCase {
    @MainActor
    func testCompletedBufferDoesNotRetainItsFeatureMaskWrapper() async throws {
        weak var submitted: AnyObject?
        try await withGraphicsTestDeviceContext { context in
            let device = GraphicsDeviceFeatureMask(context.device, features: [])
            let queue = try XCTUnwrap(device.makeCommandQueue(flags: .copy))
            let buffer = try XCTUnwrap(device.makeBuffer(length: 16,
                storageMode: .shared, cpuCacheMode: .defaultCache))
            let commands = try XCTUnwrap(queue.makeCommandBuffer())
            submitted = commands as AnyObject
            let copy = try XCTUnwrap(commands.makeCopyCommandEncoder())
            copy.fill(buffer: buffer, offset: 0, length: 16, value: 0x35)
            copy.endEncoding()
            let completed = expectation(description: "masked buffer completion")
            commands.addCompletedHandler { _ in completed.fulfill() }
            XCTAssertNoThrow(try commands.commit())
            wait(for: [completed], timeout: 10)
            let bytes = try XCTUnwrap(buffer.contents())
            XCTAssertEqual(Array(UnsafeRawBufferPointer(start: bytes, count: 16)),
                           Array(repeating: 0x35, count: 16))
        }
        XCTAssertNil(submitted, "A completed buffer must not retain itself through its handler")
    }
}
