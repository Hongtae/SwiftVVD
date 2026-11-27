import Foundation
import VVD
import XCTest
@testable import VUI

final class RBCustomTaskTests: XCTestCase {
    private var retainedResources: RenderDeviceResources?
    private var deviceServices: [GraphicsTestDeviceServiceScope] = []

    override func tearDown() async throws {
        retainedResources = nil
        for services in deviceServices {
            try await services.finish()
        }
        deviceServices.removeAll()
    }

    private func makeDeviceContext() async throws -> GraphicsDeviceContext {
        let services = await GraphicsTestDeviceServiceScope()
        let device = try makeGraphicsTestDeviceContext()
        try await services.register(device)
        deviceServices.append(services)
        return device
    }

    private final class ObservedCustom<Coverage: RBCoverageValue>: RBDisplayList.GenericItem1<Coverage, RBFill.Custom> {
        var prepared: ((RBDisplayList.RenderState) -> Void)?
        var drawing: ((RBDisplayList.RenderState, RBRenderPass, Bool) -> Void)?

        override func prepare(_ state: RBDisplayList.RenderState) -> Bool {
            let result = super.prepare(state)
            prepared?(state)
            return result
        }

        override func render(_ state: RBDisplayList.RenderState, in pass: RBRenderPass,
                             offset: SIMD2<Int32>, masked: Bool, blend: RBBlendFunction) -> Bool {
            drawing?(state, pass, false)
            let result = super.render(state, in: pass, offset: offset, masked: masked, blend: blend)
            drawing?(state, pass, true)
            return result
        }
    }

    func testAllImagesPrepareBeforeLookupAndDrawsWaitForTheReceivingPass() async throws {
        let device = try await makeDeviceContext()
        let url = try XCTUnwrap(Bundle.module.url(forResource: "custom_task", withExtension: "spv"))
        let library = ShaderLibrary(url: url)
        let images = try (0..<3).map { _ in
            try XCTUnwrap(device.device.makeTexture(descriptor: .init(textureType: .type2D,
                pixelFormat: .rgba8Unorm, width: 1, height: 1, usage: [.sampled, .copyDestination])))
        }
        let upload = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
        for image in images { try write([32, 64, 128, 255], to: image, commands: upload, device: device) }
        complete(upload)
        let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(device.renderQueue()?.makeCommandBuffer()))
        let viewport = CGRect(x: 0, y: 0, width: 96, height: 96)
        let context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
            viewport: viewport, contentOffset: .zero, contentScaleFactor: 1,
            resolution: viewport.size, commandBuffer: commands))
        retainedResources = context.deviceResources
        var recorder = context.recordingContext(size: viewport.size)
        let shape = Path(CGRect(x: 13, y: 18, width: 66, height: 57))
        for index in 0..<3 {
            let argument: Shader.Argument = index == 1 ? .float2(0.25, 0.75) : .floatArray([0.25, 0.5, 0.75])
            let shader = Shader(function: ShaderFunction(library: library, name: "custom_task"),
                arguments: [argument, .image(Image(decorative: images[index], scale: 1))])
            recorder.fill(shape, with: .shader(shader), style: .init(antialiased: false))
        }
        let contents = recorder.recording!.moveContents()
        let source = Array(try XCTUnwrap(contents.rootLayer).items)
        XCTAssertEqual(source.count, 3)
        let items = try source.map { source in
            let item = try XCTUnwrap(source as? RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Custom>)
            return ObservedCustom(coverage: item.coverage, fill: item.fill, transform: item.transform, clip: item.clip)
        }
        // A resource failure must be retained until the invalid argument is
        // rejected; it must neither stop later preparation nor publish operands.
        try XCTUnwrap(items[1].fill.closure.arguments.last?.image).purgeResources(reason: .appTermination)
        let frame = context.drawingBackend.renderFrame
        let state = RBDisplayList.RenderState(frame: frame)
        let params = RBRenderParams(frame: frame, commandBuffer: commands,
            deviceResources: context.deviceResources, uploadBufferArena: context.uploadBufferArena,
            format: context.backdrop.pixelFormat, size: SIMD2(96, 96))
        var events: [String] = []
        var operationCounts: [Int] = []
        for (index, item) in items.enumerated() {
            item.prepared = { state in
                events.append("prepare\(index)")
                XCTAssertTrue(frame.device.queue.sync { frame.device.functionLibraries.isEmpty })
                XCTAssertEqual(state.preparedCustomImages(for: item).count, 1)
            }
            item.drawing = { state, pass, after in
                XCTAssertEqual(Array(events.prefix(3)), ["prepare0", "prepare1", "prepare2"])
                XCTAssertTrue(commands.encoders.isEmpty, "Custom recording must not drain the task pass")
                XCTAssertTrue(pass.frame === frame)
                if !after {
                    events.append("draw\(index)")
                    for imageIndex in [0, 2] {
                        XCTAssertTrue((try? state.preparedCustomImages(for: items[imageIndex]).first?.get().resource.texture)
                            === images[imageIndex])
                    }
                    if index == 0 {
                        XCTAssertEqual(frame.functionSnapshot.count, 1)
                        XCTAssertEqual(frame.textureSnapshot.count, 1)
                    }
                } else { operationCounts.append(pass.queue?.operations.count ?? 0) }
            }
        }
        let layer = RBDisplayList.Layer(taking: items, flags: 0x100)
        XCTAssertTrue(state.addTexture(params: params, factory: { context.backdrop },
            renderable: .init(layer: layer, options: .init(transform: .identity, pixels: .identity,
                opacity: 1, viewport: viewport), bounds: .init(origin: .zero, size: SIMD2(96, 96)),
                origin: .zero, initialState: .clear)))
        XCTAssertEqual(events, ["prepare0", "prepare1", "prepare2"])
        XCTAssertTrue(commands.encoders.isEmpty)
        weak var firstPrepared = frame.device.queue.sync {
            frame.device.textureCache(images[0], create: false)?.resource
        }
        XCTAssertNotNil(firstPrepared)
        frame.device.completeFrame(0)
        frame.device.queue.sync {}
        XCTAssertNil(frame.device.queue.sync { frame.device.textureCache(images[0], create: false) })
        XCTAssertNotNil(firstPrepared, "Task preparation must own the resource until Frame registration")
        XCTAssertTrue(state.finish())
        XCTAssertTrue(Unmanaged<RBTexture>.fromOpaque(UnsafeRawPointer(bitPattern:
            frame.textureSnapshot[1] & ~UInt(1))!).takeUnretainedValue() === firstPrepared)
        XCTAssertEqual(events, ["prepare0", "prepare1", "prepare2", "draw0", "draw1", "draw2"])
        XCTAssertEqual(operationCounts.count, 3)
        XCTAssertGreaterThan(operationCounts[0], 0)
        XCTAssertEqual(operationCounts[0], operationCounts[1])
        XCTAssertGreaterThan(operationCounts[2], operationCounts[1])
        XCTAssertEqual(frame.functionSnapshot.count, 2)
        XCTAssertEqual(frame.textureSnapshot.count, 3)
        XCTAssertEqual(commands.encoders.count, 1)
        XCTAssertTrue(state.rootTasks.isEmpty && state.rootTextures.isEmpty)
        XCTAssertNil(state.context)
        XCTAssertNil(state.params)
        for item in items {
            item.prepared = nil
            item.drawing = nil
        }
        complete(commands)
        XCTAssertLessThanOrEqual(zip(try readGraphicsRGBA8(context.backdrop, device: device), try reference(0))
            .map { abs(Int($0) - Int($1)) }.max() ?? 0, 2)
        withExtendedLifetime(contents) {}
    }

    func testPathCommandsBorrowFrameRegionsAfterImmediateRendererReturns() async throws {
        let device = try await makeDeviceContext()
        let library = ShaderLibrary(url: try XCTUnwrap(Bundle.module.url(forResource: "custom_task", withExtension: "spv")))
        let image = try XCTUnwrap(device.device.makeTexture(descriptor: .init(textureType: .type2D,
            pixelFormat: .rgba8Unorm, width: 1, height: 1, usage: [.sampled, .copyDestination])))
        let upload = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
        try write([32, 64, 128, 255], to: image, commands: upload, device: device)
        complete(upload)
        let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(device.renderQueue()?.makeCommandBuffer()))
        commands.captureVertices = true
        let viewport = CGRect(x: 0, y: 0, width: 768, height: 768)
        let context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
            viewport: viewport, contentOffset: .zero, contentScaleFactor: 32,
            resolution: viewport.size, commandBuffer: commands))
        retainedResources = context.deviceResources
        let shader = Shader(function: ShaderFunction(library: library, name: "custom_task"),
            arguments: [.floatArray([0.25, 0.5, 0.75]), .image(Image(decorative: image, scale: 1))])
        var recorder = context.recordingContext(size: CGSize(width: 24, height: 24))
        draw(&recorder, scene: 4, shader: shader, rejected: shader, image: image)
        let contents = recorder.recording!.moveContents()
        let source = try XCTUnwrap(contents.rootLayer?.items.first as? RBDisplayList.GenericItem1<RBCoverage.Path, RBFill.Custom>)
        let builder = RBDisplayList.Builder()
        let copy = try XCTUnwrap(source.copy(using: builder) as? RBDisplayList.GenericItem1<RBCoverage.Path, RBFill.Custom>)
        XCTAssertFalse(copy === source)
        XCTAssertTrue(copy.fill.closure === source.fill.closure)
        let sourcePath = try XCTUnwrap(source.coverage.path.context)
        let copiedPath = try XCTUnwrap(copy.coverage.path.context)
        XCTAssertTrue(sourcePath === copiedPath)
        let item = ObservedCustom(coverage: copy.coverage, fill: copy.fill,
            transform: .init(scaleX: 32, y: 32), clip: nil)
        let frame = context.drawingBackend.renderFrame
        let state = RBDisplayList.RenderState(frame: frame)
        let params = RBRenderParams(frame: frame, commandBuffer: commands, deviceResources: context.deviceResources,
            uploadBufferArena: context.uploadBufferArena, format: context.backdrop.pixelFormat, size: SIMD2(768, 768))
        var recorded = false
        item.drawing = { _, pass, after in
            guard after else { return }
            recorded = true
            XCTAssertTrue(commands.encoders.isEmpty)
            let operations = pass.queue!.operations
            XCTAssertEqual(operations.count, 4)
            XCTAssertEqual(operations.map(\.flags), [65, 65, 65, 65])
            XCTAssertEqual(operations[0].bounds, CGRect(x: 32, y: 32, width: 672, height: 704))
            XCTAssertEqual(operations[3].bounds, CGRect(x: 31, y: 31, width: 674, height: 706))
            XCTAssertEqual(operations.map(\.read), [0x20, 0x29, 0x29, 0x2b])
            XCTAssertEqual(operations.map(\.write), [1, 9, 9, 11])
            XCTAssertEqual(operations[0].bufferIDs, operations[1].bufferIDs)
            XCTAssertEqual(operations[1].bufferIDs, operations[2].bufferIDs)
            XCTAssertEqual(operations[0].bufferIDs.count, 2)
            for id in operations[0].bufferIDs {
                XCTAssertNotNil(frame.bufferSnapshot[Int(id)])
            }
            XCTAssertEqual(frame.functionSnapshot.count, 2)
            XCTAssertEqual(frame.textureSnapshot.count, 2)
        }
        let layer = RBDisplayList.Layer(taking: [item], flags: 0x100)
        XCTAssertTrue(state.addTexture(params: params, factory: { context.backdrop },
            renderable: .init(layer: layer, options: .init(transform: .identity, pixels: .identity,
                opacity: 1, viewport: viewport), bounds: RBBounds(RBRect(viewport)), origin: .zero, initialState: .clear)))
        XCTAssertTrue(state.finish())
        XCTAssertTrue(recorded)
        item.drawing = nil
        XCTAssertEqual(commands.encoders.count, 1)
        complete(commands)
        XCTAssertLessThanOrEqual(zip(try readGraphicsRGBA8(context.backdrop, device: device), try reference(4))
            .map { abs(Int($0) - Int($1)) }.max() ?? 0, 2)
        withExtendedLifetime((contents, builder, source, copy, shader, library)) {}
    }

    func testCustomTaskPreparationOffsetsOpacityClipsAndRejectedArguments() async throws {
        try await renderScenes((0..<16).filter { $0 != 4 })
    }

    func testCustomPathRetainsOriginalNativeReference() async throws {
        try await renderScenes([4])
    }

    func testCustomPathStageSelectionAcrossAreaBoundary() async throws {
        for scale in [5, 6] { try await renderScenes([4], pathScale: scale) }
    }

    private func renderScenes(_ scenes: [Int], pathScale: Int? = nil) async throws {
        let device = try await makeDeviceContext()
        let url = try XCTUnwrap(Bundle.module.url(forResource: "custom_task", withExtension: "spv"))
        let library = ShaderLibrary(url: url)
        let image = try XCTUnwrap(device.device.makeTexture(descriptor: .init(textureType: .type2D,
            pixelFormat: .rgba8Unorm, width: 1, height: 1, usage: [.sampled, .copyDestination])))
        let upload = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
        try write([32, 64, 128, 255], to: image, commands: upload, device: device)
        complete(upload)
        let shader = Shader(function: ShaderFunction(library: library, name: "custom_task"),
            arguments: [.floatArray([0.25, 0.5, 0.75]), .image(Image(decorative: image, scale: 1))])
        let rejected = Shader(function: shader.function,
            arguments: [.float2(0.25, 0.75), .image(Image(decorative: image, scale: 1))])
        for scene in scenes {
            for recorded in [false, true] {
                let scale: CGFloat = pathScale.map { CGFloat($0) } ?? (scene < 2 || scene >= 8 ? 4 : 32)
                let size = CGSize(width: 24 * scale, height: 24 * scale)
                let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(device.renderQueue()?.makeCommandBuffer()))
                commands.captureVertices = true
                let partial = scene == 12 || scene == 13
                let targets = try XCTUnwrap(RenderTargetSet(device: device.device,
                    resolution: size, colorFormat: .rgba8Unorm))
                if partial {
                    // These scenes upload their preserved backdrop before rendering.
                    targets.backdrop = try XCTUnwrap(device.device.makeTexture(descriptor: .init(
                        textureType: .type2D, pixelFormat: .rgba8Unorm,
                        width: targets.width, height: targets.height,
                        usage: [.renderTarget, .sampled, .copySource, .copyDestination])))
                }
                var context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                    viewport: CGRect(origin: .zero, size: size), contentOffset: .zero,
                    contentScaleFactor: scale, renderTargets: targets, commandBuffer: commands))
                retainedResources = context.deviceResources
                if partial {
                    try write((0..<96 * 96).flatMap { _ in [UInt8(29), 19, 9, 255] },
                              to: context.backdrop, commands: commands, device: device)
                } else { context.clear(with: .clear) }
                if recorded || partial {
                    var recorder = context.recordingContext(size: CGSize(width: 24, height: 24))
                    draw(&recorder, scene: scene, shader: shader, rejected: rejected, image: image)
                    let contents = recorder.recording!.moveContents()
                    if partial {
                        let layer = try XCTUnwrap(contents.rootLayer)
                        let params = RBRenderParams(frame: context.drawingBackend.renderFrame, commandBuffer: commands,
                            deviceResources: context.deviceResources, uploadBufferArena: context.uploadBufferArena,
                            format: context.backdrop.pixelFormat, size: SIMD2(96, 96))
                        let bounds = RBBounds(origin: scene == 12 ? SIMD2(16, 20) : SIMD2(4, 6), size: SIMD2(64, 56))
                        XCTAssertEqual(RBDisplayList.render(.init(layer: layer,
                            options: .init(transform: .identity, pixels: .init(scaleX: 4, y: 4), opacity: 1,
                                           viewport: CGRect(origin: .zero, size: size)), bounds: bounds,
                            origin: scene == 12 ? SIMD2(5, 7) : SIMD2(20, 24), initialState: .clear),
                            params: params, textureFactory: { context.backdrop }), .rendered)
                    } else { contents.draw(in: context) }
                    withExtendedLifetime(contents) {}
                } else { draw(&context, scene: scene, shader: shader, rejected: rejected, image: image) }
                context.finish()
                complete(commands)
                let result = try readGraphicsRGBA8(context.backdrop, device: device, clampsRGBToAlpha: false)
                let expected = try reference(scene, pathScale: pathScale)
                XCTAssertEqual(result.count, expected.count)
                let difference = zip(result, expected).map { abs(Int($0) - Int($1)) }.max() ?? 0
                XCTAssertLessThanOrEqual(difference, 2, "scene \(scene), recorded \(recorded)")
                if scene == 4 {
                    let pathPass = try XCTUnwrap(commands.encoders.first { $0.drawBindings.contains { $0[2] != nil } })
                    let counts = pathPass.indexDraws.map(\.count)
                    XCTAssertEqual(counts, pathScale == 5 ? [64, 4] : [64, 63, 64, 4])
                    XCTAssertEqual(pathPass.indexBindings.map(\.offset), pathScale == 5 ? [256, 256] : [0, 128, 256, 256])
                    XCTAssertEqual(Set(pathPass.indexBindings.map(\.buffer)).count, 1)
                    if pathScale == nil { XCTAssertEqual(pathPass.indexBindings.map(\.instances), [3, 4, 6, 1]) }
                    let index = try XCTUnwrap(commands.encoders.firstIndex { $0 === pathPass })
                    let descriptor = commands.descriptors[index]
                    XCTAssertEqual(descriptor.colorAttachments.count, 3)
                    XCTAssertEqual(descriptor.colorAttachments[1].renderTarget?.pixelFormat, .rg16Float)
                    XCTAssertEqual(descriptor.colorAttachments[1].loadAction, .clear)
                    XCTAssertEqual(descriptor.depthStencilAttachment.renderTarget?.pixelFormat, .depth32Float_stencil8)
                } else {
                    let custom = commands.encoders.filter { $0.drawBindings.contains { $0[2] != nil } }
                    if scene == 6 { XCTAssertTrue(custom.isEmpty) }
                    else {
                        let passes = !recorded && (scene == 3 || scene == 14) ? 2 : 1
                        XCTAssertEqual(custom.count, passes, "scene \(scene), recorded \(recorded)")
                        let index = try XCTUnwrap(commands.encoders.firstIndex { $0 === custom[0] })
                        XCTAssertEqual(commands.descriptors[index].colorAttachments.count, 3)
                        XCTAssertTrue(commands.descriptors[index].depthStencilAttachment.renderTarget != nil)
                    }
                }
                if let folder = ProcessInfo.processInfo.environment["VUI_CUSTOM_TASK_CAPTURE_DIRECTORY"] {
                    let directory = URL(fileURLWithPath: folder)
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    try Data(result).write(to: directory.appendingPathComponent("\(scene)-\(recorded)\(pathScale.map { "-scale\($0)" } ?? "").rgba"))
                }
            }
        }
        withExtendedLifetime((library, shader, rejected)) {}
    }

    private func write(_ bytes: [UInt8], to texture: Texture, commands: CommandBuffer,
                       device: GraphicsDeviceContext) throws {
        let buffer = try XCTUnwrap(device.device.makeBuffer(length: bytes.count, storageMode: .shared, cpuCacheMode: .writeCombined))
        bytes.withUnsafeBytes { try! XCTUnwrap(buffer.contents()).copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
        buffer.flush()
        let copy = try XCTUnwrap(commands.makeCopyCommandEncoder())
        copy.copy(from: buffer, sourceOffset: .init(offset: 0, imageWidth: texture.width, imageHeight: texture.height),
            to: texture, destinationOffset: .init(layer: 0, level: 0, x: 0, y: 0, z: 0),
            size: .init(width: texture.width, height: texture.height, depth: 1))
        copy.endEncoding()
    }

    private func complete(_ commands: CommandBuffer) {
        let done = expectation(description: "Custom task GPU completion")
        commands.addCompletedHandler { _ in done.fulfill() }
        XCTAssertNoThrow(try commands.commit())
        wait(for: [done], timeout: 15)
    }

    private func reference(_ scene: Int, pathScale: Int? = nil) throws -> [UInt8] {
        let output = OutputStream.toMemory()
        guard case .success = decompress(input: InputStream(data: try XCTUnwrap(Data(base64Encoded: pathScale.map { pathScaleReferences[$0]! } ?? references[scene]))),
                                         output: output, algorithm: .zstd) else {
            throw NSError(domain: "CustomTaskFixture", code: scene)
        }
        return Array(try XCTUnwrap(output.property(forKey: .dataWrittenToMemoryStreamKey) as? Data))
    }

    private let pathScaleReferences: [Int: String] = [
        5: "KLUv/WAA4EUlAAQlAAIGBAgGEgwXCh0UJw4pGzcSNSNGFUArVhlMM2UdWDt1IWRDhSVvSpQndk+eJnFMlyRrR44iZUOGH14/fhtSN20XRS9dETQjRQgXDx4AAQEBPrp8+EC/gP89t3v0NJtozyp+VKcgYECAFkMtWQoeFCg6r3XqQL+A/zaibdgiZkSIDikcNzelbtxAv4D/Oatz5CVwS5UzmmfNQL+A/yyDV64KHxQpMI9gv0C/gP8/vX78J3ROmwcVDhwshVmxQL+A/z24e/YpelKjQL+A/yNoRYoAAQECQL+A/yuCV60CBwUKImVEhzKVZMcCBwQJHlo8eCZzTZkbUDVqF0UuXD22evIKHRMmEzonThAwIEAOKhw5DCUZMgkbEiM/vn/+CyAWKwUQCxUmckyYAgUEBzipceIdVjpzL4xeuzyzeO8WDy0ePBhJMWGdK4FWrF26MpZlyDahbNc3pm/dN6Ru2zajbdrZNaBr1TOZZswwkWHCLopcuK4pe1KkI2hGixxVOXEZSzJkFkIsFDsnTxEzIkQPLB07DCQYMQkcJSQaESMiCyIXLj0TOCZLF0MtWiNpRowthlqzNz+8fvsCBQMGMDGSYsMFDgkSM5hmyhM5JkzLAAAAKAgXEB/OAwioAAEndU6cCBlO/i2IW7Uyl2XJFT8qVAECAQMlbkqT/iZxS5Y4CBgQIQIHBQkHHlo9eR9dP30cUzduGEgwYBQ9KVERMiFCDScaNAYRCxYHAwkGDAYTDRoQLyA/FUArVRZBK1YUPChQEzglSg8uHz4LIBUqBQ4KE4EPqDEWAIdUSCQJBWFJiSCAGimqDmIIBQFFEBAEBCcEAsFrBAFBAAAAAUPnJy380MhwMj612bg/DoIAo5V/e/wtualjDuNqwmYTM3IcWiprvB8XchLnxWTCc9t97Z52xwT9sLJhzf13piP6Otyv7c4uci48H7skbOw4NGXM5HvFxLVGMe6Tf143km/GFwE98zE9NUMXJECbz9mhjoVG7S9cCvbyHQd0epGe9e75HLGugFDuZreSfwMdnbkKhwJJC17+WoUzOQ7YsHC08C/SG9yAaBD5bQkjQI+DJJh4/Gm7kj5hreMgwS7uBpVsQyrW1mBk6PrlXT45HrswK6kWEI+bhNo6nkaDH6tdUA3dn+Kqye/vkd2zLRfqmKeEy4FzZ8dayCQjGmslhFizIXYNCIG/datRQ1TtheBrW8jKMTiEJSmudUsJLAKQclTPIOUcN5gtaEoEa7xcYGXa6VhsynV4saSEjNkSMVZL5Fgs+WOXZnJXpFhT4sVeCRzjKBn3zyka00ro2JW9DJ9VYsXcVTLeYsCb7JTtZ+NsYzaGmgC4aplWyyXRmjvHqUZTSdHqJLJCaiJEQYg/HtwSyeB6i0d4MzEBgjmfYE84aIhN7j3ETJ40Qsz630whreyhw0pea1iJai3MlNP2RNbHgZW0LaPEmCIQJSr1UkqTYafAFLsk3RaQ1/sQfNDCQiIG42B8h3PUjNuMKFVNWIGE5USJRJ+D1EOpEVtk3jM5lAKtkoBsR41CkzkySz15aTVoVXaeZoNHJe7dUWUuVhUKyNH7f3g8OzK1Z3Y=",
        6: "KLUv/aAARAEAZSgAhCQAAgYECAYTDRkKHxUqDywdOhM4JksXRS5cG1E2bB9eP30jakeNKHdPniyDWK8uil25LYhbtSyEWbArgVasKn5UqCl7UqMod1CfJ3ROmyZxTJclbkmSGEcvXxAwIEAIGREhAQQDBT66fPhAv4D/Oapy4zGTYsQpfFOlHls9eQ4qHDk6r3XqQL+A/z22evIuiVy3HVg7dg0oGzU3pW7cQL+A/zy0efAMJRkyM5pnzUC/gP8xkmLDFUArVjCPYL8shVmxNqJs2A4rHSl6UqMjaUaMJXBLlSJlRIcPLR48Hlo8eBtQNWoLIRYsEzonTjOZZswfXD57CyIXLQkbEiMzmGXKBRALFREzIkQCBQQHLYdatAodEyYgYUGCMpZkxwQNCRESNiRIHFM4b5Yvjl++Oaxz5QIHBQkHFQ4cEC8fPxQ8KFAYSTFhGk81aRtQNmsbUjdtHFQcVTlyHVY6cxlMM2UXRi9eFkEUOyhPEjUjRgwjFy4iFj+9fvw8tHg2oWzXM5hmyyl7U6Undk+djiNpR40ka0iPbUmRJW5KkyZzTZorgFWqL41evM44qHDfPLV58gUPChQPLh89PLN47yFkQ4Y0m2jPHSJnRYkECwgPHlk8d+YQMSFBOaty5CyEWLCkMpdlyTincN+LXboFDgkSFT8qVJ4RMyJDPrt9+TScaNAoeFCgHFQ4cAMHHlo9eSFiQYJmRw4pHDcKHhQnBhIMF7EhY0KEFkMtWg8tHj0IFxAfAAEBAlcdVzp0ImZEiB9cPXoaTTNmFD0pUoE8qGEOgIsAkRRBC3FFiQBAaoaKB2L4BBZBwBAIBBKBQiAQCAQMQAAABABBACBonk+BaFjjE2aXisjGsP1O5BDFZQz7nYvoF56c8HzRnurywIPl9r/jEMv+rN0F6L3szRRk2W+yhygcu0mCe3zyD7xF+e7703J9RvO8sFX1f/OnWy4HRarbWNPuanf24PfcXmEIznz3GJL72BKHcphWwCQ/hoeAQsv2wJyRqRf8jjsYbLw4f4W3M9jvHvDOOjz9/lJo9s5prkAjhmCHCNuMMyew9L20eQJwiICSFz9kKlwOGMKYLZf8KUSbbmvYbvqrTj0tgpBB7w3GWTLgQIyqlo0H9FOIvQ9aBTBLiAKkMGdOCsiyi9AsydlpttrvgsCJQ18MvVoD0p05vJsiCx67mBMZpqpEmF8NoMbROmsZFGXKqCeyFIXJcRzg3GMMO5Ess1UmzFFNylgUL/NGjSj79ppY9Czzok6ZjCJlnmhojsH2oQxE0So7TkKW0ShP2ZAjCklZcA5MEIWUY2Hcp8yP2svUKKVsiHc90VHoHI/eaAyvwQGlrh29KxsyySGaYyFCHZg/+p7NFpmJPihbUlb2pcZgXEG7AjByRlaEriA+mpMdu5wsQteQ3MZ75Pjm+Fn1+lr2+nOoOUQWPMdA6ulqqkJ2SZU58NdRv44acjIxGCkx3FRi0OK3MJMPOEuSADhpl0iWKdwoS/jGKmFUuAScTIT46OVnuu3gA5kMHkaJ4N2MrjAcJTyMRQHPhrHewcpOzyibwpTZt9dqClQWZlx5iHjZ03Qv0+QA0uAke1otAso3VdpeEOBPfo/TgvK40EOp3tWtsUGqcUQ0+s6EX6kKZ6v/I0RqS2Q7+f8P5Xi3Um3/WMl3JsXdiXJkSDLtVBJVo1GpkxwPIxUQrcRKIZBHRiXYSp7Ge3GlWhtOTu0bl83ULzE=",
    ]

    private func draw(_ context: inout GraphicsContext, scene: Int, shader: Shader, rejected: Shader, image: Texture) {
        if scene == 8 { context.opacity = 0.3333 }
        if scene == 9 {
            context.opacity = 0.625
            context.concatenate(CGAffineTransform(a: 0.75, b: 0.125, c: -0.25, d: 1, tx: 3, ty: 1))
        }
        if scene == 10 {
            context.clip(to: Path(CGRect(x: 7.25, y: 8.5, width: 9, height: 8)), style: .init(antialiased: false))
        }
        if scene == 11 {
            context.opacity = 0.75
            context.clip(to: Path(ellipseIn: CGRect(x: 6.25, y: 7.5, width: 11, height: 9)))
        }
        let selected = scene == 6 ? rejected : shader
        let rect = CGRect(x: 3.25, y: 4.5, width: 16.5, height: 14.25)
        let shape = UnevenRoundedRectangle(topLeadingRadius: 1,
            bottomLeadingRadius: 2, bottomTrailingRadius: 3,
            topTrailingRadius: 4, style: .continuous).path(in: rect)
        if scene == 14 {
            context.fill(Path(CGRect(x: 1, y: 2, width: 8, height: 7)), with: .color(.red))
            context.fill(shape, with: .shader(shader))
            context.translateBy(x: 2, y: 1)
            let second = Shader(function: shader.function,
                arguments: [.floatArray([0.5, 0.25, 0.125]), .image(Image(decorative: image, scale: 1))])
            context.fill(shape, with: .shader(second))
        } else if scene == 15 {
            context.fill(shape, with: .shader(rejected))
            context.translateBy(x: 0.5, y: 0.25)
            context.fill(shape, with: .shader(shader))
        } else if scene == 0 {
            context.fill(Path(rect), with: .shader(selected), style: .init(antialiased: false))
        } else if scene == 4 {
            var path = Path()
            path.move(to: CGPoint(x: 2, y: 3))
            path.addCurve(to: CGPoint(x: 21, y: 20),
                control1: CGPoint(x: 22, y: 1), control2: CGPoint(x: 1, y: 23))
            path.addLine(to: CGPoint(x: 3, y: 21))
            path.closeSubpath()
            context.fill(path, with: .shader(selected))
        } else {
            context.fill(shape, with: .shader(selected))
            if scene == 3 {
                context.translateBy(x: 0.5, y: 0.25)
                context.fill(shape, with: .shader(selected))
            }
        }
    }
}

// Full RGBA8 inputs before cropping or normalization.
private let references: [String] = [
    "KLUv/WAAj90AADAAQL+A/wAFAEkPPfRPg2sH6qY3wFUJZntwBQ==",
    "KLUv/WAAj+UOAEQQAAsgFisshFmwPrl89z++f/1Av4D/P71+/Duyd+44qXHhMZRjxSh4UJ8aTzVqCyEWLAEDAgQADiocOO1Av4D/Oq506CVuSpMKHxQpAC6JXLc+u335JG1JkQQMCBAAO7F37DScaM8MJRkxADqudekPLh89Oaxz5jWeatMECwgPJGxJkD+8fvoJHBIlJW5JkjuxduwBAgECDCMYL2kod0+eMpVkxzincN48s3jvP71//P7/Pbh79TqvdeozmWbMKHdQnxdFLlw8tXnxBQ8KFCl8U6YAAAAAI2lGjD22evMKHRMmAAAAAA0mGTMaTjRoACd2T54fXT57AAMKBw4uil25AAAAAP5YqAGWkJx05BoKsJLEiIg4BlJIBc8Q/A3BQwQMwU/yfWkdJgcOLYiW4ZnM8bFfbT3WV7Cfjk2ssawRmj7FNtJfrpoQbbjp82Fva+sgqo9ELByFhwyFfesdxTCiBFAbFAKQ8Wfum/SqVT+pWb79J7yC/MPl4avqBw72dJ3mjbwvb/MwloF0vUHxkvzggM8/yzt55eNU8k4emafmheaRYkaMeaBTB+dJnro+D67rUFvnxMLfpW4QXRrhDES/SE1ljLJIxRoozVVzXxjGHifVLXYhwE6zB2UH",
    "KLUv/aAAACQAVAAAEAAAAQD7/znAAkQAAAABAP3/5A4IRAAAAAEA/f/kDgicHgCkLAEBAQUOCRINJhkzFUArVR5aPHclcEuWLINYrzGTYsQ1n2rUOKlx4Tuwdus9tnrzPrp9+T++f/1Av4D+QL+A/z++f/4/vX/8Prt9+T24e/Y8tXnxO7B26zmqcuM3pG7bNJxp0TGUY8Yui126K4JXrSh4UJ8kbUmRIWJBgh1XOnQZTDNlFkArVhI2JEgOKx06CyIWLQgZECEGEQsWAwoHDQIFAwYAAQECAAMJBgwRMiJDI2pHjTSbZ849uHv1P75//T66fPg8s3jvOaty4zWfa9UxkmLDLINYryZyTZkgYUGBGk40aBQ8KFAOKhw4CRoRIgQMCBABAwIEAAIFAwcVPipTLYhbtj65fPY+u336O7B26zWfatQtiFu2JW5KkxtSN20SNiRHCh0TJgMJBgwABA0JEh9dP306rXTmPrp9+DipceEvjF67I2lGjBdELVoLIRYsAwkGCwABBAMFHFU5cjuwdus7snftMZJiwyNoRosUOyhPBxUOHAABAQEADiscOTKXZck9tnrzMpVjxiFkQ4UQMSFBBAsHDgAcVDhwPbh7P75//Tajbdklb0qUEjYkSAIFAwcmckyXvX77M5lnzB9dP30LIhYtAwoGDSuCV645rHPmJnNNmRAwIEABAwIFAAMKBg0thlqzO7F27Cd2T50PLh89AQIBAwACBQMHOapx4iJmRIgKHRQnAP4xk2LEF0QtWgIGBAkAHFQ4cDqudekiZUOGCBcPHgAOKxw5Prt9+Sl8U6UNJhkyAAEEAwX+LYhbtg8uHz4AHFU5ci6LXboFDgkSLIVZsh9eP30/vX78J3ZPnQgXEB8CBQMHPLR58R9cPnsCBwUJFT4qUzWga9UTOidNAC2IW7Ype1KkAwkGDDqudOgYSDBgABEyIkMrgFarI2pHjTmrc+QVPypUNJtnzv4kbUmSAwgFCwEBATKVZMcLIhctBQ4JElGoYYUAjMAMBDQAhQVADMEEuHiWDWcSaBD4/28Q/AwCBgZm6DcDVREBmxUKiUuvQ3CjH/+KCC4tAlZTKokH3RUOC6aTB1RH26rGuigoMD1DNHg7lhQ+4hQoQf4POG4PCzPHOeC5prVE9UuPxzOtvajEm4DvumY2CMygHOb0o1jNAsGx+4h7inADBhmuz+/VnxwU2zmRnk8rPGjdVnCeZMIPCWBWqvNPYAjpm/S6f9QUQXEHEXDkniS2thsBWxYnpxmyVSqYd65kTU0wDdyxguOvPlh46VMbWxlidNFKBrD48GaQcde8MK2rbZY2Jo4BVS4v1OAx7cyio+WBSlHE/Yw+KyBEGxYBhBMA5A07sXfsFkMtWQANJhkzIWRDhRVAK1UrgVasBQ4JEwAeWjx4M5lmzAofFSkAJXBLljmqcuIQMCBAACyDWK88tXnyFkErVwAxk2LEP7x++hpPNWoANZ9q1P4eWz16ADipceEhZEOGAAAAJGtHjj22evMlbkqTAQI+un35b0qU/yVuSpP+P7x++jy1efI5qnLjM5lmzCuBVqwhZEOFAD++f/47sXfsMpVkxyRtSZIA/jmrc+QrgFarADqudOgpe1KkNaBr1R9cPnsAPLR58Sd2T50AP71+/CyFWbIALotdugCAg6gwIcANYuEEovC0AzPUAxIIEGAABA6AAKAAgoBggeD/gACO8Qdd/uV4/gP8ficCDqIbfihZ/PfLtf8zGcn3L2ChffBnj+nfb2gAw0Ac73fAQ3sAOGH59xtawC0Ht/sdMNGeANYuB1yETWAVv9PVARfdBkbBs1xW8Bt4uTfgo+8IFggTkP39VAWPpBruETBSigLaLSPgpJnBICBYCfr7qdPBHpqxvQtYKeaAqJYHvLQN4Y2IaNOAme4SzljEUPD3U1P4orBkbwE39VCgkiUBO622MAW/WDvgp30MS9gL1gsYalvDEHC9GgFH7XPYQX2uVsBSqx5mILfVA7DUKkGs4DY7qd/PUcQIqFj3AVNRCCZmA9mtesBVXyQuOLSYgPyJMKSz6eRNPJBG6Du5dpw0Ck6Wkd9vjikO6EynC1grZzFYWuwqlDw/vqDFLlEEnR3EYAwwAPtf3e/bkEH7nJpwGI0GYx+Me35vNmCeXwsWo+EgfLbt+9l08HWeDZiM62Mkhyu7RQhtD1ADCDDi2yEChA0ANAktiFu2AEC/gP7/KXxTpT67ffkiZTqudekXRC1aADGTYsRAv4D+/yJmRIg5qnHiDy4fPQA7sXbsJnNNmQA5rHPmH10/fTOZZ8w/vX77EjYkSAAlb0qUNqNt2T++f/0QMSFBMpVjxj22evMUOyhPI2hGizGSYsM7snftCyEWLAAjaUaML4xeujipceE+un34Ch0TJgBiqFADAh+xBVg8CANAdAMSQCEEawQKwf//SkrTDyTILZ8ETIMj+WxET8ufz188fwOUlF9ATV5SNgKu8TcfQbu9hOB+vJBjp3wWcA2u5pOxBJU/PX95/gaIJYeAtnkr2QzYxh99iH1eCYSL/gBJ+WsJuupbNLoEHl30EBhT/QCu/NXyN0Cq46sB48RRB28HDtmfylP5w/I3QCzjSwHnVOzQ5U9t67YB97PsvpN6qfh6wDol7qDuBtwPCr9FTah4K+Cds/ArefWVgPuZLz+CrSK+FvBONniAReBSfiMpR/4MAUP6h5Lo/A1wvhWA+1mjRyd8MmAfpPb/9LzgasA+N/d+i9FlAdzjz0M78ycCuFz/AfECMMAlffihLWZA5AgARAgSNiRHG1I3bTWfatQ7sHbrPrt9+gQMCBAJGhEiDiocOBQ8KFAaTjRoIGFBgSZyTZksg1ivNZ9r1TmrcuM8s3jvPrp8+D++f/0DCgcNBhELFggZECEOKx06FkArVhlMM2UdVzp0IWJBgiRtSZEoeFCfK4JXrTGUY8Y0nGnRN6Ru2zmqcuM+vADDDx1y/jh/zt/MARL8Bzvlj/Pn+WP+bv44f84f5mAXfINM8sc58AT/4JP8ef7c/A1wr3lfwDIfb5ilDytPzYWAZe4FfwSkWf50/j5/zJ/nb9cAKP5ANPm7+XP+Pn+ev88fnL8ByphfQAWvMRsCnvGKr4HNKH+cP8/fxgBLPoMC4A8Vi5BZ/sD8DZB9qQT3Wzpp0CL0AQCYPLV58T24e/Y+u335P71//L5//g2wQCN6HbYSe/nj19+++YNf/gbI39k/UxW9VzvzP9OYXgVf4H01e1VxAUwAAAhAAQD8/zkQAkwAAAgAAQD8/zkQAkwAAAhAAQD8/zkQAqQGAKQFQDy0efA6r3XqNqJs2DOaZ80wkWHBLYdatCl9U6YmcUyXHlo8eBZCLFkSNyVJCyAWKwcWDx4EDQkSAgcECQECAQI9t3v1ADqudOc1oGvWMI9gvyJlRIcaTTRnKKjgIPIA0QYT38RM9BH8//+/TKDPASHkrxpkxZ/ILH/lz5W/AV4DkwkccxAb/H9i9TN/8tf8yR/7N4Ag5U/+zkEd/IBU8pccWMFXaOn8zV/5K3/kT/6SgxX8AV/kr/ypfwOU4ByM4AtQgv4NkIH9G2ACjrETlfYDTBQA9BEACyAVKgUOCRI/vn/+PLQrgVasH14/fv4TOidOAAkaEiMAPrt9+j++f/0CBQMHADmsc+UAPLN47y46rXTnN6Zv3hAvHz8ANZ5q0zKVZMY5qi6LXbkqflSoACp/VaoYRzBfACZzTZoiZkSIHVg7dih5UaEAGUoyYxQ7KE8+u336Dy0ePDCQYMAACh4UKBpNM2YABhIMFz+9fvwGEgwXAAIHBQkBAQE/vn8XRi9eAD23evQ9tnrzAwo4p3AoeFCgADCQYMAOKRw3ACZzTZkzmWbMABtSN20QMSFBOapy4wIGBAgABxQNGh5ZO3YAAQICAzuwdeo3pW7cH14qfVSnOq505wQNCBEAGk0zZhxVOXIACyAVKjaibNgCBwEDAgQWQXSo4EBgSw0RBa54UgWCUeoBEkAgCLQIHII/IfgRghUCCYkr+1EuEAoomd/Pg5ws/we0w97f5xS11fHfj6EPnu/jgIOkwgfq321Q2+fPvQSAikOan++jKsACzhA9WfAQAfsQIw9+OQD3i2aE39/yhM8F3EPJM5mnAPdTwAMafiNgHg940FICB8Co/75UJa3h3QHvULjD2RY4gAeNePb/oSs+PmAdIurcM4/A/Tx1qIzfDjhHow7UAan6AH53NBW4H2FE9P/RbsdXAsZBQYfv+BowztlA8/316Pgx4BsafYTYVW6egfuFzPkhjxDwDcgcOuSPgG82bDr8/nwL0Q7cj6aK70/xS74lYBsKclDJLwHbvM1/AA4jWC37Z7Ayf6E03Oba3Mkc5HwPzpr2/yXUEEem+nbfVH7iuApDUx8gP0eckC3okX/5k/VvgIFlDeQO/19aEwOx+Ahs8/qZ+VNq0BS/QOgF1GkRP7weAAQgLolctwAdVj65fPYMIhcuAAodFCcgYECAADOZZ8wka0iPPrp9+Q8sHjsADSYaAQABNqNt2i+MXrsBBB5bPXo6rXTmCRsSJAAHFA4bPrt9+RQ9KVEAKn9VqSBfP34ADiocOC+MXrsxlGPFBAsHDwA3pG7aCBkRIgAtiFu1Oq916Q0oGjUADScaND+8fvsRNCNFAD65fPcVPilSAAYRCxc5q3LkPrt9+RdELlsAF0UuXT67ffo+u335BhMMGTincN8+uXz3AAAAABI2JEg8tXnyOq916QABAQEoeFCfN6Ru2ggGCy+NX7wxlGPFBxQNGjSbaM8pfFOlCRwTJj+9f/wMIxcuOq105gwkGDAvjF67IxcuPrp9+R9eP34BBAkcEyYzmmfNBxQNGj65fPYgYECAAwgGCy6JXLcMIwABAQEeWjx4NqJs2BI2JEg6rnTnHFU5cgIHBhMMGTuwdeofXj99Oapy4x5ZO3YGEQsXJXBLljOZZswYRi9eDScaND22evMoeFCgP71+/DCQYMAXRi9eAwoOKhw4Kn9VqT67ffowkGDAGk0zZgcUDhseWz16Oaxz5Sh5UaEUOyhPAQABDSYaMyRrSI85qnLjKn5UqBhHMF8dVjlyMJBgwD++f/05rHPlLohbth9cPnsQLx8/AQMCBAsgFSoaTTNmKn1UpzelbtyAhqjBBQB4A5AFBgkhBVp4CgkGObj0EmBACEIEDxD87xAwBAABADAAQ+IgfyLXCBoVGQT0Oolo8pVAu1Fw1sAE9UxQ0lZ1biKb7tUdN2UjfYLY20Rr2U8maUv9o3M00x8uRb2+EXFdw6FyxkH5oR8i2jEQQQl2p596oA53C0FswCL+1/oZ7xPZ0xKWnYdr/bXjO+AhoH3jvAERXcMfCCpbB/C3yMl4BnItCjzA4llsyicsKJhBDvrE/EHVSmIEnyvxe77glKzyikJ0L/qB0BqEDmbfI1EfcHTNSti9jme9QXVIHsuIhsO/VNgz5BmUGsPzZpe5/QGXKUmudg7XgyhXSFqYG6ghr/kevlcw72RSFnE+UekDv8EWY/OSeN/ExF9wIsCN4n5QjZNDZPG/nfkJQqSAKPrp+tU35729PCawQGesY68dEVB6WPgJoSAAgcAGdPhJfX8XHIhYpxGwVA0NYPAbcBIWsF6hC/hJsvCDHozGt6B8SfD3+yWBSHYaAm6qBAIo3N6SSX5/LhiAaO8kYKWPFxyEDIozTZQt9okaJD/+9rhtiNwTMDJngMp0taKxsAbesSXL/jKfII57BAghjir5OwkA1KOzvPH/o/gDQCx0QwcHlAkA1A8/vn/+PLR47zWfatQrgVasH14/fhQ7J04JGhIjAQICAwcUDRoQMSFBG1I3bSZzTZkwkGDAOKdw3j23evQ/vX/8Pbd79TqudOc1oGvWMI9gvyl7UqQiZUSHGk00ZxI2JEgLIBUqBQ4JEgABAQECBwUJBhIMFwoeFCgPLR48FDsoTxlKMmMdWDt2ImZEiCZzTZoqf1WqLotduTKVZMY1nmrTN6Zv3jqtdOc8s3jvPbh79T67ffr6tHnwOq916jipceE2omzYM5pnzTCRYcEth1q0KX1TpiZxTJciZkSIHlo8eBpONGgWQixZEjclSSAWKwcWDx4EDQkSAgcECQECDDBt3ZgAFlxxk6r2131SVQK8GAPTKFX9R3hUYEbv2zT/gujWcflT/VAtya8FW3ki/zEQRAAAAAEA/f/kDghEAAAAAQD9/+QOCEUAAAABAP3/5A4I",
    "KLUv/aAAACQAVAAAEAAAAQD7/znAAkQAAAABAP3/5A4IRAAAAAEA/f/kDgikHQA0KwEBAQUOCRINJhkzFUArVR5aPHclcEuWLINYrzGTYsQ1n2rUOKlx4Tuwdus9tnrzPrp9+T++f/1Av4D+QL+A/z++f/4/vX/8Prt9+T24e/Y8tXnxO7B26zmqcuM3pG7bNJxp0TGUY8Yui126K4JXrSh4UJ8kbUmRIWJBgh1XOnQZTDNlFkArVhI2JEgOKx06CyIWLQgZECEGEQsWAwoHDQIFAwYAAQECAAMJBgwRMiJDI2pHjTSbZ849uHv1P75//T66fPg8s3jvOaty4zWfa9UxkmLDLINYryZyTZkgYUGBGk40aBQ8KFAOKhw4CRoRIgQMCBABAwIEAAIFAwcVPipTLYhbtj65fPY+u336O7B26zWfatQtiFu2JW5KkxtSN20SNiRHCh0TJgMJBgwABA0JEh9dP306rXTmPrp9+DipceEvjF67I2lGjBdELVoLIRYsAwkGCwABBAMFHFU5cjuwdus7snftMZJiwyNoRosUOyhPBxUOHAABAQEADiscOTKXZck9tnrzMpVjxiFkQ4UQMSFBBAsHDgAcVDhwPbh7P75//Tajbdklb0qUEjYkSAIFAwcmckyXvX77M5lnzB9dP30LIhYtAwoGDSuCV645rHPmJnNNmRAwIEABAwIFAAMKBg0thlqzO7F27Cd2T50PLh89AQIBAwACBQMHOapx4iJmRIgKHRQnAP4xk2LEF0QtWgIGBAkAHFQ4cDqudekiZUOGCBcPHgAOKxw5Prt9+Sl8U6UNJhkyAAEEAwX+LYhbtg8uHz4AHFU5ci6LXboFDgkSLIVZsh9eP30/vn/9J3dQnggXEB8CBQMHPrp9+SRrSI8CBwUJFT4qUz24e/UjaUaMLYhbtj65fPclb0qUAwkGDD+9fvsRMiJD/yNqR400m2fOAQEBvX78J3ZPnQUOCRJOqGGBAHjRMAEERACFBUAM8QSyeFiBaBL4/79B4GcQMGBsAvTNAVURAY8t5YFkX25wox8WyisK+GyQevEDTnuSiWMJFjBbhGIOQhu8HftL8SCfAcd9i2UIxBzNA547azHUET0ez3y9SIkXAd/9m9kgR7ApzOkHcTULtGPLEfek5gYd5Faf32uAHJbbDZGeTz14qG4X4DxZ4Qci4Fqq82/BEDrv6HX/rinCxQ0j4EhEkkhtRARs+WJOM+Sr1DHv3N+ammAODEcFxx8hWOTS5za2ssfoAiu5YvHhlUGGqXnDtK5mWdqQOC6ocvlRgwdp5yo6Wl5UiiK4n9EfBYS0vCKcFAAkEDy0efEfXD57DSYZMzWga9UTOidNABVAK1Upe1KkHlo8eDqudOgYSDBgACVwS5YrgFarLINYrzmrc+QVPypUMZNixP4kbUmSAwgFCzWfatQylWTHCyIXLTipceE7sXfsFkMtWQA/vn/+IWRDhT22evMrgVasBQ4JEwA+un35M5lmzAofFSkA/zmqcuMQMCBAADy1efIWQStXAD+8fvoaTzVqAP4eWz16ACFkQ4YAAAAka0eOJW5KkwECb0qUbkqTAAH+P7x++jy1efI5qnLjM5lmzCuBVqwhZEOFAD++f/47sXfsMpVkxyRtSZIA/jmrc+QrgFarADqudOgpe1KkNaBr1YCFqDAhwAEYEQWg8LSDGToSaBBgAAQCQABADEFA8P/PoLl+B1kccA3Y5Kv4S5kOuCbafBR8S+YF+eYomQd8A3r0BfKL+zJwv7/6IylCPg8YpzrqeMcy4BzA2QcBL2UPAvejS/c9tMX4F7DOZdzhisuAd4jDvxFxxCpgnnPlz1jwywjA/ejSf1FMwn/APRejhxMuA/Zh3H4K/gWngH+ui7+E1YBZwEAB1R8CWr8YcFAQ8u+gLF8MWCig/WcgshcCLBS8AFZwZB/p3+9RwAhY8f4BE60A0NoGgu3+gIuYCFxws5mAT9397wKeNfusCAKB6u9H2AQHnG6XASeJz2C4gBnrSWkqXzTYJ2UZzkhPHwUCHqtzSVvJkgC38Nj5+iIKqFLHkM6mWSyQ1PuDXTsmggECke2U5yZBAxLj5MLrZOxhLHNE46Xk+XEpEGiqxYCtiIoAUxUAX2mSaFCXAWcBRTEaRuLzI5/FA75IdwvuCnLB8mbg9xNgYN1zkEp0bsBfgGggY7bvARIojiGQC5llwCwOAAQJH1w+ewA8tHnxJ3ZPnQA/vX78LIVZsgAui126AC2IW7b+KXxTpT67ffkiZTqudekXRC1aADGTYsRAv4D+/yJmRIg5qnHiDy4fPQA7sXbsJnNNmQA5rHPmH10/fTOZZ8w/vX77EjYkSAAlb0qUNqNt2T++f/0QMSFBMpVjxj22evMUOyhPI2hGizGSYsM7snftaqhQgcAHkQVaPAkBaB4SACEEewgShuD/fycr6gft0xGdPn8xf0f5G2AsewN8Y7/sHbAJY+Qh9knLYE3kB0iVvymDWHmLBiwDRZ4mDINUPoBW/r75GyDQ9auAUaCUGdYFaDM/FmHnT5O/AQJZvwacAjGzon8VLLZNuN+2znsJaKo+B6wSw5lI1IT7QUNvUf9VDw54pQ69lr1dJOF+UKVHsGnUTwGv4ATN/CiAS2+lluWvQ2GQ+qkwJH8DHHkH4X5kUIMmPRywy7z1P71TND1glyu83mJkiv4E/MKMPQ8tBW0BO7YTegrwC0Oo/YDEWjXY2lerBveDzH2Af8+PA47JcdMOxOB+sPczGTXnJwHLYPFmYqTgflaDDwO5mF8GPIMHnDFiAFX8lgMVgwEWiENEdxM8AbwJACQICyEWLAAjaUaML4xeujipceE+un34Ch0TJgASNiRHG1I3bTWfatQ7sHbrPrt9+gQMCBAJGhEiDiocOBQ8KFAaTjRoIGFBgSZyTZksg1ivNZ9r1TmrcuM8s3jvPrp8+D++f/0DCgcNBhELFggZECEOKx06FkArVhlMM2UdVzp0IWJBgkj83cH5M/lz8vd5uIE3yKj8gTwMgT/4QPkz+Tvlb4DFugcBixS+hN4vW23d+oBFWIEfAYlV/qr8/fw5+Qv5yzo4Cj8QYfmL8pfzN+Qv5C/lz5S/AU5x84AL/OKeBTxCCq+BbaD8Rfnz8/c4XIlnUAj+GLoIeeWPKn8D3L+X4X5khEHbHhYwyZh4Pi43yd/LnzF/A5zSJgEv8Ul7CbiEvfEI2mMwDPdjRwyf9ljAJWMnYCQHVAMA9AIkbUmRKHhQnyuCV60xlGPGNJxp0Tekbts5qnLjPLV58T24e/Y+u335P71//L5//hO4sKL5EBjh////MUFvBt1Vksmf9ff8lT/lr3m4NvAC7/JX/pw/83d5uAz8g938MX87fwPEGZ7zDUwAAAhAAQD8/zkQAkwAAAgAAQD8/zkQAkwAAAhAAQD8/zkQAtQEANQDQDy0efA6r3XqNqJs2DOaZ80wkWHBLYdatCl9U6YmcUyXHlo8eBZCLFkSNyVJCyAWKwcWDx4EDQkSAgcECR2o4CT6gPO/DxD+//8/UQKfA+GTGM9f+Zu/5I/+DSDo/J2/8hAOfECq+WsebOAVWpa/+TN/84f8zV95qAM/4Ov8lT/7N0CJycMZeAFK6N8AGaB/A0zQAUOd8AoUEwDUED23e/UAOq505zWga9Ywj2C/ImVEhxpNNGf+CyAVKj67ffoFDgkSP75//jyzeO88tDqtdOc3pm/eK4FWrDWeatMfXj9+MpVkxhM6J04ALotduQkaEiMAKn9Vqj++f/0CBQMHACZzTZo5rHPlACJmRIguHVg7dhlKMmMQLx8/ABQ7KE8PLR48OaoKHhQoKn5UqAAGEgwXGEcwXwACBwUJAQEBP75/Pbd69Ch5UaEAOKdwMJBgwD67ffomc02ZMJBgwAAbUjdtGk0zZgAQMSFBP71+/AYSDBcABxQNGgECAgMXRi9eADelbtw9tnrzAwoqfVSnKHhQoAAaTTNmDikcNwALIBUqM5lmzAABAwIEcqjQAIBLAWEFZDzJAoGWfBKAEBARiAj+/99h0qI+US4QCFml93eMJDyg+VHjGxiE+41IwyT9NuAWEGlop0G4H6QYvVgrhaQfAmYxgyZZFRZwQGI7/49A1AsDXhHETPzIJtxvxQxa9fMBq/CYwbJwZT5Acc/CII38P1p1ygsHQJQybRcOARvvr7/UCwdwBskjxH6tz8L9Royhwn4Z8AmLMUDY34BPcrcG359PN6UL97PChfeneJW9RsAmOmJa2awBm3CNfwCeyw4J2EQexi+ULr/ShfvJiHnLvj1gEz+EUb4fhvtBCWPTHjvgEjthog2osG3DLNxtICYeYKCfdhdwSV4rg/+XJkw7EHCJWHgEtnHzmdf9fwkhsGtbPWASH7hQayt+gPxC4QuEKo1DTHjkz9QhF34iMyZ/nD/d/A0Q68AHjK6DdLDA/xNW3CsCFvE7QSYqNBwAtBs5qnLjAgYECAAdVh5ZO3YACh0UJzuwdeofXiRrSI86rnTnBA0IEQANJhocVTlyAAEAATajbdo2omzYAgceWz16FkEHFA4bPrsuiVy3ACp/Vak+uXz2DCIXLgAOKhw4IGBAgAAvjF67M5lnzD66ffkPLB47AC2IW7UNJxo0P7x++y+MXrsBBDqtdOYJGxIkAAYRCxc5q3LkP71//BQ9KVEAF0UuXSBfP34ABhMMGTincN8xlGPFBAsHDwASNiRIN6Ru2ggZESIAOq916Q0oGjUAAQEBKHhQnzy1efIRNCNFAAMIBgsvjV+8Prl89xU+KVIABxQNGjSbaM8+u335F0QuWwAJHBMmPrt9+gwjFy4+u335DCQYMD65fPcjFy48tXnyCRwTJjqvdekHFA0aN6Ru2gMIBgsxlGPFAAEBAR5aPHgpfFOlEjYkSD+9f/wGEwwZOq105i+MXrsGEQsXJXBLlj66ffkfXj9+AQQNJxo0M5pnzT65fPYgYECADiocOCp/VakuiVy3DCMHFA4bHls9ejaibNgAAQABDSYaMyyDWK86rnTnHFU5cgIHBhMMGS2HW7Q7sHXqH14/fYCDuMACgBTAEgASADAIRAgcgl8gWCAYIAAIAAKKgUicjT+tQ+BWk3fvtWPNL9SA/3BtnFdQqu6GX3ibAGXyv8XTQn6CUMWz4PnimdQx/9FJUMswH9UN+o1Isms4+GCk8J8rB6MeAzmJS94RqdqstxCUTsztZ9980n4i8+wlLGYii/q7V751DwF50fFcTFXw8I933x/IcslSwPOGD4nPQChFxg1cD3hUfsJuoQwSfK8/O/+gHmrmGZxPv0u/4EfDEML7jsLWH8iRsKZwP+K1H9AIHcP/TPe+QT07OSKfrkspfoaMJIGa6FN65mI5gGQ9k/jtVAp4I70MRWuJG0Ch7175DbYkCLAu/RccHQCYbnsBE5HB/wc9quTxLajmf4KgEz++jcV/vxF8MN9nFzAQAD1Y03XnJ4RS2Z0/Cpwu4VcB9udh4iY+/vYNrxUwjxd3EjgDG3C+s79jS6j4WQHnmKBOaONXgfudmIMdPzvgG4LMAVWu4fcN7shWmPr7PEjmFtj31HTO8H1O6Qp9UaV3Oe9NXWtEMHwCRtJxMzF3BywDCxZsnj83egIg9gniCEfAbHy+xw5vd/iOLtigSp6Hjf8fpZ41l/gNyAw0EADkFzmqcuMeWTt2M5lmzBhGL149tnrzKHhQoD+9fvwwkGDAF0YvXgMKPrt9+jCQYMAaTTNmOaxz5Sh5UaEUOyhPJGtIjzmqcuMqflSoGEcwXx1WOXIwkGDAP75//Tmsc+UuiFu2H1w+exAvHz8BAwIECyAVKhpNM2YqfVSnN6Vu3D++f/48tHjvNZ9q1CuBVqwfXj9+FDsnTgkaEiMBAgIDBxQNGhAxIUEbUjdtJnNNmTCQYMA4p3DePbd69D+9f/w9t3v1Oq505zWga9Ywj2C/KXtSpCJlRIcaTTRnEjYkSAsgFSoFDgkSAAEBAQIHBQkGEgwXCh4UKA8tHjwUOyhPGUoyYx1YO3YiZkSIJnNNmip/Vaoui125MpVkxjWeatM3pm/eOq105zyzeO89uHv1Prt9+vq0efA6r3XqOKlx4TaibNgzmmfNMJFhwS2HWrQpfVOmJnFMlyJmRIgeWjx4Gk40aBZCLFkSNyVJIBYrBxYPHgQNCRICBwQJAQIBAgAfKOACib8RyXQQGgEh4v//HyLnuRm4BjnZfdOWAGAMTOO09RH+wIxeeAoLolvJSKrxlsTXgmtOh6tk4woHAnqdkjX5TkbB40BuBArqmaInTXVuo0gQgFe3PNWyCAM6n0xStprATL8YddqDBVIP/dBcgxRiTz0YnO4QqEWRCuT+Wj+5qO0KAkQAAAABAP3/5A4IRAAAAAEA/f/kDghFAAAAAQD9/+QOCA==",
    "KLUv/aAAACQAVAAAEAAAAQD7/znAAkQAAAABAP3/5A4I7CoAdEABAAEBBAIFAgcFCQMKBw4FDgkSBhELFwcUDhsHFg8dBhIMGAUOCRMDCgcNAgYECAECAQIAAgUDBgUPChQIGREhDCMYLw8tHjwSNyVKFkEsVxlMM2UdVjlyIGBAgCNqR40ndE6bKn5UqC2GWrMuiVy3L41evDCQYMAxk2PFMpdlyTOaZ841nmrSNqFs1zekbts4qHDgOatz5Dqvdek7snftPLV58j65fPY/vH77QL+A/z+9f/w+uXz3PLV58Tuxduw6rXTmOKlx4Telbtw2oWzWNJ1p0TOZZssxlGPGMJBhwC+MXrstiFu2LIRYsCuAVqspfFOlJnNNmSJmRIgeWjx4Gk40aBZBLFcSNSRHDikbNgodEyYFEAsWAQQDBgABAgEDBRALFQsgFisQMSFBFUArVRlKMmMcVTlxIF8/fiNpRowmc02ZKn1Upy2HW7QwkWHCNJxozzemb907sHbqPrp8+D23evQ5q3LjNZ5q0zGSYsMthlmyKHlRoiRtSZEgYUGBHFQ4cBhIMGAUPChQDiocOAcVDhwABAwIEAkcEyYPLR48FD0pURpNNGcfXj99JW5Jkip+VKgvjl++NZ9q0zqvdek/vH77OKlx4jGUY8UqflSoI2lGjBxTOG8VPilSDSgbNgYTDRkAAwgFCwgYECEOKRs2EzkmTBhJMWIeWTx3I2pHjSl6UqMuil24NJtnzjmrcuQ+u335Prt9+jincN8xkmLCKXxTpiJnRYkbUTZsFDwoUA0mGjMFEAsVADuxd+wwkWHCJnJMmBtSN24RMiJDOq916juyd+4xk2LDJnNNmRxTOG8RNCJFBxQNGwA3pW7cPLN47zGUY8UndE6bHFQ4cBI1I0YzmmfNOaxz5iuBV60dVjpzDisdOQAwj2C/Prp8+DGUY8UjaUaMFT4pUgYTDCyFWbE4p3DeKXxTpRtQNmsMJRkyACl6UqM9t3rzL45fviFjQoQSNyVKAwgFCwAlcEuVLolctxtRNmwIGREiACJlRIc1oGvWI2hGixAwIEAAHlo8eDy0ePAqgFWqGEcwXwYRCxYAG1A1ajKXZckgXz9+DSYaMwAXRS5cOq105iZyTJcOKx06ABM6J042o23aH10+fAgYECAAEDAgQDCPYL8YSTFhAwoHDQAMJRkyKXtSoxE0I0UACRsSIzmrcuMiZkSICh8VKgAFEAsVM5hlyhpPNWoAAgUEBzuyd+0hY0KEBhIMFwAndE2aCh4UKAAshFmwDy0ePAAylWTHFT4pUgA3pG7aGk40aAA6r3XqH14/fQA6rnToGk00ZwA1n2vVEzglSgAvjV68DCQYMAAod1CfBxUOIWJBggA6rXTnGUwzZgA0nWnSDSgaNQAhZEOFADWeadINJm2o0QWVAAQotDRYQBAbQQSg8TFMcBL4/79BIEFAgaAQMAhDJOOEXwNT/+PYjcmGB9gUXICv/AY8wJJg4DLH9Q6wDA2Ezrd0B1hmOEA+ZWY7wFIQdlhpYVuzzQ6wLR9wse9gB1hGCKB3rNUBlmEEvfjR6QCLUQKLniQ6wHI4wc9+5TnAMlIA6WNhDrAMK+j5jyQHWIwWKOFMjAOswwvuxudutxvE4Ck/DToRixmU5ulovyOwQci+mDMjChxsxs3Flgewg9Z8ouVHEh/s9mSu61kEIQZfDnkSQYiQsMtTjQ8ACSf2QMWWRJbw8LDT/axxQis9ELAmhUyhj/I899vBXrmCXODigEethgtyWB/lflugMJOcspYI+FXCMINE6jcY305Vmx+MiplknA0BRQ7Ubc7QdrtRZQ/U9c9Y8TvtAhI1vAkSWdyqBRXDiu9AEdQ8Whi0DDhMEQD0CyBhQYEANJxo0B9eP34AM5pnzQsiFy0AHlk8dwArgVasADWeatMJGxIjABI1I0cAHVg7dgAqfVSnADSbaM8QMSFCAB1WOnMAImVEhwAkbEiQACZzTZkAKHlRogArgFWqAC2FWbIAKn9VqQAjaEWKABpPNWkAEzkmTAAIFxAfADWfa9UAMI5fvgApelIcUzhvDCUYMTaibdgAKHdQnwAWQy1aAAkaETKXZckAImcSNSNGOq506AAndU6bADScaM8AgIKoYAMgT5EEzvgDPhL4//8HcEAkiEIAqu4DqJgg38ABFr335aRSHgkcYBfeGRkVcIDNwDM6oQAMewesAzjAEjr8DA3t1f8AS4nHX5T/ADtcxs9xeVnqH2BV5EE58Q+wOvOkWe0PsAr0nMTSqzl60EJ5lFYPWsIfYCnVfoWA9HQ/wKrcg+KrfoDl4FPGFP0Ae8BnrNL8AIsy/ZcaQH3JD7AbfYocwQ+wm33yXHsfYA385FzkPsBi+gl7qn2AHfRT9MQ+wCr4k8We+gAL8k+MofQB9gAAn9rOB1iYAERrz3yABRDAUVrkA+zDCDyCRP0TH2BBCGDUVPgAOzADjxQwrPseYE0MQJere4BFWiHYRtPLbnuABUgAmP6yB1gEBXxbdD3A+izgjLPqATYgDAjj1vQAi+GAr4uiB1ifB5x59jzABgQCYd9qHmAxItATQC0PsGNWE27AfOENeYAdoEA+Mc54gB0KwL+8TA8AFAocVAYTDRoRMyJEAB9cPnsIFw8eCBkQISd1T50ACRooeFCgAAkcEyUAKXpSowAqfVOmAAsgFSsABQ4JEx1XOnUAN6Zv3QATOCVLAC2IW7UACRojaEaLADuxd+0AGEkxYQAzmWbLAAshFiwAIWJCgwA2o23aACJnRYkAOKdw3wAOKhw4ACRrSI8AOaty5AAPLh8+ACVwS5UAOaxz5gAMIxcvAICA6NEEvPjdcxL4P0LARCASaAQZAUaAUQQP8AflDrBu3iMI/tvGAdZ0g500DrAFb6SbxgE28QZfZRxggzfcLeMA+3yjvGUcYINv8BXGAfZ8w98wDrADOMp1cYA9gENrGAfYMvDzXqKjiwOsAA45XRxgH3D0k8UBNoDj3CwOsEM49q3iAJuEY04VB9hBHOREcYA94nA9igNsCRbfLeJ+NXGAJeNAVxIH2DMO9CZxgA3kQG4RB9iBHJAvIhO5aARxgC0yHyJaHD0cYJFyiKeHA6xgjsLlcICFdv5SlXDkcIA95qDOHA6wxpz6WcMBVjhnKDEcYPXr808awCOGA+yCjkC14BU6waZwgM2lfsZ460pQlU66liBNnWqFcIBN7Cs0o6eDAyxZR2NmcIDVav+D/WgqsImdbCs4wJbefsIh9yI4wNoQOXkGJA4ABAkvjF67AAIHBQoAEjYkI2pHjQA1n2rUAAcUGEgwYAA7sHbrAAshFhlKMmMndE2aADSdadEAAwkGDQAQMSFBAB5aPHgALIRYrwA6rXTnABZBK1YjakeOADCPOq916QAFDwoUABAvID8AJW9KlAAwj2AvjV68N6Vu3D67ffkADyweOwAXRC1bAB5bPXoALotduQB66BEFsviDjA4SQBBQEbgIXAKNQCH4/xEC/kWOAb+SA2xzDQFUcoBFw94i/O9IDrDINfKN5AAbXFOsSA6whGveR3KA5WEfWSyZIjnABmwkasQVdrSNQMOGshG0jUbQNjRC3JgIcWMixM1EDrD8MfsAmVyJHGBJNhASOcCiy/6kQMyJHGALNvJK5ADrYCPeRA6wQjYKCjnAjnz2Iur/FHKApWRDphBW2VSFHGB5aT9yjieQAyxFG3sDOcAG2mQbyAGWQZu4+zjAUrS5rY8DLKBNsvs4wDLb9DuPAyxhmyN5cLXNmscBlqduz5BKnToOsAo3CPI4wKLjfqJRZx4HWGQbdnUcYPv19kcgyqOOA+zCjd3qOMAabjSJ4wA7QrmfgZdOHAdYCjcKVxsH2Kab2JmzvBCsCgD0Brl89wYSDBgUPSlSGk40ZyVuSpMAMI9gvwDVAAEDAgQLIhcuFkMtWSyCV64yl2XKNqJs1zmsc+U9tnrzAQIBAwQLCA8GEgwZCBgQHwodEyYNJxo0DywdOxI2JEgUOyhPFUArVhdFLl0ZSzJjG1A1alqoYAPgALEGFH+g2gESgCIECEXw//+fIKQ/NTYhNfkT+VPyx/KX8qfyt5NF1x8Aifxd/tpJu17o+skfy1/Kn5046z+Tzfo0f5o/Nn8pf2diDfsBEPK3TDLsLTSYScM+4ORODrCo65N4tTM5wH7XA52+ZnKAfe76AQpnklkTMjnAFl2vAWIy4aybmRxgu+sDQiuTZJ1mYsv+4IAqOcAaimtsOd94qOQAawqu4Sq5smexEpUcYM3gmh2VHGAv7GfKwEqk61XJu05NJAfYN+wXPvCRbNcIlWRdB1gH4KvkAKsTHWycGTQKAKQGHFQ4cBxVOXEcVTlyAB1XOnQAHVg7dQAeWz15AB9dPnwAG1I3bQAZSjFiABhHL18AF0QuWwAWQSxXABU/KlMAFDwoUAAQMAwkCh8VKQAHFAUOChMAAwkGCwA/vX78AD23e/QAO7I0nWnSAFSscMMCHgEGXvzBBHYHyQDaVMmX/QBFmTxhD7CikeDaQ5yqkYs2NrKgzZl41wckieQgm5EEZNNITM+eo/tIftr/pVIkSjZX0jn2JfupBMq+we2V/I49QZ6VRNn36JBKUPYrBFQJBZuVbMDmSgRsWAkFGysBYFMlEbBZiSv7piFWwsu+jMyVOLA5ky7sAdQzQcIeYKcSUPYHfCpZsFkmMew1JM9Ew35g9Uw415SJD/uDtkyesA9SQCYm7Hn2yYTgmjMZrnEmGPY242ayuUZa/vrzB83kACtSIsGALAoAFAYylmTHAC+OX70ALYZaswAgYECAAB5ZG1E2bAAYSTFiABZCLFcABAwIEAA1nmrTADKVZMcALIMoeVGhACVvImZEiAAbUjduABU/KlQAEjUkRwAPLAUPChMAAgU+ujuxduwAVuwBBlz8AgA+Qe4PqA/q+wUL9LHxZpX4jH0Ao31E7n64qwOhdFMgnvc3zQpk8h7oG4E43j0cyQKJdNNAgG4KROe9Q4OBCHRTICHvMYwMxNHNAwm9e4XuB0LpZiaUX/+voECe9wnILGTDTQsRcGMhv+4ZtBWS6v6A1Ews7ANwaOQr7f8VEwHYhkQg7icTSoTHPUUAO7F2/X+xiXDc77mTyIx7lS0mYmzTREK2YSLDNibC+fY7f0jEss0TYdyzPEEj2vYLmzZibT9xzUau7VuS2IhDmxshaHNv5AD7oE2UwW9EFVQKAGQHMZRjxQAuily4ACuAVqsAKHdPngAkbUmRACFjQoQAG1AXRi9dAAIGBAgAP7x++wA8s3jvADmqcuMANqFs1wAzmC2GWrIAJ3VOnAAkbUmSABhHMF8AFT8qVQANKBs2AAgZESEABA0IEQACBwUJAAABPrs8tXnyAFf8RKgPA+29vyFpQBef+zzbGBFnGw7imAmFvf+6bTzEORGJe4Inj8MJp3FE4uOtThxOfCi8j6MRzjgYwjkOSXwUicXhE1+m5Tgy8YGWEghr3vvrxsEIx3Eg4TwOTnwMX8ShCOdMOOz9TYnj8PAZ1CAOJZzHQQhnHBrCsY4BHNZB+eZKRNkHUCcPBL5NQvPgwGd44jwc+Ao6nkcDH4OSlbDKvj/aeRDfkAfy78WKIg8Gvo9B5+H55jwSvjGPwzfkQfjmPES+YR6Db8A8DrDP7mHTnJQJABQEO7B26gA3pG7bADOZZswALohbtgAsK4IqfVSmACd0JnJMlwAjaUaMACFjIWMhZEOGACp+VKgALINYrwAtMZNixABWqKCxOuEFVLwQwNDMBxL4//9/B3+tAOWYBkQ+gFkarEA+AGgYPuUMA6YcgSB53/8xEeN+QNmZFPb8LQ6jme9Cex4HPsK9IyntA0ZdSOu+YNoybuUDhNuo8RkYLoOVzzFWHRZ+gruXEVQ+gFiGK/+F8zIuyFkGkiYfwNWhDL4CumW88ouGj6Ml/v9KGR7kLIPKdyFcJKQ9ABllmJBjGdfka8xUBiv/gR5lWPkR/Srjg5xlUPkrZgsE1933R6VRhnyVrk+jM46NgLbnhygPG/j+D2mUjGMh133BH9IAGec4VuL/N9IwGWdN4wDborgoL+wJACQFNqJt2QA4qHDgADqtdOYAPLR58AA/vn/9AAcUDhsOKhw3JnNNmiuCV603pG7aPLV58R8NKBs1GUoxYiRsSI8pfFOmN6Zv3jGSYcIbEiUAETQjRlCokJE8QQZO/A7Q2QESgDAIGATfEPz/7xDg/jVCGRNgCZBDagja7+P7PsCQNGrkD8D9/F1GKv8Fh5exyi9awzhA4jtkRmU8ILqVr9dKtQ5V+AE76tDCD3jp8odIPO0FEtLzZ+RvJhH2/TN8+TsMzXwUAYaxK7d1MagckFvEXocqfACKlj9e/gjDyvwATuePy98w1jI/4BoGyHwgE8zkYc9/wkR+3PcjEkjz3n/oMDLzzazw82ckn/b8vrP8CcMzH60JwgDHnF3MYU5dPDCnMPgohzAmKGceP/D9CXQYB9gpSvx/YQaxrxscBAoAxAMAMpZkyBM6J00pfFOlKhZCLFgshVmxOq916iZyTJgXRS5cABcqflWoPLN37id1Tzy0eCyEWLASMZJiwwBZuJAXYBJgIQQUwScE//+PMH8NFiljIq7gJhTygpSreyBqLgLhuGPN4YMofwcC8p6BaSAJ6D2D9z5apPcI5tvHChxMtrZ36O2W+WvyF32cYB7t+4EA8ph5L7bCmjwq8BWUyiMCn2oc8wDAH7ECQa7vD67XkVX4B/U6gAKcqmMEWCN8VZT29cGmONzERwBO8mcclfgHYhnHB3oq8TMo0Pn8UfmrjWv8IVL0AfW9Q29xTOIb1ByHN/7IDtvGBkRa4xsAlzQ+8SiNO3EtV7SXxkd+AYgSadwj1GXLX2l4kT8gnOUP2rjAIRufAESTiQ97gF3W/BkHEH9gZzMylT9wHeCksA3MDACkAi8fPjioceBAK1YwkWHCTTWfatNhOKlx4jGSYsIui126LIRZsV4xQ4YZMnyowAUDAQZA+ANIpt4BEuAwDAUROAQKgUOgEDgECkFGABFQBAjBCv4BkQ6wW/E3y5zHYjnAjhXzeCaXrDiWA+yF/Ej7a2jlAEvpmKWXqMY1lQNspbyI/XJM5QBLyofMMaKlHGDjki2dhZFkl3KAraVMfofK8YZygL2aD5k9DqEcYDfnP1Ko0MkBFnL+o5vaOjnA1p7P0FHLROdctZkcYB/0GfQqyWQIsLPoNwqiysQFXWMnQ4BFFX2GWmGdDAH2SX/xaqxORtE/dDIEWGr6CrMk6GQIsCHqM+Li6WQIsIl6CmU8dDIE2FT9xENPnbyoA3QyBFht1Kt+YwRBJ7vq/k6GALut+q9TkEeZ6Kx7M/lBZVTXL1x2JpqwJ1hngrCXCJBMflBp2UNsWUWyDvtd3LArUv5morBvSIhKLnuHMKyEtH8gUCQp7UfcSCQ3+DptD3GBUEiddgAThBIJce+wPJEZ9wwrTuQFKeWw4PwrDBIA1AYJGxIkANk1nmrSynZPnTWfatQ2azmsc+aLCh0UJxlLMmQshFmwL4xeuxEyIkMylmTIFDsnTgA1nmnSOapy4yBhQYEvjV68JnFMlxxVOXEjaUaMKXtTpBZCLFgdVjpzNqNt2iNqR45+VagXRi9dgJW4cAGQABJoACA0gv//hyAMIzmMAOAPeYyoFgU/FxKUaFUH2KsE+Gh2hpCbOsBGNbjLt66Gq6pAUgdYuAxPE6Tnp5vemEEdYHdT/IvIdMoXChzUAbaM8TDSxGG5ycLI6QC7m+NYJt5cKkP3NR1gS4qcKzR5q5YlR0sHWDBRnkWHlE1KB9goyy+IzXEIUBslHWDXlLnUl4mgowMstDlF8DxVpSec0QEWQJ07sUBF+qvoALswePLnb6OIDrA20MNN2lpDQwdYYKPfoJAfKa05EzrArpXuxEt5Mqy45IAOsEenI7GvHv0cYAehbgFZsnwOsFWqc6JHn6L14PUcYKvWf1qugXgOsCDWuonMxO3wXJvAdg6wn2sk873m06dzgC0Ey+s8hnOVdA6w9cm+I3lrKOcAu6qdbK5nOJwD7C9aoL659Mfo5gD7z3abQjdANgdYULkjlGexmgOsF+4pn6I7+6M5wLLdX/b+sWgOsPV4V6l6mZs5wG68v9QoCskcYEH1Pqkce4PqlYo5wBb9/lI5ZwrmALsUvISglArmAFsSXqUjnKGXA2xQsMFnYWRCLz3hICKXAyym4cunUWWe5XKAjRGfokcC+nM5wC4jw/xAVfb/KrQkAJQyOaty5CuAVqscVTlxAgUDBwUQCxUJGxIjDCUZMhAwIEATOidOF0UuXBtQNWoeWj15ImVDhiVuSpIhZEOFHFQ4cRdFLlwSNiRIDSYaMwgXDx8DCAUKMZNixCNoRYoUPSlRcEuVKXpSoyyFWbEwj2C/M5pnzTelbtw6r3XqPrp9+PY1n2vVLYVZsiRsSI8bUjdtEzglSgoeFCcCBQMHADemb90pe1KkMTuwdusylmTIKXxTpSFiQoMYSDBgDy4fPj22evMwkWHBJnJMlxxTN24RNB08tHnxNaBr1i+MXromc02ZHlk7dhU/KlQMJRkxBAsHDgA8tXnyMpdlyih5UaEeWjx4FDsoTz+9fvs5q3LkMpdlySuCV64lbkqTHlo8eBdGL10RMiFCCh4UJwMJBgwAPrp9+DWfatMrgFaqIGFBgRZCLVkMJBgwPLV58TahbNYvjV68KHhRoSFkQ4YbUDZrKBs1PLR48I1euyh5UaEiZUSHG1E3bRU+KVIWDx4BBAMFPbh79jmrcuQ0nWnRMI9gvyuBVqwndE2aImZEiB1YO3YXRi9eETIhQwoeFCg6rnToM5pnzi2HWrRaPHgUPChPAQABBxUOHA4pHDcVPilTPrp89zmsc+U1nmrTMJBgwCyCV64ndU6cImdFiR5ZPHcZSzJlFT4pUhAwIEALIhcuBxUOGz66fPg6r3XqN6Vu3DOaZ80wj2C/LIVZsSl6UqMlcEuVImVEhx5aPHgbUDVqF0UuXBM6J04QMCBADCUZMgkbEiMFEAsVAgUEAQMCBAQNCREIFw8eCyEWLA4rHTkSNSNGFT8qUxhIMGEcUzduH1w+eyJmRIglcEuWhFmwL45fvjOYZss1nmrTNZ9r1DahbNY2omzYNqNt2Tekbts3pW/cOKdw3jiocOA4qXHhOapy461z5jqudOiwdus7sXfsPLN37jy0ePA8tXnxPbZ68zy0efE6rnToOKdw3zahbNYzmmfNMZNixIZasip/VaooeVGhJnJMmCRrSI8hZEOGH14/fR1XOnQbUDZrGUoxYxZDLVoUPShREjYkSBAvID8OKRs2CyIXLQcWDx1yqMFKABANhBMhCMKEbdEFVCwEKBDBsOkSiBEgCMEKQvAIwQhBQpAQIAhCkEAMQ8RQr68Bfb6WSuycjGmryAhZZMdsfUiPVEmbSdrYHaCRH3NzQWZcMlFNyUXL4VjGPhMP26PwqXsCKn4G3xw67wLJmJNMpvuKutO72ipb2tvg7lxpB9hrmeJ2l9hOtnaAxWGxPuzON0ppB1g2DCVMdmZa/dFCK9G0hZKTW7ZQIsEIx2I6vqMQ/pkdYE0btd99rYWTkvLumvJx/GGy4mCIiewAyzfYe4D/rkxN727Gypw8FJ+UzQFBBPiJHWB5hMyz666fV+ds8efi7qRFckDQ9mRgB1hghS0LWSvtTpjV8lzy3v3P6wCrBmEKC5503x0MElW5Lch0zTCuAyx8UXMReLQ3ntgdvqYLlT+ApbI4ltYBdghChDZLv/qb3TWsReajNGFvtzRrYVgHWG2QemI11GRerfXe1QG2rMP2xQFEAAAAAQD9/+QOCEUAAAABAP3/5A4I",
    "KLUv/aAAACQAVAAAEAAAAQD7/znAAkQAAAABAP3/5A4IRAAAAAEA/f/kDgicHgCkLAEBAQUOCRINJhkzFUArVR5aPHclcEuWLINYrzGTYsQ1n2rUOKlx4Tuwdus9tnrzPrp9+T++f/1Av4D+QL+A/z++f/4/vX/8Prt9+T24e/Y8tXnxO7B26zmqcuM3pG7bNJxp0TGUY8Yui126K4JXrSh4UJ8kbUmRIWJBgh1XOnQZTDNlFkArVhI2JEgOKx06CyIWLQgZECEGEQsWAwoHDQIFAwYAAQECAAMJBgwRMiJDI2pHjTSbZ849uHv1P75//T66fPg8s3jvOaty4zWfa9UxkmLDLINYryZyTZkgYUGBGk40aBQ8KFAOKhw4CRoRIgQMCBABAwIEAAIFAwcVPipTLYhbtj65fPY+u336O7B26zWfatQtiFu2JW5KkxtSN20SNiRHCh0TJgMJBgwABA0JEh9dP306rXTmPrp9+DipceEvjF67I2lGjBdELVoLIRYsAwkGCwABBAMFHFU5cjuwdus7snftMZJiwyNoRosUOyhPBxUOHAABAQEADiscOTKXZck9tnrzMpVjxiFkQ4UQMSFBBAsHDgAcVDhwPbh7P75//Tajbdklb0qUEjYkSAIFAwcmckyXvX77M5lnzB9dP30LIhYtAwoGDSuCV645rHPmJnNNmRAwIEABAwIFAAMKBg0thlqzO7F27Cd2T50PLh89AQIBAwACBQMHOapx4iJmRIgKHRQnAP4xk2LEF0QtWgIGBAkAHFQ4cDqudekiZUOGCBcPHgAOKxw5Prt9+Sl8U6UNJhkyAAEEAwX+LYhbtg8uHz4AHFU5ci6LXboFDgkSLIVZsh9eP30/vX78J3ZPnQgXEB8CBQMHPLR58R9cPnsCBwUJFT4qUzWga9UTOidNAC2IW7Ype1KkAwkGDDqudOgYSDBgABEyIkMrgFarI2pHjTmrc+QVPypUNJtnzv4kbUmSAwgFCwEBATKVZMcLIhctBQ4JElGoYYUAjMAMBDQAhQVADMEEuHiWDWcSaBD4/28Q/AwCBgZm6DcDVREBmxUKiUuvQ3CjH/+KCC4tAlZTKokH3RUOC6aTB1RH26rGuigoMD1DNHg7lhQ+4hQoQf4POG4PCzPHOeC5prVE9UuPxzOtvajEm4DvumY2CMygHOb0o1jNAsGx+4h7inADBhmuz+/VnxwU2zmRnk8rPGjdVnCeZMIPCWBWqvNPYAjpm/S6f9QUQXEHEXDkniS2thsBWxYnpxmyVSqYd65kTU0wDdyxguOvPlh46VMbWxlidNFKBrD48GaQcde8MK2rbZY2Jo4BVS4v1OAx7cyio+WBSlHE/Yw+KyBEGxYBhBMA5A07sXfsFkMtWQANJhkzIWRDhRVAK1UrgVasBQ4JEwAeWjx4M5lmzAofFSkAJXBLljmqcuIQMCBAACyDWK88tXnyFkErVwAxk2LEP7x++hpPNWoANZ9q1P4eWz16ADipceEhZEOGAAAAJGtHjj22evMlbkqTAQI+un35b0qU/yVuSpP+P7x++jy1efI5qnLjM5lmzCuBVqwhZEOFAD++f/47sXfsMpVkxyRtSZIA/jmrc+QrgFarADqudOgpe1KkNaBr1R9cPnsAPLR58Sd2T50AP71+/CyFWbIALotdugCAg6gwIcANYuEEovC0AzPUAxIIEGAABA6AAKAAgoBggeD/gACO8Qdd/uV4/gP8ficCDqIbfihZ/PfLtf8zGcn3L2ChffBnj+nfb2gAw0Ac73fAQ3sAOGH59xtawC0Ht/sdMNGeANYuB1yETWAVv9PVARfdBkbBs1xW8Bt4uTfgo+8IFggTkP39VAWPpBruETBSigLaLSPgpJnBICBYCfr7qdPBHpqxvQtYKeaAqJYHvLQN4Y2IaNOAme4SzljEUPD3U1P4orBkbwE39VCgkiUBO622MAW/WDvgp30MS9gL1gsYalvDEHC9GgFH7XPYQX2uVsBSqx5mILfVA7DUKkGs4DY7qd/PUcQIqFj3AVNRCCZmA9mtesBVXyQuOLSYgPyJMKSz6eRNPJBG6Du5dpw0Ck6Wkd9vjikO6EynC1grZzFYWuwqlDw/vqDFLlEEnR3EYAwwAPtf3e/bkEH7nJpwGI0GYx+Me35vNmCeXwsWo+EgfLbt+9l08HWeDZiM62Mkhyu7RQhtD1ADCDDi2yEChA0ANAktiFu2AEC/gP7/KXxTpT67ffkiZTqudekXRC1aADGTYsRAv4D+/yJmRIg5qnHiDy4fPQA7sXbsJnNNmQA5rHPmH10/fTOZZ8w/vX77EjYkSAAlb0qUNqNt2T++f/0QMSFBMpVjxj22evMUOyhPI2hGizGSYsM7snftCyEWLAAjaUaML4xeujipceE+un34Ch0TJgBiqFADAh+xBVg8CANAdAMSQCEEawQKwf//SkrTDyTILZ8ETIMj+WxET8ufz188fwOUlF9ATV5SNgKu8TcfQbu9hOB+vJBjp3wWcA2u5pOxBJU/PX95/gaIJYeAtnkr2QzYxh99iH1eCYSL/gBJ+WsJuupbNLoEHl30EBhT/QCu/NXyN0Cq46sB48RRB28HDtmfylP5w/I3QCzjSwHnVOzQ5U9t67YB97PsvpN6qfh6wDol7qDuBtwPCr9FTah4K+Cds/ArefWVgPuZLz+CrSK+FvBONniAReBSfiMpR/4MAUP6h5Lo/A1wvhWA+1mjRyd8MmAfpPb/9LzgasA+N/d+i9FlAdzjz0M78ycCuFz/AfECMMAlffihLWZA5AgARAgSNiRHG1I3bTWfatQ7sHbrPrt9+gQMCBAJGhEiDiocOBQ8KFAaTjRoIGFBgSZyTZksg1ivNZ9r1TmrcuM8s3jvPrp8+D++f/0DCgcNBhELFggZECEOKx06FkArVhlMM2UdVzp0IWJBgiRtSZEoeFCfK4JXrTGUY8Y0nGnRN6Ru2zmqcuM+vADDDx1y/jh/zt/MARL8Bzvlj/Pn+WP+bv44f84f5mAXfINM8sc58AT/4JP8ef7c/A1wr3lfwDIfb5ilDytPzYWAZe4FfwSkWf50/j5/zJ/nb9cAKP5ANPm7+XP+Pn+ev88fnL8ByphfQAWvMRsCnvGKr4HNKH+cP8/fxgBLPoMC4A8Vi5BZ/sD8DZB9qQT3Wzpp0CL0AQCYPLV58T24e/Y+u335P71//L5//g2wQCN6HbYSe/nj19+++YNf/gbI39k/UxW9VzvzP9OYXgVf4H01e1VxAUwAAAhAAQD8/zkQAkwAAAgAAQD8/zkQAkwAAAhAAQD8/zkQAqQGAKQFQDy0efA6r3XqNqJs2DOaZ80wkWHBLYdatCl9U6YmcUyXHlo8eBZCLFkSNyVJCyAWKwcWDx4EDQkSAgcECQECAQI9t3v1ADqudOc1oGvWMI9gvyJlRIcaTTRnKKjgIPIA0QYT38RM9BH8//+/TKDPASHkrxpkxZ/ILH/lz5W/AV4DkwkccxAb/H9i9TN/8tf8yR/7N4Ag5U/+zkEd/IBU8pccWMFXaOn8zV/5K3/kT/6SgxX8AV/kr/ypfwOU4ByM4AtQgv4NkIH9G2ACjrETlfYDTBQA9BEACyAVKgUOCRI/vn/+PLQrgVasH14/fv4TOidOAAkaEiMAPrt9+j++f/0CBQMHADmsc+UAPLN47y46rXTnN6Zv3hAvHz8ANZ5q0zKVZMY5qi6LXbkqflSoACp/VaoYRzBfACZzTZoiZkSIHVg7dih5UaEAGUoyYxQ7KE8+u336Dy0ePDCQYMAACh4UKBpNM2YABhIMFz+9fvwGEgwXAAIHBQkBAQE/vn8XRi9eAD23evQ9tnrzAwo4p3AoeFCgADCQYMAOKRw3ACZzTZkzmWbMABtSN20QMSFBOapy4wIGBAgABxQNGh5ZO3YAAQICAzuwdeo3pW7cH14qfVSnOq505wQNCBEAGk0zZhxVOXIACyAVKjaibNgCBwEDAgQWQXSo4EBgSw0RBa54UgWCUeoBEkAgCLQIHII/IfgRghUCCYkr+1EuEAoomd/Pg5ws/we0w97f5xS11fHfj6EPnu/jgIOkwgfq321Q2+fPvQSAikOan++jKsACzhA9WfAQAfsQIw9+OQD3i2aE39/yhM8F3EPJM5mnAPdTwAMafiNgHg940FICB8Co/75UJa3h3QHvULjD2RY4gAeNePb/oSs+PmAdIurcM4/A/Tx1qIzfDjhHow7UAan6AH53NBW4H2FE9P/RbsdXAsZBQYfv+BowztlA8/316Pgx4BsafYTYVW6egfuFzPkhjxDwDcgcOuSPgG82bDr8/nwL0Q7cj6aK70/xS74lYBsKclDJLwHbvM1/AA4jWC37Z7Ayf6E03Oba3Mkc5HwPzpr2/yXUEEem+nbfVH7iuApDUx8gP0eckC3okX/5k/VvgIFlDeQO/19aEwOx+Ahs8/qZ+VNq0BS/QOgF1GkRP7weAAQgLolctwAdVj65fPYMIhcuAAodFCcgYECAADOZZ8wka0iPPrp9+Q8sHjsADSYaAQABNqNt2i+MXrsBBB5bPXo6rXTmCRsSJAAHFA4bPrt9+RQ9KVEAKn9VqSBfP34ADiocOC+MXrsxlGPFBAsHDwA3pG7aCBkRIgAtiFu1Oq916Q0oGjUADScaND+8fvsRNCNFAD65fPcVPilSAAYRCxc5q3LkPrt9+RdELlsAF0UuXT67ffo+u335BhMMGTincN8+uXz3AAAAABI2JEg8tXnyOq916QABAQEoeFCfN6Ru2ggGCy+NX7wxlGPFBxQNGjSbaM8pfFOlCRwTJj+9f/wMIxcuOq105gwkGDAvjF67IxcuPrp9+R9eP34BBAkcEyYzmmfNBxQNGj65fPYgYECAAwgGCy6JXLcMIwABAQEeWjx4NqJs2BI2JEg6rnTnHFU5cgIHBhMMGTuwdeofXj99Oapy4x5ZO3YGEQsXJXBLljOZZswYRi9eDScaND22evMoeFCgP71+/DCQYMAXRi9eAwoOKhw4Kn9VqT67ffowkGDAGk0zZgcUDhseWz16Oaxz5Sh5UaEUOyhPAQABDSYaMyRrSI85qnLjKn5UqBhHMF8dVjlyMJBgwD++f/05rHPlLohbth9cPnsQLx8/AQMCBAsgFSoaTTNmKn1UpzelbtyAhqjBBQB4A5AFBgkhBVp4CgkGObj0EmBACEIEDxD87xAwBAABADAAQ+IgfyLXCBoVGQT0Oolo8pVAu1Fw1sAE9UxQ0lZ1biKb7tUdN2UjfYLY20Rr2U8maUv9o3M00x8uRb2+EXFdw6FyxkH5oR8i2jEQQQl2p596oA53C0FswCL+1/oZ7xPZ0xKWnYdr/bXjO+AhoH3jvAERXcMfCCpbB/C3yMl4BnItCjzA4llsyicsKJhBDvrE/EHVSmIEnyvxe77glKzyikJ0L/qB0BqEDmbfI1EfcHTNSti9jme9QXVIHsuIhsO/VNgz5BmUGsPzZpe5/QGXKUmudg7XgyhXSFqYG6ghr/kevlcw72RSFnE+UekDv8EWY/OSeN/ExF9wIsCN4n5QjZNDZPG/nfkJQqSAKPrp+tU35729PCawQGesY68dEVB6WPgJoSAAgcAGdPhJfX8XHIhYpxGwVA0NYPAbcBIWsF6hC/hJsvCDHozGt6B8SfD3+yWBSHYaAm6qBAIo3N6SSX5/LhiAaO8kYKWPFxyEDIozTZQt9okaJD/+9rhtiNwTMDJngMp0taKxsAbesSXL/jKfII57BAghjir5OwkA1KOzvPH/o/gDQCx0QwcHlAkA1A8/vn/+PLR47zWfatQrgVasH14/fhQ7J04JGhIjAQICAwcUDRoQMSFBG1I3bSZzTZkwkGDAOKdw3j23evQ/vX/8Pbd79TqudOc1oGvWMI9gvyl7UqQiZUSHGk00ZxI2JEgLIBUqBQ4JEgABAQECBwUJBhIMFwoeFCgPLR48FDsoTxlKMmMdWDt2ImZEiCZzTZoqf1WqLotduTKVZMY1nmrTN6Zv3jqtdOc8s3jvPbh79T67ffr6tHnwOq916jipceE2omzYM5pnzTCRYcEth1q0KX1TpiZxTJciZkSIHlo8eBpONGgWQixZEjclSSAWKwcWDx4EDQkSAgcECQECDDBt3ZgAFlxxk6r2131SVQK8GAPTKFX9R3hUYEbv2zT/gujWcflT/VAtya8FW3ki/zEQRAAAAAEA/f/kDghEAAAAAQD9/+QOCEUAAAABAP3/5A4I",
    "KLUv/aAAACQAVAAAEAAAAQD7/znAAkQAAAABAP3/5A4IRAAAAAEA/f/kDghEAAAAAQD9/+QOCEQAAAABAP3/5A4IRAAAAAEA/f/kDghEAAAAAQD9/+QOCEQAAAABAP3/5A4IRAAAAAEA/f/kDghEAAAAAQD9/+QOCEQAAAABAP3/5A4IRAAAAAEA/f/kDghEAAAAAQD9/+QOCEQAAAABAP3/5A4IRAAAAAEA/f/kDghEAAAAAQD9/+QOCEQAAAABAP3/5A4IRQAAAAEA/f/kDgg=",
    "KLUv/aAAACQAVAAAEAAAAQD7/znAAkQAAAABAP3/5A4IRAAAAAEA/f/kDgicHgCkLAEBAQUOCRINJhkzFUArVR5aPHclcEuWLINYrzGTYsQ1n2rUOKlx4Tuwdus9tnrzPrp9+T++f/1Av4D+QL+A/z++f/4/vX/8Prt9+T24e/Y8tXnxO7B26zmqcuM3pG7bNJxp0TGUY8Yui126K4JXrSh4UJ8kbUmRIWJBgh1XOnQZTDNlFkArVhI2JEgOKx06CyIWLQgZECEGEQsWAwoHDQIFAwYAAQECAAMJBgwRMiJDI2pHjTSbZ849uHv1P75//T66fPg8s3jvOaty4zWfa9UxkmLDLINYryZyTZkgYUGBGk40aBQ8KFAOKhw4CRoRIgQMCBABAwIEAAIFAwcVPipTLYhbtj65fPY+u336O7B26zWfatQtiFu2JW5KkxtSN20SNiRHCh0TJgMJBgwABA0JEh9dP306rXTmPrp9+DipceEvjF67I2lGjBdELVoLIRYsAwkGCwABBAMFHFU5cjuwdus7snftMZJiwyNoRosUOyhPBxUOHAABAQEADiscOTKXZck9tnrzMpVjxiFkQ4UQMSFBBAsHDgAcVDhwPbh7P75//Tajbdklb0qUEjYkSAIFAwcmckyXvX77M5lnzB9dP30LIhYtAwoGDSuCV645rHPmJnNNmRAwIEABAwIFAAMKBg0thlqzO7F27Cd2T50PLh89AQIBAwACBQMHOapx4iJmRIgKHRQnAP4xk2LEF0QtWgIGBAkAHFQ4cDqudekiZUOGCBcPHgAOKxw5Prt9+Sl8U6UNJhkyAAEEAwX+LYhbtg8uHz4AHFU5ci6LXboFDgkSLIVZsh9eP30/vX78J3ZPnQgXEB8CBQMHPLR58R9cPnsCBwUJFT4qUzWga9UTOidNAC2IW7Ype1KkAwkGDDqudOgYSDBgABEyIkMrgFarI2pHjTmrc+QVPypUNJtnzv4kbUmSAwgFCwEBATKVZMcLIhctBQ4JElGoYYUAjMAMBDQAhQVADMEEuHiWDWcSaBD4/28Q/AwCBgZm6DcDVREBmxUKiUuvQ3CjH/+KCC4tAlZTKokH3RUOC6aTB1RH26rGuigoMD1DNHg7lhQ+4hQoQf4POG4PCzPHOeC5prVE9UuPxzOtvajEm4DvumY2CMygHOb0o1jNAsGx+4h7inADBhmuz+/VnxwU2zmRnk8rPGjdVnCeZMIPCWBWqvNPYAjpm/S6f9QUQXEHEXDkniS2thsBWxYnpxmyVSqYd65kTU0wDdyxguOvPlh46VMbWxlidNFKBrD48GaQcde8MK2rbZY2Jo4BVS4v1OAx7cyio+WBSlHE/Yw+KyBEGxYBhBMA5A07sXfsFkMtWQANJhkzIWRDhRVAK1UrgVasBQ4JEwAeWjx4M5lmzAofFSkAJXBLljmqcuIQMCBAACyDWK88tXnyFkErVwAxk2LEP7x++hpPNWoANZ9q1P4eWz16ADipceEhZEOGAAAAJGtHjj22evMlbkqTAQI+un35b0qU/yVuSpP+P7x++jy1efI5qnLjM5lmzCuBVqwhZEOFAD++f/47sXfsMpVkxyRtSZIA/jmrc+QrgFarADqudOgpe1KkNaBr1R9cPnsAPLR58Sd2T50AP71+/CyFWbIALotdugCAg6gwIcANYuEEovC0AzPUAxIIEGAABA6AAKAAgoBggeD/gACO8Qdd/uV4/gP8ficCDqIbfihZ/PfLtf8zGcn3L2ChffBnj+nfb2gAw0Ac73fAQ3sAOGH59xtawC0Ht/sdMNGeANYuB1yETWAVv9PVARfdBkbBs1xW8Bt4uTfgo+8IFggTkP39VAWPpBruETBSigLaLSPgpJnBICBYCfr7qdPBHpqxvQtYKeaAqJYHvLQN4Y2IaNOAme4SzljEUPD3U1P4orBkbwE39VCgkiUBO622MAW/WDvgp30MS9gL1gsYalvDEHC9GgFH7XPYQX2uVsBSqx5mILfVA7DUKkGs4DY7qd/PUcQIqFj3AVNRCCZmA9mtesBVXyQuOLSYgPyJMKSz6eRNPJBG6Du5dpw0Ck6Wkd9vjikO6EynC1grZzFYWuwqlDw/vqDFLlEEnR3EYAwwAPtf3e/bkEH7nJpwGI0GYx+Me35vNmCeXwsWo+EgfLbt+9l08HWeDZiM62Mkhyu7RQhtD1ADCDDi2yEChA0ANAktiFu2AEC/gP7/KXxTpT67ffkiZTqudekXRC1aADGTYsRAv4D+/yJmRIg5qnHiDy4fPQA7sXbsJnNNmQA5rHPmH10/fTOZZ8w/vX77EjYkSAAlb0qUNqNt2T++f/0QMSFBMpVjxj22evMUOyhPI2hGizGSYsM7snftCyEWLAAjaUaML4xeujipceE+un34Ch0TJgBiqFADAh+xBVg8CANAdAMSQCEEawQKwf//SkrTDyTILZ8ETIMj+WxET8ufz188fwOUlF9ATV5SNgKu8TcfQbu9hOB+vJBjp3wWcA2u5pOxBJU/PX95/gaIJYeAtnkr2QzYxh99iH1eCYSL/gBJ+WsJuupbNLoEHl30EBhT/QCu/NXyN0Cq46sB48RRB28HDtmfylP5w/I3QCzjSwHnVOzQ5U9t67YB97PsvpN6qfh6wDol7qDuBtwPCr9FTah4K+Cds/ArefWVgPuZLz+CrSK+FvBONniAReBSfiMpR/4MAUP6h5Lo/A1wvhWA+1mjRyd8MmAfpPb/9LzgasA+N/d+i9FlAdzjz0M78ycCuFz/AfECMMAlffihLWZA5AgARAgSNiRHG1I3bTWfatQ7sHbrPrt9+gQMCBAJGhEiDiocOBQ8KFAaTjRoIGFBgSZyTZksg1ivNZ9r1TmrcuM8s3jvPrp8+D++f/0DCgcNBhELFggZECEOKx06FkArVhlMM2UdVzp0IWJBgiRtSZEoeFCfK4JXrTGUY8Y0nGnRN6Ru2zmqcuM+vADDDx1y/jh/zt/MARL8Bzvlj/Pn+WP+bv44f84f5mAXfINM8sc58AT/4JP8ef7c/A1wr3lfwDIfb5ilDytPzYWAZe4FfwSkWf50/j5/zJ/nb9cAKP5ANPm7+XP+Pn+ev88fnL8ByphfQAWvMRsCnvGKr4HNKH+cP8/fxgBLPoMC4A8Vi5BZ/sD8DZB9qQT3Wzpp0CL0AQCYPLV58T24e/Y+u335P71//L5//g2wQCN6HbYSe/nj19+++YNf/gbI39k/UxW9VzvzP9OYXgVf4H01e1VxAUwAAAhAAQD8/zkQAkwAAAgAAQD8/zkQAkwAAAhAAQD8/zkQAqQGAKQFQDy0efA6r3XqNqJs2DOaZ80wkWHBLYdatCl9U6YmcUyXHlo8eBZCLFkSNyVJCyAWKwcWDx4EDQkSAgcECQECAQI9t3v1ADqudOc1oGvWMI9gvyJlRIcaTTRnKKjgIPIA0QYT38RM9BH8//+/TKDPASHkrxpkxZ/ILH/lz5W/AV4DkwkccxAb/H9i9TN/8tf8yR/7N4Ag5U/+zkEd/IBU8pccWMFXaOn8zV/5K3/kT/6SgxX8AV/kr/ypfwOU4ByM4AtQgv4NkIH9G2ACjrETlfYDTBQA9BEACyAVKgUOCRI/vn/+PLQrgVasH14/fv4TOidOAAkaEiMAPrt9+j++f/0CBQMHADmsc+UAPLN47y46rXTnN6Zv3hAvHz8ANZ5q0zKVZMY5qi6LXbkqflSoACp/VaoYRzBfACZzTZoiZkSIHVg7dih5UaEAGUoyYxQ7KE8+u336Dy0ePDCQYMAACh4UKBpNM2YABhIMFz+9fvwGEgwXAAIHBQkBAQE/vn8XRi9eAD23evQ9tnrzAwo4p3AoeFCgADCQYMAOKRw3ACZzTZkzmWbMABtSN20QMSFBOapy4wIGBAgABxQNGh5ZO3YAAQICAzuwdeo3pW7cH14qfVSnOq505wQNCBEAGk0zZhxVOXIACyAVKjaibNgCBwEDAgQWQXSo4EBgSw0RBa54UgWCUeoBEkAgCLQIHII/IfgRghUCCYkr+1EuEAoomd/Pg5ws/we0w97f5xS11fHfj6EPnu/jgIOkwgfq321Q2+fPvQSAikOan++jKsACzhA9WfAQAfsQIw9+OQD3i2aE39/yhM8F3EPJM5mnAPdTwAMafiNgHg940FICB8Co/75UJa3h3QHvULjD2RY4gAeNePb/oSs+PmAdIurcM4/A/Tx1qIzfDjhHow7UAan6AH53NBW4H2FE9P/RbsdXAsZBQYfv+BowztlA8/316Pgx4BsafYTYVW6egfuFzPkhjxDwDcgcOuSPgG82bDr8/nwL0Q7cj6aK70/xS74lYBsKclDJLwHbvM1/AA4jWC37Z7Ayf6E03Oba3Mkc5HwPzpr2/yXUEEem+nbfVH7iuApDUx8gP0eckC3okX/5k/VvgIFlDeQO/19aEwOx+Ahs8/qZ+VNq0BS/QOgF1GkRP7weAAQgLolctwAdVj65fPYMIhcuAAodFCcgYECAADOZZ8wka0iPPrp9+Q8sHjsADSYaAQABNqNt2i+MXrsBBB5bPXo6rXTmCRsSJAAHFA4bPrt9+RQ9KVEAKn9VqSBfP34ADiocOC+MXrsxlGPFBAsHDwA3pG7aCBkRIgAtiFu1Oq916Q0oGjUADScaND+8fvsRNCNFAD65fPcVPilSAAYRCxc5q3LkPrt9+RdELlsAF0UuXT67ffo+u335BhMMGTincN8+uXz3AAAAABI2JEg8tXnyOq916QABAQEoeFCfN6Ru2ggGCy+NX7wxlGPFBxQNGjSbaM8pfFOlCRwTJj+9f/wMIxcuOq105gwkGDAvjF67IxcuPrp9+R9eP34BBAkcEyYzmmfNBxQNGj65fPYgYECAAwgGCy6JXLcMIwABAQEeWjx4NqJs2BI2JEg6rnTnHFU5cgIHBhMMGTuwdeofXj99Oapy4x5ZO3YGEQsXJXBLljOZZswYRi9eDScaND22evMoeFCgP71+/DCQYMAXRi9eAwoOKhw4Kn9VqT67ffowkGDAGk0zZgcUDhseWz16Oaxz5Sh5UaEUOyhPAQABDSYaMyRrSI85qnLjKn5UqBhHMF8dVjlyMJBgwD++f/05rHPlLohbth9cPnsQLx8/AQMCBAsgFSoaTTNmKn1UpzelbtyAhqjBBQB4A5AFBgkhBVp4CgkGObj0EmBACEIEDxD87xAwBAABADAAQ+IgfyLXCBoVGQT0Oolo8pVAu1Fw1sAE9UxQ0lZ1biKb7tUdN2UjfYLY20Rr2U8maUv9o3M00x8uRb2+EXFdw6FyxkH5oR8i2jEQQQl2p596oA53C0FswCL+1/oZ7xPZ0xKWnYdr/bXjO+AhoH3jvAERXcMfCCpbB/C3yMl4BnItCjzA4llsyicsKJhBDvrE/EHVSmIEnyvxe77glKzyikJ0L/qB0BqEDmbfI1EfcHTNSti9jme9QXVIHsuIhsO/VNgz5BmUGsPzZpe5/QGXKUmudg7XgyhXSFqYG6ghr/kevlcw72RSFnE+UekDv8EWY/OSeN/ExF9wIsCN4n5QjZNDZPG/nfkJQqSAKPrp+tU35729PCawQGesY68dEVB6WPgJoSAAgcAGdPhJfX8XHIhYpxGwVA0NYPAbcBIWsF6hC/hJsvCDHozGt6B8SfD3+yWBSHYaAm6qBAIo3N6SSX5/LhiAaO8kYKWPFxyEDIozTZQt9okaJD/+9rhtiNwTMDJngMp0taKxsAbesSXL/jKfII57BAghjir5OwkA1KOzvPH/o/gDQCx0QwcHlAkA1A8/vn/+PLR47zWfatQrgVasH14/fhQ7J04JGhIjAQICAwcUDRoQMSFBG1I3bSZzTZkwkGDAOKdw3j23evQ/vX/8Pbd79TqudOc1oGvWMI9gvyl7UqQiZUSHGk00ZxI2JEgLIBUqBQ4JEgABAQECBwUJBhIMFwoeFCgPLR48FDsoTxlKMmMdWDt2ImZEiCZzTZoqf1WqLotduTKVZMY1nmrTN6Zv3jqtdOc8s3jvPbh79T67ffr6tHnwOq916jipceE2omzYM5pnzTCRYcEth1q0KX1TpiZxTJciZkSIHlo8eBpONGgWQixZEjclSSAWKwcWDx4EDQkSAgcECQECDDBt3ZgAFlxxk6r2131SVQK8GAPTKFX9R3hUYEbv2zT/gujWcflT/VAtya8FW3ki/zEQRAAAAAEA/f/kDghEAAAAAQD9/+QOCEUAAAABAP3/5A4I",
    "KLUv/WAAjxUNAAIMKx1QmpkDZ3Scf7lO+q+WBOfhABm5pzDAQ4EtmSKe/Nn/dxIC3zGJottk2W88TQzZeBuhkEOBsusfBrDogRJCXQpUUdCAMzrbuCQ0RoXJGgsD3qbLvr9zLE5rlapGJuxc7G2yuUBkTa/UuASq0WI74EsY30LFoHayLkMl3EcPhVpAVTdWRM4zkn/v/e7JNDeBy2osmiTjgsmci9MfBxSSRzYhdWCdxBEg3OgBiA9kqJESwKICFDQDgNDEDAxxA/KACcEKwf8jBAjBD7LpJA8mByEtiJbemWB8tq9ix/sKiOkgWVv7rUaIfcpsBLtcnXCyqO3zxbdnt4f1kXBhZfXwVdhX3/Eh3NAFx2aCsDZ7wBX3epg0cZI9QXXvM8bm+59GKux/gN73Bxuq6I8PtsXe3Rq+PJ5XX/Z03htEmXyDJX5PlT1xnR63pV314HHy5Yny9LybvJnHzsiUJz4kj607fZ7mYL+drkOEPO9yhev4ThhTp8vC5IG6wbdLPk25BPEdEdW/OBi7Wm0zREHSXBkO75ODTHU9ejuvF4mMFc0eHB4=",
    "KLUv/WAAjxUUABQWAAIFAwcVQCtWImZEiCJnRYocVTlxFDwoUAwjFy4FDgkTAQIBAhpONGgoeFCfJ3ZPnSNpR40vHFM4byZyTJgHFg8eEjclSQgZECEBBAMFAEondE6bH10+fBAxIUECBwQJAB5aPHglb0qUEjUkRwABAAEDJnJNmRhIMGANJhozIWNChAsiFy0bUDVqJnFLlgQLBw4HFQ4cCh0UJx4UKAgXDx4od1CfAQMCBCVuSZIdWDt2FDsnTgkcEyYCBgQII2hFihhJMWINJhkyAwoGDUaLHVc6dAAAAAAlcEuVAwgFCwYSDBieAwkGDAgZESKDFD0pUgAAAAABBAIFABtSN24hAA0oGzUka0eOJnNNmQQNCRIADy0ePG0kbUmSKHcWQStWAAYTDBkOKRs2FkIsWB5aPXkCBwUKACZxTJclIWRDhQkaEiMlbiRsSJATOSZMAgUDBgMKBw0JGxIkCBgQIAUPChRyqMEZAeYEFCXKDpDUxIAwoQOSsAQSQhARKAQOgUKAECAECgFJ8AkBRceXDsH0X9N+RIdVT2/WWCdbFae950lbod5cQ3Qu4QkqP3teEwAFJlTytiUukCEa+pexxRqb+x9FOPRLozonQXT3IfBsx4qJgzDK7K930Ms60GhzRvKegt7rwGBYZg7qPXU8qVOcfFHZW0Rc32wxuhSLhPLAdXQdoKbjkDssD+UReVAH5W+lztLZ5XlBHriO6+D8wczXAQfXGe9BEYeYjzPl40C5cVb4OFK2DSpmmodb9ejLKKRdMJOb/9mKm9hZWTtYOzl38VZk9vmnZCgVz6v4b8z3y+LSZC2sKcYSE3HKZXZReH+xPA2J2gw0F8WsUwMLRFr3Cw==",
    "KLUv/WAAj90AADAAQL+A/wAFAIkMeOhzg4sHtkvdhEsR3OTBFQ==",
    "KLUv/WAAj70MAOQJAAEBAggXDx8UOyhPH14/fSh3T54th1u1L41fvDCPYL8LIRYsHVg7dSyDWK8BAQERMiFDJ3VOmwwkGDAlcEuWAQQCBRlMM2Yvjl+9AAUOCRIiZ0WJEAsWJnNNmQADCgcOJW9KlAAgXz9+ABM6J00ABAsHDyyEWLAZSjFiAAEDAgUshFmwDikbNwAdVjlzKHdQny6LXbq+AAAAAAAAAABpqAFbsgQW9gFASAEYsgpgAyL4BX9CoBD8f0KAIBReNwdpDKIbpPEe5Aaj7HwlcNCl0ze4ksBBlBg4WNK+QZEMHHxC4CCTfYNJCBw0Qt/gkPoGgdA3WI6+QXH1Dd7pG6TRmwCdJdNvz6adXoJNe6KEaLrJpcE0TP41hs7Hpaa8tDJ3BjFB0UnODF8zVXt6Wq4MNsKijxwZPqcIxhctMWDPMhm9yIME9jsACI0equZ8eLb8rw/zR49fuKiEx3/w1hdE+IGRvsCwvPmUZ57xgkY41pl/+kIiP3KoIaLYT37IP9PswRmsEe7+vuvbZ3nveX/EVdCZreXK",
    "KLUv/WAAj8UKAMQKHRMJ/0C/gD+8fvokbEmQBAsIDwBAv4A1nmrTDCUZMTmsc+YPLh89Oq516TScaM8EDAgQJG1JkT67ffkKHxQpJW5KkzqudOgBAwIECyEWLBpPNWooeFCfMZRjxTipceE7snfuPrl89z+9fvw/vX77Pbh79jScaNAndk+eFkMtWT66fPgGEgwYKn5Upzy1efELIBYrGk00Zx9dPnwndE6bI2hGi9I/vH77QL+A/kOoACGAjW4AwAxiYGbbBjJYBQ6BQ+AQ/AzB/w1QnhoDVYc0kbrweh43Mwjl42cKji/+anTb4Suwp8P4NMaULiGysTf61REeBcmDW2NghefTvK2uo1eNFqRgX3mHctwAItYNDqo667rBztatuuZ5ecrzDqnO+7y7/GEgT+VJns+zPJPneWYen+tYnq7qXp5j1KGhTmth5uqEwrrBJ7V7sg/qC0yXctooBwoD",
    "KLUv/WAAj+UDAGQEHRMJ/wALIBYrLIRZsD65fPc/vn/9QL+A/z+9fvw7snfuOKlx4TGUY8UoeFCfGk81agshFiwOKhw47UC/gP8uiVy3O7F37BAgkFplugGtxx56NzzAgDxUCqOCQQoxBZqL0sMBQuho3GploZniUhikHvqgKfBB3SSCP0Q=",
    "KLUv/WAAj40WAKQbAP84PP8A309H/3uWa/9Gu37/Qb6A/0C/P71+/D65fPc7snfuOKlx4TGUY8UoeFCfGk81agshFiwBAwIE1VZL/022e/9Av4A6rnToJW5KkwofFCl2mW3/QL+APrt9+SRtSZEEDAgQTrV7NJxozwwlGTFLpID/bFGA/30lgP9/IYD/gCB/IoD/fiWA/3srgP94M4D/cUSA/2VVfPc+KEeNFgUWLAIAAgROnIAgdB106EoSSpMUBRQpbk18H335SRJJkQgCCBBoGmjPGQYZMX90HXXpHwgfPYAgcx1z5oAggP9qGmrTCAIID4AggP9IEkmQfR9++hIFEiVJEkmSdh127AEAAQIXBhgvNA01aU8UT54AYxlkx28ccN53Hnjvex98934gf/x/IID+gCCA/34ffvw/vH76eh979Ty1efF1HXXqM5lmzGYaZswjaUaMf08UUJ8NJhkzP75//X4jLgsuXAAndk+efCkKAwoUAAMKBw4uil25c0BTFVOmY2h6HnrzEwUTJgAAAABMnX77fzRoAH8+Dz57AAcCBw5cF125AAAAfyB//RkGGTNGEUaMZhlmzHkeefF/fyCA/myoURkz4gRwCUxsBpAWBEiYbQAiwAhCcIIQJAQKgUaAECAEZwhBQqAQsAitTo4BrQVHA4ds/TOJjU/+q7JtS3YFHKeD01qM9CQ7OfQVzMv5Wt6mV9eRaCEqyuGksA//DjisiPDvRlrlgb0vAB9Y+3vIXvu+UfyU+EaEXt6iJsTX8e5/4/cR4kKcvsNEJ+530Sdxzj8Me+X44tr//JUyBfBHbOUd4EV38BfdwV+g+wbFP/LBkffNc/OseWFeNo+EAIjEnwfKg/nUlTzJTZ3nPJG660qRC4VvR4WqxMBvIhzR9p9L4yiyTZqVm2fRzrD0Olfp8Cng3sUJJ1FU1oamtPYrODmRz45VRuVY2sGaD1DZVRioLUg=",
    "KLUv/WAAjyUPAAQQAAwkGDAsg1ivPrl89j++f/1Av4D/P71+/Pc7snfuOKhx4DGUY8UoeFCfGk81agshFiwBAwIEAD24e/VAv4D/Oq516SVuSpMKHhQoAEC/gP8+unz4JG1JkQQNCREAQL+A/zScadEAOq505xAvHz4A+/Y6rXTnNJtoz/4ndk+dP7x++xZDLVrtPrt9+QYSDBg0nWnSKn5UqAAAAAAjaEaLPLR48AofFSoAAAAACyIXLRpONGcAJ3VOnP4fXT58AAMIBQsvjF67Pbd79WgAAAAEDAgQKXxTpQAAAAAMJRkxI2lGjDOaZ808tXny+v47sHXqM5lnzCh3UJ8XRS5cBQ8KE1qoQZ6oAYFIqFkBkJAEEMHMWAeScAUKgULw/wrBT0LqJA+WJUKAF1TL9NSUfggDhSqz85V5iOK1maKHsEcruzBQ8cv74GGEEhSziSMA+foU1WHdjmrJN18L88z4g/7V7Duu5X4jTObxymPcYBDLK3qwaJo/zOaVpQ3y9HFueWcImbz0a3Ge2KnLu9wOystnpOShXgG6On7lodNynmuEMtdBPoU2YvI0LtdVp5tQbR7R1Q0CF1bJIUj/gUyIv/w3nk9nBDnmp/DWHVJjdLLNfaRRUql59o+bnBh2c1GIYnn5AO4=",
]
