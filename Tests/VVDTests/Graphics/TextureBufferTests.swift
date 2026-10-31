import Dispatch
import Foundation
import Synchronization
import XCTest
@testable import VVD

#if ENABLE_METAL
import Metal
#endif
#if ENABLE_VULKAN
import Vulkan
#endif

final class TextureBufferTests: XCTestCase {
    @MainActor
    private func withDevice(_ body: (GraphicsDevice) async throws -> Void) async throws {
        let existingTasks = Set(detachedServiceTasks.keys)
        var taskIDs: Set<Foundation.UUID> = []
        weak var releasedDevice: AnyObject?
        var failure: Error?
        do {
            let context = try XCTUnwrap(makeGraphicsDeviceContext(api: .auto))
            releasedDevice = context.device as AnyObject
#if DEBUG || ENABLE_VULKAN
            let deadline = ContinuousClock.now.advanced(by: .seconds(3))
            while Set(detachedServiceTasks.keys).subtracting(existingTasks).isEmpty &&
                  ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            taskIDs = Set(detachedServiceTasks.keys).subtracting(existingTasks)
            XCTAssertFalse(taskIDs.isEmpty)
#endif
            do { try await body(context.device) } catch { failure = error }
        }
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while (releasedDevice != nil || !Set(detachedServiceTasks.keys).isDisjoint(with: taskIDs)) &&
              ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertNil(releasedDevice)
        XCTAssertTrue(Set(detachedServiceTasks.keys).isDisjoint(with: taskIDs))
        if let failure { throw failure }
    }

    private func submit(_ commands: CommandBuffer) throws {
        let completed = DispatchSemaphore(value: 0)
        commands.addCompletedHandler { _ in completed.signal() }
        do {
            try commands.commit()
        } catch {
            XCTFail("GPU submission failed")
            throw NSError(domain: "TextureBufferTests", code: 1)
        }
        let result = completed.wait(timeout: .now() + 30)
        XCTAssertEqual(result, .success)
        if result != .success { throw NSError(domain: "TextureBufferTests", code: 2) }
    }

    // Regenerate with glslc --target-env=vulkan1.3 -O and spirv-val.
    private static let computeSource = """
    #version 450
    layout(local_size_x=8, local_size_y=8) in;
    layout(set=0,binding=0) uniform texture2D image;
    layout(set=0,binding=1) uniform sampler imageSampler;
    layout(set=0,binding=2,std430) buffer Output { vec4 values[]; } result;
    void main() {
        ivec2 point = ivec2(gl_GlobalInvocationID.xy);
        ivec2 size = textureSize(sampler2D(image, imageSampler), 0);
        if (any(greaterThanEqual(point, size))) return;
        result.values[point.y * size.x + point.x] = texelFetch(sampler2D(image, imageSampler), point, 0);
    }
    """
    private static let computeCode = "AwIjBwAGAQALAA0ARgAAAAAAAAARAAIAAQAAABEAAgAyAAAACwAGAAEAAABHTFNMLnN0ZC40NTAAAAAADgADAAAAAAABAAAADwAJAAUAAAAEAAAAbWFpbgAAAAANAAAAFgAAABoAAAAuAAAAEAAGAAQAAAARAAAACAAAAAgAAAABAAAARwAEAA0AAAALAAAAHAAAAEcABAAWAAAAIQAAAAAAAABHAAQAFgAAACIAAAAAAAAARwAEABoAAAAhAAAAAQAAAEcABAAaAAAAIgAAAAAAAABHAAQAKwAAAAYAAAAQAAAARwADACwAAAACAAAASAAFACwAAAAAAAAAIwAAAAAAAABHAAQALgAAACEAAAACAAAARwAEAC4AAAAiAAAAAAAAABMAAgACAAAAIQADAAMAAAACAAAAFQAEAAYAAAAgAAAAAQAAABcABAAHAAAABgAAAAIAAAAVAAQACgAAACAAAAAAAAAAFwAEAAsAAAAKAAAAAwAAACAABAAMAAAAAQAAAAsAAAA7AAQADAAAAA0AAAABAAAAFwAEAA4AAAAKAAAAAgAAABYAAwATAAAAIAAAABkACQAUAAAAEwAAAAEAAAAAAAAAAAAAAAAAAAABAAAAAAAAACAABAAVAAAAAAAAABQAAAA7AAQAFQAAABYAAAAAAAAAGgACABgAAAAgAAQAGQAAAAAAAAAYAAAAOwAEABkAAAAaAAAAAAAAABsAAwAcAAAAFAAAACsABAAGAAAAHgAAAAAAAAAUAAIAIwAAABcABAAkAAAAIwAAAAIAAAAXAAQAKgAAABMAAAAEAAAAHQADACsAAAAqAAAAHgADACwAAAArAAAAIAAEAC0AAAAMAAAALAAAADsABAAtAAAALgAAAAwAAAArAAQACgAAADMAAAAAAAAAIAAEAEAAAAAMAAAAKgAAADYABQACAAAABAAAAAAAAAADAAAA+AACAAUAAAD3AAMARAAAAAAAAAD7AAMAMwAAAEUAAAD4AAIARQAAAD0ABAALAAAADwAAAA0AAABPAAcADgAAABAAAAAPAAAADwAAAAAAAAABAAAAfAAEAAcAAAARAAAAEAAAAD0ABAAUAAAAFwAAABYAAAA9AAQAGAAAABsAAAAaAAAAVgAFABwAAAAdAAAAFwAAABsAAABkAAQAFAAAAB8AAAAdAAAAZwAFAAcAAAAgAAAAHwAAAB4AAACvAAUAJAAAACUAAAARAAAAIAAAAJoABAAjAAAAJgAAACUAAAD3AAMAKAAAAAAAAAD6AAQAJgAAACcAAAAoAAAA+AACACcAAAD5AAIARAAAAPgAAgAoAAAAUQAFAAYAAAAyAAAAEQAAAAEAAABRAAUABgAAADUAAAAgAAAAAAAAAIQABQAGAAAANgAAADIAAAA1AAAAUQAFAAYAAAA4AAAAEQAAAAAAAACAAAUABgAAADkAAAA2AAAAOAAAAD0ABAAUAAAAOgAAABYAAAA9AAQAGAAAADsAAAAaAAAAVgAFABwAAAA8AAAAOgAAADsAAABkAAQAFAAAAD4AAAA8AAAAXwAHACoAAAA/AAAAPgAAABEAAAACAAAAHgAAAEEABgBAAAAAQQAAAC4AAAAeAAAAOQAAAD4AAwBBAAAAPwAAAPkAAgBEAAAA+AACAEQAAAD9AAEAOAABAA=="

    // Regenerate with glslc --target-env=vulkan1.3 -O and spirv-val.
    private static let filteredSource = """
    #version 450
    layout(local_size_x=8, local_size_y=8) in;
    layout(set=0,binding=0) uniform texture2D image;
    layout(set=0,binding=1) uniform sampler imageSampler;
    layout(set=0,binding=2,std430) buffer Output { vec4 values[]; } result;
    void main() {
        ivec2 point = ivec2(gl_GlobalInvocationID.xy);
        ivec2 size = textureSize(sampler2D(image, imageSampler), 0);
        if (any(greaterThanEqual(point, size))) return;
        result.values[point.y * size.x + point.x] = textureLod(sampler2D(image, imageSampler), (vec2(point) + vec2(point.x % 2 == 0 ? 2.0 : -2.0, point.y % 2 == 0 ? 2.0 : -2.0)) / vec2(size), 0.0);
    }
    """

    // Normalized linear sampling reaches both image edges and the zero border.
    private static let filteredCode = "AwIjBwAGAQALAA0AWgAAAAAAAAARAAIAAQAAABEAAgAyAAAACwAGAAEAAABHTFNMLnN0ZC40NTAAAAAADgADAAAAAAABAAAADwAJAAUAAAAEAAAAbWFpbgAAAAANAAAAFgAAABoAAAAuAAAAEAAGAAQAAAARAAAACAAAAAgAAAABAAAARwAEAA0AAAALAAAAHAAAAEcABAAWAAAAIQAAAAAAAABHAAQAFgAAACIAAAAAAAAARwAEABoAAAAhAAAAAQAAAEcABAAaAAAAIgAAAAAAAABHAAQAKwAAAAYAAAAQAAAARwADACwAAAACAAAASAAFACwAAAAAAAAAIwAAAAAAAABHAAQALgAAACEAAAACAAAARwAEAC4AAAAiAAAAAAAAABMAAgACAAAAIQADAAMAAAACAAAAFQAEAAYAAAAgAAAAAQAAABcABAAHAAAABgAAAAIAAAAVAAQACgAAACAAAAAAAAAAFwAEAAsAAAAKAAAAAwAAACAABAAMAAAAAQAAAAsAAAA7AAQADAAAAA0AAAABAAAAFwAEAA4AAAAKAAAAAgAAABYAAwATAAAAIAAAABkACQAUAAAAEwAAAAEAAAAAAAAAAAAAAAAAAAABAAAAAAAAACAABAAVAAAAAAAAABQAAAA7AAQAFQAAABYAAAAAAAAAGgACABgAAAAgAAQAGQAAAAAAAAAYAAAAOwAEABkAAAAaAAAAAAAAABsAAwAcAAAAFAAAACsABAAGAAAAHgAAAAAAAAAUAAIAIwAAABcABAAkAAAAIwAAAAIAAAAXAAQAKgAAABMAAAAEAAAAHQADACsAAAAqAAAAHgADACwAAAArAAAAIAAEAC0AAAAMAAAALAAAADsABAAtAAAALgAAAAwAAAArAAQACgAAADMAAAAAAAAAFwAEAD4AAAATAAAAAgAAACsABAAGAAAAQgAAAAIAAAArAAQAEwAAAEUAAAAAAABAKwAEABMAAABGAAAAAAAAwCsABAATAAAAUgAAAAAAAAAgAAQAVAAAAAwAAAAqAAAANgAFAAIAAAAEAAAAAAAAAAMAAAD4AAIABQAAAPcAAwBYAAAAAAAAAPsAAwAzAAAAWQAAAPgAAgBZAAAAPQAEAAsAAAAPAAAADQAAAE8ABwAOAAAAEAAAAA8AAAAPAAAAAAAAAAEAAAB8AAQABwAAABEAAAAQAAAAPQAEABQAAAAXAAAAFgAAAD0ABAAYAAAAGwAAABoAAABWAAUAHAAAAB0AAAAXAAAAGwAAAGQABAAUAAAAHwAAAB0AAABnAAUABwAAACAAAAAfAAAAHgAAAK8ABQAkAAAAJQAAABEAAAAgAAAAmgAEACMAAAAmAAAAJQAAAPcAAwAoAAAAAAAAAPoABAAmAAAAJwAAACgAAAD4AAIAJwAAAPkAAgBYAAAA+AACACgAAABRAAUABgAAADIAAAARAAAAAQAAAFEABQAGAAAANQAAACAAAAAAAAAAhAAFAAYAAAA2AAAAMgAAADUAAABRAAUABgAAADgAAAARAAAAAAAAAIAABQAGAAAAOQAAADYAAAA4AAAAPQAEABQAAAA6AAAAFgAAAD0ABAAYAAAAOwAAABoAAABWAAUAHAAAADwAAAA6AAAAOwAAAG8ABAA+AAAAPwAAABEAAACLAAUABgAAAEMAAAA4AAAAQgAAAKoABQAjAAAARAAAAEMAAAAeAAAAqQAGABMAAABHAAAARAAAAEUAAABGAAAAiwAFAAYAAABKAAAAMgAAAEIAAACqAAUAIwAAAEsAAABKAAAAHgAAAKkABgATAAAATAAAAEsAAABFAAAARgAAAFAABQA+AAAATQAAAEcAAABMAAAAgQAFAD4AAABOAAAAPwAAAE0AAABvAAQAPgAAAFAAAAAgAAAAiAAFAD4AAABRAAAATgAAAFAAAABYAAcAKgAAAFMAAAA8AAAAUQAAAAIAAABSAAAAQQAGAFQAAABVAAAALgAAAB4AAAA5AAAAPgADAFUAAABTAAAA+QACAFgAAAD4AAIAWAAAAP0AAQA4AAEA"

    private static let combinedSource = """
    #version 450
    layout(local_size_x=8, local_size_y=8) in;
    layout(set=0,binding=0) uniform sampler2D image;
    layout(set=0,binding=1,std430) buffer Output { vec4 values[]; } result;
    void main() {
        ivec2 point = ivec2(gl_GlobalInvocationID.xy);
        ivec2 size = textureSize(image, 0);
        if (any(greaterThanEqual(point, size))) return;
        result.values[point.y * size.x + point.x] = texelFetch(image, point, 0);
    }
    """
    private static let combinedCode = "AwIjBwAGAQALAA0APwAAAAAAAAARAAIAAQAAABEAAgAyAAAACwAGAAEAAABHTFNMLnN0ZC40NTAAAAAADgADAAAAAAABAAAADwAIAAUAAAAEAAAAbWFpbgAAAAANAAAAFwAAACkAAAAQAAYABAAAABEAAAAIAAAACAAAAAEAAABHAAQADQAAAAsAAAAcAAAARwAEABcAAAAhAAAAAAAAAEcABAAXAAAAIgAAAAAAAABHAAQAJgAAAAYAAAAQAAAARwADACcAAAACAAAASAAFACcAAAAAAAAAIwAAAAAAAABHAAQAKQAAACEAAAABAAAARwAEACkAAAAiAAAAAAAAABMAAgACAAAAIQADAAMAAAACAAAAFQAEAAYAAAAgAAAAAQAAABcABAAHAAAABgAAAAIAAAAVAAQACgAAACAAAAAAAAAAFwAEAAsAAAAKAAAAAwAAACAABAAMAAAAAQAAAAsAAAA7AAQADAAAAA0AAAABAAAAFwAEAA4AAAAKAAAAAgAAABYAAwATAAAAIAAAABkACQAUAAAAEwAAAAEAAAAAAAAAAAAAAAAAAAABAAAAAAAAABsAAwAVAAAAFAAAACAABAAWAAAAAAAAABUAAAA7AAQAFgAAABcAAAAAAAAAKwAEAAYAAAAZAAAAAAAAABQAAgAeAAAAFwAEAB8AAAAeAAAAAgAAABcABAAlAAAAEwAAAAQAAAAdAAMAJgAAACUAAAAeAAMAJwAAACYAAAAgAAQAKAAAAAwAAAAnAAAAOwAEACgAAAApAAAADAAAACsABAAKAAAALgAAAAAAAAAgAAQAOQAAAAwAAAAlAAAANgAFAAIAAAAEAAAAAAAAAAMAAAD4AAIABQAAAPcAAwA9AAAAAAAAAPsAAwAuAAAAPgAAAPgAAgA+AAAAPQAEAAsAAAAPAAAADQAAAE8ABwAOAAAAEAAAAA8AAAAPAAAAAAAAAAEAAAB8AAQABwAAABEAAAAQAAAAPQAEABUAAAAYAAAAFwAAAGQABAAUAAAAGgAAABgAAABnAAUABwAAABsAAAAaAAAAGQAAAK8ABQAfAAAAIAAAABEAAAAbAAAAmgAEAB4AAAAhAAAAIAAAAPcAAwAjAAAAAAAAAPoABAAhAAAAIgAAACMAAAD4AAIAIgAAAPkAAgA9AAAA+AACACMAAABRAAUABgAAAC0AAAARAAAAAQAAAFEABQAGAAAAMAAAABsAAAAAAAAAhAAFAAYAAAAxAAAALQAAADAAAABRAAUABgAAADMAAAARAAAAAAAAAIAABQAGAAAANAAAADEAAAAzAAAAPQAEABUAAAA1AAAAFwAAAGQABAAUAAAANwAAADUAAABfAAcAJQAAADgAAAA3AAAAEQAAAAIAAAAZAAAAQQAGADkAAAA6AAAAKQAAABkAAAA0AAAAPgADADoAAAA4AAAA+QACAD0AAAD4AAIAPQAAAP0AAQA4AAEA"


    private static let fragmentSource = """
    #version 450
    layout(set=0,binding=0) uniform texture2D image;
    layout(set=0,binding=1) uniform sampler imageSampler;
    layout(location=0) out vec4 outputColor;
    void main() {
        outputColor = texelFetch(sampler2D(image, imageSampler), ivec2(gl_FragCoord.xy), 0);
    }
    """
    private static let fragmentCode = "AwIjBwAGAQALAA0AHwAAAAAAAAARAAIAAQAAAAsABgABAAAAR0xTTC5zdGQuNDUwAAAAAA4AAwAAAAAAAQAAAA8ACQAEAAAABAAAAG1haW4AAAAACQAAAAwAAAAQAAAAFQAAABAAAwAEAAAABwAAAEcABAAJAAAAHgAAAAAAAABHAAQADAAAACEAAAAAAAAARwAEAAwAAAAiAAAAAAAAAEcABAAQAAAAIQAAAAEAAABHAAQAEAAAACIAAAAAAAAARwAEABUAAAALAAAADwAAABMAAgACAAAAIQADAAMAAAACAAAAFgADAAYAAAAgAAAAFwAEAAcAAAAGAAAABAAAACAABAAIAAAAAwAAAAcAAAA7AAQACAAAAAkAAAADAAAAGQAJAAoAAAAGAAAAAQAAAAAAAAAAAAAAAAAAAAEAAAAAAAAAIAAEAAsAAAAAAAAACgAAADsABAALAAAADAAAAAAAAAAaAAIADgAAACAABAAPAAAAAAAAAA4AAAA7AAQADwAAABAAAAAAAAAAGwADABIAAAAKAAAAIAAEABQAAAABAAAABwAAADsABAAUAAAAFQAAAAEAAAAXAAQAFgAAAAYAAAACAAAAFQAEABkAAAAgAAAAAQAAABcABAAaAAAAGQAAAAIAAAArAAQAGQAAABwAAAAAAAAANgAFAAIAAAAEAAAAAAAAAAMAAAD4AAIABQAAAD0ABAAKAAAADQAAAAwAAAA9AAQADgAAABEAAAAQAAAAVgAFABIAAAATAAAADQAAABEAAAA9AAQABwAAABcAAAAVAAAATwAHABYAAAAYAAAAFwAAABcAAAAAAAAAAQAAAG4ABAAaAAAAGwAAABgAAABkAAQACgAAAB0AAAATAAAAXwAHAAcAAAAeAAAAHQAAABsAAAACAAAAHAAAAD4AAwAJAAAAHgAAAP0AAQA4AAEA"

    private struct Recording {
        let commands: CommandBuffer
        let output: GPUBuffer
        let width: Int
        let height: Int
        let row: Int
        let componentBytes: Int
    }

    private var outputIndex = 0
    private var sourceIndex = 0

    private final class Completion: Sendable {
        let finished = Mutex(false)
    }

    private func export(_ data: Data, role: String, index: Int, metadata: [String: Any]) throws {
        let key = name.contains("testSwizzle") ? "VVD_TEXTURE_SWIZZLE_CAPTURE_DIRECTORY"
            : "VVD_TEXTURE_BUFFER_CAPTURE_DIRECTORY"
        guard let path = ProcessInfo.processInfo.environment[key] else { return }
        let directory = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let range = try XCTUnwrap(name.range(of: "test[A-Za-z0-9_]+", options: .regularExpression))
        let prefix = String(name[range]) + "-" + role + "-" + String(index)
        try data.write(to: directory.appendingPathComponent(prefix + ".bin"))
        try JSONSerialization.data(withJSONObject: metadata, options: [.sortedKeys])
            .write(to: directory.appendingPathComponent(prefix + ".json"))
    }

    private func record(_ texture: Texture, queue: CommandQueue, combined: Bool = false,
                        wait: GPUSemaphore? = nil, waitFirst: Bool = true,
                        filtered: Bool = false, zeroBorder: Bool = false) throws -> Recording {
        let device = queue.device
        let code = try XCTUnwrap(Data(base64Encoded: filtered ? Self.filteredCode : combined ? Self.combinedCode : Self.computeCode))
        let shader = try XCTUnwrap(device.makeShaderModule(from: XCTUnwrap(SPIRVModule(data: code))))
        let pipeline = try XCTUnwrap(device.makeComputePipelineState(descriptor: .init(
            computeFunction: shader.makeFunction(name: "main", stage: .compute))))
        let layout: [ShaderBinding] = combined ? [
            .init(binding: 0, type: .textureSampler, arrayLength: 1),
            .init(binding: 1, type: .storageBuffer, arrayLength: 1)
        ] : [
            .init(binding: 0, type: .texture, arrayLength: 1),
            .init(binding: 1, type: .sampler, arrayLength: 1),
            .init(binding: 2, type: .storageBuffer, arrayLength: 1)
        ]
        let bindings = try XCTUnwrap(device.makeShaderBindingSet(layout: .init(bindings: layout)))
        let length = texture.width * texture.height * 16
        let output = try XCTUnwrap(device.makeBuffer(length: length + 256,
            storageMode: .shared, cpuCacheMode: .defaultCache))
        let memory = try XCTUnwrap(output.contents())
        memory.initializeMemory(as: UInt8.self, repeating: 0, count: output.length)
        output.flush()
        bindings.setTexture(texture, binding: 0)
        bindings.setSamplerState(try XCTUnwrap(device.makeSamplerState(descriptor: .init(
            addressModeU: zeroBorder ? .clampToZero : .clampToEdge,
            addressModeV: zeroBorder ? .clampToZero : .clampToEdge,
            minFilter: filtered ? .linear : .nearest, magFilter: filtered ? .linear : .nearest))),
            binding: combined ? 0 : 1)
        bindings.setBuffer(output, offset: 0, length: length, binding: combined ? 1 : 2)
        let commands = try XCTUnwrap(queue.makeCommandBuffer())
        let compute = try XCTUnwrap(commands.makeComputeCommandEncoder())
        compute.setComputePipelineState(pipeline)
        if waitFirst, let wait { compute.waitSemaphoreValue(wait, value: 1) }
        compute.setResource(bindings, index: 0)
        if !waitFirst, let wait { compute.waitSemaphoreValue(wait, value: 1) }
        compute.dispatch(numGroupX: (texture.width + 7) / 8, numGroupY: (texture.height + 7) / 8, numGroupZ: 1)
        compute.endEncoding()
        return Recording(commands: commands, output: output, width: texture.width,
                         height: texture.height, row: texture.width * 16, componentBytes: 4)
    }

    private func recordRender(_ texture: Texture, queue: CommandQueue,
                              wait: GPUSemaphore? = nil, waitFirst: Bool = true) throws -> Recording {
        let device = queue.device
        let vertex = try XCTUnwrap(device.makeShaderModule(from: AttachmentShaderFixtures.shader("contract_vertex")))
        let code = try XCTUnwrap(Data(base64Encoded: Self.fragmentCode))
        let fragment = try XCTUnwrap(device.makeShaderModule(from: XCTUnwrap(SPIRVModule(data: code))))
        let pipeline = try XCTUnwrap(device.makeRenderPipelineState(descriptor: .init(
            vertexFunction: vertex.makeFunction(name: "contract_vertex", stage: .vertex),
            fragmentFunction: fragment.makeFunction(name: "main", stage: .fragment),
            colorAttachments: [.init(index: 0, pixelFormat: .rgba16Float, blendState: .opaque)],
            primitiveTopology: .triangle)))
        let bindings = try XCTUnwrap(device.makeShaderBindingSet(layout: .init(bindings: [
            .init(binding: 0, type: .texture, arrayLength: 1),
            .init(binding: 1, type: .sampler, arrayLength: 1)
        ])))
        bindings.setTexture(texture, binding: 0)
        bindings.setSamplerState(try XCTUnwrap(device.makeSamplerState(descriptor: .init())), binding: 1)
        let target = try XCTUnwrap(device.makeTexture(descriptor: .init(textureType: .type2D,
            pixelFormat: .rgba16Float, width: texture.width, height: texture.height,
            usage: [.renderTarget, .copySource])))
        let row = (texture.width * 8 + 255) / 256 * 256
        let output = try XCTUnwrap(device.makeBuffer(length: row * texture.height + 256,
            storageMode: .shared, cpuCacheMode: .defaultCache))
        let memory = try XCTUnwrap(output.contents())
        memory.initializeMemory(as: UInt8.self, repeating: 0, count: output.length)
        output.flush()
        let commands = try XCTUnwrap(queue.makeCommandBuffer())
        let render = try XCTUnwrap(commands.makeRenderCommandEncoder(descriptor: .init(
            colorAttachments: [.init(renderTarget: target, loadAction: .clear,
                                     storeAction: .store, clearColor: .clear)])))
        render.setViewport(.init(x: 0, y: 0, width: Double(texture.width),
                                 height: Double(texture.height), nearZ: 0, farZ: 1))
        render.setScissorRect(.init(x: 0, y: 0, width: texture.width, height: texture.height))
        render.setCullMode(.none)
        render.setRenderPipelineState(pipeline)
        if waitFirst, let wait { render.waitSemaphoreValue(wait, value: 1) }
        render.setResource(bindings, index: 0)
        if !waitFirst, let wait { render.waitSemaphoreValue(wait, value: 1) }
        render.draw(vertexStart: 0, vertexCount: 3, instanceCount: 1, baseInstance: 0)
        render.endEncoding()
        let copy = try XCTUnwrap(commands.makeCopyCommandEncoder())
        copy.copy(from: target, sourceOffset: .init(layer: 0, level: 0, x: 0, y: 0, z: 0),
            to: output, destinationOffset: .init(offset: 0, imageWidth: row / 8, imageHeight: texture.height),
            size: .init(width: texture.width, height: texture.height, depth: 1))
        copy.endEncoding()
        return Recording(commands: commands, output: output, width: texture.width,
                         height: texture.height, row: row, componentBytes: 2)
    }

    private func values(_ recording: Recording) throws -> [Float] {
        let memory = try XCTUnwrap(recording.output.contents())
        let bytes = UnsafeRawBufferPointer(start: memory, count: recording.output.length)
        let packed = recording.width * 4 * recording.componentBytes
        var result: [Float] = []
        for y in 0..<recording.height {
            for component in 0..<(recording.width * 4) {
                let offset = y * recording.row + component * recording.componentBytes
                if recording.componentBytes == 4 {
                    result.append(memory.load(fromByteOffset: offset, as: Float.self))
                } else {
                    result.append(Float(Float16(bitPattern: memory.load(fromByteOffset: offset, as: UInt16.self))))
                }
            }
            XCTAssertTrue(bytes[(y * recording.row + packed)..<((y + 1) * recording.row)].allSatisfy { $0 == 0 })
        }
        XCTAssertTrue(bytes[(recording.row * recording.height)...].allSatisfy { $0 == 0 })
        try export(Data(bytes), role: "output", index: outputIndex,
            metadata: ["width": recording.width, "height": recording.height,
                       "row": recording.row, "componentBytes": recording.componentBytes])
        outputIndex += 1
        return result
    }

    private func sample(_ texture: Texture, queue: CommandQueue, combined: Bool = false) throws -> [Float] {
        let recording = try record(texture, queue: queue, combined: combined)
        try submit(recording.commands)
        return try values(recording)
    }

    @discardableResult
    private func write(_ source: TextureBuffer, step: Int) throws -> [Float] {
        let memory = try XCTUnwrap(source.contents())
        memory.initializeMemory(as: UInt8.self, repeating: 0, count: source.length)
        var expected: [Float] = []
        for y in 0..<source.height {
            for x in 0..<source.width {
                let rgba = [(13 * x + 7 * y + 11 + step * 31) % 256,
                            (3 * x + 17 * y + 29 + step * 13) % 256,
                            (19 * x + 5 * y + 47 + step * 7) % 256,
                            [0, 1, 2, 16, 64, 128, 192, 255][(y * source.width + x + step) % 8]]
                let offset = y * source.bytesPerRow + x * source.pixelFormat.bytesPerPixel
                if source.pixelFormat == .r8Unorm || source.pixelFormat == .rg8Unorm {
                    memory.storeBytes(of: UInt8(rgba[0]), toByteOffset: offset, as: UInt8.self)
                    if source.pixelFormat == .rg8Unorm {
                        memory.storeBytes(of: UInt8(rgba[1]), toByteOffset: offset+1, as: UInt8.self)
                    }
                    expected.append(contentsOf: [Float(rgba[0])/255,
                        source.pixelFormat == .rg8Unorm ? Float(rgba[1])/255 : 0, 0, 1])
                } else if source.pixelFormat == .r16Unorm {
                    let word = UInt16((rgba[0]*257 + x*17 + y*29) % 65536)
                    memory.storeBytes(of: word, toByteOffset: offset, as: UInt16.self)
                    expected.append(contentsOf: [Float(word)/65535, 0, 0, 1])
                } else if source.pixelFormat == .rgba16Float {
                    let values = rgba.map { Float16(Double($0) / 255) }
                    for channel in 0..<4 {
                        memory.storeBytes(of: values[channel].bitPattern, toByteOffset: offset + channel * 2, as: UInt16.self)
                    }
                    expected.append(contentsOf: values.map(Float.init))
                } else {
                    let values = [.bgra8Unorm, .bgra8Unorm_srgb].contains(source.pixelFormat)
                        ? [rgba[2], rgba[1], rgba[0], rgba[3]] : rgba
                    for channel in 0..<4 {
                        memory.storeBytes(of: UInt8(values[channel]), toByteOffset: offset + channel, as: UInt8.self)
                    }
                    expected.append(contentsOf: rgba.map { Float($0) / 255 })
                }
            }
        }
        source.flush()
        let packed = source.width * source.pixelFormat.bytesPerPixel
        let bytes = UnsafeRawBufferPointer(start: memory, count: source.length)
        for y in 0..<source.height {
            XCTAssertTrue(bytes[(y * source.bytesPerRow + packed)..<((y + 1) * source.bytesPerRow)].allSatisfy { $0 == 0 })
        }
        try export(Data(bytes), role: "source", index: sourceIndex,
            metadata: ["width": source.width, "height": source.height,
                       "row": source.bytesPerRow, "format": String(describing: source.pixelFormat),
                       "step": step])
        sourceIndex += 1
        return expected
    }

    private func check(_ values: [Float], expected: [Float]) {
        XCTAssertEqual(values.count, expected.count)
        let difference = zip(values, expected).map { abs($0 - $1) }.max() ?? 0
        XCTAssertLessThanOrEqual(difference, 0.000001)
    }

    private func checkHalfConversion(_ values: [Float], source: [Float]) {
        XCTAssertEqual(values.count, source.count)
        // A floating-point attachment may choose either adjacent representable
        // value. Already representable Half inputs must remain exact.
        for (actual, value) in zip(values, source) {
            let nearest = Float16(value)
            let lower = Float(nearest) > value ? nearest.nextDown : nearest
            let upper = Float(nearest) < value ? nearest.nextUp : nearest
            XCTAssertTrue(actual == Float(lower) || actual == Float(upper))
        }
    }

    private func directTexture(_ source: TextureBuffer, queue: CommandQueue) throws -> Texture {
        let texture = try XCTUnwrap(queue.device.makeTexture(descriptor: .init(
            textureType: .type2D, pixelFormat: source.pixelFormat,
            width: source.width, height: source.height, usage: [.sampled, .copyDestination])))
        try upload(source, to: texture, queue: queue)
        return texture
    }

    private func upload(_ source: TextureBuffer, to texture: Texture, queue: CommandQueue) throws {
        let commands = try XCTUnwrap(queue.makeCommandBuffer())
        let copy = try XCTUnwrap(commands.makeCopyCommandEncoder())
        copy.copy(from: source,
            sourceOffset: .init(offset: 0, imageWidth: source.bytesPerRow / source.pixelFormat.bytesPerPixel,
                                imageHeight: source.height),
            to: texture, destinationOffset: .init(layer: 0, level: 0, x: 0, y: 0, z: 0),
            size: .init(width: source.width, height: source.height, depth: 1))
        copy.endEncoding()
        try submit(commands)
    }

    @MainActor
    func testTextureBufferSamplesAllOriginalPixelsAndPreservesPadding() async throws {
        try await withDevice { device in
            let queue = try XCTUnwrap(device.makeCommandQueue(flags: [.compute, .copy]))
            for format: PixelFormat in [.bgra8Unorm, .rgba8Unorm, .rgba16Float] {
                for size in [(16, 8), (17, 9), (128, 128)] {
                    let source = try XCTUnwrap(device.makeTextureBuffer(pixelFormat: format, width: size.0, height: size.1))
                    XCTAssertEqual(source.width, size.0)
                    XCTAssertEqual(source.height, size.1)
                    XCTAssertEqual(source.pixelFormat, format)
                    XCTAssertGreaterThanOrEqual(source.bytesPerRow, size.0 * format.bytesPerPixel)
                    XCTAssertGreaterThanOrEqual(source.length, source.bytesPerRow * size.1)
                    let expected = try write(source, step: 0)
                    let texture = try XCTUnwrap(source.makeTexture())
                    XCTAssertEqual(texture.width, size.0)
                    XCTAssertEqual(texture.height, size.1)
                    XCTAssertEqual(texture.pixelFormat, format)
                    XCTAssertEqual(texture.mipmapCount, 1)
                    XCTAssertEqual(texture.arrayLength, 1)
                    XCTAssertEqual(texture.sampleCount, 1)
                    for combined in [false, true] {
                        check(try sample(texture, queue: queue, combined: combined), expected: expected)
                    }
#if ENABLE_METAL
                    if let native = texture as? MetalTexture, let buffer = source as? MetalTextureBuffer {
                        XCTAssertTrue(native.texture.buffer === buffer.buffer)
                        XCTAssertEqual(native.texture.bufferBytesPerRow, source.bytesPerRow)
                        XCTAssertEqual(native.texture.resourceOptions, buffer.buffer.resourceOptions)
                    }
#endif
                }
            }
        }
    }

    private func selected(_ input: [Float], _ mapping: TextureSwizzle) -> [Float] {
        var output: [Float] = []
        for start in stride(from: 0, to: input.count, by: 4) {
            for component in [mapping.red, mapping.green, mapping.blue, mapping.alpha] {
                switch component {
                case .zero: output.append(0)
                case .one: output.append(1)
                case .red: output.append(input[start])
                case .green: output.append(input[start+1])
                case .blue: output.append(input[start+2])
                case .alpha: output.append(input[start+3])
                }
            }
        }
        return output
    }

    private func checkSwizzle(_ recording: Recording, expected: [Float], srgb: Bool = false, byteBound: Int? = nil) throws {
        let actual = try values(recording)
        if recording.componentBytes == 2 {
            checkHalfConversion(actual, source: expected)
        } else if srgb || byteBound != nil {
            XCTAssertEqual(actual.count, expected.count)
            for (value, reference) in zip(actual, expected) {
                XCTAssertLessThanOrEqual(abs(Int((value*255).rounded(.toNearestOrEven)) -
                    Int((reference*255).rounded(.toNearestOrEven))), byteBound ?? 2)
            }
        } else {
            check(actual, expected: expected)
        }
        try expected.withUnsafeBytes {
            try export(Data($0), role: "expected", index: outputIndex-1,
                metadata: ["width": recording.width, "height": recording.height,
                           "srgb": srgb, "byteBound": byteBound ?? (srgb ? 2 : 0),
                           "componentBytes": recording.componentBytes])
        }
    }

    @MainActor
    func testSwizzleScalarBuffersPreserveOriginalStorageAndPadding() async throws {
        try await withDevice { device in
            for format: PixelFormat in [.r8Unorm, .rg8Unorm, .r16Unorm] {
                for size in [(1, 1), (17, 9), (128, 128)] {
                    let source = device.makeTextureBuffer(pixelFormat: format,
                        width: size.0, height: size.1)
                    XCTAssertNotNil(source, "Required scalar buffer format: \(format)")
                    guard let source else { continue }
                    XCTAssertEqual(source.pixelFormat, format)
                    XCTAssertGreaterThanOrEqual(source.bytesPerRow, size.0 * format.bytesPerPixel)
                    XCTAssertGreaterThanOrEqual(source.length, source.bytesPerRow * size.1)
                    let expected = try write(source, step: 0)
                    let texture = try XCTUnwrap(source.makeTexture())
                    let queue = try XCTUnwrap(device.makeCommandQueue(flags: [.compute, .copy]))
                    for combined in [false, true] {
                        let recording = try record(texture, queue: queue, combined: combined)
                        try submit(recording.commands)
                        try checkSwizzle(recording, expected: expected)
                    }
                }
            }
        }
    }

    @MainActor
    func testSwizzleSelectionsAndNestedViewsPreserveLogicalChannels() async throws {
        try await withDevice { device in
            let queue = try XCTUnwrap(device.makeCommandQueue(flags: [.compute, .copy, .render]))
            let components: [TextureSwizzle.Component] = [.zero, .one, .red, .green, .blue, .alpha]
            let maps = components.map { TextureSwizzle(red: $0, green: $0, blue: $0, alpha: $0) } + [
                .identity, .init(red: .red, green: .red, blue: .red, alpha: .green),
                .init(red: .green, green: .blue, blue: .alpha, alpha: .red)]
            for format: PixelFormat in [.r8Unorm, .rg8Unorm, .r16Unorm, .bgra8Unorm, .rgba8Unorm, .rgba16Float] {
                let source = try XCTUnwrap(device.makeTextureBuffer(pixelFormat: format, width: 17, height: 9))
                let raw = try write(source, step: 0)
                let buffered = try XCTUnwrap(source.makeTexture())
                let ordinary = try directTexture(source, queue: queue)
                for base in [buffered, ordinary] {
                    let map = TextureSwizzle(red: .green, green: .red, blue: .one, alpha: .zero)
                    XCTAssertNil(base.makeSampledTextureView(pixelFormat: .invalid, swizzle: map))
                    XCTAssertNil(base.makeSampledTextureView(pixelFormat: .rgba32Float, swizzle: map))
                    for map in maps {
                        let view = try XCTUnwrap(base.makeSampledTextureView(pixelFormat: format, swizzle: map))
                        for combined in [false, true] {
                            let recording = try record(view, queue: queue, combined: combined)
                            try submit(recording.commands)
                            try checkSwizzle(recording, expected: selected(raw, map))
                        }
                    }
                    let first = TextureSwizzle(red: .green, green: .one, blue: .alpha, alpha: .zero)
                    let second = TextureSwizzle(red: .alpha, green: .blue, blue: .red, alpha: .green)
                    let parent = try XCTUnwrap(base.makeSampledTextureView(pixelFormat: format, swizzle: first))
                    let child = try XCTUnwrap(parent.makeSampledTextureView(pixelFormat: format, swizzle: second))
                    let expected = selected(selected(raw, first), second)
                    for view in [child, try XCTUnwrap(child.makeTextureView(pixelFormat: format)),
                                 try XCTUnwrap(child.makeSampledTextureView(pixelFormat: format))] {
                        let recording = try record(view, queue: queue)
                        try submit(recording.commands)
                        try checkSwizzle(recording, expected: expected)
                    }
                    let render = try recordRender(child, queue: queue)
                    try submit(render.commands)
                    try checkSwizzle(render, expected: expected)
                }
            }
        }
    }

    @MainActor
    func testSwizzleFormatInterpretationPrecedesSelection() async throws {
        try await withDevice { device in
            let queue = try XCTUnwrap(device.makeCommandQueue(flags: [.compute, .copy]))
            let map = TextureSwizzle(red: .alpha, green: .red, blue: .one, alpha: .green)
            for (format, target): (PixelFormat, PixelFormat) in [(.r8Unorm, .r8Unorm_srgb),
                (.rg8Unorm, .rg8Unorm_srgb), (.bgra8Unorm, .bgra8Unorm_srgb), (.rgba8Unorm, .rgba8Unorm_srgb)] {
                let source = try XCTUnwrap(device.makeTextureBuffer(pixelFormat: format, width: 128, height: 8))
                let raw = try write(source, step: 0)
                let decoded = raw.enumerated().map { index, value -> Float in
                    guard index % 4 != 3 else { return value }
                    return value <= 0.04045 ? value/12.92 : pow((value+0.055)/1.055, 2.4)
                }
                for base in [try XCTUnwrap(source.makeTexture()), try directTexture(source, queue: queue)] {
                    let mapped = try XCTUnwrap(base.makeSampledTextureView(pixelFormat: target, swizzle: map))
                    for combined in [false, true] {
                        let recording = try record(mapped, queue: queue, combined: combined)
                        try submit(recording.commands)
                        try checkSwizzle(recording, expected: selected(decoded, map), srgb: true)
                    }
                    let permuted = try XCTUnwrap(base.makeSampledTextureView(pixelFormat: format, swizzle: map))
                    let converted = try XCTUnwrap(permuted.makeSampledTextureView(pixelFormat: target))
                    let recording = try record(converted, queue: queue)
                    try submit(recording.commands)
                    try checkSwizzle(recording, expected: selected(decoded, map), srgb: true)
                }
            }
        }
    }

    @MainActor
    func testSwizzleRecordedReadsObserveLaterCPUWrites() async throws {
        try await withDevice { device in
            let queue = try XCTUnwrap(device.makeCommandQueue(flags: [.compute, .copy]))
            let map = TextureSwizzle(red: .green, green: .red, blue: .zero, alpha: .one)
            for format: PixelFormat in [.r8Unorm, .rg8Unorm, .r16Unorm, .rgba16Float] {
                let source = try XCTUnwrap(device.makeTextureBuffer(pixelFormat: format, width: 17, height: 9))
                _ = try write(source, step: 0)
                let texture = try XCTUnwrap(source.makeTexture())
                let view = try XCTUnwrap(texture.makeSampledTextureView(pixelFormat: format, swizzle: map))
                let recording = try record(view, queue: queue, combined: true)
                for step in 1...3 {
                    let raw = try write(source, step: step)
                    try submit(recording.commands)
                    try checkSwizzle(recording, expected: selected(raw, map))
                }
            }
        }
    }

    @MainActor
    func testSwizzleBufferViewsSurvivePurgeAndRestore() async throws {
        try await withDevice { device in
            let queue = try XCTUnwrap(device.makeCommandQueue(flags: [.compute, .copy]))
            let map = TextureSwizzle(red: .red, green: .red, blue: .one, alpha: .green)
            for format: PixelFormat in [.r8Unorm, .rg8Unorm, .r16Unorm] {
                let source = try XCTUnwrap(device.makeTextureBuffer(pixelFormat: format, width: 128, height: 8))
                let texture = try XCTUnwrap(source.makeTexture())
                let view = try XCTUnwrap(texture.makeSampledTextureView(pixelFormat: format, swizzle: map))
                let identity = ObjectIdentifier(view)
                for (step, state) in [BufferPurgeableState.volatile, .empty].enumerated() {
                    _ = source.setPurgeableState(state)
                    if source.setPurgeableState(.keepCurrent) != .nonVolatile {
                        XCTAssertNil(texture.makeSampledTextureView(pixelFormat: format, swizzle: map))
                        XCTAssertNil(texture.makeSampledTextureView(pixelFormat: format, swizzle: .identity))
                    }
                    _ = view.setPurgeableState(.nonVolatile)
                    XCTAssertEqual(source.setPurgeableState(.keepCurrent), .nonVolatile)
                    XCTAssertEqual(ObjectIdentifier(view), identity)
                    let raw = try write(source, step: step)
                    let recording = try record(view, queue: queue)
                    try submit(recording.commands)
                    try checkSwizzle(recording, expected: selected(raw, map))
                }
            }
        }
    }

    @MainActor
    func testSwizzleOrdinaryViewsPreserveMappingAcrossUpdatesAndRestore() async throws {
        try await withDevice { device in
            let queue = try XCTUnwrap(device.makeCommandQueue(flags: [.compute, .copy]))
            let source = try XCTUnwrap(device.makeTextureBuffer(pixelFormat: .rgba8Unorm, width: 128, height: 8))
            _ = try write(source, step: 0)
            let texture = try directTexture(source, queue: queue)
            let map = TextureSwizzle(red: .alpha, green: .blue, blue: .red, alpha: .one)
            let view = try XCTUnwrap(texture.makeSampledTextureView(pixelFormat: .rgba8Unorm, swizzle: map))
            let child = try XCTUnwrap(view.makeSampledTextureView(pixelFormat: .rgba8Unorm,
                swizzle: .init(red: .blue, green: .red, blue: .green, alpha: .alpha)))
            let identity = ObjectIdentifier(child)
            for step in 0...3 {
                if step > 1 {
                    _ = child.setPurgeableState(step == 2 ? .volatile : .empty)
                    if texture.setPurgeableState(.keepCurrent) != .nonVolatile {
                        XCTAssertNil(texture.makeSampledTextureView(pixelFormat: .rgba8Unorm, swizzle: map))
                    }
                    _ = texture.setPurgeableState(.nonVolatile)
                }
                let raw = try write(source, step: step)
                try upload(source, to: texture, queue: queue)
                XCTAssertEqual(ObjectIdentifier(child), identity)
                let recording = try record(child, queue: queue)
                try submit(recording.commands)
                try checkSwizzle(recording, expected: selected(raw,
                    .init(red: .red, green: .alpha, blue: .blue, alpha: .one)))
            }
        }
    }

    @MainActor
    func testSwizzleRecordedBindingsRetainRetiredSourceStorage() async throws {
        try await withDevice { device in
            let queue = try XCTUnwrap(device.makeCommandQueue(flags: .compute))
            var source = device.makeTextureBuffer(pixelFormat: .rg8Unorm, width: 17, height: 9)
            weak var observed = try XCTUnwrap(source) as AnyObject
            let raw = try write(XCTUnwrap(source), step: 1)
            let map = TextureSwizzle(red: .red, green: .red, blue: .red, alpha: .green)
            var texture = source?.makeTexture()
            var view = texture?.makeSampledTextureView(pixelFormat: .rg8Unorm, swizzle: map)
            var recording: Recording? = try record(XCTUnwrap(view), queue: queue)
            source = nil
            texture = nil
            view = nil
            try submit(XCTUnwrap(recording).commands)
            try checkSwizzle(XCTUnwrap(recording), expected: selected(raw, map))
            recording = nil
            let deadline = ContinuousClock.now.advanced(by: .seconds(3))
            while observed != nil, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertNil(observed)
        }
    }

    @MainActor
    func testSwizzleLinearFilteringAndZeroBorder() async throws {
        try await withDevice { device in
            let queue = try XCTUnwrap(device.makeCommandQueue(flags: [.compute, .copy]))
            let maps: [TextureSwizzle] = [.init(red: .red, green: .red, blue: .red, alpha: .one),
                .init(red: .alpha, green: .zero, blue: .green, alpha: .red)]
            for format: PixelFormat in [.r8Unorm, .rg8Unorm, .rgba8Unorm] {
                let source = try XCTUnwrap(device.makeTextureBuffer(pixelFormat: format, width: 17, height: 9))
                let raw = try write(source, step: 0)
                for srgb in [false, true] {
                    let target: PixelFormat = !srgb ? format : format == .r8Unorm ? .r8Unorm_srgb
                        : format == .rg8Unorm ? .rg8Unorm_srgb : .rgba8Unorm_srgb
                    let interpreted = srgb ? raw.enumerated().map { index, value -> Float in
                        index % 4 == 3 ? value : value <= 0.04045 ? value/12.92
                            : pow((value+0.055)/1.055, 2.4)
                    } : raw
                    for zeroBorder in [false, true] {
                        for map in maps {
                            var expected: [Float] = []
                            for y in 0..<9 {
                                for x in 0..<17 {
                                    let lowX = x + (x % 2 == 0 ? 2 : -2) - 1
                                    let lowY = y + (y % 2 == 0 ? 2 : -2) - 1
                                    var sum = [Float](repeating: 0, count: 4)
                                    for py in lowY...(lowY+1) {
                                        for px in lowX...(lowX+1) {
                                            let outside = px < 0 || px >= 17 || py < 0 || py >= 9
                                            let offset = (min(max(py,0),8)*17 + min(max(px,0),16))*4
                                            let texel: [Float] = outside && zeroBorder
                                                ? [0, 0, 0, format == .rgba8Unorm ? 0 : 1]
                                                : Array(interpreted[offset..<(offset+4)])
                                            let mapped = selected(texel, map)
                                            for channel in 0..<4 { sum[channel] += mapped[channel]*0.25 }
                                        }
                                    }
                                    expected.append(contentsOf: sum)
                                }
                            }
                            for base in [try XCTUnwrap(source.makeTexture()), try directTexture(source, queue: queue)] {
                                let view = try XCTUnwrap(base.makeSampledTextureView(pixelFormat: target, swizzle: map))
                                let recording = try record(view, queue: queue, filtered: true, zeroBorder: zeroBorder)
                                try submit(recording.commands)
                                try checkSwizzle(recording, expected: expected, byteBound: srgb ? 2 : 1)
                            }
                        }
                    }
                }
            }
        }
    }

    @MainActor
    func testRecordedSamplesAndRecommitObserveLaterCPUWrites() async throws {
        try await withDevice { device in
            let queue = try XCTUnwrap(device.makeCommandQueue(flags: .compute))
            for format: PixelFormat in [.bgra8Unorm, .rgba16Float] {
                let source = try XCTUnwrap(device.makeTextureBuffer(pixelFormat: format, width: 17, height: 9))
                try write(source, step: 0)
                let texture = try XCTUnwrap(source.makeTexture())
                let recording = try record(texture, queue: queue)
                for step in 1...3 {
                    let expected = try write(source, step: step)
                    try submit(recording.commands)
                    check(try values(recording), expected: expected)
                }
            }
        }
    }

    @MainActor
    func testTextureRetainsBufferAndRecordedBindingsRetainStorage() async throws {
        try await withDevice { device in
            let queue = try XCTUnwrap(device.makeCommandQueue(flags: .compute))
            var source = device.makeTextureBuffer(pixelFormat: .rgba16Float, width: 17, height: 9)
            weak var observed = try XCTUnwrap(source) as AnyObject
            let expected = try write(XCTUnwrap(source), step: 1)
            var texture = source?.makeTexture()
            source = nil
            XCTAssertNotNil(observed, "A sampled texture retains its content owner")
            var recording: Recording? = try record(XCTUnwrap(texture), queue: queue, combined: true)
            texture = nil
            try submit(XCTUnwrap(recording).commands)
            check(try values(XCTUnwrap(recording)), expected: expected)
            recording = nil
            let deadline = ContinuousClock.now.advanced(by: .seconds(3))
            while observed != nil, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertNil(observed)
        }
    }

    @MainActor
    func testBufferAndTexturePurgeRestoreOneSourceIdentity() async throws {
        try await withDevice { device in
            let queue = try XCTUnwrap(device.makeCommandQueue(flags: .compute))
            for format: PixelFormat in [.bgra8Unorm, .rgba16Float] {
                let source = try XCTUnwrap(device.makeTextureBuffer(pixelFormat: format, width: 128, height: 128))
                let texture = try XCTUnwrap(source.makeTexture())
                let sourceIdentity = ObjectIdentifier(source)
                let textureIdentity = ObjectIdentifier(texture)
                for (step, request) in [BufferPurgeableState.volatile, .empty].enumerated() {
                    _ = source.setPurgeableState(request)
                    let state = source.setPurgeableState(.keepCurrent)
                    XCTAssertEqual(texture.setPurgeableState(.keepCurrent), state)
                    if state != .nonVolatile { XCTAssertNil(source.makeTexture()) }
                    _ = texture.setPurgeableState(.nonVolatile)
                    XCTAssertEqual(source.setPurgeableState(.keepCurrent), .nonVolatile)
                    XCTAssertEqual(ObjectIdentifier(source), sourceIdentity)
                    XCTAssertEqual(ObjectIdentifier(texture), textureIdentity)
                    let expected = try write(source, step: step)
                    check(try sample(texture, queue: queue), expected: expected)
                }
            }
        }
    }

    @MainActor
    func testSampledFormatViewsPreserveRawChannelsAndAlpha() async throws {
        try await withDevice { device in
            let queue = try XCTUnwrap(device.makeCommandQueue(flags: .compute))
            for format: PixelFormat in [.bgra8Unorm, .rgba8Unorm] {
                let source = try XCTUnwrap(device.makeTextureBuffer(pixelFormat: format, width: 128, height: 8))
                let raw = try write(source, step: 0)
                let texture = try XCTUnwrap(source.makeTexture())
                let view = try XCTUnwrap(texture.makeSampledTextureView(
                    pixelFormat: format == .bgra8Unorm ? .bgra8Unorm_srgb : .rgba8Unorm_srgb))
                let sampled = try sample(view, queue: queue)
                for index in raw.indices {
                    let value = Double(raw[index])
                    let expected = index % 4 == 3 ? value : value <= 0.04045
                        ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
                    let expectedByte = Int((expected * 255).rounded(.toNearestOrEven))
                    let actualByte = Int((Double(sampled[index]) * 255).rounded(.toNearestOrEven))
                    XCTAssertLessThanOrEqual(abs(actualByte - expectedByte), 2)
                }
            }
        }
    }

    @MainActor
    func testDirectSRGBBufferMatchesSampledViewAndOrdinaryTexture() async throws {
        try await withDevice { device in
            let queue = try XCTUnwrap(device.makeCommandQueue(flags: [.compute, .copy]))
            for size in [(17,9), (128,128)] {
                let source = try XCTUnwrap(device.makeTextureBuffer(pixelFormat: .bgra8Unorm_srgb,
                    width: size.0, height: size.1))
                _ = try write(source, step: 0)
                let texture = try XCTUnwrap(source.makeTexture())
                let control = try directTexture(source, queue: queue)
                let actual = try sample(texture, queue: queue)
                XCTAssertEqual(actual, try sample(control, queue: queue))
                let alias = try XCTUnwrap(texture.makeSampledTextureView(pixelFormat: .bgra8Unorm_srgb))
                XCTAssertEqual(actual, try sample(alias, queue: queue))
            }
        }
    }

    @MainActor
    func testInvalidTextureBufferRequestsReturnNil() async throws {
        try await withDevice { device in
            for format: PixelFormat in [.invalid, .rg16Unorm, .rgba32Float, .depth32Float] {
                XCTAssertNil(device.makeTextureBuffer(pixelFormat: format, width: 16, height: 8))
            }
            for size in [(0, 8), (16, 0), (-1, 8), (16, -1), (Int.max, 8), (16, Int.max)] {
                XCTAssertNil(device.makeTextureBuffer(pixelFormat: .rgba16Float, width: size.0, height: size.1))
            }
        }
    }

    @MainActor
    func testRenderConsumersSampleEveryOriginalPixel() async throws {
        try await withDevice { device in
            let queue = try XCTUnwrap(device.makeCommandQueue(flags: .render))
            for format: PixelFormat in [.bgra8Unorm, .rgba8Unorm, .rgba16Float] {
                for size in [(17, 9), (128, 128)] {
                    let source = try XCTUnwrap(device.makeTextureBuffer(pixelFormat: format, width: size.0, height: size.1))
                    let expected = try write(source, step: 0)
                    let direct = try directTexture(source, queue: queue)
                    let recording = try recordRender(XCTUnwrap(source.makeTexture()), queue: queue)
                    let reference = try recordRender(direct, queue: queue)
                    try submit(recording.commands)
                    try submit(reference.commands)
                    let actual = try values(recording)
                    XCTAssertEqual(actual, try values(reference))
                    checkHalfConversion(actual, source: expected)
                }
            }
        }
    }

    @MainActor
    func testEncoderSemaphoreWaitsProtectSamplingPreparation() async throws {
        try await withDevice { device in
            let consumer = try XCTUnwrap(device.makeCommandQueue(flags: [.render, .compute]))
            guard let producer = device.makeCommandQueue(flags: [.render, .compute]) else {
                throw XCTSkip("This device exposes no independent second queue")
            }
            for render in [false, true] {
                for waitFirst in [false, true] {
                    let source = try XCTUnwrap(device.makeTextureBuffer(pixelFormat: .rgba16Float, width: 17, height: 9))
                    try write(source, step: 0)
                    let texture = try XCTUnwrap(source.makeTexture())
                    let gate = try XCTUnwrap(device.makeSemaphore())
                    let recording: Recording
                    if render {
                        recording = try recordRender(texture, queue: consumer, wait: gate, waitFirst: waitFirst)
                    } else {
                        recording = try record(texture, queue: consumer, wait: gate, waitFirst: waitFirst)
                    }
                    let signal = try XCTUnwrap(producer.makeCommandBuffer())
                    signal.encodeSignalSemaphore(gate, value: 1)
                    let completed = expectation(description: "Gated sampling completion")
                    let completion = Completion()
                    recording.commands.addCompletedHandler { @Sendable _ in
                        completion.finished.withLock { $0 = true }
                        completed.fulfill()
                    }
                    do {
                        try recording.commands.commit()
                    } catch {
                        XCTFail("Consumer submission failed")
                        throw NSError(domain: "TextureBufferTests", code: 3)
                    }
                    try await Task.sleep(for: .milliseconds(50))
                    XCTAssertFalse(completion.finished.withLock { $0 })
                    let expected: [Float]
                    do { expected = try write(source, step: 1) } catch {
                        XCTAssertNoThrow(try signal.commit())
                        await fulfillment(of: [completed], timeout: 30)
                        throw error
                    }
                    try submit(signal)
                    await fulfillment(of: [completed], timeout: 30)
                    check(try values(recording), expected: expected)
                }
            }
        }
    }

#if ENABLE_VULKAN
    @MainActor
    func testSwizzleVulkanBindingsRetainCapturedBufferGeneration() async throws {
        try await withDevice { device in
            let queue = try XCTUnwrap(device.makeCommandQueue(flags: .compute))
            let source = try XCTUnwrap(device.makeTextureBuffer(pixelFormat: .rg8Unorm, width: 17, height: 9))
            let map = TextureSwizzle(red: .green, green: .red, blue: .one, alpha: .zero)
            let old = try write(source, step: 0)
            let texture = try XCTUnwrap(source.makeTexture())
            let view = try XCTUnwrap(texture.makeSampledTextureView(pixelFormat: .rg8Unorm, swizzle: map))
            let captured = try record(view, queue: queue)
            _ = source.setPurgeableState(.empty)
            _ = source.setPurgeableState(.nonVolatile)
            let current = try write(source, step: 1)
            let restored = try record(view, queue: queue)
            try submit(captured.commands)
            try submit(restored.commands)
            try checkSwizzle(captured, expected: selected(old, map))
            try checkSwizzle(restored, expected: selected(current, map))
        }
    }

    @MainActor
    func testVulkanDescriptorsCaptureBufferAndPrepareDistinctImages() async throws {
        try await withDevice { device in
            guard let device = device as? VulkanGraphicsDevice else { throw XCTSkip("Vulkan metadata") }
            let source = try XCTUnwrap(device.makeTextureBuffer(pixelFormat: .rgba16Float, width: 17, height: 9))
            let buffer = try XCTUnwrap(source as? VulkanTextureBuffer)
            let expectedMode = device.queueFamilies.count > 1 ? VK_SHARING_MODE_CONCURRENT : VK_SHARING_MODE_EXCLUSIVE
            XCTAssertEqual(buffer.captureBacking().buffer?.sharingMode, expectedMode)
            XCTAssertEqual(buffer.captureBacking().buffer?.usage, UInt32(VK_BUFFER_USAGE_TRANSFER_SRC_BIT.rawValue))
            let generic = try XCTUnwrap(device.makeBuffer(length: 256, storageMode: .shared, cpuCacheMode: .defaultCache) as? VulkanBufferView)
            XCTAssertEqual(generic.captureBacking().buffer?.sharingMode, VK_SHARING_MODE_EXCLUSIVE)
            let texture = try XCTUnwrap(source.makeTexture())
            let bindings = try XCTUnwrap(device.makeShaderBindingSet(layout: .init(bindings: [
                .init(binding: 0, type: .texture, arrayLength: 1)
            ])) as? VulkanShaderBindingSet)
            bindings.setTexture(texture, binding: 0)
            let first = try XCTUnwrap(bindings.makeDescriptorSet())
            let second = try XCTUnwrap(bindings.makeDescriptorSet())
            let firstView = try XCTUnwrap(first.bindings.flatMap(\.imageViews).first)
            let secondView = try XCTUnwrap(second.bindings.flatMap(\.imageViews).first)
            let firstPreparation = try XCTUnwrap(firstView.samplingPreparation as? VulkanBufferTextureView.Preparation)
            let secondPreparation = try XCTUnwrap(secondView.samplingPreparation as? VulkanBufferTextureView.Preparation)
            XCTAssertFalse(firstView.image === secondView.image)
            XCTAssertTrue(firstPreparation.source === secondPreparation.source)
            XCTAssertTrue(firstPreparation.source === buffer.captureBacking())
            XCTAssertEqual(first.samplingPreparationStages, VK_PIPELINE_STAGE_2_COPY_BIT)
            XCTAssertEqual(second.samplingPreparationStages, VK_PIPELINE_STAGE_2_COPY_BIT)
        }
    }
#endif
}
