import XCTest
import VVD
@testable import VUI

final class GraphicsContextVectorVisibilityTests: GraphicsDeviceTestCase {
    private func context(_ buffer: any CommandBuffer, scale: CGFloat = 1,
                         offset: CGPoint = .zero, msaa: Bool = true) throws -> GraphicsContext {
        var environment = EnvironmentValues()
        environment.disableMSAA = !msaa
        return try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: environment,
            viewport: CGRect(x: 0, y: 0, width: 32 * scale, height: 32 * scale), contentOffset: offset,
            contentScaleFactor: scale, resolution: CGSize(width: 32 * scale, height: 32 * scale), commandBuffer: buffer))
    }

    func testOffscreenVectorGeometrySkipsPassesButRetainsRecordingAndFrameBounds() throws {
        let queue = try XCTUnwrap(device.renderQueue())
        let buffer = RenderPassCountingCommandBuffer(try XCTUnwrap(queue.makeCommandBuffer()))
        var context = try context(buffer)
        context.clipBoundingRect = .infinite
        let drawing = GraphicsContext.TextDrawing(
            contents: .vectorGlyphs([Path(CGRect(x: -25, y: 2, width: 5, height: 8))]),
            origin: .zero, scale: 1, frame: CGRect(x: 80, y: 0, width: 10, height: 12),
            snapOrigin: true, snappingOrigin: nil, clipBounds: false)
        context.draw(drawing, shading: .color(.red))
        XCTAssertEqual(buffer.descriptors.count, 0)
        XCTAssertEqual(context.contentBoundingRect, drawing.frame)

        let recording = context.recordingContext(size: CGSize(width: 128, height: 32))
        recording.draw(drawing, shading: .color(.red))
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
        XCTAssertEqual(buffer.descriptors.count, 2)
    }

    func testFailedVectorCompositionDoesNotPublishGlyphBounds() throws {
        let queue = try XCTUnwrap(device.renderQueue())
        let buffer = RenderPassCountingCommandBuffer(try XCTUnwrap(queue.makeCommandBuffer()))
        let context = try context(buffer, msaa: false)
        let source = context.sourceTexture
        buffer.onDidEndRenderEncoding = { [weak buffer] _, descriptor in
            if descriptor.colorAttachments.first?.renderTarget === source {
                buffer?.rejectNextRenderEncoder = true
            }
        }
        let rect = CGRect(x: 0, y: 0, width: 16, height: 12)
        let drawing = GraphicsContext.TextDrawing(contents: .vectorGlyphs([Path(rect)]),
            origin: .zero, scale: 1, frame: rect, snapOrigin: false, snappingOrigin: nil, clipBounds: false)
        context.draw(drawing, shading: .color(.red))
        buffer.onDidEndRenderEncoding = nil
        XCTAssertEqual(buffer.encoders.count, 1)
        XCTAssertFalse(buffer.rejectNextRenderEncoder)
        XCTAssertTrue(context.contentBoundingRect.isNull)
        XCTAssertFalse(context.contentBoundsState.hasCompositableContent)
    }

    func testVectorRejectionKeepsOpaqueOrderAndTranslucentGroups() throws {
        let queue = try XCTUnwrap(device.renderQueue())
        let inside = Path(ellipseIn: CGRect(x: 4.25, y: 5.5, width: 8.5, height: 12.5))
        let outside = Path(CGRect(x: 80, y: 5, width: 5, height: 8))
        for opacity in [1.0, 0.5] {
            let buffer = RenderPassCountingCommandBuffer(try XCTUnwrap(queue.makeCommandBuffer()))
            let context = try context(buffer)
            let drawing = GraphicsContext.TextDrawing(contents: .vectorGlyphs([inside, outside, inside]),
                origin: .zero, scale: 1, frame: CGRect(x: 0, y: 0, width: 32, height: 32),
                snapOrigin: false, snappingOrigin: nil, clipBounds: false)
            context.draw(drawing, shading: .color(.red.opacity(opacity)))
            XCTAssertEqual(buffer.descriptors.count, opacity == 1 ? 4 : 2)
        }
    }

    func testGeometryRejectionUsesFiniteUploadedExtremaAndKnownCoverage() throws {
        let queue = try XCTUnwrap(device.renderQueue())
        var context = try context(try XCTUnwrap(queue.makeCommandBuffer()))
        XCTAssertTrue(context.isSourceGeometryOutsideDestination([(2, 0), (3, 0.5), (2, -0.5)]))
        XCTAssertFalse(context.isSourceGeometryOutsideDestination([(1.01, 0), (1.02, 0.5)]))
        XCTAssertFalse(context.isSourceGeometryOutsideDestination([]))
        XCTAssertFalse(context.isSourceGeometryOutsideDestination([(.infinity, 0), (2, 0)]))
        XCTAssertFalse(context.isSourceGeometryOutsideDestination([(2, .nan), (2, 0)]))
        var nonfiniteOpacity = context
        nonfiniteOpacity.opacity = .infinity
        XCTAssertFalse(nonfiniteOpacity.isSourceGeometryOutsideDestination([(2, 0), (3, 0.5), (2, -0.5)]))
        context.clip(to: Path(CGRect(x: 24, y: 8, width: 4, height: 16)))
        // Converting these extrema to origin/width can lose the right endpoint.
        XCTAssertFalse(context.isSourceGeometryOutsideDestination([(-1e30, 0), (0.6, 0.1), (0.6, -0.1)]))
        XCTAssertTrue(context.isSourceGeometryOutsideDestination([(-0.5, 0), (0, 0.5), (0, -0.5)]))
        context.addFilter(.shadow(color: .black, radius: 2, x: 24, y: 0))
        XCTAssertFalse(context.isSourceGeometryOutsideDestination([(-0.5, 0), (0, 0.5), (0, -0.5)]))
    }

    // Frozen source/composition reference: it never rejects a vector command
    // based on source coverage, and generates geometry inside the source pass.
    private func drawUnculled(_ drawing: GraphicsContext.TextDrawing,
                              shading: GraphicsContext.Shading, in context: GraphicsContext) throws -> ScissorRect? {
        guard case let .vectorGlyphs(paths) = drawing.contents else {
            XCTFail("Expected vector glyphs")
            return nil
        }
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
            guard !pixels.isNull, !pixels.isEmpty else { return nil }
            let x = Int(floor(pixels.minX)), y = Int(floor(pixels.minY))
            scissor = ScissorRect(x: x, y: y,
                width: Int(ceil(pixels.maxX)) - x, height: Int(ceil(pixels.maxY)) - y)
        }
        let transform = CGAffineTransform(translationX: rect.minX + drawing.origin.x,
            y: rect.minY + drawing.origin.y).scaledBy(x: drawing.scale, y: drawing.scale)
        var source = context
        var fill = shading
        var opaque = false
        if context.storage.state.pointee.style == nil,
           context.storage.state.pointee.maskTexture == nil, context.storage.state.pointee.clipScissorRect == nil,
           context.blendMode == .normal, context.opacity.isFinite, (0...1).contains(context.opacity),
           case let .color(color) = context.resolvedDrawingShading(shading, bounds: rect).properties.first {
            var resolved = color.resolve(in: context.environment)
            if resolved.opacity.isFinite, (0...1).contains(resolved.opacity) {
                resolved.opacity *= Float(context.opacity)
                opaque = resolved.opacity == 1
                fill = .color(Color(resolved))
                source.opacity = 1
            }
        }
        var commands = paths
        if !opaque {
            var combined = Path()
            for path in paths { combined.addPath(path) }
            commands = [combined]
        }
        for path in commands {
            let pass = try XCTUnwrap(source.beginRenderPass(enableStencil: true,
                enableMSAA: !context.environment.disableMSAA))
            if let scissor { pass.encoder.setScissorRect(source.clippedSourceScissor(scissor)) }
            if source.encodeStencilPathFillCommand(renderPass: pass, path: path, pathTransform: transform) {
                source.encodeShadingBoxCommand(renderPass: pass, shading: fill,
                    stencil: .testNonZero, blendState: .opaque, bounds: rect)
                pass.end()
                source.drawSource(coverage: .fill(path.applying(transform),
                    FillStyle(antialiased: !context.environment.disableMSAA), scissor: scissor))
            } else {
                pass.end()
            }
        }
        context.recordContentBounds(rect)
        return scissor
    }

    private func checkPixels(scenes: Range<Int>) throws {
        let queue = try XCTUnwrap(device.renderQueue())
        let resources = try XCTUnwrap(RenderDeviceResources.sharedInstance(commandQueue: queue))
        defer { withExtendedLifetime(resources) {} }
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
            default:
                context.opacity = 0.5
            }
            let drawing = GraphicsContext.TextDrawing(contents: .vectorGlyphs(paths), origin: origin,
                scale: glyphScale, frame: frame, snapOrigin: scene % 2 == 0,
                snappingOrigin: snappingOrigin, clipBounds: scene == 6)
            let shading = GraphicsContext.Shading.color(.red.opacity(opacity))
            var referenceClip: ScissorRect?
            switch mode {
            case 0:
                referenceClip = try drawUnculled(drawing, shading: shading, in: context)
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
            var pixels = try readGraphicsRGBA8(context.backdrop, device: device)
            if let clip = referenceClip {
                // A hard text clip keeps complete pixels after MSAA resolve.
                // The reference has a uniform backdrop and an untouched corner.
                // Enforce that boundary independently of GPU sample positions.
                let background = Array(pixels.prefix(4))
                let width = context.backdrop.width
                for y in 0..<context.backdrop.height {
                    for x in 0..<width {
                        if x >= clip.x && x < clip.x + clip.width &&
                           y >= clip.y && y < clip.y + clip.height { continue }
                        let index = (y * width + x) * 4
                        pixels[index..<(index + 4)] = background[...]
                    }
                }
            }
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

    func testVectorVisibilityMatchesUnculledPixelsAfterPlacementAndTransforms() throws {
        try checkPixels(scenes: 0..<8)
    }

    func testFractionalClipUsesUnclippedOutlineBoundsBeforeCompositing() throws {
        let queue = try XCTUnwrap(device.renderQueue())
        let resources = try XCTUnwrap(RenderDeviceResources.sharedInstance(commandQueue: queue))
        defer { withExtendedLifetime(resources) {} }
        let frame = CGRect(x: 0, y: 0, width: 24, height: 24)
        let shape = Path(CGRect(x: 4.375, y: 4, width: 10, height: 12))
        let drawing = GraphicsContext.TextDrawing(contents: .vectorGlyphs([shape]),
            origin: .zero, scale: 1, frame: frame, snapOrigin: false, snappingOrigin: nil, clipBounds: false)

        func render(left: CGFloat?, layer: Bool, replay: Bool) throws -> [UInt8] {
            let buffer = try XCTUnwrap(queue.makeCommandBuffer())
            let target = try context(buffer)
            target.clear(with: .clear)
            var source = replay ? target.recordingContext(size: frame.size) : target
            if let left {
                source.clip(to: Path(CGRect(x: left, y: 1, width: 18, height: 19)))
            }
            if layer {
                source.drawLayer { $0.draw(drawing, shading: .color(.black)) }
            } else {
                source.draw(drawing, shading: .color(.black))
            }
            if replay { try XCTUnwrap(source.recording).draw(in: target) }
            let completed = expectation(description: "Outline clip readback")
            buffer.addCompletedHandler { _ in completed.fulfill() }
            try buffer.commit()
            wait(for: [completed], timeout: 10)
            return try readGraphicsRGBA8(target.backdrop, device: device)
        }

        let original = try render(left: nil, layer: false, replay: false)
        let partial = try render(left: 4.75, layer: false, replay: false)
        let edge = (8 * 32 + 4) * 4 + 3
        XCTAssertGreaterThan(partial[edge], 0)
        XCTAssertLessThan(partial[edge], original[edge])
        for layer in [false, true] {
            for replay in [false, true] {
                let label = "layer=\(layer), replay=\(replay)"
                let contained = try render(left: 4.25, layer: layer, replay: replay)
                let clipped = try render(left: 4.75, layer: layer, replay: replay)
                XCTAssertTrue(contained == original, label)
                XCTAssertTrue(clipped == partial, label)
            }
        }
    }

    func testVectorVisibilityPreservesMasksFiltersAndDestinationBlends() throws {
        try checkPixels(scenes: 8..<16)
    }
}
