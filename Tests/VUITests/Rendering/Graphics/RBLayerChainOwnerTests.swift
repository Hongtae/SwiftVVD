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
        XCTAssertEqual(source.colorInfo, RBColorInfo(headroom: 2.5, flags: 2))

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

        let alpha = RBColorStyle.MatrixFn(RBColorStyle.AlphaMultiply(
            color: RecordedColor(SIMD4(1.3, 0.5, 0.5, 0.4), colorSpace: .sRGB)))
        let multiply = RBColorStyle.MatrixFn(RBColorStyle.ColorMultiply(
            color: RecordedColor(SIMD4(1.3, 0.5, 0.5, 0.4), colorSpace: .sRGB)))
        for function in [alpha as RBColorMatrixFn, multiply] {
            function.next = RBColorStyle.MatrixFn(RBColorStyle.Brightness(amount: 0.2))
            let filtered = RBDisplayList.Layer(taking: [try item()])
            filtered.headroom = SIMD2(3, 2)
            filtered.appendFilter(RBDisplayList.GenericFilter(
                RBFilter.ColorMatrix(options: [], function: function)))
            let aggregate = filtered.itemColorInfo
            XCTAssertEqual(filtered.colorInfo, RBColorInfo(headroom: 2, flags: 2))
            XCTAssertEqual(filtered.itemColorInfo, aggregate)

            let copied = function.copy()
            XCTAssertFalse(copied === function)
            XCTAssertFalse(copied.next === function.next)
            XCTAssertTrue(copied.hasKnownColorInfo)
            if copied.hasKnownColorInfo {
                var info = RBColorInfo(headroom: 4, flags: 1)
                copied.colorInfo(&info)
                XCTAssertEqual(info, RBColorInfo(headroom: 4, flags: 3))
            }
        }
    }

    func testFilteredChildrenTransferWithoutLosingOwnersOrInventingMetadata() throws {
        let builder = RBDisplayList.Builder()
        builder.setProfile(.init(rawValue: 1))
        let prefix = try item()
        let paints = [try item(4), try item(8)]
        let children = paints.map { RBDisplayList.Layer(taking: [$0], flags: 0x480) }
        let filters = children.map { child in
            let blur = RBDisplayList.GenericFilter(RBFilter.GaussianBlur(radius: 1, options: []))
            child.appendFilter(blur)
            return blur
        }
        let groups = children.map { child in
            let group = RBDisplayList.LayerItem(layer: child, profile: builder.profile)
            group.alpha = Float16(0.6)
            return group
        }
        let source = RBDisplayList.Layer(taking: groups)
        let destination = RBDisplayList.Layer(taking: [prefix], flags: 0x100)
        let wrapper = RBDisplayList.LayerItem(layer: source, profile: builder.profile)
        XCTAssertEqual(source.itemColorInfo, RBColorInfo())
        XCTAssertNotNil(destination.itemColorInfo)

        builder.draw(wrapper, in: destination)

        XCTAssertNil(wrapper.layer)
        XCTAssertTrue(source.isEmpty)
        XCTAssertEqual(source.itemColorInfo, RBColorInfo())
        XCTAssertEqual(destination.itemColorInfo, RBColorInfo())
        XCTAssertEqual(destination.items.count, 3)
        XCTAssertTrue(destination.firstItem === prefix)
        XCTAssertTrue(prefix.next === groups[0])
        XCTAssertTrue(groups[0].next === groups[1])
        XCTAssertTrue(destination.lastItem === groups[1])
        XCTAssertNil(groups[1].next)
        for index in 0..<2 {
            XCTAssertTrue(groups[index].layer === children[index])
            XCTAssertTrue(children[index].singleItem === paints[index])
            XCTAssertTrue(children[index].firstFilter === filters[index])
            XCTAssertEqual(groups[index].alpha, Float16(0.6))
            XCTAssertEqual(children[index].flags, 0x480)
            XCTAssertEqual(children[index].scale, 0)
            XCTAssertEqual(filters[index].filter.radii, SIMD2(repeating: 1))
            XCTAssertEqual(paints[index].destructions, 0)
        }
        source.destroy()
        XCTAssertEqual(paints.map(\.destructions), [0, 0])
        destination.destroy()
        XCTAssertEqual(paints.map(\.destructions), [1, 1])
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
            let second = try item(4)
            if variant == 5 { first.blendMode = .multiply }
            let source = RBDisplayList.Layer(taking: [first, second], flags: variant == 2 ? 0x4000 : 0)
            let wrapper = RBDisplayList.LayerItem(layer: source, profile: builder.profile)
            if variant == 0 { wrapper.alpha = 0.75 }
            if variant == 1 { wrapper.blendMode = .copy }
            if variant == 3 { source.scale = 1 }
            let destination = RBDisplayList.Layer(flags: 0x100)
            let prefix = RBDisplayList.Item()
            if variant == 4 { destination.appendItem(prefix) }
            builder.draw(wrapper, in: destination)
            if variant == 4 {
                XCTAssertNil(wrapper.layer)
                XCTAssertTrue(source.isEmpty)
                XCTAssertEqual(source.itemColorInfo, RBColorInfo())
                XCTAssertNil(destination.itemColorInfo)
                XCTAssertEqual(destination.items.count, 3)
                XCTAssertTrue(destination.firstItem === prefix)
                XCTAssertTrue(prefix.next === first)
                XCTAssertTrue(first.next === second)
                XCTAssertTrue(destination.lastItem === second)
                XCTAssertNil(second.next)
                XCTAssertEqual([first.destructions, second.destructions], [0, 0])
                destination.destroy()
                XCTAssertEqual([first.destructions, second.destructions], [1, 1])
            } else {
                XCTAssertTrue(destination.items.last === wrapper)
                XCTAssertTrue(wrapper.layer === source)
                XCTAssertEqual(source.items.count, 2)
            }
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

    func testCustomContentsCopyReducesOnlyTheFirstBlendBeforeLayerAdmission() throws {
        let viewport = CGRect(x: 0, y: 0, width: 24, height: 20)
        let library = ShaderLibrary(data: try Data(contentsOf: XCTUnwrap(Bundle.module.url(
            forResource: "promoted_values", withExtension: "spv"))))
        let shader = Shader(function: ShaderFunction(library: library, name: "promoted_values"),
                            arguments: [.float(1), .float(0.25)])
        func recording() -> GraphicsContext {
            let list = RBDisplayList(viewport: viewport)
            list.builder.setProfile(.init(rawValue: 1))
            return GraphicsContext(recording: list, environment: .init(),
                inputs: .init(sceneResources: SceneResources(), viewport: viewport,
                              contentScaleFactor: 1, resourceCommandQueue: nil))
        }
        for laterCustom in [false, true] {
            let source = recording()
            let path = Path(CGRect(x: 4, y: 4, width: 16, height: 12))
            var paint = source
            paint.blendMode = .multiply
            paint.fill(path, with: .shader(shader), style: .init(antialiased: false))
            source.fill(path, with: .color(.red), style: .init(antialiased: false))
            if laterCustom {
                paint.fill(path, with: .shader(shader), style: .init(antialiased: false))
            }
            let contents = source.recording!.moveContents()
            let originals = contents.items
            XCTAssertEqual(originals[0].blendMode, .multiply)
            XCTAssertEqual(contents.rootLayer?.flags, 0x4100)

            let receiving = recording()
            receiving.drawLayer(flags: 0x10) { child in contents.draw(in: child) }

            let root = try XCTUnwrap(receiving.recording?.builder.contents?.rootLayer)
            let copy: RBDisplayList.Layer
            if laterCustom {
                let wrapper = try XCTUnwrap(root.singleItem as? RBDisplayList.LayerItem)
                copy = try XCTUnwrap(wrapper.layer)
                XCTAssertEqual(copy.flags, 0x4010)
                XCTAssertEqual(copy.items.last?.blendMode, .multiply)
            } else {
                copy = root
                XCTAssertEqual(copy.flags, 0x100)
                XCTAssertFalse(copy.items.contains { $0 is RBDisplayList.LayerItem })
            }
            XCTAssertEqual(copy.items.count, originals.count)
            XCTAssertEqual(copy.items[0].blendMode, .normal)
            for (original, copied) in zip(originals, copy.items) {
                XCTAssertFalse(original === copied)
            }
            typealias Custom = RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Custom>
            let original = try XCTUnwrap(originals[0] as? Custom)
            let copied = try XCTUnwrap(copy.items[0] as? Custom)
            XCTAssertTrue(original.fill.closure.function === copied.fill.closure.function)
            XCTAssertEqual(original.blendMode, .multiply)
            XCTAssertEqual(contents.items.map(ObjectIdentifier.init), originals.map(ObjectIdentifier.init))
        }
    }
}
