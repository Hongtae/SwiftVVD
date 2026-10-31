import Dispatch
import Foundation
import XCTest
@testable import VVD
#if ENABLE_METAL
import Metal
#endif
#if ENABLE_VULKAN
import Vulkan
#endif

final class NullableShaderBindingTests: XCTestCase {
    @MainActor
    private func withDevice(_ body: (GraphicsDevice) throws -> Void) async throws {
        let existing = Set(detachedServiceTasks.keys)
        var tasks: Set<Foundation.UUID> = []
        weak var releasedDevice: AnyObject?
        var failure: Error?
        do {
            let context = try XCTUnwrap(makeGraphicsDeviceContext(api: .auto))
            releasedDevice = context.device as AnyObject
#if DEBUG || ENABLE_VULKAN
            let deadline = ContinuousClock.now.advanced(by: .seconds(3))
            while Set(detachedServiceTasks.keys).subtracting(existing).isEmpty && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            tasks = Set(detachedServiceTasks.keys).subtracting(existing)
#endif
            do { try body(context.device) } catch { failure = error }
        }
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while (releasedDevice != nil || !Set(detachedServiceTasks.keys).isDisjoint(with: tasks)) && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertNil(releasedDevice)
        XCTAssertTrue(Set(detachedServiceTasks.keys).isDisjoint(with: tasks))
        if let failure { throw failure }
    }

    @MainActor func testComputeScalarClearingReplacementAndReplay() async throws {
        try await exercise(stage: .compute, count: 1)
    }
    @MainActor func testComputeArrayHolesReplacementAndReplay() async throws {
        try await exercise(stage: .compute, count: 3)
    }
    @MainActor func testFragmentScalarClearingReplacementAndReplay() async throws {
        try await exercise(stage: .fragment, count: 1)
    }
    @MainActor func testFragmentArrayHolesReplacementAndReplay() async throws {
        try await exercise(stage: .fragment, count: 3)
    }
    @MainActor func testVertexScalarClearingReplacementAndReplay() async throws {
        try await exercise(stage: .vertex, count: 1)
    }
    @MainActor func testVertexArrayHolesReplacementAndReplay() async throws {
        try await exercise(stage: .vertex, count: 3)
    }
    @MainActor func testCombinedScalarKeepsSamplerAndClearsTexture() async throws {
        try await exercise(stage: .compute, count: 1, combined: true)
    }
    @MainActor func testCombinedArrayKeepsSamplerAndClearsTextureHoles() async throws {
        try await exercise(stage: .compute, count: 3, combined: true)
    }

    @MainActor
    private func exercise(stage: ShaderStage, count: Int, combined: Bool = false) async throws {
        weak var retiredBuffer: AnyObject?
        weak var retiredTexture: AnyObject?
        try await withDevice { device in
            guard device.features.contains(.nullResourceBindings) else {
                throw XCTSkip("This device does not enable null buffer/image descriptors")
            }
            let queue = try XCTUnwrap(device.makeCommandQueue(flags: [.render, .compute, .copy]))
            let commands = try XCTUnwrap(queue.makeCommandBuffer())
            var buffers: [GPUBuffer] = []
            var textures: [Texture] = []
            let bufferValues: [SIMD4<Float>] = (1...3).map { index in
                let value = Float(index)
                return SIMD4(value, value * 2, value * 3, value * 4)
            }
            let textureValues: [SIMD4<Float>] = (1...3).map { index in
                let value = Float(index)
                return SIMD4(value / 16, value / 32, value / 64, value / 128)
            }
            for i in 0..<3 {
                let buffer = try XCTUnwrap(device.makeBuffer(length: 256, storageMode: .shared, cpuCacheMode: .defaultCache))
                let memory = try XCTUnwrap(buffer.contents())
                memory.initializeMemory(as: UInt8.self, repeating: 0, count: buffer.length)
                memory.storeBytes(of: bufferValues[i], as: SIMD4<Float>.self)
                buffer.flush()
                buffers.append(buffer)
                let texture = try XCTUnwrap(device.makeTexture(descriptor: .init(
                    textureType: .type2D, pixelFormat: .rgba32Float, width: 1, height: 1,
                    usage: [.renderTarget, .sampled])))
                let v = textureValues[i]
                let clear = try XCTUnwrap(commands.makeRenderCommandEncoder(descriptor: .init(
                    colorAttachments: [.init(renderTarget: texture, loadAction: .clear, storeAction: .store,
                        clearColor: AnyColor(Double(v.x), Double(v.y), Double(v.z), Double(v.w), colorSpace: SRGB.descriptor))])))
                clear.endEncoding()
                textures.append(texture)
            }
            retiredBuffer = buffers[0] as AnyObject
            retiredTexture = textures[0] as AnyObject
            var layout: [ShaderBinding] = [
                .init(binding: 1, type: combined ? .textureSampler : .texture, arrayLength: count),
                .init(binding: 2, type: .storageBuffer, arrayLength: 1)
            ]
            if !combined { layout.insert(.init(binding: 0, type: .storageBuffer, arrayLength: count), at: 0) }
            let bindings = try XCTUnwrap(device.makeShaderBindingSet(layout: .init(bindings: layout)))
            let output = try XCTUnwrap(device.makeBuffer(length: 256, storageMode: .shared, cpuCacheMode: .defaultCache))
            try XCTUnwrap(output.contents()).initializeMemory(as: UInt8.self, repeating: 0, count: output.length)
            output.flush()
            bindings.setBuffer(output, offset: 0, length: output.length, binding: 2)
            let module = try NullableShaderFixtures.module(device: device, stage: stage, count: count, combined: combined)
            let sampler = try XCTUnwrap(device.makeSamplerState(descriptor: .init()))
            let render: RenderCommandEncoder?
            let compute: ComputeCommandEncoder?
            let target: Texture?
            var plainVertex: ShaderModule?
            var plainFragment: ShaderModule?
            if stage == .compute {
                target = nil
                render = nil
                compute = try XCTUnwrap(commands.makeComputeCommandEncoder())
            } else {
                compute = nil
                if stage == .fragment {
                    plainVertex = try XCTUnwrap(device.makeShaderModule(from: AttachmentShaderFixtures.shader("contract_vertex")))
                } else {
                    plainFragment = try XCTUnwrap(device.makeShaderModule(from: NullableShaderFixtures.shader("passthrough")))
                }
                target = try XCTUnwrap(device.makeTexture(descriptor: .init(
                    textureType: .type2D, pixelFormat: .rgba32Float, width: 7, height: 1,
                    usage: [.renderTarget, .copySource])))
                render = try XCTUnwrap(commands.makeRenderCommandEncoder(descriptor: .init(
                    colorAttachments: [.init(renderTarget: target!, loadAction: .clear, storeAction: .store)])))
                render!.setViewport(.init(x: 0, y: 0, width: 7, height: 1, nearZ: 0, farZ: 1))
                render!.setCullMode(.none)
            }
            let full: [Int?] = count == 1 ? [0] : [0, 1, 2]
            let hole: [Int?] = count == 1 ? [nil] : [2, nil, 0]
            let empty = [Int?](repeating: nil, count: count)
            let restored: [Int?] = count == 1 ? [2] : [2, 0, 1]
            let phases = [(full, full), (hole, full), (full, hole), (empty, empty),
                          (restored, restored), (restored, restored), (empty, empty)]
            var expected = Data(repeating: 0, count: 256)
            for (index, phase) in phases.enumerated() {
                if combined && index.isMultiple(of: 2) {
                    bindings.setSamplerStateArray(Array(repeating: sampler, count: count), binding: 1)
                }
                if index == 5 {
                    bindings.setBufferArray([], binding: 0)
                    bindings.setTextureArray([], binding: 1)
                } else if count == 1 {
                    bindings.setBuffer(phase.0[0].map { buffers[$0] },
                        offset: phase.0[0] == nil ? 77 : 0, length: phase.0[0] == nil ? 99 : 16, binding: 0)
                    bindings.setTexture(phase.1[0].map { textures[$0] }, binding: 1)
                } else {
                    bindings.setBufferArray(phase.0.map { $0.map { .init(buffer: buffers[$0], offset: 0, length: 16) } }, binding: 0)
                    bindings.setTextureArray(phase.1.map { $0.map { textures[$0] } }, binding: 1)
                }
                if combined && !index.isMultiple(of: 2) {
                    bindings.setSamplerStateArray(Array(repeating: sampler, count: count), binding: 1)
                }
                var value = SIMD4<Float>(repeating: 0)
                for slot in 0..<count {
                    let b: SIMD4<Float> = combined ? .zero : phase.0[slot].map { bufferValues[$0] } ?? .zero
                    let t = phase.1[slot].map { textureValues[$0] } ?? .zero
                    value += (b + t) * Float(1 << slot)
                }
                withUnsafeBytes(of: value) { expected.replaceSubrange(index*16..<(index+1)*16, with: $0) }
                let function = try NullableShaderFixtures.function(module: module, stage: stage, buffers: phase.0, combined: combined)
                if let compute {
                    compute.setComputePipelineState(try XCTUnwrap(device.makeComputePipelineState(
                        descriptor: .init(computeFunction: function))))
                    compute.setResource(bindings, index: 0)
                    var destination = UInt32(index)
                    withUnsafeBytes(of: &destination) { compute.pushConstant(stages: .compute, offset: 0, data: Data($0)) }
                    compute.dispatch(numGroupX: 1, numGroupY: 1, numGroupZ: 1)
                }
                if let render {
                    render.setRenderPipelineState(try XCTUnwrap(device.makeRenderPipelineState(descriptor: .init(
                        vertexFunction: stage == .vertex ? function : plainVertex!.makeFunction(name: "contract_vertex", stage: .vertex),
                        fragmentFunction: stage == .fragment ? function : plainFragment!.makeFunction(name: "passthrough_fragment", stage: .fragment),
                        colorAttachments: [.init(index: 0, pixelFormat: .rgba32Float, blendState: .opaque)],
                        primitiveTopology: .triangle))))
                    render.setResource(bindings, index: 0)
                    render.setScissorRect(.init(x: index, y: 0, width: 1, height: 1))
                    render.draw(vertexStart: 0, vertexCount: 3, instanceCount: 1, baseInstance: 0)
                }
            }
            compute?.endEncoding()
            render?.endEncoding()
            // Mutating the source binding set must not rewrite recorded draws.
            bindings.setBufferArray([.init(buffer: buffers[1], offset: 0, length: 16)], binding: 0)
            bindings.setTextureArray([textures[1]], binding: 1)
            bindings.setBufferArray([nil], binding: 0)
            bindings.setTextureArray([nil], binding: 1)
            buffers.removeAll()
            textures.removeAll()
            if !combined { XCTAssertNotNil(retiredBuffer) }
            // Vulkan snapshots retain view backings; a public wrapper may retire.
#if ENABLE_METAL
            if device is MetalGraphicsDevice { XCTAssertNotNil(retiredTexture) }
#endif
            if let target {
                let copy = try XCTUnwrap(commands.makeCopyCommandEncoder())
                copy.copy(from: target, sourceOffset: .init(layer: 0, level: 0, x: 0, y: 0, z: 0),
                    to: output, destinationOffset: .init(offset: 0, imageWidth: 16, imageHeight: 1),
                    size: .init(width: 7, height: 1, depth: 1))
                copy.endEncoding()
            }
            for replay in 0..<2 {
                let done = DispatchSemaphore(value: 0)
                commands.addCompletedHandler { _ in done.signal() }
                XCTAssertNoThrow(try commands.commit())
                XCTAssertEqual(done.wait(timeout: .now() + 30), .success)
                let actual = Data(bytes: try XCTUnwrap(output.contents()), count: 256)
                XCTAssertEqual(actual, expected, "Every result and all row/tail padding must agree")
                if let path = ProcessInfo.processInfo.environment["VVD_NULL_BINDINGS_CAPTURE_DIRECTORY"] {
                    let directory = URL(fileURLWithPath: path)
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    let prefix = "\(combined ? "combined" : String(describing: stage))-\(count)-\(replay)"
                    try actual.write(to: directory.appendingPathComponent(prefix + "-actual.bin"))
                    try expected.write(to: directory.appendingPathComponent(prefix + "-expected.bin"))
                }
            }
        }
        XCTAssertNil(retiredBuffer)
        XCTAssertNil(retiredTexture)
    }

    @MainActor
    func testClearingBindingsReleasesUnrecordedResourceOwners() async throws {
        try await withDevice { device in
            guard device.features.contains(.nullResourceBindings) else { throw XCTSkip("Null bindings are unavailable") }
            let bindings = try XCTUnwrap(device.makeShaderBindingSet(layout: .init(bindings: [
                .init(binding: 0, type: .storageBuffer, arrayLength: 1),
                .init(binding: 1, type: .texture, arrayLength: 1)
            ])))
            var buffer = device.makeBuffer(length: 256, storageMode: .shared, cpuCacheMode: .defaultCache)
            weak var bufferOwner = buffer as AnyObject?
            bindings.setBuffer(try XCTUnwrap(buffer), offset: 0, length: 16, binding: 0)
            buffer = nil
            XCTAssertNotNil(bufferOwner)
            bindings.setBuffer(nil, offset: 0, length: 0, binding: 0)
            XCTAssertNil(bufferOwner)
            var texture = device.makeTexture(descriptor: .init(textureType: .type2D,
                pixelFormat: .rgba8Unorm, width: 1, height: 1, usage: .sampled))
            weak var textureOwner = texture as AnyObject?
#if ENABLE_VULKAN
            if let view = texture as? VulkanImageView { textureOwner = view.captureBacking() }
#endif
            bindings.setTexture(try XCTUnwrap(texture), binding: 1)
            texture = nil
            XCTAssertNotNil(textureOwner)
            bindings.setTexture(nil, binding: 1)
            XCTAssertNil(textureOwner)
        }
    }

#if ENABLE_VULKAN
    @MainActor
    func testVulkanAllNullDescriptorKindsAndCombinedSetterOrder() async throws {
        try await withDevice { device in
            guard let device = device as? VulkanGraphicsDevice else { throw XCTSkip("Vulkan descriptor write guard") }
            guard device.features.contains(.nullResourceBindings) else { throw XCTSkip("nullDescriptor is unavailable") }
            XCTAssertTrue(device.nullDescriptorSupported)
            XCTAssertNotEqual(device.physicalDevice.robustness2Features.nullDescriptor, VK_FALSE)
            for samplerFirst in [false, true] {
                let bindings = try XCTUnwrap(device.makeShaderBindingSet(layout: .init(bindings: [
                    .init(binding: 0, type: .uniformBuffer, arrayLength: 3),
                    .init(binding: 1, type: .storageBuffer, arrayLength: 3),
                    .init(binding: 2, type: .uniformTexelBuffer, arrayLength: 3),
                    .init(binding: 3, type: .storageTexelBuffer, arrayLength: 3),
                    .init(binding: 4, type: .texture, arrayLength: 3),
                    .init(binding: 5, type: .storageTexture, arrayLength: 3),
                    .init(binding: 6, type: .textureSampler, arrayLength: 3)
                ])))
                let sampler = try XCTUnwrap(device.makeSamplerState(descriptor: .init()))
                if samplerFirst { bindings.setSamplerStateArray([sampler, sampler, sampler], binding: 6) }
                for i in 0..<4 { bindings.setBufferArray([nil, nil, nil], binding: i) }
                for i in 4..<7 { bindings.setTextureArray([nil, nil, nil], binding: i) }
                if !samplerFirst { bindings.setSamplerStateArray([sampler, sampler, sampler], binding: 6) }
                let descriptor = try XCTUnwrap((bindings as? VulkanShaderBindingSet)?.makeDescriptorSet())
                XCTAssertEqual(descriptor.bindings.map(\.count), Array(repeating: 3, count: 7))
                XCTAssertTrue(descriptor.bindings.allSatisfy { $0.imageViews.isEmpty })
            }
        }
    }
#endif
}
