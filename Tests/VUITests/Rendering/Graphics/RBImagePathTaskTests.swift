import Foundation
import VVD
import XCTest
@testable import VUI

final class RBImagePathTaskTests: GraphicsDeviceTestCase {
    private var retainedResources: RenderDeviceResources?
    private let viewport = CGRect(x: 0, y: 0, width: 24, height: 24)
    private let affine = CGAffineTransform(a: 0.875, b: 0.125, c: -0.125, d: 1, tx: 2.5, ty: -1.25)

    override func tearDown() async throws {
        retainedResources = nil
        try await super.tearDown()
    }

    private final class BitmapProvider: AnyImageProviderBox, @unchecked Sendable {
        let image: GraphicsImage
        init(_ image: GraphicsImage) { self.image = image }
        override func resolveImage(in context: GraphicsContext) -> VUI.Image.Resolved {
            VUI.Image.Resolved(image: image, decorative: true)
        }
    }

    private func bitmap(device: GraphicsDeviceContext, interpolation: VUI.Image.Interpolation = .none) throws -> VUI.Image {
        var bytes: [UInt8] = []
        for i in 0..<16 {
            let alpha = 64 + (i % 4) * 48
            let rgb = [32 + (i % 4) * 60, 24 + (i / 4) * 64, 224 - (i % 4) * 32 - (i / 4) * 16]
            bytes += rgb.map { UInt8($0 * alpha / 255) } + [UInt8(alpha)]
        }
        let bitmap = try XCTUnwrap(VVD.Image(width: 4, height: 4, pixelFormat: .rgba8, data: Data(bytes)))
        let texture = try XCTUnwrap(bitmap.makeTexture(commandQueue: XCTUnwrap(device.renderQueue())))
        var graphics = GraphicsImage(texture: texture, scale: 1)
        graphics.interpolation = interpolation
        return VUI.Image(provider: BitmapProvider(graphics))
    }

    private func draw(_ context: inout GraphicsContext, scene: Int, image: VUI.Image) {
        var path = Path()
        path.move(to: CGPoint(x: 3, y: 4))
        path.addCurve(to: CGPoint(x: 21, y: 20),
            control1: CGPoint(x: 22, y: 1), control2: CGPoint(x: 1, y: 23))
        path.addLine(to: CGPoint(x: 3, y: 21))
        path.closeSubpath()
        if scene >= 160 {
            path.move(to: CGPoint(x: 4, y: 8))
            path.addLine(to: CGPoint(x: 18, y: 9))
            path.addLine(to: CGPoint(x: 12, y: 21))
            path.closeSubpath()
        }
        context.opacity = scene < 160 ? 0.75 : 0.3333
        let source = scene < 160 || scene & 16 == 0 ? CGRect(x: 0, y: 0, width: 1, height: 1)
            : CGRect(x: 0.25, y: 0.125, width: 0.5, height: 0.75)
        context.fill(path, with: .tiledImage(image,
            origin: CGPoint(x: 1.25, y: 2.5), sourceRect: source, scale: 2),
            style: .init(eoFill: scene >= 160 && scene & 2 != 0,
                         antialiased: scene >= 160 && scene & 1 != 0))
    }

    private func configure(_ context: inout GraphicsContext, scene: Int) {
        if scene & 16 != 0 {
            context.clip(to: Path(CGRect(x: 6, y: 7, width: 10, height: 9)), style: .init(antialiased: false))
        }
        if scene & 4 != 0 { context.concatenate(affine) }
    }

    private func complete(_ commands: CommandBuffer) {
        let done = expectation(description: "Image Path GPU completion")
        commands.addCompletedHandler { _ in done.fulfill() }
        XCTAssertNoThrow(try commands.commit())
        wait(for: [done], timeout: 15)
    }

    func testPublicTiledImagePathAndReplay() throws {
        let device = try XCTUnwrap(self.device)
        let image = try bitmap(device: device)
        let lowImage = try bitmap(device: device, interpolation: .low)
        let url = try XCTUnwrap(Bundle.module.url(forResource: "image_path_task", withExtension: "zst"))
        let stream = OutputStream.toMemory()
        guard case .success = decompress(input: InputStream(url: url)!, output: stream, algorithm: .zstd) else {
            return XCTFail("Unable to decode complete Image Path fixtures")
        }
        let reference = try XCTUnwrap(stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data)
        XCTAssertEqual(reference.count, 224 * 2304)
        for scene in Array(stride(from: 33, to: 64, by: 2)) + Array(160..<224) {
            let image = scene >= 192 ? lowImage : image
            var outputs: [[UInt8]] = []
            for transport in 0..<3 {
                let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
                var context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                    viewport: viewport, contentOffset: .zero, contentScaleFactor: 1,
                    resolution: viewport.size, commandBuffer: commands))
                retainedResources = context.deviceResources
                context.clear(with: .clear)
                if transport < 2 { configure(&context, scene: scene) }
                func content(_ context: inout GraphicsContext) {
                    if scene & 8 != 0 {
                        context.drawLayer { draw(&$0, scene: scene, image: image) }
                    } else { draw(&context, scene: scene, image: image) }
                }
                if transport == 2 {
                    var recorder = context.recordingContext(size: viewport.size)
                    configure(&recorder, scene: scene)
                    draw(&recorder, scene: scene, image: image)
                    let contents = recorder.recording!.moveContents()
                    let layer = try XCTUnwrap(contents.rootLayer)
                    let item = try XCTUnwrap(layer.singleItem as? RBDisplayList.GenericItem<RBCoverage.Path, RBFill.Image>)
                    item.recording = nil
                    // Exercise the typed leaf without a frontend command. The
                    // two public paths above retain the real child/replay flow.
                    XCTAssertEqual(context.drawPreparedRoot(layer, recordsContentBounds: false), .rendered)
                    withExtendedLifetime(contents) {}
                } else if transport == 1 {
                    var recorder = context.recordingContext(size: viewport.size)
                    content(&recorder)
                    let contents = recorder.recording!.moveContents()
                    contents.draw(in: context)
                    XCTAssertNotNil(contents.rootLayer?.singleItem?.recording)
                } else { content(&context) }
                context.finish()
                complete(commands)
                let pixels = try readGraphicsRGBA8(context.backdrop, device: device, clampsRGBToAlpha: false)
                let expected = reference[scene * 2304..<(scene + 1) * 2304]
                let maximum = zip(pixels, expected).map { abs(Int($0) - Int($1)) }.max() ?? 0
                XCTAssertLessThanOrEqual(maximum, 2, "scene \(scene), transport \(transport)")
                print("IMAGE_PATH scene=\(scene) transport=\(transport) max=\(maximum)")
                outputs.append(pixels)
                if let folder = ProcessInfo.processInfo.environment["VUI_IMAGE_PATH_CAPTURE_DIRECTORY"] {
                    let directory = URL(fileURLWithPath: folder)
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    try Data(pixels).write(to: directory.appendingPathComponent("\(scene)-\(transport).rgba"))
                }
            }
            XCTAssertEqual(outputs[0], outputs[1], "replay scene \(scene)")
            XCTAssertEqual(outputs[0], outputs[2], "typed scene \(scene)")
        }
    }
    func testPreparedOperandsOutliveSourceAndScopedPaint() throws {
        let device = try XCTUnwrap(self.device)
        let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
        let context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
            viewport: viewport, contentOffset: .zero, contentScaleFactor: 1,
            resolution: viewport.size, commandBuffer: commands))
        retainedResources = context.deviceResources
        let frame = context.drawingBackend.renderFrame
        let pass = try XCTUnwrap(RBRenderPass(frame: frame, commandBuffer: commands,
            backdrop: context.backdrop, viewport: viewport, deviceResources: context.deviceResources,
            uploadBufferArena: context.uploadBufferArena, initialState: .clear, extraAttachments: [.coverage, .stencil]))
        let params = RBRenderParams(frame: frame, commandBuffer: commands,
            deviceResources: context.deviceResources, uploadBufferArena: context.uploadBufferArena,
            format: context.backdrop.pixelFormat, size: SIMD2(24, 24))
        let state = RBDisplayList.RenderState(frame: frame)
        state.params = params
        defer {
            pass.finish()
            XCTAssertTrue(state.finish())
            complete(commands)
        }
        let url = try XCTUnwrap(Bundle.module.url(forResource: "image_path_operands", withExtension: "json"))
        let references = try JSONDecoder().decode([Operand].self, from: Data(contentsOf: url))
        for expected in references {
            let retired = DispatchSemaphore(value: 0)
            weak var source: ImageTexture?
            func record() throws {
                let image = try bitmap(device: device, interpolation: expected.sampler == 1 ? .none : .low)
                let list = RBDisplayList(viewport: viewport)
                list.builder.heap.ownObject(RetirementCompletion(retired))
                var recorder = GraphicsContext(recording: list, environment: .init(),
                    inputs: .init(sceneResources: SceneResources(), viewport: viewport,
                        contentScaleFactor: 1, resourceCommandQueue: device.renderQueue()))
                configure(&recorder, scene: expected.scene)
                draw(&recorder, scene: expected.scene, image: image)
                let contents = recorder.recording!.moveContents()
                let item = try XCTUnwrap(contents.rootLayer?.singleItem as? RBDisplayList.GenericItem<RBCoverage.Path, RBFill.Image>)
                if case let .texture(resource) = item.fill.image.contents { source = resource }
                let projection = item.fill.transform, window = item.fill.window, tint = item.fill.tint
                XCTAssertTrue(item.prepare(state))
                pass.bounds = RBBounds(RBRect(expected.scene & 16 == 0 ? viewport
                    : CGRect(x: 6, y: 7, width: 10, height: 9)))
                pass.depth = 1
                let immediate = try XCTUnwrap(RBPathImmediateRenderer(coverage: item.coverage,
                    transform: item.transform, pass: pass, arena: context.uploadBufferArena))
                XCTAssertTrue(immediate.render(item.fill, transform: RBAffineTransform(item.transform),
                    alpha: Float(item.alpha), texture: try XCTUnwrap(state.preparedImage(for: item)), params: params))
                XCTAssertEqual(item.fill.transform, projection)
                XCTAssertEqual(item.fill.window, window)
                XCTAssertEqual(item.fill.tint, tint)
                XCTAssertNotNil(item.recording)
                withExtendedLifetime(contents) {}
            }
            try record()
            XCTAssertEqual(retired.wait(timeout: .now() + 5), .success)
            XCTAssertNil(source, "Frame commands must not retain the frontend Image source: \(expected.scene)")
            let op = try XCTUnwrap(pass.queue?.operations.last)
            XCTAssertEqual(op.state, SIMD2(expected.state[0], expected.state[1]))
            XCTAssertEqual(op.buffers.count, 1)
            XCTAssertEqual(op.buffers[0].length, 120)
            XCTAssertEqual(op.textures.count, 1)
            XCTAssertEqual(Int(op.textures[0].state), expected.sampler)
            XCTAssertEqual(pass.textureBindings[0].identifier, 0)
            XCTAssertEqual(pass.textureBindings[0].state, 0)
            let frameState = RBRenderQueue.EncoderState(device: frame.device,
                buffers: frame.bufferSnapshot, textures: frame.textureSnapshot)
            let texture = try XCTUnwrap(frameState.texture(at: op.textures[0].identifier))
            XCTAssertEqual(texture.texture.width, 4)
            XCTAssertEqual(texture.texture.height, 4)
            let buffer = try XCTUnwrap(frameState.buffer(at: op.buffers[0].identifier))
            var actual = Data(bytes: buffer.contents.advanced(by: op.buffers[0].offset), count: 120)
            if expected.scene & 4 == 0 {
                // A pixel center on a texel boundary must have the same
                // coordinate in the nearest and linear draws.
                let map = stride(from: 84, to: 116, by: 4).map { index in
                    actual.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: index, as: Float.self) }
                }
                XCTAssertEqual(map[0], 0.125)
                XCTAssertEqual(map[1], 0)
                XCTAssertEqual(map[2], 0)
                XCTAssertEqual(map[3], 0.125)
                XCTAssertEqual(map[6], 0)
                XCTAssertEqual(map[7], 0)
            }
            for index in 84..<116 { actual[index] = 0 }
            let hex = expected.globals
            let native = Data(stride(from: 0, to: hex.count, by: 2).map { offset in
                let start = hex.index(hex.startIndex, offsetBy: offset)
                return UInt8(hex[start..<hex.index(start, offsetBy: 2)], radix: 16)!
            })
            XCTAssertEqual(actual, native, "packet scene \(expected.scene)")
            print("IMAGE_PATH_OPERANDS scene=\(expected.scene) exact=\(actual == native)")
        }
        XCTAssertEqual(references.count, 80)
    }

    private final class RetirementCompletion {
        let signal: DispatchSemaphore
        init(_ signal: DispatchSemaphore) { self.signal = signal }
        deinit { signal.signal() }
    }

    private struct Operand: Decodable {
        let scene: Int
        let state: [UInt32]
        let globals: String
        let sampler: Int
    }

}
