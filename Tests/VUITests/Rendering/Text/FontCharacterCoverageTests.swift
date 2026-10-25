import Foundation
import XCTest
import VVD
@testable import VUI

final class FontCharacterCoverageTests: XCTestCase {
    private struct CoverageSample: Decodable {
        let name: String
        let operations: [[UInt32]]
        let characters: [[UInt32]]
    }

    private struct RegisteredSample: Decodable {
        let name: String
        let sha256: String
        let operations: [[UInt32]]
        let characters: [[UInt32]]
        let languages: [String]
        let expected: Bool
        let connected: Bool
    }

    private struct Padding: Decodable { let trailingPadding: Int }

    private func fixture<T: Decodable>(_ name: String, as: T.Type = T.self) throws -> T {
        let url = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: "json"))
        return try JSONDecoder().decode(T.self, from: Data(contentsOf: url))
    }

    private func completeRanges(_ coverage: FontCharacterCoverage) -> [[UInt32]] {
        var result: [[UInt32]] = []
        var start: UInt32?
        for value: UInt32 in 0...0x110000 {
            if coverage.contains(value) {
                if start == nil { start = value }
            } else if let first = start {
                result.append([first, value - 1])
                start = nil
            }
        }
        return result
    }

    func testOrderedReceiverPreservesCompleteNativeCharacterSets() throws {
        let samples: [CoverageSample] = try fixture("glyph_font_characters")
        XCTAssertEqual(samples.count, 732)
        for sample in samples {
            let operations = sample.operations.map {
                FontUnicodeRanges.CharacterOperation(range: .init(first: $0[1], count: $0[2]),
                                                     removal: $0[0] != 0)
            }
            let coverage = try FontCharacterCoverage(operations: operations)
            XCTAssertEqual(completeRanges(coverage), sample.characters, sample.name)
        }
    }

    func testRegisteredMetadataUsesFixedExemplarsAndOrderedCharacters() throws {
        let samples: [RegisteredSample] = try fixture("glyph_registered_languages")
        let fonts: [GlyphFontFixture] = try fixture("glyph_registered_font_sources")
        let padding: [Padding] = try fixture("glyph_registered_font_sources")
        XCTAssertEqual(samples.count, 6)
        for sample in samples {
            let index = try XCTUnwrap(fonts.firstIndex { $0.name == sample.name })
            var data = try fonts[index].data()
            data.append(contentsOf: repeatElement(UInt8(0), count: padding[index].trailingPadding))
            XCTAssertEqual(SHA256.hash(data: data).string, sample.sha256)
            let font = try XCTUnwrap(VVD.Font(data: data))
            let backend = try XCTUnwrap(GlyphFont(snapshot: font))
            let cmap = try XCTUnwrap(backend.tableData(for: 0x636d_6170))
            let maxp = try FontTableBytes(XCTUnwrap(backend.tableData(for: 0x6d61_7870)))
            let parsed = try FontUnicodeRanges(cmap: cmap, glyphLimit: maxp.u16(4))
            XCTAssertEqual(parsed.characterOperations.map {
                [UInt32($0.removal ? 1 : 0), $0.range.first, $0.range.count]
            }, sample.operations, sample.name)
            let coverage = try FontCharacterCoverage(operations: parsed.characterOperations)
            XCTAssertEqual(completeRanges(coverage), sample.characters, sample.name)
            let languages = FontDesignLanguages(coverage: coverage)
            XCTAssertEqual(languages.identifiers, sample.languages, sample.name)
            XCTAssertEqual(languages.supportsConnectedScript, sample.connected, sample.name)
            var selected = SelectedFont(supplied: font, syntheticWeight: 0)
            selected.descriptor.construction = .registered
            let provider = RBGlyphFont.Provider(font: font, scale: 2, descriptor: selected.descriptor)
            let input = try XCTUnwrap(provider.value)
            XCTAssertEqual(input.shouldDrawBitmapRuns, sample.expected, sample.name)
            XCTAssertTrue(provider.value?.font === input.font)
            XCTAssertNil(FontBitmapRuns.classify(backend, postScriptName: font.postScriptName,
                                                 construction: .supplied))
            selected.descriptor.isSystemFont = true
            XCTAssertEqual(try XCTUnwrap(RBGlyphFont.Provider(
                font: font, scale: 2, descriptor: selected.descriptor).value).shouldDrawBitmapRuns,
                sample.expected, "Fallback role does not change construction provenance.")
        }
    }
}
