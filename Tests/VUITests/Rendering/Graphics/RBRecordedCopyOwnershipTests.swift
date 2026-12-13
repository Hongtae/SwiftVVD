import Foundation
import XCTest
@testable import VUI

final class RBRecordedCopyOwnershipTests: XCTestCase {
    private func record(nested: Bool) -> RBMovedDisplayListContents {
        let viewport = CGRect(x: 0, y: 0, width: 64, height: 48)
        let list = RBDisplayList(viewport: viewport)
        var context = GraphicsContext(recording: list, environment: .init(),
            inputs: .init(sceneResources: SceneResources(), viewport: viewport,
                          contentScaleFactor: 1, resourceCommandQueue: nil))
        context.addFilter(.blur(radius: 2))
        func draw(_ context: inout GraphicsContext) {
            context.fill(Path(CGRect(x: 10, y: 10, width: 8, height: 6)), with: .color(.red))
            context.fill(Path(CGRect(x: 14, y: 13, width: 7, height: 5)), with: .color(.blue))
        }
        if nested {
            context.drawLayer { layer in
                layer.addFilter(.shadow(color: .black.opacity(0.5), radius: 1, x: 1, y: 2))
                draw(&layer)
            }
        } else {
            draw(&context)
        }
        return list.moveContents()
    }

    private func copy(_ source: RBMovedDisplayListContents, replacement: Bool) throws -> RBMovedDisplayListContents {
        let result: any RBDisplayListContents
        if replacement { result = RBDisplayListTransform().copyApplyingToDisplayList(source) }
        else { result = RBDisplayListPredicate().copyFilteredDisplayList(source) }
        return try XCTUnwrap(result as? RBMovedDisplayListContents)
    }

    func testClippedCopiesReplayAfterTheSourceRetires() throws {
        let viewport = CGRect(x: 0, y: 0, width: 32, height: 32)
        let clip = CGRect(x: 6, y: 4, width: 10, height: 14)
        func recording() -> GraphicsContext {
            GraphicsContext(recording: RBDisplayList(viewport: viewport), environment: .init(),
                inputs: .init(sceneResources: SceneResources(), viewport: viewport,
                              contentScaleFactor: 1, resourceCommandQueue: nil))
        }
        func retainedCopy(nested: Bool, replacement: Bool,
                          retired: DispatchSemaphore) throws -> RBMovedDisplayListContents? {
            var context = recording()
            context.clip(to: Path(clip))
            func paint(_ target: inout GraphicsContext) {
                target.fill(Path(viewport), with: .color(.white))
            }
            if nested {
                context.drawLayer { child in
                    child.clip(to: Path(viewport.insetBy(dx: 2, dy: 2)))
                    paint(&child)
                    paint(&child)
                }
            } else {
                paint(&context)
            }
            let source = try XCTUnwrap(context.recording).moveContents()
            try XCTUnwrap(source.contents?.heap).signalClipRetirement(retired)
            let result = try copy(source, replacement: replacement)
            func nodes(_ items: [RBDisplayList.Item]) -> [RBDisplayList.ClipNode] {
                items.flatMap { item in
                    var values: [RBDisplayList.ClipNode] = []
                    var head = item.clip
                    while let node = head {
                        values.append(node)
                        head = node.next
                    }
                    if let child = (item as? RBDisplayList.LayerItem)?.layer {
                        values.append(contentsOf: nodes(child.items))
                    }
                    return values
                }
            }
            let original = Set(nodes(source.items).map(ObjectIdentifier.init))
            let copied = Set(nodes(result.items).map(ObjectIdentifier.init))
            XCTAssertFalse(original.isEmpty)
            XCTAssertFalse(copied.isEmpty)
            // Never dereference a borrowed node after its heap is released.
            guard original.isDisjoint(with: copied) else {
                XCTFail("The copied list still borrows a source clip")
                return nil
            }
            return result
        }
        for nested in [false, true] {
            for replacement in [false, true] {
                let retired = DispatchSemaphore(value: 0)
                guard let result = try retainedCopy(nested: nested, replacement: replacement,
                                                    retired: retired) else { continue }
                XCTAssertEqual(retired.wait(timeout: .now() + 5), .success)
                XCTAssertEqual(result.boundingRect, clip)
                let receiver = recording()
                result.draw(in: receiver)
                XCTAssertEqual(receiver.recording?.boundingRect, clip)
                let second = try copy(result, replacement: !replacement)
                XCTAssertEqual(second.boundingRect, clip)
            }
        }
    }

    private func styles(_ items: [RBDisplayList.Item]) -> Set<UnsafeMutableRawPointer> {
        var result: Set<UnsafeMutableRawPointer> = []
        for item in items {
            var style = item.style
            while let value = style {
                result.insert(Unmanaged.passUnretained(value).toOpaque())
                style = value.next
            }
            if let item = item as? RBDisplayList.LayerItem, let layer = item.layer {
                result.formUnion(styles(layer.items))
            }
        }
        return result
    }

    private func registeredStyles(_ contents: RBMovedDisplayListContents) throws -> Set<UnsafeMutableRawPointer> {
        try XCTUnwrap(contents.contents).heap.withUnsafeMutablePointerToHeader {
            var result: Set<UnsafeMutableRawPointer> = []
            var entry = $0.pointee.head
            while let value = entry {
                if value.pointee.kind == .object { result.insert(value.pointee.value) }
                entry = value.pointee.next
            }
            return result
        }
    }

    func testReturnedContentsOwnsCopiedStylesAcrossNestedAndRepeatedOperations() throws {
        for nested in [false, true] {
            for replacement in [false, true] {
                let source = record(nested: nested)
                let first = try copy(source, replacement: replacement)
                let second = try copy(first, replacement: replacement)
                let originalStyles = styles(source.items)
                let firstStyles = styles(first.items)
                let secondStyles = styles(second.items)
                XCTAssertEqual(originalStyles.count, nested ? 2 : 1)
                XCTAssertEqual(firstStyles.count, originalStyles.count)
                XCTAssertEqual(secondStyles.count, originalStyles.count)
                XCTAssertTrue(firstStyles.isDisjoint(with: originalStyles))
                XCTAssertTrue(secondStyles.isDisjoint(with: firstStyles))
                XCTAssertEqual(try registeredStyles(first), firstStyles)
                XCTAssertEqual(try registeredStyles(second), secondStyles)
                XCTAssertFalse(first.contents?.heap === second.contents?.heap)
                XCTAssertEqual(first.boundingRect, source.boundingRect)
                XCTAssertEqual(second.boundingRect, source.boundingRect)
            }
        }
    }

    private final class TrackedStyle: RBDisplayList.Style {
        override func copy(using builder: RBDisplayList.Builder) -> RBDisplayList.Style {
            TrackedStyle(builder: builder, value: (), transform: .identity, hasClip: false,
                         filterOptions: filterOptions)
        }
    }
    private final class WeakStyle { weak var value: RBDisplayList.Style? }

    @inline(never)
    private func unlinkCopies(_ source: RBMovedDisplayListContents, replacement: Bool,
                              weakStyle: WeakStyle) throws -> RBMovedDisplayListContents {
        let output = try copy(source, replacement: replacement)
        weakStyle.value = output.items.first?.style
        XCTAssertNotNil(weakStyle.value)
        for item in output.items {
            item.style = nil
        }
        return output
    }

    @inline(never)
    private func retainedScope(_ source: RBMovedDisplayListContents, replacement: Bool,
                               weakStyle: WeakStyle) throws {
        let output = try unlinkCopies(source, replacement: replacement, weakStyle: weakStyle)
        withExtendedLifetime(output) {
            XCTAssertNotNil(weakStyle.value, "Contents owns even a Style no longer linked from Items")
        }
    }

    func testCopiedStyleRetiresWithReturnedContentsAfterItemLinksAreRemoved() throws {
        let source = record(nested: false)
        let sourceBuilder = RBDisplayList.Builder()
        defer { withExtendedLifetime(sourceBuilder) {} }
        let style = TrackedStyle(builder: sourceBuilder, value: (), transform: .identity,
                                 hasClip: false, filterOptions: [])
        sourceBuilder.heap.ownObject(style)
        for item in source.items { item.style = style }
        for replacement in [false, true] {
            let reference = WeakStyle()
            try retainedScope(source, replacement: replacement, weakStyle: reference)
            XCTAssertNil(reference.value)
        }
        withExtendedLifetime((source, style)) {}
    }
}
