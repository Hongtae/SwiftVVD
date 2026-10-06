import Foundation
import XCTest
@testable import VUI

final class GraphicsContextAnalyticStrokeTests: XCTestCase {
    private func path() -> Path {
        Path { path in
            path.move(to: CGPoint(x: 1, y: 1))
            path.addLine(to: CGPoint(x: 5, y: 3))
            path.addLine(to: CGPoint(x: 1, y: 3.5))
        }
    }

    func testPointProducerPreservesTangentsGhostsAndMiterTags() throws {
        let expected: [SIMD2<Float>] = [SIMD2(-3, -1), SIMD2(1, 1), SIMD2(5, 3),
                                        SIMD2(1, 3.5), SIMD2(-3, 4)]
        for offset in [SIMD2<Float>.zero, SIMD2(-7, 1)] {
            let points = try XCTUnwrap(RBStroke.polyline(
                path(), style: StrokeStyle(lineWidth: 2, miterLimit: 10), offset: offset))
            XCTAssertEqual(points.map(\.position), expected.map { $0 + offset })
            XCTAssertEqual(points.map(\.join), [-3, 1, 0, 1, -3])
            XCTAssertEqual(points.map(\.radius), [1, 1, 1, 1, 1])
            XCTAssertEqual(points.map(\.alpha), [1, 1, 1, 1, 1])
            XCTAssertEqual(MemoryLayout<RBStroke.LinePoint>.stride, 16)
            XCTAssertEqual(points.withUnsafeBytes { $0.count }, 80)
        }
        XCTAssertEqual(MemoryLayout<StrokeInstance>.stride, 64)
    }

    func testPointProducerRetainsRadiusAcrossMeasuredControls() throws {
        for radius: Float in [0.5, 1, 1.5, 3, 5] {
            let points = try XCTUnwrap(RBStroke.polyline(
                path(), style: StrokeStyle(lineWidth: CGFloat(radius * 2), miterLimit: 10)))
            XCTAssertEqual(points.map(\.radius), Array(repeating: radius, count: 5))
            XCTAssertEqual(points.map(\.join), [-3, 1, 0, 1, -3])
        }
    }

    func testLinearCurveKeepsItsOwnFinalTangent() throws {
        for join in [CGLineJoin.miter, .bevel, .round] {
            for kind in 0..<3 {
                let path = Path { path in
                    path.move(to: CGPoint(x: 4, y: 12))
                    path.addLine(to: CGPoint(x: 16, y: 12))
                    switch kind {
                    case 0: path.addLine(to: CGPoint(x: 16, y: 27))
                    case 1: path.addQuadCurve(to: CGPoint(x: 16, y: 27), control: CGPoint(x: 16, y: 19.5))
                    default: path.addCurve(to: CGPoint(x: 16, y: 27),
                                          control1: CGPoint(x: 16, y: 17), control2: CGPoint(x: 16, y: 22))
                    }
                }
                let points = try XCTUnwrap(RBStroke.polyline(
                    path, style: StrokeStyle(lineWidth: 6, lineJoin: join)))
                let corner: Int16 = join == .miter ? 0 : (join == .bevel ? 2 : 1)
                XCTAssertEqual(points.map(\.join), [-3, 1, corner, 1, -3])
                XCTAssertEqual(points.map(\.position), [SIMD2(-8, 12), SIMD2(4, 12), SIMD2(16, 12),
                                                        SIMD2(16, 27), SIMD2(16, kind == 0 ? 42 : 32)])
            }
        }
    }

    func testCoincidentControlsRetainSubdivisionAndGhosts() throws {
        let positions: [[Float]] = [
            [2.666666030883789, 8, 9, 12, 17, 24, 34.666664123535156],
            [-8, 8, 8.886297225952148, 11.172011375427246, 14.297375679016113,
             17.70262336730957, 20.827987670898438, 23.11370086669922, 24, 40],
            [0, 8, 12.736000061035156, 17.088001251220703, 20.672000885009766,
             23.104000091552734, 24, 32]
        ]
        for cap in [CGLineCap.butt, .square, .round] {
            for kind in 0..<3 {
                let path = Path { path in
                    path.move(to: CGPoint(x: 8, y: 16))
                    switch kind {
                    case 0:
                        path.addQuadCurve(to: CGPoint(x: 24, y: 16), control: CGPoint(x: 8, y: 16))
                    case 1:
                        path.addCurve(to: CGPoint(x: 24, y: 16),
                                      control1: CGPoint(x: 8, y: 16), control2: CGPoint(x: 24, y: 16))
                    default:
                        path.addCurve(to: CGPoint(x: 24, y: 16),
                                      control1: CGPoint(x: 16, y: 16), control2: CGPoint(x: 24, y: 16))
                    }
                }
                let points = try XCTUnwrap(RBStroke.polyline(
                    path, style: StrokeStyle(lineWidth: 6, lineCap: cap)))
                XCTAssertEqual(points.map(\.position), positions[kind].map { SIMD2($0, 16) })
                XCTAssertEqual(points.map(\.join), [-3] + Array(repeating: 1, count: points.count - 2) + [-3])
                XCTAssertEqual(points.map(\.radius), Array(repeating: 3, count: points.count))
                XCTAssertEqual(points.map(\.alpha), Array(repeating: 1, count: points.count))
            }
        }
    }

    func testUnsupportedStrokeBranchesRemainWithTheirExistingConsumer() {
        var threeLines = path()
        threeLines.addLine(to: CGPoint(x: 5, y: 5))
        var larger = threeLines
        larger.addLine(to: CGPoint(x: 1, y: 6))
        var style = StrokeStyle(lineWidth: 2)
        for cap in [CGLineCap.square, .round] {
            style.lineCap = cap
            XCTAssertNotNil(RBStroke.polyline(larger, style: style))
        }
        style.lineCap = .butt
        style.miterLimit = 1
        XCTAssertNotNil(RBStroke.polyline(threeLines, style: style))
        XCTAssertNotNil(RBStroke.polyline(larger, style: style))
        style.miterLimit = 10
        style.dash = [1, 1]
        XCTAssertNil(RBStroke.polyline(path(), style: style))
        style.dash = []
        style.lineWidth = 0.5
        XCTAssertNil(RBStroke.polyline(path(), style: style))
        style.lineWidth = 2
        var closed = path()
        closed.closeSubpath()
        XCTAssertNotNil(RBStroke.polyline(closed, style: style))
        let curve = Path { path in
            path.move(to: CGPoint(x: 1, y: 1))
            path.addQuadCurve(to: CGPoint(x: 5, y: 3), control: CGPoint(x: 3, y: 4))
        }
        XCTAssertNil(RBStroke.polyline(curve, style: style))
    }
}
