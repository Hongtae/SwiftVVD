import XCTest
import VVD
@testable import VUI

final class GraphicsContextBitmapShadingTests: GraphicsDeviceTestCase {
    private enum Route: CaseIterable { case reference, direct, recorded, moved }

    private func upload(_ bytes: [UInt8], width: Int, height: Int, format: PixelFormat,
                        commands: CommandBuffer) throws -> Texture {
        let texture = try XCTUnwrap(commands.device.makeTexture(descriptor: .init(
            textureType: .type2D, pixelFormat: format, width: width, height: height,
            usage: [.renderTarget, .sampled, .copySource, .copyDestination])))
        let buffer = try XCTUnwrap(commands.device.makeBuffer(length: bytes.count,
            storageMode: .shared, cpuCacheMode: .writeCombined))
        let pointer = try XCTUnwrap(buffer.contents())
        bytes.withUnsafeBytes { pointer.copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
        buffer.flush()
        let copy = try XCTUnwrap(commands.makeCopyCommandEncoder())
        copy.copy(from: buffer, sourceOffset: .init(offset: 0, imageWidth: width, imageHeight: height),
            to: texture, destinationOffset: .init(layer: 0, level: 0, x: 0, y: 0, z: 0),
            size: .init(width: width, height: height, depth: 1))
        copy.endEncoding()
        return texture
    }

    private func batches(_ textures: [Texture], coincident: Bool) -> [ResolvedTextSource.Drawing.Batch] {
        [CGRect(x: 2.25, y: 3.75, width: 17.5, height: 16.25),
         coincident ? CGRect(x: 2.25, y: 3.75, width: 17.5, height: 16.25)
                    : CGRect(x: 8.5, y: 11.25, width: 16, height: 18.5)].enumerated().map { index, rect in
            typealias Vertex = ResolvedTextSource.Drawing.Vertex
            let a = Vertex(position: CGPoint(x: rect.minX, y: rect.minY), texcoord: (-0.125, -0.125))
            let b = Vertex(position: CGPoint(x: rect.maxX, y: rect.minY), texcoord: (1.125, -0.125))
            let c = Vertex(position: CGPoint(x: rect.minX, y: rect.maxY), texcoord: (-0.125, 1.125))
            let d = Vertex(position: CGPoint(x: rect.maxX, y: rect.maxY), texcoord: (1.125, 1.125))
            return .init(texture: textures[index], vertices: [a, b, c, c, b, d],
                colorGlyphs: false, foregroundColor: nil, runIndex: 0)
        }
    }

    // Keep the original full-target solid fill independent of the text shading
    // selector and its geometry helper. Coverage still uses the actual atlases,
    // original batch order, maximum blend and intermediate UNORM target.
    private func drawReference(_ drawing: GraphicsContext.TextDrawing,
                               color: VUI.Color.Resolved, in context: GraphicsContext) throws {
        guard case let .glyphs(batches) = drawing.contents else { XCTFail(); return }
        var rect = drawing.frame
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
        let mapping = CGAffineTransform(translationX: rect.minX + drawing.origin.x,
            y: rect.minY + drawing.origin.y).scaledBy(x: drawing.scale, y: drawing.scale)
            .concatenating(context.transform).concatenating(context.viewTransform)
        var source = context
        var resolved = color
        resolved.opacity *= Float(context.opacity)
        source.opacity = 1
        let pass = try XCTUnwrap(source.beginRenderPass(enableStencil: false))
        for batch in batches {
            let vertices = batch.vertices.map {
                _Vertex(position: Vector2($0.position).applying(mapping).float2,
                    texcoord: $0.texcoord, color: BackendColor.white.float4)
            }
            source.encodeDrawCommand(renderPass: pass, shader: .rcImage, stencil: .ignore,
                vertices: vertices, texture: batch.texture,
                blendState: BlendState(sourceBlendFactor: .one, destinationBlendFactor: .one,
                    blendOperation: .max, writeMask: .alpha))
        }
        let backend = VUI.Color(resolved).backendColor(in: context.environment)
        let alpha = Float(backend.a)
        let fill = (Float(backend.r) * alpha, Float(backend.g) * alpha, Float(backend.b) * alpha, alpha)
        let vertices: [_Vertex] = [(-1, -1), (-1, 1), (1, -1), (1, -1), (-1, 1), (1, 1)].map {
            _Vertex(position: $0, texcoord: (0, 0), color: fill)
        }
        source.encodeDrawCommand(renderPass: pass, shader: .vertexColor, stencil: .ignore,
            vertices: vertices, texture: nil, blendState: BlendState(
                sourceRGBBlendFactor: .destinationAlpha, sourceAlphaBlendFactor: .destinationAlpha))
        pass.end()
        source.drawSource()
        context.recordContentBounds(rect)
    }

    private struct Result {
        var pixels: [UInt8]
        var source: [UInt8]
        var bounds: CGRect
        var scissors: [[ScissorRect]]
        var passCount: Int
        var vertices: [[_Vertex]]
    }

    private func render(_ device: GraphicsDeviceContext, scene: Int, opacity: Float,
                        scale: CGFloat, route: Route) throws -> Result {
        let queue = try XCTUnwrap(device.renderQueue())
        let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(queue.makeCommandBuffer()))
        commands.captureVertices = true
        var environment = EnvironmentValues()
        environment.disableMSAA = scene % 2 == 0 && scene != 8
        let size = CGSize(width: 63, height: 47)
        var context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(),
            environment: environment, viewport: scene == 9
                ? CGRect(x: 3.25, y: 2.5, width: 54.5, height: 39.25) : CGRect(origin: .zero, size: size),
            contentOffset: scene == 4 ? CGPoint(x: 2.25, y: -1.5) : .zero,
            contentScaleFactor: scale, resolution: size, commandBuffer: commands))
        let backdrop = (0..<(63 * 47)).flatMap { index -> [UInt8] in
            [UInt8(truncatingIfNeeded: index * 71), UInt8(truncatingIfNeeded: index * 37),
             UInt8(truncatingIfNeeded: index * 13), scene % 2 == 0 ? 0 : UInt8(truncatingIfNeeded: index)]
        }
        context.renderTargets.backdrop = try upload(backdrop, width: 63, height: 47,
            format: .rgba8Unorm, commands: commands)
        let atlases = try [Array(UInt8(0)...UInt8(255)), Array((UInt8(0)...UInt8(255)).reversed())].map {
            try upload($0, width: 16, height: 16, format: .r8Unorm, commands: commands)
        }
        var frame = CGRect(x: 0.375, y: 0.25, width: 4, height: 5)
        switch scene {
        case 1: context.concatenate(.init(a: 0, b: 1, c: -1, d: 0, tx: 32, ty: 0))
        case 2: context.concatenate(.init(a: -1, b: 0, c: 0, d: 1, tx: 34.25, ty: 0.125))
        case 3: context.concatenate(.init(a: 1, b: 0.25, c: -0.4, d: 1, tx: 2.375, ty: -1.25))
        case 4:
            context.viewTransform = context.viewTransform.concatenating(
                .init(a: 0.8, b: 0.125, c: -0.25, d: 0.75, tx: 0.1, ty: -0.2))
        case 5: frame.origin = CGPoint(x: -13.75, y: -5.125)
        case 6: context.opacity = 0.37
        default: break
        }
        let color = VUI.Color.Resolved(colorSpace: .sRGBLinear,
            red: scene % 2 == 0 ? 0.217 : 0, green: 0.593, blue: 0.871, opacity: opacity)
        var drawing = GraphicsContext.TextDrawing(contents: .glyphs(batches(atlases, coincident: scene == 7)),
            origin: CGPoint(x: -0.375, y: 0.625), scale: 1, frame: frame,
            snapOrigin: scene % 2 == 0, snappingOrigin: CGPoint(x: 2.4, y: 3.6), clipBounds: false)
        for repetition in 0..<(scene == 8 ? 3 : 1) {
            if repetition != 0 {
                // Reuse the same source/composition targets after a copy writer
                // changes an existing atlas. Replay must read the current input.
                let replacement = try upload(Array(repeating: UInt8(47 * repetition), count: 256),
                    width: 16, height: 16, format: .r8Unorm, commands: commands)
                let copy = try XCTUnwrap(commands.makeCopyCommandEncoder())
                copy.copy(from: replacement, sourceOffset: .init(layer: 0, level: 0, x: 0, y: 0, z: 0),
                    to: atlases[0], destinationOffset: .init(layer: 0, level: 0, x: 0, y: 0, z: 0),
                    size: .init(width: 16, height: 16, depth: 1))
                copy.endEncoding()
                drawing = .init(contents: drawing.contents, origin: drawing.origin, scale: drawing.scale,
                    frame: drawing.frame.offsetBy(dx: 2.125, dy: 0), snapOrigin: drawing.snapOrigin,
                    snappingOrigin: drawing.snappingOrigin, clipBounds: drawing.clipBounds)
            }
            switch route {
            case .reference: try drawReference(drawing, color: color, in: context)
            case .direct: context.draw(drawing, shading: .color(VUI.Color(color)))
            case .recorded, .moved:
                let recording = context.recordingContext(size: CGSize(width: 128, height: 128))
                recording.draw(drawing, shading: .color(VUI.Color(color)))
                let items = try XCTUnwrap(recording.recording)
                XCTAssertEqual(items.items.count, 1)
                if route == .moved { items.moveContents().draw(in: context) }
                else { items.draw(in: context) }
            }
        }
        if scene == 8 {
            context.fill(Path(ellipseIn: CGRect(x: 8.25, y: 11.75, width: 12.5, height: 9.25)),
                with: .color(.red.opacity(0.37)))
        }
        context.bindingSet1.setTexture(atlases[1], binding: 0)
        context.bindingSet2.setTexture(context.sourceTexture, binding: 0)
        context.bindingSet2.setTexture(context.sourceTexture, binding: 1)
        let done = expectation(description: "GPU completed")
        commands.addCompletedHandler { _ in done.fulfill() }
        XCTAssertNoThrow(try commands.commit())
        wait(for: [done], timeout: 10)
        func read(_ texture: Texture) throws -> [UInt8] {
            let buffer = try XCTUnwrap(device.makeCPUAccessible(texture: texture))
            return Array(UnsafeRawBufferPointer(start: try XCTUnwrap(buffer.contents()),
                count: texture.width * texture.height * 4))
        }
        let pixels = try read(context.backdrop)
        if scene == 9 {
            // Neither the optimized path nor its full-quad reference may
            // replace pixels outside the receiving scissor.
            let viewport = context.viewport
            let left = Int(viewport.minX), top = Int(viewport.minY)
            let width = Int(size.width)
            let first = (0..<(width * Int(size.height))).first { index in
                let x = index % width, y = index / width
                if x >= left && x < left + Int(viewport.width) &&
                   y >= top && y < top + Int(viewport.height) { return false }
                let start = index * 4
                let channels = start..<(start + 4)
                return !pixels[channels].elementsEqual(backdrop[channels])
            }
            XCTAssertNil(first, "Changed a pixel outside the receiving viewport")
        }
        return Result(pixels: pixels, source: try read(context.sourceTexture),
            bounds: context.contentBoundingRect, scissors: commands.encoders.map(\.drawScissors),
            passCount: commands.descriptors.count, vertices: commands.encoders.first?.vertexDraws ?? [])
    }

    private func check(scenes: Range<Int>, opacities: [Float], scales: [CGFloat]) throws {
        let queue = try XCTUnwrap(device.renderQueue())
        let resources = try XCTUnwrap(RenderDeviceResources.sharedInstance(commandQueue: queue))
        defer { withExtendedLifetime(resources) {} }
        for scene in scenes {
            for scale in scales {
                for opacity in opacities {
                    let expected = try render(device, scene: scene, opacity: opacity, scale: scale, route: .reference)
                    for route in [Route.direct, .recorded, .moved] {
                        let actual = try render(device, scene: scene, opacity: opacity, scale: scale, route: route)
                        let label = "scene \(scene), scale \(scale), opacity \(opacity), \(route)"
                        for (name, a, b) in [("source", actual.source, expected.source),
                                             ("output", actual.pixels, expected.pixels)] {
                            let first = zip(a, b).enumerated().first { $0.element.0 != $0.element.1 }
                            XCTAssertNil(first, "\(label), \(name) first differing channel: \(String(describing: first))")
                        }
                        XCTAssertEqual(actual.bounds, expected.bounds, label)
                        XCTAssertEqual(actual.passCount, expected.passCount, label)
                        XCTAssertEqual(actual.vertices.count, 3, label)
                        XCTAssertEqual(expected.vertices.count, 3, label)
                        if actual.vertices.count == 3, expected.vertices.count == 3 {
                            for index in 0..<2 {
                                XCTAssertEqual(actual.vertices[index].withUnsafeBytes { Array($0) },
                                    expected.vertices[index].withUnsafeBytes { Array($0) }, label)
                            }
                            let fill = actual.vertices[2]
                            XCTAssertEqual(fill.count, 6, label)
                            let xs = fill.map { $0.position.0 }, ys = fill.map { $0.position.1 }
                            XCTAssertLessThan((xs.max()! - xs.min()!) * (ys.max()! - ys.min()!), 4, label)
                        }
                        XCTAssertEqual(actual.scissors.map { $0.map { [$0.x, $0.y, $0.width, $0.height] } },
                            expected.scissors.map { $0.map { [$0.x, $0.y, $0.width, $0.height] } }, label)
                    }
                }
            }
        }
    }

    func testTranslucentBitmapShadingPreservesWholeRGBAAndHiddenRGB() throws {
        try check(scenes: 0..<1, opacities: [0, 1 / 255, 0.37, 127 / 255, 216 / 255, 0.999], scales: [1, 1.5, 2])
    }

    func testBitmapCoveragePreservesEveryTranslucentFillAlphaByte() throws {
        try check(scenes: 0..<1, opacities: (0..<255).map { Float($0) / 255 }, scales: [1])
    }

    func testBitmapShadingPreservesOverlapPlacementAndRecordedOwnership() throws {
        try check(scenes: 1..<8, opacities: [0.37, 216 / 255], scales: [1, 1.5, 2])
    }

    func testBitmapShadingPreservesLateAtlasWritesTargetReuseAndFollowingDraws() throws {
        try check(scenes: 8..<10, opacities: [0.37, 216 / 255], scales: [1, 1.5, 2])
    }

    func testBitmapShadingBoundsRequireCompleteFiniteNormalizedCoverage() throws {
        let queue = try XCTUnwrap(device.renderQueue())
        let commands = try XCTUnwrap(queue.makeCommandBuffer())
        let context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: EnvironmentValues(),
            viewport: CGRect(x: 0, y: 0, width: 64, height: 32), contentOffset: .zero,
            contentScaleFactor: 1, resolution: CGSize(width: 64, height: 32), commandBuffer: commands))
        func vertex(_ x: Float, _ y: Float) -> _Vertex {
            _Vertex(position: (x, y), texcoord: (0, 0), color: (1, 1, 1, 1))
        }
        let batches = [[vertex(-0.5, 0.5)], [vertex(0.25, -0.25)]]
        let color = VUI.Color.Resolved(colorSpace: .sRGBLinear, red: 0.3, green: 0.6, blue: 0.9, opacity: 0.37)
        XCTAssertEqual(context.bitmapShadingBounds(batches, color: color),
            CGRect(x: -0.53125, y: -0.3125, width: 0.8125, height: 0.875))
        XCTAssertNil(context.bitmapShadingBounds(batches, color: nil))
        XCTAssertNil(context.bitmapShadingBounds([], color: color))
        XCTAssertNil(context.bitmapShadingBounds([[], []], color: color))
        for value: Float in [.nan, .infinity, -.infinity] {
            XCTAssertNil(context.bitmapShadingBounds(batches + [[vertex(value, 0)]], color: color))
            XCTAssertNil(context.bitmapShadingBounds(batches + [[vertex(0, value)]], color: color))
        }
        for value: Float in [-0.1, 1.1, .nan, .infinity] {
            var invalid = color
            invalid.linearRed = value
            XCTAssertNil(context.bitmapShadingBounds(batches, color: invalid))
            invalid = color
            invalid.opacity = value
            XCTAssertNil(context.bitmapShadingBounds(batches, color: invalid))
        }
        var opaque = color
        opaque.opacity = 1
        XCTAssertNil(context.bitmapShadingBounds(batches, color: opaque))
        XCTAssertEqual(context.bitmapShadingBounds([[vertex(-8, -8), vertex(8, 8)]], color: color),
            CGRect(x: -1, y: -1, width: 2, height: 2))
    }
}
