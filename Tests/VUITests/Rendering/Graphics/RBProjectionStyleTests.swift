import Foundation
import XCTest
@testable import VUI

final class RBProjectionStyleTests: XCTestCase {
    private let viewport = CGRect(x: 0, y: 0, width: 24, height: 24)

    private func context(_ list: RBDisplayList) -> GraphicsContext {
        GraphicsContext(recording: list, environment: .init(),
            inputs: .init(sceneResources: SceneResources(), viewport: viewport,
                          contentScaleFactor: 1, resourceCommandQueue: nil))
    }

    private func matrix(_ style: RBDisplayList.Style?) throws -> VUI.ProjectionTransform {
        let style = try XCTUnwrap(style)
        guard case let .projectionTransform(value) = style.executionFilter.style else {
            throw NSError(domain: "Expected recorded projection", code: 1)
        }
        return value
    }

    func testPublicProjectionStoresNarrowedValuesBeforeRecordingAndReplay() throws {
        let source = RBDisplayList(viewport: viewport)
        var original = context(source)
        var projection = VUI.ProjectionTransform()
        projection.m13 = 0.025
        projection.m23 = -0.01
        original.addFilter(.projectionTransform(projection))
        XCTAssertTrue(original.storage.state.pointee.style is RBDisplayList.ProjectionStyle)
        let recorded = try matrix(original.storage.state.pointee.style)
        XCTAssertEqual(recorded.m13, CGFloat(Float(0.025)))
        XCTAssertEqual(recorded.m23, CGFloat(Float(-0.01)))
        XCTAssertEqual(projection.m13, 0.025)
        XCTAssertEqual(projection.m23, -0.01)
        original.fill(Path(CGRect(x: 3, y: 3, width: 9, height: 7)),
                      with: .color(.red), style: .init(antialiased: false))
        let contents = source.moveContents()
        let receiverList = RBDisplayList(viewport: viewport)
        var receiver = context(receiverList)
        receiver.concatenate(CGAffineTransform(a: 0.75, b: 0.125,
                                               c: -0.25, d: 1.25, tx: 3, ty: -2))
        let receivingTransform = receiver.transform
        contents.draw(in: receiver)
        let received = receiverList.moveContents()
        let copiedStyle = try XCTUnwrap(received.items.first?.style)
        XCTAssertTrue(copiedStyle is RBDisplayList.GeometryMatrixStyle<RBGeometryStyle.Projection>)
        XCTAssertFalse(copiedStyle is RBDisplayList.ProjectionStyle)
        let copiedMatrix = try matrix(copiedStyle)
        XCTAssertEqual(copiedMatrix.m13, CGFloat(Float(0.025)))
        XCTAssertEqual(copiedMatrix.m23, CGFloat(Float(-0.01)))
        XCTAssertFalse(copiedStyle === contents.items.first?.style)
        XCTAssertEqual(copiedStyle.transform, receivingTransform)
    }

    func testPreparedAffineCopyTransformsPrimitivesAndRetainedLayerBounds() throws {
        let affine = CGAffineTransform(a: 1.25, b: 0.125, c: 0.25, d: 0.75, tx: 1, ty: 2)
        for grouped in [false, true] {
            let source = RBDisplayList(viewport: viewport)
            var original = context(source)
            original.addFilter(.projectionTransform(VUI.ProjectionTransform(affine)))
            func draw(_ target: inout GraphicsContext) {
                target.fill(Path(CGRect(x: 2, y: 2, width: 4, height: 3)),
                            with: .color(.red), style: .init(antialiased: false))
                target.fill(Path(CGRect(x: 4, y: 4, width: 4, height: 3)),
                            with: .color(.blue), style: .init(antialiased: false))
            }
            if grouped { original.drawLayer(content: draw) }
            else { draw(&original) }
            let contents = source.moveContents()
            let root = try XCTUnwrap(contents.contents?.rootLayer)
            let originalBounds = root.boundingRect
            let sourceItem = try XCTUnwrap(root.firstItem)
            let sourceStyle = try XCTUnwrap(sourceItem.style)
            let builder = RBDisplayList.Builder()
            builder.setProfile(.init(rawValue: 2))
            let copied = root.copy(using: builder)
            let copiedItem = try XCTUnwrap(copied.firstItem)
            XCTAssertNil(copiedItem.style)
            XCTAssertTrue(sourceItem.style === sourceStyle)
            XCTAssertEqual(root.boundingRect, originalBounds)
            XCTAssertEqual(original.transform, .identity)
            let primitives: [RBDisplayList.Item]
            if grouped {
                let sourceLayer = try XCTUnwrap((sourceItem as? RBDisplayList.LayerItem)?.layer)
                let copiedLayer = try XCTUnwrap((copiedItem as? RBDisplayList.LayerItem)?.layer)
                XCTAssertFalse(sourceLayer === copiedLayer)
                XCTAssertEqual(copiedItem.state.transform, .identity)
                XCTAssertEqual(copiedLayer.boundingRect, CGRect(x: 4, y: 3.75, width: 8.75, height: 4.5))
                XCTAssertEqual(copiedItem.geometryBounds, copiedLayer.boundingRect)
                XCTAssertTrue(sourceLayer.items.allSatisfy { $0.state.transform == .identity })
                primitives = copiedLayer.items
            } else {
                primitives = copied.items
            }
            for primitive in primitives {
                XCTAssertNil(primitive.style)
                XCTAssertEqual(primitive.state.transform, affine)
                let typed = try XCTUnwrap(primitive as?
                    RBDisplayList.GenericItem<RBCoverage.Primitive, RBFill.Color>)
                XCTAssertEqual(typed.transform, affine)
            }
        }
    }

    func testIdentityProjectionUsesExactCompoundBeforeSkippingItemTransform() throws {
        let source = RBDisplayList(viewport: viewport)
        var original = context(source)
        original.concatenate(CGAffineTransform(a: 0.75, b: 0.125, c: -0.25, d: 1.25, tx: 3, ty: -2))
        original.addFilter(.projectionTransform(VUI.ProjectionTransform(.identity)))
        original.clip(to: Path(CGRect(x: 2, y: 2, width: 10, height: 10)),
                      style: .init(antialiased: false))
        original.fill(Path(CGRect(x: 3, y: 3, width: 4, height: 4)),
                      with: .color(.red), style: .init(antialiased: false))
        let contents = source.moveContents()
        let root = try XCTUnwrap(contents.contents?.rootLayer)
        let sourceItem = try XCTUnwrap(root.firstItem)
        let sourceClip = try XCTUnwrap(sourceItem.clip)
        let builder = RBDisplayList.Builder()
        builder.setProfile(.init(rawValue: 2))
        let copied = root.copy(using: builder)
        let copiedItem = try XCTUnwrap(copied.firstItem)
        XCTAssertNil(copiedItem.style)
        let copiedClip = try XCTUnwrap(copiedItem.clip)
        XCTAssertFalse(sourceClip === copiedClip)
        XCTAssertFalse(sourceClip.clip === copiedClip.clip)
        XCTAssertEqual(copiedClip.clip.flags & 4, 4)
        XCTAssertEqual(sourceClip.clip.flags & 4, 0)
        XCTAssertTrue(sourceItem.clip === sourceClip)
    }

    func testPreparedPerspectiveRetainsComposedEffectAndIndependentChildOwners() throws {
        let expected: [[[Float]]] = [
            [[1, 0, 0.025, 0, 1, -0.01, 0, 0, 1],
             [0.875, 0, 0.00937500037252903, 0, 1.125, 0.008750000037252903,
              1.25, -0.5, 1.0362499952316284]],
            [[1.1006451845169067, -0.0670967772603035, 0.03354838863015175,
              -0.0038709668442606926, 1.0025806427001953, -0.0012903222814202309,
              -0.309677392244339, 0.20645159482955933, 0.896774172782898],
             [0.9159678220748901, -0.06225806102156639, 0.010967742651700974,
              -0.020806457847356796, 1.098548412322998, 0.009193547070026398,
              1.381734013557434, -0.1573791652917862, 1.0217338800430298]]
        ]
        for transformed in [false, true] {
            for double in [false, true] {
                for grouped in [false, true] {
                    let source = RBDisplayList(viewport: viewport)
                    var original = context(source)
                    if transformed {
                        original.concatenate(CGAffineTransform(a: 0.75, b: 0.125,
                            c: -0.25, d: 1.25, tx: 3, ty: -2))
                    }
                    original.opacity = 0.5
                    var projection = VUI.ProjectionTransform()
                    projection.m13 = 0.025
                    projection.m23 = -0.01
                    original.addFilter(.projectionTransform(projection))
                    if double {
                        var second = VUI.ProjectionTransform(CGAffineTransform(
                            a: 0.875, b: 0, c: 0, d: 1.125, tx: 1.25, ty: -0.5))
                        second.m13 = -0.0125
                        second.m23 = 0.02
                        original.addFilter(.projectionTransform(second))
                    }
                    func fill(_ target: inout GraphicsContext) {
                        target.fill(Path(CGRect(x: 3, y: 3, width: 9, height: 7)),
                            with: .color(.red), style: .init(antialiased: false))
                    }
                    if grouped { original.drawLayer(content: fill) }
                    else { fill(&original) }
                    let recordedTransform = original.transform
                    let contents = source.moveContents()
                    let root = try XCTUnwrap(contents.contents?.rootLayer)
                    let sourceItem = try XCTUnwrap(root.firstItem)
                    let sourceStyle = try XCTUnwrap(sourceItem.style)
                    let builder = RBDisplayList.Builder()
                    builder.setProfile(.init(rawValue: 2))
                    let prepared = root.copy(using: builder)
                    let item = try XCTUnwrap(prepared.firstItem as? RBDisplayList.LayerItem)
                    let payload = try XCTUnwrap(item.effect.projection)
                    XCTAssertEqual(payload.value.values.map(\.bitPattern),
                        expected[transformed ? 1 : 0][double ? 1 : 0].map(\.bitPattern))
                    XCTAssertNil(item.style)
                    XCTAssertEqual(item.alpha, 0.5)
                    XCTAssertEqual(item.layer?.items.count, 1)
                    let child = try XCTUnwrap(item.layer?.firstItem)
                    XCTAssertNil(child.style)
                    XCTAssertEqual(child.alpha, 1)
                    XCTAssertEqual(child.state.opacity, 1)
                    XCTAssertEqual(child.blendMode, .normal)
                    XCTAssertTrue(sourceItem.style === sourceStyle)
                    if let group = sourceItem as? RBDisplayList.LayerItem {
                        XCTAssertNil(group.effect.projection)
                        XCTAssertFalse(group.layer === item.layer)
                    } else { XCTAssertFalse(child === sourceItem) }

                    let copied = try XCTUnwrap(item.copy(using: builder) as? RBDisplayList.LayerItem)
                    let copyPayload = try XCTUnwrap(copied.effect.projection)
                    XCTAssertFalse(copyPayload === payload)
                    XCTAssertFalse(copied.layer === item.layer)
                    copyPayload.value.m11 = -20
                    XCTAssertNotEqual(payload.value.m11, -20)
                    XCTAssertEqual(item.layer?.firstItem?.state.transform, recordedTransform)
                }
            }
        }
    }

    func testProjectionLayerWrappingKeepsChildClipAndTransfersOuterState() throws {
        let source = RBDisplayList(viewport: viewport)
        var original = context(source)
        original.opacity = 0.5
        original.clip(to: Path(CGRect(x: 4, y: 3, width: 13, height: 15)),
                      style: .init(antialiased: false))
        original.drawLayer { layer in
            layer.fill(Path(CGRect(x: 3, y: 3, width: 9, height: 7)), with: .color(.red))
        }
        let builder = RBDisplayList.Builder()
        let child = try XCTUnwrap(source.items.first?.copy(using: builder) as? RBDisplayList.LayerItem)
        let clip = try XCTUnwrap(child.clip)
        let wrapper = builder.ensureLayer(child, flags: 0x30a, scale: 0)
        XCTAssertFalse(wrapper === child)
        XCTAssertNil(wrapper.clip)
        XCTAssertTrue(wrapper.layer?.firstItem === child)
        XCTAssertTrue(child.clip === clip)
        XCTAssertEqual(wrapper.alpha, 0.5)
        XCTAssertEqual(child.alpha, 1)
        XCTAssertEqual(child.state.opacity, 1)
        XCTAssertTrue(builder.ensureLayer(wrapper, flags: 0x30a, scale: 0) === wrapper)
    }

    func testProjectionTransformCachesIndependentPayloadAndReleasesWithOwner() throws {
        let source = RBDisplayList.Layer.Effect(projection: RBProjectionMatrix(
            [1, 0, 0.025, 0, 1, -0.01, 0, 0, 1]))
        weak var result: MutableBox<RBProjectionMatrix>?
        do {
            let transform = RBDisplayList.CachedTransform(builder: RBDisplayList.Builder(), transform:
                CGAffineTransform(a: 0.75, b: 0.125, c: -0.25, d: 1.25, tx: 3, ty: -2))
            var first = source
            first.applyTransform(transform)
            var second = source
            second.applyTransform(transform)
            XCTAssertTrue(first.projection === second.projection)
            XCTAssertFalse(first.projection === source.projection)
            XCTAssertEqual(source.projection?.value.m11, 1)
            let expected: [Float] = [1.1006451845169067, -0.0670967772603035, 0.03354838863015175,
                -0.0038709668442606926, 1.0025806427001953, -0.0012903222814202309,
                -0.309677392244339, 0.20645159482955933, 0.896774172782898]
            XCTAssertEqual(first.projection?.value.values.map(\.bitPattern), expected.map(\.bitPattern))
            result = first.projection
            XCTAssertNotNil(result)
        }
        XCTAssertNil(result)
        XCTAssertNotNil(source.projection)
    }

    func testPreparedProjectionRerecordsReceivingBasisExactlyOnce() throws {
        let list = RBDisplayList(viewport: viewport)
        var source = context(list)
        var projection = VUI.ProjectionTransform()
        projection.m13 = 0.025
        projection.m23 = -0.01
        source.addFilter(.projectionTransform(projection))
        source.fill(Path(CGRect(x: 3, y: 3, width: 9, height: 7)), with: .color(.red))
        let builder = RBDisplayList.Builder()
        builder.setProfile(.init(rawValue: 2))
        let contents = list.moveContents()
        let prepared = try withExtendedLifetime(contents) {
            try XCTUnwrap(contents.rootLayer?.copy(using: builder))
        }
        let original = try XCTUnwrap(prepared.firstItem as? RBDisplayList.LayerItem)
        let moved = RBLayerExecutionView(layer: prepared, profile: builder.profile)
        let receiverList = RBDisplayList(viewport: viewport)
        var receiver = context(receiverList)
        let basis = CGAffineTransform(a: 0.75, b: 0.125, c: -0.25, d: 1.25, tx: 3, ty: -2)
        receiver.transform = basis
        moved.draw(in: receiver)
        let recorded = try XCTUnwrap(receiverList.items.first as? RBDisplayList.LayerItem)
        XCTAssertEqual(recorded.state.transform, .identity)
        XCTAssertEqual(recorded.layer?.firstItem?.state.transform, basis)
        let expected: [Float] = [1.1006451845169067, -0.0670967772603035, 0.03354838863015175,
            -0.0038709668442606926, 1.0025806427001953, -0.0012903222814202309,
            -0.309677392244339, 0.20645159482955933, 0.896774172782898]
        XCTAssertEqual(recorded.effect.projection?.value.values.map(\.bitPattern), expected.map(\.bitPattern))
        XCTAssertEqual(original.layer?.firstItem?.state.transform, .identity)
        XCTAssertFalse(recorded.effect.projection === original.effect.projection)
        XCTAssertNil(recorded.style)
    }
}
