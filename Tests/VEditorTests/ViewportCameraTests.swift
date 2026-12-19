import Foundation
import XCTest
import VVD
@testable import VEditor

final class ViewportCameraTests: XCTestCase {
    func testSizeRejectsInvalidExtentsAndBoundsMemory() throws {
        XCTAssertNil(ViewportSize(points: .zero, displayScale: 1))
        XCTAssertNil(ViewportSize(points: CGSize(width: CGFloat.nan, height: 20), displayScale: 1))
        let size = CGSize(width: 511.25, height: 300)
        XCTAssertNil(ViewportSize(points: size, displayScale: -.infinity))
        XCTAssertNil(ViewportSize(points: size, displayScale: 0))
        let normal = try XCTUnwrap(ViewportSize(points: size, displayScale: 2))
        XCTAssertEqual(normal.width, 1023)
        XCTAssertEqual(normal.height, 600)
        let large = try XCTUnwrap(ViewportSize(points: CGSize(width: 4000, height: 2000),
                                               displayScale: 3))
        XCTAssertEqual(large.width, 4096)
        XCTAssertEqual(large.height, 2048)
    }

    func testOrbitKeepsTheGridAndPivotInFrame() throws {
        for points in [CGSize(width: 640, height: 480),
                       CGSize(width: 320, height: 900),
                       CGSize(width: 960, height: 400)] {
            let size = try XCTUnwrap(ViewportSize(points: points, displayScale: 2))
            var camera = ViewportCamera()
            let original = camera
            for _ in 0..<8 {
                let matrix = camera.viewProjection(for: size)
                let center = camera.target.applying(matrix)
                XCTAssertEqual(center.x, 0, accuracy: 1e-10)
                XCTAssertEqual(center.y, 0, accuracy: 1e-10)
                for x in -5...5 {
                    for z in -5...5 {
                        let point = Vector3(Double(x), 0, Double(z)).applying(matrix)
                        XCTAssertLessThan(abs(point.x), 1)
                        XCTAssertLessThan(abs(point.y), 1)
                        XCTAssertTrue((0...1).contains(point.z))
                    }
                }
                let step = min(points.width, points.height) / 4
                camera.orbit(by: CGSize(width: step, height: 0), in: size)
                XCTAssertEqual(camera.target, .zero)
                XCTAssertEqual(camera.distance, original.distance)
            }
            XCTAssertEqual((camera.position - original.position).length, 0, accuracy: 1e-10)
        }
    }

    func testPanTracksTheContactAndPinchPreservesItsAnchor() throws {
        let size = try XCTUnwrap(ViewportSize(points: CGSize(width: 720, height: 480),
                                               displayScale: 2))
        var camera = ViewportCamera()
        let before = camera
        let start = CGPoint(x: 360, y: 240)
        let end = CGPoint(x: 415, y: 209)
        camera.pan(from: start, to: end, in: size)
        XCTAssertEqual((camera.view.direction - before.view.direction).length, 0, accuracy: 1e-10)
        XCTAssertEqual((camera.position - before.position - camera.target).length, 0, accuracy: 1e-10)
        func assertOrigin(at expected: CGPoint) {
            let point = Vector3.zero.applying(camera.viewProjection(for: size))
            XCTAssertEqual((1 + point.x) * 360, Double(expected.x), accuracy: 1e-8)
            XCTAssertEqual((1 - point.y) * 240, Double(expected.y), accuracy: 1e-8)
        }
        assertOrigin(at: end)
        let moved = CGPoint(x: 502, y: 230)
        camera.pan(from: end, to: moved, in: size, magnification: 1.5)
        XCTAssertEqual(camera.distance, before.distance / 1.5, accuracy: 1e-10)
        assertOrigin(at: moved)
    }

    func testLimitAnglesAndDistancesKeepTheViewInvertible() throws {
        let size = try XCTUnwrap(ViewportSize(points: CGSize(width: 300, height: 600),
                                               displayScale: 1))
        var camera = ViewportCamera()
        camera.orbit(by: CGSize(width: CGFloat.nan, height: 1), in: size)
        camera.zoom(by: .infinity)
        camera.zoom(by: 0)
        XCTAssertEqual(camera, ViewportCamera())
        for delta: CGFloat in [1e6, -1e6] {
            camera.orbit(by: CGSize(width: delta, height: delta), in: size)
            camera.zoom(by: delta > 0 ? 1e20 : 1e-20)
            XCTAssertTrue(camera.elevation > 0 && camera.elevation < .pi / 2)
            XCTAssertTrue(camera.distance > 0)
            XCTAssertNotNil(camera.viewProjection(for: size).inverted())
            XCTAssertEqual(camera.target, .zero)
            XCTAssertEqual(camera.view.up.length, 1, accuracy: 1e-10)
        }
    }
}
