import Foundation
import XCTest
@testable import VUI

final class RBClipStateReceivingTests: XCTestCase {
    private final class Completion {
        let done: DispatchSemaphore
        init(_ done: DispatchSemaphore) { self.done = done }
        deinit { done.signal() }
    }
    private let viewport = CGRect(x: 0, y: 0, width: 32, height: 24)

    private func context(_ list: RBDisplayList) -> GraphicsContext {
        GraphicsContext(recording: list, environment: .init(), inputs: .init(
            sceneResources: SceneResources(), viewport: viewport,
            contentScaleFactor: 1, resourceCommandQueue: nil))
    }

    func testReceivedLayerClipOutlivesItsSourceHeapWithoutSharingTheChild() throws {
        let source = RBDisplayList(viewport: viewport)
        let done = DispatchSemaphore(value: 0)
        source.builder.heap.ownResource(Completion(done))
        var input = context(source)
        input.clipToLayer(opacity: 0.61) { child in
            child.fill(Path(CGRect(x: 2, y: 3, width: 8, height: 7)), with: .color(.red))
            child.fill(Path(CGRect(x: 12, y: 4, width: 9, height: 8)), with: .color(.blue))
        }
        let original = try XCTUnwrap(input.storage.state.pointee.clip?.clip as? RBDisplayList.LayerClip)
        let sourceLayer = try XCTUnwrap(original.contents.rootLayer)
        weak var sourceHeap = source.builder.heap
        let destination = RBDisplayList(viewport: viewport)
        var received = context(destination)
        received.receiveClip(input.storage.state.pointee.clip)
        let node = try XCTUnwrap(received.storage.state.pointee.clip)
        let clip = try XCTUnwrap(node.clip as? RBDisplayList.LayerClip)
        XCTAssertFalse(clip.ownsScopedPayload)
        XCTAssertFalse(clip.contents.rootLayer === sourceLayer)
        XCTAssertEqual(clip.opacity, Float(0.61))
        var moved: RBMovedDisplayListContents? = source.moveContents()
        withExtendedLifetime(moved) {}
        moved = nil
        XCTAssertEqual(done.wait(timeout: .now() + 5), .success)
        for _ in 0..<100 where sourceHeap != nil { Thread.sleep(forTimeInterval: 0.001) }
        XCTAssertNil(sourceHeap)
        XCTAssertTrue(original.isRetired)
        XCTAssertFalse(clip.isRetired)
        XCTAssertEqual(clip.contents.items.count, 2)
        XCTAssertEqual(clip.contents.items.map(\.alpha), [1, 1])
        XCTAssertEqual(received.recordedClips.count, 1)
        withExtendedLifetime((input, source, received, destination, clip)) {}
    }

    func testReceivingDetachesStateAndCopiesFieldsIntoTheSharedDestination() throws {
        let source = RBDisplayList(viewport: viewport)
        var input = context(source)
        input.clip(to: Path(ellipseIn: CGRect(x: 2, y: 3, width: 14, height: 12)))
        let original = try XCTUnwrap(input.storage.state.pointee.clip)
        let destination = RBDisplayList(viewport: viewport)
        var receiving = context(destination)
        let alias = receiving
        receiving.receiveClip(input.storage.state.pointee.clip)
        let copy = try XCTUnwrap(receiving.storage.state.pointee.clip)
        XCTAssertFalse(alias.hasRecordedClips)
        XCTAssertTrue(receiving.hasRecordedClips)
        XCTAssertNil(alias.storage.state.pointee.clip)
        XCTAssertTrue(receiving.storage.shared === alias.storage.shared)
        XCTAssertFalse(receiving.storage.state == alias.storage.state)
        XCTAssertFalse(copy === original)
        XCTAssertFalse(copy.clip === original.clip)
        XCTAssertFalse(copy.clip.ownsScopedPayload)
        XCTAssertEqual(copy.bounds, original.bounds)
        receiving.receiveClip(nil)
        XCTAssertEqual(receiving.recordedClipCount, 0)
        XCTAssertEqual(input.recordedClipCount, input.recordedClips.count)
        XCTAssertFalse(receiving.hasRecordedClips)
        XCTAssertTrue(input.hasRecordedClips)
        XCTAssertNil(receiving.storage.state.pointee.clip)
        XCTAssertFalse(copy.clip.isRetired, "Unlinking a node does not retire its registered Clip")
        withExtendedLifetime((input, source, receiving, alias, destination)) {}
    }

    func testFilterCaptureBorrowsTheExactClipPrefixAndPreservesTheAlias() throws {
        let list = RBDisplayList(viewport: viewport)
        var drawing = context(list)
        drawing.clip(to: Path(CGRect(x: 1, y: 2, width: 20, height: 18)))
        let first = try XCTUnwrap(drawing.storage.state.pointee.clip)
        drawing.clip(to: Path(ellipseIn: CGRect(x: 3, y: 4, width: 12, height: 10)))
        let prefix = try XCTUnwrap(drawing.storage.state.pointee.clip)
        let alias = drawing
        drawing.addFilter(.blur(radius: 2))
        let style = try XCTUnwrap(drawing.storage.state.pointee.style)
        XCTAssertTrue(style.clip === prefix)
        XCTAssertTrue(style.clip?.next === first)
        XCTAssertNil(drawing.storage.state.pointee.clip)
        XCTAssertTrue(alias.storage.state.pointee.clip === prefix)
        XCTAssertEqual(alias.recordedClipCount, 2)
        XCTAssertEqual(drawing.recordedClipCount, 0)
        XCTAssertNil(alias.storage.state.pointee.style)
        XCTAssertEqual(style.clips.count, 2)
        withExtendedLifetime((drawing, alias, list)) {}
    }

    func testTypedReplacementPreservesPrefixAndSurvivesSourceRetirement() throws {
        let source = RBDisplayList(viewport: viewport)
        let done = DispatchSemaphore(value: 0)
        source.builder.heap.ownResource(Completion(done))
        var input = context(source)
        input.clipToLayer { child in
            child.fill(Path(CGRect(x: 2, y: 3, width: 8, height: 7)), with: .color(.red))
            child.fill(Path(CGRect(x: 12, y: 4, width: 9, height: 8)), with: .color(.blue))
        }
        let original = try XCTUnwrap(input.storage.state.pointee.clip?.clip as? RBDisplayList.LayerClip)
        let destination = RBDisplayList(viewport: viewport)
        var drawing = context(destination)
        drawing.clip(to: Path(CGRect(x: 1, y: 2, width: 20, height: 18)))
        let prefix = try XCTUnwrap(drawing.storage.state.pointee.clip)
        drawing.clip(to: Path(CGRect(x: 2, y: 3, width: 18, height: 16)))
        drawing.storage.state.pointee.replaceLastClip(with: original)
        XCTAssertEqual(drawing.recordedClipCount, 2)
        XCTAssertEqual(drawing.recordedClipCount, drawing.recordedClips.count)
        XCTAssertTrue(drawing.storage.state.pointee.clip?.next === prefix)
        XCTAssertTrue(drawing.storage.state.pointee.clip?.next?.clip === prefix.clip)
        let copy = try XCTUnwrap(drawing.storage.state.pointee.clip?.clip as? RBDisplayList.LayerClip)
        XCTAssertFalse(copy.ownsScopedPayload)
        XCTAssertFalse(copy.contents.rootLayer === original.contents.rootLayer)
        XCTAssertEqual(original.contents.items.count, 2, "Receiving preserves its source before retirement")
        var moved: RBMovedDisplayListContents? = source.moveContents()
        withExtendedLifetime(moved) {}
        moved = nil
        XCTAssertEqual(done.wait(timeout: .now() + 5), .success)
        XCTAssertTrue(original.isRetired)
        XCTAssertFalse(copy.isRetired)
        XCTAssertEqual(copy.contents.items.count, 2)
        withExtendedLifetime((source, input, destination, drawing)) {}
    }

    func testStateOwnsFreshStyleCaptureWhilePreparedInstallationPreservesItsHeader() throws {
        let list = RBDisplayList(viewport: viewport)
        let state = list.drawingState
        state.pointee.transform = .init(translationX: 3, y: 4)
        state.pointee.push(.init(transform: .identity,
            contents: .path(Path(CGRect(x: 1, y: 2, width: 20, height: 18)), .init(), [])))
        let prefix = try XCTUnwrap(state.pointee.clip)
        let style = RBDisplayList.FilterStyle(builder: list.builder,
            filter: RBFilter.GaussianBlur(radius: 2, options: []),
            transform: .identity, hasClip: false, filterOptions: [])
        state.pointee.addStyle(style)
        XCTAssertEqual(style.transform, state.pointee.transform)
        XCTAssertTrue(style.clip === prefix)
        XCTAssertTrue(style.hasClip)
        XCTAssertNil(state.pointee.clip)
        XCTAssertTrue(state.pointee.style === style)
        let prepared = RBDisplayList.FilterStyle(builder: list.builder,
            filter: RBFilter.GaussianBlur(radius: 3, options: []),
            transform: .init(scaleX: 2, y: 3), hasClip: false, filterOptions: [])
        state.pointee.installPreparedStyle(prepared)
        XCTAssertEqual(prepared.transform, .init(scaleX: 2, y: 3))
        XCTAssertNil(prepared.clip)
        XCTAssertFalse(prepared.hasClip)
        XCTAssertTrue(prepared.next === style)
        XCTAssertTrue(state.pointee.style === prepared)
        withExtendedLifetime(list) {}
    }

    func testTypedOperandsKeepRecordingOrderAndStoredPrimitiveAlpha() throws {
        let list = RBDisplayList(viewport: viewport)
        let state = list.drawingState
        state.pointee.push(.init(transform: .identity,
            contents: .path(Path(CGRect(x: 1, y: 2, width: 20, height: 18)), .init(), []), alpha: 0.375))
        let first = try XCTUnwrap(state.pointee.clip?.clip)
        state.pointee.push(.init(transform: .identity,
            contents: .path(Path(ellipseIn: CGRect(x: 3, y: 4, width: 12, height: 10)), .init(), []), alpha: 0.625))
        let second = try XCTUnwrap(state.pointee.clip?.clip)
        let values = state.pointee.recordedClipValues
        XCTAssertEqual(values.count, 2)
        XCTAssertTrue(values[0] === first)
        XCTAssertTrue(values[1] === second)
        XCTAssertEqual(values.map { $0.drawingCommand.alpha }, [0.375, 0.625])
        let style = RBDisplayList.FilterStyle(builder: list.builder,
            filter: RBFilter.GaussianBlur(radius: 2, options: []),
            transform: .identity, hasClip: false, filterOptions: [])
        state.pointee.addStyle(style)
        XCTAssertTrue(style.clipValues[0] === first)
        XCTAssertTrue(style.clipValues[1] === second)
        XCTAssertTrue(state.pointee.recordedClipValues.isEmpty)
        withExtendedLifetime(list) {}
    }

    func testTypedSingleClipReceivingPreservesTailAndCachesOneCopy() throws {
        let source = RBDisplayList(viewport: viewport)
        var input = context(source)
        input.clip(to: Path(ellipseIn: CGRect(x: 2, y: 3, width: 14, height: 12)))
        let sourceNode = try XCTUnwrap(input.storage.state.pointee.clip)
        let destination = RBDisplayList(viewport: viewport)
        var drawing = context(destination)
        drawing.clip(to: Path(CGRect(x: 1, y: 2, width: 20, height: 18)))
        let tail = try XCTUnwrap(drawing.storage.state.pointee.clip)
        let cache = RBDisplayList.CachedTransform(builder: destination.builder)
        let first = try XCTUnwrap(cache.transformClip(sourceNode.clip, tail: tail))
        let second = try XCTUnwrap(cache.transformClip(sourceNode.clip, tail: tail))
        XCTAssertTrue(first.next === tail)
        XCTAssertTrue(second.next === tail)
        XCTAssertFalse(first === second)
        XCTAssertTrue(first.clip === second.clip)
        let whole = try XCTUnwrap(cache.transformClip(sourceNode, includeOuter: false))
        XCTAssertTrue(whole.clip === first.clip)
        let count = destination.builder.heap.withUnsafeMutablePointerToHeader { header in
            var node = header.pointee.head
            var objects = 0
            while let current = node {
                if current.pointee.kind == .object { objects += 1 }
                node = current.pointee.next
            }
            return objects
        }
        XCTAssertEqual(count, 2, "The existing tail and one copied Clip register exactly once")
        withExtendedLifetime((source, input, destination, drawing, cache)) {}
    }
}
