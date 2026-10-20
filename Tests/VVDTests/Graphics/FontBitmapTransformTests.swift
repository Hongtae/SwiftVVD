import Foundation
import XCTest
import VVD

final class FontBitmapTransformTests: XCTestCase {
    private struct Bitmap: Equatable {
        let bytes: [UInt8]
        let left: Int
        let top: Int
        let width: Int
        let height: Int
        let advance: CGSize
        let bearing: CGPoint
        let size: CGSize
    }

    private func font() throws -> Font {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<4 { root.deleteLastPathComponent() }
        let url = root.appendingPathComponent("Sources/VUI/Resources/Fonts/NotoSans/NotoSans-VariableFont_wdth,wght.ttf")
        let font = try XCTUnwrap(Font(path: url.path))
        font.setPointSize(23, dpi: (72, 72))
        return font
    }

    private func bitmap(_ font: Font, index: UInt32, transform: AffineTransform2? = nil,
                        embolden: CGFloat = 0, outline: CGFloat = 0) -> Bitmap? {
        var result: Bitmap?
        let capture: ([UInt8], Font.GlyphMetrics, Font.BitmapInfo, Font.SizeMetrics) -> Void = {
            bytes, metrics, info, _ in
            XCTAssertGreaterThan(font.pointSize, 0, "The callback must run outside the face lock.")
            result = Bitmap(bytes: bytes, left: info.left, top: info.top,
                width: Int(info.width), height: Int(info.rows), advance: metrics.advance,
                bearing: metrics.bearing, size: metrics.size)
        }
        let succeeded: Bool
        if let transform {
            succeeded = font.withGlyphBitmap(at: index, embolden: embolden, outline: outline,
                                             transform: transform, capture)
        } else {
            succeeded = font.withGlyphBitmap(at: index, embolden: embolden, outline: outline, capture)
        }
        XCTAssertEqual(succeeded, result != nil)
        return result
    }

    func testIdentityAndIntegerTranslationPreserveCoverageAndLayoutMetrics() throws {
        let font = try font()
        let index = try XCTUnwrap(font.glyphMetrics(for: "B")).index
        for style: (CGFloat, CGFloat) in [(0, 0), (0.25, 0.5)] {
            let original = try XCTUnwrap(bitmap(font, index: index, embolden: style.0, outline: style.1))
            XCTAssertFalse(original.bytes.isEmpty)
            XCTAssertEqual(bitmap(font, index: index, transform: .identity,
                                  embolden: style.0, outline: style.1), original)
            let moved = try XCTUnwrap(bitmap(font, index: index,
                transform: .init(x: 3, y: -2), embolden: style.0, outline: style.1))
            XCTAssertEqual(moved.bytes, original.bytes)
            XCTAssertEqual(moved.left, original.left + 3)
            XCTAssertEqual(moved.top, original.top - 2)
            XCTAssertEqual(moved.width, original.width)
            XCTAssertEqual(moved.height, original.height)
            XCTAssertEqual(moved.advance, original.advance)
            XCTAssertEqual(moved.bearing, original.bearing)
            XCTAssertEqual(moved.size, original.size)
            XCTAssertEqual(bitmap(font, index: index, embolden: style.0, outline: style.1), original)
        }
    }

    func testFractionalPhaseAndRotationAffectOnlyRasterOutput() throws {
        let font = try font()
        let index = try XCTUnwrap(font.glyphMetrics(for: "B")).index
        let before = try XCTUnwrap(bitmap(font, index: index))
        let coordinates = font.variationCoordinates
        let size = font.pointSize
        let dpi = font.dpi
        let fractional = try XCTUnwrap(bitmap(font, index: index, transform: .init(x: 0.25, y: 0)))
        XCTAssertNotEqual(fractional.bytes, before.bytes)
        XCTAssertEqual(fractional.advance, before.advance)
        let rotated = try XCTUnwrap(bitmap(font, index: index,
            transform: .init(basis: Matrix2(0, 1, -1, 0))))
        XCTAssertEqual(rotated.width, before.height)
        XCTAssertEqual(rotated.height, before.width)
        XCTAssertEqual(rotated.left, -before.top)
        XCTAssertEqual(rotated.top, before.left + before.width)
        var expected = [UInt8](repeating: 0, count: before.bytes.count)
        for row in 0..<before.height {
            for column in 0..<before.width {
                expected[(before.width - 1 - column) * before.height + row] =
                    before.bytes[row * before.width + column]
            }
        }
        // Scanline integration can round differently after rotation. Check
        // fully covered/outside pixels and total area as well as the exact box.
        for (actual, reference) in zip(rotated.bytes, expected)
            where reference == 0 || reference == 255 {
            XCTAssertEqual(actual > 127, reference > 127)
        }
        let originalArea = before.bytes.reduce(0) { $0 + Int($1) }
        let rotatedArea = rotated.bytes.reduce(0) { $0 + Int($1) }
        XCTAssertLessThanOrEqual(abs(originalArea - rotatedArea), 255)
        XCTAssertEqual(rotated.advance, before.advance)
        XCTAssertEqual(bitmap(font, index: index), before)
        XCTAssertEqual(font.variationCoordinates, coordinates)
        XCTAssertEqual(font.pointSize, size)
        XCTAssertEqual(font.dpi.x, dpi.x)
        XCTAssertEqual(font.dpi.y, dpi.y)
    }

    func testInvalidInputsDoNotCallBackOrChangeLaterRasterization() throws {
        let font = try font()
        let index = try XCTUnwrap(font.glyphMetrics(for: "B")).index
        let before = try XCTUnwrap(bitmap(font, index: index))
        let invalid: [AffineTransform2] = [
            .init(x: Double.infinity, y: 0), .init(x: 1e10, y: 0),
            .init(basis: Matrix2(.nan, 0, 0, 1)),
            .init(basis: Matrix2(32768, 0, 0, 1))
        ]
        for transform in invalid {
            XCTAssertNil(bitmap(font, index: index, transform: transform))
        }
        XCTAssertNil(bitmap(font, index: UInt32.max, transform: .identity))
        XCTAssertNil(bitmap(font, index: index, transform: .identity, embolden: .nan))
        XCTAssertEqual(bitmap(font, index: index), before)
    }

    func testFixedBitmapFontRejectsTheOutlineTransformWithoutChangingItsBitmap() throws {
        let bdf = """
        STARTFONT 2.1
        FONT -misc-Raster-medium-r-normal--8-80-75-75-c-80-iso10646-1
        SIZE 8 75 75
        FONTBOUNDINGBOX 8 8 0 0
        STARTPROPERTIES 2
        FONT_ASCENT 8
        FONT_DESCENT 0
        ENDPROPERTIES
        CHARS 1
        STARTCHAR A
        ENCODING 65
        SWIDTH 1000 0
        DWIDTH 8 0
        BBX 8 8 0 0
        BITMAP
        18
        24
        42
        7E
        42
        42
        42
        00
        ENDCHAR
        ENDFONT

        """
        let font = try XCTUnwrap(Font(data: Data(bdf.utf8)))
        font.setPointSize(8, dpi: (75, 75))
        let index = try XCTUnwrap(font.glyphMetrics(for: "A")).index
        let before = try XCTUnwrap(bitmap(font, index: index))
        XCTAssertFalse(before.bytes.isEmpty)
        XCTAssertNil(bitmap(font, index: index, transform: .identity))
        XCTAssertEqual(bitmap(font, index: index), before)
    }
}
