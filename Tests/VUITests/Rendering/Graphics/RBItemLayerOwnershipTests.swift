import Foundation
import XCTest
@testable import VUI

final class RBItemLayerOwnershipTests: XCTestCase {
    private final class SourceLinks {
        weak var style: RBDisplayList.Style?
        weak var clip: RBDisplayList.Clip?
    }

    @inline(never)
    private func sourceItem(typed: Bool, builder: RBDisplayList.Builder,
                            styleBuilder: RBDisplayList.Builder, links: SourceLinks) -> RBDisplayList.Item {
        let viewport = CGRect(x: 0, y: 0, width: 32, height: 24)
        let context = GraphicsContext(recording: RBDisplayList(viewport: viewport),
            environment: .init(), inputs: .init(sceneResources: SceneResources(),
                viewport: viewport, contentScaleFactor: 1, resourceCommandQueue: nil))
        var state = GraphicsContext.DrawingState(context)
        let style = RBDisplayList.FilterStyle(builder: styleBuilder, filter: RBFilter.GaussianBlur(radius: 1, options: []),
            transform: .identity, hasClip: false, filterOptions: [])
        let command = GraphicsContext.DrawingClip(transform: .identity,
            contents: .path(Path(viewport), .init(antialiased: false), []))
        let clip = RBDisplayList.Clip.make(command)
        styleBuilder.heap.ownObject(style)
        state.style = style
        state.clip = .init(clip: clip, next: nil)
        links.style = style
        links.clip = clip
        let rect = CGRect(x: 5, y: 6, width: 8, height: 7)
        let contents = RBDisplayList.Item.Contents.fill(Path(rect), .color(.red), .init())
        if typed {
            return .make(recording: .init(state: state, contents: contents, geometryBounds: rect,
                                         color: RecordedColor(.init(red: 1, green: 0, blue: 0))),
                         using: builder.heap)
        }
        return .init(state: state, contents: contents, geometryBounds: rect)
    }

    @inline(never)
    private func copyAndReceive(typed: Bool, builder: RBDisplayList.Builder,
                                links: SourceLinks) throws -> RBDisplayList.Item {
        let sourceBuilder = RBDisplayList.Builder()
        defer { withExtendedLifetime(sourceBuilder) {} }
        let source = sourceItem(typed: typed, builder: builder, styleBuilder: sourceBuilder, links: links)
        let copy = source.copy(using: builder)
        XCTAssertTrue(copy.style === source.style)
        XCTAssertTrue(copy.clip === source.clip)
        let receiver = RBDisplayList.CachedTransform(builder: builder,
            transform: .init(translationX: 2, y: 3))
        copy.applyTransform(receiver, applyingOuterState: false)
        XCTAssertFalse(copy.style === source.style)
        XCTAssertFalse(copy.clip?.clip === source.clip?.clip)
        XCTAssertTrue(copy.state.style === copy.style)
        XCTAssertTrue(copy.state.clip === copy.clip)
        XCTAssertEqual(copy.state.transform, .init(translationX: 2, y: 3))
        return copy
    }

    func testReceivedItemDoesNotKeepReplacedSourceStyleOrClipThroughRecording() throws {
        for typed in [false, true] {
            let builder = RBDisplayList.Builder()
            let links = SourceLinks()
            let item = try copyAndReceive(typed: typed, builder: builder, links: links)
            withExtendedLifetime((builder, item)) {
                XCTAssertNil(links.style, "The command snapshot must not retain the source Style")
                XCTAssertNil(links.clip, "The command snapshot must not retain the source Clip")
            }
        }
    }

    @inline(never)
    private func unlinkSource(typed: Bool, writeState: Bool, builder: RBDisplayList.Builder,
                              links: SourceLinks) -> RBDisplayList.Item {
        let sourceBuilder = RBDisplayList.Builder()
        defer { withExtendedLifetime(sourceBuilder) {} }
        let item = sourceItem(typed: typed, builder: builder, styleBuilder: sourceBuilder, links: links)
        if writeState {
            var state = item.state
            state.opacity = 0.375
            item.state = state
        }
        item.style = nil
        item.clip = nil
        return item
    }

    func testItemHeaderIsTheOnlyRecordedStyleAndClipOwnerAfterStateWriteback() {
        for typed in [false, true] {
            for writeState in [false, true] {
                let builder = RBDisplayList.Builder()
                let links = SourceLinks()
                let item = unlinkSource(typed: typed, writeState: writeState, builder: builder, links: links)
                withExtendedLifetime((builder, item)) {
                    XCTAssertNil(links.style)
                    XCTAssertNil(links.clip)
                    XCTAssertNil(item.state.style)
                    XCTAssertNil(item.state.clip)
                    XCTAssertEqual(item.state.opacity, writeState ? 0.375 : 1)
                }
            }
        }
    }

    private func record(count: Int = 1) -> RBMovedDisplayListContents {
        let viewport = CGRect(x: 0, y: 0, width: 24, height: 24)
        let list = RBDisplayList(viewport: viewport)
        var context = GraphicsContext(recording: list, environment: .init(),
            inputs: .init(sceneResources: SceneResources(), viewport: viewport,
                          contentScaleFactor: 1, resourceCommandQueue: nil))
        context.clip(to: Path(ellipseIn: viewport), style: .init(antialiased: false))
        context.opacity = 0.7
        for index in 0..<count {
            context.fill(Path(CGRect(x: 6 + index, y: 7, width: 10, height: 8)),
                         with: .color(Color(.sRGB, red: 1, green: 1, blue: 1, opacity: 0.6)),
                         style: .init(antialiased: false))
        }
        return list.moveContents()
    }

    func testLayerCopyPreservesSourceAndExtractionTransfersOnlyCopiedItem() throws {
        let contents = record()
        let sourceLayer = try XCTUnwrap(contents.contents?.rootLayer)
        let original = try XCTUnwrap(sourceLayer.items.first as?
            RBDisplayList.GenericItem<RBCoverage.Primitive, RBFill.Color>)
        let builder = RBDisplayList.Builder()
        let copiedLayer = sourceLayer.copy(using: builder)
        XCTAssertFalse(copiedLayer === sourceLayer)
        var copied = try XCTUnwrap(builder.mergeLayerItem(copiedLayer, inverse: false)) as RBDisplayList.Item?
        weak let lifetime = copied
        XCTAssertTrue(copiedLayer.items.isEmpty)
        XCTAssertNil(builder.mergeLayerItem(copiedLayer, inverse: false))
        XCTAssertFalse(copied === original)
        XCTAssertTrue(copied?.clip === original.clip)
        let clip = try convertAndCheck(&copied, original: original, builder: builder)
        XCTAssertNil(copied)
        withExtendedLifetime(clip) { XCTAssertNil(lifetime) }
        XCTAssertEqual(sourceLayer.items.count, 1)
        XCTAssertTrue(sourceLayer.items[0] === original)
        withExtendedLifetime(builder) {}
    }

    private func convertAndCheck(_ copied: inout RBDisplayList.Item?,
                                 original: RBDisplayList.GenericItem<RBCoverage.Primitive, RBFill.Color>,
                                 builder: RBDisplayList.Builder) throws -> RBDisplayList.Clip {
        let item = try XCTUnwrap(copied as? RBDisplayList.GenericItem<RBCoverage.Primitive, RBFill.Color>)
        XCTAssertEqual(item.coverage, original.coverage)
        XCTAssertEqual(item.fill.value.components, original.fill.value.components)
        XCTAssertEqual(item.alpha, Float16(0.7))
        item.clip = nil
        item.applyTransform(.init(builder: RBDisplayList.Builder(), transform: .init(translationX: 1.25, y: -0.75)), applyingOuterState: false)
        let clip = try XCTUnwrap(item.registeredClip(using: builder, alpha: 0.3, mode: 0) as?
            RBDisplayList.GenericClip<RBCoverage.Primitive>)
        XCTAssertEqual(clip.alpha, Float(0.12605567276477814))
        XCTAssertEqual(clip.transform, .init(translationX: 1.25, y: -0.75))
        XCTAssertEqual(original.transform, .identity)
        XCTAssertNotNil(original.clip)
        copied = nil
        return clip
    }

    func testMultiItemAndInverseClippedGroupsRetainTheirItems() throws {
        for count in 1...3 {
            let contents = record(count: count)
            let source = try XCTUnwrap(contents.contents?.rootLayer)
            let builder = RBDisplayList.Builder()
            let copy = source.copy(using: builder)
            XCTAssertEqual(copy.items.count, count)
            for (original, item) in zip(source.items, copy.items) {
                XCTAssertFalse(original === item)
                XCTAssertTrue(original.clip === item.clip)
                XCTAssertEqual(original.geometryBounds, item.geometryBounds)
            }
            XCTAssertNil(builder.mergeLayerItem(copy, inverse: true))
            if count > 1 { XCTAssertNil(builder.mergeLayerItem(copy, inverse: false)) }
            XCTAssertEqual(copy.items.count, count)
            XCTAssertEqual(source.items.count, count)
        }
    }

    func testColorReplacementKeepsPreparedPaintIndependentAndCopyCanBeReleased() throws {
        let source = record()
        let original = try XCTUnwrap(source.items.first as?
            RBDisplayList.GenericItem<RBCoverage.Primitive, RBFill.Color>)
        let transform = RBDisplayListTransform()
        transform.addColorReplacement(from: SIMD4(1, 1, 1, Float(Float16(0.6))),
                                      to: SIMD4(1, 0, 0, 0.25), colorSpace: .sRGB)
        var output = transform.copyApplyingToDisplayList(source) as? RBMovedDisplayListContents
        weak let lifetime = output?.items.first
        try checkReplacement(output, original: original)
        let retired = DispatchSemaphore(value: 0)
        try XCTUnwrap(output?.contents?.heap).signalClipRetirement(retired)
        output = nil
        XCTAssertEqual(retired.wait(timeout: .now() + 5), .success)
        XCTAssertNil(lifetime)
        XCTAssertEqual(original.fill.value.components, SIMD4(1, 1, 1, Float(Float16(0.6))))
    }

    private func checkReplacement(_ output: RBMovedDisplayListContents?,
                                  original: RBDisplayList.GenericItem<RBCoverage.Primitive, RBFill.Color>) throws {
        let item = try XCTUnwrap(output?.items.first as?
            RBDisplayList.GenericItem<RBCoverage.Primitive, RBFill.Color>)
        XCTAssertFalse(item === original)
        XCTAssertEqual(item.fill.value.components, SIMD4(1, 0, 0, 0.25))
        XCTAssertEqual(item.color?.components, SIMD4(1, 0, 0, 0.25))
    }
}
