import Foundation
import XCTest
@testable import VUI

final class RBLayerLinkTests: XCTestCase {
    private func record(count: Int) -> RBMovedDisplayListContents {
        let viewport = CGRect(x: 0, y: 0, width: 24, height: 24)
        let list = RBDisplayList(viewport: viewport)
        let context = GraphicsContext(recording: list, environment: .init(),
            inputs: .init(sceneResources: SceneResources(), viewport: viewport,
                          contentScaleFactor: 1, resourceCommandQueue: nil))
        for index in 0..<count {
            context.fill(Path(CGRect(x: 2 + index * 4, y: 3, width: 3, height: 5)),
                         with: .color(.white), style: .init(antialiased: false))
        }
        return list.moveContents()
    }

    func testReplayIntoSourceAppendsOnlyTheOriginalSnapshot() {
        let viewport = CGRect(x: 0, y: 0, width: 24, height: 24)
        let list = RBDisplayList(viewport: viewport)
        let context = GraphicsContext(recording: list, environment: .init(),
            inputs: .init(sceneResources: SceneResources(), viewport: viewport,
                          contentScaleFactor: 1, resourceCommandQueue: nil))
        for origin in [2, 8] {
            context.fill(Path(CGRect(x: origin, y: 3, width: 3, height: 5)), with: .color(.white))
        }
        let original = list.items
        XCTAssertEqual(original.count, 2)
        let bounds = original.map { $0.bounds(flags: []).cgRect }
        for copies in [2, 4] {
            list.draw(in: context)
            let items = list.items
            XCTAssertEqual(items.count, original.count * copies)
            XCTAssertEqual(Set(items.map(ObjectIdentifier.init)).count, items.count)
            XCTAssertEqual(items.map { $0.bounds(flags: []).cgRect },
                           Array(repeating: bounds, count: copies).flatMap { $0 })
            XCTAssertTrue(items.first === original.first)
            XCTAssertNil(items.last?.next)
        }
    }

    func testTraversalRetainsMovedContentsUntilTheirLinksAreReleased() {
        var source: RBMovedDisplayListContents? = record(count: 4)
        weak let owner = source?.contents
        var traversal = source?.linkedItems
        source = nil
        XCTAssertNotNil(owner)
        XCTAssertEqual(traversal.map { Array($0).count }, 4)
        traversal = nil
        XCTAssertNil(owner)
    }

    func testLinkedReadsHoldTheOwnerAndSnapshotsKeepOriginalMembership() {
        var source: RBDisplayList.Layer? = .init()
        weak let owner = source
        let first = RBDisplayList.Item()
        let second = RBDisplayList.Item()
        XCTAssertFalse(source!.hasMultipleItems)
        source!.appendItem(first)
        XCTAssertFalse(source!.hasMultipleItems)
        let snapshot = source!.items
        source!.appendItem(second)
        XCTAssertTrue(source!.hasMultipleItems)
        XCTAssertEqual(snapshot.count, 1)
        XCTAssertTrue(snapshot.first === first)
        var traversal = source?.linkedItems
        source = nil
        XCTAssertNotNil(owner)
        XCTAssertTrue(traversal?.next() === first)
        XCTAssertTrue(traversal?.next() === second)
        XCTAssertNil(traversal?.next())
        traversal = nil
        XCTAssertNil(owner)
        XCTAssertNil(first.next)
    }

    func testLayerAdmissionIncludesLaterUnstyledChildren() {
        typealias Children = RBDisplayList.Receiving.ChildLayers
        let builder = RBDisplayList.Builder()
        defer { withExtendedLifetime(builder) {} }
        let layer = RBDisplayList.Layer()
        layer.appendItem(RBDisplayList.Item())
        XCTAssertEqual(Children(in: layer), .none)
        let styled = RBDisplayList.LayerItem(layer: .init(), profile: builder.profile)
        let style = RBDisplayList.FilterStyle(builder: builder,
            filter: RBFilter.GaussianBlur(radius: 1, options: []),
            transform: .identity, hasClip: false, filterOptions: [])
        builder.heap.ownObject(style)
        styled.style = style
        layer.appendItem(styled)
        XCTAssertEqual(Children(in: layer), .styledOnly)
        let last = RBDisplayList.LayerItem(layer: .init(), profile: builder.profile)
        layer.appendItem(last)
        XCTAssertEqual(Children(in: layer), .includesUnstyled)
        last.style = style
        XCTAssertEqual(Children(in: layer), .styledOnly)
        var visited = 0
        XCTAssertTrue(layer.linkedItems.contains { item in
            visited += 1
            return item === styled
        })
        XCTAssertEqual(visited, 2)
    }

    func testCopiesRebuildLinksAndSingletonExtractionTransfersTheHead() throws {
        let builder = RBDisplayList.Builder()
        for count in 1...3 {
            let contents = record(count: count)
            let source = try XCTUnwrap(contents.contents?.rootLayer)
            let originals = source.items
            let copy = source.copy(using: builder)
            let copied = copy.items
            // Bounds queried before consumption remain a cached snapshot.
            let copiedBounds = copy.boundingRect
            XCTAssertEqual(copied.count, count)
            XCTAssertTrue(source.firstItem === originals.first)
            XCTAssertTrue(source.lastItem === originals.last)
            XCTAssertTrue(copy.firstItem === copied.first)
            XCTAssertTrue(copy.lastItem === copied.last)
            for index in 0..<count {
                XCTAssertFalse(originals[index] === copied[index])
                XCTAssertTrue(originals[index].next === (index + 1 < count ? originals[index + 1] : nil))
                XCTAssertTrue(copied[index].next === (index + 1 < count ? copied[index + 1] : nil))
                XCTAssertNil(originals[index].copy(using: builder).next)
            }
            let extracted = builder.mergeLayerItem(copy, inverse: false)
            if count == 1 {
                XCTAssertTrue(extracted === copied.first)
                XCTAssertTrue(copy.isEmpty)
                XCTAssertNil(copy.firstItem)
                XCTAssertTrue(copy.lastItem === extracted)
                XCTAssertEqual(copy.boundingRect, copiedBounds)
                XCTAssertEqual(copiedBounds, source.boundingRect)
            } else {
                XCTAssertNil(extracted)
                XCTAssertEqual(copy.items.count, count)
            }
            XCTAssertEqual(source.items.count, count)
        }
    }

    func testSingletonExtractionDoesNotPopulateAnUnqueriedBoundsCache() throws {
        let owner = record(count: 1)
        let receiver = RBDisplayList.Builder()
        defer { withExtendedLifetime((owner, receiver)) {} }
        let source = try XCTUnwrap(owner.contents?.rootLayer)
        let item = try XCTUnwrap(source.singleItem)
        let layer = RBDisplayList.Layer(taking: [item.copy(using: receiver)])
        let extracted = try XCTUnwrap(receiver.mergeLayerItem(layer, inverse: false))
        XCTAssertTrue(layer.isEmpty)
        XCTAssertTrue(layer.lastItem === extracted)
        XCTAssertEqual(layer.boundingRect, .zero)
    }

    func testFilteredCopiesPreserveTypedBoundsAfterSourceRetirement() throws {
        var source: RBMovedDisplayListContents? = record(count: 3)
        weak let sourceLayer = source?.contents?.rootLayer
        let snapshot = try XCTUnwrap(source).items
        let builder = RBDisplayList.Builder()
        defer { withExtendedLifetime(builder) {} }
        let selected = RBLayerExecutionView(taking: [snapshot[0].copy(using: builder),
                                                    snapshot[2].copy(using: builder)], profile: builder.profile)
        let expected = [
            CGRect(x: 2, y: 3, width: 3, height: 5),
            CGRect(x: 6, y: 3, width: 3, height: 5),
            CGRect(x: 10, y: 3, width: 3, height: 5)
        ]
        withExtendedLifetime(source) {
            XCTAssertTrue(snapshot.allSatisfy { $0.recording != nil })
            XCTAssertEqual(snapshot.map { $0.bounds(flags: []).cgRect }, expected)
            XCTAssertTrue(snapshot[0].next === snapshot[1])
            XCTAssertTrue(snapshot[1].next === snapshot[2])
            XCTAssertFalse(selected.items[0] === snapshot[0])
            XCTAssertFalse(selected.items[1] === snapshot[2])
            XCTAssertEqual(selected.items.map { $0.bounds(flags: []).cgRect }, [expected[0], expected[2]])
            XCTAssertTrue(selected.items[0].next === selected.items[1])
        }

        source = nil
        XCTAssertNil(sourceLayer)
        XCTAssertTrue(snapshot.allSatisfy { $0.next == nil })
        // Retaining wrappers does not preserve their retired commands. Query
        // coverage only on the independent receiving items after retirement.
        XCTAssertTrue(snapshot.allSatisfy { $0.recording == nil })
        XCTAssertEqual(selected.items.count, 2)
        XCTAssertEqual(selected.items.map { $0.bounds(flags: []).cgRect }, [expected[0], expected[2]])
        XCTAssertTrue(selected.items[0].next === selected.items[1])
    }

    func testLongChainsReleaseItemsInOriginalOrderWithoutRecursiveTeardown() {
        final class Lifetime {
            var released: [Int] = []
        }
        final class Item: RBDisplayList.Item {
            let index: Int
            let lifetime: Lifetime
            init(index: Int, lifetime: Lifetime) {
                self.index = index
                self.lifetime = lifetime
                super.init()
            }
            deinit { lifetime.released.append(index) }
        }
        let lifetime = Lifetime()
        let count = 20_000
        weak var first: RBDisplayList.Item?
        weak var last: RBDisplayList.Item?
        func produce() {
            let layer = RBDisplayList.Layer()
            for index in 0..<count { layer.appendItem(Item(index: index, lifetime: lifetime)) }
            first = layer.firstItem
            last = layer.lastItem
            withExtendedLifetime(layer) {
                XCTAssertNotNil(first)
                XCTAssertNotNil(last)
                XCTAssertTrue(lifetime.released.isEmpty)
            }
        }
        produce()
        XCTAssertNil(first)
        XCTAssertNil(last)
        XCTAssertEqual(lifetime.released.count, count)
        XCTAssertTrue(lifetime.released.elementsEqual(0..<count))
    }
}
