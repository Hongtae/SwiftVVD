import Foundation
import XCTest
import VVD

final class FontCFFMetricsTests: XCTestCase {
    func testCFFOperandsAndMatrixPreserveSourcePrecisionWithoutChangingSize() throws {
        let matrix = [0.002, 0.0002, 0.0003, 0.003, 0.004, -0.005]
        let font = try XCTUnwrap(Font(data: fixture(stems: [[41.5, 97.25]], matrix: matrix)))
        XCTAssertNotNil(font.glyphMetrics(at: 0))
        let before = try XCTUnwrap(font.cffMetrics)
        XCTAssertEqual(before.standardHorizontalStem, 41.5)
        XCTAssertEqual(before.standardVerticalStem, 97.25)
        XCTAssertEqual(before.fontMatrix.matrix2.m11, matrix[0])
        XCTAssertEqual(before.fontMatrix.matrix2.m12, matrix[1])
        XCTAssertEqual(before.fontMatrix.matrix2.m21, matrix[2])
        XCTAssertEqual(before.fontMatrix.matrix2.m22, matrix[3])
        XCTAssertEqual(before.fontMatrix.translation, Vector2(matrix[4], matrix[5]))
        font.setPointSize(12.375, dpi: (x: 96, y: 120))
        let size = font.pointSize
        let dpi = font.dpi
        XCTAssertEqual(font.cffMetrics, before)
        XCTAssertEqual(font.pointSize, size)
        XCTAssertEqual(font.dpi.x, dpi.x)
        XCTAssertEqual(font.dpi.y, dpi.y)
        XCTAssertEqual(try XCTUnwrap(font.copy()).cffMetrics, before)
    }

    func testMissingStemsAreZeroWhileUnsupportedOutlineFormatsRemainUnavailable() throws {
        let font = try XCTUnwrap(Font(data: fixture(stems: [[]])))
        let metrics = try XCTUnwrap(font.cffMetrics)
        XCTAssertEqual(metrics.standardHorizontalStem, 0)
        XCTAssertEqual(metrics.standardVerticalStem, 0)
        XCTAssertEqual(metrics.fontMatrix.matrix2, Matrix2(0.001, 0, 0, 0.001))
        for name in ["NotoSans/NotoSans-VariableFont_wdth,wght.ttf",
                     "NotoSansCJK/NotoSansCJK-VF.otf.ttc"] {
            var root = URL(fileURLWithPath: #filePath)
            for _ in 0..<4 { root.deleteLastPathComponent() }
            let source = root.appendingPathComponent("Sources/VUI/Resources/Fonts/\(name)")
            XCTAssertNil(try XCTUnwrap(Font(path: source.path)).cffMetrics)
        }
    }

    func testCFFMetricsRetainTheLoadedSourceAcrossPathReplacement() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = folder.appendingPathComponent("MetricsFixture.cff")
        try fixture(stems: [[41.5, 97.25]]).write(to: path)
        let font = try XCTUnwrap(Font(path: path.path))
        try fixture(stems: [[12, 20]]).write(to: path, options: .atomic)
        XCTAssertEqual(try XCTUnwrap(font.cffMetrics).standardHorizontalStem, 41.5)
        XCTAssertEqual(try XCTUnwrap(font.copy()?.cffMetrics).standardVerticalStem, 97.25)
        XCTAssertEqual(try XCTUnwrap(Font(path: path.path)?.cffMetrics).standardHorizontalStem, 12)
    }

    func testRawCFFFontSetsSelectIndependentProgramMetrics() throws {
        let data = fixture(stems: [[41.5, 97.25], [18.75, 32.5]])
        let first = try XCTUnwrap(Font(data: data, faceIndex: 0))
        let second = try XCTUnwrap(Font(data: data, faceIndex: 1))
        XCTAssertEqual(first.numFaces, 2)
        XCTAssertEqual(second.numFaces, 2)
        XCTAssertEqual(try XCTUnwrap(first.cffMetrics).standardHorizontalStem, 41.5)
        XCTAssertEqual(try XCTUnwrap(second.cffMetrics).standardHorizontalStem, 18.75)
        XCTAssertEqual(try XCTUnwrap(second.copy()?.cffMetrics).standardVerticalStem, 32.5)
    }

    // Independent, minimal CFF1 font programs containing a rectangle .notdef.
    // Long integers make all relocated Top DICT offsets retain a fixed size.
    private func fixture(stems: [[Double]], matrix: [Double]? = nil) -> Data {
        func integer(_ value: Int, count: Int = 4) -> [UInt8] {
            (0..<count).reversed().map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) }
        }
        func number(_ value: Double) -> [UInt8] {
            if value.rounded() == value, let value = Int32(exactly: value) {
                return [29] + integer(Int(value))
            }
            var nibbles: [UInt8] = []
            for character in String(value) {
                if let digit = character.wholeNumberValue { nibbles.append(UInt8(digit)) }
                else if character == "." { nibbles.append(10) }
                else if character == "-" { nibbles.append(14) }
                else if character == "e" || character == "E" { nibbles.append(11) }
            }
            nibbles.append(15)
            if !nibbles.count.isMultiple(of: 2) { nibbles.append(15) }
            return [30] + stride(from: 0, to: nibbles.count, by: 2).map {
                nibbles[$0] << 4 | nibbles[$0 + 1]
            }
        }
        func index(_ values: [[UInt8]]) -> [UInt8] {
            if values.isEmpty { return [0, 0] }
            var offsets = [1]
            for value in values { offsets.append(offsets.last! + value.count) }
            return integer(values.count, count: 2) + [4] + offsets.flatMap { integer($0) } + values.flatMap { $0 }
        }
        let header: [UInt8] = [1, 0, 4, 4]
        let names = index(stems.indices.map { Array("MetricsFixture\($0)".utf8) })
        let charstrings = index([[139, 139, 21, 189, 139, 139, 189, 89, 139, 139, 89, 5, 14]])
        let programs = stems.map { values -> [UInt8] in
            values.isEmpty ? [] : number(values[0]) + [10] + number(values[1]) + [11]
        }
        func top(_ charOffset: Int, _ privateOffset: Int, _ privateSize: Int) -> [UInt8] {
            var result = [0.0, 0, 700, 800].flatMap(number) + [5]
            if let matrix { result += matrix.flatMap(number) + [12, 7] }
            result += [29] + integer(charOffset) + [17]
            result += [29] + integer(privateSize) + [29] + integer(privateOffset) + [18]
            return result
        }
        let placeholder = index(programs.map { top(0, 0, $0.count) })
        let charOffset = header.count + names.count + placeholder.count + 4
        var privateOffset = charOffset + charstrings.count
        let dictionaries = programs.map { program -> [UInt8] in
            defer { privateOffset += program.count }
            return top(charOffset, privateOffset, program.count)
        }
        return Data(header + names + index(dictionaries) + [0, 0, 0, 0] + charstrings + programs.flatMap { $0 })
    }
}
