import Foundation
import XCTest
@testable import VUI

final class RBLayerClipTransferTests: XCTestCase {
    private typealias PrimitiveClip = RBDisplayList.GenericClip<RBCoverage.Primitive>
    private typealias ClipVector = RBVector<4, RBDisplayList.Clip>
    private let viewport = CGRect(x: -2, y: -2, width: 32, height: 32)

    private final class ObservedColor: RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Color> {
        var onDestroy: () -> Void = {}
        override func destroy() {
            onDestroy()
            super.destroy()
        }
    }

    private func context(_ list: RBDisplayList) -> GraphicsContext {
        GraphicsContext(recording: list, environment: .init(), inputs: .init(
            sceneResources: SceneResources(), viewport: viewport,
            contentScaleFactor: 1, resourceCommandQueue: nil))
    }

    private func source(clips count: Int, gradient: Bool) throws -> RBMovedDisplayListContents {
        let list = RBDisplayList(viewport: viewport)
        var drawing = context(list)
        drawing.opacity = 0.73
        for index in 0..<count {
            let i = CGFloat(index)
            drawing.clip(to: Path(ellipseIn: CGRect(x: 3 + i * 0.25, y: 4 + i * 0.125,
                                                   width: 14 - i * 0.125, height: 12 - i * 0.125)))
        }
        let shading: GraphicsContext.Shading = gradient ? .linearGradient(Gradient(stops: [
            .init(color: .red.opacity(0.25), location: 0),
            .init(color: .blue.opacity(0.75), location: 1)]),
            startPoint: CGPoint(x: 1, y: 1), endPoint: CGPoint(x: 25, y: 25)) :
            .color(.sRGB, red: 1, green: 0.2, blue: 0.3, opacity: 0.6)
        drawing.fill(Path(ellipseIn: CGRect(x: 1.25, y: 2.5, width: 24, height: 24)), with: shading)
        return list.moveContents()
    }

    func testChildPublishesBeforeTheLayerClearsItsHead() throws {
        let source = try source(clips: 4, gradient: false)
        let original = try XCTUnwrap(source.singleItem as?
            RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Color>)
        let receiver = RBDisplayList.Builder()
        receiver.setProfile(.init(rawValue: 2))
        let child = ObservedColor(coverage: original.coverage, fill: original.fill,
                                  transform: original.transform, clip: original.clip)
        child.recording = original.recording
        child.alpha = original.alpha
        let layer = RBDisplayList.Layer(taking: [child], flags: 0x100)
        let wrapper = RBDisplayList.LayerItem(layer: layer, profile: receiver.profile)
        var output = ClipVector()
        defer { for index in 0..<output.count { output[index].release() } }
        var calls = 0
        withUnsafeMutablePointer(to: &output) { pointer in
            child.onDestroy = {
                calls += 1
                XCTAssertTrue(layer.singleItem === child)
                XCTAssertEqual(pointer.pointee.count, 5)
                XCTAssertNotNil(child.recording)
            }
            wrapper.makeClip(using: receiver, alpha: 1, mode: 0, into: &pointer.pointee)
            child.onDestroy = {}
        }
        XCTAssertEqual(calls, 1)
        XCTAssertNil(child.recording)
        XCTAssertNil(layer.firstItem)
        XCTAssertTrue(wrapper.layer === layer)
        wrapper.destroy()
        XCTAssertNil(wrapper.layer)
        withExtendedLifetime((source, receiver)) {}
    }

    func testCopiedSingletonTransfersAllClipsAndPreservesFallbackOwners() throws {
        for scenario in 0..<192 {
            let count = [0, 1, 3, 4, 5, 9][scenario % 6]
            let mode = UInt8(scenario / 6 % 2)
            let alpha: Float = scenario / 12 % 2 == 0 ? 1 : 0.61
            let profile: UInt8 = scenario / 24 % 2 == 0 ? 2 : 0
            let gradient = scenario / 48 % 2 != 0
            let wrapperAlpha: Float16 = scenario / 96 == 0 ? 1 : 0.47
            let transfers = profile != 0 && (count == 0 || (alpha == 1 && mode == 0))
            let source = try source(clips: count, gradient: gradient)
            let original = try XCTUnwrap(source.rootLayer)
            let originalItem = try XCTUnwrap(original.singleItem)
            let receiver = RBDisplayList.Builder()
            receiver.setProfile(.init(rawValue: profile))
            let layer = original.copy(using: receiver)
            let child = try XCTUnwrap(layer.singleItem)
            let wrapper = RBDisplayList.LayerItem(layer: layer, profile: receiver.profile)
            wrapper.alpha = wrapperAlpha
            let childClips = clipValues(child.clip)
            XCTAssertEqual(childClips.count, count)
            XCTAssertFalse(child === originalItem)
            var output = ClipVector()
            defer {
                for index in 0..<output.count where !output[index].isRetired { output[index].release() }
            }
            wrapper.makeClip(using: receiver, alpha: alpha, mode: mode, into: &output)
            XCTAssertEqual(output.count, transfers ? count + 1 : 1, "scenario \(scenario)")
            if transfers {
                XCTAssertTrue(wrapper.layer === layer)
                XCTAssertNil(layer.firstItem)
                for index in 0..<count {
                    let value = try XCTUnwrap(output[index] as? PrimitiveClip)
                    let sourceClip = try XCTUnwrap(childClips[index] as? PrimitiveClip)
                    XCTAssertFalse(value === sourceClip)
                    XCTAssertEqual(value.coverage.rect, sourceClip.coverage.rect)
                    XCTAssertEqual(value.coverage.kind, sourceClip.coverage.kind)
                    XCTAssertEqual(value.transform, .identity)
                    XCTAssertEqual(value.alpha, 1)
                    XCTAssertEqual(value.mode, 0)
                    XCTAssertEqual(value.flags, 4)
                }
                if gradient {
                    let value = try XCTUnwrap(output[count] as? RBDisplayList.ItemClip)
                    XCTAssertTrue(value.item === child)
                    XCTAssertNotNil(child.recording)
                    XCTAssertEqual(child.alpha, Float16(alpha * Float(Float16(0.73))))
                    XCTAssertEqual(value.mode, mode)
                } else {
                    let value = try XCTUnwrap(output[count] as? PrimitiveClip)
                    XCTAssertEqual(value.alpha.bitPattern,
                                   alpha == 1 ? 1_054_886_232 : 1_049_153_684)
                    XCTAssertEqual(value.mode, mode)
                    XCTAssertNil(child.recording)
                }
            } else {
                let value = try XCTUnwrap(output[0] as? RBDisplayList.LayerClip)
                XCTAssertNil(wrapper.layer)
                XCTAssertTrue(value.contents.rootLayer === layer)
                XCTAssertEqual(value.opacity, alpha * Float(wrapperAlpha))
                XCTAssertEqual(value.mode, mode)
            }
            wrapper.destroy()
            XCTAssertNil(wrapper.layer)
            if transfers && gradient {
                XCTAssertNotNil(child.recording)
                XCTAssertTrue((output[count] as? RBDisplayList.ItemClip)?.item === child)
            }
            XCTAssertTrue(original.singleItem === originalItem)
            XCTAssertEqual(originalItem.alpha, Float16(0.73))
            XCTAssertEqual(clipValues(originalItem.clip).count, count)
            XCTAssertNotNil(originalItem.recording)
            for index in 0..<output.count { output[index].release() }
            XCTAssertNil(child.recording)
            withExtendedLifetime((source, receiver)) {}
        }
    }

    func testActualLayerCallerPreservesTailAndOutlivesTemporaryListCache() throws {
        for count in [1, 5, 9] {
            let source = try source(clips: count, gradient: true)
            let receiver = RBDisplayList.Builder()
            receiver.setProfile(.init(rawValue: 2))
            let layer = try XCTUnwrap(source.rootLayer).copy(using: receiver)
            let child = try XCTUnwrap(layer.singleItem)
            let wrapper = RBDisplayList.LayerItem(layer: layer, profile: receiver.profile)
            var coverage = RBCoverage.Primitive()
            coverage.kind = 2
            coverage.rect = RBRect(CGRect(x: -1, y: -1, width: 1, height: 1))
            let tail = PrimitiveClip(heap: receiver.heap, coverage: coverage, transform: .identity,
                alpha: 1, mode: 0, command: .init(transform: .identity,
                    contents: .path(Path(coverage.rect.cgRect), .init(), [])))
            var returned: [RBDisplayList.Clip] = []
            defer { for clip in returned where !clip.isRetired { clip.release() } }
            weak var listHeap: RBHeap.Storage?
            do {
                let cache = RBDisplayList.CachedTransform(builder: receiver)
                listHeap = cache.heap
                let end = cache.makeClipList(value: tail, next: nil)
                var node = cache.makeClipList(from: wrapper, alpha: 1, mode: 0, next: end)
                while let current = node {
                    returned.append(current.value)
                    node = current.next
                }
                XCTAssertEqual(returned.count, count + 2)
                XCTAssertTrue(returned.last === tail)
                XCTAssertTrue((returned.first as? RBDisplayList.ItemClip)?.item === child)
                let originalClips = clipValues(child.clip)
                for index in 0..<count {
                    let value = try XCTUnwrap(returned[index + 1] as? PrimitiveClip)
                    let original = try XCTUnwrap(originalClips[count - index - 1] as? PrimitiveClip)
                    XCTAssertEqual(value.coverage.rect, original.coverage.rect)
                }
            }
            XCTAssertNil(listHeap)
            wrapper.destroy()
            XCTAssertNil(layer.firstItem)
            XCTAssertNotNil(child.recording)
            let value = try XCTUnwrap(returned.first as? RBDisplayList.ItemClip)
            XCTAssertTrue(value.item === child)
            receiver.heap.ownObject(value)
            // Leave registered payload retirement with the receiving Heap;
            // release only the other unregistered results explicitly.
            returned.removeFirst()
            for clip in returned { clip.release() }
            withExtendedLifetime((source, receiver)) {}
        }
    }

    private func clipValues(_ head: RBDisplayList.ClipNode?) -> [RBDisplayList.Clip] {
        var result: [RBDisplayList.Clip] = []
        var node = head
        while let value = node {
            result.append(value.clip)
            node = value.next
        }
        return result
    }
}
