import Foundation
import VVD
import XCTest
@testable import VUI

final class GraphicsContextStyleCropTests: XCTestCase {
    private let size = CGSize(width: 64, height: 48)

    private final class DispatchStyle: RBDisplayList.Style {
        var sawDetachedInput = false
        override var executionFilter: GraphicsContext.Filter { .brightness(0) }
        override func draw(_ item: RBDisplayList.Item, in layer: RBDisplayList.Layer,
                           using builder: RBDisplayList.Builder) {
            sawDetachedInput = item.style == nil
            layer.appendItem(item)
        }
    }

    private struct Reference: Decodable {
        let queries: [[UInt32]]
        let child: [UInt32]?
        let crop: [UInt32]?
        let selected: [Int]
    }

    private func references() throws -> [Reference] {
        try JSONDecoder().decode([Reference].self, from: Data(StyleCropReferences.metadata.utf8))
    }

    private func bits(_ rect: CGRect) -> [UInt32] {
        [rect.origin.x, rect.origin.y, rect.width, rect.height].map { Float($0).bitPattern }
    }

    private func filters(_ context: inout GraphicsContext, kind: Int) {
        func blur(_ context: inout GraphicsContext) { context.addFilter(.blur(radius: 4)) }
        func shadow(_ context: inout GraphicsContext, only: Bool = false) {
            context.addFilter(.shadow(color: Color(.sRGB, white: 0, opacity: 0.8),
                                      radius: 3, x: -24, y: 4,
                                      options: only ? .shadowOnly : []))
        }
        switch kind {
        case 0: break
        case 1: blur(&context)
        case 2: shadow(&context)
        case 3: shadow(&context, only: true)
        case 4:
            blur(&context)
            shadow(&context)
        case 5:
            shadow(&context)
            blur(&context)
        case 6: context.addFilter(.alphaThreshold(min: 0.25, max: 0.75, color: .white))
        case 7: context.addFilter(.brightness(0.2))
        default: preconditionFailure()
        }
    }

    private func configure(_ context: inout GraphicsContext, scene: Int) {
        if scene >= 48 {
            context.transform = CGAffineTransform(a: 1, b: 0.25, c: -0.125,
                                                  d: 1, tx: -8, ty: 3)
        }
        let clip = Path(CGRect(x: 8, y: 6, width: 48, height: 32))
        if scene / 16 % 3 == 1 { context.clip(to: clip, style: .init(antialiased: false)) }
        filters(&context, kind: scene % 8)
        if scene >= 48 { context.translateBy(x: 6, y: -4) }
        if scene / 16 % 3 == 2 { context.clip(to: clip, style: .init(antialiased: false)) }
    }

    private func fill(_ context: inout GraphicsContext, ordinal: Int, opacity: Double = 1) {
        context.fill(Path(CGRect(x: [8, 70, 160][ordinal], y: 14, width: 9, height: 11)),
                     with: .color(Color(.sRGB, red: ordinal == 0 ? 1 : 0,
                                        green: ordinal == 1 ? 1 : 0,
                                        blue: ordinal == 2 ? 1 : 0, opacity: opacity)),
                     style: .init(antialiased: false))
    }

    private func draw(_ context: inout GraphicsContext, scene: Int, paintOpacity: Double = 1) {
        if scene >= 96 {
            _ = drawEmptyControl(&context, scene: scene - 96)
            return
        }
        configure(&context, scene: scene)
        _ = context.clipBoundingRect
        if scene / 8 % 2 == 1 {
            context.drawLayer { child in
                _ = child.clipBoundingRect
                if scene >= 48 { child.translateBy(x: -3, y: 2) }
                _ = child.clipBoundingRect
                for ordinal in 0..<3 { self.fill(&child, ordinal: ordinal, opacity: paintOpacity) }
            }
        } else {
            for ordinal in 0..<3 { fill(&context, ordinal: ordinal, opacity: paintOpacity) }
        }
    }

    private func drawEmptyControl(_ context: inout GraphicsContext, scene: Int) -> CGRect {
        let full = CGRect(x: 0, y: 0, width: 32, height: 24)
        let shape = Path(CGRect(x: 8, y: 4, width: 8, height: 8))
        let plain = FillStyle(antialiased: false)
        if scene >= 5 {
            context.fill(Path(full), with: .color(Color(.sRGB, red: 0, green: 0, blue: 1)), style: plain)
            context.blendMode = .copy
            context.drawLayer { child in
                if scene != 6 {
                    child.fill(shape, with: .color(scene == 5 ? .clear : .white), style: plain)
                }
            }
        } else {
            context.clipToLayer { child in
                if scene == 2 { child.blendMode = .clear }
                if scene == 3 { child.opacity = 0 }
                if scene != 4 { child.fill(shape, with: .color(scene == 1 ? .clear : .white), style: plain) }
            }
        }
        let query = context.clipBoundingRect
        if scene < 5 { context.fill(Path(full), with: .color(.red), style: plain) }
        return query
    }

    func testEmptyMaskPublicQueriesAndShapeEntryPruning() {
        for profile in [UInt8(0), 1, 2] {
            for scene in 0..<8 {
                let viewport = CGRect(x: 0, y: 0, width: 32, height: 24)
                let list = RBDisplayList(viewport: viewport)
                list.builder.setProfile(.init(rawValue: profile))
                var context = GraphicsContext(recording: list, environment: .init(),
                    inputs: .init(sceneResources: SceneResources(), viewport: viewport,
                                  contentScaleFactor: 1, resourceCommandQueue: nil))
                let query = drawEmptyControl(&context, scene: scene)
                let expected = profile == 0 && [1, 3].contains(scene)
                    ? bits(CGRect(x: 8, y: 4, width: 8, height: 8)) : StyleCropReferences.emptyQueries[scene]
                XCTAssertEqual(bits(query), expected,
                               "scene \(scene), profile \(profile)")
            }
        }
    }

    func testStyleCropOperandsPublicBoxesAndChildDomains() throws {
        let rows = try references()
        XCTAssertEqual(rows.count, 96)
        for profile in UInt8(0)...2 {
            for (scene, reference) in rows.enumerated() {
                let key = "scene \(scene), profile \(profile)"
                let list = RBDisplayList(viewport: CGRect(origin: .zero, size: size))
                list.builder.setProfile(.init(rawValue: profile))
                var context = GraphicsContext(recording: list, environment: .init(),
                    inputs: .init(sceneResources: SceneResources(), viewport: CGRect(origin: .zero, size: size),
                                  contentScaleFactor: 1, resourceCommandQueue: nil))
                configure(&context, scene: scene)
                XCTAssertEqual(bits(context.clipBoundingRect), reference.queries[0], key + ", root box")
                if scene / 8 % 2 == 1 {
                    context.drawLayer { child in
                        XCTAssertEqual(self.bits(child.clipBoundingRect), reference.queries[1], key + ", child box")
                        XCTAssertEqual(list.builder.layerState.map { self.bits($0.bounds) }, reference.child,
                                       key + ", child domain")
                        if scene >= 48 { child.translateBy(x: -3, y: 2) }
                        XCTAssertEqual(self.bits(child.clipBoundingRect), reference.queries[2], key + ", moved box")
                        let crop = list.builder.cullingBounds(child.storage.state).map { self.bits($0.cgRect) }
                        XCTAssertEqual(crop, profile == 0 ? nil : reference.crop, key + ", child crop")
                        for ordinal in 0..<3 {
                            self.fill(&child, ordinal: ordinal)
                            let count = profile == 0 ? ordinal + 1 : reference.selected.filter { $0 <= ordinal }.count
                            XCTAssertEqual(list.builder.layerState?.layer?.items.count, count,
                                           key + ", source \(ordinal)")
                        }
                    }
                } else {
                    let crop = list.builder.cullingBounds(context.storage.state).map { bits($0.cgRect) }
                    XCTAssertEqual(crop, profile == 0 ? nil : reference.crop, key + ", root crop")
                    for ordinal in 0..<3 { fill(&context, ordinal: ordinal) }
                }
            }
        }
    }

    func testBuilderConsumesStyleBeforeVirtualDraw() {
        let viewport = CGRect(origin: .zero, size: size)
        let list = RBDisplayList(viewport: viewport)
        list.builder.setProfile(.init(rawValue: 1))
        var context = GraphicsContext(recording: list, environment: .init(),
            inputs: .init(sceneResources: SceneResources(), viewport: viewport,
                          contentScaleFactor: 1, resourceCommandQueue: nil))
        let style = DispatchStyle(builder: list.builder, value: UInt8(0),
            transform: .identity, hasClip: false, filterOptions: [])
        context.storage.state.pointee.addStyle(style)
        fill(&context, ordinal: 0)
        XCTAssertTrue(style.sawDetachedInput)
        XCTAssertNil(list.builder.layerState?.layer?.singleItem?.style)
    }

    func testSuccessorGaussianPreservesAffinePrimitiveShadowAndForeground() throws {
        let viewport = CGRect(origin: .zero, size: size)
        for scene in [4, 52] {
            let list = RBDisplayList(viewport: viewport)
            list.builder.setProfile(.init(rawValue: 1))
            var context = GraphicsContext(recording: list, environment: .init(),
                inputs: .init(sceneResources: SceneResources(), viewport: viewport,
                              contentScaleFactor: 1, resourceCommandQueue: nil))
            draw(&context, scene: scene)
            let root = try XCTUnwrap(list.builder.layerState?.layer)
            let items = root.items
            XCTAssertEqual(root.flags, 0x100)
            XCTAssertNil(root.firstFilter)
            XCTAssertEqual(items.count, 4, "scene \(scene)")
            guard items.count == 4 else { continue }
            let inputs: [[Int32]] = scene == 4 ?
                [[-12,-2,27,52],[-2,0,33,39],[24,-2,42,52],[56,0,20,39]] :
                [[-12,-2,25,52],[-2,3,30,41],[17,6,49,48],[51,18,25,32]]
            let outputs: [[Int32]] = scene == 4 ?
                [[0,0,14,48],[0,2,29,35],[25,0,39,48],[58,2,6,35]] :
                [[0,0,11,48],[0,4,26,38],[19,7,45,41],[53,20,11,28]]
            let radii: SIMD2<Float> = scene == 4 ? SIMD2(4, 4) :
                SIMD2(4.123105525970459, 4.031128883361816)
            func values(_ bounds: RBBounds) -> [Int32] {
                [bounds.origin.x, bounds.origin.y, bounds.size.x, bounds.size.y]
            }
            for (index, item) in items.enumerated() {
                let parent = try XCTUnwrap(item as? RBDisplayList.LayerItem)
                let layer = try XCTUnwrap(parent.layer)
                let blur = try XCTUnwrap(layer.firstFilter as?
                    RBDisplayList.GenericFilter<RBFilter.GaussianBlur>)
                XCTAssertNil(blur.next)
                XCTAssertEqual(blur.filter.radii, radii)
                XCTAssertEqual(layer.flags, 0x480)
                XCTAssertEqual(layer.scale, 0)
                XCTAssertEqual(parent.headerFlags, 1)
                XCTAssertEqual(parent.alpha, 1)
                XCTAssertEqual(parent.blendMode, .normal)
                XCTAssertNil(parent.style)
                XCTAssertNil(parent.clip)
                let paint = try XCTUnwrap(layer.singleItem as?
                    RBDisplayList.GenericItem<RBCoverage.Primitive, RBFill.Color>)
                let shadow = index % 2 == 0
                XCTAssertNil(paint.style)
                XCTAssertNil(paint.clip)
                XCTAssertEqual(paint.coverage.kind, shadow ? 3 : 2)
                XCTAssertEqual(paint.coverage.flags, shadow ? 6 : 0)
                XCTAssertEqual(paint.coverage.blurDistance, shadow ? 3 : 0)
                XCTAssertEqual(paint.headerFlags, shadow ? 0 : 0x80)
                var basis = scene == 4 ? CGAffineTransform.identity :
                    CGAffineTransform(a: 1, b: 0.25, c: -0.125, d: 1, tx: -1.5, ty: 0.5)
                if shadow {
                    basis.tx += scene == 4 ? -24 : -24.5
                    basis.ty += scene == 4 ? 4 : -2
                }
                XCTAssertEqual(paint.transform, basis)
                let domain = RBBounds(origin: .zero, size: SIMD2(64, 48))
                var input = domain
                var output = RBBounds(origin: .zero, size: .zero)
                var flags: RBDisplayList.Layer.TaskFlag = []
                XCTAssertTrue(layer.computeROI(effect: parent.effect, input: &input, output: &output,
                                               flags: &flags, root: domain))
                XCTAssertEqual(values(input), inputs[index])
                XCTAssertEqual(values(output), outputs[index])
                XCTAssertTrue(flags.isEmpty)
            }
            for pair in 0..<2 {
                let a = try XCTUnwrap(items[pair * 2] as? RBDisplayList.LayerItem)
                let b = try XCTUnwrap(items[pair * 2 + 1] as? RBDisplayList.LayerItem)
                XCTAssertFalse(a.layer === b.layer)
                XCTAssertFalse(a.layer?.firstItem === b.layer?.firstItem)
                XCTAssertFalse(a.layer?.firstFilter === b.layer?.firstFilter)
            }
        }
    }

    func testCapturedSuccessorGaussianKeepsClipAfterIndependentShadowAndForeground() throws {
        let viewport = CGRect(origin: .zero, size: size)
        for scene in [20, 68] {
            let list = RBDisplayList(viewport: viewport)
            list.builder.setProfile(.init(rawValue: 1))
            var context = GraphicsContext(recording: list, environment: .init(),
                inputs: .init(sceneResources: SceneResources(), viewport: viewport,
                              contentScaleFactor: 1, resourceCommandQueue: nil))
            draw(&context, scene: scene)
            let root = try XCTUnwrap(list.builder.layerState?.layer)
            let items = root.items
            XCTAssertEqual(root.flags, 0x100)
            XCTAssertNil(root.firstFilter)
            XCTAssertEqual(items.count, 4, "scene \(scene)")
            guard items.count == 4 else { continue }
            let captured = try XCTUnwrap(items[0].clip)
            let clip = try XCTUnwrap(captured.clip as?
                RBDisplayList.GenericClip<RBCoverage.Primitive>)
            XCTAssertNil(captured.next)
            XCTAssertEqual(captured.isRectangular, scene == 20)
            XCTAssertEqual(clip.transform, scene == 20 ? .identity :
                CGAffineTransform(a: 1, b: 0.25, c: -0.125, d: 1, tx: -8, ty: 3))
            XCTAssertEqual(clip.alpha, 1)
            XCTAssertEqual(clip.mode, 0)
            XCTAssertEqual(clip.flags, scene == 20 ? 5 : 4)
            XCTAssertEqual(clip.coverage.rect.cgRect, CGRect(x: 8, y: 6, width: 48, height: 32))
            let inputs: [[Int32]] = scene == 20 ?
                [[-4,4,19,36],[6,4,25,35],[24,4,40,36]] :
                [[-12,4,25,46],[-2,9,30,35],[17,9,43,45]]
            let outputs: [[Int32]] = scene == 20 ?
                [[8,6,6,32],[8,6,21,31],[25,6,31,32]] :
                [[0,11,11,37],[0,11,26,31],[19,11,29,37]]
            let radii: SIMD2<Float> = scene == 20 ? SIMD2(4, 4) :
                SIMD2(4.123105525970459, 4.031128883361816)
            func values(_ bounds: RBBounds) -> [Int32] {
                [bounds.origin.x, bounds.origin.y, bounds.size.x, bounds.size.y]
            }
            for (index, item) in items.enumerated() {
                let parent = try XCTUnwrap(item as? RBDisplayList.LayerItem)
                let layer = try XCTUnwrap(parent.layer)
                let blur = try XCTUnwrap(layer.firstFilter as?
                    RBDisplayList.GenericFilter<RBFilter.GaussianBlur>)
                XCTAssertNil(blur.next)
                XCTAssertEqual(blur.filter.radii, radii)
                XCTAssertEqual(layer.flags, 0x480)
                XCTAssertEqual(layer.scale, 0)
                XCTAssertEqual(parent.headerFlags, 1)
                XCTAssertEqual(parent.alpha, 1)
                XCTAssertEqual(parent.blendMode, .normal)
                XCTAssertNil(parent.style)
                XCTAssertTrue(parent.clip === captured)
                let paint = try XCTUnwrap(layer.singleItem as?
                    RBDisplayList.GenericItem<RBCoverage.Primitive, RBFill.Color>)
                let shadow = index % 2 == 0
                XCTAssertNil(paint.style)
                XCTAssertNil(paint.clip)
                XCTAssertEqual(paint.coverage.kind, shadow ? 3 : 2)
                XCTAssertEqual(paint.coverage.flags, shadow ? 6 : 0)
                XCTAssertEqual(paint.coverage.blurDistance, shadow ? 3 : 0)
                XCTAssertEqual(paint.headerFlags, shadow ? 0 : 0x80)
                var basis = scene == 20 ? CGAffineTransform.identity :
                    CGAffineTransform(a: 1, b: 0.25, c: -0.125, d: 1, tx: -1.5, ty: 0.5)
                if shadow {
                    basis.tx += scene == 20 ? -24 : -24.5
                    basis.ty += scene == 20 ? 4 : -2
                }
                XCTAssertEqual(paint.transform, basis)
                let domain = RBBounds(origin: .zero, size: SIMD2(64, 48))
                var input = domain
                input.intersect(RBBounds(captured.bounds))
                if !captured.isRectangular { input.intersect(RBBounds(parent.bounds(flags: []))) }
                var output = RBBounds(origin: .zero, size: .zero)
                var flags: RBDisplayList.Layer.TaskFlag = []
                if index == 3 {
                    var culled = domain
                    culled.intersect(RBBounds(parent.bounds(flags: [])))
                    culled.intersect(RBBounds(captured.bounds))
                    XCTAssertTrue(culled.isEmpty, "scene \(scene)")
                    continue
                }
                XCTAssertTrue(layer.computeROI(effect: parent.effect, input: &input, output: &output,
                                               flags: &flags, root: domain))
                XCTAssertEqual(values(input), inputs[index])
                XCTAssertEqual(values(output), outputs[index])
                XCTAssertTrue(flags.isEmpty)
            }
            let receiver = RBDisplayList.Builder()
            receiver.setProfile(.init(rawValue: 2))
            let receiving = RBDisplayList.Layer(flags: 0x100)
            let transform = RBDisplayList.CachedTransform(builder: receiver, transform: .identity)
            for original in items {
                var bounds = RBBounds(RBRect(viewport))
                bounds.intersect(RBBounds(original.bounds(flags: [])))
                bounds.intersect(RBBounds(captured.bounds))
                if bounds.isEmpty { continue }
                let copy = original.copy(using: receiver)
                copy.applyTransform(transform, applyingOuterState: true)
                receiver.draw(copy, in: receiving)
            }
            XCTAssertEqual(receiving.items.count, 3)
            let heap = RBHeap.Storage.make(inlineCapacity: 1024)
            let task = try XCTUnwrap(RBDisplayList.LayerTask(heap: heap, layer: receiving,
                options: .init(transform: .identity, pixels: .identity, opacity: 1, viewport: viewport),
                bounds: RBBounds(RBRect(viewport))), "scene \(scene)")
            for (index, item) in receiving.items.enumerated() {
                var bounds = RBBounds(RBRect(viewport))
                let clip = try XCTUnwrap(item.clip)
                bounds.intersect(RBBounds(clip.bounds))
                if !clip.isRectangular { bounds.intersect(RBBounds(item.bounds(flags: []))) }
                task.prepareClip(for: item, bounds: bounds, index: Int32(index))
                let copy = try XCTUnwrap(item as? RBDisplayList.LayerItem)
                XCTAssertFalse(copy === items[index])
                XCTAssertNil(copy.layer?.singleItem?.clip)
            }
            XCTAssertEqual(task.clipInfos.count, scene == 68 ? 1 : 0)
            if scene == 68 {
                let info = try XCTUnwrap(task.clipInfos.first)
                XCTAssertEqual(values(info.bounds), [0,11,48,37])
                XCTAssertEqual(info.first, 0)
                XCTAssertEqual(info.last, 2)
                XCTAssertEqual(info.mask, UInt64.max & ~1)
            }
            withExtendedLifetime((context, list, receiver)) {}
            for pair in 0..<2 {
                let a = try XCTUnwrap(items[pair * 2] as? RBDisplayList.LayerItem)
                let b = try XCTUnwrap(items[pair * 2 + 1] as? RBDisplayList.LayerItem)
                XCTAssertFalse(a.layer === b.layer)
                XCTAssertFalse(a.layer?.firstItem === b.layer?.firstItem)
                XCTAssertFalse(a.layer?.firstFilter === b.layer?.firstFilter)
            }
        }
    }

    func testLateClippedThresholdPreservesSourceAndReceivingAdmission() throws {
        let viewport = CGRect(origin: .zero, size: size)
        let domain = RBBounds(origin: .zero, size: SIMD2(64, 48))
        let regions: [Int: [Int32]] = [
            14: [8, 14, 9, 11], 30: [8, 14, 9, 11], 46: [8, 14, 9, 11],
            62: [0, 17, 64, 30], 78: [0, 17, 11, 14], 94: [1, 17, 10, 14]
        ]
        func values(_ bounds: RBBounds) -> [Int32] {
            [bounds.origin.x, bounds.origin.y, bounds.size.x, bounds.size.y]
        }
        for scene in [14, 30, 46, 62, 78, 94] {
            let list = RBDisplayList(viewport: viewport)
            list.builder.setProfile(.init(rawValue: 1))
            var context = GraphicsContext(recording: list, environment: .init(),
                inputs: .init(sceneResources: SceneResources(), viewport: viewport,
                              contentScaleFactor: 1, resourceCommandQueue: nil))
            draw(&context, scene: scene)
            let root = try XCTUnwrap(list.builder.layerState?.layer)
            XCTAssertEqual(root.flags, 0x100)
            XCTAssertNil(root.firstFilter)
            let source = try XCTUnwrap(root.singleItem as? RBDisplayList.LayerItem)
            let original = try XCTUnwrap(source.layer)
            XCTAssertNil(source.style)
            XCTAssertTrue(source.effect.isEmpty)
            XCTAssertEqual(source.alpha, 1)
            XCTAssertEqual(source.blendMode, .normal)
            XCTAssertEqual(original.flags, 0)
            XCTAssertEqual(original.scale, 0)
            let threshold = try XCTUnwrap(original.firstFilter as?
                RBDisplayList.GenericFilter<RBAlphaThresholdEffect>)
            XCTAssertNil(threshold.next)
            XCTAssertEqual(threshold.filter.minimum, 0.25)
            XCTAssertEqual(threshold.filter.maximum, 0.75)
            XCTAssertEqual(threshold.filter.color.components, SIMD4(repeating: 1))
            XCTAssertEqual(original.items.count, scene == 62 ? 2 : 1)
            let basis = scene >= 48 ? CGAffineTransform(a: 1, b: 0.25, c: -0.125,
                                                        d: 1, tx: -4.75, ty: 1.75) : .identity
            for (paint, x) in zip(original.items, [8, 70]) {
                let paint = try XCTUnwrap(paint as?
                    RBDisplayList.GenericItem<RBCoverage.Primitive, RBFill.Color>)
                XCTAssertNil(paint.style)
                XCTAssertNil(paint.clip)
                XCTAssertEqual(paint.transform, basis)
                XCTAssertEqual(paint.coverage.rect.cgRect, CGRect(x: x, y: 14, width: 9, height: 11))
                XCTAssertEqual(paint.coverage.kind, 2)
                XCTAssertEqual(paint.coverage.mode, 1)
                XCTAssertEqual(paint.coverage.flags, 0)
                XCTAssertEqual(paint.coverage.blurDistance, 0)
                XCTAssertEqual(paint.fill.value.components, x == 8 ? SIMD4(1, 0, 0, 1) : SIMD4(0, 1, 0, 1))
            }
            if scene == 94 {
                let clip = try XCTUnwrap(source.clip)
                XCTAssertFalse(clip.isRectangular)
                XCTAssertNil(clip.next)
                let primitive = try XCTUnwrap(clip.clip as?
                    RBDisplayList.GenericClip<RBCoverage.Primitive>)
                XCTAssertEqual(primitive.transform,
                    CGAffineTransform(a: 1, b: 0.25, c: -0.125, d: 1, tx: -1.5, ty: 0.5))
                XCTAssertEqual(primitive.coverage.rect.cgRect, CGRect(x: 8, y: 6, width: 48, height: 32))
                XCTAssertEqual(primitive.alpha, 1)
                XCTAssertFalse(primitive.contains(source.bounds(flags: [])))
            } else { XCTAssertNil(source.clip) }
            let receiver = RBDisplayList.Builder()
            receiver.setProfile(.init(rawValue: 2))
            let copy = try XCTUnwrap(source.copy(using: receiver) as? RBDisplayList.LayerItem)
            let copied = try XCTUnwrap(copy.layer)
            XCTAssertFalse(copied === original)
            XCTAssertFalse(copied.firstFilter === original.firstFilter)
            for (a, b) in zip(copied.items, original.items) { XCTAssertFalse(a === b) }
            copy.applyTransform(.init(builder: receiver, transform: .identity), applyingOuterState: true)
            let receiving = RBDisplayList.Layer(flags: 0x100)
            receiver.draw(copy, in: receiving)
            XCTAssertEqual(receiving.items.count, 1)
            XCTAssertEqual(copied.scale, 0)
            XCTAssertEqual(original.scale, 0)
            var input = domain
            if let clip = copy.clip {
                input.intersect(RBBounds(clip.bounds))
                if !clip.isRectangular { input.intersect(RBBounds(copy.bounds(flags: []))) }
            }
            var output = RBBounds(origin: .zero, size: .zero)
            var flags: RBDisplayList.Layer.TaskFlag = []
            XCTAssertTrue(copied.computeROI(effect: copy.effect, input: &input,
                output: &output, flags: &flags, root: domain))
            XCTAssertEqual(values(input), regions[scene])
            XCTAssertEqual(values(output), regions[scene])
            XCTAssertTrue(flags.isEmpty)
            let options = RBDisplayList.RenderingOptions(transform: .identity, pixels: .identity,
                opacity: 1, viewport: viewport)
            XCTAssertTrue(copy.canPrepareChild(options: options), "scene \(scene)")
            let heap = RBHeap.Storage.make(inlineCapacity: 1024)
            XCTAssertNotNil(RBDisplayList.LayerTask(heap: heap, layer: receiving,
                options: options, bounds: domain), "scene \(scene)")
            withExtendedLifetime((context, list, receiver)) {}
        }
    }

    func testCapturedGroupFilterPairsPreserveOrderedFiltersAndReceiving() throws {
        let viewport = CGRect(origin: .zero, size: size)
        let domain = RBBounds(origin: .zero, size: SIMD2(64, 48))
        let inputs: [Int: [[Int32]]] = [
            12: [[-16,-2,82,52],[-2,0,78,39]], 28: [[-13,4,79,36],[6,4,62,35]],
            60: [[-21,-2,87,57],[-2,4,75,46]], 76: [[-21,5,80,50],[-2,9,62,41]],
            13: [[-14,2,80,43],[-2,0,78,39]], 29: [[-6,4,64,36],[6,4,62,35]],
            61: [[-15,-1,80,51],[-2,4,75,46]], 77: [[-15,9,65,41],[-2,9,62,41]]
        ]
        let outputs: [Int: [[Int32]]] = [
            12: [[0,0,64,48],[0,2,64,35]], 28: [[8,6,48,32],[8,6,48,31]],
            60: [[0,0,64,48],[0,5,64,43]], 76: [[0,11,48,37],[0,11,48,37]],
            13: [[0,4,64,39],[0,2,64,35]], 29: [[8,6,48,32],[8,6,48,31]],
            61: [[0,0,63,48],[0,5,64,43]], 77: [[0,11,48,37],[0,11,48,37]]
        ]
        func values(_ bounds: RBBounds) -> [Int32] {
            [bounds.origin.x, bounds.origin.y, bounds.size.x, bounds.size.y]
        }
        for scene in [12, 28, 60, 76, 13, 29, 61, 77] {
            let incoming = scene % 8 == 5
            let affine = scene >= 48
            let clipped = scene / 16 % 3 == 1
            let list = RBDisplayList(viewport: viewport)
            list.builder.setProfile(.init(rawValue: 1))
            var context = GraphicsContext(recording: list, environment: .init(),
                inputs: .init(sceneResources: SceneResources(), viewport: viewport,
                              contentScaleFactor: 1, resourceCommandQueue: nil))
            draw(&context, scene: scene)
            let root = try XCTUnwrap(list.builder.layerState?.layer)
            XCTAssertEqual(root.flags, 0x100)
            XCTAssertNil(root.firstFilter)
            let items = root.items
            XCTAssertEqual(items.count, 2, "scene \(scene)")
            guard items.count == 2 else { continue }
            XCTAssertTrue(items.allSatisfy { $0.style == nil }, "scene \(scene)")
            guard items.allSatisfy({ $0.style == nil }) else { continue }
            let styleBasis = affine ? CGAffineTransform(a: 1, b: 0.25, c: -0.125,
                                                        d: 1, tx: -8, ty: 3) : .identity
            let paintBasis = affine ? CGAffineTransform(a: 1, b: 0.25, c: -0.125,
                                                        d: 1, tx: -4.75, ty: 1.75) : .identity
            let sourceRadii: SIMD2<Float> = affine ?
                SIMD2(4.123105525970459, 4.031128883361816) : SIMD2(4, 4)
            let added: SIMD2<Float> = affine ?
                SIMD2(3.0923290252685547, 3.0233466625213623) : SIMD2(3, 3)
            let combined: SIMD2<Float> = affine ?
                SIMD2(5.153882026672363, 5.038910865783691) : SIMD2(5, 5)
            if clipped {
                let captured = try XCTUnwrap(items[0].clip)
                let clip = try XCTUnwrap(captured.clip as?
                    RBDisplayList.GenericClip<RBCoverage.Primitive>)
                XCTAssertTrue(items[1].clip === captured)
                XCTAssertNil(captured.next)
                XCTAssertEqual(captured.isRectangular, !affine)
                XCTAssertEqual(clip.transform, styleBasis)
                XCTAssertEqual(clip.alpha, 1)
                XCTAssertEqual(clip.mode, 0)
                XCTAssertEqual(clip.coverage.rect.cgRect, CGRect(x: 8, y: 6, width: 48, height: 32))
            } else { XCTAssertTrue(items.allSatisfy { $0.clip == nil }) }
            var layers: [RBDisplayList.Layer] = []
            for (index, item) in items.enumerated() {
                let wrapper = try XCTUnwrap(item as? RBDisplayList.LayerItem)
                let layer = try XCTUnwrap(wrapper.layer)
                let shadow = index == 0
                layers.append(layer)
                XCTAssertEqual(wrapper.headerFlags, 1)
                XCTAssertEqual(wrapper.alpha, 1)
                XCTAssertEqual(wrapper.blendMode, .normal)
                XCTAssertTrue(wrapper.effect.isEmpty)
                XCTAssertEqual(layer.flags, 0x400)
                XCTAssertEqual(layer.scale, shadow ? 1 : 0)
                let gaussian = try XCTUnwrap(layer.firstFilter as?
                    RBDisplayList.GenericFilter<RBFilter.GaussianBlur>)
                XCTAssertEqual(gaussian.filter.radii, shadow ? incoming ? combined : added : sourceRadii)
                if shadow {
                    let matrix = try XCTUnwrap(gaussian.next as?
                        RBDisplayList.GenericFilter<RBFilter.ColorMatrix>)
                    if incoming { XCTAssertNil(matrix.next) }
                    else {
                        let following = try XCTUnwrap(matrix.next as?
                            RBDisplayList.GenericFilter<RBFilter.GaussianBlur>)
                        XCTAssertEqual(following.filter.radii, sourceRadii)
                        XCTAssertNil(following.next)
                    }
                } else { XCTAssertNil(gaussian.next) }
                XCTAssertEqual(layer.items.count, 2)
                var basis = paintBasis
                if shadow {
                    basis.tx += affine ? -24.5 : -24
                    basis.ty += affine ? -2 : 4
                }
                for (paint, x) in zip(layer.items, [8, 70]) {
                    let paint = try XCTUnwrap(paint as?
                        RBDisplayList.GenericItem<RBCoverage.Primitive, RBFill.Color>)
                    XCTAssertNil(paint.style)
                    XCTAssertNil(paint.clip)
                    XCTAssertEqual(paint.headerFlags, 0x80)
                    XCTAssertEqual(paint.alpha, 1)
                    XCTAssertEqual(paint.blendMode, .normal)
                    XCTAssertEqual(paint.coverage.rect.cgRect, CGRect(x: x, y: 14, width: 9, height: 11))
                    XCTAssertEqual(paint.coverage.kind, 2)
                    XCTAssertEqual(paint.coverage.mode, 1)
                    XCTAssertEqual(paint.coverage.flags, 0)
                    XCTAssertEqual(paint.coverage.blurDistance, 0)
                    XCTAssertEqual(paint.transform, basis)
                    XCTAssertEqual(paint.fill.value.components, x == 8 ? SIMD4(1, 0, 0, 1) : SIMD4(0, 1, 0, 1))
                }
                var input = domain
                if let clip = item.clip {
                    input.intersect(RBBounds(clip.bounds))
                    if !clip.isRectangular { input.intersect(RBBounds(item.bounds(flags: []))) }
                }
                var output = RBBounds(origin: .zero, size: .zero)
                var flags: RBDisplayList.Layer.TaskFlag = []
                XCTAssertTrue(layer.computeROI(effect: wrapper.effect, input: &input,
                    output: &output, flags: &flags, root: domain))
                XCTAssertEqual(values(input), inputs[scene]![index])
                XCTAssertEqual(values(output), outputs[scene]![index])
                XCTAssertTrue(flags.isEmpty)
            }
            XCTAssertFalse(layers[0] === layers[1])
            XCTAssertFalse(layers[0].firstFilter === layers[1].firstFilter)
            for index in 0..<2 { XCTAssertFalse(layers[0].items[index] === layers[1].items[index]) }
            let receiver = RBDisplayList.Builder()
            receiver.setProfile(.init(rawValue: 2))
            let receiving = RBDisplayList.Layer(flags: 0x100)
            let transform = RBDisplayList.CachedTransform(builder: receiver, transform: .identity)
            for item in items {
                let copy = item.copy(using: receiver)
                copy.applyTransform(transform, applyingOuterState: true)
                receiver.draw(copy, in: receiving)
            }
            XCTAssertEqual(receiving.items.count, 2)
            let receivingOptions = RBDisplayList.RenderingOptions(transform: .identity, pixels: .identity,
                opacity: 1, viewport: viewport)
            for (index, item) in receiving.items.enumerated() {
                let wrapper = try XCTUnwrap(item as? RBDisplayList.LayerItem)
                let layer = try XCTUnwrap(wrapper.layer)
                XCTAssertEqual(layer.flags, 0x400)
                XCTAssertEqual(layer.scale, 1)
                XCTAssertFalse(layer === layers[index])
                XCTAssertFalse(layer.firstFilter === layers[index].firstFilter)
                XCTAssertEqual(layers[index].scale, index == 0 ? 1 : 0)
                XCTAssertTrue(wrapper.canPrepareChild(options: receivingOptions), "scene \(scene), role \(index)")
            }
            let heap = RBHeap.Storage.make(inlineCapacity: 1024)
            let task = RBDisplayList.LayerTask(heap: heap, layer: receiving,
                options: .init(transform: .identity, pixels: .identity, opacity: 1, viewport: viewport),
                bounds: domain)
            XCTAssertNotNil(task, "scene \(scene)")
            withExtendedLifetime((context, list, receiver)) {}
        }
    }

    func testCapturedGroupShadowPreservesSourceCopiesAndReceivingAdmission() throws {
        let viewport = CGRect(origin: .zero, size: size)
        let domain = RBBounds(origin: .zero, size: SIMD2(64, 48))
        func values(_ bounds: RBBounds) -> [Int32] {
            [bounds.origin.x, bounds.origin.y, bounds.size.x, bounds.size.y]
        }
        for scene in [26, 27, 74, 75] {
            let affine = scene >= 48
            let only = scene == 27 || scene == 75
            let list = RBDisplayList(viewport: viewport)
            list.builder.setProfile(.init(rawValue: 1))
            var context = GraphicsContext(recording: list, environment: .init(),
                inputs: .init(sceneResources: SceneResources(), viewport: viewport,
                              contentScaleFactor: 1, resourceCommandQueue: nil))
            draw(&context, scene: scene)
            let root = try XCTUnwrap(list.builder.layerState?.layer)
            XCTAssertEqual(root.flags, 0x100)
            XCTAssertNil(root.firstFilter)
            let items = root.items
            let count = only ? 1 : affine ? 2 : 3
            XCTAssertEqual(items.count, count, "scene \(scene)")
            guard items.count == count else { continue }
            XCTAssertTrue(items.allSatisfy { $0.style == nil }, "scene \(scene)")
            guard items.allSatisfy({ $0.style == nil }) else { continue }
            let captured = try XCTUnwrap(items[0].clip)
            let clip = try XCTUnwrap(captured.clip as?
                RBDisplayList.GenericClip<RBCoverage.Primitive>)
            let styleBasis = affine ? CGAffineTransform(a: 1, b: 0.25, c: -0.125,
                                                        d: 1, tx: -8, ty: 3) : .identity
            let paintBasis = affine ? CGAffineTransform(a: 1, b: 0.25, c: -0.125,
                                                        d: 1, tx: -4.75, ty: 1.75) : .identity
            var shadowBasis = paintBasis
            shadowBasis.tx += affine ? -24.5 : -24
            shadowBasis.ty += affine ? -2 : 4
            XCTAssertNil(captured.next)
            XCTAssertEqual(captured.isRectangular, !affine)
            XCTAssertEqual(clip.transform, styleBasis)
            XCTAssertEqual(clip.alpha, 1)
            XCTAssertEqual(clip.mode, 0)
            XCTAssertEqual(clip.coverage.rect.cgRect, CGRect(x: 8, y: 6, width: 48, height: 32))
            XCTAssertTrue(items.allSatisfy { $0.clip === captured && $0.alpha == 1 && $0.blendMode == .normal })
            let shadow = try XCTUnwrap(items[0] as? RBDisplayList.LayerItem)
            let child = try XCTUnwrap(shadow.layer)
            XCTAssertEqual(child.flags, 0x400)
            XCTAssertEqual(child.scale, 1)
            let gaussian = try XCTUnwrap(child.firstFilter as?
                RBDisplayList.GenericFilter<RBFilter.GaussianBlur>)
            XCTAssertEqual(gaussian.filter.radii, affine ?
                SIMD2(3.0923290252685547, 3.0233466625213623) : SIMD2(3, 3))
            let matrix = try XCTUnwrap(gaussian.next as?
                RBDisplayList.GenericFilter<RBFilter.ColorMatrix>)
            XCTAssertNil(matrix.next)
            let xs = scene == 27 ? [70] : [8, 70]
            XCTAssertEqual(child.items.count, xs.count)
            for (paint, x) in zip(child.items, xs) {
                let paint = try XCTUnwrap(paint as?
                    RBDisplayList.GenericItem<RBCoverage.Primitive, RBFill.Color>)
                XCTAssertEqual(paint.headerFlags, 0x80)
                XCTAssertNil(paint.style)
                XCTAssertNil(paint.clip)
                XCTAssertEqual(paint.alpha, 1)
                XCTAssertEqual(paint.coverage.rect.cgRect, CGRect(x: x, y: 14, width: 9, height: 11))
                XCTAssertEqual(paint.coverage.kind, 2)
                XCTAssertEqual(paint.coverage.mode, 1)
                XCTAssertEqual(paint.coverage.flags, 0)
                XCTAssertEqual(paint.coverage.blurDistance, 0)
                XCTAssertEqual(paint.transform, shadowBasis)
                XCTAssertEqual(paint.fill.value.components, x == 8 ? SIMD4(1, 0, 0, 1) : SIMD4(0, 1, 0, 1))
            }
            if !only {
                let foreground: [RBDisplayList.Item]
                if affine {
                    let wrapper = try XCTUnwrap(items[1] as? RBDisplayList.LayerItem)
                    let original = try XCTUnwrap(wrapper.layer)
                    XCTAssertFalse(original === child)
                    XCTAssertEqual(original.flags, 0)
                    XCTAssertEqual(original.scale, 0)
                    XCTAssertNil(original.firstFilter)
                    foreground = original.items
                    XCTAssertTrue(foreground.allSatisfy { $0.clip == nil })
                    var input = domain
                    input.intersect(RBBounds(captured.bounds))
                    input.intersect(RBBounds(wrapper.bounds(flags: [])))
                    var output = RBBounds(origin: .zero, size: .zero)
                    var flags: RBDisplayList.Layer.TaskFlag = []
                    XCTAssertTrue(original.computeROI(effect: wrapper.effect, input: &input,
                        output: &output, flags: &flags, root: domain))
                    XCTAssertEqual(values(input), [0,17,48,30])
                    XCTAssertEqual(values(output), [0,17,48,30])
                    XCTAssertTrue(flags.isEmpty)
                } else { foreground = Array(items.dropFirst()) }
                XCTAssertEqual(foreground.count, 2)
                for (index, paint) in foreground.enumerated() {
                    let paint = try XCTUnwrap(paint as?
                        RBDisplayList.GenericItem<RBCoverage.Primitive, RBFill.Color>)
                    XCTAssertFalse(paint === child.items[index])
                    XCTAssertEqual(paint.transform, paintBasis)
                    XCTAssertEqual(paint.coverage.rect, (child.items[index] as?
                        RBDisplayList.GenericItem<RBCoverage.Primitive, RBFill.Color>)?.coverage.rect)
                }
            }
            var input = domain
            input.intersect(RBBounds(captured.bounds))
            if affine { input.intersect(RBBounds(shadow.bounds(flags: []))) }
            var output = RBBounds(origin: .zero, size: .zero)
            var flags: RBDisplayList.Layer.TaskFlag = []
            XCTAssertTrue(child.computeROI(effect: shadow.effect, input: &input,
                output: &output, flags: &flags, root: domain))
            XCTAssertEqual(values(input), affine ? [-9,9,59,41] : scene == 27 ? [35,7,23,33] : [-1,7,59,33])
            XCTAssertEqual(values(output), affine ? [0,11,48,37] : scene == 27 ? [37,9,19,29] : [8,9,48,29])
            XCTAssertTrue(flags.isEmpty)
            let receiver = RBDisplayList.Builder()
            receiver.setProfile(.init(rawValue: 2))
            let receiving = RBDisplayList.Layer(flags: 0x100)
            let transform = RBDisplayList.CachedTransform(builder: receiver, transform: .identity)
            for item in items {
                var bounds = domain
                bounds.intersect(RBBounds(item.bounds(flags: [])))
                bounds.intersect(RBBounds(captured.bounds))
                if bounds.isEmpty { continue }
                let copy = item.copy(using: receiver)
                copy.applyTransform(transform, applyingOuterState: true)
                receiver.draw(copy, in: receiving)
            }
            XCTAssertEqual(receiving.items.count, only ? 1 : 2)
            let heap = RBHeap.Storage.make(inlineCapacity: 1024)
            _ = try XCTUnwrap(RBDisplayList.LayerTask(heap: heap, layer: receiving,
                options: .init(transform: .identity, pixels: .identity, opacity: 1, viewport: viewport),
                bounds: domain), "scene \(scene)")
            withExtendedLifetime((list, context, receiver)) {}
        }
    }

    func testUnfilteredGroupShadowTransfersForegroundAndRetiresItsWrapper() throws {
        func values(_ bounds: RBBounds) -> [Int32] {
            [bounds.origin.x, bounds.origin.y, bounds.size.x, bounds.size.y]
        }
        for scene in [10, 11, 58, 59] {
            let affine = scene >= 48
            let only = scene == 11 || scene == 59
            let builder = RBDisplayList.Builder()
            builder.setProfile(.init(rawValue: 1))
            let basis = affine ? CGAffineTransform(a: 1, b: 0.25, c: -0.125,
                                                   d: 1, tx: -8, ty: 3) : .identity
            let paintBasis = affine ? CGAffineTransform(a: 1, b: 0.25, c: -0.125,
                                                        d: 1, tx: -4.75, ty: 1.75) : .identity
            let paints = try [8, 70].map { x in
                var coverage = try XCTUnwrap(RBCoverage.Primitive(path:
                    Path(CGRect(x: x, y: 14, width: 9, height: 11))))
                coverage.mode = 1
                return RBDisplayList.GenericItem(coverage: coverage,
                    fill: RBFill.Color(value: RecordedColor(x == 8 ?
                        .init(red: 1, green: 0, blue: 0) : .init(red: 0, green: 1, blue: 0))),
                    transform: paintBasis, clip: nil)
            }
            let original = RBDisplayList.Layer(taking: paints)
            let wrapper = RBDisplayList.LayerItem(layer: original, profile: builder.profile)
            let style = RBDisplayList.ShadowStyle(builder: builder,
                color: RecordedColor(.init(red: 0, green: 0, blue: 0, opacity: 0.8)),
                radius: 3, offset: CGPoint(x: -24, y: 4), blendMode: .normal,
                options: only ? .shadowOnly : [], transform: basis,
                hasClip: false, filterOptions: [])
            builder.heap.ownObject(style)
            let destination = RBDisplayList.Layer(flags: 0x100)
            wrapper.style = style
            builder.draw(wrapper, in: destination)
            XCTAssertEqual(destination.items.count, only ? 1 : 3, "scene \(scene)")
            guard destination.items.count == (only ? 1 : 3) else { continue }
            let shadow = try XCTUnwrap(destination.firstItem as? RBDisplayList.LayerItem)
            let child = try XCTUnwrap(shadow.layer)
            XCTAssertNil(shadow.style)
            XCTAssertNil(shadow.clip)
            XCTAssertEqual(child.flags, 0x400)
            XCTAssertEqual(child.scale, 1)
            let blur = try XCTUnwrap(child.firstFilter as?
                RBDisplayList.GenericFilter<RBFilter.GaussianBlur>)
            XCTAssertEqual(blur.filter.radii, affine ?
                SIMD2(3.0923290252685547, 3.0233466625213623) : SIMD2(3, 3))
            let matrix = try XCTUnwrap(blur.next as?
                RBDisplayList.GenericFilter<RBFilter.ColorMatrix>)
            XCTAssertNil(matrix.next)
            XCTAssertEqual(child.items.count, 2)
            for (index, item) in child.items.enumerated() {
                let paint = try XCTUnwrap(item as?
                    RBDisplayList.GenericItem<RBCoverage.Primitive, RBFill.Color>)
                XCTAssertEqual(paint.coverage.rect, paints[index].coverage.rect)
                XCTAssertEqual(paint.coverage.kind, 2)
                XCTAssertEqual(paint.coverage.mode, 1)
                XCTAssertEqual(paint.coverage.flags, 0)
                XCTAssertEqual(paint.coverage.blurDistance, 0)
                XCTAssertEqual(paint.transform, affine ?
                    CGAffineTransform(a: 1, b: 0.25, c: -0.125, d: 1, tx: -29.25, ty: -0.25) :
                    CGAffineTransform(translationX: -24, y: 4))
                XCTAssertEqual(item.alpha, 1)
                XCTAssertNil(item.style)
                XCTAssertNil(item.clip)
                if !only { XCTAssertFalse(item === paints[index]) }
            }
            if only {
                XCTAssertTrue(shadow === wrapper)
                XCTAssertTrue(child === original)
            } else {
                XCTAssertFalse(shadow === wrapper)
                XCTAssertFalse(child === original)
                XCTAssertNil(wrapper.layer)
                XCTAssertNil(original.firstItem)
                XCTAssertNil(original.lastItem)
                XCTAssertNil(original.firstFilter)
                for (index, paint) in paints.enumerated() {
                    XCTAssertTrue(destination.items[index + 1] === paint)
                    XCTAssertEqual(paint.transform, paintBasis)
                }
            }
            let domain = RBBounds(origin: .zero, size: SIMD2(64, 48))
            var input = domain
            var output = RBBounds(origin: .zero, size: .zero)
            var flags: RBDisplayList.Layer.TaskFlag = []
            XCTAssertTrue(child.computeROI(effect: shadow.effect, input: &input, output: &output,
                                           flags: &flags, root: domain))
            XCTAssertEqual(values(input), affine ? [-9,5,68,45] : [-9,7,75,33])
            XCTAssertEqual(values(output), affine ? [0,6,57,42] : [0,9,64,29])
            XCTAssertTrue(flags.isEmpty)
            withExtendedLifetime((builder, style)) {}
        }
    }

    func testAffineLayerShadowPreservesMappedVarianceAndForegroundOwners() throws {
        let viewport = CGRect(origin: .zero, size: size)
        let inputs: [Int: [[Int32]]] = [
            5: [[-14,2,23,43],[-2,0,33,39],[30,2,36,43],[56,0,20,39]],
            13: [[-14,2,80,43],[-2,0,78,39]],
            53: [[-15,-2,21,47],[-2,3,30,41],[24,13,42,37],[51,18,25,32]],
            61: [[-15,-1,80,51],[-2,4,75,46]]
        ]
        let outputs: [Int: [[Int32]]] = [
            5: [[0,4,7,39],[0,2,29,35],[32,4,32,39],[58,2,6,35]],
            13: [[0,4,64,39],[0,2,64,35]],
            53: [[0,0,5,43],[0,4,26,38],[25,15,39,33],[53,20,11,28]],
            61: [[0,0,63,48],[0,5,64,43]]
        ]
        func values(_ bounds: RBBounds) -> [Int32] {
            [bounds.origin.x, bounds.origin.y, bounds.size.x, bounds.size.y]
        }
        for scene in [5, 13, 53, 61] {
            let grouped = scene == 13 || scene == 61
            let affine = scene >= 48
            let list = RBDisplayList(viewport: viewport)
            list.builder.setProfile(.init(rawValue: 1))
            var context = GraphicsContext(recording: list, environment: .init(),
                inputs: .init(sceneResources: SceneResources(), viewport: viewport,
                              contentScaleFactor: 1, resourceCommandQueue: nil))
            draw(&context, scene: scene)
            let root = try XCTUnwrap(list.builder.layerState?.layer)
            let items = root.items
            let expectedCount = grouped ? 2 : 4
            XCTAssertEqual(root.flags, 0x100)
            XCTAssertNil(root.firstFilter)
            XCTAssertEqual(items.count, expectedCount, "scene \(scene)")
            guard items.count == expectedCount else { continue }
            let sourceRadii: SIMD2<Float> = affine ?
                SIMD2(4.123105525970459, 4.031128883361816) : SIMD2(4, 4)
            let shadowRadii: SIMD2<Float> = affine ?
                SIMD2(5.153882026672363, 5.038910865783691) : SIMD2(5, 5)
            for (index, item) in items.enumerated() {
                let parent = try XCTUnwrap(item as? RBDisplayList.LayerItem)
                let layer = try XCTUnwrap(parent.layer)
                let shadow = index % 2 == 0
                XCTAssertEqual(parent.headerFlags, 1)
                XCTAssertEqual(parent.alpha, 1)
                XCTAssertEqual(parent.blendMode, .normal)
                XCTAssertNil(parent.style)
                XCTAssertNil(parent.clip)
                XCTAssertEqual(layer.flags, grouped ? 0x400 : 0x480)
                XCTAssertEqual(layer.scale, shadow ? 1 : 0)
                XCTAssertEqual(layer.items.count, grouped ? 2 : 1)
                let gaussian = try XCTUnwrap(layer.firstFilter as?
                    RBDisplayList.GenericFilter<RBFilter.GaussianBlur>)
                XCTAssertEqual(gaussian.filter.radii, shadow ? shadowRadii : sourceRadii)
                if shadow {
                    let matrix = try XCTUnwrap(gaussian.next as?
                        RBDisplayList.GenericFilter<RBFilter.ColorMatrix>)
                    XCTAssertNil(matrix.next)
                } else { XCTAssertNil(gaussian.next) }
                for child in layer.items {
                    let paint = try XCTUnwrap(child as?
                        RBDisplayList.GenericItem<RBCoverage.Primitive, RBFill.Color>)
                    XCTAssertNil(paint.style)
                    XCTAssertNil(paint.clip)
                    XCTAssertEqual(paint.coverage.kind, 2)
                    XCTAssertEqual(paint.coverage.flags, 0)
                    XCTAssertEqual(paint.coverage.blurDistance, 0)
                    XCTAssertEqual(paint.alpha, 1)
                }
                let domain = RBBounds(origin: .zero, size: SIMD2(64, 48))
                var input = domain
                var output = RBBounds(origin: .zero, size: .zero)
                var flags: RBDisplayList.Layer.TaskFlag = []
                XCTAssertTrue(layer.computeROI(effect: parent.effect, input: &input, output: &output,
                                               flags: &flags, root: domain))
                XCTAssertEqual(values(input), inputs[scene]![index])
                XCTAssertEqual(values(output), outputs[scene]![index])
                XCTAssertTrue(flags.isEmpty)
            }
            for pair in 0..<(expectedCount / 2) {
                let shadow = try XCTUnwrap(items[pair * 2] as? RBDisplayList.LayerItem)
                let foreground = try XCTUnwrap(items[pair * 2 + 1] as? RBDisplayList.LayerItem)
                XCTAssertFalse(shadow.layer === foreground.layer)
                XCTAssertFalse(shadow.layer?.firstFilter === foreground.layer?.firstFilter)
                for (a, b) in zip(try XCTUnwrap(shadow.layer).items, try XCTUnwrap(foreground.layer).items) {
                    XCTAssertFalse(a === b)
                }
            }
        }
    }

    func testShadowThenBlurPublishesIndependentVarianceAndForegroundOwners() throws {
        let viewport = CGRect(origin: .zero, size: size)
        let list = RBDisplayList(viewport: viewport)
        list.builder.setProfile(.init(rawValue: 1))
        var context = GraphicsContext(recording: list, environment: .init(),
            inputs: .init(sceneResources: SceneResources(), viewport: viewport,
                          contentScaleFactor: 1, resourceCommandQueue: nil))
        draw(&context, scene: 5)
        let root = try XCTUnwrap(list.builder.layerState?.layer)
        XCTAssertEqual(root.items.count, 4)
        guard root.items.count == 4 else { return }
        let expectedInputs: [[Int32]] = [[-14, 2, 23, 43], [-2, 0, 33, 39],
                                         [30, 2, 36, 43], [56, 0, 20, 39]]
        let expectedOutputs: [[Int32]] = [[0, 4, 7, 39], [0, 2, 29, 35],
                                          [32, 4, 32, 39], [58, 2, 6, 35]]
        func values(_ bounds: RBBounds) -> [Int32] {
            [bounds.origin.x, bounds.origin.y, bounds.size.x, bounds.size.y]
        }
        for (index, item) in root.items.enumerated() {
            let item = try XCTUnwrap(item as? RBDisplayList.LayerItem)
            let child = try XCTUnwrap(item.layer)
            let viewport = RBBounds(origin: .zero, size: SIMD2(64, 48))
            var input = viewport
            var output = RBBounds(origin: .zero, size: .zero)
            var flags: RBDisplayList.Layer.TaskFlag = []
            XCTAssertTrue(child.computeROI(effect: item.effect, input: &input, output: &output,
                                            flags: &flags, root: viewport))
            XCTAssertEqual(values(input), expectedInputs[index])
            XCTAssertEqual(values(output), expectedOutputs[index])
            XCTAssertTrue(flags.isEmpty)
        }
        for pair in 0..<2 {
            let shadow = try XCTUnwrap(root.items[pair * 2] as? RBDisplayList.LayerItem)
            let foreground = try XCTUnwrap(root.items[pair * 2 + 1] as? RBDisplayList.LayerItem)
            let shadowLayer = try XCTUnwrap(shadow.layer)
            let foregroundLayer = try XCTUnwrap(foreground.layer)
            XCTAssertFalse(shadow === foreground)
            XCTAssertFalse(shadowLayer === foregroundLayer)
            XCTAssertEqual(shadow.alpha, 1)
            XCTAssertEqual(foreground.alpha, 1)
            XCTAssertNil(shadow.style)
            XCTAssertNil(foreground.style)
            XCTAssertEqual(shadowLayer.flags, 0x480)
            XCTAssertEqual(foregroundLayer.flags, 0x480)
            XCTAssertEqual(shadowLayer.scale, 1)
            XCTAssertEqual(foregroundLayer.scale, 0)
            let shadowBlur = try XCTUnwrap(shadowLayer.firstFilter as?
                RBDisplayList.GenericFilter<RBFilter.GaussianBlur>)
            let foregroundBlur = try XCTUnwrap(foregroundLayer.firstFilter as?
                RBDisplayList.GenericFilter<RBFilter.GaussianBlur>)
            XCTAssertFalse(shadowBlur === foregroundBlur)
            XCTAssertEqual(shadowBlur.filter.radii, SIMD2(repeating: 5))
            XCTAssertEqual(foregroundBlur.filter.radii, SIMD2(repeating: 4))
            let matrix = try XCTUnwrap(shadowBlur.next as?
                RBDisplayList.GenericFilter<RBFilter.ColorMatrix>)
            XCTAssertNil(matrix.next)
            XCTAssertNil(foregroundBlur.next)
            let shadowPaint = try XCTUnwrap(shadowLayer.singleItem)
            let foregroundPaint = try XCTUnwrap(foregroundLayer.singleItem)
            XCTAssertFalse(shadowPaint === foregroundPaint)
            XCTAssertNil(shadowPaint.style)
            XCTAssertNil(foregroundPaint.style)
        }
    }

    func testCapturedShadowThenBlurPreservesClipOwnersAndTaskROI() throws {
        let viewport = CGRect(origin: .zero, size: size)
        for scene in [21, 29] {
            let list = RBDisplayList(viewport: viewport)
            list.builder.setProfile(.init(rawValue: 1))
            var context = GraphicsContext(recording: list, environment: .init(),
                inputs: .init(sceneResources: SceneResources(), viewport: viewport,
                              contentScaleFactor: 1, resourceCommandQueue: nil))
            draw(&context, scene: scene)
            let root = try XCTUnwrap(list.builder.layerState?.layer)
            let items = root.items
            XCTAssertEqual(root.flags, 0x100)
            XCTAssertNil(root.firstFilter)
            XCTAssertEqual(items.count, scene == 21 ? 4 : 2)
            guard items.count == (scene == 21 ? 4 : 2) else { continue }
            let inputs: [[Int32]?] = scene == 21 ?
                [nil, [6,4,25,35], [30,4,28,36], nil] : [[-6,4,64,36], [6,4,62,35]]
            let outputs: [[Int32]?] = scene == 21 ?
                [nil, [8,6,21,31], [32,6,24,32], nil] : [[8,6,48,32], [8,6,48,31]]
            func values(_ bounds: RBBounds) -> [Int32] {
                [bounds.origin.x, bounds.origin.y, bounds.size.x, bounds.size.y]
            }
            for (index, item) in items.enumerated() {
                let item = try XCTUnwrap(item as? RBDisplayList.LayerItem)
                let child = try XCTUnwrap(item.layer)
                let shadow = index % 2 == 0
                XCTAssertNil(item.style)
                XCTAssertEqual(item.clip?.bounds.cgRect, CGRect(x: 8, y: 6, width: 48, height: 32))
                XCTAssertTrue(item.clip === items[0].clip)
                XCTAssertEqual(item.alpha, 1)
                XCTAssertEqual(item.blendMode, .normal)
                XCTAssertEqual(child.flags, scene == 21 ? 0x480 : 0x400)
                XCTAssertEqual(child.scale, shadow ? 1 : 0)
                XCTAssertEqual(child.items.count, scene == 21 ? 1 : 2)
                let blur = try XCTUnwrap(child.firstFilter as?
                    RBDisplayList.GenericFilter<RBFilter.GaussianBlur>)
                XCTAssertEqual(blur.filter.radii, SIMD2(repeating: shadow ? 5 : 4))
                if shadow {
                    let matrix = try XCTUnwrap(blur.next as?
                        RBDisplayList.GenericFilter<RBFilter.ColorMatrix>)
                    XCTAssertNil(matrix.next)
                } else { XCTAssertNil(blur.next) }
                for paint in child.items {
                    XCTAssertNil(paint.clip)
                    XCTAssertNil(paint.style)
                }
                var input = RBBounds(origin: SIMD2(8,6), size: SIMD2(48,32))
                var output = RBBounds(origin: .zero, size: .zero)
                var flags: RBDisplayList.Layer.TaskFlag = []
                let active = child.computeROI(effect: item.effect, input: &input, output: &output,
                    flags: &flags, root: RBBounds(origin: .zero, size: SIMD2(64,48)))
                XCTAssertEqual(active, inputs[index] != nil)
                if let expectedInput = inputs[index], let expectedOutput = outputs[index] {
                    XCTAssertEqual(values(input), expectedInput)
                    XCTAssertEqual(values(output), expectedOutput)
                    XCTAssertTrue(flags.isEmpty)
                }
            }
            for pair in 0..<(items.count / 2) {
                let shadow = try XCTUnwrap(items[pair*2] as? RBDisplayList.LayerItem)
                let foreground = try XCTUnwrap(items[pair*2+1] as? RBDisplayList.LayerItem)
                XCTAssertFalse(shadow === foreground)
                XCTAssertFalse(shadow.layer === foreground.layer)
                XCTAssertFalse(shadow.layer?.firstItem === foreground.layer?.firstItem)
                XCTAssertFalse(shadow.layer?.firstFilter === foreground.layer?.firstFilter)
            }
        }
    }

    func testCapturedClipPrimitiveShadowPublishesIndependentOwners() throws {
        let viewport = CGRect(origin: .zero, size: size)
        for scene in [18, 19] {
            let list = RBDisplayList(viewport: viewport)
            list.builder.setProfile(.init(rawValue: 1))
            var context = GraphicsContext(recording: list, environment: .init(),
                inputs: .init(sceneResources: SceneResources(), viewport: viewport,
                              contentScaleFactor: 1, resourceCommandQueue: nil))
            draw(&context, scene: scene)
            let root = try XCTUnwrap(list.builder.layerState?.layer)
            let items = root.items
            XCTAssertEqual(root.flags, 0x100)
            XCTAssertNil(root.firstFilter)
            XCTAssertEqual(items.count, scene == 19 ? 1 : 4)
            for (index, item) in items.enumerated() {
                XCTAssertNil(item.style)
                let paint = try XCTUnwrap(item as?
                    RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Color>)
                let isShadow = scene == 19 || index % 2 == 0
                XCTAssertEqual(paint.coverage.kind, isShadow ? 3 : 2)
                XCTAssertEqual(paint.coverage.flags, isShadow ? 6 : 0)
                XCTAssertEqual(paint.coverage.blurDistance, isShadow ? 3 : 0)
                XCTAssertEqual(paint.coverage.cornerRadii, SIMD4(repeating: isShadow ? 4.5 : 0))
                XCTAssertEqual(paint.transform, isShadow ?
                    CGAffineTransform(translationX: -24, y: 4) : .identity)
                XCTAssertEqual(paint.alpha, 1)
                XCTAssertEqual(paint.blendMode, .normal)
                if scene == 18 && index == 1 {
                    XCTAssertNil(paint.clip)
                } else {
                    XCTAssertEqual(paint.clip?.bounds.cgRect, CGRect(x: 8, y: 6, width: 48, height: 32))
                }
                if isShadow {
                    XCTAssertNil(paint.recording)
                    XCTAssertEqual(paint.fill.value.components, SIMD4(0, 0, 0, Float(Float16(0.8))))
                }
            }
            if items.count == 4 {
                XCTAssertFalse(items[0] === items[1])
                XCTAssertFalse(items[2] === items[3])
                XCTAssertTrue(items[0].clip === items[2].clip)
                XCTAssertTrue(items[2].clip === items[3].clip)
            }
        }
    }

    func testAffineCapturedLayerShadowKeepsVarianceAndForegroundClipOwners() throws {
        let viewport = CGRect(origin: .zero, size: size)
        func values(_ bounds: RBBounds) -> [Int32] {
            [bounds.origin.x, bounds.origin.y, bounds.size.x, bounds.size.y]
        }
        for scene in [21, 69] {
            let affine = scene == 69
            let list = RBDisplayList(viewport: viewport)
            list.builder.setProfile(.init(rawValue: 1))
            var context = GraphicsContext(recording: list, environment: .init(),
                inputs: .init(sceneResources: SceneResources(), viewport: viewport,
                              contentScaleFactor: 1, resourceCommandQueue: nil))
            draw(&context, scene: scene)
            let root = try XCTUnwrap(list.builder.layerState?.layer)
            let items = root.items
            XCTAssertEqual(root.flags, 0x100)
            XCTAssertNil(root.firstFilter)
            XCTAssertEqual(items.count, 4, "scene \(scene)")
            guard items.count == 4 else { continue }
            let captured = try XCTUnwrap(items[0].clip)
            let clip = try XCTUnwrap(captured.clip as?
                RBDisplayList.GenericClip<RBCoverage.Primitive>)
            let styleBasis = affine ? CGAffineTransform(a: 1, b: 0.25, c: -0.125,
                                                        d: 1, tx: -8, ty: 3) : .identity
            let paintBasis = affine ? CGAffineTransform(a: 1, b: 0.25, c: -0.125,
                                                        d: 1, tx: -1.5, ty: 0.5) : .identity
            XCTAssertNil(captured.next)
            XCTAssertEqual(captured.isRectangular, !affine)
            XCTAssertEqual(clip.transform, styleBasis)
            XCTAssertEqual(clip.alpha, 1)
            XCTAssertEqual(clip.mode, 0)
            XCTAssertEqual(clip.flags, affine ? 4 : 5)
            XCTAssertEqual(clip.coverage.rect.cgRect, CGRect(x: 8, y: 6, width: 48, height: 32))
            let sourceRadii: SIMD2<Float> = affine ?
                SIMD2(4.123105525970459, 4.031128883361816) : SIMD2(4, 4)
            let shadowRadii: SIMD2<Float> = affine ?
                SIMD2(5.153882026672363, 5.038910865783691) : SIMD2(5, 5)
            let active = affine ? [0, 1, 2] : [1, 2]
            let inputs: [[Int32]] = affine ?
                [[-15,9,21,36],[-2,9,30,35],[24,13,28,37]] :
                [[6,4,25,35],[30,4,28,36]]
            let outputs: [[Int32]] = affine ?
                [[0,11,5,32],[0,11,26,31],[25,15,23,33]] :
                [[8,6,21,31],[32,6,24,32]]
            let domain = RBBounds(origin: .zero, size: SIMD2(64, 48))
            for (index, item) in items.enumerated() {
                let parent = try XCTUnwrap(item as? RBDisplayList.LayerItem)
                let layer = try XCTUnwrap(parent.layer)
                let shadow = index % 2 == 0
                XCTAssertEqual(parent.headerFlags, 1)
                XCTAssertEqual(parent.alpha, 1)
                XCTAssertEqual(parent.blendMode, .normal)
                XCTAssertNil(parent.style)
                XCTAssertTrue(parent.clip === captured)
                XCTAssertEqual(layer.flags, 0x480)
                XCTAssertEqual(layer.scale, shadow ? 1 : 0)
                let gaussian = try XCTUnwrap(layer.firstFilter as?
                    RBDisplayList.GenericFilter<RBFilter.GaussianBlur>)
                XCTAssertEqual(gaussian.filter.radii, shadow ? shadowRadii : sourceRadii)
                if shadow {
                    let matrix = try XCTUnwrap(gaussian.next as?
                        RBDisplayList.GenericFilter<RBFilter.ColorMatrix>)
                    XCTAssertNil(matrix.next)
                } else { XCTAssertNil(gaussian.next) }
                let paint = try XCTUnwrap(layer.singleItem as?
                    RBDisplayList.GenericItem<RBCoverage.Primitive, RBFill.Color>)
                XCTAssertNil(paint.style)
                XCTAssertNil(paint.clip)
                XCTAssertEqual(paint.coverage.kind, 2)
                XCTAssertEqual(paint.coverage.flags, 0)
                XCTAssertEqual(paint.coverage.blurDistance, 0)
                XCTAssertEqual(paint.headerFlags, 0x80)
                XCTAssertEqual(paint.alpha, 1)
                var basis = paintBasis
                if shadow {
                    basis.tx += affine ? -24.5 : -24
                    basis.ty += affine ? -2 : 4
                }
                XCTAssertEqual(paint.transform, basis)
                var input = domain
                input.intersect(RBBounds(captured.bounds))
                if !captured.isRectangular { input.intersect(RBBounds(parent.bounds(flags: []))) }
                guard let ordinal = active.firstIndex(of: index) else {
                    input.intersect(RBBounds(parent.bounds(flags: [])))
                    XCTAssertTrue(input.isEmpty)
                    continue
                }
                var output = RBBounds(origin: .zero, size: .zero)
                var flags: RBDisplayList.Layer.TaskFlag = []
                XCTAssertTrue(layer.computeROI(effect: parent.effect, input: &input, output: &output,
                                               flags: &flags, root: domain))
                XCTAssertEqual(values(input), inputs[ordinal])
                XCTAssertEqual(values(output), outputs[ordinal])
                XCTAssertTrue(flags.isEmpty)
            }
            for pair in 0..<2 {
                let shadow = try XCTUnwrap(items[pair * 2] as? RBDisplayList.LayerItem)
                let foreground = try XCTUnwrap(items[pair * 2 + 1] as? RBDisplayList.LayerItem)
                XCTAssertFalse(shadow.layer === foreground.layer)
                XCTAssertFalse(shadow.layer?.firstFilter === foreground.layer?.firstFilter)
                XCTAssertFalse(shadow.layer?.singleItem === foreground.layer?.singleItem)
            }
            let receiver = RBDisplayList.Builder()
            receiver.setProfile(.init(rawValue: 2))
            let receiving = RBDisplayList.Layer(flags: 0x100)
            let transform = RBDisplayList.CachedTransform(builder: receiver, transform: .identity)
            for original in items {
                var bounds = domain
                bounds.intersect(RBBounds(original.bounds(flags: [])))
                bounds.intersect(RBBounds(captured.bounds))
                if bounds.isEmpty { continue }
                let copy = original.copy(using: receiver)
                copy.applyTransform(transform, applyingOuterState: true)
                receiver.draw(copy, in: receiving)
            }
            XCTAssertEqual(receiving.items.count, active.count)
            let heap = RBHeap.Storage.make(inlineCapacity: 1024)
            let task = try XCTUnwrap(RBDisplayList.LayerTask(heap: heap, layer: receiving,
                options: .init(transform: .identity, pixels: .identity, opacity: 1, viewport: viewport),
                bounds: domain), "scene \(scene)")
            for (index, item) in receiving.items.enumerated() {
                var bounds = domain
                let clip = try XCTUnwrap(item.clip)
                bounds.intersect(RBBounds(clip.bounds))
                if !clip.isRectangular { bounds.intersect(RBBounds(item.bounds(flags: []))) }
                task.prepareClip(for: item, bounds: bounds, index: Int32(index))
            }
            XCTAssertEqual(task.clipInfos.count, affine ? 1 : 0)
            if affine {
                let info = try XCTUnwrap(task.clipInfos.first)
                XCTAssertEqual(values(info.bounds), [0,11,48,37])
                XCTAssertEqual(info.first, 0)
                XCTAssertEqual(info.last, 2)
                XCTAssertEqual(info.mask, UInt64.max & ~1)
            }
            withExtendedLifetime((context, list, receiver)) {}
        }
    }

    func testIndependentHardClipKeepsPrimitiveShadowAndForeground() throws {
        let viewport = CGRect(origin: .zero, size: size)
        let basis = CGAffineTransform(a: 1, b: -0.3125, c: 0.1875, d: 1, tx: 3.5, ty: 9.25)
        let list = RBDisplayList(viewport: viewport)
        list.builder.setProfile(.init(rawValue: 1))
        var context = GraphicsContext(recording: list, environment: .init(),
            inputs: .init(sceneResources: SceneResources(), viewport: viewport,
                          contentScaleFactor: 1, resourceCommandQueue: nil))
        context.transform = basis
        context.clip(to: Path(CGRect(x: 5.25, y: 4.5, width: 39.5, height: 27.25)),
                     style: .init(antialiased: false))
        context.transform = .identity
        context.addFilter(.shadow(color: .black.opacity(0.8), radius: 3, x: -6, y: 4))
        context.fill(Path(CGRect(x: 2, y: 6, width: 49, height: 28)), with: .color(.red),
                     style: .init(antialiased: false))

        let items = try XCTUnwrap(list.builder.layerState?.layer).items
        XCTAssertEqual(items.count, 2)
        guard items.count == 2 else { return }
        typealias Paint = RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Color>
        let shadow = try XCTUnwrap(items[0] as? Paint)
        let foreground = try XCTUnwrap(items[1] as? Paint)
        XCTAssertEqual(shadow.coverage.blurDistance, 3)
        XCTAssertEqual(shadow.transform, CGAffineTransform(translationX: -6, y: 4))
        XCTAssertEqual(foreground.transform, .identity)
        let captured = try XCTUnwrap(shadow.clip)
        XCTAssertTrue(foreground.clip === captured)
        let primitive = try XCTUnwrap(captured.clip as? RBDisplayList.GenericClip<RBCoverage.Primitive>)
        XCTAssertEqual(primitive.transform, basis)
    }

    func testAffineCapturedClipShadowPreservesOwnersAndReceivingRegion() throws {
        let viewport = CGRect(origin: .zero, size: size)
        for scene in [18, 19, 66, 67] {
            let affine = scene >= 48
            let only = scene % 8 == 3
            let list = RBDisplayList(viewport: viewport)
            list.builder.setProfile(.init(rawValue: 1))
            var context = GraphicsContext(recording: list, environment: .init(),
                inputs: .init(sceneResources: SceneResources(), viewport: viewport,
                              contentScaleFactor: 1, resourceCommandQueue: nil))
            draw(&context, scene: scene)
            let root = try XCTUnwrap(list.builder.layerState?.layer)
            let items = root.items
            XCTAssertEqual(root.flags, 0x100)
            XCTAssertNil(root.firstFilter)
            XCTAssertEqual(items.count, only ? 1 : 4, "scene \(scene)")
            guard items.count == (only ? 1 : 4) else { continue }
            XCTAssertTrue(items.allSatisfy { $0.style == nil }, "scene \(scene)")
            guard items.allSatisfy({ $0.style == nil }) else { continue }
            let styleBasis = affine ? CGAffineTransform(a: 1, b: 0.25, c: -0.125,
                                                        d: 1, tx: -8, ty: 3) : .identity
            let paintBasis = affine ? CGAffineTransform(a: 1, b: 0.25, c: -0.125,
                                                        d: 1, tx: -1.5, ty: 0.5) : .identity
            let captured = try XCTUnwrap(items[0].clip)
            let clip = try XCTUnwrap(captured.clip as?
                RBDisplayList.GenericClip<RBCoverage.Primitive>)
            XCTAssertNil(captured.next)
            XCTAssertEqual(captured.isRectangular, !affine)
            XCTAssertEqual(clip.transform, styleBasis)
            XCTAssertEqual(clip.alpha, 1)
            XCTAssertEqual(clip.mode, 0)
            XCTAssertEqual(clip.flags, affine ? 4 : 5)
            XCTAssertEqual(clip.coverage.rect.cgRect, CGRect(x: 8, y: 6, width: 48, height: 32))
            XCTAssertEqual(clip.coverage.kind, 2)
            XCTAssertEqual(clip.coverage.mode, 1)
            XCTAssertEqual(clip.coverage.flags, 0)
            XCTAssertEqual(captured.bounds.cgRect, affine ?
                CGRect(x: -4.75, y: 11, width: 52, height: 44) :
                CGRect(x: 8, y: 6, width: 48, height: 32))
            for (index, item) in items.enumerated() {
                let paint = try XCTUnwrap(item as?
                    RBDisplayList.GenericItem<RBCoverage.Primitive, RBFill.Color>)
                let shadow = only || index % 2 == 0
                let x = only || index >= 2 ? 70 : 8
                XCTAssertEqual(paint.coverage.rect.cgRect,
                               CGRect(x: x, y: 14, width: 9, height: 11))
                XCTAssertEqual(paint.coverage.kind, shadow ? 3 : 2)
                XCTAssertEqual(paint.coverage.flags, shadow ? 6 : 0)
                XCTAssertEqual(paint.coverage.blurDistance, shadow ? 3 : 0)
                XCTAssertEqual(paint.coverage.cornerRadii, SIMD4(repeating: shadow ? 4.5 : 0))
                var expected = paintBasis
                if shadow {
                    expected.tx += affine ? -24.5 : -24
                    expected.ty += affine ? -2 : 4
                    XCTAssertNil(paint.recording)
                }
                XCTAssertEqual(paint.transform, expected)
                XCTAssertEqual(paint.alpha, 1)
                XCTAssertEqual(paint.blendMode, .normal)
                if !only && index == 1 { XCTAssertNil(paint.clip) }
                else { XCTAssertTrue(paint.clip === captured) }
            }
            let receiver = RBDisplayList.Builder()
            receiver.setProfile(.init(rawValue: 2))
            let receiving = RBDisplayList.Layer(flags: 0x100)
            let transform = RBDisplayList.CachedTransform(builder: receiver, transform: .identity)
            for original in items {
                let copy = original.copy(using: receiver)
                copy.applyTransform(transform, applyingOuterState: true)
                var bounds = RBBounds(RBRect(viewport))
                bounds.intersect(RBBounds(copy.bounds(flags: [])))
                if let clip = copy.clip { bounds.intersect(RBBounds(clip.bounds)) }
                if !bounds.isEmpty { receiver.draw(copy, in: receiving) }
            }
            XCTAssertEqual(receiving.items.count, only ? 1 : 2)
            let heap = RBHeap.Storage.make(inlineCapacity: 1024)
            let task = try XCTUnwrap(RBDisplayList.LayerTask(heap: heap, layer: receiving,
                options: .init(transform: .identity, pixels: .identity, opacity: 1, viewport: viewport),
                bounds: RBBounds(RBRect(viewport))))
            for (index, item) in receiving.items.enumerated() {
                var bounds = RBBounds(RBRect(viewport))
                if let clip = item.clip {
                    bounds.intersect(RBBounds(clip.bounds))
                    if !clip.isRectangular { bounds.intersect(RBBounds(item.bounds(flags: []))) }
                }
                task.prepareClip(for: item, bounds: bounds, index: Int32(index))
            }
            XCTAssertEqual(task.clipInfos.count, affine ? 1 : 0)
            if affine {
                let info = try XCTUnwrap(task.clipInfos.first)
                XCTAssertEqual(info.bounds.origin, SIMD2(31, 19))
                XCTAssertEqual(info.bounds.size, SIMD2(17, 29))
                XCTAssertEqual(info.mask, UInt64.max & ~1)
                XCTAssertEqual(info.first, only ? 0 : 1)
                XCTAssertEqual(info.last, info.first)
                XCTAssertFalse(info.prepared)
            }
            withExtendedLifetime((context, list, receiver)) {}
        }
    }

    func testAffinePrimitiveShadowPreservesSeparateStyleAndItemBases() throws {
        let viewport = CGRect(origin: .zero, size: size)
        for scene in [2, 3, 50, 51] {
            let affine = scene >= 48
            let only = scene % 8 == 3
            let list = RBDisplayList(viewport: viewport)
            list.builder.setProfile(.init(rawValue: 1))
            var context = GraphicsContext(recording: list, environment: .init(),
                inputs: .init(sceneResources: SceneResources(), viewport: viewport,
                              contentScaleFactor: 1, resourceCommandQueue: nil))
            draw(&context, scene: scene)
            let root = try XCTUnwrap(list.builder.layerState?.layer)
            let items = root.items
            XCTAssertEqual(root.flags, 0x100)
            XCTAssertNil(root.firstFilter)
            XCTAssertEqual(items.count, only ? 2 : 4, "scene \(scene)")
            guard items.count == (only ? 2 : 4) else { continue }
            let basis = affine ? CGAffineTransform(a: 1, b: 0.25, c: -0.125,
                                                   d: 1, tx: -1.5, ty: 0.5) : .identity
            for (index, item) in items.enumerated() {
                let paint = try XCTUnwrap(item as?
                    RBDisplayList.GenericItem<RBCoverage.Primitive, RBFill.Color>)
                let shadow = only || index % 2 == 0
                let source = only ? index : index / 2
                let coverage = paint.coverage
                XCTAssertEqual(coverage.rect.cgRect,
                               CGRect(x: source == 0 ? 8 : 70, y: 14, width: 9, height: 11))
                XCTAssertEqual(coverage.kind, shadow ? 3 : 2)
                XCTAssertEqual(coverage.mode, 1)
                XCTAssertEqual(coverage.flags, shadow ? 6 : 0)
                XCTAssertEqual(coverage.aspect, 1)
                XCTAssertEqual(coverage.strokeWidth, 0)
                XCTAssertEqual(coverage.blurDistance, shadow ? 3 : 0)
                XCTAssertEqual(coverage.cornerRadii, SIMD4(repeating: shadow ? 4.5 : 0))
                var expected = basis
                if shadow {
                    expected.tx += affine ? -24.5 : -24
                    expected.ty += affine ? -2 : 4
                }
                XCTAssertEqual(paint.transform, expected)
                XCTAssertEqual(paint.alpha, 1)
                XCTAssertEqual(paint.blendMode, .normal)
                XCTAssertEqual(paint.headerFlags & 0x80, shadow ? 0 : 0x80)
                XCTAssertNil(paint.clip)
                XCTAssertNil(paint.style)
                XCTAssertEqual(paint.fill.value.components, shadow ?
                    SIMD4(0, 0, 0, Float(Float16(0.8))) :
                    (source == 0 ? SIMD4(1, 0, 0, 1) : SIMD4(0, 1, 0, 1)))
                if shadow { XCTAssertNil(paint.recording) }
            }
            if !only {
                XCTAssertFalse(items[0] === items[1])
                XCTAssertFalse(items[2] === items[3])
            }
        }
    }

    func testCapturedPrimitiveShadowReplaysWithoutCommandSnapshots() throws {
        let device = try makeGraphicsTestDeviceContext()
        let viewport = CGRect(origin: .zero, size: size)
        for scene in [18, 19] {
            let source = RBDisplayList(viewport: viewport)
            source.builder.setProfile(.init(rawValue: 1))
            var context = GraphicsContext(recording: source, environment: .init(),
                inputs: .init(sceneResources: SceneResources(), viewport: viewport,
                              contentScaleFactor: 1, resourceCommandQueue: nil))
            draw(&context, scene: scene)
            let contents = source.moveContents()
            let expectedCount = scene == 18 ? 4 : 1
            let data = try XCTUnwrap(Data(base64Encoded: StyleCropReferences.images[scene]))
            let stream = OutputStream.toMemory()
            guard case .success = decompress(input: InputStream(data: data), output: stream, algorithm: .zstd)
            else { return XCTFail("Invalid crop reference") }
            let expected = Array(try XCTUnwrap(stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data))
            let rerecorded = RBDisplayList(viewport: viewport)
            let recording = GraphicsContext(recording: rerecorded, environment: .init(),
                inputs: .init(sceneResources: SceneResources(), viewport: viewport,
                              contentScaleFactor: 1, resourceCommandQueue: nil))
            contents.draw(in: recording)
            let replay = try XCTUnwrap(rerecorded.builder.layerState?.layer)
            XCTAssertEqual(replay.items.count, expectedCount)
            let view = RBLayerExecutionView(layer: replay, profile: .init(rawValue: 0))
            XCTAssertTrue(view.hasLayerContents)
            XCTAssertTrue(view.hasCompositableContent)
            for kind in 0..<3 {
                let queue = try XCTUnwrap(device.renderQueue())
                let command = try XCTUnwrap(queue.makeCommandBuffer())
                var receiver = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(),
                    environment: .init(), viewport: viewport, contentOffset: .zero,
                    contentScaleFactor: 1, resolution: size, commandBuffer: command))
                receiver.clear(with: .clear)
                if kind == 1 { XCTAssertTrue(receiver.preserveExtendedColor()) }
                if kind == 2 { receiver.addFilter(.brightness(0)) }
                contents.draw(in: receiver)
                let target = receiver.backdrop
                let done = expectation(description: "prepared-shadow-\(scene)-\(kind)")
                command.addCompletedHandler { _ in done.fulfill() }
                XCTAssertNoThrow(try command.commit())
                wait(for: [done], timeout: 10)
                let pixels = try readGraphicsRGBA8(target, device: device)
                XCTAssertEqual(pixels.count, expected.count)
                XCTAssertLessThanOrEqual(zip(pixels, expected).map { abs(Int($0) - Int($1)) }.max() ?? 0, 2)
                XCTAssertEqual(contents.items.count, expectedCount)
            }
        }
    }

    func testGroupedBlurPreservesSourceAndReceivingROIDomains() throws {
        let viewport = CGRect(origin: .zero, size: size)
        let list = RBDisplayList(viewport: viewport)
        list.builder.setProfile(.init(rawValue: 1))
        var context = GraphicsContext(recording: list, environment: .init(),
            inputs: .init(sceneResources: SceneResources(), viewport: viewport,
                          contentScaleFactor: 1, resourceCommandQueue: nil))
        draw(&context, scene: 9)
        let root = try XCTUnwrap(list.builder.layerState?.layer)
        XCTAssertEqual(root.flags, 0x100)
        let group = try XCTUnwrap(root.singleItem as? RBDisplayList.LayerItem)
        let source = try XCTUnwrap(group.layer)
        let blur = try XCTUnwrap(source.firstFilter as?
            RBDisplayList.GenericFilter<RBFilter.GaussianBlur>)
        XCTAssertEqual(source.flags, 0x400)
        XCTAssertEqual(source.scale, 0)
        XCTAssertEqual(source.items.count, 2)
        guard source.items.count == 2 else { return }
        XCTAssertEqual(blur.filter.radii, SIMD2(repeating: 4))
        XCTAssertNil(blur.next)
        XCTAssertEqual(group.alpha, 1)
        XCTAssertEqual(group.blendMode, .normal)
        XCTAssertNil(group.style)
        XCTAssertNil(group.clip)
        for (index, item) in source.items.enumerated() {
            let paint = try XCTUnwrap(item as? RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Color>)
            XCTAssertEqual(paint.bounds(flags: []).cgRect,
                           CGRect(x: [8, 70][index], y: 14, width: 9, height: 11))
            XCTAssertEqual(paint.alpha, 1)
            XCTAssertEqual(paint.blendMode, .normal)
            XCTAssertNil(paint.style)
            XCTAssertNil(paint.clip)
        }
        let receiver = RBDisplayList.Builder()
        receiver.setProfile(.init(rawValue: 1))
        let copy = source.copy(using: receiver)
        copy.applyTransform(RBDisplayList.CachedTransform(builder: receiver, transform: .identity))
        let received = try XCTUnwrap(copy.firstFilter as?
            RBDisplayList.GenericFilter<RBFilter.GaussianBlur>)
        XCTAssertFalse(copy === source)
        XCTAssertFalse(received === blur)
        XCTAssertEqual(copy.scale, 1)
        XCTAssertEqual(received.filter.radii, SIMD2(repeating: 4))
        XCTAssertEqual(source.scale, 0)
        XCTAssertEqual(blur.filter.radii, SIMD2(repeating: 4))
        for (a, b) in zip(source.items, copy.items) { XCTAssertFalse(a === b) }
        let rootBounds = RBBounds(origin: .zero, size: SIMD2(64, 48))
        var input = rootBounds
        var output = RBBounds(origin: .zero, size: .zero)
        var flags: RBDisplayList.Layer.TaskFlag = []
        XCTAssertTrue(copy.computeROI(effect: group.effect, input: &input, output: &output,
                                      flags: &flags, root: rootBounds))
        XCTAssertEqual(input.origin, SIMD2(-2, 0))
        XCTAssertEqual(input.size, SIMD2(78, 39))
        XCTAssertEqual(output.origin, SIMD2(0, 2))
        XCTAssertEqual(output.size, SIMD2(64, 35))
        XCTAssertTrue(flags.isEmpty)
        withExtendedLifetime((context, list, receiver)) {}
    }

    func testGroupedShadowPreservesVarianceAndReceivingROIDomains() throws {
        let viewport = CGRect(origin: .zero, size: size)
        let list = RBDisplayList(viewport: viewport)
        list.builder.setProfile(.init(rawValue: 1))
        var context = GraphicsContext(recording: list, environment: .init(),
            inputs: .init(sceneResources: SceneResources(), viewport: viewport,
                          contentScaleFactor: 1, resourceCommandQueue: nil))
        draw(&context, scene: 13)
        let root = try XCTUnwrap(list.builder.layerState?.layer)
        XCTAssertEqual(root.items.count, 2)
        guard root.items.count == 2 else { return }
        let receiver = RBDisplayList.Builder()
        receiver.setProfile(.init(rawValue: 1))
        var sources: [RBDisplayList.Layer] = []
        for (index, item) in root.items.enumerated() {
            let item = try XCTUnwrap(item as? RBDisplayList.LayerItem)
            let source = try XCTUnwrap(item.layer)
            sources.append(source)
            XCTAssertEqual(source.flags, 0x400)
            XCTAssertEqual(source.scale, index == 0 ? 1 : 0)
            XCTAssertEqual(source.items.count, 2)
            XCTAssertEqual(item.alpha, 1)
            XCTAssertNil(item.style)
            XCTAssertNil(item.clip)
            let blur = try XCTUnwrap(source.firstFilter as?
                RBDisplayList.GenericFilter<RBFilter.GaussianBlur>)
            XCTAssertEqual(blur.filter.radii, SIMD2(repeating: index == 0 ? 5 : 4))
            if index == 0 {
                let matrix = try XCTUnwrap(blur.next as? RBDisplayList.GenericFilter<RBFilter.ColorMatrix>)
                XCTAssertNil(matrix.next)
            } else { XCTAssertNil(blur.next) }
            let copy = source.copy(using: receiver)
            copy.applyTransform(RBDisplayList.CachedTransform(builder: receiver, transform: .identity))
            XCTAssertEqual(copy.scale, 1)
            XCTAssertFalse(copy === source)
            XCTAssertFalse(copy.firstFilter === source.firstFilter)
            XCTAssertEqual(copy.items.count, 2)
            for (a, b) in zip(source.items, copy.items) { XCTAssertFalse(a === b) }
            let rootBounds = RBBounds(origin: .zero, size: SIMD2(64, 48))
            var input = rootBounds
            var output = RBBounds(origin: .zero, size: .zero)
            var flags: RBDisplayList.Layer.TaskFlag = []
            XCTAssertTrue(copy.computeROI(effect: item.effect, input: &input, output: &output,
                                          flags: &flags, root: rootBounds))
            XCTAssertEqual(input.origin, index == 0 ? SIMD2(-14, 2) : SIMD2(-2, 0))
            XCTAssertEqual(input.size, index == 0 ? SIMD2(80, 43) : SIMD2(78, 39))
            XCTAssertEqual(output.origin, index == 0 ? SIMD2(0, 4) : SIMD2(0, 2))
            XCTAssertEqual(output.size, index == 0 ? SIMD2(64, 39) : SIMD2(64, 35))
            XCTAssertTrue(flags.isEmpty)
            XCTAssertEqual(source.scale, index == 0 ? 1 : 0)
        }
        XCTAssertFalse(sources[0] === sources[1])
        XCTAssertFalse(sources[0].firstFilter === sources[1].firstFilter)
        for (a, b) in zip(sources[0].items, sources[1].items) { XCTAssertFalse(a === b) }
        withExtendedLifetime((context, list, receiver)) {}
    }

    @MainActor
    func testCompleteCanvasAndSurfaceStyleCrops() async throws {
        try await withGraphicsTestDeviceContext { device in
            try checkPixels(device: device, disableHalf: false)
        }
    }

    @MainActor
    func testCompleteCanvasAndSurfaceStyleCropsWithoutHalfFeatures() async throws {
        try await withGraphicsTestDeviceContext { device in
            try checkPixels(device: device, disableHalf: true)
        }
    }

    @MainActor
    func testPartialAlphaThresholdAcrossCanvasAndSurface() async throws {
        for (opacity, references) in StyleCropReferences.partialThresholdImages {
            for disableHalf in [false, true] {
                try await withGraphicsTestDeviceContext { device in
                    try checkPixels(device: device, disableHalf: disableHalf,
                                    paintOpacity: opacity, thresholdReferences: references)
                }
            }
        }
    }

    private func checkPixels(device: GraphicsDeviceContext, disableHalf: Bool,
                             paintOpacity: Double = 1, thresholdReferences: [Int: String]? = nil) throws {
        var device = device
        if disableHalf {
            device = GraphicsDeviceContext(device: GraphicsDeviceFeatureMask(device.device,
                features: device.device.features.subtracting([.float16Arithmetic, .float16InputOutput])))
        }
        let output = ProcessInfo.processInfo.environment["VUI_STYLE_CROP_CAPTURE_DIRECTORY"]
            .map { URL(fileURLWithPath: $0) }
        let scenes = thresholdReferences?.keys.sorted() ?? ProcessInfo.processInfo.environment["VUI_STYLE_CROP_SCENES"]
            .map { $0.split(separator: ",").compactMap { Int($0) } } ?? Array(0..<104)
        precondition(!scenes.isEmpty && scenes.allSatisfy { (0..<104).contains($0) })
        var retained: RenderDeviceResources?
        for scene in scenes {
            let size = scene < 96 ? self.size : CGSize(width: 32, height: 24)
            let reference = thresholdReferences?[scene] ??
                (scene < 96 ? StyleCropReferences.images[scene] : StyleCropReferences.emptyImages[scene - 96])
            let compressed = try XCTUnwrap(Data(base64Encoded: reference))
            let stream = OutputStream.toMemory()
            guard case .success = decompress(input: InputStream(data: compressed), output: stream, algorithm: .zstd)
            else { return XCTFail("Invalid crop reference") }
            let expected = Array(try XCTUnwrap(stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data))
            XCTAssertEqual(expected.count, Int(size.width * size.height) * 4)
            for msaa in [false, true] {
                var first: [UInt8]?
                for surface in [false, true] {
                    let prefix = thresholdReferences == nil ? "" : "opacity-\(paintOpacity)-"
                    let key = "\(prefix)scene-\(scene)-surface-\(surface)-float-\(disableHalf)-msaa-\(msaa)"
                    let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(device.renderQueue()?.makeCommandBuffer()))
                    var environment = EnvironmentValues()
                    environment[EnvironmentValues.PlatformColorSchemeKey.self] = .light
                    environment.disableMSAA = !msaa
                    let receiver = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: environment,
                        viewport: CGRect(origin: .zero, size: size), contentOffset: .zero,
                        contentScaleFactor: 1, resolution: size, commandBuffer: commands))
                    retained = receiver.deviceResources
                    receiver.clear(with: .clear)
                    let initial = commands.encoders.count
                    var callbacks = 0
                    let canvas = Canvas { context, proposed in
                        callbacks += 1
                        XCTAssertEqual(proposed, size, key)
                        XCTAssertNil(context.storage.backend, key)
                        self.draw(&context, scene: scene, paintOpacity: paintOpacity)
                        XCTAssertEqual(commands.encoders.count, initial, key)
                    }
                    let rendererHost = TestViewRendererHost()
                    let host = ViewGraph(rootViewType: type(of: canvas), content: canvas,
                        rendererHost: rendererHost, features: [StyleCropCanvasProfile()])
                    host.setSize(size)
                    host.instantiateIfNeeded()
                    var receiving: RenderBackend.Surface?
                    try host.data.withCurrent {
                        host.data.rootSubgraph.update()
                        let list = try XCTUnwrap(host.rootDisplayList).value
                        XCTAssertEqual(callbacks, 1, key)
                        XCTAssertEqual(commands.encoders.count, initial, key)
                        if surface {
                            receiving = RenderBackend.Surface(inputs: receiver.storage.inputs,
                                environment: receiver.environment) { context in
                                DisplayList.GraphicsRenderer().render(list: list, at: .zero, in: context)
                                XCTAssertEqual(commands.encoders.count, initial, key)
                            }
                            receiving!.draw(in: receiver)
                        } else {
                            DisplayList.GraphicsRenderer().render(list: list, at: .zero, in: receiver)
                        }
                        host.data.rootSubgraph.update()
                        _ = host.rootDisplayList?.value
                        XCTAssertEqual(callbacks, 1, key)
                    }
                    let target = receiver.backdrop
                    let done = expectation(description: key)
                    commands.addCompletedHandler { _ in done.fulfill() }
                    XCTAssertNoThrow(try commands.commit(), key)
                    wait(for: [done], timeout: 10)
                    let pixels = try readGraphicsRGBA8(target, device: device)
                    let maximum = zip(pixels, expected).map { abs(Int($0)-Int($1)) }.max() ?? 0
                    XCTAssertEqual(pixels.count, expected.count, key)
                    XCTAssertLessThanOrEqual(maximum, 2, key)
                    if let first {
                        XCTAssertEqual(zip(pixels, first).map { abs(Int($0)-Int($1)) }.max() ?? 0, 0, key)
                    } else { first = pixels }
                    if let output {
                        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
                        try Data(pixels).write(to: output.appendingPathComponent(key + ".rgba"))
                    }
                    withExtendedLifetime((host, receiving)) {}
                }
            }
        }
        withExtendedLifetime(retained) {}
    }
}

private final class StyleCropCanvasProfile: ViewGraphFeature {
    func modifyViewInputs(inputs: inout _ViewInputs, graph: ViewGraph) {
        inputs[UsingGraphicsRenderer.self] = true
    }
}
