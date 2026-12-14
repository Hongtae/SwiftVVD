import Foundation
import XCTest
@testable import VUI

final class RBLayerBuilderTests: XCTestCase {
    func testPreparedNestedSingletonTransfersItsFilteredChild() throws {
        let builder = RBDisplayList.Builder()
        builder.setProfile(.init(rawValue: 2))
        let coverage = try XCTUnwrap(RBCoverage.Primitive(path: Path(CGRect(x: 3, y: 4, width: 8, height: 9))))
        let paint = RBDisplayList.GenericItem(coverage: coverage,
            fill: RBFill.Color(value: RecordedColor(SIMD4(1, 0, 0, 0.37), colorSpace: .sRGB)),
            transform: .identity, clip: nil)
        let filtered = RBDisplayList.Layer(taking: [paint], flags: 0x80)
        var matrix = ColorMatrix()
        matrix.a5 = 0.125
        let function = RBColorStyle.MatrixFn(RBColorStyle.Matrix(matrix: matrix))
        let filter = RBDisplayList.GenericFilter(RBFilter.ColorMatrix(options: [], function: function))
        filtered.appendFilter(filter)
        let child = RBDisplayList.LayerItem(layer: filtered, profile: builder.profile)
        let intermediate = RBDisplayList.Layer(taking: [child])
        let wrapper = RBDisplayList.LayerItem(layer: intermediate, profile: builder.profile)
        let destination = RBDisplayList.Layer(flags: 0x100)
        builder.draw(wrapper, in: destination)
        XCTAssertTrue(destination.singleItem === child)
        XCTAssertNil(wrapper.layer)
        XCTAssertNil(intermediate.firstItem)
        XCTAssertTrue(child.layer === filtered)
        XCTAssertTrue(filtered.singleItem === paint)
        XCTAssertTrue(filtered.firstFilter === filter)
        XCTAssertTrue(filter.filter.function === function)
        XCTAssertNil(function.next)
        XCTAssertEqual(child.alpha, 1)
        XCTAssertEqual(filtered.flags, 0x80)
        destination.destroy()
        XCTAssertNil(child.layer)
    }

    func testUnstyledSingletonTransfersItsFilteredChildAndClipAfterBackground() throws {
        let builder = RBDisplayList.Builder()
        builder.setProfile(.init(rawValue: 2))
        let coverage = try XCTUnwrap(RBCoverage.Primitive(path: Path(CGRect(x: 3, y: 4, width: 8, height: 9))))
        let paint = RBDisplayList.GenericItem(coverage: coverage,
            fill: RBFill.Color(value: RecordedColor(SIMD4(1, 0, 0, 0.37), colorSpace: .sRGB)),
            transform: .identity, clip: nil)
        let filtered = RBDisplayList.Layer(taking: [paint], flags: 0x80)
        var matrix = ColorMatrix()
        matrix.a5 = 0.125
        let function = RBColorStyle.MatrixFn(RBColorStyle.Matrix(matrix: matrix))
        let filter = RBDisplayList.GenericFilter(RBFilter.ColorMatrix(options: [], function: function))
        filtered.appendFilter(filter)
        let child = RBDisplayList.LayerItem(layer: filtered, profile: builder.profile)
        let intermediate = RBDisplayList.Layer(taking: [child])
        let wrapper = RBDisplayList.LayerItem(layer: intermediate, profile: builder.profile)
        let destination = RBDisplayList.Layer(flags: 0x100)
        let prefix = try primitive()
        destination.appendItem(prefix)
        let clip = RBDisplayList.ClipNode(clip: RBDisplayList.Clip.make(.init(
            transform: .identity, contents: .path(Path(CGRect(x: 3, y: 4, width: 4, height: 9)),
                .init(antialiased: false), []))), next: nil)
        wrapper.clip = clip
        builder.draw(wrapper, in: destination)
        XCTAssertTrue(destination.firstItem === prefix)
        XCTAssertTrue(prefix.next === child)
        XCTAssertTrue(destination.lastItem === child)
        XCTAssertNil(child.next)
        XCTAssertTrue(child.clip === clip)
        XCTAssertNil(wrapper.layer)
        XCTAssertNil(intermediate.firstItem)
        XCTAssertTrue(child.layer === filtered)
        XCTAssertTrue(filtered.singleItem === paint)
        XCTAssertTrue(filtered.firstFilter === filter)
        XCTAssertTrue(filter.filter.function === function)
        XCTAssertNil(function.next)
        XCTAssertEqual(child.alpha, 1)
        XCTAssertEqual(filtered.flags, 0x80)
        destination.destroy()
        XCTAssertNil(child.layer)
    }

    func testPreparedSingletonTransfersItsChildBeforeDestroyingTheWrapper() throws {
        let builder = RBDisplayList.Builder()
        builder.setProfile(.init(rawValue: 2))
        let destination = RBDisplayList.Layer(flags: 0x100)
        let prefix = try primitive()
        destination.appendItem(prefix)
        let child = try primitive()
        child.alpha = 0.5
        let originalClip = RBDisplayList.ClipNode(clip: RBDisplayList.Clip.make(.init(
            transform: .identity, contents: .path(Path(CGRect(x: 3, y: 4, width: 4, height: 9)),
                .init(antialiased: false), []))), next: nil)
        let childLayer = RBDisplayList.Layer(taking: [child])
        let wrapper = RBDisplayList.LayerItem(layer: childLayer, profile: builder.profile)
        wrapper.alpha = 0.75
        wrapper.clip = originalClip
        builder.draw(wrapper, in: destination)
        XCTAssertTrue(destination.firstItem === prefix)
        XCTAssertTrue(prefix.next === child)
        XCTAssertTrue(destination.lastItem === child)
        XCTAssertNil(child.next)
        XCTAssertEqual(child.alpha, 0.375)
        XCTAssertTrue(child.clip === originalClip)
        XCTAssertNil(childLayer.firstItem)
        XCTAssertNil(wrapper.layer)
        XCTAssertEqual(child.fill.value.components, SIMD4(1, 0, 0, 1))
    }

    func testSingletonExtractionKeepsUnconnectedGroupOwners() throws {
        for variant in 0..<8 {
            let builder = RBDisplayList.Builder()
            if variant != 0 { builder.setProfile(.init(rawValue: 2)) }
            let destination = RBDisplayList.Layer(flags: 0x100)
            let child = try primitive()
            // Admission collects the child's blend flags when it is appended.
            if variant == 6 { child.blendMode = .multiply }
            let layer = RBDisplayList.Layer(taking: [child], flags: variant == 3 ? 2 : variant == 4 ? 0x1000 : 0)
            let wrapper = RBDisplayList.LayerItem(layer: layer, profile: builder.profile)
            switch variant {
            case 1: layer.appendItem(try primitive())
            case 2: layer.scale = 0.5
            case 5: wrapper.blendMode = .copy
            case 6: XCTAssertEqual(layer.flags & 0x4000, 0x4000)
            case 7:
                layer.appendFilter(RBDisplayList.GenericFilter(RBAlphaThresholdEffect(
                    minimum: 0.25, maximum: 0.75,
                    color: RecordedColor(.init(red: 1, green: 0, blue: 0)))))
            default: break
            }
            builder.draw(wrapper, in: destination)
            if variant == 1 || variant == 4 {
                // The whole-chain receiver accepts eligible single and
                // multiple item groups before singleton extraction.
                XCTAssertEqual(destination.items.count, variant == 1 ? 2 : 1)
                XCTAssertTrue(destination.firstItem === child)
                XCTAssertNil(wrapper.layer)
                XCTAssertNil(layer.firstItem)
                XCTAssertNil(layer.lastItem)
                if variant == 4 {
                    XCTAssertEqual(layer.flags, 0)
                    XCTAssertEqual(destination.flags, 0x1100)
                }
                continue
            }
            XCTAssertTrue(destination.singleItem === wrapper, "variant \(variant)")
            XCTAssertTrue(wrapper.layer === layer)
            XCTAssertTrue(layer.firstItem === child)
        }
    }

    func testThresholdPreparationPreservesPublicSourceAndGroupOpacity() throws {
        let viewport = CGRect(x: 0, y: 0, width: 31, height: 29)
        let list = RBDisplayList(viewport: viewport)
        var context = GraphicsContext(recording: list, environment: .init(),
            inputs: .init(sceneResources: SceneResources(), viewport: viewport,
                          contentScaleFactor: 1, resourceCommandQueue: nil))
        context.opacity = 0.7
        context.addFilter(.alphaThreshold(min: 0.25, max: 0.75, color: .red))
        context.drawLayer { child in
            child.fill(Path(CGRect(x: 3, y: 1, width: 11, height: 10)),
                       with: .color(.white.opacity(0.5)), style: .init(antialiased: false))
            child.fill(Path(CGRect(x: 7, y: 5, width: 6, height: 7)),
                       with: .color(.white.opacity(0.3)), style: .init(antialiased: false))
        }
        let contents = list.moveContents()
        let root = try XCTUnwrap(contents.rootLayer)
        let source = try XCTUnwrap(root.singleItem as? RBDisplayList.LayerItem)
        let sourceLayer = try XCTUnwrap(source.layer)
        let children = sourceLayer.items
        let style = try XCTUnwrap(source.style as? RBDisplayList.AlphaThresholdStyle)
        for profile: UInt8 in [0, 2] {
            let builder = RBDisplayList.Builder()
            builder.setProfile(.init(rawValue: profile))
            let prepared = root.copy(using: builder)
            let wrapper = try XCTUnwrap(prepared.singleItem as? RBDisplayList.LayerItem)
            let layer = try XCTUnwrap(wrapper.layer)
            XCTAssertEqual(wrapper.alpha, Float16(0.7))
            XCTAssertEqual(wrapper.state.opacity, source.state.opacity)
            XCTAssertEqual(layer.items.count, 2)
            XCTAssertTrue(layer.items.allSatisfy { $0.alpha == 1 })
            XCTAssertEqual(layer.scale, 0)
            XCTAssertEqual(layer.flags, 0)
            if profile == 0 {
                XCTAssertTrue(wrapper.style === style)
                XCTAssertNil(layer.firstFilter)
            } else {
                XCTAssertNil(wrapper.style)
                let filter = try XCTUnwrap(layer.firstFilter as? RBDisplayList.GenericFilter<RBAlphaThresholdEffect>)
                XCTAssertEqual(filter.filter.minimum, 0.25)
                XCTAssertEqual(filter.filter.maximum, 0.75)
                XCTAssertEqual(filter.filter.color.components, style.effect.color.components)
                XCTAssertNil(filter.next)
                let copied = layer.copy(using: builder)
                XCTAssertFalse(copied.firstFilter === filter)
                XCTAssertFalse(copied.firstItem === layer.firstItem)
                copied.destroy()
                XCTAssertTrue(layer.firstFilter === filter)
            }
            prepared.destroy()
            XCTAssertNil(wrapper.layer)
            XCTAssertTrue(source.layer === sourceLayer)
            XCTAssertTrue(source.style === style)
            XCTAssertNil(sourceLayer.firstFilter)
            XCTAssertTrue(sourceLayer.items.elementsEqual(children, by: { $0 === $1 }))
            XCTAssertEqual(style.effect.minimum, 0.25)
        }
    }

    func testThresholdAppendsAfterExistingFilterBeforeNextStyle() throws {
        final class ReceivingStyle: RBDisplayList.Style {
            weak var received: RBDisplayList.Item?
            override func draw(_ item: RBDisplayList.Item, in layer: RBDisplayList.Layer,
                               using builder: RBDisplayList.Builder) {
                received = item
                layer.appendItem(item)
            }
        }
        let builder = RBDisplayList.Builder()
        builder.setProfile(.init(rawValue: 2))
        let children = [try primitive(), try primitive()]
        let sourceLayer = RBDisplayList.Layer(taking: children, flags: 0x400)
        let gaussian = RBDisplayList.GenericFilter(RBFilter.GaussianBlur(radius: 0.5, options: []))
        sourceLayer.appendFilter(gaussian)
        let source = RBDisplayList.LayerItem(layer: sourceLayer, profile: builder.profile)
        source.alpha = Float16(0.7)
        let style = RBDisplayList.AlphaThresholdStyle(builder: builder,
            effect: .init(minimum: 0.25, maximum: 0.75,
                          color: RecordedColor(.init(red: 1, green: 0, blue: 0))),
            transform: .init(scaleX: 2, y: 2), hasClip: false, filterOptions: [])
        let next = ReceivingStyle(builder: builder, value: 0, transform: .identity,
                                  hasClip: false, filterOptions: [])
        style.next = next
        builder.heap.ownObject(style)
        builder.heap.ownObject(next)
        let clip = RBDisplayList.ClipNode(clip: RBDisplayList.Clip.make(.init(
            transform: .identity, contents: .path(Path(CGRect(x: 0, y: 0, width: 31, height: 29)),
                                                .init(antialiased: false), []))), next: nil)
        style.clip = clip
        source.style = style
        let destination = RBDisplayList.Layer(flags: 0x100)
        builder.draw(source, in: destination)
        XCTAssertTrue(destination.singleItem === source)
        XCTAssertTrue(next.received === source)
        XCTAssertNil(source.style)
        XCTAssertTrue(source.clip === clip)
        XCTAssertTrue(source.layer === sourceLayer)
        XCTAssertEqual(source.alpha, Float16(0.7))
        XCTAssertTrue(sourceLayer.items.elementsEqual(children, by: { $0 === $1 }))
        XCTAssertTrue(sourceLayer.firstFilter === gaussian)
        let threshold = try XCTUnwrap(gaussian.next as? RBDisplayList.GenericFilter<RBAlphaThresholdEffect>)
        XCTAssertNil(threshold.next)
        XCTAssertEqual(threshold.filter.minimum, 0.25)
        XCTAssertEqual(threshold.filter.maximum, 0.75)
        XCTAssertEqual(gaussian.filter.radii, SIMD2(repeating: 0.5))
    }

    func testThresholdSeparatesEffectAndCommandBoundaries() throws {
        for variant in 0..<11 {
            let builder = RBDisplayList.Builder()
            builder.setProfile(.init(rawValue: 2))
            builder.preservesExecutionCommands = variant == 10
            let child = try primitive()
            let nested: RBDisplayList.Item = variant == 4
                ? RBDisplayList.LayerItem(layer: .init(taking: [try primitive()], scale: 1), profile: builder.profile)
                : child
            let layer = RBDisplayList.Layer(taking: variant == 0 ? [] : [nested], flags: variant == 2 ? 2 : 0)
            if variant == 1 { layer.scale = 1 }
            let source = RBDisplayList.LayerItem(layer: layer, profile: builder.profile)
            if variant == 3 { source.effect = .init(projection: RBProjectionMatrix(ProjectionTransform(CGAffineTransform.identity))) }
            let style = RBDisplayList.AlphaThresholdStyle(builder: builder,
                effect: .init(minimum: 0.25, maximum: variant == 5 ? 0.25 : 0.75,
                              color: RecordedColor(.init(red: 1, green: 0, blue: 0))),
                transform: variant == 6 ? .init(scaleX: 0, y: 1) : .identity,
                hasClip: false, filterOptions: variant == 7 ? .linearColor : [])
            if variant == 8 || variant == 9 {
                style.clip = RBDisplayList.ClipNode(clip: RBDisplayList.Clip.make(.init(
                    transform: .identity, contents: .path(Path(ellipseIn: CGRect(x: 0, y: 0, width: 20, height: 20)),
                                                        .init(), []))), next: nil)
                if variant == 9 {
                    style.clip = RBDisplayList.ClipNode(clip: style.clip!.clip, next: style.clip)
                }
            }
            builder.heap.ownObject(style)
            let item: RBDisplayList.Item = variant == 0 || variant == 10 ? child : source
            if variant == 10 {
                let viewport = CGRect(x: 0, y: 0, width: 20, height: 20)
                let context = GraphicsContext(recording: RBDisplayList(viewport: viewport), environment: .init(),
                    inputs: .init(sceneResources: SceneResources(), viewport: viewport,
                                  contentScaleFactor: 1, resourceCommandQueue: nil))
                item.recording = .init(state: .init(context),
                    contents: .fill(Path(viewport), .color(.red), .init()), geometryBounds: viewport)
            }
            item.style = style
            let destination = RBDisplayList.Layer(flags: 0x100)
            builder.draw(item, in: destination)
            if variant == 0 {
                let output = try XCTUnwrap(destination.singleItem as? RBDisplayList.LayerItem)
                XCTAssertFalse(output === item)
                XCTAssertNil(output.style)
                XCTAssertNil(item.style)
                XCTAssertTrue(output.layer?.singleItem === child)
                XCTAssertTrue(output.layer?.firstFilter is RBDisplayList.GenericFilter<RBAlphaThresholdEffect>)
                XCTAssertNil(output.layer?.firstFilter?.next)
            } else if (1...4).contains(variant) {
                let output = try XCTUnwrap(destination.singleItem as? RBDisplayList.LayerItem)
                XCTAssertNotNil(output.effect.layerEffect as? RBDisplayList.GenericEffect<RBAlphaThresholdEffect>)
                XCTAssertNil(output.style)
                if variant == 4 {
                    XCTAssertTrue(output === item)
                    XCTAssertTrue(output.layer === layer)
                } else {
                    XCTAssertFalse(output === item)
                    XCTAssertTrue(output.layer?.singleItem === item)
                    XCTAssertEqual(output.layer?.flags, 0x82)
                }
                if variant == 3 { XCTAssertNotNil(source.effect.projection) }
            } else if variant == 8 {
                // A single Primitive clip has a prepared receiver; compound
                // clips retain the command boundary in the following variant.
                XCTAssertTrue(destination.singleItem === item)
                XCTAssertNil(item.style)
                XCTAssertTrue(item.clip === style.clip)
                XCTAssertNotNil(layer.firstFilter as? RBDisplayList.GenericFilter<RBAlphaThresholdEffect>)
            } else {
                XCTAssertTrue(destination.singleItem === item, "variant \(variant)")
                XCTAssertTrue(item.style === style, "variant \(variant)")
            }
            if variant != 8 { XCTAssertNil(layer.firstFilter) }
        }
    }

    private func primitive(hard: Bool = false) throws -> RBDisplayList.GenericItem<RBCoverage.Primitive, RBFill.Color> {
        var coverage = try XCTUnwrap(RBCoverage.Primitive(path: Path(CGRect(x: 3, y: 4, width: 8, height: 9))))
        coverage.mode = hard ? 1 : 0
        return RBDisplayList.GenericItem(coverage: coverage,
            fill: RBFill.Color(value: RecordedColor(.init(red: 1, green: 0, blue: 0))),
            transform: .identity, clip: nil)
    }

    func testNativeLayerReuseScaleAndHeaderTransfer() throws {
        // Build each layer with initialized contents and a builder.
        // A hard child supplies a cached minimum of 1.
        let rows: [(UInt32, Float, Float, Bool, UInt32, Bool, Float, UInt32)] = [
            (0,0,0.65625,false,0x209,true,0.65625,0x400),
            (4,0,0.65625,false,0x209,false,0.65625,0x480),
            (0,0.5,0.75,false,0x209,true,0.5,0x400),
            (0,0.75,0.5,false,0x209,true,0.5,0x400),
            (0,0,0.125,true,0x209,true,0,0x400),
            (0,0,0.03125,true,0x209,true,0.25,0x400),
            (0,0,0,false,0x280,true,0,0),
            (0,0.5,0,false,0x280,true,0.5,0),
            (2,0,0,false,0x280,false,0,0x80),
            (2,0,0.5,false,0x209,true,0.5,0x402),
            (0x40,0,0,false,0x280,false,0,0x80),
            (0x0c,0,0,false,0x30a,false,0,0x80),
            (0,0,0,false,0x30a,true,0,0),
            (0,0.5,0,false,0x30a,true,0.5,0)
        ]
        let builder = RBDisplayList.Builder()
        for (flags, old, requested, hard, ensure, reused, scale, outputFlags) in rows {
            let layer = RBDisplayList.Layer(flags: flags, scale: old)
            if hard { layer.appendItem(try primitive(hard: true)) }
            let source = RBDisplayList.LayerItem(layer: layer, profile: .init(rawValue: 0))
            source.alpha = 0.75
            let output = builder.ensureLayer(source, flags: ensure, scale: requested)
            XCTAssertEqual(output === source, reused)
            let retained = try XCTUnwrap(output.layer)
            XCTAssertEqual(retained.scale, scale)
            XCTAssertEqual(retained.flags, outputFlags)
            XCTAssertEqual(output.alpha, 0.75)
            XCTAssertEqual(source.alpha, reused ? 0.75 : 1)
            if !reused { XCTAssertTrue(retained.firstItem === source) }
        }
    }

    func testGaussianAndMatrixSharePreparedLayerAndExactROI() throws {
        let builder = RBDisplayList.Builder()
        var path = Path(roundedRect: CGRect(x: 3.25, y: 4.5, width: 21.5, height: 19.25), cornerRadius: 3.5)
        path.addRoundedRect(in: CGRect(x: 4.25, y: 5.5, width: 19.5, height: 17.25),
                            cornerSize: CGSize(width: 2.5, height: 2.5))
        let source = RBDisplayList.GenericItem(coverage: RBCoverage.Path(path: path, style: FillStyle(eoFill: true)),
            fill: RBFill.Color(value: RecordedColor(.init(red: 1, green: 0, blue: 0))),
            transform: CGAffineTransform(a: 2, b: 0, c: 0, d: 2, tx: 8.75, ty: 0.75), clip: nil)
        let gaussian = RBDisplayList.GenericFilter(RBFilter.GaussianBlur(radius: 4, options: []))
        let basis = RBAffineTransform(CGAffineTransform(scaleX: 2, y: 2))
        let output = try XCTUnwrap(builder.applyLayerFilter(gaussian, to: source, basis: basis, clip: nil)
            as? RBDisplayList.LayerItem)
        let layer = try XCTUnwrap(output.layer)
        XCTAssertNil(output.recording)
        XCTAssertEqual(layer.scale, 0.65625)
        XCTAssertEqual(layer.flags, 0x480)
        XCTAssertEqual(gaussian.filter.radii, SIMD2(repeating: 5.25))
        XCTAssertEqual(source.transform, CGAffineTransform(a: 1.3125, b: 0, c: 0, d: 1.3125,
                                                         tx: 5.7421875, ty: 0.4921875))
        var matrix = ColorMatrix()
        matrix.r4 = 1
        matrix.a4 = 1
        let color = RBDisplayList.GenericFilter(RBFilter.ColorMatrix(options: [],
            function: RBColorStyle.MatrixFn(RBColorStyle.Matrix(matrix: matrix))))
        let same = builder.applyLayerFilter(color, to: output, basis: basis, clip: nil)
        XCTAssertTrue(same === output)
        XCTAssertTrue(layer.firstFilter === gaussian)
        XCTAssertTrue(gaussian.next === color)
        let internalBounds = CGRect(x: -4.9921875, y: -8.6015625,
                                    width: 58.21875, height: 55.265625)
        XCTAssertEqual(layer.computeBounds().cgRect, internalBounds)
        var parent = RBRect(internalBounds)
        let reciprocal = RBFloatMath.reciprocal(0.65625)
        parent.origin *= reciprocal
        parent.size *= reciprocal
        XCTAssertEqual(layer.boundingRect, parent.cgRect)
        XCTAssertEqual(layer.computeBounds().cgRect, internalBounds)
        var input = RBBounds(origin: .zero, size: SIMD2(62,58))
        var bounds = RBBounds(origin: .zero, size: .zero)
        var flags: RBDisplayList.Layer.TaskFlag = []
        XCTAssertTrue(layer.computeROI(effect: .init(), input: &input, output: &bounds, flags: &flags, root: nil))
        XCTAssertEqual(input.origin, SIMD2(-2,-2))
        XCTAssertEqual(input.size, SIMD2(45,43))
        XCTAssertEqual(bounds.origin, .zero)
        XCTAssertEqual(bounds.size, SIMD2(41,39))
        XCTAssertEqual(flags, .outsetInput)
    }

    func testReducingReusedLayerTransformsContentsOnlyOnce() throws {
        let builder = RBDisplayList.Builder()
        let source = try primitive()
        let layer = RBDisplayList.Layer(taking: [source], flags: 0x400, scale: 0.75)
        let item = RBDisplayList.LayerItem(layer: layer, profile: .init(rawValue: 0))
        let output = builder.ensureLayer(item, flags: 0x209, scale: 0.5)
        XCTAssertTrue(output === item)
        XCTAssertEqual(layer.scale, 0.5)
        let factor = CGFloat(Float(2) / 3)
        XCTAssertEqual(source.transform, CGAffineTransform(scaleX: factor, y: factor))
        _ = builder.ensureLayer(item, flags: 0x209, scale: 0.75)
        XCTAssertEqual(layer.scale, 0.5)
        XCTAssertEqual(source.transform, CGAffineTransform(scaleX: factor, y: factor))
    }

    func testTypedWrapperTransfersStyleAlphaAndBlendWithChildClip() throws {
        let builder = RBDisplayList.Builder()
        let source = try primitive()
        let style = RBDisplayList.FilterStyle(builder: builder,
            filter: RBFilter.GaussianBlur(radius: 1, options: []),
            transform: .identity, hasClip: false, filterOptions: [])
        builder.heap.ownObject(style)
        let clip = RBDisplayList.Clip.make(GraphicsContext.DrawingClip(transform: .identity,
            contents: .path(Path(CGRect(x: 0, y: 0, width: 20, height: 20)), FillStyle(), [])))
        let node = RBDisplayList.ClipNode(clip: clip, next: nil)
        source.style = style
        source.clip = node
        source.alpha = 0.75
        source.blendMode = .multiply
        let output = builder.ensureLayer(source, flags: 0x280, scale: 0)
        XCTAssertTrue(output.style === style)
        XCTAssertNil(output.clip)
        XCTAssertEqual(output.alpha, 0.75)
        XCTAssertEqual(output.blendMode, .multiply)
        XCTAssertNil(source.style)
        XCTAssertTrue(source.clip === node)
        XCTAssertEqual(source.alpha, 1)
        XCTAssertEqual(source.blendMode, .normal)
        XCTAssertTrue(output.layer?.firstItem === source)
        XCTAssertEqual(output.layer?.identifier, 2)
        XCTAssertEqual(builder.layerIdentifier, 2)
        let copied = try XCTUnwrap(output.layer).copy(using: builder)
        XCTAssertEqual(copied.identifier, 3)
        XCTAssertEqual(builder.layerIdentifier, 3)
        XCTAssertNil(source.recording)
        XCTAssertNil(output.recording)
    }
}
