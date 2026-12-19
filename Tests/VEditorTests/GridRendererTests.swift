import Foundation
import XCTest
import VVD
@testable import VEditor

final class GridRendererTests: XCTestCase {
    @MainActor
    func testProjectedGridAndTexturePublication() async throws {
        guard let context = GraphicsDeviceContext.makeDefault() else {
            throw XCTSkip("A graphics device is required to render the viewport.")
        }
        var renderer = try GridRenderer(context: context)
        var camera = ViewportCamera()
        let size = try XCTUnwrap(ViewportSize(points: CGSize(width: 640, height: 480),
                                             displayScale: 1))
        let first = try await renderer.render(camera: camera, size: size)
        let revision = first.revision
        let pixels = try readback(first, context: context)
        checkGrid(pixels, size: size, camera: camera)
        camera.orbit(by: CGSize(width: 64, height: 10), in: size)
        let moved = try await renderer.render(camera: camera, size: size)
        XCTAssertTrue(first === moved)
        XCTAssertEqual(moved.revision, revision.nextRevision())
        let nextPixels = try readback(moved, context: context)
        checkGrid(nextPixels, size: size, camera: camera)
        XCTAssertNotEqual(pixels, nextPixels)

        let portrait = try XCTUnwrap(ViewportSize(points: CGSize(width: 240, height: 400),
                                                 displayScale: 2))
        let resized = try await renderer.render(camera: camera, size: portrait)
        XCTAssertNotEqual(resized.revision.textureID, revision.textureID)
        XCTAssertEqual(resized.width, 480)
        XCTAssertEqual(resized.height, 800)
        checkGrid(try readback(resized, context: context), size: portrait, camera: camera)
        XCTAssertEqual(try readback(first, context: context), nextPixels)
    }

    private func readback(_ texture: Texture, context: GraphicsDeviceContext) throws -> Data {
        XCTAssertEqual(texture.pixelFormat, .rgba8Unorm)
        let buffer = try XCTUnwrap(context.makeCPUAccessible(texture: texture))
        let count = texture.width * texture.height * 4
        XCTAssertEqual(buffer.length, count)
        return try withExtendedLifetime(buffer) {
            Data(bytes: try XCTUnwrap(buffer.contents()), count: buffer.length)
        }
    }

    private func checkGrid(_ pixels: Data, size: ViewportSize, camera: ViewportCamera) {
        let transform = camera.viewProjection(for: size)
        func sample(_ x: Double, _ z: Double, radius: Int = 0) -> (red: Int, blue: Int) {
            let point = Vector3(x, 0, z).applying(transform)
            let column = Int((point.x + 1) * Double(size.width) / 2)
            let row = Int((1 - point.y) * Double(size.height) / 2)
            var red = 0
            var blue = 0
            for y in (row - radius)...(row + radius) where (0..<size.height).contains(y) {
                for x in (column - radius)...(column + radius) where (0..<size.width).contains(x) {
                    let index = (y * size.width + x) * 4
                    red = max(red, Int(pixels[index]))
                    blue = max(blue, Int(pixels[index + 2]))
                }
            }
            return (red, blue)
        }

        XCTAssertTrue(stride(from: 3, to: pixels.count, by: 4).allSatisfy { pixels[$0] == 255 })
        var intersections = 0
        var interiors = 0
        for x in -5...5 {
            for z in -5...5 {
                let line = sample(Double(x), Double(z), radius: 1)
                if max(line.red, line.blue) > 65 {
                    intersections += 1
                }
                if x < 5, z < 5 {
                    let cell = sample(Double(x) + 0.5, Double(z) + 0.5)
                    if (45...55).contains(cell.blue) {
                        interiors += 1
                    }
                }
            }
        }
        XCTAssertEqual(intersections, 121)
        XCTAssertEqual(interiors, 100)
        XCTAssertGreaterThan(sample(2.5, 0, radius: 1).red, 140)
        XCTAssertGreaterThan(sample(0, 2.5, radius: 1).blue, 140)
        XCTAssertLessThan(sample(5.5, 0).blue, 40)
        XCTAssertLessThan(sample(0, -5.5).blue, 40)
    }
}
