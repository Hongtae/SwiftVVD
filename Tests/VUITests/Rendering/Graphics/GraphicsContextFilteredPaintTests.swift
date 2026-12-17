import Foundation
import VVD
import XCTest
@testable import VUI

final class GraphicsContextFilteredPaintTests: GraphicsDeviceTestCase {
    private let viewport = CGRect(x: 0, y: 0, width: 32, height: 32)
    private let box = CGRect(x: 6, y: 6, width: 20, height: 20)
    private let border = CGRect(x: 13, y: 7, width: 12, height: 18)
    private let red = GraphicsContext.Shading.color(.sRGB, red: 1, green: 0, blue: 0)
    private var resources: RenderDeviceResources?
    private let blue = GraphicsContext.Shading.color(.sRGB, red: 0, green: 0, blue: 1)
    private let ellipse = Path(ellipseIn: CGRect(x: 8, y: 5, width: 16, height: 22))
    private var triangle: Path {
        var triangle = Path()
        triangle.move(to: CGPoint(x: 6, y: 6))
        triangle.addLine(to: CGPoint(x: 26, y: 12))
        triangle.addLine(to: CGPoint(x: 12, y: 26))
        triangle.closeSubpath()
        return triangle
    }

    override func tearDown() async throws {
        resources = nil
        try await super.tearDown()
    }

    private func render(recorded: Bool, disableMSAA: Bool = false,
                        _ draw: (inout GraphicsContext) -> Void) throws -> [UInt8] {
        let queue = try XCTUnwrap(device.renderQueue())
        let commands = try XCTUnwrap(queue.makeCommandBuffer())
        var environment = EnvironmentValues()
        environment.disableMSAA = disableMSAA
        var context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(),
            environment: environment, viewport: viewport, contentOffset: .zero,
            contentScaleFactor: 1, resolution: viewport.size, commandBuffer: commands))
        resources = context.deviceResources
        XCTAssertTrue(context.clear(with: .clear))
        if recorded {
            var source = context.recordingContext(size: viewport.size)
            draw(&source)
            source.recording!.moveContents().draw(in: context)
        } else {
            draw(&context)
        }
        context.finish()
        XCTAssertFalse(context.contentBoundsState.hasFailedPaint)
        XCTAssertFalse(context.drawingBackend.hasDroppedCommands)
        let done = expectation(description: "filtered paint")
        commands.addCompletedHandler { _ in done.fulfill() }
        try commands.commit()
        wait(for: [done], timeout: 15)
        return try readGraphicsRGBA8(context.backdrop, device: device, clampsRGBToAlpha: false)
    }

    private func check(_ pixels: [UInt8], _ x: Int, _ y: Int, _ expected: [Int],
                       file: StaticString = #filePath, line: UInt = #line) {
        let index = 4 * (y * Int(viewport.width) + x)
        let actual = pixels[index..<(index + 4)].map(Int.init)
        let error = zip(actual, expected).map { abs($0 - $1) }.max()!
        XCTAssertLessThanOrEqual(error, 2, "(\(x), \(y)) \(actual) vs \(expected)", file: file, line: line)
    }

    private func image(solid: Bool) throws -> VUI.Image {
        let queue = try XCTUnwrap(device.renderQueue())
        let pixels = (0..<32).flatMap { i -> [UInt8] in
            solid || i % 8 < 4 ? [255, 0, 0, 255] : [0, 255, 0, 255]
        }
        let texture = try XCTUnwrap(VVD.Image(width: 8, height: 4, pixelFormat: .rgba8,
            data: Data(pixels)).makeTexture(commandQueue: queue))
        return VUI.Image(decorative: texture, scale: 1).interpolation(.low)
    }

    private func tile(solid: Bool) throws -> GraphicsContext.Shading {
        .tiledImage(try image(solid: solid))
    }

    func testTiledPaintSamplesBeforeApplyingColorFunctionsOnce() throws {
        let paint = try tile(solid: false)
        for recorded in [false, true] {
            let pair = try render(recorded: recorded) { context in
                context.addFilter(.brightness(0.1))
                context.addFilter(.contrast(0.5))
                context.fill(Path(box), with: paint)
            }
            check(pair, 9, 14, [217, 89, 89, 255])
            check(pair, 13, 14, [89, 217, 89, 255])
            check(pair, 17, 14, [217, 89, 89, 255])
            check(pair, 5, 14, [0, 0, 0, 0])

            let clipped = try render(recorded: recorded) { context in
                context.clip(to: Path(CGRect(x: 6, y: 6, width: 10, height: 20)))
                context.addFilter(.grayscale(1))
                context.drawLayer { $0.fill(Path(ellipseIn: box), with: paint) }
            }
            check(clipped, 9, 14, [54, 54, 54, 255])
            check(clipped, 13, 14, [182, 182, 182, 255])
            check(clipped, 17, 14, [0, 0, 0, 0])
        }
    }

    func testIdentityFilterKeepsTiledPathCoverage() throws {
        let paint = try tile(solid: true)
        for recorded in [false, true] {
            func image(_ filter: GraphicsContext.Filter?) throws -> [UInt8] {
                try render(recorded: recorded) { context in
                    context.drawLayer { child in
                        if let filter { child.addFilter(filter) }
                        child.fill(triangle, with: paint)
                    }
                }
            }
            let plain = try image(nil)
            let edgeIndex: Int = 4 * (7 * Int(viewport.width) + 6) + 3
            let edge = plain[edgeIndex]
            XCTAssertGreaterThan(edge, 0)
            XCTAssertLessThan(edge, 255)
            let filters: [GraphicsContext.Filter] = [.brightness(0), .grayscale(0)]
            for filter in filters {
                let result = try image(filter)
                XCTAssertTrue(result == plain, "An identity filter changed path coverage")
            }
        }
    }

    func testFilteredTilesCompositeCoverageAfterTheLayerFilter() throws {
        let paint = try tile(solid: true)
        for recorded in [false, true] {
            for blend: GraphicsContext.BlendMode in [.copy, .multiply] {
                let pixels = try render(recorded: recorded) { context in
                    context.fill(Path(viewport), with: blue)
                    context.blendMode = blend
                    context.addFilter(.grayscale(1))
                    context.drawLayer { layer in
                        layer.fill(Path(ellipseIn: box), with: paint)
                    }
                }
                if blend == .copy {
                    check(pixels, 24, 20, [47, 47, 47, 222])
                    check(pixels, 0, 0, [0, 0, 0, 0])
                } else {
                    check(pixels, 24, 20, [0, 0, 80, 255])
                    check(pixels, 0, 0, [0, 0, 255, 255])
                }
            }
            let sourceIn = try render(recorded: recorded) { context in
                context.fill(Path(viewport), with: blue)
                context.blendMode = .sourceIn
                context.addFilter(.grayscale(1))
                context.stroke(Path(border), with: paint, lineWidth: 4)
            }
            check(sourceIn, 26, 26, [46, 46, 46, 215])
            check(sourceIn, 0, 0, [0, 0, 0, 0])
        }
    }

    func testTiledPathCombinesTheFilterChainBeforeApplyingTheClip() throws {
        let paint = try tile(solid: true)
        for recorded in [false, true] {
            let pixels = try render(recorded: recorded) { context in
                context.fill(Path(viewport), with: blue)
                context.clipToLayer(options: .inverse) { mask in
                    let rectangle = CGRect(x: 4, y: 9, width: 14, height: 14)
                    mask.fill(Path(rectangle), with: .color(.white))
                }
                context.addFilter(.brightness(0.1))
                context.addFilter(.contrast(0.5))
                context.fill(triangle, with: paint)
            }
            check(pixels, 11, 24, [98, 40, 180, 255])
            check(pixels, 10, 11, [0, 0, 255, 255])
        }
    }

    func testTiledPaintKeepsTheMaskOutsideTheBlurAndMatrix() throws {
        let paint = try tile(solid: true)
        let mask = Path(CGRect(x: 4, y: 9, width: 14, height: 14))
        for recorded in [false, true] {
            let pixels = try render(recorded: recorded) { context in
                context.fill(Path(viewport), with: blue)
                context.drawLayer { layer in
                    layer.drawLayer { child in
                        child.clipToLayer { $0.fill(mask, with: .color(.white)) }
                        child.addFilter(.blur(radius: 1))
                        child.addFilter(.brightness(0.1))
                        child.addFilter(.contrast(0.5))
                        child.fill(Path(ellipseIn: box), with: paint)
                    }
                }
            }
            check(pixels, 7, 11, [135, 56, 152, 255])
            check(pixels, 9, 17, [217, 89, 89, 255])
            check(pixels, 10, 8, [0, 0, 255, 255])
        }
    }

    func testImageLayerCopyIncludesTransparentPixelsInsideTheMask() throws {
        let source = try image(solid: true)
        for recorded in [false, true] {
            let pixels = try render(recorded: recorded) { context in
                context.fill(Path(viewport), with: blue)
                context.clip(to: ellipse)
                context.blendMode = .copy
                context.drawLayer { $0.draw(source, in: box) }
            }
            check(pixels, 16, 26, [0, 0, 6, 6])
            check(pixels, 10, 8, [205, 0, 50, 255])
            check(pixels, 9, 17, [255, 0, 0, 255])
            check(pixels, 0, 0, [0, 0, 255, 255])
        }
    }

    private final class RendererProfile: ViewGraphFeature {
        func modifyViewInputs(inputs: inout _ViewInputs, graph: ViewGraph) {
            inputs[UsingGraphicsRenderer.self] = true
        }
    }

    @MainActor
    func testCanvasRetainsTheClippedPathBlend() async throws {
        let paint = try tile(solid: true)
        let path = triangle
        let background = blue
        let clip = ellipse
        let size = viewport.size
        let canvas = Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: background)
            context.clip(to: clip)
            context.blendMode = .multiply
            context.fill(path, with: paint)
        }
        let renderer = TestViewRendererHost()
        let host = ViewGraph(rootViewType: type(of: canvas), content: canvas,
                             rendererHost: renderer, features: [RendererProfile()])
        host.setSize(size)
        host.instantiateIfNeeded()
        try host.data.withCurrent {
            host.data.rootSubgraph.update()
            let list = try XCTUnwrap(host.rootDisplayList).value
            let pixels = try render(recorded: false) { context in
                DisplayList.GraphicsRenderer().render(list: list, at: .zero, in: context)
            }
            check(pixels, 10, 8, [0, 0, 50, 255])
            check(pixels, 9, 17, [0, 0, 115, 255])
            check(pixels, 10, 7, [0, 0, 226, 255])
        }
        withExtendedLifetime((host, renderer)) {}
    }

    func testHardClipDoesNotEraseTheHollowPartOfACopiedStroke() throws {
        let paint = try tile(solid: true)
        let clip = Path(CGRect(x: 4, y: 9, width: 14, height: 14))
        for recorded in [false, true] {
            let pixels = try render(recorded: recorded) { context in
                context.fill(Path(viewport), with: blue)
                context.clip(to: clip, style: FillStyle(antialiased: false))
                context.blendMode = .copy
                context.stroke(Path(border), with: paint, lineWidth: 4)
            }
            check(pixels, 10, 9, [0, 0, 255, 255])
            check(pixels, 11, 9, [255, 0, 0, 255])
            check(pixels, 16, 9, [0, 0, 255, 255])
            check(pixels, 14, 15, [255, 0, 0, 255])
            check(pixels, 15, 15, [0, 0, 255, 255])
        }
    }

    func testTiledStrokeKeepsItsPrimitiveCoverage() throws {
        let paint = try tile(solid: true)
        for recorded in [false, true] {
            for disableMSAA in [false, true] {
                let pixels = try render(recorded: recorded, disableMSAA: disableMSAA) { context in
                    context.addFilter(.brightness(0.1))
                    context.stroke(Path(border), with: paint, lineWidth: 4)
                }
                check(pixels, 11, 5, [237, 21, 21, 215])
                check(pixels, 13, 14, [255, 25, 25, 255])
                check(pixels, 17, 14, [0, 0, 0, 0])
            }
        }
    }

    func testSolidColorFunctionPreservesEdgeAlphaAndExtendedComponents() throws {
        for recorded in [false, true] {
            let pixels = try render(recorded: recorded) { context in
                context.addFilter(.brightness(0.1))
                context.stroke(Path(border), with: red, lineWidth: 4)
            }
            check(pixels, 11, 5, [237, 22, 22, 215])
            check(pixels, 17, 14, [0, 0, 0, 0])
            let ring = try render(recorded: recorded) { context in
                context.addFilter(.brightness(0.1))
                let oval = CGRect(x: 5, y: 7, width: 12, height: 14)
                context.stroke(Path(ellipseIn: oval), with: red, lineWidth: 3)
            }
            check(ring, 11, 5, [108, 10, 10, 99])
            check(ring, 11, 14, [0, 0, 0, 0])
        }
    }

    func testParentFiltersSeeExtendedColorBeforeTheFinalStore() throws {
        for recorded in [false, true] {
            for shape in [Path(ellipseIn: box), triangle] {
                for halve in [false, true] {
                    let pixels = try render(recorded: recorded) { context in
                        if halve {
                            context.addFilter(.colorMultiply(Color(.sRGB, red: 0.5, green: 1, blue: 1)))
                        } else {
                            context.addFilter(.brightness(-0.2))
                        }
                        context.drawLayer { group in
                            group.addFilter(.brightness(0.1))
                            group.drawLayer { $0.fill(shape, with: red) }
                        }
                    }
                    check(pixels, 14, 14, halve ? [140, 25, 25, 255] : [229, 0, 0, 255])
                }
            }
        }
    }
}
