import Foundation
import XCTest
@testable import VUI

final class RBClipStyleOwnershipTests: XCTestCase {
    private func command(_ rect: CGRect) -> GraphicsContext.DrawingClip {
        .init(transform: .identity, contents: .path(Path(rect), .init(antialiased: false), []))
    }

    private func objects(_ heap: RBHeap.Storage) -> [UnsafeMutableRawPointer] {
        heap.withUnsafeMutablePointerToHeader {
            var result: [UnsafeMutableRawPointer] = []
            var current = $0.pointee.head
            while let entry = current {
                if entry.pointee.kind == .object { result.append(entry.pointee.value) }
                current = entry.pointee.next
            }
            return result
        }
    }

    private func pointer(_ object: AnyObject) -> UnsafeMutableRawPointer {
        Unmanaged.passUnretained(object).toOpaque()
    }

    func testSourceClipElisionAndHeapRegistration() throws {
        let rect = CGRect(x: 1, y: 2, width: 12, height: 10)
        let empty = CGRect(x: 4, y: 5, width: 0, height: 0)
        // Clip order for profiles 0 and 2 is empty->rect, empty->rect, rect->empty, rect->rect.
        let expectedEntries = [2, 1, 2, 2]
        let expectedNodes = [2, 1, 1, 2]
        for scenario in 0..<4 {
            let list = RBDisplayList(viewport: CGRect(x: 0, y: 0, width: 32, height: 24))
            list.builder.setProfile(.init(rawValue: scenario == 0 ? 0 : 2))
            list.drawingState.pointee.push(command(scenario < 2 ? empty : rect))
            weak let first = list.drawingState.pointee.clip?.clip
            list.drawingState.pointee.push(command(scenario == 2 ? empty : rect))
            var clips: [RBDisplayList.Clip] = []
            var node = list.drawingState.pointee.clip
            while let value = node {
                clips.append(value.clip)
                node = value.next
            }
            XCTAssertEqual(clips.count, expectedNodes[scenario], "case=\(scenario)")
            let registered = objects(list.builder.heap)
            XCTAssertEqual(registered.count, expectedEntries[scenario], "case=\(scenario)")
            XCTAssertNotNil(first, "An unlinked Clip still belongs to its Contents")
            for clip in clips { XCTAssertTrue(registered.contains(pointer(clip))) }
            if scenario == 1 { XCTAssertTrue(clips.first === first) }
            if scenario == 2 { XCTAssertFalse(clips.first === first) }
        }
    }

    func testCopiedStyleAndItemClipShareRegisteredCopiesWithinEachReplay() throws {
        let source = RBDisplayList(viewport: CGRect(x: 0, y: 0, width: 32, height: 24))
        source.drawingState.pointee.push(command(CGRect(x: 1, y: 2, width: 12, height: 10)))
        let style = RBDisplayList.FilterStyle(builder: source.builder, filter: RBFilter.GaussianBlur(radius: 2, options: []),
            transform: .identity, hasClip: true, filterOptions: [])
        style.clip = source.drawingState.pointee.clip
        source.drawingState.pointee.addStyle(style)
        source.drawingState.pointee.push(command(CGRect(x: 2, y: 3, width: 8, height: 6)))
        let builder = RBDisplayList.Builder()
        let transform = VUI.CGAffineTransform(translationX: 2.25, y: 1.5)
        var previousStyle: RBDisplayList.Style?
        var previousClip: RBDisplayList.ClipNode?
        for replay in 0..<2 {
            let cache = RBDisplayList.CachedTransform(builder: builder, transform: transform)
            let copiedStyle = try XCTUnwrap(cache.transformStyle(style))
            let copiedClip = try XCTUnwrap(cache.transformClip(source.drawingState.pointee.clip))
            // State.addStyle transfers the prefix into Style. The later
            // direct State clip is a separate chain, rather than repeating it.
            XCTAssertNil(copiedClip.next)
            XCTAssertFalse(copiedClip.clip === copiedStyle.clip?.clip)
            XCTAssertFalse(copiedStyle === style)
            XCTAssertFalse(copiedStyle.clip?.clip === style.clip?.clip)
            XCTAssertFalse(copiedStyle === previousStyle)
            XCTAssertFalse(copiedClip === previousClip)
            let registered = objects(builder.heap)
            XCTAssertEqual(registered.count, 3 * (replay + 1))
            XCTAssertEqual(Array(registered.prefix(3)),
                [pointer(copiedClip.clip), pointer(copiedStyle), pointer(try XCTUnwrap(copiedStyle.clip?.clip))])
            XCTAssertTrue(cache.transformStyle(style) === copiedStyle)
            XCTAssertTrue(cache.transformClip(source.drawingState.pointee.clip) === copiedClip)
            XCTAssertEqual(objects(builder.heap), registered, "Cache hits must not register again")
            previousStyle = copiedStyle
            previousClip = copiedClip
        }
        XCTAssertEqual(objects(source.builder.heap).count, 3)
    }

    private final class TrackedStyle: RBDisplayList.Style {
        let completion: DispatchSemaphore
        init(builder: RBDisplayList.Builder, completion: DispatchSemaphore) {
            self.completion = completion
            super.init(builder: builder, value: (), transform: .identity, hasClip: false, filterOptions: [])
        }
        override func copy(using builder: RBDisplayList.Builder) -> RBDisplayList.Style {
            TrackedStyle(builder: builder, completion: completion)
        }
        deinit { completion.signal() }
    }

    func testStyleMissConsumesOuterClipFlagAndHitPreservesIt() throws {
        let sourceBuilder = RBDisplayList.Builder()
        defer { withExtendedLifetime(sourceBuilder) {} }
        let source = TrackedStyle(builder: sourceBuilder, completion: DispatchSemaphore(value: 0))
        let receiver = TrackedStyle(builder: sourceBuilder, completion: DispatchSemaphore(value: 0))
        sourceBuilder.heap.ownObject(source)
        sourceBuilder.heap.ownObject(receiver)
        let outer = RBDisplayList.ClipNode(
            clip: .make(command(CGRect(x: 0, y: 0, width: 20, height: 18))), next: nil)
        let builder = RBDisplayList.Builder()
        let cache = RBDisplayList.CachedTransform(builder: builder,
            outerStyle: receiver, outerClip: outer)
        var flag = true
        let copied = try XCTUnwrap(cache.transformStyle(source, clip: &flag))
        XCTAssertFalse(flag)
        XCTAssertTrue(copied.next === receiver)
        XCTAssertTrue(copied.clip === outer)
        flag = true
        XCTAssertTrue(cache.transformStyle(source, clip: &flag) === copied)
        XCTAssertTrue(flag)
        XCTAssertEqual(objects(builder.heap), [pointer(copied)])
        var excluded = false
        let withoutOuter = try XCTUnwrap(cache.transformStyle(source, clip: &excluded))
        XCTAssertFalse(withoutOuter === copied)
        XCTAssertNil(withoutOuter.next)
        XCTAssertNil(withoutOuter.clip)
        XCTAssertFalse(excluded)
        XCTAssertNil(cache.transformStyle(nil, clip: &excluded))
        let first = RBDisplayList.Item()
        first.style = source
        let fresh = RBDisplayList.CachedTransform(builder: builder, outerStyle: receiver, outerClip: outer)
        first.applyTransform(fresh, applyingOuterState: true)
        XCTAssertNil(first.clip)
        XCTAssertTrue(first.style?.clip === outer)
        let second = RBDisplayList.Item()
        second.style = source
        second.applyTransform(fresh, applyingOuterState: true)
        XCTAssertTrue(second.style === first.style)
        XCTAssertTrue(second.clip === outer)
    }

    private final class WeakStyle {
        weak var value: RBDisplayList.Style?
    }

    @inline(never)
    private func scopeCopiedStyle(_ source: TrackedStyle, completion: DispatchSemaphore) throws -> WeakStyle {
        let list = RBDisplayList(viewport: CGRect(x: 0, y: 0, width: 32, height: 24))
        let copy = WeakStyle()
        do {
            let cache = RBDisplayList.CachedTransform(builder: list.builder)
            copy.value = try XCTUnwrap(cache.transformStyle(source))
        }
        let moved = list.moveContents()
        withExtendedLifetime((source, moved)) {
            XCTAssertNotNil(copy.value)
            XCTAssertEqual(completion.wait(timeout: .now()), .timedOut)
        }
        return copy
    }

    func testCopiedStyleOutlivesItsCacheUntilMovedContentsRetires() throws {
        let done = DispatchSemaphore(value: 0)
        let sourceBuilder = RBDisplayList.Builder()
        defer { withExtendedLifetime(sourceBuilder) {} }
        let source = TrackedStyle(builder: sourceBuilder, completion: done)
        sourceBuilder.heap.ownObject(source)
        // A function boundary ends every temporary owner in optimized builds.
        let copy = try scopeCopiedStyle(source, completion: done)
        XCTAssertEqual(done.wait(timeout: .now() + 5), .success)
        XCTAssertNil(copy.value)
        withExtendedLifetime(source) {}
    }
}
