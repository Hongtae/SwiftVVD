import Foundation
import XCTest
@testable import VUI

final class RBLayerExecutionOwnershipTests: XCTestCase {
    private final class RetirementCompletion {
        let completion: DispatchSemaphore
        init(_ completion: DispatchSemaphore) { self.completion = completion }
        deinit { completion.signal() }
    }
    private let viewport = CGRect(x: 0, y: 0, width: 64, height: 48)

    private func context(_ list: RBDisplayList) -> GraphicsContext {
        GraphicsContext(recording: list, environment: .init(),
            inputs: .init(sceneResources: SceneResources(), viewport: viewport,
                          contentScaleFactor: 1, resourceCommandQueue: nil))
    }

    private func fills(_ context: inout GraphicsContext) {
        context.fill(Path(CGRect(x: 5, y: 6, width: 8, height: 9)), with: .color(.red))
        context.fill(Path(CGRect(x: 9, y: 8, width: 8, height: 9)), with: .color(.blue))
    }

    func testChildRecordingAndCopiedGroupsDoNotCreateMovedContentsOwners() throws {
        for profile: UInt8 in [0, 2] {
            for groupOpacity in [false, true] {
                let list = RBDisplayList(viewport: viewport)
                list.builder.setProfile(.init(rawValue: profile))
                let context = context(list)
                var child = context.recordingLayerContext()
                if groupOpacity { child.opacity = 0.61 }
                child.drawLayer { inner in
                    if !groupOpacity { inner.opacity = 0.61 }
                    fills(&inner)
                }
                let execution = child.finishRecordingLayer()
                XCTAssertFalse((execution as AnyObject) is RBMovedDisplayListContents)
                let original = try XCTUnwrap(execution.rootLayer)
                let builder = RBDisplayList.Builder()
                builder.setProfile(.init(rawValue: profile))
                let first = original.copy(using: builder)
                let second = first.copy(using: builder)
                var children: [RBDisplayList.Layer] = []
                for root in [original, first, second] {
                    let layer: RBDisplayList.Layer
                    if profile == 0 || groupOpacity {
                        let item = try XCTUnwrap(root.singleItem as? RBDisplayList.LayerItem)
                        XCTAssertEqual(item.alpha, groupOpacity ? Float16(0.61) : 1)
                        guard case let .layer(contents, frame: nil) = item.contents else {
                            return XCTFail("Expected a retained child Layer")
                        }
                        XCTAssertFalse((contents as AnyObject) is RBMovedDisplayListContents)
                        XCTAssertEqual(contents.profile.rawValue, profile)
                        XCTAssertTrue(contents.rootLayer === item.layer)
                        layer = try XCTUnwrap(item.layer)
                    } else {
                        // Preparation transfers the unit-alpha group's children
                        // into its parent. Per-item opacity stays on each leaf.
                        layer = root
                    }
                    XCTAssertEqual(layer.items.count, 2)
                    XCTAssertTrue(layer.items.allSatisfy {
                        $0 is RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Color>
                    })
                    XCTAssertEqual(layer.items.map(\.alpha),
                        Array(repeating: groupOpacity ? Float16(1) : Float16(0.61), count: 2))
                    children.append(layer)
                }
                for (before, after) in zip(children, children.dropFirst()) {
                    XCTAssertFalse(before === after)
                    XCTAssertTrue(Set(before.items.map(ObjectIdentifier.init))
                        .isDisjoint(with: after.items.map(ObjectIdentifier.init)))
                }
                withExtendedLifetime((context, child, list, builder, execution)) {}
            }
        }
    }

    func testRetainedClipViewsDoNotAcquireContentsOwnersDuringRepeatedReceiving() throws {
        for inverse in [false, true] {
            let list = RBDisplayList(viewport: viewport)
            var context = context(list)
            context.clipToLayer(opacity: 0.61, options: inverse ? .inverse : []) { fills(&$0) }
            let original = try XCTUnwrap(context.storage.state.pointee.clip?.clip as? RBDisplayList.LayerClip)
            let receiver = RBDisplayList.Builder()
            receiver.setProfile(.init(rawValue: 2))
            let basis = CGAffineTransform(a: 0.875, b: 0.125, c: -0.125, d: 1, tx: 2.5, ty: -1.25)
            let first = try XCTUnwrap(original.registeredValueCopy(using: .init(builder: receiver, transform: basis),
                tail: nil, inverse: false) as? RBDisplayList.LayerClip)
            let second = try XCTUnwrap(first.registeredValueCopy(using: .init(builder: receiver),
                tail: nil, inverse: false) as? RBDisplayList.LayerClip)
            for clip in [original, first, second] {
                XCTAssertFalse((clip.contents as AnyObject) is RBMovedDisplayListContents)
                XCTAssertEqual(clip.contents.items.count, 2)
                XCTAssertEqual(clip.mode, inverse ? 1 : 0)
                XCTAssertEqual(clip.opacity, Float(0.61))
                XCTAssertEqual(clip.command.transform, .identity)
            }
            XCTAssertEqual(original.contents.items[0].state.transform, .identity)
            XCTAssertEqual(first.contents.items[0].state.transform, basis)
            XCTAssertEqual(second.contents.items[0].state.transform, basis)
            withExtendedLifetime((context, list, receiver)) {}
        }
    }

    func testEmbeddingMovedContentsPreservesTheExternalOwnerUntilItemRetirement() throws {
        let receiver = RBDisplayList(viewport: viewport)
        weak var owner: RBDisplayList.Contents?
        @inline(never)
        func embed() -> RBDisplayList.Item {
            let source = RBDisplayList(viewport: viewport)
            var drawing = context(source)
            drawing.addFilter(.blur(radius: 1))
            fills(&drawing)
            let moved = source.moveContents()
            owner = moved.contents
            return RBDisplayList.Item.make(recording: .init(
                state: .init(context(receiver)), contents: .layer(moved, frame: nil),
                geometryBounds: moved.boundingRect), using: receiver.builder.heap)
        }
        var item: RBDisplayList.Item? = embed()
        XCTAssertNotNil(owner)
        let copied = item!.copy(using: receiver.builder)
        withExtendedLifetime(item) { XCTAssertNotNil(owner) }
        item = nil
        XCTAssertNil(owner)
        XCTAssertEqual((copied as? RBDisplayList.LayerItem)?.layer?.items.count, 2)
        withExtendedLifetime((receiver, copied)) {}
    }

    func testRegisteredChildClipCannotRetainItsEnclosingOwner() throws {
        let completion = DispatchSemaphore(value: 0)
        weak var owner: RBDisplayList.Contents?
        weak var clip: RBDisplayList.LayerClip?
        weak var child: RBDisplayList.Layer?
        @inline(never)
        func retire() throws {
            let list = RBDisplayList(viewport: viewport)
            list.builder.heap.ownObject(RetirementCompletion(completion))
            var context = context(list)
            context.clipToLayer(opacity: 0.61) { fills(&$0) }
            context.drawLayer { group in
                group.addFilter(.blur(radius: 1))
                fills(&group)
            }
            let moved = list.moveContents()
            owner = moved.contents
            clip = try XCTUnwrap(moved.items.first?.clip?.clip as? RBDisplayList.LayerClip)
            child = clip?.contents.rootLayer
            withExtendedLifetime(moved) {
                XCTAssertNotNil(owner)
                XCTAssertNotNil(clip)
                XCTAssertNotNil(child)
            }
        }
        try retire()
        XCTAssertEqual(completion.wait(timeout: .now() + 5), .success)
        XCTAssertNil(owner)
        XCTAssertNil(clip)
        XCTAssertNil(child)
    }

    func testSizedCommandCopiesPreserveFrameAndUseTheReturnedOwner() throws {
        let list = RBDisplayList(viewport: viewport)
        let context = context(list)
        let frame = CGRect(x: 7, y: 9, width: 30, height: 24)
        context.drawLayer(in: frame) { child, _ in
            child.addFilter(.blur(radius: 1))
            fills(&child)
        }
        let source = list.moveContents()
        for replacement in [false, true] {
            let output: any RBDisplayListContents = replacement
                ? RBDisplayListTransform().copyApplyingToDisplayList(source)
                : RBDisplayListPredicate().copyFilteredDisplayList(source)
            let moved = try XCTUnwrap(output as? RBMovedDisplayListContents)
            let item = try XCTUnwrap(moved.singleItem)
            guard case let .layer(children, actualFrame) = item.contents,
                  case let .layer(original, _) = source.singleItem?.contents else {
                return XCTFail("Expected sized child command")
            }
            XCTAssertEqual(actualFrame, frame)
            XCTAssertEqual(item.geometryBounds, frame)
            XCTAssertEqual(children.boundingRect, original.boundingRect)
            XCTAssertEqual(children.profile, original.profile)
            XCTAssertFalse(children is RBMovedDisplayListContents)
            XCTAssertFalse(children.rootLayer === original.rootLayer)
            let style = try XCTUnwrap(children.singleItem?.style ?? children.items.first?.style)
            XCTAssertFalse(style === original.items.first?.style)
            let address = Unmanaged.passUnretained(style).toOpaque()
            let registered = try XCTUnwrap(moved.contents).heap.withUnsafeMutablePointerToHeader {
                var entry = $0.pointee.head
                while let current = entry {
                    if current.pointee.kind == .object && current.pointee.value == address { return true }
                    entry = current.pointee.next
                }
                return false
            }
            XCTAssertTrue(registered)
        }
        withExtendedLifetime((context, list, source)) {}
    }
}
