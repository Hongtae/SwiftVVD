import Foundation
import VVD
import XCTest
@testable import VUI

final class RBRasterAxisTests: XCTestCase {
    func testTriangleAndAxisShareCenteredSteps() throws {
        // Non-dyadic edge lengths separate a centered multiplication
        // from rounding the even origin and half-step independently.
        let samples: [(Int, Int, UInt32, UInt32)] = [
            (33, 16, 0x3f800002, 0x3f800001),
            (33, 16, 0x3f7ffffe, 0x3f7ffffe),
            (36, 4, 0x3f7f8000, 0x3f7fefff),
            (36, 22, 0x3f7f8000, 0x3f7fafff),
            (35, 2, 0x3f7f0002, 0x3f7fedb6),
            (40, 2, 0x3f7f0000, 0x3f7fefff)
        ]
        let height = UInt64(64 * RBRasterAxis.ticksPerPixel)
        for (width, index, end, expected) in samples {
            let span = UInt64(width * RBRasterAxis.ticksPerPixel)
            let area = RBRasterAxis.normalizedArea(span * height, rounding: .raster)
            let delta = Float(bitPattern: end) - 1
            let u = try XCTUnwrap(RBRasterAxis.prepare(delta: delta,
                                                       perpendicular: height, area: area))
            let v = try XCTUnwrap(RBRasterAxis.derivative(0, along: 0, minus: 0, along: 0, area: area))
            let plane = try XCTUnwrap(RBRasterAxis.Plane(a: u, b: v, offset: .zero, first: 1))
            let words = try XCTUnwrap(u.centerWords(from: 1, at: 0, pixels: 0..<32))
            XCTAssertEqual(words, (0..<32).map { plane.sample($0, 0) })
            XCTAssertEqual(words[index], expected)
            XCTAssertEqual(u.center(from: 1, at: 0, pixel: index)?.bitPattern, expected)
        }
    }

    func testGuardReciprocalAcrossExponents() {
        let inputs: [(UInt32, UInt32)] = [
            (0x40800000, 0x3e800000),
            (0x40800500, 0x3e7ff601),
            (0x40b00001, 0x3e3a2e8a),
            (0x40dabcd5, 0x3e15ce18),
            (0x40fff002, 0x3e000800)
        ]
        for (word, expected) in inputs {
            for scale: Float in [0.25, 1, 8, 64] {
                let value = RBRasterAxis.clipReciprocal(Float(bitPattern: word) * scale)
                XCTAssertEqual((value * scale).bitPattern, expected)
            }
        }
    }

    func testScissorChangesTheFirstDerivativeGroupAtAnOddCorner() throws {
        // Preserve the submitted binary32 positions. Their first covered
        // corner uses different helper lanes after the scissor moves.
        let left = Float(bitPattern: 0xc022aaab)
        let right = Float(bitPattern: 0x40080001)
        let top = Float(bitPattern: 0x401d5556)
        let bottom = Float(bitPattern: 0xc0095556)
        let u = Float(bitPattern: 0x3f01bcd0)
        let edges = SIMD2(Float(bitPattern: 0x3d944580), Float(bitPattern: 0x3d865efc))
        let alpha: Float = 0.375
        let color = (alpha, alpha, alpha, alpha)
        let quad = [
            _Vertex(position: (left, top), texcoord: (-u, -0.5), color: color),
            _Vertex(position: (right, top), texcoord: (u, -0.5), color: color),
            _Vertex(position: (right, bottom), texcoord: (u, 0.5), color: color),
            _Vertex(position: (left, bottom), texcoord: (-u, 0.5), color: color)
        ]
        let viewport = CGRect(x: 23, y: 17, width: 48, height: 48)
        func coverage(_ scissor: SIMD4<UInt32>) throws -> Float {
            let mesh = try XCTUnwrap(RBPrimitiveRaster.InverseRectangle.mesh(
                quad, edges: edges, viewport: viewport, scissor: scissor))
            guard mesh.count.isMultiple(of: 4) else {
                XCTFail("A complete quad is required for each span")
                return .nan
            }
            // Sample the same center at (35.5, 29.5) in both meshes.
            let x = Float(35.5 - 47) / 24
            let y = Float(41 - 29.5) / 24
            var samples = [Float]()
            for i in stride(from: 0, to: mesh.count, by: 4) {
                let a = mesh[i].position
                let b = mesh[i + 2].position
                if a.0 <= x && x < b.0 && a.1 >= y && y > b.1 {
                    samples.append(mesh[i].color.3)
                }
            }
            XCTAssertEqual(samples.count, 1)
            return try XCTUnwrap(samples.first)
        }
        XCTAssertEqual(try coverage(SIMD4(23, 17, 48, 48)), alpha)
        XCTAssertEqual(try coverage(SIMD4(35, 29, 25, 25)), 0)
    }
}
