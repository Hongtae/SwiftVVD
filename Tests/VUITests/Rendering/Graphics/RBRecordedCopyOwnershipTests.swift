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
