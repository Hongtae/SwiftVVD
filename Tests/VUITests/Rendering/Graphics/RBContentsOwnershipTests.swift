import Foundation
import XCTest
@testable import VUI

final class RBContentsOwnershipTests: XCTestCase {
    private final class Observations: @unchecked Sendable {
        let lock = NSLock()
        let completion = DispatchSemaphore(value: 0)
        private var values: [(String, ObjectIdentifier)] = []

        func append(_ value: String) {
            lock.lock()
            values.append((value, ObjectIdentifier(Thread.current)))
            lock.unlock()
            completion.signal()
        }

        var snapshot: [(String, ObjectIdentifier)] {
            lock.lock()
            defer { lock.unlock() }
            return values
        }
    }

    private final class TrackedStyle: RBDisplayList.Style {
        let observations: Observations
        init(_ observations: Observations, builder: RBDisplayList.Builder) {
            self.observations = observations
            super.init(builder: builder, value: (), transform: .identity, hasClip: false, filterOptions: [])
        }
        deinit { observations.append("style") }
    }

    private final class TrackedItem: RBDisplayList.Item {
        let observations: Observations
        init(style: RBDisplayList.Style, observations: Observations) {
            self.observations = observations
            super.init()
            self.style = style
        }
        deinit { observations.append("item") }
    }

    func testUnrecordedStyleBelongsToMovedContentsAndOneEntryRetiresDirectly() throws {
        let observations = Observations()
        let caller = ObjectIdentifier(Thread.current)
        let list = RBDisplayList(viewport: CGRect(x: 0, y: 0, width: 32, height: 24))
        weak var style: TrackedStyle?
        do {
            let value = TrackedStyle(observations, builder: list.builder)
            style = value
            list.drawingState.pointee.addStyle(value)
        }
        XCTAssertNotNil(list.builder.contents)
        XCTAssertTrue(list.builder.layerState === list.builder.rootLayerState)
        XCTAssertEqual(list.builder.heap.withUnsafeMutablePointerToHeader { $0.pointee.entryCount }, 1)
        var moved: RBMovedDisplayListContents? = list.moveContents()
        XCTAssertTrue(try XCTUnwrap(moved).isEmpty)
        XCTAssertNil(list.drawingState.pointee.style)
        withExtendedLifetime(moved) {
            XCTAssertNotNil(style)
            XCTAssertTrue(observations.snapshot.isEmpty)
        }
        moved = nil
        XCTAssertNil(style)
        XCTAssertEqual(observations.snapshot.map(\.0), ["style"])
        XCTAssertEqual(observations.snapshot.first?.1, caller)
    }

    func testAnObjectAndARawEntryUseWorkerRetirement() throws {
        let observations = Observations()
        let caller = ObjectIdentifier(Thread.current)
        weak var style: TrackedStyle?
        weak var heap: RBHeap.Storage?
        let builder = RBDisplayList.Builder()
        do {
            let value = TrackedStyle(observations, builder: builder)
            style = value
            let owner = try XCTUnwrap(builder.contents)
            heap = owner.heap
            owner.heap.ownObject(value)
            _ = owner.heap.withUnsafeMutablePointerToHeader {
                $0.pointee.allocateSlow(byteCount: 2026, alignmentMask: 7)
            }
            XCTAssertEqual(owner.heap.withUnsafeMutablePointerToHeader { $0.pointee.entryCount }, 2)
        }
        var contents = builder.moveContents()
        contents = nil
        XCTAssertNil(contents)
        XCTAssertEqual(observations.completion.wait(timeout: .now() + 5), .success)
        XCTAssertNil(style)
        XCTAssertNil(heap)
        XCTAssertEqual(observations.snapshot.map(\.0), ["style"])
        XCTAssertNotEqual(observations.snapshot.first?.1, caller)
    }

    func testRootItemsReleaseBeforeTheirRegisteredStyleOwner() {
        let observations = Observations()
        var contents: RBDisplayList.Contents?
        do {
            let builder = RBDisplayList.Builder()
            let style = TrackedStyle(observations, builder: builder)
            let item = TrackedItem(style: style, observations: observations)
            builder.heap.ownObject(style)
            contents = builder.moveContents(taking: [item])
        }
        withExtendedLifetime(contents) { XCTAssertTrue(observations.snapshot.isEmpty) }
        contents = nil
        XCTAssertEqual(observations.snapshot.map(\.0), ["item", "style"])
    }
}
