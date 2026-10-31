import Foundation
import XCTest
@testable import VVD

final class DepthStencilLoadTests: XCTestCase {
#if ENABLE_METAL
    func testMetalIndependentDepthStencilLoads() throws {
        try validateLoads(device: XCTUnwrap(MetalGraphicsDevice()))
    }

    func testMetalDepthStencilResolvePreservesBothAspects() throws {
        try validateResolve(device: XCTUnwrap(MetalGraphicsDevice()))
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
            requiredExtensions: extensions, enableValidation: true,
            enableDebugUtils: true))
        return try XCTUnwrap(VulkanGraphicsDevice(
            instance: instance, physicalDevice: XCTUnwrap(instance.physicalDevices.first),
            requiredExtensions: [], optionalExtensions: []))
    }

    func testVulkanIndependentDepthStencilLoads() throws {
        try validateLoads(device: makeVulkanDevice())
    }

    func testVulkanDepthStencilResolvePreservesBothAspects() throws {
        try validateResolve(device: makeVulkanDevice())
    }
#endif

    private func makeTexture(device: GraphicsDevice, format: PixelFormat,
                             samples: Int = 1) throws -> Texture {
        try XCTUnwrap(device.makeTexture(descriptor: .init(
            textureType: .type2D, pixelFormat: format, width: 8, height: 8,
            sampleCount: samples, usage: [.renderTarget, .copySource])))
    }

    private func validateLoads(device: GraphicsDevice) throws {
        // Seed and replacement values lie on opposite sides of the fragment's
        // depth. Either an unwanted clear or an unwanted load rejects the draw.
        typealias Action = RenderPassAttachmentLoadAction
        let cases: [(String, Action, Action?, Action?, Bool?, UInt32?)] = [
            ("depth-load", .clear, .load, .clear, true, 9),
            ("stencil-load", .clear, .clear, .load, false, 7),
            ("both-load", .clear, .load, .load, true, 7),
            ("both-clear", .load, .clear, .clear, false, 9),
            ("depth-override", .load, .clear, nil, false, 7),
            ("stencil-override", .load, nil, .clear, true, 9),
            ("shared-clear", .clear, nil, nil, false, 9),
            ("shared-load", .load, nil, nil, true, 7),
            ("depth-clear-stencil-discard", .load, .clear, .dontCare, false, nil),
            ("stencil-clear-depth-discard", .load, .dontCare, .clear, nil, 9),
            ("depth-load-stencil-discard", .clear, .load, .dontCare, true, nil),
            ("stencil-load-depth-discard", .clear, .dontCare, .load, nil, 7)
        ]
        let queue = try XCTUnwrap(device.makeCommandQueue(flags: .render))
        for format: PixelFormat in [.depth32Float_stencil8, .depth32Float, .stencil8] {
            for samples in [1, 4] {
                let pipeline = try makePipeline(device: device, format: format, samples: samples)
                for (name, shared, depth, stencil, retainsDepth, stencilReference) in cases {
                    let command = try XCTUnwrap(queue.makeCommandBuffer())
                    let attachment = try makeTexture(device: device, format: format, samples: samples)
                    let seed = try XCTUnwrap(command.makeRenderCommandEncoder(descriptor: .init(
                        depthStencilAttachment: .init(
                            renderTarget: attachment, loadAction: .clear, storeAction: .store,
                            clearDepth: 0.25, clearStencil: 7))))
                    seed.endEncoding()
                    let pixels = try drawAndRead(
                        device: device, command: command, pipeline: pipeline,
                        attachment: .init(
                            renderTarget: attachment, loadAction: shared,
                            depthLoadAction: depth, stencilLoadAction: stencil,
                            storeAction: .dontCare, clearDepth: 0.75, clearStencil: 9),
                        depthCompare: retainsDepth.map { $0 ? .greater : .less } ?? .always,
                        stencilReference: stencilReference)
                    try verify(pixels, name: "\(format)-\(samples)-\(name)")
                }

                // Only present aspects constrain transient loads. A missing
                // aspect's override must neither load storage nor reject a pass.
                let transient = try XCTUnwrap(device.makeTransientRenderTarget(
                    type: .type2D, pixelFormat: format, width: 8, height: 8,
                    depth: 1, sampleCount: samples))
                let pixels = try drawAndRead(
                    device: device, command: XCTUnwrap(queue.makeCommandBuffer()),
                    pipeline: pipeline,
                    attachment: .init(
                        renderTarget: transient, loadAction: .load,
                        depthLoadAction: format.isDepthFormat ? .clear : .load,
                        stencilLoadAction: format.isStencilFormat ? .clear : .load,
                        clearDepth: 0.75, clearStencil: 9),
                    depthCompare: .less, stencilReference: 9)
                try verify(pixels, name: "\(format)-\(samples)-transient")
            }
        }
    }

    private func validateResolve(device: GraphicsDevice) throws {
        let queue = try XCTUnwrap(device.makeCommandQueue(flags: .render))
        for format: PixelFormat in [.depth32Float_stencil8, .depth32Float, .stencil8] {
            let command = try XCTUnwrap(queue.makeCommandBuffer())
            let destination = try makeTexture(device: device, format: format)
            let source = try makeTexture(device: device, format: format, samples: 4)
            // Initialize the destination independently. An omitted resolve must
            // deterministically retain values which reject the later draw.
            let seed = try XCTUnwrap(command.makeRenderCommandEncoder(descriptor: .init(
                depthStencilAttachment: .init(
                    renderTarget: destination, loadAction: .clear, storeAction: .store,
                    clearDepth: 0.9, clearStencil: 3))))
            seed.endEncoding()
            let resolve = try XCTUnwrap(command.makeRenderCommandEncoder(descriptor: .init(
                depthStencilAttachment: .init(
                    renderTarget: source, loadAction: .clear, storeAction: .dontCare,
                    resolveTarget: destination, clearDepth: 0.25, clearStencil: 7))))
            resolve.endEncoding()
            let pixels = try drawAndRead(
                device: device, command: command,
                pipeline: makePipeline(device: device, format: format, samples: 1),
                attachment: .init(renderTarget: destination, loadAction: .load),
                depthCompare: .greater, stencilReference: 7)
            try verify(pixels, name: "\(format)-resolve")
        }
    }

    private func makePipeline(device: GraphicsDevice, format: PixelFormat,
                              samples: Int) throws -> RenderPipelineState {
        let vertex = try XCTUnwrap(device.makeShaderModule(
            from: DepthStencilLoadShaderFixtures.shader("load_vertex")))
        let fragment = try XCTUnwrap(device.makeShaderModule(
            from: DepthStencilLoadShaderFixtures.shader("load_fragment")))
        var reflection = PipelineReflection()
        return try XCTUnwrap(device.makeRenderPipelineState(descriptor: .init(
            vertexFunction: vertex.makeFunction(name: "load_vertex", stage: .vertex),
            fragmentFunction: fragment.makeFunction(name: "load_fragment", stage: .fragment),
            colorAttachments: [.init(index: 0, pixelFormat: .rgba8Unorm, blendState: .opaque)],
            depthStencilAttachmentPixelFormat: format,
            primitiveTopology: .triangle, rasterSampleCount: samples), reflection: &reflection))
    }

    private func drawAndRead(device: GraphicsDevice, command: CommandBuffer,
                             pipeline: RenderPipelineState,
                             attachment: RenderPassDepthStencilAttachmentDescriptor,
                             depthCompare: CompareFunction,
                             stencilReference: UInt32?) throws -> [UInt8] {
        let target = try XCTUnwrap(attachment.renderTarget)
        let output = try makeTexture(device: device, format: .rgba8Unorm)
        let color = target.sampleCount == 1 ? output : try makeTexture(
            device: device, format: .rgba8Unorm, samples: target.sampleCount)
        let encoder = try XCTUnwrap(command.makeRenderCommandEncoder(descriptor: .init(
            colorAttachments: [.init(
                renderTarget: color, loadAction: .clear, storeAction: .store,
                resolveTarget: target.sampleCount == 1 ? nil : output)],
            depthStencilAttachment: attachment)))
        let stencil = StencilDescriptor(
            stencilCompareFunction: target.pixelFormat.isStencilFormat && stencilReference != nil
                ? .equal : .always)
        let state = try XCTUnwrap(device.makeDepthStencilState(descriptor: .init(
            depthCompareFunction: target.pixelFormat.isDepthFormat ? depthCompare : .always,
            frontFaceStencil: stencil, backFaceStencil: stencil)))
        encoder.setRenderPipelineState(pipeline)
        encoder.setDepthStencilState(state)
        encoder.setStencilReferenceValue(stencilReference ?? 0)
        encoder.setCullMode(.none)
        encoder.draw(vertexStart: 0, vertexCount: 3, instanceCount: 1, baseInstance: 0)
        encoder.endEncoding()
        let buffer = try XCTUnwrap(device.makeBuffer(
            length: 256 * 8, storageMode: .shared, cpuCacheMode: .defaultCache))
        let memory = try XCTUnwrap(buffer.contents()).assumingMemoryBound(to: UInt8.self)
        memory.initialize(repeating: 0, count: buffer.length)
        buffer.flush()
        let copy = try XCTUnwrap(command.makeCopyCommandEncoder())
        copy.copy(from: output, sourceOffset: .init(layer: 0, level: 0, x: 0, y: 0, z: 0),
                  to: buffer, destinationOffset: .init(offset: 0, imageWidth: 64, imageHeight: 8),
                  size: .init(width: 8, height: 8, depth: 1))
        copy.endEncoding()
        let completed = DispatchSemaphore(value: 0)
        command.addCompletedHandler { _ in completed.signal() }
        try command.commit()
        guard completed.wait(timeout: .now() + 30) == .success else {
            throw NSError(domain: "DepthStencilLoadSubmission", code: 1)
        }
        XCTAssertEqual(command.status, .ready)
        return Array(UnsafeBufferPointer(start: memory, count: buffer.length))
    }

    private func verify(_ pixels: [UInt8], name: String) throws {
        var expected = [UInt8](repeating: 0, count: 256 * 8)
        for y in 0..<8 {
            for x in 0..<8 {
                expected.replaceSubrange(y * 256 + x * 4 ..< y * 256 + x * 4 + 4,
                                         with: [51, 102, 153, 255])
            }
        }
        XCTAssertEqual(pixels, expected, name)
        if let path = ProcessInfo.processInfo.environment["VVD_DEPTH_STENCIL_CAPTURE_DIRECTORY"] {
            let directory = URL(fileURLWithPath: path, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data(pixels).write(to: directory.appendingPathComponent(name + ".rgba"))
        }
    }
}
