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

    func testCustomEffectMaskAndReplay() throws {
        let device = try makeGraphicsTestDeviceContext()
        let url = try XCTUnwrap(Bundle.module.url(forResource: "custom_effect_task", withExtension: "zst"))
        let stream = OutputStream.toMemory()
        guard case .success = decompress(input: InputStream(url: url)!, output: stream, algorithm: .zstd) else {
            return XCTFail("Invalid reference")
        }
        let reference = try XCTUnwrap(stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data)
        XCTAssertEqual(reference.count, 24 * 2304)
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
                        XCTAssertTrue(context.drawPreparedRoot(root, recordsContentBounds: false), "typed scene \(scene)")
                    } else { contents.draw(in: context) }
                    withExtendedLifetime(contents) {}
                }
                context.finish()
                let done = expectation(description: "Custom effect GPU completion")
                commands.addCompletedHandler { _ in done.fulfill() }
                XCTAssertTrue(commands.commit())
                wait(for: [done], timeout: 15)
                let pixels = try readGraphicsRGBA8(context.backdrop, device: device, clampsRGBToAlpha: false)
                let nativeScene = scene + (transport == 0 ? 0 : 1)
                let expected = reference[nativeScene * 2304..<(nativeScene + 1) * 2304]
                let maximum = zip(pixels, expected).map { abs(Int($0) - Int($1)) }.max() ?? 0
                XCTAssertLessThanOrEqual(maximum, 2, "scene \(scene), transport \(transport)")
                print("CUSTOM_EFFECT scene=\(scene) transport=\(transport) max=\(maximum)")
                outputs.append(pixels)
                if let folder = ProcessInfo.processInfo.environment["VUI_CUSTOM_EFFECT_CAPTURE_DIRECTORY"] {
                    let directory = URL(fileURLWithPath: folder)
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    try Data(pixels).write(to: directory.appendingPathComponent("\(scene)-\(transport).rgba"))
                }
            }
            for output in outputs.dropFirst() { XCTAssertTrue(outputs[0] == output, "transport scene \(scene)") }
        }
    }

    func testImageCallbacksPublishOneRecordedBatchBeforeRasterization() throws {
        let device = try makeGraphicsTestDeviceContext()
        let queue = try XCTUnwrap(device.renderQueue())
        retainedResources = try XCTUnwrap(RenderDeviceResources.sharedInstance(commandQueue: queue))
        let source = GraphicsContext(recording: RBDisplayList(viewport: viewport), environment: .init(),
            inputs: .init(sceneResources: SceneResources(), viewport: viewport,
                          contentScaleFactor: 1, resourceCommandQueue: queue))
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
                let completion = try XCTUnwrap(queue.makeCommandBuffer())
                let done = expectation(description: "Recorded image production")
                completion.addCompletedHandler { _ in done.fulfill() }
                XCTAssertTrue(completion.commit())
                wait(for: [done], timeout: 15)
                let pixels = try readGraphicsRGBA8(try XCTUnwrap(image.texture), device: device, clampsRGBToAlpha: false)
                let expected = reference[scene * 2304..<(scene + 1) * 2304]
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
