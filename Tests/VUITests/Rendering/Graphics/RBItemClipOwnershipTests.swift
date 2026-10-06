import Foundation
import XCTest
@testable import VUI

final class RBItemClipOwnershipTests: XCTestCase {
    private final class ObservedItem: RBDisplayList.Item {
        var onDestroy: () -> Void = {}

        override func bounds(flags: RBDisplayList.BoundsFlags) -> RBRect {
            RBRect(CGRect(x: 1, y: 2, width: 3, height: 4))
        }

        override func destroy() { onDestroy() }
    }

    func testCommandRetainsTheClipUntilItsOnlyChildOwnerRetires() throws {
        var calls = 0
        weak var child: ObservedItem?
        weak var owner: RBDisplayList.ItemClip?
        var command: GraphicsContext.DrawingClip?
        do {
            let item = ObservedItem()
            item.onDestroy = { calls += 1 }
            let clip = RBDisplayList.ItemClip(item: item, alpha: 1, mode: 0)
            child = item
            owner = clip
            command = clip.drawingCommand
        }
        XCTAssertNotNil(owner)
        XCTAssertNotNil(child)
        XCTAssertEqual(calls, 0)
        XCTAssertTrue(RBDisplayList.Clip.make(try XCTUnwrap(command)) === owner)
        command = nil
        XCTAssertNil(owner)
        XCTAssertNil(child)
        XCTAssertEqual(calls, 1)
    }

    func testRetirementClearsTheItemBeforeVirtualDestruction() {
        let item = ObservedItem()
        var clip: RBDisplayList.ItemClip? = .init(item: item, alpha: 1, mode: 1)
        var calls = 0
        item.onDestroy = { [weak clip] in
            XCTAssertNotNil(clip)
            XCTAssertNil(clip?.item)
            calls += 1
        }
        clip?.destroy()
        XCTAssertNil(clip?.item)
        XCTAssertEqual(calls, 1)
        clip?.destroy()
        clip = nil
        XCTAssertEqual(calls, 1)
    }
    func testHeapRetiresChildWhileCommandAndDetachedStateKeepClipAlive() throws {
        let list = RBDisplayList(viewport: CGRect(x: 0, y: 0, width: 32, height: 24))
        let retired = DispatchSemaphore(value: 0)
        let item = ObservedItem()
        let clip = RBDisplayList.ItemClip(heap: list.builder.heap, item: item, alpha: 1, mode: 0)
        item.onDestroy = { [weak clip] in
            XCTAssertNil(clip?.item)
            retired.signal()
        }
        let command = clip.drawingCommand
        list.drawingState.pointee.push(command)
        let state = RBDrawingStateInit(list.drawingState)
        let identity = ObjectIdentifier(clip)
        let node = try XCTUnwrap(state.pointee.clip)
        XCTAssertEqual(ObjectIdentifier(node.clip), identity)
        let nodeIdentity = ObjectIdentifier(node)
        var contents: RBMovedDisplayListContents? = list.moveContents()
        withExtendedLifetime(contents) { XCTAssertNotNil(clip.item) }
        contents = nil
        XCTAssertEqual(retired.wait(timeout: .now() + 5), .success)
        XCTAssertNil(clip.item)
        // The detached State preserves its borrowed node address after the
        // Heap join. Its retired node fields must no longer be dereferenced.
        XCTAssertEqual(state.pointee.clip.map(ObjectIdentifier.init), nodeIdentity)
        XCTAssertEqual(list.ownedStateCount, 1)
        RBDrawingStateDestroy(state)
        clip.destroy()
        XCTAssertEqual(retired.wait(timeout: .now()), .timedOut)
        withExtendedLifetime((list, clip, command, item)) {}
    }

}
