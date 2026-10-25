import Foundation
import XCTest
@testable import VVD
@testable import VUI

final class RBGlyphSourceRasterTests: XCTestCase {
    private struct Fixture: Decodable {
        struct Sample: Decodable {
            struct Request: Decodable {
                let kind: Int
                let glyph: UInt32
                let affine: [Double]
                let phase: [Double]
                let dilation: [Double]
            }
            let request: Request
            let source: [[Double]]
            let polygon: [[Double]]
            let header: [UInt32]
            let bytes: [UInt8]
        }
        let version: Int
        let fontSHA256: String
        let fontPath: String
        let cases: [Sample]
    }

    private func load() throws -> (Fixture, VVD.Font) {
        let fixture = try JSONDecoder().decode(Fixture.self, from: Data(contentsOf:
            XCTUnwrap(Bundle.module.url(forResource: "glyph_source_raster", withExtension: "json"))))
        XCTAssertEqual(fixture.version, 1)
        XCTAssertEqual(fixture.cases.count, 144)
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { root.deleteLastPathComponent() }
        let path = root.appendingPathComponent("Sources/VUI/Resources/Fonts/\(fixture.fontPath)")
        let data = try Data(contentsOf: path)
        XCTAssertEqual(SHA256.hash(data: data).string, fixture.fontSHA256)
        return (fixture, try XCTUnwrap(VVD.Font(data: data)))
    }

    private func elements(_ rows: [[Double]]) -> [GlyphOutlineSource.Element] {
        rows.map { row in
            func point(_ index: Int) -> CGPoint { CGPoint(x: row[index], y: row[index + 1]) }
            switch Int(row[0]) {
            case 0: return .move(point(1))
            case 1: return .line(point(1))
            case 2: return .quad(point(3), point(1))
            case 3: return .cubic(point(5), point(1), point(3))
            default: return .close
            }
        }
    }

    private func check(_ bitmap: GlyphOutlineRasterizer.Bitmap, _ sample: Fixture.Sample,
                       index: Int, maximum: Int = 1) {
        let info = bitmap.info
        let h = sample.header
        XCTAssertEqual(info.left, Int(Int32(bitPattern: h[2])), "case \(index)")
        XCTAssertEqual(info.top, Int(Int32(bitPattern: h[3])), "case \(index)")
        XCTAssertEqual(info.width, h[4], "case \(index)")
        XCTAssertEqual(info.rows, h[5], "case \(index)")
        XCTAssertEqual(bitmap.bytes.count, sample.bytes.count, "case \(index)")
        let difference = zip(bitmap.bytes, sample.bytes).map { abs(Int($0) - Int($1)) }.max() ?? 0
        XCTAssertLessThanOrEqual(difference, maximum, "case \(index)")
    }

    private func export(_ bitmap: GlyphOutlineRasterizer.Bitmap, index: Int, group: String) throws {
        guard let path = ProcessInfo.processInfo.environment["VVD_GLYPH_RASTER_EXPORT"] else { return }
        let root = URL(fileURLWithPath: path).appendingPathComponent(group)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let info = bitmap.info
        let values: [String: Any] = ["left": info.left, "top": info.top,
            "width": info.width, "rows": info.rows, "bytes": bitmap.bytes]
        try JSONSerialization.data(withJSONObject: values, options: [.sortedKeys])
            .write(to: root.appendingPathComponent("\(index).json"))
    }

    func testOriginalSourceToBitmapAndAdditionalGlyphPhaseInputs() throws {
        let (fixture, font) = try load()
        let input = try XCTUnwrap(RBGlyphFont.snapshot(font: font, scale: 1))
        let source = try XCTUnwrap(font.glyphOutlineSource())
        // Later mutations cannot change the CPU font's selected source or size.
        font.setPointSize(80, dpi: (144, 144))
        XCTAssertTrue(font.setVariationCoordinates([0x7767_6874: 900]))
        var checked = 0
        for (index, sample) in fixture.cases.enumerated() where sample.request.kind == 0 {
            let r = sample.request
            let a = r.affine
            let path = try XCTUnwrap(GlyphOutlineRasterizer.pixelPath(
                source.outline(at: r.glyph & 0xffff), unitsPerEm: 1000,
                linear: SIMD4(a[0], a[1], a[2], a[3]), phase: SIMD2(r.phase[0], r.phase[1])))
            XCTAssertEqual(path, elements(sample.source), "source case \(index)")
            let bitmap = try XCTUnwrap(input.font.bitmap(for: r.glyph,
                linear: SIMD4(a[0], a[1], a[2], a[3]), phase: SIMD2(r.phase[0], r.phase[1]),
                dilation: SIMD2(r.dilation[0], r.dilation[1])), "case \(index)")
            check(bitmap, sample, index: index)
            try export(bitmap, index: index, group: "source")
            checked += 1
        }
        XCTAssertEqual(checked, 90)
    }

    func testCompletePreparedPolygonsAndFixedAllocationControls() throws {
        let (fixture, _) = try load()
        var empty = 0
        for (index, sample) in fixture.cases.enumerated() {
            let r = sample.request
            let a = r.affine
            let linear = SIMD4(a[0], a[1], a[2], a[3])
            let dilation = SIMD2(r.dilation[0], r.dilation[1])
            let hint: GlyphOutlineRasterizer.Metrics? = r.glyph & 0xff00_0000 == 0 ?
                .init(unitsPerEm: 1000, lowerTop: 546, upperTop: 714, fontTop: 1067, stem: 0) : nil
            let path = elements(sample.source)
            let polygon = try XCTUnwrap(GlyphOutlineRasterizer.preparePixels(
                path, linear: linear, dilation: dilation, hint: hint))
            XCTAssertEqual(polygon, elements(sample.polygon), "case \(index)")
            let bitmap = try XCTUnwrap(GlyphOutlineRasterizer.rasterizePixels(
                path, linear: linear, dilation: dilation, hint: hint))
            check(bitmap, sample, index: index)
            try export(bitmap, index: index, group: "pixels")
            if bitmap.info.width == 0 { empty += 1 }
        }
        XCTAssertEqual(empty, 32)
    }

    func testInvalidRequestsRemainDistinctFromEmptyGlyphs() throws {
        let (_, font) = try load()
        let input = try XCTUnwrap(RBGlyphFont.snapshot(font: font, scale: 1))
        let linear = SIMD4<Double>(12, 0, 0, 12)
        XCTAssertNil(input.font.bitmap(for: 0xffff, linear: linear, phase: .zero, dilation: .zero))
        XCTAssertNil(input.font.bitmap(for: 36, linear: linear,
                                       phase: SIMD2(.infinity, 0), dilation: .zero))
        XCTAssertNil(GlyphOutlineRasterizer.rasterizePixels([.line(.zero)],
            linear: linear, dilation: .zero, hint: nil))
        let invalidPaths: [[GlyphOutlineSource.Element]] = [
            [.line(.zero)], [.move(CGPoint(x: CGFloat.nan, y: 0))],
            [.move(.zero), .line(CGPoint(x: CGFloat.infinity, y: 0))],
            [.move(CGPoint(x: 1e20, y: 0))]
        ]
        for path in invalidPaths {
            XCTAssertNil(GlyphOutlineRasterizer.rasterize(
                .init(elements: path, quadraticContours: nil), unitsPerEm: 1000,
                linear: linear, phase: .zero, dilation: .zero, hint: nil))
        }
        let space = try XCTUnwrap(input.font.bitmap(for: 3, linear: linear, phase: .zero, dilation: .zero))
        XCTAssertTrue(space.bytes.isEmpty)
        XCTAssertEqual(space.info.width, 0)
        XCTAssertNotNil(input.font.bitmap(for: 36, linear: linear, phase: .zero, dilation: .zero))
    }
}
