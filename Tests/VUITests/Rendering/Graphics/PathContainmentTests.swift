import XCTest
@testable import VUI

final class PathContainmentTests: XCTestCase {
    func testInsetRoundedRectangleContainsItsHorizontalCenterline() {
        let path = RoundedRectangle(cornerRadius: 4, style: .circular)
            .inset(by: 0.1)
            .path(in: CGRect(x: 0, y: 0, width: 8, height: 8))
        let xs = (0...32).map { CGFloat($0) / 4 }
        let interior = Array(xs.dropFirst().dropLast())

        let ys: [CGFloat] = [4, 4 - 0.000_001, 4 + 0.000_001]
        for y in ys {
            for eoFill in [false, true] {
                let scalar = xs.filter {
                    path.contains(CGPoint(x: $0, y: y), eoFill: eoFill)
                }
                // A pointer supplies one point. Collinear batches use a different bounds gate.
                let single = xs.filter {
                    batchContains(path, [CGPoint(x: $0, y: y)], eoFill: eoFill) == 1
                }
                XCTAssertEqual(scalar, interior, "y=\(y), eoFill=\(eoFill)")
                XCTAssertEqual(single, interior, "y=\(y), eoFill=\(eoFill)")
            }
        }
    }

    func testMaximumRoundedCornersIncludeStationaryEndpointCrossings() {
        for size in [CGSize(width: 8, height: 8), CGSize(width: 20, height: 8), CGSize(width: 8, height: 20)] {
            for style in [RoundedCornerStyle.circular, .continuous] {
                let path = Path(roundedRect: CGRect(origin: .zero, size: size),
                                cornerSize: CGSize(width: size.width * 0.5, height: size.height * 0.5),
                                style: style)
                let inside = [0.25, 0.5, 0.75].flatMap { x in
                    [0.25, 0.5, 0.75].map { y in CGPoint(x: size.width * x, y: size.height * y) }
                }
                let outside = [CGPoint(x: -1, y: size.height * 0.5),
                               CGPoint(x: size.width + 1, y: size.height * 0.5),
                               CGPoint(x: size.width * 0.5, y: -1),
                               CGPoint(x: size.width * 0.5, y: size.height + 1)]
                for evenOdd in [false, true] {
                    for point in inside { XCTAssertTrue(path.contains(point, eoFill: evenOdd)) }
                    for point in outside { XCTAssertFalse(path.contains(point, eoFill: evenOdd)) }
                }
            }
        }
    }

    func testRoundedRectangleRejectsPointsOutsideItsBoundingRect() {
        let path = Path(
            roundedRect: CGRect(x: 0, y: 0, width: 8, height: 8),
            cornerRadius: 4
        )

        XCTAssertTrue(path.contains(CGPoint(x: 4, y: 4)))
        XCTAssertFalse(path.contains(CGPoint(x: 161, y: 4)))
        XCTAssertFalse(path.contains(CGPoint(x: -1, y: 4)))
    }

    func testRectAndEllipseEvaluateDegeneratePointCloudsIndependently() {
        let points = [CGPoint(x: 5, y: 5), CGPoint(x: 5, y: 15)]

        XCTAssertEqual(
            batchContains(Path(CGRect(x: 0, y: 0, width: 10, height: 10)), points),
            1
        )
        XCTAssertEqual(
            batchContains(
                Path(ellipseIn: CGRect(x: 0, y: 0, width: 10, height: 10)),
                points
            ),
            1
        )
    }

    func testSpecializedRectAndEllipseUseObservedBoundaryRules() {
        let rect = Path(CGRect(x: 0, y: 0, width: 10, height: 10))
        XCTAssertTrue(rect.contains(CGPoint(x: 0, y: 0)))
        XCTAssertFalse(rect.contains(CGPoint(x: 10, y: 5)))
        XCTAssertFalse(Path(.zero).contains(.zero))
        XCTAssertTrue(
            Path(CGRect(x: 10, y: 20, width: -3, height: -4))
                .contains(CGPoint(x: 8.5, y: 18))
        )

        let ellipse = Path(ellipseIn: CGRect(x: 0, y: 0, width: 10, height: 10))
        XCTAssertTrue(ellipse.contains(CGPoint(x: 5, y: 5)))
        XCTAssertFalse(ellipse.contains(CGPoint(x: 10, y: 5)))
        XCTAssertFalse(
            Path(ellipseIn: CGRect(x: 10, y: 20, width: -3, height: -4))
                .contains(CGPoint(x: 8.5, y: 18))
        )
    }

    func testRoundedRectBatchGateRejectsOneAxisPointClouds() {
        let path = Path(
            roundedRect: CGRect(x: 0, y: 0, width: 10, height: 10),
            cornerRadius: 2,
            style: .circular
        )

        XCTAssertEqual(
            batchContains(path, [CGPoint(x: 5, y: 4), CGPoint(x: 5, y: 6)]),
            0
        )
        XCTAssertEqual(
            batchContains(path, [CGPoint(x: 4, y: 5), CGPoint(x: 6, y: 5)]),
            0
        )
        XCTAssertEqual(
            batchContains(path, [CGPoint(x: 5, y: 5), CGPoint(x: 5, y: 5)]),
            3
        )
        XCTAssertEqual(
            batchContains(path, [CGPoint(x: 4, y: 4), CGPoint(x: 6, y: 6)]),
            3
        )
    }

    func testBufferBatchGateRejectsOneAxisPointClouds() {
        var path = Path(CGRect(x: 0, y: 0, width: 10, height: 10))
        path.addRect(CGRect(x: 20, y: 20, width: 10, height: 10))

        XCTAssertEqual(
            batchContains(path, [CGPoint(x: 4, y: 5), CGPoint(x: 6, y: 5)]),
            0
        )
        XCTAssertEqual(
            batchContains(path, [CGPoint(x: 5, y: 5), CGPoint(x: 5, y: 5)]),
            3
        )
        XCTAssertEqual(
            batchContains(path, [CGPoint(x: 4, y: 4), CGPoint(x: 6, y: 6)]),
            3
        )
    }

    func testBatchContainmentSubtractsOriginBeforeBoundsGate() {
        let path = Path(
            roundedRect: CGRect(x: 0, y: 0, width: 10, height: 10),
            cornerRadius: 2,
            style: .circular
        )
        let points = [CGPoint(x: 24, y: 34), CGPoint(x: 26, y: 36)]

        XCTAssertEqual(
            batchContains(path, points, origin: CGPoint(x: 20, y: 30)),
            3
        )
    }

    func testCurveBuffersPreserveWindingResults() {
        let quadratic = Path { path in
            path.move(to: CGPoint(x: -12, y: -8))
            path.addQuadCurve(
                to: CGPoint(x: 12, y: -8),
                control: CGPoint(x: -2, y: 22)
            )
            path.closeSubpath()
        }
        let cubic = Path { path in
            path.move(to: CGPoint(x: -12, y: -8))
            path.addCurve(
                to: CGPoint(x: 12, y: -8),
                control1: CGPoint(x: -9, y: 25),
                control2: CGPoint(x: 8, y: 5)
            )
            path.closeSubpath()
        }
        let points = [
            CGPoint(x: -13, y: 0), CGPoint(x: 13, y: 0),
            CGPoint(x: 0, y: -9), CGPoint(x: 0, y: -7),
            CGPoint(x: 0, y: 0), CGPoint(x: 0, y: 6),
            CGPoint(x: 0, y: 8), CGPoint(x: -8, y: 0),
            CGPoint(x: 8, y: 0), CGPoint(x: -5, y: 5),
            CGPoint(x: 5, y: 5), CGPoint(x: 0, y: 15),
        ]

        for eoFill in [false, true] {
            XCTAssertEqual(
                publicContainsMask(quadratic, points, eoFill: eoFill),
                0x2b8
            )
            XCTAssertEqual(
                publicContainsMask(cubic, points, eoFill: eoFill),
                0x3f8
            )
            XCTAssertEqual(
                batchContains(quadratic, points, eoFill: eoFill),
                0x2b8
            )
            XCTAssertEqual(
                batchContains(cubic, points, eoFill: eoFill),
                0x3f8
            )
        }
    }

    func testInsetRoundedCornersKeepInteriorPointsNearEachArc() {
        let path = RoundedRectangle(cornerRadius: 4, style: .circular)
            .inset(by: 0.1)
            .path(in: CGRect(x: 0, y: 0, width: 8, height: 8))
        // The first four points are just inside the curves. Moving each
        // one an additional eighth of a point toward the edge puts it outside.
        let points = [
            CGPoint(x: 3, y: 0.25), CGPoint(x: 7.75, y: 3),
            CGPoint(x: 5, y: 7.75), CGPoint(x: 0.25, y: 5),
            CGPoint(x: 3, y: 0.125), CGPoint(x: 7.875, y: 3),
            CGPoint(x: 5, y: 7.875), CGPoint(x: 0.125, y: 5)
        ]
        for eoFill in [false, true] {
            XCTAssertEqual(publicContainsMask(path, points, eoFill: eoFill), 0x0f)
            XCTAssertEqual(batchContains(path, points, eoFill: eoFill), 0x0f)
        }
    }

    func testMixedSubpathsPreserveCrossingsAfterCloseAndTransform() {
        var path = Path()
        path.move(to: .zero)
        path.addQuadCurve(to: CGPoint(x: 14, y: 1), control: CGPoint(x: 4, y: 21))
        path.addLine(to: CGPoint(x: 19, y: 14))
        path.addCurve(to: CGPoint(x: 1, y: 14),
                      control1: CGPoint(x: 18, y: 3),
                      control2: CGPoint(x: 2, y: 20))
        let open = path
        path.closeSubpath()
        path.addLine(to: CGPoint(x: 15, y: -4))
        path.addLine(to: CGPoint(x: 6, y: 4))
        path.closeSubpath()

        let transform = CGAffineTransform(a: 0.875, b: 0.125, c: -0.125, d: 1, tx: 2.5, ty: -1.25)
        let stroke = StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round)
        let cases: [(Path, UInt64, UInt64)] = [
            (open, 0x227, 0x227),
            (path, 0x0c9, 0x0c9),
            (path.applying(transform), 0x048, 0x048),
            (path.trimmedPath(from: 0.1, to: 0.91), 0x0c8, 0x0c8),
            (open.strokedPath(stroke), 0x2c2, 0x082)
        ]
        let points = [
            CGPoint(x: 3, y: 0.25), CGPoint(x: 1, y: 1),
            CGPoint(x: 5, y: 5), CGPoint(x: 10, y: 10),
            CGPoint(x: 20, y: 20), CGPoint(x: 10, y: 4),
            CGPoint(x: 7, y: 12), CGPoint(x: 16, y: 8),
            CGPoint(x: 12, y: 17), CGPoint(x: 18, y: 11)
        ]
        let origin = CGPoint(x: 27.125, y: -7.625)
        let shifted = points.map { CGPoint(x: $0.x + origin.x, y: $0.y + origin.y) }
        for (index, item) in cases.enumerated() {
            let (value, nonzero, evenOdd) = item
            for eoFill in [false, true] {
                let expected = eoFill ? evenOdd : nonzero
                let message = "path \(index), eoFill=\(eoFill)"
                XCTAssertEqual(publicContainsMask(value, points, eoFill: eoFill), expected, message)
                XCTAssertEqual(batchContains(value, shifted, eoFill: eoFill, origin: origin),
                               expected, message)
            }
        }
    }

    func testContentShapeKeepsIndependentHitsForCollinearPoints() {
        let rect = CGRect(x: 0, y: 0, width: 20, height: 20)
        var path = Path(roundedRect: rect, cornerRadius: 5, style: .circular)
        path.addEllipse(in: CGRect(x: 5, y: 5, width: 10, height: 10))
        let fill = _ContentShapeModifier(shape: path, eoFill: false)
        let hole = _ContentShapeKindModifier(shape: path, eoFill: true, kind: .interaction)
        let preview = _ContentShapeKindModifier(shape: path, eoFill: false, kind: .dragPreview)
        let row = [CGPoint(x: 1, y: 10), CGPoint(x: 10, y: 10),
                   CGPoint(x: 19, y: 10), CGPoint(x: 21, y: 10)]
        XCTAssertEqual(batchContains(path, row), 0)
        row.withUnsafeBufferPointer { points in
            XCTAssertEqual(fill.contains(points: points, size: rect.size).rawValue, 0b0111)
            XCTAssertEqual(hole.contains(points: points, size: rect.size).rawValue, 0b0101)
            XCTAssertEqual(preview.contains(points: points, size: rect.size).rawValue, 0)
        }
    }

    func testRoundedPointCloudStopsAt64WithoutReadingLaterPointsForBounds() {
        let path = Path(roundedRect: CGRect(x: 0, y: 0, width: 20, height: 20), cornerRadius: 5)
        let center = CGPoint(x: 10, y: 10)
        var points = Array(repeating: center, count: 65)
        XCTAssertEqual(batchContains(path, []), 0)
        XCTAssertEqual(batchContains(path, points), .max)
        points[0] = CGPoint(x: 1, y: 10)
        points[64] = CGPoint(x: 10, y: 11)
        XCTAssertEqual(batchContains(path, points), 0)
        points[0] = .zero
        XCTAssertEqual(batchContains(path, points), UInt64.max - 1)
    }

    func testDiagonalWindingUsesVerticalDirectionForEachCrossing() {
        // At y = 1 and y = 3 the right edge of the diamond is at x = 3.
        // Reversing the contour preserves the slope and reverses each crossing.
        let vertices = [CGPoint(x: 0, y: 2), CGPoint(x: 2, y: 0),
                        CGPoint(x: 4, y: 2), CGPoint(x: 2, y: 4)]
        let points = [CGPoint(x: 3.5, y: 1), CGPoint(x: 3.5, y: 3),
                      CGPoint(x: 2, y: 3), CGPoint(x: 1, y: 1.5),
                      CGPoint(x: 2, y: 1)]
        let origin = CGPoint(x: 16.25, y: -7.75)
        let translated = points.map { CGPoint(x: $0.x + origin.x, y: $0.y + origin.y) }

        func check(_ path: Path, nonzero: UInt64, evenOdd: UInt64) {
            for eoFill in [false, true] {
                let expected = eoFill ? evenOdd : nonzero
                XCTAssertEqual(publicContainsMask(path, points, eoFill: eoFill), expected)
                XCTAssertEqual(batchContains(path, translated, eoFill: eoFill, origin: origin),
                               expected)
            }
        }

        for order in [vertices, Array(vertices.reversed())] {
            func append(_ contour: [CGPoint], to path: inout Path) {
                path.move(to: contour[0])
                for point in contour.dropFirst() { path.addLine(to: point) }
                path.closeSubpath()
            }
            var once = Path()
            append(order, to: &once)
            check(once, nonzero: 0x1c, evenOdd: 0x1c)
            var twice = once
            append(order, to: &twice)
            check(twice, nonzero: 0x1c, evenOdd: 0)
            var cancelled = once
            append(Array(order.reversed()), to: &cancelled)
            check(cancelled, nonzero: 0, evenOdd: 0)
        }
    }

    func testStarCenterHasTwoCrossingsWithTheSameSign() {
        let star = [CGPoint(x: 8, y: 0), CGPoint(x: 12, y: 14),
                    CGPoint(x: 0, y: 6), CGPoint(x: 16, y: 6), CGPoint(x: 4, y: 14)]
        let points = [CGPoint(x: 6, y: 8), CGPoint(x: 8, y: 7),
                      CGPoint(x: 8, y: 2), CGPoint(x: 1, y: 2)]
        for order in [star, Array(star.reversed())] {
            var path = Path()
            path.move(to: order[0])
            for point in order.dropFirst() { path.addLine(to: point) }
            path.closeSubpath()
            XCTAssertEqual(publicContainsMask(path, points, eoFill: false), 0b0111)
            XCTAssertEqual(publicContainsMask(path, points, eoFill: true), 0b0100)
            XCTAssertEqual(batchContains(path, points), 0b0111)
            XCTAssertEqual(batchContains(path, points, eoFill: true), 0b0100)
        }
    }

    func testQuadraticContainmentSurvivesTranslationAndReversal() {
        for offset in [CGPoint.zero, CGPoint(x: 0, y: 10),
                       CGPoint(x: 0, y: -4), CGPoint(x: -11, y: 7)] {
            func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                CGPoint(x: offset.x + x, y: offset.y + y)
            }
            for reverse in [false, true] {
                for linearY in [false, true] {
                    var path = Path()
                    let control = linearY ? point(8, 4) : point(4, 8)
                    let end = linearY ? point(8, 8) : point(8, 0)
                    path.move(to: reverse ? end : offset)
                    path.addQuadCurve(to: reverse ? offset : end, control: control)
                    if linearY { path.addLine(to: point(0, 8)) }
                    path.closeSubpath()

                    let points = linearY
                        ? [point(2, 4), point(7, 4), point(3, 1)]
                        : [point(4, 2), point(2, 2), point(1, 3.5)]
                    let expected: UInt64 = linearY ? 1 : 3
                    for even in [false, true] {
                        XCTAssertEqual(publicContainsMask(path, points, eoFill: even), expected)
                        XCTAssertEqual(batchContains(path, points, eoFill: even), expected)
                    }
                }
            }
        }
    }

    func testQuadraticJoinsCountOnlyTheLowerEndpointOfEachEdge() {
        let left = CGPoint(x: 0, y: 4), right = CGPoint(x: 12, y: 4)
        let row = [CGPoint(x: 1, y: 4), CGPoint(x: 6, y: 4), CGPoint(x: 11, y: 4),
                   CGPoint(x: 6, y: 4.001), CGPoint(x: 6, y: 3.999)]
        for reverse in [false, true] {
            for y: CGFloat in [0, 12] {
                let start = reverse ? right : left, end = reverse ? left : right
                var path = Path()
                path.move(to: start)
                path.addQuadCurve(to: end, control: CGPoint(x: 6, y: 0))
                path.addLine(to: CGPoint(x: end.x, y: y))
                path.addLine(to: CGPoint(x: start.x, y: y))
                path.closeSubpath()
                let expected: UInt64 = y == 0 ? 0 : 0x1f
                for even in [false, true] {
                    XCTAssertEqual(publicContainsMask(path, row, eoFill: even), expected)
                    XCTAssertEqual(batchContains(path, row, eoFill: even), expected)
                }
            }
        }
    }

    private func publicContainsMask(
        _ path: Path,
        _ points: [CGPoint],
        eoFill: Bool
    ) -> UInt64 {
        var result: UInt64 = 0
        for (index, point) in points.enumerated() {
            if path.contains(point, eoFill: eoFill) {
                result |= UInt64(1) << UInt64(index)
            }
        }
        return result
    }

    private func batchContains(
        _ path: Path,
        _ points: [CGPoint],
        eoFill: Bool = false,
        origin: CGPoint = .zero
    ) -> UInt64 {
        points.withUnsafeBufferPointer {
            path.contains(points: $0, eoFill: eoFill, origin: origin).rawValue
        }
    }
}
