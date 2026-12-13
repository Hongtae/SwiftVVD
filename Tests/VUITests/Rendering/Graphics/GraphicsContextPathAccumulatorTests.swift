import Foundation
import XCTest
@testable import VUI

final class GraphicsContextPathAccumulatorTests: XCTestCase {
    func testInitializedShortPathBuffers() throws {
        let references = [
            "AwAAAAAAAAAAAOhAAABgQAAAnEEAAI5BAACQQAAAmkEAAOhAAABgQA==",
            "BAAAAAAAAAAAAARBAAAgQAAAlEEAAKhAAAB0QQAArEEAALhAAACSQQAABEEAACBA",
            "AgAAABYAAAAAAIB/AACAfwAAgH8AAIB/AADoQAAAYEAAAAAAjC66PQAAoEEAAEBAAACAQAAAqEEAAJRBAACOQQsAAACMLro9AACAPwAAoEEAAHBBAAAAAAAA6EAAAGBA",
            "CgAAAAAAAAAAAIhAAAAwQAAAnkEAADBAAACeQQAAqkEAAIhAAACqQQAAiEAAADBAAACAfwAAgH8AABRBAADwQAAAbEEAAPBAAABsQQAAhkEAABRBAACGQQAAFEEAAPBA",
            "AwAAAAAAAAAAAGhBAADgQAAAHEIAAA5CAAAQQQAAGkIAAGhBAADgQA==",
            "BAAAAAAAAAAAAIRBAACgQAAAFEIAAChBAAD0QQAALEIAADhBAAASQgAAhEEAAKBA",
            "AgAAAB8AAAAAAIB/AACAfwAAgH8AAIB/AABoQQAA4EAAAAAAiYiIPQAAIEIAAMBAAAAAQQAAKEIAABRCAAAOQg8AAAAAAIA9AAAAQAAAIEIAAPBBAAAAAAAAaEEAAOBA",
            "CgAAAAAAAAAAAAhBAACwQAAAHkIAALBAAAAeQgAAKkIAAAhBAAAqQgAACEEAALBAAACAfwAAgH8AAJRBAABwQQAA7EEAAHBBAADsQQAABkIAAJRBAAAGQgAAlEEAAHBB"
        ]
        for density in 1...2 {
            for kind in 0..<4 {
                let buffer = try XCTUnwrap(RBPathAccumulator.buffer(
                    for: path(kind), transform: CGAffineTransform(scaleX: CGFloat(density),
                                                                y: CGFloat(density))))
                XCTAssertEqual(buffer.data, Data(base64Encoded: references[(density - 1) * 4 + kind]))
                XCTAssertEqual(buffer.containsLines, kind != 2)
                XCTAssertEqual(buffer.edges, kind == 2 ? (density == 1 ? 22 : 31) : [3, 4, 0, 10][kind])
            }
        }
    }

    func testAdmissionAndSerializationShareGeometryChecks() {
        let transforms = [CGAffineTransform.identity, CGAffineTransform(scaleX: 2, y: 2),
                          CGAffineTransform(scaleX: 0, y: 1)]
        let clips = [CGRect.infinite, CGRect(x: 5, y: 5, width: 12, height: 15),
                     CGRect(x: -50, y: -50, width: 10, height: 10)]
        for input in [Path(), path(0), path(1), path(2), path(3)] {
            input.withRBPath { path in
                for transform in transforms {
                    for clip in clips {
                        let accepted = RBPathAccumulator.canAccumulate(path, transform: transform, clip: clip)
                        let buffer = RBPathAccumulator.buffer(for: path, transform: transform, clip: clip)
                        XCTAssertEqual(accepted, buffer != nil)
                    }
                }
            }
        }
    }

    func testUnsupportedBufferAndTransformKeepTheExistingRoute() {
        var long = Path()
        long.move(to: .zero)
        for index in 1...8192 { long.addLine(to: CGPoint(x: index, y: index % 2)) }
        long.closeSubpath()
        XCTAssertNil(RBPathAccumulator.buffer(for: long, transform: .identity))
        XCTAssertNil(RBPathAccumulator.buffer(for: path(0), transform: CGAffineTransform(scaleX: 0, y: 1)))
        XCTAssertNil(RBPathAccumulator.buffer(for: Path(), transform: .identity))
    }

    func testLineReservationStopsBeforeSpilling() {
        func polyline(_ count: Int) -> Path {
            var path = Path()
            path.move(to: .zero)
            for index in 1...count { path.addLine(to: CGPoint(x: index, y: index % 2)) }
            path.closeSubpath()
            return path
        }
        XCTAssertNotNil(RBPathAccumulator.buffer(for: polyline(8187), transform: .identity))
        // The committed bytes could fit, but the next edge's reserved capacity cannot.
        XCTAssertNil(RBPathAccumulator.buffer(for: polyline(8188), transform: .identity))
        for count in [8187, 8188] {
            polyline(count).withRBPath { path in
                XCTAssertEqual(RBPathAccumulator.canAccumulate(path, transform: .identity, clip: .infinite),
                               count == 8187)
            }
        }
    }

    func testCommittedRegionIsNotLimitedToTheMinimumAllocationRequest() throws {
        var path = Path()
        path.move(to: CGPoint(x: 3.125, y: 5.25))
        for index in 1...240 {
            path.addLine(to: CGPoint(x: 3.125 + 18.125 * Double(index) / 240,
                                    y: index % 2 == 0 ? 5.25 : 18.75))
        }
        path.closeSubpath()
        let buffer = try XCTUnwrap(RBPathAccumulator.buffer(for: path, transform: .identity))
        XCTAssertEqual(buffer.data.count, 1944)
        XCTAssertEqual(buffer.edges, 241)
        XCTAssertTrue(buffer.containsLines)
        XCTAssertEqual(buffer.bounds, CGRect(x: 3.125, y: 5.25, width: 18.125, height: 13.5))
    }

    private func path(_ kind: Int) -> Path {
        var path = Path()
        switch kind {
        case 0:
            path.move(to: CGPoint(x: 7.25, y: 3.5))
            path.addLine(to: CGPoint(x: 19.5, y: 17.75))
            path.addLine(to: CGPoint(x: 4.5, y: 19.25))
            path.closeSubpath()
        case 1:
            path.move(to: CGPoint(x: 8.25, y: 2.5))
            path.addLine(to: CGPoint(x: 18.5, y: 5.25))
            path.addLine(to: CGPoint(x: 15.25, y: 21.5))
            path.addLine(to: CGPoint(x: 5.75, y: 18.25))
            path.closeSubpath()
        case 2:
            path.move(to: CGPoint(x: 7.25, y: 3.5))
            path.addCurve(to: CGPoint(x: 18.5, y: 17.75),
                          control1: CGPoint(x: 20, y: 3), control2: CGPoint(x: 4, y: 21))
            path.addCurve(to: CGPoint(x: 7.25, y: 3.5),
                          control1: CGPoint(x: 1, y: 20), control2: CGPoint(x: 15, y: 0))
            path.closeSubpath()
        default:
            path.addRect(CGRect(x: 4.25, y: 2.75, width: 15.5, height: 18.5))
            path.addRect(CGRect(x: 9.25, y: 7.5, width: 5.5, height: 9.25))
        }
        return path
    }
}
