import Foundation
import XCTest
import VVD

final class FontGlyphNameTests: XCTestCase {
    private func resource(_ name: String) -> URL {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<4 { root.deleteLastPathComponent() }
        return root.appendingPathComponent("Sources/VUI/Resources/Fonts").appendingPathComponent(name)
    }

    func testStoredNamesRemainSeparateFromCharacterLookupAndFontState() throws {
        let url = resource("NotoSans/NotoSans-VariableFont_wdth,wght.ttf")
        for memory in [false, true] {
            let font = try XCTUnwrap(memory ? Font(data: Data(contentsOf: url)) : Font(path: url.path))
            font.setPointSize(12.375, dpi: (x: 96, y: 120))
            let before = font.glyphMetrics(for: "o")
            let size = font.pointSize
            let dpi = font.dpi
            let coordinates = font.variationCoordinates
            XCTAssertEqual(font.glyphIndex(named: "o"), 82)
            XCTAssertEqual(font.glyphIndex(named: "X"), 59)
            XCTAssertEqual(font.glyphIndex(named: ".notdef"), 0)
            XCTAssertEqual(font.glyphIndex(named: "missing.glyph.name"), 0)
            XCTAssertEqual(font.glyphIndex(named: ""), 0)
            XCTAssertEqual(font.glyphIndex(named: "o\0X"), 0)
            XCTAssertEqual(font.pointSize, size)
            XCTAssertEqual(font.dpi.x, dpi.x)
            XCTAssertEqual(font.dpi.y, dpi.y)
            XCTAssertEqual(font.variationCoordinates, coordinates)
            let after = font.glyphMetrics(for: "o")
            XCTAssertEqual(after?.index, before?.index)
            XCTAssertEqual(after?.advance, before?.advance)
            XCTAssertEqual(after?.bearing, before?.bearing)
            XCTAssertEqual(try XCTUnwrap(font.copy()).glyphIndex(named: "o"), 82)
        }
    }

    func testFacesWithoutStoredNamesDoNotSynthesizeCharacterGlyphs() throws {
        for name in ["Roboto/Roboto-VariableFont_wdth,wght.ttf", "NotoSansCJK/NotoSansCJK-VF.otf.ttc"] {
            let font = try XCTUnwrap(Font(path: resource(name).path))
            XCTAssertGreaterThan(try XCTUnwrap(font.glyphMetrics(for: "o")).index, 0)
            XCTAssertGreaterThan(try XCTUnwrap(font.glyphMetrics(for: "X")).index, 0)
            XCTAssertEqual(font.glyphIndex(named: "o"), 0)
            XCTAssertEqual(font.glyphIndex(named: "X"), 0)
        }
    }
}
