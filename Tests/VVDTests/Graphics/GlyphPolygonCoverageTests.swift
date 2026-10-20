import Foundation
import XCTest
@testable import VVD

final class GlyphPolygonCoverageTests: XCTestCase {
    private func contour(_ points: [CGPoint]) -> [Font.OutlineCommand] {
        [.move(to: points[0])] + points.dropFirst().map { .line(to: $0) }
    }

    private func rectangle(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat,
                           reversed: Bool = false) -> [Font.OutlineCommand] {
        let points = [CGPoint(x: x, y: y), CGPoint(x: x + width, y: y),
                      CGPoint(x: x + width, y: y + height), CGPoint(x: x, y: y + height)]
        return contour(reversed ? Array(points.reversed()) : points)
    }

    func testOverlappingContoursUseNonzeroFillArea() throws {
        let duplicate = rectangle(0, 0, 0.5, 1) + rectangle(0, 0, 0.5, 1)
        XCTAssertEqual(try XCTUnwrap(GlyphPolygonCoverage.rasterize(duplicate)).bytes, [128])
        let overlap = rectangle(0, 0, 0.75, 1) + rectangle(0.25, 0, 0.75, 1)
        XCTAssertEqual(try XCTUnwrap(GlyphPolygonCoverage.rasterize(overlap)).bytes, [255])
        let hole = rectangle(0, 0, 1, 1) + rectangle(0.25, 0.25, 0.5, 0.5, reversed: true)
        XCTAssertEqual(try XCTUnwrap(GlyphPolygonCoverage.rasterize(hole)).bytes, [191])
        let nested = rectangle(0, 0, 1, 1) + rectangle(0.25, 0.25, 0.5, 0.5)
        XCTAssertEqual(try XCTUnwrap(GlyphPolygonCoverage.rasterize(nested)).bytes, [255])
        let cancelled = rectangle(0, 0, 1, 1) + rectangle(0, 0, 1, 1, reversed: true)
        XCTAssertEqual(try XCTUnwrap(GlyphPolygonCoverage.rasterize(cancelled)).bytes, [0])
    }

    func testCrossingEdgesAndImplicitClosurePreserveArea() throws {
        let bowtie = contour([.zero, CGPoint(x: 1, y: 1), CGPoint(x: 0, y: 1), CGPoint(x: 1, y: 0)])
        XCTAssertEqual(try XCTUnwrap(GlyphPolygonCoverage.rasterize(bowtie)).bytes, [128])
        let diagonal = contour([.zero, CGPoint(x: 2, y: 2), CGPoint(x: 0, y: 2)])
        XCTAssertEqual(try XCTUnwrap(GlyphPolygonCoverage.rasterize(diagonal)).bytes, [255, 128, 128, 0])
        let split = contour([.zero, CGPoint(x: 1, y: 1), CGPoint(x: 2, y: 2), CGPoint(x: 0, y: 2)])
        XCTAssertEqual(try XCTUnwrap(GlyphPolygonCoverage.rasterize(split)).bytes, [255, 128, 128, 0])
    }

    func testFractionalTranslationAndWindingPreservePixelPlacement() throws {
        let positive = try XCTUnwrap(GlyphPolygonCoverage.rasterize(rectangle(0.25, 0.5, 1.5, 1)))
        let negative = try XCTUnwrap(GlyphPolygonCoverage.rasterize(rectangle(-1.75, -2.5, 1.5, 1, reversed: true)))
        XCTAssertEqual(positive.bytes, [96, 96, 96, 96])
        XCTAssertEqual(negative.bytes, positive.bytes)
        XCTAssertEqual([positive.info.left, positive.info.top], [0, 2])
        XCTAssertEqual([negative.info.left, negative.info.top], [-2, -1])
    }

    func testInvalidGeometryAndEmptyContoursRemainDistinct() throws {
        XCTAssertNil(GlyphPolygonCoverage.rasterize([.line(to: .zero)]))
        XCTAssertNil(GlyphPolygonCoverage.rasterize([.move(to: CGPoint(x: CGFloat.infinity, y: 0))]))
        XCTAssertNil(GlyphPolygonCoverage.rasterize([.move(to: .zero),
            .quadCurve(to: CGPoint(x: 1, y: 1), control: .zero)]))
        XCTAssertEqual(try XCTUnwrap(GlyphPolygonCoverage.rasterize([])).bytes, [])
        XCTAssertEqual(try XCTUnwrap(GlyphPolygonCoverage.rasterize([.move(to: .zero)])).bytes, [])
    }
}
