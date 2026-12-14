import Foundation
import VVD
import XCTest
@testable import VUI

final class RBCustomEffectTests: XCTestCase {
    private final class RetirementCompletion {
        let done: DispatchSemaphore
        init(_ done: DispatchSemaphore) { self.done = done }
        deinit { done.signal() }
    }
    private var retainedResources: RenderDeviceResources?
    override func tearDownWithError() throws { retainedResources = nil }
    private let viewport = CGRect(x: 0, y: 0, width: 24, height: 24)

    private func draw(_ scene: Int, in context: inout GraphicsContext) throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource:
            scene < 8 ? "custom_effect_distortion" : "custom_effect_layer", withExtension: "spv"))
        let shader = Shader(function: ShaderFunction(library: ShaderLibrary(url: url), name: "custom_effect_task"),
                            arguments: [.float2(0.75, -0.5), .float(0.625)])
        context.clipToLayer(opacity: 0.61, options: scene & 2 != 0 ? .inverse : []) { child in
            child.opacity = 0.73
            child.translateBy(x: 1.25, y: -0.75)
            if scene & 4 != 0 {
                child.clip(to: Path(ellipseIn: CGRect(x: 4, y: 3, width: 10, height: 10)))
            }
            let border = CGSize(width: 1.5, height: 2.25)
            child.addFilter(scene < 8 ? .distortionShader(shader, maxSampleOffset: border) :
                .layerShader(shader, maxSampleOffset: border))
            child.fill(Path(CGRect(x: 3.25, y: 4.5, width: 10.5, height: 8.25)),
                       with: .color(.red), style: .init(antialiased: false))
        }
        context.fill(Path(CGRect(x: 1, y: 2, width: 20, height: 18)), with: .color(.red))
        context.fill(Path(CGRect(x: 4, y: 5, width: 15, height: 12)), with: .color(.blue))
    }

    private func discardCommands(_ layer: RBDisplayList.Layer) {
        for item in layer.items {
            item.recording = nil
            if let child = (item as? RBDisplayList.LayerItem)?.layer { discardCommands(child) }
            var clip = item.clip
            while let current = clip {
                if let child = (current.clip as? RBDisplayList.LayerClip)?.contents.rootLayer {
                    discardCommands(child)
                }
                clip = current.next
            }
        }
    }

    func testPreparedCustomOwnersSurviveSourceAndReceiverRetirement() throws {
        let basis = VUI.CGAffineTransform(a: 0.875, b: 0.125, c: -0.125, d: 1, tx: 2.5, ty: -1.25)
        for distortion in [false, true] {
            for inverse in [false, true] {
                var receiver: RBDisplayList.Builder? = RBDisplayList.Builder()
                receiver!.setProfile(.init(rawValue: 1))
                let receiverDone = DispatchSemaphore(value: 0)
                let sourceDone = DispatchSemaphore(value: 0)
                receiver!.heap.ownObject(RetirementCompletion(receiverDone))
                weak var closure: RBCustomShader.Closure?
                weak var sourceHeap: RBHeap.Storage?
                @inline(never) func prepare() throws -> RBDisplayList.LayerClip {
                    let list = RBDisplayList(viewport: viewport)
                    sourceHeap = list.builder.heap
                    list.builder.heap.ownObject(RetirementCompletion(sourceDone))
                    var context = GraphicsContext(recording: list, environment: .init(),
                        inputs: .init(sceneResources: SceneResources(), viewport: viewport,
                                      contentScaleFactor: 1, resourceCommandQueue: nil))
                    let shader = Shader(function: ShaderFunction(library: ShaderLibrary(data: Data([0])), name: "owner"),
                                        arguments: [.float(0.375), .float2(0.25, 0.5)])
                    context.clipToLayer(opacity: 0.61, options: inverse ? .inverse : []) { child in
                        child.opacity = 0.73
                        child.translateBy(x: 1.25, y: -0.75)
                        let border = CGSize(width: -1.5, height: 2.25)
                        child.addFilter(distortion ? .distortionShader(shader, maxSampleOffset: border) :
                            .layerShader(shader, maxSampleOffset: border))
                        child.fill(Path(CGRect(x: 3.25, y: 4.5, width: 10.5, height: 8.25)),
                                   with: .color(.red), style: .init(antialiased: false))
                    }
                    let source = try XCTUnwrap(context.storage.state.pointee.clip)
                    let sourceLayer = try XCTUnwrap((source.clip as? RBDisplayList.LayerClip)?.contents.rootLayer)
                    closure = try XCTUnwrap(sourceLayer.singleItem?.style as? RBDisplayList.CustomEffectStyle).closure
                    let transform = RBDisplayList.CachedTransform(builder: receiver!, transform: basis)
                    return try XCTUnwrap(transform.transformClip(source)?.clip as? RBDisplayList.LayerClip)
                }
                let first = try prepare()
                XCTAssertEqual(sourceDone.wait(timeout: .now() + 5), .success)
                XCTAssertNil(sourceHeap)
                let firstEffect = try XCTUnwrap(first.effect.layerEffect as? RBDisplayList.GenericEffect<RBCustomEffect>)
                XCTAssertFalse(firstEffect.copyBeforeMutation)
                XCTAssertTrue(firstEffect.value.closure === closure)
                XCTAssertEqual(firstEffect.value.border, SIMD2(1.59375, 2.4375))
                XCTAssertEqual(firstEffect.value.transform,
                    VUI.CGAffineTransform(translationX: 1.25, y: -0.75).concatenating(basis))
                XCTAssertEqual(first.opacity, Float(0.61) * Float(Float16(0.73)))
                XCTAssertEqual(first.contents.rootLayer?.flags, distortion ? 0x82 : 0x80)
                XCTAssertEqual(first.contents.rootLayer?.singleItem?.alpha, 1)
                let originalPrimary = try XCTUnwrap(first.contents.rootLayer)
                var secondReceiver: RBDisplayList.Builder? = RBDisplayList.Builder()
                secondReceiver!.setProfile(.init(rawValue: 1))
                let secondDone = DispatchSemaphore(value: 0)
                secondReceiver!.heap.ownObject(RetirementCompletion(secondDone))
                let second: RBDisplayList.LayerClip = try {
                    let transform = RBDisplayList.CachedTransform(builder: secondReceiver!, transform: basis)
                    return try XCTUnwrap(transform.transformClip(.init(clip: first, next: nil))?.clip as? RBDisplayList.LayerClip)
                }()
                let secondEffect = try XCTUnwrap(second.effect.layerEffect as? RBDisplayList.GenericEffect<RBCustomEffect>)
                XCTAssertFalse(secondEffect === firstEffect)
                XCTAssertFalse(secondEffect.copyBeforeMutation)
                XCTAssertTrue(secondEffect.value.closure === firstEffect.value.closure)
                XCTAssertEqual(secondEffect.value.border, SIMD2(1.69921875, 2.63671875))
                XCTAssertFalse(second.contents.rootLayer === originalPrimary)
                secondReceiver = nil
                XCTAssertEqual(secondDone.wait(timeout: .now() + 5), .success)
                XCTAssertFalse(originalPrimary.isEmpty)
                XCTAssertNotNil(closure)
                receiver = nil
                XCTAssertEqual(receiverDone.wait(timeout: .now() + 5), .success)
                XCTAssertTrue(originalPrimary.isEmpty)
                XCTAssertNil(closure, "Held Clip and Effect wrappers must not extend arena resources")
                withExtendedLifetime((first, firstEffect, second, secondEffect)) {}
            }
        }
    }

    func testUnconnectedCustomInputsKeepTheirCommandConsumer() throws {
        for scenario in 0..<3 {
            let list = RBDisplayList(viewport: viewport)
            var context = GraphicsContext(recording: list, environment: .init(),
                inputs: .init(sceneResources: SceneResources(), viewport: viewport,
                              contentScaleFactor: 1, resourceCommandQueue: nil))
            var shader = Shader(function: ShaderFunction(library: ShaderLibrary(data: Data([0])), name: "scope"), arguments: [])
            shader.dithersColor = scenario == 1
            context.addFilter(.layerShader(shader, maxSampleOffset: CGSize(width: 1, height: 2)),
                              options: scenario == 0 ? .linearColor : [])
            if scenario == 2 {
                context.drawLayer { child in
                    child.fill(Path(CGRect(x: 3, y: 4, width: 10, height: 8)), with: .color(.red))
                }
            } else {
                context.fill(Path(CGRect(x: 3, y: 4, width: 10, height: 8)), with: .color(.red))
            }
            let source = try XCTUnwrap(list.builder.contents?.rootLayer)
            for profile: UInt8 in [1, 2] {
                let receiver = RBDisplayList.Builder()
                receiver.setProfile(.init(rawValue: profile))
                let copied = source.copy(using: receiver)
                let item = try XCTUnwrap(copied.singleItem)
                XCTAssertNotNil(item.style as? RBDisplayList.CustomEffectStyle)
                XCTAssertTrue((item as? RBDisplayList.LayerItem)?.effect.isEmpty ?? true)
                withExtendedLifetime((receiver, copied)) {}
            }
            withExtendedLifetime((list, context)) {}
        }
    }

    @MainActor
    func testCustomEffectMaskAndReplay() async throws {
        try await withCustomDevice(checkCustomEffectMaskAndReplay)
    }

    private func checkCustomEffectMaskAndReplay(_ device: GraphicsDeviceContext) throws {
        func reference(_ name: String, count: Int) throws -> Data {
            let url = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: "zst"))
            let stream = OutputStream.toMemory()
            guard case .success = decompress(input: try XCTUnwrap(InputStream(url: url)),
                                              output: stream, algorithm: .zstd) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            let data = try XCTUnwrap(stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data)
            guard data.count == count * 2304 else { throw CocoaError(.fileReadCorruptFile) }
            return data
        }
        let shared = try reference("custom_effect_task", count: 24)
        // Immediate execution prepares one mask per outer paint. Its
        // reference composites the independently rendered red and blue.
        let separate = try reference("custom_effect_separate_masks", count: 8)
        for scene in stride(from: 0, to: 16, by: 2) {
            var outputs: [[UInt8]] = []
            for transport in 0..<3 {
                let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
                var context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                    viewport: viewport, contentOffset: .zero, contentScaleFactor: 1,
                    resolution: viewport.size, commandBuffer: commands))
                retainedResources = context.deviceResources
                context.clear(with: .clear)
                if transport == 0 {
                    try draw(scene, in: &context)
                } else {
                    var recorder = context.recordingContext(size: viewport.size)
                    try draw(scene, in: &recorder)
                    let contents = recorder.recording!.moveContents()
                    let root = try XCTUnwrap(contents.rootLayer)
                    if transport == 2 {
                        discardCommands(root)
                        XCTAssertEqual(context.drawPreparedRoot(root, recordsContentBounds: false), .rendered, "typed scene \(scene)")
                    } else { contents.draw(in: context) }
                    withExtendedLifetime(contents) {}
                }
                context.finish()
                let done = expectation(description: "Custom effect GPU completion")
                commands.addCompletedHandler { _ in done.fulfill() }
                XCTAssertNoThrow(try commands.commit())
                wait(for: [done], timeout: 15)
                let pixels = try readGraphicsRGBA8(context.backdrop, device: device, clampsRGBToAlpha: false)
                let bank = transport == 0 ? separate : shared
                let nativeScene = transport == 0 ? scene / 2 : scene + 1
                let expected = bank[nativeScene * 2304..<(nativeScene + 1) * 2304]
                let maximum = zip(pixels, expected).map { abs(Int($0) - Int($1)) }.max() ?? 0
                XCTAssertLessThanOrEqual(maximum, 2, "scene \(scene), transport \(transport)")
                let joint = shared[scene * 2304..<(scene + 1) * 2304]
                let jointMaximum = zip(pixels, joint).map { abs(Int($0) - Int($1)) }.max() ?? 0
                print("CUSTOM_EFFECT scene=\(scene) transport=\(transport) max=\(jointMaximum) scopeMax=\(maximum)")
                outputs.append(pixels)
                if let folder = ProcessInfo.processInfo.environment["VUI_CUSTOM_EFFECT_CAPTURE_DIRECTORY"] {
                    let directory = URL(fileURLWithPath: folder)
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    try Data(pixels).write(to: directory.appendingPathComponent("\(scene)-\(transport).rgba"))
                }
            }
            XCTAssertEqual(outputs[1], outputs[2], "recorded transport scene \(scene)")
            // For an inverse elliptical clip the blue-only mask has a
            // different domain when the immediate receiver prepares it.
            if scene & 6 != 6 {
                XCTAssertEqual(outputs[0], outputs[1], "immediate transport scene \(scene)")
            }
        }
    }

    @MainActor
    func testSurfaceCallbacksKeepTheCompleteCustomMaskDomain() async throws {
        try await withCustomDevice(checkSurfaceCallbacksKeepTheCompleteCustomMaskDomain)
    }

    private func checkSurfaceCallbacksKeepTheCompleteCustomMaskDomain(_ device: GraphicsDeviceContext) throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "custom_effect_task", withExtension: "zst"))
        let stream = OutputStream.toMemory()
        guard case .success = decompress(input: InputStream(url: url)!, output: stream, algorithm: .zstd) else {
            return XCTFail("Invalid reference")
        }
        let reference = try XCTUnwrap(stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data)
        XCTAssertEqual(reference.count, 24 * 2304)
        for scene in stride(from: 0, to: 16, by: 2) {
            let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
            let receiver = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                viewport: viewport, contentOffset: .zero, contentScaleFactor: 1,
                resolution: viewport.size, commandBuffer: commands))
            retainedResources = receiver.deviceResources
            receiver.clear(with: .clear)
            var callbackError: Error?
            let surface = RenderBackend.Surface(inputs: receiver.storage.inputs, environment: .init()) { context in
                XCTAssertNil(context.storage.backend)
                var context = context
                do { try self.draw(scene, in: &context) }
                catch { callbackError = error }
            }
            if let callbackError { throw callbackError }
            surface.draw(in: receiver)
            receiver.finish()
            let done = expectation(description: "Custom surface GPU completion")
            commands.addCompletedHandler { _ in done.fulfill() }
            XCTAssertNoThrow(try commands.commit())
            wait(for: [done], timeout: 15)
            let pixels = try readGraphicsRGBA8(receiver.backdrop, device: device, clampsRGBToAlpha: false)
            let expected = reference[scene * 2304..<(scene + 1) * 2304]
            let maximum = zip(pixels, expected).map { abs(Int($0) - Int($1)) }.max() ?? 0
            XCTAssertEqual(pixels.count, expected.count)
            XCTAssertLessThanOrEqual(maximum, 2, "surface scene \(scene)")
            if let folder = ProcessInfo.processInfo.environment["VUI_CUSTOM_SURFACE_CAPTURE_DIRECTORY"] {
                let directory = URL(fileURLWithPath: folder)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try Data(pixels).write(to: directory.appendingPathComponent("\(scene).rgba"))
            }
            withExtendedLifetime(surface) {}
        }
    }

    @MainActor
    private func withCustomDevice(_ check: (GraphicsDeviceContext) throws -> Void) async throws {
        try await withGraphicsTestDeviceContext { device in
            defer { retainedResources = nil }
            try check(device)
        }
    }

    @MainActor
    func testFramedLayerCallbacksKeepTheCompleteCustomMaskDomain() async throws {
        try await withCustomDevice(checkFramedLayerCallbacks)
    }

    private func checkFramedLayerCallbacks(_ device: GraphicsDeviceContext) throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "custom_effect_task", withExtension: "zst"))
        let stream = OutputStream.toMemory()
        guard case .success = decompress(input: InputStream(url: url)!, output: stream, algorithm: .zstd) else {
            return XCTFail("Invalid reference")
        }
        let reference = try XCTUnwrap(stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data)
        for scene in stride(from: 0, to: 16, by: 2) {
            var outputs: [[UInt8]] = []
            for recorded in [false, true] {
                let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
                let receiver = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                    viewport: viewport, contentOffset: .zero, contentScaleFactor: 1,
                    resolution: viewport.size, commandBuffer: commands))
                retainedResources = receiver.deviceResources
                receiver.clear(with: .clear)
                let context = recorded ? receiver.recordingContext(size: viewport.size) : receiver
                weak var callbackStorage: GraphicsContext.Storage?
                try context.drawLayer(in: viewport) { child, size in
                    callbackStorage = child.storage
                    XCTAssertEqual(size, self.viewport.size)
                    XCTAssertNil(child.storage.backend)
                    XCTAssertNotNil(child.recording)
                    try self.draw(scene, in: &child)
                    XCTAssertEqual(child.recording?.items.count, 2)
                }
                XCTAssertNil(callbackStorage)
                if recorded { context.recording!.moveContents().draw(in: receiver) }
                let texture = receiver.backdrop
                let done = expectation(description: "Framed Custom effect completion")
                commands.addCompletedHandler { _ in done.fulfill() }
                XCTAssertNoThrow(try commands.commit())
                wait(for: [done], timeout: 15)
                let pixels = try readGraphicsRGBA8(texture, device: device, clampsRGBToAlpha: false)
                let expected = reference[scene * 2304..<(scene + 1) * 2304]
                let maximum = zip(pixels, expected).map { abs(Int($0) - Int($1)) }.max() ?? 0
                XCTAssertLessThanOrEqual(maximum, 2, "framed scene \(scene), recorded \(recorded)")
                print("CUSTOM_FRAMED scene=\(scene) recorded=\(recorded) max=\(maximum)")
                outputs.append(pixels)
                if let folder = ProcessInfo.processInfo.environment["VUI_CUSTOM_EFFECT_CAPTURE_DIRECTORY"] {
                    let directory = URL(fileURLWithPath: folder)
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    try Data(pixels).write(to: directory.appendingPathComponent("framed-\(scene)-\(recorded).rgba"))
                }
            }
            XCTAssertTrue(outputs[0] == outputs[1], "framed transport scene \(scene)")
        }
    }

    @MainActor
    func testMixedBlendSiblingsKeepTheCompleteCustomMaskDomain() async throws {
        try await withCustomDevice { device in
            try checkMixedBlendRoot(.plusLighter, reference: "custom_effect_mixed_root", prefix: "mixed", device: device)
        }
    }

    @MainActor
    func testMultiplySiblingsKeepTheCompleteCustomMaskDomain() async throws {
        try await withCustomDevice { device in
            try checkMixedBlendRoot(.multiply, reference: "custom_effect_multiply_root", prefix: "multiply", device: device)
        }
    }

    @MainActor
    func testAllBlendSiblingsKeepCompleteCustomMaskDomains() async throws {
        try await withCustomDevice(checkAllBlendSiblings)
    }

    private func checkAllBlendSiblings(_ originalDevice: GraphicsDeviceContext) throws {
        let device: GraphicsDeviceContext
        if ProcessInfo.processInfo.environment["VUI_CUSTOM_BLEND_DISABLE_FLOAT16"] == "1" {
            device = GraphicsDeviceContext(device: GraphicsDeviceFeatureMask(originalDevice.device,
                features: originalDevice.device.features.subtracting([.float16Arithmetic, .float16InputOutput])))
        } else {
            device = originalDevice
        }
        let blends: [GraphicsContext.BlendMode] = [
            .normal, .multiply, .screen, .overlay, .darken, .lighten,
            .colorDodge, .colorBurn, .softLight, .hardLight, .difference, .exclusion,
            .hue, .saturation, .color, .luminosity, .clear, .copy,
            .sourceIn, .sourceOut, .sourceAtop, .destinationOver, .destinationIn,
            .destinationOut, .destinationAtop, .xor, .plusDarker, .plusLighter
        ]
        let url = try XCTUnwrap(Bundle.module.url(forResource: "custom_effect_blends_root", withExtension: "zst"))
        let stream = OutputStream.toMemory()
        guard case .success = decompress(input: InputStream(url: url)!, output: stream, algorithm: .zstd) else {
            return XCTFail("Invalid blend-root reference")
        }
        let reference = try XCTUnwrap(stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data)
        XCTAssertEqual(reference.count, 912 * 2304)
        for group in 1...56 {
            let blend = blends[(group - 1) / 2]
            let overlap = group % 2 == 0
            for scene in stride(from: 0, to: 16, by: 2) {
                var outputs: [[UInt8]] = []
                for framed in [false, true] {
                    let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
                    let receiver = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                        viewport: viewport, contentOffset: .zero, contentScaleFactor: 1,
                        resolution: viewport.size, commandBuffer: commands))
                    retainedResources = receiver.deviceResources
                    receiver.clear(with: .clear)
                    func drawRoot(_ child: inout GraphicsContext) throws {
                        var sibling = child
                        try self.draw(scene, in: &child)
                        sibling.blendMode = blend
                        sibling.opacity = overlap ? 0.6 : 1
                        let rect = overlap ? CGRect(x: 4.25, y: 5.5, width: 14.5, height: 10.25) :
                            CGRect(x: 22, y: 22, width: 1, height: 1)
                        sibling.fill(Path(rect), with: .color(.green), style: .init(antialiased: overlap))
                        let items = try XCTUnwrap(child.recording?.items)
                        XCTAssertEqual(items.count, 3)
                        XCTAssertTrue(items[0].clip === items[1].clip)
                        XCTAssertNotNil(items[0].clip)
                        XCTAssertNil(items[2].clip)
                    }
                    if framed {
                        try receiver.drawLayer(in: viewport) { child, _ in try drawRoot(&child) }
                    } else {
                        var recorder = receiver.recordingContext(size: viewport.size)
                        try drawRoot(&recorder)
                        recorder.recording!.moveContents().draw(in: receiver)
                    }
                    receiver.finish()
                    let done = expectation(description: "Blend root completion")
                    commands.addCompletedHandler { _ in done.fulfill() }
                    XCTAssertNoThrow(try commands.commit())
                    wait(for: [done], timeout: 15)
                    let pixels = try readGraphicsRGBA8(receiver.backdrop, device: device, clampsRGBToAlpha: false)
                    let index = group * 16 + scene
                    let expected = reference[index * 2304..<(index + 1) * 2304]
                    let maximum = zip(pixels, expected).map { abs(Int($0) - Int($1)) }.max() ?? 0
                    XCTAssertLessThanOrEqual(maximum, 2, "blend group \(group), scene \(scene), framed \(framed)")
                    print("CUSTOM_BLEND group=\(group) scene=\(scene) framed=\(framed) max=\(maximum)")
                    outputs.append(pixels)
                    if let folder = ProcessInfo.processInfo.environment["VUI_CUSTOM_EFFECT_CAPTURE_DIRECTORY"] {
                        let directory = URL(fileURLWithPath: folder)
                        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                        try Data(pixels).write(to: directory.appendingPathComponent("all-\(group)-\(scene)-\(framed).rgba"))
                    }
                }
                XCTAssertTrue(outputs[0] == outputs[1], "blend framed pairing group \(group), scene \(scene)")
            }
        }
    }

    @MainActor
    func testMaskedBlendSiblingsKeepCompleteCustomMaskDomains() async throws {
        try await withCustomDevice(checkMaskedBlendSiblings)
    }

    private func checkMaskedBlendSiblings(_ originalDevice: GraphicsDeviceContext) throws {
        let device: GraphicsDeviceContext
        if ProcessInfo.processInfo.environment["VUI_CUSTOM_BLEND_DISABLE_FLOAT16"] == "1" {
            device = GraphicsDeviceContext(device: GraphicsDeviceFeatureMask(originalDevice.device,
                features: originalDevice.device.features.subtracting([.float16Arithmetic, .float16InputOutput])))
        } else {
            device = originalDevice
        }
        let blends: [GraphicsContext.BlendMode] = [
            .normal, .multiply, .screen, .overlay, .darken, .lighten,
            .colorDodge, .colorBurn, .softLight, .hardLight, .difference, .exclusion,
            .hue, .saturation, .color, .luminosity, .clear, .copy,
            .sourceIn, .sourceOut, .sourceAtop, .destinationOver, .destinationIn,
            .destinationOut, .destinationAtop, .xor, .plusDarker, .plusLighter
        ]
        let url = try XCTUnwrap(Bundle.module.url(forResource: "custom_effect_masked_blends", withExtension: "zst"))
        let stream = OutputStream.toMemory()
        guard case .success = decompress(input: InputStream(url: url)!, output: stream, algorithm: .zstd) else {
            return XCTFail("Invalid blend-root reference")
        }
        let reference = try XCTUnwrap(stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data)
        XCTAssertEqual(reference.count, 928 * 2304)
        for group in 0..<58 {
            for scene in stride(from: 0, to: 16, by: 2) {
                var outputs: [[UInt8]] = []
                for framed in [false, true] {
                    let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
                    let receiver = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                        viewport: viewport, contentOffset: .zero, contentScaleFactor: 1,
                        resolution: viewport.size, commandBuffer: commands))
                    retainedResources = receiver.deviceResources
                    receiver.clear(with: .clear)
                    func drawRoot(_ child: inout GraphicsContext) throws {
                        child.opacity = group % 2 == 0 ? 1 : 0.375
                        try self.draw(scene, in: &child)
                        if group >= 2 {
                            var sibling = child
                            sibling.blendMode = blends[(group - 2) / 2]
                            sibling.opacity = 0.6
                            sibling.fill(Path(CGRect(x: 4.25, y: 5.5, width: 14.5, height: 10.25)),
                                         with: .color(.green))
                        }
                        let items = try XCTUnwrap(child.recording?.items)
                        XCTAssertEqual(items.count, group < 2 ? 2 : 3)
                        XCTAssertTrue(items[0].clip === items[1].clip)
                        XCTAssertNotNil(items[0].clip)
                        if group >= 2 { XCTAssertTrue(items[1].clip === items[2].clip) }
                    }
                    if framed {
                        try receiver.drawLayer(in: viewport) { child, _ in try drawRoot(&child) }
                    } else {
                        var recorder = receiver.recordingContext(size: viewport.size)
                        try drawRoot(&recorder)
                        recorder.recording!.moveContents().draw(in: receiver)
                    }
                    receiver.finish()
                    let done = expectation(description: "Blend root completion")
                    commands.addCompletedHandler { _ in done.fulfill() }
                    XCTAssertNoThrow(try commands.commit())
                    wait(for: [done], timeout: 15)
                    let pixels = try readGraphicsRGBA8(receiver.backdrop, device: device, clampsRGBToAlpha: false)
                    let index = group * 16 + scene
                    let expected = reference[index * 2304..<(index + 1) * 2304]
                    let maximum = zip(pixels, expected).map { abs(Int($0) - Int($1)) }.max() ?? 0
                    XCTAssertLessThanOrEqual(maximum, 2, "blend group \(group), scene \(scene), framed \(framed)")
                    print("CUSTOM_MASKED_BLEND group=\(group) scene=\(scene) framed=\(framed) max=\(maximum)")
                    outputs.append(pixels)
                    if let folder = ProcessInfo.processInfo.environment["VUI_CUSTOM_EFFECT_CAPTURE_DIRECTORY"] {
                        let directory = URL(fileURLWithPath: folder)
                        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                        try Data(pixels).write(to: directory.appendingPathComponent("masked-\(group)-\(scene)-\(framed).rgba"))
                    }
                }
                XCTAssertTrue(outputs[0] == outputs[1], "blend framed pairing group \(group), scene \(scene)")
            }
        }
    }

    @MainActor
    func testPathSiblingsKeepCompleteCustomMaskDomains() async throws {
        try await withCustomDevice(checkPathSiblings)
    }

    private func checkPathSiblings(_ originalDevice: GraphicsDeviceContext) throws {
        let device: GraphicsDeviceContext
        if ProcessInfo.processInfo.environment["VUI_CUSTOM_BLEND_DISABLE_FLOAT16"] == "1" {
            device = GraphicsDeviceContext(device: GraphicsDeviceFeatureMask(originalDevice.device,
                features: originalDevice.device.features.subtracting([.float16Arithmetic, .float16InputOutput])))
        } else {
            device = originalDevice
        }
        let blends: [GraphicsContext.BlendMode] = [
            .normal, .multiply, .screen, .overlay, .darken, .lighten,
            .colorDodge, .colorBurn, .softLight, .hardLight, .difference, .exclusion,
            .hue, .saturation, .color, .luminosity, .clear, .copy,
            .sourceIn, .sourceOut, .sourceAtop, .destinationOver, .destinationIn,
            .destinationOut, .destinationAtop, .xor, .plusDarker, .plusLighter
        ]
        let url = try XCTUnwrap(Bundle.module.url(forResource: "custom_effect_path_sibling", withExtension: "zst"))
        let stream = OutputStream.toMemory()
        guard case .success = decompress(input: InputStream(url: url)!, output: stream, algorithm: .zstd) else {
            return XCTFail("Invalid blend-root reference")
        }
        let reference = try XCTUnwrap(stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data)
        XCTAssertEqual(reference.count, 912 * 2304)
        for group in 0..<57 {
            for scene in stride(from: 0, to: 16, by: 2) {
                var outputs: [[UInt8]] = []
                for framed in [false, true] {
                    let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
                    let receiver = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                        viewport: viewport, contentOffset: .zero, contentScaleFactor: 1,
                        resolution: viewport.size, commandBuffer: commands))
                    retainedResources = receiver.deviceResources
                    receiver.clear(with: .clear)
                    func drawRoot(_ child: inout GraphicsContext) throws {
                        var sibling = child
                        try self.draw(scene, in: &child)
                        if group != 0 {
                            if group % 2 == 0 { sibling = child }
                            sibling.blendMode = blends[(group - 1) / 2]
                            sibling.opacity = 0.6
                            var path = Path()
                            path.move(to: CGPoint(x: 4.25, y: 5.5))
                            path.addCurve(to: CGPoint(x: 18.75, y: 15.75),
                                          control1: CGPoint(x: 20.25, y: 3.5),
                                          control2: CGPoint(x: 3.75, y: 18.5))
                            path.addLine(to: CGPoint(x: 6.5, y: 13.25))
                            path.closeSubpath()
                            sibling.fill(path, with: .color(.green))
                        }
                        let items = try XCTUnwrap(child.recording?.items)
                        XCTAssertEqual(items.count, group == 0 ? 2 : 3)
                        XCTAssertTrue(items[0].clip === items[1].clip)
                        XCTAssertNotNil(items[0].clip)
                        if group != 0 {
                            XCTAssertTrue(items[2] is RBDisplayList.GenericItem<RBCoverage.Path, RBFill.Color>)
                            if group % 2 == 0 { XCTAssertTrue(items[1].clip === items[2].clip) }
                            else { XCTAssertNil(items[2].clip) }
                        }
                    }
                    if framed {
                        try receiver.drawLayer(in: viewport) { child, _ in try drawRoot(&child) }
                    } else {
                        var recorder = receiver.recordingContext(size: viewport.size)
                        try drawRoot(&recorder)
                        recorder.recording!.moveContents().draw(in: receiver)
                    }
                    receiver.finish()
                    let done = expectation(description: "Blend root completion")
                    commands.addCompletedHandler { _ in done.fulfill() }
                    XCTAssertNoThrow(try commands.commit())
                    wait(for: [done], timeout: 15)
                    let pixels = try readGraphicsRGBA8(receiver.backdrop, device: device, clampsRGBToAlpha: false)
                    let index = group * 16 + scene
                    let expected = reference[index * 2304..<(index + 1) * 2304]
                    let maximum = zip(pixels, expected).map { abs(Int($0) - Int($1)) }.max() ?? 0
                    XCTAssertLessThanOrEqual(maximum, 2, "blend group \(group), scene \(scene), framed \(framed)")
                    print("CUSTOM_PATH_SIBLING group=\(group) scene=\(scene) framed=\(framed) max=\(maximum)")
                    outputs.append(pixels)
                    if let folder = ProcessInfo.processInfo.environment["VUI_CUSTOM_EFFECT_CAPTURE_DIRECTORY"] {
                        let directory = URL(fileURLWithPath: folder)
                        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                        try Data(pixels).write(to: directory.appendingPathComponent("path-\(group)-\(scene)-\(framed).rgba"))
                    }
                }
                XCTAssertTrue(outputs[0] == outputs[1], "blend framed pairing group \(group), scene \(scene)")
            }
        }
    }

    private final class EffectBitmapProvider: AnyImageProviderBox, @unchecked Sendable {
        let image: GraphicsImage
        init(_ image: GraphicsImage) { self.image = image }
        override func resolveImage(in context: GraphicsContext) -> VUI.Image.Resolved {
            VUI.Image.Resolved(image: image, decorative: true)
        }
    }

    private func effectBitmap(device: GraphicsDeviceContext, interpolation: VUI.Image.Interpolation) throws -> VUI.Image {
        var bytes: [UInt8] = []
        for i in 0..<16 {
            let alpha = 64 + (i % 4) * 48
            let rgb = [32 + (i % 4) * 60, 24 + (i / 4) * 64, 224 - (i % 4) * 32 - (i / 4) * 16]
            bytes += rgb.map { UInt8($0 * alpha / 255) } + [UInt8(alpha)]
        }
        let bitmap = try XCTUnwrap(VVD.Image(width: 4, height: 4, pixelFormat: .rgba8, data: Data(bytes)))
        let texture = try XCTUnwrap(bitmap.makeTexture(commandQueue: XCTUnwrap(device.renderQueue())))
        XCTAssertTrue(texture.device as AnyObject === device.device as AnyObject)
        var graphics = GraphicsImage(texture: texture, scale: 1)
        graphics.interpolation = interpolation
        return VUI.Image(provider: EffectBitmapProvider(graphics))
    }

    @MainActor
    func testImageSiblingsKeepCompleteCustomMaskDomains() async throws {
        try await withCustomDevice(checkImageSiblings)
    }

    private func checkImageSiblings(_ originalDevice: GraphicsDeviceContext) throws {
        let device: GraphicsDeviceContext
        if ProcessInfo.processInfo.environment["VUI_CUSTOM_BLEND_DISABLE_FLOAT16"] == "1" {
            device = GraphicsDeviceContext(device: GraphicsDeviceFeatureMask(originalDevice.device,
                features: originalDevice.device.features.subtracting([.float16Arithmetic, .float16InputOutput])))
        } else {
            device = originalDevice
        }
        let image = try effectBitmap(device: device, interpolation: .none)
        let lowImage = try effectBitmap(device: device, interpolation: .low)
        let blends: [GraphicsContext.BlendMode] = [
            .normal, .multiply, .screen, .overlay, .darken, .lighten,
            .colorDodge, .colorBurn, .softLight, .hardLight, .difference, .exclusion,
            .hue, .saturation, .color, .luminosity, .clear, .copy,
            .sourceIn, .sourceOut, .sourceAtop, .destinationOver, .destinationIn,
            .destinationOut, .destinationAtop, .xor, .plusDarker, .plusLighter
        ]
        let url = try XCTUnwrap(Bundle.module.url(forResource: "custom_effect_image_sibling", withExtension: "zst"))
        let stream = OutputStream.toMemory()
        guard case .success = decompress(input: InputStream(url: url)!, output: stream, algorithm: .zstd) else {
            return XCTFail("Invalid blend-root reference")
        }
        let reference = try XCTUnwrap(stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data)
        XCTAssertEqual(reference.count, 3600 * 2304)
        let linearOnly = ProcessInfo.processInfo.environment["VUI_CUSTOM_IMAGE_SIBLING_LINEAR_ONLY"] == "1"
        let groupsPerVariant = 2 * blends.count
        let firstGroup = linearOnly ? 1 + 2 * groupsPerVariant : 0
        for group in firstGroup..<(1 + 4 * groupsPerVariant) {
            for scene in stride(from: 0, to: 16, by: 2) {
                var outputs: [[UInt8]] = []
                for framed in [false, true] {
                    let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
                    let receiver = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                        viewport: viewport, contentOffset: .zero, contentScaleFactor: 1,
                        resolution: viewport.size, commandBuffer: commands))
                    retainedResources = receiver.deviceResources
                    receiver.clear(with: .clear)
                    func drawRoot(_ child: inout GraphicsContext) throws {
                        var sibling = child
                        try self.draw(scene, in: &child)
                        if group != 0 {
                            if group % 2 == 0 { sibling = child }
                            sibling.blendMode = blends[(group - 1) % 56 / 2]
                            sibling.opacity = 0.6
                            var path = Path()
                            path.move(to: CGPoint(x: 4.25, y: 5.5))
                            path.addCurve(to: CGPoint(x: 18.75, y: 15.75),
                                          control1: CGPoint(x: 20.25, y: 3.5),
                                          control2: CGPoint(x: 3.75, y: 18.5))
                            path.addLine(to: CGPoint(x: 6.5, y: 13.25))
                            path.closeSubpath()
                            let variant = (group - 1) / 56
                            let source = variant & 1 == 0 ? CGRect(x: 0, y: 0, width: 1, height: 1)
                                : CGRect(x: 0.25, y: 0.125, width: 0.5, height: 0.75)
                            let shading = GraphicsContext.Shading.tiledImage(variant & 2 == 0 ? image : lowImage,
                                origin: CGPoint(x: 1.25, y: 2.5), sourceRect: source, scale: 2)
                            sibling.fill(path, with: shading)
                        }
                        let items = try XCTUnwrap(child.recording?.items)
                        XCTAssertEqual(items.count, group == 0 ? 2 : 3)
                        XCTAssertTrue(items[0].clip === items[1].clip)
                        XCTAssertNotNil(items[0].clip)
                        if group != 0 {
                            XCTAssertTrue(items[2] is RBDisplayList.GenericItem<RBCoverage.Path, RBFill.Image>)
                            if group % 2 == 0 { XCTAssertTrue(items[1].clip === items[2].clip) }
                            else { XCTAssertNil(items[2].clip) }
                        }
                    }
                    if framed {
                        try receiver.drawLayer(in: viewport) { child, _ in try drawRoot(&child) }
                    } else {
                        var recorder = receiver.recordingContext(size: viewport.size)
                        try drawRoot(&recorder)
                        recorder.recording!.moveContents().draw(in: receiver)
                    }
                    receiver.finish()
                    let done = expectation(description: "Blend root completion")
                    commands.addCompletedHandler { _ in done.fulfill() }
                    XCTAssertNoThrow(try commands.commit())
                    wait(for: [done], timeout: 15)
                    let pixels = try readGraphicsRGBA8(receiver.backdrop, device: device, clampsRGBToAlpha: false)
                    let index = group * 16 + scene
                    let expected = reference[index * 2304..<(index + 1) * 2304]
                    let maximum = zip(pixels, expected).map { abs(Int($0) - Int($1)) }.max() ?? 0
                    XCTAssertLessThanOrEqual(maximum, 2, "blend group \(group), scene \(scene), framed \(framed)")
                    print("CUSTOM_IMAGE_SIBLING group=\(group) scene=\(scene) framed=\(framed) max=\(maximum)")
                    outputs.append(pixels)
                    if let folder = ProcessInfo.processInfo.environment["VUI_CUSTOM_EFFECT_CAPTURE_DIRECTORY"] {
                        let directory = URL(fileURLWithPath: folder)
                        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                        try Data(pixels).write(to: directory.appendingPathComponent("image-\(group)-\(scene)-\(framed).rgba"))
                    }
                }
                XCTAssertTrue(outputs[0] == outputs[1], "blend framed pairing group \(group), scene \(scene)")
            }
        }
    }

    @MainActor
    func testPrimitiveImageSiblingsKeepCompleteCustomMaskDomains() async throws {
        try await withCustomDevice(checkPrimitiveImageSiblings)
    }

    private func checkPrimitiveImageSiblings(_ originalDevice: GraphicsDeviceContext) throws {
        let device: GraphicsDeviceContext
        if ProcessInfo.processInfo.environment["VUI_CUSTOM_BLEND_DISABLE_FLOAT16"] == "1" {
            device = GraphicsDeviceContext(device: GraphicsDeviceFeatureMask(originalDevice.device,
                features: originalDevice.device.features.subtracting([.float16Arithmetic, .float16InputOutput])))
        } else {
            device = originalDevice
        }
        let image = try effectBitmap(device: device, interpolation: .none)
        let lowImage = try effectBitmap(device: device, interpolation: .low)
        let blends: [GraphicsContext.BlendMode] = [
            .normal, .multiply, .screen, .overlay, .darken, .lighten,
            .colorDodge, .colorBurn, .softLight, .hardLight, .difference, .exclusion,
            .hue, .saturation, .color, .luminosity, .clear, .copy,
            .sourceIn, .sourceOut, .sourceAtop, .destinationOver, .destinationIn,
            .destinationOut, .destinationAtop, .xor, .plusDarker, .plusLighter
        ]
        let url = try XCTUnwrap(Bundle.module.url(forResource: "custom_effect_primitive_image", withExtension: "zst"))
        let stream = OutputStream.toMemory()
        guard case .success = decompress(input: InputStream(url: url)!, output: stream, algorithm: .zstd) else {
            return XCTFail("Invalid blend-root reference")
        }
        let reference = try XCTUnwrap(stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data)
        XCTAssertEqual(reference.count, 3600 * 2304)
        for group in 0..<225 {
            for scene in stride(from: 0, to: 16, by: 2) {
                var outputs: [[UInt8]] = []
                for framed in [false, true] {
                    let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
                    let receiver = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                        viewport: viewport, contentOffset: .zero, contentScaleFactor: 1,
                        resolution: viewport.size, commandBuffer: commands))
                    retainedResources = receiver.deviceResources
                    receiver.clear(with: .clear)
                    func drawRoot(_ child: inout GraphicsContext) throws {
                        var sibling = child
                        try self.draw(scene, in: &child)
                        if group != 0 {
                            if group % 2 == 0 { sibling = child }
                            sibling.blendMode = blends[(group - 1) % 56 / 2]
                            sibling.opacity = 0.6
                            let path = Path(CGRect(x: 4.25, y: 5.5, width: 14.5, height: 10.25))
                            let variant = (group - 1) / 56
                            let source = variant & 1 == 0 ? CGRect(x: 0, y: 0, width: 1, height: 1)
                                : CGRect(x: 0.25, y: 0.125, width: 0.5, height: 0.75)
                            let shading = GraphicsContext.Shading.tiledImage(variant & 2 == 0 ? image : lowImage,
                                origin: CGPoint(x: 1.25, y: 2.5), sourceRect: source, scale: 2)
                            sibling.fill(path, with: shading)
                        }
                        let items = try XCTUnwrap(child.recording?.items)
                        XCTAssertEqual(items.count, group == 0 ? 2 : 3)
                        XCTAssertTrue(items[0].clip === items[1].clip)
                        XCTAssertNotNil(items[0].clip)
                        if group != 0 {
                            XCTAssertTrue(items[2] is RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Image>)
                            if group % 2 == 0 { XCTAssertTrue(items[1].clip === items[2].clip) }
                            else { XCTAssertNil(items[2].clip) }
                        }
                    }
                    if framed {
                        try receiver.drawLayer(in: viewport) { child, _ in try drawRoot(&child) }
                    } else {
                        var recorder = receiver.recordingContext(size: viewport.size)
                        try drawRoot(&recorder)
                        recorder.recording!.moveContents().draw(in: receiver)
                    }
                    receiver.finish()
                    let done = expectation(description: "Blend root completion")
                    commands.addCompletedHandler { _ in done.fulfill() }
                    XCTAssertNoThrow(try commands.commit())
                    wait(for: [done], timeout: 15)
                    let pixels = try readGraphicsRGBA8(receiver.backdrop, device: device, clampsRGBToAlpha: false)
                    let index = group * 16 + scene
                    let expected = reference[index * 2304..<(index + 1) * 2304]
                    let maximum = zip(pixels, expected).map { abs(Int($0) - Int($1)) }.max() ?? 0
                    XCTAssertLessThanOrEqual(maximum, 2, "blend group \(group), scene \(scene), framed \(framed)")
                    print("CUSTOM_PRIMITIVE_IMAGE group=\(group) scene=\(scene) framed=\(framed) max=\(maximum)")
                    outputs.append(pixels)
                    if let folder = ProcessInfo.processInfo.environment["VUI_CUSTOM_EFFECT_CAPTURE_DIRECTORY"] {
                        let directory = URL(fileURLWithPath: folder)
                        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                        try Data(pixels).write(to: directory.appendingPathComponent("primitive-image-\(group)-\(scene)-\(framed).rgba"))
                    }
                }
                XCTAssertTrue(outputs[0] == outputs[1], "blend framed pairing group \(group), scene \(scene)")
            }
        }
    }

    @MainActor
    func testStrokeGradientSiblingsKeepCompleteCustomMaskDomains() async throws {
        try await withCustomDevice(checkStrokeGradientSiblings)
    }

    private func checkStrokeGradientSiblings(_ originalDevice: GraphicsDeviceContext) throws {
        let device: GraphicsDeviceContext
        if ProcessInfo.processInfo.environment["VUI_CUSTOM_BLEND_DISABLE_FLOAT16"] == "1" {
            device = GraphicsDeviceContext(device: GraphicsDeviceFeatureMask(originalDevice.device,
                features: originalDevice.device.features.subtracting([.float16Arithmetic, .float16InputOutput])))
        } else {
            device = originalDevice
        }
        let blends: [GraphicsContext.BlendMode] = [.normal, .multiply, .screen, .overlay, .darken, .lighten,
        .colorDodge, .colorBurn, .softLight, .hardLight, .difference, .exclusion,
        .hue, .saturation, .color, .luminosity, .clear, .copy,
        .sourceIn, .sourceOut, .sourceAtop, .destinationOver, .destinationIn,
        .destinationOut, .destinationAtop, .xor, .plusDarker, .plusLighter]
        let url = try XCTUnwrap(Bundle.module.url(forResource: "custom_effect_stroke_gradient", withExtension: "zst"))
        let stream = OutputStream.toMemory()
        guard case .success = decompress(input: InputStream(url: url)!, output: stream, algorithm: .zstd) else {
            return XCTFail("Invalid blend-root reference")
        }
        let reference = try XCTUnwrap(stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data)
        XCTAssertEqual(reference.count, 2704 * 2304)
        for group in 0..<169 {
            for scene in stride(from: 0, to: 16, by: 2) {
                var outputs: [[UInt8]] = []
                for framed in [false, true] {
                    let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
                    let receiver = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                        viewport: viewport, contentOffset: .zero, contentScaleFactor: 1,
                        resolution: viewport.size, commandBuffer: commands))
                    retainedResources = receiver.deviceResources
                    receiver.clear(with: .clear)
                    func drawRoot(_ child: inout GraphicsContext) throws {
                        var sibling = child
                        try self.draw(scene, in: &child)
                        if group != 0 {
                            if group % 2 == 0 { sibling = child }
                            let blendIndex: Int
                            if group < 57 { blendIndex = (group - 1) / 2 }
                            else if group < 65 { blendIndex = ((group - 57) % 4) / 2 }
                            else if group < 117 { blendIndex = 2 + (group - 65) / 2 }
                            else { blendIndex = 2 + (group - 117) / 2 }
                            sibling.blendMode = blends[blendIndex]
                            sibling.opacity = 0.6
                            let path = Path { value in
                                value.move(to: CGPoint(x: 4.25, y: 5.5))
                                value.addCurve(to: CGPoint(x: 18.75, y: 15.75),
                                               control1: CGPoint(x: 20.25, y: 3.5),
                                               control2: CGPoint(x: 3.75, y: 18.5))
                                value.addLine(to: CGPoint(x: 6.5, y: 13.25))
                            }
                            let gradient = Gradient(colors: [
                                Color(.sRGB, red: 0.25, green: 0.5, blue: 0.75, opacity: 0.75),
                                Color(.sRGB, red: 0.75, green: 0.25, blue: 0.5, opacity: 0.5)
                            ])
                            let shading: GraphicsContext.Shading
                            if group < 57 {
                                shading = .linearGradient(gradient, startPoint: CGPoint(x: 4, y: 5),
                                                          endPoint: CGPoint(x: 19, y: 16))
                            } else if group < 61 || (65..<117).contains(group) {
                                shading = .radialGradient(gradient, center: CGPoint(x: 11, y: 10),
                                                          startRadius: 2, endRadius: 11)
                            } else {
                                shading = .conicGradient(gradient, center: CGPoint(x: 11, y: 10),
                                                         angle: .radians(0.35))
                            }
                            sibling.stroke(path, with: shading,
                                style: StrokeStyle(lineWidth: 2.25, lineCap: .round, lineJoin: .round))
                        }
                        let items = try XCTUnwrap(child.recording?.items)
                        XCTAssertEqual(items.count, group == 0 ? 2 : 3)
                        XCTAssertTrue(items[0].clip === items[1].clip)
                        XCTAssertNotNil(items[0].clip)
                        if group != 0 {
                            XCTAssertTrue(items[2] is RBDisplayList.GenericItem<RBCoverage.Stroke<RBCoverage.StrokeablePath>, RBFill.Gradient>)
                            if group % 2 == 0 { XCTAssertTrue(items[1].clip === items[2].clip) }
                            else { XCTAssertNil(items[2].clip) }
                        }
                    }
                    if framed {
                        try receiver.drawLayer(in: viewport) { child, _ in try drawRoot(&child) }
                    } else {
                        var recorder = receiver.recordingContext(size: viewport.size)
                        try drawRoot(&recorder)
                        recorder.recording!.moveContents().draw(in: receiver)
                    }
                    receiver.finish()
                    let done = expectation(description: "Blend root completion")
                    commands.addCompletedHandler { _ in done.fulfill() }
                    XCTAssertNoThrow(try commands.commit())
                    wait(for: [done], timeout: 15)
                    let pixels = try readGraphicsRGBA8(receiver.backdrop, device: device, clampsRGBToAlpha: false)
                    let index = group * 16 + scene
                    let expected = reference[index * 2304..<(index + 1) * 2304]
                    let maximum = zip(pixels, expected).map { abs(Int($0) - Int($1)) }.max() ?? 0
                    XCTAssertLessThanOrEqual(maximum, 2, "blend group \(group), scene \(scene), framed \(framed)")
                    print("CUSTOM_STROKE_GRADIENT group=\(group) scene=\(scene) framed=\(framed) max=\(maximum)")
                    outputs.append(pixels)
                    if let folder = ProcessInfo.processInfo.environment["VUI_CUSTOM_EFFECT_CAPTURE_DIRECTORY"] {
                        let directory = URL(fileURLWithPath: folder)
                        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                        try Data(pixels).write(to: directory.appendingPathComponent("stroke-gradient-\(group)-\(scene)-\(framed).rgba"))
                    }
                }
                XCTAssertTrue(outputs[0] == outputs[1], "blend framed pairing group \(group), scene \(scene)")
            }
        }
    }

    @MainActor
    func testStrokeGradientPalettesAndOptionsKeepCompleteCustomMaskDomains() async throws {
        try await withCustomDevice(checkStrokeGradientPalettesAndOptions)
    }

    private func checkStrokeGradientPalettesAndOptions(_ originalDevice: GraphicsDeviceContext) throws {
        let device: GraphicsDeviceContext
        if ProcessInfo.processInfo.environment["VUI_CUSTOM_BLEND_DISABLE_FLOAT16"] == "1" {
            device = GraphicsDeviceContext(device: GraphicsDeviceFeatureMask(originalDevice.device,
                features: originalDevice.device.features.subtracting([.float16Arithmetic, .float16InputOutput])))
        } else {
            device = originalDevice
        }
        let blends: [GraphicsContext.BlendMode] = [.normal, .multiply]
        let options: [GraphicsContext.GradientOptions] = [[], .linearColor, .repeat, .mirror]
        func parameters(_ group: Int) -> (kind: Int, palette: Int, option: Int, blend: Int) {
            if group < 13 { return ((group - 1) / 4, 0, 0, ((group - 1) % 4) / 2) }
            let index = (group - 13) / 4
            let paletteOption = index % 19 + 1
            return (index / 19, paletteOption / 4, paletteOption % 4, ((group - 13) % 4) / 2)
        }
        let url = try XCTUnwrap(Bundle.module.url(forResource: "custom_effect_stroke_gradient_palette", withExtension: "zst"))
        let stream = OutputStream.toMemory()
        guard case .success = decompress(input: InputStream(url: url)!, output: stream, algorithm: .zstd) else {
            return XCTFail("Invalid blend-root reference")
        }
        let reference = try XCTUnwrap(stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data)
        XCTAssertEqual(reference.count, 3856 * 2304)
        for group in 0..<241 {
            for scene in stride(from: 0, to: 16, by: 2) {
                var outputs: [[UInt8]] = []
                for framed in [false, true] {
                    let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
                    let receiver = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                        viewport: viewport, contentOffset: .zero, contentScaleFactor: 1,
                        resolution: viewport.size, commandBuffer: commands))
                    retainedResources = receiver.deviceResources
                    receiver.clear(with: .clear)
                    func drawRoot(_ child: inout GraphicsContext) throws {
                        var sibling = child
                        try self.draw(scene, in: &child)
                        if group != 0 {
                            if group % 2 == 0 { sibling = child }
                            let input = parameters(group)
                            sibling.blendMode = blends[input.blend]
                            sibling.opacity = 0.6
                            let path = Path { value in
                                value.move(to: CGPoint(x: 4.25, y: 5.5))
                                value.addCurve(to: CGPoint(x: 18.75, y: 15.75),
                                               control1: CGPoint(x: 20.25, y: 3.5),
                                               control2: CGPoint(x: 3.75, y: 18.5))
                                value.addLine(to: CGPoint(x: 6.5, y: 13.25))
                            }
                            let count = [2, 3, 3, 7, 7][input.palette]
                            let gradient = Gradient(stops: (0..<count).map { i in
                                let t = Double(i) / Double(count - 1)
                                let location = input.palette == 2 ? [0.15, 0.4, 0.85][i]
                                    : input.palette == 4 ? [0.05, 0.1, 0.3, 0.4, 0.6, 0.85, 0.95][i] : t
                                return .init(color: Color(.sRGB, red: 0.25 + 0.5 * t,
                                    green: 0.5 - 0.25 * t, blue: 0.75 - 0.25 * t,
                                    opacity: 0.75 - 0.25 * t), location: location)
                            })
                            let flags = options[input.option]
                            let shading: GraphicsContext.Shading
                            if input.kind == 0 {
                                shading = .linearGradient(gradient, startPoint: CGPoint(x: 4, y: 5),
                                                          endPoint: CGPoint(x: 19, y: 16), options: flags)
                            } else if input.kind == 1 {
                                shading = .radialGradient(gradient, center: CGPoint(x: 11, y: 10),
                                                          startRadius: 2, endRadius: 11, options: flags)
                            } else {
                                shading = .conicGradient(gradient, center: CGPoint(x: 11, y: 10),
                                                         angle: .radians(0.35), options: flags)
                            }
                            sibling.stroke(path, with: shading,
                                style: StrokeStyle(lineWidth: 2.25, lineCap: .round, lineJoin: .round))
                        }
                        let items = try XCTUnwrap(child.recording?.items)
                        XCTAssertEqual(items.count, group == 0 ? 2 : 3)
                        XCTAssertTrue(items[0].clip === items[1].clip)
                        XCTAssertNotNil(items[0].clip)
                        if group != 0 {
                            XCTAssertTrue(items[2] is RBDisplayList.GenericItem<RBCoverage.Stroke<RBCoverage.StrokeablePath>, RBFill.Gradient>)
                            if group % 2 == 0 { XCTAssertTrue(items[1].clip === items[2].clip) }
                            else { XCTAssertNil(items[2].clip) }
                        }
                    }
                    if framed {
                        try receiver.drawLayer(in: viewport) { child, _ in try drawRoot(&child) }
                    } else {
                        var recorder = receiver.recordingContext(size: viewport.size)
                        try drawRoot(&recorder)
                        recorder.recording!.moveContents().draw(in: receiver)
                    }
                    receiver.finish()
                    let done = expectation(description: "Blend root completion")
                    commands.addCompletedHandler { _ in done.fulfill() }
                    XCTAssertNoThrow(try commands.commit())
                    wait(for: [done], timeout: 15)
                    let pixels = try readGraphicsRGBA8(receiver.backdrop, device: device, clampsRGBToAlpha: false)
                    let index = group * 16 + scene
                    let expected = reference[index * 2304..<(index + 1) * 2304]
                    let maximum = zip(pixels, expected).map { abs(Int($0) - Int($1)) }.max() ?? 0
                    XCTAssertLessThanOrEqual(maximum, 2, "palette group \(group), scene \(scene), framed \(framed)")
                    print("CUSTOM_STROKE_PALETTE group=\(group) scene=\(scene) framed=\(framed) max=\(maximum)")
                    outputs.append(pixels)
                    if let folder = ProcessInfo.processInfo.environment["VUI_CUSTOM_EFFECT_CAPTURE_DIRECTORY"] {
                        let directory = URL(fileURLWithPath: folder)
                        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                        try Data(pixels).write(to: directory.appendingPathComponent("stroke-palette-\(group)-\(scene)-\(framed).rgba"))
                    }
                }
                XCTAssertTrue(outputs[0] == outputs[1], "palette framed pairing group \(group), scene \(scene)")
            }
        }
    }

    @MainActor
    func testStrokeGradientTransformsKeepCompleteCustomMaskDomains() async throws {
        try await withCustomDevice(checkStrokeGradientTransforms)
    }

    private func checkStrokeGradientTransforms(_ originalDevice: GraphicsDeviceContext) throws {
        let device: GraphicsDeviceContext
        if ProcessInfo.processInfo.environment["VUI_CUSTOM_BLEND_DISABLE_FLOAT16"] == "1" {
            device = GraphicsDeviceContext(device: GraphicsDeviceFeatureMask(originalDevice.device,
                features: originalDevice.device.features.subtracting([.float16Arithmetic, .float16InputOutput])))
        } else {
            device = originalDevice
        }
        let blends: [GraphicsContext.BlendMode] = [.normal, .multiply]
        let options: [GraphicsContext.GradientOptions] = [[], .linearColor, .repeat, .mirror]
        func parameters(_ group: Int) -> (mode: Int, kind: Int, palette: Int, option: Int, blend: Int) {
            let index = (group - 1) / 4
            return (index / 6, (index % 6) / 2, index % 2 == 0 ? 0 : 4,
                    index % 2, ((group - 1) % 4) / 2)
        }
        func receiving(_ mode: Int) -> CGAffineTransform {
            if mode == 0 { return .identity }
            if mode == 2 { return CGAffineTransform(a: -0.875, b: 0.125, c: 0.125, d: 1, tx: 21, ty: -1.25) }
            return CGAffineTransform(a: 0.875, b: 0.125, c: -0.125, d: 1, tx: 2.5, ty: -1.25)
        }
        let url = try XCTUnwrap(Bundle.module.url(forResource: "custom_effect_stroke_gradient_transform", withExtension: "zst"))
        let stream = OutputStream.toMemory()
        guard case .success = decompress(input: InputStream(url: url)!, output: stream, algorithm: .zstd) else {
            return XCTFail("Invalid blend-root reference")
        }
        let reference = try XCTUnwrap(stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data)
        XCTAssertEqual(reference.count, 1552 * 2304)
        for group in 0..<97 {
            for scene in stride(from: 0, to: 16, by: 2) {
                var outputs: [[UInt8]] = []
                for framed in [false, true] {
                    let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
                    let receiver = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                        viewport: viewport, contentOffset: .zero, contentScaleFactor: 1,
                        resolution: viewport.size, commandBuffer: commands))
                    retainedResources = receiver.deviceResources
                    receiver.clear(with: .clear)
                    func drawRoot(_ child: inout GraphicsContext) throws {
                        var sibling = child
                        try self.draw(scene, in: &child)
                        if group != 0 {
                            if group % 2 == 0 { sibling = child }
                            let input = parameters(group)
                            sibling.transform = receiving(input.mode)
                            sibling.blendMode = blends[input.blend]
                            sibling.opacity = 0.6
                            let path = Path { value in
                                value.move(to: CGPoint(x: 4.25, y: 5.5))
                                value.addCurve(to: CGPoint(x: 18.75, y: 15.75),
                                               control1: CGPoint(x: 20.25, y: 3.5),
                                               control2: CGPoint(x: 3.75, y: 18.5))
                                value.addLine(to: CGPoint(x: 6.5, y: 13.25))
                            }
                            let count = [2, 3, 3, 7, 7][input.palette]
                            let gradient = Gradient(stops: (0..<count).map { i in
                                let t = Double(i) / Double(count - 1)
                                let location = input.palette == 2 ? [0.15, 0.4, 0.85][i]
                                    : input.palette == 4 ? [0.05, 0.1, 0.3, 0.4, 0.6, 0.85, 0.95][i] : t
                                return .init(color: Color(.sRGB, red: 0.25 + 0.5 * t,
                                    green: 0.5 - 0.25 * t, blue: 0.75 - 0.25 * t,
                                    opacity: 0.75 - 0.25 * t), location: location)
                            })
                            let flags = options[input.option]
                            let shading: GraphicsContext.Shading
                            if input.kind == 0 {
                                shading = .linearGradient(gradient, startPoint: CGPoint(x: 4, y: 5),
                                                          endPoint: CGPoint(x: 19, y: 16), options: flags)
                            } else if input.kind == 1 {
                                shading = .radialGradient(gradient, center: CGPoint(x: 11, y: 10),
                                                          startRadius: 2, endRadius: 11, options: flags)
                            } else {
                                shading = .conicGradient(gradient, center: CGPoint(x: 11, y: 10),
                                                         angle: .radians(0.35), options: flags)
                            }
                            let style = StrokeStyle(lineWidth: 2.25, lineCap: .round, lineJoin: .round)
                            if input.mode == 3 {
                                let coverage = CGAffineTransform(a: 0.75, b: -0.125, c: 0.125, d: 0.875, tx: 2, ty: 2)
                                sibling.fill(path.strokedPath(style).applying(coverage), with: shading)
                            } else {
                                sibling.stroke(path, with: shading, style: style)
                            }
                        }
                        let items = try XCTUnwrap(child.recording?.items)
                        XCTAssertEqual(items.count, group == 0 ? 2 : 3)
                        XCTAssertTrue(items[0].clip === items[1].clip)
                        XCTAssertNotNil(items[0].clip)
                        if group != 0 {
                            if parameters(group).mode == 3 {
                                XCTAssertTrue(items[2] is RBDisplayList.GenericItem<RBCoverage.Path, RBFill.Gradient>)
                            } else {
                                XCTAssertTrue(items[2] is RBDisplayList.GenericItem<RBCoverage.Stroke<RBCoverage.StrokeablePath>, RBFill.Gradient>)
                            }
                            if group % 2 == 0 { XCTAssertTrue(items[1].clip === items[2].clip) }
                            else { XCTAssertNil(items[2].clip) }
                        }
                    }
                    if framed {
                        try receiver.drawLayer(in: viewport) { child, _ in try drawRoot(&child) }
                    } else {
                        var recorder = receiver.recordingContext(size: viewport.size)
                        try drawRoot(&recorder)
                        recorder.recording!.moveContents().draw(in: receiver)
                    }
                    receiver.finish()
                    let done = expectation(description: "Blend root completion")
                    commands.addCompletedHandler { _ in done.fulfill() }
                    XCTAssertNoThrow(try commands.commit())
                    wait(for: [done], timeout: 15)
                    let pixels = try readGraphicsRGBA8(receiver.backdrop, device: device, clampsRGBToAlpha: false)
                    let index = group * 16 + scene
                    let expected = reference[index * 2304..<(index + 1) * 2304]
                    let maximum = zip(pixels, expected).map { abs(Int($0) - Int($1)) }.max() ?? 0
                    XCTAssertLessThanOrEqual(maximum, 2, "transform group \(group), scene \(scene), framed \(framed)")
                    print("CUSTOM_STROKE_TRANSFORM group=\(group) scene=\(scene) framed=\(framed) max=\(maximum)")
                    outputs.append(pixels)
                    if let folder = ProcessInfo.processInfo.environment["VUI_CUSTOM_EFFECT_CAPTURE_DIRECTORY"] {
                        let directory = URL(fileURLWithPath: folder)
                        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                        try Data(pixels).write(to: directory.appendingPathComponent("stroke-transform-\(group)-\(scene)-\(framed).rgba"))
                    }
                }
                XCTAssertTrue(outputs[0] == outputs[1], "transform framed pairing group \(group), scene \(scene)")
            }
        }
    }

    @MainActor
    func testStrokeColorSiblingsKeepCompleteCustomMaskDomains() async throws {
        try await withCustomDevice(checkStrokeColorSiblings)
    }

    private func checkStrokeColorSiblings(_ originalDevice: GraphicsDeviceContext) throws {
        let device: GraphicsDeviceContext
        if ProcessInfo.processInfo.environment["VUI_CUSTOM_BLEND_DISABLE_FLOAT16"] == "1" {
            device = GraphicsDeviceContext(device: GraphicsDeviceFeatureMask(originalDevice.device,
                features: originalDevice.device.features.subtracting([.float16Arithmetic, .float16InputOutput])))
        } else {
            device = originalDevice
        }
        let blends: [GraphicsContext.BlendMode] = [
            .normal, .multiply, .screen, .overlay, .darken, .lighten,
            .colorDodge, .colorBurn, .softLight, .hardLight, .difference, .exclusion,
            .hue, .saturation, .color, .luminosity, .clear, .copy,
            .sourceIn, .sourceOut, .sourceAtop, .destinationOver, .destinationIn,
            .destinationOut, .destinationAtop, .xor, .plusDarker, .plusLighter
        ]
        let url = try XCTUnwrap(Bundle.module.url(forResource: "custom_effect_stroke_color", withExtension: "zst"))
        let stream = OutputStream.toMemory()
        guard case .success = decompress(input: InputStream(url: url)!, output: stream, algorithm: .zstd) else {
            return XCTFail("Invalid blend-root reference")
        }
        let reference = try XCTUnwrap(stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data)
        XCTAssertEqual(reference.count, 912 * 2304)
        for group in 0..<57 {
            for scene in stride(from: 0, to: 16, by: 2) {
                var outputs: [[UInt8]] = []
                for framed in [false, true] {
                    let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
                    let receiver = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                        viewport: viewport, contentOffset: .zero, contentScaleFactor: 1,
                        resolution: viewport.size, commandBuffer: commands))
                    retainedResources = receiver.deviceResources
                    receiver.clear(with: .clear)
                    func drawRoot(_ child: inout GraphicsContext) throws {
                        var sibling = child
                        try self.draw(scene, in: &child)
                        if group != 0 {
                            if group % 2 == 0 { sibling = child }
                            sibling.blendMode = blends[(group - 1) / 2]
                            sibling.opacity = 0.6
                            let path = Path { value in
                                value.move(to: CGPoint(x: 4.25, y: 5.5))
                                value.addCurve(to: CGPoint(x: 18.75, y: 15.75),
                                               control1: CGPoint(x: 20.25, y: 3.5),
                                               control2: CGPoint(x: 3.75, y: 18.5))
                                value.addLine(to: CGPoint(x: 6.5, y: 13.25))
                            }
                            sibling.stroke(path,
                                with: .color(Color(.sRGB, red: 0.25, green: 0.5, blue: 0.75, opacity: 0.75)),
                                style: StrokeStyle(lineWidth: 2.25, lineCap: .round, lineJoin: .round))
                        }
                        let items = try XCTUnwrap(child.recording?.items)
                        XCTAssertEqual(items.count, group == 0 ? 2 : 3)
                        XCTAssertTrue(items[0].clip === items[1].clip)
                        XCTAssertNotNil(items[0].clip)
                        if group != 0 {
                            XCTAssertTrue(items[2] is RBDisplayList.GenericItem<RBCoverage.Stroke<RBCoverage.StrokeablePath>, RBFill.Color>)
                            if group % 2 == 0 { XCTAssertTrue(items[1].clip === items[2].clip) }
                            else { XCTAssertNil(items[2].clip) }
                        }
                    }
                    if framed {
                        try receiver.drawLayer(in: viewport) { child, _ in try drawRoot(&child) }
                    } else {
                        var recorder = receiver.recordingContext(size: viewport.size)
                        try drawRoot(&recorder)
                        recorder.recording!.moveContents().draw(in: receiver)
                    }
                    receiver.finish()
                    let done = expectation(description: "Blend root completion")
                    commands.addCompletedHandler { _ in done.fulfill() }
                    XCTAssertNoThrow(try commands.commit())
                    wait(for: [done], timeout: 15)
                    let pixels = try readGraphicsRGBA8(receiver.backdrop, device: device, clampsRGBToAlpha: false)
                    let index = group * 16 + scene
                    let expected = reference[index * 2304..<(index + 1) * 2304]
                    let maximum = zip(pixels, expected).map { abs(Int($0) - Int($1)) }.max() ?? 0
                    XCTAssertLessThanOrEqual(maximum, 2, "blend group \(group), scene \(scene), framed \(framed)")
                    print("CUSTOM_STROKE_COLOR group=\(group) scene=\(scene) framed=\(framed) max=\(maximum)")
                    outputs.append(pixels)
                    if let folder = ProcessInfo.processInfo.environment["VUI_CUSTOM_EFFECT_CAPTURE_DIRECTORY"] {
                        let directory = URL(fileURLWithPath: folder)
                        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                        try Data(pixels).write(to: directory.appendingPathComponent("stroke-color-\(group)-\(scene)-\(framed).rgba"))
                    }
                }
                XCTAssertTrue(outputs[0] == outputs[1], "blend framed pairing group \(group), scene \(scene)")
            }
        }
    }

    @MainActor
    func testPrimitiveGradientSiblingsKeepCompleteCustomMaskDomains() async throws {
        try await withCustomDevice(checkPrimitiveGradientSiblings)
    }

    private func checkPrimitiveGradientSiblings(_ originalDevice: GraphicsDeviceContext) throws {
        let device: GraphicsDeviceContext
        if ProcessInfo.processInfo.environment["VUI_CUSTOM_BLEND_DISABLE_FLOAT16"] == "1" {
            device = GraphicsDeviceContext(device: GraphicsDeviceFeatureMask(originalDevice.device,
                features: originalDevice.device.features.subtracting([.float16Arithmetic, .float16InputOutput])))
        } else {
            device = originalDevice
        }
        let blends: [GraphicsContext.BlendMode] = [
            .normal, .multiply, .screen, .overlay, .darken, .lighten,
            .colorDodge, .colorBurn, .softLight, .hardLight, .difference, .exclusion,
            .hue, .saturation, .color, .luminosity, .clear, .copy,
            .sourceIn, .sourceOut, .sourceAtop, .destinationOver, .destinationIn,
            .destinationOut, .destinationAtop, .xor, .plusDarker, .plusLighter
        ]
        let url = try XCTUnwrap(Bundle.module.url(forResource: "custom_effect_primitive_gradient", withExtension: "zst"))
        let stream = OutputStream.toMemory()
        guard case .success = decompress(input: InputStream(url: url)!, output: stream, algorithm: .zstd) else {
            return XCTFail("Invalid blend-root reference")
        }
        let reference = try XCTUnwrap(stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data)
        XCTAssertEqual(reference.count, 2704 * 2304)
        for group in 0..<169 {
            for scene in stride(from: 0, to: 16, by: 2) {
                var outputs: [[UInt8]] = []
                for framed in [false, true] {
                    let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
                    let receiver = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                        viewport: viewport, contentOffset: .zero, contentScaleFactor: 1,
                        resolution: viewport.size, commandBuffer: commands))
                    retainedResources = receiver.deviceResources
                    receiver.clear(with: .clear)
                    func drawRoot(_ child: inout GraphicsContext) throws {
                        var sibling = child
                        try self.draw(scene, in: &child)
                        if group != 0 {
                            if group % 2 == 0 { sibling = child }
                            sibling.blendMode = blends[(group - 1) % 56 / 2]
                            sibling.opacity = 0.6
                            let path = Path(CGRect(x: 4.25, y: 5.5, width: 14.5, height: 10.25))
                            let gradient = Gradient(colors: [
                                Color(.sRGB, red: 0.25, green: 0.5, blue: 0.75, opacity: 0.75),
                                Color(.sRGB, red: 0.75, green: 0.25, blue: 0.5, opacity: 0.5)
                            ])
                            let shading: GraphicsContext.Shading
                            switch (group - 1) / 56 {
                            case 0: shading = .linearGradient(gradient, startPoint: CGPoint(x: 4, y: 5),
                                                              endPoint: CGPoint(x: 19, y: 16))
                            case 1: shading = .radialGradient(gradient, center: CGPoint(x: 11, y: 10),
                                                              startRadius: 1, endRadius: 10)
                            default: shading = .conicGradient(gradient, center: CGPoint(x: 11, y: 10),
                                                              angle: .degrees(-43))
                            }
                            sibling.fill(path, with: shading)
                        }
                        let items = try XCTUnwrap(child.recording?.items)
                        XCTAssertEqual(items.count, group == 0 ? 2 : 3)
                        XCTAssertTrue(items[0].clip === items[1].clip)
                        XCTAssertNotNil(items[0].clip)
                        if group != 0 {
                            XCTAssertTrue(items[2] is RBDisplayList.GenericItem<RBCoverage.Primitive, RBFill.Gradient>)
                            if group % 2 == 0 { XCTAssertTrue(items[1].clip === items[2].clip) }
                            else { XCTAssertNil(items[2].clip) }
                        }
                    }
                    if framed {
                        try receiver.drawLayer(in: viewport) { child, _ in try drawRoot(&child) }
                    } else {
                        var recorder = receiver.recordingContext(size: viewport.size)
                        try drawRoot(&recorder)
                        recorder.recording!.moveContents().draw(in: receiver)
                    }
                    receiver.finish()
                    let done = expectation(description: "Blend root completion")
                    commands.addCompletedHandler { _ in done.fulfill() }
                    XCTAssertNoThrow(try commands.commit())
                    wait(for: [done], timeout: 15)
                    let pixels = try readGraphicsRGBA8(receiver.backdrop, device: device, clampsRGBToAlpha: false)
                    let index = group * 16 + scene
                    let expected = reference[index * 2304..<(index + 1) * 2304]
                    let maximum = zip(pixels, expected).map { abs(Int($0) - Int($1)) }.max() ?? 0
                    XCTAssertLessThanOrEqual(maximum, 2, "blend group \(group), scene \(scene), framed \(framed)")
                    print("CUSTOM_PRIMITIVE_GRADIENT group=\(group) scene=\(scene) framed=\(framed) max=\(maximum)")
                    outputs.append(pixels)
                    if let folder = ProcessInfo.processInfo.environment["VUI_CUSTOM_EFFECT_CAPTURE_DIRECTORY"] {
                        let directory = URL(fileURLWithPath: folder)
                        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                        try Data(pixels).write(to: directory.appendingPathComponent("primitive-gradient-\(group)-\(scene)-\(framed).rgba"))
                    }
                }
                XCTAssertTrue(outputs[0] == outputs[1], "blend framed pairing group \(group), scene \(scene)")
            }
        }
    }

    @MainActor
    func testGradientSiblingsKeepCompleteCustomMaskDomains() async throws {
        try await withCustomDevice(checkGradientSiblings)
    }

    private func checkGradientSiblings(_ originalDevice: GraphicsDeviceContext) throws {
        let device: GraphicsDeviceContext
        if ProcessInfo.processInfo.environment["VUI_CUSTOM_BLEND_DISABLE_FLOAT16"] == "1" {
            device = GraphicsDeviceContext(device: GraphicsDeviceFeatureMask(originalDevice.device,
                features: originalDevice.device.features.subtracting([.float16Arithmetic, .float16InputOutput])))
        } else {
            device = originalDevice
        }
        let blends: [GraphicsContext.BlendMode] = [
            .normal, .multiply, .screen, .overlay, .darken, .lighten,
            .colorDodge, .colorBurn, .softLight, .hardLight, .difference, .exclusion,
            .hue, .saturation, .color, .luminosity, .clear, .copy,
            .sourceIn, .sourceOut, .sourceAtop, .destinationOver, .destinationIn,
            .destinationOut, .destinationAtop, .xor, .plusDarker, .plusLighter
        ]
        let url = try XCTUnwrap(Bundle.module.url(forResource: "custom_effect_gradient_sibling", withExtension: "zst"))
        let stream = OutputStream.toMemory()
        guard case .success = decompress(input: InputStream(url: url)!, output: stream, algorithm: .zstd) else {
            return XCTFail("Invalid blend-root reference")
        }
        let reference = try XCTUnwrap(stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data)
        XCTAssertEqual(reference.count, 2704 * 2304)
        for group in 0..<169 {
            for scene in stride(from: 0, to: 16, by: 2) {
                var outputs: [[UInt8]] = []
                for framed in [false, true] {
                    let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
                    let receiver = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                        viewport: viewport, contentOffset: .zero, contentScaleFactor: 1,
                        resolution: viewport.size, commandBuffer: commands))
                    retainedResources = receiver.deviceResources
                    receiver.clear(with: .clear)
                    func drawRoot(_ child: inout GraphicsContext) throws {
                        var sibling = child
                        try self.draw(scene, in: &child)
                        if group != 0 {
                            if group % 2 == 0 { sibling = child }
                            sibling.blendMode = blends[(group - 1) % 56 / 2]
                            sibling.opacity = 0.6
                            var path = Path()
                            path.move(to: CGPoint(x: 4.25, y: 5.5))
                            path.addCurve(to: CGPoint(x: 18.75, y: 15.75),
                                          control1: CGPoint(x: 20.25, y: 3.5),
                                          control2: CGPoint(x: 3.75, y: 18.5))
                            path.addLine(to: CGPoint(x: 6.5, y: 13.25))
                            path.closeSubpath()
                            let gradient = Gradient(colors: [
                                Color(.sRGB, red: 0.25, green: 0.5, blue: 0.75, opacity: 0.75),
                                Color(.sRGB, red: 0.75, green: 0.25, blue: 0.5, opacity: 0.5)
                            ])
                            let shading: GraphicsContext.Shading
                            switch (group - 1) / 56 {
                            case 0: shading = .linearGradient(gradient, startPoint: CGPoint(x: 4, y: 5),
                                                              endPoint: CGPoint(x: 19, y: 16))
                            case 1: shading = .radialGradient(gradient, center: CGPoint(x: 11, y: 10),
                                                              startRadius: 1, endRadius: 10)
                            default: shading = .conicGradient(gradient, center: CGPoint(x: 11, y: 10),
                                                              angle: .degrees(-43))
                            }
                            sibling.fill(path, with: shading)
                        }
                        let items = try XCTUnwrap(child.recording?.items)
                        XCTAssertEqual(items.count, group == 0 ? 2 : 3)
                        XCTAssertTrue(items[0].clip === items[1].clip)
                        XCTAssertNotNil(items[0].clip)
                        if group != 0 {
                            XCTAssertTrue(items[2] is RBDisplayList.GenericItem<RBCoverage.Path, RBFill.Gradient>)
                            if group % 2 == 0 { XCTAssertTrue(items[1].clip === items[2].clip) }
                            else { XCTAssertNil(items[2].clip) }
                        }
                    }
                    if framed {
                        try receiver.drawLayer(in: viewport) { child, _ in try drawRoot(&child) }
                    } else {
                        var recorder = receiver.recordingContext(size: viewport.size)
                        try drawRoot(&recorder)
                        recorder.recording!.moveContents().draw(in: receiver)
                    }
                    receiver.finish()
                    let done = expectation(description: "Blend root completion")
                    commands.addCompletedHandler { _ in done.fulfill() }
                    XCTAssertNoThrow(try commands.commit())
                    wait(for: [done], timeout: 15)
                    let pixels = try readGraphicsRGBA8(receiver.backdrop, device: device, clampsRGBToAlpha: false)
                    let index = group * 16 + scene
                    let expected = reference[index * 2304..<(index + 1) * 2304]
                    let maximum = zip(pixels, expected).map { abs(Int($0) - Int($1)) }.max() ?? 0
                    XCTAssertLessThanOrEqual(maximum, 2, "blend group \(group), scene \(scene), framed \(framed)")
                    print("CUSTOM_GRADIENT_SIBLING group=\(group) scene=\(scene) framed=\(framed) max=\(maximum)")
                    outputs.append(pixels)
                    if let folder = ProcessInfo.processInfo.environment["VUI_CUSTOM_EFFECT_CAPTURE_DIRECTORY"] {
                        let directory = URL(fileURLWithPath: folder)
                        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                        try Data(pixels).write(to: directory.appendingPathComponent("gradient-\(group)-\(scene)-\(framed).rgba"))
                    }
                }
                XCTAssertTrue(outputs[0] == outputs[1], "blend framed pairing group \(group), scene \(scene)")
            }
        }
    }

    @MainActor
    func testColorBurnWithIdenticalDestinationBytes() async throws {
        try await withCustomDevice(checkColorBurn)
    }

    private func checkColorBurn(_ originalDevice: GraphicsDeviceContext) throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "custom_effect_blend_precision", withExtension: "zst"))
        let stream = OutputStream.toMemory()
        guard case .success = decompress(input: InputStream(url: url)!, output: stream, algorithm: .zstd) else {
            return XCTFail("Invalid blend precision reference")
        }
        let reference = try XCTUnwrap(stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data)
        XCTAssertEqual(reference.count, 6 * 2 * 2304)
        var paired: [String: [UInt8]] = [:]
        for disableHalf in [false, true] {
            let device: GraphicsDeviceContext
            if disableHalf {
                let mask = GraphicsDeviceFeatureMask(originalDevice.device,
                    features: originalDevice.device.features.subtracting([.float16Arithmetic, .float16InputOutput]))
                device = GraphicsDeviceContext(device: mask)
                device.cachedQueues = originalDevice.cachedQueues.map(mask.wrapping)
            } else {
                device = originalDevice
            }
            for sample in 0..<6 {
                let input = Array(reference[sample * 4608..<sample * 4608 + 2304])
                let expected = Array(reference[sample * 4608 + 2304..<(sample + 1) * 4608])
                for route in 0..<2 {
                    let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
                    let receiver = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                        viewport: viewport, contentOffset: .zero, contentScaleFactor: 1,
                        resolution: viewport.size, commandBuffer: commands))
                    retainedResources = receiver.deviceResources
                    let buffer = try XCTUnwrap(device.device.makeBuffer(length: input.count,
                        storageMode: .shared, cpuCacheMode: .writeCombined))
                    let pointer = try XCTUnwrap(buffer.contents())
                    input.withUnsafeBytes { pointer.copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
                    buffer.flush()
                    let uploaded = try XCTUnwrap(device.device.makeTexture(descriptor: .init(
                        textureType: .type2D, pixelFormat: .rgba8Unorm, width: 24, height: 24,
                        usage: [.copyDestination, .sampled])))
                    let copy = try XCTUnwrap(commands.makeCopyCommandEncoder())
                    copy.copy(from: buffer, sourceOffset: .init(offset: 0, imageWidth: 24, imageHeight: 24),
                        to: uploaded, destinationOffset: .init(layer: 0, level: 0, x: 0, y: 0, z: 0),
                        size: .init(width: 24, height: 24, depth: 1))
                    copy.endEncoding()
                    XCTAssertTrue(receiver.drawingBackend.copyTexture(uploaded, to: receiver.backdrop,
                        viewport: viewport, frame: viewport, transform: receiver.viewTransform,
                        textureFrame: viewport))
                    func draw(_ child: inout GraphicsContext) {
                        child.blendMode = .colorBurn
                        child.opacity = 0.6
                        child.fill(Path(CGRect(x: 4.25, y: 5.5, width: 14.5, height: 10.25)),
                            with: .color(.green))
                    }
                    if route == 1 {
                        var recorder = receiver.recordingContext(size: viewport.size)
                        draw(&recorder)
                        recorder.recording!.moveContents().draw(in: receiver)
                    }
                    receiver.finish()
                    let done = expectation(description: "Fixed destination blend completion")
                    commands.addCompletedHandler { _ in done.fulfill() }
                    XCTAssertNoThrow(try commands.commit())
                    wait(for: [done], timeout: 15)
                    let pixels = try readGraphicsRGBA8(receiver.backdrop, device: device, clampsRGBToAlpha: false)
                    let maximum = zip(pixels, route == 0 ? input : expected).map { abs(Int($0) - Int($1)) }.max() ?? 0
                    XCTAssertLessThanOrEqual(maximum, route == 0 ? 0 : 2,
                        "fixed destination sample \(sample), route \(route), Float \(disableHalf)")
                    let key = "\(sample)-\(route)"
                    if disableHalf { XCTAssertTrue(paired[key] == pixels, "Half/Float fixed destination \(key)") }
                    else { paired[key] = pixels }
                    print("CUSTOM_BLEND_FIXED sample=\(sample) route=\(route) float=\(disableHalf) max=\(maximum)")
                    if let folder = ProcessInfo.processInfo.environment["VUI_CUSTOM_EFFECT_CAPTURE_DIRECTORY"] {
                        let directory = URL(fileURLWithPath: folder)
                        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                        try Data(pixels).write(to: directory.appendingPathComponent("fixed-\(sample)-\(route)-\(disableHalf).rgba"))
                    }
                }
            }
        }
    }

    private func checkMixedBlendRoot(_ blend: GraphicsContext.BlendMode, reference resource: String,
                                    prefix: String, device originalDevice: GraphicsDeviceContext) throws {
        let device: GraphicsDeviceContext
        if ProcessInfo.processInfo.environment["VUI_CUSTOM_BLEND_DISABLE_FLOAT16"] == "1" {
            device = GraphicsDeviceContext(device: GraphicsDeviceFeatureMask(originalDevice.device,
                features: originalDevice.device.features.subtracting([.float16Arithmetic, .float16InputOutput])))
        } else {
            device = originalDevice
        }
        let url = try XCTUnwrap(Bundle.module.url(forResource: resource, withExtension: "zst"))
        let stream = OutputStream.toMemory()
        guard case .success = decompress(input: InputStream(url: url)!, output: stream, algorithm: .zstd) else {
            return XCTFail("Invalid mixed-root reference")
        }
        let reference = try XCTUnwrap(stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data)
        XCTAssertEqual(reference.count, 48 * 2304)
        for scene in stride(from: 0, to: 16, by: 2) {
            var normal: [[UInt8]] = []
            for variant in 0..<3 {
                var outputs: [[UInt8]] = []
                for framed in [false, true] {
                    let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
                    let receiver = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                        viewport: viewport, contentOffset: .zero, contentScaleFactor: 1,
                        resolution: viewport.size, commandBuffer: commands))
                    retainedResources = receiver.deviceResources
                    receiver.clear(with: .clear)
                    func drawMixed(_ child: inout GraphicsContext) throws {
                        var sibling = child
                        try self.draw(scene, in: &child)
                        sibling.blendMode = variant == 0 ? .normal : blend
                        sibling.opacity = variant == 2 ? 0.6 : 1
                        let rect = variant == 2 ? CGRect(x: 4.25, y: 5.5, width: 14.5, height: 10.25) :
                            CGRect(x: 22, y: 22, width: 1, height: 1)
                        sibling.fill(Path(rect), with: .color(.green), style: .init(antialiased: variant == 2))
                        let items = try XCTUnwrap(child.recording?.items)
                        XCTAssertEqual(items.count, 3)
                        XCTAssertTrue(items[0].clip === items[1].clip)
                        XCTAssertNotNil(items[0].clip)
                        XCTAssertNil(items[2].clip)
                    }
                    if framed {
                        try receiver.drawLayer(in: viewport) { child, _ in try drawMixed(&child) }
                    } else {
                        var recorder = receiver.recordingContext(size: viewport.size)
                        try drawMixed(&recorder)
                        recorder.recording!.moveContents().draw(in: receiver)
                    }
                    receiver.finish()
                    let done = expectation(description: "Mixed Custom root completion")
                    commands.addCompletedHandler { _ in done.fulfill() }
                    XCTAssertNoThrow(try commands.commit())
                    wait(for: [done], timeout: 15)
                    let pixels = try readGraphicsRGBA8(receiver.backdrop, device: device, clampsRGBToAlpha: false)
                    let index = scene + (variant == 2 ? 24 : 0)
                    let expected = reference[index * 2304..<(index + 1) * 2304]
                    let maximum = zip(pixels, expected).map { abs(Int($0) - Int($1)) }.max() ?? 0
                    XCTAssertLessThanOrEqual(maximum, 2, "\(prefix) scene \(scene), variant \(variant), framed \(framed)")
                    print("CUSTOM_\(prefix.uppercased()) scene=\(scene) variant=\(variant) framed=\(framed) max=\(maximum)")
                    outputs.append(pixels)
                    if let folder = ProcessInfo.processInfo.environment["VUI_CUSTOM_EFFECT_CAPTURE_DIRECTORY"] {
                        let directory = URL(fileURLWithPath: folder)
                        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                        try Data(pixels).write(to: directory.appendingPathComponent("\(prefix)-\(scene)-\(variant)-\(framed).rgba"))
                    }
                }
                XCTAssertEqual(outputs[0], outputs[1], "mixed framed pairing scene \(scene), variant \(variant)")
                if variant == 0 { normal = outputs }
                if variant == 1 {
                    for (expected, actual) in zip(normal, outputs) {
                        XCTAssertTrue(expected == actual, "unrelated sibling changed mask scene \(scene)")
                    }
                }
            }
        }
    }

    @MainActor
    func testImageCallbacksPublishOneRecordedBatchBeforeRasterization() async throws {
        try await withCustomDevice(checkImageCallbacks)
    }

    private func checkImageCallbacks(_ device: GraphicsDeviceContext) throws {
        let queue = try XCTUnwrap(device.renderQueue())
        retainedResources = try XCTUnwrap(RenderDeviceResources.sharedInstance(commandQueue: queue))
        let renderDevice = RBDevice.sharedDevice(queue.device)
        let source = GraphicsContext(recording: RBDisplayList(viewport: viewport), environment: .init(),
            inputs: .init(sceneResources: SceneResources(), viewport: viewport,
                          contentScaleFactor: 1, resourceCommandQueue: queue,
                          renderDevice: renderDevice))
        let url = try XCTUnwrap(Bundle.module.url(forResource: "custom_effect_task", withExtension: "zst"))
        let stream = OutputStream.toMemory()
        guard case .success = decompress(input: InputStream(url: url)!, output: stream, algorithm: .zstd) else {
            return XCTFail("Invalid reference")
        }
        let reference = try XCTUnwrap(stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data)
        for scene in stride(from: 0, to: 16, by: 2) {
            var outputs: [[UInt8]] = []
            for generated in [false, true] {
                weak var callbackStorage: GraphicsContext.Storage?
                let callback: (inout GraphicsContext) -> Void = { context in
                    callbackStorage = context.storage
                    XCTAssertNil(context.storage.backend)
                    XCTAssertNotNil(context.recording)
                    do {
                        try self.draw(scene, in: &context)
                    } catch {
                        XCTFail("Cannot record custom effect: \(error)")
                    }
                    XCTAssertEqual(context.recording?.items.count, 2)
                }
                let image = try XCTUnwrap(generated ? source.renderImage(size: viewport.size, renderer: callback) :
                    source.rasterizeImage(size: viewport.size, imageScale: 1, prefersMask: false, renderer: callback))
                XCTAssertNil(callbackStorage)
                // Join the asynchronous producer before ordering the GPU readback.
                renderDevice.rbDevice.withQueueContext {}
                let completion = try XCTUnwrap(queue.makeCommandBuffer())
                let done = expectation(description: "Recorded image production")
                completion.addCompletedHandler { _ in done.fulfill() }
                XCTAssertNoThrow(try completion.commit())
                wait(for: [done], timeout: 15)
                let texture = try XCTUnwrap(image.texture, "scene \(scene), generated \(generated)")
                let pixels = try readGraphicsRGBA8(texture, device: device, clampsRGBToAlpha: false)
                let expected = reference[scene * 2304..<(scene + 1) * 2304]
                XCTAssertEqual(pixels.count, expected.count)
                let maximum = zip(pixels, expected).map { abs(Int($0) - Int($1)) }.max() ?? 0
                XCTAssertLessThanOrEqual(maximum, 2, "scene \(scene), generated \(generated)")
                outputs.append(pixels)
                if let folder = ProcessInfo.processInfo.environment["VUI_RECORDED_IMAGE_CAPTURE_DIRECTORY"] {
                    let directory = URL(fileURLWithPath: folder)
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    try Data(pixels).write(to: directory.appendingPathComponent("\(scene)-\(generated).rgba"))
                }
            }
            XCTAssertEqual(outputs[0], outputs[1], "image producer scene \(scene)")
        }
    }
}
