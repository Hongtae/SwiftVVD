import Foundation
import XCTest
import VVD

final class FontOutlineSourceTests: XCTestCase {
    private func resource(_ name: String) -> URL {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<4 { root.deleteLastPathComponent() }
        return root.appendingPathComponent("Sources/VUI/Resources/Fonts/\(name)")
    }

    func testUnsupportedConfigurationAndMalformedSupportedDataRemainDistinct() throws {
        let input = try Data(contentsOf: resource("NotoSans/NotoSans-VariableFont_wdth,wght.ttf"))
        func altered(_ edit: (inout [UInt8], Int) -> Void) throws -> Font {
            var bytes = Array(input)
            func uint16(_ p: Int) -> Int { Int(bytes[p]) << 8 | Int(bytes[p + 1]) }
            func uint32(_ p: Int) -> Int { uint16(p) << 16 | uint16(p + 2) }
            let entry = try XCTUnwrap((0..<uint16(4)).map { 12 + $0 * 16 }.first {
                Array(bytes[$0..<($0 + 4)]) == Array("fvar".utf8)
            })
            let offset = uint32(entry + 8)
            edit(&bytes, offset)
            return try XCTUnwrap(Font(data: Data(bytes)))
        }
        let unsupported = try altered { bytes, offset in
            bytes[offset] = 0
            bytes[offset + 1] = 2
        }
        XCTAssertNotNil(unsupported.designGlyphBounds(at: 36))
        XCTAssertNil(try unsupported.glyphOutlineSource())
        let malformed = try altered { bytes, offset in
            bytes[offset + 10] = 0
            bytes[offset + 11] = 19
        }
        XCTAssertThrowsError(try malformed.glyphOutlineSource())
    }

    func testSnapshotSurvivesFaceMutationAndRetainsItsLoadedSource() throws {
        for name in ["NotoSans/NotoSans-VariableFont_wdth,wght.ttf",
                     "NotoSansCJK/NotoSansCJK-VF.otf.ttc"] {
            let font = try XCTUnwrap(Font(path: resource(name).path))
            let originalSize = font.pointSize
            let originalCoordinates = font.variationCoordinates
            let source = try XCTUnwrap(font.glyphOutlineSource())
            let original = try source.outline(at: 36).elements
            XCTAssertEqual(font.pointSize, originalSize)
            XCTAssertEqual(font.variationCoordinates, originalCoordinates)
            let selected = Dictionary(uniqueKeysWithValues: font.variationAxes.map { ($0.tag, $0.maximumValue) })
            XCTAssertTrue(font.setVariationCoordinates(selected))
            font.setPointSize(43.75, dpi: (96, 120))
            let changed = try XCTUnwrap(font.glyphOutlineSource())
            XCTAssertNotEqual(try changed.outline(at: 36).elements, original)
            XCTAssertEqual(try source.outline(at: 36).elements, original)
        }
    }

    func testEmptyGlyphAndInvalidGlyphRemainDistinct() throws {
        for name in ["NotoSans/NotoSans-VariableFont_wdth,wght.ttf",
                     "NotoSansCJK/NotoSansCJK-VF.otf.ttc"] {
            let font = try XCTUnwrap(Font(path: resource(name).path))
            let source = try XCTUnwrap(font.glyphOutlineSource())
            let space = try XCTUnwrap(font.glyphMetrics(for: " ")).index
            XCTAssertTrue(try source.outline(at: space).elements.isEmpty)
            XCTAssertEqual(try source.outline(at: space).controlBounds, .zero)
            XCTAssertThrowsError(try source.outline(at: UInt32.max))
            // A bad request cannot mutate later reads on the snapshot.
            XCTAssertFalse(try source.outline(at: 36).elements.isEmpty)
        }
    }

    func testConcurrentSnapshotReadsDoNotAccessTheMutableFace() throws {
        let font = try XCTUnwrap(Font(path: resource(
            "NotoSans/NotoSans-VariableFont_wdth,wght.ttf").path))
        let source = try XCTUnwrap(font.glyphOutlineSource())
        let expected = try source.outline(at: 36).elements
        DispatchQueue.concurrentPerform(iterations: 32) { iteration in
            if iteration.isMultiple(of: 2) { font.setPointSize(CGFloat(iteration + 12), dpi: (72, 72)) }
            do { XCTAssertEqual(try source.outline(at: 36).elements, expected) }
            catch { XCTFail("Immutable source read failed: \(error)") }
        }
    }
}
