import Foundation
import XCTest
@testable import VUI

final class RBRetainedLayerItemTests: XCTestCase {
    private func record(clipped: Bool = false) -> RBMovedDisplayListContents {
        let viewport = CGRect(x: 0, y: 0, width: 32, height: 24)
        let list = RBDisplayList(viewport: viewport)
        var context = GraphicsContext(recording: list, environment: .init(),
            inputs: .init(sceneResources: SceneResources(), viewport: viewport,
                          contentScaleFactor: 1, resourceCommandQueue: nil))
        if clipped {
            context.clip(to: Path(CGRect(x: 1, y: 1, width: 25, height: 20)),
                         style: .init(antialiased: false))
        }
        context.drawLayer { outer in
            outer.opacity = 0.5
            outer.drawLayer { inner in
                inner.fill(Path(CGRect(x: 2, y: 3, width: 7, height: 5)),
                           with: .color(.red), style: .init(antialiased: false))
                inner.fill(Path(CGRect(x: 6, y: 4, width: 7, height: 5)),
                           with: .color(.blue), style: .init(antialiased: false))
            }
        }
        return list.moveContents()
    }

    private func child(_ item: RBDisplayList.Item) throws -> RBDisplayList.Layer {
        let retained = try XCTUnwrap(item as? RBDisplayList.LayerItem)
        XCTAssertNil(retained.recording?.contents)
        guard case let .layer(contents, frame: nil) = item.contents else {
            throw NSError(domain: "Expected retained layer", code: 1)
        }
        let layer = try XCTUnwrap(contents.rootLayer)
        XCTAssertTrue(retained.layer === layer)
        return layer
    }

    func testCopyBuildsIndependentNestedGroupsAndPreservesOriginalValues() throws {
        let contents = record(clipped: true)
        let source = try XCTUnwrap(contents.rootLayer)
        let copy = source.copy(using: RBDisplayList.Builder())
        XCTAssertNotNil(source.firstItem?.clip)
        XCTAssertTrue(source.firstItem?.clip === copy.firstItem?.clip)
        let outer = try child(XCTUnwrap(source.firstItem))
        let copiedOuter = try child(XCTUnwrap(copy.firstItem))
        let inner = try child(XCTUnwrap(outer.firstItem))
        let copiedInner = try child(XCTUnwrap(copiedOuter.firstItem))
        XCTAssertFalse(outer === copiedOuter)
        XCTAssertFalse(inner === copiedInner)
        XCTAssertFalse(outer.firstItem === copiedOuter.firstItem)
        XCTAssertEqual(copiedInner.items.count, 2)
        XCTAssertEqual(copiedOuter.firstItem?.alpha, 0.5)
        for index in 0..<2 {
            XCTAssertFalse(inner.items[index] === copiedInner.items[index])
            XCTAssertEqual(inner.items[index].geometryBounds, copiedInner.items[index].geometryBounds)
            XCTAssertEqual(inner.items[index].color?.components, copiedInner.items[index].color?.components)
        }
        let originalColor = inner.items[0].color?.components
        let originalTransform = inner.items[0].state.transform
        copiedInner.items[0].color = RecordedColor(SIMD4(0, 1, 0, 1), colorSpace: .sRGB)
        copiedInner.items[0].state.transform = CGAffineTransform(translationX: 10, y: 12)
        XCTAssertEqual(inner.items[0].color?.components, originalColor)
        XCTAssertEqual(inner.items[0].state.transform, originalTransform)
        XCTAssertTrue(inner.items[0].next === inner.items[1])
        XCTAssertTrue(copiedInner.items[0].next === copiedInner.items[1])
    }

    func testCopyDoesNotKeepTheOriginalLayerOrChildItemsAlive() throws {
        weak var sourceLayer: RBDisplayList.Layer?
        weak var sourceItem: RBDisplayList.Item?
        weak var childLayer: RBDisplayList.Layer?
        weak var childItem: RBDisplayList.Item?
        func makeCopy() throws -> RBDisplayList.Layer {
            let contents = record()
            let root = try XCTUnwrap(contents.rootLayer)
            let outer = try child(XCTUnwrap(root.firstItem))
            sourceLayer = root
            sourceItem = root.firstItem
            childLayer = outer
            childItem = outer.firstItem
            return root.copy(using: RBDisplayList.Builder())
        }
        let copied = try makeCopy()
        XCTAssertNil(sourceLayer)
        XCTAssertNil(sourceItem)
        XCTAssertNil(childLayer)
        XCTAssertNil(childItem)
        let outer = try child(XCTUnwrap(copied.firstItem))
        let inner = try child(XCTUnwrap(outer.firstItem))
        XCTAssertEqual(inner.items.count, 2)
        XCTAssertTrue(inner.items[0].next === inner.items[1])
    }

    func testRepeatedItemCopiesHaveSeparateChildrenAndRetainTheirReceivingProfiles() throws {
        let contents = record()
        let source = try XCTUnwrap(contents.rootLayer)
        let builder = RBDisplayList.Builder()
        builder.setProfile(.init(rawValue: 2))
        let sourceItem = try XCTUnwrap(source.firstItem)
        let a = sourceItem.copy(using: builder)
        let b = sourceItem.copy(using: builder)
        let childA = try child(a)
        let childB = try child(b)
        XCTAssertFalse(childA === childB)
        XCTAssertFalse(childA.firstItem === childB.firstItem)
        let innerA = try child(XCTUnwrap(childA.firstItem))
        let innerB = try child(XCTUnwrap(childB.firstItem))
        XCTAssertFalse(innerA === innerB)
        XCTAssertFalse(innerA.firstItem === innerB.firstItem)
        guard case let .layer(copy, _) = a.contents else {
            return XCTFail("Expected copied group")
        }
        XCTAssertEqual(copy.profile.rawValue, 2)
    }
}
