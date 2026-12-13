import Foundation
import VVD
import XCTest
@testable import VUI

final class GraphicsContextBitmapClipPrecisionTests: XCTestCase {
    private func render(_ scene: Int, recorded: Bool, device: GraphicsDeviceContext,
                        retainedResources: inout AnyObject?) throws -> [UInt8] {
        let queue = try XCTUnwrap(device.renderQueue())
        let commands = try XCTUnwrap(queue.makeCommandBuffer())
        let size = CGSize(width: 12, height: 8)
        var context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
            viewport: CGRect(origin: .zero, size: size), contentOffset: .zero,
            contentScaleFactor: 1, resolution: size, commandBuffer: commands))
        retainedResources = context.deviceResources
        context.clear(with: .clear)
        if recorded {
            var recorder = context.recordingContext(size: size)
            drawBitmapClip(&recorder, scene: scene)
            recorder.recording!.moveContents().draw(in: context)
        } else {
            drawBitmapClip(&context, scene: scene)
        }
        let done = expectation(description: "bitmap clip readback")
        commands.addCompletedHandler { _ in done.fulfill() }
        XCTAssertNoThrow(try commands.commit())
        wait(for: [done], timeout: 10)
        return try readGraphicsRGBA8(context.backdrop, device: device)
    }

    @MainActor
    func testImageClipPreservesHalfCoverageAndProductRounding() async throws {
        try await check(Array(0..<8) + Array(12..<16))
    }

#if canImport(Metal)
    @MainActor
    func testMetalBitmapWithFreshAndRestoredPipelineArchive() async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: root) }
        let store = try XCTUnwrap(FilePipelineCache(root: root, bundleID: nil, appID: "bitmap"))
        for _ in 0..<2 {
            try await withGraphicsTestDeviceContext(makeDevice: {
                try XCTUnwrap(makeGraphicsDeviceContext(api: .metal, pipelineCache: store))
            }) { device in
                try check(Array(0..<8) + Array(12..<16), device: device)
            }
            let directory = store.directory.appendingPathComponent("Metal")
            let snapshots = try files.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            XCTAssertEqual(snapshots.count, 1)
            let key = try XCTUnwrap(snapshots.first).deletingPathExtension().lastPathComponent
            XCTAssertNotNil(try store.load(api: .metal, deviceID: key))
        }
    }
#endif

    @MainActor
    func testInverseImageClipPreservesOutsideCoverage() async throws {
        try await check(Array(8..<12))
    }

    @MainActor
    func testInverseImageClipGeometryAndOpacity() async throws {
        try await check(Array(16...rotatedBitmapClipScene))
    }

    func testInverseImageMaskPreservesBothSidesOfAnInternalDiagonal() {
        // Move just the top-right raster vertex. The two local-coordinate
        // planes still agree along the diagonal, but their slopes differ.
        let polygon = [
            _Vertex(position: (-1, 1), texcoord: (0, 0), color: (0, 0, 0, 1)),
            _Vertex(position: (0.75, 1), texcoord: (1, 0), color: (1, 0, 0, 1)),
            _Vertex(position: (1, -1), texcoord: (1, 1), color: (1, 1, 0, 1)),
            _Vertex(position: (-1, -1), texcoord: (0, 1), color: (0, 1, 0, 1))
        ]
        let quad = RBPrimitiveRaster.GuardClippedQuad(polygons: [polygon],
                                                      viewport: CGRect(x: 0, y: 0, width: 8, height: 8))
        let mask = RBImageCoordinateMap.inverseMask(quad, in: quad.viewport)
        let first = mask.vertices.prefix(3)
        let second = mask.vertices.suffix(3)
        XCTAssertEqual(first.map { $0.color.2 }, [0, 1, 0])
        XCTAssertEqual(second.map { $0.color.2 }, [0, 0, 1])
        for (side, triangle) in [first, second].enumerated() {
            for vertex in triangle {
                XCTAssertEqual(vertex.color.3, -Float(side + 1))
                XCTAssertEqual(vertex.color.0, vertex.texcoord.0)
                XCTAssertEqual(vertex.color.1, vertex.texcoord.1)
            }
        }
        // Evaluate both planes on the diagonal and at the same point off it.
        let words = mask.coordinates.words
        XCTAssertEqual(words.count, 16)
        func localX(_ side: Int, x: Float, y: Float) -> Float {
            let start = side * 8
            let dx = x - words[start + 6]
            let dy = y - words[start + 7]
            return words[start + 4].addingProduct(dx, words[start]).addingProduct(dy, words[start + 2])
        }
        XCTAssertEqual(localX(0, x: 4, y: 4), 0.5, accuracy: Float.ulpOfOne)
        XCTAssertEqual(localX(1, x: 4, y: 4), 0.5, accuracy: Float.ulpOfOne)
        XCTAssertEqual(localX(0, x: 7, y: 0), 1, accuracy: Float.ulpOfOne)
        XCTAssertEqual(localX(1, x: 7, y: 0), 0.875, accuracy: Float.ulpOfOne)
    }

    func testInverseImageClipKeepsExpandedDistanceGeometry() throws {
        let primitive = try XCTUnwrap(FilledPrimitive(path: Path(CGRect(x: 2, y: 2, width: 8, height: 4)),
            color: .init(red: 1, green: 1, blue: 1)))
        let lowering = try XCTUnwrap(primitive.lowering(pixelTransform: .identity,
            clipBounds: CGRect(x: 0, y: 0, width: 12, height: 8),
            mayDiscardAlpha: false, requiresClipCoverage: true))
        XCTAssertEqual(lowering.kind, 2)
        XCTAssertEqual(lowering.frame, CGRect(x: -10, y: -10, width: 32, height: 28))
        XCTAssertEqual(lowering.edges, SIMD2<Float>(0.1428571492433548, 0.0714285746216774))
        XCTAssertEqual(lowering.expandedWidth * lowering.reciprocalHeight, 1.1428571939468384)
    }

    @MainActor
    private func check(_ scenes: [Int]) async throws {
        try await withGraphicsTestDeviceContext { device in
            try check(scenes, device: device)
        }
    }

    private func check(_ scenes: [Int], device: GraphicsDeviceContext) throws {
        var retainedResources: AnyObject?
        for scene in scenes {
            let expected = Array(try XCTUnwrap(Data(base64Encoded: references[scene])))
            let first = try render(scene, recorded: false, device: device, retainedResources: &retainedResources)
            let second = try render(scene, recorded: true, device: device, retainedResources: &retainedResources)
            if let directory = ProcessInfo.processInfo.environment["VUI_BITMAP_CLIP_CAPTURE_DIRECTORY"] {
                try Data(first).write(to: URL(fileURLWithPath: directory).appendingPathComponent("\(scene).rgba"))
            }
            XCTAssertEqual(first, second, "Replay \(scene)")
            let error = zip(first, expected).map { abs(Int($0) - Int($1)) }.max()!
            XCTAssertLessThanOrEqual(error, 1, "Scene \(scene): \(error)")
        }
    }
}
private let rotatedBitmapClipScene = 48

private func drawBitmapClip(_ context: inout GraphicsContext, scene: Int) {
    let rotatedRectangle = scene == rotatedBitmapClipScene
    let opacity = [0.125, 0.33, 0.5, 0.8][rotatedRectangle ? 3 : scene % 4]
    let color = Color(.sRGB, red: 0.17, green: 0.63, blue: 0.91, opacity: opacity)
    let control = scene - 16
    let bounds = scene < 16 || rotatedRectangle ? CGRect(x: 2, y: 2, width: 8, height: 4) : [
        CGRect(x: 1, y: 1, width: 6, height: 4),
        CGRect(x: 3, y: 1, width: 6, height: 6),
        CGRect(x: 2, y: 3, width: 8, height: 2),
        CGRect(x: 2.25, y: 1.5, width: 7.5, height: 5),
        CGRect(x: 2, y: 2, width: 8, height: 4),
        CGRect(x: 2, y: 2, width: 8, height: 4),
        CGRect(x: 2, y: 2, width: 8, height: 4),
        CGRect(x: 2, y: 2, width: 8, height: 4),
    ][control % 8]
    let image = Image(size: CGSize(width: 4, height: 2)) { drawing in
        for column in 0..<4 {
            drawing.fill(Path(CGRect(x: column, y: 0, width: 1, height: 2)),
                with: .color(.white.opacity([1.0, 0.5, 0.25, 0][column])), style: FillStyle(antialiased: false))
        }
    }
    var matrix = ColorMatrix()
    matrix.a1 = 0; matrix.a2 = 0; matrix.a3 = 0; matrix.a4 = 0; matrix.a5 = 1
    if scene < 16 || control / 16 == 1 { context.addFilter(.colorMatrix(matrix)) }
    var resolved = context.resolve(image)
    if scene < 4 {
        resolved.shading = .color(.sRGB, red: 0.17, green: 0.63, blue: 0.91, opacity: opacity)
        context.draw(resolved, in: bounds, style: FillStyle(antialiased: false))
    } else {
        let clipOpacity = scene < 16 ? (scene >= 12 ? 0.37 : 1) : (control / 8 % 2 == 0 ? 1 : 0.37)
        let inverse = scene >= 16 || (scene >= 8 && scene < 12)
        context.clipToLayer(opacity: clipOpacity, options: inverse ? .inverse : []) { mask in
            if rotatedRectangle {
                mask.concatenate(CGAffineTransform(a: 1, b: 0.25, c: -0.25, d: 1, tx: 0.25, ty: -0.5))
            } else if scene >= 16 {
                switch control % 8 {
                case 4: mask.translateBy(x: 0.5, y: -0.5)
                case 5: mask.scaleBy(x: 0.75, y: 1.25)
                case 6: mask.concatenate(CGAffineTransform(a: 1, b: 0, c: 0.125, d: 1, tx: -0.5, ty: 0))
                case 7: mask.translateBy(x: 12, y: 0); mask.scaleBy(x: -1, y: 1)
                default: break
                }
            }
            mask.draw(resolved, in: bounds, style: FillStyle(antialiased: false))
        }
        context.fill(Path(CGRect(x: 0, y: 0, width: 12, height: 8)), with: .color(color), style: FillStyle(antialiased: false))
    }
}

private let references = [
    "AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8on+f/LqTk/yam5v8kpO3/M5nm/yqq1f8AgP//AAAA/wAAAP8AAAD/AAAA/wAAAP8on+f/LqTk/yam5v8kpO3/M5nm/yqq1f8AgP//AAAA/wAAAP8AAAD/AAAA/wAAAP8on+f/LqTk/yam5v8kpO3/M5nm/yqq1f8AgP//AAAA/wAAAP8AAAD/AAAA/wAAAP8on+f/LqTk/yam5v8kpO3/M5nm/yqq1f8AgP//AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/",
    "AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8roer/LZ/n/yuf5/8pn+r/J6fr/zCf3/8zmf//AAAA/wAAAP8AAAD/AAAA/wAAAP8roer/LZ/n/yuf5/8pn+r/J6fr/zCf3/8zmf//AAAA/wAAAP8AAAD/AAAA/wAAAP8roer/LZ/n/yuf5/8pn+r/J6fr/zCf3/8zmf//AAAA/wAAAP8AAAD/AAAA/wAAAP8roer/LZ/n/yuf5/8pn+r/J6fr/zCf3/8zmf//AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/",
    "AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8sn+f/K5/o/y2f6f8un+j/LZ/m/yqf6v8gn9//AAAA/wAAAP8AAAD/AAAA/wAAAP8sn+f/K5/o/y2f6f8un+j/LZ/m/yqf6v8gn9//AAAA/wAAAP8AAAD/AAAA/wAAAP8sn+f/K5/o/y2f6f8un+j/LZ/m/yqf6v8gn9//AAAA/wAAAP8AAAD/AAAA/wAAAP8sn+f/K5/o/y2f6f8un+j/LZ/m/yqf6v8gn9//AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/",
    "AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8soOn/K5/n/yyf5/8qn+j/LJ/n/y+h6/8nnev/AAAA/wAAAP8AAAD/AAAA/wAAAP8soOn/K5/n/yyf5/8qn+j/LJ/n/y+h6/8nnev/AAAA/wAAAP8AAAD/AAAA/wAAAP8soOn/K5/n/yyf5/8qn+j/LJ/n/y+h6/8nnev/AAAA/wAAAP8AAAD/AAAA/wAAAP8soOn/K5/n/yyf5/8qn+j/LJ/n/y+h6/8nnev/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/",
    "AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8on+f/LqTk/yam5v8kpO3/M5nm/yqq1f8AgP//AAAA/wAAAP8AAAD/AAAA/wAAAP8on+f/LqTk/yam5v8kpO3/M5nm/yqq1f8AgP//AAAA/wAAAP8AAAD/AAAA/wAAAP8on+f/LqTk/yam5v8kpO3/M5nm/yqq1f8AgP//AAAA/wAAAP8AAAD/AAAA/wAAAP8on+f/LqTk/yam5v8kpO3/M5nm/yqq1f8AgP//AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/",
    "AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8roer/LZ/n/yuf5/8pn+r/J6fr/zCf3/8zmf//AAAA/wAAAP8AAAD/AAAA/wAAAP8roer/LZ/n/yuf5/8pn+r/J6fr/zCf3/8zmf//AAAA/wAAAP8AAAD/AAAA/wAAAP8roer/LZ/n/yuf5/8pn+r/J6fr/zCf3/8zmf//AAAA/wAAAP8AAAD/AAAA/wAAAP8roer/LZ/n/yuf5/8pn+r/J6fr/zCf3/8zmf//AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/",
    "AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8sn+f/K5/o/y2f6f8un+j/LZ/m/yqf6v8gn9//AAAA/wAAAP8AAAD/AAAA/wAAAP8sn+f/K5/o/y2f6f8un+j/LZ/m/yqf6v8gn9//AAAA/wAAAP8AAAD/AAAA/wAAAP8sn+f/K5/o/y2f6f8un+j/LZ/m/yqf6v8gn9//AAAA/wAAAP8AAAD/AAAA/wAAAP8sn+f/K5/o/y2f6f8un+j/LZ/m/yqf6v8gn9//AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/",
    "AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8soOn/K5/n/yyf5/8qn+j/LJ/n/y+h6/8nnev/AAAA/wAAAP8AAAD/AAAA/wAAAP8soOn/K5/n/yyf5/8qn+j/LJ/n/y+h6/8nnev/AAAA/wAAAP8AAAD/AAAA/wAAAP8soOn/K5/n/yyf5/8qn+j/LJ/n/y+h6/8nnev/AAAA/wAAAP8AAAD/AAAA/wAAAP8soOn/K5/n/yyf5/8qn+j/LJ/n/y+h6/8nnev/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/",
    "KJ/n/yif5/8on+f/KJ/n/yif5/8on+f/KJ/n/yif5/8on+f/KJ/n/yif5/8on+f/KJ/n/wAAAP8on+f/KJ/n/yif5/8on+f/KJ/n/yif5/8on+f/KJ/n/yif5/8on+f/KJ/n/wAAAP8AAAD/QID//yqV6v8qnOP/LqLo/yed6/8qoeX/KJ/n/yif5/8on+f/KJ/n/wAAAP8AAAD/QID//yqV6v8qnOP/LqLo/yed6/8qoeX/KJ/n/yif5/8on+f/KJ/n/wAAAP8AAAD/QID//yqV6v8qnOP/LqLo/yed6/8qoeX/KJ/n/yif5/8on+f/KJ/n/wAAAP8AAAD/QID//yqV6v8qnOP/LqLo/yed6/8qoeX/KJ/n/yif5/8on+f/KJ/n/wAAAP8on+f/KJ/n/yif5/8on+f/KJ/n/yif5/8on+f/KJ/n/yif5/8on+f/KJ/n/yif5/8on+f/KJ/n/yif5/8on+f/KJ/n/yif5/8on+f/KJ/n/yif5/8on+f/",
    "K6Hq/yuh6v8roer/K6Hq/yuh6v8roer/K6Hq/yuh6v8roer/K6Hq/yuh6v8roer/K6Hq/wAAAP8roer/K6Hq/yuh6v8roer/K6Hq/yuh6v8roer/K6Hq/yuh6v8roer/K6Hq/wAAAP8AAAD/M7P//ymk7v8ro+n/LJ7p/y2h6f8qoej/K6Hq/yuh6v8roer/K6Hq/wAAAP8AAAD/M7P//ymk7v8ro+n/LJ7p/y2h6f8qoej/K6Hq/yuh6v8roer/K6Hq/wAAAP8AAAD/M7P//ymk7v8ro+n/LJ7p/y2h6f8qoej/K6Hq/yuh6v8roer/K6Hq/wAAAP8AAAD/M7P//ymk7v8ro+n/LJ7p/y2h6f8qoej/K6Hq/yuh6v8roer/K6Hq/wAAAP8roer/K6Hq/yuh6v8roer/K6Hq/yuh6v8roer/K6Hq/yuh6v8roer/K6Hq/yuh6v8roer/K6Hq/yuh6v8roer/K6Hq/yuh6v8roer/K6Hq/yuh6v8roer/",
    "LJ/n/yyf5/8sn+f/LJ/n/yyf5/8sn+f/LJ/n/yyf5/8sn+f/LJ/n/yyf5/8sn+f/LJ/n/wAAAP8sn+f/LJ/n/yyf5/8sn+f/LJ/n/yyf5/8sn+f/LJ/n/yyf5/8sn+f/LJ/n/wAAAP8AAAD/MJ/f/yqf5P8rour/K5/o/y2h6f8qn+j/LJ/n/yyf5/8sn+f/LJ/n/wAAAP8AAAD/MJ/f/yqf5P8rour/K5/o/y2h6f8qn+j/LJ/n/yyf5/8sn+f/LJ/n/wAAAP8AAAD/MJ/f/yqf5P8rour/K5/o/y2h6f8qn+j/LJ/n/yyf5/8sn+f/LJ/n/wAAAP8AAAD/MJ/f/yqf5P8rour/K5/o/y2h6f8qn+j/LJ/n/yyf5/8sn+f/LJ/n/wAAAP8sn+f/LJ/n/yyf5/8sn+f/LJ/n/yyf5/8sn+f/LJ/n/yyf5/8sn+f/LJ/n/yyf5/8sn+f/LJ/n/yyf5/8sn+f/LJ/n/yyf5/8sn+f/LJ/n/yyf5/8sn+f/",
    "LKDp/yyg6f8soOn/LKDp/yyg6f8soOn/LKDp/yyg6f8soOn/LKDp/yyg6f8soOn/LKDp/wAAAP8soOn/LKDp/yyg6f8soOn/LKDp/yyg6f8soOn/LKDp/yyg6f8soOn/LKDp/wAAAP8AAAD/KaPr/yyh5/8roen/LKDn/yuh6f8roOj/LKDp/yyg6f8soOn/LKDp/wAAAP8AAAD/KaPr/yyh5/8roen/LKDn/yuh6f8roOj/LKDp/yyg6f8soOn/LKDp/wAAAP8AAAD/KaPr/yyh5/8roen/LKDn/yuh6f8roOj/LKDp/yyg6f8soOn/LKDp/wAAAP8AAAD/KaPr/yyh5/8roen/LKDn/yuh6f8roOj/LKDp/yyg6f8soOn/LKDp/wAAAP8soOn/LKDp/yyg6f8soOn/LKDp/yyg6f8soOn/LKDp/yyg6f8soOn/LKDp/yyg6f8soOn/LKDp/yyg6f8soOn/LKDp/yyg6f8soOn/LKDp/yyg6f8soOn/",
    "AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8qler/M7Pm/yS2//8zmf//QIC//wCA//8AAP//AAAA/wAAAP8AAAD/AAAA/wAAAP8qler/M7Pm/yS2//8zmf//QIC//wCA//8AAP//AAAA/wAAAP8AAAD/AAAA/wAAAP8qler/M7Pm/yS2//8zmf//QIC//wCA//8AAP//AAAA/wAAAP8AAAD/AAAA/wAAAP8qler/M7Pm/yS2//8zmf//QIC//wCA//8AAP//AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/",
    "AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8ppOb/L6Ds/yaZ5v8kpNv/M5nm/yqq1f8AgP//AAAA/wAAAP8AAAD/AAAA/wAAAP8ppOb/L6Ds/yaZ5v8kpNv/M5nm/yqq1f8AgP//AAAA/wAAAP8AAAD/AAAA/wAAAP8ppOb/L6Ds/yaZ5v8kpNv/M5nm/yqq1f8AgP//AAAA/wAAAP8AAAD/AAAA/wAAAP8ppOb/L6Ds/yaZ5v8kpNv/M5nm/yqq1f8AgP//AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/",
    "AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8ro+n/LKLs/yqh5f8xnuf/M5nd/zmq4/9Vqv//AAAA/wAAAP8AAAD/AAAA/wAAAP8ro+n/LKLs/yqh5f8xnuf/M5nd/zmq4/9Vqv//AAAA/wAAAP8AAAD/AAAA/wAAAP8ro+n/LKLs/yqh5f8xnuf/M5nd/zmq4/9Vqv//AAAA/wAAAP8AAAD/AAAA/wAAAP8ro+n/LKLs/yqh5f8xnuf/M5nd/zmq4/9Vqv//AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/",
    "AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8soef/K6Lo/yuj6f8uouj/Kp/q/ySk7f8zmcz/AAAA/wAAAP8AAAD/AAAA/wAAAP8soef/K6Lo/yuj6f8uouj/Kp/q/ySk7f8zmcz/AAAA/wAAAP8AAAD/AAAA/wAAAP8soef/K6Lo/yuj6f8uouj/Kp/q/ySk7f8zmcz/AAAA/wAAAP8AAAD/AAAA/wAAAP8soef/K6Lo/yuj6f8uouj/Kp/q/ySk7f8zmcz/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/AAAA/wAAAP8AAAD/",
    "BRQdIAUUHSAFFB0gBRQdIAUUHSAFFB0gBRQdIAUUHSAFFB0gBRQdIAUUHSAFFB0gBRQdIAAAAAABBQcIAwsQEQQOFRcFEhkcBRQdIAUUHSAFFB0gBRQdIAUUHSAFFB0gBRQdIAAAAAABBQcIAwsQEQQOFRcFEhkcBRQdIAUUHSAFFB0gBRQdIAUUHSAFFB0gBRQdIAAAAAABBQcIAwsQEQQOFRcFEhkcBRQdIAUUHSAFFB0gBRQdIAUUHSAFFB0gBRQdIAAAAAABBQcIAwsQEQQOFRcFEhkcBRQdIAUUHSAFFB0gBRQdIAUUHSAFFB0gBRQdIAUUHSAFFB0gBRQdIAUUHSAFFB0gBRQdIAUUHSAFFB0gBRQdIAUUHSAFFB0gBRQdIAUUHSAFFB0gBRQdIAUUHSAFFB0gBRQdIAUUHSAFFB0gBRQdIAUUHSAFFB0gBRQdIAUUHSAFFB0gBRQdIAUUHSAFFB0gBRQdIAUUHSAFFB0gBRQdIAUUHSAFFB0g",
    "DjVNVA41TVQONU1UDjVNVA41TVQONU1UDjVNVA41TVQONU1UDjVNVA41TVQONU1UDjVNVA41TVQONU1UAAAAAAQNExUIHSktCiU2PA0uQ0oONU1UDjVNVA41TVQONU1UDjVNVA41TVQONU1UAAAAAAQNExUIHSktCiU2PA0uQ0oONU1UDjVNVA41TVQONU1UDjVNVA41TVQONU1UAAAAAAQNExUIHSktCiU2PA0uQ0oONU1UDjVNVA41TVQONU1UDjVNVA41TVQONU1UAAAAAAQNExUIHSktCiU2PA0uQ0oONU1UDjVNVA41TVQONU1UDjVNVA41TVQONU1UAAAAAAQNExUIHSktCiU2PA0uQ0oONU1UDjVNVA41TVQONU1UDjVNVA41TVQONU1UAAAAAAQNExUIHSktCiU2PA0uQ0oONU1UDjVNVA41TVQONU1UDjVNVA41TVQONU1UDjVNVA41TVQONU1UDjVNVA41TVQONU1UDjVNVA41TVQONU1U",
    "FlB0gBZQdIAWUHSAFlB0gBZQdIAWUHSAFlB0gBZQdIAWUHSAFlB0gBZQdIAWUHSAFlB0gBZQdIAWUHSAFlB0gBZQdIAWUHSAFlB0gBZQdIAWUHSAFlB0gBZQdIAWUHSAFlB0gBZQdIAWUHSAFlB0gBZQdIAWUHSAFlB0gBZQdIAWUHSAFlB0gBZQdIAWUHSAFlB0gAAAAAAAAAAAAwoOEAgeKzAMLUFHDzdQWBJBXmcUS214FlB0gBZQdIAWUHSAFlB0gAAAAAAAAAAAAwoOEAgeKzAMLUFHDzdQWBJBXmcUS214FlB0gBZQdIAWUHSAFlB0gBZQdIAWUHSAFlB0gBZQdIAWUHSAFlB0gBZQdIAWUHSAFlB0gBZQdIAWUHSAFlB0gBZQdIAWUHSAFlB0gBZQdIAWUHSAFlB0gBZQdIAWUHSAFlB0gBZQdIAWUHSAFlB0gBZQdIAWUHSAFlB0gBZQdIAWUHSAFlB0gBZQdIAWUHSAFlB0gBZQdIAWUHSA",
    "I4C6zCOAuswjgLrMI4C6zCOAuswjgLrMI4C6zCOAuswjgLrMI4C6zCOAuswjgLrMI4C6zCOAuswAAAAAAwsQEQwtQUcTSGdyGFmAjR1qmaghe7LDI4C6zCOAuswjgLrMI4C6zCOAuswAAAAAAwsQEQwtQUcTSGdyGFmAjR1qmaghe7LDI4C6zCOAuswjgLrMI4C6zCOAuswAAAAAAwsQEQwtQUcTSGdyGFmAjR1qmaghe7LDI4C6zCOAuswjgLrMI4C6zCOAuswAAAAAAwsQEQwtQUcTSGdyGFmAjR1qmaghe7LDI4C6zCOAuswjgLrMI4C6zCOAuswAAAAAAwsQEQwtQUcTSGdyGFmAjR1qmaghe7LDI4C6zCOAuswjgLrMI4C6zCOAuswAAAAAAwsQEQwtQUcTSGdyGFmAjR1qmaghe7LDI4C6zCOAuswjgLrMI4C6zCOAuswjgLrMI4C6zCOAuswjgLrMI4C6zCOAuswjgLrMI4C6zCOAuswjgLrM",
    "BRQdIAUUHSAFFB0gBRQdIAUUHSAFFB0gBRQdIAUUHSAFFB0gBRQdIAUUHSAFFB0gBRQdIAUUHSAAAAAAAAAAAAEFBwgDCg4QAw0SFAQPFhgFEhkcBRQdIAUUHSAFFB0gBRQdIAUUHSAAAAAAAAAAAAEFBwgDCg4QAw0SFAQPFhgFEhkcBRQdIAUUHSAFFB0gBRQdIAUUHSAAAAAAAAAAAAEFBwgDCg4QAw0SFAQPFhgFEhkcBRQdIAUUHSAFFB0gBRQdIAUUHSAAAAAAAAAAAAEFBwgDCg4QAw0SFAQPFhgFEhkcBRQdIAUUHSAFFB0gBRQdIAUUHSAFFB0gAAAAAAEFBwgDCg4QAw0SFAQPFhgFEhkcBRQdIAUUHSAFFB0gBRQdIAUUHSAFFB0gBRQdIAUUHSAFFB0gBRQdIAUUHSAFFB0gBRQdIAUUHSAFFB0gBRQdIAUUHSAFFB0gBRQdIAUUHSAFFB0gBRQdIAUUHSAFFB0gBRQdIAUUHSAFFB0g",
    "DjVNVA41TVQONU1UDjVNVA41TVQONU1UDjVNVA41TVQONU1UDjVNVA41TVQONU1UDjVNVA41TVQONU1UDjVNVA41TVQONU1UDjVNVA41TVQONU1UDjVNVA41TVQONU1UDjVNVAAAAAABBAYHBhYgIwkhMDQLKj1DDjNKUQ41TVQONU1UDjVNVA41TVQONU1UDjVNVAAAAAABBAYHBhYgIwkhMDQLKj1DDjNKUQ41TVQONU1UDjVNVA41TVQONU1UDjVNVAAAAAABBAYHBhYgIwkhMDQLKj1DDjNKUQ41TVQONU1UDjVNVA41TVQONU1UDjVNVAAAAAABBAYHBhYgIwkhMDQLKj1DDjNKUQ41TVQONU1UDjVNVA41TVQONU1UDjVNVAAAAAABBAYHBhYgIwkhMDQLKj1DDjNKUQ41TVQONU1UDjVNVA41TVQONU1UDjVNVAAAAAABBAYHBhYgIwkhMDQLKj1DDjNKUQ41TVQONU1UDjVNVA41TVQONU1U",
    "FlB0gBZQdIAWUHSAFlB0gBZQdIAWUHSAFlB0gBZQdIAWUHSAFlB0gBZQdIAWUHSAFlB0gAAAAAAWUHSAFlB0gBZQdIAWUHSAFlB0gBZQdIAWUHSAFlB0gBZQdIAWUHSAFlB0gAAAAAAAAAAABA4UFgkiMTYNL0RKDzlSWxJDYWsVTXB7FlB0gBZQdIAWUHSAFlB0gAAAAAAAAAAAAwsQEggfLTIMLkJIDzhRWRJCX2gUTG55FlB0gBZQdIAWUHSAFlB0gBZQdIAAAAAAAgkNDggdKi4MLEBGDzdPVxFBXWYUS2x2FlB0gBZQdIAWUHSAFlB0gBZQdIAAAAAAAgYJCgcaJioMKz5EDjVNVRE/W2QUSWp0FlB0gBZQdIAWUHSAFlB0gAAAAAAWUHSAFlB0gBZQdIAWUHSAFlB0gBZQdIAWUHSAFlB0gBZQdIAWUHSAFlB0gBZQdIAWUHSAFlB0gBZQdIAWUHSAFlB0gBZQdIAWUHSAFlB0gBZQdIAWUHSA",
    "I4C6zCOAuswjgLrMI4C6zCOAuswjgLrMI4C6zCOAuswjgLrMI4C6zCOAuswjgLrMI4C6zCOAuswjgLrMI4C6zCOAuswjgLrMI4C6zCOAuswjgLrMI4C6zAAAAAAjgLrMI4C6zCOAuswjgLrMIHiuvxxol6UYWH+ME0hocg0wRUwEEBcZAAAAAAAAAAAjgLrMI4C6zCOAuswjgLrMIHiuvxxol6UYWH+ME0hocg0wRUwEEBcZAAAAAAAAAAAjgLrMI4C6zCOAuswjgLrMIHiuvxxol6UYWH+ME0hocg0wRUwEEBcZAAAAAAAAAAAjgLrMI4C6zCOAuswjgLrMIHiuvxxol6UYWH+ME0hocg0wRUwEEBcZAAAAAAAAAAAjgLrMI4C6zCOAuswjgLrMI4C6zCOAuswjgLrMI4C6zCOAuswjgLrMI4C6zAAAAAAjgLrMI4C6zCOAuswjgLrMI4C6zCOAuswjgLrMI4C6zCOAuswjgLrMI4C6zCOAuswjgLrM",
    "BRQdIAUUHSAFFB0gBRQdIAUUHSAFFB0gBRQdIAUUHSAFFB0gBRQdIAUUHSAFFB0gBRQdIAMNEhQEDhUXBBEYGgUSGhwFExweBRQdIAUUHSAFFB0gBRQdIAUUHSAFFB0gBRQdIAMNEhQEDhUXBBEYGgUSGhwFExweBRQdIAUUHSAFFB0gBRQdIAUUHSAFFB0gBRQdIAMNEhQEDhUXBBEYGgUSGhwFExweBRQdIAUUHSAFFB0gBRQdIAUUHSAFFB0gBRQdIAMNEhQEDhUXBBEYGgUSGhwFExweBRQdIAUUHSAFFB0gBRQdIAUUHSAFFB0gBRQdIAUUHSAFFB0gBRQdIAUUHSAFFB0gBRQdIAUUHSAFFB0gBRQdIAUUHSAFFB0gBRQdIAUUHSAFFB0gBRQdIAUUHSAFFB0gBRQdIAUUHSAFFB0gBRQdIAUUHSAFFB0gBRQdIAUUHSAFFB0gBRQdIAUUHSAFFB0gBRQdIAUUHSAFFB0gBRQdIAUUHSAFFB0g",
    "DjVNVA41TVQONU1UDjVNVA41TVQONU1UDjVNVA41TVQONU1UDjVNVA41TVQONU1UDjVNVA41TVQONU1UCSEwNQomNz0MLEBGDS9ESw4zSVAONU1UDjVNVA41TVQONU1UDjVNVA41TVQONU1UCSEwNQomNz0MLEBGDS9ESw4zSVAONU1UDjVNVA41TVQONU1UDjVNVA41TVQONU1UCSEwNQomNz0MLEBGDS9ESw4zSVAONU1UDjVNVA41TVQONU1UDjVNVA41TVQONU1UCSEwNQomNz0MLEBGDS9ESw4zSVAONU1UDjVNVA41TVQONU1UDjVNVA41TVQONU1UCSEwNQomNz0MLEBGDS9ESw4zSVAONU1UDjVNVA41TVQONU1UDjVNVA41TVQONU1UCSEwNQomNz0MLEBGDS9ESw4zSVAONU1UDjVNVA41TVQONU1UDjVNVA41TVQONU1UDjVNVA41TVQONU1UDjVNVA41TVQONU1UDjVNVA41TVQONU1U",
    "FlB0gBZQdIAWUHSAFlB0gBZQdIAWUHSAFlB0gBZQdIAWUHSAFlB0gBZQdIAWUHSAFlB0gBZQdIAWUHSAFlB0gBZQdIAWUHSAFlB0gBZQdIAWUHSAFlB0gBZQdIAWUHSAFlB0gBZQdIAWUHSAFlB0gBZQdIAWUHSAFlB0gBZQdIAWUHSAFlB0gBZQdIAWUHSAFlB0gA4zSVAOM0lQDzZOVhE+WWISQ2FrE0dncRRLbHcVTnF9FlB0gBZQdIAWUHSAFlB0gA4zSVAOM0lQDzZOVhE+WWISQ2FrE0dncRRLbHcVTnF9FlB0gBZQdIAWUHSAFlB0gBZQdIAWUHSAFlB0gBZQdIAWUHSAFlB0gBZQdIAWUHSAFlB0gBZQdIAWUHSAFlB0gBZQdIAWUHSAFlB0gBZQdIAWUHSAFlB0gBZQdIAWUHSAFlB0gBZQdIAWUHSAFlB0gBZQdIAWUHSAFlB0gBZQdIAWUHSAFlB0gBZQdIAWUHSAFlB0gBZQdIAWUHSA",
    "I4C6zCOAuswjgLrMI4C6zCOAuswjgLrMI4C6zCOAuswjgLrMI4C6zCOAuswjgLrMI4C6zCOAuswWUXWAF1V7hxphjZsda5uqH3KktSB4rr8if7fJI4C6zCOAuswjgLrMI4C6zCOAuswWUXWAF1V7hxphjZsda5uqH3KktSB4rr8if7fJI4C6zCOAuswjgLrMI4C6zCOAuswWUXWAF1V7hxphjZsda5uqH3KktSB4rr8if7fJI4C6zCOAuswjgLrMI4C6zCOAuswWUXWAF1V7hxphjZsda5uqH3KktSB4rr8if7fJI4C6zCOAuswjgLrMI4C6zCOAuswWUXWAF1V7hxphjZsda5uqH3KktSB4rr8if7fJI4C6zCOAuswjgLrMI4C6zCOAuswWUXWAF1V7hxphjZsda5uqH3KktSB4rr8if7fJI4C6zCOAuswjgLrMI4C6zCOAuswjgLrMI4C6zCOAuswjgLrMI4C6zCOAuswjgLrMI4C6zCOAuswjgLrM",
    "BRQdIAUUHSAFFB0gBRQdIAUUHSAFFB0gBRQdIAUUHSAFFB0gBRQdIAUUHSAFFB0gBRQdIAUUHSADDRIUAw0SFAQOFRcEEBgaBREZGwUSGh0FExweBRQdIAUUHSAFFB0gBRQdIAUUHSADDRIUAw0SFAQOFRcEEBgaBREZGwUSGh0FExweBRQdIAUUHSAFFB0gBRQdIAUUHSADDRIUAw0SFAQOFRcEEBgaBREZGwUSGh0FExweBRQdIAUUHSAFFB0gBRQdIAUUHSADDRIUAw0SFAQOFRcEEBgaBREZGwUSGh0FExweBRQdIAUUHSAFFB0gBRQdIAUUHSAFFB0gAw0SFAQOFRcEEBgaBREZGwUSGh0FExweBRQdIAUUHSAFFB0gBRQdIAUUHSAFFB0gBRQdIAUUHSAFFB0gBRQdIAUUHSAFFB0gBRQdIAUUHSAFFB0gBRQdIAUUHSAFFB0gBRQdIAUUHSAFFB0gBRQdIAUUHSAFFB0gBRQdIAUUHSAFFB0g",
    "DjVNVA41TVQONU1UDjVNVA41TVQONU1UDjVNVA41TVQONU1UDjVNVA41TVQONU1UDjVNVA41TVQONU1UDjVNVA41TVQONU1UDjVNVA41TVQONU1UDjVNVA41TVQONU1UDjVNVAkhMDUJIzM4Cyo8QgwuQkgNMUdODjRLUw41TVQONU1UDjVNVA41TVQONU1UDjVNVAkhMDUJIzM4Cyo8QgwuQkgNMUdODjRLUw41TVQONU1UDjVNVA41TVQONU1UDjVNVAkhMDUJIzM4Cyo8QgwuQkgNMUdODjRLUw41TVQONU1UDjVNVA41TVQONU1UDjVNVAkhMDUJIzM4Cyo8QgwuQkgNMUdODjRLUw41TVQONU1UDjVNVA41TVQONU1UDjVNVAkhMDUJIzM4Cyo8QgwuQkgNMUdODjRLUw41TVQONU1UDjVNVA41TVQONU1UDjVNVAkhMDUJIzM4Cyo8QgwuQkgNMUdODjRLUw41TVQONU1UDjVNVA41TVQONU1U",
    "FlB0gBZQdIAWUHSAFlB0gBZQdIAWUHSAFlB0gBZQdIAWUHSAFlB0gBZQdIAWUHSAFlB0gA4zSVAWUHSAFlB0gBZQdIAWUHSAFlB0gBZQdIAWUHSAFlB0gBZQdIAWUHSAFlB0gA4zSVAOM0lQDzhQWBE/W2QSRGJsE0hochRLbXgVT3J+FlB0gBZQdIAWUHSAFlB0gA4zSVAOM0lQDzdPVxE+WmMSQ2FrE0dncRRLbHcVT3J9FlB0gBZQdIAWUHSAFlB0gBZQdIAOM0lQDzZOVRE9WGESQ2FqE0dmcBRKbHYVTnF8FlB0gBZQdIAWUHSAFlB0gBZQdIAOM0lQDjVMVBA8V2ASQ2BqE0ZmcBRKa3YVTnB7FlB0gBZQdIAWUHSAFlB0gA4zSVAWUHSAFlB0gBZQdIAWUHSAFlB0gBZQdIAWUHSAFlB0gBZQdIAWUHSAFlB0gBZQdIAWUHSAFlB0gBZQdIAWUHSAFlB0gBZQdIAWUHSAFlB0gBZQdIAWUHSA",
    "I4C6zCOAuswjgLrMI4C6zCOAuswjgLrMI4C6zCOAuswjgLrMI4C6zCOAuswjgLrMI4C6zCOAuswjgLrMI4C6zCOAuswjgLrMI4C6zCOAuswjgLrMI4C6zBZRdYAjgLrMI4C6zCOAuswjgLrMIn61xyB4rb4fcqS0HWycqxtjj50XV32KFlF1gBZRdYAjgLrMI4C6zCOAuswjgLrMIn61xyB4rb4fcqS0HWycqxtjj50XV32KFlF1gBZRdYAjgLrMI4C6zCOAuswjgLrMIn61xyB4rb4fcqS0HWycqxtjj50XV32KFlF1gBZRdYAjgLrMI4C6zCOAuswjgLrMIn61xyB4rb4fcqS0HWycqxtjj50XV32KFlF1gBZRdYAjgLrMI4C6zCOAuswjgLrMI4C6zCOAuswjgLrMI4C6zCOAuswjgLrMI4C6zBZRdYAjgLrMI4C6zCOAuswjgLrMI4C6zCOAuswjgLrMI4C6zCOAuswjgLrMI4C6zCOAuswjgLrM",
    "KJ/n/yif5/8on+f/KJ/n/yif5/8on+f/KJ/n/yif5/8on+f/KJ/n/yif5/8on+f/KJ/n/wAAAP8gn9//LaXw/yyb6f8upOT/KJ/n/yif5/8on+f/KJ/n/yif5/8on+f/KJ/n/wAAAP8gn9//LaXw/yyb6f8upOT/KJ/n/yif5/8on+f/KJ/n/yif5/8on+f/KJ/n/wAAAP8gn9//LaXw/yyb6f8upOT/KJ/n/yif5/8on+f/KJ/n/yif5/8on+f/KJ/n/wAAAP8gn9//LaXw/yyb6f8upOT/KJ/n/yif5/8on+f/KJ/n/yif5/8on+f/KJ/n/yif5/8on+f/KJ/n/yif5/8on+f/KJ/n/yif5/8on+f/KJ/n/yif5/8on+f/KJ/n/yif5/8on+f/KJ/n/yif5/8on+f/KJ/n/yif5/8on+f/KJ/n/yif5/8on+f/KJ/n/yif5/8on+f/KJ/n/yif5/8on+f/KJ/n/yif5/8on+f/KJ/n/yif5/8on+f/",
    "K6Hq/yuh6v8roer/K6Hq/yuh6v8roer/K6Hq/yuh6v8roer/K6Hq/yuh6v8roer/K6Hq/yuh6v8roer/AAAA/zGe5/8tpOj/Kp3l/y2f5/8roer/K6Hq/yuh6v8roer/K6Hq/yuh6v8roer/AAAA/zGe5/8tpOj/Kp3l/y2f5/8roer/K6Hq/yuh6v8roer/K6Hq/yuh6v8roer/AAAA/zGe5/8tpOj/Kp3l/y2f5/8roer/K6Hq/yuh6v8roer/K6Hq/yuh6v8roer/AAAA/zGe5/8tpOj/Kp3l/y2f5/8roer/K6Hq/yuh6v8roer/K6Hq/yuh6v8roer/AAAA/zGe5/8tpOj/Kp3l/y2f5/8roer/K6Hq/yuh6v8roer/K6Hq/yuh6v8roer/AAAA/zGe5/8tpOj/Kp3l/y2f5/8roer/K6Hq/yuh6v8roer/K6Hq/yuh6v8roer/K6Hq/yuh6v8roer/K6Hq/yuh6v8roer/K6Hq/yuh6v8roer/",
    "LJ/n/yyf5/8sn+f/LJ/n/yyf5/8sn+f/LJ/n/yyf5/8sn+f/LJ/n/yyf5/8sn+f/LJ/n/yyf5/8sn+f/LJ/n/yyf5/8sn+f/LJ/n/yyf5/8sn+f/LJ/n/yyf5/8sn+f/LJ/n/yyf5/8sn+f/LJ/n/yyf5/8sn+f/LJ/n/yyf5/8sn+f/LJ/n/yyf5/8sn+f/LJ/n/wAAAP8AAAD/MJ/f/yqf5P8rour/K5/o/y2h6f8qn+j/LJ/n/yyf5/8sn+f/LJ/n/wAAAP8AAAD/MJ/f/yqf5P8rour/K5/o/y2h6f8qn+j/LJ/n/yyf5/8sn+f/LJ/n/yyf5/8sn+f/LJ/n/yyf5/8sn+f/LJ/n/yyf5/8sn+f/LJ/n/yyf5/8sn+f/LJ/n/yyf5/8sn+f/LJ/n/yyf5/8sn+f/LJ/n/yyf5/8sn+f/LJ/n/yyf5/8sn+f/LJ/n/yyf5/8sn+f/LJ/n/yyf5/8sn+f/LJ/n/yyf5/8sn+f/LJ/n/yyf5/8sn+f/",
    "LKDp/yyg6f8soOn/LKDp/yyg6f8soOn/LKDp/yyg6f8soOn/LKDp/yyg6f8soOn/LKDp/yyg6f8AAAD/LaXw/yui6v8roeb/K6Ho/yyh6P8roen/LKDp/yyg6f8soOn/LKDp/yyg6f8AAAD/LaXw/yui6v8roeb/K6Ho/yyh6P8roen/LKDp/yyg6f8soOn/LKDp/yyg6f8AAAD/LaXw/yui6v8roeb/K6Ho/yyh6P8roen/LKDp/yyg6f8soOn/LKDp/yyg6f8AAAD/LaXw/yui6v8roeb/K6Ho/yyh6P8roen/LKDp/yyg6f8soOn/LKDp/yyg6f8AAAD/LaXw/yui6v8roeb/K6Ho/yyh6P8roen/LKDp/yyg6f8soOn/LKDp/yyg6f8AAAD/LaXw/yui6v8roeb/K6Ho/yyh6P8roen/LKDp/yyg6f8soOn/LKDp/yyg6f8soOn/LKDp/yyg6f8soOn/LKDp/yyg6f8soOn/LKDp/yyg6f8soOn/",
    "KJ/n/yif5/8on+f/KJ/n/yif5/8on+f/KJ/n/yif5/8on+f/KJ/n/yif5/8on+f/KJ/n/yif5/8AAAD/AAAA/yCf3/8wn9//Jqbm/yqf6v8upOT/KJ/n/yif5/8on+f/KJ/n/yif5/8AAAD/AAAA/yCf3/8wn9//Jqbm/yqf6v8upOT/KJ/n/yif5/8on+f/KJ/n/yif5/8AAAD/AAAA/yCf3/8wn9//Jqbm/yqf6v8upOT/KJ/n/yif5/8on+f/KJ/n/yif5/8AAAD/AAAA/yCf3/8wn9//Jqbm/yqf6v8upOT/KJ/n/yif5/8on+f/KJ/n/yif5/8on+f/AAAA/yCf3/8wn9//Jqbm/yqf6v8upOT/KJ/n/yif5/8on+f/KJ/n/yif5/8on+f/KJ/n/yif5/8on+f/KJ/n/yif5/8on+f/KJ/n/yif5/8on+f/KJ/n/yif5/8on+f/KJ/n/yif5/8on+f/KJ/n/yif5/8on+f/KJ/n/yif5/8on+f/",
    "K6Hq/yuh6v8roer/K6Hq/yuh6v8roer/K6Hq/yuh6v8roer/K6Hq/yuh6v8roer/K6Hq/yuh6v8roer/K6Hq/yuh6v8roer/K6Hq/yuh6v8roer/K6Hq/yuh6v8roer/K6Hq/wAAAP8kktv/LKDp/yyi6/8qoOj/LKDp/yuh6v8roer/K6Hq/yuh6v8roer/K6Hq/wAAAP8kktv/LKDp/yyi6/8qoOj/LKDp/yuh6v8roer/K6Hq/yuh6v8roer/K6Hq/wAAAP8kktv/LKDp/yyi6/8qoOj/LKDp/yuh6v8roer/K6Hq/yuh6v8roer/K6Hq/wAAAP8kktv/LKDp/yyi6/8qoOj/LKDp/yuh6v8roer/K6Hq/yuh6v8roer/K6Hq/wAAAP8kktv/LKDp/yyi6/8qoOj/LKDp/yuh6v8roer/K6Hq/yuh6v8roer/K6Hq/wAAAP8kktv/LKDp/yyi6/8qoOj/LKDp/yuh6v8roer/K6Hq/yuh6v8roer/",
    "LJ/n/yyf5/8sn+f/LJ/n/yyf5/8sn+f/LJ/n/yyf5/8sn+f/LJ/n/yyf5/8sn+f/LJ/n/wAAAP8sn+f/LJ/n/yyf5/8sn+f/LJ/n/yyf5/8sn+f/LJ/n/yyf5/8sn+f/LJ/n/wAAAP8AAAD/LqLo/yug5/8tour/KqDm/yug5/8soOj/LJ/n/yyf5/8sn+f/LJ/n/wAAAP8AAAD/Kpzj/yme5v8qo+r/K6Do/yyi6f8qoOj/LJ/n/yyf5/8sn+f/LJ/n/yyf5/8AAAD/JKTt/yyh6f8soOn/LKHo/yqi6f8roun/LJ/n/yyf5/8sn+f/LJ/n/yyf5/8AAAD/M5nm/yue5/8toen/Kp/n/yuh6P8soOn/LJ/n/yyf5/8sn+f/LJ/n/wAAAP8sn+f/LJ/n/yyf5/8sn+f/LJ/n/yyf5/8sn+f/LJ/n/yyf5/8sn+f/LJ/n/yyf5/8sn+f/LJ/n/yyf5/8sn+f/LJ/n/yyf5/8sn+f/LJ/n/yyf5/8sn+f/",
    "LKDp/yyg6f8soOn/LKDp/yyg6f8soOn/LKDp/yyg6f8soOn/LKDp/yyg6f8soOn/LKDp/yyg6f8soOn/LKDp/yyg6f8soOn/LKDp/yyg6f8soOn/LKDp/wAAAP8soOn/LKDp/yyg6f8soOn/K6Do/yuh6f8soOf/K6Hp/yyh5/8po+v/AAAA/wAAAP8soOn/LKDp/yyg6f8soOn/K6Do/yuh6f8soOf/K6Hp/yyh5/8po+v/AAAA/wAAAP8soOn/LKDp/yyg6f8soOn/K6Do/yuh6f8soOf/K6Hp/yyh5/8po+v/AAAA/wAAAP8soOn/LKDp/yyg6f8soOn/K6Do/yuh6f8soOf/K6Hp/yyh5/8po+v/AAAA/wAAAP8soOn/LKDp/yyg6f8soOn/LKDp/yyg6f8soOn/LKDp/yyg6f8soOn/LKDp/wAAAP8soOn/LKDp/yyg6f8soOn/LKDp/yyg6f8soOn/LKDp/yyg6f8soOn/LKDp/yyg6f8soOn/",
    "KJ/n/yif5/8on+f/KJ/n/yif5/8on+f/KJ/n/yif5/8on+f/KJ/n/yif5/8on+f/KJ/n/yam5v8sm+n/J6fr/y6k7f8qoe7/KJ/n/yif5/8on+f/KJ/n/yif5/8on+f/KJ/n/yam5v8sm+n/J6fr/y6k7f8qoe7/KJ/n/yif5/8on+f/KJ/n/yif5/8on+f/KJ/n/yam5v8sm+n/J6fr/y6k7f8qoe7/KJ/n/yif5/8on+f/KJ/n/yif5/8on+f/KJ/n/yam5v8sm+n/J6fr/y6k7f8qoe7/KJ/n/yif5/8on+f/KJ/n/yif5/8on+f/KJ/n/yif5/8on+f/KJ/n/yif5/8on+f/KJ/n/yif5/8on+f/KJ/n/yif5/8on+f/KJ/n/yif5/8on+f/KJ/n/yif5/8on+f/KJ/n/yif5/8on+f/KJ/n/yif5/8on+f/KJ/n/yif5/8on+f/KJ/n/yif5/8on+f/KJ/n/yif5/8on+f/KJ/n/yif5/8on+f/",
    "K6Hq/yuh6v8roer/K6Hq/yuh6v8roer/K6Hq/yuh6v8roer/K6Hq/yuh6v8roer/K6Hq/yuh6v8roer/K5/n/yqf5v8soOn/LKDn/y2i6f8roer/K6Hq/yuh6v8roer/K6Hq/yuh6v8roer/K5/n/yqf5v8soOn/LKDn/y2i6f8roer/K6Hq/yuh6v8roer/K6Hq/yuh6v8roer/K5/n/yqf5v8soOn/LKDn/y2i6f8roer/K6Hq/yuh6v8roer/K6Hq/yuh6v8roer/K5/n/yqf5v8soOn/LKDn/y2i6f8roer/K6Hq/yuh6v8roer/K6Hq/yuh6v8roer/K5/n/yqf5v8soOn/LKDn/y2i6f8roer/K6Hq/yuh6v8roer/K6Hq/yuh6v8roer/K5/n/yqf5v8soOn/LKDn/y2i6f8roer/K6Hq/yuh6v8roer/K6Hq/yuh6v8roer/K6Hq/yuh6v8roer/K6Hq/yuh6v8roer/K6Hq/yuh6v8roer/",
    "LJ/n/yyf5/8sn+f/LJ/n/yyf5/8sn+f/LJ/n/yyf5/8sn+f/LJ/n/yyf5/8sn+f/LJ/n/yyf5/8sn+f/LJ/n/yyf5/8sn+f/LJ/n/yyf5/8sn+f/LJ/n/yyf5/8sn+f/LJ/n/yyf5/8sn+f/LJ/n/yyf5/8sn+f/LJ/n/yyf5/8sn+f/LJ/n/yyf5/8sn+f/LJ/n/y2i6f8toun/LaDn/yyh6P8roOf/K6Do/yuh5/8rn+b/LJ/n/yyf5/8sn+f/LJ/n/y2i6f8toun/LaDn/yyh6P8roOf/K6Do/yuh5/8rn+b/LJ/n/yyf5/8sn+f/LJ/n/yyf5/8sn+f/LJ/n/yyf5/8sn+f/LJ/n/yyf5/8sn+f/LJ/n/yyf5/8sn+f/LJ/n/yyf5/8sn+f/LJ/n/yyf5/8sn+f/LJ/n/yyf5/8sn+f/LJ/n/yyf5/8sn+f/LJ/n/yyf5/8sn+f/LJ/n/yyf5/8sn+f/LJ/n/yyf5/8sn+f/LJ/n/yyf5/8sn+f/",
    "LKDp/yyg6f8soOn/LKDp/yyg6f8soOn/LKDp/yyg6f8soOn/LKDp/yyg6f8soOn/LKDp/yyg6f8soen/K6Do/yuf6P8soen/LKHn/yug6P8roej/LKDp/yyg6f8soOn/LKDp/yyg6f8soen/K6Do/yuf6P8soen/LKHn/yug6P8roej/LKDp/yyg6f8soOn/LKDp/yyg6f8soen/K6Do/yuf6P8soen/LKHn/yug6P8roej/LKDp/yyg6f8soOn/LKDp/yyg6f8soen/K6Do/yuf6P8soen/LKHn/yug6P8roej/LKDp/yyg6f8soOn/LKDp/yyg6f8soen/K6Do/yuf6P8soen/LKHn/yug6P8roej/LKDp/yyg6f8soOn/LKDp/yyg6f8soen/K6Do/yuf6P8soen/LKHn/yug6P8roej/LKDp/yyg6f8soOn/LKDp/yyg6f8soOn/LKDp/yyg6f8soOn/LKDp/yyg6f8soOn/LKDp/yyg6f8soOn/",
    "KJ/n/yif5/8on+f/KJ/n/yif5/8on+f/KJ/n/yif5/8on+f/KJ/n/yif5/8on+f/KJ/n/yif5/8mpub/Jqbm/yyb6f8nnev/L6Ds/yye5f8qoe7/KJ/n/yif5/8on+f/KJ/n/yif5/8mpub/Jqbm/yyb6f8nnev/L6Ds/yye5f8qoe7/KJ/n/yif5/8on+f/KJ/n/yif5/8mpub/Jqbm/yyb6f8nnev/L6Ds/yye5f8qoe7/KJ/n/yif5/8on+f/KJ/n/yif5/8mpub/Jqbm/yyb6f8nnev/L6Ds/yye5f8qoe7/KJ/n/yif5/8on+f/KJ/n/yif5/8on+f/Jqbm/yyb6f8nnev/L6Ds/yye5f8qoe7/KJ/n/yif5/8on+f/KJ/n/yif5/8on+f/KJ/n/yif5/8on+f/KJ/n/yif5/8on+f/KJ/n/yif5/8on+f/KJ/n/yif5/8on+f/KJ/n/yif5/8on+f/KJ/n/yif5/8on+f/KJ/n/yif5/8on+f/",
    "K6Hq/yuh6v8roer/K6Hq/yuh6v8roer/K6Hq/yuh6v8roer/K6Hq/yuh6v8roer/K6Hq/yuh6v8roer/K6Hq/yuh6v8roer/K6Hq/yuh6v8roer/K6Hq/yuh6v8roer/K6Hq/yuf5/8pn+j/K6Lo/yqj6v8roOj/K6Dm/yuh6v8roer/K6Hq/yuh6v8roer/K6Hq/yuf5/8pn+j/K6Lo/yqj6v8roOj/K6Dm/yuh6v8roer/K6Hq/yuh6v8roer/K6Hq/yuf5/8pn+j/K6Lo/yqj6v8roOj/K6Dm/yuh6v8roer/K6Hq/yuh6v8roer/K6Hq/yuf5/8pn+j/K6Lo/yqj6v8roOj/K6Dm/yuh6v8roer/K6Hq/yuh6v8roer/K6Hq/yuf5/8pn+j/K6Lo/yqj6v8roOj/K6Dm/yuh6v8roer/K6Hq/yuh6v8roer/K6Hq/yuf5/8pn+j/K6Lo/yqj6v8roOj/K6Dm/yuh6v8roer/K6Hq/yuh6v8roer/",
    "LJ/n/yyf5/8sn+f/LJ/n/yyf5/8sn+f/LJ/n/yyf5/8sn+f/LJ/n/yyf5/8sn+f/LJ/n/y2i6f8sn+f/LJ/n/yyf5/8sn+f/LJ/n/yyf5/8sn+f/LJ/n/yyf5/8sn+f/LJ/n/y2i6f8toun/K6Lo/yuh6P8roOf/K6Hp/yqf6P8qoOf/LJ/n/yyf5/8sn+f/LJ/n/y2i6f8toun/LKHo/yyg6P8roOf/K6Do/yuh5/8roej/LJ/n/yyf5/8sn+f/LJ/n/yyf5/8toun/LaLq/y2g5/8roen/K6Lo/yug6f8roOj/LJ/n/yyf5/8sn+f/LJ/n/yyf5/8toun/K6Hn/yqf5/8roef/K5/o/yug5/8souj/LJ/n/yyf5/8sn+f/LJ/n/y2i6f8sn+f/LJ/n/yyf5/8sn+f/LJ/n/yyf5/8sn+f/LJ/n/yyf5/8sn+f/LJ/n/yyf5/8sn+f/LJ/n/yyf5/8sn+f/LJ/n/yyf5/8sn+f/LJ/n/yyf5/8sn+f/",
    "LKDp/yyg6f8soOn/LKDp/yyg6f8soOn/LKDp/yyg6f8soOn/LKDp/yyg6f8soOn/LKDp/yyg6f8soOn/LKDp/yyg6f8soOn/LKDp/yyg6f8soOn/LKDp/yyh6f8soOn/LKDp/yyg6f8soOn/LKHo/yuh6P8soej/K6Hp/yyh6P8roef/LKHp/yyh6f8soOn/LKDp/yyg6f8soOn/LKHo/yuh6P8soej/K6Hp/yyh6P8roef/LKHp/yyh6f8soOn/LKDp/yyg6f8soOn/LKHo/yuh6P8soej/K6Hp/yyh6P8roef/LKHp/yyh6f8soOn/LKDp/yyg6f8soOn/LKHo/yuh6P8soej/K6Hp/yyh6P8roef/LKHp/yyh6f8soOn/LKDp/yyg6f8soOn/LKDp/yyg6f8soOn/LKDp/yyg6f8soOn/LKDp/yyh6f8soOn/LKDp/yyg6f8soOn/LKDp/yyg6f8soOn/LKDp/yyg6f8soOn/LKDp/yyg6f8soOn/",
    "I4C6zCOAuswjgLrMI4C6zCOAuswjgLrMI4C6zCOAuswjgLrMI4C6zCOAuswjgLrMI4C6zAAAAAAjgLrMI4C6zCOAuswjgLrMI4C6zCOAuswjgLrMI4C6zCOAuswjgLrMI4C6zAAAAAAAAAAABxkjJw82T1YUSmx2I4C6zCOAuswjgLrMI4C6zCOAuswjgLrMI4C6zAAAAAABAgMDCSAuMxE+WmMVTnF8GV2HlB1tnawhfLPEI4C6zCOAuswjgLrMAAAAAAAAAAADCg4PCyc5PxJDYWoWUnaCGmGMmh5worIigLjKI4C6zCOAuswjgLrMAAAAAAAAAAAFERkbDS9ESxNHZnAXVnyIG2WSoB90qLgjgLrMI4C6zCOAuswjgLrMAAAAAAAAAAAHGSMnDzZPVhRKbHYYWoGOHGmXpiB4rb4jgLrMI4C6zCOAuswjgLrMI4C6zCOAuswjgLrMI4C6zBVOcXwZXYeUHW2drCF8s8QjgLrMI4C6zCOAuswjgLrM",
]
