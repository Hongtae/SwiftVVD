import Foundation
import XCTest
@testable import VVD
@testable import VUI

final class RBGlyphStaticRasterTests: XCTestCase {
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
            let font: GlyphFontFixture
            let units: Int
            let selectors: [UInt32]
            let boxes: [[Double]]
            let fontBox: [Double]
            let descriptorStem: Double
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

    private func bounds(_ box: CGRect) -> [Double] {
        [box.origin.x, box.origin.y, box.width, box.height].map(Double.init)
    }

    private func check(fileProvider: Bool) throws {
        let environment = ProcessInfo.processInfo.environment
        let url = try environment["VUI_STATIC_RASTER_FIXTURE"].map { URL(fileURLWithPath: $0) } ?? XCTUnwrap(
            Bundle.module.url(forResource: "glyph_static_raster", withExtension: "json"))
        let fixture = try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: url))
        XCTAssertEqual(fixture.version, 1)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let provider = fileProvider ? "file" : "memory"
        for profile in fixture.profiles {
            let name = profile.font.name
            var bytes = try profile.font.data()
            XCTAssertEqual(SHA256.hash(data: bytes).string, profile.font.sha256, name)
            let path = folder.appendingPathComponent(name + ".font")
            // Release the file-backed face before replacing its path. The
            // outline source and the render snapshot each own their inputs.
            let source: GlyphOutlineSource
            let snapshot: RBGlyphFont.Input
            weak var original: VVD.Font?
            do {
                let caller: VVD.Font
                if fileProvider {
                    try bytes.write(to: path)
                    caller = try XCTUnwrap(VVD.Font(path: path.path), name)
                } else { caller = try XCTUnwrap(VVD.Font(data: bytes), name) }
                XCTAssertEqual(caller.designMetrics?.unitsPerEM, profile.units, name)
                XCTAssertEqual([caller.glyphIndex(named: "o"), caller.glyphIndex(named: "X")], profile.selectors, name)
                XCTAssertEqual(bounds(try XCTUnwrap(caller.designBoundingBox)), profile.fontBox, name)
                source = try XCTUnwrap(caller.glyphOutlineSource(), name)
                for (glyph, expected) in zip(profile.selectors, profile.boxes) {
                    XCTAssertEqual(bounds(try source.idealBounds(at: glyph)), expected, name)
                }
                snapshot = try XCTUnwrap(RBGlyphFont.snapshot(font: caller, scale: 1), name)
                caller.setPointSize(43.75, dpi: (96, 120))
                original = caller
            }
            XCTAssertNil(original)
            bytes.resetBytes(in: 0..<bytes.count)
            if fileProvider {
                let replacement = Data([0, 1, 2, 3])
                try replacement.write(to: path, options: .atomic)
                XCTAssertEqual(try Data(contentsOf: path), replacement)
            }
            XCTAssertEqual(profile.cases.count, 48, name)
            var missing: [Int] = []
            var outputs: [[String: Any]] = []
            for (index, sample) in profile.cases.enumerated() {
                let message = "\(name) \(provider) case \(index)"
                let request = sample.request
                let a = request.affine
                let linear = SIMD4(a[0], a[1], a[2], a[3])
                let phase = SIMD2(request.phase[0], request.phase[1])
                let pixelPath = try XCTUnwrap(GlyphOutlineRasterizer.pixelPath(
                    source.outline(at: request.glyph & 0xffff), unitsPerEm: Double(profile.units),
                    linear: linear, phase: phase), message)
                XCTAssertEqual(pixelPath, elements(sample.source), message)
                guard let bitmap = snapshot.font.bitmap(for: request.glyph, linear: linear, phase: phase,
                    dilation: SIMD2(request.dilation[0], request.dilation[1])) else {
                    missing.append(index)
                    outputs.append(["case": index, "missing": true])
                    continue
                }
                let info = bitmap.info
                let h = sample.header
                XCTAssertEqual(info.left, Int(Int32(bitPattern: h[2])), message)
                XCTAssertEqual(info.top, Int(Int32(bitPattern: h[3])), message)
                XCTAssertEqual(info.width, h[4], message)
                XCTAssertEqual(info.rows, h[5], message)
                if case .gray = info.pixelMode {} else { XCTFail(message + " pixel mode") }
                XCTAssertEqual(bitmap.bytes.count, sample.bytes.count, message)
                let maximum = zip(bitmap.bytes, sample.bytes).map { abs(Int($0) - Int($1)) }.max() ?? 0
                XCTAssertLessThanOrEqual(maximum, 1, message)
                outputs.append(["case": index, "left": info.left, "top": info.top,
                                "width": info.width, "rows": info.rows, "bytes": bitmap.bytes])
            }
            XCTAssertTrue(missing.isEmpty, "\(name) \(provider): missing bitmaps \(missing)")
            if let output = environment["VUI_STATIC_RASTER_EXPORT"] {
                let destination = URL(fileURLWithPath: output)
                try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
                try JSONSerialization.data(withJSONObject: outputs, options: [.sortedKeys])
                    .write(to: destination.appendingPathComponent("\(name)-\(provider).json"))
            }
        }
    }

    func testStaticBitmapsFromImmutableFileSnapshots() throws { try check(fileProvider: true) }

    func testStaticBitmapsFromImmutableMemorySnapshots() throws { try check(fileProvider: false) }
}
