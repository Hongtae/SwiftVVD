import Foundation
import XCTest
@testable import VUI

final class RBStrokeClipOwnershipTests: XCTestCase {
    private typealias StrokeItem = RBDisplayList.GenericItem<RBCoverage.Stroke<RBCoverage.StrokeablePath>, RBFill.Color>
    private typealias StrokeClip = RBDisplayList.GenericClip<RBCoverage.Stroke<RBCoverage.StrokeablePath>>
    private let viewport = CGRect(x: -64, y: -64, width: 128, height: 128)

    private final class RetirementSignal {
        let semaphore: DispatchSemaphore
        init(_ semaphore: DispatchSemaphore) { self.semaphore = semaphore }
        deinit { semaphore.signal() }
    }

    private final class ObservedStroke: RBDisplayList.GenericItem1<RBCoverage.Stroke<RBCoverage.StrokeablePath>, RBFill.Color> {
        var onDestroy: () -> Void = {}
        override func destroy() {
            onDestroy()
            super.destroy()
        }
    }

    private func curve() -> Path {
        var path = Path()
        path.move(to: CGPoint(x: 3, y: 4))
        path.addCurve(to: CGPoint(x: 21, y: 20), control1: CGPoint(x: 22, y: 1),
                      control2: CGPoint(x: 1, y: 23))
        return path
    }

    private func context(_ list: RBDisplayList) -> GraphicsContext {
        GraphicsContext(recording: list, environment: .init(), inputs: .init(
            sceneResources: SceneResources(), viewport: viewport,
            contentScaleFactor: 1, resourceCommandQueue: nil))
    }

    func testColorStrokePublishesCopiedCoverageBeforeConsumingTheItem() throws {
        for dashed in [false, true] {
            for mode: UInt8 in [0, 1] {
                let list = RBDisplayList(viewport: viewport)
                var drawing = context(list)
                drawing.opacity = 0.73
                drawing.stroke(curve(), with: .color(.red.opacity(0.6)), style: .init(
                    lineWidth: 3, dash: dashed ? [2, 3] : [], dashPhase: dashed ? 1 : 0))
                let contents = list.moveContents()
                let source = try XCTUnwrap(contents.singleItem as? StrokeItem)
                guard source.canMakeClip else { return XCTFail("Color Stroke requires its typed Clip producer") }
                let original = source.coverage
                let expectedAlpha = (Float(0.61) * Float(Float16(source.fill.value.components.w))) * Float(source.alpha)
                let receiver = RBDisplayList.Builder()
                receiver.setProfile(.init(rawValue: 2))
                let retired = DispatchSemaphore(value: 0)
                // Heap entries retire in reverse registration order. This
                // signal follows the Clip destructor, unlike a weak nil read.
                receiver.heap.ownResource(RetirementSignal(retired))
                let clip = try XCTUnwrap(source.registeredClip(using: receiver, alpha: 0.61, mode: mode) as? StrokeClip)
                XCTAssertNil(source.recording)
                XCTAssertNil(source.coverage.path.path.context)
                XCTAssertTrue(clip.coverage.path.path.context === original.path.path.context)
                XCTAssertEqual(clip.coverage.path.width, 3)
                XCTAssertEqual(Array(clip.coverage.path.dash), dashed ? [2, 3] : [])
                if dashed { XCTAssertNotEqual(clip.coverage.path.dash.baseAddress, original.path.dash.baseAddress) }
                XCTAssertEqual(clip.mode, mode)
                XCTAssertEqual(clip.alpha.bitPattern, expectedAlpha.bitPattern)
                XCTAssertEqual(clip.flags, 0)
                XCTAssertNil(clip.coverage.path.transform)
                guard case let .path(_, style, options) = clip.command.contents else {
                    return XCTFail("The retained executor must carry stroke coverage")
                }
                XCTAssertEqual(style.isAntialiased, clip.coverage.mode == 0)
                XCTAssertEqual(options.contains(.inverse), mode == 1)
                weak var heap = receiver.heap
                var received = receiver.moveContents()
                withExtendedLifetime(received) {}
                received = nil
                XCTAssertEqual(retired.wait(timeout: .now() + 5), .success)
                let deadline = Date().addingTimeInterval(5)
                while heap != nil && Date() < deadline { Thread.sleep(forTimeInterval: 0.001) }
                XCTAssertNil(heap)
                XCTAssertTrue(clip.isRetired)
                withExtendedLifetime(contents) {}
            }
        }
    }

    func testPublicLayerClipReceivesStrokeAndClonesItsHeapBuffers() throws {
        for scene in 0..<16 {
            let dashed = scene & 1 != 0
            let mode: UInt8 = scene & 2 == 0 ? 0 : 1
            let list = RBDisplayList(viewport: viewport)
            var drawing = context(list)
            drawing.clipToLayer(options: mode == 1 ? .inverse : []) { child in
                child.opacity = 0.73
                child.drawLayer { nested in
                    nested.stroke(curve(), with: .color(.red.opacity(0.6)), style: .init(
                        lineWidth: 3, dash: dashed ? [2, 3] : [], dashPhase: dashed ? 1 : 0))
                }
            }
            drawing.fill(Path(viewport), with: .color(.green))
            let source = list.moveContents()
            let sourceClip = try XCTUnwrap(source.singleItem?.clip?.clip as? RBDisplayList.LayerClip)
            let first = RBDisplayList.Builder()
            first.setProfile(.init(rawValue: 2))
            let receiving = RBDisplayList.CachedTransform(builder: first)
            let clip = try XCTUnwrap(sourceClip.registeredValueCopy(using: receiving, tail: nil, inverse: false) as? StrokeClip)
            XCTAssertEqual(clip.mode, mode)
            XCTAssertEqual(clip.flags, 0)
            XCTAssertEqual(clip.alpha.bitPattern, 1054886232)
            let second = RBDisplayList.Builder()
            second.setProfile(.init(rawValue: scene & 8 == 0 ? 0 : 2))
            let matrix = scene & 4 == 0 ? CGAffineTransform.identity :
                CGAffineTransform(a: 0.875, b: 0.125, c: -0.125, d: 1, tx: 2.5, ty: -1.25)
            let secondTransform = RBDisplayList.CachedTransform(builder: second, transform: matrix)
            let copy = try XCTUnwrap(clip.registeredValueCopy(using: secondTransform, tail: nil, inverse: false) as? StrokeClip)
            XCTAssertEqual(copy.transform, clip.transform.concatenating(matrix))
            XCTAssertEqual(copy.coverage.cachedBounds, clip.coverage.cachedBounds)
            XCTAssertEqual(copy.alpha.bitPattern, clip.alpha.bitPattern)
            XCTAssertEqual(copy.flags & 4, scene & 8 == 0 ? 0 : 4)
            XCTAssertTrue(copy.coverage.path.path.context === clip.coverage.path.path.context)
            if dashed { XCTAssertNotEqual(copy.coverage.path.dash.baseAddress, clip.coverage.path.dash.baseAddress) }
            withExtendedLifetime((source, first, receiving, second, secondTransform)) {}
        }
    }

    func testStrokeClipPublicationPrecedesSourceDestruction() throws {
        let list = RBDisplayList(viewport: viewport)
        var drawing = context(list)
        drawing.stroke(curve(), with: .color(.red.opacity(0.6)), style: .init(
            lineWidth: 3, dash: [2, 3], dashPhase: 1))
        let contents = list.moveContents()
        let source = try XCTUnwrap(contents.singleItem as? StrokeItem)
        let observed = ObservedStroke(coverage: source.coverage, fill: source.fill,
                                      transform: source.transform, clip: source.clip)
        observed.recording = source.recording
        let receiver = RBDisplayList.Builder()
        var output = RBVector<4, RBDisplayList.Clip>()
        defer { for index in 0..<output.count { output[index].release() } }
        var calls = 0
        withUnsafeMutablePointer(to: &output) { pointer in
            observed.onDestroy = {
                calls += 1
                XCTAssertEqual(pointer.pointee.count, 1)
                XCTAssertNotNil(observed.recording)
                XCTAssertNotNil((pointer.pointee[0] as? StrokeClip)?.coverage.path.path.context)
            }
            observed.makeClip(using: receiver, alpha: 1, mode: 0, into: &pointer.pointee)
            observed.onDestroy = {}
        }
        XCTAssertEqual(calls, 1)
        XCTAssertNil(observed.recording)
        XCTAssertNil(observed.coverage.path.path.context)
        withExtendedLifetime((contents, receiver)) {}
    }
}
