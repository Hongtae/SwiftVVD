import Foundation
import XCTest
@testable import VUI

final class RBGradientClipReceivingTests: XCTestCase {
    private typealias GradientItem = RBDisplayList.GenericItem<RBCoverage.Primitive, RBFill.Gradient>
    private let viewport = CGRect(x: 0, y: 0, width: 32, height: 32)
    private let basis = CGAffineTransform(a: 0.875, b: 0.125, c: -0.125, d: 1, tx: 2.5, ty: -1.25)

    private final class RetirementCompletion {
        let signal: DispatchSemaphore
        init(_ signal: DispatchSemaphore) { self.signal = signal }
        deinit { signal.signal() }
    }

    private func context(_ list: RBDisplayList) -> GraphicsContext {
        GraphicsContext(recording: list, environment: .init(),
            inputs: .init(sceneResources: SceneResources(), viewport: viewport,
                          contentScaleFactor: 1, resourceCommandQueue: nil))
    }

    private func shading(_ kind: Int, alpha: [Double]) -> GraphicsContext.Shading {
        let gradient = Gradient(colors: [
            Color(.sRGB, red: 1, green: 0.2, blue: 0.3, opacity: alpha[0]),
            Color(.sRGB, red: 0.1, green: 0.4, blue: 1, opacity: alpha[1])
        ])
        switch kind {
        case 0: return .linearGradient(gradient, startPoint: CGPoint(x: 3, y: 4), endPoint: CGPoint(x: 14, y: 13))
        case 1: return .radialGradient(gradient, center: CGPoint(x: 7, y: 8), startRadius: 1.25, endRadius: 9.5)
        default: return .conicGradient(gradient, center: CGPoint(x: 7, y: 8), angle: .radians(0.375))
        }
    }

    private func item(_ clip: RBDisplayList.Clip) -> GradientItem? {
        if let clip = clip as? RBDisplayList.LayerClip { return clip.contents.singleItem as? GradientItem }
        return (clip as? RBDisplayList.ItemClip)?.item as? GradientItem
    }

    private func owns(_ stops: UnsafeMutableBufferPointer<RBFill.Gradient.Stop>,
                      heap: RBHeap.Storage, file: StaticString = #filePath, line: UInt = #line) {
        let address = UInt(bitPattern: stops.baseAddress!)
        let size = UInt(stops.count * MemoryLayout<RBFill.Gradient.Stop>.stride)
        let resident = heap.withUnsafeMutablePointers { header, inline in
            let start = UInt(bitPattern: inline)
            if address >= start && address + size <= start + UInt(heap.capacity) { return true }
            var entry = header.pointee.head
            while let current = entry {
                let value = current.pointee
                let start = UInt(bitPattern: value.value)
                if value.kind == .allocation, address >= start, address + size <= start + 4096 { return true }
                entry = value.next
            }
            return false
        }
        XCTAssertTrue(resident, file: file, line: line)
    }

    func testRegisteredCopiesRetireAtTheirOwnHeapWithWrappersStillAlive() throws {
        for profile: UInt8 in [0, 1, 2] {
            for alpha in [[0.6, 0.2], [0.6, 0.6]] {
                let source = RBDisplayList(viewport: viewport)
                let receiver = RBDisplayList.Builder()
                receiver.setProfile(.init(rawValue: profile))
                let sourceDone = DispatchSemaphore(value: 0)
                let receiverDone = DispatchSemaphore(value: 0)
                source.builder.heap.ownObject(RetirementCompletion(sourceDone))
                receiver.heap.ownObject(RetirementCompletion(receiverDone))
                weak var sourceHeap = source.builder.heap
                weak var receiverHeap = receiver.heap
                var drawing = context(source)
                drawing.clipToLayer(opacity: 0.61) { child in
                    child.fill(Path(CGRect(x: 3, y: 4, width: 11, height: 9)),
                               with: shading(0, alpha: alpha))
                }
                let sourceNode = try XCTUnwrap(drawing.storage.state.pointee.clip)
                let cache = RBDisplayList.CachedTransform(builder: receiver)
                let copied = try XCTUnwrap(cache.transformClip(sourceNode, includeOuter: false)?.clip)
                let copiedLayer = (copied as? RBDisplayList.LayerClip)?.contents.rootLayer
                let sourceLayer = (sourceNode.clip as? RBDisplayList.LayerClip)?.contents.rootLayer
                var sourceContents: RBMovedDisplayListContents? = source.moveContents()
                withExtendedLifetime(sourceContents) {}
                sourceContents = nil
                XCTAssertEqual(sourceDone.wait(timeout: .now() + 5), .success)
                XCTAssertNil(sourceHeap)
                XCTAssertTrue(sourceLayer?.isEmpty == true)
                XCTAssertFalse(copied.bounds.isEmpty)
                if let input = item(copied) {
                    XCTAssertEqual(input.fill.stopStorage.count, 2)
                }
                var receivedContents = receiver.moveContents()
                withExtendedLifetime(receivedContents) {}
                receivedContents = nil
                XCTAssertEqual(receiverDone.wait(timeout: .now() + 5), .success)
                XCTAssertNil(receiverHeap)
                if let copied = copied as? RBDisplayList.LayerClip {
                    XCTAssertTrue(copied.isRetired)
                    XCTAssertTrue(copiedLayer?.isEmpty == true)
                } else if let copied = copied as? RBDisplayList.ItemClip {
                    XCTAssertNil(copied.item)
                } else {
                    XCTAssertTrue(copied is RBDisplayList.GenericClip<RBCoverage.Primitive>)
                }
                // The surviving cache, commands and States identify wrappers;
                // none may extend either arena or consume retired payloads.
                withExtendedLifetime((sourceNode, copied, cache, drawing, source, receiver)) {}
            }
        }
    }

    func testGradientClipCopiesOwnStopsAndPreserveAlphaAcrossReceivers() throws {
        for scenario in 0..<576 {
            let profile = UInt8(scenario / 8 % 3)
            let secondProfile: UInt8 = scenario % 192 >= 96 ? 0 : profile
            let inverse = scenario & 2 != 0
            let antialiased = scenario & 4 != 0
            let transform = scenario & 1 != 0 ? basis : .identity
            let alpha = [[0.6, 0.2], [0.6, 0.6], [0, 0], [1, 1]][scenario % 96 / 24]
            let receiver = RBDisplayList.Builder()
            receiver.setProfile(.init(rawValue: profile))
            let completion = DispatchSemaphore(value: 0)
            weak var sourceHeap: RBHeap.Storage?
            weak var sourceLayer: RBDisplayList.Layer?
            @inline(never)
            func prepare() throws -> RBDisplayList.Clip {
                let list = RBDisplayList(viewport: viewport)
                var drawing = context(list)
                drawing.clipToLayer(opacity: 0.61, options: inverse ? .inverse : []) { child in
                    child.opacity = 0.73
                    child.fill(Path(CGRect(x: 3.25, y: 4.5, width: 10.5, height: 8.25)),
                               with: shading(scenario / 192, alpha: alpha),
                               style: .init(antialiased: antialiased))
                }
                let clip = try XCTUnwrap(drawing.storage.state.pointee.clip?.clip as? RBDisplayList.LayerClip)
                let heap = list.builder.heap
                heap.ownObject(RetirementCompletion(completion))
                sourceHeap = heap
                sourceLayer = clip.contents.rootLayer
                let input = try XCTUnwrap(item(clip), "scenario \(scenario)")
                owns(input.fill.stopStorage, heap: heap)
                XCTAssertEqual(input.fill.stopStorage.map(\.metadata), [0, 0])
                XCTAssertEqual(input.alpha, Float16(0.73))
                let received = try XCTUnwrap(clip.registeredValueCopy(using: .init(builder: receiver, transform: transform),
                                                     tail: nil, inverse: false))
                if let copy = item(received) {
                    XCTAssertFalse(copy === input)
                    XCTAssertNotEqual(copy.fill.stopStorage.baseAddress, input.fill.stopStorage.baseAddress)
                    owns(copy.fill.stopStorage, heap: receiver.heap)
                }
                return received
            }
            let first = try prepare()
            XCTAssertEqual(completion.wait(timeout: .now() + 5), .success)
            // This marker is a Heap entry. Earlier entries can still be
            // releasing their wrappers after its deinit signals the waiter.
            for _ in 0..<100 where sourceHeap != nil || sourceLayer != nil {
                Thread.sleep(forTimeInterval: 0.001)
            }
            XCTAssertNil(sourceHeap)
            XCTAssertNil(sourceLayer)
            weak var secondHeap: RBHeap.Storage?
            @inline(never)
            func checkSecond() throws {
                let target = RBDisplayList.Builder()
                target.setProfile(.init(rawValue: secondProfile))
                secondHeap = target.heap
                let second = try XCTUnwrap(first.registeredValueCopy(using: .init(builder: target, transform: transform),
                                                     tail: nil, inverse: false))
                for (clip, expected, receivedProfile, isSecond) in [
                    (first, transform, profile, false),
                    (second, transform.concatenating(transform), secondProfile, true)
                ] {
                    XCTAssertEqual(clip.mode, inverse ? 1 : 0)
                    if profile == 0 || alpha[0] != alpha[1] {
                        let value = try XCTUnwrap(item(clip))
                        XCTAssertEqual(value.transform, expected)
                        XCTAssertEqual(value.state.transform, expected)
                        XCTAssertEqual(value.fill.stopStorage.map(\.color), [
                            SIMD4<Float16>(1, 0.2, 0.3, Float16(alpha[0])),
                            SIMD4<Float16>(0.1, 0.4, 1, Float16(alpha[1]))
                        ])
                        XCTAssertEqual(value.fill.stopStorage.map(\.location), [0, 1])
                        XCTAssertNil(value.fill.transform)
                        if profile == 0 {
                            let layer = try XCTUnwrap(clip as? RBDisplayList.LayerClip)
                            XCTAssertEqual(layer.opacity, Float(0.61))
                            XCTAssertEqual(layer.contents.profile.rawValue, receivedProfile)
                            XCTAssertEqual(value.alpha.bitPattern, 14807)
                        } else {
                            XCTAssertTrue(clip is RBDisplayList.ItemClip)
                            XCTAssertEqual(value.alpha.bitPattern, 14112)
                            XCTAssertEqual(value.state.opacity, Double(Float16(bitPattern: 14112)))
                            XCTAssertEqual(clip.flags, 0)
                        }
                    } else {
                        let primitive = try XCTUnwrap(clip as? RBDisplayList.GenericClip<RBCoverage.Primitive>)
                        XCTAssertEqual(primitive.transform, expected)
                        XCTAssertEqual(primitive.alpha, (Float(0.61) * Float(Float16(alpha[0]))) * Float(Float16(0.73)))
                        XCTAssertEqual(primitive.flags, isSecond && receivedProfile != 0 ? 4 : 0)
                        XCTAssertEqual(primitive.coverage.mode, antialiased ? 0 : 1)
                        XCTAssertEqual(primitive.contains(RBRect(viewport)), inverse && alpha[0] == 0)
                    }
                }
                if let a = item(first), let b = item(second) {
                    XCTAssertNotEqual(a.fill.stopStorage.baseAddress, b.fill.stopStorage.baseAddress)
                    owns(b.fill.stopStorage, heap: target.heap)
                }
                withExtendedLifetime((target, second)) {}
            }
            try checkSecond()
            // Heap retirement may run on the Contents cleanup worker.
            for _ in 0..<100 where secondHeap != nil { Thread.sleep(forTimeInterval: 0.001) }
            XCTAssertNil(secondHeap)
            if let value = item(first) { XCTAssertEqual(value.fill.stopStorage.count, 2) }
            withExtendedLifetime((receiver, first)) {}
        }
    }

    func testTransparentInverseGradientIsElidedOnlyAfterReceiving() throws {
        for kind in 0..<3 {
            for antialiased in [false, true] {
                for profile: UInt8 in [1, 2] {
                    let source = RBDisplayList(viewport: viewport)
                    var drawing = context(source)
                    drawing.clipToLayer(opacity: 0.61, options: .inverse) { child in
                        child.opacity = 0.73
                        child.fill(Path(CGRect(x: 3.25, y: 4.5, width: 10.5, height: 8.25)),
                                   with: shading(kind, alpha: [0, 0]), style: .init(antialiased: antialiased))
                    }
                    XCTAssertTrue(drawing.storage.state.pointee.clip?.clip is RBDisplayList.LayerClip)
                    drawing.fill(Path(CGRect(x: 1, y: 2, width: 20, height: 18)), with: .color(.red))
                    drawing.fill(Path(CGRect(x: 4, y: 5, width: 15, height: 12)), with: .color(.blue))
                    let contents = source.moveContents()
                    let target = RBDisplayList(viewport: viewport)
                    target.builder.setProfile(.init(rawValue: profile))
                    let receiver = context(target)
                    contents.draw(in: receiver)
                    XCTAssertEqual(target.items.count, 2)
                    XCTAssertTrue(target.items.allSatisfy { $0.clip == nil })
                    withExtendedLifetime((source, drawing, target, receiver, contents)) {}
                }
            }
        }
    }

    // The full Layer shape still uses the command executor. Its copied paint
    // must reside in the receiver even when singleton reduction is unavailable.
    func testMixedGradientLayerOwnsStopsAfterSourceRetirement() throws {
        for profile: UInt8 in [0, 1, 2] {
            for inverse in [false, true] {
                let receiver = RBDisplayList.Builder()
                receiver.setProfile(.init(rawValue: profile))
                let completion = DispatchSemaphore(value: 0)
                weak var sourceHeap: RBHeap.Storage?
                @inline(never)
                func prepare() throws -> RBDisplayList.LayerClip {
                    let list = RBDisplayList(viewport: viewport)
                    list.builder.heap.ownObject(RetirementCompletion(completion))
                    sourceHeap = list.builder.heap
                    var drawing = context(list)
                    drawing.clipToLayer(opacity: 0.61, options: inverse ? .inverse : []) { child in
                        child.fill(Path(CGRect(x: 3.25, y: 4.5, width: 10.5, height: 8.25)),
                                   with: shading(0, alpha: [0.6, 0.2]))
                        child.fill(Path(CGRect(x: 20, y: 1, width: 3, height: 8)), with: .color(.red))
                    }
                    let clip = try XCTUnwrap(drawing.storage.state.pointee.clip?.clip as? RBDisplayList.LayerClip)
                    let input = try XCTUnwrap(clip.contents.items.first as? GradientItem)
                    let result = try XCTUnwrap(clip.registeredValueCopy(using: .init(builder: receiver, transform: basis),
                        tail: nil, inverse: false) as? RBDisplayList.LayerClip)
                    let copied = try XCTUnwrap(result.contents.items.first as? GradientItem)
                    XCTAssertNotEqual(copied.fill.stopStorage.baseAddress, input.fill.stopStorage.baseAddress)
                    owns(copied.fill.stopStorage, heap: receiver.heap)
                    return result
                }
                let first = try prepare()
                XCTAssertEqual(completion.wait(timeout: .now() + 5), .success)
                XCTAssertNil(sourceHeap)
                let secondReceiver = RBDisplayList.Builder()
                let second = try XCTUnwrap(first.registeredValueCopy(using: .init(builder: secondReceiver, transform: basis),
                    tail: nil, inverse: false) as? RBDisplayList.LayerClip)
                let value = try XCTUnwrap(second.contents.items.first as? GradientItem)
                XCTAssertEqual(value.fill.stopStorage.map { $0.color.w }, [Float16(0.6), Float16(0.2)])
                XCTAssertEqual(value.transform, basis.concatenating(basis))
                XCTAssertEqual(second.contents.items.count, 2)
                owns(value.fill.stopStorage, heap: secondReceiver.heap)
                withExtendedLifetime((receiver, first, secondReceiver, second)) {}
            }
        }
    }
}
