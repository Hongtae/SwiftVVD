import Foundation
import XCTest
import VVD
@testable import VUI

final class RBGlyphStaticSourceTests: XCTestCase {
    private struct Fixture: Decodable {
        struct Profile: Decodable {
            typealias Table = GlyphFontFixture.Table
            struct Sample: Decodable {
                let glyph: UInt16
                let bounds: [Double]
                let raw: [[Double]]?
            }
            let name: String
            let path: String
            let baseSHA256: String
            let sha256: String
            let unitsPerEm: Int
            let signature: UInt32?
            let tables: [Table]?
            let samples: [Sample]
        }
        let version: Int
        let profiles: [Profile]
    }

    private func data(_ profile: Fixture.Profile) throws -> Data {
        try GlyphFontFixture(name: profile.name, path: profile.path,
                             baseSHA256: profile.baseSHA256, sha256: profile.sha256,
                             signature: profile.signature, tables: profile.tables).data()
    }

    private func commands(_ outline: GlyphOutlineSource.Outline) -> [[Double]] {
        outline.elements.map { element in
            switch element {
            case .move(let p): return [0, p.x, p.y]
            case .line(let p): return [1, p.x, p.y]
            case .quad(let p, let c): return [2, c.x, c.y, p.x, p.y]
            case .cubic(let p, let a, let b): return [3, a.x, a.y, b.x, b.y, p.x, p.y]
            case .close: return [4]
            }
        }
    }

    private func fixture() throws -> Fixture {
        let environment = ProcessInfo.processInfo.environment
        let url = try environment["VUI_STATIC_GLYPH_FIXTURE"].map { URL(fileURLWithPath: $0) } ?? XCTUnwrap(
            Bundle.module.url(forResource: "glyph_static_source", withExtension: "json"))
        let fixture = try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: url))
        XCTAssertEqual(fixture.version, 1)
        return fixture
    }

    private func check(fileProvider: Bool) throws {
        let environment = ProcessInfo.processInfo.environment
        let fixture = try fixture()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for profile in fixture.profiles {
            var bytes = try data(profile)
            XCTAssertEqual(SHA256.hash(data: bytes).string, profile.sha256, profile.name)
            let path = folder.appendingPathComponent(profile.name + ".font")
            // Release the file-backed face before replacing its path. The
            // outline source and the render snapshot each own their inputs.
            let source: GlyphOutlineSource?
            let input: RBGlyphFont.Input
            weak var original: VVD.Font?
            do {
                let font: VVD.Font
                if fileProvider {
                    try bytes.write(to: path)
                    font = try XCTUnwrap(VVD.Font(path: path.path), profile.name)
                } else { font = try XCTUnwrap(VVD.Font(data: bytes), profile.name) }
                XCTAssertEqual(font.designMetrics?.unitsPerEM, profile.unitsPerEm, profile.name)
                source = try font.glyphOutlineSource()
                XCTAssertNotNil(source, profile.name)
                input = try XCTUnwrap(RBGlyphFont.snapshot(font: font, scale: 1), profile.name)
                font.setPointSize(43.75, dpi: (96, 120))
                original = font
            }
            XCTAssertNil(original)
            bytes.resetBytes(in: 0..<bytes.count)
            if fileProvider {
                let replacement = Data([0, 1, 2, 3])
                try replacement.write(to: path, options: .atomic)
                XCTAssertEqual(try Data(contentsOf: path), replacement)
            }
            let metrics = input.font.metrics(for: profile.samples.map(\.glyph))
            let reciprocal = RBFloatMath.reciprocal(Float(profile.unitsPerEm))
            var outputs: [[String: Any]] = []
            for (sample, actual) in zip(profile.samples, metrics) {
                let b = sample.bounds.map(Float.init)
                let expected = RBRect(origin: SIMD2(b[0], b[1]) * reciprocal,
                                      size: SIMD2(b[2], b[3]) * reciprocal)
                XCTAssertEqual(actual, expected, "\(profile.name) glyph \(sample.glyph)")
                let bounds = try source.map { try $0.idealBounds(at: UInt32(sample.glyph)) }
                if let bounds {
                    XCTAssertEqual([bounds.origin.x, bounds.origin.y, bounds.width, bounds.height],
                                   sample.bounds, "\(profile.name) glyph \(sample.glyph)")
                }
                let raw = try source.map { try commands($0.outline(at: UInt32(sample.glyph))) }
                if let raw { XCTAssertEqual(raw, sample.raw ?? [], "\(profile.name) glyph \(sample.glyph)") }
                outputs.append(["glyph": sample.glyph, "raw": raw as Any? ?? NSNull(),
                                "idealBounds": bounds.map { [$0.origin.x, $0.origin.y, $0.width, $0.height].map(Double.init) } as Any? ?? NSNull(),
                                "bounds": [actual.origin.x, actual.origin.y, actual.size.x, actual.size.y].map(Double.init)])
            }
            if let export = environment["VUI_STATIC_GLYPH_EXPORT"] {
                let folder = URL(fileURLWithPath: export)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let name = profile.name + (fileProvider ? "-file.json" : "-memory.json")
                try JSONSerialization.data(withJSONObject: outputs, options: [.sortedKeys]).write(to: folder.appendingPathComponent(name))
            }
        }
    }

    func testStaticSourceFailureIsolationAndConcurrentReads() throws {
        let fixture = try fixture()
        for name in ["tt-matrix", "cff-subr"] {
            let profile = try XCTUnwrap(fixture.profiles.first { $0.name == name })
            let font = try XCTUnwrap(VVD.Font(data: data(profile)))
            let source = try XCTUnwrap(font.glyphOutlineSource())
            let expected = try source.outline(at: 36).elements
            let bounds = try source.idealBounds(at: 36)
            XCTAssertThrowsError(try source.outline(at: UInt32.max))
            XCTAssertThrowsError(try source.idealBounds(at: UInt32.max))
            XCTAssertThrowsError(try source.idealBounds(at: UInt32(UInt16.max)))
            let input = try XCTUnwrap(RBGlyphFont.snapshot(font: font, scale: 1))
            let reciprocal = RBFloatMath.reciprocal(Float(profile.unitsPerEm))
            let box = RBRect(try XCTUnwrap(font.designBoundingBox))
            let fallback = RBRect(origin: box.origin * reciprocal, size: box.size * reciprocal)
            XCTAssertEqual(input.font.metrics(for: [36, UInt16.max]), [fallback, fallback])
            DispatchQueue.concurrentPerform(iterations: 32) { iteration in
                if iteration.isMultiple(of: 2) { font.setPointSize(CGFloat(iteration + 12), dpi: (72, 72)) }
                do {
                    let actual = try source.outline(at: 36).elements
                    let actualBounds = try source.idealBounds(at: 36)
                    XCTAssertEqual(actual, expected)
                    XCTAssertEqual(actualBounds, bounds)
                } catch { XCTFail("Immutable static source read failed: \(error)") }
            }
        }
    }

    func testStaticSourceAndMetricFileSnapshots() throws { try check(fileProvider: true) }

    func testStaticSourceAndMetricMemorySnapshots() throws { try check(fileProvider: false) }
}
