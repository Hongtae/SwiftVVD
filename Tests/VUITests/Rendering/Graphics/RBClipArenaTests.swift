import Foundation
import XCTest
@testable import VUI

final class RBClipArenaTests: XCTestCase {
    private typealias PrimitiveClip = RBDisplayList.GenericClip<RBCoverage.Primitive>

    private final class Token {
        let done: DispatchSemaphore
        init(_ done: DispatchSemaphore) { self.done = done }
        deinit { done.signal() }
    }

    private struct Coverage: RBClipCoverageValue {
        let token: Token
        mutating func bounds(transform: CGAffineTransform, flags: RBDisplayList.BoundsFlags) -> RBRect {
            RBRect(CGRect(x: 1, y: 2, width: 3, height: 4))
        }
        func minScale(transform: CGAffineTransform) -> Float { 0 }
        func rectangular(transform: CGAffineTransform) -> Bool { false }
        func simplify(transform: CGAffineTransform, coverage: inout RBCoverage.Primitive,
                      coverageTransform: inout CGAffineTransform) -> Bool { false }
    }

    private final class Item: RBDisplayList.Item {
        var onDestroy: () -> Void = {}
        override func bounds(flags: RBDisplayList.BoundsFlags) -> RBRect {
            RBRect(CGRect(x: 1, y: 2, width: 3, height: 4))
        }
        override func destroy() { onDestroy() }
    }

    private func resident<Value>(_ pointer: UnsafeMutablePointer<Value>, in heap: RBHeap.Storage,
                                 file: StaticString = #filePath, line: UInt = #line) {
        let address = UInt(bitPattern: pointer)
        let size = UInt(MemoryLayout<Value>.stride)
        let found = heap.withUnsafeMutablePointers { header, inline in
            let start = UInt(bitPattern: inline)
            if start <= address && address + size <= start + UInt(heap.capacity) { return true }
            var entry = header.pointee.head
            while let current = entry {
                let value = current.pointee
                let start = UInt(bitPattern: value.value)
                if value.kind == .allocation && start <= address && address + size <= start + 4096 { return true }
                entry = value.next
            }
            return false
        }
        XCTAssertTrue(found, "The consumed field must reside in the receiving arena", file: file, line: line)
    }

    private func objects(in heap: RBHeap.Storage) -> Int {
        heap.withUnsafeMutablePointerToHeader { header in
            var count = 0
            var entry = header.pointee.head
            while let current = entry {
                if current.pointee.kind == .object { count += 1 }
                entry = current.pointee.next
            }
            return count
        }
    }

    func testPrimitiveRecordFieldsResideInHeapAndDriveClipConsumers() throws {
        let builder = RBDisplayList.Builder()
        defer { withExtendedLifetime(builder) {} }
        let path = Path(CGRect(x: 1, y: 2, width: 3, height: 4))
        let command = GraphicsContext.DrawingClip(transform: .identity, contents: .path(path, .init(), []))
        let clip = try XCTUnwrap(RBDisplayList.Clip.make(command, heap: builder.heap) as? PrimitiveClip)
        builder.heap.ownObject(clip)
        let value = clip.value(as: PrimitiveClip.Value.self)
        resident(value, in: builder.heap)
        value.pointee.alpha = 0.375
        XCTAssertEqual(clip.alpha, 0.375)
        XCTAssertEqual(clip.drawingCommand.alpha, 0.375)
        let record = UnsafeMutableRawPointer(value).advanced(by:
            -MemoryLayout<RBDisplayList.Clip.Record<PrimitiveClip.Value>>.offset(of: \.value)!)
            .assumingMemoryBound(to: RBDisplayList.Clip.Record<PrimitiveClip.Value>.self)
        resident(record, in: builder.heap)
        record.pointee.header.bounds = RBRect(CGRect(x: 5, y: 6, width: 7, height: 8))
        XCTAssertEqual(clip.bounds, record.pointee.header.bounds)
    }

    func testLayerAndItemRecordsUseTheirConstructorHeap() throws {
        let builder = RBDisplayList.Builder()
        defer { withExtendedLifetime(builder) {} }
        let child = RBDisplayList.Layer(taking: [Item()])
        let item = RBDisplayList.LayerItem(layer: child, profile: .init(rawValue: 0))
        let layerClip = try XCTUnwrap(item.registeredClip(using: builder, alpha: 0.61, mode: 0)
            as? RBDisplayList.LayerClip)
        let layerValue = layerClip.value(as: RBDisplayList.LayerClip.Value.self)
        resident(layerValue, in: builder.heap)
        XCTAssertTrue(layerValue.pointee.contents.rootLayer === child)
        layerValue.pointee.opacity = 0.375
        XCTAssertEqual(layerClip.opacity, 0.375)
        XCTAssertNil(item.layer)
        let input = Item()
        let itemClip = RBDisplayList.ItemClip(heap: builder.heap, item: input, alpha: 0.73, mode: 0)
        builder.heap.ownObject(itemClip)
        let itemValue = itemClip.value(as: RBDisplayList.ItemClip.Value.self)
        resident(itemValue, in: builder.heap)
        XCTAssertTrue(itemValue.pointee.item === input)
        XCTAssertTrue(itemClip.item === input)
    }

    func testActualCoverageFieldsRetireWhileWrapperSurvivesWithoutLeasingHeap() {
        let builder = RBDisplayList.Builder()
        let done = DispatchSemaphore(value: 0)
        weak var observedHeap = builder.heap
        let clip = RBDisplayList.GenericClip(heap: builder.heap, coverage: Coverage(token: Token(done)),
            transform: .identity, alpha: 1, mode: 0,
            command: .init(transform: .identity, contents: .path(Path(.zero), .init(), [])))
        builder.heap.ownObject(clip)
        var contents = builder.moveContents()
        withExtendedLifetime(contents) {}
        contents = nil
        XCTAssertEqual(done.wait(timeout: .now() + 5), .success)
        XCTAssertNil(observedHeap)
        XCTAssertTrue(clip.isRetired)
        withExtendedLifetime((builder, clip)) {}
    }

    func testElidedLayerDestroysItsChildBeforeAnyHeapObjectRegistration() {
        let list = RBDisplayList(viewport: CGRect(x: 0, y: 0, width: 32, height: 24))
        list.builder.setProfile(.init(rawValue: 2))
        list.drawingState.pointee.push(.init(transform: .identity, contents: .path(Path(.zero), .init(), [])))
        let prior = objects(in: list.builder.heap)
        let item = Item()
        let layer = RBDisplayList.Layer(taking: [item])
        var calls = 0
        item.onDestroy = { [weak layer] in
            XCTAssertTrue(layer?.isEmpty == true)
            calls += 1
        }
        let command = GraphicsContext.DrawingClip(transform: .identity,
            contents: .layer(RBLayerExecutionView(layer: layer, profile: list.builder.profile), 1, []))
        list.drawingState.pointee.push(command)
        XCTAssertEqual(calls, 1)
        XCTAssertEqual(objects(in: list.builder.heap), prior)
        XCTAssertTrue(layer.isEmpty)
        withExtendedLifetime((list, command, layer, item)) {}
    }

    func testElidedItemReleasesItsActualRecordWhileCommandRetainsWrapper() {
        let list = RBDisplayList(viewport: CGRect(x: 0, y: 0, width: 32, height: 24))
        list.builder.setProfile(.init(rawValue: 2))
        list.drawingState.pointee.push(.init(transform: .identity, contents: .path(Path(.zero), .init(), [])))
        let prior = objects(in: list.builder.heap)
        let item = Item()
        let clip = RBDisplayList.ItemClip(heap: list.builder.heap, item: item, alpha: 1, mode: 0)
        var calls = 0
        item.onDestroy = { [weak clip] in
            XCTAssertNil(clip?.item)
            calls += 1
        }
        let command = clip.command
        list.drawingState.pointee.push(command)
        XCTAssertTrue(clip.isRetired)
        XCTAssertEqual(calls, 1)
        XCTAssertEqual(objects(in: list.builder.heap), prior)
        withExtendedLifetime((list, clip, command, item)) {}
    }

    func testScopedCommandReconstructionBorrowsDirectLayer() {
        let item = Item()
        let layer = RBDisplayList.Layer(taking: [item])
        var calls = 0
        item.onDestroy = { calls += 1 }
        do {
            let command = GraphicsContext.DrawingClip(transform: .identity,
                contents: .layer(RBLayerExecutionView(layer: layer, profile: .init(rawValue: 0)), 1, []))
            let scoped = RBDisplayList.Clip.make(command)
            withExtendedLifetime(scoped) {}
        }
        XCTAssertEqual(calls, 0)
        XCTAssertTrue(layer.firstItem === item)
        layer.destroy()
        XCTAssertEqual(calls, 1)
    }
    func testDirectPrimitiveProducerKeepsItsProfileFlagAcrossReceiving() throws {
        let viewport = CGRect(x: 0, y: 0, width: 32, height: 24)
        for profile: UInt8 in [0, 2] {
            for ellipse in [false, true] {
                for inverse in [false, true] {
                    let list = RBDisplayList(viewport: viewport)
                    list.builder.setProfile(.init(rawValue: profile))
                    let rect = CGRect(x: 2, y: 3, width: 14, height: 12)
                    let path = ellipse ? Path(ellipseIn: rect) : Path(rect)
                    var context = GraphicsContext(recording: list, environment: .init(), inputs: .init(
                        sceneResources: SceneResources(), viewport: viewport,
                        contentScaleFactor: 1, resourceCommandQueue: nil))
                    context.clip(to: path, style: .init(antialiased: false), options: inverse ? .inverse : [])
                    let original = try XCTUnwrap(context.storage.state.pointee.clip?.clip as? PrimitiveClip)
                    let rectangular: UInt8 = !ellipse && !inverse ? 1 : 0
                    let expected = rectangular | (profile == 0 ? 0 : 4)
                    XCTAssertEqual(original.flags, expected, "profile \(profile), ellipse \(ellipse), inverse \(inverse)")
                    let destination = RBDisplayList.Builder()
                    let transform = RBDisplayList.CachedTransform(builder: destination)
                    let received = try XCTUnwrap(original.registeredValueCopy(using: transform, tail: nil, inverse: false))
                    XCTAssertEqual(received.flags, expected, "Receiving into profile zero preserves the producer flag")
                    XCTAssertEqual(original.flags, expected, "Receiving leaves the source unchanged")
                    withExtendedLifetime((context, list, destination, transform)) {}
                }
            }
        }
    }

    func testPreparedFlagDoesNotSpreadToLayerOrItemProducers() throws {
        let list = RBDisplayList(viewport: CGRect(x: 0, y: 0, width: 32, height: 24))
        list.builder.setProfile(.init(rawValue: 2))
        let child = Item()
        let layer = RBDisplayList.Layer(taking: [child])
        let contents = RBLayerExecutionView(layer: layer, profile: list.builder.profile)
        list.drawingState.pointee.push(.init(transform: .identity, contents: .layer(contents, 0.61, [])))
        XCTAssertEqual(list.drawingState.pointee.clip?.clip.flags, 2)
        let item = Item()
        let clip = RBDisplayList.ItemClip(heap: list.builder.heap, item: item, alpha: 0.73, mode: 0)
        list.drawingState.pointee.push(clip.command)
        XCTAssertEqual(list.drawingState.pointee.clip?.clip.flags, 0)
        withExtendedLifetime((list, layer, contents, child, item)) {}
    }

}
