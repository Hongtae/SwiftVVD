import Foundation
import Synchronization
import XCTest
@testable import VVD
@testable import VUI

final class RBRenderQueueFailureOrderTests: XCTestCase {
    private struct QueueFailure: Decodable {
        let scene: Int
        let count: Int
        let missing: Int
        let visible: [Int]
    }

    private final class SourceWitness {
        weak var wrapper: RBShaderLibrary?
        weak var source: RBCustomShader.Library?
    }

    @MainActor
    func testUnavailableCustomPipelinePreservesLaterChunksAndRecordingOwners() async throws {
        let services = GraphicsTestDeviceServiceScope()
        var deviceContext: GraphicsDeviceContext? = try makeGraphicsTestDeviceContext()
        try await services.register(try XCTUnwrap(deviceContext))
        do {
            let queue = try XCTUnwrap(deviceContext!.renderQueue())
            let url = try XCTUnwrap(Bundle.module.url(forResource: "queue_stripe", withExtension: "spv"))
            let fixture = try XCTUnwrap(Bundle.module.url(forResource: "custom_queue_failure", withExtension: "json"))
            let cases = try JSONDecoder().decode([QueueFailure].self, from: Data(contentsOf: fixture))
            for provider in [false, true] {
                for input in cases {
                    let width = input.count + 8
                    let bounds = CGRect(x: 0, y: 0, width: width, height: 20)
                    let inputs = GraphicsContext.DrawingInputs(sceneResources: SceneResources(),
                        viewport: bounds, contentScaleFactor: 1, resourceCommandQueue: queue)
                    let witness = SourceWitness()
                    let texture: Texture
                    var header: GraphicsContext.ResolvedImage?
                    var generated: VUI.Image?
                    if provider {
                        generated = VUI.Image(size: bounds.size) { context in
                            self.recordCustomStrips(context, input: input, url: url, witness: witness)
                        }
                        let drawing = GraphicsContext(recording: RBDisplayList(viewport: bounds),
                            environment: .init(), inputs: inputs)
                        header = drawing.resolve(generated!)
                        guard case let .texture(image)? = header!.resolved.contents else {
                            return XCTFail("Generated Custom queue lost its image header")
                        }
                        let frame = RBRenderFrame(device: RBDevice.sharedDevice(queue.device).rbDevice)
                        texture = try XCTUnwrap(frame.withQueueContext { image.texture })
                    } else {
                        let commands = try XCTUnwrap(queue.makeCommandBuffer())
                        let drawing = try XCTUnwrap(GraphicsContext(sceneResources: inputs.sceneResources,
                            environment: .init(), viewport: bounds, contentOffset: .zero,
                            contentScaleFactor: 1, resolution: bounds.size, commandBuffer: commands))
                        drawing.clear(with: .clear)
                        var contents: RBMovedDisplayListContents? = {
                            let list = RBDisplayList(viewport: bounds)
                            list.builder.setProfile(.init(rawValue: 1))
                            let recording = GraphicsContext(recording: list, environment: .init(), inputs: inputs)
                            self.recordCustomStrips(recording, input: input, url: url, witness: witness)
                            return list.moveContents()
                        }()
                        XCTAssertNotNil(witness.source)
                        contents!.draw(in: drawing)
                        drawing.finish()
                        let visibleBounds = input.visible.reduce(CGRect.null) { bounds, column in
                            bounds.union(CGRect(x: column + 4, y: 4, width: 1, height: 12))
                        }
                        XCTAssertEqual(drawing.contentBoundsState.bounds, visibleBounds, "scene=\(input.scene)")
                        XCTAssertFalse(drawing.drawingBackend.renderFrame.hasInvalidResults)
                        contents = nil
                        texture = drawing.backdrop
                        try self.complete(commands)
                    }
                    XCTAssertEqual(texture.pixelFormat, .rgba8Unorm)
                    let pitch = (width * 4 + 255) & ~255
                    let actual = try self.read(texture, pitch: pitch, queue: queue)
                    var expected = Data(count: pitch * 20 + 4096)
                    expected.withUnsafeMutableBytes { bytes in
                        for column in input.visible {
                            let color: [UInt8] = [column & 1 == 0 ? 0 : 255, 64, 128, 255]
                            for y in 4..<16 {
                                color.withUnsafeBytes {
                                    bytes.baseAddress!.advanced(by: y * pitch + (column + 4) * 4)
                                        .copyMemory(from: $0.baseAddress!, byteCount: 4)
                                }
                            }
                        }
                    }
                    XCTAssertEqual(actual, expected, "provider=\(provider), scene=\(input.scene)")
                    header = nil
                    generated = nil
                    let deadline = ContinuousClock.now.advanced(by: .seconds(5))
                    while witness.source != nil && ContinuousClock.now < deadline {
                        RBDevice.sharedDevice(queue.device).rbDevice.withQueueContext {}
                        // Source diagnostics are delivered on the main queue.
                        // Yield the main actor rather than nesting its run loop.
                        try await Task.sleep(for: .milliseconds(10))
                    }
                    XCTAssertNil(witness.source, "Consumed commands kept their source after the recording retired")
                    XCTAssertNil(witness.wrapper)
                    if let path = ProcessInfo.processInfo.environment["VUI_CUSTOM_QUEUE_FAILURE_CAPTURE_DIRECTORY"] {
                        let root = URL(fileURLWithPath: path)
                        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                        let name = "\(provider ? "provider" : "root")-\(input.scene)"
                        try actual.write(to: root.appendingPathComponent(name + ".rgba"))
                        try JSONSerialization.data(withJSONObject: ["scene": input.scene, "count": input.count,
                            "missing": input.missing, "provider": provider, "pitch": pitch,
                            "width": width, "height": 20, "wrapperRetired": witness.wrapper == nil,
                            "sourceRetired": witness.source == nil], options: [.sortedKeys])
                            .write(to: root.appendingPathComponent(name + ".json"))
                    }
                }
            }
        } catch {
            deviceContext = nil
            try await services.finish()
            throw error
        }
        deviceContext = nil
        try await services.finish()
    }

    private struct SignatureCase: Decodable {
        let scene: Int
        let name: String
        let library: Int
        let seed: Bool
        let bad: String?
        let control: Int
    }

    @MainActor
    func testDeferredSignatureFailureAndCachedPlanRejectionPreserveQueueOrder() async throws {
        try await withGraphicsTestDeviceContext { deviceContext in
            let queue = try XCTUnwrap(deviceContext.renderQueue())
            let source = try Data(contentsOf: XCTUnwrap(Bundle.module.url(
                forResource: "promoted_values", withExtension: "spv")))
            let cases = try JSONDecoder().decode([SignatureCase].self, from: Data(contentsOf:
                XCTUnwrap(Bundle.module.url(forResource: "custom_signature_queue", withExtension: "json"))))
            let compressed = try Data(contentsOf: XCTUnwrap(Bundle.module.url(
                forResource: "custom_signature_queue", withExtension: "zst")))
            let output = OutputStream.toMemory()
            guard case .success = decompress(input: InputStream(data: compressed), output: output, algorithm: .zstd) else {
                return XCTFail("Invalid complete signature reference")
            }
            let references = try XCTUnwrap(output.property(forKey: .dataWrittenToMemoryStreamKey) as? Data)
            XCTAssertEqual(references.count, cases.count * 24 * 20 * 4)
            let prefix = try XCTUnwrap(cases.first { $0.name == "prefix" })
            let prefixAndTail = try XCTUnwrap(cases.first { $0.name == "prefix-tail" })
            for recorded in [false, true] {
                let renderDevice = RBDevice(device: queue.device)
                let libraries = (0..<7).map { _ in ShaderLibrary(data: source) }
                for input in cases {
                    let commands = try XCTUnwrap(queue.makeCommandBuffer())
                    let frame = RBRenderFrame(device: renderDevice.rbDevice, commandBuffer: commands)
                    let bounds = CGRect(x: 0, y: 0, width: 24, height: 20)
                    let drawing = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(),
                        environment: .init(), viewport: bounds, contentOffset: .zero,
                        contentScaleFactor: 1, resolution: bounds.size, commandBuffer: commands, renderFrame: frame))
                    drawing.clear(with: .clear)
                    if recorded {
                        let recording = drawing.recordingContext(size: bounds.size)
                        recordSignature(recording, input: input, library: libraries[input.library])
                        recording.recording!.moveContents().draw(in: drawing)
                    } else {
                        recordSignature(drawing, input: input, library: libraries[input.library])
                    }
                    drawing.finish()
                    XCTAssertFalse(drawing.drawingBackend.renderFrame.hasInvalidResults)
                    try complete(commands)
                    let actual = try read(drawing.backdrop, pitch: 256, queue: queue)
                    // A cold signature failure drops the tail in the same queued batch.
                    // Individual backend draws submit the blue tail in a subsequent root.
                    let independentTail = !recorded && input.bad != nil && input.control == prefix.scene
                    let referenceScene = independentTail ? prefixAndTail.scene : input.scene
                    let start = referenceScene * 1920
                    let reference = references.subdata(in: start..<(start + 1920))
                    var maximum = 0
                    for y in 0..<20 {
                        for x in 0..<96 {
                            maximum = max(maximum, abs(Int(actual[y * 256 + x]) - Int(reference[y * 96 + x])))
                        }
                        XCTAssertEqual(actual.subdata(in: (y * 256 + 96)..<((y + 1) * 256)), Data(count: 160))
                    }
                    XCTAssertEqual(actual.subdata(in: 5120..<actual.count), Data(count: actual.count - 5120))
                    XCTAssertLessThanOrEqual(maximum, 2, "recorded=\(recorded), \(input.name)")
                    if let folder = ProcessInfo.processInfo.environment["VUI_CUSTOM_SIGNATURE_QUEUE_CAPTURE_DIRECTORY"] {
                        let root = URL(fileURLWithPath: folder)
                        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                        let name = "\(recorded ? "recorded" : "immediate")-\(input.scene)"
                        try actual.write(to: root.appendingPathComponent(name + ".rgba"))
                        try JSONSerialization.data(withJSONObject: ["scene": input.scene, "name": input.name,
                            "recorded": recorded, "referenceScene": referenceScene, "maximum": maximum, "width": 24, "height": 20,
                            "pitch": 256], options: [.sortedKeys])
                            .write(to: root.appendingPathComponent(name + ".json"))
                    }
                }
            }
        }
    }

    @MainActor
    func testPublicCanvasCustomBlendFailureKeepsItsQueueBoundary() async throws {
        try await withGraphicsTestDeviceContext { deviceContext in
            let queue = try XCTUnwrap(deviceContext.renderQueue())
            let renderDevice = RBDevice(device: queue.device)
            let source = try Data(contentsOf: XCTUnwrap(Bundle.module.url(
                forResource: "promoted_values", withExtension: "spv")))
            let cases = try JSONDecoder().decode([SignatureCase].self, from: Data(contentsOf:
                XCTUnwrap(Bundle.module.url(forResource: "custom_signature_queue", withExtension: "json"))))
            let compressed = try Data(contentsOf: XCTUnwrap(Bundle.module.url(
                forResource: "custom_blend_queue", withExtension: "zst")))
            let output = OutputStream.toMemory()
            guard case .success = decompress(input: InputStream(data: compressed), output: output, algorithm: .zstd) else {
                return XCTFail("Invalid complete blend queue reference")
            }
            let references = try XCTUnwrap(output.property(forKey: .dataWrittenToMemoryStreamKey) as? Data)
            XCTAssertEqual(references.count, 2 * cases.count * 1920)
            for (mode, blend) in [GraphicsContext.BlendMode.normal, .multiply].enumerated() {
                let libraries = (0..<7).map { _ in ShaderLibrary(data: source) }
                for input in cases {
                    let size = CGSize(width: 24, height: 20)
                    var calls = 0
                    let canvas = Canvas { context, _ in
                        calls += 1
                        self.recordSignature(context, input: input, library: libraries[input.library], blend: blend)
                    }.frame(width: size.width, height: size.height)
                    let rendererHost = TestViewRendererHost()
                    let host = ViewGraph(rootViewType: type(of: canvas), content: canvas,
                        rendererHost: rendererHost, features: [ImageRendererHostViewGraph()])
                    host.setSize(size)
                    host.instantiateIfNeeded()
                    let commands = try XCTUnwrap(queue.makeCommandBuffer())
                    let frame = RBRenderFrame(device: renderDevice.rbDevice, commandBuffer: commands)
                    let context = try XCTUnwrap(GraphicsContext(sceneResources: rendererHost.sceneResources,
                        environment: .init(), viewport: CGRect(origin: .zero, size: size), contentOffset: .zero,
                        contentScaleFactor: 1, resolution: size, commandBuffer: commands, renderFrame: frame))
                    context.clear(with: .clear)
                    host.data.withCurrent {
                        host.data.rootSubgraph.update()
                        DisplayList.GraphicsRenderer().render(list: host.rootDisplayList!.value, at: .zero, in: context)
                    }
                    XCTAssertEqual(calls, 1)
                    context.finish()
                    XCTAssertFalse(frame.hasInvalidResults)
                    try complete(commands)
                    let actual = try read(context.backdrop, pitch: 256, queue: queue)
                    let at = (mode * cases.count + input.scene) * 1920
                    let expected = references.subdata(in: at..<(at + 1920))
                    var maximum = 0
                    for y in 0..<20 {
                        for x in 0..<96 {
                            maximum = max(maximum, abs(Int(actual[y * 256 + x]) - Int(expected[y * 96 + x])))
                        }
                        XCTAssertEqual(actual.subdata(in: (y * 256 + 96)..<((y + 1) * 256)), Data(count: 160))
                    }
                    XCTAssertEqual(actual.subdata(in: 5120..<actual.count), Data(count: actual.count - 5120))
                    XCTAssertLessThanOrEqual(maximum, 2, "mode=\(mode), \(input.name)")
                    if let folder = ProcessInfo.processInfo.environment["VUI_CUSTOM_BLEND_QUEUE_CAPTURE_DIRECTORY"] {
                        let root = URL(fileURLWithPath: folder)
                        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                        let name = "\(mode)-\(input.scene)"
                        try actual.write(to: root.appendingPathComponent(name + ".rgba"))
                        try JSONSerialization.data(withJSONObject: ["scene": input.scene, "mode": mode,
                            "name": input.name, "maximum": maximum, "calls": calls,
                            "width": 24, "height": 20, "pitch": 256], options: [.sortedKeys])
                            .write(to: root.appendingPathComponent(name + ".json"))
                    }
                    withExtendedLifetime(host) {}
                }
            }
        }
    }

    private func recordSignature(_ context: GraphicsContext, input: SignatureCase, library: ShaderLibrary,
                                 blend: GraphicsContext.BlendMode = .normal) {
        let rect = Path(CGRect(x: 4, y: 4, width: 16, height: 12))
        let hard = FillStyle(antialiased: false)
        func custom(_ vector: Bool, missing: Bool = false, arity: Int = 2) {
            var arguments: [VUI.Shader.Argument] = [vector ? .float2(1, 0.25) : .float(1)]
            if arity >= 2 { arguments.append(.float(0.25)) }
            if arity >= 3 { arguments.append(.float(0.75)) }
            let shader = VUI.Shader(function: ShaderFunction(library: library,
                name: missing ? "missing_queue_function" : "promoted_values"), arguments: arguments)
            var paint = context
            paint.blendMode = blend
            paint.fill(rect, with: .shader(shader), style: hard)
        }
        if input.seed { custom(false) }
        context.fill(rect, with: .color(Color(.sRGBLinear, red: 1, green: 0, blue: 0, opacity: 0.5)), style: hard)
        context.fill(rect, with: .color(Color(.sRGBLinear, red: 0, green: 1, blue: 0, opacity: 0.5)), style: hard)
        if let bad = input.bad {
            custom(bad == "vector", missing: bad == "missing", arity: bad == "few" ? 1 : bad == "many" ? 3 : 2)
        }
        if input.scene != 0 {
            context.fill(rect, with: .color(Color(.sRGBLinear, red: 0, green: 0, blue: 1, opacity: 0.5)), style: hard)
        }
    }

    private struct BlendOutputCase: Decodable {
        let scene: Int
        let mode: Int
        let opacity: Double
        let first: Bool
    }

    @MainActor
    func testPublicCanvasValidCustomBlendUsesItsReceivingAttachment() async throws {
        try await withGraphicsTestDeviceContext { deviceContext in
            let queue = try XCTUnwrap(deviceContext.renderQueue())
            let renderDevice = RBDevice(device: queue.device)
            let library = ShaderLibrary(data: try Data(contentsOf: XCTUnwrap(Bundle.module.url(
                forResource: "promoted_values", withExtension: "spv"))))
            let cases = try JSONDecoder().decode([BlendOutputCase].self, from: Data(contentsOf:
                XCTUnwrap(Bundle.module.url(forResource: "custom_blend_valid", withExtension: "json"))))
            let compressed = try Data(contentsOf: XCTUnwrap(Bundle.module.url(
                forResource: "custom_blend_valid", withExtension: "zst")))
            let stream = OutputStream.toMemory()
            guard case .success = decompress(input: InputStream(data: compressed), output: stream, algorithm: .zstd) else {
                return XCTFail("Invalid complete Custom blend reference")
            }
            let references = try XCTUnwrap(stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data)
            XCTAssertEqual(cases.count, 8)
            XCTAssertEqual(references.count, cases.count * 1920)
            for input in cases {
                let size = CGSize(width: 24, height: 20)
                var calls = 0
                let canvas = Canvas { context, _ in
                    calls += 1
                    let rect = Path(CGRect(x: 4, y: 4, width: 16, height: 12))
                    let hard = FillStyle(antialiased: false)
                    func custom() {
                        var paint = context
                        paint.blendMode = input.mode == 0 ? .normal : .multiply
                        paint.opacity = input.opacity
                        let shader = VUI.Shader(function: ShaderFunction(library: library, name: "promoted_values"),
                                                arguments: [.float(1), .float(0.25)])
                        paint.fill(rect, with: .shader(shader), style: hard)
                    }
                    if input.first { custom() }
                    context.fill(rect, with: .color(Color(.sRGBLinear, red: 1, green: 0, blue: 0, opacity: 0.5)), style: hard)
                    context.fill(rect, with: .color(Color(.sRGBLinear, red: 0, green: 1, blue: 0, opacity: 0.5)), style: hard)
                    if !input.first { custom() }
                    context.fill(rect, with: .color(Color(.sRGBLinear, red: 0, green: 0, blue: 1, opacity: 0.5)), style: hard)
                }.frame(width: size.width, height: size.height)
                let rendererHost = TestViewRendererHost()
                let host = ViewGraph(rootViewType: type(of: canvas), content: canvas,
                    rendererHost: rendererHost, features: [ImageRendererHostViewGraph()])
                host.setSize(size)
                host.instantiateIfNeeded()
                let commands = try XCTUnwrap(queue.makeCommandBuffer())
                let frame = RBRenderFrame(device: renderDevice.rbDevice, commandBuffer: commands)
                let context = try XCTUnwrap(GraphicsContext(sceneResources: rendererHost.sceneResources,
                    environment: .init(), viewport: CGRect(origin: .zero, size: size), contentOffset: .zero,
                    contentScaleFactor: 1, resolution: size, commandBuffer: commands, renderFrame: frame))
                context.clear(with: .clear)
                host.data.withCurrent {
                    host.data.rootSubgraph.update()
                    DisplayList.GraphicsRenderer().render(list: host.rootDisplayList!.value, at: .zero, in: context)
                }
                XCTAssertEqual(calls, 1)
                context.finish()
                XCTAssertFalse(frame.hasInvalidResults)
                try complete(commands)
                let actual = try read(context.backdrop, pitch: 256, queue: queue)
                let expected = references.subdata(in: (input.scene * 1920)..<((input.scene + 1) * 1920))
                var maximum = 0
                for y in 0..<20 {
                    for x in 0..<96 {
                        maximum = max(maximum, abs(Int(actual[y * 256 + x]) - Int(expected[y * 96 + x])))
                    }
                    XCTAssertEqual(actual.subdata(in: (y * 256 + 96)..<((y + 1) * 256)), Data(count: 160))
                }
                XCTAssertEqual(actual.subdata(in: 5120..<actual.count), Data(count: actual.count - 5120))
                XCTAssertLessThanOrEqual(maximum, 2, "scene=\(input.scene)")
                if let folder = ProcessInfo.processInfo.environment["VUI_CUSTOM_BLEND_OUTPUT_CAPTURE_DIRECTORY"] {
                    let root = URL(fileURLWithPath: folder)
                    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                    try actual.write(to: root.appendingPathComponent("\(input.scene).rgba"))
                    try JSONSerialization.data(withJSONObject: ["scene": input.scene, "mode": input.mode,
                        "opacity": input.opacity, "first": input.first, "calls": calls,
                        "maximum": maximum, "width": 24, "height": 20, "pitch": 256], options: [.sortedKeys])
                        .write(to: root.appendingPathComponent("\(input.scene).json"))
                }
                withExtendedLifetime(host) {}
            }
        }
    }

    private struct SymbolClipCase: Decodable {
        let scene: Int
        let mode: Int
        let opacity: Double
        let clip: Int
        let failure: Int
    }

    @MainActor
    func testPublicCanvasSymbolClipKeepsLayerCompositeAndFailureBoundary() async throws {
        try await withGraphicsTestDeviceContext { deviceContext in
            let queue = try XCTUnwrap(deviceContext.renderQueue())
            let renderDevice = RBDevice(device: queue.device)
            let source = try Data(contentsOf: XCTUnwrap(Bundle.module.url(
                forResource: "promoted_values", withExtension: "spv")))
            let library = ShaderLibrary(data: source)
            let failedLibraries = (0..<4).map { _ in ShaderLibrary(data: source) }
            let cases = try JSONDecoder().decode([SymbolClipCase].self, from: Data(contentsOf:
                XCTUnwrap(Bundle.module.url(forResource: "custom_symbol_clip", withExtension: "json"))))
            let compressed = try Data(contentsOf: XCTUnwrap(Bundle.module.url(
                forResource: "custom_symbol_clip", withExtension: "zst")))
            let stream = OutputStream.toMemory()
            guard case .success = decompress(input: InputStream(data: compressed), output: stream, algorithm: .zstd) else {
                return XCTFail("Invalid complete Custom blend reference")
            }
            let references = try XCTUnwrap(stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data)
            XCTAssertEqual(cases.count, 18)
            XCTAssertEqual(references.count, cases.count * 1920)
            for input in cases {
                let size = CGSize(width: 24, height: 20)
                var calls = 0
                let selected = input.failure < 0 || input.failure == 1 ? library : failedLibraries[input.mode * 2 + (input.failure == 2 ? 1 : 0)]
                let canvas = Canvas { receiver, _ in
                    guard let symbol = receiver.resolveSymbol(id: 0) else { return XCTFail("Missing Canvas symbol") }
                    var clipped = receiver
                    let bounds = CGRect(x: 6, y: 5, width: 12, height: 10)
                    clipped.clip(to: input.clip == 0 ? Path(bounds) : Path(ellipseIn: bounds),
                                 style: FillStyle(antialiased: input.clip == 2))
                    clipped.draw(symbol, in: CGRect(origin: .zero, size: size))
                } symbols: {
                    Canvas { context, _ in
                        calls += 1
                        let rect = Path(CGRect(x: 4, y: 4, width: 16, height: 12))
                        let hard = FillStyle(antialiased: false)
                        func custom() {
                            var paint = context
                            paint.blendMode = input.mode == 0 ? .normal : .multiply
                            paint.opacity = input.opacity
                            let shader = VUI.Shader(function: ShaderFunction(library: selected, name: input.failure == 2 ? "missing_queue_function" : "promoted_values"),
                                                    arguments: input.failure == 0 || input.failure == 1 ? [.float2(1, 0.25), .float(0.25)] : [.float(1), .float(0.25)])
                            paint.fill(rect, with: .shader(shader), style: hard)
                        }
                        context.fill(rect, with: .color(Color(.sRGBLinear, red: 1, green: 0, blue: 0, opacity: 0.5)), style: hard)
                        context.fill(rect, with: .color(Color(.sRGBLinear, red: 0, green: 1, blue: 0, opacity: 0.5)), style: hard)
                        custom()
                        context.fill(rect, with: .color(Color(.sRGBLinear, red: 0, green: 0, blue: 1, opacity: 0.5)), style: hard)
                    }.frame(width: size.width, height: size.height).tag(0)
                }.frame(width: size.width, height: size.height)
                let rendererHost = TestViewRendererHost()
                let host = ViewGraph(rootViewType: type(of: canvas), content: canvas,
                    rendererHost: rendererHost, features: [ImageRendererHostViewGraph()])
                host.setSize(size)
                host.instantiateIfNeeded()
                let commands = try XCTUnwrap(queue.makeCommandBuffer())
                let frame = RBRenderFrame(device: renderDevice.rbDevice, commandBuffer: commands)
                let context = try XCTUnwrap(GraphicsContext(sceneResources: rendererHost.sceneResources,
                    environment: .init(), viewport: CGRect(origin: .zero, size: size), contentOffset: .zero,
                    contentScaleFactor: 1, resolution: size, commandBuffer: commands, renderFrame: frame))
                context.clear(with: .clear)
                host.data.withCurrent {
                    host.data.rootSubgraph.update()
                    DisplayList.GraphicsRenderer().render(list: host.rootDisplayList!.value, at: .zero, in: context)
                }
                XCTAssertEqual(calls, 1)
                context.finish()
                XCTAssertFalse(frame.hasInvalidResults)
                try complete(commands)
                let actual = try read(context.backdrop, pitch: 256, queue: queue)
                let expected = references.subdata(in: (input.scene * 1920)..<((input.scene + 1) * 1920))
                var maximum = 0
                for y in 0..<20 {
                    for x in 0..<96 {
                        maximum = max(maximum, abs(Int(actual[y * 256 + x]) - Int(expected[y * 96 + x])))
                    }
                    XCTAssertEqual(actual.subdata(in: (y * 256 + 96)..<((y + 1) * 256)), Data(count: 160))
                }
                XCTAssertEqual(actual.subdata(in: 5120..<actual.count), Data(count: actual.count - 5120))
                XCTAssertLessThanOrEqual(maximum, 2, "scene=\(input.scene)")
                if let folder = ProcessInfo.processInfo.environment["VUI_CUSTOM_SYMBOL_CLIP_CAPTURE_DIRECTORY"] {
                    let root = URL(fileURLWithPath: folder)
                    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                    try actual.write(to: root.appendingPathComponent("\(input.scene).rgba"))
                    try JSONSerialization.data(withJSONObject: ["scene": input.scene, "mode": input.mode,
                        "opacity": input.opacity, "clip": input.clip, "failure": input.failure, "calls": calls,
                        "maximum": maximum, "width": 24, "height": 20, "pitch": 256], options: [.sortedKeys])
                        .write(to: root.appendingPathComponent("\(input.scene).json"))
                }
                withExtendedLifetime(host) {}
            }
        }
    }

    private struct PathSymbolClipCase: Decodable {
        let scene: Int
        let antialiased: Int
        let opacity: Double
        let clip: Int
        let failure: Int
    }

    @MainActor
    func testPublicCanvasPathSymbolClipKeepsLayerCompositeAndFailureBoundary() async throws {
        try await withGraphicsTestDeviceContext { deviceContext in
            let queue = try XCTUnwrap(deviceContext.renderQueue())
            let renderDevice = RBDevice(device: queue.device)
            let source = try Data(contentsOf: XCTUnwrap(Bundle.module.url(
                forResource: "promoted_values", withExtension: "spv")))
            let library = ShaderLibrary(data: source)
            let failedLibraries = (0..<4).map { _ in ShaderLibrary(data: source) }
            let cases = try JSONDecoder().decode([PathSymbolClipCase].self, from: Data(contentsOf:
                XCTUnwrap(Bundle.module.url(forResource: "custom_path_symbol_clip", withExtension: "json"))))
            let compressed = try Data(contentsOf: XCTUnwrap(Bundle.module.url(
                forResource: "custom_path_symbol_clip", withExtension: "zst")))
            let stream = OutputStream.toMemory()
            guard case .success = decompress(input: InputStream(data: compressed), output: stream, algorithm: .zstd) else {
                return XCTFail("Invalid complete Custom blend reference")
            }
            let references = try XCTUnwrap(stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data)
            XCTAssertEqual(cases.count, 18)
            XCTAssertEqual(references.count, cases.count * 1920)
            for input in cases {
                let size = CGSize(width: 24, height: 20)
                var calls = 0
                let selected = input.failure < 0 || input.failure == 1 ? library : failedLibraries[input.antialiased * 2 + (input.failure == 2 ? 1 : 0)]
                let canvas = Canvas { receiver, _ in
                    guard let symbol = receiver.resolveSymbol(id: 0) else { return XCTFail("Missing Canvas symbol") }
                    var clipped = receiver
                    let bounds = CGRect(x: 6, y: 5, width: 12, height: 10)
                    clipped.clip(to: input.clip == 0 ? Path(bounds) : Path(ellipseIn: bounds),
                                 style: FillStyle(antialiased: input.clip == 2))
                    clipped.draw(symbol, in: CGRect(origin: .zero, size: size))
                } symbols: {
                    Canvas { context, _ in
                        calls += 1
                        let rect = Path(CGRect(x: 4, y: 4, width: 16, height: 12))
                        let hard = FillStyle(antialiased: false)
                        func custom() {
                            var paint = context
                            paint.blendMode = .normal
                            paint.opacity = input.opacity
                            let shader = VUI.Shader(function: ShaderFunction(library: selected, name: input.failure == 2 ? "missing_queue_function" : "promoted_values"),
                                                    arguments: input.failure == 0 || input.failure == 1 ? [.float2(1, 0.25), .float(0.25)] : [.float(1), .float(0.25)])
                            var path = Path()
                            path.move(to: CGPoint(x: 3, y: 4))
                            path.addCurve(to: CGPoint(x: 21, y: 20),
                                control1: CGPoint(x: 22, y: 1), control2: CGPoint(x: 1, y: 23))
                            path.addLine(to: CGPoint(x: 3, y: 21))
                            path.closeSubpath()
                            paint.fill(path, with: .shader(shader),
                                       style: FillStyle(antialiased: input.antialiased != 0))
                        }
                        context.fill(rect, with: .color(Color(.sRGBLinear, red: 1, green: 0, blue: 0, opacity: 0.5)), style: hard)
                        context.fill(rect, with: .color(Color(.sRGBLinear, red: 0, green: 1, blue: 0, opacity: 0.5)), style: hard)
                        custom()
                        context.fill(rect, with: .color(Color(.sRGBLinear, red: 0, green: 0, blue: 1, opacity: 0.5)), style: hard)
                    }.frame(width: size.width, height: size.height).tag(0)
                }.frame(width: size.width, height: size.height)
                let rendererHost = TestViewRendererHost()
                let host = ViewGraph(rootViewType: type(of: canvas), content: canvas,
                    rendererHost: rendererHost, features: [ImageRendererHostViewGraph()])
                host.setSize(size)
                host.instantiateIfNeeded()
                let commands = try XCTUnwrap(queue.makeCommandBuffer())
                let frame = RBRenderFrame(device: renderDevice.rbDevice, commandBuffer: commands)
                let context = try XCTUnwrap(GraphicsContext(sceneResources: rendererHost.sceneResources,
                    environment: .init(), viewport: CGRect(origin: .zero, size: size), contentOffset: .zero,
                    contentScaleFactor: 1, resolution: size, commandBuffer: commands, renderFrame: frame))
                context.clear(with: .clear)
                host.data.withCurrent {
                    host.data.rootSubgraph.update()
                    DisplayList.GraphicsRenderer().render(list: host.rootDisplayList!.value, at: .zero, in: context)
                }
                XCTAssertEqual(calls, 1)
                context.finish()
                XCTAssertFalse(frame.hasInvalidResults)
                try complete(commands)
                let actual = try read(context.backdrop, pitch: 256, queue: queue)
                let expected = references.subdata(in: (input.scene * 1920)..<((input.scene + 1) * 1920))
                var maximum = 0
                for y in 0..<20 {
                    for x in 0..<96 {
                        maximum = max(maximum, abs(Int(actual[y * 256 + x]) - Int(expected[y * 96 + x])))
                    }
                    XCTAssertEqual(actual.subdata(in: (y * 256 + 96)..<((y + 1) * 256)), Data(count: 160))
                }
                XCTAssertEqual(actual.subdata(in: 5120..<actual.count), Data(count: actual.count - 5120))
                XCTAssertLessThanOrEqual(maximum, 2, "scene=\(input.scene)")
                if let folder = ProcessInfo.processInfo.environment["VUI_CUSTOM_PATH_SYMBOL_CLIP_CAPTURE_DIRECTORY"] {
                    let root = URL(fileURLWithPath: folder)
                    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                    try actual.write(to: root.appendingPathComponent("\(input.scene).rgba"))
                    try JSONSerialization.data(withJSONObject: ["scene": input.scene, "antialiased": input.antialiased,
                        "opacity": input.opacity, "clip": input.clip, "failure": input.failure, "calls": calls,
                        "maximum": maximum, "width": 24, "height": 20, "pitch": 256], options: [.sortedKeys])
                        .write(to: root.appendingPathComponent("\(input.scene).json"))
                }
                withExtendedLifetime(host) {}
            }
        }
    }

    private struct PathMultiplyCase: Decodable {
        let scene: Int
        let antialiased: Int
        let opacity: Double
        let clip: Int
        let failure: Int
        let seedOnly: Bool
    }

    @MainActor
    func testPublicCanvasPathMultiplyKeepsCopyAndEndingSpill() async throws {
        try await withGraphicsTestDeviceContext { deviceContext in
            let queue = try XCTUnwrap(deviceContext.renderQueue())
            let renderDevice = RBDevice(device: queue.device)
            let source = try Data(contentsOf: XCTUnwrap(Bundle.module.url(
                forResource: "promoted_values", withExtension: "spv")))
            let library = ShaderLibrary(data: source)
            let failedLibraries = (0..<4).map { _ in ShaderLibrary(data: source) }
            let cases = try JSONDecoder().decode([PathMultiplyCase].self, from: Data(contentsOf:
                XCTUnwrap(Bundle.module.url(forResource: "custom_path_multiply", withExtension: "json"))))
            let compressed = try Data(contentsOf: XCTUnwrap(Bundle.module.url(
                forResource: "custom_path_multiply", withExtension: "zst")))
            let stream = OutputStream.toMemory()
            guard case .success = decompress(input: InputStream(data: compressed), output: stream, algorithm: .zstd) else {
                return XCTFail("Invalid complete Custom blend reference")
            }
            let references = try XCTUnwrap(stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data)
            XCTAssertEqual(cases.count, 20)
            XCTAssertEqual(references.count, cases.count * 1920)
            for input in cases {
                let size = CGSize(width: 24, height: 20)
                var calls = 0
                let selected = input.failure < 0 || input.failure == 1 ? library : failedLibraries[input.antialiased * 2 + (input.failure == 2 ? 1 : 0)]
                let canvas = Canvas { receiver, _ in
                    guard let symbol = receiver.resolveSymbol(id: 0) else { return XCTFail("Missing Canvas symbol") }
                    var clipped = receiver
                    let bounds = CGRect(x: 6, y: 5, width: 12, height: 10)
                    clipped.clip(to: input.clip == 0 ? Path(bounds) : Path(ellipseIn: bounds),
                                 style: FillStyle(antialiased: input.clip == 2))
                    clipped.draw(symbol, in: CGRect(origin: .zero, size: size))
                } symbols: {
                    Canvas { context, _ in
                        calls += 1
                        let rect = Path(CGRect(x: 4, y: 4, width: 16, height: 12))
                        let hard = FillStyle(antialiased: false)
                        func custom() {
                            var paint = context
                            paint.blendMode = .multiply
                            paint.opacity = input.opacity
                            let shader = VUI.Shader(function: ShaderFunction(library: selected, name: input.failure == 2 ? "missing_queue_function" : "promoted_values"),
                                                    arguments: input.failure == 0 || input.failure == 1 ? [.float2(1, 0.25), .float(0.25)] : [.float(1), .float(0.25)])
                            var path = Path()
                            path.move(to: CGPoint(x: 3, y: 4))
                            path.addCurve(to: CGPoint(x: 21, y: 20),
                                control1: CGPoint(x: 22, y: 1), control2: CGPoint(x: 1, y: 23))
                            path.addLine(to: CGPoint(x: 3, y: 21))
                            path.closeSubpath()
                            paint.fill(path, with: .shader(shader),
                                       style: FillStyle(antialiased: input.antialiased != 0))
                        }
                        if !input.seedOnly {
                            context.fill(rect, with: .color(Color(.sRGBLinear, red: 1, green: 0, blue: 0, opacity: 0.5)), style: hard)
                            context.fill(rect, with: .color(Color(.sRGBLinear, red: 0, green: 1, blue: 0, opacity: 0.5)), style: hard)
                        }
                        custom()
                        if !input.seedOnly {
                            context.fill(rect, with: .color(Color(.sRGBLinear, red: 0, green: 0, blue: 1, opacity: 0.5)), style: hard)
                        }
                    }.frame(width: size.width, height: size.height).tag(0)
                }.frame(width: size.width, height: size.height)
                let rendererHost = TestViewRendererHost()
                let host = ViewGraph(rootViewType: type(of: canvas), content: canvas,
                    rendererHost: rendererHost, features: [ImageRendererHostViewGraph()])
                host.setSize(size)
                host.instantiateIfNeeded()
                let commands = try XCTUnwrap(queue.makeCommandBuffer())
                let frame = RBRenderFrame(device: renderDevice.rbDevice, commandBuffer: commands)
                let context = try XCTUnwrap(GraphicsContext(sceneResources: rendererHost.sceneResources,
                    environment: .init(), viewport: CGRect(origin: .zero, size: size), contentOffset: .zero,
                    contentScaleFactor: 1, resolution: size, commandBuffer: commands, renderFrame: frame))
                context.clear(with: .clear)
                host.data.withCurrent {
                    host.data.rootSubgraph.update()
                    DisplayList.GraphicsRenderer().render(list: host.rootDisplayList!.value, at: .zero, in: context)
                }
                XCTAssertEqual(calls, 1)
                context.finish()
                XCTAssertFalse(frame.hasInvalidResults)
                try complete(commands)
                let actual = try read(context.backdrop, pitch: 256, queue: queue)
                let expected = references.subdata(in: (input.scene * 1920)..<((input.scene + 1) * 1920))
                var maximum = 0
                for y in 0..<20 {
                    for x in 0..<96 {
                        maximum = max(maximum, abs(Int(actual[y * 256 + x]) - Int(expected[y * 96 + x])))
                    }
                    XCTAssertEqual(actual.subdata(in: (y * 256 + 96)..<((y + 1) * 256)), Data(count: 160))
                }
                XCTAssertEqual(actual.subdata(in: 5120..<actual.count), Data(count: actual.count - 5120))
                XCTAssertLessThanOrEqual(maximum, 2, "scene=\(input.scene)")
                if let folder = ProcessInfo.processInfo.environment["VUI_CUSTOM_PATH_MULTIPLY_CAPTURE_DIRECTORY"] {
                    let root = URL(fileURLWithPath: folder)
                    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                    try actual.write(to: root.appendingPathComponent("\(input.scene).rgba"))
                    try JSONSerialization.data(withJSONObject: ["scene": input.scene, "antialiased": input.antialiased,
                        "opacity": input.opacity, "clip": input.clip, "failure": input.failure, "calls": calls, "seedOnly": input.seedOnly,
                        "maximum": maximum, "width": 24, "height": 20, "pitch": 256], options: [.sortedKeys])
                        .write(to: root.appendingPathComponent("\(input.scene).json"))
                }
                withExtendedLifetime(host) {}
            }
        }
    }

    private struct AffineSymbolCase: Decodable {
        let scene: Int
        let coverage: Int
        let basis: Int
        let clip: Int
        let mode: Int
    }

    @MainActor
    func testPublicCanvasCustomSymbolReceivesAffineCoordinatesAndFixedClip() async throws {
        try await withGraphicsTestDeviceContext { deviceContext in
            let queue = try XCTUnwrap(deviceContext.renderQueue())
            let renderDevice = RBDevice(device: queue.device)
            let name = "custom_shading_coordinates"
            let bundleURL = Bundle.module.bundleURL.deletingLastPathComponent()
                .appendingPathComponent(Bundle.module.bundleURL.lastPathComponent.replacingOccurrences(of: "VUITests", with: "VUI"))
            let bundle = try XCTUnwrap(Bundle(url: bundleURL))
            let url = try XCTUnwrap(bundle.url(forResource: name + ".frag", withExtension: "spv", subdirectory: "SPIRV"))
            let library = ShaderLibrary(url: url)
            let cases = try JSONDecoder().decode([AffineSymbolCase].self, from: Data(contentsOf:
                XCTUnwrap(Bundle.module.url(forResource: "custom_affine_symbol", withExtension: "json"))))
            let compressed = try Data(contentsOf: XCTUnwrap(Bundle.module.url(
                forResource: "custom_affine_symbol", withExtension: "zst")))
            let stream = OutputStream.toMemory()
            guard case .success = decompress(input: InputStream(data: compressed), output: stream, algorithm: .zstd) else {
                return XCTFail("Invalid complete Custom blend reference")
            }
            let references = try XCTUnwrap(stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data)
            XCTAssertEqual(cases.count, 24)
            XCTAssertEqual(references.count, cases.count * 1920)
            for input in cases {
                let size = CGSize(width: 24, height: 20)
                var calls = 0
                let canvas = Canvas { receiver, _ in
                    guard let symbol = receiver.resolveSymbol(id: 0) else { return XCTFail("Missing Canvas symbol") }
                    var clipped = receiver
                    let bounds = CGRect(x: 6, y: 5, width: 12, height: 10)
                    clipped.clip(to: input.clip == 0 ? Path(bounds) : Path(ellipseIn: bounds),
                                 style: FillStyle(antialiased: input.clip != 0))
                    if input.basis != 0 {
                        clipped.concatenate(CGAffineTransform(a: 0.875, b: 0.125, c: -0.125, d: 1, tx: 2.5, ty: -1.25))
                    }
                    clipped.draw(symbol, in: CGRect(origin: .zero, size: size))
                } symbols: {
                    Canvas { context, _ in
                        calls += 1
                        let rect = Path(CGRect(x: 4, y: 4, width: 16, height: 12))
                        let hard = FillStyle(antialiased: false)
                        func custom() {
                            var paint = context
                            paint.blendMode = .normal
                            let shader = VUI.Shader(function: ShaderFunction(library: library, name: name),
                                arguments: [.boundingRect, .color(Color(.sRGBLinear, red: 1, green: 1, blue: 1, opacity: 1)), .float(Float(input.mode))])
                            var path = Path()
                            path.move(to: CGPoint(x: 3, y: 4))
                            path.addCurve(to: CGPoint(x: 21, y: 20),
                                control1: CGPoint(x: 22, y: 1), control2: CGPoint(x: 1, y: 23))
                            path.addLine(to: CGPoint(x: 3, y: 21))
                            path.closeSubpath()
                            paint.fill(input.coverage == 0 ? rect : path,
                                       with: .shader(shader, bounds: CGRect(x: 2, y: 3, width: 12, height: 14)),
                                       style: FillStyle(antialiased: input.coverage == 2))
                        }
                        context.fill(rect, with: .color(Color(.sRGBLinear, red: 1, green: 0, blue: 0, opacity: 0.5)), style: hard)
                        context.fill(rect, with: .color(Color(.sRGBLinear, red: 0, green: 1, blue: 0, opacity: 0.5)), style: hard)
                        custom()
                        context.fill(rect, with: .color(Color(.sRGBLinear, red: 0, green: 0, blue: 1, opacity: 0.5)), style: hard)
                    }.frame(width: size.width, height: size.height).tag(0)
                }.frame(width: size.width, height: size.height)
                let rendererHost = TestViewRendererHost()
                let host = ViewGraph(rootViewType: type(of: canvas), content: canvas,
                    rendererHost: rendererHost, features: [ImageRendererHostViewGraph()])
                host.setSize(size)
                host.instantiateIfNeeded()
                let commands = try XCTUnwrap(queue.makeCommandBuffer())
                let frame = RBRenderFrame(device: renderDevice.rbDevice, commandBuffer: commands)
                let context = try XCTUnwrap(GraphicsContext(sceneResources: rendererHost.sceneResources,
                    environment: .init(), viewport: CGRect(origin: .zero, size: size), contentOffset: .zero,
                    contentScaleFactor: 1, resolution: size, commandBuffer: commands, renderFrame: frame))
                context.clear(with: .clear)
                host.data.withCurrent {
                    host.data.rootSubgraph.update()
                    DisplayList.GraphicsRenderer().render(list: host.rootDisplayList!.value, at: .zero, in: context)
                }
                XCTAssertEqual(calls, 1)
                context.finish()
                XCTAssertFalse(frame.hasInvalidResults)
                try complete(commands)
                let actual = try read(context.backdrop, pitch: 256, queue: queue)
                let expected = references.subdata(in: (input.scene * 1920)..<((input.scene + 1) * 1920))
                var maximum = 0
                for y in 0..<20 {
                    for x in 0..<96 {
                        maximum = max(maximum, abs(Int(actual[y * 256 + x]) - Int(expected[y * 96 + x])))
                    }
                    XCTAssertEqual(actual.subdata(in: (y * 256 + 96)..<((y + 1) * 256)), Data(count: 160))
                }
                XCTAssertEqual(actual.subdata(in: 5120..<actual.count), Data(count: actual.count - 5120))
                XCTAssertLessThanOrEqual(maximum, 2, "scene=\(input.scene)")
                if let folder = ProcessInfo.processInfo.environment["VUI_CUSTOM_AFFINE_SYMBOL_CAPTURE_DIRECTORY"] {
                    let root = URL(fileURLWithPath: folder)
                    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                    try actual.write(to: root.appendingPathComponent("\(input.scene).rgba"))
                    try JSONSerialization.data(withJSONObject: ["scene": input.scene, "coverage": input.coverage,
                        "basis": input.basis, "clip": input.clip, "mode": input.mode, "calls": calls,
                        "maximum": maximum, "width": 24, "height": 20, "pitch": 256], options: [.sortedKeys])
                        .write(to: root.appendingPathComponent("\(input.scene).json"))
                }
                withExtendedLifetime(host) {}
            }
        }
    }

    private struct StyleSymbolCase: Decodable {
        let scene: Int
        let coverage: Int
        let basis: Int
        let timing: Int
    }

    @MainActor
    func testPublicCanvasCustomSymbolKeepsStyleFilterAndClipOrder() async throws {
        try await withGraphicsTestDeviceContext { deviceContext in
            let queue = try XCTUnwrap(deviceContext.renderQueue())
            let renderDevice = RBDevice(device: queue.device)
            let name = "custom_shading_coordinates"
            let bundleURL = Bundle.module.bundleURL.deletingLastPathComponent()
                .appendingPathComponent(Bundle.module.bundleURL.lastPathComponent.replacingOccurrences(of: "VUITests", with: "VUI"))
            let bundle = try XCTUnwrap(Bundle(url: bundleURL))
            let url = try XCTUnwrap(bundle.url(forResource: name + ".frag", withExtension: "spv", subdirectory: "SPIRV"))
            let library = ShaderLibrary(url: url)
            let cases = try JSONDecoder().decode([StyleSymbolCase].self, from: Data(contentsOf:
                XCTUnwrap(Bundle.module.url(forResource: "custom_style_symbol", withExtension: "json"))))
            let compressed = try Data(contentsOf: XCTUnwrap(Bundle.module.url(
                forResource: "custom_style_symbol", withExtension: "zst")))
            let stream = OutputStream.toMemory()
            guard case .success = decompress(input: InputStream(data: compressed), output: stream, algorithm: .zstd) else {
                return XCTFail("Invalid complete Custom blend reference")
            }
            let references = try XCTUnwrap(stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data)
            XCTAssertEqual(cases.count, 12)
            XCTAssertEqual(references.count, cases.count * 1920)
            for input in cases {
                let size = CGSize(width: 24, height: 20)
                var calls = 0
                let canvas = Canvas { receiver, _ in
                    guard let symbol = receiver.resolveSymbol(id: 0) else { return XCTFail("Missing Canvas symbol") }
                    var clipped = receiver
                    if input.basis != 0 {
                        clipped.concatenate(CGAffineTransform(a: 0.875, b: 0.125, c: -0.125, d: 1, tx: 2.5, ty: -1.25))
                    }
                    clipped.draw(symbol, in: CGRect(origin: .zero, size: size))
                } symbols: {
                    Canvas { context, _ in
                        calls += 1
                        let rect = Path(CGRect(x: 4, y: 4, width: 16, height: 12))
                        let hard = FillStyle(antialiased: false)
                        func custom() {
                            var paint = context
                            paint.blendMode = .normal
                            if input.timing == 0 {
                                paint.clip(to: Path(CGRect(x: 6, y: 5, width: 12, height: 10)), style: hard)
                            }
                            paint.addFilter(.brightness(0.2))
                            if input.timing == 1 {
                                paint.clip(to: Path(CGRect(x: 6, y: 5, width: 12, height: 10)), style: hard)
                            }
                            let shader = VUI.Shader(function: ShaderFunction(library: library, name: name),
                                arguments: [.boundingRect, .color(Color(.sRGBLinear, red: 1, green: 1, blue: 1, opacity: 1)), .float(0)])
                            var path = Path()
                            path.move(to: CGPoint(x: 3, y: 4))
                            path.addCurve(to: CGPoint(x: 21, y: 20),
                                control1: CGPoint(x: 22, y: 1), control2: CGPoint(x: 1, y: 23))
                            path.addLine(to: CGPoint(x: 3, y: 21))
                            path.closeSubpath()
                            paint.fill(input.coverage == 0 ? rect : path,
                                       with: .shader(shader, bounds: CGRect(x: 2, y: 3, width: 12, height: 14)),
                                       style: FillStyle(antialiased: input.coverage == 2))
                        }
                        context.fill(rect, with: .color(Color(.sRGBLinear, red: 1, green: 0, blue: 0, opacity: 0.5)), style: hard)
                        context.fill(rect, with: .color(Color(.sRGBLinear, red: 0, green: 1, blue: 0, opacity: 0.5)), style: hard)
                        custom()
                        context.fill(rect, with: .color(Color(.sRGBLinear, red: 0, green: 0, blue: 1, opacity: 0.5)), style: hard)
                    }.frame(width: size.width, height: size.height).tag(0)
                }.frame(width: size.width, height: size.height)
                let rendererHost = TestViewRendererHost()
                let host = ViewGraph(rootViewType: type(of: canvas), content: canvas,
                    rendererHost: rendererHost, features: [ImageRendererHostViewGraph()])
                host.setSize(size)
                host.instantiateIfNeeded()
                let commands = try XCTUnwrap(queue.makeCommandBuffer())
                let frame = RBRenderFrame(device: renderDevice.rbDevice, commandBuffer: commands)
                let context = try XCTUnwrap(GraphicsContext(sceneResources: rendererHost.sceneResources,
                    environment: .init(), viewport: CGRect(origin: .zero, size: size), contentOffset: .zero,
                    contentScaleFactor: 1, resolution: size, commandBuffer: commands, renderFrame: frame))
                context.clear(with: .clear)
                host.data.withCurrent {
                    host.data.rootSubgraph.update()
                    DisplayList.GraphicsRenderer().render(list: host.rootDisplayList!.value, at: .zero, in: context)
                }
                XCTAssertEqual(calls, 1)
                context.finish()
                XCTAssertFalse(frame.hasInvalidResults)
                try complete(commands)
                let texture = context.backdrop
                let raw = try read(texture, pitch: 256, queue: queue)
                let bytesPerPixel = texture.pixelFormat.bytesPerPixel
                XCTAssertTrue(texture.pixelFormat == .rgba8Unorm || texture.pixelFormat == .rgba16Float)
                for y in 0..<20 {
                    XCTAssertEqual(raw.subdata(in: (y * 256 + 24 * bytesPerPixel)..<((y + 1) * 256)),
                                   Data(count: 256 - 24 * bytesPerPixel))
                }
                XCTAssertEqual(raw.subdata(in: 5120..<raw.count), Data(count: raw.count - 5120))
                var actual = raw
                if texture.pixelFormat == .rgba16Float {
                    actual = Data(count: raw.count)
                    for y in 0..<20 {
                        for x in 0..<24 {
                            func value(_ channel: Int) -> Float {
                                let offset = y * 256 + x * 8 + channel * 2
                                return Float(Float16(bitPattern: UInt16(raw[offset]) | UInt16(raw[offset + 1]) << 8))
                            }
                            let alpha = min(max(value(3), 0), 1)
                            for channel in 0..<4 {
                                let component = channel == 3 ? alpha : min(max(value(channel), 0), alpha)
                                actual[y * 256 + x * 4 + channel] = UInt8((component * 255).rounded())
                            }
                        }
                    }
                }
                let expected = references.subdata(in: (input.scene * 1920)..<((input.scene + 1) * 1920))
                var maximum = 0
                for y in 0..<20 {
                    for x in 0..<96 {
                        maximum = max(maximum, abs(Int(actual[y * 256 + x]) - Int(expected[y * 96 + x])))
                    }
                    XCTAssertEqual(actual.subdata(in: (y * 256 + 96)..<((y + 1) * 256)), Data(count: 160))
                }
                XCTAssertEqual(actual.subdata(in: 5120..<actual.count), Data(count: actual.count - 5120))
                XCTAssertLessThanOrEqual(maximum, 2, "scene=\(input.scene)")
                if let folder = ProcessInfo.processInfo.environment["VUI_CUSTOM_STYLE_SYMBOL_CAPTURE_DIRECTORY"] {
                    let root = URL(fileURLWithPath: folder)
                    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                    try actual.write(to: root.appendingPathComponent("\(input.scene).rgba"))
                    try raw.write(to: root.appendingPathComponent("\(input.scene).raw"))
                    try JSONSerialization.data(withJSONObject: ["scene": input.scene, "coverage": input.coverage,
                        "basis": input.basis, "timing": input.timing, "calls": calls,
                        "maximum": maximum, "format": String(describing: texture.pixelFormat), "width": 24, "height": 20, "pitch": 256], options: [.sortedKeys])
                        .write(to: root.appendingPathComponent("\(input.scene).json"))
                }
                withExtendedLifetime(host) {}
            }
        }
    }

    private struct StyleFailureCase: Decodable {
        let scene: Int
        let coverage: Int
        let basis: Int
        let timing: Int
        let step: Int
        let name: String
        let library: Int
        let seed: Bool
        let bad: String?
        let control: Int
        let between: Bool?
        let dual: Bool?
        let saturation: Bool?
        let linearColor: Bool?
        let gaussianLinear: Bool?
        let contrast: Bool?
        let hueRotation: Bool?
        let matrix: Bool?
        let alphaMultiply: Bool?
        let alphaExtended: Bool?
        let colorMultiply: Bool?
        let colorExtended: Bool?
        let premultiplied: Bool?
    }

    @MainActor
    func testPublicCanvasFilteredCustomPreservesScheduledFailureBoundary() async throws {
        try await withGraphicsTestDeviceContext { deviceContext in
            let queue = try XCTUnwrap(deviceContext.renderQueue())
            let renderDevice = RBDevice(device: queue.device)
            let source = try Data(contentsOf: XCTUnwrap(Bundle.module.url(
                forResource: "promoted_values", withExtension: "spv")))
            let libraries = (0..<680).map { _ in ShaderLibrary(data: source) }
            let cases = try JSONDecoder().decode([StyleFailureCase].self, from: Data(contentsOf:
                XCTUnwrap(Bundle.module.url(forResource: "custom_style_failure", withExtension: "json"))))
            let compressed = try Data(contentsOf: XCTUnwrap(Bundle.module.url(
                forResource: "custom_style_failure", withExtension: "zst")))
            let stream = OutputStream.toMemory()
            guard case .success = decompress(input: InputStream(data: compressed), output: stream, algorithm: .zstd) else {
                return XCTFail("Invalid complete filtered Custom reference")
            }
            let references = try XCTUnwrap(stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data)
            XCTAssertEqual(cases.count, 1352)
            XCTAssertEqual(references.count, cases.count * 1920)
            let halfCompressed = try Data(contentsOf: XCTUnwrap(Bundle.module.url(
                forResource: "custom_alpha_metadata", withExtension: "zst")))
            let halfStream = OutputStream.toMemory()
            guard case .success = decompress(input: InputStream(data: halfCompressed), output: halfStream, algorithm: .zstd) else {
                return XCTFail("Invalid complete extended color reference")
            }
            let halfReferences = try XCTUnwrap(halfStream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data)
            XCTAssertEqual(halfReferences.count, 4 * 3840)
            let colorHalfCompressed = try Data(contentsOf: XCTUnwrap(Bundle.module.url(
                forResource: "custom_color_metadata", withExtension: "zst")))
            let colorHalfStream = OutputStream.toMemory()
            guard case .success = decompress(input: InputStream(data: colorHalfCompressed), output: colorHalfStream, algorithm: .zstd) else {
                return XCTFail("Invalid complete multiply color reference")
            }
            let colorHalfReferences = try XCTUnwrap(colorHalfStream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data)
            XCTAssertEqual(colorHalfReferences.count, 4 * 3840)
            for input in cases {
                let size = CGSize(width: 24, height: 20)
                var calls = 0
                let library = libraries[input.library]
                let coverage = input.coverage
                let timing = input.timing
                let step = input.step
                let seed = input.seed
                let bad = input.bad
                let canvas = Canvas { receiver, _ in
                    guard let symbol = receiver.resolveSymbol(id: 0) else { return XCTFail("Missing Canvas symbol") }
                    var receiving = receiver
                    receiving.concatenate(CGAffineTransform(a: 0.875, b: 0.125, c: -0.125, d: 1, tx: 2.5, ty: -1.25))
                    receiving.draw(symbol, in: CGRect(x: 0, y: 0, width: 24, height: 20))
                } symbols: {
                    Canvas { context, _ in
                        calls += 1
                        let rect = Path(CGRect(x: 4, y: 4, width: 16, height: 12))
                        let hard = FillStyle(antialiased: false)
                        func custom(_ vector: Bool, missing: Bool = false, arity: Int = 2) {
                            var arguments: [VUI.Shader.Argument] = [vector ? .float2(1, 0.25) : .float(1)]
                            if arity >= 2 { arguments.append(.float(0.25)) }
                            if arity >= 3 { arguments.append(.float(0.75)) }
                            let shader = VUI.Shader(function: ShaderFunction(library: library,
                                name: missing ? "missing_queue_function" : "promoted_values"),
                                arguments: arguments)
                            var paint = context
                            let clipping = Path(CGRect(x: 6, y: 5, width: 12, height: 10))
                            if timing == 0 { paint.clip(to: clipping, style: hard) }
                            var filter: VUI.GraphicsContext.Filter = input.contrast == true ? .contrast(1.25) : input.saturation == true ? .saturation(0.25) : .brightness(0.2)
                            if input.hueRotation == true {
                                filter = .hueRotation(.radians(.pi / 6))
                            }
                            if input.matrix == true {
                                var matrix = VUI.ColorMatrix()
                                matrix.r1 = 0.5
                                matrix.r2 = 0.2
                                matrix.r4 = 0.25
                                matrix.r5 = 0.1
                                matrix.g2 = 0.75
                                matrix.g5 = 0.05
                                matrix.b1 = 0.1
                                matrix.b3 = 0.4
                                matrix.a4 = 0.5
                                matrix.a5 = 0.125
                                filter = .colorMatrix(matrix, isPremultiplied: input.premultiplied == true)
                            }
                            if input.alphaMultiply == true {
                                let color = input.alphaExtended == true
                                    ? VUI.Color(.sRGB, red: 1.3, green: 0.5, blue: 0.5, opacity: 0.4)
                                    : VUI.Color(.sRGB, red: 0.2, green: 0.7, blue: 0.9, opacity: 0.4)
                                filter = .alphaMultiply(color)
                            }
                            if input.colorMultiply == true {
                                let color = input.colorExtended == true
                                    ? VUI.Color(.sRGB, red: 1.3, green: 0.5, blue: 0.5, opacity: 0.4)
                                    : VUI.Color(.sRGB, red: 0.2, green: 0.7, blue: 0.9, opacity: 0.4)
                                filter = .colorMultiply(color)
                            }
                            paint.addFilter(filter,
                                            options: input.linearColor == true ? .linearColor : [])
                            if timing == 1 { paint.clip(to: clipping, style: hard) }
                            var path = Path()
                            path.move(to: CGPoint(x: 3, y: 4))
                            path.addCurve(to: CGPoint(x: 21, y: 20),
                                control1: CGPoint(x: 22, y: 1), control2: CGPoint(x: 1, y: 23))
                            path.addLine(to: CGPoint(x: 3, y: 21))
                            path.closeSubpath()
                            paint.fill(coverage == 0 ? rect : path, with: .shader(shader),
                                       style: FillStyle(antialiased: coverage == 2))
                        }
                        if seed { custom(false) }
                        context.fill(rect, with: .color(Color(.sRGBLinear, red: 1, green: 0, blue: 0, opacity: 0.5)), style: hard)
                        if step != 13 {
                            context.fill(rect, with: .color(Color(.sRGBLinear, red: 0, green: 1, blue: 0, opacity: 0.5)), style: hard)
                        }
                        if let bad { custom(bad == "vector", missing: bad == "missing", arity: bad == "few" ? 1 : bad == "many" ? 3 : 2) }
                        if step != 0 && step != 13 {
                            context.fill(rect, with: .color(Color(.sRGBLinear, red: 0, green: 0, blue: 1, opacity: 0.5)), style: hard)
                        }

                    }.frame(width: 24, height: 20).tag(0)
                }.frame(width: 24, height: 20)
                let rendererHost = TestViewRendererHost()
                let host = ViewGraph(rootViewType: type(of: canvas), content: canvas,
                    rendererHost: rendererHost, features: [ImageRendererHostViewGraph()])
                host.setSize(size)
                host.instantiateIfNeeded()
                let commands = try XCTUnwrap(queue.makeCommandBuffer())
                let frame = RBRenderFrame(device: renderDevice.rbDevice, commandBuffer: commands)
                let context = try XCTUnwrap(GraphicsContext(sceneResources: rendererHost.sceneResources,
                    environment: .init(), viewport: CGRect(origin: .zero, size: size), contentOffset: .zero,
                    contentScaleFactor: 1, resolution: size, commandBuffer: commands, renderFrame: frame))
                context.clear(with: .clear)
                host.data.withCurrent {
                    host.data.rootSubgraph.update()
                    DisplayList.GraphicsRenderer().render(list: host.rootDisplayList!.value, at: .zero, in: context)
                }
                XCTAssertEqual(calls, 1)
                context.finish()
                XCTAssertFalse(frame.hasInvalidResults)
                try complete(commands)
                let texture = context.backdrop
                let raw = try read(texture, pitch: 256, queue: queue)
                let bytesPerPixel = texture.pixelFormat.bytesPerPixel
                XCTAssertTrue(texture.pixelFormat == .rgba8Unorm || texture.pixelFormat == .rgba16Float)
                for y in 0..<20 {
                    XCTAssertEqual(raw.subdata(in: (y * 256 + 24 * bytesPerPixel)..<((y + 1) * 256)),
                                   Data(count: 256 - 24 * bytesPerPixel))
                }
                XCTAssertEqual(raw.subdata(in: 5120..<raw.count), Data(count: raw.count - 5120))
                var halfMaximum: Float = 0
                if input.alphaExtended == true || input.colorExtended == true {
                    let extendedReferences = input.colorExtended == true ? colorHalfReferences : halfReferences
                    let firstScene = input.colorExtended == true ? 1348 : 1176
                    XCTAssertEqual(texture.pixelFormat, .rgba16Float, "scene=\(input.scene)")
                    var finite = true
                    if texture.pixelFormat == .rgba16Float {
                        for y in 0..<20 {
                            for x in 0..<96 {
                                let offset = y * 256 + x * 2
                                let expectedOffset = (input.scene - firstScene) * 3840 + (y * 96 + x) * 2
                                let value = Float(Float16(bitPattern: UInt16(raw[offset]) | UInt16(raw[offset + 1]) << 8))
                                let reference = Float(Float16(bitPattern: UInt16(extendedReferences[expectedOffset]) | UInt16(extendedReferences[expectedOffset + 1]) << 8))
                                finite = finite && value.isFinite && reference.isFinite
                                halfMaximum = max(halfMaximum, abs(value - reference))
                            }
                        }
                    } else {
                        halfMaximum = 1
                    }
                    XCTAssertTrue(finite, "scene=\(input.scene)")
                    XCTAssertLessThanOrEqual(halfMaximum, 2.0 / 255.0, "scene=\(input.scene)")
                }
                var actual = raw
                if texture.pixelFormat == .rgba16Float {
                    actual = Data(count: raw.count)
                    for y in 0..<20 {
                        for x in 0..<24 {
                            func value(_ channel: Int) -> Float {
                                let offset = y * 256 + x * 8 + channel * 2
                                return Float(Float16(bitPattern: UInt16(raw[offset]) | UInt16(raw[offset + 1]) << 8))
                            }
                            let alpha = min(max(value(3), 0), 1)
                            for channel in 0..<4 {
                                let component = channel == 3 ? alpha : min(max(value(channel), 0), alpha)
                                actual[y * 256 + x * 4 + channel] = UInt8((component * 255).rounded())
                            }
                        }
                    }
                }
                let expected = references.subdata(in: (input.scene * 1920)..<((input.scene + 1) * 1920))
                var maximum = 0
                for y in 0..<20 {
                    for x in 0..<96 {
                        maximum = max(maximum, abs(Int(actual[y * 256 + x]) - Int(expected[y * 96 + x])))
                    }
                    XCTAssertEqual(actual.subdata(in: (y * 256 + 96)..<((y + 1) * 256)), Data(count: 160))
                }
                XCTAssertEqual(actual.subdata(in: 5120..<actual.count), Data(count: actual.count - 5120))
                XCTAssertLessThanOrEqual(maximum, 2, "scene=\(input.scene)")
                if let folder = ProcessInfo.processInfo.environment["VUI_CUSTOM_STYLE_FAILURE_CAPTURE_DIRECTORY"] {
                    let root = URL(fileURLWithPath: folder)
                    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                    try actual.write(to: root.appendingPathComponent("\(input.scene).rgba"))
                    try raw.write(to: root.appendingPathComponent("\(input.scene).raw"))
                    try JSONSerialization.data(withJSONObject: ["scene": input.scene, "coverage": input.coverage,
                        "basis": input.basis, "timing": input.timing, "calls": calls,
                        "step": input.step, "name": input.name, "library": input.library, "seed": input.seed, "bad": input.bad ?? "none",
                        "halfMaximum": halfMaximum, "maximum": maximum, "format": String(describing: texture.pixelFormat), "width": 24, "height": 20, "pitch": 256], options: [.sortedKeys])
                        .write(to: root.appendingPathComponent("\(input.scene).json"))
                }
                withExtendedLifetime(host) {}
            }
        }
    }

    @MainActor
    func testPublicCanvasGaussianCustomKeepsPreparedFilterAndFailureBoundary() async throws {
        try await withGraphicsTestDeviceContext { deviceContext in
            let queue = try XCTUnwrap(deviceContext.renderQueue())
            let renderDevice = RBDevice(device: queue.device)
            let source = try Data(contentsOf: XCTUnwrap(Bundle.module.url(
                forResource: "promoted_values", withExtension: "spv")))
            let libraries = (0..<42).map { _ in ShaderLibrary(data: source) }
            let cases = try JSONDecoder().decode([StyleFailureCase].self, from: Data(contentsOf:
                XCTUnwrap(Bundle.module.url(forResource: "custom_gaussian_style", withExtension: "json"))))
            let compressed = try Data(contentsOf: XCTUnwrap(Bundle.module.url(
                forResource: "custom_gaussian_style", withExtension: "zst")))
            let stream = OutputStream.toMemory()
            guard case .success = decompress(input: InputStream(data: compressed), output: stream, algorithm: .zstd) else {
                return XCTFail("Invalid complete filtered Custom reference")
            }
            let references = try XCTUnwrap(stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data)
            XCTAssertEqual(cases.count, 84)
            XCTAssertEqual(references.count, cases.count * 1920)
            for (inputIndex, input) in cases.enumerated() {
                let size = CGSize(width: 24, height: 20)
                var calls = 0
                let library = libraries[input.library]
                let coverage = input.coverage
                let timing = input.timing
                let step = input.step
                let seed = input.seed
                let bad = input.bad
                let canvas = Canvas { receiver, _ in
                    guard let symbol = receiver.resolveSymbol(id: 0) else { return XCTFail("Missing Canvas symbol") }
                    var receiving = receiver
                    receiving.concatenate(CGAffineTransform(a: 0.875, b: 0.125, c: -0.125, d: 1, tx: 2.5, ty: -1.25))
                    receiving.draw(symbol, in: CGRect(x: 0, y: 0, width: 24, height: 20))
                } symbols: {
                    Canvas { context, _ in
                        calls += 1
                        let rect = Path(CGRect(x: 4, y: 4, width: 16, height: 12))
                        let hard = FillStyle(antialiased: false)
                        func custom(_ vector: Bool, missing: Bool = false, arity: Int = 2) {
                            var arguments: [VUI.Shader.Argument] = [vector ? .float2(1, 0.25) : .float(1)]
                            if arity >= 2 { arguments.append(.float(0.25)) }
                            if arity >= 3 { arguments.append(.float(0.75)) }
                            let shader = VUI.Shader(function: ShaderFunction(library: library,
                                name: missing ? "missing_queue_function" : "promoted_values"),
                                arguments: arguments)
                            var paint = context
                            let clipping = Path(CGRect(x: 6, y: 5, width: 12, height: 10))
                            if timing == 0 { paint.clip(to: clipping, style: hard) }
                            paint.addFilter(.blur(radius: 1.25))
                            if timing == 1 { paint.clip(to: clipping, style: hard) }
                            var path = Path()
                            path.move(to: CGPoint(x: 3, y: 4))
                            path.addCurve(to: CGPoint(x: 21, y: 20),
                                control1: CGPoint(x: 22, y: 1), control2: CGPoint(x: 1, y: 23))
                            path.addLine(to: CGPoint(x: 3, y: 21))
                            path.closeSubpath()
                            paint.fill(coverage == 0 ? rect : path, with: .shader(shader),
                                       style: FillStyle(antialiased: coverage == 2))
                        }
                        if seed { custom(false) }
                        context.fill(rect, with: .color(Color(.sRGBLinear, red: 1, green: 0, blue: 0, opacity: 0.5)), style: hard)
                        if step != 13 {
                            context.fill(rect, with: .color(Color(.sRGBLinear, red: 0, green: 1, blue: 0, opacity: 0.5)), style: hard)
                        }
                        if let bad { custom(bad == "vector", missing: bad == "missing", arity: bad == "few" ? 1 : bad == "many" ? 3 : 2) }
                        if step != 0 && step != 13 {
                            context.fill(rect, with: .color(Color(.sRGBLinear, red: 0, green: 0, blue: 1, opacity: 0.5)), style: hard)
                        }

                    }.frame(width: 24, height: 20).tag(0)
                }.frame(width: 24, height: 20)
                let rendererHost = TestViewRendererHost()
                let host = ViewGraph(rootViewType: type(of: canvas), content: canvas,
                    rendererHost: rendererHost, features: [ImageRendererHostViewGraph()])
                host.setSize(size)
                host.instantiateIfNeeded()
                let commands = try XCTUnwrap(queue.makeCommandBuffer())
                let frame = RBRenderFrame(device: renderDevice.rbDevice, commandBuffer: commands)
                let context = try XCTUnwrap(GraphicsContext(sceneResources: rendererHost.sceneResources,
                    environment: .init(), viewport: CGRect(origin: .zero, size: size), contentOffset: .zero,
                    contentScaleFactor: 1, resolution: size, commandBuffer: commands, renderFrame: frame))
                context.clear(with: .clear)
                host.data.withCurrent {
                    host.data.rootSubgraph.update()
                    DisplayList.GraphicsRenderer().render(list: host.rootDisplayList!.value, at: .zero, in: context)
                }
                XCTAssertEqual(calls, 1)
                context.finish()
                XCTAssertFalse(frame.hasInvalidResults)
                try complete(commands)
                let texture = context.backdrop
                let raw = try read(texture, pitch: 256, queue: queue)
                let bytesPerPixel = texture.pixelFormat.bytesPerPixel
                XCTAssertTrue(texture.pixelFormat == .rgba8Unorm || texture.pixelFormat == .rgba16Float)
                for y in 0..<20 {
                    XCTAssertEqual(raw.subdata(in: (y * 256 + 24 * bytesPerPixel)..<((y + 1) * 256)),
                                   Data(count: 256 - 24 * bytesPerPixel))
                }
                XCTAssertEqual(raw.subdata(in: 5120..<raw.count), Data(count: raw.count - 5120))
                var actual = raw
                if texture.pixelFormat == .rgba16Float {
                    actual = Data(count: raw.count)
                    for y in 0..<20 {
                        for x in 0..<24 {
                            func value(_ channel: Int) -> Float {
                                let offset = y * 256 + x * 8 + channel * 2
                                return Float(Float16(bitPattern: UInt16(raw[offset]) | UInt16(raw[offset + 1]) << 8))
                            }
                            let alpha = min(max(value(3), 0), 1)
                            for channel in 0..<4 {
                                let component = channel == 3 ? alpha : min(max(value(channel), 0), alpha)
                                actual[y * 256 + x * 4 + channel] = UInt8((component * 255).rounded())
                            }
                        }
                    }
                }
                let expected = references.subdata(in: (inputIndex * 1920)..<((inputIndex + 1) * 1920))
                var maximum = 0
                for y in 0..<20 {
                    for x in 0..<96 {
                        maximum = max(maximum, abs(Int(actual[y * 256 + x]) - Int(expected[y * 96 + x])))
                    }
                    XCTAssertEqual(actual.subdata(in: (y * 256 + 96)..<((y + 1) * 256)), Data(count: 160))
                }
                XCTAssertEqual(actual.subdata(in: 5120..<actual.count), Data(count: actual.count - 5120))
                XCTAssertLessThanOrEqual(maximum, 2, "scene=\(input.scene)")
                if let folder = ProcessInfo.processInfo.environment["VUI_CUSTOM_GAUSSIAN_STYLE_CAPTURE_DIRECTORY"] {
                    let root = URL(fileURLWithPath: folder)
                    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                    try actual.write(to: root.appendingPathComponent("\(input.scene).rgba"))
                    try raw.write(to: root.appendingPathComponent("\(input.scene).raw"))
                    try JSONSerialization.data(withJSONObject: ["scene": input.scene, "coverage": input.coverage,
                        "basis": input.basis, "timing": input.timing, "calls": calls,
                        "step": input.step, "name": input.name, "library": input.library, "seed": input.seed, "bad": input.bad ?? "none",
                        "maximum": maximum, "format": String(describing: texture.pixelFormat), "width": 24, "height": 20, "pitch": 256], options: [.sortedKeys])
                        .write(to: root.appendingPathComponent("\(input.scene).json"))
                }
                withExtendedLifetime(host) {}
            }
        }
    }

    @MainActor
    func testPublicCanvasGaussianBrightnessCustomKeepsFilterOrder() async throws {
        try await withGraphicsTestDeviceContext { deviceContext in
            let queue = try XCTUnwrap(deviceContext.renderQueue())
            let renderDevice = RBDevice(device: queue.device)
            let source = try Data(contentsOf: XCTUnwrap(Bundle.module.url(
                forResource: "promoted_values", withExtension: "spv")))
            let libraries = (0..<2112).map { _ in ShaderLibrary(data: source) }
            let cases = try JSONDecoder().decode([StyleFailureCase].self, from: Data(contentsOf:
                XCTUnwrap(Bundle.module.url(forResource: "custom_gaussian_chain", withExtension: "json"))))
            let compressed = try Data(contentsOf: XCTUnwrap(Bundle.module.url(
                forResource: "custom_gaussian_chain", withExtension: "zst")))
            let stream = OutputStream.toMemory()
            guard case .success = decompress(input: InputStream(data: compressed), output: stream, algorithm: .zstd) else {
                return XCTFail("Invalid complete filtered Custom reference")
            }
            let references = try XCTUnwrap(stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data)
            XCTAssertEqual(cases.count, 3456)
            XCTAssertEqual(references.count, cases.count * 1920)
            // Restrict repeat captures to the newly qualified family while
            // retaining original bank offsets and per-Library history order.
            let family = ProcessInfo.processInfo.environment["VUI_GAUSSIAN_CHAIN_CASE_FAMILY"]
            XCTAssertTrue(family == nil || family == "saturation" || family == "contrast" || family == "hue" || family == "matrix" || family == "alpha" || family == "color")
            for (inputIndex, input) in cases.enumerated() {
                if family == "saturation", input.saturation != true { continue }
                if family == "contrast", input.contrast != true { continue }
                if family == "hue", input.hueRotation != true { continue }
                if family == "matrix", input.matrix != true { continue }
                if family == "alpha", input.alphaMultiply != true { continue }
                if family == "color", input.colorMultiply != true { continue }
                let size = CGSize(width: 24, height: 20)
                var calls = 0
                let library = libraries[input.library]
                let coverage = input.coverage
                let timing = input.timing
                let step = input.step
                let seed = input.seed
                let bad = input.bad
                let canvas = Canvas { receiver, _ in
                    guard let symbol = receiver.resolveSymbol(id: 0) else { return XCTFail("Missing Canvas symbol") }
                    var receiving = receiver
                    receiving.concatenate(CGAffineTransform(a: 0.875, b: 0.125, c: -0.125, d: 1, tx: 2.5, ty: -1.25))
                    receiving.draw(symbol, in: CGRect(x: 0, y: 0, width: 24, height: 20))
                } symbols: {
                    Canvas { context, _ in
                        calls += 1
                        let rect = Path(CGRect(x: 4, y: 4, width: 16, height: 12))
                        let hard = FillStyle(antialiased: false)
                        func custom(_ vector: Bool, missing: Bool = false, arity: Int = 2) {
                            var arguments: [VUI.Shader.Argument] = [vector ? .float2(1, 0.25) : .float(1)]
                            if arity >= 2 { arguments.append(.float(0.25)) }
                            if arity >= 3 { arguments.append(.float(0.75)) }
                            let shader = VUI.Shader(function: ShaderFunction(library: library,
                                name: missing ? "missing_queue_function" : "promoted_values"),
                                arguments: arguments)
                            var paint = context
                            let clipping = Path(CGRect(x: 6, y: 5, width: 12, height: 10))
                            if input.dual == true {
                                paint.clip(to: Path(CGRect(x: 5, y: 3, width: 14, height: 14)), style: hard)
                            }
                            if timing == 0 && input.between != true { paint.clip(to: clipping, style: hard) }
                            var colorFilter: VUI.GraphicsContext.Filter = input.hueRotation == true ? .hueRotation(.radians(.pi / 6)) : input.contrast == true ? .contrast(1.25) : input.saturation == true ? .saturation(0.25) : .brightness(0.2)
                            if input.matrix == true {
                                var matrix = VUI.ColorMatrix()
                                matrix.r1 = 0.5
                                matrix.r2 = 0.2
                                matrix.r4 = 0.25
                                matrix.r5 = 0.1
                                matrix.g2 = 0.75
                                matrix.g5 = 0.05
                                matrix.b1 = 0.1
                                matrix.b3 = 0.4
                                matrix.a4 = 0.5
                                matrix.a5 = 0.125
                                colorFilter = .colorMatrix(matrix, isPremultiplied: input.premultiplied == true)
                            }
                            if input.alphaMultiply == true {
                                colorFilter = .alphaMultiply(Color(.sRGB, red: 0.2, green: 0.7, blue: 0.9, opacity: 0.4))
                            }
                            if input.colorMultiply == true {
                                colorFilter = .colorMultiply(Color(.sRGB, red: 0.2, green: 0.7, blue: 0.9, opacity: 0.4))
                            }
                            if (input.scene % 168) / 84 == 0 {
                                paint.addFilter(.blur(radius: 1.25), options: input.gaussianLinear == true ? .linearColor : [])
                                if input.between == true { paint.clip(to: clipping, style: hard) }
                                paint.addFilter(colorFilter, options: input.linearColor == true ? .linearColor : [])
                            } else {
                                paint.addFilter(colorFilter, options: input.linearColor == true ? .linearColor : [])
                                if input.between == true { paint.clip(to: clipping, style: hard) }
                                paint.addFilter(.blur(radius: 1.25), options: input.gaussianLinear == true ? .linearColor : [])
                            }
                            if timing == 1 { paint.clip(to: clipping, style: hard) }
                            var path = Path()
                            path.move(to: CGPoint(x: 3, y: 4))
                            path.addCurve(to: CGPoint(x: 21, y: 20),
                                control1: CGPoint(x: 22, y: 1), control2: CGPoint(x: 1, y: 23))
                            path.addLine(to: CGPoint(x: 3, y: 21))
                            path.closeSubpath()
                            paint.fill(coverage == 0 ? rect : path, with: .shader(shader),
                                       style: FillStyle(antialiased: coverage == 2))
                        }
                        if seed { custom(false) }
                        context.fill(rect, with: .color(Color(.sRGBLinear, red: 1, green: 0, blue: 0, opacity: 0.5)), style: hard)
                        if step != 13 {
                            context.fill(rect, with: .color(Color(.sRGBLinear, red: 0, green: 1, blue: 0, opacity: 0.5)), style: hard)
                        }
                        if let bad { custom(bad == "vector", missing: bad == "missing", arity: bad == "few" ? 1 : bad == "many" ? 3 : 2) }
                        if step != 0 && step != 13 {
                            context.fill(rect, with: .color(Color(.sRGBLinear, red: 0, green: 0, blue: 1, opacity: 0.5)), style: hard)
                        }

                    }.frame(width: 24, height: 20).tag(0)
                }.frame(width: 24, height: 20)
                let rendererHost = TestViewRendererHost()
                let host = ViewGraph(rootViewType: type(of: canvas), content: canvas,
                    rendererHost: rendererHost, features: [ImageRendererHostViewGraph()])
                host.setSize(size)
                host.instantiateIfNeeded()
                let commands = try XCTUnwrap(queue.makeCommandBuffer())
                let frame = RBRenderFrame(device: renderDevice.rbDevice, commandBuffer: commands)
                let context = try XCTUnwrap(GraphicsContext(sceneResources: rendererHost.sceneResources,
                    environment: .init(), viewport: CGRect(origin: .zero, size: size), contentOffset: .zero,
                    contentScaleFactor: 1, resolution: size, commandBuffer: commands, renderFrame: frame))
                context.clear(with: .clear)
                host.data.withCurrent {
                    host.data.rootSubgraph.update()
                    DisplayList.GraphicsRenderer().render(list: host.rootDisplayList!.value, at: .zero, in: context)
                }
                XCTAssertEqual(calls, 1)
                context.finish()
                XCTAssertFalse(frame.hasInvalidResults)
                try complete(commands)
                let texture = context.backdrop
                let raw = try read(texture, pitch: 256, queue: queue)
                let bytesPerPixel = texture.pixelFormat.bytesPerPixel
                XCTAssertTrue(texture.pixelFormat == .rgba8Unorm || texture.pixelFormat == .rgba16Float)
                for y in 0..<20 {
                    XCTAssertEqual(raw.subdata(in: (y * 256 + 24 * bytesPerPixel)..<((y + 1) * 256)),
                                   Data(count: 256 - 24 * bytesPerPixel))
                }
                XCTAssertEqual(raw.subdata(in: 5120..<raw.count), Data(count: raw.count - 5120))
                var actual = raw
                if texture.pixelFormat == .rgba16Float {
                    actual = Data(count: raw.count)
                    for y in 0..<20 {
                        for x in 0..<24 {
                            func value(_ channel: Int) -> Float {
                                let offset = y * 256 + x * 8 + channel * 2
                                return Float(Float16(bitPattern: UInt16(raw[offset]) | UInt16(raw[offset + 1]) << 8))
                            }
                            let alpha = min(max(value(3), 0), 1)
                            for channel in 0..<4 {
                                let component = channel == 3 ? alpha : min(max(value(channel), 0), alpha)
                                actual[y * 256 + x * 4 + channel] = UInt8((component * 255).rounded())
                            }
                        }
                    }
                }
                let expected = references.subdata(in: (inputIndex * 1920)..<((inputIndex + 1) * 1920))
                var maximum = 0
                for y in 0..<20 {
                    for x in 0..<96 {
                        maximum = max(maximum, abs(Int(actual[y * 256 + x]) - Int(expected[y * 96 + x])))
                    }
                    XCTAssertEqual(actual.subdata(in: (y * 256 + 96)..<((y + 1) * 256)), Data(count: 160))
                }
                XCTAssertEqual(actual.subdata(in: 5120..<actual.count), Data(count: actual.count - 5120))
                XCTAssertLessThanOrEqual(maximum, 2, "scene=\(input.scene)")
                if let folder = ProcessInfo.processInfo.environment["VUI_CUSTOM_GAUSSIAN_CHAIN_CAPTURE_DIRECTORY"] {
                    let root = URL(fileURLWithPath: folder)
                    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                    try actual.write(to: root.appendingPathComponent("\(input.scene).rgba"))
                    try raw.write(to: root.appendingPathComponent("\(input.scene).raw"))
                    try JSONSerialization.data(withJSONObject: ["scene": input.scene, "coverage": input.coverage,
                        "basis": input.basis, "timing": input.timing, "calls": calls,
                        "step": input.step, "name": input.name, "library": input.library, "seed": input.seed, "bad": input.bad ?? "none",
                        "maximum": maximum, "format": String(describing: texture.pixelFormat), "width": 24, "height": 20, "pitch": 256], options: [.sortedKeys])
                        .write(to: root.appendingPathComponent("\(input.scene).json"))
                }
                withExtendedLifetime(host) {}
            }
        }
    }

    private struct BlendClipCase: Decodable {
        let scene: Int
        let mode: Int
        let opacity: Double
        let clip: Int
        let failure: String?
        let edge: Bool?
    }

    @MainActor
    func testPublicCanvasClippedCustomBlendKeepsPreparedMaskAndFailureBoundary() async throws {
        try await withGraphicsTestDeviceContext { deviceContext in
            let queue = try XCTUnwrap(deviceContext.renderQueue())
            let renderDevice = RBDevice(device: queue.device)
            let source = try Data(contentsOf: XCTUnwrap(Bundle.module.url(
                forResource: "promoted_values", withExtension: "spv")))
            let library = ShaderLibrary(data: source)
            let failedLibraries = (0..<4).map { _ in ShaderLibrary(data: source) }
            let pixels = (0..<16).flatMap { index -> [UInt8] in
                let alpha = UInt8(64 + index % 4 * 48)
                return [alpha, alpha / 2, alpha / 4, alpha]
            }
            let texture = try XCTUnwrap(VVD.Image(width: 4, height: 4, pixelFormat: .rgba8,
                data: Data(pixels)).makeTexture(commandQueue: queue))
            let image = VUI.Image(decorative: texture, scale: 1, orientation: .up)
            let cases = try JSONDecoder().decode([BlendClipCase].self, from: Data(contentsOf:
                XCTUnwrap(Bundle.module.url(forResource: "custom_blend_clip", withExtension: "json"))))
            let compressed = try Data(contentsOf: XCTUnwrap(Bundle.module.url(
                forResource: "custom_blend_clip", withExtension: "zst")))
            let stream = OutputStream.toMemory()
            guard case .success = decompress(input: InputStream(data: compressed), output: stream, algorithm: .zstd) else {
                return XCTFail("Invalid complete clipped Custom blend reference")
            }
            let references = try XCTUnwrap(stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data)
            XCTAssertEqual(cases.count, 20)
            XCTAssertEqual(references.count, cases.count * 1920)
            for input in cases {
                let selectedLibrary = input.failure == nil || input.failure == "warm-vector" ? library :
                    failedLibraries[input.mode * 2 + (input.failure == "missing" ? 1 : 0)]
                let size = CGSize(width: 24, height: 20)
                var calls = 0
                let canvas = Canvas { context, _ in
                    calls += 1
                    let rect = Path(CGRect(x: 4, y: 4, width: 16, height: 12))
                    let hard = FillStyle(antialiased: false)
                    context.fill(rect, with: .color(Color(.sRGBLinear, red: 1, green: 0, blue: 0, opacity: 0.5)), style: hard)
                    context.fill(rect, with: .color(Color(.sRGBLinear, red: 0, green: 1, blue: 0, opacity: 0.5)), style: hard)
                    var paint = context
                    paint.blendMode = input.mode == 0 ? .normal : .multiply
                    paint.opacity = input.opacity
                    if input.clip == 2 {
                        paint.clipToLayer { mask in
                            mask.draw(image, in: CGRect(x: 6, y: 5, width: 12, height: 10), style: hard)
                        }
                    } else {
                        paint.clip(to: Path(ellipseIn: CGRect(x: 6, y: 5, width: 12, height: 10)),
                                   style: FillStyle(antialiased: input.clip == 1))
                    }
                    let arguments: [VUI.Shader.Argument] = input.failure == "cold-vector" || input.failure == "warm-vector" ?
                        [.float2(1, 0.25), .float(0.25)] : [.float(1), .float(0.25)]
                    let shader = VUI.Shader(function: ShaderFunction(library: selectedLibrary,
                        name: input.failure == "missing" ? "missing_queue_function" : "promoted_values"), arguments: arguments)
                    if input.edge == true {
                        paint.fill(Path(CGRect(x: 6.25, y: 5.5, width: 10.5, height: 8.25)), with: .shader(shader))
                    } else {
                        paint.fill(rect, with: .shader(shader), style: hard)
                    }
                    context.fill(rect, with: .color(Color(.sRGBLinear, red: 0, green: 0, blue: 1, opacity: 0.5)), style: hard)
                }.frame(width: size.width, height: size.height)
                let rendererHost = TestViewRendererHost()
                let host = ViewGraph(rootViewType: type(of: canvas), content: canvas,
                    rendererHost: rendererHost, features: [ImageRendererHostViewGraph()])
                host.setSize(size)
                host.instantiateIfNeeded()
                let commands = try XCTUnwrap(queue.makeCommandBuffer())
                let frame = RBRenderFrame(device: renderDevice.rbDevice, commandBuffer: commands)
                let context = try XCTUnwrap(GraphicsContext(sceneResources: rendererHost.sceneResources,
                    environment: .init(), viewport: CGRect(origin: .zero, size: size), contentOffset: .zero,
                    contentScaleFactor: 1, resolution: size, commandBuffer: commands, renderFrame: frame))
                context.clear(with: .clear)
                host.data.withCurrent {
                    host.data.rootSubgraph.update()
                    DisplayList.GraphicsRenderer().render(list: host.rootDisplayList!.value, at: .zero, in: context)
                }
                XCTAssertEqual(calls, 1)
                context.finish()
                XCTAssertFalse(frame.hasInvalidResults)
                try complete(commands)
                let actual = try read(context.backdrop, pitch: 256, queue: queue)
                let expected = references.subdata(in: (input.scene * 1920)..<((input.scene + 1) * 1920))
                var maximum = 0
                for y in 0..<20 {
                    for x in 0..<96 {
                        maximum = max(maximum, abs(Int(actual[y * 256 + x]) - Int(expected[y * 96 + x])))
                    }
                    XCTAssertEqual(actual.subdata(in: (y * 256 + 96)..<((y + 1) * 256)), Data(count: 160))
                }
                XCTAssertEqual(actual.subdata(in: 5120..<actual.count), Data(count: actual.count - 5120))
                XCTAssertLessThanOrEqual(maximum, 2, "scene=\(input.scene)")
                if let folder = ProcessInfo.processInfo.environment["VUI_CUSTOM_BLEND_CLIP_CAPTURE_DIRECTORY"] {
                    let root = URL(fileURLWithPath: folder)
                    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                    try actual.write(to: root.appendingPathComponent("\(input.scene).rgba"))
                    var metadata: [String: Any] = ["scene": input.scene, "mode": input.mode,
                        "opacity": input.opacity, "clip": input.clip, "calls": calls,
                        "maximum": maximum, "width": 24, "height": 20, "pitch": 256]
                    if let failure = input.failure { metadata["failure"] = failure }
                    if input.edge == true { metadata["edge"] = true }
                    try JSONSerialization.data(withJSONObject: metadata, options: [.sortedKeys])
                        .write(to: root.appendingPathComponent("\(input.scene).json"))
                }
                withExtendedLifetime(host) {}
            }
        }
    }

    private struct PathOwnClipCase: Decodable {
        let scene: Int
        let mode: Int
        let opacity: Double
        let clip: Int
        let failure: Int
        let antialiased: Int
    }

    @MainActor
    func testPublicCanvasPathOwnClipKeepsMaskedBlendAndFailureBoundary() async throws {
        try await withGraphicsTestDeviceContext { deviceContext in
            let queue = try XCTUnwrap(deviceContext.renderQueue())
            let renderDevice = RBDevice(device: queue.device)
            let source = try Data(contentsOf: XCTUnwrap(Bundle.module.url(
                forResource: "promoted_values", withExtension: "spv")))
            let library = ShaderLibrary(data: source)
            let failedLibraries = (0..<8).map { _ in ShaderLibrary(data: source) }
            let pixels = (0..<16).flatMap { index -> [UInt8] in
                let alpha = UInt8(64 + index % 4 * 48)
                return [alpha, alpha / 2, alpha / 4, alpha]
            }
            let texture = try XCTUnwrap(VVD.Image(width: 4, height: 4, pixelFormat: .rgba8,
                data: Data(pixels)).makeTexture(commandQueue: queue))
            let image = VUI.Image(decorative: texture, scale: 1, orientation: .up)
            let cases = try JSONDecoder().decode([PathOwnClipCase].self, from: Data(contentsOf:
                XCTUnwrap(Bundle.module.url(forResource: "custom_path_own_clip", withExtension: "json"))))
            let compressed = try Data(contentsOf: XCTUnwrap(Bundle.module.url(
                forResource: "custom_path_own_clip", withExtension: "zst")))
            let stream = OutputStream.toMemory()
            guard case .success = decompress(input: InputStream(data: compressed), output: stream, algorithm: .zstd) else {
                return XCTFail("Invalid complete clipped Custom blend reference")
            }
            let references = try XCTUnwrap(stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data)
            XCTAssertEqual(cases.count, 36)
            XCTAssertEqual(references.count, cases.count * 1920)
            for input in cases {
                let selectedLibrary = input.failure < 0 || input.failure == 1 ? library :
                    failedLibraries[input.antialiased * 4 + input.mode * 2 + (input.failure == 2 ? 1 : 0)]
                let size = CGSize(width: 24, height: 20)
                var calls = 0
                let canvas = Canvas { context, _ in
                    calls += 1
                    let rect = Path(CGRect(x: 4, y: 4, width: 16, height: 12))
                    let hard = FillStyle(antialiased: false)
                    context.fill(rect, with: .color(Color(.sRGBLinear, red: 1, green: 0, blue: 0, opacity: 0.5)), style: hard)
                    context.fill(rect, with: .color(Color(.sRGBLinear, red: 0, green: 1, blue: 0, opacity: 0.5)), style: hard)
                    var paint = context
                    paint.blendMode = input.mode == 0 ? .normal : .multiply
                    paint.opacity = input.opacity
                    if input.clip == 2 {
                        paint.clipToLayer { mask in
                            mask.draw(image, in: CGRect(x: 6, y: 5, width: 12, height: 10), style: hard)
                        }
                    } else {
                        paint.clip(to: Path(ellipseIn: CGRect(x: 6, y: 5, width: 12, height: 10)),
                                   style: FillStyle(antialiased: input.clip == 1))
                    }
                    let arguments: [VUI.Shader.Argument] = input.failure == 0 || input.failure == 1 ?
                        [.float2(1, 0.25), .float(0.25)] : [.float(1), .float(0.25)]
                    let shader = VUI.Shader(function: ShaderFunction(library: selectedLibrary,
                        name: input.failure == 2 ? "missing_queue_function" : "promoted_values"), arguments: arguments)
                    var path = Path()
                    path.move(to: CGPoint(x: 3, y: 4))
                    path.addCurve(to: CGPoint(x: 21, y: 20),
                        control1: CGPoint(x: 22, y: 1), control2: CGPoint(x: 1, y: 23))
                    path.addLine(to: CGPoint(x: 3, y: 21))
                    path.closeSubpath()
                    paint.fill(path, with: .shader(shader),
                               style: FillStyle(antialiased: input.antialiased != 0))
                    context.fill(rect, with: .color(Color(.sRGBLinear, red: 0, green: 0, blue: 1, opacity: 0.5)), style: hard)
                }.frame(width: size.width, height: size.height)
                let rendererHost = TestViewRendererHost()
                let host = ViewGraph(rootViewType: type(of: canvas), content: canvas,
                    rendererHost: rendererHost, features: [ImageRendererHostViewGraph()])
                host.setSize(size)
                host.instantiateIfNeeded()
                let commands = try XCTUnwrap(queue.makeCommandBuffer())
                let frame = RBRenderFrame(device: renderDevice.rbDevice, commandBuffer: commands)
                let context = try XCTUnwrap(GraphicsContext(sceneResources: rendererHost.sceneResources,
                    environment: .init(), viewport: CGRect(origin: .zero, size: size), contentOffset: .zero,
                    contentScaleFactor: 1, resolution: size, commandBuffer: commands, renderFrame: frame))
                context.clear(with: .clear)
                host.data.withCurrent {
                    host.data.rootSubgraph.update()
                    DisplayList.GraphicsRenderer().render(list: host.rootDisplayList!.value, at: .zero, in: context)
                }
                XCTAssertEqual(calls, 1)
                context.finish()
                XCTAssertFalse(frame.hasInvalidResults)
                try complete(commands)
                let actual = try read(context.backdrop, pitch: 256, queue: queue)
                let expected = references.subdata(in: (input.scene * 1920)..<((input.scene + 1) * 1920))
                var maximum = 0
                for y in 0..<20 {
                    for x in 0..<96 {
                        maximum = max(maximum, abs(Int(actual[y * 256 + x]) - Int(expected[y * 96 + x])))
                    }
                    XCTAssertEqual(actual.subdata(in: (y * 256 + 96)..<((y + 1) * 256)), Data(count: 160))
                }
                XCTAssertEqual(actual.subdata(in: 5120..<actual.count), Data(count: actual.count - 5120))
                XCTAssertLessThanOrEqual(maximum, 2, "scene=\(input.scene)")
                if let folder = ProcessInfo.processInfo.environment["VUI_CUSTOM_PATH_OWN_CLIP_CAPTURE_DIRECTORY"] {
                    let root = URL(fileURLWithPath: folder)
                    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                    try actual.write(to: root.appendingPathComponent("\(input.scene).rgba"))
                    let metadata: [String: Any] = ["scene": input.scene, "mode": input.mode,
                        "opacity": input.opacity, "clip": input.clip, "calls": calls,
                        "failure": input.failure, "antialiased": input.antialiased,
                        "maximum": maximum, "width": 24, "height": 20, "pitch": 256]
                    try JSONSerialization.data(withJSONObject: metadata, options: [.sortedKeys])
                        .write(to: root.appendingPathComponent("\(input.scene).json"))
                }
                withExtendedLifetime(host) {}
            }
        }
    }

    private struct InverseClipCase: Decodable {
        let scene: Int
        let mode: Int
        let opacity: Double
        let clip: Int
        let failure: Int
        let antialiased: Int
        let family: Int
    }

    @MainActor
    func testPublicCanvasInverseClipKeepsPrimitivePathAndFailureBoundary() async throws {
        try await withGraphicsTestDeviceContext { deviceContext in
            let queue = try XCTUnwrap(deviceContext.renderQueue())
            let renderDevice = RBDevice(device: queue.device)
            let source = try Data(contentsOf: XCTUnwrap(Bundle.module.url(
                forResource: "promoted_values", withExtension: "spv")))
            let library = ShaderLibrary(data: source)
            let failedLibraries = (0..<12).map { _ in ShaderLibrary(data: source) }
            let pixels = (0..<16).flatMap { index -> [UInt8] in
                let alpha = UInt8(64 + index % 4 * 48)
                return [alpha, alpha / 2, alpha / 4, alpha]
            }
            let texture = try XCTUnwrap(VVD.Image(width: 4, height: 4, pixelFormat: .rgba8,
                data: Data(pixels)).makeTexture(commandQueue: queue))
            let image = VUI.Image(decorative: texture, scale: 1, orientation: .up)
            let cases = try JSONDecoder().decode([InverseClipCase].self, from: Data(contentsOf:
                XCTUnwrap(Bundle.module.url(forResource: "custom_inverse_clip", withExtension: "json"))))
            let compressed = try Data(contentsOf: XCTUnwrap(Bundle.module.url(
                forResource: "custom_inverse_clip", withExtension: "zst")))
            let stream = OutputStream.toMemory()
            guard case .success = decompress(input: InputStream(data: compressed), output: stream, algorithm: .zstd) else {
                return XCTFail("Invalid complete clipped Custom blend reference")
            }
            let references = try XCTUnwrap(stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data)
            XCTAssertEqual(cases.count, 54)
            XCTAssertEqual(references.count, cases.count * 1920)
            for input in cases {
                let selectedLibrary = input.failure < 0 || input.failure == 1 ? library :
                    failedLibraries[input.family * 4 + input.mode * 2 + (input.failure == 2 ? 1 : 0)]
                let size = CGSize(width: 24, height: 20)
                var calls = 0
                let canvas = Canvas { context, _ in
                    calls += 1
                    let rect = Path(CGRect(x: 4, y: 4, width: 16, height: 12))
                    let hard = FillStyle(antialiased: false)
                    context.fill(rect, with: .color(Color(.sRGBLinear, red: 1, green: 0, blue: 0, opacity: 0.5)), style: hard)
                    context.fill(rect, with: .color(Color(.sRGBLinear, red: 0, green: 1, blue: 0, opacity: 0.5)), style: hard)
                    var paint = context
                    paint.blendMode = input.mode == 0 ? .normal : .multiply
                    paint.opacity = input.opacity
                    if input.clip == 2 {
                        paint.clipToLayer(options: .inverse) { mask in
                            mask.draw(image, in: CGRect(x: 6, y: 5, width: 12, height: 10), style: hard)
                        }
                    } else {
                        paint.clip(to: Path(ellipseIn: CGRect(x: 6, y: 5, width: 12, height: 10)),
                                   style: FillStyle(antialiased: input.clip == 1), options: .inverse)
                    }
                    let arguments: [VUI.Shader.Argument] = input.failure == 0 || input.failure == 1 ?
                        [.float2(1, 0.25), .float(0.25)] : [.float(1), .float(0.25)]
                    let shader = VUI.Shader(function: ShaderFunction(library: selectedLibrary,
                        name: input.failure == 2 ? "missing_queue_function" : "promoted_values"), arguments: arguments)
                    var path = Path()
                    path.move(to: CGPoint(x: 3, y: 4))
                    path.addCurve(to: CGPoint(x: 21, y: 20),
                        control1: CGPoint(x: 22, y: 1), control2: CGPoint(x: 1, y: 23))
                    path.addLine(to: CGPoint(x: 3, y: 21))
                    path.closeSubpath()
                    paint.fill(input.family == 0 ? rect : path, with: .shader(shader),
                               style: FillStyle(antialiased: input.antialiased != 0))
                    context.fill(rect, with: .color(Color(.sRGBLinear, red: 0, green: 0, blue: 1, opacity: 0.5)), style: hard)
                }.frame(width: size.width, height: size.height)
                let rendererHost = TestViewRendererHost()
                let host = ViewGraph(rootViewType: type(of: canvas), content: canvas,
                    rendererHost: rendererHost, features: [ImageRendererHostViewGraph()])
                host.setSize(size)
                host.instantiateIfNeeded()
                let commands = try XCTUnwrap(queue.makeCommandBuffer())
                let frame = RBRenderFrame(device: renderDevice.rbDevice, commandBuffer: commands)
                let context = try XCTUnwrap(GraphicsContext(sceneResources: rendererHost.sceneResources,
                    environment: .init(), viewport: CGRect(origin: .zero, size: size), contentOffset: .zero,
                    contentScaleFactor: 1, resolution: size, commandBuffer: commands, renderFrame: frame))
                context.clear(with: .clear)
                host.data.withCurrent {
                    host.data.rootSubgraph.update()
                    DisplayList.GraphicsRenderer().render(list: host.rootDisplayList!.value, at: .zero, in: context)
                }
                XCTAssertEqual(calls, 1)
                context.finish()
                XCTAssertFalse(frame.hasInvalidResults)
                try complete(commands)
                let actual = try read(context.backdrop, pitch: 256, queue: queue)
                let expected = references.subdata(in: (input.scene * 1920)..<((input.scene + 1) * 1920))
                var maximum = 0
                for y in 0..<20 {
                    for x in 0..<96 {
                        maximum = max(maximum, abs(Int(actual[y * 256 + x]) - Int(expected[y * 96 + x])))
                    }
                    XCTAssertEqual(actual.subdata(in: (y * 256 + 96)..<((y + 1) * 256)), Data(count: 160))
                }
                XCTAssertEqual(actual.subdata(in: 5120..<actual.count), Data(count: actual.count - 5120))
                XCTAssertLessThanOrEqual(maximum, 2, "scene=\(input.scene)")
                if let folder = ProcessInfo.processInfo.environment["VUI_CUSTOM_INVERSE_CLIP_CAPTURE_DIRECTORY"] {
                    let root = URL(fileURLWithPath: folder)
                    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                    try actual.write(to: root.appendingPathComponent("\(input.scene).rgba"))
                    let metadata: [String: Any] = ["scene": input.scene, "mode": input.mode,
                        "opacity": input.opacity, "clip": input.clip, "calls": calls,
                        "failure": input.failure, "antialiased": input.antialiased, "family": input.family,
                        "maximum": maximum, "width": 24, "height": 20, "pitch": 256]
                    try JSONSerialization.data(withJSONObject: metadata, options: [.sortedKeys])
                        .write(to: root.appendingPathComponent("\(input.scene).json"))
                }
                withExtendedLifetime(host) {}
            }
        }
    }

    private struct FilteredClipCase: Decodable {
        let scene: Int
        let mode: Int
        let opacity: Double
        let inverse: Int
        let radius: Double
        let failure: Int
        let antialiased: Int
        let family: Int
    }

    @MainActor
    func testPublicCanvasFilteredClipKeepsPreparedMaskAndFailureBoundary() async throws {
        try await withGraphicsTestDeviceContext { deviceContext in
            let queue = try XCTUnwrap(deviceContext.renderQueue())
            let renderDevice = RBDevice(device: queue.device)
            let source = try Data(contentsOf: XCTUnwrap(Bundle.module.url(
                forResource: "promoted_values", withExtension: "spv")))
            let library = ShaderLibrary(data: source)
            let failedLibraries = (0..<24).map { _ in ShaderLibrary(data: source) }
            let pixels = (0..<16).flatMap { index -> [UInt8] in
                let alpha = UInt8(64 + index % 4 * 48)
                return [alpha, alpha / 2, alpha / 4, alpha]
            }
            let texture = try XCTUnwrap(VVD.Image(width: 4, height: 4, pixelFormat: .rgba8,
                data: Data(pixels)).makeTexture(commandQueue: queue))
            let image = VUI.Image(decorative: texture, scale: 1, orientation: .up)
            let cases = try JSONDecoder().decode([FilteredClipCase].self, from: Data(contentsOf:
                XCTUnwrap(Bundle.module.url(forResource: "custom_filtered_clip", withExtension: "json"))))
            let compressed = try Data(contentsOf: XCTUnwrap(Bundle.module.url(
                forResource: "custom_filtered_clip", withExtension: "zst")))
            let stream = OutputStream.toMemory()
            guard case .success = decompress(input: InputStream(data: compressed), output: stream, algorithm: .zstd) else {
                return XCTFail("Invalid complete clipped Custom blend reference")
            }
            let references = try XCTUnwrap(stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data)
            XCTAssertEqual(cases.count, 60)
            XCTAssertEqual(references.count, cases.count * 1920)
            for input in cases {
                let selectedLibrary = input.failure < 0 || input.failure == 1 ? library :
                    failedLibraries[input.scene / 5 * 2 + (input.failure == 2 ? 1 : 0)]
                let size = CGSize(width: 24, height: 20)
                var calls = 0
                let canvas = Canvas { context, _ in
                    calls += 1
                    let rect = Path(CGRect(x: 4, y: 4, width: 16, height: 12))
                    let hard = FillStyle(antialiased: false)
                    context.fill(rect, with: .color(Color(.sRGBLinear, red: 1, green: 0, blue: 0, opacity: 0.5)), style: hard)
                    context.fill(rect, with: .color(Color(.sRGBLinear, red: 0, green: 1, blue: 0, opacity: 0.5)), style: hard)
                    var paint = context
                    paint.blendMode = input.mode == 0 ? .normal : .multiply
                    paint.opacity = input.opacity
                    paint.clipToLayer(options: input.inverse != 0 ? .inverse : []) { mask in
                        mask.addFilter(.blur(radius: input.radius))
                        mask.draw(image, in: CGRect(x: 6, y: 5, width: 12, height: 10), style: hard)
                    }
                    let arguments: [VUI.Shader.Argument] = input.failure == 0 || input.failure == 1 ?
                        [.float2(1, 0.25), .float(0.25)] : [.float(1), .float(0.25)]
                    let shader = VUI.Shader(function: ShaderFunction(library: selectedLibrary,
                        name: input.failure == 2 ? "missing_queue_function" : "promoted_values"), arguments: arguments)
                    var path = Path()
                    path.move(to: CGPoint(x: 3, y: 4))
                    path.addCurve(to: CGPoint(x: 21, y: 20),
                        control1: CGPoint(x: 22, y: 1), control2: CGPoint(x: 1, y: 23))
                    path.addLine(to: CGPoint(x: 3, y: 21))
                    path.closeSubpath()
                    paint.fill(input.family == 0 ? rect : path, with: .shader(shader),
                               style: FillStyle(antialiased: input.antialiased != 0))
                    context.fill(rect, with: .color(Color(.sRGBLinear, red: 0, green: 0, blue: 1, opacity: 0.5)), style: hard)
                }.frame(width: size.width, height: size.height)
                let rendererHost = TestViewRendererHost()
                let host = ViewGraph(rootViewType: type(of: canvas), content: canvas,
                    rendererHost: rendererHost, features: [ImageRendererHostViewGraph()])
                host.setSize(size)
                host.instantiateIfNeeded()
                let commands = try XCTUnwrap(queue.makeCommandBuffer())
                let frame = RBRenderFrame(device: renderDevice.rbDevice, commandBuffer: commands)
                let context = try XCTUnwrap(GraphicsContext(sceneResources: rendererHost.sceneResources,
                    environment: .init(), viewport: CGRect(origin: .zero, size: size), contentOffset: .zero,
                    contentScaleFactor: 1, resolution: size, commandBuffer: commands, renderFrame: frame))
                context.clear(with: .clear)
                host.data.withCurrent {
                    host.data.rootSubgraph.update()
                    DisplayList.GraphicsRenderer().render(list: host.rootDisplayList!.value, at: .zero, in: context)
                }
                XCTAssertEqual(calls, 1)
                context.finish()
                XCTAssertFalse(frame.hasInvalidResults)
                try complete(commands)
                let actual = try read(context.backdrop, pitch: 256, queue: queue)
                let expected = references.subdata(in: (input.scene * 1920)..<((input.scene + 1) * 1920))
                var maximum = 0
                for y in 0..<20 {
                    for x in 0..<96 {
                        maximum = max(maximum, abs(Int(actual[y * 256 + x]) - Int(expected[y * 96 + x])))
                    }
                    XCTAssertEqual(actual.subdata(in: (y * 256 + 96)..<((y + 1) * 256)), Data(count: 160))
                }
                XCTAssertEqual(actual.subdata(in: 5120..<actual.count), Data(count: actual.count - 5120))
                XCTAssertLessThanOrEqual(maximum, 2, "scene=\(input.scene)")
                if let folder = ProcessInfo.processInfo.environment["VUI_CUSTOM_FILTERED_CLIP_CAPTURE_DIRECTORY"] {
                    let root = URL(fileURLWithPath: folder)
                    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                    try actual.write(to: root.appendingPathComponent("\(input.scene).rgba"))
                    let metadata: [String: Any] = ["scene": input.scene, "mode": input.mode,
                        "opacity": input.opacity, "inverse": input.inverse, "radius": input.radius, "calls": calls,
                        "failure": input.failure, "antialiased": input.antialiased, "family": input.family,
                        "maximum": maximum, "width": 24, "height": 20, "pitch": 256]
                    try JSONSerialization.data(withJSONObject: metadata, options: [.sortedKeys])
                        .write(to: root.appendingPathComponent("\(input.scene).json"))
                }
                withExtendedLifetime(host) {}
            }
        }
    }

    private func recordCustomStrips(_ context: GraphicsContext, input: QueueFailure,
                                    url: URL, witness: SourceWitness) {
        let library = ShaderLibrary(url: url)
        witness.wrapper = library.rbLibrary
        witness.source = library.rbLibrary.library
        for column in 0..<input.count {
            // Use exact UNORM8 codes so the full-buffer guard measures writes
            // and queue order independently of rounding at channel midpoints.
            let shader = Shader(function: ShaderFunction(library: library,
                name: column == input.missing ? "missing_queue_function" : "queue_stripe"),
                arguments: [.float(Float(column & 1)), .float(64.0 / 255.0)])
            context.fill(Path(CGRect(x: column + 4, y: 4, width: 1, height: 12)),
                with: .shader(shader), style: .init(antialiased: false))
        }
    }

    private func complete(_ commands: CommandBuffer) throws {
        let done = DispatchSemaphore(value: 0)
        let failure = Mutex<CommandBufferError?>(nil)
        commands.addCompletedHandler { _, error in
            failure.withLock { $0 = error }
            done.signal()
        }
        try commands.commit()
        XCTAssertEqual(done.wait(timeout: .now() + 15), .success)
        XCTAssertNil(failure.withLock { $0 })
    }

    private func read(_ texture: Texture, pitch: Int, queue: CommandQueue) throws -> Data {
        let output = try XCTUnwrap(queue.device.makeBuffer(length: pitch * texture.height + 4096,
            storageMode: .shared, cpuCacheMode: .defaultCache))
        let pointer = try XCTUnwrap(output.contents())
        pointer.initializeMemory(as: UInt8.self, repeating: 0, count: output.length)
        output.flush()
        let commands = try XCTUnwrap(queue.makeCommandBuffer())
        let copy = try XCTUnwrap(commands.makeCopyCommandEncoder())
        copy.copy(from: texture, sourceOffset: .init(layer: 0, level: 0, x: 0, y: 0, z: 0),
            to: output, destinationOffset: .init(offset: 0, imageWidth: pitch / texture.pixelFormat.bytesPerPixel, imageHeight: texture.height),
            size: .init(width: texture.width, height: texture.height, depth: 1))
        copy.endEncoding()
        try complete(commands)
        return Data(bytes: pointer, count: output.length)
    }

    private struct Capture: Decodable {
        struct Operation: Decodable {
            let bounds: [Int]
            let state: [UInt32]
            let scissor: [UInt32]?
            let key: UInt32
            let buffers: [UInt32]
            let textures: [[UInt32]]
            let read: UInt8
            let write: UInt8
            let flags: UInt8
            let stencil: UInt8
            let reference: UInt8
        }
        let scene: Int
        let operations: [Operation]
        let expected: [Int]
        let failed: Int?
        let executed: [Int]
    }

    @MainActor
    func testSchedulingAndFailureUseCompleteCommandOperands() async throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "custom_path_failure_queues", withExtension: "json"))
        let captures = try JSONDecoder().decode([Capture].self, from: Data(contentsOf: url))
        let context = try await makeScopedGraphicsDevice()
        let owner = RBDevice(device: context.device)
        // These synthetic commands never request a pipeline. Join the
        // device's asynchronous preload before the service scope can end.
        let device = owner.rbDevice
        XCTAssertNotNil(device.withQueueContext { device.defaultLibrary })
        for capture in captures {
            let queue = RBRenderQueue()
            var reached: [Int] = []
            for (index, operation) in capture.operations.enumerated() {
                let b = operation.bounds
                queue.operations.append(.init(
                    bounds: CGRect(x: b[0], y: b[1], width: b[2] - b[0], height: b[3] - b[1]),
                    state: SIMD2(operation.state[0], operation.state[1]),
                    scissor: operation.scissor.map { SIMD4($0[0], $0[1], $0[2], $0[3]) },
                    indexBufferID: operation.key, bufferIDs: operation.buffers,
                    read: operation.read, write: operation.write, flags: operation.flags,
                    stencil: try XCTUnwrap(RBStencilState(rawValue: operation.stencil)),
                    stencilReference: operation.reference,
                    textures: operation.textures.map { .init(identifier: $0[0], state: UInt8($0[1])) },
                    encode: { _ in
                        if index == capture.failed { throw RBRenderQueue.EncodingFailure.unavailablePipeline }
                        reached.append(index)
                    }))
            }
            XCTAssertEqual(queue.scheduled(), capture.expected, "scene \(capture.scene)")
            queue.encode(.init(device: owner.rbDevice))
            XCTAssertEqual(reached, capture.executed, "scene \(capture.scene)")
            XCTAssertTrue(queue.operations.isEmpty)
            queue.encode(.init(device: owner.rbDevice))
            XCTAssertEqual(reached, capture.executed)
        }
        withExtendedLifetime(owner) {}
    }
}
