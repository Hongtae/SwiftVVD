import Foundation
import XCTest
@testable import VUI

final class RBLayerPayloadLifetimeTests: XCTestCase {
    private final class Events: @unchecked Sendable {
        let completion = DispatchSemaphore(value: 0)
        private let lock = NSLock()
        private var values: [String] = []

        func append(_ value: String) {
            lock.lock()
            values.append(value)
            lock.unlock()
        }

        var snapshot: [String] {
            lock.lock()
            defer { lock.unlock() }
            return values
        }
    }

    private final class Item: RBDisplayList.Item {
        let name: String
        let events: Events
        init(_ name: String, _ events: Events) {
            self.name = name
            self.events = events
            super.init()
        }
        override func destroy() { events.append(name) }
        override func bounds(flags: RBDisplayList.BoundsFlags) -> RBRect {
            RBRect(CGRect(x: 1, y: 2, width: 3, height: 4))
        }
    }

    private final class Filter: RBDisplayList.LayerFilter {
        let name: String
        let events: Events
        init(_ name: String, _ events: Events) {
            self.name = name
            self.events = events
        }
        override func destroy() { events.append(name) }
    }

    private final class HeapCompletion {
        let events: Events
        init(_ events: Events) { self.events = events }
        deinit {
            events.append("heap")
            events.completion.signal()
        }
    }

    func testContentsRetiresSurvivingRootAndNestedWrappersBeforeHeapCleanup() throws {
        for deferred in [false, true] {
            let events = Events()
            let first = Item("first", events)
            let nested = Item("nested", events)
            let last = Item("last", events)
            let child = RBDisplayList.Layer(taking: [nested])
            let group = RBDisplayList.LayerItem(layer: child, profile: .init(rawValue: 2))
            let filter = Filter("filter", events)
            let lastFilter = Filter("lastFilter", events)
            let builder = RBDisplayList.Builder()
            builder.heap.ownObject(HeapCompletion(events))
            let root = try XCTUnwrap(builder.contents?.rootLayer)
            root.appendItem(first)
            root.appendItem(group)
            root.appendItem(last)
            root.appendFilter(filter)
            root.appendFilter(lastFilter)
            if deferred {
                _ = builder.heap.withUnsafeMutablePointerToHeader {
                    $0.pointee.allocateSlow(byteCount: 2026, alignmentMask: 7)
                }
            }
            var contents = builder.moveContents()
            withExtendedLifetime(contents) { XCTAssertTrue(events.snapshot.isEmpty) }
            contents = nil
            XCTAssertNil(contents)
            XCTAssertEqual(events.completion.wait(timeout: .now() + 5), .success)
            XCTAssertEqual(events.snapshot, ["first", "nested", "last", "filter", "lastFilter", "heap"])
            XCTAssertNil(group.layer)
            XCTAssertTrue(root.isEmpty)
            XCTAssertTrue(child.isEmpty)
            XCTAssertNil(root.firstFilter)
            XCTAssertNil(first.next)
            XCTAssertNil(group.next)
            XCTAssertNil(filter.next)
            withExtendedLifetime((root, child, first, group, last, nested, filter, lastFilter)) {}
            // Wrapper destruction after logical retirement must not revisit children.
            root.destroy()
            group.destroy()
            XCTAssertEqual(events.snapshot, ["first", "nested", "last", "filter", "lastFilter", "heap"])
        }
    }

    func testLayerRetirementPreservesBorrowedProjectionAndFilterValues() throws {
        let events = Events()
        let child = RBDisplayList.Layer(taking: [Item("child", events)])
        let item = RBDisplayList.LayerItem(layer: child, profile: .init(rawValue: 2))
        var transform = ProjectionTransform()
        transform.m13 = 0.025
        transform.m23 = -0.01
        item.effect = .init(projection: RBProjectionMatrix(transform))
        let projection = try XCTUnwrap(item.effect.projection)
        var matrix = ColorMatrix.identity
        matrix.a4 = 0.7
        matrix.a5 = 0.2
        let function = RBColorStyle.MatrixFn(RBColorStyle.Matrix(matrix: matrix))
        let filter = RBDisplayList.GenericFilter(RBFilter.ColorMatrix(options: .linearColor, function: function))
        let root = RBDisplayList.Layer(taking: [item])
        root.appendFilter(filter)
        root.destroy()
        XCTAssertEqual(events.snapshot, ["child"])
        XCTAssertNil(item.layer)
        XCTAssertTrue(item.effect.projection === projection)
        XCTAssertEqual(projection.value.values, RBProjectionMatrix(transform).values)
        XCTAssertTrue(filter.filter.function === function)
        XCTAssertEqual(function.colorMatrix(options: .linearColor), matrix)
    }

    func testEmbeddedMovedContentsKeepTheirIndependentRetirementAuthority() throws {
        let events = Events()
        let child = Item("child", events)
        let builder = RBDisplayList.Builder()
        var owner: RBDisplayList.Contents? = builder.moveContents(taking: [child])
        weak var weakOwner: RBDisplayList.Contents?
        weakOwner = owner
        var moved: RBMovedDisplayListContents? = .init(contents: owner)
        var first: RBDisplayList.LayerItem? = .init(contents: try XCTUnwrap(moved))
        let second = RBDisplayList.LayerItem(contents: try XCTUnwrap(moved))
        owner = nil
        moved = nil
        try XCTUnwrap(first).destroy()
        XCTAssertNotNil(weakOwner)
        XCTAssertTrue(events.snapshot.isEmpty)
        XCTAssertTrue(second.layer?.firstItem === child)
        first = nil
        second.destroy()
        XCTAssertNil(weakOwner)
        XCTAssertEqual(events.snapshot, ["child"])
        XCTAssertNil(second.layer)
    }

    func testTransferredLayerIsNotRetiredWithItsFormerItem() throws {
        let events = Events()
        let child = Item("child", events)
        let layer = RBDisplayList.Layer(taking: [child], boundingRect: CGRect(x: 1, y: 2, width: 3, height: 4))
        let item = RBDisplayList.LayerItem(layer: layer, profile: .init(rawValue: 0))
        let clipBuilder = RBDisplayList.Builder()
        defer { withExtendedLifetime(clipBuilder) {} }
        let clip = try XCTUnwrap(item.registeredClip(using: clipBuilder, alpha: 0.61, mode: 0) as? RBDisplayList.LayerClip)
        item.destroy()
        XCTAssertNil(item.layer)
        XCTAssertTrue(events.snapshot.isEmpty)
        XCTAssertTrue(clip.contents.rootLayer === layer)
        XCTAssertTrue(layer.firstItem === child)
        withExtendedLifetime(clip) {}
    }
    func testTransferredClipRetiresChildAtHeapCleanupWhileWrappersSurvive() throws {
        let events = Events()
        let child = Item("child", events)
        let layer = RBDisplayList.Layer(taking: [child], boundingRect: CGRect(x: 1, y: 2, width: 3, height: 4))
        let item = RBDisplayList.LayerItem(layer: layer, profile: .init(rawValue: 0))
        let clipBuilder = RBDisplayList.Builder()
        clipBuilder.heap.ownObject(HeapCompletion(events))
        let clip = try XCTUnwrap(item.registeredClip(using: clipBuilder, alpha: 0.61, mode: 0) as? RBDisplayList.LayerClip)
        let command = clip.drawingCommand
        item.destroy()
        XCTAssertTrue(events.snapshot.isEmpty)
        var clipContents = clipBuilder.moveContents()
        withExtendedLifetime(clipContents) {}
        clipContents = nil
        XCTAssertEqual(events.completion.wait(timeout: .now() + 5), .success)
        XCTAssertEqual(events.snapshot, ["child", "heap"])
        XCTAssertTrue(clip.isRetired)
        XCTAssertTrue(layer.isEmpty)
        layer.destroy()
        XCTAssertEqual(events.snapshot, ["child", "heap"])
        withExtendedLifetime((clip, command, item, layer, child)) {}
    }

    func testClipCleanupReleasesOnlyItsEmbeddedContentsReference() throws {
        let events = Events()
        let builder = RBDisplayList.Builder()
        var owner = builder.moveContents(taking: [Item("child", events)])
        var moved: RBMovedDisplayListContents? = .init(contents: owner)
        let command = GraphicsContext.DrawingClip(transform: .identity,
            contents: .layer(try XCTUnwrap(moved), 0.61, []))
        var heap: RBHeap.Storage? = .make(inlineCapacity: 256)
        let clip = try XCTUnwrap(RBDisplayList.Clip.make(command, heap: heap) as? RBDisplayList.LayerClip)
        heap!.ownObject(HeapCompletion(events))
        heap!.ownObject(clip)
        moved = nil
        heap = nil
        XCTAssertEqual(events.completion.wait(timeout: .now() + 5), .success)
        XCTAssertTrue(clip.isRetired)
        XCTAssertEqual(events.snapshot, ["heap"])
        XCTAssertFalse(try XCTUnwrap(owner).rootLayer.isEmpty)
        owner = nil
        // An independently retained command remains an owner of moved Contents.
        XCTAssertEqual(events.snapshot, ["heap"])
        withExtendedLifetime(command) {}
        withExtendedLifetime(clip) {}
    }

}
