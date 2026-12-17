import Foundation
import XCTest
@testable import VUI

final class GraphicsContextImageTilePlaneTests: XCTestCase {
    private let viewport = CGRect(x: 0, y: 0, width: 32, height: 32)

    // Construct the strip with the original paint endpoints, including
    // the small residue left by the transform at the leading edge.
    private func strip(_ x: (Int, Int), _ y: (Int, Int),
                       _ u: (UInt32, UInt32), _ v: (UInt32, UInt32)) -> [_Vertex] {
        func vertex(_ x: Int, _ y: Int, _ u: UInt32, _ v: UInt32) -> _Vertex {
            _Vertex(position: (Float(x) / 4096 - 1, 1 - Float(y) / 4096),
                    texcoord: (0, 0), color: (Float(bitPattern: u), Float(bitPattern: v), 0, 0))
        }
        return [vertex(x.1, y.0, u.1, v.0), vertex(x.0, y.0, u.0, v.0),
                vertex(x.1, y.1, u.1, v.1), vertex(x.0, y.1, u.0, v.1)]
    }

    func testRectangleBoundaryCentersRetainEachRoundedAxis() throws {
        let target = CGRect(x: 0, y: 0, width: 48, height: 48)
        func vertex(_ x: Float, _ y: Float) -> _Vertex {
            _Vertex(position: (x / 24 - 1, 1 - y / 24),
                    texcoord: (0, 0), color: (1, 1, 1, 1))
        }
        var box = [vertex(11.5, 13.5), vertex(34, 13.5),
                   vertex(34, 32.5), vertex(11.5, 32.5)]
        let edges = SIMD2(Float(bitPattern: 0x3f0a1af2), Float(bitPattern: 0x3ee50d78))
        func samples() -> SIMD4<Float>? {
            RBPrimitiveRaster.rectangleEdgeCenters(for: box, in: target,
                halfWidth: Float(bitPattern: 0x3f179435), edges: edges)
        }
        let p = try XCTUnwrap(samples())
        // The left and bottom distances are exactly zero. At the top
        // edge two extra units in the last place change the derivative.
        XCTAssertEqual(p.x, -edges.x)
        XCTAssertEqual(p.y.bitPattern, 0xbee50d7a)
        XCTAssertEqual(p.z.bitPattern, 0x3f10d793)
        XCTAssertEqual(p.w, edges.y)
        box[1] = vertex(34, 13.75)
        XCTAssertNil(samples())
        box[1] = vertex(34, 13.5)
        box[0] = vertex(-14, 13.5)
        box[3] = vertex(-14, 32.5)
        XCTAssertNil(samples())
    }

    func testRectangleCornerUsesBothCoverageCoordinates() throws {
        let vertices = strip((1664, 7296), (1920, 7552), (0, 0), (0, 0))
        var box = vertices
        for i in 0..<4 {
            box[i].texcoord = (i % 2 == 0 ? 0.5 : -0.5, i < 2 ? -0.5 : 0.5)
        }
        let plane = try XCTUnwrap(RBPrimitiveRaster.coverageTilePlane(for: box, in: viewport))
        XCTAssertFalse(plane.transposed)
        let center = plane.origin &+ plane.step &* SIMD2<Int32>(55, 17)
        XCTAssertEqual(center.x, -center.y)
        XCTAssertEqual(plane.exponent.x, plane.exponent.y)
        let unit = Float(sign: .plus, exponent: Int(plane.exponent.x), significand: 1)
        XCTAssertEqual(Float(center.x) * unit, Float(10) / 22)
        box[3].texcoord.1 = 0
        XCTAssertNil(RBPrimitiveRaster.coverageTilePlane(for: box, in: viewport))
    }

    func testSharedTileUsesTheScissorWithoutClippingItsEndpoints() throws {
        let strip = strip((-32 * 256, 64 * 256), (-24 * 256, 48 * 256),
                          (Float(-4.4375).bitPattern, Float(7.5625).bitPattern),
                          (Float(-6.375).bitPattern, Float(11.625).bitPattern))
        let vertices = [strip[1], strip[0], strip[2], strip[3]]
        XCTAssertNil(RBPrimitiveRaster.sharedImageTilePlane(for: vertices, in: viewport))
        let scissor = CGRect(x: 0, y: 0, width: 32, height: 24)
        let plane = try XCTUnwrap(RBPrimitiveRaster.sharedImageTilePlane(
            for: vertices, in: viewport, scissor: scissor))
        XCTAssertFalse(plane.transposed)
        XCTAssertEqual(plane.origin.x + 7 * plane.step.x, 0)
        let unit = Float(sign: .plus, exponent: Int(plane.exponent.x), significand: 1)
        XCTAssertEqual(Float(16 * plane.step.x) * unit, 1)
        let next = CGRect(x: 1, y: 0, width: 32, height: 24)
        XCTAssertNil(RBPrimitiveRaster.sharedImageTilePlane(for: vertices, in: viewport, scissor: next))
    }

    func testSharedTileRequiresBothTrianglesToAgree() throws {
        let strip = strip((1814, 5674), (5952, 1584),
                          (0x3f99999b, 0xc074ccce), (0xbeccccca, 0xc0e73333))
        let vertices = [strip[1], strip[0], strip[2], strip[3]]
        XCTAssertNil(RBPrimitiveRaster.sharedImageTilePlane(for: vertices, in: viewport))
        XCTAssertNil(RBPrimitiveRaster.tiledImageViewport(for: vertices, in: viewport))

        var clipped = vertices
        clipped[1].position.0 = 2
        let raster = try XCTUnwrap(RBPrimitiveRaster.tiledImageViewport(for: clipped, in: viewport))
        XCTAssertTrue(raster.contains(viewport))
        XCTAssertGreaterThanOrEqual(raster.maxX, 48)
        clipped[1].position.0 = 8192
        XCTAssertNil(RBPrimitiveRaster.tiledImageViewport(for: clipped, in: viewport))
    }

    func testObliqueRepeatKeepsSeparatePaintPlanesAcrossTheDiagonal() throws {
        func vertex(_ x: Float, _ y: Float, u: Float, v: Float) -> _PrimitiveGradientVertex {
            _PrimitiveGradientVertex(position: SIMD2(x / 16 - 1, 1 - y / 16),
                                     coordinate: SIMD2(u, v), primitivePosition: .zero)
        }
        let vertices = [vertex(4, 2, u: 0, v: 0), vertex(20, 6, u: 1, v: 0),
                        vertex(16, 22, u: 1, v: 1), vertex(0, 18, u: 0.125, v: 1)]
        let origin = SIMD2<Float>(16, 16)
        let pair = try XCTUnwrap(RBPrimitiveRaster.obliqueImagePaintPlanes(
            for: vertices, in: viewport, origin: origin))
        XCTAssertNotEqual(pair.first.xSlope.x, pair.second.xSlope.x)
        for (plane, indices) in [(pair.first, [1, 0, 2]), (pair.second, [0, 2, 3])] {
            for i in indices {
                let vertex = vertices[i]
                let pixel = vertex.position * SIMD2(16, -16)
                let uv = plane.offset + plane.xSlope * pixel.x + plane.ySlope * pixel.y
                XCTAssertEqual(uv.x, vertex.coordinate.x, accuracy: 1e-6)
                XCTAssertEqual(uv.y, vertex.coordinate.y, accuracy: 1e-6)
            }
        }
    }

    func testMirroredStripKeepsBothTriangleOrigins() throws {
        let strip = strip((1814, 5674), (5952, 1584),
                          (0x3f99999b, 0xc074ccce), (0xbeccccca, 0xc0e73333))
        let planes = try XCTUnwrap(RBPrimitiveRaster.imageTilePlanes(for: strip, in: viewport))
        let lower = try XCTUnwrap(RBPrimitiveRaster.imageTilePlanes(for: strip, in: viewport, rounding: .lower))
        let upper = try XCTUnwrap(RBPrimitiveRaster.imageTilePlanes(for: strip, in: viewport, rounding: .upper))
        XCTAssertEqual(planes.count, 2)
        // Area 16,860,480 rounds up even though nearest-even rounds down.
        XCTAssertEqual(planes, upper)
        for (i, plane) in planes.enumerated() {
            let unit = Float(sign: .plus, exponent: Int(plane.exponent.x), significand: 1)
            XCTAssertFalse(plane.transposed)
            let lowUnit = Float(sign: .plus, exponent: Int(lower[i].exponent.x), significand: 1)
            XCTAssertEqual((Float(lower[i].origin.x) * lowUnit).bitPattern, 0x4063ef74)
            XCTAssertEqual((Float(plane.origin.x) * unit).bitPattern, i == 0 ? 0x4063ef75 : 0x4063ef74)
            XCTAssertEqual((Float(plane.step.x) * unit * 2).bitPattern, 0xbeaaa19e)
            XCTAssertEqual(Float(lower[i].step.x) * lowUnit, Float(plane.step.x) * unit)
        }
    }

    func testTileBoundsPreserveSeparateStepsAndRejectUnrepresentableStrips() throws {
        // The unmirrored strip takes the lower reciprocal. At (16, 15)
        // using the upper value changes which vertical repeat is sampled.
        let direct = strip((1968, 5520), (1328, 6208),
                           (0xb42e0000, 0x40940000), (0xb4890000, 0x40f40000))
        let selected = try XCTUnwrap(RBPrimitiveRaster.imageTilePlanes(for: direct, in: viewport))
        XCTAssertEqual(selected, RBPrimitiveRaster.imageTilePlanes(for: direct, in: viewport, rounding: .lower))
        XCTAssertNotEqual(selected, RBPrimitiveRaster.imageTilePlanes(for: direct, in: viewport, rounding: .upper))

        let original = strip((1827, 5601), (1262, 6264),
                             (0xb3bf4000, 0x40940000), (0xb2d80000, 0x40f3ffff))
        let planes = try XCTUnwrap(RBPrimitiveRaster.imageTilePlanes(for: original, in: viewport))
        XCTAssertEqual(planes.first, planes.last)
        let plane = try XCTUnwrap(planes.first)
        let unit = Float(sign: .plus, exponent: Int(plane.exponent.x), significand: 1)
        let lower = try XCTUnwrap(RBPrimitiveRaster.imageTilePlanes(for: original, in: viewport,
                                                                   rounding: .lower)?.first)
        let lowUnit = Float(sign: .plus, exponent: Int(lower.exponent.x), significand: 1)
        XCTAssertEqual((Float(lower.step.x) * lowUnit * 2).bitPattern, 0x3ea0a0a0)
        XCTAssertEqual((Float(plane.step.x) * unit * 2).bitPattern, 0x3ea0a0a1)

        let transposed = original.map { vertex in
            var result = vertex
            result.color = (vertex.color.1, vertex.color.0, 0, 0)
            return result
        }
        let swapped = try XCTUnwrap(RBPrimitiveRaster.imageTilePlanes(for: transposed, in: viewport)?.first)
        XCTAssertTrue(swapped.transposed)
        XCTAssertEqual(swapped.origin.y, plane.origin.x)
        XCTAssertEqual(swapped.step.y, plane.step.x)
        XCTAssertEqual(swapped.exponent.y, plane.exponent.x)
        let shifted = viewport.offsetBy(dx: 32, dy: 32)
        XCTAssertEqual(RBPrimitiveRaster.imageTilePlanes(for: original, in: shifted), planes)
        XCTAssertNil(RBPrimitiveRaster.imageTilePlanes(for: original, in: viewport.offsetBy(dx: 16, dy: 0)))
        var invalid = original
        invalid[3].color.0 = invalid[3].color.0.nextUp
        XCTAssertNil(RBPrimitiveRaster.imageTilePlanes(for: invalid, in: viewport))
        invalid = original
        invalid[0].position.1 = .nan
        XCTAssertNil(RBPrimitiveRaster.imageTilePlanes(for: invalid, in: viewport))
        let steep = strip((0, 1), (0, 256), (0x30000000, 0x3f800001), (0, 0x3f800000))
        XCTAssertNil(RBPrimitiveRaster.imageTilePlanes(for: steep, in: viewport))
    }

    func testCollapsedStretchCenterPreservesTheLeadingCap() throws {
        // A one-point destination is narrower than the two caps together.
        // Check the sole covered center on both vertically flipped strips.
        for reversed in [false, true] {
            let vertices = strip((3312, 3504), reversed ? (3888, 3568) : (3568, 3888),
                                 (0x32200000, 0x3e800001),
                                 reversed ? (0xb2900000, 0xbf000000) : (0xb2d00000, 0x3effffff))
            let planes = try XCTUnwrap(RBPrimitiveRaster.imageTilePlanes(for: vertices, in: viewport))
            XCTAssertEqual(planes.first, planes.last)
            let plane = try XCTUnwrap(planes.first)
            let center = plane.origin &+ plane.step &* SIMD2(27, 29)
            let u = Float(sign: .plus, exponent: Int(plane.exponent.x), significand: Float(center.x))
            let v = Float(sign: .plus, exponent: Int(plane.exponent.y), significand: Float(center.y))
            XCTAssertEqual(u.bitPattern, 0x3e400004)
            XCTAssertEqual(v.bitPattern, reversed ? 0xbe8cccd2 : 0x3e666679)
        }
    }

    func testInheritedTileUsesRoundedVertexEndpoints() throws {
        // A small residual in the paint translation disappears in the
        // vertex FMAs. Reusing the translation would wrap just below 8.
        func vertex(_ x: Float, _ y: Float, _ u: Float, _ v: Float) -> _PrimitiveGradientVertex {
            _PrimitiveGradientVertex(position: SIMD2(x, y), coordinate: SIMD2(u, v),
                                     primitivePosition: .zero)
        }
        let corners = [
            vertex(-0.921875, 0.84375, 11.1875, 18.875),
            vertex(0.921875, 0.84375, -10.9375, 18.875),
            vertex(0.921875, -0.796875, -10.9375, -20.5),
            vertex(-0.921875, -0.796875, 11.1875, -20.5)
        ]
        let plane = try XCTUnwrap(RBPrimitiveRaster.exactImageTilePlane(for: corners, in: viewport))
        let center = SIMD2<Float>(5.5, 3.5) - plane.origin
        XCTAssertEqual(plane.offset + plane.x * center.x + plane.y * center.y, SIMD2(8, 17.375))
        var split = corners
        split[0].coordinate.x = split[0].coordinate.x.nextUp
        XCTAssertNil(RBPrimitiveRaster.exactImageTilePlane(for: split, in: viewport))
    }
}
