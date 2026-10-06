import Foundation
import XCTest
@testable import VUI

final class RBClipNodeArenaTests: XCTestCase {
    private func command(_ rect: CGRect) -> GraphicsContext.DrawingClip {
        .init(transform: .identity, contents: .path(Path(rect), .init(antialiased: false), []))
    }

    private func resident<Value>(_ pointer: UnsafeMutablePointer<Value>, in heap: RBHeap.Storage,
                                 file: StaticString = #filePath, line: UInt = #line) {
        let address = UInt(bitPattern: pointer)
        let size = UInt(MemoryLayout<Value>.stride)
        let found = heap.withUnsafeMutablePointers { header, inline in
            let start = UInt(bitPattern: inline)
            if start <= address && address + size <= start + UInt(heap.capacity) { return true }
            var entry = header.pointee.head
            while let node = entry {
                let value = node.pointee
                let start = UInt(bitPattern: value.value)
                if value.kind == .allocation && start <= address && address + size <= start + 4096 { return true }
                entry = value.next
            }
            return false
        }
        XCTAssertTrue(found, "Consumed node fields must reside in their allocating arena", file: file, line: line)
    }

    private func objects(in heap: RBHeap.Storage) -> Int {
        heap.withUnsafeMutablePointerToHeader { header in
            var count = 0
            var entry = header.pointee.head
            while let node = entry {
                if node.pointee.kind == .object { count += 1 }
                entry = node.pointee.next
            }
            return count
        }
    }

    func testStateNodesUseContentsArenaAndPreserveCapturedPrefixes() throws {
        let list = RBDisplayList(viewport: CGRect(x: 0, y: 0, width: 32, height: 24))
        list.drawingState.pointee.push(command(CGRect(x: 1, y: 2, width: 20, height: 18)))
        let captured = list.drawingState.pointee
        let first = try XCTUnwrap(captured.clip)
        list.drawingState.pointee.push(command(CGRect(x: 3, y: 4, width: 10, height: 8)))
        let second = try XCTUnwrap(list.drawingState.pointee.clip)
        resident(first.value, in: list.builder.heap)
        resident(second.value, in: list.builder.heap)
        XCTAssertTrue(second.next === first)
        XCTAssertTrue(captured.clip === first)
        XCTAssertEqual(first.bounds.cgRect, CGRect(x: 1, y: 2, width: 20, height: 18))
        XCTAssertEqual(second.bounds.cgRect, CGRect(x: 3, y: 4, width: 10, height: 8))
        XCTAssertTrue(second.isRectangular)
        XCTAssertEqual(objects(in: list.builder.heap), 2, "Only concrete Clips register destructors")
        // Verify the consumer reads the actual resident fields, rather than a
        // second wrapper snapshot carrying equivalent values.
        second.value.pointee = .init(next: first.value, clip: .passUnretained(first.clip),
            bounds: first.bounds, isRectangular: false)
        XCTAssertTrue(second.clip === first.clip)
        XCTAssertEqual(second.bounds, first.bounds)
        XCTAssertFalse(second.isRectangular)
        withExtendedLifetime(list) {}
    }

    func testCopyListUsesIndependentCacheArenaWithoutLeasingIt() throws {
        let builder = RBDisplayList.Builder()
        let source = RBDisplayList.Clip.make(command(CGRect(x: 1, y: 2, width: 12, height: 10)))
        var cache: RBDisplayList.CachedTransform? = .init(builder: builder)
        weak var cacheHeap = cache!.heap
        let list = try XCTUnwrap(source.registeredCopy(using: cache!, tail: nil, inverse: false))
        let value = try XCTUnwrap(list.clipValue)
        resident(value, in: cache!.heap)
        XCTAssertFalse(cache!.heap === builder.heap)
        XCTAssertEqual(objects(in: cache!.heap), 0)
        XCTAssertEqual(objects(in: builder.heap), 1)
        let copy = list.value
        XCTAssertFalse(copy === source)
        XCTAssertNil(list.next)
        cache = nil
        XCTAssertNil(cacheHeap, "A retained copy-list cursor must not lease its cache arena")
        XCTAssertFalse(copy.isRetired, "Concrete copied fields still belong to receiving Contents")
        XCTAssertEqual(copy.bounds, source.bounds)
        withExtendedLifetime((builder, list)) {}
    }

    func testAccumulatedCopyNodesSurviveCacheRetirementWithoutOwningContents() throws {
        let source = RBDisplayList(viewport: CGRect(x: 0, y: 0, width: 32, height: 24))
        source.drawingState.pointee.push(command(CGRect(x: 1, y: 2, width: 20, height: 18)))
        let builder = RBDisplayList.Builder()
        var cache: RBDisplayList.CachedTransform? = .init(builder: builder,
            transform: .init(translationX: 2, y: 3))
        weak var cacheHeap = cache!.heap
        weak var contentsHeap = builder.heap
        let node = try XCTUnwrap(cache!.transformClip(source.drawingState.pointee.clip))
        resident(node.value, in: builder.heap)
        let copy = node.clip
        cache = nil
        XCTAssertNil(cacheHeap)
        XCTAssertNotNil(contentsHeap)
        XCTAssertEqual(node.bounds.cgRect, CGRect(x: 3, y: 5, width: 20, height: 18))
        var contents = builder.moveContents()
        withExtendedLifetime(contents) {}
        contents = nil
        let deadline = Date().addingTimeInterval(5)
        while contentsHeap != nil && Date() < deadline { Thread.sleep(forTimeInterval: 0.005) }
        XCTAssertNil(contentsHeap, "A retained accumulated node must not lease Contents")
        XCTAssertTrue(copy.isRetired)
        withExtendedLifetime((source, builder, node)) {}
    }

    func testJoinedPrefixesUseReceivingContentsArena() throws {
        let list = RBDisplayList(viewport: CGRect(x: 0, y: 0, width: 32, height: 24))
        list.drawingState.pointee.push(command(CGRect(x: 0, y: 0, width: 30, height: 22)))
        let first = try XCTUnwrap(list.drawingState.pointee.clip)
        list.drawingState.pointee.push(command(CGRect(x: 2, y: 3, width: 14, height: 12)))
        let head = try XCTUnwrap(list.drawingState.pointee.clip)
        let joined = try XCTUnwrap(list.builder.joinClipLists(head, first))
        resident(joined.value, in: list.builder.heap)
        resident(try XCTUnwrap(joined.next).value, in: list.builder.heap)
        XCTAssertEqual(objects(in: list.builder.heap), 2)
        XCTAssertTrue(joined.next?.next === first)
        XCTAssertEqual(joined.bounds, head.bounds)
        withExtendedLifetime(list) {}
    }
}
