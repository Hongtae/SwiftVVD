import Foundation
import XCTest
@testable import VUI

final class RBLayerROITests: XCTestCase {
    private func layer(rect: CGRect, scale: Float = 0) throws -> RBDisplayList.Layer {
        let coverage = try XCTUnwrap(RBCoverage.Primitive(path: Path(rect)))
        let fill = RBFill.Color(value: RecordedColor(.init(red: 1, green: 0, blue: 0)))
        let item = RBDisplayList.GenericItem(coverage: coverage, fill: fill,
                                            transform: .identity, clip: nil)
        return RBDisplayList.Layer(taking: [item], scale: scale)
    }

    private func values(_ bounds: RBBounds) -> [Int32] {
        [bounds.origin.x, bounds.origin.y, bounds.size.x, bounds.size.y]
    }

    func testEmptyROILeavesCallerOutputUntouched() throws {
        let layer = try layer(rect: CGRect(x: 4, y: 5, width: 6, height: 7))
        var input = RBBounds(origin: SIMD2(-20, -20), size: SIMD2(1, 1))
        var output = RBBounds(origin: SIMD2(99, 98), size: SIMD2(7, 6))
        var flags: RBDisplayList.Layer.TaskFlag = []
        XCTAssertFalse(layer.computeROI(effect: .init(), input: &input, output: &output,
                                        flags: &flags, root: nil))
        XCTAssertEqual(values(input), [0, 0, 0, 0])
        XCTAssertEqual(values(output), [99, 98, 7, 6])
        XCTAssertEqual(flags.rawValue, 0)
    }

    func testScaleChangesROIAndFlagsBeforeTaskPadding() throws {
        let source = try layer(rect: CGRect(x: 4, y: 5, width: 6, height: 7), scale: 0.5)
        let builder = RBDisplayList.Builder()
        let layer = source.copy(using: builder)
        XCTAssertEqual(layer.scale.bitPattern, source.scale.bitPattern)
        var input = RBBounds(origin: .zero, size: SIMD2(20, 20))
        var output = RBBounds(origin: .zero, size: .zero)
        var flags: RBDisplayList.Layer.TaskFlag = []
        XCTAssertTrue(layer.computeROI(effect: .init(), input: &input, output: &output,
                                       flags: &flags, root: nil))
        XCTAssertEqual(values(input), [4, 5, 6, 5])
        XCTAssertEqual(values(output), [4, 5, 6, 5])
        XCTAssertEqual(flags, .outsetInput)
        withExtendedLifetime(builder) {}
    }
}
