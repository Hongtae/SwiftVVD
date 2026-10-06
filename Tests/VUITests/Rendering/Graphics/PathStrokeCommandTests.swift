import Foundation
import VVD
import XCTest
@testable import VUI

final class PathStrokeCommandTests: XCTestCase {
    private func references(_ family: String) throws -> [[String: Any]] {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "path_stroke_consumers", withExtension: "zst"))
        let data = try Data(contentsOf: url)
        let output = OutputStream.toMemory()
        guard case .success = decompress(input: InputStream(data: data), output: output, algorithm: .zstd) else {
            throw NSError(domain: "PathStrokeCommandTests", code: 1)
        }
        let decoded = try XCTUnwrap(output.property(forKey: .dataWrittenToMemoryStreamKey) as? Data)
        let families = try XCTUnwrap(JSONSerialization.jsonObject(with: decoded) as? [String: [[String: Any]]])
        return try XCTUnwrap(families[family])
    }

    private func elements(_ path: Path) -> [[Double]] {
        var result: [[Double]] = []
        path.forEach {
            switch $0 {
            case .move(let p): result.append([0, p.x, p.y])
            case .line(let p): result.append([1, p.x, p.y])
            case .quadCurve(let p, let c): result.append([2, c.x, c.y, p.x, p.y])
            case .curve(let p, let a, let b): result.append([3, a.x, a.y, b.x, b.y, p.x, p.y])
            case .closeSubpath: result.append([4])
            }
        }
        return result
    }

    private func compare(_ path: Path, _ row: [String: Any], _ label: String,
                         file: StaticString = #filePath, line: UInt = #line) throws {
        let stored = try XCTUnwrap(row["elements"] as? [[String]], file: file, line: line)
        let expected = stored.map { $0.map { Double(bitPattern: UInt64($0, radix: 16)!) } }
        let actual = elements(path)
        XCTAssertEqual(actual.count, expected.count, label, file: file, line: line)
        for (index, pair) in zip(actual, expected).enumerated() {
            XCTAssertEqual(pair.0, pair.1, "\(label) element \(index)", file: file, line: line)
        }
    }

    func testLinearContoursCapsAndJoins() throws {
        for row in try references("Contours") {
            let i = row["case"] as! Int
            let path = PathStrokeContoursInputs.source(i % 20).strokedPath(PathStrokeContoursInputs.style(i / 20))
            try compare(path, row, "contour \(i)")
        }
    }

    func testQuadraticAndCubicStrokeSubdivision() throws {
        for row in try references("Curves") {
            let i = row["case"] as! Int
            let input = i < 120 ? i % 20 : [1, 2, 3, 18][i - 120]
            let path = PathStrokeCurvesInputs.source(input).strokedPath(PathStrokeCurvesInputs.style(i / 20))
            try compare(path, row, "curve \(i)")
        }
    }

    func testDashedCurvesAndBoundaryPhase() throws {
        for row in try references("Dash") {
            let path = PathStrokeDashInputs.source(row["input"] as! Int)
                .strokedPath(PathStrokeDashInputs.style(row["style"] as! Int))
            try compare(path, row, "dash \(row["case"]!)")
        }
    }

    func testSeparateStrokeBoundsAndNestedScopes() throws {
        for row in try references("Bounds") {
            let matrix = CGAffineTransform(a: 0.875, b: 0.125, c: -0.125, d: 1, tx: 2.5, ty: -1.25)
            let scope = row["scope"] as! Int
            var path = PathStrokeBoundsInputs.source(row["input"] as! Int)
            if scope == 2 { path = path.applying(matrix) }
            path = path.strokedPath(PathStrokeBoundsInputs.style(row["style"] as! Int, row["variant"] as! Int))
            if scope == 1 { path = path.applying(matrix) }
            if scope == 3 { path = path.strokedPath(.init(lineWidth: 1, lineCap: .round, dash: [2, 3])) }
            let expected = (row["bounds"] as! [String]).map { Double($0)! }
            for _ in 0..<2 {
                let rect = path.boundingRect
                XCTAssertEqual([rect.origin.x, rect.origin.y, rect.size.width, rect.size.height], expected,
                               "bounds \(row["case"]!)")
            }
            try compare(path, row, "bounds outline \(row["case"]!)")
        }
    }

    func testRetainedStrokeStorageStylesTransformsAndRetirement() throws {
        let matrix = CGAffineTransform(a: 0.875, b: 0.125, c: -0.125, d: 1, tx: 2.5, ty: -1.25)
        for row in try references("Storage") {
            let i = row["case"] as! Int
            var source = PathStrokeStorageInputs.source(i % 6)
            weak var sourceBox: Path.PathBox?
            if case .path(let box) = source.storage { sourceBox = box }
            var style = PathStrokeStorageInputs.style(i / 6)
            var stroked = source.strokedPath(style)
            weak var strokeBox: Path.PathBox?
            if case .path(let box) = stroked.storage { strokeBox = box }
            source = Path()
            style.dash = [99, 101]
            XCTAssertNil(sourceBox)
            var copied = stroked
            copied.addLine(to: CGPoint(x: 23, y: 24))
            let transformed = stroked.applying(matrix)
            var appended = Path(CGRect(x: -1, y: -1, width: 1, height: 1))
            appended.addPath(stroked, transform: matrix)
            func check(_ path: Path, _ expected: [String: Any], _ label: String) throws {
                try compare(path, expected, "storage \(i) \(label)")
                XCTAssertEqual(path.isEmpty, expected["empty"] as! Bool, "storage \(i) \(label)")
                let b = path.boundingRect
                XCTAssertEqual([b.origin.x, b.origin.y, b.size.width, b.size.height],
                               (expected["bounds"] as! [String]).map { Double($0)! }, "storage \(i) \(label)")
            }
            try check(stroked, row["original"] as! [String: Any], "original")
            try check(copied, row["copied"] as! [String: Any], "copied")
            try check(transformed, row["transformed"] as! [String: Any], "transformed")
            try check(appended, row["appended"] as! [String: Any], "appended")
            stroked = Path()
            XCTAssertNil(strokeBox)
            for (path, expected) in zip([copied, transformed, appended], row["survives"] as! [[String: Any]]) {
                try check(path, expected, "survives")
            }
        }
    }

    func testRetainedSourceCommandsAndIndependentCopyMutation() throws {
        var source = PathStrokeCurvesInputs.source(17)
        weak var sourceBox: Path.PathBox?
        if case .path(let box) = source.storage { sourceBox = box }
        var style = StrokeStyle(lineWidth: 2.123456789, lineCap: .round,
                                miterLimit: 40000.123456789, dash: [2.125, 3.5], dashPhase: -1.25)
        var stroked = source.strokedPath(style)
        source = Path()
        style.dash = [99]
        XCTAssertNil(sourceBox)
        let original = elements(stroked)
        let originalBounds = stroked.boundingRect
        var copied = stroked
        copied.addLine(to: CGPoint(x: 71, y: 23))
        XCTAssertEqual(elements(stroked), original)
        XCTAssertEqual(stroked.boundingRect, originalBounds)
        XCTAssertEqual(elements(copied), original + [[1, 71, 23]])
        weak var originalBox: Path.PathBox?
        if case .path(let box) = stroked.storage { originalBox = box }
        stroked = Path()
        XCTAssertNil(originalBox)
        XCTAssertEqual(elements(copied), original + [[1, 71, 23]])
        XCTAssertEqual(copied.currentPoint, CGPoint(x: 71, y: 23))
    }
}
