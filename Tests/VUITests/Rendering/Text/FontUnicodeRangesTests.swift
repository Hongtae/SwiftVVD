import Foundation
import XCTest
import VVD
@testable import VUI

final class FontUnicodeRangesTests: XCTestCase {
    private struct Sample: Decodable {
        let name: String
        let cmap: Data
        let glyphLimit: UInt16
        let words: [UInt32]
        let selected: Int
        let format: UInt16
        let ranges: [[UInt32]]
    }

    func testCompleteRangeWordsAndOrderedOperands() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "glyph_font_ranges", withExtension: "json"))
        let samples = try JSONDecoder().decode([Sample].self, from: Data(contentsOf: url))
        XCTAssertEqual(samples.count, 749)
        for sample in samples {
            let result = try FontUnicodeRanges(cmap: sample.cmap, glyphLimit: sample.glyphLimit)
            XCTAssertEqual(result.words, SIMD4(sample.words), sample.name)
            XCTAssertEqual(result.selectedSubtable, sample.selected, sample.name)
            XCTAssertEqual(result.format, sample.format, sample.name)
            XCTAssertEqual(result.ranges.map { [$0.first, $0.count] }, sample.ranges, sample.name)
        }
    }

    func testTruncatedTablesFailWithoutPublishingPartialRanges() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "glyph_font_ranges", withExtension: "json"))
        let samples = try JSONDecoder().decode([Sample].self, from: Data(contentsOf: url))
        for format: UInt16 in [4, 6, 12, 13] {
            let sample = try XCTUnwrap(samples.first { $0.format == format && $0.name.hasPrefix("range-") })
            for count in 0..<sample.cmap.count {
                XCTAssertThrowsError(try FontUnicodeRanges(cmap: sample.cmap.prefix(count),
                                                          glyphLimit: sample.glyphLimit),
                                     "\(sample.name) length=\(count)")
            }
        }
    }

    func testTableSnapshotSurvivesPathReplacementAndCallerMutation() throws {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { root.deleteLastPathComponent() }
        let source = root.appendingPathComponent("Sources/VUI/Resources/Fonts/Roboto/Roboto-VariableFont_wdth,wght.ttf")
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".ttf")
        defer { try? FileManager.default.removeItem(at: path) }
        try Data(contentsOf: source).write(to: path)
        let font = try XCTUnwrap(VVD.Font(path: path.path))
        let snapshot = try XCTUnwrap(GlyphFont(snapshot: font))
        let cmap = try XCTUnwrap(snapshot.tableData(for: 0x636d_6170))
        font.setPointSize(81, dpi: (96, 144))
        try Data([0, 1, 2, 3]).write(to: path, options: .atomic)
        XCTAssertEqual(snapshot.tableData(for: 0x636d_6170), cmap)
        var modified = cmap
        modified.resetBytes(in: 0..<modified.count)
        XCTAssertEqual(snapshot.tableData(for: 0x636d_6170), cmap)
        XCTAssertNil(snapshot.tableData(for: 0))
        DispatchQueue.concurrentPerform(iterations: 16) { _ in
            XCTAssertEqual(snapshot.tableData(for: 0x636d_6170), cmap)
        }
    }
}
