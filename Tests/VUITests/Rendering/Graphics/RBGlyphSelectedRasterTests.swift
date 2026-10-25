import Foundation
import XCTest
@testable import VVD
@testable import VUI

final class RBGlyphSelectedRasterTests: XCTestCase {
    private struct Fixture: Decodable {
        struct Profile: Decodable {
            struct Sample: Decodable {
                struct Request: Decodable {
                    let glyph: UInt32
                    let affine: [Double]
                    let phase: [Double]
                    let dilation: [Double]
                }
                let request: Request
                let source: [[Double]]
                let header: [UInt32]
                let bytes: [UInt8]
            }
            let name: String
            let font: String
            let path: String
            let sha256: String
            let tags: [UInt32]
            let coordinates: [Double]
            let units: Int
            let selectors: [UInt32]
            let cases: [Sample]
        }
        let version: Int
        let profiles: [Profile]
    }

    private func elements(_ rows: [[Double]]) -> [GlyphOutlineSource.Element] {
        rows.map { row in
            func point(_ i: Int) -> CGPoint { CGPoint(x: row[i], y: row[i + 1]) }
            return switch Int(row[0]) {
            case 0: .move(point(1))
            case 1: .line(point(1))
            case 2: .quad(point(3), point(1))
            case 3: .cubic(point(5), point(1), point(3))
            default: .close
            }
        }
    }

    private func check(fonts: Set<String>) throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "glyph_selected_raster", withExtension: "json"))
        let fixture = try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: url))
        XCTAssertEqual(fixture.version, 1)
        XCTAssertEqual(fixture.profiles.count, 20)
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { root.deleteLastPathComponent() }
        root.appendPathComponent("Sources/VUI/Resources/Fonts")
        for profile in fixture.profiles where fonts.contains(profile.font) {
            let path = root.appendingPathComponent(profile.path)
            let data = try Data(contentsOf: path)
            XCTAssertEqual(SHA256.hash(data: data).string, profile.sha256)
            XCTAssertEqual(profile.tags.count, profile.coordinates.count)
            let coordinates = Dictionary(uniqueKeysWithValues:
                zip(profile.tags, profile.coordinates).map { ($0, CGFloat($1)) })
            let file = try XCTUnwrap(VVD.Font(path: path.path))
            let memory = try XCTUnwrap(VVD.Font(data: data))
            for (provider, caller) in [("file", file), ("memory", memory)] {
                XCTAssertTrue(caller.setVariationCoordinates(coordinates))
                XCTAssertEqual(caller.variationCoordinates, coordinates)
                XCTAssertEqual(caller.designMetrics?.unitsPerEM, profile.units)
                XCTAssertEqual([caller.glyphIndex(named: "o"), caller.glyphIndex(named: "X")], profile.selectors)
                let source = try XCTUnwrap(caller.glyphOutlineSource())
                let snapshot = try XCTUnwrap(RBGlyphFont.snapshot(font: caller, scale: 1))
                // The selected snapshot must survive subsequent caller mutations.
                caller.setPointSize(80, dpi: (144, 144))
                XCTAssertTrue(caller.setVariationCoordinates(Dictionary(uniqueKeysWithValues:
                    caller.variationAxes.map { ($0.tag, $0.minimumValue) })))
                XCTAssertEqual(profile.cases.count, 48)
                for (index, sample) in profile.cases.enumerated() {
                    let message = "\(profile.name) \(provider) case \(index)"
                    let request = sample.request
                    let a = request.affine
                    let linear = SIMD4(a[0], a[1], a[2], a[3])
                    let phase = SIMD2(request.phase[0], request.phase[1])
                    let path = try XCTUnwrap(GlyphOutlineRasterizer.pixelPath(
                        source.outline(at: request.glyph & 0xffff), unitsPerEm: Double(profile.units),
                        linear: linear, phase: phase), message)
                    XCTAssertEqual(path, elements(sample.source), message)
                    let bitmap = try XCTUnwrap(snapshot.font.bitmap(for: request.glyph,
                        linear: linear, phase: phase,
                        dilation: SIMD2(request.dilation[0], request.dilation[1])), message)
                    let info = bitmap.info
                    let h = sample.header
                    XCTAssertEqual(info.left, Int(Int32(bitPattern: h[2])), message)
                    XCTAssertEqual(info.top, Int(Int32(bitPattern: h[3])), message)
                    XCTAssertEqual(info.width, h[4], message)
                    XCTAssertEqual(info.rows, h[5], message)
                    XCTAssertEqual(bitmap.bytes.count, sample.bytes.count, message)
                    let maximum = zip(bitmap.bytes, sample.bytes).map { abs(Int($0) - Int($1)) }.max() ?? 0
                    XCTAssertLessThanOrEqual(maximum, 1, message)
                    if let output = ProcessInfo.processInfo.environment["VVD_GLYPH_SELECTED_EXPORT"] {
                        let folder = URL(fileURLWithPath: output).appendingPathComponent(profile.name)
                            .appendingPathComponent(provider)
                        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                        let value: [String: Any] = ["left": info.left, "top": info.top,
                            "width": info.width, "rows": info.rows, "bytes": bitmap.bytes]
                        try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])
                            .write(to: folder.appendingPathComponent("\(index).json"))
                    }
                }
            }
        }
    }

    func testSelectedTrueTypeBitmapsFromFileAndMemoryProviders() throws {
        try check(fonts: ["noto", "mono", "roboto"])
    }

    func testSelectedCFF2BitmapsAndMissingNameHintAdmission() throws {
        try check(fonts: ["cjk"])
    }
}
