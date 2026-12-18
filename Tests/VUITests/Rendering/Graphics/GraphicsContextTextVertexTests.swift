import Foundation
import XCTest
import VVD
@testable import VUI

final class GraphicsContextTextVertexTests: XCTestCase {
    private typealias Batch = ResolvedTextSource.Drawing.Batch
    private typealias Vertex = ResolvedTextSource.Drawing.Vertex

    private final class GeometryTexture: Texture {
        private let currentRevision = TestTextureRevision()
        var revision: Revision { currentRevision.value }
        func markContentChanged() { currentRevision.advance() }

        let allocatedSize = 0
        let width = 8, height = 8, depth = 1, mipmapCount = 1, arrayLength = 1, sampleCount = 1
        let type = TextureType.type2D
        let pixelFormat = PixelFormat.r8Unorm
        let isTransient = false
        var device: GraphicsDevice { fatalError("Geometry preparation must not access the GPU") }
        func makeTextureView(pixelFormat: PixelFormat) -> Texture? {
            fatalError("Geometry preparation must not create texture views")
        }
    }

    private func context() -> GraphicsContext {
        let viewport = CGRect(x: 0, y: 0, width: 64, height: 48)
        return GraphicsContext(displayList: RBDisplayList(viewport: viewport),
            inputs: .init(sceneResources: SceneResources(), viewport: viewport,
                contentScaleFactor: 1, resourceCommandQueue: nil),
            backend: nil, environment: EnvironmentValues())
    }

    // Keep the original cross-module value route independent of the production
    // helper, including transform order, scalar conversions and final rounding.
    private func originalVertices(_ batches: [Batch], transform: CGAffineTransform,
                                  color: BackendColor, context: GraphicsContext) -> [[_Vertex]] {
        let color = color.float4
        let transform = transform.concatenating(context.transform).concatenating(context.viewTransform)
        return batches.map { batch in
            batch.vertices.map { vertex in
                _Vertex(position: Vector2(vertex.position).applying(transform).float2,
                    texcoord: vertex.texcoord, color: color)
            }
        }
    }

    private func bytes(_ vertices: [_Vertex]) -> [UInt8] {
        XCTAssertEqual(MemoryLayout<_Vertex>.size, 32)
        XCTAssertEqual(MemoryLayout<_Vertex>.stride, 32)
        return vertices.withUnsafeBytes { Array($0) }
    }

    private func inputBits(_ batches: [Batch]) -> [[UInt64]] {
        batches.map { batch in
            batch.vertices.flatMap { vertex in
                [Double(vertex.position.x).bitPattern, Double(vertex.position.y).bitPattern,
                 UInt64(vertex.texcoord.0.bitPattern), UInt64(vertex.texcoord.1.bitPattern)]
            }
        }
    }

    private func batches(_ points: [CGPoint]) -> [Batch] {
        let first = GeometryTexture(), second = GeometryTexture()
        let vertices = points.enumerated().map { index, point in
            Vertex(position: point, texcoord: (Float(index) * 0.125 - 0.25, Float(index) * -0.375))
        }
        return [
            .init(texture: first, vertices: [], colorGlyphs: false, foregroundColor: nil, runIndex: 3),
            .init(texture: first, vertices: vertices, colorGlyphs: false, foregroundColor: .red, runIndex: 7),
            .init(texture: second, vertices: vertices.reversed(), colorGlyphs: true,
                foregroundColor: .blue, runIndex: 11),
            .init(texture: first, vertices: [], colorGlyphs: true, foregroundColor: nil, runIndex: 15)
        ]
    }

    private func check(_ batches: [Batch], transform: CGAffineTransform, color: BackendColor,
                       context: GraphicsContext, label: String,
                       file: StaticString = #filePath, line: UInt = #line) {
        let originalInputs = inputBits(batches)
        let expected = originalVertices(batches, transform: transform, color: color, context: context)
        let actual = context.textVertices(batches: batches, transform: transform, color: color)
        XCTAssertEqual(actual.map(\.count), batches.map { $0.vertices.count }, label, file: file, line: line)
        XCTAssertEqual(actual.map(bytes), expected.map(bytes), label, file: file, line: line)
        XCTAssertEqual(inputBits(batches), originalInputs, label, file: file, line: line)
    }

    func testPreparedVerticesPreserveOriginalAffineBytesAndBatchOrder() {
        let transforms: [CGAffineTransform] = [
            .identity, .init(translationX: 0.375, y: -2.625), .init(scaleX: 2, y: 0.5),
            .init(a: 0, b: 1, c: -1, d: 0, tx: 32, ty: -0.25),
            .init(a: -1, b: 0, c: 0, d: 1, tx: 17.75, ty: 2.125),
            .init(a: 1.25, b: -0.375, c: 0.625, d: 0.75, tx: -8.125, ty: 13.5),
            .init(a: 0, b: 0, c: 0, d: 0, tx: 3.25, ty: -4.75)
        ]
        let colors: [BackendColor] = [.white, .clear,
            .init(r: 0.217, g: 0.593, b: 0.871, a: 0.37),
            .init(r: -0.5, g: 2.75, b: 0.125, a: 1)]
        let inputs = batches([.zero, .init(x: 1.125, y: -0.375), .init(x: -17.5, y: 32.25),
            .init(x: 16_777_217.125, y: -16_777_215.875)])
        for (localIndex, local) in transforms.enumerated() {
            for (contextIndex, matrix) in transforms.enumerated() {
                for (viewIndex, view) in transforms.enumerated() {
                    var context = context()
                    context.transform = matrix
                    context.viewTransform = view
                    for (colorIndex, color) in colors.enumerated() {
                        check(inputs, transform: local, color: color, context: context,
                            label: "local \(localIndex), context \(contextIndex), view \(viewIndex), color \(colorIndex)")
                    }
                }
            }
        }
        XCTAssertEqual(inputs.map(\.runIndex), [3, 7, 11, 15])
        XCTAssertEqual(inputs.map(\.colorGlyphs), [false, false, true, true])
        XCTAssertEqual(inputs.map(\.foregroundColor), [nil, .red, .blue, nil])
        XCTAssertTrue(inputs[0].texture === inputs[1].texture)
        XCTAssertFalse(inputs[1].texture === inputs[2].texture)
    }

    func testPreparedVerticesPreservePrecisionSignedZeroAndNonfinitePayloads() {
        let values: [Double] = [0, -0.0, Double.leastNonzeroMagnitude, -Double.leastNonzeroMagnitude,
            Double(Float.leastNonzeroMagnitude), Double(Float.greatestFiniteMagnitude),
            Double.greatestFiniteMagnitude, -Double.greatestFiniteMagnitude,
            1.nextUp, -1.nextDown, 16_777_217.125, -16_777_215.875,
            .infinity, -.infinity, Double(bitPattern: 0x7ff8_2468_1357_0000),
            Double(bitPattern: 0xfff8_1357_2468_0000), Double(bitPattern: 0x7ff0_0000_0000_0001)]
        var inputs = batches(values.flatMap { x in values.map { y in CGPoint(x: x, y: y) } })
        inputs[1].vertices[0].texcoord = (Float(bitPattern: 0x8000_0000), Float(bitPattern: 0x7fc0_1234))
        inputs[2].vertices[0].texcoord = (.infinity, -.infinity)
        let colors: [BackendColor] = [.white,
            .init(r: -0.0, g: .infinity, b: -.infinity, a: Double(bitPattern: 0x7ff8_1234_5678_0000))]
        let context = context()
        for (index, value) in values.enumerated() {
            for coefficient in 0..<6 {
                var transform = CGAffineTransform(a: 1.125, b: -0.375, c: 0.625, d: 0.875, tx: 0.25, ty: -0.5)
                switch coefficient {
                case 0: transform.a = CGFloat(value)
                case 1: transform.b = CGFloat(value)
                case 2: transform.c = CGFloat(value)
                case 3: transform.d = CGFloat(value)
                case 4: transform.tx = CGFloat(value)
                default: transform.ty = CGFloat(value)
                }
                for color in colors {
                    check(inputs, transform: transform, color: color, context: context,
                        label: "value \(index), coefficient \(coefficient)")
                }
            }
        }
    }

    func testPreparedVerticesKeepEmptyBatchesAndDoNotMutateSharedState() {
        let context = context()
        let state = context.storage.state
        let storage = context.storage
        check([], transform: .identity, color: .white, context: context, label: "no batches")
        check(batches([]), transform: .identity, color: .white, context: context, label: "empty batches")
        let inputs = batches([CGPoint(x: 3.25, y: -8.5)])
        var first = context.textVertices(batches: inputs, transform: .identity, color: .white)
        first[1][0].position.0 = 99
        first[2].removeAll()
        check(inputs, transform: .identity, color: .white, context: context, label: "independent results")
        XCTAssertTrue(context.storage === storage)
        XCTAssertEqual(context.storage.state, state)
        XCTAssertEqual(context.storage.shared.list.items.count, 0)
    }

    // The image-batch caller bypasses the solid glyph shading route. Compare
    // its complete source/output and uploaded bytes through direct and replayed
    // execution, using the original transform route as an independent oracle.
    func testColorImageBatchCallerPreservesOriginalPixelsAndRecordedVertices() throws {
        guard let device = makeGraphicsDeviceContext() else { throw XCTSkip("Graphics device unavailable") }
        let queue = try XCTUnwrap(device.renderQueue())
        let pixels = (0..<64).flatMap { index -> [UInt8] in
            let alpha = (index * 37) % 256
            return [UInt8(alpha / 2), UInt8(alpha / 3), UInt8(alpha), UInt8(alpha)]
        }
        let atlas = try XCTUnwrap(VVD.Image(width: 8, height: 8, pixelFormat: .rgba8,
            data: Data(pixels)).makeTexture(commandQueue: queue))
        let quads: [Batch] = [CGRect(x: -2.125, y: 1.375, width: 19.25, height: 17.5),
                            CGRect(x: 7.75, y: 5.625, width: 20.125, height: 23.25)].map { rect in
            let a = Vertex(position: .init(x: rect.minX, y: rect.minY), texcoord: (-0.125, -0.125))
            let b = Vertex(position: .init(x: rect.maxX, y: rect.minY), texcoord: (1.125, -0.125))
            let c = Vertex(position: .init(x: rect.minX, y: rect.maxY), texcoord: (-0.125, 1.125))
            let d = Vertex(position: .init(x: rect.maxX, y: rect.maxY), texcoord: (1.125, 1.125))
            return .init(texture: atlas, vertices: [a, b, c, c, b, d],
                colorGlyphs: true, foregroundColor: nil, runIndex: 0)
        }
        struct Result { var source: [UInt8]; var output: [UInt8]; var draws: [[UInt8]] }
        func render(scene: Int, scale: CGFloat, route: Int) throws -> Result {
            let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(queue.makeCommandBuffer()))
            commands.captureVertices = true
            let size = CGSize(width: 40, height: 36)
            var context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(),
                environment: EnvironmentValues(), viewport: CGRect(origin: .zero, size: size),
                contentOffset: .init(x: 0.375, y: -0.25), contentScaleFactor: scale,
                resolution: size, commandBuffer: commands))
            context.clear(with: BackendColor(r: 0.17, g: 0.43, b: 0.71, a: scene == 0 ? 0 : 0.63))
            if scene == 1 {
                context.transform = .init(a: 0, b: 1, c: -1, d: 0, tx: 34, ty: 0)
            } else if scene == 2 {
                context.transform = .init(a: -1, b: 0.125, c: 0.375, d: 0.875, tx: 32, ty: 1.25)
            }
            let drawing = GraphicsContext.TextDrawing(contents: .images(quads, []),
                origin: .init(x: -0.375, y: 0.625), scale: 1.125,
                frame: CGRect(x: 1.375, y: 0.625, width: 31, height: 30),
                snapOrigin: false, snappingOrigin: nil, clipBounds: false)
            if route == 0 {
                let transform = CGAffineTransform(translationX: drawing.frame.minX + drawing.origin.x,
                    y: drawing.frame.minY + drawing.origin.y).scaledBy(x: drawing.scale, y: drawing.scale)
                let vertices = originalVertices(quads, transform: transform, color: .white, context: context)
                let pass = try XCTUnwrap(context.beginRenderPass(enableStencil: false))
                for (batch, vertices) in zip(quads, vertices) {
                    context.encodeDrawCommand(renderPass: pass, shader: .image, stencil: .ignore,
                        vertices: vertices, texture: batch.texture, blendState: .premultipliedAlphaBlend)
                }
                pass.end()
                context.drawSource()
            } else if route == 1 {
                context.draw(drawing, shading: .color(.white))
            } else {
                let recording = context.recordingContext(size: size)
                recording.draw(drawing, shading: .color(.white))
                let contents = try XCTUnwrap(recording.recording)
                XCTAssertEqual(contents.items.count, 1)
                if route == 2 { contents.draw(in: context) }
                else { contents.moveContents().draw(in: context) }
            }
            let completed = expectation(description: "color image batch completion")
            commands.addCompletedHandler { _ in completed.fulfill() }
            XCTAssertNoThrow(try commands.commit())
            wait(for: [completed], timeout: 10)
            func read(_ texture: Texture) throws -> [UInt8] {
                let buffer = try XCTUnwrap(device.makeCPUAccessible(texture: texture))
                return Array(UnsafeRawBufferPointer(start: try XCTUnwrap(buffer.contents()),
                    count: texture.width * texture.height * 4))
            }
            return try Result(source: read(context.renderTargets.source), output: read(context.backdrop),
                draws: commands.encoders.flatMap(\.vertexDraws).map(bytes))
        }
        for scene in 0..<3 {
            for scale: CGFloat in [1, 2] {
                let reference = try render(scene: scene, scale: scale, route: 0)
                XCTAssertGreaterThan(reference.output.filter { $0 != 0 }.count, 0)
                for route in 1..<4 {
                    let actual = try render(scene: scene, scale: scale, route: route)
                    let label = "scene \(scene), scale \(scale), route \(route)"
                    XCTAssertEqual(actual.source, reference.source, label)
                    XCTAssertEqual(actual.output, reference.output, label)
                    XCTAssertEqual(actual.draws, reference.draws, label)
                }
            }
        }
    }
}
