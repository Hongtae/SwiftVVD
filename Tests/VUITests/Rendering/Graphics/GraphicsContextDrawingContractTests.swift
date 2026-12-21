import XCTest
import VVD
@testable import VUI

final class GraphicsContextDrawingContractTests: XCTestCase {
    private let size = CGSize(width: 32, height: 24)
    private var full: CGRect { CGRect(origin: .zero, size: size) }
    private func sample(_ pixels: [UInt8], _ x: Int, _ y: Int) -> [UInt8] {
        Array(pixels[((y * 32 + x) * 4)..<((y * 32 + x) * 4 + 4)])
    }
    private func coverage(_ pixels: [UInt8]) -> CGRect {
        var bounds = CGRect.null
        for i in 0..<(32 * 24) where pixels[i * 4 + 3] > 0 {
            bounds = bounds.union(CGRect(x: i % 32, y: i / 32, width: 1, height: 1))
        }
        return bounds
    }
    private func render(_ device: GraphicsDeviceContext, recorded: Bool = false,
                        paint: (inout GraphicsContext) -> Void) throws -> [UInt8] {
        let queue = try XCTUnwrap(device.renderQueue())
        let commands = try XCTUnwrap(queue.makeCommandBuffer())
        var context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
            viewport: full, contentOffset: .zero, contentScaleFactor: 1, resolution: size, commandBuffer: commands))
        context.clear(with: .clear)
        if recorded {
            var recorder = context.recordingContext(size: size)
            paint(&recorder)
            try XCTUnwrap(recorder.recording).moveContents().draw(in: context)
        } else { paint(&context) }
        let done = expectation(description: "Review GPU completion")
        commands.addCompletedHandler { _ in done.fulfill() }
        XCTAssertNoThrow(try commands.commit())
        wait(for: [done], timeout: 10)
        return try readGraphicsRGBA8(context.backdrop, device: device)
    }
    func testLayerInheritsTransformAndRendersNegativeLocalCoordinates() throws {
        let device = try XCTUnwrap(makeGraphicsDeviceContext())
        for recorded in [false, true] {
            for reset in [false, true] {
                var inherited = CGAffineTransform.identity
                let pixels = try render(device, recorded: recorded) { c in
                    c.translateBy(x: 8, y: 0)
                    c.drawLayer { layer in
                        inherited = layer.transform
                        if reset { layer.transform = .identity }
                        layer.fill(Path(CGRect(x: -4, y: 4, width: 8, height: 8)), with: .color(.red))
                    }
                }
                XCTAssertEqual(inherited, CGAffineTransform(translationX: 8, y: 0))
                XCTAssertEqual(coverage(pixels), CGRect(x: reset ? 0 : 4, y: 4, width: reset ? 4 : 8, height: 8))
            }
        }
    }
    func testMirroredGradientCoversLastPartialPeriod() throws {
        let device = try XCTUnwrap(makeGraphicsDeviceContext())
        let pixels = try render(device) { c in
            c.fill(Path(full), with: .linearGradient(Gradient(colors: [.red, .blue]),
                startPoint: .zero, endPoint: CGPoint(x: 24, y: 0), options: .mirror))
        }
        XCTAssertEqual(coverage(pixels), full)
        XCTAssertEqual(sample(pixels, 28, 6)[3], 255)
    }
    func testInvertedShadowUsesComplementOfSourceAlpha() throws {
        let device = try XCTUnwrap(makeGraphicsDeviceContext())
        for offset: CGFloat in [-4, 0, 4] {
            for recorded in [false, true] {
                let pixels = try render(device, recorded: recorded) { c in
                    c.addFilter(.shadow(color: .red, radius: 0, x: offset,
                        options: [.shadowOnly, .invertsAlpha]))
                    c.fill(Path(CGRect(x: 8, y: 4, width: 8, height: 8)), with: .color(.white))
                }
                for x in 0..<32 {
                    XCTAssertEqual(sample(pixels, x, 6)[3],
                        (8 + Int(offset)..<16 + Int(offset)).contains(x) ? 0 : 255,
                        "offset \(offset), x \(x), recorded \(recorded)")
                }
            }
        }
    }
    func testCopyUsesSourceAlphaAsResultRatherThanCoverage() throws {
        let device = try XCTUnwrap(makeGraphicsDeviceContext())
        for alpha in [0.0, 0.5, 1.0] {
            let pixels = try render(device) { c in
                c.fill(Path(full), with: .color(Color(.sRGB, red: 0, green: 1, blue: 0)))
                c.blendMode = .copy
                c.fill(Path(CGRect(x: 8, y: 4, width: 8, height: 8)),
                    with: .color(Color(.sRGB, red: 1, green: 0, blue: 0, opacity: alpha)))
            }
            let expected = UInt8((alpha * 255).rounded())
            XCTAssertEqual(sample(pixels, 10, 6), [expected, 0, 0, expected])
            XCTAssertEqual(sample(pixels, 2, 2), [0, 255, 0, 255])
        }
    }
    func testClearHonorsFractionalLayerClip() throws {
        let device = try XCTUnwrap(makeGraphicsDeviceContext())
        let pixels = try render(device) { c in
            c.fill(Path(full), with: .color(Color(.sRGB, red: 0, green: 1, blue: 0)))
            c.clipToLayer(opacity: 0.5) { mask in
                mask.fill(Path(CGRect(x: 8, y: 4, width: 8, height: 8)), with: .color(.white))
            }
            c.blendMode = .clear
            c.fill(Path(full), with: .color(.red))
        }
        XCTAssertLessThanOrEqual(abs(Int(sample(pixels, 10, 6)[3]) - 128), 1)
        XCTAssertEqual(sample(pixels, 2, 2), [0, 255, 0, 255])
    }
    func testOpaqueBlendingKeepsPixelsOutsideRectangularClip() throws {
        let device = try XCTUnwrap(makeGraphicsDeviceContext())
        for mode in [GraphicsContext.BlendMode.normal, .copy, .clear, .destinationIn] {
            let pixels = try render(device) { c in
                c.fill(Path(full), with: .color(Color(.sRGB, red: 0, green: 1, blue: 0)))
                c.clip(to: Path(CGRect(x: 8, y: 4, width: 8, height: 8)))
                c.blendMode = mode
                c.fill(Path(full), with: .color(Color(.sRGB, red: 1, green: 0, blue: 0)))
            }
            XCTAssertEqual(sample(pixels, 2, 2), [0, 255, 0, 255])
        }
    }

    func testDestructiveBlendingSeparatesPaintOpacityFromClipCoverage() throws {
        let device = try XCTUnwrap(makeGraphicsDeviceContext())
        for mode in [GraphicsContext.BlendMode.copy, .clear] {
            for opacity in [0.0, 0.5, 1.0] {
                for recorded in [false, true] {
                    let pixels = try render(device, recorded: recorded) { c in
                        c.fill(Path(full), with: .color(Color(.sRGB, red: 0, green: 1, blue: 0)))
                        c.clipToLayer(opacity: 0.5) { $0.fill(Path(full), with: .color(.white)) }
                        c.blendMode = mode
                        c.opacity = opacity
                        c.fill(Path(CGRect(x: 8, y: 4, width: 8, height: 8)),
                            with: .color(Color(.sRGB, red: 1, green: 0, blue: 0, opacity: 0.5)))
                    }
                    let red = mode == .copy ? Int((255 * 0.5 * 0.5 * opacity).rounded()) : 0
                    let actual = sample(pixels, 10, 6).map(Int.init)
                    for (a, b) in zip(actual, [red, 128, 0, red + 128]) {
                        XCTAssertLessThanOrEqual(abs(a - b), 1)
                    }
                    XCTAssertEqual(sample(pixels, 2, 2), [0, 255, 0, 255])
                }
            }
        }
    }

    @MainActor
    func testFilteredAndNonemptyLayerCopiesUseViewportCoverage() async throws {
        try await withGraphicsTestDeviceContext { device in
            let queue = try XCTUnwrap(device.renderQueue())
            let resources = try XCTUnwrap(RenderDeviceResources.sharedInstance(commandQueue: queue))
            defer { withExtendedLifetime(resources) {} }
            for mode in [GraphicsContext.BlendMode.copy, .clear] {
                for scene in 0..<4 {
                    for recorded in [false, true] {
                        let pixels = try render(device, recorded: recorded) { c in
                            c.fill(Path(full), with: .color(Color(.sRGB, red: 0, green: 1, blue: 0)))
                            c.blendMode = mode
                            if scene == 0 { c.addFilter(.colorMultiply(.white)) }
                            if scene == 1 { c.addFilter(.blur(radius: 2)) }
                            let paint: (inout GraphicsContext) -> Void = { l in
                                l.fill(Path(CGRect(x: 8, y: 4, width: 8, height: 8)),
                                    with: .color(Color(.sRGB, red: 1, green: 0, blue: 0,
                                        opacity: scene == 3 ? 0 : 0.5)))
                            }
                            if scene >= 2 { c.drawLayer(content: paint) } else { paint(&c) }
                        }
                        let label = "scene \(scene), mode \(mode), recorded \(recorded)"
                        XCTAssertEqual(sample(pixels, 28, 6), [0, 0, 0, 0], label)
                        if scene == 0 || scene == 2 {
                            XCTAssertEqual(sample(pixels, 10, 6), mode == .copy ? [128, 0, 0, 128] : [0, 0, 0, 0], label)
                        }
                    }
                }
            }
        }
    }

    func testMirroredMultistopGradientReflectsNegativeAndPositivePeriods() throws {
        let device = try makeGraphicsTestDeviceContext()
        let reference = Array(try XCTUnwrap(Data(base64Encoded: """
            /unq//+/v///lZX//2pr//8/P///FhX/vwAA/0AAAf9AAAD/wAAB//8VFf//QED/
            /2pq//+VlP//v8D//urq///q6f//v7///5WU//9qav//QED//xYV/8AAAP9AAAD/
            QAAA/8AAAP//FhX//z9A//5qav//lZT//7+////q6f//6ur//7+///+Vlf/+a2r/
            /0BA//8WFf+/AAH/QAAA/z8AAP+/AAH//xYW//9AQP//amr//5WU//+/v///6un/
            /+rq//+/v///lZX//2tr//8/P///FRX/vwAA/0AAAP8/AAD/vwAA//8VFf//QED/
            /2pr//+Vlf//wMD//+nq//7q6v//v7///5SV//9qav//P0D//xUV/8AAAP8/AAD/
            QAAA/8AAAP//FRT//0A///5qa///lZX//8C////p6v//6+r//7+///+Ulf/+a2r/
            /0BA//8WFf++AAD/QAEA/0ABAP+/AAD//xYW//8/P///amv//5WU//+/v///6er/
            /+rq//+/v///lZT//mpq//9AQP/+FRX/wAAA/z8AAf9AAQD/vwAA//8VFf//P0D/
            /2tq//+Vlf//vr///+rq///q6f/+v7///5WV//9pav//QED//xUV/78AAP9AAAD/
            QAAB/78AAP//Fhb//z9A//9qav//lJT//sDA///q6f//6un//8DA//+Ulf//a2r/
            /z9A//8WFf+/AAD/QAAA/0AAAP/AAAD//xUV//9AQP//a2r//5WU///Av//+6er/
            /+rq///Av///lZT//2pq//9AQP//FRX/vgAA/0ABAP8/AAD/vwAA//8VFf//Pz//
            /2tq//+Vlf//v7///+rq///q6v//v7///5WU//9qav//P0D//xYV/78AAP9AAQH/
            PwAA/8AAAP/+Fhb//z8///5rav//lJX//7/A///q6f//6er//7+///6Ulv//amr/
            /0BA//8WFv+/AAD/QAAB/0ABAP+/AAD//xYV//9AQP/+amr//5WV//+/vv//6er/
            /+rp//+/wP//lZX//2pq//9AQP//FRX/vwAA/0AAAP9AAAD/vwAA//8VFv//QD//
            /2pr//+Ulf/+v7///+rq///p6f//wMD//5SU//9qav//P0D//xUV/8AAAP9AAAD/
            QAAA/78AAf//FRX//0BA//9qaf//lZT//r/A///q6v//6er//8C+//+Vlf/+a2r/
            /0A///8VFv+/AQD/QAAA/z8AAP+/AAD//xUV//9AQP//a2r//5WU//+/wP//6er/
            /+nq///Av///lZX//2tq//9AP///FRX/vwEB/0AAAP8/AAD/vwEA//8VFf/+QED/
            /mtr//+Ulf//v7///+rq///p6v/+v8D//5WU//9qa///QED//xUV/78AAP9AAAD/
            QAAA/78AAP//FhX//j9A//9qav//lZX//7+////q6v//6ur//7+///+Ulf//aWr/
            /0BA//8UFf+/AAD/QAEA/0AAAP+/AAD//xUV//9AP///amv//5SU//+/v///6ur/
            /+rp//+/wP//lZT//2pq//9AQP//FRb/wAAA/z8BAP9AAAD/wAAA//8VFf//P0D/
            /2pq//+VlP//v8D//+rp///p6v//wL///5WU//5qav//QUH//xUV/78AAP9AAAD/
            PwAA/8AAAP//FRX//kBA//9qav/+lZX//7+////q6v//6ur//76///+VlP//amv/
            /0A///8VFf+/AAD/QAAB/0AAAP+/AAD//xYV//9AQP//a2r//5WU//+/wP//6ur/
            /+nq//+/v///lZX//2pq//9AP///FRX/vwEA/0ABAP8/AQD/vwAA//8WFf/+P0D/
            /2pq//+Vlf//v7///+nq///p6f/+wL///5WV//9qav//P0D//xUV/78AAP9AAAD/
            QAAA/74AAP//FRb//j9A//9qa///lJX//7+////p6v//6un//r+///+Vlf//amr/
            /0BA//8VFf+/AAH/QAAA/0AAAf+/AAD//xYV//9AQP//amv//5SV//+/v///6ur/
            /+nq///Av///lJX//2tr//5AP///FRb/vwAB/0AAAP9AAAD/vwAA//8VFP//QD//
            /2tq//6UlP/+wMD//+np///q6v//wL///5SV//9qav//QED//hYV/78AAP9AAAD/
            PwAB/8AAAP//FRb//z9A//9rav//lZb//7+////q6v//6un//7+///+VlP//aWv/
            /0A///8VFf/AAAH/PwAA/0AAAP+/AAH//xUV//8/QP//a2r//5WU//+/v///6un/
            /+nq//+/v///lZT//2pr//8/QP//FRX/vwAB/0AAAP9AAAD/vwAA//8WFf//QD//
            /2tq//+Vlf//v7///+rq///p6f/+v8D//5WV//9rav//QED//xUV/78AAP9AAAH/
            QAAA/78AAP//FhX//0A///5qa///lJX//r7A///q6f//6ur//7+///+Vlf//a2r/
            /0BA//8VFv+/AAD/QAAA/0AAAP+/AAH//hUV//5AQP//amv//5SV//6/v///6+n/
            /+np//+/v///lZX//2pq//9AQf//FRX/wAAA/z8AAP9AAAH/vwAA//8WFf//P0D/
            /2tq//+Vlf//v7///+rq///p6v//v7///5SV//9pa///QD///hYV/8AAAP9AAAD/
            PwAB/78AAP//FRX//0A///9qaf//lZT//7/A//7q6v//6ur//7/A//+UlP/+amr/
            /z9A//8VFf++AAD/QAAA/0ABAP/AAAD//xQV//9AQP//aWr//pWV//+/v///6un/
            /+rp///Av///lZT//2pq//9AQP//FRb/vwAB/0AAAP9AAAH/vwAA//8VFf//QED/
            /2pr//+Vlf//v7///+np///q6f//wL///5WV//9rav/+QED//xUV/78AAf9AAAD/
            PwAA/78AAP//FRb//0BA//9qa///lZT//7/A///p6v//6ev//7+///+Ulf//amr/
            /0BA//8VFf/AAAD/QAAA/0AAAP/AAAD//xYV//9AQP//amr//5WU//+/v//+6ur/
            /+nq//+/v///lZX//2pq//9AQP/+FRb/vwAA/0ABAP8/AAD/wAAA//8WFf//Pz//
            /2pq//+Vlf//wL///+rp///q6f//v8D//5WV//9qav//QED//hUV/78AAP9AAAD/
            PwAB/78AAP//FRX//0A///9qav//lZX//7/A///q6v//6un//7+///6Ulf//amr/
            /0A///8VFf/AAQH/PwAA/0AAAP+/AQD//xUW//9AQP/+amv//5SV//+/wP//6ur/
            /+rp//+/v///lZT//mpr//9AQP//FRb/vwAA/0ABAP8/AAD/vwAA//8VFf//P0D/
            /2tr//+VlP//v7///+rp///p6v//v8D//5WU//9qav//QED//xUV/78BAP9AAAD/
            PwAA/78AAP//FRX//0A///9ra///lZT//sC////p6v//6ur//7/A//+VlP//a2r/
            /z9A//8VFf+/AAD/QAAA/0AAAP+/AAD//xYU//9AQP/+amr//5SV///Av///6er/
            /+rq//+/v///lZX//2pq//5AQP//FRX/vwAA/0AAAP9AAAD/wAAA//8WFv//QED/
            /2pq//+Vlf//v7///+rq///p6f//v7///5WV//9qav/+Pz///xYW/78AAP9AAAD/
            PwAA/78BAP//FRb//z9A//9qav//lZX//7+///7q6f//6er//8DA//+Vlf/+amr/
            /z9A//8WFv+/AAD/QAAA/z8AAP+/AAD//xUV//8/P///a2v//5WV//+/wP//6un/
            /+rq//7AwP//lZT//2pr//9AQP//FhX/vwAA/0AAAP9AAAD/vwAA//4WFf//QED/
            /2tq//+Vlf//v8D//+nq///q6v//v7///5WV//9qav//QD///hUV/8AAAP9AAAD/
            QAAB/78AAP//FRb//j9A//9rav//lJT//7/A///p6v//6un//76///+Vlf//amn/
            /z9A//8VFf+/AAD/QAAA/0AAAP+/AAD//hYV//8/QP//amr//5SU//+/v///6ur/
            """, options: .ignoreUnknownCharacters)))
        var previous: [UInt8]?
        for recorded in [false, true] {
            let pixels = try render(device, recorded: recorded) { c in
                let gradient = Gradient(stops: [
                    .init(color: .black, location: 0),
                    .init(color: Color(.sRGB, red: 1, green: 0, blue: 0),
                        location: 0.25),
                    .init(color: .white, location: 1)
                ])
                c.fill(Path(full), with: .linearGradient(gradient,
                    startPoint: CGPoint(x: 8, y: 0),
                    endPoint: CGPoint(x: 16, y: 0), options: .mirror))
            }
            XCTAssertEqual(coverage(pixels), full)
            XCTAssertTrue(pixels.enumerated().allSatisfy {
                $0.offset % 4 != 3 || $0.element == 255
            })
            let error = zip(pixels, reference).map {
                abs(Int($0) - Int($1))
            }.max()!
            XCTAssertLessThanOrEqual(error, 1)
            if let previous { XCTAssertEqual(pixels, previous) }
            previous = pixels
        }
    }

    func testTransparentStrokeAndImageEraseOnlyTheirRasterCoverage() throws {
        let device = try XCTUnwrap(makeGraphicsDeviceContext())
        let queue = try XCTUnwrap(device.renderQueue())
        let texture = try XCTUnwrap(VVD.Image(width: 1, height: 1, pixelFormat: .rgba8,
            data: Data([0, 0, 0, 0])).makeTexture(commandQueue: queue))
        for mode in [GraphicsContext.BlendMode.copy, .clear] {
            for image in [false, true] {
                for recorded in [false, true] {
                    let pixels = try render(device, recorded: recorded) { c in
                        c.fill(Path(full), with: .color(Color(.sRGB, red: 0, green: 1, blue: 0)))
                        c.blendMode = mode
                        let rect = CGRect(x: 8, y: 4, width: 8, height: 8)
                        if image { c.draw(c.resolve(VUI.Image(decorative: texture, scale: 1)), in: rect) }
                        else { c.stroke(Path(rect), with: .color(.clear), lineWidth: 2) }
                    }
                    XCTAssertEqual(sample(pixels, 2, 2), [0, 255, 0, 255])
                    XCTAssertEqual(sample(pixels, 8, 6), [0, 0, 0, 0])
                    XCTAssertEqual(sample(pixels, 10, 6), image ? [0, 0, 0, 0] : [0, 255, 0, 255])
                }
            }
        }
    }

    func testNestedLayerReplayAppliesReceivingTransformOnce() throws {
        let device = try XCTUnwrap(makeGraphicsDeviceContext())
        let pixels = try render(device) { c in
            var recorder = c.recordingContext(size: size)
            recorder.translateBy(x: 8, y: 0)
            recorder.drawLayer { first in
                first.drawLayer { second in
                    second.fill(Path(CGRect(x: -4, y: 4, width: 8, height: 8)), with: .color(.white))
                    second.transform = .identity
                }
                first.transform = .identity
            }
            let list = recorder.recording!.moveContents()
            let copy = c.recordingContext(size: size)
            list.draw(in: copy)
            c.translateBy(x: 3, y: 2)
            copy.recording!.moveContents().draw(in: c)
        }
        XCTAssertEqual(coverage(pixels), CGRect(x: 7, y: 6, width: 8, height: 8))
    }

    func testTextCoverageDistinguishesGlyphMasksAndImageQuads() throws {
        let device = try XCTUnwrap(makeGraphicsDeviceContext())
        let queue = try XCTUnwrap(device.renderQueue())
        let glyph = try XCTUnwrap(VVD.Image(width: 1, height: 1, pixelFormat: .rgba8,
            data: Data([128, 128, 128, 255])).makeTexture(commandQueue: queue))
        let image = try XCTUnwrap(VVD.Image(width: 1, height: 1, pixelFormat: .rgba8,
            data: Data([0, 0, 0, 0])).makeTexture(commandQueue: queue))
        typealias Vertex = ResolvedTextSource.Drawing.Vertex
        let vertices = [(8.0, 4.0), (16.0, 4.0), (8.0, 12.0),
            (8.0, 12.0), (16.0, 4.0), (16.0, 12.0)].map {
                Vertex(position: CGPoint(x: $0.0, y: $0.1), texcoord: (0.5, 0.5))
            }
        for mode in [GraphicsContext.BlendMode.copy, .clear] {
            for isImage in [false, true] {
                let batch = ResolvedTextSource.Drawing.Batch(texture: isImage ? image : glyph,
                    vertices: vertices, colorGlyphs: isImage, foregroundColor: nil, runIndex: 0)
                let drawing = GraphicsContext.TextDrawing(
                    contents: isImage ? .images([batch], []) : .glyphs([batch]), origin: .zero,
                    scale: 1, frame: full, snapOrigin: false, snappingOrigin: nil, clipBounds: false)
                for recorded in [false, true] {
                    let pixels = try render(device, recorded: recorded) { c in
                        c.fill(Path(full), with: .color(Color(.sRGB, red: 0, green: 1, blue: 0)))
                        c.blendMode = mode
                        c.draw(drawing, shading: .color(Color(.sRGB, red: 1, green: 0, blue: 0, opacity: 0.5)))
                    }
                    let expected = isImage ? [0, 0, 0, 0] : mode == .copy ? [64, 127, 0, 191] : [0, 127, 0, 127]
                    for (a, b) in zip(sample(pixels, 10, 6).map(Int.init), expected) {
                        XCTAssertLessThanOrEqual(abs(a - b), 1)
                    }
                    XCTAssertEqual(sample(pixels, 2, 2), [0, 255, 0, 255])
                }
            }
        }
    }

    @MainActor
    func testTransparentLayerCommandsComposeButEmptyAndZeroOpacityRemainNoOps() async throws {
        // ImageRenderer's CPU path has different pruning. These GPU controls
        // retain transparent, exterior and empty-clip drawing commands.
        try await withGraphicsTestDeviceContext { device in
            let queue = try XCTUnwrap(device.renderQueue())
            let resources = try XCTUnwrap(RenderDeviceResources.sharedInstance(commandQueue: queue))
            defer { withExtendedLifetime(resources) {} }
            let previous = appContext
            appContext = StyleTestAppContext(graphicsDeviceContext: device)
            defer { appContext = previous }
            for mode in [GraphicsContext.BlendMode.copy, .clear] {
                for scene in 0..<7 {
                    for recorded in [false, true] {
                        let pixels = try render(device, recorded: recorded) { c in
                            c.fill(Path(full), with: .color(Color(.sRGB, red: 0, green: 1, blue: 0)))
                            c.blendMode = mode
                            c.drawLayer { l in
                                switch scene {
                                case 0: break
                                case 1:
                                    l.opacity = 0
                                    l.fill(Path(full), with: .color(.red))
                                case 2:
                                    l.stroke(Path(CGRect(x: 8, y: 4, width: 8, height: 8)), with: .color(.clear), lineWidth: 2)
                                case 3:
                                    l.fill(Path(full), with: .linearGradient(Gradient(colors: [.clear, .clear]),
                                        startPoint: .zero, endPoint: CGPoint(x: 32, y: 0)))
                                case 4:
                                    l.draw(Text("M").foregroundStyle(.clear), in: full)
                                case 5:
                                    l.fill(Path(CGRect(x: 80, y: 4, width: 8, height: 8)), with: .color(.red))
                                default:
                                    l.clip(to: Path())
                                    l.fill(Path(full), with: .color(.red))
                                }
                            }
                        }
                        for y in 0..<24 {
                            for x in 0..<32 {
                                XCTAssertEqual(sample(pixels, x, y), scene >= 2 ? [0, 0, 0, 0] : [0, 255, 0, 255],
                                    "scene \(scene), recorded \(recorded)")
                            }
                        }
                    }
                }
            }
        }
    }
}
