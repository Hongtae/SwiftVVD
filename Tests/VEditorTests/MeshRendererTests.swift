import Foundation
import XCTest
import VVD
@testable import VEditor

final class MeshRendererTests: XCTestCase {
    private func sample() throws -> MeshRenderer {
        let file = try XCTUnwrap(EditorWorkspace.sample.file(id: "Assets/Duck.mesh"))
        let source: URL? = if case let .mesh(url) = file.kind { url } else { nil }
        return MeshRenderer(url: try XCTUnwrap(source))
    }

    @MainActor
    func testMeshFramesTheModelAndRestoresTheOriginalImage() async throws {
        let context = try await makeViewportDevice()
        let renderer = try ViewportCompositor(context: context)
        let duck = try sample()
        let group = ViewportGroup { duck }
        for points in [CGSize(width: 512, height: 360), CGSize(width: 300, height: 480)] {
            let size = try XCTUnwrap(ViewportSize(points: points, displayScale: 1))
            let texture = try await renderer.render(group, camera: nil, size: size)
            let revision = texture.revision
            let initial = try readViewport(texture, context: context)
            let home = renderer.home
            XCTAssertGreaterThan(home.target.y, 0.8)
            XCTAssertLessThan(home.target.y, 0.9)
            XCTAssertTrue((2.5...3.5).contains(home.distance))
            let center = home.target.applying(home.viewProjection(for: size))
            XCTAssertEqual(center.x, 0, accuracy: 1e-10)
            XCTAssertEqual(center.y, 0, accuracy: 1e-10)
            checkDuck(initial, size: size)

            var camera = home
            camera.orbit(by: CGSize(width: 80, height: 12), in: size)
            let moved = try await renderer.render(group, camera: camera, size: size)
            XCTAssertTrue(texture === moved)
            XCTAssertEqual(moved.revision, revision.nextRevision())
            XCTAssertNotEqual(try readViewport(moved, context: context), initial)
            let reset = try await renderer.render(group, camera: nil, size: size)
            XCTAssertTrue(reset === texture)
            XCTAssertEqual(try readViewport(reset, context: context), initial)
        }
    }

    @MainActor
    func testWiderViewportPreservesLightingAtTheSameCameraPose() async throws {
        let context = try await makeViewportDevice()
        let renderer = try ViewportCompositor(context: context)
        let group = try sample().viewportGroup
        let size = try XCTUnwrap(ViewportSize(points: CGSize(width: 750, height: 518),
                                              displayScale: 1))
        let wide = try XCTUnwrap(ViewportSize(points: CGSize(width: 1500, height: 518),
                                              displayScale: 1))
        var camera: ViewportCamera?
        for _ in 0..<2 {
            let original = try await renderer.render(group, camera: camera, size: size)
            let a = try readViewport(original, context: context)
            var pose = camera ?? renderer.home
            let wider = try await renderer.render(group, camera: pose, size: wide)
            let b = try readViewport(wider, context: context)

            // Both projections keep the vertical field of view. Only the
            // horizontal margin changes, so compare the common image directly.
            let margin = (wide.width - size.width) / 2
            let background = a.prefix(4)
            var covered = 0
            var silhouette = 0
            var maximum = 0
            for y in 0..<size.height {
                for x in 0..<size.width {
                    let i = (y * size.width + x) * 4
                    let j = (y * wide.width + x + margin) * 4
                    let left = a[i..<(i + 4)] != background
                    let right = b[j..<(j + 4)] != background
                    if left != right { silhouette += 1 }
                    guard left && right else { continue }
                    covered += 1
                    for c in 0..<3 {
                        maximum = max(maximum, abs(Int(a[i + c]) - Int(b[j + c])))
                    }
                }
            }
            XCTAssertGreaterThan(covered, size.width * size.height / 10)
            XCTAssertLessThanOrEqual(silhouette, 2)
            XCTAssertLessThanOrEqual(maximum, 1)
            pose.orbit(by: CGSize(width: 74, height: 29), in: size)
            camera = pose
        }
    }

    @MainActor
    func testShadingChangesOnlyMeshColorOnTheSameTexture() async throws {
        let context = try await makeViewportDevice()
        let renderer = try ViewportCompositor(context: context)
        let duck = try sample().viewportGroup
        let grid = GridRenderer(10, 10).scale(0.4, 1, 0.4)
        let group = ViewportGroup {
            grid
            duck
        }
        XCTAssertTrue(duck.supportsShading)
        XCTAssertTrue(group.supportsShading)
        XCTAssertFalse(grid.supportsShading)
        let size = try XCTUnwrap(ViewportSize(points: CGSize(width: 480, height: 320),
                                              displayScale: 1))
        let texture = try await renderer.render(duck, camera: nil, size: size)
        var camera = renderer.home
        camera.orbit(by: CGSize(width: 52, height: 18), in: size)
        let mesh = try await renderer.render(duck, camera: camera, size: size, shading: .unlit)
        let base = try readViewport(mesh, context: context)
        let lit = try await renderer.render(group, camera: camera, size: size)
        let shaded = try readViewport(lit, context: context)
        let revision = lit.revision
        let unlit = try await renderer.render(group, camera: camera, size: size, shading: .unlit)
        let original = try readViewport(unlit, context: context)
        XCTAssertTrue(texture === lit && lit === unlit)
        XCTAssertEqual(unlit.revision, revision.nextRevision())

        // Grid pixels, clear color and alpha must survive the mode switch.
        let clear = base.prefix(4)
        var gridPixels = 0
        var shadedPixels = 0
        var unexpected = 0
        for i in stride(from: 0, to: base.count, by: 4) {
            let pixel = i..<(i + 4)
            if base[pixel] == clear && original[pixel] != clear { gridPixels += 1 }
            guard shaded[pixel] != original[pixel] else { continue }
            shadedPixels += 1
            if base[pixel] == clear || original[pixel] != base[pixel] ||
                shaded[i + 3] != original[i + 3] ||
                (0..<3).contains(where: { shaded[i + $0] > original[i + $0] }) {
                unexpected += 1
            }
        }
        XCTAssertGreaterThan(gridPixels, size.width)
        XCTAssertGreaterThan(shadedPixels, size.width * size.height / 10)
        XCTAssertEqual(unexpected, 0)

        let restored = try await renderer.render(group, camera: camera, size: size, shading: .lit)
        XCTAssertTrue(restored === texture)
        XCTAssertEqual(restored.revision, revision.nextRevision().nextRevision())
        XCTAssertEqual(try readViewport(restored, context: context), shaded)
    }

    private func checkDuck(_ pixels: Data, size: ViewportSize) {
        let background = pixels[0..<4]
        var yellow = 0
        var orange = 0
        var touchedBorder = false
        var translucent = false
        for y in 0..<size.height {
            for x in 0..<size.width {
                let i = (y * size.width + x) * 4
                if pixels[i + 3] != 255 { translucent = true }
                if x == 0 || y == 0 || x == size.width - 1 || y == size.height - 1 {
                    if pixels[i..<(i + 4)] != background { touchedBorder = true }
                }
                let r = Int(pixels[i])
                let g = Int(pixels[i + 1])
                let b = Int(pixels[i + 2])
                if r > 40, g > 40, b * 2 < g {
                    if r > g * 2 { orange += 1 }
                    else { yellow += 1 }
                }
            }
        }
        let edge = min(size.width, size.height)
        XCTAssertFalse(touchedBorder)
        XCTAssertFalse(translucent)
        XCTAssertGreaterThan(yellow, edge * edge / 20)
        XCTAssertGreaterThan(orange, edge)
    }

    @MainActor
    func testGridAndMeshShareDepthAndOnePublication() async throws {
        let context = try await makeViewportDevice()
        let renderer = try ViewportCompositor(context: context)
        let duck = try sample()
        let grid = GridRenderer(10, 10).scale(0.4, 1, 0.4)
        let size = try XCTUnwrap(ViewportSize(points: CGSize(width: 512, height: 360), displayScale: 1))
        let subject = try await renderer.render(duck.viewportGroup, camera: nil, size: size)
        let duckOnly = try readViewport(subject, context: context)
        let camera = renderer.home
        let ground = try await renderer.render(grid, camera: camera, size: size)
        let gridOnly = try readViewport(ground, context: context)
        let revision = ground.revision
        let front = ViewportGroup {
            grid
            duck
        }
        let back = ViewportGroup {
            duck
            grid
        }
        let combined = try await renderer.render(front, camera: camera, size: size)
        XCTAssertTrue(ground === combined)
        XCTAssertEqual(combined.revision, revision.nextRevision())
        let pixels = try readViewport(combined, context: context)
        XCTAssertNotEqual(pixels, duckOnly)
        XCTAssertNotEqual(pixels, gridOnly)
        let reversed = try await renderer.render(back, camera: camera, size: size)
        XCTAssertEqual(try readViewport(reversed, context: context), pixels)
        let restored = try await renderer.render(grid, camera: camera, size: size)
        XCTAssertEqual(try readViewport(restored, context: context), gridOnly)
    }

    @MainActor
    func testTwoPlacementsKeepTheirOwnTransformsAndRecoverAfterLoadFailure() async throws {
        let context = try await makeViewportDevice()
        let renderer = try ViewportCompositor(context: context)
        let duck = try sample()
        let pair = ViewportGroup {
            for x in [-1.5, 1.5] {
                duck.translate(x, 0, 0)
            }
        }
        let size = try XCTUnwrap(ViewportSize(points: CGSize(width: 480, height: 320), displayScale: 1))
        let texture = try await renderer.render(pair, camera: nil, size: size)
        let pixels = try readViewport(texture, context: context)
        let camera = renderer.home
        let revision = texture.revision
        let invalid = MeshRenderer(url: try XCTUnwrap(URL(string: "about:blank")))
        do {
            _ = try await renderer.render(invalid.viewportGroup, camera: nil, size: size)
            XCTFail("An unavailable model must fail before publishing a frame")
        } catch {
            XCTAssertEqual(texture.revision, revision)
            XCTAssertEqual(try readViewport(texture, context: context), pixels)
        }
        for x in [-1.5, 1.5] {
            let single = try await renderer.render(duck.translate(x, 0, 0), camera: camera, size: size)
            XCTAssertTrue(single === texture)
            let bytes = try readViewport(single, context: context)
            let firstColumn = x < 0 ? 0 : size.width / 2
            var count = 0
            var changes = 0
            for row in 0..<size.height {
                for column in firstColumn..<(firstColumn + size.width / 2) {
                    let i = (row * size.width + column) * 4
                    if bytes[i] > 40 { count += 1 }
                    if pixels[i] != bytes[i] { changes += 1 }
                }
            }
            XCTAssertGreaterThan(count, 1000)
            XCTAssertEqual(changes, 0)
            XCTAssertNotEqual(pixels, bytes)
        }
    }
}
