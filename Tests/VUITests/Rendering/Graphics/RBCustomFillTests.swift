import Foundation
import VVD
import XCTest
@testable import VUI

final class RBCustomFillTests: XCTestCase {
    private struct Inverse: Decodable { let input, output: [UInt64]; let success: Bool }
    private struct Product: Decodable { let left, right, output: [UInt64] }
    private struct Controls: Decodable { let inverse: [Inverse]; let concat: [Product] }
    private struct Coordinates: Decodable {
        let paint, matrix: [Double]
        let size: [Int32]
        let output: [UInt32]
    }

    private func decode<T: Decodable>(_ value: String, as type: T.Type) throws -> T {
        let output = OutputStream.toMemory()
        let data = try XCTUnwrap(Data(base64Encoded: value))
        guard case .success = decompress(input: InputStream(data: data), output: output, algorithm: .zstd) else {
            throw NSError(domain: "Fixture", code: 1)
        }
        return try JSONDecoder().decode(type, from: XCTUnwrap(output.property(forKey: .dataWrittenToMemoryStreamKey) as? Data))
    }

    private func matrix(_ values: [Double]) -> RBAffineTransform {
        .init(x: SIMD2(values[0], values[1]), y: SIMD2(values[2], values[3]),
              origin: SIMD2(values[4], values[5]))
    }

    private func equal(_ matrix: RBAffineTransform, _ words: [UInt64], _ row: Int,
                       file: StaticString = #filePath, line: UInt = #line) {
        let actual = [matrix.x.x, matrix.x.y, matrix.y.x, matrix.y.y, matrix.origin.x, matrix.origin.y]
        for (index, value) in actual.enumerated() {
            if Double(bitPattern: words[index]).isNaN {
                XCTAssertTrue(value.isNaN, "row \(row) component \(index)", file: file, line: line)
            } else {
                XCTAssertEqual(value.bitPattern, words[index], "row \(row) component \(index)", file: file, line: line)
            }
        }
    }

    func testInversePreservesExactZeroAndNonfiniteOperationOrder() throws {
        let rows = try decode(affineRecords, as: Controls.self).inverse
        XCTAssertEqual(rows.count, 91)
        for (index, row) in rows.enumerated() {
            var value = matrix(row.input.map(Double.init(bitPattern:)))
            XCTAssertEqual(value.invert(), row.success, "row \(index)")
            equal(value, row.output, index)
        }
    }

    func testCompositionPreservesFusedProductsAndTranslationOrder() throws {
        let rows = try decode(affineRecords, as: Controls.self).concat
        XCTAssertEqual(rows.count, 25)
        for (index, row) in rows.enumerated() {
            let left = matrix(row.left.map(Double.init(bitPattern:)))
            let right = matrix(row.right.map(Double.init(bitPattern:)))
            equal(left * right, row.output, index)
        }
    }

    func testPaintAndReceivingTransformsProduceExactCoordinates() throws {
        let rows = try decode(coordinateRecords, as: [Coordinates].self)
        XCTAssertEqual(rows.count, 40)
        for (index, row) in rows.enumerated() {
            var paint = RBFill.Custom(closure: .init(library: ShaderLibrary.default.rbLibrary.library, name: "shape"), bounds: RBRect(.zero))
            paint.transform = matrix(row.paint)
            let output = paint.setCustom(passSize: SIMD2(row.size[0], row.size[1]), transform: matrix(row.matrix))
            XCTAssertEqual(output.flatMap { [$0.x.bitPattern, $0.y.bitPattern] }, row.output, "row \(index)")
        }
    }

    func testCopiedPaintRetainsClosureAndIndependentTransform() {
        let shader = RBShader(function: ShaderFunction(library: .default, name: "shape"), options: [])
        shader.setArgument(.init(type: .float, floats: [1]), at: 0)
        var original = RBFill.Custom(closure: shader.closure,
                                    bounds: RBRect(CGRect(x: 2, y: 3, width: 4, height: 5)), flags: 2)
        original.concat(matrix([1, 0, 0, 1, -2, 1]))
        var copy = original
        XCTAssertTrue(copy.closure === original.closure)
        XCTAssertEqual(copy.bounds, original.bounds)
        XCTAssertEqual(copy.flags, original.flags)
        copy.concat(matrix([2, 0, 0, 3, 1, 2]))
        XCTAssertNotEqual(copy.transform, original.transform)
        shader.setArgument(.init(type: .float, floats: [9]), at: 0)
        XCTAssertFalse(shader.closure === original.closure)
        XCTAssertEqual(original.closure.arguments[0].floats, [1])
        XCTAssertEqual(copy.closure.arguments[0].floats, [1])
        XCTAssertEqual(shader.closure.arguments[0].floats, [9])
    }
}

private let affineRecords = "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"
private let coordinateRecords = "KLUv/WAVGAULADZQKxqQJzHQjCZqSsbY9LddpgCUmSl9uqxf5cY4KiwAIAAgAHo0fb48v1nllxIHRGKgGOSe+ygUAAdJgUFCgDAEFIPQUKmjUCAEEsOhQDgCVUh2aMNSOrmQMU40rb3N1d9+2YZ+9PYkIONd3PJtQxN4JhduXWmhcpoU6Uanl3u4r6edXZVKTT4pFbP8H6FVBgjdBqH+ZzxMzCWz29deWkalMttmk9QutdQYlqrbM40CRqABriIAoC27IA9QSkBAYrcBR3Kn0PqMqjK2xamIaztGTXFmLvqhbzTzB/eNiebGGjeOYD40iXgmnJKdhqbpgc907ts5mUgmRgF2muCNdGAdw2kEn4PSKRNoHwj7P4Bmb+tv5bkuAfBYBCXpvZXMAAJr20OsBuRAPjnGXiTdl8xNGy1qgN+JyXVGx7f8MClHjzULx+5Q4bpu4s9k1KUibjtl2tElQBUmgRu67rhwQxo="
