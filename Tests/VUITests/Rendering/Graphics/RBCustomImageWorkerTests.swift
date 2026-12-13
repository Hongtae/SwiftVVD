import Foundation
import Dispatch
import Synchronization
import XCTest
@testable import VVD
@testable import VUI

private final class WorkerImageDevice: GraphicsDeviceFeatureMask, @unchecked Sendable {
    let imageBindings = Mutex<[ObjectIdentifier]>([])
    override func didSetTextures(_ textures: [Texture?], binding: Int) {
        let ids = textures.compactMap { texture -> ObjectIdentifier? in
            guard let texture, texture.width == 16, texture.height == 16 else { return nil }
            return ObjectIdentifier(Self.unwrappedTexture(texture))
        }
        imageBindings.withLock { $0.append(contentsOf: ids) }
    }
}

final class RBCustomImageWorkerTests: XCTestCase {
    private final class RetirementCompletion {
        let done: DispatchSemaphore
        init(_ done: DispatchSemaphore) { self.done = done }
        deinit { done.signal() }
    }

    private final class WeakResource {
        weak var resource: RBTexture?
        init(_ resource: RBTexture) { self.resource = resource }
    }

    private final class TableReceiving: @unchecked Sendable {
        let rows = Mutex<[[String: Int]]>([])
        let entered = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let collected = DispatchSemaphore(value: 0)
        weak var library: RBFunctionLibrary?
        var functions: [WeakFunction] = []
    }

    private final class WeakFunction {
        weak var value: RBFunction?
        init(_ value: RBFunction) { self.value = value }
    }

    private func complete(_ commands: CommandBuffer) throws {
        let done = DispatchSemaphore(value: 0)
        let error = Mutex<CommandBufferError?>(nil)
        commands.addCompletedHandler { _, failure in
            error.withLock { $0 = failure }
            done.signal()
        }
        try commands.commit()
        XCTAssertEqual(done.wait(timeout: .now() + 15), .success)
        XCTAssertNil(error.withLock { $0 })
    }

    private func source(_ queue: CommandQueue, color: [UInt8], size: Int = 16) throws -> Texture {
        let texture = try XCTUnwrap(queue.device.makeTexture(descriptor: .init(textureType: .type2D,
            pixelFormat: .rgba8Unorm, width: size, height: size,
            usage: [.sampled, .copyDestination])))
        let staging = try XCTUnwrap(queue.device.makeBuffer(length: 256 * size, storageMode: .shared,
                                                           cpuCacheMode: .writeCombined))
        let pointer = try XCTUnwrap(staging.contents())
        pointer.initializeMemory(as: UInt8.self, repeating: 0, count: staging.length)
        for y in 0..<size {
            for x in 0..<size {
                color.withUnsafeBytes {
                    pointer.advanced(by: y * 256 + x * 4).copyMemory(from: $0.baseAddress!, byteCount: 4)
                }
            }
        }
        staging.flush()
        let commands = try XCTUnwrap(queue.makeCommandBuffer())
        let encoder = try XCTUnwrap(commands.makeCopyCommandEncoder())
        encoder.copy(from: staging, sourceOffset: .init(offset: 0, imageWidth: 64, imageHeight: size),
                     to: texture, destinationOffset: .init(layer: 0, level: 0, x: 0, y: 0, z: 0),
                     size: .init(width: size, height: size, depth: 1))
        encoder.endEncoding()
        try complete(commands)
        return texture
    }

    // Construct the escaping observer outside the test's MainActor scope: the
    // real command consumes it on Encoder, alongside the original operation.
    private func observing(_ original: RBRenderQueue.Operation, frame: RBRenderFrame,
                           received: TableReceiving) -> RBRenderQueue.Operation {
        .init(bounds: original.bounds, state: original.state,
            scissor: original.scissor, indexBufferID: original.indexBufferID, buffers: original.buffers,
            read: original.read, write: original.write, flags: original.flags,
            stencil: original.stencil, stencilReference: original.stencilReference,
            textures: original.textures, encode: { [unowned frame] state in
                received.rows.withLock { $0.append([
                    "functions": state.functions!.count, "textures": state.textures!.count,
                    "currentFunctions": frame.functionSnapshot.count,
                    "currentTextures": frame.textureSnapshot.count]) }
                XCTAssertTrue(state.function(at: 1) === frame.functionSnapshot[1]?.takeUnretainedValue())
                XCTAssertTrue(state.texture(at: 1) === RBRenderQueue.EncoderState(
                    device: frame.device, textures: frame.textureSnapshot).texture(at: 1))
                received.entered.signal()
                received.release.wait()
                try original.encode(state)
            })
    }

    @inline(never)
    private func collectAfterEncoding(_ frame: RBRenderFrame, source: RBCustomShader.Library,
                                     receiving: TableReceiving) throws {
        let device = frame.device
        let library = try XCTUnwrap(device.functionLibraries[source.identifier]?.library)
        receiving.library = library
        let old = RBDevice.Device.currentAge &- 1201
        for index in 1..<frame.functionSnapshot.count {
            let function = try XCTUnwrap(frame.functionSnapshot[index]).takeUnretainedValue()
            receiving.functions.append(WeakFunction(function))
            // Supply the existing collector's eligible age predicate. No GPU
            // completion or source/protection state is manufactured here.
            function.setFrameID(frame.frameID &+ 1, age: old)
        }
        library.setFrameID(frame.frameID, age: old)
        device.requestBufferCollection()
        device.queue.async { receiving.collected.signal() }
    }

    @MainActor
    func testCustomDrawReceivesCapturedTablesAfterLateTextureAndFunctionGrowth() async throws {
        try await withGraphicsTestDeviceContext { context in
            let queue = try XCTUnwrap(context.renderQueue())
            let owner = RBDevice(device: context.device)
            let device = owner.rbDevice
            let resources = try XCTUnwrap(RenderDeviceResources.sharedInstance(
                commandQueue: queue, renderDevice: device))
            let url = try XCTUnwrap(Bundle.module.url(forResource: "frame_late_tables", withExtension: "spv"))
            let library = ShaderLibrary(url: url)
            let shaders = try (0..<32).map { index in
                let image = try source(queue, color: [UInt8(index * 7), UInt8(index * 5), UInt8(index * 3), 255], size: 1)
                return Shader(function: ShaderFunction(library: library, name: "table_\(index)"),
                    arguments: [.floatArray(Array(repeating: Float(index + 1) / 64, count: 262144)),
                                .image(VUI.Image(decorative: image, scale: 1))])
                    .makeRBShader(in: EnvironmentValues())
            }
            let width = 1056
            let pitch = (width * 4 + 255) & ~255
            for lateGrowth in [false, true] {
                if lateGrowth {
                    _ = try RBFunctionLibrary.compileShader(device: device,
                        closure: shaders[0].closure, usage: .shapeStyle)
                }
                let commands = try XCTUnwrap(queue.makeCommandBuffer())
                let frame = RBRenderFrame(device: device, commandBuffer: commands)
                let arena = RenderUploadBufferArena(frame: frame)
                let target = try XCTUnwrap(context.device.makeTexture(descriptor: .init(textureType: .type2D,
                    pixelFormat: .rgba8Unorm, width: width, height: width,
                    usage: [.renderTarget, .sampled, .copySource])))
                let pass = try XCTUnwrap(RBRenderPass(frame: frame, commandBuffer: commands,
                    backdrop: target, viewport: CGRect(x: 0, y: 0, width: width, height: width),
                    deviceResources: resources, uploadBufferArena: arena, initialState: .clear))
                let indexBuffer = try XCTUnwrap(context.device.makeBuffer(length: 12, storageMode: .shared,
                                                                         cpuCacheMode: .writeCombined))
                let indexResource = try XCTUnwrap(RBBuffer(buffer: indexBuffer))
                [UInt16](arrayLiteral: 0, 1, 2, 0, 2, 3).withUnsafeBytes {
                    indexResource.contents.copyMemory(from: $0.baseAddress!, byteCount: $0.count)
                }
                indexBuffer.flush()
                let indices = [(region: RBBufferRegion(resource: indexResource, offset: 0, size: 12), count: 6)]
                let params = RBRenderParams(frame: frame, commandBuffer: commands,
                    deviceResources: resources, uploadBufferArena: arena, format: .rgba8Unorm,
                    size: SIMD2(Int32(width), Int32(width)))
                let images = frame.withQueueContext { shaders.map { $0.closure.prepare(params) } }
                func draw(_ index: Int, x: Int) -> [RBRenderQueue.Operation] {
                    let rectangle = CGRect(x: x, y: 0, width: 1, height: width)
                    return frame.makeCustomShaderDraw(.init(
                        target: .task(pass),
                        deviceResources: resources,
                        uploadBufferArena: arena,
                        paint: .init(
                            closure: shaders[index].closure,
                            dithersColor: false,
                            usage: .shapeStyle,
                            preparedImages: images[index]),
                        geometry: .init(
                            boundingRect: rectangle,
                            vertices: pass.planeVertices(rectangle, transform: pass.pixelToClip, color: SIMD4(repeating: 1)),
                            primitiveIndexDraws: indices),
                        sourceTexture: nil,
                        stencil: .ignore,
                        blendState: .opaque)).operations
                }
                let received = TableReceiving()
                defer { received.release.signal() }
                let entered = DispatchSemaphore(value: 0)
                let release = DispatchSemaphore(value: 0)
                try frame.withQueueContext {
                    for operation in draw(0, x: 0) { pass.draw(operation) }
                    for x in 1..<1024 {
                        XCTAssertTrue(pass.fill(SIMD4(repeating: 1),
                                                bounds: RBBounds(RBRect(CGRect(x: x, y: 0, width: 1, height: width)))))
                    }
                    let first = try XCTUnwrap(pass.queue)
                    XCTAssertEqual(first.operations.count, 1024)
                    let original = try XCTUnwrap(first.operations.first)
                    first.operations[0] = observing(original, frame: frame, received: received)
                    let preparedTail: [[RBRenderQueue.Operation]]? = lateGrowth ? nil :
                        (0..<32).map { draw($0, x: 1024 + $0) }
                    // Hold Encoder only within this single producer scope. A
                    // Device collector cannot enter between gate installation
                    // and release and wait on the same Encoder.
                    device.encoderQueue.async {
                        entered.signal()
                        release.wait()
                    }
                    defer { release.signal() }
                    XCTAssertEqual(entered.wait(timeout: .now() + 5), .success)
                    for index in 0..<32 {
                        let operations = preparedTail?[index] ?? draw(index, x: 1024 + index)
                        XCTAssertEqual(operations.count, 1)
                        for operation in operations { pass.draw(operation) }
                        if index == 0 {
                            let data = try XCTUnwrap(first.encoderData)
                            XCTAssertEqual(data.functions.count, lateGrowth ? 2 : 33)
                            XCTAssertEqual(data.textures.count, lateGrowth ? 2 : 33)
                        }
                    }
                    XCTAssertTrue(frame.encodesAsynchronously)
                    XCTAssertEqual(frame.functionSnapshot.count, 33)
                    XCTAssertEqual(frame.textureSnapshot.count, 33)
                    XCTAssertTrue(received.rows.withLock { $0.isEmpty })
                    pass.finish()
                    try collectAfterEncoding(frame, source: library.rbLibrary.library, receiving: received)
                }
                XCTAssertEqual(received.entered.wait(timeout: .now() + 5), .success)
                XCTAssertEqual(received.collected.wait(timeout: .now() + 0.1), .timedOut,
                               "Collection must wait for the actual Custom receiver before retiring its borrowed Functions")
                XCTAssertEqual(received.functions.count, 32)
                XCTAssertTrue(received.functions.allSatisfy { $0.value != nil })
                XCTAssertNotNil(received.library)
                received.release.signal()
                frame.endEncoding()
                XCTAssertEqual(received.collected.wait(timeout: .now() + 5), .success)
                let survivors = received.functions.compactMap(\.value)
                XCTAssertEqual(survivors.count, lateGrowth ? 1 : 0)
                XCTAssertTrue(survivors.allSatisfy(\.isProtected))
                if lateGrowth {
                    XCTAssertNotNil(received.functions[0].value)
                    XCTAssertNotNil(received.library)
                } else {
                    XCTAssertNil(received.library)
                }
                XCTAssertFalse(frame.hasInvalidResults)
                let rows = received.rows.withLock { $0 }
                XCTAssertEqual(rows, [["functions": lateGrowth ? 2 : 33, "textures": lateGrowth ? 2 : 33,
                                      "currentFunctions": 33, "currentTextures": 33]])
                let output = try XCTUnwrap(context.device.makeBuffer(length: pitch * width + 4096,
                    storageMode: .shared, cpuCacheMode: .defaultCache))
                let pointer = try XCTUnwrap(output.contents())
                pointer.initializeMemory(as: UInt8.self, repeating: 0, count: output.length)
                output.flush()
                let copy = try XCTUnwrap(commands.makeCopyCommandEncoder())
                copy.copy(from: target, sourceOffset: .init(layer: 0, level: 0, x: 0, y: 0, z: 0),
                    to: output, destinationOffset: .init(offset: 0, imageWidth: pitch / 4, imageHeight: width),
                    size: .init(width: width, height: width, depth: 1))
                copy.endEncoding()
                try complete(commands)
                var row = [UInt8](arrayLiteral: 4, 4, 0, 255) + Array(repeating: UInt8(255), count: 1023 * 4)
                for index in 0..<32 {
                    let value = UInt8((Double(index + 1) * 255 / 64).rounded(.toNearestOrEven))
                    row.append(contentsOf: [value, value, UInt8(index * 3), 255])
                }
                var expected = Data(count: output.length)
                expected.withUnsafeMutableBytes { bytes in
                    row.withUnsafeBytes { source in
                        for y in 0..<width {
                            bytes.baseAddress!.advanced(by: y * pitch).copyMemory(from: source.baseAddress!, byteCount: source.count)
                        }
                    }
                }
                let actual = Data(bytes: pointer, count: output.length)
                XCTAssertEqual(actual, expected)
                if let path = ProcessInfo.processInfo.environment["VUI_LATE_TABLES_CAPTURE_DIRECTORY"] {
                    let root = URL(fileURLWithPath: path)
                    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                    try actual.write(to: root.appendingPathComponent("late-\(lateGrowth).rgba"))
                    try JSONSerialization.data(withJSONObject: ["lateGrowth": lateGrowth, "pitch": pitch,
                        "width": width, "height": width, "receiving": rows,
                        "collection": ["retainedDuringEncoding": received.functions.count,
                                       "protectedSurvivors": survivors.count,
                                       "ordinaryRetiredAfterDrain": received.functions.count - survivors.count,
                                       "libraryRetiredAfterDrain": received.library == nil,
                                       "waitedForActualEncoder": true]], options: [.prettyPrinted, .sortedKeys])
                        .write(to: root.appendingPathComponent("late-\(lateGrowth).json"))
                }
                withExtendedLifetime((images, frame, arena, pass)) {}
            }
            withExtendedLifetime((library, shaders, owner)) {}
        }
    }

    @inline(never)
    private func prepareDraws(_ count: Int, frame: RBRenderFrame, pass: RBRenderPass,
                        resources: RenderDeviceResources, arena: RenderUploadBufferArena,
                        commands: CommandBuffer, shaderURL: URL) throws -> (ids: [ObjectIdentifier], sources: [RBCustomShader.Closure], operations: [RBRenderQueue.Operation]) {
        let library = ShaderLibrary(url: shaderURL)
        var ids: [ObjectIdentifier] = []
        // A real recording retains these sources through Encoder consumption.
        // Prepared RBTexture.Owner values remain local to this preparation.
        var sources: [RBCustomShader.Closure] = []
        var operations: [RBRenderQueue.Operation] = []
        let indices: [UInt16] = [0, 1, 2, 0, 2, 3]
        let indexBuffer = try XCTUnwrap(commands.device.makeBuffer(length: 12, storageMode: .shared,
                                                                  cpuCacheMode: .writeCombined))
        let indexResource = try XCTUnwrap(RBBuffer(buffer: indexBuffer))
        indices.withUnsafeBytes { indexResource.contents.copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
        indexBuffer.flush()
        let index = (region: RBBufferRegion(resource: indexResource, offset: 0, size: 12), count: 6)
        for (variant, color) in [[UInt8](arrayLiteral: 0, 255, 0, 255), [0, 0, 255, 255]].enumerated() {
            let source = try source(commands.commandQueue, color: color)
            ids.append(ObjectIdentifier(GraphicsDeviceFeatureMask.unwrappedTexture(source)))
            let shader = Shader(function: ShaderFunction(library: library, name: "custom_image"),
                arguments: [.image(VUI.Image(decorative: source, scale: 1))])
                .makeRBShader(in: EnvironmentValues())
            let params = RBRenderParams(frame: frame, commandBuffer: commands,
                deviceResources: resources, uploadBufferArena: arena,
                format: .rgba8Unorm, size: SIMD2(Int32(count + 16), 32))
            sources.append(shader.closure)
            let images = frame.withQueueContext { shader.closure.prepare(params) }
            XCTAssertEqual(images.count, 1)
            for column in 0..<(variant == 0 ? count : 1) {
                let rectangle = variant == 0 ? CGRect(x: column + 8, y: 10, width: 1, height: 12) :
                    CGRect(x: 2, y: 2, width: 2, height: 2)
                let vertices = pass.planeVertices(rectangle, transform: pass.pixelToClip,
                                                 color: SIMD4(repeating: 1))
                let draw = frame.makeCustomShaderDraw(.init(
                    target: .task(pass),
                    deviceResources: resources,
                    uploadBufferArena: arena,
                    paint: .init(
                        closure: shader.closure,
                        dithersColor: false,
                        usage: .shapeStyle,
                        preparedImages: images),
                    geometry: .init(
                        boundingRect: rectangle,
                        vertices: vertices,
                        primitiveIndexDraws: [index]),
                    sourceTexture: nil,
                    stencil: .ignore,
                    blendState: .opaque))
                operations.append(contentsOf: draw.operations)
            }
        }
        return (ids, sources, operations)
    }

    @MainActor
    func testPreparedImagesSurviveDeferredBindingAfterCacheOwnerRetirement() async throws {
        try await withGraphicsTestDeviceContext { context in
            let gpu = WorkerImageDevice(context.device, features: context.device.features)
            let queue = try XCTUnwrap(gpu.makeCommandQueue(flags: .render))
            let owner = RBDevice(device: gpu)
            let resources = try XCTUnwrap(RenderDeviceResources.sharedInstance(
                commandQueue: queue, renderDevice: owner.rbDevice))
            let bundleURL = Bundle.module.bundleURL.deletingLastPathComponent().appendingPathComponent(
                Bundle.module.bundleURL.lastPathComponent.replacingOccurrences(of: "VUITests", with: "VUI"))
            let bundle = try XCTUnwrap(Bundle(url: bundleURL))
            let url = try XCTUnwrap(bundle.url(forResource: "custom_image.frag", withExtension: "spv", subdirectory: "SPIRV"))
            for count in [8, 1025] {
                gpu.imageBindings.withLock { $0.removeAll() }
                var commands: CommandBuffer? = try XCTUnwrap(queue.makeCommandBuffer())
                var frame: RBRenderFrame? = RBRenderFrame(device: owner.rbDevice, commandBuffer: commands!)
                var arena: RenderUploadBufferArena? = RenderUploadBufferArena(frame: frame!)
                let width = count + 16
                let pitch = (width * 4 + 255) & ~255
                let target = try XCTUnwrap(gpu.makeTexture(descriptor: .init(textureType: .type2D,
                    pixelFormat: .rgba8Unorm, width: width, height: 32, usage: [.renderTarget, .sampled, .copySource])))
                var pass: RBRenderPass? = try XCTUnwrap(RBRenderPass(frame: frame!, commandBuffer: commands!,
                    backdrop: target, viewport: CGRect(x: 0, y: 0, width: width, height: 32),
                    deviceResources: resources, uploadBufferArena: arena!, initialState: .clear))
                let entered = DispatchSemaphore(value: 0)
                let release = DispatchSemaphore(value: 0)
                defer { release.signal() }
                let recording = try prepareDraws(count, frame: frame!, pass: pass!, resources: resources,
                                     arena: arena!, commands: commands!, shaderURL: url)
                let completedBeforeEviction = frame!.device.completedBufferFrameID
                let watched: [WeakResource] = try frame!.withQueueContext {
                    let table = frame!.textureSnapshot
                    let state = RBRenderQueue.EncoderState(device: frame!.device, textures: table)
                    XCTAssertEqual(table.count, 3)
                    return try (1..<table.count).map { index in
                        let texture = try XCTUnwrap(state.texture(at: UInt32(index)))
                        let cache = try XCTUnwrap(frame!.device.textureCache(texture.texture, create: false))
                        var next = UInt32.max
                        // Force only cache-owner eviction. This test operand
                        // does not publish GPU completion to the Device.
                        XCTAssertTrue(cache.prune(completed: frame!.frameID, recent: .max,
                            expired: .max, nextCollection: &next))
                        XCTAssertEqual(texture.ownerCount, 1)
                        return WeakResource(texture)
                    }
                }
                XCTAssertEqual(frame!.device.completedBufferFrameID, completedBeforeEviction)
                if count > 1024 {
                    owner.rbDevice.encoderQueue.async {
                        entered.signal()
                        release.wait()
                    }
                    XCTAssertEqual(entered.wait(timeout: .now() + 5), .success)
                }
                for operation in recording.operations { pass!.draw(operation) }
                XCTAssertEqual(frame!.encodesAsynchronously, count > 1024)
                if count > 1024 {
                    XCTAssertTrue(gpu.imageBindings.withLock { $0.isEmpty })
                    XCTAssertTrue(watched.allSatisfy { $0.resource != nil })
                }
                release.signal()
                pass!.finish()
                frame!.endEncoding()
                XCTAssertFalse(frame!.hasInvalidResults)
                let bindings = gpu.imageBindings.withLock { $0 }
                XCTAssertEqual(bindings.filter { $0 == recording.ids[0] }.count, count)
                XCTAssertEqual(bindings.filter { $0 == recording.ids[1] }.count, 1)
                pass = nil
                arena = nil
                frame = nil
                XCTAssertTrue(watched.allSatisfy { $0.resource == nil })
                let output = try XCTUnwrap(gpu.makeBuffer(length: pitch * 32 + 4096, storageMode: .shared,
                                                        cpuCacheMode: .defaultCache))
                let pointer = try XCTUnwrap(output.contents())
                pointer.initializeMemory(as: UInt8.self, repeating: 0, count: output.length)
                output.flush()
                let encoder = try XCTUnwrap(commands!.makeCopyCommandEncoder())
                encoder.copy(from: target, sourceOffset: .init(layer: 0, level: 0, x: 0, y: 0, z: 0),
                             to: output, destinationOffset: .init(offset: 0, imageWidth: pitch / 4, imageHeight: 32),
                             size: .init(width: width, height: 32, depth: 1))
                encoder.endEncoding()
                try complete(commands!)
                var expected = Data(count: output.length)
                expected.withUnsafeMutableBytes { bytes in
                    for y in 10..<22 {
                        for x in 8..<(count + 8) {
                            bytes.storeBytes(of: UInt32(0xff00ff00), toByteOffset: y * pitch + x * 4, as: UInt32.self)
                        }
                    }
                    for y in 2..<4 {
                        for x in 2..<4 {
                            bytes.storeBytes(of: UInt32(0xffff0000), toByteOffset: y * pitch + x * 4, as: UInt32.self)
                        }
                    }
                }
                let actual = Data(bytes: pointer, count: output.length)
                XCTAssertEqual(actual, expected)
                if let path = ProcessInfo.processInfo.environment["VUI_CUSTOM_IMAGE_WORKER_CAPTURE_DIRECTORY"] {
                    let root = URL(fileURLWithPath: path)
                    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                    try actual.write(to: root.appendingPathComponent("image-\(count).rgba"))
                    let mapped = bindings.map { recording.ids.firstIndex(of: $0) ?? -1 }
                    XCTAssertFalse(mapped.contains(-1))
                    let metadata: [String: Any] = ["count": count, "pitch": pitch,
                        "asynchronous": count > 1024, "frameTableEntries": 3,
                        "cacheOwnersEvicted": true, "frameOwnersBeforeEncoding": [1, 1],
                        "resourcesRetiredBeforeCommit": watched.allSatisfy { $0.resource == nil },
                        "sourceLeaseRetainedThroughSubmission": true, "bindings": mapped]
                    try JSONSerialization.data(withJSONObject: metadata, options: [.prettyPrinted, .sortedKeys])
                        .write(to: root.appendingPathComponent("image-\(count).json"))
                }
                commands = nil
                withExtendedLifetime(recording.sources) {}
            }
        }
    }

    @inline(never)
    private func originalClipContents(_ scene: Int, in context: GraphicsContext,
                                      retired: DispatchSemaphore) throws -> RBMovedDisplayListContents {
        var recorder = context.recordingContext(size: CGSize(width: 24, height: 24))
        let url = try XCTUnwrap(Bundle.module.url(forResource: "custom_effect_distortion", withExtension: "spv"))
        let shader = Shader(function: ShaderFunction(library: ShaderLibrary(url: url), name: "custom_effect_task"),
                            arguments: [.float2(0.75, -0.5), .float(0.625)])
        recorder.clipToLayer(opacity: 0.61, options: scene & 2 != 0 ? .inverse : []) { child in
            child.opacity = 0.73
            child.translateBy(x: 1.25, y: -0.75)
            child.addFilter(.distortionShader(shader, maxSampleOffset: CGSize(width: 1.5, height: 2.25)))
            child.fill(Path(CGRect(x: 3.25, y: 4.5, width: 10.5, height: 8.25)),
                       with: .color(.red), style: .init(antialiased: false))
        }
        recorder.fill(Path(CGRect(x: 1, y: 2, width: 20, height: 18)), with: .color(.red))
        recorder.fill(Path(CGRect(x: 4, y: 5, width: 15, height: 12)), with: .color(.blue))
        recorder.recording!.builder.heap.ownObject(RetirementCompletion(retired))
        let contents = recorder.recording!.moveContents()
        func discardCommands(_ layer: RBDisplayList.Layer) {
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
        discardCommands(try XCTUnwrap(contents.rootLayer))
        return contents
    }

    @MainActor
    func testPublicLayerClipKeepsSourceThroughDeferredTypedEncoding() async throws {
        try await withGraphicsTestDeviceContext { device in
            let referenceURL = try XCTUnwrap(Bundle.module.url(forResource: "custom_effect_task", withExtension: "zst"))
            let stream = OutputStream.toMemory()
            guard case .success = decompress(input: InputStream(data: try Data(contentsOf: referenceURL)),
                                            output: stream, algorithm: .zstd) else {
                return XCTFail("Invalid original complete clip reference")
            }
            let reference = try XCTUnwrap(stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data)
            XCTAssertEqual(reference.count, 24 * 2304)
            for scene in [0, 2] {
                for deferred in [false, true] {
                    let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(device.renderQueue()?.makeCommandBuffer()))
                    let viewport = CGRect(x: 0, y: 0, width: 24, height: 24)
                    var context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                        viewport: viewport, contentOffset: .zero, contentScaleFactor: 1,
                        resolution: viewport.size, commandBuffer: commands))
                    context.clear(with: .clear)
                    context.finish()
                    let frame = context.drawingBackend.renderFrame
                    if deferred {
                        // Scheduling control only: retain the original clip input
                        // and reference while selecting the existing async branch.
                        let prelude = try XCTUnwrap(RBRenderPass(frame: frame, commandBuffer: commands,
                            backdrop: context.backdrop, viewport: viewport, deviceResources: context.deviceResources,
                            uploadBufferArena: context.uploadBufferArena, initialState: .preserve))
                        for _ in 0..<1025 {
                            prelude.draw(.init(bounds: .zero, state: .zero, scissor: nil,
                                indexBufferID: 0, read: 0, write: 0, encode: { _ in }))
                        }
                        prelude.finish()
                        frame.endEncoding()
                        XCTAssertTrue(frame.encodesAsynchronously)
                    }
                    let sourceRetired = DispatchSemaphore(value: 0)
                    var work: UnsafeSendableBox<(RBMovedDisplayListContents, GraphicsContext)>? =
                        .init((try originalClipContents(scene, in: context, retired: sourceRetired), context))
                    weak var root = work!.value.0.rootLayer
                    weak var sourceOwner = work!.value.0
                    let entered = DispatchSemaphore(value: 0)
                    let release = DispatchSemaphore(value: 0)
                    let returned = DispatchSemaphore(value: 0)
                    let handled = Mutex(false)
                    let worker = DispatchQueue(label: "custom-clip.controller")
                    if deferred {
                        frame.device.encoderQueue.async {
                            entered.signal()
                            release.wait()
                        }
                        XCTAssertEqual(entered.wait(timeout: .now() + 5), .success)
                    }
                    defer { release.signal() }
                    worker.async { [owned = work!] in
                        let context = owned.value.1
                        let result = context.drawPreparedRoot(owned.value.0.rootLayer!, recordsContentBounds: false)
                        handled.withLock { $0 = result == .rendered }
                        withExtendedLifetime(owned.value.0) {}
                        returned.signal()
                    }
                    work = nil
                    if deferred {
                        XCTAssertEqual(returned.wait(timeout: .now() + 0.1), .timedOut)
                        XCTAssertNotNil(root)
                    }
                    release.signal()
                    XCTAssertEqual(returned.wait(timeout: .now() + 15), .success)
                    worker.sync {}
                    XCTAssertTrue(handled.withLock { $0 })
                    XCTAssertNil(sourceOwner)
                    // Contents can hand its graph to a separate retirement
                    // worker. Join Heap cleanup independently of draw return.
                    XCTAssertEqual(sourceRetired.wait(timeout: .now() + 15), .success)
                    XCTAssertNil(root)
                    XCTAssertFalse(frame.hasInvalidResults)
                    XCTAssertEqual(frame.encodesAsynchronously, deferred)
                    context.finish()
                    try complete(commands)
                    let actual = try readGraphicsRGBA8(context.backdrop, device: device, clampsRGBToAlpha: false)
                    let nativeIndex = scene + 1
                    let original = reference[nativeIndex * 2304..<(nativeIndex + 1) * 2304]
                    let maximum = zip(actual, original).reduce(0) { max($0, abs(Int($1.0) - Int($1.1))) }
                    XCTAssertLessThanOrEqual(maximum, 2)
                    if let path = ProcessInfo.processInfo.environment["VUI_CUSTOM_IMAGE_WORKER_CAPTURE_DIRECTORY"] {
                        let folder = URL(fileURLWithPath: path)
                        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                        let name = "clip-\(scene)-\(deferred)"
                        try Data(actual).write(to: folder.appendingPathComponent(name + ".rgba"))
                        let metadata: [String: Any] = ["scene": scene, "nativeIndex": nativeIndex,
                            "deferred": deferred, "sourceRetiredAfterEncoding": root == nil,
                            "sourceIdentityRetired": sourceOwner == nil, "heapCleanupJoined": true,
                            "typed": handled.withLock { $0 }, "nativeMaximum": maximum]
                        try JSONSerialization.data(withJSONObject: metadata, options: [.sortedKeys, .prettyPrinted])
                            .write(to: folder.appendingPathComponent(name + ".json"))
                    }
                }
            }
        }
    }
}
