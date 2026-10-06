import Foundation
import XCTest
@testable import VUI

final class RBLayerChainOwnerTests: XCTestCase {
    private typealias ColorItem = RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Color>

    private final class TrackedColorItem: ColorItem {
        var destructions = 0
        override func destroy() { destructions += 1 }
    }

    private func item(_ x: CGFloat = 0, extended: Bool = false) throws -> TrackedColorItem {
        let coverage = try XCTUnwrap(RBCoverage.Primitive(path: Path(CGRect(x: x, y: 0, width: 4, height: 4))))
        return TrackedColorItem(coverage: coverage,
            fill: .init(value: RecordedColor(SIMD4(extended ? 1.3 : 0.5, 0.5, 0.5, 1), colorSpace: .sRGB)),
            transform: .identity, clip: nil)
    }

    func testTransferMovesLinksAndRawMetadataBeforeWrapperRetirement() throws {
        let builder = RBDisplayList.Builder()
        builder.setProfile(.init(rawValue: 2))
        let prefix = try item()
        let first = try item(4, extended: true)
        let last = try item(8)
        let source = RBDisplayList.Layer(taking: [first, last])
        let destination = RBDisplayList.Layer(taking: [prefix], flags: 0x100)
        let wrapper = RBDisplayList.LayerItem(layer: source, profile: builder.profile)
        XCTAssertEqual(source.itemColorInfo?.flags, 2)
        XCTAssertEqual(destination.boundingRect, CGRect(x: 0, y: 0, width: 4, height: 4))
        XCTAssertEqual(source.boundingRect, CGRect(x: 4, y: 0, width: 8, height: 4))

        builder.draw(wrapper, in: destination)

        XCTAssertNil(wrapper.layer)
        XCTAssertNil(source.firstItem)
        XCTAssertNil(source.lastItem)
        XCTAssertEqual(source.itemColorInfo, RBColorInfo())
        XCTAssertTrue(destination.firstItem === prefix)
        XCTAssertTrue(prefix.next === first)
        XCTAssertTrue(first.next === last)
        XCTAssertTrue(destination.lastItem === last)
        XCTAssertNil(last.next)
        XCTAssertEqual(destination.itemColorInfo?.flags, 2)
        XCTAssertEqual(destination.boundingRect, CGRect(x: 0, y: 0, width: 12, height: 4))
        XCTAssertEqual(source.boundingRect, .zero)
        XCTAssertEqual([prefix.destructions, first.destructions, last.destructions], [0, 0, 0])
        destination.destroy()
        XCTAssertEqual([prefix.destructions, first.destructions, last.destructions], [1, 1, 1])
    }

    func testRawMergeKeepsLayerHeadroomAndFiltersAtTheirOriginalOwner() throws {
        let nested = RBDisplayList.Layer(taking: [try item(4, extended: true)])
        nested.headroom = SIMD2(3, 2.5)
        let child = RBDisplayList.LayerItem(layer: nested, profile: .init(rawValue: 0))
        let source = RBDisplayList.Layer(taking: [child, try item(8)], flags: 0x3f880)
        source.headroom = SIMD2(2, 4)
        let filter = RBDisplayList.GenericFilter(RBFilter.GaussianBlur(radius: 1, options: []))
        source.appendFilter(filter)
        let destination = RBDisplayList.Layer(taking: [try item()], flags: 0x100)
        destination.headroom = SIMD2(1, 0)
        XCTAssertEqual(source.itemColorInfo?.headroom, 2.5)
        XCTAssertNil(source.colorInfo)

        destination.appendLayerItems(from: source)

        XCTAssertEqual(destination.itemColorInfo?.headroom, 2.5)
        XCTAssertEqual(destination.colorInfo?.headroom, 2.5)
        XCTAssertEqual(destination.itemColorInfo?.flags, 2)
        XCTAssertEqual(source.itemColorInfo, RBColorInfo())
        XCTAssertEqual(source.headroom, SIMD2(2, 4))
        XCTAssertEqual(destination.headroom, SIMD2(1, 0))
        XCTAssertTrue(source.firstFilter === filter)
        XCTAssertNil(destination.firstFilter)
        XCTAssertEqual(source.flags, 0x80)
        XCTAssertEqual(destination.flags, 0x3e900)
        XCTAssertTrue(destination.items[1] === child)
        XCTAssertTrue(child.layer === nested)
        XCTAssertEqual(nested.itemColorInfo?.flags, 2)
        let metadata = destination.itemColorInfo
        let head = destination.firstItem
        let tail = destination.lastItem
        destination.appendLayerItems(from: source)
        XCTAssertTrue(destination.firstItem === head)
        XCTAssertTrue(destination.lastItem === tail)
        XCTAssertEqual(destination.itemColorInfo, metadata)
        XCTAssertEqual(destination.flags, 0x3e900)
        XCTAssertTrue(source.firstFilter === filter)
        XCTAssertEqual(source.headroom, SIMD2(2, 4))
    }

    func testMetadataMergeUsesOrderedHalfComparisonAndColorBounds() {
        var info = RBColorInfo(headroom: -0.0, flags: 1)
        info.info(.init(headroom: .nan, flags: 2))
        XCTAssertEqual(info.headroom.bitPattern, Float16(-0.0).bitPattern)
        XCTAssertEqual(info.flags, 3)
        info.includeHeadroom(SIMD2(0, 2))
        XCTAssertEqual(info.headroom, 2)
        info.includeHeadroom(SIMD2(4, 3))
        XCTAssertEqual(info.headroom, 3)
        info.includeHeadroom(SIMD2(1, 2))
        XCTAssertEqual(info.headroom, 3)

        var bounded = RBColorInfo()
        bounded.color(RecordedColor(SIMD4(1, 1, Float(Float16(bitPattern: 0x3c14)), 0), colorSpace: .sRGB))
        XCTAssertEqual(bounded.flags, 0)
        bounded.color(RecordedColor(SIMD4(1, 1, Float(Float16(bitPattern: 0x3c15)), 0), colorSpace: .sRGB))
        XCTAssertEqual(bounded.flags, 2)
        var sentinel = RBColorInfo()
        sentinel.color(RecordedColor(SIMD4(-1, -1, 100, 1), colorSpace: .sRGB))
        XCTAssertEqual(sentinel, RBColorInfo())
    }

    func testUnadmittedWrapperAndUnknownCommandMetadataPreserveTheirOwners() throws {
        let builder = RBDisplayList.Builder()
        builder.setProfile(.init(rawValue: 2))
        for variant in 0..<6 {
            let first = try item()
            if variant == 5 { first.blendMode = .multiply }
            let source = RBDisplayList.Layer(taking: [first, try item(4)], flags: variant == 2 ? 0x4000 : 0)
            let wrapper = RBDisplayList.LayerItem(layer: source, profile: builder.profile)
            if variant == 0 { wrapper.alpha = 0.75 }
            if variant == 1 { wrapper.blendMode = .copy }
            if variant == 3 { source.scale = 1 }
            let destination = RBDisplayList.Layer(flags: 0x100)
            if variant == 4 { destination.appendItem(RBDisplayList.Item()) }
            builder.draw(wrapper, in: destination)
            XCTAssertTrue(destination.items.last === wrapper)
            XCTAssertTrue(wrapper.layer === source)
            XCTAssertEqual(source.items.count, 2)
        }
        let source = RBDisplayList.Layer(taking: [RBDisplayList.Item()])
        XCTAssertNil(source.itemColorInfo)
        XCTAssertNil(source.colorInfo)
    }

    func testPreparedCopyFlattensPublicGroupWithoutConsumingRecording() throws {
        let viewport = CGRect(x: 0, y: 0, width: 24, height: 16)
        let list = RBDisplayList(viewport: viewport)
        let context = GraphicsContext(recording: list, environment: .init(),
            inputs: .init(sceneResources: SceneResources(), viewport: viewport,
                          contentScaleFactor: 1, resourceCommandQueue: nil))
        context.drawLayer { child in
            child.fill(Path(CGRect(x: 1, y: 1, width: 8, height: 8)),
                       with: .color(Color(red: 1.3, green: 0.5, blue: 0.5)))
            child.fill(Path(CGRect(x: 5, y: 3, width: 8, height: 8)), with: .color(.blue))
        }
        let contents = list.moveContents()
        let root = try XCTUnwrap(contents.rootLayer)
        let wrapper = try XCTUnwrap(root.singleItem as? RBDisplayList.LayerItem)
        let source = try XCTUnwrap(wrapper.layer)
        let builder = RBDisplayList.Builder()
        builder.setProfile(.init(rawValue: 2))
        let copy = root.copy(using: builder)
        XCTAssertEqual(copy.items.count, 2)
        XCTAssertTrue(copy.items.allSatisfy { !($0 is RBDisplayList.LayerItem) })
        XCTAssertTrue(copy.firstItem?.next === copy.lastItem)
        XCTAssertEqual(copy.itemColorInfo?.flags, 2)
        XCTAssertTrue(root.singleItem === wrapper)
        XCTAssertTrue(wrapper.layer === source)
        XCTAssertEqual(source.items.count, 2)
        XCTAssertFalse(source.firstItem === copy.firstItem)
    }
}
