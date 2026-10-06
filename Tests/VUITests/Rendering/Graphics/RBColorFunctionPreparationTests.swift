import Foundation
import XCTest
@testable import VUI

final class RBColorFunctionPreparationTests: XCTestCase {
    typealias Property = RBColorMatrixFn.Property

    func testTypedPropertiesAndChainReductionsKeepOperandMeaning() {
        let brightness = RBColorStyle.MatrixFn(RBColorStyle.Brightness(amount: 0.25))
        let matrix = function(brightness.colorMatrix(options: []))
        XCTAssertFalse(brightness.test(.hasOffset, flags: .premultiplied))
        XCTAssertTrue(matrix.test(.hasOffset, flags: .premultiplied))
        XCTAssertTrue(brightness.test(.alphaIdentity, flags: []))
        let nearOne = Float(bitPattern: 0x3f800001)
        let contrast = RBColorStyle.MatrixFn(RBColorStyle.Contrast(amount: nearOne))
        XCTAssertFalse(contrast.test(.identity, flags: []))
        var diagonal = ColorMatrix.identity
        diagonal.a4 = 0.8
        let scale = function(diagonal)
        XCTAssertFalse(scale.test(.alphaIdentity, flags: []))
        XCTAssertTrue(scale.test(.alphaIdentity, flags: .extractAlpha))
        XCTAssertTrue(scale.test(.diagonal, flags: []))
        scale.next = brightness
        XCTAssertFalse(scale.test(.diagonal, flags: []))
        XCTAssertFalse(scale.test(.hasOffset, flags: []))
        scale.next = matrix
        XCTAssertTrue(scale.test(.hasOffset, flags: []))
        var alphaMultiply = ColorMatrix.zero
        alphaMultiply.r5 = 0.25
        alphaMultiply.a4 = 0.8
        let alpha = function(alphaMultiply)
        XCTAssertTrue(alpha.test(.alphaMultiply, flags: []))
        XCTAssertFalse(alpha.test(.alphaMultiply, flags: .premultiplied))
        alpha.next = function(.identity)
        XCTAssertFalse(alpha.test(.alphaMultiply, flags: []))
        var alphaOffset = ColorMatrix.identity
        alphaOffset.a5 = .nan
        alpha.next = function(alphaOffset)
        XCTAssertTrue(alpha.test(.hasAlphaOffset, flags: []))
        XCTAssertTrue(alpha.test(.hasOffset, flags: []))
        XCTAssertFalse(alpha.test(.alphaIdentity, flags: .extractAlpha))
    }

    func testPaintExtractsHalfAlphaWithoutChangingPaintOpacity() {
        let multiply = RBColorStyle.MatrixFn(RBColorStyle.ColorMultiply(
            color: RecordedColor(.init(red: 0.5, green: 1, blue: 0.7, opacity: 0.8))))
        var paint = RBFill.Color(value: RecordedColor(.init(red: 1, green: 1, blue: 1, opacity: 0.3)))
        let factor = paint.appendColorFunction(multiply, flags: [.nonlinear, .extractAlpha])
        XCTAssertEqual(factor.bitPattern, 0x3f4cc000)
        XCTAssertEqual(SIMD4<Float16>(paint.value.components), SIMD4(0.5, 1, Float16(0.7), Float16(0.3)))
        var matrix = ColorMatrix.zero
        matrix.r4 = 0.25
        matrix.g4 = 0.5
        matrix.b4 = 0.75
        matrix.a4 = 0.8
        var premultiplied = RBFill.Color(value: RecordedColor(.init(red: 1, green: 1, blue: 1, opacity: 0.5)))
        XCTAssertEqual(premultiplied.appendColorFunction(function(matrix),
            flags: [.nonlinear, .premultiplied, .extractAlpha]), factor)
        XCTAssertEqual(premultiplied.value.components, SIMD4(0.25, 0.5, 0.75, 0.5))
        XCTAssertEqual(RBColorFilterFlags([.linear, .nonlinear]).colorSpace(.sRGB), .linearSRGB)
        XCTAssertEqual(RBColorFilterFlags([]).colorSpace(.linearSRGB), .linearSRGB)
    }

    func testLayerAdmissionChecksAlphaPropertiesFlagsAndPublicBlendMeaning() throws {
        let builder = preparedBuilder()
        var matrix = ColorMatrix.identity
        matrix.a4 = 0.8
        let operation = function(matrix)
        let first = try primitive(), second = try primitive()
        let layer = RBDisplayList.Layer(taking: [first, second])
        XCTAssertFalse(RBDisplayList.Builder.canLowerColorFunction(operation, flags: .nonlinear, in: layer))
        XCTAssertTrue(RBDisplayList.Builder.canLowerColorFunction(operation, flags: [.nonlinear, .extractAlpha], in: layer))
        let compatible = Set([0, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25])
        for raw in 0..<28 {
            first.blendMode = .init(rawValue: Int32(raw))
            XCTAssertEqual(RBDisplayList.Builder.canLowerColorFunction(operation, flags: [.nonlinear, .extractAlpha],
                in: layer), compatible.contains(raw), "blend \(raw)")
        }
        first.blendMode = .normal
        let opaque = RBDisplayList.Layer(taking: [try primitive()], flags: 2)
        XCTAssertFalse(RBDisplayList.Builder.canLowerColorFunction(operation, flags: .extractAlpha, in: opaque))
        var offset = ColorMatrix.identity
        offset.g5 = 0.0625
        let offsetFunction = function(offset)
        XCTAssertTrue(RBDisplayList.Builder.canLowerColorFunction(offsetFunction, flags: .nonlinear, in: layer))
        XCTAssertFalse(RBDisplayList.Builder.canLowerColorFunction(offsetFunction,
            flags: [.nonlinear, .premultiplied], in: layer))
        let single = RBDisplayList.Layer(taking: [try primitive()])
        XCTAssertTrue(RBDisplayList.Builder.canLowerColorFunction(offsetFunction,
            flags: [.nonlinear, .premultiplied], in: single))
        single.firstItem!.alpha = 0.5
        XCTAssertFalse(RBDisplayList.Builder.canLowerColorFunction(offsetFunction,
            flags: [.nonlinear, .premultiplied], in: single))
        XCTAssertFalse(RBDisplayList.Builder.canLowerColorFunction(operation, flags: .extractAlpha, in: single))
        for flags: UInt32 in [1, 4, 8, 12] {
            let layer = RBDisplayList.Layer(taking: [try primitive(), try primitive()], flags: flags)
            let wrapper = RBDisplayList.LayerItem(layer: layer, profile: builder.profile)
            XCTAssertEqual(wrapper.canAppendColorFunction(operation, flags: .nonlinear), flags == 8)
            XCTAssertEqual(wrapper.canAppendColorFunction(operation, flags: .linear), flags == 4 || flags == 12)
        }
    }

    func testLoweringReturnsLastFactorAndNestedLayerConsumesItOnce() throws {
        let builder = preparedBuilder()
        let operation = RBColorStyle.MatrixFn(RBColorStyle.ColorMultiply(
            color: RecordedColor(.init(red: 0.5, green: 1, blue: 0.7, opacity: 0.8))))
        let first = try primitive(), second = try primitive()
        let layer = RBDisplayList.Layer(taking: [first, second])
        let wrapper = RBDisplayList.LayerItem(layer: layer, profile: builder.profile)
        wrapper.alpha = 0.7
        let factor = wrapper.appendColorFunction(operation, flags: .nonlinear, using: builder)
        XCTAssertEqual(factor, 1)
        XCTAssertEqual(wrapper.alpha.bitPattern, 14459)
        XCTAssertEqual(first.fill.value.components.w, 1)
        XCTAssertEqual(second.fill.value.components.w, 1)
        XCTAssertEqual(first.alpha, 1)
        XCTAssertEqual(second.alpha, 1)
        let oldAlpha = wrapper.alpha
        XCTAssertEqual(wrapper.appendColorFunction(operation, flags: [.nonlinear, .extractAlpha],
            using: builder).bitPattern, 0x3f4cc000)
        XCTAssertEqual(wrapper.alpha, oldAlpha)
        XCTAssertEqual(builder.lowerColorFunction(operation, flags: .extractAlpha,
            in: RBDisplayList.Layer()), 1)
        let singleChild = try primitive()
        let single = RBDisplayList.Layer(taking: [singleChild])
        XCTAssertEqual(builder.lowerColorFunction(operation, flags: .extractAlpha, in: single), 1)
        XCTAssertEqual(singleChild.fill.value.components.w, Float(Float16(0.8)))

        // Different child receivers make the returned-factor rule observable.
        final class Receiver: RBDisplayList.Item {
            let factor: Float
            var received: [RBColorFilterFlags] = []
            init(_ factor: Float) {
                self.factor = factor
                super.init()
            }
            override func appendColorFunction(_ function: RBColorMatrixFn, flags: RBColorFilterFlags,
                                              using builder: RBDisplayList.Builder) -> Float {
                received.append(flags)
                return factor
            }
        }
        let a = Receiver(0.25), b = Receiver(0.5)
        let mixed = RBDisplayList.Layer(taking: [a, b])
        XCTAssertEqual(builder.lowerColorFunction(operation, flags: .extractAlpha, in: mixed), 0.5)
        XCTAssertEqual(a.received, [.extractAlpha])
        XCTAssertEqual(b.received, [.extractAlpha])
    }

    func testRetainedFilterCopiesIncomingChainAndKeepsOldHead() throws {
        let builder = preparedBuilder()
        var original = ColorMatrix.identity
        original.a5 = 0.125
        let oldHead = function(original)
        let filter = RBDisplayList.GenericFilter(RBFilter.ColorMatrix(options: [], function: oldHead))
        let layer = RBDisplayList.Layer(taking: [try primitive()])
        layer.appendFilter(filter)
        let wrapper = RBDisplayList.LayerItem(layer: layer, profile: builder.profile)
        var offset = ColorMatrix.identity
        offset.g5 = 0.0625
        let incoming = function(offset)
        incoming.next = RBColorStyle.MatrixFn(RBColorStyle.Brightness(amount: 0.125))
        let tail = incoming.next
        XCTAssertTrue(wrapper.canAppendColorFunction(incoming, flags: .nonlinear))
        XCTAssertFalse(wrapper.canAppendColorFunction(incoming, flags: .linear))
        XCTAssertEqual(wrapper.appendColorFunction(incoming, flags: .nonlinear, using: builder), 1)
        XCTAssertTrue(layer.firstFilter === filter)
        XCTAssertTrue(filter.filter.function === oldHead)
        XCTAssertNotNil(oldHead.next)
        XCTAssertFalse(oldHead.next === incoming)
        XCTAssertFalse(oldHead.next?.next === tail)
        XCTAssertTrue(incoming.next === tail)
        XCTAssertNil(tail?.next)
        XCTAssertEqual(oldHead.colorMatrix(options: []).g5, 0.1875)
        XCTAssertEqual(oldHead.colorMatrix(options: []).a5, 0.125)
        layer.appendFilter(RBDisplayList.GenericFilter(RBFilter.GaussianBlur(radius: 1, options: [])))
        XCTAssertFalse(wrapper.canAppendColorFunction(incoming, flags: .nonlinear))
    }

    func testSharedApplySkipsIdentityAndDestroysZeroAlphaBeforeNextStyle() throws {
        let builder = preparedBuilder()
        let clip = RBDisplayList.ClipNode(clip: RBDisplayList.Clip.make(.init(transform: .identity,
            contents: .path(Path(CGRect(x: 0, y: 0, width: 8, height: 8)), .init(), []))), next: nil)
        let item = try primitive()
        XCTAssertTrue(builder.applyColorMatrixFunction(function(.identity), options: [], to: item,
            transform: .identity, clip: clip) === item)
        XCTAssertNil(item.clip)
        var offset = ColorMatrix.identity
        offset.g5 = 0.25
        XCTAssertTrue(builder.applyColorMatrixFunction(function(offset), options: [], to: item,
            transform: .identity, clip: clip) === item)
        XCTAssertTrue(item.clip === clip)
        let layer = RBDisplayList.Layer(taking: [try primitive()])
        let wrapper = RBDisplayList.LayerItem(layer: layer, profile: builder.profile)
        XCTAssertNil(builder.applyColorMatrixFunction(function(.zero), options: [], to: wrapper,
            transform: .identity, clip: nil))
        XCTAssertNil(wrapper.layer)
        XCTAssertNil(layer.firstItem)
        let destructive = try primitive()
        destructive.blendMode = .copy
        let retained = try XCTUnwrap(builder.applyColorMatrixFunction(function(.zero), options: [],
            to: destructive, transform: .identity, clip: nil) as? RBDisplayList.LayerItem)
        XCTAssertTrue(retained.layer?.firstItem === destructive)
        XCTAssertTrue(retained.layer?.firstFilter is RBDisplayList.GenericFilter<RBFilter.ColorMatrix>)
    }

    func testPublicColorMultiplyLowersBeforeThresholdAndPreservesRecording() throws {
        let list = RBDisplayList(viewport: CGRect(x: 0, y: 0, width: 31, height: 29))
        var context = context(list)
        context.opacity = 0.7
        context.addFilter(.alphaThreshold(min: 0.25, max: 0.75, color: .red))
        context.addFilter(.colorMultiply(Color(red: 0.5, green: 1, blue: 0.7, opacity: 0.8)))
        context.drawLayer { child in
            child.fill(Path(CGRect(x: 3, y: 1, width: 11, height: 10)),
                       with: .color(.white.opacity(0.5)), style: .init(antialiased: false))
            child.fill(Path(CGRect(x: 7, y: 5, width: 6, height: 7)),
                       with: .color(.white.opacity(0.3)), style: .init(antialiased: false))
        }
        let contents = list.moveContents()
        let root = try XCTUnwrap(contents.rootLayer)
        let source = try XCTUnwrap(root.singleItem as? RBDisplayList.LayerItem)
        let sourceStyle = source.style
        let sourceChildren = try XCTUnwrap(source.layer).items
        let builder = preparedBuilder()
        let copy = root.copy(using: builder)
        let wrapper = try XCTUnwrap(copy.singleItem as? RBDisplayList.LayerItem)
        let layer = try XCTUnwrap(wrapper.layer)
        XCTAssertEqual(wrapper.alpha.bitPattern, 14459)
        XCTAssertEqual(wrapper.state.opacity, Double(wrapper.alpha))
        XCTAssertNil(wrapper.style)
        XCTAssertTrue(layer.firstFilter is RBDisplayList.GenericFilter<RBAlphaThresholdEffect>)
        XCTAssertNil(layer.firstFilter?.next)
        for (index, item) in layer.items.enumerated() {
            let paint = try XCTUnwrap(item as? RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Color>)
            XCTAssertEqual(SIMD4<Float16>(paint.fill.value.components),
                SIMD4(0.5, 1, Float16(0.7), Float16(index == 0 ? 0.5 : 0.3)))
            XCTAssertEqual(item.alpha, 1)
            XCTAssertEqual(item.color?.components, paint.fill.value.components)
            XCTAssertTrue(item.recording!.preservesColorFunctionRange)
        }
        copy.destroy()
        XCTAssertTrue(source.style === sourceStyle)
        XCTAssertEqual(source.alpha.bitPattern, 14746)
        XCTAssertNil(source.layer?.firstFilter)
        XCTAssertTrue(source.layer!.items.elementsEqual(sourceChildren, by: { $0 === $1 }))
        XCTAssertEqual(sourceChildren[0].color?.components.x, 1)
        XCTAssertFalse(sourceChildren[0].recording!.preservesColorFunctionRange)
        withExtendedLifetime(contents) {}
    }

    func testPublicOuterMatrixKeepsPendingPathFilterOnItsExecutionAdapter() throws {
        let list = RBDisplayList(viewport: CGRect(x: 0, y: 0, width: 31, height: 29))
        var context = context(list)
        context.opacity = 0.7
        var outer = ColorMatrix.identity
        outer.g5 = 0.0625
        context.addFilter(.colorMatrix(outer))
        context.drawLayer { child in
            child.drawLayer { nested in
                var matrix = ColorMatrix.identity
                matrix.a5 = 0.125
                nested.addFilter(.colorMatrix(matrix))
                nested.translateBy(x: 0.375, y: -0.625)
                var path = Path(roundedRect: CGRect(x: 3.25, y: 4.5, width: 21.5, height: 19.25), cornerRadius: 3.5)
                path.addRoundedRect(in: CGRect(x: 4.25, y: 5.5, width: 19.5, height: 17.25),
                                    cornerSize: CGSize(width: 2.5, height: 2.5))
                nested.fill(path, with: .color(.red.opacity(0.37)), style: .init(eoFill: true))
            }
            child.fill(Path(CGRect(x: 12, y: 10, width: 10, height: 9)), with: .color(.green.opacity(0.31)))
        }
        let contents = list.moveContents()
        let root = try XCTUnwrap(contents.rootLayer)
        let builder = preparedBuilder()
        let prepared = root.copy(using: builder)
        let wrapper = try XCTUnwrap(prepared.singleItem as? RBDisplayList.LayerItem)
        // Path alpha-offset filtering still belongs to the command executor.
        // Keep the outer operation behind that unconsumed inner Style.
        XCTAssertTrue(wrapper.style is RBDisplayList.ColorMatrixStyle)
        XCTAssertNil(wrapper.layer?.firstFilter)
        let nested = try XCTUnwrap(wrapper.layer?.firstItem as? RBDisplayList.LayerItem)
        let input = try XCTUnwrap(nested.layer?.singleItem)
        XCTAssertTrue(input.style is RBDisplayList.ColorMatrixStyle)
        XCTAssertNil(nested.layer?.firstFilter)
        XCTAssertNotNil(root.singleItem?.style)
        prepared.destroy()
        XCTAssertNotNil((root.singleItem as? RBDisplayList.LayerItem)?.layer)
        withExtendedLifetime(contents) {}
    }

    private func function(_ matrix: ColorMatrix) -> RBColorMatrixFn {
        RBColorStyle.MatrixFn(RBColorStyle.Matrix(matrix: matrix))
    }

    private func primitive() throws -> RBDisplayList.GenericItem<RBCoverage.Primitive, RBFill.Color> {
        let coverage = try XCTUnwrap(RBCoverage.Primitive(path: Path(CGRect(x: 0, y: 0, width: 8, height: 8))))
        return .init(coverage: coverage, fill: .init(value: RecordedColor(.init(red: 1, green: 1, blue: 1, opacity: 1))),
                     transform: .identity, clip: nil)
    }

    private func preparedBuilder() -> RBDisplayList.Builder {
        let builder = RBDisplayList.Builder()
        builder.setProfile(.init(rawValue: 2))
        return builder
    }

    private func context(_ list: RBDisplayList) -> GraphicsContext {
        GraphicsContext(recording: list, environment: .init(),
            inputs: .init(sceneResources: SceneResources(), viewport: CGRect(x: 0, y: 0, width: 31, height: 29),
                          contentScaleFactor: 1, resourceCommandQueue: nil))
    }
}
