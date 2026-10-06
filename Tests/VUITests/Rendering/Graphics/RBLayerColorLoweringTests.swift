import Foundation
import XCTest
@testable import VUI

final class RBLayerColorLoweringTests: XCTestCase {
    private func item() throws -> RBDisplayList.GenericItem<RBCoverage.Primitive, RBFill.Color> {
        var coverage = try XCTUnwrap(RBCoverage.Primitive(path: Path(CGRect(x: 3, y: 1, width: 11, height: 10))))
        coverage.mode = 1
        return RBDisplayList.GenericItem(coverage: coverage,
            fill: RBFill.Color(value: RecordedColor(SIMD4(0.5, 0.75, 1, 0.5), colorSpace: .sRGB)),
            transform: .identity, clip: nil)
    }

    private func filter(offset: Float = 0) -> RBDisplayList.GenericFilter<RBFilter.ColorMatrix> {
        var matrix = ColorMatrix()
        matrix.r1 = 0.5
        matrix.g2 = 0.75
        matrix.a4 = 0.5
        matrix.g5 = offset
        return .init(.init(options: [], function: RBColorStyle.MatrixFn(RBColorStyle.Matrix(matrix: matrix))))
    }

    func testRetainedMatrixLoweringSeparatesCommonAlphaAndPreservesFunction() throws {
        for (count, extracts, factor, removed, alpha) in [
            (2, true, Float(0.5), true, Float(0.5)),
            (2, false, Float(1), false, Float(0.5)),
            (1, true, Float(1), true, Float(0.25))
        ] {
            let builder = RBDisplayList.Builder()
            let children = try (0..<count).map { _ in try item() }
            let layer = RBDisplayList.Layer(taking: children, flags: 0x80)
            let filter = filter()
            let function = filter.filter.function
            let before = function.colorMatrix(options: [])
            layer.appendFilter(filter)
            let result = builder.lowerColorFilters(in: layer, extractingAlpha: extracts)
            XCTAssertEqual(result, factor)
            XCTAssertEqual(layer.firstFilter == nil, removed)
            XCTAssertTrue(layer.items.elementsEqual(children, by: { $0 === $1 }))
            for child in children {
                XCTAssertEqual(child.alpha, 1)
                XCTAssertEqual(child.fill.value.components, removed ? SIMD4(0.25, 0.5625, 1, alpha) : SIMD4(0.5, 0.75, 1, alpha))
            }
            XCTAssertTrue(filter.filter.function === function)
            XCTAssertEqual(function.colorMatrix(options: []).a4, before.a4)
            XCTAssertEqual(function.colorMatrix(options: []).r1, before.r1)
            XCTAssertNil(function.next)
            XCTAssertEqual(layer.flags, 0x80)
        }
    }

    func testIneligibleFilterChainAndAlphaOffsetKeepTheirOwners() throws {
        for variant in 0..<5 {
            let builder = RBDisplayList.Builder()
            let child = try item()
            let children = [child, try item()]
            let layer = RBDisplayList.Layer(taking: children,
                                           flags: variant == 2 ? 1 : variant == 3 ? 0x1000 : 0x80)
            let first = filter(offset: variant == 0 ? 0.0625 : 0)
            layer.appendFilter(first)
            if variant == 1 { first.next = RBDisplayList.GenericFilter(RBFilter.GaussianBlur(radius: 1, options: [])) }
            if variant == 4 {
                var matrix = ColorMatrix()
                matrix.a5 = 0.125
                first.filter.function = RBColorStyle.MatrixFn(RBColorStyle.Matrix(matrix: matrix))
            }
            let function = first.filter.function
            XCTAssertEqual(builder.lowerColorFilters(in: layer, extractingAlpha: true), 1)
            XCTAssertTrue(layer.firstFilter === first)
            XCTAssertTrue(first.filter.function === function)
            XCTAssertEqual(child.fill.value.components, SIMD4(0.5, 0.75, 1, 0.5))
            XCTAssertTrue(layer.items.elementsEqual(children, by: { $0 === $1 }))
        }
    }

    func testUnstyledGroupConsumesFilterBeforeApplyingWrapperAlpha() throws {
        let builder = RBDisplayList.Builder()
        builder.setProfile(.init(rawValue: 2))
        let children = [try item(), try item()]
        let layer = RBDisplayList.Layer(taking: children)
        let filter = filter()
        layer.appendFilter(filter)
        let wrapper = RBDisplayList.LayerItem(layer: layer, profile: builder.profile)
        wrapper.alpha = 0.75
        let destination = RBDisplayList.Layer(flags: 0x100)
        builder.draw(wrapper, in: destination)
        XCTAssertTrue(destination.singleItem === wrapper)
        XCTAssertEqual(wrapper.alpha, 0.375)
        XCTAssertTrue(wrapper.layer === layer)
        XCTAssertNil(layer.firstFilter)
        XCTAssertEqual(children[0].fill.value.components, SIMD4(0.25, 0.5625, 1, 0.5))
        destination.destroy()
        XCTAssertNil(wrapper.layer)
        XCTAssertNil(layer.firstItem)
        XCTAssertEqual(filter.filter.function.colorMatrix(options: []).a4, 0.5)
    }
}
