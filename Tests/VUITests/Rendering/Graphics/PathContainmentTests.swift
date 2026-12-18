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
        XCTAssertFalse(Path(ellipseIn: .zero).contains(.zero))
    }

    func testSignedEllipseFramesUseTheDrawnCenter() {
        let points = [CGPoint(x: 8.5, y: 18), CGPoint(x: 11.5, y: 22),
                      CGPoint(x: 8.5, y: 22), CGPoint(x: 11.5, y: 18)]
        let origin = CGPoint(x: -17.5, y: 29.75)
        let shifted = points.map { CGPoint(x: $0.x + origin.x, y: $0.y + origin.y) }
        let sizes = [(-3, -4), (3, 4), (-3, 4), (3, -4)]
        for (index, size) in sizes.enumerated() {
            let rect = CGRect(x: 10, y: 20, width: size.0, height: size.1)
            let path = Path(ellipseIn: rect)
            var buffer = Path()
            buffer.move(to: rect.origin)
            buffer.addEllipse(in: rect)
            let center = points[index]
            let right = CGPoint(x: center.x + 1.5, y: center.y)
            let top = CGPoint(x: center.x, y: center.y - 2)
            XCTAssertEqual(path.currentPoint, right)
            let expected = UInt64(1) << index
            for even in [false, true] {
                XCTAssertEqual(publicContainsMask(path, points, eoFill: even), expected)
                XCTAssertEqual(publicContainsMask(buffer, points, eoFill: even), expected)
                XCTAssertEqual(batchContains(path, shifted, eoFill: even, origin: origin),
                               expected)
                XCTAssertFalse(path.contains(right, eoFill: even))
                XCTAssertFalse(path.contains(top, eoFill: even))
                XCTAssertTrue(path.contains(CGPoint(x: center.x + 1, y: center.y + 1),
                                            eoFill: even))
            }
        }
        for (w, h) in [(0, -4), (-3, 0), (0, 4), (3, 0)] {
            let rect = CGRect(x: 10, y: 20, width: w, height: h)
            let path = Path(ellipseIn: rect)
            XCTAssertFalse(path.contains(CGPoint(x: rect.midX, y: rect.midY)))
            XCTAssertEqual(batchContains(path, points), 0)
        }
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
            (open, 0x0c8, 0x0c8),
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

    func testCubicContainmentHandlesReducedDegreeAndStationaryCrossings() {
        for reverse in [false, true] {
            for offset in [CGPoint.zero, CGPoint(x: -7, y: 10)] {
                func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                    CGPoint(x: x + offset.x, y: y + offset.y)
                }
                let a = point(0, 0), b = point(12, 0)
                let c = point(12, 12), d = point(0, 12)
                func check(_ first: CGPoint, _ second: CGPoint, end: CGPoint,
                           points: [CGPoint], mask: UInt64) {
                    var path = Path()
                    path.move(to: reverse ? end : a)
                    path.addCurve(to: reverse ? a : end,
                                  control1: reverse ? second : first,
                                  control2: reverse ? first : second)
                    if end == c { path.addLine(to: d) }
                    path.closeSubpath()
                    for even in [false, true] {
                        XCTAssertEqual(publicContainsMask(path, points, eoFill: even), mask)
                        XCTAssertEqual(batchContains(path, points, eoFill: even), mask)
                    }
                }
                // y = 36t(1 - t), then y = 12t.
                check(d, c, end: b,
                      points: [point(2, 2), point(10, 2), point(6, 8),
                               point(2, 8), point(10, 8), point(6, 9.1)],
                      mask: 0x07)
                check(point(12, 4), point(12, 8), end: c,
                      points: [point(2, 6), point(11.5, 6), point(7, 1),
                               point(6, 11), point(11, 2)],
                      mask: 0x09)
                // The horizontal tangent at t = 1/2 still crosses y = 6.
                check(point(4, 12), point(8, 0), end: c,
                      points: [point(2, 6), point(10, 6), point(10, 5),
                               point(2, 7), point(2, 5.99), point(10, 6.01),
                               point(7.75, 6), point(8.75, 6)],
                      mask: 0x19)
            }
        }
    }

    func testCubicJoinsAndTangentsAgreeWithIntegerOrdinates() {
        // Uniformly spaced x controls make t = x / 12. Evaluate the
        // ordinate with integer weights, independently of the root solver.
        let controls = [(0, 6, 8, 6), (1, 0, 0, 3), (0, 6, 0, 6),
                        (4, 3, 0, 4), (0, 0, 1, 3), (3, 3, 0, 6)]
        for (y0, y1, y2, y3) in controls {
            var points: [CGPoint] = []
            var expected: UInt64 = 0
            for x in [1, 4, 6, 7, 8, 11] {
                let u = 12 - x
                let value = y0 * u * u * u + 3 * y1 * u * u * x
                    + 3 * y2 * u * x * x + y3 * x * x * x
                for y in 0...9 where y * 1728 != value {
                    if y * 1728 > value { expected |= 1 << points.count }
                    points.append(CGPoint(x: x, y: y))
                }
            }
            for reverse in [false, true] {
                let a = CGPoint(x: 0, y: y0), b = CGPoint(x: 4, y: y1)
                let c = CGPoint(x: 8, y: y2), d = CGPoint(x: 12, y: y3)
                var path = Path()
                path.move(to: reverse ? d : a)
                path.addCurve(to: reverse ? a : d,
                              control1: reverse ? c : b,
                              control2: reverse ? b : c)
                path.addLine(to: CGPoint(x: reverse ? 0 : 12, y: 12))
                path.addLine(to: CGPoint(x: reverse ? 12 : 0, y: 12))
                path.closeSubpath()
                for even in [false, true] {
                    XCTAssertEqual(publicContainsMask(path, points, eoFill: even), expected)
                    XCTAssertEqual(batchContains(path, points, eoFill: even), expected)
                }
            }
        }
    }

    func testCurvedCapsContainPointsOneStepInsideTheJoin() {
        // Just below the join's y, the entry x changes quadratically.
        // Its displacement is smaller than one representable x step.
        for y: CGFloat in [-3, 0.125, 1, 11.5] {
            let a = CGPoint(x: 1, y: y), b = CGPoint(x: 4, y: y)
            let left = CGPoint(x: 1, y: y - 0.5), right = CGPoint(x: 4, y: y - 0.5)
            for reverse in [false, true] {
                for quadratic in [false, true] {
                    let start = reverse ? b : a, end = reverse ? a : b
                    var path = Path()
                    path.move(to: start)
                    var points = [CGPoint(x: a.x.nextUp, y: y.nextDown),
                                  CGPoint(x: 2.5, y: y.nextDown)]
                    if quadratic {
                        path.addQuadCurve(to: end, control: left)
                    } else {
                        path.addCurve(to: end,
                                      control1: reverse ? right : left,
                                      control2: reverse ? left : right)
                        points.append(CGPoint(x: b.x.nextDown, y: y.nextDown))
                    }
                    path.addLine(to: CGPoint(x: end.x, y: y + 1))
                    path.addLine(to: CGPoint(x: start.x, y: y + 1))
                    path.closeSubpath()
                    points.append(CGPoint(x: 2.5, y: y + 0.5))
                    let expected: UInt64 = (1 << points.count) - 1
                    for even in [false, true] {
                        XCTAssertEqual(publicContainsMask(path, points, eoFill: even), expected)
                        XCTAssertEqual(batchContains(path, points, eoFill: even), expected)
                    }
                }
            }
        }
    }

    func testTurningCurvesDistinguishAdjacentPointsOnOppositeSides() {
        var quad = Path()
        quad.move(to: CGPoint(x: 4, y: 3))
        quad.addQuadCurve(to: CGPoint(x: 12, y: 10), control: CGPoint(x: 13, y: 1))
        quad.closeSubpath()

        var cubic = Path()
        cubic.move(to: CGPoint(x: 8, y: 13))
        cubic.addCurve(to: CGPoint(x: 16, y: 3),
                       control1: CGPoint(x: 4, y: 6),
                       control2: CGPoint(x: 4, y: 0))
        cubic.closeSubpath()

        // Exact points at t = 1/2. Each curve turns on both axes.
        let pairs = [(quad, CGPoint(x: 10.5, y: 3.75), UInt64(0b1001)),
                     (cubic, CGPoint(x: 6, y: 4.25), UInt64(0b1010))]
        for (path, point, expected) in pairs {
            let points = [CGPoint(x: point.x.nextDown, y: point.y),
                          CGPoint(x: point.x.nextUp, y: point.y),
                          CGPoint(x: point.x, y: point.y.nextDown),
                          CGPoint(x: point.x, y: point.y.nextUp)]
            for even in [false, true] {
                let mask = publicContainsMask(path, points, eoFill: even)
                XCTAssertEqual(mask, expected)
            }
        }
    }

    func testRetracedDiagonalHasNoAreaBesideTheCurve() {
        let a = CGPoint(x: 6, y: 3), b = CGPoint(x: 9, y: 11)
        for reverse in [false, true] {
            var path = Path()
            path.move(to: reverse ? b : a)
            path.addQuadCurve(to: reverse ? a : b, control: b)
            path.closeSubpath()
            let middle = CGPoint(x: 7.3125, y: 6.5)
            let points = [CGPoint(x: middle.x, y: middle.y.nextDown),
                          CGPoint(x: middle.x, y: middle.y.nextUp)]
            for even in [false, true] {
                XCTAssertEqual(publicContainsMask(path, points, eoFill: even), 0)
            }
        }
    }

    func testOpenContoursCloseOnlyForContainment() {
        let a = CGPoint.zero
        let b = CGPoint(x: 12, y: 0)
        let c = CGPoint(x: 12, y: 12)
        let d = CGPoint(x: 0, y: 12)
        let points = [CGPoint(x: 2, y: 1), CGPoint(x: 3, y: 9),
                      CGPoint(x: 11, y: 3), CGPoint(x: 5, y: 7),
                      CGPoint(x: 7, y: 5)]
        let translated = points.map { CGPoint(x: $0.x + 16, y: $0.y) }

        func check(_ path: Path, _ samples: [CGPoint], _ expected: UInt64,
                   line: UInt = #line) {
            let origin = CGPoint(x: 27.125, y: -7.625)
            let shifted = samples.map { CGPoint(x: $0.x + origin.x, y: $0.y + origin.y) }
            for even in [false, true] {
                XCTAssertEqual(publicContainsMask(path, samples, eoFill: even),
                               expected, line: line)
                XCTAssertEqual(batchContains(path, shifted, eoFill: even, origin: origin),
                               expected, line: line)
            }
        }

        for reverse in [false, true] {
            let start = reverse ? c : a
            let end = reverse ? a : c
            var edge = Path()
            edge.move(to: start)
            edge.addLine(to: end)
            check(edge, points, 0)

            var triangle = Path()
            triangle.move(to: start)
            triangle.addLine(to: b)
            triangle.addLine(to: end)
            check(triangle, points, 0x15)
            XCTAssertEqual(triangle.currentPoint, end)
            var elements: [Path.Element] = []
            triangle.forEach { elements.append($0) }
            XCTAssertEqual(elements, [.move(to: start), .line(to: b), .line(to: end)])

            var pair = triangle
            pair.move(to: CGPoint(x: 16, y: 0))
            pair.addLine(to: CGPoint(x: 28, y: 0))
            pair.addLine(to: CGPoint(x: 28, y: 12))
            check(pair, points + translated, 0x2b5)

            triangle.closeSubpath()
            check(triangle, points, 0x15)
            triangle.addLine(to: d)
            triangle.addLine(to: end)
            check(triangle, points, 0x1f)
        }
    }

    func testRetracedCurvesCancelLikeReversedLines() {
        let a = CGPoint.zero
        let b = CGPoint(x: 3, y: 3)
        let points = [a, CGPoint(x: 1, y: 1), CGPoint(x: 2, y: 2), b,
                      CGPoint(x: 1, y: 1.125), CGPoint(x: 2, y: 1.75)]
        for reverse in [false, true] {
            let start = reverse ? b : a
            let end = reverse ? a : b
            var base = Path()
            base.move(to: start)
            var quad = base
            quad.addQuadCurve(to: end, control: CGPoint(x: 1.5, y: 1.5))
            var cubic = base
            cubic.addCurve(to: end,
                           control1: points[reverse ? 2 : 1],
                           control2: points[reverse ? 1 : 2])
            var folded = base
            folded.addCurve(to: start,
                            control1: CGPoint(x: -3, y: -3),
                            control2: CGPoint(x: 6, y: 6))
            for var path in [quad, cubic, folded] {
                path.closeSubpath()
                for even in [false, true] {
                    XCTAssertEqual(publicContainsMask(path, points, eoFill: even), 0)
                    XCTAssertEqual(batchContains(path, points, eoFill: even), 0)
                }
            }
        }
    }

    func testCoincidentEndpointsAndShallowArcsCanEncloseArea() {
        var loop = Path()
        loop.move(to: .zero)
        loop.addCurve(to: .zero,
                      control1: CGPoint(x: 12, y: 0),
                      control2: CGPoint(x: 0, y: 12))
        var shallow = Path()
        shallow.move(to: .zero)
        let height: CGFloat = 1.0 / 65536
        shallow.addQuadCurve(to: CGPoint(x: 4, y: 0), control: CGPoint(x: 2, y: height))
        for even in [false, true] {
            XCTAssertTrue(loop.contains(CGPoint(x: 2, y: 2), eoFill: even))
            XCTAssertFalse(loop.contains(CGPoint(x: 5, y: 5), eoFill: even))
            XCTAssertTrue(shallow.contains(CGPoint(x: 2, y: height / 4), eoFill: even))
            XCTAssertFalse(shallow.contains(CGPoint(x: 2, y: height), eoFill: even))
        }
    }

    func testEllipseBoundaryDistinguishesAdjacentPoints() {
        // All four frames have center (6, 11) and radii (5, 10).
        // The third boundary point has normalized coordinates (-3/5, -4/5).
        let one: CGFloat = 1
        let three: CGFloat = 3
        let points = [
            CGPoint(x: one.nextDown, y: 11),
            CGPoint(x: one, y: 11),
            CGPoint(x: one.nextUp, y: 11),
            CGPoint(x: 6, y: one.nextDown),
            CGPoint(x: 6, y: one),
            CGPoint(x: 6, y: one.nextUp),
            CGPoint(x: three.nextDown, y: 3),
            CGPoint(x: three, y: 3),
            CGPoint(x: three.nextUp, y: 3)
        ]
        let expected: UInt64 = 0b100_100_100
        for width in [CGFloat(10), -10] {
            for height in [CGFloat(20), -20] {
                let rect = CGRect(x: 6 - width / 2,
                                  y: 11 - height / 2,
                                  width: width,
                                  height: height)
                let path = Path(ellipseIn: rect)
                for even in [false, true] {
                    XCTAssertEqual(publicContainsMask(path, points, eoFill: even), expected)
                    XCTAssertEqual(batchContains(path, points, eoFill: even), expected)
                }
            }
        }
    }

    func testEllipseBoundaryPreservesSmallOffsetsAcrossScales() {
        let step = CGFloat.greatestFiniteMagnitude.exponent / 2
        for exponent in [-step, 0, step] {
            let scale = CGFloat(sign: .plus, exponent: exponent, significand: 1)
            let path = Path(ellipseIn: CGRect(x: -5 * scale,
                                              y: -5 * scale,
                                              width: 10 * scale,
                                              height: 10 * scale))
            let x = 3 * scale
            let y = 4 * scale
            XCTAssertTrue(path.contains(CGPoint(x: x.nextDown, y: y)))
            XCTAssertFalse(path.contains(CGPoint(x: x, y: y)))
            XCTAssertFalse(path.contains(CGPoint(x: x.nextUp, y: y)))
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
