#if ENABLE_VULKAN
import Foundation
import Vulkan
import XCTest
@testable import VVD

final class VulkanDescriptorBindingTests: XCTestCase {
    private func makeDevice() throws -> VulkanGraphicsDevice {
#if os(macOS)
        let extensions = ["VK_KHR_portability_enumeration"]
#else
        let extensions: [String] = []
#endif
        let instance = try XCTUnwrap(VulkanInstance(requiredExtensions: extensions,
            enableValidation: true, enableDebugUtils: true))
        return try XCTUnwrap(VulkanGraphicsDevice(instance: instance,
            physicalDevice: XCTUnwrap(instance.physicalDevices.first),
            requiredExtensions: [], optionalExtensions: []))
    }

    @MainActor
    private func withDevice(_ body: (VulkanGraphicsDevice) throws -> Void) async throws {
        let existingTasks = Set(detachedServiceTasks.keys)
        var device: VulkanGraphicsDevice? = try makeDevice()
        let registrationDeadline = ContinuousClock.now.advanced(by: .seconds(3))
        while Set(detachedServiceTasks.keys).subtracting(existingTasks).isEmpty &&
              ContinuousClock.now < registrationDeadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        let taskIDs = Set(detachedServiceTasks.keys).subtracting(existingTasks)
        XCTAssertFalse(taskIDs.isEmpty, "The device helper must be registered before teardown")
        let result = Result { try body(try XCTUnwrap(device)) }
        device = nil
        // Finish native device destruction before the test process unloads validation.
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while !Set(detachedServiceTasks.keys).isDisjoint(with: taskIDs) &&
              ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(Set(detachedServiceTasks.keys).isDisjoint(with: taskIDs),
                      "The device helper must finish before returning from the test")
        try result.get()
    }

    @MainActor
    func testOrdinaryPipelineLayoutsSelectCapturedBindingsAndArrayPrefixes() async throws {
        for (length, resourceFirst) in [(1, false), (2, true)] {
            do {
                try await ordinaryPipelineLayoutsSelectCapturedBindings(arrayLength: length,
                                                                       resourceBeforePipeline: resourceFirst)
            } catch {
                XCTFail("arrayLength \(length), resourceBeforePipeline \(resourceFirst): \(error)")
            }
        }
    }

    @MainActor
    private func ordinaryPipelineLayoutsSelectCapturedBindings(arrayLength: Int, resourceBeforePipeline: Bool) async throws {
        try await withDevice { device in
            let queue = try XCTUnwrap(device.makeCommandQueue(flags: .render))
            let command = try XCTUnwrap(queue.makeCommandBuffer())
            let vertex = try XCTUnwrap(device.makeShaderModule(
                from: AttachmentShaderFixtures.shader("contract_vertex")))
            let pipelines = try Self.subsetSPIRV.enumerated().map { index, encoded in
                let data = try XCTUnwrap(Data(base64Encoded: encoded))
                let shader = try XCTUnwrap(SPIRVModule(data: data))
                XCTAssertEqual(shader.descriptors.count, index == 2 ? 2 : 1)
                let fragment = try XCTUnwrap(device.makeShaderModule(from: shader))
                return try XCTUnwrap(device.makeRenderPipelineState(descriptor: .init(
                    vertexFunction: vertex.makeFunction(name: "contract_vertex", stage: .vertex),
                    fragmentFunction: fragment.makeFunction(name: "main", stage: .fragment),
                    colorAttachments: [.init(index: 0, pixelFormat: .rgba8Unorm, blendState: .opaque)],
                    primitiveTopology: .triangle)))
            }
            let bindings = try XCTUnwrap(device.makeShaderBindingSet(layout: .init(bindings: [
                .init(binding: 0, type: .textureSampler, arrayLength: arrayLength),
                .init(binding: 1, type: .textureSampler, arrayLength: arrayLength)
            ])))
            let colors = [AnyColor(51.0 / 255, 0, 0, 1, colorSpace: SRGB.descriptor),
                          AnyColor(0, 85.0 / 255, 0, 1, colorSpace: SRGB.descriptor)]
            let textures = try colors.map { color in
                let texture = try XCTUnwrap(device.makeTexture(descriptor: .init(
                    textureType: .type2D, pixelFormat: .rgba8Unorm, width: 1, height: 1,
                    usage: [.renderTarget, .sampled])))
                let clear = try XCTUnwrap(command.makeRenderCommandEncoder(descriptor: .init(
                    colorAttachments: [.init(renderTarget: texture, loadAction: .clear,
                        storeAction: .store, clearColor: color)])))
                clear.endEncoding()
                return texture
            }
            let sampler = try XCTUnwrap(device.makeSamplerState(descriptor: .init()))
            for index in 0..<2 {
                bindings.setTextureArray(Array([textures[index], textures[1 - index]].prefix(arrayLength)), binding: index)
                bindings.setSamplerStateArray(Array(repeating: sampler, count: arrayLength), binding: index)
            }
            let output = try XCTUnwrap(device.makeTexture(descriptor: .init(
                textureType: .type2D, pixelFormat: .rgba8Unorm, width: 4, height: 1,
                usage: [.renderTarget, .copySource])))
            let encoder = try XCTUnwrap(command.makeRenderCommandEncoder(descriptor: .init(
                colorAttachments: [.init(renderTarget: output, loadAction: .clear, storeAction: .store)])))
            if resourceBeforePipeline { encoder.setResource(bindings, index: 0) }
            for (region, pipelineIndex) in [0, 1, 2, 0].enumerated() {
                encoder.setRenderPipelineState(pipelines[pipelineIndex])
                // Both values are captured once; subsequent layouts select different bindings.
                if region == 0 && !resourceBeforePipeline { encoder.setResource(bindings, index: 0) }
                encoder.setScissorRect(.init(x: region, y: 0, width: 1, height: 1))
                encoder.draw(vertexStart: 0, vertexCount: 3, instanceCount: 1, baseInstance: 0)
            }
            encoder.endEncoding()
            bindings.setTexture(textures[1], binding: 0)
            bindings.setTexture(textures[0], binding: 1)
            let readback = try XCTUnwrap(device.makeBuffer(length: 256,
                storageMode: .shared, cpuCacheMode: .defaultCache))
            let copy = try XCTUnwrap(command.makeCopyCommandEncoder())
            copy.copy(from: output, sourceOffset: .init(layer: 0, level: 0, x: 0, y: 0, z: 0),
                to: readback, destinationOffset: .init(offset: 0, imageWidth: 16, imageHeight: 1),
                size: .init(width: 4, height: 1, depth: 1))
            copy.endEncoding()
            for _ in 0..<2 {
                let completed = DispatchSemaphore(value: 0)
                command.addCompletedHandler { _ in completed.signal() }
                XCTAssertNoThrow(try command.commit())
                XCTAssertEqual(completed.wait(timeout: .now() + 30), .success)
                let bytes = try XCTUnwrap(readback.contents()).assumingMemoryBound(to: UInt8.self)
                XCTAssertEqual(Array(UnsafeBufferPointer(start: bytes, count: 16)),
                    [51, 0, 0, 255, 0, 85, 0, 255, 51, 85, 0, 255, 51, 0, 0, 255],
                    "arrayLength \(arrayLength), resourceBeforePipeline \(resourceBeforePipeline)")
            }
        }
    }

    @MainActor
    func testInterleavedResourceSetsAcrossPipelineLayouts() async throws {
        for compatible in [false, true] {
            do {
                try await interleavedResourceSetsAndPipelineChanges(compatibleLayouts: compatible)
            } catch {
                XCTFail("compatibleLayouts \(compatible): \(error)")
            }
        }
    }

    @MainActor
    private func interleavedResourceSetsAndPipelineChanges(compatibleLayouts: Bool) async throws {
        try await withDevice { device in
            let queue = try XCTUnwrap(device.makeCommandQueue(flags: .render))
            let command = try XCTUnwrap(queue.makeCommandBuffer())
            let vertex = try XCTUnwrap(device.makeShaderModule(
                from: AttachmentShaderFixtures.shader("contract_vertex")))
            var shaderCodes = Self.multiSetSPIRV
            if compatibleLayouts {
                shaderCodes[0] = Self.compatibleSetSPIRV[0]
                shaderCodes[2] = Self.compatibleSetSPIRV[1]
            }
            let pipelines = try shaderCodes.enumerated().map { index, encoded in
                let data = try XCTUnwrap(Data(base64Encoded: encoded))
                let shader = try XCTUnwrap(SPIRVModule(data: data))
                if compatibleLayouts && (index == 0 || index == 2) {
                    XCTAssertEqual(shader.descriptors.map { "\($0.set):\($0.binding):\($0.count)" },
                                   ["0:0:1", "0:1:1", "1:0:1"])
                    XCTAssertTrue(shader.pushConstantLayouts.isEmpty)
                }
                let fragment = try XCTUnwrap(device.makeShaderModule(from: shader))
                let pipeline = try XCTUnwrap(device.makeRenderPipelineState(descriptor: .init(
                    vertexFunction: vertex.makeFunction(name: "contract_vertex", stage: .vertex),
                    fragmentFunction: fragment.makeFunction(name: "main", stage: .fragment),
                    colorAttachments: [.init(index: 0, pixelFormat: .rgba8Unorm, blendState: .opaque)],
                    primitiveTopology: .triangle)))
                return try XCTUnwrap(pipeline as? VulkanRenderPipelineState)
            }
            XCTAssertEqual(Set(pipelines[0].ordinaryResourceSets.keys), Set([0]))
            XCTAssertEqual(Set(pipelines[2].ordinaryResourceSets.keys), Set([0, 1]))
            let colors = [AnyColor(51.0 / 255, 0, 0, 1, colorSpace: SRGB.descriptor),
                          AnyColor(102.0 / 255, 0, 0, 1, colorSpace: SRGB.descriptor),
                          AnyColor(0, 85.0 / 255, 0, 1, colorSpace: SRGB.descriptor),
                          AnyColor(0, 170.0 / 255, 0, 1, colorSpace: SRGB.descriptor),
                          AnyColor(0, 0, 17.0 / 255, 1, colorSpace: SRGB.descriptor)]
            let textures = try colors.map { color in
                let texture = try XCTUnwrap(device.makeTexture(descriptor: .init(
                    textureType: .type2D, pixelFormat: .rgba8Unorm, width: 1, height: 1,
                    usage: [.renderTarget, .sampled])))
                let clear = try XCTUnwrap(command.makeRenderCommandEncoder(descriptor: .init(
                    colorAttachments: [.init(renderTarget: texture, loadAction: .clear,
                        storeAction: .store, clearColor: color)])))
                clear.endEncoding()
                return texture
            }
            let r1 = try XCTUnwrap(device.makeShaderBindingSet(layout: .init(bindings: [
                .init(binding: 0, type: .textureSampler, arrayLength: 1),
                .init(binding: 1, type: .textureSampler, arrayLength: 1)
            ])))
            let r2 = try XCTUnwrap(device.makeShaderBindingSet(layout: .init(bindings: [
                .init(binding: 0, type: .textureSampler, arrayLength: 1)
            ])))
            let sampler = try XCTUnwrap(device.makeSamplerState(descriptor: .init()))
            r1.setTexture(textures[0], binding: 0)
            r1.setTexture(textures[4], binding: 1)
            r2.setTexture(textures[2], binding: 0)
            r1.setSamplerState(sampler, binding: 0)
            r1.setSamplerState(sampler, binding: 1)
            r2.setSamplerState(sampler, binding: 0)
            let indexBuffer = try XCTUnwrap(device.makeBuffer(length: 6,
                storageMode: .shared, cpuCacheMode: .defaultCache))
            let indexMemory = try XCTUnwrap(indexBuffer.contents())
            [UInt16(0), 1, 2].withUnsafeBytes { indexMemory.copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
            indexBuffer.flush()
            let output = try XCTUnwrap(device.makeTexture(descriptor: .init(
                textureType: .type2D, pixelFormat: .rgba8Unorm, width: 12, height: 1,
                usage: [.renderTarget, .copySource])))
            let encoder = try XCTUnwrap(command.makeRenderCommandEncoder(descriptor: .init(
                colorAttachments: [.init(renderTarget: output, loadAction: .clear, storeAction: .store)])))
            var expected: [UInt8] = []
            func draw(_ red: UInt8, _ green: UInt8, _ blue: UInt8) {
                let region = expected.count / 4
                encoder.setScissorRect(.init(x: region, y: 0, width: 1, height: 1))
                if region.isMultiple(of: 2) {
                    encoder.draw(vertexStart: 0, vertexCount: 3, instanceCount: 1, baseInstance: 0)
                } else {
                    encoder.drawIndexed(indexCount: 3, indexType: .uint16, indexBuffer: indexBuffer,
                        indexBufferOffset: 0, instanceCount: 1, baseVertex: 0, baseInstance: 0)
                }
                expected.append(contentsOf: [red, green, blue, 255])
            }
            encoder.setRenderPipelineState(pipelines[0])
            encoder.setResource(r1, index: 0)
            draw(51, 0, 0)
            encoder.setResource(r2, index: 1)
            draw(51, 0, 0) // Set 1 is recorded while this pipeline only reads set 0.
            encoder.setRenderPipelineState(pipelines[2])
            draw(51, 85, 0)
            r1.setTexture(textures[1], binding: 0)
            encoder.setResource(r1, index: 0)
            draw(102, 85, 0) // Updating set 0 preserves set 1.
            r2.setTexture(textures[3], binding: 0)
            encoder.setResource(r2, index: 1)
            draw(102, 170, 0) // Updating set 1 preserves set 0.
            draw(102, 170, 0) // A draw without changes keeps both bindings.
            encoder.setRenderPipelineState(pipelines[1])
            draw(0, 170, 0)
            encoder.setRenderPipelineState(pipelines[3])
            draw(0, 170, 17) // Set 0 switches to binding 1; set 1 must be restored.
            encoder.setRenderPipelineState(pipelines[0])
            draw(102, 0, 0)
            encoder.setRenderPipelineState(pipelines[2])
            draw(102, 170, 0)
            r1.setTexture(textures[0], binding: 0)
            encoder.setResource(r1, index: 1)
            draw(153, 0, 0) // The same mutable set has independent snapshots at each index.
            encoder.setResource(r1, index: 0)
            draw(102, 0, 0)
            encoder.endEncoding()
            r1.setTexture(textures[4], binding: 0)
            r1.setTexture(textures[0], binding: 1)
            r2.setTexture(textures[0], binding: 0)
            let readback = try XCTUnwrap(device.makeBuffer(length: 256,
                storageMode: .shared, cpuCacheMode: .defaultCache))
            let copy = try XCTUnwrap(command.makeCopyCommandEncoder())
            copy.copy(from: output, sourceOffset: .init(layer: 0, level: 0, x: 0, y: 0, z: 0),
                to: readback, destinationOffset: .init(offset: 0, imageWidth: 16, imageHeight: 1),
                size: .init(width: 12, height: 1, depth: 1))
            copy.endEncoding()
            for _ in 0..<2 {
                let completed = DispatchSemaphore(value: 0)
                command.addCompletedHandler { _ in completed.signal() }
                XCTAssertNoThrow(try command.commit())
                XCTAssertEqual(completed.wait(timeout: .now() + 30), .success)
                let bytes = try XCTUnwrap(readback.contents()).assumingMemoryBound(to: UInt8.self)
                XCTAssertEqual(Array(UnsafeBufferPointer(start: bytes, count: expected.count)), expected,
                               "compatibleLayouts \(compatibleLayouts)")
            }
        }
    }

    @MainActor
    func testRecordedBuffersAndCombinedSamplersKeepTheirValues() async throws {
        try await withDevice { device in
            let queue = try XCTUnwrap(device.makeCommandQueue(flags: [.render, .compute]))
            let shader = try XCTUnwrap(SPIRVModule(data: XCTUnwrap(Data(base64Encoded: Self.computeSPIRV))))
            let module = try XCTUnwrap(device.makeShaderModule(from: shader))
            let pipeline = try XCTUnwrap(device.makeComputePipelineState(
                descriptor: .init(computeFunction: module.makeFunction(name: "main", stage: .compute))))
            let bindings = try XCTUnwrap(device.makeShaderBindingSet(layout: .init(bindings: [
                .init(binding: 0, type: .uniformBuffer, arrayLength: 2),
                .init(binding: 1, type: .storageBuffer, arrayLength: 2),
                .init(binding: 2, type: .textureSampler, arrayLength: 2),
                .init(binding: 3, type: .storageBuffer, arrayLength: 1),
                .init(binding: 4, type: .storageTexture, arrayLength: 1)
            ])))
            let samplers = try (0..<2).map { _ in
                try XCTUnwrap(device.makeSamplerState(descriptor: .init()))
            }
            func input(_ values: [Float]) throws -> BufferBindingInfo {
                let buffer = try XCTUnwrap(device.makeBuffer(length: 512,
                    storageMode: .shared, cpuCacheMode: .defaultCache))
                let memory = try XCTUnwrap(buffer.contents()).assumingMemoryBound(to: Float.self)
                memory.initialize(repeating: -1000, count: 128)
                for (index, value) in values.enumerated() { memory[64 + index] = value }
                buffer.flush()
                return BufferBindingInfo(buffer: buffer, offset: 256, length: 16)
            }
            var recordings: [(CommandBuffer, GPUBuffer, GPUBuffer, [Float])] = []
            for order in 0..<2 {
                let command = try XCTUnwrap(queue.makeCommandBuffer())
                let colors: [AnyColor] = order == 0
                    ? [AnyColor(1, 0, 0, 1, colorSpace: SRGB.descriptor), AnyColor(0, 1, 0, 1, colorSpace: SRGB.descriptor)]
                    : [AnyColor(0, 0, 1, 1, colorSpace: SRGB.descriptor), AnyColor(1, 1, 0, 1, colorSpace: SRGB.descriptor)]
                let textures = try colors.map { color in
                    let texture = try XCTUnwrap(device.makeTexture(descriptor: .init(textureType: .type2D,
                        pixelFormat: .rgba8Unorm, width: 1, height: 1, usage: [.renderTarget, .sampled])))
                    let clear = try XCTUnwrap(command.makeRenderCommandEncoder(descriptor: .init(colorAttachments: [
                        .init(renderTarget: texture, loadAction: .clear, storeAction: .store, clearColor: color)
                    ])))
                    clear.endEncoding()
                    return texture
                }
                let offset = Float(order * 100)
                bindings.setBufferArray(try [
                    input([10 + offset, 11, 12, 13]), input([20 + offset, 21, 22, 23])
                ], binding: 0)
                bindings.setBufferArray(try [
                    input([1, 2, 3, 4]), input([5, 6, 7, 8])
                ], binding: 1)
                if order == 0 {
                    bindings.setSamplerStateArray(samplers, binding: 2)
                    bindings.setTextureArray(textures, binding: 2)
                } else {
                    bindings.setTextureArray(textures, binding: 2)
                    bindings.setSamplerStateArray(Array(samplers.reversed()), binding: 2)
                }
                let output = try XCTUnwrap(device.makeBuffer(length: 64,
                    storageMode: .shared, cpuCacheMode: .defaultCache))
                let image = try XCTUnwrap(device.makeTexture(descriptor: .init(textureType: .type2D,
                    pixelFormat: .rgba32Float, width: 1, height: 1, usage: [.storage, .copySource])))
                let imageReadback = try XCTUnwrap(device.makeBuffer(length: 256,
                    storageMode: .shared, cpuCacheMode: .defaultCache))
                bindings.setBuffer(output, offset: 0, length: 64, binding: 3)
                bindings.setTexture(image, binding: 4)
                let encoder = try XCTUnwrap(command.makeComputeCommandEncoder())
                encoder.setComputePipelineState(pipeline)
                encoder.setResource(bindings, index: 0)
                encoder.dispatch(numGroupX: 1, numGroupY: 1, numGroupZ: 1)
                encoder.endEncoding()
                let copy = try XCTUnwrap(command.makeCopyCommandEncoder())
                copy.copy(from: image, sourceOffset: .init(layer: 0, level: 0, x: 0, y: 0, z: 0),
                    to: imageReadback, destinationOffset: .init(offset: 0, imageWidth: 16, imageHeight: 1),
                    size: .init(width: 1, height: 1, depth: 1))
                copy.endEncoding()
                let texels: [Float] = order == 0
                    ? [1, 0, 0, 1, 0, 1, 0, 1] : [0, 0, 1, 1, 1, 1, 0, 1]
                recordings.append((command, output, imageReadback,
                    [11 + offset, 13, 15, 17, 25 + offset, 27, 29, 31] + texels))
            }

            // Replace and shorten bindings after both commands have captured their values.
            bindings.setBufferArray(try [input([900, 901, 902, 903])], binding: 0)
            bindings.setBufferArray(try [input([800, 801, 802, 803])], binding: 1)
            bindings.setTextureArray([], binding: 2)
            bindings.setSamplerStateArray([], binding: 2)
            for (command, output, imageReadback, expected) in recordings.reversed() {
                let completed = DispatchSemaphore(value: 0)
                command.addCompletedHandler { _ in completed.signal() }
                XCTAssertNoThrow(try command.commit())
                XCTAssertEqual(completed.wait(timeout: .now() + 30), .success)
                let values = try XCTUnwrap(output.contents()).assumingMemoryBound(to: Float.self)
                XCTAssertEqual(Array(UnsafeBufferPointer(start: values, count: 16)), expected)
                let pixel = try XCTUnwrap(imageReadback.contents()).assumingMemoryBound(to: Float.self)
                XCTAssertEqual(Array(UnsafeBufferPointer(start: pixel, count: 4)), Array(expected.prefix(4)))
            }
        }
    }

    @MainActor
    func testResolvedLayoutsRemainSeparateFromCopiedBindingValues() async throws {
        try await withDevice { device in
            let texture = try XCTUnwrap(device.makeTexture(descriptor: .init(textureType: .type2D,
                pixelFormat: .rgba8Unorm, width: 1, height: 1, usage: .sampled)) as? VulkanImageView)
            let bindingSet = try XCTUnwrap(device.makeShaderBindingSet(layout: .init(bindings: [
                .init(binding: 0, type: .texture, arrayLength: 1),
                .init(binding: 1, type: .texture, arrayLength: 1)
            ])) as? VulkanShaderBindingSet)
            bindingSet.setTexture(texture, binding: 0)
            bindingSet.setTexture(texture, binding: 1)
            let original = try XCTUnwrap(bindingSet.makeDescriptorSet())
            original.updateImageViewLayouts([
                texture.imageView: .init(imageView: texture.captureBacking(), layout: VK_IMAGE_LAYOUT_GENERAL)
            ])
            let captured = original.bindings
            let copy = try XCTUnwrap(bindingSet.makeDescriptorSet())
            copy.updateBindings(captured)
            var images: VulkanDescriptorSet.ImageLayoutMap = [:]
            var views: VulkanDescriptorSet.ImageViewLayoutMap = [:]
            original.collectImageViewLayouts(&images, &views)
            XCTAssertEqual(views[texture.imageView]?.layout, VK_IMAGE_LAYOUT_GENERAL)
            images.removeAll()
            views.removeAll()
            copy.collectImageViewLayouts(&images, &views)
            XCTAssertEqual(views[texture.imageView]?.layout, VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL)
        }
    }

    // Regenerate with glslc -fshader-stage=fragment --target-env=vulkan1.3 -O
    // -DSELECTED_TEXTURE=0, 1, 2 or 3; validate with spirv-val --target-env vulkan1.3.
    static let multiSetSource = """
    #version 450
    layout(set = 0, binding = 0) uniform sampler2D firstTexture;
    layout(set = 0, binding = 1) uniform sampler2D alternateTexture;
    layout(set = 1, binding = 0) uniform sampler2D secondTexture;
    layout(location = 0) out vec4 color;
    void main() {
    #if SELECTED_TEXTURE == 0
        color = texture(firstTexture, vec2(0.5));
    #elif SELECTED_TEXTURE == 1
        color = texture(secondTexture, vec2(0.5));
    #elif SELECTED_TEXTURE == 2
        color = texture(firstTexture, vec2(0.5)) + texture(secondTexture, vec2(0.5));
    #else
        color = texture(alternateTexture, vec2(0.5)) + texture(secondTexture, vec2(0.5));
    #endif
    }
    """
    private static let multiSetSPIRV = [
        subsetSPIRV[0],
        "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"
    ]

    // Use multiSetSource with -O0 and SELECTED_TEXTURE=0 or 2 to preserve
    // identical declared layouts while changing which sets are active.
    private static let compatibleSetSPIRV = [
        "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"
    ]

    // Regenerate with glslc -fshader-stage=fragment --target-env=vulkan1.3 -O
    // -DSELECTED_TEXTURE=0, 1 or 2; validate with spirv-val --target-env vulkan1.3.
    static let subsetSource = """
    #version 450
    layout(set = 0, binding = 0) uniform sampler2D firstTexture;
    layout(set = 0, binding = 1) uniform sampler2D secondTexture;
    layout(location = 0) out vec4 color;
    void main() {
    #if SELECTED_TEXTURE == 0
        color = texture(firstTexture, vec2(0.5));
    #elif SELECTED_TEXTURE == 1
        color = texture(secondTexture, vec2(0.5));
    #else
        color = texture(firstTexture, vec2(0.5)) + texture(secondTexture, vec2(0.5));
    #endif
    }
    """
    private static let subsetSPIRV = [
        "AwIjBwAGAQALAA0AEwAAAAAAAAARAAIAAQAAAAsABgABAAAAR0xTTC5zdGQuNDUwAAAAAA4AAwAAAAAAAQAAAA8ABwAEAAAABAAAAG1haW4AAAAACQAAAA0AAAAQAAMABAAAAAcAAABHAAQACQAAAB4AAAAAAAAARwAEAA0AAAAhAAAAAAAAAEcABAANAAAAIgAAAAAAAAATAAIAAgAAACEAAwADAAAAAgAAABYAAwAGAAAAIAAAABcABAAHAAAABgAAAAQAAAAgAAQACAAAAAMAAAAHAAAAOwAEAAgAAAAJAAAAAwAAABkACQAKAAAABgAAAAEAAAAAAAAAAAAAAAAAAAABAAAAAAAAABsAAwALAAAACgAAACAABAAMAAAAAAAAAAsAAAA7AAQADAAAAA0AAAAAAAAAFwAEAA8AAAAGAAAAAgAAACsABAAGAAAAEAAAAAAAAD8sAAUADwAAABEAAAAQAAAAEAAAADYABQACAAAABAAAAAAAAAADAAAA+AACAAUAAAA9AAQACwAAAA4AAAANAAAAVwAFAAcAAAASAAAADgAAABEAAAA+AAMACQAAABIAAAD9AAEAOAABAA==",
        "AwIjBwAGAQALAA0AEwAAAAAAAAARAAIAAQAAAAsABgABAAAAR0xTTC5zdGQuNDUwAAAAAA4AAwAAAAAAAQAAAA8ABwAEAAAABAAAAG1haW4AAAAACQAAAA0AAAAQAAMABAAAAAcAAABHAAQACQAAAB4AAAAAAAAARwAEAA0AAAAhAAAAAQAAAEcABAANAAAAIgAAAAAAAAATAAIAAgAAACEAAwADAAAAAgAAABYAAwAGAAAAIAAAABcABAAHAAAABgAAAAQAAAAgAAQACAAAAAMAAAAHAAAAOwAEAAgAAAAJAAAAAwAAABkACQAKAAAABgAAAAEAAAAAAAAAAAAAAAAAAAABAAAAAAAAABsAAwALAAAACgAAACAABAAMAAAAAAAAAAsAAAA7AAQADAAAAA0AAAAAAAAAFwAEAA8AAAAGAAAAAgAAACsABAAGAAAAEAAAAAAAAD8sAAUADwAAABEAAAAQAAAAEAAAADYABQACAAAABAAAAAAAAAADAAAA+AACAAUAAAA9AAQACwAAAA4AAAANAAAAVwAFAAcAAAASAAAADgAAABEAAAA+AAMACQAAABIAAAD9AAEAOAABAA==",
        "AwIjBwAGAQALAA0AFwAAAAAAAAARAAIAAQAAAAsABgABAAAAR0xTTC5zdGQuNDUwAAAAAA4AAwAAAAAAAQAAAA8ACAAEAAAABAAAAG1haW4AAAAACQAAAA0AAAATAAAAEAADAAQAAAAHAAAARwAEAAkAAAAeAAAAAAAAAEcABAANAAAAIQAAAAAAAABHAAQADQAAACIAAAAAAAAARwAEABMAAAAhAAAAAQAAAEcABAATAAAAIgAAAAAAAAATAAIAAgAAACEAAwADAAAAAgAAABYAAwAGAAAAIAAAABcABAAHAAAABgAAAAQAAAAgAAQACAAAAAMAAAAHAAAAOwAEAAgAAAAJAAAAAwAAABkACQAKAAAABgAAAAEAAAAAAAAAAAAAAAAAAAABAAAAAAAAABsAAwALAAAACgAAACAABAAMAAAAAAAAAAsAAAA7AAQADAAAAA0AAAAAAAAAFwAEAA8AAAAGAAAAAgAAACsABAAGAAAAEAAAAAAAAD8sAAUADwAAABEAAAAQAAAAEAAAADsABAAMAAAAEwAAAAAAAAA2AAUAAgAAAAQAAAAAAAAAAwAAAPgAAgAFAAAAPQAEAAsAAAAOAAAADQAAAFcABQAHAAAAEgAAAA4AAAARAAAAPQAEAAsAAAAUAAAAEwAAAFcABQAHAAAAFQAAABQAAAARAAAAgQAFAAcAAAAWAAAAEgAAABUAAAA+AAMACQAAABYAAAD9AAEAOAABAA=="
    ]

    // Regenerate with glslc -fshader-stage=compute --target-env=vulkan1.3 -O.
    // Validate the result with spirv-val --target-env vulkan1.3.
    static let computeSource = """
    #version 450
    layout(local_size_x = 1) in;
    layout(set = 0, binding = 0, std140) uniform Uniforms { vec4 value; } parameters[2];
    layout(set = 0, binding = 1, std430) readonly buffer Inputs { vec4 value; } inputs[2];
    layout(set = 0, binding = 2) uniform sampler2D sources[2];
    layout(set = 0, binding = 3, std430) buffer Output { vec4 values[4]; } outputData;
    layout(set = 0, binding = 4, rgba32f) uniform writeonly image2D outputImage;
    void main() {
        outputData.values[0] = parameters[0].value + inputs[0].value;
        outputData.values[1] = parameters[1].value + inputs[1].value;
        outputData.values[2] = textureLod(sources[0], vec2(0.5), 0.0);
        outputData.values[3] = textureLod(sources[1], vec2(0.5), 0.0);
        imageStore(outputImage, ivec2(0), outputData.values[0]);
    }
    """
    private static let computeSPIRV = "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"
}
#endif
