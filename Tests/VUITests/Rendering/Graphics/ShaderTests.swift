import Synchronization
import Foundation
import VVD
import XCTest
@testable import VUI

final class ShaderTests: XCTestCase {
    func testPreparedImageBindingsSurviveFrameAndCacheRetirementForRecommit() throws {
        // Check retained commands independently of pool reuse.
        let graphics = try makeGraphicsTestDeviceContext()
        let owner = RBDevice(device: graphics.device)
        let commands = try XCTUnwrap(graphics.renderQueue()?.makeCommandBuffer())
        let viewport = CGRect(x: 0, y: 0, width: 8, height: 8)
        var context: GraphicsContext? = try XCTUnwrap(GraphicsContext(
            sceneResources: SceneResources(), environment: .init(), viewport: viewport,
            contentOffset: .zero, contentScaleFactor: 1, resolution: viewport.size,
            commandBuffer: commands,
            renderFrame: RBRenderFrame(device: owner.rbDevice, commandBuffer: commands)))
        weak let frame = context!.drawingBackend.renderFrame
        weak var prepared: RBTexture?
        do {
            let image = Image(size: CGSize(width: 1, height: 1)) { drawing in
                drawing.fill(Path(CGRect(x: 0, y: 0, width: 1, height: 1)),
                             with: .color(Color(.sRGB, red: 0, green: 0, blue: 1)))
            }
            let shader = try customShader(named: "custom_image", arguments: [.image(image)])
            context!.clear(with: .clear)
            context!.fill(Path(viewport), with: .shader(shader), style: .init(antialiased: false))
            context!.finish()
            XCTAssertEqual(frame!.textureSnapshot.count, 2)
            let state = RBRenderQueue.EncoderState(device: owner.rbDevice, textures: frame!.textureSnapshot)
            prepared = state.texture(at: 1)
            XCTAssertNotNil(prepared)
        }
        let output = context!.backdrop
        let completed = DispatchSemaphore(value: 0)
        commands.addCompletedHandler { _ in completed.signal() }
        XCTAssertNoThrow(try commands.commit())
        XCTAssertEqual(completed.wait(timeout: .now() + 10), .success)
        let first = try readGraphicsRGBA8(output, device: graphics)
        XCTAssertEqual(first, (0..<64).flatMap { _ in [0, 0, 255, 255] })
        context = nil
        XCTAssertNil(frame)
        let retired = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            owner.rbDevice.queue.sync { owner.rbDevice.textureCaches.isEmpty }
        }, object: nil)
        wait(for: [retired], timeout: 5)
        XCTAssertNil(prepared)
        XCTAssertNoThrow(try commands.commit())
        XCTAssertEqual(completed.wait(timeout: .now() + 10), .success)
        XCTAssertEqual(try readGraphicsRGBA8(output, device: graphics), first)
        withExtendedLifetime(owner) {}
    }

    func testSymbolFontPriorityPreservesShaderIdentityAndGeneratedImageDependencies() throws {
        guard let graphics = makeGraphicsDeviceContext(api: .metal) else {
            throw XCTSkip("Metal graphics device unavailable")
        }
        let previous = appContext
        appContext = StyleTestAppContext(graphicsDeviceContext: graphics)
        defer { appContext = previous }
        let queue = try XCTUnwrap(graphics.renderQueue())
        let frame = CGRect(x: 0, y: 0, width: 1, height: 1)
        let symbol = Image(systemName: "heart.fill")
        let function = try customShader(named: "custom_image", arguments: []).function
        let directFirst = [0, 1, 2, 1, 4, 1, 2, 1, 8, 1, 2, 1, 4, 1, 2, 1]
        let expectedCalls = [1, 2, 3, 4, 4, 5, 6, 7, 8, 9, 10, 11, 11, 12, 13, 14,
            14, 15, 16, 17, 17, 18, 19, 20, 21, 22, 23, 24, 24, 25, 26, 27]
        let generatedFirst = [0, 1, 2, 3, 3, 5, 6, 7, 8, 9, 10, 11, 11, 13, 14, 15,
            15, 17, 18, 19, 19, 21, 22, 23, 24, 25, 26, 27, 27, 29, 30, 31]
        for generated in [false, true] {
            for recorded in [false, true] {
                var calls = 0
                let image = generated ? Image(size: frame.size) { drawing in
                    calls += 1
                    _ = drawing.resolve(symbol)
                    drawing.fill(Path(frame),
                        with: .shader(Shader(function: function, arguments: [.image(symbol)])),
                        style: FillStyle(antialiased: false))
                } : symbol
                let sceneResources = SceneResources()
                var resources: [ImageTexture] = []
                var shaders: [RBShader] = []
                let forward = (0..<16).map { generated ? $0 ^ ($0 >> 1) : $0 }
                for (step, mask) in (forward + forward.reversed()).enumerated() {
                    let commands = try XCTUnwrap(queue.makeCommandBuffer())
                    let destination = try XCTUnwrap(GraphicsContext(sceneResources: sceneResources,
                        environment: EnvironmentValues(), viewport: frame, contentOffset: .zero,
                        contentScaleFactor: 1, resolution: frame.size, commandBuffer: commands))
                    destination.clear(with: .clear)
                    var context = recorded ? GraphicsContext(recording: RBDisplayList(viewport: frame),
                        environment: EnvironmentValues(), inputs: destination.storage.inputs) : destination
                    var environment = EnvironmentValues()
                    environment.displayScale = 1
                    environment.colorScheme = .light
                    environment[SymbolFontKey.self] = mask & 1 != 0 ? .system(size: 19) : nil
                    environment.font = mask & 2 != 0 ? .system(size: 23) : nil
                    environment[DefaultSymbolFontKey.self] = mask & 4 != 0 ? .system(size: 29) : nil
                    environment.defaultFont = mask & 8 != 0 ? .system(size: 31) : nil
                    context.environment = environment
                    if !generated { _ = context.resolve(image) }
                    let saved = context.resolve(.shader(Shader(function: function, arguments: [.image(image)])))
                    guard case let .resolved(.shader(value, _)) = saved.storage else {
                        return XCTFail("Expected a retained shader")
                    }
                    let resolved = try XCTUnwrap(value.rbShader)
                    let resource = try XCTUnwrap(resolved.arguments.first?.image)
                    let expectedFirst = generated ? generatedFirst[step] : directFirst[mask]
                    let label = "mask \(mask), step \(step), generated \(generated), recorded \(recorded)"
                    XCTAssertEqual(resources.firstIndex(where: { $0 === resource }) ?? step, expectedFirst, label)
                    XCTAssertEqual(shaders.firstIndex(where: { $0 == resolved }) ?? step, expectedFirst, label)
                    if generated { XCTAssertEqual(calls, expectedCalls[step], label) }
                    resources.append(resource)
                    shaders.append(resolved)
                    context.fill(Path(frame),
                        with: saved, style: FillStyle(antialiased: false))
                    context.recording?.moveContents().draw(in: destination)
                    try waitForCompletion(commands)
                    let staging = try XCTUnwrap(graphics.makeCPUAccessible(texture: destination.backdrop))
                    let pointer = try XCTUnwrap(staging.contents())
                    // A one-pixel target samples the center of the portable artwork.
                    XCTAssertEqual(Array(UnsafeRawBufferPointer(start: pointer, count: 4)),
                        [0, 0, 0, 255], label)
                }
            }
        }
    }

    func testRepeatedSymbolArgumentsPreserveResourceIdentityAcrossEnvironmentRestoration() throws {
        guard let graphics = makeGraphicsDeviceContext(api: .metal) else {
            throw XCTSkip("Metal graphics device unavailable")
        }
        let queue = try XCTUnwrap(graphics.renderQueue())
        let frame = CGRect(x: 0, y: 0, width: 1, height: 1)
        let held = Image(systemName: "heart.fill")
        let function = try customShader(named: "custom_image", arguments: []).function
        let states: [(Double, Double, Bool, Bool)] = [
            (12, 1, false, false), (12, 1, false, false), (12, 1, true, false),
            (12, 1, false, false), (24, 1, false, false), (12, 1, false, false),
            (12, 2, false, false), (12, 1, false, false), (12, 1, false, true),
            (12, 1, false, false)]
        let expectedFirst = [0, 0, 0, 0, 4, 0, 6, 0, 0, 0]
        for recorded in [false, true] {
            let commands = try XCTUnwrap(queue.makeCommandBuffer())
            let destination = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(),
                environment: EnvironmentValues(), viewport: frame, contentOffset: .zero,
                contentScaleFactor: 1, resolution: frame.size, commandBuffer: commands))
            destination.clear(with: .clear)
            var context = recorded ? GraphicsContext(recording: RBDisplayList(viewport: frame),
                environment: EnvironmentValues(), inputs: destination.storage.inputs) : destination
            var resources: [ImageTexture] = []
            var shaders: [RBShader] = []
            for step in 0..<20 {
                let (font, scale, dark, rtl) = states[step % 10]
                context.environment.font = .system(size: font)
                context.environment.displayScale = scale
                context.environment.colorScheme = dark ? .dark : .light
                context.environment.layoutDirection = rtl ? .rightToLeft : .leftToRight
                let source = step < 10 ? held : Image(systemName: "heart.fill")
                let shader = Shader(function: function, arguments: [.image(source)])
                let saved = context.resolve(.shader(shader))
                guard case let .resolved(.shader(value, _)) = saved.storage else {
                    return XCTFail("Expected a retained shader")
                }
                let resolved = try XCTUnwrap(value.rbShader)
                let resource = try XCTUnwrap(resolved.arguments.first?.image)
                XCTAssertEqual(resources.firstIndex(where: { $0 === resource }) ?? step,
                    expectedFirst[step % 10], "resource step \(step), recorded \(recorded)")
                XCTAssertEqual(shaders.firstIndex(where: { $0 == resolved }) ?? step,
                    expectedFirst[step % 10], "shader step \(step), recorded \(recorded)")
                resources.append(resource)
                shaders.append(resolved)
                context.fill(Path(frame),
                    with: saved, style: FillStyle(antialiased: false))
            }
            if recorded { context.recording!.moveContents().draw(in: destination) }
            try waitForCompletion(commands)
            let staging = try XCTUnwrap(graphics.makeCPUAccessible(texture: destination.backdrop))
            let pointer = try XCTUnwrap(staging.contents())
            XCTAssertEqual(Array(UnsafeRawBufferPointer(start: pointer, count: 4)), [0, 0, 0, 255])
        }
    }

    func testSymbolLegibilityWeightUsesTheAdjustedRasterAndRestoresPreviousResources() throws {
        guard let graphics = makeGraphicsDeviceContext(api: .metal) else {
            throw XCTSkip("Metal graphics device unavailable")
        }
        let queue = try XCTUnwrap(graphics.renderQueue())
        let frame = CGRect(x: 0, y: 0, width: 1, height: 1)
        let source = Image(systemName: "heart.fill")
        let function = try customShader(named: "custom_image", arguments: []).function
        let weights: [(VUI.Font.Weight, VUI.Font.Weight)] = [
            (.ultraLight, .thin), (.thin, .light), (.light, .regular),
            (.regular, .semibold), (.medium, .bold), (.semibold, .heavy),
            (.bold, .black), (.heavy, .black), (.black, .black)]
        for recorded in [false, true] {
            let commands = try XCTUnwrap(queue.makeCommandBuffer())
            let destination = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(),
                environment: EnvironmentValues(), viewport: frame, contentOffset: .zero,
                contentScaleFactor: 1, resolution: frame.size, commandBuffer: commands))
            destination.clear(with: .clear)
            var context = recorded ? GraphicsContext(recording: RBDisplayList(viewport: frame),
                environment: EnvironmentValues(), inputs: destination.storage.inputs) : destination
            for (weight, adjusted) in weights {
                var resources: [ImageTexture] = []
                var shaders: [RBShader] = []
                let states: [(VUI.Font.Weight, LegibilityWeight?)] = [
                    (weight, nil), (weight, .bold), (adjusted, nil),
                    (weight, .regular), (weight, .bold)]
                for (fontWeight, legibility) in states {
                    context.environment.font = .system(size: 12, weight: fontWeight)
                    context.environment.legibilityWeight = legibility
                    let shader = Shader(function: function, arguments: [.image(source)])
                    let saved = context.resolve(.shader(shader))
                    guard case let .resolved(.shader(value, _)) = saved.storage else {
                        return XCTFail("Expected a retained shader")
                    }
                    let resolved = try XCTUnwrap(value.rbShader)
                    resources.append(try XCTUnwrap(resolved.arguments.first?.image))
                    shaders.append(resolved)
                    context.fill(Path(frame), with: saved, style: FillStyle(antialiased: false))
                }
                XCTAssertTrue(resources[1] === resources[2], "adjusted weight \(weight), recorded \(recorded)")
                XCTAssertEqual(shaders[1], shaders[2])
                XCTAssertTrue(resources[0] === resources[3])
                XCTAssertEqual(shaders[0], shaders[3])
                XCTAssertTrue(resources[1] === resources[4])
                XCTAssertEqual(shaders[1], shaders[4])
                if weight != adjusted {
                    XCTAssertFalse(resources[0] === resources[1])
                    XCTAssertNotEqual(shaders[0], shaders[1])
                }
            }
            context.recording?.moveContents().draw(in: destination)
            try waitForCompletion(commands)
            let staging = try XCTUnwrap(graphics.makeCPUAccessible(texture: destination.backdrop))
            let pointer = try XCTUnwrap(staging.contents())
            XCTAssertEqual(Array(UnsafeRawBufferPointer(start: pointer, count: 4)), [0, 0, 0, 255])
        }
    }

    private func preloadProducerLibrary(_ producer: any CommandQueue) throws {
        // Isolate GPU ordering from the separate deadline for preparing
        // a generated image on a device with a cold shader library.
        let logical = RBDevice.sharedDevice(producer.device).rbDevice
        _ = try XCTUnwrap(logical.withQueueContext { logical.defaultLibrary })
    }

    func testCachedSymbolArgumentWaitsForItsProducerAcrossQueues() throws {
        for recorded in [false, true] {
            guard let graphics = makeGraphicsDeviceContext(api: .metal) else {
                throw XCTSkip("Metal graphics device unavailable")
            }
            let producer = try XCTUnwrap(graphics.device.makeCommandQueue(flags: .render))
            let consumer = try XCTUnwrap(graphics.device.makeCommandQueue(flags: .render))
            let release = try XCTUnwrap(graphics.device.makeCommandQueue(flags: .render))
            let gate = try XCTUnwrap(graphics.device.makeSemaphore())
            let blocked = try XCTUnwrap(producer.makeCommandBuffer())
            let unblock = try XCTUnwrap(release.makeCommandBuffer())
            unblock.encodeSignalSemaphore(gate, value: 1)
            var released = false
            defer { if !released { XCTAssertNoThrow(try unblock.commit()) } }

            let frame = CGRect(x: 0, y: 0, width: 1, height: 1)
            let resources = SceneResources()
            var environment = EnvironmentValues()
            environment.font = .system(size: 13)
            let source = GraphicsContext(recording: RBDisplayList(viewport: frame), environment: environment,
                inputs: .init(sceneResources: resources, viewport: frame,
                    contentScaleFactor: 1, resourceCommandQueue: producer))
            let commands = try XCTUnwrap(consumer.makeCommandBuffer())
            let destination = try XCTUnwrap(GraphicsContext(sceneResources: resources, environment: environment,
                viewport: frame, contentOffset: .zero, contentScaleFactor: 1,
                resolution: frame.size, commandBuffer: commands))
            _ = destination.deviceResources
            try preloadProducerLibrary(producer)
            blocked.encodeWaitSemaphore(gate, value: 1)
            XCTAssertNoThrow(try blocked.commit())
            let shader = try customShader(named: "custom_image", arguments: [.image(Image(systemName: "heart.fill"))])
            let first = source.resolve(.shader(shader))
            guard case let .resolved(.shader(initial, _)) = first.storage else {
                return XCTFail("Expected a retained shader")
            }
            let firstResource = try XCTUnwrap(initial.rbShader?.arguments.first?.image)
            destination.clear(with: .clear)
            let drawing = recorded ? GraphicsContext(recording: RBDisplayList(viewport: frame),
                environment: environment, inputs: destination.storage.inputs) : destination
            // Resolve on the consumer's queue while the cached raster is still pending.
            let saved = drawing.resolve(.shader(shader))
            guard case let .resolved(.shader(cached, _)) = saved.storage else {
                return XCTFail("Expected the cached shader argument")
            }
            XCTAssertTrue(firstResource === cached.rbShader?.arguments.first?.image)
            drawing.fill(Path(frame), with: saved, style: FillStyle(antialiased: false))
            drawing.recording?.moveContents().draw(in: destination)
            let complete = DispatchSemaphore(value: 0)
            commands.addCompletedHandler { _ in complete.signal() }
            XCTAssertNoThrow(try commands.commit())
            XCTAssertEqual(complete.wait(timeout: .now() + 0.05), .timedOut)
            XCTAssertNoThrow(try unblock.commit())
            released = true
            XCTAssertEqual(complete.wait(timeout: .now() + 5), .success)
            let staging = try XCTUnwrap(graphics.makeCPUAccessible(texture: destination.backdrop))
            let pointer = try XCTUnwrap(staging.contents())
            XCTAssertEqual(Array(UnsafeRawBufferPointer(start: pointer, count: 4)), [0, 0, 0, 255])
        }
    }

    func testVectorShaderResourceWaitsForItsProducerOnAnotherQueue() throws {
        guard let graphics = makeGraphicsDeviceContext(api: .metal) else {
            throw XCTSkip("Metal graphics device unavailable")
        }
        let producer = try XCTUnwrap(graphics.device.makeCommandQueue(flags: .render))
        let consumer = try XCTUnwrap(graphics.device.makeCommandQueue(flags: .render))
        let release = try XCTUnwrap(graphics.device.makeCommandQueue(flags: .render))
        let gate = try XCTUnwrap(graphics.device.makeSemaphore())
        let blocked = try XCTUnwrap(producer.makeCommandBuffer())
        let unblock = try XCTUnwrap(release.makeCommandBuffer())
        unblock.encodeSignalSemaphore(gate, value: 1)
        var released = false
        defer { if !released { XCTAssertNoThrow(try unblock.commit()) } }

        let frame = CGRect(x: 0, y: 0, width: 16, height: 8)
        let resources = SceneResources()
        let source = GraphicsContext(recording: RBDisplayList(viewport: frame), environment: EnvironmentValues(),
            inputs: .init(sceneResources: resources, viewport: frame,
                contentScaleFactor: 1, resourceCommandQueue: producer))
        let commands = try XCTUnwrap(consumer.makeCommandBuffer())
        let destination = try XCTUnwrap(GraphicsContext(sceneResources: resources, environment: EnvironmentValues(),
            viewport: frame, contentOffset: .zero, contentScaleFactor: 1,
            resolution: frame.size, commandBuffer: commands))
        // Initialize pipelines before blocking the raster queue.
        _ = destination.deviceResources
        try preloadProducerLibrary(producer)
        blocked.encodeWaitSemaphore(gate, value: 1)
        XCTAssertNoThrow(try blocked.commit())
        let svg = try SVG(source: """
            <svg width="16" height="8" viewBox="0 0 16 8"><path fill="#ff0000" d="M0 0H8V8H0Z"/><path fill="#0000ff" d="M8 0H16V8H8Z"/></svg>
            """)
        let shader = try customShader(named: "custom_image", arguments: [.image(Image(svg: svg))])
        let saved = source.resolve(.shader(shader))
        source.fill(Path(frame), with: saved, style: FillStyle(antialiased: false))
        destination.clear(with: .clear)
        source.recording!.moveContents().draw(in: destination)
        let complete = DispatchSemaphore(value: 0)
        commands.addCompletedHandler { _ in complete.signal() }
        XCTAssertNoThrow(try commands.commit())
        XCTAssertEqual(complete.wait(timeout: .now() + 0.05), .timedOut,
            "A consumer must not complete while its image producer is blocked")
        XCTAssertNoThrow(try unblock.commit())
        released = true
        XCTAssertEqual(complete.wait(timeout: .now() + 5), .success)
        let staging = try XCTUnwrap(graphics.makeCPUAccessible(texture: destination.backdrop))
        let pointer = try XCTUnwrap(staging.contents())
        let pixels = Array(UnsafeRawBufferPointer(start: pointer, count: 16 * 8 * 4))
        XCTAssertEqual(pixels, (0..<128).flatMap { $0 % 16 < 8 ? [255, 0, 0, 255] as [UInt8] : [0, 0, 255, 255] })
    }

    func testSymbolImageArgumentsUseRawBlackArtworkAtTheResolvedScale() throws {
        guard let graphics = makeGraphicsDeviceContext(api: .metal) else {
            throw XCTSkip("Metal graphics device unavailable")
        }
        let queue = try XCTUnwrap(graphics.renderQueue())
        let frame = CGRect(x: 0, y: 0, width: 1, height: 1)
        for font in [12.0, 24.0] {
            for scale in [1.0, 2.0] {
                for dark in [false, true] {
                    for recorded in [false, true] {
                        var environment = EnvironmentValues()
                        environment.font = .system(size: font)
                        environment.displayScale = scale
                        environment.colorScheme = dark ? .dark : .light
                        let commands = try XCTUnwrap(queue.makeCommandBuffer())
                        let destination = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(),
                            environment: environment, viewport: frame, contentOffset: .zero,
                            contentScaleFactor: 1, resolution: frame.size, commandBuffer: commands))
                        destination.clear(with: .clear)
                        let context = recorded ? GraphicsContext(recording: RBDisplayList(viewport: frame),
                            environment: environment, inputs: destination.storage.inputs) : destination
                        let image = Image(systemName: "heart.fill")
                        let resolved = context.resolve(image)
                        XCTAssertEqual(resolved.resolved.scale, scale)
                        XCTAssertEqual(resolved.resolved.unrotatedPixelSize, resolved.size * scale)
                        let shader = try customShader(named: "custom_image", arguments: [.image(image)])
                        let saved = context.resolve(.shader(shader))
                        guard case let .resolved(.shader(value, _)) = saved.storage else {
                            return XCTFail("Expected a retained shader")
                        }
                        let texture = try XCTUnwrap(value.rbShader?.arguments.first?.image)
                        XCTAssertEqual(texture.pixelSize, CGSize(width: ceil(resolved.size.width * scale),
                            height: ceil(resolved.size.height * scale)))
                        context.fill(Path(frame), with: saved, style: FillStyle(antialiased: false))
                        context.recording?.moveContents().draw(in: destination)
                        try waitForCompletion(commands)
                        let staging = try XCTUnwrap(graphics.makeCPUAccessible(texture: destination.backdrop))
                        let pointer = try XCTUnwrap(staging.contents())
                        XCTAssertEqual(Array(UnsafeRawBufferPointer(start: pointer, count: 4)), [0, 0, 0, 255])
                    }
                }
            }
        }
        // Artwork differs between symbol asset sets; this checks the raw image
        // color contract at an interior sample, not whole-glyph raster identity.
    }

    func testVectorImageShaderArgumentsRasterizeAtResolutionScaleBeforeRecording() throws {
        guard let device = makeGraphicsDeviceContext(api: .metal) else {
            throw XCTSkip("Metal graphics device unavailable")
        }
        let queue = try XCTUnwrap(device.renderQueue())
        let frame = CGRect(x: 0, y: 0, width: 16, height: 8)
        let svg = try SVG(source: """
            <svg xmlns="http://www.w3.org/2000/svg" width="8" height="4" viewBox="0 0 8 4"><path fill="#ff0000" d="M0 0H4V4H0Z"/><path fill="#0000ff" d="M4 0H8V4H4Z"/></svg>
            """)
        for font in [12.0, 24.0] {
            for scale in [1.0, 2.0] {
                for dark in [false, true] {
                    var immediate: [UInt8]?
                    for recorded in [false, true] {
                        let commands = try XCTUnwrap(queue.makeCommandBuffer())
                        var environment = EnvironmentValues()
                        environment.font = .system(size: font)
                        environment.displayScale = scale
                        environment.colorScheme = dark ? .dark : .light
                        let destination = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(),
                            environment: environment, viewport: frame, contentOffset: .zero,
                            contentScaleFactor: 1, resolution: frame.size, commandBuffer: commands))
                        destination.clear(with: .clear)
                        let context = recorded ? GraphicsContext(recording: RBDisplayList(viewport: frame),
                            environment: environment, inputs: destination.storage.inputs) : destination
                        let image = Image(svg: svg)
                        let resolved = context.resolve(image)
                        let label = "font=\(font), scale=\(scale), dark=\(dark), recorded=\(recorded)"
                        XCTAssertEqual(resolved.size, CGSize(width: 8, height: 4), label)
                        XCTAssertEqual(resolved.resolved.scale, scale, label)
                        XCTAssertEqual(resolved.resolved.unrotatedPixelSize,
                            CGSize(width: 8 * scale, height: 4 * scale), label)
                        let source = try customShader(named: "custom_image", arguments: [.image(image)])
                        let saved = context.resolve(.shader(source))
                        guard case let .resolved(.shader(shader, _)) = saved.storage else {
                            return XCTFail("Expected a retained shader")
                        }
                        XCTAssertEqual(shader.rbShader?.arguments.count, 1, label)
                        let resource = shader.rbShader?.arguments.first?.image
                        XCTAssertEqual(resource?.pixelSize, CGSize(width: 8 * scale, height: 4 * scale), label)
                        context.fill(Path(frame), with: saved, style: FillStyle(antialiased: false))
                        context.recording?.moveContents().draw(in: destination)
                        try waitForCompletion(commands)
                        let staging = try XCTUnwrap(device.makeCPUAccessible(texture: destination.backdrop))
                        let pointer = try XCTUnwrap(staging.contents())
                        let bytes = Array(UnsafeRawBufferPointer(start: pointer, count: 16 * 8 * 4))
                        let expected: [UInt8] = (0..<128).flatMap { pixel -> [UInt8] in
                            let x = pixel % 16
                            if scale == 1, x == 7 { return [191, 0, 64, 255] }
                            if scale == 1, x == 8 { return [64, 0, 191, 255] }
                            return x < 8 ? [255, 0, 0, 255] : [0, 0, 255, 255]
                        }
                        XCTAssertEqual(bytes, expected, label)
                        if recorded { XCTAssertEqual(bytes, immediate, label) } else { immediate = bytes }
                    }
                }
            }
        }
    }

    func testResolvedShaderCopiesRetainResourcesAndDetachOnlyUpdatedClosureValues() throws {
        let library = ShaderLibrary(data: Data([1, 2, 3]))
        let color = Color(.sRGBLinear, red: 0.25, green: 0.5, blue: 0.75)
        let families: [[VUI.Shader.Argument]] = [
            [], [.float(1), .float2(2, 3), .float3(4, 5, 6), .float4(7, 8, 9, 10)],
            [.floatArray([1, 2, 3, 4, 5]), .color(color), .colorArray([color, color]),
             .data(Data([1, 2, 3, 4, 5])), .boundingRect],
            [.data(Data([7])), .boundingRect], [.float(Float.nan), .float(-0.0)],
            [.floatArray([]), .floatArray([7]), .colorArray([]), .colorArray([color])],
            [.float4(7, 8, 9, 10)], [.data(Data(0..<32)), .boundingRect],
            [.image(Image("__shader_missing__")), .float(9)],
            [.float(9), .image(Image("__shader_missing__")), .boundingRect],
        ]
        for arguments in families {
            let shader = VUI.Shader(function: library.probe, arguments: arguments)
            let source = shader.resolvePaint(in: EnvironmentValues())
            let original = try XCTUnwrap(source.rbShader)
            let originalValues = original.arguments
            let fresh = shader.resolvePaint(in: EnvironmentValues())
            XCTAssertFalse(original === fresh.rbShader)
            XCTAssertEqual(source, fresh)
            for scale in [0.0, 1.0, 2.0] {
                for modify in [false, true] {
                    var changed = source
                    if modify { changed.animatableData.scale(by: scale) }
                    else {
                        var vector = changed.animatableData
                        vector.scale(by: scale)
                        changed.animatableData = vector
                    }
                    let copied = try XCTUnwrap(changed.rbShader)
                    XCTAssertFalse(original === copied)
                    let writes = originalValues.contains { [.float, .float2, .float3, .color].contains($0.type) }
                    XCTAssertEqual(original.closure === copied.closure, !writes)
                    XCTAssertEqual(original.arguments, originalValues)
                    XCTAssertEqual(copied.arguments.count, originalValues.count)
                    for (before, after) in zip(originalValues, copied.arguments) {
                        var expected = before
                        if [.float, .float2, .float3, .color].contains(before.type) {
                            expected.data = before.floats.map { $0 * Float(scale) }.withUnsafeBytes { Data($0) }
                        }
                        XCTAssertEqual(after, expected)
                    }
                }
            }
        }
        let missing = library.probe(.image(Image("__shader_missing__"))).resolvePaint(in: EnvironmentValues())
        XCTAssertEqual(missing.rbShader?.arguments.count, 0)
        let gap = library.probe(.image(Image("__shader_missing__")), .float(9)).resolvePaint(in: EnvironmentValues())
        XCTAssertEqual(gap.rbShader?.arguments[0], RBCustomShader.Value())
        XCTAssertEqual(gap.animatableData.elements, [.zero, .float(9)])
        let disabled = VUI.Shader.ResolvedShader(rbShader: nil, maxSampleOffset: .zero, options: [])
        XCTAssertNil(disabled.animatableData.updating(rbShader: nil))
    }

    func testSavedAndAnimatedShaderRetainsOnlyResolvedImageResource() throws {
        guard let graphics = makeGraphicsDeviceContext(api: .metal) else {
            throw XCTSkip("Metal graphics device unavailable")
        }
        let queue = try XCTUnwrap(graphics.renderQueue())
        let commands = try XCTUnwrap(queue.makeCommandBuffer())
        let frame = CGRect(x: 0, y: 0, width: 4, height: 4)
        let context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(),
            environment: EnvironmentValues(), viewport: frame, contentOffset: .zero,
            contentScaleFactor: 1, resolution: frame.size, commandBuffer: commands))
        let library = ShaderLibrary(data: Data([1, 2, 3]))
        weak var provider: AnyImageProviderBox?
        weak var resource: ImageTexture?
        weak var original: RBShader?
        var retained: VUI.Shader.ResolvedShader?
        func populate() throws {
            let image = Image(decorative: context.backdrop, scale: 2, orientation: .right)
                .resizable(capInsets: EdgeInsets(top: 1, leading: 2, bottom: 3, trailing: 4), resizingMode: .tile)
            provider = image.provider
            let source = context.resolve(.shader(library.probe(.image(image), .data(Data(0..<32)))))
            guard case let .resolved(.shader(shader, _)) = source.storage,
                  case let .resolved(.shader(saved, _)) = context.resolve(source).storage else {
                return XCTFail("Expected a retained shader")
            }
            XCTAssertTrue(shader.rbShader === saved.rbShader)
            let owner = try XCTUnwrap(shader.rbShader)
            original = owner
            resource = owner.arguments[0].image
            XCTAssertTrue(resource?.texture === context.backdrop)
            XCTAssertEqual(owner.arguments[0].type, .image)
            retained = shader
            retained?.animatableData.scale(by: 1)
            XCTAssertFalse(retained?.rbShader === owner)
            XCTAssertTrue(retained?.rbShader?.closure === owner.closure)
            XCTAssertTrue(retained?.rbShader?.arguments[0].image === resource)
        }
        try populate()
        XCTAssertNil(provider)
        XCTAssertNil(original)
        XCTAssertNotNil(resource)
        XCTAssertEqual(retained?.rbShader?.arguments[1].data, Data(0..<32))
        retained = nil
        XCTAssertNil(resource)
    }

    func testSavedShaderImagesKeepResolutionEnvironmentThroughImmediateAndRecordedDrawing() throws {
        guard let device = makeGraphicsDeviceContext(api: .metal) else {
            throw XCTSkip("Metal graphics device unavailable")
        }
        let queue = try XCTUnwrap(device.renderQueue())
        let frame = CGRect(x: 0, y: 0, width: 16, height: 8)
        for scale in [1.0, 2.0] {
            for mode in 0..<6 {
                var immediate: [UInt8]?
                for recorded in [false, true] {
                    let commands = try XCTUnwrap(queue.makeCommandBuffer())
                    let destination = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(),
                        environment: EnvironmentValues(), viewport: frame, contentOffset: .zero,
                        contentScaleFactor: 1, resolution: frame.size, commandBuffer: commands))
                    destination.clear(with: .clear)
                    var context = recorded ? GraphicsContext(recording: RBDisplayList(viewport: frame),
                        environment: destination.environment, inputs: destination.storage.inputs) : destination
                    var environment = context.environment
                    environment.colorScheme = .light
                    environment.displayScale = scale
                    context.environment = environment
                    var calls: [String] = []
                    let image = Image(size: CGSize(width: 4, height: 4)) { imageContext in
                        let dark = imageContext.environment.colorScheme == .dark
                        calls.append("\(dark ? "dark" : "light")@\(imageContext.environment.displayScale)")
                        imageContext.fill(Path(CGRect(x: 0, y: 0, width: 4, height: 4)),
                            with: .color(dark ? .white : .black), style: FillStyle(antialiased: false))
                    }
                    let shader = try customShader(named: "custom_image", arguments: [.image(image)])
                    let source: GraphicsContext.Shading = mode == 4 ? .style(shader) : .shader(shader)
                    let saved = (1...4).contains(mode) ? context.resolve(source) : source
                    let label = "scale=\(scale), mode=\(mode), recorded=\(recorded)"
                    XCTAssertEqual(calls.count, (1...4).contains(mode) ? 1 : 0, label)
                    let left = Path(CGRect(x: 0, y: 0, width: 8, height: 8))
                    let right = Path(CGRect(x: 8, y: 0, width: 8, height: 8))
                    if mode == 5 { context.fill(left, with: source, style: FillStyle(antialiased: false)) }
                    XCTAssertEqual(calls.count, mode == 0 ? 0 : 1, label)
                    environment.colorScheme = .dark
                    environment.displayScale = 3 - scale
                    context.environment = environment
                    if mode == 3 {
                        context.fill(left, with: saved, style: FillStyle(antialiased: false))
                        context.fill(right, with: source, style: FillStyle(antialiased: false))
                    } else if mode == 5 {
                        context.fill(right, with: source, style: FillStyle(antialiased: false))
                    } else {
                        context.fill(Path(frame), with: mode == 2 ? context.resolve(saved) : saved,
                            style: FillStyle(antialiased: false))
                    }
                    XCTAssertEqual(calls.count, [3, 5].contains(mode) ? 2 : 1, label)
                    context.recording?.moveContents().draw(in: destination)
                    try waitForCompletion(commands)
                    let staging = try XCTUnwrap(device.makeCPUAccessible(texture: destination.backdrop))
                    let pointer = try XCTUnwrap(staging.contents())
                    let bytes = Array(UnsafeRawBufferPointer(start: pointer, count: 16 * 8 * 4))
                    let expected: [UInt8] = (0..<128).flatMap { index -> [UInt8] in
                        let white = mode == 0 || ([3, 5].contains(mode) && index % 16 >= 8)
                        return [white ? 255 : 0, white ? 255 : 0, white ? 255 : 0, 255]
                    }
                    XCTAssertEqual(bytes, expected, label)
                    let expectedCalls = (mode == 0 ? [] : ["light@\(scale)"]) +
                        ([0, 3, 5].contains(mode) ? ["dark@\(3 - scale)"] : [])
                    XCTAssertEqual(calls, expectedCalls, label)
                    if recorded { XCTAssertEqual(bytes, immediate, label) } else { immediate = bytes }
                }
            }
        }
    }

    func testResolvedShaderEqualityComparesArgumentBits() {
        let library = ShaderLibrary(data: Data([1, 2, 3]))
        func resolved(_ value: Float) -> VUI.Shader.ResolvedShader {
            library.probe(.float(value)).resolvePaint(in: EnvironmentValues())
        }
        XCTAssertNotEqual(resolved(0), resolved(-0.0))
        XCTAssertEqual(resolved(Float(bitPattern: 0x7fc00000)), resolved(Float(bitPattern: 0x7fc00000)))
        XCTAssertNotEqual(resolved(Float(bitPattern: 0x7fc00000)), resolved(Float(bitPattern: 0x7fc00001)))
    }

    func testPublicLibraryFunctionArgumentAndUsageCarriersMatchObservedSemantics() {
        let data = Data([0, 1, 2, 3])
        let library = ShaderLibrary(data: data)
        XCTAssertEqual(ShaderLibrary.default, .bundle(.main))
        XCTAssertNotEqual(library, ShaderLibrary(data: data))
        XCTAssertNotEqual(
            ShaderLibrary(url: URL(fileURLWithPath: "/tmp/a")),
            ShaderLibrary(url: URL(fileURLWithPath: "/tmp/a"))
        )

        let function = ShaderFunction(library: library, name: "probe")
        XCTAssertEqual(function, library.probe)
        XCTAssertNotEqual(function, library.other)

        let arguments: [VUI.Shader.Argument] = [
            .float(1),
            .float2(1, 2),
            .float3(1, 2, 3),
            .float4(1, 2, 3, 4),
            .float2(CGPoint(x: 5, y: 6)),
            .float2(CGSize(width: 7, height: 8)),
            .float2(CGVector(dx: 9, dy: 10)),
            .floatArray([11, 12]),
            .boundingRect,
            .color(.red),
            .colorArray([.green, .blue]),
            .image(Image(systemName: "star")),
            .data(data),
        ]
        var shader = VUI.Shader(function: function, arguments: arguments)
        XCTAssertEqual(shader.function, function)
        XCTAssertEqual(shader.arguments, arguments)
        XCTAssertFalse(shader.dithersColor)
        shader.dithersColor = true
        XCTAssertTrue(shader.dithersColor)
        XCTAssertEqual(shader.options.rawValue, 1)
        shader.dithersColor = false
        XCTAssertEqual(shader.options.rawValue, 0)

        XCTAssertEqual(VUI.Shader.UsageType.shapeStyle.rawValue, 0)
        XCTAssertEqual(VUI.Shader.UsageType.colorEffect.rawValue, 1)
        XCTAssertEqual(VUI.Shader.UsageType.layerEffect.rawValue, 2)
        XCTAssertEqual(VUI.Shader.UsageType.distortionEffect.rawValue, 3)
        XCTAssertEqual(Set([
            VUI.Shader.UsageType.shapeStyle,
            .colorEffect,
            .distortionEffect,
            .layerEffect,
        ]).count, 4)

        var shape = _ShapeStyle_Shape(
            operation: .fallbackColor(level: 0),
            environment: EnvironmentValues()
        )
        shader._apply(to: &shape)
        guard case let .shader(storedShader, bounds)? =
            shape.resolvedShading?.properties.first
        else {
            return XCTFail("expected shader shape style shading")
        }
        XCTAssertEqual(storedShader, shader)
        XCTAssertTrue(bounds.isNull)

    }

    func testViewAndVisualFactoriesPreserveFilterBitsOffsetsAndEnablement() throws {
        var shader = ShaderLibrary.default.probe(.float(1))
        shader.dithersColor = true

        let color = try XCTUnwrap(shaderFilter(in: Color.red.colorEffect(shader, isEnabled: false)))
        XCTAssertEqual(color.shader.options.rawValue, 3)
        XCTAssertEqual(color.maxSampleOffset, .zero)
        XCTAssertFalse(color.enabled)

        let distortion = try XCTUnwrap(shaderFilter(in: Color.red.distortionEffect(
            shader,
            maxSampleOffset: CGSize(width: -3, height: 4),
            isEnabled: false
        )))
        XCTAssertEqual(distortion.shader.options.rawValue, 5)
        XCTAssertEqual(distortion.maxSampleOffset, CGSize(width: -3, height: 4))
        XCTAssertFalse(distortion.enabled)

        let layer = try XCTUnwrap(shaderFilter(in: Color.red.layerEffect(
            shader,
            maxSampleOffset: CGSize(width: 5, height: -6)
        )))
        XCTAssertEqual(layer.shader.options.rawValue, 1)
        XCTAssertEqual(layer.maxSampleOffset, CGSize(width: 5, height: -6))
        XCTAssertTrue(layer.enabled)

        let visual = try XCTUnwrap(shaderFilter(in: EmptyVisualEffect().colorEffect(
            shader,
            isEnabled: false
        )))
        XCTAssertEqual(visual.shader.options.rawValue, 3)
        XCTAssertFalse(visual.enabled)

        let shading = GraphicsContext.Shading.shader(shader, bounds: CGRect(x: 1, y: 2, width: 3, height: 4))
        guard case let .shader(storedShader, bounds) = shading.properties.first else {
            return XCTFail("expected shader shading")
        }
        XCTAssertEqual(storedShader, shader)
        XCTAssertEqual(bounds, CGRect(x: 1, y: 2, width: 3, height: 4))
    }

    func testGraphResolutionPublishesAnimatableShaderDisplayEffect() throws {
        let graph = _AGGraph()
        try _AGGraph.withCurrent(graph) {
            var environment = EnvironmentValues()
            environment.colorScheme = .dark
            let inputs = makeViewInputs(graph: graph, environment: environment)
            let shader = ShaderLibrary.default.probe(
                .float(2),
                .color(.primary),
                .boundingRect
            )
            let modifier = graph.makeInput(value: _ShaderFilterEffect(
                shader: shader,
                maxSampleOffset: CGSize(width: 3, height: 4),
                enabled: true
            ))
            let source = graph.makeInput(value: makeDisplayList())

            let outputs = _ShaderFilterEffect._makeView(
                modifier: _GraphValue(_attribute: modifier),
                inputs: inputs
            ) { _, _ in
                var outputs = _ViewOutputs()
                outputs.preferences.append(DisplayList.Key.self, node: source.identifier)
                return outputs
            }

            let outputID = try XCTUnwrap(outputs.preferences.value(for: DisplayList.Key.self))
            let output = Attribute<DisplayList>(outputID).value
            guard case let .shader(resolved)? = output.effects.first?.effect else {
                return XCTFail("expected resolved shader effect")
            }
            XCTAssertEqual(resolved.maxSampleOffset, CGSize(width: 3, height: 4))
            XCTAssertEqual(resolved.options.rawValue, 0)
            XCTAssertEqual(resolved.rbShader?.arguments.count, 3)
            guard resolved.rbShader?.arguments[1].type == .color else {
                return XCTFail("expected environment-resolved color argument")
            }

        }
    }

    func testResolvedShaderAnimatableDataUpdatesNumericAndResolvedColorArguments() {
        let resolvedColor = Color.ResolvedHDR(
            Color.Resolved(
                colorSpace: .sRGBLinear,
                red: 0.1,
                green: 0.2,
                blue: 0.3,
                opacity: 0.4
            )
        )
        let shader = VUI.Shader(
            function: ShaderFunction(library: .default, name: "probe"),
            arguments: [
                .float(1),
                VUI.Shader.Argument(storage: .resolvedColor(resolvedColor)),
                .data(Data([1])),
            ]
        )
        var resolved = VUI.Shader.ResolvedShader(
            rbShader: shader.makeRBShader(in: EnvironmentValues()),
            maxSampleOffset: .zero,
            options: []
        )
        XCTAssertEqual(resolved.animatableData.elements, [
            .float(1),
            .float4(0.1, 0.2, 0.3, 0.4),
            .zero,
        ])

        resolved.animatableData = ShaderVectorData(elements: [
            .float(5),
            .float4(0.5, 0.6, 0.7, 0.8),
            .float(9),
        ])
        guard let arguments = resolved.rbShader?.arguments else {
            return XCTFail("missing resolved shader")
        }
        XCTAssertEqual(arguments[0].type, .float)
        XCTAssertEqual(arguments[0].floats, [5])
        XCTAssertEqual(arguments[1].type, .color)
        XCTAssertEqual(arguments[1].floats, [0.5, 0.6, 0.7, 0.8])
        XCTAssertEqual(arguments[2].type, .data)
        XCTAssertEqual(arguments[2].data, Data([1]))
    }

    func testResolvedShaderSingletonArraysExposeScalarAnimationValues() throws {
        let color = Color(Color.Resolved(colorSpace: .sRGBLinear,
            red: 0.25, green: 0.5, blue: 0.75, opacity: 1))
        let source = VUI.Shader(function: ShaderFunction(library: .default, name: "probe"),
            arguments: [.floatArray([]), .floatArray([7]), .floatArray([2, 3]),
                        .colorArray([]), .colorArray([color]), .colorArray([color, color])])
            .resolvePaint(in: EnvironmentValues())
        XCTAssertEqual(source.animatableData.elements, [
            .array([]), .float(7), .array([2, 3]), .array([]),
            .float4(0.25, 0.5, 0.75, 1),
            .array([0.25, 0.5, 0.75, 1, 0.25, 0.5, 0.75, 1]),
        ])
        for scale in [0.0, 1.0, 2.0] {
            for modify in [false, true] {
                var changed = source
                if modify {
                    changed.animatableData.scale(by: scale)
                } else {
                    var values = changed.animatableData
                    values.scale(by: scale)
                    changed.animatableData = values
                }
                var expected = source.animatableData
                expected.scale(by: scale)
                XCTAssertEqual(changed.animatableData, expected)
                let arguments = try XCTUnwrap(changed.rbShader?.arguments)
                XCTAssertEqual(arguments[1].type, .float)
                XCTAssertEqual(arguments[1].flags, 3)
                XCTAssertEqual(arguments[1].floats, [Float(7 * scale)])
                XCTAssertEqual(arguments[4].type, .color)
                XCTAssertEqual(arguments[4].flags, 3)
                XCTAssertEqual(arguments[4].count, 1)
                XCTAssertEqual(arguments[4].floats[0], Float(0.25 * scale))
                XCTAssertEqual(arguments[4].floats[3], Float(scale))
            }
        }
        XCTAssertEqual(source.animatableData.elements[1], .float(7))
    }

    func testResolvedShaderAnimationPreservesOrdinaryFloat4Arguments() throws {
        let source = VUI.Shader(function: ShaderFunction(library: .default, name: "probe"),
            arguments: [.float4(1, 2, 3, 4), .float(5), .float2(6, 7), .float3(8, 9, 10)])
            .resolvePaint(in: EnvironmentValues())
        XCTAssertEqual(source.animatableData.elements[0], .float4(1, 2, 3, 4))
        for scale in [0.0, 1.0, 2.0] {
            for modify in [false, true] {
                var changed = source
                if modify {
                    changed.animatableData.scale(by: scale)
                } else {
                    var values = changed.animatableData
                    values.scale(by: scale)
                    changed.animatableData = values
                }
                let arguments = try XCTUnwrap(changed.rbShader?.arguments)
                XCTAssertEqual(arguments[0].floats, [1, 2, 3, 4])
                XCTAssertEqual(arguments[1].floats, [Float(5 * scale)])
                XCTAssertEqual(arguments[2].floats, [Float(6 * scale), Float(7 * scale)])
                XCTAssertEqual(arguments[3].floats, [Float(8 * scale), Float(9 * scale), Float(10 * scale)])
            }
        }
        XCTAssertEqual(source.animatableData.elements[0], .float4(1, 2, 3, 4))
    }

    func testDirectShaderShapeStyleInterpolatesResolvedArgumentsInTypedShapeRecord() throws {
        let library = ShaderLibrary(data: Data([0x03, 0x02, 0x23, 0x07]))
        let function = ShaderFunction(library: library, name: "shape")
        let frame = CGRect(x: 2, y: 3, width: 20, height: 10)

        func list(value: Float, color: VUI.Color) -> DisplayList {
            var list = DisplayList()
            list.appendShapeItem(
                path: Path(frame),
                role: .fill,
                style: VUI.Shader(
                    function: function,
                    arguments: [
                        .float(value),
                        .color(color),
                        .data(Data([7])),
                        .boundingRect,
                    ]
                ),
                bounds: frame,
                environment: EnvironmentValues()
            )
            return list
        }

        let source = list(value: 1, color: .red)
        let target = list(value: 5, color: .blue)
        guard case let .shader(sourceRecord)? = source.itemRecords.first?.shapeStyle,
              sourceRecord.rbShader?.arguments[1].type == .color else {
            return XCTFail("direct shader style should record an environment-resolved paint")
        }

        let midpoint = RBDisplayListInterpolator(
            from: source,
            to: target
        ).copyContents(withProgress: 0.5)
        let item = try XCTUnwrap(midpoint.items.first)
        guard case let .content(content) = item.value,
              case let .shape(shape) = content.value,
              case let .shader(record)? = shape.command.record.shapeStyle,
              let shader = record.rbShader,
              case let .resolved(.shader(renderShader, bounds)) = shape.shading.storage else {
            return XCTFail("compatible shader paints should remain one typed shape")
        }
        XCTAssertTrue(bounds.isNull)
        XCTAssertTrue(shader === renderShader.rbShader)
        XCTAssertEqual(shader.function, function)
        XCTAssertEqual(shader.arguments[0].type, .float)
        XCTAssertEqual(shader.arguments[0].floats[0], 3, accuracy: 0.000_001)
        XCTAssertEqual(shader.arguments[2].type, .data)
        XCTAssertEqual(shader.arguments[2].data, Data([7]))
        XCTAssertEqual(shader.arguments[3].type, .boundsRect)
    }

    func testCompileValidatesHLSLGeneratedSPIRV() async throws {
        let shader = try customPassthroughShader(tint: (1, 1, 1, 1))
        try await shader.compile(as: .layerEffect)
    }

    func testHLSLGeneratedSPIRVRendersThroughMetalBackend() throws {
        guard let deviceContext = makeGraphicsDeviceContext(api: .metal) else {
            throw XCTSkip("Metal graphics device unavailable")
        }
        let width = 8
        let height = 8
        let queue = try XCTUnwrap(deviceContext.renderQueue())
        for recorded in [false, true] {
            let commandBuffer = try XCTUnwrap(queue.makeCommandBuffer())
            let context = try XCTUnwrap(GraphicsContext(
                sceneResources: SceneResources(),
                environment: EnvironmentValues(),
                viewport: CGRect(x: 0, y: 0, width: width, height: height),
                contentOffset: .zero,
                contentScaleFactor: 1,
                resolution: CGSize(width: width, height: height),
                commandBuffer: commandBuffer
            ))
            context.clear(with: .clear)
            let shader = try customPassthroughShader(tint: (0.5, 1, 1, 1))
            var resolved = VUI.Shader.ResolvedShader(
                rbShader: shader.makeRBShader(in: EnvironmentValues()),
                maxSampleOffset: .zero,
                options: []
            )
            resolved.animatableData.scale(by: 2)
            let frame = CGRect(x: 0, y: 0, width: width, height: height)
            var contents = DisplayList()
            contents.appendDebugItem(bounds: frame) { context in
                context.fill(
                    Path(frame),
                    with: .color(Color(.sRGB, red: 1, green: 0, blue: 0))
                )
            }
            let list = DisplayList.effect(.shader(resolved), contents: contents)
            let destination = recorded
                ? GraphicsContext(recording: RBDisplayList(viewport: frame),
                    environment: context.environment, inputs: context.storage.inputs)
                : context
            DisplayList.GraphicsRenderer().render(
                list: list,
                at: .zero,
                in: destination
            )
            destination.recording?.moveContents().draw(in: context)
            try waitForCompletion(commandBuffer)

            let staging = try XCTUnwrap(deviceContext.makeCPUAccessible(texture: context.backdrop))
            let pointer = try XCTUnwrap(staging.contents())
            let bytes = UnsafeRawBufferPointer(start: pointer, count: width * height * 4)
            for index in 0..<(width * height) {
                XCTAssertEqual(bytes[index * 4], 128, accuracy: 1)
                XCTAssertEqual(bytes[index * 4 + 1], 0, accuracy: 1)
                XCTAssertEqual(bytes[index * 4 + 2], 0, accuracy: 1)
                XCTAssertEqual(bytes[index * 4 + 3], 255, accuracy: 1)
            }
        }

    }

    func testHLSLGeneratedShaderShapeStyleUsesStencilAndImplicitBoundingRect() throws {
        guard let deviceContext = makeGraphicsDeviceContext(api: .metal) else {
            throw XCTSkip("Metal graphics device unavailable")
        }
        let width = 8
        let height = 8
        let queue = try XCTUnwrap(deviceContext.renderQueue())
        let commandBuffer = try XCTUnwrap(queue.makeCommandBuffer())
        let context = try XCTUnwrap(GraphicsContext(
            sceneResources: SceneResources(),
            environment: EnvironmentValues(),
            viewport: CGRect(x: 0, y: 0, width: width, height: height),
            contentOffset: .zero,
            contentScaleFactor: 1,
            resolution: CGSize(width: width, height: height),
            commandBuffer: commandBuffer
        ))
        context.clear(with: .clear)
        let frame = CGRect(x: 2, y: 2, width: 4, height: 3)
        let shader = try customShader(
            named: "custom_shape",
            arguments: [.float4(0, 1, 0, 1), .boundingRect]
        )
        context.fill(
            Path(frame),
            with: .style(shader)
        )
        try waitForCompletion(commandBuffer)

        let staging = try XCTUnwrap(deviceContext.makeCPUAccessible(texture: context.backdrop))
        let pointer = try XCTUnwrap(staging.contents())
        let bytes = UnsafeRawBufferPointer(start: pointer, count: width * height * 4)
        var coloredPixelCount = 0
        for index in 0..<(width * height) where bytes[index * 4 + 3] > 0 {
            coloredPixelCount += 1
            XCTAssertEqual(bytes[index * 4], 0)
            XCTAssertEqual(bytes[index * 4 + 1], 255)
            XCTAssertEqual(bytes[index * 4 + 2], 0)
            XCTAssertEqual(bytes[index * 4 + 3], 255)
        }
        XCTAssertEqual(coloredPixelCount, 12)
    }

    func testHLSLGeneratedShapeShaderBindsImageArgument() throws {
        guard let deviceContext = makeGraphicsDeviceContext(api: .metal) else {
            throw XCTSkip("Metal graphics device unavailable")
        }
        let width = 8
        let height = 8
        let queue = try XCTUnwrap(deviceContext.renderQueue())
        let commandBuffer = try XCTUnwrap(queue.makeCommandBuffer())
        let context = try XCTUnwrap(GraphicsContext(
            sceneResources: SceneResources(),
            environment: EnvironmentValues(),
            viewport: CGRect(x: 0, y: 0, width: width, height: height),
            contentOffset: .zero,
            contentScaleFactor: 1,
            resolution: CGSize(width: width, height: height),
            commandBuffer: commandBuffer
        ))
        context.clear(with: .clear)

        let imageContext = try XCTUnwrap(context.makeLayerContext(CGSize(width: 1, height: 1)))
        imageContext.clear(with: .blue)
        let image = Image(decorative: imageContext.backdrop, scale: 1)
        let frame = CGRect(x: 2, y: 2, width: 4, height: 3)
        let shader = try customShader(named: "custom_image", arguments: [.image(image)])
        context.fill(Path(frame), with: .shader(shader, bounds: frame))
        try waitForCompletion(commandBuffer)

        let staging = try XCTUnwrap(deviceContext.makeCPUAccessible(texture: context.backdrop))
        let pointer = try XCTUnwrap(staging.contents())
        let bytes = UnsafeRawBufferPointer(start: pointer, count: width * height * 4)
        var coloredPixelCount = 0
        for index in 0..<(width * height) where bytes[index * 4 + 3] > 0 {
            coloredPixelCount += 1
            XCTAssertEqual(bytes[index * 4], 0)
            XCTAssertEqual(bytes[index * 4 + 1], 0)
            XCTAssertEqual(bytes[index * 4 + 2], 255)
            XCTAssertEqual(bytes[index * 4 + 3], 255)
        }
        XCTAssertEqual(coloredPixelCount, 12)
    }

    func testHLSLGeneratedShaderPacksArrayDataAndBoundsArguments() throws {
        guard let deviceContext = makeGraphicsDeviceContext(api: .metal) else {
            throw XCTSkip("Metal graphics device unavailable")
        }
        let width = 2
        let height = 2
        let queue = try XCTUnwrap(deviceContext.renderQueue())
        let commandBuffer = try XCTUnwrap(queue.makeCommandBuffer())
        let context = try XCTUnwrap(GraphicsContext(
            sceneResources: SceneResources(),
            environment: EnvironmentValues(),
            viewport: CGRect(x: 0, y: 0, width: width, height: height),
            contentOffset: .zero,
            contentScaleFactor: 1,
            resolution: CGSize(width: width, height: height),
            commandBuffer: commandBuffer
        ))
        context.clear(with: .clear)
        let frame = CGRect(x: 0, y: 0, width: width, height: height)
        let rawValue = [UInt32(1), 0, 0, 0].withUnsafeBytes { Data($0) }
        let shader = try customShader(
            named: "custom_arguments",
            arguments: [
                .floatArray([0.25, 0.5, 0.75]),
                .colorArray([
                    Color(.sRGBLinear, red: 0, green: 1, blue: 0),
                    Color(.sRGBLinear, red: 0, green: 0, blue: 1),
                ]),
                .data(rawValue),
                .boundingRect,
            ]
        )
        context.fill(Path(frame), with: .shader(shader, bounds: frame))
        try waitForCompletion(commandBuffer)

        let staging = try XCTUnwrap(deviceContext.makeCPUAccessible(texture: context.backdrop))
        let pointer = try XCTUnwrap(staging.contents())
        let bytes = UnsafeRawBufferPointer(start: pointer, count: width * height * 4)
        for index in 0..<(width * height) {
            XCTAssertEqual(bytes[index * 4], 64, accuracy: 1)
            XCTAssertEqual(bytes[index * 4 + 1], 255, accuracy: 1)
            XCTAssertEqual(bytes[index * 4 + 2], 255, accuracy: 1)
            XCTAssertEqual(bytes[index * 4 + 3], 255, accuracy: 1)
        }
    }

    private func shaderFilter(in value: Any, depth: Int = 0) -> _ShaderFilterEffect? {
        guard depth < 8 else { return nil }
        if let filter = value as? _ShaderFilterEffect {
            return filter
        }
        for child in Mirror(reflecting: value).children {
            if let filter = shaderFilter(in: child.value, depth: depth + 1) {
                return filter
            }
        }
        return nil
    }

    private func customPassthroughShader(tint: Float4) throws -> VUI.Shader {
        try customShader(
            named: "custom_passthrough",
            arguments: [
                .float4(tint.0, tint.1, tint.2, tint.3),
                .boundingRect,
            ]
        )
    }

    private func customShader(
        named name: String,
        arguments: [VUI.Shader.Argument]
    ) throws -> VUI.Shader {
        let vuiBundleName = Bundle.module.bundleURL.lastPathComponent
            .replacingOccurrences(of: "VUITests", with: "VUI")
        let vuiBundleURL = Bundle.module.bundleURL
            .deletingLastPathComponent()
            .appendingPathComponent(vuiBundleName, isDirectory: true)
        let vuiBundle = try XCTUnwrap(Bundle(url: vuiBundleURL))
        let url = try XCTUnwrap(vuiBundle.url(
            forResource: "\(name).frag",
            withExtension: "spv",
            subdirectory: "SPIRV"
        ))
        return VUI.Shader(
            function: ShaderFunction(library: ShaderLibrary(url: url), name: name),
            arguments: arguments
        )
    }

    private func waitForCompletion(_ commandBuffer: CommandBuffer) throws {
        let condition = NSCondition()
        let completed = Mutex(false)
        commandBuffer.addCompletedHandler { _ in
            condition.lock()
            completed.withLock { $0 = true }
            condition.broadcast()
            condition.unlock()
        }
        condition.lock()
        defer { condition.unlock() }
        XCTAssertNoThrow(try commandBuffer.commit())
        let timeout = Date(timeIntervalSinceNow: 5)
        while !completed.withLock({ $0 }) {
            if !condition.wait(until: timeout) {
                XCTFail("GPU command buffer timed out")
                break
            }
        }
    }

    private func makeDisplayList() -> DisplayList {
        var list = DisplayList()
        list.appendItem(bounds: CGRect(x: 0, y: 0, width: 10, height: 10)) { _ in }
        return list
    }

    private func makeViewInputs(
        graph: _AGGraph,
        environment: EnvironmentValues
    ) -> _ViewInputs {
        let environment = graph.makeInput(value: environment)
        var keys = PreferenceKeys()
        keys.add(DisplayList.Key.self)
        let base = _GraphInputs(
            time: graph.makeInput(value: Time(seconds: 0)),
            phase: graph.makeInput(value: _GraphInputs.Phase()),
            environment: environment,
            transaction: graph.makeInput(value: Transaction())
        )
        return _ViewInputs(
            base: base,
            customInputs: PropertyList(),
            preferences: PreferencesInputs(
                keys: keys,
                hostKeys: graph.makeInput(value: PreferenceKeys())
            ),
            transform: graph.makeInput(value: ViewTransform()),
            position: graph.makeInput(value: CGPoint.zero),
            containerPosition: graph.makeInput(value: CGPoint.zero),
            size: graph.makeInput(value: ViewSize(width: 10, height: 10)),
            safeAreaInsets: OptionalAttribute(),
            containerSize: OptionalAttribute(),
            stackOrientation: nil
        )
    }
}
