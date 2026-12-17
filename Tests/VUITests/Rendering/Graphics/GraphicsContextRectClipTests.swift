import XCTest
import VVD
@testable import VUI

final class GraphicsContextRectClipTests: XCTestCase {
    private var retainedDeviceResources: RenderDeviceResources?

    override func tearDown() {
        retainedDeviceResources = nil
        super.tearDown()
    }

    private func context(_ buffer: any CommandBuffer, viewport: CGRect? = nil) throws -> GraphicsContext {
        let context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: EnvironmentValues(),
            viewport: viewport ?? CGRect(x: 0, y: 0, width: 32, height: 32), contentOffset: .zero,
            contentScaleFactor: 1, resolution: CGSize(width: 32, height: 32), commandBuffer: buffer))
        retainedDeviceResources = context.deviceResources
        return context
    }

    private func polygon(_ rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.closeSubpath()
        return path
    }

    private func pixels(_ context: GraphicsContext, device: GraphicsDeviceContext,
                        buffer: any CommandBuffer) throws -> [UInt8] {
        let completed = expectation(description: "GPU completed")
        buffer.addCompletedHandler { _ in completed.fulfill() }
        XCTAssertNoThrow(try buffer.commit())
        wait(for: [completed], timeout: 10)
        return try readGraphicsRGBA8(context.backdrop, device: device)
    }

    func testIntegralRectClipsDoNotEncodeMaskPasses() throws {
        guard let device = makeGraphicsDeviceContext() else { throw XCTSkip("Graphics device unavailable") }
        let queue = try XCTUnwrap(device.renderQueue())
        let buffer = RenderPassCountingCommandBuffer(try XCTUnwrap(queue.makeCommandBuffer()))
        var context = try context(buffer)
        context.clip(to: Path(CGRect(x: 4, y: 4, width: 24, height: 24)))
        context.clip(to: Path(CGRect(x: 8, y: 8, width: 16, height: 16)))
        XCTAssertEqual(buffer.descriptors.count, 0)
        XCTAssertEqual(context.clipBoundingRect, CGRect(x: 8, y: 8, width: 16, height: 16))
        context.fill(Path(CGRect(x: 10, y: 10, width: 8, height: 8)), with: .color(.red.opacity(0.4)))
        // The prepared rectangle blends directly into the backdrop.
        XCTAssertEqual(buffer.descriptors.count, 1)
        XCTAssertTrue(buffer.descriptors.first?.colorAttachments.first?.renderTarget === context.backdrop)
        XCTAssertFalse(buffer.descriptors.contains { $0.colorAttachments.first?.renderTarget?.pixelFormat == .r8Unorm })
    }

    func testIntegralViewportClipOffsetsTheScissorOnce() throws {
        let device = try makeGraphicsTestDeviceContext()
        let queue = try XCTUnwrap(device.renderQueue())
        let buffer = RenderPassCountingCommandBuffer(try XCTUnwrap(queue.makeCommandBuffer()))
        let viewport = CGRect(x: 2, y: 2, width: 28, height: 28)
        var context = try context(buffer, viewport: viewport)
        context.clear(with: .white)
        let count = buffer.descriptors.count
        let rect = CGRect(x: 4, y: 4, width: 16, height: 16)
        context.clip(to: Path(rect))
        XCTAssertEqual(context.clipBoundingRect, rect)
        XCTAssertEqual(context.storage.state.pointee.clipScissorRect,
                       CGRect(x: 6, y: 6, width: 16, height: 16))
        XCTAssertTrue(context.maskTexture === context.deviceResources.defaultMaskTexture)
        XCTAssertEqual(buffer.descriptors.count, count)

        context.fill(Path(CGRect(origin: .zero, size: viewport.size)), with: .color(.black))
        let rgba = try pixels(context, device: device, buffer: buffer)
        for y in 2..<30 {
            for x in 2..<30 {
                let start = 4 * (32 * y + x)
                let value: UInt8 = (6..<22).contains(x) && (6..<22).contains(y) ? 0 : 255
                XCTAssertEqual(Array(rgba[start..<(start + 4)]), [value, value, value, 255],
                               "Pixel (\(x), \(y))")
            }
        }
    }

    func testUnsupportedRectClipsKeepMaskEncoding() throws {
        guard let device = makeGraphicsDeviceContext() else { throw XCTSkip("Graphics device unavailable") }
        let queue = try XCTUnwrap(device.renderQueue())
        for mode in 0..<5 {
            let buffer = RenderPassCountingCommandBuffer(try XCTUnwrap(queue.makeCommandBuffer()))
            let viewport = mode == 4 ? CGRect(x: 2.5, y: 2, width: 28, height: 28) : nil
            var context = try context(buffer, viewport: viewport)
            if mode == 2 { context.rotate(by: .degrees(15)) }
            if mode == 3 { context.concatenate(CGAffineTransform(a: 1, b: 0, c: 0.25, d: 1, tx: 0, ty: 0)) }
            let rect = CGRect(x: mode == 0 ? 4.25 : 4, y: 4, width: 16, height: 16)
            context.clip(to: Path(rect), options: mode == 1 ? .inverse : [])
            XCTAssertTrue(context.maskTexture !== context.deviceResources.defaultMaskTexture, "mode \(mode)")
            XCTAssertEqual(buffer.descriptors.count, 1, "mode \(mode)")
            XCTAssertNotNil(buffer.descriptors.first?.depthStencilAttachment.renderTarget)
        }
    }

    func testRectClipMatchesMaskPixelsAndPreservesBackdropAndFilterInputs() throws {
        guard let device = makeGraphicsDeviceContext() else { throw XCTSkip("Graphics device unavailable") }
        let queue = try XCTUnwrap(device.renderQueue())
        let clip = CGRect(x: 8, y: 8, width: 16, height: 16)
        let blends: [GraphicsContext.BlendMode] = [.normal, .multiply, .copy, .destinationIn]
        func render(reference: Bool, mode: Int, blend: GraphicsContext.BlendMode, msaa: Bool) throws -> [UInt8] {
            let buffer = try XCTUnwrap(queue.makeCommandBuffer())
            var context = try context(buffer)
            context.environment.disableMSAA = !msaa
            context.clear(with: .white)
            context.fill(Path(CGRect(x: 0, y: 0, width: 32, height: 4)), with: .color(Color(red: 0, green: 1, blue: 0)))
            context.clip(to: reference ? polygon(clip) : Path(clip))
            context.blendMode = blend
            switch mode {
            case 0:
                for rect in [CGRect(x: 4, y: 5, width: 16, height: 17), CGRect(x: 16, y: 18, width: 14, height: 14)] {
                    context.fill(Path(rect), with: .color(.red.opacity(0.4)))
                }
            case 1, 2:
                let drawing = GraphicsContext.TextDrawing(contents: .vectorGlyphs([
                    Path(CGRect(x: -10, y: 0, width: 25, height: 25)),
                    Path(CGRect(x: 8, y: 8, width: 16, height: 20))]),
                    origin: .zero, scale: 1, frame: CGRect(x: 6, y: 6, width: 24, height: 24),
                    snapOrigin: false, snappingOrigin: nil, clipBounds: mode == 2)
                context.draw(drawing, shading: .color(.red.opacity(0.5)))
            case 3:
                // The source lies outside the clip, but its shadow reaches inside.
                context.addFilter(.shadow(color: .black, radius: 2, x: 10, y: 0))
                context.fill(Path(CGRect(x: 2, y: 10, width: 4, height: 10)), with: .color(.red))
            case 4:
                context.addFilter(.blur(radius: 3))
                context.fill(Path(CGRect(x: 4, y: 10, width: 5, height: 10)), with: .color(.red))
            case 5:
                context.drawLayer { layer in
                    layer.fill(Path(CGRect(x: 2, y: 2, width: 28, height: 28)), with: .color(.blue.opacity(0.4)))
                }
            default:
                var matrix = ColorMatrix.identity
                matrix.a5 = 0.25
                context.addFilter(.colorMatrix(matrix))
                context.fill(Path(CGRect(x: 4, y: 10, width: 5, height: 10)), with: .color(.red))
            }
            return try pixels(context, device: device, buffer: buffer)
        }
        for msaa in [false, true] {
            for blend in blends {
                for mode in 0..<7 {
                    let reference = try render(reference: true, mode: mode, blend: blend, msaa: msaa)
                    let actual = try render(reference: false, mode: mode, blend: blend, msaa: msaa)
                    XCTAssertEqual(actual, reference, "mode \(mode), blend \(blend.rawValue), MSAA \(msaa)")
                    if blend == .normal {
                        for y in 0..<32 {
                            for x in 0..<32 where !clip.contains(CGPoint(x: Double(x) + 0.5, y: Double(y) + 0.5)) {
                                let offset = (y * 32 + x) * 4
                                XCTAssertEqual(Array(actual[offset..<offset + 4]), y < 4 ? [0, 255, 0, 255] : [255, 255, 255, 255])
                            }
                        }
                        if mode == 3 || mode == 4 {
                            XCTAssertNotEqual(Array(actual[(15 * 32 + 9) * 4..<(15 * 32 + 9) * 4 + 4]), [255, 255, 255, 255])
                        }
                    }
                }
            }
        }
    }

    func testRectClipCopiesTransformsAndMixedMasksPreservePixels() throws {
        guard let device = makeGraphicsDeviceContext() else { throw XCTSkip("Graphics device unavailable") }
        let queue = try XCTUnwrap(device.renderQueue())
        func render(reference: Bool, mode: Int) throws -> [UInt8] {
            let buffer = try XCTUnwrap(queue.makeCommandBuffer())
            let parent = try context(buffer)
            parent.clear(with: .white)
            var child = parent
            child.translateBy(x: 2, y: 4)
            child.scaleBy(x: 2, y: 1)
            let rect = CGRect(x: 2, y: 2, width: 8, height: 20)
            child.clip(to: reference ? polygon(rect) : Path(rect))
            child.transform = .identity
            switch mode {
            case 0:
                let inner = CGRect(x: 8, y: 8, width: 8, height: 16)
                child.clip(to: reference ? polygon(inner) : Path(inner))
            case 1:
                child.clip(to: Path(ellipseIn: CGRect(x: 8, y: 2, width: 16, height: 28)))
            case 2:
                child.clip(to: Path(CGRect(x: 10, y: 10, width: 4, height: 8)), options: .inverse)
            case 3:
                child.clipToLayer(opacity: 0.5) { layer in
                    layer.fill(Path(CGRect(x: 2, y: 2, width: 28, height: 28)), with: .color(.white))
                }
            case 4:
                child.clipToLayer(opacity: 0.5, options: .inverse) { layer in
                    layer.fill(Path(CGRect(x: 2, y: 2, width: 28, height: 28)), with: .color(.white))
                }
            case 5:
                let outside = CGRect(x: 28, y: 28, width: 4, height: 4)
                child.clip(to: reference ? polygon(outside) : Path(outside))
                child.blendMode = .copy
            default:
                child.maskTexture = parent.maskTexture
            }
            child.fill(Path(CGRect(x: 0, y: 0, width: 32, height: 32)), with: .color(.red.opacity(0.4)))
            // The parent's state must not acquire the child's clip.
            parent.fill(Path(CGRect(x: 0, y: 28, width: 32, height: 4)), with: .color(.blue))
            return try pixels(parent, device: device, buffer: buffer)
        }
        for mode in 0..<7 {
            let rectangle = try render(reference: false, mode: mode)
            var polygon = try render(reference: true, mode: mode)
            if mode == 2 {
                // The inverse rectangle has a smooth outer corner only when
                // the preceding clip also has primitive rectangle coverage.
                for y in [9, 18] {
                    for x in [9, 14] {
                        let offset = (y * 32 + x) * 4
                        XCTAssertEqual(Array(polygon[offset..<offset + 4]), [255, 175, 177, 255])
                        polygon.replaceSubrange(offset..<offset + 4, with: [255, 188, 189, 255])
                    }
                }
            } else if mode == 6 {
                XCTAssertEqual(Array(rectangle.prefix(4)), [255, 175, 177, 255])
            }
            XCTAssertEqual(rectangle, polygon, "mode \(mode)")
        }
    }

    func testRectClipPreservesBitmapAndVectorTextReplay() throws {
        guard let device = makeGraphicsDeviceContext() else { throw XCTSkip("Graphics device unavailable") }
        let previous = appContext
        appContext = StyleTestAppContext(graphicsDeviceContext: device)
        defer { appContext = previous }
        let queue = try XCTUnwrap(device.renderQueue())
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { root.deleteLastPathComponent() }
        let font = root.appendingPathComponent("Sources/VUI/Resources/Fonts/Roboto/Roboto-VariableFont_wdth,wght.ttf")
        func render(reference: Bool, rendering: VUI.Font.DefaultRenderingMode,
                    opacity: Double, replay: Bool) throws -> [UInt8] {
            let buffer = try XCTUnwrap(queue.makeCommandBuffer())
            var context = try context(buffer)
            context.environment.defaultFontRenderingMode = rendering
            context.clear(with: .white)
            let rect = CGRect(x: 8, y: 6, width: 16, height: 18)
            context.clip(to: reference ? polygon(rect) : Path(rect))
            let text = Text(verbatim: "Wjg").font(.file(font, size: 20)).foregroundColor(.red.opacity(opacity))
            let frame = CGRect(x: 2, y: 2, width: 32, height: 30)
            if replay {
                let recording = context.recordingContext(size: CGSize(width: 32, height: 32))
                recording.draw(text, in: frame)
                recording.recording!.moveContents().draw(in: context)
            } else {
                context.draw(text, in: frame)
            }
            return try pixels(context, device: device, buffer: buffer)
        }
        for rendering in [VUI.Font.DefaultRenderingMode.bitmap(), .vector()] {
            for opacity in [1.0, 0.5] {
                for replay in [false, true] {
                    let reference = try render(reference: true, rendering: rendering, opacity: opacity, replay: replay)
                    let actual = try render(reference: false, rendering: rendering, opacity: opacity, replay: replay)
                    XCTAssertEqual(actual, reference, "rendering \(rendering), opacity \(opacity), replay \(replay)")
                    XCTAssertNotEqual(actual, Array(repeating: UInt8(255), count: 32 * 32 * 4))
                }
            }
        }
    }

    func testHiddenFillCanCastAShadowInsideCoverageClips() throws {
        let device = try makeGraphicsTestDeviceContext()
        let queue = try XCTUnwrap(device.renderQueue())
        let rect = CGRect(x: 8, y: 8, width: 16, height: 16)
        var quadrilateral = Path()
        quadrilateral.move(to: CGPoint(x: rect.minX, y: rect.minY + 0.75))
        quadrilateral.addLine(to: CGPoint(x: rect.maxX - 3, y: rect.minY + 3))
        quadrilateral.addLine(to: CGPoint(x: rect.maxX + 1, y: rect.maxY))
        quadrilateral.addLine(to: CGPoint(x: rect.minX + 2.25, y: rect.maxY - 1.5))
        quadrilateral.closeSubpath()
        var ring = polygon(rect)
        ring.addPath(polygon(rect.insetBy(dx: 3, dy: 3)))
        let corners = CGSize(width: 4, height: 6)
        let clips: [(Path, FillStyle, CGRect?)] = [
            (polygon(rect), FillStyle(), nil),
            (quadrilateral, FillStyle(), nil),
            (quadrilateral, FillStyle(antialiased: false), nil),
            (ring, FillStyle(eoFill: true), nil),
            (ring, FillStyle(eoFill: true), rect.insetBy(dx: 1, dy: -1)),
            (Path(ellipseIn: rect), FillStyle(), nil),
            (Path(roundedRect: rect, cornerSize: corners, style: .circular), FillStyle(), nil),
            (Path(roundedRect: rect, cornerSize: corners, style: .continuous), FillStyle(), nil)
        ]

        let input = try XCTUnwrap(Data(base64Encoded: clippedShadowReference))
        let stream = OutputStream.toMemory()
        guard case .success = decompress(input: InputStream(data: input), output: stream, algorithm: .zstd) else {
            return XCTFail("Invalid shadow images")
        }
        let reference = try XCTUnwrap(stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data)
        let byteCount = 32 * 32 * 4
        guard reference.count == 2 * clips.count * byteCount else { return XCTFail("Incomplete shadow images") }
        var offset = 0
        for antialiased in [true, false] {
            for (index, clip) in clips.enumerated() {
                let buffer = try XCTUnwrap(queue.makeCommandBuffer())
                var context = try context(buffer)
                context.clear(with: .white)
                let green = VUI.Color(red: 0, green: 1, blue: 0)
                context.fill(Path(CGRect(x: 0, y: 0, width: 32, height: 4)), with: .color(green))
                context.clip(to: clip.0, style: clip.1)
                if let second = clip.2 { context.clip(to: Path(second)) }
                // The source is entirely outside every clip. Clipping it
                // before applying the offset would also erase the shadow.
                context.addFilter(.shadow(color: .black, radius: 2, x: 10, y: 0))
                context.fill(Path(CGRect(x: 2, y: 10, width: 4, height: 10)),
                             with: .color(.red),
                             style: FillStyle(antialiased: antialiased))
                let actual = try pixels(context, device: device, buffer: buffer)
                XCTAssertEqual(actual.count, byteCount)
                let expected = reference[offset..<(offset + byteCount)]
                let peak = zip(actual, expected).map { abs(Int($0) - Int($1)) }.max()
                XCTAssertLessThanOrEqual(try XCTUnwrap(peak), 2, "clip \(index), AA \(antialiased)")
                offset += byteCount
            }
        }
    }

    func testRectClipNonPowerOfTwoTargetsAndReflectedScaledPixelGrids() throws {
        guard let device = makeGraphicsDeviceContext() else { throw XCTSkip("Graphics device unavailable") }
        let queue = try XCTUnwrap(device.renderQueue())
        func render(reference: Bool, scale: CGFloat, reflected: Bool, effect: Bool) throws -> [UInt8] {
            let buffer = RenderPassCountingCommandBuffer(try XCTUnwrap(queue.makeCommandBuffer()))
            var context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: EnvironmentValues(),
                viewport: CGRect(x: 0, y: 0, width: 63, height: 47), contentOffset: CGPoint(x: 2, y: 2),
                contentScaleFactor: scale, resolution: CGSize(width: 63, height: 47), commandBuffer: buffer))
            retainedDeviceResources = context.deviceResources
            context.clear(with: .white)
            if reflected { context.transform = CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: 25, ty: 0) }
            let rect = CGRect(x: 2, y: 2, width: 20, height: 16)
            let precedingDepthPasses = buffer.descriptors.filter {
                $0.depthStencilAttachment.renderTarget != nil
            }.count
            context.clip(to: reference ? polygon(rect) : Path(rect))
            XCTAssertEqual(buffer.descriptors.filter { $0.depthStencilAttachment.renderTarget != nil }.count - precedingDepthPasses,
                           reference ? 1 : 0)
            if effect { context.addFilter(.shadow(color: .black.opacity(0.7), radius: 2, x: 4, y: 2)) }
            for x in 0..<6 {
                context.fill(Path(CGRect(x: Double(x) * 4.5, y: 0, width: 3.5, height: 23)), with: .color(.red.opacity(0.4)))
            }
            return try pixels(context, device: device, buffer: buffer)
        }
        for scale: CGFloat in [1, 2] {
            for reflected in [false, true] {
                for effect in [false, true] {
                    XCTAssertEqual(try render(reference: false, scale: scale, reflected: reflected, effect: effect),
                                   try render(reference: true, scale: scale, reflected: reflected, effect: effect))
                }
            }
        }
    }
}

// Two sets of eight RGBA8 frames in clip order, with and without edge antialiasing.
private let clippedShadowReference = """
    KLUv/WAA/30RAMJJHxvADSRJktyUURiGJJoGAaCm+vqB9lMrHx7eQQbP8/wcxzEMs2EYK4ryT9OUZdl1XVVVSZKkadqO4zwM\
    w9Zaz/NummYEQU6SZBAEY4zPOb/3ThDEEARJKY+i6G3bppRea52iqIMgWBCEMQz7+76Lovg4jpdl2bKsu647DMOBgL+oUQcU\
    4pIiKGCAyMjQjLgJIsgFAkCQgASBIAgDwi8IgNAorRixBFop3AcMQJ8MAIzd4NqPA9GbD0Cf6AGojgEgRLnvJBZ+AExw4GCY\
    IT1wIw8SmQdn/YMCaDC2dSf2bzc1DEB547w015XDL3zlI7kPwG0r90Gi0+IfHFI9eB70BqKsoX8u/4N/m4Nsj5Va8t/WANB9\
    OxAz6u+oLrJsfut+f1zzi3O+ah4Amg8esDcAuqdoDubBZXYe1AL5YJasmAG4J0eDaeh+EP0dzDdqEOEtOERv4gDUEEe1BoCY\
    +/ljDzsPQDNYHsyqf+Ac/+Bj/QcZLxw9uPVi4IPaPiM4HQ4fOwPQ6vIu4HhNiyro5cCg+i+u6wAQP0AROJikBtQPdfGMlAdw\
    oufBwpiMPEgcpHxjMcDy4OyBADg7vljxdXcdDADDGlDenHl0fM1499jzAED+9N7Hx+937c4wB9E/qO4Ppv2D6HEwm9YG+Wn/\
    znyUeEwZQK87/Z9nHt9xn3uua1Hi4DjdvzMdj8O85DuxVdOor3PavzOPvYN7h3VzM7/Oaf/OPO7mlQ4WyX6j+Qc=
    """
