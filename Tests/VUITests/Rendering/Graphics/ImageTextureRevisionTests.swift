import Foundation
import VVD
import XCTest
@testable import VUI

final class ImageTextureRevisionTests: GraphicsDeviceTestCase {
    private func makeSource(format: PixelFormat = .bgra8Unorm, side: Int = 64) throws -> Texture {
        try XCTUnwrap(device.device.makeTexture(descriptor: .init(
            textureType: .type2D, pixelFormat: format, width: side, height: side,
            usage: [.sampled, .renderTarget, .pixelFormatView])))
    }

    private func submit(_ commands: CommandBuffer) throws {
        let completed = expectation(description: "Texture contents available")
        commands.addCompletedHandler { _, error in
            XCTAssertNil(error)
            completed.fulfill()
        }
        try commands.commit()
        wait(for: [completed], timeout: 10)
    }

    private func clear(_ source: Texture, to color: AnyColor, on queue: CommandQueue) throws {
        let commands = try XCTUnwrap(queue.makeCommandBuffer())
        let pass = try XCTUnwrap(commands.makeRenderCommandEncoder(descriptor: .init(
            colorAttachments: [.init(renderTarget: source, loadAction: .clear,
                                     storeAction: .store, clearColor: color)])))
        pass.endEncoding()
        try submit(commands)
    }

    func testPublishedContentsReplacePreparedLevelsAcrossDrawingRoutes() throws {
        let target = try DrawingOrderTarget(device)
        let texture = try makeSource()
        let image = VUI.Image(decorative: texture, scale: 1)
        let cases: [(VUI.Image.Interpolation, Int)] = [
            (.low, 16), (.medium, 16), (.high, 30), (.high, 8)
        ]
        for route in DrawingOrderTarget.Route.allCases {
            for channel in [0, 1] {
                let color = channel == 0
                    ? AnyColor(1, 0, 0, 1, colorSpace: SRGB.descriptor)
                    : AnyColor(0, 1, 0, 1, colorSpace: SRGB.descriptor)
                try clear(texture, to: color, on: target.queue)
                texture.markContentChanged()
                XCTAssertEqual(image, VUI.Image(decorative: texture, scale: 1))
                for (quality, side) in cases {
                    let pixels = try target.render(route) {
                        $0.draw(image.interpolation(quality),
                                in: CGRect(x: 0, y: 0, width: side, height: side))
                    }
                    let mismatches = (0..<(side * side)).filter { i in
                        let offset = ((i / side) * 32 + i % side) * 4
                        return pixels[offset + channel] != 255 || pixels[offset + 1 - channel] != 0 ||
                            pixels[offset + 2] != 0 || pixels[offset + 3] != 255
                    }
                    XCTAssertEqual(mismatches.count, 0,
                                   "\(route) \(quality) \(side)px, channel \(channel), first \(pixels.prefix(4))")
                }
            }
        }
    }

    func testNewSourcesIgnoreExpiredImageIdentities() throws {
        let owner = RBDevice(device: device.device)
        try owner.rbDevice.withQueueContext {
            var observations = RBRenderFrame.ImageRevisions()
            // Leave weak cache entries until the next collection. The allocator
            // may reuse any of their addresses for the second group.
            func registerSources() throws -> [RBTextureCache] {
                let sources = try (0..<32).map { _ in try makeSource() }
                return try sources.map { source in
                    observations.record(source)
                    return try XCTUnwrap(owner.rbDevice.textureCache(source, create: true))
                }
            }
            let old = try registerSources()
            XCTAssertTrue(old.allSatisfy { $0.source == nil })
            let replacements = try (0..<32).map { _ in try makeSource(side: 96) }
            for texture in replacements {
                XCTAssertNil(owner.rbDevice.textureCache(texture, create: false))
                let cache = try XCTUnwrap(owner.rbDevice.textureCache(texture, create: true))
                XCTAssertTrue(cache.source === texture)
                XCTAssertEqual(cache.size, SIMD2(96, 96))
                var frame = observations
                frame.record(texture)
                XCTAssertFalse(frame.hasChanges)
                texture.markContentChanged()
                XCTAssertTrue(frame.hasChanges)
            }
        }
    }

    func testPublicationPreservesAliasesAndFrameOwnershipOfPreviousCopies() throws {
        let queue = try XCTUnwrap(device.renderQueue())
        let source = try makeSource()
        let wide = try makeSource(format: .rgba16Unorm)
        let color = AnyColor(0, 1, 0, 1, colorSpace: SRGB.descriptor)
        try clear(source, to: color, on: queue)
        try clear(wide, to: color, on: queue)
        let commands = try XCTUnwrap(queue.makeCommandBuffer())
        let context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(),
            environment: .init(), viewport: CGRect(x: 0, y: 0, width: 16, height: 16),
            contentOffset: .zero, contentScaleFactor: 1, resolution: CGSize(width: 16, height: 16),
            commandBuffer: commands))
        let frame = context.drawingBackend.renderFrame
        let params = RBRenderParams(frame: frame, commandBuffer: commands,
            deviceResources: context.deviceResources, uploadBufferArena: context.uploadBufferArena,
            format: .rgba8Unorm, size: SIMD2(16, 16), workingColorSpace: .linearSRGB)
        try frame.withQueueContext {
            let cache = try XCTUnwrap(frame.device.textureCache(source, create: true))
            let other = try XCTUnwrap(frame.device.textureCache(wide, colorSpace: .sRGB, create: true))
            let convert = RBTextureCache.Params(color: .linearSRGB, flags: 40)
            let reduce = RBTextureCache.Params(color: .sRGB, level: 2)
            let alias = try XCTUnwrap(cache.prepare(source, request: convert, params: params))
            let base = try XCTUnwrap(cache.resource)
            XCTAssertTrue(alias.parent === base)
            let copy = try XCTUnwrap(other.prepare(wide, request: convert, params: params))
            XCTAssertFalse(copy.isView)
            let level = try XCTUnwrap(cache.prepare(source, request: reduce, params: params))
            XCTAssertEqual(level.texture.width, 16)
            let originalID = frame.textureID(level)
            XCTAssertTrue(cache.prepare(source, request: reduce, params: params) === level)

            // Publish without modifying storage still referenced by this recording.
            alias.texture.markContentChanged()
            let next = try XCTUnwrap(cache.prepare(source, request: reduce, params: params))
            XCTAssertFalse(next === level)
            XCTAssertNotEqual(frame.textureID(next), originalID)
            XCTAssertTrue(cache.resource === base)
            XCTAssertTrue(cache.prepare(source, request: convert, params: params) === alias)
            XCTAssertTrue(other.prepare(wide, request: convert, params: params) === copy)
            wide.markContentChanged()
            let converted = try XCTUnwrap(other.prepare(wide, request: convert, params: params))
            XCTAssertFalse(converted === copy)
            XCTAssertTrue(cache.prepare(source, request: reduce, params: params) === next)
            let table = RBRenderQueue.EncoderState(device: frame.device, textures: frame.textureSnapshot)
            XCTAssertTrue(table.texture(at: originalID) === level)
            XCTAssertGreaterThan(level.ownerCount, 0)
        }
        context.finish()
        try submit(commands)
        XCTAssertFalse(frame.hasInvalidResults)
    }

    private struct Images: View {
        let left: Texture
        let right: Texture
        let evaluations: MutableBox<Int>

        var body: some View {
            let _ = evaluations.value += 1
            HStack(spacing: 0) {
                VUI.Image(decorative: left, scale: 1).resizable().interpolation(.high)
                    .frame(width: 16, height: 16)
                VUI.Image(right, scale: 1, label: Text("Right")).resizable()
                    .frame(width: 16, height: 16)
            }
        }
    }

    func testOnDemandViewReusesItsBodyAndTracksOnlyPresentedTextures() throws {
        let previous = appContext
        appContext = StyleTestAppContext(graphicsDeviceContext: device)
        defer { appContext = previous }
        let queue = try XCTUnwrap(device.renderQueue())
        let left = try makeSource()
        let view = try XCTUnwrap(left.makeTextureView(pixelFormat: left.pixelFormat))
        XCTAssertNotEqual(view.revision.textureID, left.revision.textureID)
        let right = try makeSource()
        let red = AnyColor(1, 0, 0, 1, colorSpace: SRGB.descriptor)
        let green = AnyColor(0, 1, 0, 1, colorSpace: SRGB.descriptor)
        try clear(left, to: red, on: queue)
        try clear(right, to: green, on: queue)
        let evaluations = MutableBox(0)
        let controller = WindowController(
            content: Images(left: view, right: right, evaluations: evaluations),
            scene: WindowKey(namespace: .app, sceneID: SceneID(Self.self)))
        controller.baseConfiguration.drawEveryFrames = false
        let bounds = CGRect(x: 0, y: 0, width: 32, height: 16)
        let inputs = GraphicsContext.DrawingInputs(sceneResources: controller.sceneResources,
            viewport: bounds, contentScaleFactor: 1, resourceCommandQueue: queue)
        var tick: UInt64 = 0
        var presented: RBRenderFrame.ImageRevisions?

        // Use the window's recording and execution path with a readable
        // offscreen destination in place of swap-chain presentation.
        func advance() throws -> [UInt8]? {
            var surface: RenderBackend.Surface?
            let interval = 1.0 / 60
            controller.updateFrame(tick: tick, delta: interval,
                date: controller.date.addingTimeInterval(interval),
                contentSize: bounds.size,
                shouldDrawFrame: tick == 0 || presented?.hasChanges == true
            ) { request, draw in
                switch request {
                case .resources:
                    draw(GraphicsContext(recording: RBDisplayList(viewport: bounds),
                                         environment: .init(), inputs: inputs))
                case .drawing:
                    XCTAssertNil(surface)
                    surface = RenderBackend.Surface(inputs: inputs, environment: .init(), draw: draw)
                }
            }
            tick += 1
            guard let surface else { return nil }
            let commands = try XCTUnwrap(queue.makeCommandBuffer())
            let context = try XCTUnwrap(GraphicsContext(sceneResources: controller.sceneResources,
                environment: .init(), viewport: bounds, contentOffset: .zero, contentScaleFactor: 1,
                resolution: bounds.size, commandBuffer: commands))
            let frame = context.drawingBackend.renderFrame
            frame.imageRevisions = .init()
            context.clear(with: .clear)
            surface.draw(in: context)
            context.finish()
            try submit(commands)
            presented = frame.imageRevisions
            return try readGraphicsRGBA8(context.backdrop, device: device)
        }

        func verify(_ output: [UInt8]?, left: [UInt8], right: [UInt8]) throws {
            let pixels = try XCTUnwrap(output)
            let row = Array(repeating: left, count: 16) + Array(repeating: right, count: 16)
            let expected = Array(repeating: row.flatMap { $0 }, count: 16).flatMap { $0 }
            XCTAssertEqual(pixels.count, expected.count)
            XCTAssertNil(zip(pixels, expected).enumerated().first { $0.element.0 != $0.element.1 })
        }

        let r: [UInt8] = [255, 0, 0, 255]
        let g: [UInt8] = [0, 255, 0, 255]
        try verify(advance(), left: r, right: g)
        for _ in 0..<3 { _ = try advance() }
        let settled = evaluations.value
        XCTAssertGreaterThan(settled, 0)
        let otherWindow = try XCTUnwrap(presented)
        try clear(left, to: green, on: queue)
        for _ in 0..<60 { XCTAssertNil(try advance()) }
        left.markContentChanged()
        left.markContentChanged()
        XCTAssertTrue(otherWindow.hasChanges)
        try verify(advance(), left: g, right: g)
        XCTAssertTrue(otherWindow.hasChanges)
        XCTAssertNil(try advance())
        try clear(right, to: red, on: queue)
        right.markContentChanged()
        try verify(advance(), left: g, right: r)
        XCTAssertNil(try advance())
        XCTAssertEqual(evaluations.value, settled)

        let replacement = try makeSource()
        try clear(replacement, to: red, on: queue)
        controller.replaceStaticRootContent(AnyView(
            Images(left: replacement, right: replacement, evaluations: evaluations)))
        try verify(advance(), left: r, right: r)
        for _ in 0..<3 { _ = try advance() }
        left.markContentChanged()
        right.markContentChanged()
        XCTAssertNil(try advance())
        try clear(replacement, to: green, on: queue)
        replacement.markContentChanged()
        try verify(advance(), left: g, right: g)
        XCTAssertNil(try advance())
    }
}
