import XCTest
@testable import VUI

final class PathBufferPrecisionTests: XCTestCase {
    func testScalarCommandsChooseOneArgumentPrecision() {
        let p0 = CGPoint(x: 4.968220338983051, y: -4.968220338983051)
        let p1 = CGPoint(x: p0.x + 18.125, y: p0.x + 7.375)
        let p2 = CGPoint(x: p0.x - 3.625, y: p0.x + 11.75)
        let p3 = CGPoint(x: p0.x + 5.25, y: p0.x - 4.125)
        let stored = { (point: CGPoint) in
            CGPoint(x: CGFloat(Float(point.x)), y: CGFloat(Float(point.y)))
        }
        var path = Path()
        path.move(to: p0)
        path.addLine(to: p1)
        path.addQuadCurve(to: p2, control: p3)
        path.addCurve(to: p3, control1: p1, control2: p2)
        path.closeSubpath()
        var elements: [Path.Element] = []
        path.forEach { elements.append($0) }
        XCTAssertEqual(elements, [.move(to: stored(p0)), .line(to: stored(p1)),
                                  .quadCurve(to: stored(p2), control: stored(p3)),
                                  .curve(to: stored(p3), control1: stored(p1), control2: stored(p2)),
                                  .closeSubpath])
        XCTAssertEqual(path.currentPoint, stored(p0))
    }

    func testIntegerAndWideArgumentsRemainDistinct() {
        var path = Path()
        path.move(to: CGPoint(x: 1 + 1 / 33_554_432, y: -1 - 1 / 33_554_432))
        path.addLine(to: CGPoint(x: 1e-20, y: -1e-20))
        let wide = CGPoint(x: 1e20, y: .pi)
        path.addQuadCurve(to: wide, control: CGPoint(x: .pi, y: -.pi))
        var elements: [Path.Element] = []
        path.forEach { elements.append($0) }
        XCTAssertEqual(elements[0], .move(to: CGPoint(x: 1, y: -1)))
        XCTAssertEqual(elements[1], .line(to: .zero))
        XCTAssertEqual(elements[2], .quadCurve(to: wide, control: CGPoint(x: .pi, y: -.pi)))
        XCTAssertEqual(path.currentPoint, wide)
    }

    func testBulkLinesUseTheSameScalarStorageBoundary() {
        let points = [CGPoint(x: 4.968220338983051, y: -.pi),
                      CGPoint(x: 1 + 1 / 33_554_432, y: 1e-20)]
        var path = Path()
        path.addLines(points)
        let original = path
        path.addLine(to: CGPoint(x: 1e20, y: .pi))
        var elements: [Path.Element] = []
        original.forEach { elements.append($0) }
        XCTAssertEqual(elements, [.move(to: CGPoint(x: 4.968220233917236, y: -3.1415927410125732)),
                                  .line(to: CGPoint(x: 1, y: 0))])
        XCTAssertEqual(original.currentPoint, CGPoint(x: 1, y: 0))
        XCTAssertEqual(path.currentPoint, CGPoint(x: 1e20, y: .pi))
    }

    func testStorageSelectionAtRangeAndIntegerToleranceBoundaries() {
        let tolerance = CGFloat(Float(1e-5))
        let inputs: [CGPoint] = [CGPoint(x: 32767, y: 0),
                      CGPoint(x: CGFloat(32767).nextDown, y: .pi),
                      CGPoint(x: CGFloat(32767).nextUp, y: .pi),
                      CGPoint(x: -32767, y: 0),
                      CGPoint(x: CGFloat(-32767).nextDown, y: .pi),
                      CGPoint(x: tolerance.nextDown, y: 0),
                      CGPoint(x: tolerance, y: 0),
                      CGPoint(x: tolerance.nextUp, y: 0),
                      CGPoint(x: -tolerance, y: 0),
                      CGPoint(x: -tolerance.nextUp, y: 0)]
        let expected: [CGPoint] = [CGPoint(x: 32767, y: 0),
                        CGPoint(x: 32767, y: 3.1415927410125732),
                        inputs[2], CGPoint(x: -32767, y: 0), inputs[4],
                        .zero, .zero, CGPoint(x: tolerance, y: 0), .zero,
                        CGPoint(x: -tolerance, y: 0)]
        for (input, expected) in zip(inputs, expected) {
            var path = Path()
            path.move(to: input)
            XCTAssertEqual(path.currentPoint, expected)
        }
    }

    func testShapeProjectionAppendAndScalarReplayHaveDistinctPrecision() {
        let source = Path(ellipseIn: CGRect(x: 2, y: 4, width: 12, height: 20))
        let transform = CGAffineTransform(a: 0, b: -2, c: 3, d: 0, tx: 7, ty: -11)
        var appended = Path()
        appended.move(to: CGPoint(x: -2, y: -3))
        appended.addLine(to: CGPoint(x: -1, y: -1))
        var replay = appended
        appended.addPath(source, transform: transform)
        source.forEach { element in
            switch element {
            case let .move(point): replay.move(to: point.applying(transform))
            case let .line(point): replay.addLine(to: point.applying(transform))
            case let .curve(point, control1, control2):
                replay.addCurve(to: point.applying(transform),
                                control1: control1.applying(transform),
                                control2: control2.applying(transform))
            default: replay.closeSubpath()
            }
        }
        var actual: [Path.Element] = []
        var encoded: [Path.Element] = []
        appended.forEach { actual.append($0) }
        replay.forEach { encoded.append($0) }
        XCTAssertNotEqual(actual, encoded)
        guard case let .curve(_, projected, _) = actual[3],
              case let .curve(_, stored, _) = encoded[3] else {
            return XCTFail("Expected the first ellipse cubic after its move")
        }
        XCTAssertEqual(projected.x, 65.568542494, accuracy: 1e-8)
        XCTAssertEqual(stored.x, 65.56854248046875)
        XCTAssertEqual(stored.x, CGFloat(Float(projected.x)))
    }
}
