import Foundation
import XCTest
import VVD
@testable import VUI

final class RBGlyphClipTests: XCTestCase {
    private typealias GlyphItem = RBDisplayList.GenericItem1<RBCoverage.Glyphs, RBFill.Color>
    private typealias GlyphClip = RBDisplayList.GenericClip<RBCoverage.Glyphs>
    private let viewport = CGRect(x: 0, y: 0, width: 32, height: 32)

    private final class ObservedGlyph: GlyphItem {
        var onDestroy: () -> Void = {}
        override func destroy() {
            onDestroy()
            super.destroy()
        }
    }

    private final class TestAppContext: AppContext {
        let graphicsDeviceContext: GraphicsDeviceContext?
        let audioDeviceContext: AudioDeviceContext? = nil
        var appWindowsController: AppWindowsController? { nil }
        init(_ device: GraphicsDeviceContext) { graphicsDeviceContext = device }
        func resourceData(forURL url: URL) -> (any DataProtocol)? { nil }
        func setResource(data: (any DataProtocol)?, forURL url: URL) {}
    }

    private var fontURL: URL {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { root.deleteLastPathComponent() }
        return root.appendingPathComponent("Sources/VUI/Resources/Fonts/NotoSans/NotoSans-VariableFont_wdth,wght.ttf")
    }

    private func context(_ list: RBDisplayList) -> GraphicsContext {
        GraphicsContext(recording: list, environment: .init(), inputs: .init(
            sceneResources: SceneResources(), viewport: viewport,
            contentScaleFactor: 1, resourceCommandQueue: nil))
    }

    private func rawSource() throws -> RBMovedDisplayListContents {
        let font = try XCTUnwrap(VVD.Font(path: fontURL.path))
        font.pointSize = 12
        let input = try XCTUnwrap(RBGlyphFont.snapshot(font: font, scale: 1))
        let source = RBGlyphSource(font: input.font, glyphs: [36, 37, 38],
            positions: [.zero, SIMD2(0.375, -0.25), SIMD2(0.75, -0.5)],
            transform: CGAffineTransform(a: 12, b: 0, c: 0, d: -12, tx: 4, ty: 20),
            dilationVector: SIMD2(repeating: 0.027666665613651276), shouldDrawBitmapRuns: true)
        var drawing = GraphicsContext.TextDrawing(contents: .glyphs([]), origin: .zero,
            scale: 1, frame: viewport, snapOrigin: false, snappingOrigin: nil, clipBounds: false)
        drawing.glyphSource = source
        drawing.glyphBasis = source.transform
        let list = RBDisplayList(viewport: viewport)
        var recorder = context(list)
        recorder.opacity = 0.73
        recorder.draw(drawing, shading: .color(.red.opacity(0.6)))
        return list.moveContents()
    }

    func testGlyphPublicationCopiesRawCoverageAndConsumesTheItem() throws {
        for mode: UInt8 in [0, 1] {
            let contents = try rawSource()
            let item = try XCTUnwrap(contents.singleItem as? GlyphItem)
            XCTAssertTrue(item.canMakeClip)
            let original = item.coverage
            let expectedAlpha = (Float(0.61) * Float(Float16(item.fill.value.components.w))) * Float(item.alpha)
            let receiver = RBDisplayList.Builder()
            let clip = try XCTUnwrap(item.registeredClip(using: receiver, alpha: 0.61, mode: mode) as? GlyphClip)
            XCTAssertNil(item.recording)
            XCTAssertEqual(Array(clip.coverage.glyphs), [36, 37, 38])
            XCTAssertNotEqual(clip.coverage.glyphs.baseAddress, original.glyphs.baseAddress)
            XCTAssertNotEqual(clip.coverage.positions.baseAddress, original.positions.baseAddress)
            XCTAssertTrue(clip.coverage.font === original.font)
            XCTAssertEqual(clip.transform, CGAffineTransform(a: 12, b: 0, c: 0, d: -12, tx: 4, ty: 20))
            XCTAssertEqual(clip.alpha.bitPattern, expectedAlpha.bitPattern)
            XCTAssertEqual(clip.flags, 0)
            XCTAssertEqual(clip.mode, mode)
            XCTAssertEqual(clip.minScale(), 0)
            XCTAssertNotNil(clip.recordedGlyphMask)
            guard case let .glyphs(executor) = clip.command.contents else {
                return XCTFail("The command must identify its actual typed Glyph Clip")
            }
            XCTAssertTrue(executor === clip)
            XCTAssertEqual(clip.command.transform, .identity)
            if mode == 1 { XCTAssertEqual(clip.bounds, .infinite) }
            else { XCTAssertFalse(clip.contains(clip.bounds)) }
            withExtendedLifetime((contents, receiver)) {}
        }
    }

    func testReceivingCopiesAndHeapRetirementKeepOnlyTheLiveFontOwner() throws {
        for profile: UInt8 in [0, 2] {
            var source: RBMovedDisplayListContents? = try rawSource()
            let item = try XCTUnwrap(source!.singleItem as? GlyphItem)
            weak var font = item.coverage.font
            let first = RBDisplayList.Builder()
            let clip = try XCTUnwrap(item.registeredClip(using: first, alpha: 1, mode: 0) as? GlyphClip)
            var firstContents = first.moveContents()
            source = nil
            let second = RBDisplayList.Builder()
            second.setProfile(.init(rawValue: profile))
            let matrix = CGAffineTransform(a: 0.875, b: 0.125, c: -0.125, d: 1, tx: 2.5, ty: -1.25)
            let receiving = RBDisplayList.CachedTransform(builder: second, transform: matrix)
            let copy = try XCTUnwrap(clip.registeredValueCopy(using: receiving, tail: nil, inverse: false) as? GlyphClip)
            XCTAssertEqual(copy.transform, receiving.transformCTM(clip.transform))
            XCTAssertEqual(copy.coverage.cachedBounds, clip.coverage.cachedBounds)
            XCTAssertEqual(copy.alpha.bitPattern, clip.alpha.bitPattern)
            XCTAssertEqual(copy.flags & 4, profile == 0 ? 0 : 4)
            XCTAssertNotEqual(copy.coverage.glyphs.baseAddress, clip.coverage.glyphs.baseAddress)
            XCTAssertTrue(copy.coverage.font === font)
            firstContents = nil
            withExtendedLifetime(firstContents) {}
            var secondContents = second.moveContents()
            XCTAssertNotNil(font)
            XCTAssertEqual(Array(copy.coverage.positions), [.zero, SIMD2(0.375, -0.25), SIMD2(0.75, -0.5)])
            // CachedTransform owns its returned list nodes, not the Clip payload.
            secondContents = nil
            withExtendedLifetime(secondContents) {}
            let deadline = Date().addingTimeInterval(5)
            while font != nil && Date() < deadline { Thread.sleep(forTimeInterval: 0.001) }
            XCTAssertNil(font)
            XCTAssertTrue(clip.isRetired)
            XCTAssertTrue(copy.isRetired)
            withExtendedLifetime((receiving, item)) {}
        }
    }

    func testPublicationPrecedesSourceDestruction() throws {
        let contents = try rawSource()
        let source = try XCTUnwrap(contents.singleItem as? GlyphItem)
        let item = ObservedGlyph(coverage: source.coverage, fill: source.fill,
                                 transform: source.transform, clip: source.clip)
        item.recording = source.recording
        item.alpha = source.alpha
        let receiver = RBDisplayList.Builder()
        var output = RBVector<4, RBDisplayList.Clip>()
        defer { for index in 0..<output.count { output[index].release() } }
        var calls = 0
        withUnsafeMutablePointer(to: &output) { pointer in
            item.onDestroy = {
                calls += 1
                XCTAssertEqual(pointer.pointee.count, 1)
                XCTAssertNotNil(item.recording)
                XCTAssertNotNil((pointer.pointee[0] as? GlyphClip)?.coverage.font)
            }
            item.makeClip(using: receiver, alpha: 1, mode: 0, into: &pointer.pointee)
            item.onDestroy = {}
        }
        XCTAssertEqual(calls, 1)
        XCTAssertNil(item.recording)
        withExtendedLifetime((contents, receiver)) {}
    }

    private func publicMask(_ context: inout GraphicsContext, legacy: Bool, inverse: Bool) throws {
        context.clipToLayer(opacity: 0.61, options: inverse ? .inverse : []) { child in
            child.opacity = 0.73
            child.drawLayer { nested in
                let text = Text("Clip").font(.file(fontURL, size: 12)).foregroundColor(.red.opacity(0.6))
                if legacy {
                    let input = nested.recordingContext(size: viewport.size)
                    input.draw(text, at: CGPoint(x: 3, y: 4), anchor: .topLeading)
                    let owner = input.recording!.moveContents()
                    let source = owner.singleItem!
                    guard case let .text(drawing, shading) = source.contents else {
                        return XCTFail("Expected the original batch command")
                    }
                    XCTAssertNil(drawing.glyphSource)
                    nested.draw(drawing, shading: shading)
                    withExtendedLifetime(owner) {}
                } else {
                    nested.draw(text, at: CGPoint(x: 3, y: 4), anchor: .topLeading)
                }
            }
        }
        context.fill(Path(viewport), with: .color(.green))
    }

    func testPublicGlyphLayerClipReceivingPreservesCompleteReferencePixels() throws {
        struct Reference: Decodable {
            let scene: Int
            let rgba: Data
        }
        let url = try XCTUnwrap(Bundle.module.url(forResource: "glyph_mask_retained_control", withExtension: "json"))
        let references = try JSONDecoder().decode([Reference].self, from: Data(contentsOf: url))
        XCTAssertEqual(references.count, 8)
        let device = try XCTUnwrap(makeGraphicsDeviceContext())
        let previous = appContext
        appContext = TestAppContext(device)
        defer { appContext = previous }
        for scene in 0..<8 {
            let profile: UInt8 = scene & 4 == 0 ? 0 : 2
            let matrix = scene & 2 == 0 ? CGAffineTransform.identity :
                CGAffineTransform(a: 0.875, b: 0.125, c: -0.125, d: 1, tx: 2.5, ty: -1.25)
            func render(legacy: Bool) throws -> [UInt8] {
                let list = RBDisplayList(viewport: viewport)
                var recording = context(list)
                try publicMask(&recording, legacy: legacy, inverse: scene & 1 != 0)
                let source = list.moveContents()
                let receivingList = RBDisplayList(viewport: viewport)
                receivingList.builder.setProfile(.init(rawValue: profile))
                var receiving = context(receivingList)
                receiving.transform = matrix
                source.draw(in: receiving)
                let received = receivingList.moveContents()
                if !legacy, profile != 0 {
                    let clip = try XCTUnwrap(received.singleItem?.clip?.clip as? GlyphClip)
                    let alpha = (Float(0.61) * Float(Float16(0.6))) * Float(Float16(0.73))
                    XCTAssertEqual(clip.alpha.bitPattern, alpha.bitPattern)
                }
                let buffer = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
                var target = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                    viewport: viewport, contentOffset: .zero, contentScaleFactor: 1,
                    resolution: viewport.size, commandBuffer: buffer))
                target.clear(with: .clear)
                received.draw(in: target)
                let completed = expectation(description: "Glyph mask GPU completion")
                buffer.addCompletedHandler { _ in completed.fulfill() }
                XCTAssertNoThrow(try buffer.commit())
                wait(for: [completed], timeout: 10)
                let data = try XCTUnwrap(device.makeCPUAccessible(texture: target.backdrop))
                return Array(UnsafeRawBufferPointer(start: try XCTUnwrap(data.contents()), count: 32 * 32 * 4))
            }
            let legacy = try render(legacy: true)
            let actual = try render(legacy: false)
            let output = OutputStream.toMemory()
            guard case .success = decompress(input: InputStream(data: references[scene].rgba), output: output, algorithm: .zstd) else {
                return XCTFail("Invalid complete reference")
            }
            let reference = Array(try XCTUnwrap(output.property(forKey: .dataWrittenToMemoryStreamKey) as? Data))
            XCTAssertEqual(actual.count, reference.count)
            let maximum = zip(reference, actual).map { abs(Int($0) - Int($1)) }.max()!
            XCTAssertLessThanOrEqual(maximum, 2, "scene \(scene)")
            let legacyMaximum = zip(reference, legacy).map { abs(Int($0) - Int($1)) }.max()!
            print("GLYPH_CLIP reference scene=\(scene) max=\(maximum) legacy=\(legacyMaximum)")
        }
    }
}
