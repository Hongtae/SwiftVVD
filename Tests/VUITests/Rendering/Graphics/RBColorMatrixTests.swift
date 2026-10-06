import Foundation
import XCTest
@testable import VUI

final class RBColorMatrixTests: XCTestCase {
    private func matrix(_ bits: [UInt16]) -> ColorMatrix {
        var result = ColorMatrix()
        let paths: [WritableKeyPath<ColorMatrix, Float>] = [
            \.r1, \.g1, \.b1, \.a1, \.r2, \.g2, \.b2, \.a2,
            \.r3, \.g3, \.b3, \.a3, \.r4, \.g4, \.b4, \.a4,
            \.r5, \.g5, \.b5, \.a5]
        for (path, value) in zip(paths, bits) { result[keyPath: path] = Float(Float16(bitPattern: value)) }
        return result
    }

    func testMaterializedFunctionCompositionPreservesHalfProductsAndOwners() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "color_matrix_products", withExtension: "json"))
        let rows = try JSONDecoder().decode([[[UInt16]]].self, from: Data(contentsOf: url))
        XCTAssertEqual(rows.count, 387)
        XCTAssertEqual(MemoryLayout<RBColorMatrix>.size, 40)
        for (index, row) in rows.enumerated() {
            let left = RBColorStyle.MatrixFn(RBColorStyle.Matrix(matrix: matrix(row[0])))
            let right = RBColorStyle.MatrixFn(RBColorStyle.Matrix(matrix: matrix(row[1])))
            right.next = left
            let copy = right.copy()
            let product = copy.materialize(options: [])
            let bits = product.columns.flatMap { c in (0..<4).map { c[$0].bitPattern } }
            XCTAssertEqual(bits, row[2], "Product \(index)")
            XCTAssertFalse(copy === right)
            XCTAssertFalse(copy.next === left)
            XCTAssertTrue(right.next === left)
            XCTAssertEqual(right.style.matrix, matrix(row[1]))
            XCTAssertEqual(left.style.matrix, matrix(row[0]))
        }
    }
    func testPremultipliedAdmissionKeepsUnconnectedColorOperandsOut() {
        let matrix = RBColorStyle.MatrixFn(RBColorStyle.Matrix(matrix: .identity))
        var filter = RBFilter.ColorMatrix(options: [], function: matrix, isPremultiplied: true)
        XCTAssertTrue(filter.canRenderPrepared)
        let color = RBColorStyle.MatrixFn(RBColorStyle.ColorMultiply(color: RecordedColor(.init(red: 0.5, green: 0.25, blue: 0.75, opacity: 0.5))))
        matrix.next = color
        XCTAssertFalse(filter.canRenderPrepared)
        filter.isPremultiplied = false
        XCTAssertTrue(filter.canRenderPrepared)
    }

}
