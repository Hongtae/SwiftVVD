import Foundation
import XCTest
@testable import VUI

final class RBRenderQueueFailureOrderTests: XCTestCase {
    private struct Capture: Decodable {
        struct Operation: Decodable {
            let bounds: [Int]
            let state: [UInt32]
            let scissor: [UInt32]?
            let key: UInt32
            let buffers: [UInt32]
            let textures: [[UInt32]]
            let read: UInt8
            let write: UInt8
            let flags: UInt8
            let stencil: UInt8
            let reference: UInt8
        }
        let scene: Int
        let operations: [Operation]
        let expected: [Int]
        let failed: Int?
        let executed: [Int]
    }

    func testSchedulingAndFailureUseCompleteCommandOperands() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "custom_path_failure_queues", withExtension: "json"))
        let captures = try JSONDecoder().decode([Capture].self, from: Data(contentsOf: url))
        let context = try makeGraphicsTestDeviceContext()
        let owner = RBDevice(device: context.device)
        for capture in captures {
            let queue = RBRenderQueue()
            var reached: [Int] = []
            for (index, operation) in capture.operations.enumerated() {
                let b = operation.bounds
                queue.operations.append(.init(
                    bounds: CGRect(x: b[0], y: b[1], width: b[2] - b[0], height: b[3] - b[1]),
                    state: SIMD2(operation.state[0], operation.state[1]),
                    scissor: operation.scissor.map { SIMD4($0[0], $0[1], $0[2], $0[3]) },
                    indexBufferID: operation.key, bufferIDs: operation.buffers,
                    read: operation.read, write: operation.write, flags: operation.flags,
                    stencil: try XCTUnwrap(RBStencilState(rawValue: operation.stencil)),
                    stencilReference: operation.reference,
                    textures: operation.textures.map { .init(identifier: $0[0], state: UInt8($0[1])) },
                    encode: { _ in
                        if index == capture.failed { throw RBRenderQueue.EncodingFailure.unavailablePipeline }
                        reached.append(index)
                    }))
            }
            XCTAssertEqual(queue.scheduled(), capture.expected, "scene \(capture.scene)")
            queue.encode(.init(device: owner.rbDevice))
            XCTAssertEqual(reached, capture.executed, "scene \(capture.scene)")
            XCTAssertTrue(queue.operations.isEmpty)
            queue.encode(.init(device: owner.rbDevice))
            XCTAssertEqual(reached, capture.executed)
        }
        withExtendedLifetime(owner) {}
    }
}
