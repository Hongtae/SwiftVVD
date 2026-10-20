import Foundation
import Synchronization
import XCTest
import VVD

final class FontOutlineBitmapTests: XCTestCase {
    private struct Bitmap: Equatable, Sendable {
        let bytes: [UInt8]
        let left: Int
        let top: Int
        let width: UInt32
        let rows: UInt32
    }

    private static func rectangle(_ x: CGFloat = 0, _ y: CGFloat = 0,
                                  width: CGFloat = 4, height: CGFloat = 3) -> [Font.OutlineCommand] {
        [.move(to: CGPoint(x: x, y: y)), .line(to: CGPoint(x: x + width, y: y)),
         .line(to: CGPoint(x: x + width, y: y + height)), .line(to: CGPoint(x: x, y: y + height))]
    }

    private static func raster(_ commands: [Font.OutlineCommand]) -> Bitmap? {
        var result: Bitmap?
        let success = Font.withGlyphOutlineBitmap(commands) { bytes, info in
            result = Bitmap(bytes: bytes, left: info.left, top: info.top, width: info.width, rows: info.rows)
        }
        return success ? result : nil
    }

    func testEmptyInvalidAndOutOfRangeOutlines() throws {
        let empty = try XCTUnwrap(Self.raster([]))
        XCTAssertEqual(empty, Bitmap(bytes: [], left: 0, top: 0, width: 0, rows: 0))
        let invalid: [[Font.OutlineCommand]] = [
            [.line(to: .zero)], [.quadCurve(to: .zero, control: .zero)],
            [.move(to: CGPoint(x: CGFloat.infinity, y: 0))],
            [.move(to: .zero), .curve(to: .zero, control1: CGPoint(x: CGFloat.nan, y: 0), control2: .zero)],
            [.move(to: CGPoint(x: CGFloat.greatestFiniteMagnitude, y: 0))],
            [.move(to: CGPoint(x: -8_000_000, y: 0)), .line(to: CGPoint(x: 8_000_000, y: 1))]
        ]
        for commands in invalid {
            var called = false
            XCTAssertFalse(Font.withGlyphOutlineBitmap(commands) { _, _ in called = true })
            XCTAssertFalse(called)
        }
        let tooMany = [Font.OutlineCommand](repeating: .move(to: .zero), count: 65_536)
        XCTAssertNil(Self.raster(tooMany))
    }

    func testIntegralTranslationImplicitClosureAndOppositeWindingHole() throws {
        let rectangle = try XCTUnwrap(Self.raster(Self.rectangle()))
        XCTAssertEqual(rectangle, Bitmap(bytes: Array(repeating: 255, count: 12), left: 0, top: 3, width: 4, rows: 3))
        let shifted = try XCTUnwrap(Self.raster(Self.rectangle(-7, 5)))
        XCTAssertEqual(shifted.bytes, rectangle.bytes)
        XCTAssertEqual(shifted.left, -7)
        XCTAssertEqual(shifted.top, 8)
        let hole: [Font.OutlineCommand] = [.move(to: CGPoint(x: 1, y: 1)),
            .line(to: CGPoint(x: 1, y: 3)), .line(to: CGPoint(x: 3, y: 3)), .line(to: CGPoint(x: 3, y: 1))]
        let bitmap = try XCTUnwrap(Self.raster(Self.rectangle(height: 4) + hole))
        XCTAssertEqual(bitmap.bytes, [255,255,255,255, 255,0,0,255, 255,0,0,255, 255,255,255,255])
    }

    func testFractionalRectangleHasAnalyticPixelCoverage() throws {
        let bitmap = try XCTUnwrap(Self.raster(Self.rectangle(0.25, 0.25, width: 1, height: 1)))
        XCTAssertEqual(bitmap, Bitmap(bytes: [48,16,143,48], left: 0, top: 2, width: 2, rows: 2))
        XCTAssertEqual(bitmap.bytes.reduce(0) { $0 + Int($1) }, 255)
    }

    func testFineDisjointStripsPreserveAnalyticCoverage() throws {
        // Sixteen strips of width 1/512 and height one cover 1/32 pixel.
        // Its R8 coverage rounds to 8, with one unit of raster error allowed.
        for offset: CGFloat in [0, 8_000_000, -8_000_000] {
            let commands = (0..<16).flatMap { index in
                Self.rectangle(offset + CGFloat(index) / 16, offset,
                               width: 1.0 / 512, height: 1)
            }
            let bitmap = try XCTUnwrap(Self.raster(commands))
            XCTAssertEqual(bitmap.left, Int(offset))
            XCTAssertEqual(bitmap.top, Int(offset) + 1)
            XCTAssertEqual(bitmap.width, 1)
            XCTAssertEqual(bitmap.rows, 1)
            XCTAssertEqual(bitmap.bytes.count, 1)
            XCTAssertLessThanOrEqual(abs(Int(bitmap.bytes[0]) - 8), 1)
        }
    }

    func testAbsoluteCoordinateAdmissionDoesNotDependOnSampleDensity() throws {
        for origin: CGFloat in [-8_388_608, -8_000_000, 8_000_000, 8_388_606] {
            let bitmap = try XCTUnwrap(Self.raster(Self.rectangle(
                origin, origin, width: 1, height: 1)))
            XCTAssertEqual(bitmap.bytes, [255])
            XCTAssertEqual(bitmap.left, Int(origin))
            XCTAssertEqual(bitmap.top, Int(origin) + 1)
        }
        for origin: CGFloat in [-8_388_609, 8_388_608] {
            var called = false
            XCTAssertFalse(Font.withGlyphOutlineBitmap(Self.rectangle(origin, 0)) { _, _ in
                called = true
            })
            XCTAssertFalse(called)
        }
    }

    func testWideOutlineKeepsRasterCoordinateCapacity() throws {
        // The rasterizer permits inclusive 24-bit outline coordinates.
        // These widths require a lower density than small glyphs.
        for width: CGFloat in [32_769, 65_536] {
            let bitmap = try XCTUnwrap(Self.raster(Self.rectangle(width: width, height: 1)))
            XCTAssertEqual(bitmap.left, 0)
            XCTAssertEqual(bitmap.top, 1)
            XCTAssertEqual(bitmap.width, UInt32(width))
            XCTAssertEqual(bitmap.rows, 1)
            XCTAssertEqual(bitmap.bytes.count, Int(width))
            XCTAssertTrue(bitmap.bytes.allSatisfy { $0 == 255 })
        }
        var called = false
        XCTAssertFalse(Font.withGlyphOutlineBitmap(Self.rectangle(width: 65_537, height: 1)) { _, _ in
            called = true
        })
        XCTAssertFalse(called)
    }

    func testQuadraticAndEquivalentCubicPreserveCurveArea() throws {
        let quadratic: [Font.OutlineCommand] = [.move(to: .zero),
            .quadCurve(to: CGPoint(x: 4, y: 0), control: CGPoint(x: 2, y: 4))]
        let cubic: [Font.OutlineCommand] = [.move(to: .zero),
            .curve(to: CGPoint(x: 4, y: 0), control1: CGPoint(x: 4.0 / 3, y: 8.0 / 3),
                   control2: CGPoint(x: 8.0 / 3, y: 8.0 / 3))]
        let a = try XCTUnwrap(Self.raster(quadratic)), b = try XCTUnwrap(Self.raster(cubic))
        // Compare the same baseline coordinates, including any blank padding.
        // Equivalent inputs retain the original one-unit coverage bound.
        func pixels(_ bitmap: Bitmap) -> [UInt8] {
            (0..<4).flatMap { row in
                (0..<4).map { x in
                    let y = 4 - row
                    let bx = x - bitmap.left, by = bitmap.top - y
                    guard bx >= 0, bx < Int(bitmap.width), by >= 0, by < Int(bitmap.rows) else { return 0 }
                    return bitmap.bytes[by * Int(bitmap.width) + bx]
                }
            }
        }
        XCTAssertLessThanOrEqual(zip(pixels(a),pixels(b)).map { abs(Int($0)-Int($1)) }.max()!, 1)
        // Integral of the parabola is 16/3 square pixels.
        XCTAssertEqual(Double(a.bytes.reduce(0) { $0 + Int($1) }) / 255, 16.0 / 3, accuracy: 0.1)
    }

    func testDesignOutlineValuesSurviveFontReleaseAndIndependentCallsReenter() throws {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<4 { root.deleteLastPathComponent() }
        var font = try XCTUnwrap(Font(path: root.appendingPathComponent(
            "Sources/VUI/Resources/Fonts/NotoSans/NotoSans-VariableFont_wdth,wght.ttf").path)) as Font?
        weak var released = font
        var commands: [Font.OutlineCommand] = []
        XCTAssertTrue(font!.decomposeDesignGlyphOutline(at: 36) { commands.append($0) })
        font = nil
        XCTAssertNil(released)
        // This API consumes the supplied units; it does not apply a face size.
        let scale: CGFloat = 0.023
        let pixels = commands.map { command -> Font.OutlineCommand in
            func point(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x * scale, y: p.y * scale) }
            switch command {
            case let .move(p): return .move(to: point(p))
            case let .line(p): return .line(to: point(p))
            case let .quadCurve(p,c): return .quadCurve(to: point(p), control: point(c))
            case let .curve(p,a,b): return .curve(to: point(p), control1: point(a), control2: point(b))
            }
        }
        let expected = try XCTUnwrap(Self.raster(pixels))
        XCTAssertTrue(expected.bytes.contains { $0 > 0 })
        let results = Mutex<[Bool]>([])
        DispatchQueue.concurrentPerform(iterations: 16) { _ in
            var nested: Bitmap?
            let succeeded = Font.withGlyphOutlineBitmap(pixels) { bytes, info in
                nested = Self.raster(pixels)
                XCTAssertEqual(bytes, expected.bytes)
                XCTAssertEqual(info.width, expected.width)
            }
            results.withLock { $0.append(succeeded && nested == expected) }
        }
        XCTAssertEqual(results.withLock { $0.count }, 16)
        XCTAssertTrue(results.withLock { $0.allSatisfy { $0 } })
    }
}
