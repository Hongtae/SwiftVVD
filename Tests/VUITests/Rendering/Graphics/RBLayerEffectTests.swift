import Foundation
import XCTest
@testable import VUI

final class RBLayerEffectTests: XCTestCase {
    private func threshold() -> RBAlphaThresholdEffect {
        RBAlphaThresholdEffect(minimum: 0.25, maximum: 0.75,
            color: RecordedColor(.init(red: 1, green: 0.25, blue: 0.5, opacity: 0.75)))
    }

    func testScalarEffectCopyAndRetirementBelongToTheBuilderArena() throws {
        var builder: RBDisplayList.Builder? = .init()
        weak var heap = builder!.heap
        let original = RBDisplayList.GenericEffect(threshold(), using: builder!)
        let item = RBDisplayList.LayerItem(layer: .init(flags: 0), profile: .init(rawValue: 2))
        item.effect = .init(original)
        let copy = try XCTUnwrap(item.effect.copy(using: builder!).layerEffect as?
            RBDisplayList.GenericEffect<RBAlphaThresholdEffect>)
        XCTAssertFalse(copy === original)
        XCTAssertTrue(original.copyBeforeMutation)
        XCTAssertFalse(copy.copyBeforeMutation)
        XCTAssertEqual(copy.value.minimum, original.value.minimum)
        XCTAssertEqual(copy.value.maximum, original.value.maximum)
        XCTAssertEqual(copy.value.color.components, original.value.color.components)
        item.destroy()
        XCTAssertNotNil(heap)
        XCTAssertEqual(original.value.minimum, 0.25)
        XCTAssertEqual(copy.value.minimum, 0.25)
        builder = nil
        XCTAssertNil(heap, "Live scalar wrappers must not keep the retired Contents arena alive")
        withExtendedLifetime((item, original, copy)) {}
    }

    func testShadowProducerKeepsItsFilteredChildInsideSeparateThresholdEffect() throws {
        let builder = RBDisplayList.Builder()
        builder.setProfile(.init(rawValue: 2))
        defer { withExtendedLifetime(builder) {} }
        func item(_ rect: CGRect, alpha: Float) throws -> RBDisplayList.Item {
            var coverage = try XCTUnwrap(RBCoverage.Primitive(path: Path(rect)))
            coverage.mode = 1
            return RBDisplayList.GenericItem(coverage: coverage,
                fill: RBFill.Color(value: RecordedColor(.init(red: 1, green: 1, blue: 1, opacity: alpha))),
                transform: .identity, clip: nil)
        }
        let source = RBDisplayList.Layer(taking: [
            try item(CGRect(x: 3, y: 1, width: 11, height: 10), alpha: 0.5),
            try item(CGRect(x: 7, y: 5, width: 6, height: 7), alpha: 0.3)])
        let wrapper = RBDisplayList.LayerItem(layer: source, profile: builder.profile)
        wrapper.alpha = Float16(0.7)
        let style = RBDisplayList.ShadowStyle(builder: builder,
            color: RecordedColor(.init(red: 0.2, green: 0.8, blue: 0.35, opacity: 0.5)),
            radius: 0.5, offset: CGPoint(x: 1, y: 1), blendMode: .normal, options: .shadowOnly,
            transform: .identity, hasClip: false, filterOptions: [])
        style.next = RBDisplayList.AlphaThresholdStyle(builder: builder, effect: threshold(),
            transform: .identity, hasClip: false, filterOptions: [])
        builder.heap.ownObject(style)
        builder.heap.ownObject(style.next!)
        wrapper.style = style
        let destination = RBDisplayList.Layer(flags: 0x100)
        builder.draw(wrapper, in: destination)
        let outer = try XCTUnwrap(destination.singleItem as? RBDisplayList.LayerItem)
        XCTAssertFalse(outer === wrapper)
        XCTAssertEqual(outer.alpha, Float16(0.7))
        XCTAssertNil(outer.style)
        XCTAssertNil(outer.effect.projection)
        XCTAssertFalse(outer.effect.isEmpty)
        XCTAssertNotNil(outer.effect.layerEffect as? RBDisplayList.GenericEffect<RBAlphaThresholdEffect>)
        let alphaLayer = try XCTUnwrap(outer.layer)
        XCTAssertEqual(alphaLayer.flags, 0x82)
        XCTAssertEqual(alphaLayer.scale, 0)
        XCTAssertNil(alphaLayer.firstFilter)
        XCTAssertTrue(alphaLayer.singleItem === wrapper)
        XCTAssertEqual(wrapper.alpha, 1)
        XCTAssertTrue(wrapper.effect.isEmpty)
        XCTAssertTrue(wrapper.layer === source)
        XCTAssertEqual(source.flags, 0x400)
        XCTAssertEqual(source.scale, 1)
        let blur = try XCTUnwrap(source.firstFilter as? RBDisplayList.GenericFilter<RBFilter.GaussianBlur>)
        XCTAssertEqual(blur.filter.radii, SIMD2(repeating: 0.5))
        let matrix = try XCTUnwrap(blur.next as? RBDisplayList.GenericFilter<RBFilter.ColorMatrix>)
        XCTAssertNil(matrix.next)
        XCTAssertEqual(matrix.filter.function.colorMatrix(options: []).a4, 0.5)
        var input = RBBounds(origin: SIMD2(2, 0), size: SIMD2(15, 15))
        var output = RBBounds(origin: .zero, size: .zero)
        var flags: RBDisplayList.Layer.TaskFlag = []
        XCTAssertTrue(alphaLayer.computeROI(effect: outer.effect, input: &input, output: &output,
            flags: &flags, root: nil))
        XCTAssertEqual(flags, .outsetInput)
        XCTAssertEqual(input.origin, output.origin)
        XCTAssertEqual(input.size, output.size)
    }
}
