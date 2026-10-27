import Foundation
import XCTest
@testable import VUI

final class RBLayerFilterTests: XCTestCase {
    func testDiscardedColorPreservesFilterOrderAndSourceOwners() throws {
        for requiresRGB in [false, true] {
            let source = RBDisplayList.Layer(flags: 0x80)
            let saturation = RBDisplayList.GenericFilter(RBFilter.ColorMatrix(options: [],
                function: RBColorStyle.MatrixFn(RBColorStyle.Saturation(amount: 0.35))))
            let firstBlur = RBDisplayList.GenericFilter(RBFilter.GaussianBlur(radius: 1, options: []))
            var matrix = ColorMatrix.identity
            matrix.a4 = requiresRGB ? 0 : 0.65
            matrix.a1 = requiresRGB ? 0.5 : 0
            let alpha = RBDisplayList.GenericFilter(RBFilter.ColorMatrix(options: [],
                function: RBColorStyle.MatrixFn(RBColorStyle.Matrix(matrix: matrix))))
            let secondBlur = RBDisplayList.GenericFilter(RBFilter.GaussianBlur(radius: 2, options: []))
            let contrast = RBDisplayList.GenericFilter(RBFilter.ColorMatrix(options: [],
                function: RBColorStyle.MatrixFn(RBColorStyle.Contrast(amount: 1.4))))
            for filter in [saturation, firstBlur, alpha, secondBlur, contrast] as [RBDisplayList.LayerFilter] {
                source.appendFilter(filter)
            }
            let builder = RBDisplayList.Builder()
            let copy = source.copy(using: builder)
            copy.discardColor()
            var filters: [RBDisplayList.LayerFilter] = []
            var current = copy.firstFilter
            while let filter = current {
                filters.append(filter)
                current = filter.next
            }
            XCTAssertEqual(copy.flags & 2 != 0, !requiresRGB)
            XCTAssertEqual(filters.count, requiresRGB ? 4 : 3)
            let offset = requiresRGB ? 1 : 0
            let copiedFirstBlur = try XCTUnwrap(filters[offset] as? RBDisplayList.GenericFilter<RBFilter.GaussianBlur>)
            let copiedAlpha = try XCTUnwrap(filters[offset + 1] as? RBDisplayList.GenericFilter<RBFilter.ColorMatrix>)
            let copiedSecondBlur = try XCTUnwrap(filters[offset + 2] as? RBDisplayList.GenericFilter<RBFilter.GaussianBlur>)
            XCTAssertEqual(copiedFirstBlur.filter.radii, SIMD2(repeating: 1))
            XCTAssertEqual(copiedSecondBlur.filter.radii, SIMD2(repeating: 2))
            XCTAssertEqual(copiedAlpha.filter.function.colorMatrix(options: []).a1, matrix.a1)
            XCTAssertEqual(copiedAlpha.filter.function.colorMatrix(options: []).a4, matrix.a4)
            XCTAssertNil(copiedSecondBlur.next)
            let identities = filters.map(ObjectIdentifier.init)
            copy.discardColor()
            var repeated: [ObjectIdentifier] = []
            current = copy.firstFilter
            while let filter = current {
                repeated.append(ObjectIdentifier(filter))
                current = filter.next
            }
            XCTAssertEqual(repeated, identities)
            XCTAssertEqual(source.flags, 0x80)
            XCTAssertTrue(source.firstFilter === saturation)
            XCTAssertTrue(saturation.next === firstBlur)
            XCTAssertTrue(firstBlur.next === alpha)
            XCTAssertTrue(alpha.next === secondBlur)
            XCTAssertTrue(secondBlur.next === contrast)
            XCTAssertNil(contrast.next)
            XCTAssertFalse(copiedAlpha.filter.function === alpha.filter.function)
        }
    }

    func testNestedFilteredSingletonTransfersOwnersBeforeCopyCombinesBlur() throws {
        var primitive = try XCTUnwrap(RBCoverage.Primitive(path: Path(CGRect(x: 3, y: 3, width: 11, height: 10))))
        primitive.mode = 1
        let paint = RBDisplayList.GenericItem(coverage: primitive,
            fill: RBFill.Color(value: RecordedColor(.init(red: 1, green: 1, blue: 1, opacity: 0.5))),
            transform: .identity, clip: nil)
        let child = RBDisplayList.Layer(taking: [paint], flags: 0x480)
        let threshold = RBDisplayList.GenericFilter(RBAlphaThresholdEffect(
            minimum: 0.25, maximum: 0.75,
            color: RecordedColor(.init(red: 1, green: 0, blue: 0))))
        let innerBlur = RBDisplayList.GenericFilter(RBFilter.GaussianBlur(radius: 1, options: []))
        child.appendFilter(threshold)
        child.appendFilter(innerBlur)
        let item = RBDisplayList.LayerItem(layer: child, profile: .init(rawValue: 2))
        let source = RBDisplayList.Layer(taking: [item], flags: 0x400)
        let outerBlur = RBDisplayList.GenericFilter(RBFilter.GaussianBlur(radius: 1, options: []))
        source.appendFilter(outerBlur)
        let wrapper = RBDisplayList.LayerItem(layer: source, profile: .init(rawValue: 2))
        wrapper.alpha = Float16(0.6)
        let builder = RBDisplayList.Builder()
        builder.setProfile(.init(rawValue: 2))
        let destination = RBDisplayList.Layer()
        builder.draw(wrapper, in: destination)

        XCTAssertTrue(destination.singleItem === item)
        XCTAssertTrue(item.layer === child)
        XCTAssertEqual(item.alpha, Float16(0.6))
        XCTAssertNil(source.firstItem)
        XCTAssertNil(source.firstFilter)
        XCTAssertNil(wrapper.layer)
        XCTAssertTrue(child.firstFilter === threshold)
        XCTAssertTrue(threshold.next === innerBlur)
        XCTAssertTrue(innerBlur.next === outerBlur)
        XCTAssertEqual(innerBlur.filter.radii, SIMD2(repeating: 1))
        XCTAssertEqual(child.flags, 0x480)
        XCTAssertEqual(child.scale, 0)

        let copied = destination.copy(using: builder)
        let copiedItem = try XCTUnwrap(copied.singleItem as? RBDisplayList.LayerItem)
        let copiedLayer = try XCTUnwrap(copiedItem.layer)
        let copiedThreshold = try XCTUnwrap(copiedLayer.firstFilter as? RBDisplayList.GenericFilter<RBAlphaThresholdEffect>)
        let copiedBlur = try XCTUnwrap(copiedThreshold.next as? RBDisplayList.GenericFilter<RBFilter.GaussianBlur>)
        XCTAssertFalse(copiedThreshold === threshold)
        XCTAssertFalse(copiedBlur === innerBlur)
        XCTAssertNil(copiedBlur.next)
        XCTAssertEqual(copiedBlur.filter.radii, SIMD2(repeating: Float(2).squareRoot()))
        XCTAssertTrue(innerBlur.next === outerBlur)
        XCTAssertEqual(innerBlur.filter.radii, SIMD2(repeating: 1))
        source.destroy()
        XCTAssertTrue(child.firstItem === paint)
        XCTAssertTrue(threshold.next === innerBlur)
        withExtendedLifetime((builder, destination, copied)) {}
    }

    private func function(_ offset: Float) -> RBColorMatrixFn {
        var matrix = ColorMatrix.identity
        matrix.a5 = offset
        return RBColorStyle.MatrixFn(RBColorStyle.Matrix(matrix: matrix))
    }

    func testAppendingFunctionRetainsTheExistingHeadAndBothChains() {
        let first = function(0.1)
        let second = function(0.2)
        let third = function(0.3)
        let fourth = function(0.4)
        first.next = second
        third.next = fourth
        let result = third.append(first)
        XCTAssertTrue(result === first)
        XCTAssertTrue(first.next === second)
        XCTAssertTrue(second.next === third)
        XCTAssertTrue(third.next === fourth)
        XCTAssertNil(fourth.next)
    }

    func testLayerFilterAppendPreservesFunctionOwnersAndEvaluationOrder() throws {
        var scale = ColorMatrix.identity
        scale.r1 = 2
        var offset = ColorMatrix.identity
        offset.r5 = 0.5
        let first = RBColorStyle.MatrixFn(RBColorStyle.Matrix(matrix: scale))
        let second = RBColorStyle.MatrixFn(RBColorStyle.Matrix(matrix: offset))
        let layer = RBDisplayList.Layer(flags: 0)
        let filter = RBDisplayList.GenericFilter(RBFilter.ColorMatrix(options: [], function: first))
        layer.appendFilter(filter)
        layer.appendFilter(RBDisplayList.GenericFilter(RBFilter.ColorMatrix(options: [], function: second)))
        XCTAssertTrue(layer.firstFilter === filter)
        XCTAssertNil(filter.next)
        XCTAssertTrue(filter.filter.function === first)
        XCTAssertTrue(first.next === second)
        XCTAssertNil(second.next)
        let matrix = filter.filter.function.colorMatrix(options: [])
        XCTAssertEqual(matrix.r1, 2)
        XCTAssertEqual(matrix.r5, 0.5)
        XCTAssertEqual(matrix.applying(to: SIMD4(0.25, 0, 0, 1), linear: false).x, 1)

        let builder = RBDisplayList.Builder()
        let copy = try XCTUnwrap(filter.copy(using: builder) as? RBDisplayList.GenericFilter<RBFilter.ColorMatrix>)
        XCTAssertFalse(copy.filter.function === first)
        XCTAssertFalse(copy.filter.function.next === second)
        XCTAssertEqual(copy.filter.function.colorMatrix(options: []).r5, 0.5)
        copy.filter.function.next = nil
        XCTAssertTrue(first.next === second)
        XCTAssertEqual(copy.filter.function.colorMatrix(options: []).r5, 0)
    }

    func testAppendingToAnEmptyFunctionChainReturnsTheOriginalOwner() {
        let first = function(0.1)
        let second = function(0.2)
        first.next = second
        XCTAssertTrue(first.append(nil) === first)
        XCTAssertTrue(first.next === second)
        XCTAssertNil(second.next)
    }

    func testFilterDODFollowsSourceBoundsWithoutExpandingStyleAdmission() throws {
        let source = CGRect(x: CGFloat(Float(6.975)), y: CGFloat(Float(7.63125)),
                            width: CGFloat(Float(18.9375)), height: CGFloat(Float(14.512499)))
        let item = RBDisplayList.RecordedBoundsItem(source)
        var matrix = ColorMatrix.identity
        matrix.a4 = 0.7
        matrix.a5 = 0.2
        let builder = RBDisplayList.Builder()
        defer { withExtendedLifetime(builder) {} }
        item.style = RBDisplayList.ColorMatrixStyle(builder: builder, matrix: matrix, transform: .identity,
                                                  hasClip: false, filterOptions: [])
        builder.heap.ownObject(item.style!)
        XCTAssertEqual(item.styledBounds(item.style, flags: .init(rawValue: 5)), RBRect(source))
        let layer = RBDisplayList.Layer(taking: [item])
        XCTAssertEqual(layer.boundingRect, source)
        let filter = RBDisplayList.GenericFilter(RBFilter.ColorMatrix(options: [],
            function: RBColorStyle.MatrixFn(RBColorStyle.Matrix(matrix: matrix))))
        layer.appendFilter(filter)
        XCTAssertEqual(RBRect(layer.boundingRect), .infinite)
        XCTAssertEqual(filter.inputBounds, RBRect(source))
        XCTAssertEqual(item.styledBounds(item.style, flags: []), RBRect(source))
    }

    func testDODUsesRetainedFunctionNodesAndHalfAlphaOffset() {
        for offset: Float in [0, -0.0, Float(Float16.leastNonzeroMagnitude) * 0.25,
                              Float(Float16.leastNonzeroMagnitude), -0.2, 0.2] {
            let filter = RBFilter.ColorMatrix(options: [], function: function(offset))
            let source = RBRect(CGRect(x: 3, y: 4, width: 5, height: 6))
            var output = source
            filter.dod(&output)
            XCTAssertEqual(output, Float16(offset) == 0 ? source : .infinite)
        }
        let chain = function(-0.2).append(function(0.2))
        XCTAssertEqual(chain.colorMatrix(options: []).a5, 0)
        var output = RBRect(CGRect(x: 3, y: 4, width: 5, height: 6))
        RBFilter.ColorMatrix(options: [], function: chain).dod(&output)
        XCTAssertEqual(output, .infinite)
    }

    func testLayerCopyOwnsIndependentFilterFunctionsAndOriginalInputBounds() throws {
        var primitive = try XCTUnwrap(RBCoverage.Primitive(path: Path(CGRect(x: 3, y: 4, width: 5, height: 6))))
        primitive.mode = 1
        let source = RBDisplayList.Layer(taking: [RBDisplayList.GenericItem(
            coverage: primitive, fill: RBFill.Color(value: RecordedColor(.init(red: 1, green: 0, blue: 0))),
            transform: .identity, clip: nil)])
        let filter = RBDisplayList.GenericFilter(RBFilter.ColorMatrix(options: [], function: function(0.2)))
        source.appendFilter(filter)
        let builder = RBDisplayList.Builder()
        let copied = source.copy(using: builder)
        let copy = try XCTUnwrap(copied.firstFilter as? RBDisplayList.GenericFilter<RBFilter.ColorMatrix>)
        XCTAssertFalse(copy === filter)
        XCTAssertFalse(copy.filter.function === filter.filter.function)
        XCTAssertEqual(copy.inputBounds, RBRect(.zero))
        XCTAssertEqual(RBRect(copied.boundingRect), .infinite)
        XCTAssertEqual(copy.inputBounds, RBRect(CGRect(x: 3, y: 4, width: 5, height: 6)))
        copy.filter.function = function(0.4).append(copy.filter.function)
        XCTAssertNotNil(copy.filter.function.next)
        XCTAssertNil(filter.filter.function.next)
        copied.applyTransform(.init(builder: builder, transform: .init(translationX: 2, y: -1)))
        XCTAssertEqual(RBRect(copied.boundingRect), .infinite)
        XCTAssertEqual(copy.inputBounds, RBRect(CGRect(x: 5, y: 3, width: 5, height: 6)))
        XCTAssertEqual(RBRect(source.boundingRect), .infinite)
        XCTAssertEqual(filter.inputBounds, RBRect(CGRect(x: 3, y: 4, width: 5, height: 6)))
    }
}
