import Foundation
import XCTest
@testable import VUI

final class RBClipOutputVectorTests: XCTestCase {
    private typealias ColorItem = RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Color>
    private typealias PrimitiveClip = RBDisplayList.GenericClip<RBCoverage.Primitive>
    private typealias ClipVector = RBVector<4, RBDisplayList.Clip>

    private final class ObservedColor: ColorItem {
        var onDestroy: () -> Void = {}
        override func destroy() {
            onDestroy()
            super.destroy()
        }
    }

    private final class ObservedItem: RBDisplayList.Item {
        var onDestroy: () -> Void = {}
        override func bounds(flags: RBDisplayList.BoundsFlags) -> RBRect {
            RBRect(CGRect(x: 1, y: 2, width: 3, height: 4))
        }
        override func destroy() { onDestroy() }
    }

    private final class Completion {
        let semaphore: DispatchSemaphore
        init(_ semaphore: DispatchSemaphore) { self.semaphore = semaphore }
        deinit { semaphore.signal() }
    }

    private final class Events: @unchecked Sendable {
        private let lock = NSLock()
        private var storage: [Int] = []
        func append(_ value: Int) {
            lock.lock()
            storage.append(value)
            lock.unlock()
        }
        var values: [Int] {
            lock.lock()
            defer { lock.unlock() }
            return storage
        }
    }

    // A labelled caller control exercises every output and the existing tail;
    // it does not stand in for the unconnected public LayerItem shortcut.
    private final class Emitter: RBDisplayList.Item {
        let count: Int
        private(set) var emitted: [ObjectIdentifier] = []
        init(count: Int) {
            self.count = count
            super.init()
        }
        override var canMakeClip: Bool { true }
        override func makeClip(using builder: RBDisplayList.Builder, alpha: Float, mode: UInt8,
                               into clips: inout ClipVector) {
            for index in 0..<count {
                let clip = Self.clip(index, builder: builder, alpha: alpha, mode: mode)
                emitted.append(ObjectIdentifier(clip))
                clips.append(clip)
            }
        }
        static func clip(_ index: Int, builder: RBDisplayList.Builder,
                         alpha: Float, mode: UInt8) -> PrimitiveClip {
            let rect = CGRect(x: index, y: 2, width: 3, height: 4)
            var coverage = RBCoverage.Primitive()
            coverage.kind = 2
            coverage.mode = 0
            coverage.rect = RBRect(rect)
            let command = GraphicsContext.DrawingClip(transform: .identity,
                contents: .path(Path(rect), .init(), mode == 1 ? .inverse : []))
            return PrimitiveClip(heap: builder.heap, coverage: coverage, transform: .identity,
                                 alpha: alpha, mode: mode, command: command)
        }
    }

    private func context(_ list: RBDisplayList) -> GraphicsContext {
        GraphicsContext(recording: list, environment: .init(), inputs: .init(
            sceneResources: SceneResources(), viewport: CGRect(x: -2, y: -2, width: 32, height: 32),
            contentScaleFactor: 1, resourceCommandQueue: nil))
    }

    private func source() throws -> (RBMovedDisplayListContents, ColorItem) {
        let list = RBDisplayList(viewport: CGRect(x: -2, y: -2, width: 32, height: 32))
        var drawing = context(list)
        drawing.opacity = 0.73
        drawing.fill(Path(ellipseIn: CGRect(x: 1.25, y: 2.5, width: 24, height: 24)),
                     with: .color(.sRGB, red: 1, green: 0.2, blue: 0.3, opacity: 0.6))
        let contents = list.moveContents()
        return (contents, try XCTUnwrap(contents.contents?.rootLayer.singleItem as? ColorItem))
    }

    private func registered(_ clip: RBDisplayList.Clip, in heap: RBHeap.Storage) -> Bool {
        heap.withUnsafeMutablePointerToHeader { header in
            var node = header.pointee.head
            let value = Unmanaged.passUnretained(clip).toOpaque()
            while let current = node {
                if current.pointee.kind == .object, current.pointee.value == value { return true }
                node = current.pointee.next
            }
            return false
        }
    }

    private func check(_ clip: PrimitiveClip, mode: UInt8, file: StaticString = #filePath, line: UInt = #line) {
        let coverage = clip.coverage
        let fields = [coverage.rect.origin.x, coverage.rect.origin.y,
            coverage.rect.size.x, coverage.rect.size.y, coverage.cornerRadii.x,
            coverage.cornerRadii.y, coverage.cornerRadii.z, coverage.cornerRadii.w,
            coverage.aspect, coverage.strokeWidth, coverage.blurDistance].map(\.bitPattern)
        XCTAssertEqual(fields, [1067450368, 1075838976, 1103101952, 1103101952,
            1094713344, 1094713344, 1094713344, 1094713344, 1065353216, 0, 0], file: file, line: line)
        XCTAssertEqual([coverage.kind, coverage.mode, coverage.flags], [5, 0, 0], file: file, line: line)
        XCTAssertEqual(clip.alpha.bitPattern, 1049153684, file: file, line: line)
        XCTAssertEqual(clip.mode, mode, file: file, line: line)
        XCTAssertEqual(clip.flags, 0, file: file, line: line)
        let bounds = [clip.bounds.origin.x, clip.bounds.origin.y, clip.bounds.size.x, clip.bounds.size.y].map(\.bitPattern)
        XCTAssertEqual(bounds, mode == 0 ? Array(fields.prefix(4)) : [0xfeffffff, 0xfeffffff, 0x7f7fffff, 0x7f7fffff], file: file, line: line)
        XCTAssertEqual(clip.transform, .identity, file: file, line: line)
    }

    func testRecordedColorCopiesAppendIntoExistingVector() throws {
        let (contents, original) = try source()
        for (control, count) in [1, 4, 5, 7, 10, 17].enumerated() {
            let builder = RBDisplayList.Builder()
            var clips = ClipVector()
            defer {
                for index in 0..<clips.count { clips[index].release() }
            }
            var identities: [ObjectIdentifier] = []
            for index in 0..<count {
                let item = original.copy(using: builder)
                let capacity = clips.capacity
                item.makeClip(using: builder, alpha: 0.61, mode: UInt8(control % 2), into: &clips)
                XCTAssertNil(item.recording)
                XCTAssertEqual(clips.count, index + 1)
                XCTAssertEqual(clips.isInline, index < 4)
                if index == capacity {
                    XCTAssertGreaterThanOrEqual(clips.capacity, max(index + 1, capacity + capacity / 2))
                } else { XCTAssertEqual(clips.capacity, capacity) }
                let value = try XCTUnwrap(clips[index] as? PrimitiveClip)
                XCTAssertFalse(registered(value, in: builder.heap))
                check(value, mode: UInt8(control % 2))
                identities.append(ObjectIdentifier(value))
                XCTAssertEqual(Set(identities).count, identities.count)
                for prior in 0...index { XCTAssertEqual(ObjectIdentifier(clips[prior]), identities[prior]) }
            }
            XCTAssertNotNil(original.recording)
            XCTAssertEqual(original.alpha.bitPattern, 14807)
            withExtendedLifetime(builder) {}
        }
        withExtendedLifetime(contents) {}
    }

    func testResultIsPublishedBeforeColorItemDestruction() throws {
        let (contents, original) = try source()
        let builder = RBDisplayList.Builder()
        let item = ObservedColor(coverage: original.coverage, fill: original.fill,
                                 transform: original.transform, clip: original.clip)
        item.recording = original.recording
        item.alpha = original.alpha
        var clips = ClipVector()
        var calls = 0
        withUnsafeMutablePointer(to: &clips) { pointer in
            item.onDestroy = {
                XCTAssertEqual(pointer.pointee.count, 1)
                XCTAssertNotNil(item.recording)
                calls += 1
            }
            item.makeClip(using: builder, alpha: 0.61, mode: 0, into: &pointer.pointee)
            item.onDestroy = {}
        }
        XCTAssertEqual(calls, 1)
        XCTAssertNil(item.recording)
        check(try XCTUnwrap(clips[0] as? PrimitiveClip), mode: 0)
        clips[0].release()
        withExtendedLifetime((contents, builder)) {}
    }

    func testReceivingCallerMaterializesAllOutputsAndPreservesTail() throws {
        for count in [0, 1, 5, 17] {
            let builder = RBDisplayList.Builder()
            let tail = Emitter.clip(-10, builder: builder, alpha: 1, mode: 0)
            builder.heap.ownObject(tail)
            let item = Emitter(count: count)
            var returned: RBDisplayList.ClipList?
            weak var cacheHeap: RBHeap.Storage?
            do {
                let transform = RBDisplayList.CachedTransform(builder: builder)
                cacheHeap = transform.heap
                let end = transform.makeClipList(value: tail, next: nil)
                returned = transform.makeClipList(from: item, alpha: 0.5, mode: 1, next: end)
                if count == 0 { XCTAssertTrue(returned === end) }
                var node = returned
                var values: [RBDisplayList.Clip] = []
                while let current = node, current !== end {
                    XCTAssertFalse(registered(current.value, in: builder.heap))
                    values.append(current.value)
                    builder.heap.ownObject(current.value)
                    node = current.next
                }
                XCTAssertTrue(node === end)
                XCTAssertEqual(values.map(ObjectIdentifier.init), item.emitted.reversed())
                for value in values {
                    XCTAssertEqual((value as? PrimitiveClip)?.alpha, 0.5)
                    XCTAssertEqual(value.mode, 1)
                }
                withExtendedLifetime(transform) {}
            }
            XCTAssertNil(cacheHeap)
            // Surviving node wrappers identify the list after cache retirement;
            // its arena fields must not be dereferenced after that point.
            XCTAssertNotNil(returned)
            withExtendedLifetime((returned, builder, tail)) {}
        }
    }

    func testVectorDoesNotLeaseRegisteredHeapOrRetireItemPayloads() throws {
        let builder = RBDisplayList.Builder()
        let done = DispatchSemaphore(value: 0)
        builder.heap.ownResource(Completion(done))
        weak let heap = builder.heap
        let events = Events()
        var clips = ClipVector()
        for index in 0..<5 {
            let item = ObservedItem()
            item.makeClip(using: builder, alpha: 0.61, mode: 0, into: &clips)
            let clip = try XCTUnwrap(clips[index] as? RBDisplayList.ItemClip)
            item.onDestroy = { [weak clip] in
                XCTAssertNil(clip?.item)
                events.append(index)
            }
            builder.heap.ownObject(clip)
        }
        XCTAssertTrue(events.values.isEmpty)
        var contents = builder.moveContents()
        withExtendedLifetime(contents) {}
        contents = nil
        XCTAssertEqual(done.wait(timeout: .now() + 5), .success)
        for _ in 0..<100 where heap != nil { Thread.sleep(forTimeInterval: 0.001) }
        XCTAssertNil(heap)
        XCTAssertEqual(events.values, [4, 3, 2, 1, 0])
        XCTAssertEqual(clips.count, 5)
        for index in 0..<clips.count { XCTAssertTrue(clips[index].isRetired) }
        withExtendedLifetime(builder) {}
    }
}
