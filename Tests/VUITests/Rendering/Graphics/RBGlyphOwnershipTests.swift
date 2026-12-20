import Foundation
import XCTest
import VVD
@testable import VUI

final class RBGlyphOwnershipTests: XCTestCase {
    private final class TestAppContext: AppContext {
        let graphicsDeviceContext: GraphicsDeviceContext?
        let audioDeviceContext: AudioDeviceContext? = nil
        var appWindowsController: AppWindowsController? { nil }
        init(_ device: GraphicsDeviceContext) { graphicsDeviceContext = device }
        func resourceData(forURL url: URL) -> (any DataProtocol)? { nil }
        func setResource(data: (any DataProtocol)?, forURL url: URL) {}
    }
    private typealias GlyphItem = RBDisplayList.GenericItem1<RBCoverage.Glyphs, RBFill.Color>
    private let viewport = CGRect(x: -64, y: -64, width: 256, height: 256)

    private var fontURL: URL {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { root.deleteLastPathComponent() }
        return root.appendingPathComponent("Sources/VUI/Resources/Fonts/NotoSans/NotoSans-VariableFont_wdth,wght.ttf")
    }

    private func input() throws -> RBGlyphFont.Input {
        let font = try XCTUnwrap(VVD.Font(path: fontURL.path))
        font.setPointSize(12, dpi: (72, 72))
        return try XCTUnwrap(RBGlyphFont.snapshot(font: font, scale: 1))
    }

    private func fetch(_ font: RBGlyphFont, ids: [UInt16], points: [SIMD2<Float>]) -> RBRect {
        ids.withUnsafeBufferPointer { glyphs in
            points.withUnsafeBufferPointer { positions in
                RBGlyphBoundsCache.shared.fetch(font: font, glyphs: glyphs, positions: positions)
            }
        }
    }

    @MainActor
    func testGlyphDilationUsesOriginalLinearForegroundLuminance() async throws {
        let device = try await makeScopedGraphicsDevice()
        let previous = appContext
        appContext = TestAppContext(device)
        defer { appContext = previous }
        var environment = EnvironmentValues()
        environment.defaultFontRenderingMode = .bitmap()
        let steps: [Float] = [0.019333332777023315, 0.027666665613651276, 0.035999998450279236,
                              0.044333331286907196, 0.052666664123535156]
        func gray(_ level: Double) -> VUI.Color {
            VUI.Color(.sRGBLinear, red: level, green: level, blue: level)
        }
        let cases: [(VUI.Color, Int)] = [
            (.black, 0), (.white, 4), (VUI.Color(.sRGB, red: 0, green: 0, blue: 1), 0),
            (VUI.Color(.sRGB, red: 1, green: 0, blue: 0), 1), (.red.opacity(0.6), 1),
            (gray(-0.25), 0), (gray(0.124), 0), (gray(0.125), 1), (gray(0.126), 1),
            (gray(0.374), 1), (gray(0.375), 1), (gray(0.376), 2),
            (gray(0.624), 2), (gray(0.625), 2), (gray(0.626), 3),
            (gray(0.874), 3), (gray(0.875), 3), (gray(0.876), 4), (gray(1.25), 4),
            // Both inputs are just above 1/8 before the profile conversion.
            // The converted values fall on opposite sides of the boundary.
            (VUI.Color(.sRGBLinear, red: 0.005, green: 0.15259509, blue: 0.205), 0),
            (VUI.Color(.sRGBLinear, red: 0.005, green: 0.15259513, blue: 0.205), 1)
        ]
        for (color, step) in cases {
            let list = RBDisplayList(viewport: viewport)
            let context = GraphicsContext(recording: list, environment: environment, inputs: .init(
                sceneResources: SceneResources(), viewport: viewport,
                contentScaleFactor: 1, resourceCommandQueue: nil))
            var text = context.resolve(Text("I").font(.file(fontURL, size: 21)).foregroundColor(color))
            text.shading = .color(.white)
            context.draw(text, at: .zero, anchor: .topLeading)
            let contents = list.moveContents()
            let item = try XCTUnwrap(contents.rootLayer?.singleItem as? GlyphItem)
            XCTAssertEqual(item.coverage.dilationVector, SIMD2(repeating: steps[step]), "\(color)")
            withExtendedLifetime(contents) {}
        }
    }

    @MainActor
    func testResolvedShadingAndReceivingCopyPreserveDefaultSourceDilation() async throws {
        let device = try await makeScopedGraphicsDevice()
        let previous = appContext
        appContext = TestAppContext(device)
        defer { appContext = previous }
        for scheme: ColorScheme in [.light, .dark] {
            for explicit in [false, true] {
                var environment = EnvironmentValues()
                environment.colorScheme = scheme
                environment.defaultFontRenderingMode = .bitmap()
                let list = RBDisplayList(viewport: viewport)
                let context = GraphicsContext(recording: list, environment: environment, inputs: .init(
                    sceneResources: SceneResources(), viewport: viewport,
                    contentScaleFactor: 1, resourceCommandQueue: nil))
                var text = Text("I").font(.file(fontURL, size: 21))
                if explicit { text = text.foregroundColor(.blue) }
                var resolved = context.resolve(text)
                resolved.shading = .color(.white)
                context.draw(resolved, at: CGPoint(x: 4, y: 14), anchor: .topLeading)
                let contents = list.moveContents()
                let item = try XCTUnwrap(contents.items.compactMap { $0 as? GlyphItem }.first)
                let vector = SIMD2<Float>(repeating: explicit ? 0.027666665613651276 : 0.019333332777023315)
                XCTAssertEqual(item.coverage.dilationVector, vector)
                let receiver = RBDisplayList(viewport: viewport)
                let receiving = GraphicsContext(recording: receiver, environment: environment, inputs: .init(
                    sceneResources: SceneResources(), viewport: viewport,
                    contentScaleFactor: 1, resourceCommandQueue: nil))
                contents.draw(in: receiving)
                let copiedContents = receiver.moveContents()
                let copied = try XCTUnwrap(copiedContents.items.compactMap { $0 as? GlyphItem }.first)
                XCTAssertEqual(copied.coverage.dilationVector, vector)
                XCTAssertNotEqual(copied.coverage.glyphs.baseAddress, item.coverage.glyphs.baseAddress)
                XCTAssertTrue(copied.coverage.font === item.coverage.font)
                withExtendedLifetime((contents, copiedContents)) {}
            }
        }
    }

    @MainActor
    func testGradientTextRecordsLayerClipAndKeepsOpacityOnEnclosingLayer() async throws {
        let device = try await makeScopedGraphicsDevice()
        let previous = appContext
        appContext = TestAppContext(device)
        defer { appContext = previous }
        let list = RBDisplayList(viewport: viewport)
        var context = GraphicsContext(recording: list, environment: .init(), inputs: .init(
            sceneResources: SceneResources(), viewport: viewport,
            contentScaleFactor: 1, resourceCommandQueue: nil))
        context.opacity = 0.625
        var text = context.resolve(Text("I").font(.file(fontURL, size: 21)))
        text.shading = .linearGradient(Gradient(colors: [.red, .blue]),
            startPoint: CGPoint(x: 5.25, y: 25.5), endPoint: CGPoint(x: 22.75, y: 33.25))
        context.draw(text, at: CGPoint(x: 4, y: 14), anchor: .topLeading)
        let contents = list.moveContents()
        let layer = try XCTUnwrap(contents.rootLayer?.singleItem as? RBDisplayList.LayerItem)
        XCTAssertEqual(layer.alpha, Float16(0.625))
        let paint = try XCTUnwrap(layer.layer?.singleItem as?
            RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Gradient>)
        XCTAssertEqual(paint.alpha, 1)
        XCTAssertEqual(paint.coverage.kind, 1)
        XCTAssertEqual(paint.coverage.mode, 1)
        XCTAssertTrue(paint.fill.usesPerceptualInterpolation)
        let clip = try XCTUnwrap(paint.clip?.clip as? RBDisplayList.LayerClip)
        XCTAssertEqual(clip.opacity, 1)
        let glyph = try XCTUnwrap(clip.contents.rootLayer?.singleItem as? GlyphItem)
        XCTAssertEqual(glyph.alpha, 1)
        XCTAssertEqual(glyph.fill.value.components.w, 1)
        XCTAssertEqual(glyph.coverage.dilationVector, SIMD2(repeating: Float(0.019333332777023315)))
        XCTAssertEqual(Array(glyph.coverage.glyphs), [44])
        withExtendedLifetime(contents) {}
    }

    func testSuppliedFontMetricsAndWarmPositionReduction() throws {
        let input = try input()
        XCTAssertEqual(input.pixelsPerEm, SIMD2(12, 12))
        let ids: [UInt16] = [36, 37, 38]
        let points: [SIMD2<Float>] = [.zero, SIMD2(0.375, -0.25), SIMD2(0.75, -0.5)]
        for _ in 0..<3 {
            let rect = fetch(input.font, ids: ids, points: points)
            XCTAssertEqual([rect.origin.x.bitPattern, rect.origin.y.bitPattern,
                            rect.size.x.bitPattern, rect.size.y.bitPattern],
                           [0, 3204616028, 1068297618, 1067257430])
            let shifted = fetch(input.font, ids: ids, points: points.map { $0 + SIMD2(0.125, -0.25) })
            XCTAssertEqual([shifted.origin.x.bitPattern, shifted.origin.y.bitPattern,
                            shifted.size.x.bitPattern, shifted.size.y.bitPattern],
                           [1040187392, 3208810332, 1068297618, 1067257430])
        }
        XCTAssertEqual(fetch(input.font, ids: [], points: []), RBRect(.zero))
        XCTAssertEqual(fetch(input.font, ids: [3], points: [.zero]), RBRect(.zero))
        let duplicateIDs = Array(repeating: UInt16(36), count: 513)
        let duplicatePoints = Array(repeating: SIMD2<Float>.zero, count: 513)
        let single = fetch(input.font, ids: [36], points: [.zero])
        XCTAssertEqual(fetch(input.font, ids: duplicateIDs, points: duplicatePoints), single)
    }

    func testSnapshotPreservesLoadedDataAndSelectedVariationAfterCallerMutation() throws {
        let original = try XCTUnwrap(VVD.Font(path: fontURL.path))
        original.setPointSize(15, dpi: (96, 144))
        let first = try XCTUnwrap(RBGlyphFont.snapshot(font: original, scale: 0.5))
        let metric = fetch(first.font, ids: [36], points: [.zero])
        original.setPointSize(31, dpi: (72, 72))
        XCTAssertTrue(original.setVariationCoordinates([0x77676874: 900]))
        let second = try XCTUnwrap(RBGlyphFont.snapshot(font: original, scale: 1))
        XCTAssertEqual(first.pixelsPerEm, SIMD2(10, 15))
        XCTAssertEqual(second.pixelsPerEm, SIMD2(31, 31))
        XCTAssertTrue(first.font.key.matches(first.font))
        XCTAssertFalse(first.font.key.matches(second.font))
        XCTAssertEqual(fetch(first.font, ids: [36], points: [.zero]), metric)
        XCTAssertNotEqual(fetch(second.font, ids: [36], points: [.zero]), metric)
        let copy = try XCTUnwrap(original.copy(pointSize: 47))
        let third = try XCTUnwrap(RBGlyphFont.snapshot(font: copy, scale: 1))
        XCTAssertTrue(second.font.key.matches(third.font))
    }

    func testReceivingHeapOwnsFontAndIndependentArraysWithoutCacheRetention() throws {
        weak var weakFont: RBGlyphFont?
        weak var weakSource: VVD.Font.Source?
        var firstHeap: RBHeap.Storage? = RBHeap.Storage.make(inlineCapacity: 256)
        var secondHeap: RBHeap.Storage? = RBHeap.Storage.make(inlineCapacity: 0)
        var source: RBCoverage.Glyphs?
        var copy: RBCoverage.Glyphs?
        func record() throws {
            let original = try XCTUnwrap(VVD.Font(path: fontURL.path))
            let snapshot = try XCTUnwrap(RBGlyphFont.snapshot(font: original, scale: 1))
            weakSource = original.source
            source = RBGlyphSource(font: snapshot.font, glyphs: [36, 37, 38],
                positions: [.zero, SIMD2(0.375, -0.25), SIMD2(0.75, -0.5)], transform: .identity,
                dilationVector: SIMD2(repeating: 0.027666665613651276), shouldDrawBitmapRuns: true)
                .makeCoverage(in: firstHeap!)
            weakFont = snapshot.font
            _ = source!.glyphBounds()
            copy = source!.copy(in: secondHeap!)
            XCTAssertNotEqual(source!.glyphs.baseAddress, copy!.glyphs.baseAddress)
            XCTAssertNotEqual(source!.positions.baseAddress, copy!.positions.baseAddress)
            XCTAssertEqual(Array(copy!.glyphs), [36, 37, 38])
            XCTAssertEqual(copy!.cachedBounds, source!.cachedBounds)
            XCTAssertEqual(firstHeap!.header.head?.pointee.kind, .resource)
        }
        try record()
        XCTAssertNotNil(weakFont)
        XCTAssertNotNil(weakSource)
        firstHeap = nil
        source = nil
        XCTAssertNotNil(weakFont)
        XCTAssertEqual(copy!.glyphBounds(), copy!.cachedBounds)
        secondHeap = nil
        // The wrapper has borrowed pointers; it must not be used after Heap retirement.
        XCTAssertNil(weakFont)
        XCTAssertNil(weakSource)
        copy = nil
    }

    func testTextureFontSnapshotDoesNotKeepItsDeviceOrTypefaceAlive() throws {
        weak var device: GraphicsDeviceContext?
        weak var textureFont: TextureFont?
        var retained: RBGlyphFont.Input?
        func snapshot() throws {
            let context = try XCTUnwrap(makeGraphicsDeviceContext())
            device = context
            let font = try XCTUnwrap(TextureFont(deviceContext: context, path: fontURL.path))
            textureFont = font
            font.pointSize = 17
            retained = try XCTUnwrap(RBGlyphFont.snapshot(font: font, scale: 1))
        }
        try snapshot()
        XCTAssertNil(textureFont)
        XCTAssertNil(device)
        XCTAssertNotEqual(fetch(retained!.font, ids: [36], points: [.zero]), RBRect(.zero))
        retained = nil
    }

    func testFullRangeCacheAndPartialBoundsRemainSeparateFromLiveDilation() throws {
        let input = try input()
        let heap = RBHeap.Storage.make(inlineCapacity: 256)
        var coverage = RBGlyphSource(font: input.font, glyphs: [36, 37, 38],
            positions: [.zero, SIMD2(0.375, -0.25), SIMD2(0.75, -0.5)], transform: .identity,
            dilationVector: SIMD2(repeating: 0.027666665613651276), shouldDrawBitmapRuns: true)
            .makeCoverage(in: heap)
        let uncached = coverage.cachedBounds
        let partial = coverage.glyphBounds(start: 1, count: 1)
        XCTAssertEqual(coverage.cachedBounds, uncached)
        XCTAssertEqual(partial, fetch(input.font, ids: [37], points: [SIMD2(0.375, -0.25)]))
        let full = coverage.glyphBounds()
        XCTAssertEqual(coverage.cachedBounds, full)
        let ordinary = coverage.bounds(transform: .identity, flags: [])
        coverage.dilation = 4
        XCTAssertEqual(coverage.bounds(transform: .identity, flags: []), ordinary)
        XCTAssertEqual(coverage.cachedBounds, full)
        coverage.mode = 3
        let dilated = coverage.bounds(transform: .identity, flags: [])
        var expected = full.applying(.identity)
        expected.outset(by: SIMD2(repeating: 4))
        XCTAssertEqual(dilated, expected)
        XCTAssertEqual(coverage.cachedBounds, full)
        XCTAssertEqual(coverage.minScale(transform: .identity), 0)
        XCTAssertEqual(coverage.glyphBounds(start: 3), RBRect(.zero))
        withExtendedLifetime(heap) {}
    }

    @MainActor
    func testDeletedSlotPreservesPositionedMarkInRecordedGlyphs() async throws {
        let device = try await makeScopedGraphicsDevice()
        let previous = appContext
        appContext = TestAppContext(device)
        defer { appContext = previous }
        let file = fontURL.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Roboto/Roboto-VariableFont_wdth,wght.ttf")
        let text = Text(verbatim: "q\u{034F}\u{0301}").font(.file(file, size: 23)).foregroundColor(.blue)
        for scale: CGFloat in [1, 2] {
            var environment = EnvironmentValues()
            environment.defaultFontRenderingMode = .bitmap()
            environment.displayScale = scale
            environment._contentScaleFactor = scale
            let list = RBDisplayList(viewport: viewport)
            let context = GraphicsContext(recording: list, environment: environment, inputs: .init(
                sceneResources: SceneResources(), viewport: viewport,
                contentScaleFactor: scale, resourceCommandQueue: nil))
            context.draw(text, at: .zero, anchor: .topLeading)
            let contents = list.moveContents()
            let item = try XCTUnwrap(contents.rootLayer?.singleItem as? GlyphItem)
            // The joiner occupies a source slot. The acute's origin is
            // 0.68505859375 points to the left of the 13.072265625 pen.
            XCTAssertEqual(Array(item.coverage.glyphs), [85, 169])
            XCTAssertEqual(Array(item.coverage.positions), [.zero, SIMD2(12.38720703125 / 23, 0)])
            withExtendedLifetime(contents) {}
        }
    }

    @MainActor
    func testPublicTextRecordsRawGlyphsAndReceivingCopiesPreserveTheirFontBasis() async throws {
        let device = try await makeScopedGraphicsDevice()
        let previous = appContext
        appContext = TestAppContext(device)
        defer { appContext = previous }
        for scale: CGFloat in [1, 2] {
            var environment = EnvironmentValues()
            environment.defaultFontRenderingMode = .bitmap()
            environment.displayScale = scale
            environment._contentScaleFactor = scale
            let list = RBDisplayList(viewport: viewport)
            var drawing = GraphicsContext(recording: list, environment: environment, inputs: .init(
                sceneResources: SceneResources(), viewport: viewport,
                contentScaleFactor: scale, resourceCommandQueue: nil))
            drawing.scaleBy(x: 1.25, y: 0.75)
            drawing.opacity = 0.73
            drawing.draw(Text("ABC A").font(.file(fontURL, size: 12)).foregroundColor(.red),
                         at: CGPoint(x: 12.25, y: 15.5), anchor: .topLeading)
            let contents = list.moveContents()
            let item = try XCTUnwrap(contents.items.compactMap { $0 as? GlyphItem }.first)
            XCTAssertEqual(Array(item.coverage.glyphs), [36, 37, 38, 3, 36])
            XCTAssertEqual(item.coverage.positions.first, .zero)
            XCTAssertEqual(item.coverage.renderingStyle, 0x43d)
            XCTAssertEqual(item.coverage.mode, 0)
            XCTAssertEqual(item.coverage.dilation, 0)
            XCTAssertEqual(item.coverage.flags, 1)
            XCTAssertEqual(item.transform.a, 15, accuracy: 0.00001)
            XCTAssertEqual(item.transform.d, -9, accuracy: 0.00001)
            guard case let .text(command, _) = item.recording?.contents else {
                return XCTFail("The active batch executor requires a retained text command")
            }
            XCTAssertNil(command.glyphSource)
            XCTAssertNotNil(command.glyphBasis)
            _ = item.bounds(flags: [])
            let receiver = RBDisplayList.Builder()
            let copied = try XCTUnwrap(item.copy(using: receiver) as? GlyphItem)
            XCTAssertTrue(copied.coverage.font === item.coverage.font)
            XCTAssertNotEqual(copied.coverage.glyphs.baseAddress, item.coverage.glyphs.baseAddress)
            XCTAssertEqual(copied.coverage.cachedBounds, item.coverage.cachedBounds)
            XCTAssertEqual(copied.transform, item.transform)
            XCTAssertEqual(copied.alpha, item.alpha)
            for opacity in [1.0, 0.5] {
                let receivingList = RBDisplayList(viewport: viewport)
                var receiving = GraphicsContext(recording: receivingList, environment: environment, inputs: .init(
                    sceneResources: SceneResources(), viewport: viewport,
                    contentScaleFactor: scale, resourceCommandQueue: nil))
                receiving.translateBy(x: 2.5, y: -1.25)
                receiving.opacity = opacity
                contents.draw(in: receiving)
                let received = receivingList.moveContents()
                let receivedItem = try XCTUnwrap(received.items.compactMap { $0 as? GlyphItem }.first)
                XCTAssertEqual(Array(receivedItem.coverage.glyphs), Array(item.coverage.glyphs))
                XCTAssertEqual(Array(receivedItem.coverage.positions), Array(item.coverage.positions))
                XCTAssertNotEqual(receivedItem.coverage.glyphs.baseAddress, item.coverage.glyphs.baseAddress)
                XCTAssertTrue(receivedItem.coverage.font === item.coverage.font)
                XCTAssertEqual(receivedItem.transform,
                    item.transform.concatenating(CGAffineTransform(translationX: 2.5, y: -1.25)))
                XCTAssertEqual(Float(receivedItem.alpha), Float(Float16(Float(item.alpha) * Float(opacity))))
                withExtendedLifetime(received) {}
            }
            withExtendedLifetime((receiver, contents)) {}
            drawing.draw(Text("Clip").font(.file(fontURL, size: 12)).foregroundColor(.red),
                         at: CGPoint(x: 12.25, y: 15.5), anchor: .topLeading)
            let supplied = list.moveContents()
            let suppliedItem = try XCTUnwrap(supplied.items.compactMap { $0 as? GlyphItem }.first)
            XCTAssertEqual(Array(suppliedItem.coverage.glyphs), [38, 79, 76, 83])
            XCTAssertEqual(suppliedItem.coverage.positions.flatMap { [$0.x.bitPattern, $0.y.bitPattern] },
                           [0, 0, 1059179201, 0, 1063507722, 0, 1066594730, 0])
            withExtendedLifetime(supplied) {}
        }
    }
}
