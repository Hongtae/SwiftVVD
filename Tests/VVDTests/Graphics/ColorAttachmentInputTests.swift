import Foundation
import XCTest
@testable import VVD

final class ColorAttachmentInputTests: XCTestCase {
    func testAttachmentIndexAndDescriptorBindingRemainIndependent() throws {
        let shader = try AttachmentShaderFixtures.shader("update_fragment")
        let input = try XCTUnwrap(shader.attachmentInputs.first)
        XCTAssertEqual(input.set, 0)
        XCTAssertEqual(input.binding, 7)
        XCTAssertEqual(input.attachmentIndex, 2)
        XCTAssertEqual(shader.functions.first?.attachmentInputs, [0])
        XCTAssertTrue(shader.resources.isEmpty)
        XCTAssertTrue(shader.descriptors.isEmpty)
        let seed = try AttachmentShaderFixtures.shader("seed_fragment")
        XCTAssertTrue(seed.attachmentInputs.isEmpty)
        XCTAssertEqual(shader.attachmentInputs.count, 1)
    }

#if ENABLE_METAL
    func testMetalCompleteBuffersThroughDeviceFactories() throws {
        let device = try XCTUnwrap(MetalGraphicsDevice())
        try validateAttachmentInputIndices(device: device)
        try validateBuffers(device: device, transient: false)
        try validateHalfCoverage(device: device, transient: false)
    }

    func testMetalTransientAttachmentBuffers() throws {
        let device = try XCTUnwrap(MetalGraphicsDevice())
        try validateBuffers(device: device, transient: true)
        try validateHalfCoverage(device: device, transient: true)
    }

    func testMetalColorInputFormatsFollowPipelineAttachments() throws {
        try validateColorInputFormats(device: XCTUnwrap(MetalGraphicsDevice()))
    }

    func testMetalRejectsMissingAttachmentBeforeSubmission() throws {
        try validateMissingAttachment(device: XCTUnwrap(MetalGraphicsDevice()))
    }

    func testMetalOrdinaryBindingsRetainRecordedResources() throws {
        try validateOrdinaryBindings(device: XCTUnwrap(MetalGraphicsDevice()))
    }

    func testMetalSharedPipelineKeepsCommandResourcesIndependent() throws {
        try validateSharedPipeline(device: XCTUnwrap(MetalGraphicsDevice()))
    }

    func testMetalPipelineTransitionsRetainOrdinaryBindings() throws {
        try validatePipelineTransitions(device: XCTUnwrap(MetalGraphicsDevice()))
    }

    func testMetalUnusedOrdinaryBindingNeedsNoResource() throws {
        try validateUnusedOrdinaryBinding(device: XCTUnwrap(MetalGraphicsDevice()))
    }

    func testMetalRejectsUnsupportedInputPipeline() throws {
        try validateUnsupportedPipeline(device: XCTUnwrap(MetalGraphicsDevice()))
    }
#endif

#if ENABLE_VULKAN
    private func makeVulkanDevice() throws -> VulkanGraphicsDevice {
#if os(macOS)
        let extensions = ["VK_KHR_portability_enumeration"]
#else
        let extensions: [String] = []
#endif
        let instance = try XCTUnwrap(VulkanInstance(
            requiredExtensions: extensions, enableValidation: true, enableDebugUtils: true))
        let physical = try XCTUnwrap(instance.physicalDevices.first)
        let device = try XCTUnwrap(VulkanGraphicsDevice(instance: instance, physicalDevice: physical,
            requiredExtensions: [], optionalExtensions: []))
        XCTAssertTrue(device.dynamicRenderingLocalReadSupported)
        return device
    }

    func testVulkanCompleteBuffersThroughDeviceFactories() throws {
        let device = try makeVulkanDevice()
        try validateAttachmentInputIndices(device: device)
        try validateBuffers(device: device, transient: false)
        try validateHalfCoverage(device: device, transient: false)
    }

    func testVulkanColorInputFormatsFollowPipelineAttachments() throws {
        try validateColorInputFormats(device: makeVulkanDevice())
    }

    func testVulkanOrdinaryBindingsRetainRecordedResources() throws {
        try validateOrdinaryBindings(device: makeVulkanDevice())
    }

    func testVulkanSharedPipelineKeepsCommandResourcesIndependent() throws {
        try validateSharedPipeline(device: makeVulkanDevice())
    }

    func testVulkanRejectsMissingAttachmentBeforeSubmission() throws {
        try validateMissingAttachment(device: makeVulkanDevice())
    }

    func testVulkanRejectsUnsupportedInputPipeline() throws {
        try validateUnsupportedPipeline(device: makeVulkanDevice())
    }

    func testVulkanAttachmentCommandCanBeSubmittedAgain() throws {
        try validateInputRead(device: makeVulkanDevice(), function: "read_fragment", submissions: 3)
    }

    func testVulkanPipelineTransitionsRetainOrdinaryBindings() throws {
        try validatePipelineTransitions(device: makeVulkanDevice())
    }

    func testVulkanUnusedOrdinaryBindingNeedsNoResource() throws {
        try validateUnusedOrdinaryBinding(device: makeVulkanDevice())
    }

    func testVulkanRejectsMissingOrdinaryBindingsBeforeSubmission() throws {
        let device = try makeVulkanDevice()
        let pipeline = try makePipeline(device: device, function: "sample_fragment", mask: .all)
        let command = try XCTUnwrap(device.makeCommandQueue(flags: .render)?.makeCommandBuffer())
        let targets = try [PixelFormat.rgba8Unorm, .rg16Float, .rgba8Unorm].map {
            try makeTexture(device: device, format: $0, transient: false)
        }
        let encoder = try XCTUnwrap(command.makeRenderCommandEncoder(descriptor: .init(colorAttachments:
            targets.map { .init(renderTarget: $0, loadAction: .clear, storeAction: .store) })))
        encoder.setRenderPipelineState(pipeline)
        encoder.draw(vertexStart: 0, vertexCount: 3, instanceCount: 1, baseInstance: 0)
        encoder.endEncoding()
        XCTAssertFalse(command.commit())
        XCTAssertEqual(command.status, .ready)
    }
#endif

    private func validateAttachmentInputIndices(device: GraphicsDevice) throws {
        let fixtures: [(name: String, indices: [Int])] = [
            ("contract_vertex", []),
            ("seed_fragment", []),
            ("update_fragment", [2]),
            ("half_read", [1])
        ]
        for fixture in fixtures {
            let module = try XCTUnwrap(device.makeShaderModule(
                from: AttachmentShaderFixtures.shader(fixture.name)))
            let function = try XCTUnwrap(
                module.makeFunction(name: fixture.name,
                                    stage: fixture.name == "contract_vertex" ? .vertex : .fragment))
            XCTAssertEqual(
                function.colorAttachmentInputIndices, fixture.indices,
                fixture.name)
        }
    }

    private func validateHalfCoverage(device: GraphicsDevice, transient: Bool)
        throws
    {
        let vertex = try XCTUnwrap(
            device.makeShaderModule(
                from: AttachmentShaderFixtures.shader("contract_vertex")))
        func pipeline(_ name: String) throws -> RenderPipelineState {
            let fragment = try XCTUnwrap(
                device.makeShaderModule(
                    from: AttachmentShaderFixtures.shader(name)))
            var output = BlendState.opaque
            output.writeMask = name == "half_read" ? [.red, .green] : []
            var coverage = BlendState.opaque
            coverage.writeMask = name == "half_read" ? [] : [.red, .green]
            var reflection = PipelineReflection()
            let result = try XCTUnwrap(
                device.makeRenderPipelineState(
                    descriptor: RenderPipelineDescriptor(
                        vertexFunction: vertex.makeFunction(
                            name: "contract_vertex", stage: .vertex),
                        fragmentFunction: fragment.makeFunction(name: name, stage: .fragment),
                        colorAttachments: [
                            .init(
                                index: 0, pixelFormat: .rg16Float,
                                blendState: output),
                            .init(
                                index: 1, pixelFormat: .rg16Float,
                                blendState: coverage)
                        ],
                        primitiveTopology: .triangle), reflection: &reflection))
            XCTAssertTrue(reflection.resources.isEmpty)
            return result
        }
        let seed = try pipeline("half_seed")
        let update = try pipeline("half_update")
        let read = try pipeline("half_read")
        let queue = try XCTUnwrap(device.makeCommandQueue(flags: .render))
        for scenario in 0..<3 {
            let command = try XCTUnwrap(queue.makeCommandBuffer())
            let output = try makeTexture(
                device: device, format: .rg16Float, transient: false)
            let coverage = try makeTexture(
                device: device, format: .rg16Float, transient: transient)
            let encoder = try XCTUnwrap(
                command.makeRenderCommandEncoder(
                    descriptor: .init(colorAttachments: [
                        .init(
                            renderTarget: output, loadAction: .clear,
                            storeAction: .store),
                        .init(
                            renderTarget: coverage, loadAction: .dontCare,
                            storeAction: .dontCare)
                    ])))
            func draw(_ state: RenderPipelineState, x: Int = 0, width: Int = 24)
            {
                encoder.setRenderPipelineState(state)
                encoder.setScissorRect(
                    .init(x: x, y: 0, width: width, height: 12))
                encoder.draw(
                    vertexStart: 0, vertexCount: 3, instanceCount: 1,
                    baseInstance: 0)
            }
            draw(seed)
            if scenario > 0 { draw(update); draw(update) }
            if scenario == 2 {
                draw(read, width: 12)
                draw(update)
                draw(read, x: 12, width: 12)
            } else {
                draw(read)
            }
            encoder.endEncoding()
            let actual = try readback(
                device: device, command: command, output: output, submissions: 3
            )
            var expected: [UInt8] = []
            for y in 0..<12 {
                for x in 0..<24 {
                    var values = [
                        Float16(Float(x % 8 + 1) / 16),
                        Float16(Float(y % 6 + 1) / 32)
                    ]
                    let count =
                        scenario == 0 ? 0 : scenario == 2 && x >= 12 ? 3 : 2
                    for _ in 0..<count {
                        values[0] = Float16(Float(values[0]) + 1 / 1024)
                        values[1] = Float16(Float(values[1]) - 1 / 2048)
                    }
                    for value in values {
                        expected.append(
                            UInt8(truncatingIfNeeded: value.bitPattern))
                        expected.append(
                            UInt8(truncatingIfNeeded: value.bitPattern >> 8))
                    }
                }
            }
            XCTAssertEqual(
                Data(actual), Data(expected),
                "\(device.name)/RG16Float/\(scenario)/transient=\(transient)")
        }
    }

    private func validateUnsupportedPipeline(device: GraphicsDevice) throws {
        let vertex = try XCTUnwrap(device.makeShaderModule(from: AttachmentShaderFixtures.shader("contract_vertex")))
        let fragment = try XCTUnwrap(device.makeShaderModule(from: AttachmentShaderFixtures.shader("read_fragment")))
        for (format, samples) in [(PixelFormat.depth32Float, 1), (.rgba8Unorm, 4)] {
            let descriptor = RenderPipelineDescriptor(
                vertexFunction: vertex.makeFunction(name: "contract_vertex", stage: .vertex),
                fragmentFunction: fragment.makeFunction(name: "read_fragment", stage: .fragment),
                colorAttachments: [
                    .init(index: 0, pixelFormat: .rgba8Unorm, blendState: .opaque),
                    .init(index: 1, pixelFormat: .rg16Float, blendState: .opaque),
                    .init(index: 2, pixelFormat: format, blendState: .opaque)],
                primitiveTopology: .triangle, rasterSampleCount: samples)
            XCTAssertNil(device.makeRenderPipelineState(descriptor: descriptor, reflection: nil))
        }
    }

    private func validateMissingAttachment(device: GraphicsDevice) throws {
        let pipeline = try makePipeline(device: device, function: "read_fragment", mask: .all)
        let command = try XCTUnwrap(device.makeCommandQueue(flags: .render)?.makeCommandBuffer())
        let output = try makeTexture(device: device, format: .rgba8Unorm, transient: false)
        let encoder = try XCTUnwrap(command.makeRenderCommandEncoder(descriptor: RenderPassDescriptor(
            colorAttachments: [.init(renderTarget: output, loadAction: .clear, storeAction: .store)])))
        encoder.setRenderPipelineState(pipeline)
        encoder.draw(vertexStart: 0, vertexCount: 3, instanceCount: 1, baseInstance: 0)
        encoder.endEncoding()
        XCTAssertFalse(command.commit())
        XCTAssertEqual(command.status, .ready)
    }

    private struct Draw {
        let function: String
        var mask: ColorWriteMask = .all
        var rect: ScissorRect? = nil
    }

    private func makeTexture(device: GraphicsDevice, format: PixelFormat, transient: Bool) throws -> Texture {
        if transient {
            return try XCTUnwrap(device.makeTransientRenderTarget(type: .type2D,
                pixelFormat: format, width: 24, height: 12, depth: 1))
        }
        return try XCTUnwrap(device.makeTexture(descriptor: TextureDescriptor(textureType: .type2D,
            pixelFormat: format, width: 24, height: 12, usage: [.renderTarget, .copySource])))
    }

    private func makePipeline(
        device: GraphicsDevice, function: String, mask: ColorWriteMask,
        inputFormat: PixelFormat = .rgba8Unorm
    ) throws -> RenderPipelineState {
        let vertex = try XCTUnwrap(device.makeShaderModule(from: AttachmentShaderFixtures.shader("contract_vertex")))
        let fragment = try XCTUnwrap(device.makeShaderModule(from: AttachmentShaderFixtures.shader(function)))
        var output = BlendState.opaque
        output.writeMask = ["read_fragment", "spill_fragment", "sample_fragment", "ordinary_fragment", "unused_fragment"].contains(function) ? .all : []
        var coverage = BlendState.opaque
        coverage.writeMask = []
        var layer = BlendState.opaque
        layer.writeMask = ["read_fragment", "sample_fragment", "ordinary_fragment", "unused_fragment"].contains(function) ? [] : mask
        var reflection = PipelineReflection()
        let pipeline = try XCTUnwrap(device.makeRenderPipelineState(descriptor: RenderPipelineDescriptor(
            vertexFunction: vertex.makeFunction(name: "contract_vertex", stage: .vertex),
            fragmentFunction: fragment.makeFunction(name: function, stage: .fragment),
            colorAttachments: [
                .init(index: 0, pixelFormat: .rgba8Unorm, blendState: output),
                .init(index: 1, pixelFormat: .rg16Float, blendState: coverage),
                .init(index: 2, pixelFormat: inputFormat, blendState: layer)],
            primitiveTopology: .triangle), reflection: &reflection))
        if function == "sample_fragment" || function == "ordinary_fragment" {
            XCTAssertTrue(reflection.resources.contains { $0.set == 0 && $0.binding == 3 })
            XCTAssertFalse(reflection.resources.contains { $0.set == 0 && $0.binding == 7 })
        } else {
            XCTAssertTrue(reflection.resources.isEmpty, "Color inputs are not ordinary resource bindings")
        }
        return pipeline
    }

    private func validateInputRead(
        device: GraphicsDevice, function: String, submissions: Int = 1,
        inputFormat: PixelFormat = .rgba8Unorm,
        expected: [UInt8] = [7, 11, 13, 255]
    ) throws {
        let command = try XCTUnwrap(device.makeCommandQueue(flags: .render)?.makeCommandBuffer())
        let output = try makeTexture(device: device, format: .rgba8Unorm, transient: false)
        let coverage = try makeTexture(device: device, format: .rg16Float, transient: false)
        let layer = try makeTexture(device: device, format: inputFormat, transient: false)
        let encoder = try XCTUnwrap(command.makeRenderCommandEncoder(descriptor: .init(colorAttachments: [
            .init(renderTarget: output, loadAction: .clear, storeAction: .store),
            .init(renderTarget: coverage, loadAction: .dontCare, storeAction: .dontCare),
            .init(renderTarget: layer, loadAction: .clear, storeAction: .store,
                  clearColor: AnyColor(7.0 / 255, 11.0 / 255, 13.0 / 255, 1, colorSpace: SRGB.descriptor))])))
        encoder.setRenderPipelineState(
            try makePipeline(
                device: device, function: function, mask: .all,
                inputFormat: inputFormat))
        encoder.draw(vertexStart: 0, vertexCount: 3, instanceCount: 1, baseInstance: 0)
        encoder.endEncoding()
        let actual = try readback(device: device, command: command, output: output, submissions: submissions)
        XCTAssertEqual(
            actual, Array(repeating: expected, count: 24 * 12).flatMap { $0 },
            "\(device.name)/\(inputFormat)")
    }

    private func validateColorInputFormats(device: GraphicsDevice) throws {
        let formats: [(PixelFormat, [UInt8])] = [
            (.r8Unorm, [7, 0, 0, 255]),
            (.r16Float, [7, 0, 0, 255]),
            (.rg32Float, [7, 11, 0, 255]),
            (.bgra8Unorm, [7, 11, 13, 255]),
            (.rgba16Float, [7, 11, 13, 255]),
            (.rgba32Float, [7, 11, 13, 255])
        ]
        for (format, expected) in formats {
            try validateInputRead(
                device: device, function: "read_fragment", submissions: 3,
                inputFormat: format, expected: expected)
        }
    }

    private func validateUnusedOrdinaryBinding(device: GraphicsDevice) throws {
        let shader = try AttachmentShaderFixtures.shader("unused_fragment")
        let unused = try XCTUnwrap(shader.resources.firstIndex { $0.set == 0 && $0.binding == 3 })
        let entry = try XCTUnwrap(shader.functions.first)
        XCTAssertTrue(entry.declaredResources.contains(unused))
        XCTAssertFalse(entry.resources.contains(unused))
        XCTAssertTrue(shader.descriptors.contains { $0.set == 0 && $0.binding == 3 })
        try validateInputRead(device: device, function: "unused_fragment")
    }

    private func validatePipelineTransitions(device: GraphicsDevice) throws {
        let command = try XCTUnwrap(device.makeCommandQueue(flags: .render)?.makeCommandBuffer())
        let sampled = try XCTUnwrap(device.makeTexture(descriptor: .init(textureType: .type2D,
            pixelFormat: .rgba8Unorm, width: 24, height: 12, usage: [.renderTarget, .sampled])))
        let replacement = try XCTUnwrap(device.makeTexture(descriptor: .init(textureType: .type2D,
            pixelFormat: .rgba8Unorm, width: 24, height: 12, usage: [.renderTarget, .sampled])))
        for (texture, red) in [(sampled, 17), (replacement, 29)] {
            let clear = try XCTUnwrap(command.makeRenderCommandEncoder(descriptor: .init(colorAttachments: [
                .init(renderTarget: texture, loadAction: .clear, storeAction: .store,
                      clearColor: AnyColor(Double(red) / 255, 0, 0, 1, colorSpace: SRGB.descriptor))])))
            clear.endEncoding()
        }
        let bindings = try XCTUnwrap(device.makeShaderBindingSet(layout: .init(bindings: [
            .init(binding: 3, type: .texture, arrayLength: 1),
            .init(binding: 5, type: .sampler, arrayLength: 1)])))
        bindings.setTexture(sampled, binding: 3)
        bindings.setSamplerState(try XCTUnwrap(device.makeSamplerState(descriptor: .init())), binding: 5)
        let output = try makeTexture(device: device, format: .rgba8Unorm, transient: false)
        let coverage = try makeTexture(device: device, format: .rg16Float, transient: false)
        let layer = try makeTexture(device: device, format: .rgba8Unorm, transient: false)
        let encoder = try XCTUnwrap(command.makeRenderCommandEncoder(descriptor: .init(colorAttachments: [
            .init(renderTarget: output, loadAction: .clear, storeAction: .store),
            .init(renderTarget: coverage, loadAction: .dontCare, storeAction: .dontCare),
            .init(renderTarget: layer, loadAction: .clear, storeAction: .dontCare,
                  clearColor: AnyColor(0, 2.0 / 255, 3.0 / 255, 0, colorSpace: SRGB.descriptor))])))
        for (region, function) in ["sample_fragment", "ordinary_fragment", "read_fragment", "sample_fragment"].enumerated() {
            encoder.setRenderPipelineState(try makePipeline(device: device, function: function, mask: .all))
            if region == 0 { encoder.setResource(bindings, index: 0) }
            encoder.setScissorRect(ScissorRect(x: region * 6, y: 0, width: 6, height: 12))
            encoder.draw(vertexStart: 0, vertexCount: 3, instanceCount: 1, baseInstance: 0)
        }
        encoder.endEncoding()
        bindings.setTexture(replacement, binding: 3)
        let actual = try readback(device: device, command: command, output: output)
        let expected: [UInt8] = (0..<12).flatMap { _ in
            (0..<24).flatMap { x -> [UInt8] in
                if x < 6 || x >= 18 { return [17, 2, 3, 255] }
                if x < 12 { return [17, 0, 0, 255] }
                return [0, 2, 3, 0]
            }
        }
        XCTAssertEqual(actual, expected, "\(device.name)/input-ordinary-no-resource-input")
    }

    private func validateOrdinaryBindings(device: GraphicsDevice) throws {
        let pipeline = try makePipeline(device: device, function: "sample_fragment", mask: .all)
        let bindings = try XCTUnwrap(device.makeShaderBindingSet(layout: .init(bindings: [
            .init(binding: 3, type: .texture, arrayLength: 1),
            .init(binding: 5, type: .sampler, arrayLength: 1)])))
        let sampler = try XCTUnwrap(device.makeSamplerState(descriptor: .init()))
        // Completion can signal before its retained command releases the queue.
        // Reuse one queue so this resource-snapshot guard also works on devices
        // that expose only a single graphics queue.
        let queue = try XCTUnwrap(device.makeCommandQueue(flags: .render))
        for repetition in 0..<4 {
            let command = try XCTUnwrap(queue.makeCommandBuffer())
            let sampled = try XCTUnwrap(device.makeTexture(descriptor: TextureDescriptor(textureType: .type2D,
                pixelFormat: .rgba8Unorm, width: 24, height: 12, usage: [.renderTarget, .sampled])))
            let replacement = try XCTUnwrap(device.makeTexture(descriptor: TextureDescriptor(textureType: .type2D,
                pixelFormat: .rgba8Unorm, width: 24, height: 12, usage: [.renderTarget, .sampled])))
            for (texture, red) in [(sampled, 17), (replacement, 29)] {
                let clear = try XCTUnwrap(command.makeRenderCommandEncoder(descriptor: .init(colorAttachments: [
                    .init(renderTarget: texture, loadAction: .clear, storeAction: .store,
                          clearColor: AnyColor(Double(red) / 255, 0, 0, 1, colorSpace: SRGB.descriptor))])))
                clear.endEncoding()
            }
            let output = try makeTexture(device: device, format: .rgba8Unorm, transient: false)
            let coverage = try makeTexture(device: device, format: .rg16Float, transient: false)
            let layer = try makeTexture(device: device, format: .rgba8Unorm, transient: false)
            let encoder = try XCTUnwrap(command.makeRenderCommandEncoder(descriptor: .init(colorAttachments: [
                .init(renderTarget: output, loadAction: .clear, storeAction: .store),
                .init(renderTarget: coverage, loadAction: .dontCare, storeAction: .dontCare),
                .init(renderTarget: layer, loadAction: .clear, storeAction: .dontCare,
                      clearColor: AnyColor(0, 2.0 / 255, 3.0 / 255, 0, colorSpace: SRGB.descriptor))])))
            bindings.setTexture(sampled, binding: 3)
            bindings.setSamplerState(sampler, binding: 5)
            encoder.setRenderPipelineState(pipeline)
            encoder.setResource(bindings, index: 0)
            encoder.draw(vertexStart: 0, vertexCount: 3, instanceCount: 1, baseInstance: 0)
            encoder.endEncoding()
            // Mutation after recording must not replace the captured texture.
            bindings.setTexture(replacement, binding: 3)
            let actual = try readback(device: device, command: command, output: output)
            XCTAssertEqual(actual, Array(repeating: [UInt8(17), 2, 3, 255], count: 24 * 12).flatMap { $0 },
                           "\(device.name)/ordinary-bindings/\(repetition)")
        }
    }

    private func validateSharedPipeline(device: GraphicsDevice) throws {
        let queue = try XCTUnwrap(device.makeCommandQueue(flags: .render))
        let pipeline = try makePipeline(device: device, function: "sample_fragment", mask: .all)
        let bindings = try XCTUnwrap(device.makeShaderBindingSet(layout: .init(bindings: [
            .init(binding: 3, type: .texture, arrayLength: 1),
            .init(binding: 5, type: .sampler, arrayLength: 1)])))
        bindings.setSamplerState(try XCTUnwrap(device.makeSamplerState(descriptor: .init())), binding: 5)

        let sampled = try (0..<3).map { _ in
            try XCTUnwrap(device.makeTexture(descriptor: .init(textureType: .type2D,
                pixelFormat: .rgba8Unorm, width: 24, height: 12, usage: [.renderTarget, .sampled])))
        }
        let setup = try XCTUnwrap(queue.makeCommandBuffer())
        for (texture, red) in zip(sampled, [17, 29, 43]) {
            let clear = try XCTUnwrap(setup.makeRenderCommandEncoder(descriptor: .init(colorAttachments: [
                .init(renderTarget: texture, loadAction: .clear, storeAction: .store,
                      clearColor: AnyColor(Double(red) / 255, 0, 0, 1, colorSpace: SRGB.descriptor))])))
            clear.endEncoding()
        }
        let completed = DispatchSemaphore(value: 0)
        setup.addCompletedHandler { _ in completed.signal() }
        guard setup.commit(), completed.wait(timeout: .now() + 30) == .success else {
            throw NSError(domain: "AttachmentSetup", code: 0)
        }

        var recordings: [(command: CommandBuffer, output: Texture, expected: [UInt8])] = []
        for (index, channels) in [[17, 2, 3, 255], [29, 7, 11, 255]].enumerated() {
            let command = try XCTUnwrap(queue.makeCommandBuffer())
            let output = try makeTexture(device: device, format: .rgba8Unorm, transient: false)
            let coverage = try makeTexture(device: device, format: .rg16Float, transient: false)
            let layer = try makeTexture(device: device, format: .rgba8Unorm, transient: false)
            let encoder = try XCTUnwrap(command.makeRenderCommandEncoder(descriptor: .init(colorAttachments: [
                .init(renderTarget: output, loadAction: .clear, storeAction: .store),
                .init(renderTarget: coverage, loadAction: .dontCare, storeAction: .dontCare),
                .init(renderTarget: layer, loadAction: .clear, storeAction: .dontCare,
                      clearColor: AnyColor(0, Double(channels[1]) / 255, Double(channels[2]) / 255, 0,
                                           colorSpace: SRGB.descriptor))])))
            bindings.setTexture(sampled[index], binding: 3)
            encoder.setRenderPipelineState(pipeline)
            encoder.setResource(bindings, index: 0)
            encoder.draw(vertexStart: 0, vertexCount: 3, instanceCount: 1, baseInstance: 0)
            encoder.endEncoding()
            recordings.append((command, output,
                Array(repeating: channels.map { UInt8($0) }, count: 24 * 12).flatMap { $0 }))
        }
        // Both commands share the pipeline but keep distinct recorded values.
        // Later mutation and reversed submission must not exchange either pass.
        bindings.setTexture(sampled[2], binding: 3)
        for recording in recordings.reversed() {
            let actual = try readback(device: device, command: recording.command, output: recording.output)
            XCTAssertEqual(actual, recording.expected, "\(device.name)/shared-pipeline")
        }
    }

    private func readback(device: GraphicsDevice, command: CommandBuffer, output: Texture, submissions: Int = 1) throws -> [UInt8] {
        let width = 24, height = 12
        let buffer = try XCTUnwrap(device.makeBuffer(length: 256 * height, storageMode: .shared, cpuCacheMode: .defaultCache))
        let copy = try XCTUnwrap(command.makeCopyCommandEncoder())
        copy.copy(from: output, sourceOffset: TextureOrigin(layer: 0, level: 0, x: 0, y: 0, z: 0),
                  to: buffer, destinationOffset: BufferImageOrigin(offset: 0, imageWidth: 64, imageHeight: height),
                  size: TextureSize(width: width, height: height, depth: 1))
        copy.endEncoding()
        let completed = DispatchSemaphore(value: 0)
        command.addCompletedHandler { _ in completed.signal() }
        let memory = try XCTUnwrap(buffer.contents()).assumingMemoryBound(to: UInt8.self)
        var actual: [UInt8] = []
        for submission in 0..<submissions {
            guard command.commit() else { throw NSError(domain: "AttachmentSubmission", code: submission) }
            guard completed.wait(timeout: .now() + 30) == .success else {
                throw NSError(domain: "AttachmentCompletion", code: submission)
            }
            XCTAssertEqual(command.status, .ready)
            let captured = (0..<height).flatMap { y in
                Array(UnsafeBufferPointer(start: memory + y * 256, count: width * 4))
            }
            if submission > 0 { XCTAssertEqual(captured, actual, "Repeated submission changed the complete buffer") }
            actual = captured
        }
        return actual
    }

    private func validateBuffers(device: GraphicsDevice, transient: Bool) throws {
        let width = 24, height = 12
        let seed: (Int, Int) -> [UInt8] = { x, y in [UInt8(x % 8 + 1), UInt8(y % 6 + 2), 3, 64] }
        let increment: ([UInt8], Int) -> [UInt8] = { values, count in
            zip(values, [1, 2, 3, 1]).map { UInt8(Int($0.0) + $0.1 * count) }
        }
        typealias Case = (name: String, draws: [Draw], expected: (Int, Int) -> [UInt8], loadPrevious: Bool)
        var cases: [Case] = [
            ("clear-read", [Draw(function: "read_fragment")], { _, _ in [0, 0, 0, 0] }, false),
            ("seed-read", [Draw(function: "seed_fragment"), Draw(function: "read_fragment")], seed, false),
            ("read-retains-input", [Draw(function: "seed_fragment"), Draw(function: "read_fragment"), Draw(function: "read_fragment")], seed, false),
            ("red-write-mask", [Draw(function: "seed_fragment"), Draw(function: "update_fragment", mask: .red), Draw(function: "read_fragment")],
                { x, y in var value = seed(x, y); value[0] += 1; return value }, false),
            ("spill-clears-input", [Draw(function: "seed_fragment"), Draw(function: "spill_fragment"), Draw(function: "update_fragment"), Draw(function: "read_fragment")],
                { _, _ in [1, 2, 3, 1] }, false),
            ("spill-clear-read", [Draw(function: "seed_fragment"), Draw(function: "spill_fragment"), Draw(function: "read_fragment")],
                { _, _ in [0, 0, 0, 0] }, false),
            ("partial-update-retains-neighbor", [Draw(function: "seed_fragment"),
                Draw(function: "update_fragment", rect: ScissorRect(x: 6, y: 3, width: 9, height: 4)), Draw(function: "read_fragment")],
                { x, y in increment(seed(x, y), (6..<15).contains(x) && (3..<7).contains(y) ? 1 : 0) }, false)
        ]
        for count in [1, 7, 64] {
            cases.append(("repeated-update-\(count)", [Draw(function: "seed_fragment")] +
                Array(repeating: Draw(function: "update_fragment"), count: count) + [Draw(function: "read_fragment")],
                { x, y in increment(seed(x, y), count) }, false))
        }
        let regions = (0..<7).map { ScissorRect(x: $0 * 3, y: 0, width: 3, height: height) }
        let grouped = ["seed_fragment", "update_fragment", "spill_fragment"].flatMap { function in
            regions.map { Draw(function: function, rect: $0) }
        }
        let chains = regions.flatMap { rect in
            ["seed_fragment", "update_fragment", "spill_fragment"].map { Draw(function: $0, rect: rect) }
        }
        let regionOracle: (Int, Int) -> [UInt8] = { x, y in x < 21 ? increment(seed(x, y), 1) : [0, 0, 0, 0] }
        cases.append(("disjoint-batched", grouped, regionOracle, false))
        cases.append(("disjoint-item-chains", chains, regionOracle, false))
        if !transient { cases.append(("store-load-next-pass", [Draw(function: "read_fragment")], seed, true)) }
        let queue = try XCTUnwrap(device.makeCommandQueue(flags: .render))
        var pipelines: [String: RenderPipelineState] = [:]
        for test in cases {
            for repetition in 0..<4 {
                let output = try makeTexture(device: device, format: .rgba8Unorm, transient: false)
                let coverage = try makeTexture(device: device, format: .rg16Float, transient: transient)
                let layer = try makeTexture(device: device, format: .rgba8Unorm, transient: transient)
                let command = try XCTUnwrap(queue.makeCommandBuffer())
                func encode(_ draws: [Draw], load: RenderPassAttachmentLoadAction) throws {
                    let encoder = try XCTUnwrap(command.makeRenderCommandEncoder(descriptor: RenderPassDescriptor(colorAttachments: [
                        .init(renderTarget: output, loadAction: .clear, storeAction: .store),
                        .init(renderTarget: coverage, loadAction: .dontCare, storeAction: .dontCare),
                        .init(renderTarget: layer, loadAction: load, storeAction: transient ? .dontCare : .store)])))
                    for draw in draws {
                        let key = "\(draw.function)/\(draw.mask.rawValue)"
                        if pipelines[key] == nil { pipelines[key] = try makePipeline(device: device, function: draw.function, mask: draw.mask) }
                        encoder.setRenderPipelineState(pipelines[key]!)
                        encoder.setScissorRect(draw.rect ?? ScissorRect(x: 0, y: 0, width: width, height: height))
                        encoder.draw(vertexStart: 0, vertexCount: 3, instanceCount: 1, baseInstance: 0)
                    }
                    encoder.endEncoding()
                }
                if test.loadPrevious { try encode([Draw(function: "seed_fragment")], load: .clear) }
                try encode(test.draws, load: test.loadPrevious ? .load : .clear)
                let actual = try readback(device: device, command: command, output: output)
                var expected: [UInt8] = []
                for y in 0..<height {
                    for x in 0..<width { expected.append(contentsOf: test.expected(x, y)) }
                }
                XCTAssertEqual(actual, expected, "\(device.name)/\(transient)/\(test.name)/\(repetition)")
            }
        }
    }
}
