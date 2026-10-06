import Foundation
import XCTest
@testable import VUI

final class RBItemHeaderTests: XCTestCase {
    private func item(_ x: CGFloat = 0) throws -> RBDisplayList.GenericItem<RBCoverage.Primitive, RBFill.Color> {
        let coverage = try XCTUnwrap(RBCoverage.Primitive(path: Path(CGRect(x: x, y: 0, width: 4, height: 4))))
        return .init(coverage: coverage, fill: .init(value: RecordedColor(SIMD4(0.5, 0.5, 0.5, 1), colorSpace: .sRGB)),
                     transform: .identity, clip: nil)
    }

    func testPublicBlendSummariesAccumulateAndCopyRebuildsThem() throws {
        let expected: [UInt32] = [0] + Array(repeating: 0x4000, count: 15) + Array(repeating: 0xc000, count: 12)
        for mode in 0..<28 {
            let prefix = try item()
            let layer = RBDisplayList.Layer(taking: [prefix], flags: 0x100)
            XCTAssertEqual(layer.boundingRect, CGRect(x: 0, y: 0, width: 4, height: 4))
            let incoming = try item(4)
            incoming.blendMode = .init(rawValue: Int32(mode))
            layer.appendItem(incoming)
            let suffix = try item(8)
            layer.appendItem(suffix)
            XCTAssertEqual(layer.flags, 0x100 | expected[mode], "mode \(mode)")
            XCTAssertEqual(layer.boundingRect, CGRect(x: 0, y: 0, width: 12, height: 4))
            let builder = RBDisplayList.Builder()
            let copy = layer.copy(using: builder)
            XCTAssertEqual(copy.flags, layer.flags)
            XCTAssertEqual(copy.items.count, 3)
            XCTAssertFalse(copy.firstItem === prefix)
            XCTAssertTrue(incoming.next === suffix)
            XCTAssertEqual(copy.items[1].blendMode, incoming.blendMode)
        }
    }

    func testHeaderSummaryIsPublishedBeforeColorInfoAndInvalidatesBounds() throws {
        final class ObservedItem: RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Color> {
            var receive: (() -> Void)?
            override var colorInfo: RBColorInfo? {
                receive?()
                return super.colorInfo
            }
        }
        let cases: [(UInt16, UInt32, UInt32)] = [
            (0, 0, 0x80), (1, 0, 0x80), (2, 0x2000, 0x2080),
            (0x20, 0x800, 0x1080), (0x21, 0x800, 0x1080),
            (0x22, 0x2800, 0x3080), (0x80, 0, 0x80)
        ]
        for (header, ordinary, filtered) in cases {
            for (initial, expected) in [(UInt32(0), ordinary), (0x80, filtered)] {
                let prefix = try item()
                let layer = RBDisplayList.Layer(taking: [prefix], flags: initial)
                XCTAssertEqual(layer.boundingRect.width, 4)
                let payload = try item(4)
                let incoming = ObservedItem(coverage: payload.coverage, fill: payload.fill,
                    transform: .identity, clip: nil)
                incoming.headerFlags = header
                var calls = 0
                incoming.receive = {
                    calls += 1
                    XCTAssertEqual(layer.flags, expected)
                    XCTAssertTrue(layer.firstItem === prefix)
                    XCTAssertTrue(prefix.next === incoming)
                    XCTAssertTrue(layer.lastItem === incoming)
                    XCTAssertNil(incoming.next)
                    if expected & 0x1001 == 0 { XCTAssertEqual(layer.boundingRect.width, 8) }
                    else { XCTAssertEqual(layer.boundingRect, RBRect.infinite.cgRect) }
                }
                layer.appendItem(incoming)
                incoming.receive = nil
                XCTAssertEqual(calls, 1)
                XCTAssertEqual(incoming.headerFlags, header)
                XCTAssertEqual(layer.itemColorInfo, RBColorInfo())
            }
        }
    }

    func testGenericCopiesPreserveMetadataWithoutCopyingKindBits() throws {
        let builder = RBDisplayList.Builder()
        var path = Path()
        path.move(to: CGPoint(x: 2, y: 3))
        path.addQuadCurve(to: CGPoint(x: 17, y: 15), control: CGPoint(x: 19, y: 1))
        path.addLine(to: CGPoint(x: 5, y: 18))
        path.closeSubpath()
        let primitive = try item()
        let curved = RBDisplayList.GenericItem(coverage: RBCoverage.Path(path: path, style: .init()),
            fill: primitive.fill, transform: .identity, clip: nil)
        let cases: [(UInt16, UInt16)] = [(0, 0), (1, 0), (2, 0), (0x20, 0),
            (0x40, 0x40), (0x80, 0x80), (0x100, 0x100), (0x200, 0x200),
            (0x800, 0x800), (0xfc0, 0xfc0), (0xffff, 0xfc0)]
        for source in [primitive as RBDisplayList.Item, curved] {
            XCTAssertEqual(source.headerFlags, 0)
            for (header, expected) in cases {
                source.headerFlags = header
                let copy = source.copy(using: builder)
                XCTAssertEqual(copy.headerFlags, expected)
                XCTAssertEqual(source.headerFlags, header)
                XCTAssertFalse(copy === source)
                XCTAssertEqual(copy.blendMode, source.blendMode)
            }
        }
    }

    func testLayerItemHeaderUsesItsChildAtConstructionAndCopy() throws {
        let builder = RBDisplayList.Builder()
        let cases: [(UInt32, UInt16)] = [(0, 1), (1, 0x21), (0x80, 1),
            (0x1000, 0x21), (0x1001, 0x21), (0x1080, 0x21), (0x4000, 1)]
        for (flags, expected) in cases {
            let child = RBDisplayList.Layer(taking: [try item(), try item(4)], flags: flags)
            let source = RBDisplayList.LayerItem(layer: child, profile: builder.profile)
            XCTAssertEqual(source.headerFlags, expected)
        }
        let empty = RBDisplayList.LayerItem(layer: nil, profile: builder.profile)
        XCTAssertEqual(empty.headerFlags, 1)
        let child = RBDisplayList.Layer(taking: [try item(), try item(4)])
        let source = RBDisplayList.LayerItem(layer: child, profile: builder.profile)
        for header: UInt16 in [0, 1, 2, 0x20, 0x40, 0x80, 0x100, 0x200, 0x800, 0xfc0, 0xffff] {
            source.headerFlags = header
            let copy = try XCTUnwrap(source.copy(using: builder) as? RBDisplayList.LayerItem)
            XCTAssertEqual(copy.headerFlags, 1)
            XCTAssertEqual(source.headerFlags, header)
            XCTAssertFalse(copy.layer === child)
            XCTAssertEqual(copy.layer?.items.count, 2)
        }
        let incoming = try item(8)
        incoming.headerFlags = 0x20
        child.appendItem(incoming)
        XCTAssertEqual(child.flags, 0x800)
        XCTAssertEqual(source.headerFlags, 0xffff)
    }

    func testBlendSummaryMovesWithChainAndResetsAtSource() throws {
        let first = try item()
        first.blendMode = .multiply
        let last = try item(4)
        last.blendMode = .copy
        let source = RBDisplayList.Layer(taking: [first, last])
        XCTAssertEqual(source.flags, 0xc000)
        let prefix = try item(8)
        let destination = RBDisplayList.Layer(taking: [prefix], flags: 0x100)
        destination.appendLayerItems(from: source)
        XCTAssertEqual(source.flags, 0)
        XCTAssertNil(source.firstItem)
        XCTAssertNil(source.lastItem)
        XCTAssertEqual(destination.flags, 0xc100)
        XCTAssertTrue(prefix.next === first)
        XCTAssertTrue(first.next === last)
        XCTAssertTrue(destination.lastItem === last)
    }

}
