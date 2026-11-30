import Foundation
import XCTest
import VVD
@testable import VUI

private let reviewSize = CGSize(width: 32, height: 24)
private let reviewFull = CGRect(origin: .zero, size: reviewSize)
private let reviewShape = CGRect(x: 8, y: 4, width: 8, height: 8)
private let reviewGreen = Color(.sRGB, red: 0, green: 1, blue: 0)
private func reviewRed(_ alpha: Double = 1) -> VUI.Color { Color(.sRGB, red: 1, green: 0, blue: 0, opacity: alpha) }
private struct ReviewScene {
    let name: String
    let paint: (inout GraphicsContext) -> Void
}
private func reviewScenes() -> [ReviewScene] {
    var scenes: [ReviewScene] = []
    let modes: [(String, GraphicsContext.BlendMode)] = [("copy", .copy), ("clear", .clear),
        ("sourceIn", .sourceIn), ("sourceOut", .sourceOut), ("destinationIn", .destinationIn),
        ("destinationAtop", .destinationAtop)]
    for (name, mode) in modes {
        for alpha in [0.0, 0.5, 1.0] {
            for clip in [false, true] {
                scenes.append(ReviewScene(name: "blend-\(name)-\(alpha)-clip\(clip)", paint: { c in
                    c.fill(Path(reviewFull), with: .color(reviewGreen))
                    if clip { c.clipToLayer(opacity: 0.5) { $0.fill(Path(reviewFull), with: .color(.white)) } }
                    c.blendMode = mode
                    c.fill(Path(reviewShape), with: .color(reviewRed(alpha)), style: FillStyle(antialiased: false))
                }))
            }
        }
    }
    for (name, matrix) in [("translate", CGAffineTransform(translationX: 4, y: 2)),
                            ("scale", CGAffineTransform(scaleX: 2, y: 1))] {
        scenes.append(ReviewScene(name: "projection-\(name)", paint: { c in
            c.addFilter(.projectionTransform(ProjectionTransform(matrix)))
            c.fill(Path(reviewShape), with: .color(reviewRed()), style: FillStyle(antialiased: false))
        }))
    }
    for (name, mode) in [("normal", GraphicsContext.BlendMode.normal), ("multiply", .multiply),
                          ("screen", .screen), ("copy", .copy)] {
        for (label, options) in [("group", GraphicsContext.ShadowOptions()),
                                  ("above", .shadowAbove), ("ungrouped", .disablesGroup)] {
            scenes.append(ReviewScene(name: "shadow-\(name)-\(label)", paint: { c in
                c.fill(Path(reviewFull), with: .color(reviewGreen))
                c.addFilter(.shadow(color: reviewRed(), radius: 0, x: 4, blendMode: mode, options: options))
                c.fill(Path(reviewShape), with: .color(Color(.sRGB, red: 0, green: 0, blue: 1, opacity: 0.5)), style: FillStyle(antialiased: false))
            }))
        }
    }
    for outer in [false, true] {
        for inverted in [false, true] {
            scenes.append(ReviewScene(name: "mask-filter-outer\(outer)-inverted\(inverted)", paint: { c in
                c.fill(Path(reviewFull), with: .color(reviewGreen))
                if outer { c.blendMode = .copy }
                c.drawLayer { l in
                    l.clipToLayer { mask in
                        if inverted { mask.addFilter(.shadow(color: .white, radius: 0, options: [.invertsAlpha, .shadowOnly])) }
                        else { mask.addFilter(.shadow(color: .white, radius: 0, x: -40, options: .shadowOnly)) }
                        mask.fill(Path(CGRect(x: 48, y: 4, width: 8, height: 8)), with: .color(.white))
                    }
                    l.fill(Path(reviewFull), with: .color(reviewRed()))
                }
            }))
        }
    }
    for mode in [GraphicsContext.BlendMode.copy, .clear] {
        for alpha in [0.0, 0.5] {
            scenes.append(ReviewScene(name: "layer-inner-\(mode.rawValue)-opacity\(alpha)", paint: { c in
                c.fill(Path(reviewFull), with: .color(reviewGreen))
                c.blendMode = .copy
                c.drawLayer { l in
                    l.blendMode = mode
                    l.opacity = alpha
                    l.fill(Path(reviewShape), with: .color(reviewRed()))
                }
            }))
        }
    }

    for destructive in [false, true] {
        scenes.append(ReviewScene(name: "mask-inside-shadow-copy\(destructive)", paint: { c in
            c.fill(Path(reviewFull), with: .color(reviewGreen))
            if destructive { c.blendMode = .copy }
            c.drawLayer { l in
                l.clipToLayer { mask in
                    mask.addFilter(.shadow(color: .white, radius: 0, x: 8, options: .shadowOnly))
                    mask.fill(Path(reviewShape), with: .color(.white))
                }
                l.fill(Path(CGRect(x: 18, y: 6, width: 4, height: 4)), with: .color(reviewRed()))
            }
        }))
    }
    for mode in [GraphicsContext.BlendMode.copy, .clear] {
        scenes.append(ReviewScene(name: "layer-transparent-inner-\(mode.rawValue)", paint: { c in
            c.fill(Path(reviewFull), with: .color(reviewGreen))
            c.blendMode = .copy
            c.drawLayer { l in
                l.blendMode = mode
                l.fill(Path(reviewShape), with: .color(reviewRed(0)))
            }
        }))
    }

    scenes.append(ReviewScene(name: "offscreen-shadow", paint: { c in
        c.addFilter(.shadow(color: reviewRed(), radius: 0, x: -40, options: .shadowOnly))
        c.fill(Path(CGRect(x: 48, y: 4, width: 8, height: 8)), with: .color(.white), style: FillStyle(antialiased: false))
    }))
    return scenes
}
final class GraphicsContextEffectCompositionTests: XCTestCase {
    private var device: GraphicsDeviceContext!
    override func setUpWithError() throws {
        device = try XCTUnwrap(makeGraphicsDeviceContext())
        _ = RenderDeviceResources.cache(in: device)
    }
    override func tearDownWithError() throws { device = nil }

    private func render(_ scene: String, recorded: Bool) throws -> [UInt8] {
        let paint = try XCTUnwrap(reviewScenes().first { $0.name == scene }).paint
        return try render(recorded: recorded, paint: paint)
    }
    private func render(recorded: Bool, paint: (inout GraphicsContext) -> Void) throws -> [UInt8] {
        let device = try XCTUnwrap(device)
        let queue = try XCTUnwrap(device.renderQueue())
        let commands = try XCTUnwrap(queue.makeCommandBuffer())
        var c = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
            viewport: reviewFull, contentOffset: .zero, contentScaleFactor: 1,
            resolution: reviewSize, commandBuffer: commands))
        c.clear(with: .clear)
        if recorded {
            var recorder = c.recordingContext(size: reviewSize)
            paint(&recorder)
            recorder.recording!.moveContents().draw(in: c)
        } else { paint(&c) }
        let done = expectation(description: "Review readback")
        commands.addCompletedHandler { _ in done.fulfill() }
        XCTAssertNoThrow(try commands.commit())
        wait(for: [done], timeout: 10)
        let bytes = try readGraphicsRGBA8(c.backdrop, device: device)
        return bytes
    }
    private func sample(_ bytes: [UInt8], _ x: Int, _ y: Int) -> [Int] {
        Array(bytes[(y*32+x)*4..<(y*32+x)*4+4]).map(Int.init)
    }
    private func matches(_ actual: [Int], _ expected: [Int]) -> Bool {
        zip(actual, expected).allSatisfy { abs($0 - $1) <= 1 }
    }
    private func assertPixel(_ scene: String, point: (Int,Int), expected: [Int],
                             file: StaticString = #filePath, line: UInt = #line) throws {
        for recorded in [false, true] {
            let bytes = try render(scene, recorded: recorded)
            let actual = sample(bytes, point.0, point.1)
            XCTAssertTrue(matches(actual, expected),
                "\(scene), recorded \(recorded): RGBA \(actual), expected \(expected)", file: file, line: line)
        }
    }
    func testPorterDuffTransparentSourceAndFractionalClip() throws {
        for mode in ["sourceIn", "sourceOut", "destinationIn", "destinationAtop"] {
            for alpha in [0.0, 0.5, 1.0] {
                for clipped in [false, true] {
                    let coverage = clipped ? 0.5 : 1.0
                    let retained = 1 - coverage
                    let red = mode == "sourceIn" ? alpha * coverage : 0
                    let green = ["destinationIn", "destinationAtop"].contains(mode)
                        ? alpha * coverage + retained : retained
                    let expected = [Int((red*255).rounded()), Int((green*255).rounded()), 0, Int(((red+green)*255).rounded())]
                    try assertPixel("blend-\(mode)-\(alpha)-clip\(clipped)", point: (10,6), expected: expected)
                }
            }
        }
    }
    func testProjectionTransformsUsePointCoordinatesAndForwardScale() throws {
        try assertPixel("projection-translate", point: (14,8), expected: [255,0,0,255])
        try assertPixel("projection-scale", point: (24,8), expected: [255,0,0,255])
    }
    func testSingularProjectionProducesTransparentOutputIncludingLayerCopy() throws {
        for recorded in [false, true] {
            for layer in [false, true] {
                let pixels = try render(recorded: recorded) { c in
                    let paint: (inout GraphicsContext) -> Void = { child in
                        child.addFilter(.projectionTransform(ProjectionTransform(CGAffineTransform(scaleX: 0, y: 1))))
                        child.fill(Path(reviewShape), with: .color(reviewRed()))
                    }
                    if layer {
                        c.fill(Path(reviewFull), with: .color(reviewGreen))
                        c.blendMode = .copy
                        c.drawLayer(content: paint)
                    } else { paint(&c) }
                }
                XCTAssertTrue(pixels.allSatisfy { $0 == 0 }, "layer \(layer), recorded \(recorded)")
            }
        }
    }
    func testShadowAboveUsesSelectedBlendMode() throws {
        try assertPixel("shadow-multiply-above", point: (14,6), expected: [64,64,64,255])
        try assertPixel("shadow-screen-above", point: (14,6), expected: [128,64,128,255])
    }
    func testClearOnlyLayerPreservesParentDestination() throws {
        try assertPixel("layer-inner-16-opacity0.5", point: (2,2), expected: [0,255,0,255])
    }
    func testClearLayerPruningPreservesIndependentShadowContribution() throws {
        for recorded in [false, true] {
            for i in 0..<5 {
                let pixels = try render(recorded: recorded) { c in
                    c.fill(Path(reviewFull), with: .color(reviewGreen))
                    c.blendMode = .copy
                    c.drawLayer { l in
                        l.blendMode = .clear
                        switch i {
                        case 0: l.addFilter(.colorMultiply(.white))
                        case 1: l.addFilter(.shadow(color: reviewRed(), radius: 0, x: 4))
                        case 2: l.addFilter(.shadow(color: reviewRed(), radius: 0, x: 4, options: .shadowOnly))
                        case 3: l.addFilter(.shadow(color: reviewRed(), radius: 0, x: 4, options: .disablesGroup))
                        default: l.addFilter(.shadow(color: reviewRed(), radius: 0, x: 4, options: [.disablesGroup, .shadowAbove]))
                        }
                        l.fill(Path(reviewShape), with: .color(.white))
                    }
                }
                XCTAssertEqual(sample(pixels,2,2), i < 2 ? [0,255,0,255] : [0,0,0,0], "style \(i), recorded \(recorded)")
                XCTAssertEqual(sample(pixels,18,6), i < 2 ? [0,255,0,255] : [255,0,0,255], "style \(i), recorded \(recorded)")
                if i == 3 { XCTAssertEqual(sample(pixels,14,6), [0,0,0,0]) }
            }
        }
    }
    func testFilteredClipCoverageSurvivesLayerComposition() throws {
        try assertPixel("mask-inside-shadow-copyfalse", point: (20,8), expected: [255,0,0,255])
        try assertPixel("mask-inside-shadow-copytrue", point: (20,8), expected: [255,0,0,255])
    }
    func testOffscreenSourceCanCastShadowInsideViewport() throws {
        try assertPixel("offscreen-shadow", point: (10,6), expected: [255,0,0,255])
    }

    func testProjectionUsesCapturedStyleCoordinates() throws {
        let expected = [CGRect(x:8,y:2,width:8,height:4), CGRect(x:2,y:8,width:4,height:4),
                        CGRect(x:4,y:2,width:8,height:4), CGRect(x:8,y:4,width:4,height:4)]
        for recorded in [false, true] {
            for i in 0..<4 {
                let pixels = try render(recorded: recorded) { c in
                    if i == 0 { c.scaleBy(x: 2, y: 1) }
                    if i == 1 { c.translateBy(x: 8, y: 4); c.rotate(by: .degrees(90)) }
                    c.addFilter(.projectionTransform(ProjectionTransform(CGAffineTransform(translationX: 4, y: 2))))
                    if i == 2 { c.scaleBy(x: 2, y: 1) }
                    if i == 3 { c.translateBy(x: 4, y: 2) }
                    c.fill(Path(CGRect(x:0,y:0,width:4,height:4)), with: .color(.white), style: FillStyle(antialiased: false))
                }
                var bounds = CGRect.null
                for index in 0..<768 where pixels[index*4+3] != 0 {
                    bounds = bounds.union(CGRect(x:index%32,y:index/32,width:1,height:1))
                }
                XCTAssertEqual(bounds, expected[i], "style \(i), recorded \(recorded)")
            }
        }
    }

    func testClipBoundsIncludeFilterOutputInLiveAndRecordedContexts() throws {
        let expected = [CGRect(x:16,y:4,width:8,height:8), CGRect(x:8,y:4,width:16,height:8),
                        CGRect(x:2,y:0,width:20,height:18), reviewFull,
                        CGRect(x:16,y:4,width:8,height:8), reviewShape]
        for recorded in [false, true] {
            for i in 0..<6 {
                let pixels = try render(recorded: recorded) { c in
                    c.clipToLayer { l in
                        switch i {
                        case 0: l.addFilter(.shadow(color: .white, radius: 0, x: 8, options: .shadowOnly))
                        case 1: l.addFilter(.shadow(color: .white, radius: 0, x: 8))
                        case 2: l.addFilter(.blur(radius: 2))
                        case 3: l.addFilter(.shadow(color: .white, radius: 0, options: [.shadowOnly, .invertsAlpha]))
                        case 4: l.addFilter(.projectionTransform(ProjectionTransform(CGAffineTransform(translationX: 8, y: 0))))
                        default: break
                        }
                        l.fill(Path(reviewShape), with: .color(.white))
                    }
                    XCTAssertEqual(c.clipBoundingRect, expected[i], "style \(i), recorded \(recorded)")
                    c.fill(Path(reviewFull), with: .color(.white))
                }
                if i == 3 {
                    var reference = [UInt8](repeating: 255, count: 32 * 24 * 4)
                    for y in 4..<12 {
                        for x in 8..<16 {
                            let first = 4 * (y * 32 + x)
                            reference.replaceSubrange(first..<first + 4, with: [0, 0, 0, 0])
                        }
                    }
                    for (x, y) in [(7, 3), (16, 3), (7, 12), (16, 12)] {
                        let first = 4 * (y * 32 + x)
                        reference.replaceSubrange(first..<first + 4, with: [215, 215, 215, 215])
                    }
                    let peak = zip(reference, pixels).map { abs(Int($0) - Int($1)) }.max() ?? 0
                    XCTAssertEqual(pixels.count, reference.count)
                    XCTAssertLessThanOrEqual(peak, 2, "inverted shadow, recorded \(recorded)")
                }
            }
        }
    }

    func testExtendedInputPreservesBackdropOpacityAndFinalMasks() throws {
        for recorded in [false, true] {
            for sourceX: CGFloat in [-24, -4, 48] {
                for mask in 0..<3 {
                    let pixels = try render(recorded: recorded) { c in
                        c.fill(Path(reviewFull), with: .color(reviewGreen))
                        if mask == 1 { c.clip(to: Path(CGRect(x:8,y:4,width:4,height:8))) }
                        if mask == 2 { c.clipToLayer(opacity: 0.5) { $0.fill(Path(reviewFull), with: .color(.white)) } }
                        c.opacity = 0.5
                        c.addFilter(.shadow(color: reviewRed(), radius: 0, x: 8-sourceX, options: .shadowOnly))
                        c.fill(Path(CGRect(x:sourceX,y:4,width:8,height:8)), with: .color(.white))
                    }
                    let expected = mask == 2 ? [64,191,0,255] : [128,127,0,255]
                    XCTAssertTrue(matches(sample(pixels,10,6), expected), "mask \(mask), x \(sourceX), recorded \(recorded)")
                    XCTAssertEqual(sample(pixels,2,2), [0,255,0,255])
                    if mask == 1 { XCTAssertEqual(sample(pixels,14,6), [0,255,0,255]) }
                }
            }
        }
    }

    func testExtendedTextureStrokeAndGlyphInputsAtScaledCroppedViewport() throws {
        let queue = try XCTUnwrap(device.renderQueue())
        let texture = try XCTUnwrap(VVD.Image(width: 1, height: 1, pixelFormat: .rgba8,
            data: Data([255, 255, 255, 255])).makeTexture(commandQueue: queue))
        let source = CGRect(x: 48, y: 4, width: 8, height: 8)
        typealias Vertex = ResolvedTextSource.Drawing.Vertex
        let vertices = [(48.0, 4.0), (56.0, 4.0), (48.0, 12.0),
            (48.0, 12.0), (56.0, 4.0), (56.0, 12.0)].map {
                Vertex(position: CGPoint(x: $0.0, y: $0.1), texcoord: (0.5, 0.5))
            }
        let batch = ResolvedTextSource.Drawing.Batch(texture: texture, vertices: vertices,
            colorGlyphs: false, foregroundColor: nil, runIndex: 0)
        let drawing = GraphicsContext.TextDrawing(contents: .glyphs([batch]), origin: .zero,
            scale: 1, frame: reviewFull, snapOrigin: false, snappingOrigin: nil, clipBounds: false)
        for recorded in [false, true] {
            for projection in [false, true] {
                for kind in 0..<4 {
                    let commands = try XCTUnwrap(queue.makeCommandBuffer())
                    var context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                        viewport: CGRect(x: 8, y: 8, width: 64, height: 48), contentOffset: CGPoint(x: -3, y: -2),
                        contentScaleFactor: 2, resolution: CGSize(width: 80, height: 64), commandBuffer: commands))
                    context.clear(with: .green)
                    let paint: (inout GraphicsContext) -> Void = { c in
                        c.clipToLayer(opacity: 0.5) { $0.fill(Path(reviewFull), with: .color(.white)) }
                        c.addFilter(projection
                            ? .projectionTransform(ProjectionTransform(CGAffineTransform(translationX: -40, y: 0)))
                            : .shadow(color: .white, radius: 0, x: -40, options: .shadowOnly))
                        switch kind {
                        case 0: c.fill(Path(source), with: .color(.white))
                        case 1: c.stroke(Path(source), with: .color(.white), lineWidth: 4)
                        case 2: c.draw(c.resolve(VUI.Image(decorative: texture, scale: 1)), in: source)
                        default: c.draw(drawing, shading: .color(.white))
                        }
                    }
                    if recorded {
                        var recorder = context.recordingContext(size: reviewSize)
                        paint(&recorder)
                        recorder.recording!.moveContents().draw(in: context)
                    } else { paint(&context) }
                    let done = expectation(description: "Scaled cropped effect readback")
                    commands.addCompletedHandler { _ in done.fulfill() }
                    XCTAssertNoThrow(try commands.commit())
                    wait(for: [done], timeout: 10)
                    let staging = try XCTUnwrap(device.makeCPUAccessible(texture: context.backdrop))
                    let pixels = UnsafeRawBufferPointer(start: try XCTUnwrap(staging.contents()), count: 80 * 64 * 4)
                    let offset = (16 * 80 + 18) * 4
                    XCTAssertTrue(matches(pixels[offset..<offset+4].map(Int.init), [128,255,128,255]),
                        "kind \(kind), projection \(projection), recorded \(recorded): \(Array(pixels[offset..<offset+4]))")
                    let exterior = (12 * 80 + 60) * 4
                    XCTAssertEqual(Array(pixels[exterior..<exterior+4]), [0,255,0,255])
                }
            }
        }
    }
}
