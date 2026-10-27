import Foundation
import XCTest
@testable import VUI

final class RBItemCullingTests: XCTestCase {
    private func context(_ list: RBDisplayList) -> GraphicsContext {
        GraphicsContext(recording: list, environment: .init(),
            inputs: .init(sceneResources: SceneResources(), viewport: list.builder.drawingState.pointee.clipBoundingRect,
                          contentScaleFactor: 1, resourceCommandQueue: nil))
    }

    func testScrollWindowsSelectWholePrimitiveItemsBeforeLayerBounds() throws {
        for (offset, expected) in [(0, [19, 147]), (128, [147, 275]),
                                   (256, [275]), (512, [531])] {
            let list = RBDisplayList(viewport: CGRect(x: 0, y: 0, width: 180, height: 268))
            list.builder.setProfile(.init(rawValue: 1))
            var drawing = context(list)
            drawing.translateBy(x: 0, y: -CGFloat(offset))
            for y in [19, 147, 275, 531, 968] {
                drawing.fill(Path(CGRect(x: 17, y: y, width: 21, height: 13)), with: .color(.red))
            }
            let layer = list.builder.currentLayer(drawing.storage.state)
            XCTAssertEqual(layer.items.count, expected.count)
            for (item, y) in zip(layer.items, expected) {
                let primitive = try XCTUnwrap(item as? RBDisplayList.GenericItem<RBCoverage.Primitive, RBFill.Color>)
                XCTAssertEqual(primitive.coverage.rect, RBRect(CGRect(x: 17, y: y, width: 21, height: 13)))
                XCTAssertEqual(item.bounds, CGRect(x: 17, y: y - offset, width: 21, height: 13))
                XCTAssertNil(item.clip)
                XCTAssertNil(item.style)
            }
            XCTAssertEqual(list.boundingRect,
                CGRect(x: 17, y: 19, width: 21, height: expected.count == 2 ? 141 : 13))
        }
    }

    func testSelectionKeepsPartialInkAndExcludesTouchingEdges() {
        let list = RBDisplayList(viewport: CGRect(x: 0, y: 0, width: 180, height: 268))
        list.builder.setProfile(.init(rawValue: 1))
        let drawing = context(list)
        for rect in [CGRect(x: 17, y: -5, width: 21, height: 13),
                     CGRect(x: 17, y: 267, width: 21, height: 13),
                     CGRect(x: 17, y: 268, width: 21, height: 13),
                     CGRect(x: 180, y: 19, width: 21, height: 13)] {
            drawing.fill(Path(rect), with: .color(.red))
        }
        let items = list.builder.currentLayer(drawing.storage.state).items
        XCTAssertEqual(items.count, 2)
        XCTAssertEqual(items.map(\.bounds), [CGRect(x: 17, y: -5, width: 21, height: 13),
                                             CGRect(x: 17, y: 267, width: 21, height: 13)])
        XCTAssertEqual(list.boundingRect, CGRect(x: 17, y: -5, width: 21, height: 285))
    }

    func testCopiedStateInvalidatesSourceCropWhenItsTransformChanges() {
        let list = RBDisplayList(viewport: CGRect(x: 0, y: 0, width: 180, height: 268))
        list.builder.setProfile(.init(rawValue: 1))
        var first = context(list)
        first.translateBy(x: 0, y: -128)
        first.fill(Path(CGRect(x: 17, y: 275, width: 21, height: 13)), with: .color(.red))
        var second = first
        second.translateBy(x: 0, y: -384)
        second.fill(Path(CGRect(x: 17, y: 531, width: 21, height: 13)), with: .color(.blue))
        first.fill(Path(CGRect(x: 17, y: 19, width: 21, height: 13)), with: .color(.green))
        XCTAssertEqual(first.transform.ty, -128)
        XCTAssertEqual(second.transform.ty, -512)
        let items = list.builder.currentLayer(first.storage.state).items
        XCTAssertEqual(items.count, 2)
        XCTAssertEqual(items.map(\.bounds), [CGRect(x: 17, y: 147, width: 21, height: 13),
                                             CGRect(x: 17, y: 19, width: 21, height: 13)])
    }
}
