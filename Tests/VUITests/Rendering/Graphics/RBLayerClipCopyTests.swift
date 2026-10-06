import Foundation
import XCTest
@testable import VUI

final class RBLayerClipCopyTests: XCTestCase {
    func testNestedSingletonConvertsAfterPreparationWithoutConsumingItsSource() throws {
        let viewport = CGRect(x: 0, y: 0, width: 24, height: 24)
        let list = RBDisplayList(viewport: viewport)
        var context = GraphicsContext(recording: list, environment: .init(),
            inputs: .init(sceneResources: SceneResources(), viewport: viewport,
                          contentScaleFactor: 1, resourceCommandQueue: nil))
        context.clipToLayer(opacity: 0.6) { mask in
            mask.drawLayer { nested in
                nested.opacity = 0.75
                nested.fill(Path(CGRect(x: 4, y: 5, width: 8, height: 9)),
                            with: .color(.white.opacity(0.5)), style: .init(antialiased: false))
            }
        }
        let source = try XCTUnwrap(context.storage.state.pointee.clip?.clip as? RBDisplayList.LayerClip)
        let wrapper = try XCTUnwrap(source.contents.singleItem as? RBDisplayList.LayerItem)
        let layer = try XCTUnwrap(wrapper.layer)
        let child = try XCTUnwrap(layer.singleItem)
        for profile: UInt8 in [0, 2] {
            let receiver = RBDisplayList(viewport: viewport)
            receiver.builder.setProfile(.init(rawValue: profile))
            let basis = RBDisplayList.CachedTransform(builder: receiver.builder,
                transform: .init(translationX: 2, y: 3))
            let result = try XCTUnwrap(source.registeredCopy(using: basis, tail: nil, inverse: false))
            if profile == 0 {
                XCTAssertTrue(result.value is RBDisplayList.LayerClip)
            } else {
                let clip = try XCTUnwrap(result.value as? RBDisplayList.GenericClip<RBCoverage.Primitive>)
                XCTAssertEqual(clip.alpha, Float(0.6) * 0.5 * 0.75)
                XCTAssertEqual(clip.bounds.cgRect, CGRect(x: 6, y: 8, width: 8, height: 9))
            }
            XCTAssertNil(result.next)
            XCTAssertTrue(source.contents.singleItem === wrapper)
            XCTAssertTrue(wrapper.layer === layer)
            XCTAssertTrue(layer.singleItem === child)
        }
    }

    private final class RetirementCompletion {
        let completion: DispatchSemaphore

        init(_ completion: DispatchSemaphore) {
            self.completion = completion
        }

        deinit { completion.signal() }
    }

    func testConvertedLayerRetainsChildOrderAndHalfPrecisionAlpha() throws {
        let viewport = CGRect(x: 0, y: 0, width: 24, height: 24)
        let list = RBDisplayList(viewport: viewport)
        var context = GraphicsContext(recording: list, environment: .init(),
            inputs: .init(sceneResources: SceneResources(), viewport: viewport,
                          contentScaleFactor: 1, resourceCommandQueue: nil))
        context.clip(to: Path(ellipseIn: CGRect(x: 8, y: 2, width: 14, height: 14)),
                     style: .init(antialiased: false))
        context.opacity = 0.7
        context.fill(Path(CGRect(x: 6.25, y: 7.25, width: 10.25, height: 8.5)),
                     with: .color(Color(.sRGB, red: 1, green: 1, blue: 1, opacity: 0.6)),
                     style: .init(antialiased: false))
        let contents = list.moveContents()
        let source = RBDisplayList.ClipNode(clip: RBDisplayList.Clip.make(.init(
            transform: .identity, contents: .layer(contents, 0.3, []))), next: nil)
        let receiver = RBDisplayList(viewport: viewport)
        receiver.builder.setProfile(.init(rawValue: 2))
        let transform = RBDisplayList.CachedTransform(builder: receiver.builder)
        let result = try XCTUnwrap(transform.transformClip(source))
        let ellipse = try XCTUnwrap(result.clip as? RBDisplayList.GenericClip<RBCoverage.Primitive>)
        let rectangle = try XCTUnwrap(result.next?.clip as? RBDisplayList.GenericClip<RBCoverage.Primitive>)
        XCTAssertEqual(ellipse.coverage.kind, 5)
        XCTAssertEqual(ellipse.alpha, 1)
        XCTAssertEqual(ellipse.flags, 4)
        XCTAssertEqual(rectangle.coverage.kind, 2)
        XCTAssertEqual(rectangle.alpha, Float(0.12605567276477814))
        XCTAssertEqual(rectangle.flags, 0)
        XCTAssertNil(result.next?.next)
        XCTAssertEqual(result.bounds.cgRect, CGRect(x: 8, y: 7.25, width: 8.5, height: 8.5))
        XCTAssertTrue(transform.transformClip(source) === result)
        XCTAssertTrue(source.clip is RBDisplayList.LayerClip)
        XCTAssertEqual(contents.items.count, 1)
        XCTAssertEqual(contents.items[0].state.clip?.clip.flags, 0)
    }

    func testPrimitiveCopyKeepsTailAndUsesReceivingProfileAndScale() throws {
        let list = RBDisplayList(viewport: CGRect(x: 0, y: 0, width: 48, height: 48))
        let source = RBDisplayList.Clip.make(.init(
            transform: .init(translationX: 1.25, y: -0.75),
            contents: .path(Path(ellipseIn: CGRect(x: 8, y: 2, width: 14, height: 14)),
                            .init(antialiased: false), [])))
        let tail = RBDisplayList.ClipList(value: source, next: nil)
        for profile: UInt8 in [0, 1, 2] {
            list.builder.setProfile(.init(rawValue: profile))
            let transform = RBDisplayList.CachedTransform(builder: list.builder,
                transform: .init(scaleX: 2, y: 2))
            let copy = try XCTUnwrap(source.registeredCopy(using: transform, tail: tail, inverse: false))
            let clip = try XCTUnwrap(copy.value as? RBDisplayList.GenericClip<RBCoverage.Primitive>)
            XCTAssertTrue(copy.next === tail)
            XCTAssertFalse(copy.value === source)
            XCTAssertEqual(clip.flags, profile == 0 ? 0 : 4)
            XCTAssertEqual(clip.transform, .init(a: 2, b: 0, c: 0, d: 2, tx: 2.5, ty: -1.5))
            XCTAssertEqual(clip.bounds.cgRect, CGRect(x: 18.5, y: 2.5, width: 28, height: 28))
        }
        XCTAssertEqual(source.flags, 0)
        XCTAssertEqual(source.bounds.cgRect, CGRect(x: 9.25, y: 1.25, width: 14, height: 14))
    }

    func testProjectionClipBoundsUseFloatEndpointsBeforeIntegerROI() throws {
        let bounds = CGRect(x: CGFloat(Float(3.1)), y: CGFloat(Float(2.7)),
                            width: CGFloat(Float(9.3)), height: CGFloat(Float(7.2)))
        let contents = RBLayerExecutionView(taking: [], boundingRect: bounds, profile: .init(rawValue: 0))
        let effect = RBDisplayList.Layer.Effect(projection:
            RBProjectionMatrix([1, 0, 0.025, 0, 1, -0.01, 0, 0, 1]))
        let command = GraphicsContext.DrawingClip(transform: .identity,
            contents: .layer(contents, 1, []), effect: effect)
        let clip = RBDisplayList.LayerClip(contents: contents, effect: effect,
                                           opacity: 1, mode: 0, command: command)
        let actual = [clip.bounds.origin.x, clip.bounds.origin.y, clip.bounds.size.x, clip.bounds.size.y]
        XCTAssertEqual(actual.map(\.bitPattern), [1077730504, 1074179889, 1089026908, 1090532758])
        let roi = RBBounds(clip.bounds)
        XCTAssertEqual(roi.origin, SIMD2(2, 2))
        XCTAssertEqual(roi.size, SIMD2(9, 9))
    }

    private func projectedClip(inverse: Bool = false) throws -> (RBMovedDisplayListContents, RBDisplayList.LayerClip) {
        let contents = projectedRecording(inverse: inverse)
        let clip = try XCTUnwrap(contents.items.first?.clip?.clip as? RBDisplayList.LayerClip)
        return (contents, clip)
    }

    private func projectedRecording(inverse: Bool = false,
                                    completion: DispatchSemaphore? = nil) -> RBMovedDisplayListContents {
        let viewport = CGRect(x: 0, y: 0, width: 24, height: 24)
        let list = RBDisplayList(viewport: viewport)
        if let completion {
            // Install first so completion follows all subsequently registered
            // source Clip/Style cleanup in the actual recording Heap.
            list.builder.heap.ownObject(RetirementCompletion(completion))
        }
        var context = GraphicsContext(recording: list, environment: .init(),
            inputs: .init(sceneResources: SceneResources(), viewport: viewport,
                          contentScaleFactor: 1, resourceCommandQueue: nil))
        var projection = VUI.ProjectionTransform()
        projection.m13 = 0.025
        projection.m23 = -0.01
        context.clipToLayer(options: inverse ? .inverse : []) { mask in
            mask.addFilter(.projectionTransform(projection))
            mask.opacity = 0.5
            mask.drawLayer { group in
                group.fill(Path(CGRect(x: 3, y: 3, width: 9, height: 7)), with: .color(.red))
                group.fill(Path(CGRect(x: 6, y: 6, width: 9, height: 9)), with: .color(.blue))
            }
        }
        context.fill(Path(viewport), with: .color(.white))
        return list.moveContents()
    }

    func testPreparedProjectionClipOwnsLayerEffectAndGroupOpacity() throws {
        for inverse in [false, true] {
            let (owner, source) = try projectedClip(inverse: inverse)
            defer { withExtendedLifetime(owner) {} }
            let original = try XCTUnwrap(source.contents.singleItem as? RBDisplayList.LayerItem)
            let layer = try XCTUnwrap(original.layer)
            let builder = RBDisplayList.Builder()
            builder.setProfile(.init(rawValue: 2))
            let transform = RBDisplayList.CachedTransform(builder: builder)
            let output = try XCTUnwrap(source.registeredCopy(using: transform, tail: nil, inverse: false))
            let clip = try XCTUnwrap(output.value as? RBDisplayList.LayerClip)
            XCTAssertNil(output.next)
            XCTAssertEqual(clip.effect.projection?.value.values,
                           [1, 0, 0.025, 0, 1, -0.01, 0, 0, 1])
            XCTAssertEqual(clip.opacity, 0.5)
            XCTAssertEqual(clip.mode, inverse ? 1 : 0)
            XCTAssertEqual(clip.contents.items.count, 2)
            XCTAssertEqual(clip.contents.rootLayer?.flags, 2)
            XCTAssertFalse(clip.contents.rootLayer === layer)
            XCTAssertTrue(clip.command.effect.projection === clip.effect.projection)
            XCTAssertNil(source.effect.projection)
            XCTAssertNotNil(original.style)
            XCTAssertEqual(original.alpha, 0.5)
            XCTAssertEqual(layer.flags, 0)
            XCTAssertEqual(layer.items.count, 2)
        }
    }

    func testMakeProjectionClipMovesLayerAndRetainsEffectPayload() throws {
        let (owner, source) = try projectedClip()
        defer { withExtendedLifetime(owner) {} }
        let builder = RBDisplayList.Builder()
        builder.setProfile(.init(rawValue: 2))
        let prepared = try XCTUnwrap(source.contents.rootLayer?.copy(using: builder))
        let item = try XCTUnwrap(prepared.singleItem as? RBDisplayList.LayerItem)
        let layer = try XCTUnwrap(item.layer)
        let payload = try XCTUnwrap(item.effect.projection)
        let clip = try XCTUnwrap(item.registeredClip(using: builder, alpha: 0.3, mode: 0) as? RBDisplayList.LayerClip)
        XCTAssertNil(item.layer)
        guard case let .layer(contents, _) = item.contents else { return XCTFail("Expected moved layer view") }
        XCTAssertTrue(contents.isEmpty)
        XCTAssertTrue(clip.contents.rootLayer === layer)
        XCTAssertTrue(clip.effect.projection === payload)
        XCTAssertTrue(item.effect.projection === payload)
        XCTAssertEqual(clip.opacity, Float(0.3) * Float(Float16(0.5)))
        XCTAssertEqual(layer.flags, 2)
    }

    func testCopyOfPreparedClipTransformsOwnedInputAndEffectIndependently() throws {
        let (owner, source) = try projectedClip()
        defer { withExtendedLifetime(owner) {} }
        let builder = RBDisplayList.Builder()
        builder.setProfile(.init(rawValue: 2))
        let first = try XCTUnwrap(source.registeredValueCopy(using: .init(builder: builder), tail: nil, inverse: false)
            as? RBDisplayList.LayerClip)
        let basis = CGAffineTransform(a: 0.75, b: 0.125, c: -0.25, d: 1.25, tx: 3, ty: -2)
        let second = try XCTUnwrap(first.registeredValueCopy(using: .init(builder: builder, transform: basis),
            tail: nil, inverse: false) as? RBDisplayList.LayerClip)
        XCTAssertFalse(second.contents.rootLayer === first.contents.rootLayer)
        XCTAssertFalse(second.contents.items.first === first.contents.items.first)
        XCTAssertFalse(second.effect.projection === first.effect.projection)
        XCTAssertEqual(first.contents.items.first?.state.transform, .identity)
        XCTAssertEqual(second.contents.items.first?.state.transform, basis)
        let expected: [Float] = [1.1006451845169067, -0.0670967772603035, 0.03354838863015175,
            -0.0038709668442606926, 1.0025806427001953, -0.0012903222814202309,
            -0.309677392244339, 0.20645159482955933, 0.896774172782898]
        XCTAssertEqual(second.effect.projection?.value.values.map(\.bitPattern), expected.map(\.bitPattern))
        XCTAssertEqual(second.command.transform, .identity)
        XCTAssertTrue(second.command.effect.projection === second.effect.projection)
    }

    func testPreparedClipDoesNotRetainTheRecordedSource() throws {
        let completion = DispatchSemaphore(value: 0)
        weak var sourceLayer: RBDisplayList.Layer?
        weak var sourceChild: RBDisplayList.Item?
        @inline(never)
        func prepare() throws -> (RBDisplayList.Clip, RBDisplayList.Contents) {
            let contents = projectedRecording(completion: completion)
            let source = try XCTUnwrap(contents.items.first?.clip?.clip as? RBDisplayList.LayerClip)
            sourceLayer = source.contents.rootLayer
            sourceChild = source.contents.singleItem
            let builder = RBDisplayList.Builder()
            builder.setProfile(.init(rawValue: 2))
            let clip = try withExtendedLifetime(contents) {
                try XCTUnwrap(source.registeredValueCopy(using: .init(builder: builder), tail: nil, inverse: false))
            }
            return (clip, try XCTUnwrap(builder.moveContents()))
        }
        let (copy, receivingOwner) = try prepare()
        // The real recording owner retires its root and registered objects
        // before the final Heap sentinel. Child views own no separate Heap.
        withExtendedLifetime((copy, receivingOwner)) {
            XCTAssertEqual(completion.wait(timeout: .now() + 5), .success)
            XCTAssertNil(sourceLayer)
            XCTAssertNil(sourceChild)
            XCTAssertNotNil((copy as? RBDisplayList.LayerClip)?.effect.projection)
        }
    }

}
