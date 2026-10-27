import XCTest
import VVD
@testable import VUI

final class GraphicsContextBitmapVisibilityTests: XCTestCase {
    private func context(_ buffer: any CommandBuffer, scale: CGFloat = 1,
                         offset: CGPoint = .zero, msaa: Bool = true) throws -> GraphicsContext {
        var environment = EnvironmentValues()
        environment.disableMSAA = !msaa
        return try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: environment,
            viewport: CGRect(x: 0, y: 0, width: 32 * scale, height: 32 * scale), contentOffset: offset,
            contentScaleFactor: scale, resolution: CGSize(width: 32 * scale, height: 32 * scale), commandBuffer: buffer))
    }

    private func texture(_ queue: any CommandQueue) throws -> any Texture {
        let pixels = (0..<64).flatMap { i -> [UInt8] in
            let coverage = UInt8((i * 37) % 256)
            return [coverage, coverage, coverage, 255]
        }
        return try XCTUnwrap(VVD.Image(width: 8, height: 8, pixelFormat: .rgba8,
            data: Data(pixels)).makeTexture(commandQueue: queue))
    }

    private func batches(_ paths: [Path], texture: any Texture) -> [ResolvedTextSource.Drawing.Batch] {
        paths.map { path in
            let rect = path.boundingBoxOfPath
            typealias Vertex = ResolvedTextSource.Drawing.Vertex
            let a = Vertex(position: CGPoint(x: rect.minX, y: rect.minY), texcoord: (-0.125, -0.125))
            let b = Vertex(position: CGPoint(x: rect.maxX, y: rect.minY), texcoord: (1.125, -0.125))
            let c = Vertex(position: CGPoint(x: rect.minX, y: rect.maxY), texcoord: (-0.125, 1.125))
            let d = Vertex(position: CGPoint(x: rect.maxX, y: rect.maxY), texcoord: (1.125, 1.125))
            return .init(texture: texture, vertices: [a, b, c, c, b, d],
                colorGlyphs: false, foregroundColor: nil, runIndex: 0)
        }
    }

    func testOffscreenBitmapQuadsSkipPassesButRetainRecordingAndFrameBounds() throws {
        guard let device = makeGraphicsDeviceContext() else { throw XCTSkip("Graphics device unavailable") }
        let queue = try XCTUnwrap(device.renderQueue())
        let atlas = try texture(queue)
        for opacity in [1.0, 0.5] {
            let buffer = RenderPassCountingCommandBuffer(try XCTUnwrap(queue.makeCommandBuffer()))
            var context = try context(buffer)
            context.clipBoundingRect = .infinite
            let drawing = GraphicsContext.TextDrawing(
                contents: .glyphs(batches([Path(CGRect(x: -25, y: 2, width: 5, height: 8))], texture: atlas)),
                origin: .zero, scale: 1, frame: CGRect(x: 80, y: 0, width: 10, height: 12),
                snapOrigin: true, snappingOrigin: nil, clipBounds: false)
            let shading = GraphicsContext.Shading.color(.red.opacity(opacity))
            context.draw(drawing, shading: shading)
            XCTAssertEqual(buffer.descriptors.count, 0)
            XCTAssertEqual(context.contentBoundingRect, drawing.frame)
            let recording = context.recordingContext(size: CGSize(width: 128, height: 32))
            recording.draw(drawing, shading: shading)
            let recorded = try XCTUnwrap(recording.recording)
            XCTAssertEqual(recorded.items.count, 1)
            recorded.draw(in: context)
            XCTAssertEqual(buffer.descriptors.count, 0)
            let moved = recorded.moveContents()
            moved.draw(in: context)
            XCTAssertEqual(buffer.descriptors.count, 0)
            var visible = context
            visible.translateBy(x: -48, y: 0)
            moved.draw(in: visible)
            XCTAssertEqual(buffer.descriptors.count, opacity == 1 ? 1 : 2)
        }
    }

    func testBitmapVisibilityRequiresKnownFinitePaintAndDestination() throws {
        guard let device = makeGraphicsDeviceContext() else { throw XCTSkip("Graphics device unavailable") }
        let queue = try XCTUnwrap(device.renderQueue())
        let atlas = try texture(queue)
        let drawing = GraphicsContext.TextDrawing(
            contents: .glyphs(batches([Path(CGRect(x: 3, y: 5, width: 8, height: 8))], texture: atlas)),
            origin: .zero, scale: 1, frame: CGRect(x: 0, y: 0, width: 32, height: 32),
            snapOrigin: false, snappingOrigin: nil, clipBounds: false)
        for scene in 0..<7 {
            let buffer = RenderPassCountingCommandBuffer(try XCTUnwrap(queue.makeCommandBuffer()))
            var context = try context(buffer)
            context.clip(to: Path(CGRect(x: 20, y: 4, width: 8, height: 24)))
            var shading = GraphicsContext.Shading.color(.sRGBLinear, red: 1, green: 0, blue: 0)
            switch scene {
            case 1:
                shading = .linearGradient(Gradient(colors: [.red, .blue]),
                    startPoint: .zero, endPoint: CGPoint(x: 32, y: 16))
            case 2:
                shading = .color(.sRGBLinear, red: .nan, green: 0, blue: 0)
            case 3:
                shading = .color(.sRGBLinear, red: 2, green: 0, blue: 0)
            case 4:
                context.opacity = .infinity
            case 5:
                context.blendMode = .destinationIn
            case 6:
                context.addFilter(.shadow(color: .black, radius: 2, x: 20, y: 0))
            default:
                break
            }
            let before = buffer.descriptors.count
            context.draw(drawing, shading: shading)
            if scene == 0 { XCTAssertEqual(buffer.descriptors.count, before) }
            else { XCTAssertGreaterThan(buffer.descriptors.count, before, "scene \(scene)") }
        }
    }

    // Preserve the original transform, upload, sampling and source/composition
    // path independently of the candidate's prepared-geometry entry point.
    private func drawUnculled(_ drawing: GraphicsContext.TextDrawing,
                              shading: GraphicsContext.Shading, in context: GraphicsContext) throws {
        guard case let .glyphs(batches) = drawing.contents else { XCTFail(); return }
        var rect = drawing.frame
        var scissor: ScissorRect?
        let pixelTransform = context.transform
            .concatenating(CGAffineTransform(translationX: context.contentOffset.x, y: context.contentOffset.y))
            .concatenating(CGAffineTransform(scaleX: context.contentScaleFactor, y: context.contentScaleFactor))
        if drawing.snapOrigin {
            let anchor = drawing.snappingOrigin ?? (rect.origin + drawing.origin)
            let relative = rect.origin + drawing.origin - anchor
            var pixel = anchor.applying(pixelTransform)
            pixel.x.round()
            pixel.y.round()
            rect.origin = pixel.applying(pixelTransform.inverted()) + relative - drawing.origin
        }
        if drawing.clipBounds {
            let pixels = rect.applying(pixelTransform).intersection(context.viewport)
            guard !pixels.isNull, !pixels.isEmpty else { return }
            let x = Int(floor(pixels.minX)), y = Int(floor(pixels.minY))
            scissor = ScissorRect(x: x, y: y,
                width: Int(ceil(pixels.maxX)) - x, height: Int(ceil(pixels.maxY)) - y)
        }
        let transform = CGAffineTransform(translationX: rect.minX + drawing.origin.x,
            y: rect.minY + drawing.origin.y).scaledBy(x: drawing.scale, y: drawing.scale)
        var source = context
        var fill = shading
        var glyphColor: VUI.Color.Resolved?
        if context.storage.state.pointee.style == nil,
           context.storage.state.pointee.maskTexture == nil, context.storage.state.pointee.clipScissorRect == nil,
           context.blendMode == .normal, context.opacity.isFinite, (0...1).contains(context.opacity),
           case let .color(color) = context.resolvedDrawingShading(shading, bounds: rect).properties.first {
            var resolved = color.resolve(in: context.environment)
            if resolved.opacity.isFinite, (0...1).contains(resolved.opacity) {
                resolved.opacity *= Float(context.opacity)
                glyphColor = resolved
                fill = .color(Color(resolved))
                if context.opacity != 1 { source.opacity = 1 }
            }
        }
        func encode(_ pass: RenderCommandPass, color: BackendColor, blend: BlendState?) {
            let mapping = transform.concatenating(source.transform).concatenating(source.viewTransform)
            for batch in batches {
                let vertices = batch.vertices.map {
                    _Vertex(position: Vector2($0.position).applying(mapping).float2,
                        texcoord: $0.texcoord, color: color.float4)
                }
                source.encodeDrawCommand(renderPass: pass, shader: .rcImage, stencil: .ignore,
                    vertices: vertices, texture: batch.texture, blendState: blend ?? .alphaBlend)
            }
        }
        if let glyphColor, glyphColor.opacity == 1 {
            let pass = try XCTUnwrap(source.beginRenderPassBackdropTarget())
            if let scissor { pass.encoder.setScissorRect(source.clippedSourceScissor(scissor)) }
            encode(pass, color: Color(glyphColor).backendColor(in: context.environment), blend: nil)
            pass.end()
        } else {
            let pass = try XCTUnwrap(source.beginRenderPass(enableStencil: false))
            if let scissor { pass.encoder.setScissorRect(source.clippedSourceScissor(scissor)) }
            let coverage: BlendState? = glyphColor == nil ? nil : BlendState(
                sourceBlendFactor: .one, destinationBlendFactor: .one, blendOperation: .max, writeMask: .alpha)
            encode(pass, color: .white, blend: coverage)
            let fillBlend = glyphColor == nil ? BlendState.multiply : BlendState(
                sourceRGBBlendFactor: .destinationAlpha, sourceAlphaBlendFactor: .destinationAlpha)
            source.encodeShadingBoxCommand(renderPass: pass, shading: fill,
                stencil: .ignore, blendState: fillBlend, bounds: rect)
            pass.end()
            source.drawSource(
                coverage: .glyphs(batches,
                                  source.textVertices(batches: batches,
                                                      transform: transform,
                                                      color: .white),
                                  scissor))
        }
        context.recordContentBounds(rect)
    }

    private func checkPixels(scenes: Range<Int>) throws {
        guard let device = makeGraphicsDeviceContext() else { throw XCTSkip("Graphics device unavailable") }
        let queue = try XCTUnwrap(device.renderQueue())
        let atlas = try texture(queue)
        func render(scene: Int, scale: CGFloat, msaa: Bool, opacity: Double, mode: Int) throws -> ([UInt8], CGRect) {
            let buffer = try XCTUnwrap(queue.makeCommandBuffer())
            var context = try context(buffer, scale: scale,
                offset: scene == 4 ? CGPoint(x: 5.25, y: -3.5) : .zero, msaa: msaa)
            context.clear(with: BackendColor(r: 0.15, g: 0.4, b: 0.7, a: 0.65))
            var paths = [Path(ellipseIn: CGRect(x: 3.25, y: 4.5, width: 9.5, height: 15.25)),
                         Path(CGRect(x: 7.5, y: 8.25, width: 9.75, height: 7.5)),
                         Path(CGRect(x: 80, y: 0, width: 8, height: 8))]
            var frame = CGRect(x: 0.25, y: 0.5, width: 24, height: 24)
            var origin = CGPoint.zero
            var glyphScale: CGFloat = 1
            var snappingOrigin: CGPoint?
            switch scene {
            case 0:
                paths = [Path(CGRect(x: 80, y: 0, width: 8, height: 8))]
            case 1:
                frame.origin.x = 80
                paths = [Path(ellipseIn: CGRect(x: -76, y: 4, width: 12, height: 16))]
            case 2:
                frame.origin.x = -0.49
                paths = [Path(CGRect(x: 0, y: 4, width: 0.75, height: 8))]
            case 3:
                context.concatenate(CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 32, ty: 0))
            case 4:
                context.concatenate(CGAffineTransform(a: 1, b: 0.25, c: -0.4, d: 1, tx: 0.375, ty: 2.25))
                origin = CGPoint(x: -0.375, y: 0.25)
                snappingOrigin = CGPoint(x: 2.4, y: 3.6)
            case 5:
                context.concatenate(CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: 30, ty: 0))
                glyphScale = 1.25
            case 6:
                frame = CGRect(x: 8.25, y: 6.5, width: 8.5, height: 12.25)
                origin = CGPoint(x: -10, y: -4)
            case 7:
                context.viewTransform = context.viewTransform.concatenating(
                    CGAffineTransform(a: 0.8, b: 0.125, c: -0.25, d: 0.75, tx: 0.1, ty: -0.2))
            case 8:
                context.clip(to: Path(CGRect(x: 20, y: 4, width: 8, height: 24)))
            case 9:
                context.clip(to: Path(ellipseIn: CGRect(x: 2, y: 2, width: 18, height: 26)))
                context.rotate(by: .degrees(20))
            case 10, 14:
                context.clip(to: Path(CGRect(x: 8, y: 4, width: 12, height: 24)))
                paths = [Path(CGRect(x: 24, y: 8, width: 5, height: 14))]
                if scene == 10 { context.addFilter(.shadow(color: .black, radius: 2, x: -16, y: 0)) }
                else { context.addFilter(.blur(radius: 5)) }
            case 11:
                var matrix = ColorMatrix.identity
                matrix.a5 = 0.25
                context.addFilter(.colorMatrix(matrix))
                paths = [Path(CGRect(x: 80, y: 0, width: 8, height: 8))]
            case 12, 13:
                context.blendMode = scene == 12 ? .copy : .destinationIn
                paths = [Path(CGRect(x: 80, y: 0, width: 8, height: 8))]
            case 16:
                paths = [paths[0], paths[0], paths[2]]
            case 17:
                paths = [Path(CGRect(x: 33.1, y: 0, width: 8, height: 8))]
            case 18:
                context.clipBoundingRect = CGRect(x: 24, y: 24, width: 4, height: 4)
            case 19:
                context.clip(to: Path(CGRect(x: 20, y: 4, width: 8, height: 24)))
                paths = [Path(CGRect(x: 3, y: 5, width: 8, height: 8))]
            default:
                context.opacity = 0.5
            }
            let drawing = GraphicsContext.TextDrawing(contents: .glyphs(batches(paths, texture: atlas)), origin: origin,
                scale: glyphScale, frame: frame, snapOrigin: scene % 2 == 0,
                snappingOrigin: snappingOrigin, clipBounds: scene == 6)
            let shading: GraphicsContext.Shading = scene == 17
                ? .linearGradient(Gradient(colors: [.red.opacity(opacity), .blue]),
                    startPoint: .zero, endPoint: CGPoint(x: 32, y: 16))
                : .color(.sRGBLinear, red: 1, green: 0, blue: 0, opacity: opacity)
            switch mode {
            case 0:
                try drawUnculled(drawing, shading: shading, in: context)
            case 1:
                context.draw(drawing, shading: shading)
            default:
                let recording = context.recordingContext(size: CGSize(width: 128, height: 128))
                recording.draw(drawing, shading: shading)
                XCTAssertEqual(recording.recording?.items.count, 1)
                recording.recording!.moveContents().draw(in: context)
            }
            let completed = expectation(description: "GPU completed")
            buffer.addCompletedHandler { _ in completed.fulfill() }
            XCTAssertNoThrow(try buffer.commit())
            wait(for: [completed], timeout: 10)
            let pixels = try readGraphicsRGBA8(context.backdrop, device: device)
            return (pixels, context.contentBoundingRect)
        }
        for scene in scenes {
            for scale: CGFloat in [1, 2] {
                for msaa in [false, true] {
                    for opacity in [1.0, 0.37] {
                        let reference = try render(scene: scene, scale: scale, msaa: msaa, opacity: opacity, mode: 0)
                        for mode in [1, 2] {
                            let actual = try render(scene: scene, scale: scale, msaa: msaa, opacity: opacity, mode: mode)
                            let differences = zip(reference.0, actual.0).filter { $0 != $1 }.count
                            XCTAssertEqual(differences, 0,
                                "scene \(scene), scale \(scale), MSAA \(msaa), opacity \(opacity), mode \(mode)")
                            XCTAssertEqual(actual.1, reference.1)
                        }
                    }
                }
            }
        }
    }

    func testBitmapVisibilityMatchesUnculledPixelsAfterPlacementAndTransforms() throws {
        try checkPixels(scenes: 0..<8)
    }

    func testBitmapVisibilityPreservesMasksFiltersAndDestinationBlends() throws {
        try checkPixels(scenes: 8..<20)
    }
}
