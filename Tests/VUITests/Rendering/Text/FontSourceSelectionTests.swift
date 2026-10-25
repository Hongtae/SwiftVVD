import Foundation
import XCTest
import VVD
@testable import VUI

final class FontSourceSelectionTests: XCTestCase {
    private struct Sample: Decodable {
        let expected: Bool
        let trailingPadding: Int
    }

    func testDirectSourcesUseCmapRatherThanDeclaredRanges() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "glyph_font_sources", withExtension: "json"))
        let bytes = try Data(contentsOf: url)
        let fonts = try JSONDecoder().decode([GlyphFontFixture].self, from: bytes)
        let samples = try JSONDecoder().decode([Sample].self, from: bytes)
        XCTAssertEqual(fonts.count, 6)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for (fixture, sample) in zip(fonts, samples) {
            var data = try fixture.data()
            XCTAssertTrue((0...3).contains(sample.trailingPadding))
            data.append(contentsOf: repeatElement(UInt8(0), count: sample.trailingPadding))
            XCTAssertEqual(SHA256.hash(data: data).string, fixture.sha256, fixture.name)
            let path = folder.appendingPathComponent(fixture.name + ".ttf")
            try data.write(to: path)
            for file in [false, true] {
                let font = try XCTUnwrap(file ? VVD.Font(path: path.path) : VVD.Font(data: data))
                let snapshot = try XCTUnwrap(GlyphFont(snapshot: font))
                XCTAssertEqual(FontBitmapRuns.classify(snapshot, postScriptName: font.postScriptName,
                                                      construction: .direct),
                               sample.expected, fixture.name)
                var selected = SelectedFont(supplied: font, syntheticWeight: 0)
                selected.descriptor.construction = .direct
                let provider = RBGlyphFont.Provider(font: font, scale: 2, descriptor: selected.descriptor)
                let input = try XCTUnwrap(provider.value)
                XCTAssertEqual(input.shouldDrawBitmapRuns, sample.expected, fixture.name)
                XCTAssertTrue(provider.value?.font === input.font)
                let source = RBGlyphSource(font: input.font, glyphs: [36, 36],
                    positions: [.zero, .zero], transform: .identity,
                    dilationVector: SIMD2(repeating: 0.027666665613651276),
                    shouldDrawBitmapRuns: try XCTUnwrap(input.shouldDrawBitmapRuns))
                let heap = RBHeap.Storage.make(inlineCapacity: 256)
                let coverage = source.makeCoverage(in: heap)
                XCTAssertEqual(coverage.flags & 1 != 0, sample.expected, fixture.name)
                XCTAssertEqual(coverage.copy(in: heap).flags, coverage.flags, fixture.name)
            }
        }
    }

    func testConstructionProvenanceSurvivesSizeCopies() throws {
        guard let device = makeGraphicsDeviceContext() else { throw XCTSkip("Graphics device unavailable") }
        let context = StyleTestAppContext(graphicsDeviceContext: device)
        var environment = EnvironmentValues()
        environment.defaultFontRenderingMode = .bitmap()
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { root.deleteLastPathComponent() }
        let url = root.appendingPathComponent("Sources/VUI/Resources/Fonts/Roboto/Roboto-VariableFont_wdth,wght.ttf")
        let inputs: [(VUI.Font, SelectedFont.Construction, Bool?)] = [
            (.file(url, size: 23), .direct, false),
            (.data(try Data(contentsOf: url), size: 23), .direct, false),
            (.custom("Roboto-Regular", size: 23), .registered, true)
        ]
        for (font, construction, flag) in inputs {
            let resource = font.platformFont(in: environment.fontResolutionContext)
            let face = try XCTUnwrap(resource.provider.makeTypeface(context, dpi: 72) as? TextureTypeface)
            let selected = try XCTUnwrap(face.selectedFont)
            XCTAssertEqual(selected.descriptor.construction, construction)
            XCTAssertEqual(try XCTUnwrap(face.glyphSourceInput).shouldDrawBitmapRuns, flag)
            let copy = try XCTUnwrap(face.withSize(31))
            XCTAssertEqual(copy.selectedFont?.descriptor.construction, construction)
            XCTAssertEqual(try XCTUnwrap(copy.glyphSourceInput).shouldDrawBitmapRuns, flag)
        }
    }
}
