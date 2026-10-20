import Foundation
import XCTest
import VVD

final class TextureFontFacadeTests: XCTestCase {
    private func font() throws -> TextureFont {
        guard let context = makeGraphicsDeviceContext(api: .metal) else {
            throw XCTSkip("Metal graphics device unavailable")
        }
        let resource = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/VUI/Resources/Fonts/Roboto/Roboto-VariableFont_wdth,wght.ttf")
        return try XCTUnwrap(TextureFont(deviceContext: context, path: resource.path))
    }

    func testCopiesPreserveTextureStyleAndOwnIndependentAtlases() throws {
        let original = try font()
        original.setPointSize(23.375, dpi: (96, 144))
        XCTAssertTrue(original.setVariationCoordinates([0x7767_6874: 530, 0x7764_7468: 90]))
        original.boldStrength = 0.75
        original.outlineThickness = 0.5
        original.isKerningEnabled = false
        original.isColorEnabled = false
        let first = try XCTUnwrap(original.glyphData(for: "A"))
        let firstTexture = try XCTUnwrap(first.texture)

        let copy = try XCTUnwrap(original.copy() as? TextureFont)
        XCTAssertTrue(copy.deviceContext === original.deviceContext)
        XCTAssertTrue(copy.source === original.source)
        XCTAssertEqual(copy.pointSize, original.pointSize)
        XCTAssertEqual(copy.dpi.x, original.dpi.x)
        XCTAssertEqual(copy.dpi.y, original.dpi.y)
        XCTAssertEqual(copy.variationCoordinates, original.variationCoordinates)
        XCTAssertEqual(copy.boldStrength, original.boldStrength)
        XCTAssertEqual(copy.outlineThickness, original.outlineThickness)
        XCTAssertFalse(copy.isKerningEnabled)
        XCTAssertFalse(copy.isColorEnabled)
        let copied = try XCTUnwrap(copy.glyphData(for: "A"))
        XCTAssertEqual(copied.advance, first.advance)
        XCTAssertEqual(copied.offset, first.offset)
        XCTAssertEqual(copied.frame, first.frame)
        XCTAssertFalse(try XCTUnwrap(copied.texture) === firstTexture)

        copy.pointSize = 31
        copy.boldStrength = 1.5
        XCTAssertTrue(copy.setVariationCoordinates([0x7767_6874: 700]))
        XCTAssertEqual(original.pointSize, 23.375)
        XCTAssertEqual(original.boldStrength, 0.75)
        XCTAssertEqual(original.variationCoordinates[0x7767_6874], 530)
        XCTAssertTrue(try XCTUnwrap(original.glyphData(for: "A")?.texture) === firstTexture)
    }

    func testFontAndTextureMutationsInvalidateTheSameGlyphCache() throws {
        let font = try font()
        font.pointSize = 19
        let changes: [(TextureFont) -> Void] = [
            { $0.pointSize = 21 },
            { $0.dpi = (96, 144) },
            { $0.setPointSize(22, dpi: (72, 72)) },
            { XCTAssertTrue($0.setVariationCoordinates([0x7767_6874: 600])) },
            { $0.isBitmapPreferred = true },
            { $0.isKerningEnabled = false },
            { $0.isColorEnabled = false },
            { $0.boldStrength = 0.5 },
            { $0.outlineThickness = 0.5 },
            { $0.clearCache() }
        ]
        for (index, change) in changes.enumerated() {
            let previous = try XCTUnwrap(font.glyphData(for: "A")?.texture)
            XCTAssertTrue(try XCTUnwrap(font.glyphData(for: "A")?.texture) === previous)
            change(font)
            let updated = try XCTUnwrap(font.glyphData(for: "A")?.texture)
            XCTAssertFalse(updated === previous, "mutation \(index)")
            XCTAssertTrue(try XCTUnwrap(font.glyphData(for: "A")?.texture) === updated)
        }
    }
}
