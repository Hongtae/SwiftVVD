import Foundation
import XCTest
@testable import VUI

final class RBLayerFilterTests: XCTestCase {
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
