import Foundation
import XCTest
import VVD
@testable import VUI

final class RBGlyphSourceMetricsTests: XCTestCase {
    private struct Fixture: Decodable {
        struct FontInput: Decodable {
            let name: String
            let path: String
            let sha256: String
        }
        struct Profile: Decodable {
            struct Sample: Decodable {
                let glyph: UInt16
                let bounds: [Double]
            }
            let font: String
            let selection: Int
            let coordinates: [Double]
            let unitsPerEm: Int
            let samples: [Sample]
        }
        let version: Int
        let fonts: [FontInput]
        let profiles: [Profile]
    }

    private func check(names: Set<String>) throws {
        let url = try XCTUnwrap(Bundle.module.url(
            forResource: "glyph_source_metrics", withExtension: "json"))
        let fixture = try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: url))
        XCTAssertEqual(fixture.version, 1)
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { root.deleteLastPathComponent() }
        root.appendPathComponent("Sources/VUI/Resources/Fonts")
        for source in fixture.fonts where names.contains(source.name) {
            let path = root.appendingPathComponent(source.path)
            XCTAssertEqual(SHA256.hash(data: try Data(contentsOf: path)).string, source.sha256)
            let font = try XCTUnwrap(VVD.Font(path: path.path))
            let axes = font.variationAxes
            for profile in fixture.profiles where profile.font == source.name {
                XCTAssertEqual(axes.count, profile.coordinates.count)
                let coordinates = Dictionary(uniqueKeysWithValues: zip(axes, profile.coordinates).map {
                    ($0.tag, CGFloat($1))
                })
                XCTAssertTrue(font.setVariationCoordinates(coordinates))
                XCTAssertEqual(font.designMetrics?.unitsPerEM, profile.unitsPerEm)
                let input = try XCTUnwrap(RBGlyphFont.snapshot(font: font, scale: 1))
                let glyphs = profile.samples.map(\.glyph)
                let actual = input.font.metrics(for: glyphs)
                XCTAssertEqual(actual.count, glyphs.count)
                let reciprocal = RBFloatMath.reciprocal(Float(profile.unitsPerEm))
                for (sample, bounds) in zip(profile.samples, actual) {
                    XCTAssertEqual(sample.bounds.count, 4)
                    let values = sample.bounds.map(Float.init)
                    let expected = RBRect(
                        origin: SIMD2(values[0], values[1]) * reciprocal,
                        size: SIMD2(values[2], values[3]) * reciprocal)
                    XCTAssertEqual(bounds, expected,
                        "\(source.name) selection \(profile.selection), glyph \(sample.glyph)")
                }
            }
        }
    }

    func testSelectedVariableTrueTypeSourceMetrics() throws {
        try check(names: ["noto", "mono", "roboto"])
    }

    func testSelectedCFF2SourceMetrics() throws {
        try check(names: ["cjk"])
    }
}
