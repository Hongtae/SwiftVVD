import Foundation
import VVD
import XCTest
@testable import VUI

final class GraphicsContextDrawingScopeTests: XCTestCase {
    private let red = Color(.sRGB, red: 1, green: 0, blue: 0)
    private let green = Color(.sRGB, red: 0, green: 1, blue: 0)
    private let blue = Color(.sRGB, red: 0, green: 0, blue: 1)

    private func pixels(on device: GraphicsDeviceContext, queue: CommandQueue? = nil,
                        size: CGSize, recorded: Bool = false,
                        draw: (inout GraphicsContext) throws -> Void) throws -> [UInt8] {
        let queue = try XCTUnwrap(queue ?? device.renderQueue())
        let commands = try XCTUnwrap(queue.makeCommandBuffer())
        let root = try XCTUnwrap(GraphicsContext(
            sceneResources: SceneResources(), environment: EnvironmentValues(),
            viewport: CGRect(origin: .zero, size: size), contentOffset: .zero,
            contentScaleFactor: 1, resolution: size, commandBuffer: commands))
        root.clear(with: .clear)
        var context = recorded ? root.recordingContext(size: size) : root
        try draw(&context)
        if recorded {
            try XCTUnwrap(context.recording).moveContents().draw(in: root)
        }
        let texture = root.backdrop
        let completed = expectation(description: "Drawing completed")
        commands.addCompletedHandler { _ in completed.fulfill() }
        try commands.commit()
        wait(for: [completed], timeout: 10)
        return try readGraphicsRGBA8(GraphicsDeviceFeatureMask.unwrappedTexture(texture), device: device)
    }

    private func checkPixels(_ bytes: [UInt8], width: Int, tolerance: Int = 0,
                             file: StaticString = #filePath, line: UInt = #line,
                             expected: (Int, Int) -> [UInt8]) {
        XCTAssertFalse(bytes.isEmpty, file: file, line: line)
        for i in 0..<(bytes.count / 4) {
            let x = i % width
            let y = i / width
            let actual = Array(bytes[(4 * i)..<(4 * i + 4)])
            let wanted = expected(x, y)
            if zip(actual, wanted).contains(where: { abs(Int($0) - Int($1)) > tolerance }) {
                XCTFail("Pixel (\(x), \(y)) was \(actual), expected \(wanted)", file: file, line: line)
                return
            }
        }
    }

    @MainActor
    private func displayList<Content>(_ renderer: ImageRenderer<Content>, size: CGSize) throws -> DisplayList {
        let graph = renderer.viewGraph
        graph.setSize(size)
        graph.instantiateIfNeeded()
        return try graph.data.withCurrent {
            graph.data.rootSubgraph.update()
            return try XCTUnwrap(graph.rootDisplayList).value
        }
    }

    @MainActor
    func testCanvasGeneratedImageRendererUpdateAndContextReplacement() async throws {
        try await withGraphicsTestDeviceContext { device in
            let previous = appContext
            defer { appContext = previous }
            let size = CGSize(width: 8, height: 4)
            let left = CGRect(x: 0, y: 0, width: 4, height: 4)
            let right = left.offsetBy(dx: 4, dy: 0)
            let image = VUI.Image(size: left.size) { $0.fill(Path(left), with: .color(.white)) }
            var canvas = Canvas { context, _ in
                context.fill(Path(right), with: .color(self.red))
                context.draw(image, in: left)
            }
            let renderer = ImageRenderer(content: canvas)
            func render(_ list: DisplayList) throws -> [UInt8] {
                try pixels(on: device, size: size) { context in
                    DisplayList.GraphicsRenderer().render(list: list, at: .zero, in: context)
                }
            }
            // A recording host can evaluate before graphics resources are available.
            appContext = StyleTestAppContext()
            let withoutDevice = try render(displayList(ImageRenderer(content: canvas), size: size))
            checkPixels(withoutDevice, width: 8) { x, _ in x < 4 ? [0, 0, 0, 0] : [255, 0, 0, 255] }
            appContext = StyleTestAppContext(graphicsDeviceContext: device)
            let first = try render(displayList(renderer, size: size))
            checkPixels(first, width: 8) { x, _ in x < 4 ? [255, 255, 255, 255] : [255, 0, 0, 255] }

            var imageCalls = 0
            let symbolImage = VUI.Image(size: left.size) { context in
                imageCalls += 1
                context.fill(Path(left), with: .color(self.blue))
            }
            let symbols = Canvas { context, _ in
                guard let symbol = context.resolveSymbol(id: 7) else { return XCTFail("Missing image symbol") }
                XCTAssertEqual(symbol.size, left.size)
                XCTAssertEqual(imageCalls, 1)
                context.draw(symbol, in: right)
            } symbols: {
                symbolImage.tag(7)
            }
            let symbolPixels = try render(displayList(ImageRenderer(content: symbols), size: size))
            checkPixels(symbolPixels, width: 8) { x, _ in x < 4 ? [0, 0, 0, 0] : [0, 0, 255, 255] }

            var childList: DisplayList?
            canvas.renderer = { context, _ in
                context.fill(Path(left), with: .color(self.green))
                let parent = context
                let child = Canvas { child, _ in
                    child.fill(Path(left), with: .color(self.blue))
                    child = parent
                    child.fill(Path(right), with: .color(.white))
                }
                do {
                    childList = try self.displayList(ImageRenderer(content: child), size: size)
                } catch {
                    XCTFail("Child Canvas failed to record: \(error)")
                }
            }
            renderer.content = canvas
            let parent = try render(displayList(renderer, size: size))
            let child = try render(XCTUnwrap(childList))
            checkPixels(parent, width: 8) { x, _ in x < 4 ? [0, 255, 0, 255] : [255, 255, 255, 255] }
            checkPixels(child, width: 8) { x, _ in x < 4 ? [0, 0, 255, 255] : [0, 0, 0, 0] }
        }
    }

    @MainActor
    func testTextBackdropUsesGlyphCoverageAndGroupBlend() async throws {
        try await withGraphicsTestDeviceContext { device in
            let previous = appContext
            defer { appContext = previous }
            appContext = StyleTestAppContext(graphicsDeviceContext: device)
            let rect = CGRect(x: 0, y: 0, width: 40, height: 32)
            let text = Text(verbatim: "M").font(.system(size: 20))
            func background(_ c: GraphicsContext) {
                c.fill(Path(rect), with: .color(red))
                c.fill(Path(CGRect(x: 8, y: 0, width: 32, height: 32)), with: .color(green))
            }
            for opacity in [1.0, 0.5] {
                let reference = try pixels(on: device, size: rect.size) { c in
                    background(c)
                    c.opacity = opacity
                    c.blendMode = .difference
                    c.clipToLayer { mask in
                        var t = mask.resolve(text)
                        t.shading = .color(.white)
                        mask.draw(t, in: rect)
                    }
                    c.fill(Path(rect), with: .backdrop)
                }
                for range in [0..<8, 8..<40] {
                    XCTAssertTrue((0..<32).contains { y in range.contains { x in
                        let i = 4 * (40 * y + x)
                        return max(reference[i], reference[i + 1]) < 200 && reference[i + 3] == 255
                    } })
                }
                for variant in 0..<3 {
                    func draw(_ c: inout GraphicsContext) {
                        background(c)
                        c.opacity = opacity
                        c.blendMode = .difference
                        var t = c.resolve(text)
                        switch variant {
                        case 0: t.shading = .backdrop
                        case 1: t.shading = c.resolve(.backdrop)
                        default: t.shading = .palette([.backdrop, .color(.white)])
                        }
                        c.draw(t, in: rect)
                    }
                    for recorded in [false, true] {
                        let bytes = try pixels(on: device, size: rect.size, recorded: recorded, draw: draw)
                        XCTAssertEqual(zip(bytes, reference).map { abs(Int($0) - Int($1)) }.max(), 0)
                    }
                    let canvas = Canvas { c, _ in draw(&c) }
                    let list = try displayList(ImageRenderer(content: canvas), size: rect.size)
                    let bytes = try pixels(on: device, size: rect.size) { c in
                        DisplayList.GraphicsRenderer().render(list: list, at: .zero, in: c)
                    }
                    XCTAssertEqual(zip(bytes, reference).map { abs(Int($0) - Int($1)) }.max(), 0)
                }
            }
            let outline = Path(CGRect(x: 0, y: 2, width: 14, height: 4))
            let glyph = GraphicsContext.TextDrawing(contents: .vectorGlyphs([outline]),
                origin: .zero, scale: 1, frame: rect, snapOrigin: false, snappingOrigin: nil, clipBounds: false)
            for recorded in [false, true] {
                let ink = try pixels(on: device, size: rect.size, recorded: recorded) { c in
                    background(c)
                    c.clip(to: Path(CGRect(x: 5, y: 0, width: 30, height: 32)))
                    c.translateBy(x: 2, y: 1)
                    c.blendMode = .difference
                    c.draw(glyph, shading: .backdrop)
                }
                checkPixels(ink, width: 40) { x, y in
                    if (5..<16).contains(x), (3..<7).contains(y) { return [0, 0, 0, 255] }
                    return x < 8 ? [255, 0, 0, 255] : [0, 255, 0, 255]
                }
            }
            var fixed = AttributedString("M")
            fixed.foregroundColor = blue
            let mixed = Text(fixed + AttributedString("i")).font(.system(size: 17))
            for recorded in [false, true] {
                for (value, hasFixedInk) in [(text, false), (mixed, true)] {
                    let bytes = try pixels(on: device, size: rect.size, recorded: recorded) { c in
                        background(c)
                        var t = c.resolve(value)
                        t.shading = .backdrop
                        c.blendMode = .copy
                        c.draw(t, in: rect)
                    }
                    XCTAssertEqual(bytes.max(), hasFixedInk ? 255 : 0)
                    checkPixels(bytes, width: 40) { x, y in
                        let alpha = bytes[4 * (40 * y + x) + 3]
                        return [0, 0, alpha, alpha]
                    }
                }
            }
        }
    }

    @MainActor
    func testFractionalColorFillsRetainItemBlendAtAntialiasedEdges() async throws {
        try await withGraphicsTestDeviceContext { device in
            let domain = CGRect(x: 0, y: 0, width: 32, height: 32)
            let r = CGRect(x: 3.25, y: 4.5, width: 21.5, height: 19.25)
            let compound = Path { path in
                path.addRect(r)
                path.addRect(r.offsetBy(dx: 6, dy: 4))
            }
            let rounded = Path(roundedRect: r, cornerRadius: 3.5)
            let cases: [(Path, GraphicsContext.BlendMode, Double, Int, Int, [UInt8])] = [
                (compound, .sourceOut, 0.37, 24, 8, [9, 21, 38, 54]),
                (compound, .sourceIn, 0.37, 24, 8, [12, 26, 45, 64]),
                (compound, .destinationAtop, 0.37, 24, 8, [13, 31, 54, 77]),
                (rounded, .colorDodge, 0.37, 6, 23, [29, 77, 163, 179]),
                (compound, .sourceOut, 0, 24, 8, [6, 16, 29, 41]),
                (rounded, .destinationIn, 0, 6, 23, [6, 15, 27, 39])
            ]
            for (path, blend, alpha, x, y, expected) in cases {
                func draw(_ c: inout GraphicsContext) {
                    c.fill(Path(domain), with: .color(Color(.sRGB, red: 0.15, green: 0.4, blue: 0.7, opacity: 0.65)),
                           style: FillStyle(antialiased: false))
                    c.opacity = 0.5
                    c.blendMode = blend
                    c.fill(path, with: .color(Color(.sRGB, red: 0.25, green: 0.4, blue: 0.7, opacity: alpha)),
                           style: FillStyle(eoFill: path == compound))
                }
                let direct = try pixels(on: device, size: domain.size, draw: draw)
                let replay = try pixels(on: device, size: domain.size, recorded: true, draw: draw)
                XCTAssertEqual(zip(direct, replay).map { abs(Int($0) - Int($1)) }.max(), 0)
                let offset = 4 * (32 * y + x)
                let delta = zip(direct[offset..<offset + 4], expected).map { abs(Int($0) - Int($1)) }
                XCTAssertLessThanOrEqual(try XCTUnwrap(delta.max()), 1)
            }
        }
    }

    @MainActor
    func testResolvedImageBackdropCompositesThroughImageAlpha() async throws {
        try await withGraphicsTestDeviceContext { device in
            let size = CGSize(width: 8, height: 4)
            let image = VUI.Image(size: CGSize(width: 4, height: 2)) { context in
                context.fill(Path(CGRect(x: 0, y: 0, width: 2, height: 2)), with: .color(.white))
                context.fill(Path(CGRect(x: 2, y: 0, width: 1, height: 2)), with: .color(.white.opacity(0.5)))
            }
            for recorded in [false, true] {
                for mode in [GraphicsContext.BlendMode.normal, .copy, .difference] {
                    for opacity in [1.0, 0.5] {
                        let result = try pixels(on: device, size: size, recorded: recorded) { ctx in
                            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(red))
                            var resolved = ctx.resolve(image)
                            resolved.shading = .backdrop
                            ctx.blendMode = mode
                            ctx.opacity = opacity
                            ctx.draw(resolved, in: CGRect(x: 2, y: 1, width: 4, height: 2),
                                     style: FillStyle(antialiased: false))
                        }
                        checkPixels(result, width: 8, tolerance: 1) { x, y in
                            let coverage = (1...2).contains(y) ? (x == 4 ? 0.5 : (2...3).contains(x) ? 1.0 : 0) : 0
                            let alpha = mode == .copy ? 1 - coverage * (1 - opacity) : 1
                            let r = mode == .difference ? 1 - coverage * opacity : alpha
                            return [UInt8((255 * r).rounded()), 0, 0, UInt8((255 * alpha).rounded())]
                        }
                    }
                }
            }
        }
    }

    @MainActor
    func testVectorImageViewportAndGroupOpacity() async throws {
        try await withGraphicsTestDeviceContext { device in
            let svg = try SVG(source: """
                <svg viewBox="0 0 16 16" opacity="0.5">
                  <g opacity="0.5">
                    <rect x="-4" y="-4" width="12" height="24" fill="red"/>
                    <rect x="6" y="2" width="12" height="12" stroke-width="4"
                          stroke="red" fill="red" opacity="0.5"/>
                  </g>
                </svg>
                """)
            XCTAssertEqual(svg.layers.map(\.opacity), [0.25, 0.125])
            let image = VUI.Image(svg: svg).resizable()
            let rect = CGRect(x: 8, y: 8, width: 16, height: 16)
            for recorded in [false, true] {
                let result = try pixels(on: device, size: CGSize(width: 32, height: 32), recorded: recorded) {
                    $0.draw(image, in: rect)
                }
                checkPixels(result, width: 32, tolerance: 1) { x, y in
                    guard (8..<24).contains(x), (8..<24).contains(y) else { return [0, 0, 0, 0] }
                    let alpha: UInt8 = x < 16 ? 64 : 32
                    return [alpha, 0, 0, alpha]
                }
            }
        }
    }

    @MainActor
    func testResolvedVectorBackdropUsesViewportAsMask() async throws {
        try await withGraphicsTestDeviceContext { device in
            let svg = try SVG(source: """
                <svg viewBox="0 0 4 2">
                  <rect x="-2" width="4" height="2" fill="white" opacity="0.5"/>
                </svg>
                """)
            let size = CGSize(width: 8, height: 4)
            for recorded in [false, true] {
                let result = try pixels(on: device, size: size, recorded: recorded) { ctx in
                    ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(red))
                    var image = ctx.resolve(VUI.Image(svg: svg).resizable())
                    image.shading = .backdrop
                    ctx.blendMode = .difference
                    ctx.draw(image, in: CGRect(x: 2, y: 1, width: 4, height: 2))
                }
                checkPixels(result, width: 8, tolerance: 1) { x, y in
                    let covered = (2..<4).contains(x) && (1..<3).contains(y)
                    return [covered ? 127 : 255, 0, 0, 255]
                }
            }
        }
    }

    @MainActor
    func testSVGUsesDrawingEnvironmentThroughOpacityGroups() async throws {
        try await withGraphicsTestDeviceContext { device in
            let svg = try SVG(source: """
                <svg viewBox="0 0 8 4"><g opacity="0.5">
                  <rect width="8" height="4" fill="backgroundStyle"/>
                </g></svg>
                """)
            let rect = CGRect(x: 0, y: 0, width: 8, height: 4)
            for recorded in [false, true] {
                let result = try pixels(on: device, size: rect.size, recorded: recorded) { ctx in
                    var environment = EnvironmentValues()
                    environment.backgroundStyle = AnyShapeStyle(green)
                    ctx.environment = environment
                    ctx.draw(svg, in: rect)
                }
                checkPixels(result, width: 8, tolerance: 1) { _, _ in [0, 128, 0, 128] }
            }
        }
    }

    @MainActor
    func testDegeneratePathClipHasValidEmptyCoverage() async throws {
        try await withGraphicsTestDeviceContext { device in
            let rect = CGRect(x: 0, y: 0, width: 8, height: 8)
            var path = Path()
            path.move(to: .zero)
            path.addLine(to: CGPoint(x: 8, y: 8))
            for inverse in [false, true] {
                let result = try pixels(on: device, size: rect.size) { ctx in
                    ctx.clip(to: path, style: FillStyle(antialiased: false), options: inverse ? .inverse : [])
                    ctx.fill(Path(rect), with: .color(red))
                    XCTAssertFalse(ctx.drawingBackend.renderFrame.hasInvalidResults)
                }
                checkPixels(result, width: 8) { _, _ in inverse ? [255, 0, 0, 255] : [0, 0, 0, 0] }
            }
        }
    }

    @MainActor
    func testLayerMaskAllocationFailurePreservesDestinationAndSibling() async throws {
        try await withGraphicsTestDeviceContext { device in
            let wrapper = RejectingMaskDevice(device.device, features: device.device.features)
            let queue = wrapper.wrapping(try XCTUnwrap(device.renderQueue()))
            let rect = CGRect(x: 0, y: 0, width: 32, height: 32)
            for recorded in [false, true] {
                for inverse in [false, true] {
                    for rejectChild in [false, true] {
                        let bytes = try pixels(on: device, queue: queue, size: rect.size) { root in
                            root.fill(Path(rect), with: .color(blue))
                            var clipped = root
                            var source = recorded ? root.recordingContext(size: rect.size) : clipped
                            wrapper.rejectedFormat = rejectChild ? root.colorFormat : .r8Unorm
                            wrapper.rejectNextMask = true
                            source.clipToLayer(options: inverse ? .inverse : []) { mask in
                                for origin in [6, 14] {
                                    mask.fill(Path(CGRect(x: origin, y: origin, width: 4, height: 4)),
                                              with: .color(.white))
                                }
                            }
                            if recorded { GraphicsContext.DrawingState(source).apply(to: &clipped) }
                            else { clipped = source }
                            XCTAssertFalse(wrapper.rejectNextMask)
                            XCTAssertTrue(clipped.clipBoundingRect.isNull)
                            XCTAssertTrue(root.drawingBackend.renderFrame.hasInvalidResults)
                            clipped.fill(Path(rect), with: .color(red))
                            root.fill(Path(CGRect(x: 0, y: 0, width: 1, height: 32)), with: .color(green))
                        }
                        checkPixels(bytes, width: 32) { x, _ in x == 0 ? [0, 255, 0, 255] : [0, 0, 255, 255] }
                    }
                }
            }
        }
    }

    @MainActor
    func testPreparedMaskAllocationFailureDoesNotSelectASecondRenderer() async throws {
        try await withGraphicsTestDeviceContext { device in
            let previous = appContext
            defer { appContext = previous }
            appContext = StyleTestAppContext(graphicsDeviceContext: device)
            let wrapper = RejectingMaskDevice(device.device, features: device.device.features)
            let imageQueue = try XCTUnwrap(device.renderQueue())
            let queue = wrapper.wrapping(imageQueue)
            let rect = CGRect(x: 0, y: 0, width: 32, height: 32)
            let texture = try XCTUnwrap(VVD.Image(width: 2, height: 2, pixelFormat: .rgba8,
                data: Data(repeating: 255, count: 16)).makeTexture(commandQueue: imageQueue))
            let image = VUI.Image(decorative: wrapper.wrapping(texture), scale: 1, orientation: .up)
            enum Paint: CaseIterable {
                case image, glyph, rebuiltLayer, paired
            }
            for paint in Paint.allCases {
                for inverse in [false, true] {
                    let bytes = try pixels(on: device, queue: queue, size: rect.size) { root in
                        root.fill(Path(rect), with: .color(blue))
                        var source = root
                        if paint == .rebuiltLayer || paint == .paired {
                            if paint == .paired {
                                source.clip(to: Path(ellipseIn: rect.insetBy(dx: 8, dy: 8)), options: .inverse)
                            }
                            source.clipToLayer(options: inverse ? .inverse : []) { mask in
                                if paint == .paired {
                                    mask.fill(Path(rect.insetBy(dx: 2, dy: 2)), with: .tiledImage(image))
                                } else {
                                    for x in [6, 14] {
                                        let bounds = CGRect(x: x, y: x, width: 4, height: 4)
                                        mask.fill(Path(bounds), with: .color(.white))
                                    }
                                }
                            }
                            wrapper.rejectedFormat = paint == .paired ? .r16Float : root.colorFormat
                            wrapper.rejectNextMask = true
                            let receiver = source.resolvingClips(source.recordedClipValues,
                                primitiveBounds: rect, solidFillCoverage: true)
                            XCTAssertNil(receiver, "\(paint) inverse=\(inverse)")
                            XCTAssertTrue(source.contentBoundsState.hasFailedPaint, "\(paint) inverse=\(inverse)")
                            if let receiver { receiver.fill(Path(rect), with: .color(red)) }
                        } else {
                            wrapper.rejectedFormat = .r16Float
                            wrapper.rejectNextMask = true
                            source.clipToLayer(options: inverse ? .inverse : []) { mask in
                                if paint == .glyph {
                                    var text = mask.resolve(Text(verbatim: "M").font(.system(size: 20)))
                                    text.shading = .color(.white)
                                    mask.draw(text, in: rect)
                                } else {
                                    mask.fill(Path(rect.insetBy(dx: 2, dy: 2)), with: .tiledImage(image))
                                }
                            }
                            XCTAssertTrue(source.clipBoundingRect.isNull, "\(paint) inverse=\(inverse)")
                            source.fill(Path(rect), with: .color(red))
                        }
                        XCTAssertFalse(wrapper.rejectNextMask, "\(paint) inverse=\(inverse)")
                        XCTAssertTrue(root.drawingBackend.renderFrame.hasInvalidResults, "\(paint) inverse=\(inverse)")
                        root.fill(Path(CGRect(x: 0, y: 0, width: 1, height: 32)), with: .color(green))
                    }
                    checkPixels(bytes, width: 32) { x, _ in x == 0 ? [0, 255, 0, 255] : [0, 0, 255, 255] }
                }
            }
        }
    }

    @MainActor
    func testPathMaskAllocationFailurePreservesDestinationAndSibling() async throws {
        try await withGraphicsTestDeviceContext { device in
            let wrapper = RejectingMaskDevice(device.device, features: device.device.features)
            let queue = wrapper.wrapping(try XCTUnwrap(device.renderQueue()))
            let rect = CGRect(x: 0, y: 0, width: 32, height: 32)
            for recorded in [false, true] {
                for inverse in [false, true] {
                    let result = try pixels(on: device, queue: queue, size: rect.size) { root in
                        root.fill(Path(rect), with: .color(blue))
                        var clipped = root
                        wrapper.rejectNextMask = true
                        let path = Path(ellipseIn: rect.insetBy(dx: 8, dy: 8))
                        let style = FillStyle(antialiased: false)
                        let options: GraphicsContext.ClipOptions = inverse ? .inverse : []
                        if recorded {
                            var recorder = root.recordingContext(size: rect.size)
                            recorder.clip(to: path, style: style, options: options)
                            GraphicsContext.DrawingState(recorder).apply(to: &clipped)
                        } else {
                            clipped.clip(to: path, style: style, options: options)
                        }
                        XCTAssertFalse(wrapper.rejectNextMask)
                        XCTAssertTrue(clipped.clipBoundingRect.isNull)
                        XCTAssertTrue(root.drawingBackend.renderFrame.hasInvalidResults)
                        clipped.fill(Path(rect), with: .color(red))
                        root.fill(Path(CGRect(x: 0, y: 0, width: 1, height: 32)), with: .color(green))
                    }
                    checkPixels(result, width: 32) { x, _ in x == 0 ? [0, 255, 0, 255] : [0, 0, 255, 255] }
                }
            }
        }
    }
}

private final class RejectingMaskDevice: GraphicsDeviceFeatureMask, @unchecked Sendable {
    var rejectNextMask = false
    var rejectedFormat = PixelFormat.r8Unorm

    override func makeTexture(descriptor: TextureDescriptor) -> Texture? {
        if rejectNextMask, descriptor.pixelFormat == rejectedFormat, descriptor.width == 32 {
            rejectNextMask = false
            return nil
        }
        return super.makeTexture(descriptor: descriptor)
    }
}
