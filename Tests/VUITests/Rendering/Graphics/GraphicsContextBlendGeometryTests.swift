import Synchronization
import Foundation
import XCTest
import VVD
@testable import VUI

final class GraphicsContextBlendGeometryTests: XCTestCase {
    private final class CaptureEncoder: RenderCommandEncoder {
        var isCompleted = false
        var commandBuffer: CommandBuffer { fatalError("Only vertex uploads are captured") }
        private var buffer: GPUBuffer?
        private var offset = 0
        var vertices: [_Vertex] = []
        var drawCount = 0
        var resourceCount = 0
        var pipelineCount = 0
        var pipelineState: RenderPipelineState?
        var uploadCount = 0

        func endEncoding() { isCompleted = true }
        func waitEvent(_ event: GPUEvent) {}
        func signalEvent(_ event: GPUEvent) {}
        func waitSemaphoreValue(_ semaphore: GPUSemaphore, value: UInt64) {}
        func signalSemaphoreValue(_ semaphore: GPUSemaphore, value: UInt64) {}
        func setResource(_ resource: ShaderBindingSet, index: Int) { resourceCount += 1 }
        func setViewport(_ viewport: Viewport) {}
        func setScissorRect(_ rect: ScissorRect) {}
        func setRenderPipelineState(_ state: RenderPipelineState) {
            pipelineCount += 1
            pipelineState = state
        }
        func setVertexBuffer(_ buffer: GPUBuffer, offset: Int, index: Int) {
            uploadCount += 1
            XCTAssertEqual(index, 0)
            self.buffer = buffer
            self.offset = offset
        }
        func setVertexBuffers(_ buffers: [GPUBuffer], offsets: [Int], index: Int) {}
        func setDepthStencilState(_ state: DepthStencilState?) {}
        func setDepthClipMode(_ mode: DepthClipMode) {}
        func setCullMode(_ mode: CullMode) {}
        func setFrontFacing(_ winding: Winding) {}
        func setBlendColor(red: Float, green: Float, blue: Float, alpha: Float) {}
        func setStencilReferenceValue(_ value: UInt32) {}
        func setStencilReferenceValues(front: UInt32, back: UInt32) {}
        func setDepthBias(_ depthBias: Float, slopeScale: Float, clamp: Float) {}
        func pushConstant<D: DataProtocol>(stages: ShaderStageFlags, offset: Int, data: D) {}
        func memoryBarrier(after: RenderStages, before: RenderStages) {}
        func draw(vertexStart: Int, vertexCount: Int, instanceCount: Int, baseInstance: Int) {
            drawCount += 1
            XCTAssertEqual(vertexCount, 6)
            guard let buffer, let contents = buffer.contents() else {
                XCTFail("Missing uploaded vertices")
                return
            }
            XCTAssertEqual(vertexStart, 0)
            XCTAssertEqual(instanceCount, 1)
            XCTAssertEqual(baseInstance, 0)
            XCTAssertLessThanOrEqual(offset + vertexCount * MemoryLayout<_Vertex>.stride,
                                     buffer.length)
            vertices = Array(UnsafeBufferPointer(
                start: contents.advanced(by: offset).assumingMemoryBound(to: _Vertex.self),
                count: vertexCount
            ))
        }
        func drawIndexed(indexCount: Int, indexType: IndexType, indexBuffer: GPUBuffer,
                         indexBufferOffset: Int, instanceCount: Int, baseVertex: Int,
                         baseInstance: Int) {
            XCTFail("Texture quads must use the non-indexed vertex draw")
        }
    }

    private func makeDeviceContext() throws -> GraphicsDeviceContext {
        guard let context = makeGraphicsDeviceContext() else {
            throw XCTSkip("Graphics device unavailable")
        }
        return context
    }

    private func makeContext(_ deviceContext: GraphicsDeviceContext) throws -> GraphicsContext {
        let queue = try XCTUnwrap(deviceContext.renderQueue())
        let commands = try XCTUnwrap(queue.makeCommandBuffer())
        return try XCTUnwrap(GraphicsContext(
            sceneResources: SceneResources(), environment: EnvironmentValues(),
            viewport: CGRect(x: 0, y: 0, width: 32, height: 32),
            contentOffset: .zero, contentScaleFactor: 1,
            resolution: CGSize(width: 32, height: 32), commandBuffer: commands))
    }


    private final class DimensionTexture: Texture, @unchecked Sendable {
        let allocatedSize = 0
        let base: Texture
        let size: (Int, Int, Int)
        private(set) var reads = [0, 0, 0]
        init(base: Texture, size: (Int, Int, Int)) { self.base = base; self.size = size }
        var width: Int { reads[0] += 1; return size.0 }
        var height: Int { reads[1] += 1; return size.1 }
        var depth: Int { reads[2] += 1; return size.2 }
        var device: GraphicsDevice { base.device }
        var mipmapCount: Int { base.mipmapCount }
        var arrayLength: Int { base.arrayLength }
        var sampleCount: Int { base.sampleCount }
        var type: TextureType { base.type }
        var pixelFormat: PixelFormat { base.pixelFormat }
        var isTransient: Bool { base.isTransient }
        func makeTextureView(pixelFormat: PixelFormat) -> Texture? { nil }
    }

    private func capture(
        context: GraphicsContext, source: Texture, backdrop: Texture,
        textureFrame: CGRect, blendMode: GraphicsContext.BlendMode,
        color: BackendColor, reference: Bool
    ) -> [UInt32] {
        let encoder = CaptureEncoder()
        let pass = RenderCommandPass(
            encoder: encoder, descriptor: RenderPassDescriptor(colorAttachments: [
                .init(renderTarget: context.sourceTexture)
            ]), viewport: context.viewport, sampleCount: 1)
        let result = reference
            ? context.referenceBlendTexturesCommand(
                renderPass: pass, source: source, backdrop: backdrop,
                textureFrame: textureFrame, blendMode: blendMode, color: color)
            : context.drawingBackend.encodeBlendTexturesCommand(
                renderPass: pass, source: source, backdrop: backdrop,
                textureFrame: textureFrame, blendMode: blendMode, color: color)
        pass.end()
        XCTAssertTrue(result)
        XCTAssertEqual(encoder.drawCount, 1)
        XCTAssertEqual(encoder.vertices.count, 6)
        XCTAssertEqual(MemoryLayout<_Vertex>.stride, 8 * MemoryLayout<Float>.stride)
        return encoder.vertices.withUnsafeBytes { Array($0.bindMemory(to: UInt32.self)) }
    }

    private func makeTexturePair(
        _ device: GraphicsDevice, width: Int, height: Int
    ) throws -> [Texture] {
        try (0..<2).map { _ in
            try XCTUnwrap(device.makeTexture(descriptor: .init(
                textureType: .type2D, pixelFormat: .rgba8Unorm,
                width: width, height: height, usage: .sampled)))
        }
    }

    func testBlendQuadPreservesVertexBitsAcrossDimensionsFramesAndModes() throws {
        let device = try makeDeviceContext()
        let context = try makeContext(device)
        let pairs = try [(7, 13), (32, 16), (17, 31)].map {
            try makeTexturePair(device.device, width: $0.0, height: $0.1)
        }
        let frames: [CGRect] = [
            .init(x: 0, y: 0, width: 7, height: 13),
            .init(x: -2.5, y: 4.25, width: 11.75, height: 18.125),
            .init(x: 7, y: 13, width: -7, height: -13),
            .zero, .null, .infinite
        ]
        let colors: [BackendColor] = [
            .white, .init(0.25, 0.5, 0.75, 0.375),
            .init(Double(1).nextDown, Double(1).nextUp, 1, 1),
            .init(-0.0, 1.5, -2.5, 0.125), .init(.nan, -.infinity, .infinity, -0.0)
        ]
        for pair in pairs {
            for frame in frames {
                for color in colors {
                    for rawValue in Int32(0)...28 {
                        let expected = capture(
                            context: context, source: pair[0], backdrop: pair[1],
                            textureFrame: frame, blendMode: .init(rawValue: rawValue),
                            color: color, reference: true)
                        let actual = capture(
                            context: context, source: pair[0], backdrop: pair[1],
                            textureFrame: frame, blendMode: .init(rawValue: rawValue),
                            color: color, reference: false)
                        XCTAssertEqual(actual, expected)
                    }
                }
            }
        }
    }

    func testBlendQuadPreservesUVBitsAcrossFloatingPointBoundaries() throws {
        let device = try makeDeviceContext()
        let context = try makeContext(device)
        let pairs = try [(1, 1), (7, 13), (17, 31)].map {
            try makeTexturePair(device.device, width: $0.0, height: $0.1)
        }
        let bits: [UInt64] = [
            0, 1, 0x000F_FFFF_FFFF_FFFF, 0x0010_0000_0000_0000,
            Double(Float.leastNonzeroMagnitude).nextDown.bitPattern,
            Double(Float.leastNonzeroMagnitude).bitPattern,
            Double(Float.leastNonzeroMagnitude).nextUp.bitPattern,
            Double(Float.leastNormalMagnitude).nextDown.bitPattern,
            Double(Float.leastNormalMagnitude).bitPattern,
            Double(Float.leastNormalMagnitude).nextUp.bitPattern,
            Double(1).nextDown.bitPattern, Double(1).bitPattern,
            Double(1).nextUp.bitPattern,
            Double(Float(1).nextDown).bitPattern, Double(Float(1).nextUp).bitPattern,
            Double(Float.greatestFiniteMagnitude).nextDown.bitPattern,
            Double(Float.greatestFiniteMagnitude).bitPattern,
            Double(Float.greatestFiniteMagnitude).nextUp.bitPattern,
            Double.greatestFiniteMagnitude.bitPattern, Double.infinity.bitPattern,
            0x7FF0_0000_0000_0001, 0x7FF0_0000_1000_0000, 0x7FF4_0000_0000_0000,
            0x7FF8_0000_0000_0001, 0x7FFF_FFFF_FFFF_FFFF
        ]
        // Nonfinite frames exercise CPU upload bits only; no GPU draw is submitted.
        // The independent reference keeps the original vector conversion route.
        for pair in pairs {
            for magnitude in bits {
                for sign in [UInt64(0), UInt64(1) << 63] {
                    let value = Double(bitPattern: magnitude | sign)
                    let opposite = Double(bitPattern: magnitude | (sign ^ (UInt64(1) << 63)))
                    for extent in [0.375, -0.375] {
                        let frame = CGRect(x: value, y: opposite, width: extent, height: -extent)
                        let expected = capture(
                            context: context, source: pair[0], backdrop: pair[1],
                            textureFrame: frame, blendMode: .normal, color: .white,
                            reference: true)
                        let actual = capture(
                            context: context, source: pair[0], backdrop: pair[1],
                            textureFrame: frame, blendMode: .normal, color: .white,
                            reference: false)
                        XCTAssertEqual(actual, expected, "Frame bits: \(String(magnitude | sign, radix: 16))")
                    }
                }
            }
        }
    }

    func testBlendQuadReadsCurrentDimensionsAcrossCopiesAndLayers() throws {
        let device = try makeDeviceContext()
        let root = try makeContext(device)
        let pairA = try makeTexturePair(device.device, width: 8, height: 16)
        let pairB = try makeTexturePair(device.device, width: 17, height: 7)
        var copy = root
        copy.transform = .init(a: -1, b: 0.25, c: 0.5, d: 1, tx: 15, ty: -7)
        let layer = try XCTUnwrap(root.makeLayerContext(CGSize(width: 24, height: 18)))
        var results: [[UInt32]] = []
        for (index, context) in [root, copy, layer, copy, root].enumerated() {
            let pair = index % 2 == 0 ? pairA : pairB
            let frame = CGRect(x: 1, y: 2, width: 7, height: 5)
            let expected = capture(
                context: context, source: pair[0], backdrop: pair[1],
                textureFrame: frame, blendMode: .multiply, color: .white, reference: true)
            let actual = capture(
                context: context, source: pair[0], backdrop: pair[1],
                textureFrame: frame, blendMode: .multiply, color: .white, reference: false)
            XCTAssertEqual(actual, expected)
            results.append(actual)
        }
        // Composition uses fixed clip-space positions, independent of context transforms.
        XCTAssertEqual(results[0], results[2])
        XCTAssertEqual(results[0], results[4])
        XCTAssertEqual(results[1], results[3])
        XCTAssertNotEqual(results[0], results[1])
    }

    func testBlendRejectsEveryDimensionMismatchBeforeRecording() throws {
        let device = try makeDeviceContext()
        let context = try makeContext(device)
        for size in [(4, 7, 1), (3, 8, 1), (3, 7, 2)] {
            for reference in [true, false] {
                let source = DimensionTexture(base: context.sourceTexture, size: (3, 7, 1))
                let backdrop = DimensionTexture(base: context.sourceTexture, size: size)
                let encoder = CaptureEncoder()
                let pass = RenderCommandPass(
                    encoder: encoder, descriptor: RenderPassDescriptor(colorAttachments: [
                        .init(renderTarget: context.sourceTexture)
                    ]), viewport: context.viewport, sampleCount: 1)
                let result = reference
                    ? context.referenceBlendTexturesCommand(
                        renderPass: pass, source: source, backdrop: backdrop,
                        textureFrame: .zero, blendMode: .normal, color: .white)
                    : context.drawingBackend.encodeBlendTexturesCommand(
                        renderPass: pass, source: source, backdrop: backdrop,
                        textureFrame: .zero, blendMode: .normal, color: .white)
                pass.end()
                XCTAssertFalse(result)
                XCTAssertEqual(source.reads, [1, 1, 1])
                XCTAssertEqual(backdrop.reads, [1, 1, 1])
                XCTAssertEqual(encoder.drawCount, 0)
                XCTAssertEqual(encoder.uploadCount, 0)
                XCTAssertEqual(encoder.pipelineCount, 0)
                XCTAssertEqual(encoder.resourceCount, 0)
            }
        }
    }

    func testNormalBlendKeepsModulationAndSelectsExtendedInputPipeline() throws {
        let device = try makeDeviceContext()
        let context = try makeContext(device)
        func texture(_ format: PixelFormat) throws -> Texture {
            try XCTUnwrap(device.device.makeTexture(descriptor: .init(
                textureType: .type2D, pixelFormat: format, width: 32, height: 32,
                usage: [.sampled, .renderTarget])))
        }
        let rgba8 = try texture(.rgba8Unorm)
        let tints: [BackendColor] = [
            .clear, .init(white: 0.375, opacity: 0.375),
            .init(Double(Float(1).nextDown), 1, 1, 1),
            .init(1, Double(Float(1).nextDown), 1, 1),
            .init(1, 1, Double(Float(1).nextDown), 1),
            .init(1, 1, 1, Double(Float(1).nextDown)),
            .init(Double(Float(1).nextUp), 1, 1, 1),
            .init(1, Double(Float(1).nextUp), 1, 1),
            .init(1, 1, Double(Float(1).nextUp), 1),
            .init(1, 1, 1, Double(Float(1).nextUp)),
            .init(.nan, 1, 1, 1), .init(1, 1, 1, .infinity)
        ]
        var controls: [(Texture, Texture, Texture, BackendColor, _Shader)] = tints.map {
            (rgba8, rgba8, rgba8, $0, .blendNormal)
        }
        for format: PixelFormat in [.rgba8Unorm_srgb, .bgra8Unorm] {
            let other = try texture(format)
            controls += [(other, rgba8, rgba8, .white, .blendNormal),
                         (rgba8, other, rgba8, .white, .blendNormal),
                         (rgba8, rgba8, other, .white, .blendNormal)]
        }
        let extended = try texture(.rgba16Float)
        // Extended inputs must retain signed and hidden RGB. A float output
        // alone does not change the semantics of two normalized inputs.
        controls += [(extended, rgba8, rgba8, .white, .blendNormalExtended),
                     (rgba8, extended, rgba8, .white, .blendNormalExtended),
                     (rgba8, rgba8, extended, .white, .blendNormal)]
        for (source, backdrop, target, tint, shader) in controls {
            let encoder = CaptureEncoder()
            let pass = RenderCommandPass(encoder: encoder,
                descriptor: RenderPassDescriptor(colorAttachments: [.init(renderTarget: target)]),
                viewport: context.viewport, sampleCount: 1)
            XCTAssertTrue(context.drawingBackend.encodeBlendTexturesCommand(renderPass: pass,
                source: source, backdrop: backdrop, textureFrame: context.viewport,
                blendMode: .normal, color: tint))
            pass.end()
            let expected = try XCTUnwrap(context.deviceResources.renderState(shader: shader,
                colorFormat: target.pixelFormat, depthFormat: .invalid,
                blendState: .opaque, sampleCount: 1))
            XCTAssertTrue((try XCTUnwrap(encoder.pipelineState) as AnyObject) === (expected as AnyObject))
            XCTAssertEqual(encoder.drawCount, 1)
            XCTAssertEqual(encoder.resourceCount, 1)
        }
    }

    func testUnitRGBA8NormalBlendSelectsTransparentTexelPipeline() throws {
        let device = try makeDeviceContext()
        let context = try makeContext(device)
        let textures = try makeTexturePair(device.device, width: 32, height: 32)
        // Pipeline admission uses the uploaded Float values, including values
        // that round to one from either side of the Double representation.
        let tints: [BackendColor] = [
            .white,
            .init(Double(1).nextDown, 1, 1, 1),
            .init(1, Double(1).nextDown, 1, 1),
            .init(1, 1, Double(1).nextDown, 1),
            .init(1, 1, 1, Double(1).nextDown),
            .init(Double(1).nextUp, 1, 1, 1),
            .init(1, Double(1).nextUp, 1, 1),
            .init(1, 1, Double(1).nextUp, 1),
            .init(1, 1, 1, Double(1).nextUp)
        ]
        for samples in [1, 4] {
            for tint in tints {
                let encoder = CaptureEncoder()
                let pass = RenderCommandPass(encoder: encoder,
                    descriptor: RenderPassDescriptor(colorAttachments: [.init(renderTarget: context.sourceTexture)]),
                    viewport: context.viewport, sampleCount: samples)
                XCTAssertTrue(context.drawingBackend.encodeBlendTexturesCommand(renderPass: pass,
                    source: textures[0], backdrop: textures[1], textureFrame: context.viewport,
                    blendMode: .normal, color: tint))
                pass.end()
                let specialized = try XCTUnwrap(context.deviceResources.renderState(shader: .blendNormalZeroAlpha,
                    colorFormat: .rgba8Unorm, depthFormat: .invalid,
                    blendState: .opaque, sampleCount: samples))
                XCTAssertTrue((try XCTUnwrap(encoder.pipelineState) as AnyObject) === (specialized as AnyObject))
                XCTAssertEqual(encoder.drawCount, 1)
                XCTAssertEqual(encoder.resourceCount, 1)
                for vertex in encoder.vertices {
                    XCTAssertEqual(vertex.color.0.bitPattern, Float(1).bitPattern)
                    XCTAssertEqual(vertex.color.1.bitPattern, Float(1).bitPattern)
                    XCTAssertEqual(vertex.color.2.bitPattern, Float(1).bitPattern)
                    XCTAssertEqual(vertex.color.3.bitPattern, Float(1).bitPattern)
                }
            }
        }
    }

    private func waitForCompletion(_ commands: CommandBuffer) throws {
        let condition = NSCondition()
        let completed = Mutex(false)
        commands.addCompletedHandler { _ in
            condition.lock()
            completed.withLock { $0 = true }
            condition.broadcast()
            condition.unlock()
        }
        condition.lock()
        defer { condition.unlock() }
        XCTAssertNoThrow(try commands.commit())
        let timeout = Date(timeIntervalSinceNow: 5)
        while !completed.withLock({ $0 }) {
            if !condition.wait(until: timeout) {
                XCTFail("GPU command buffer timed out")
                break
            }
        }
    }


    private func makePatternTextures(_ deviceContext: GraphicsDeviceContext) throws -> [Texture] {
        let device = deviceContext.device
        let queue = try XCTUnwrap(deviceContext.renderQueue())
        let commands = try XCTUnwrap(queue.makeCommandBuffer())
        let encoder = try XCTUnwrap(commands.makeCopyCommandEncoder())
        let palette: [[UInt8]] = [
            [192, 0, 0, 192], [0, 128, 0, 128],
            [0, 0, 255, 255], [64, 64, 0, 64]
        ]
        var textures: [Texture] = []
        for (index, size) in [(4, 4), (4, 4), (7, 5), (7, 5)].enumerated() {
            let texture = try XCTUnwrap(device.makeTexture(descriptor: .init(
                textureType: .type2D, pixelFormat: .rgba8Unorm,
                width: size.0, height: size.1, usage: [.sampled, .copyDestination])))
            let bytes = (0..<(size.0 * size.1)).flatMap { pixel in
                palette[(pixel + pixel / size.0 + index) % 4]
            }
            let buffer = try XCTUnwrap(device.makeBuffer(
                length: bytes.count, storageMode: .shared, cpuCacheMode: .writeCombined))
            let pointer = try XCTUnwrap(buffer.contents())
            bytes.withUnsafeBytes { pointer.copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
            buffer.flush()
            encoder.copy(
                from: buffer,
                sourceOffset: BufferImageOrigin(offset: 0, imageWidth: size.0, imageHeight: size.1),
                to: texture, destinationOffset: TextureOrigin(layer: 0, level: 0, x: 0, y: 0, z: 0),
                size: TextureSize(width: size.0, height: size.1, depth: 1))
            textures.append(texture)
        }
        encoder.endEncoding()
        try waitForCompletion(commands)
        return textures
    }

    private func renderBlendSequence(
        deviceContext: GraphicsDeviceContext, textures: [Texture],
        blendMode: GraphicsContext.BlendMode, varied: Bool,
        msaa: Bool, reference: Bool
    ) throws -> [UInt8] {
        let context = try makeContext(deviceContext)
        let pass = try XCTUnwrap(context.beginRenderPass(
            viewport: context.viewport, renderTarget: context.sourceTexture,
            loadAction: .clear, clearColor: .clear, useStencil: false, useMSAA: msaa))
        for index in 0..<4 {
            let pair = (index & 1) * 2
            let source = textures[pair + (varied ? 1 : 0)]
            let backdrop = textures[pair + (varied ? 0 : 1)]
            let frame = index < 2
                ? CGRect(x: 0.25, y: 0.5,
                         width: CGFloat(source.width) - 0.5, height: CGFloat(source.height) - 1)
                : CGRect(x: CGFloat(source.width) + 1, y: -1.5,
                         width: -CGFloat(source.width) - 2, height: CGFloat(source.height) + 3)
            let tint = varied ? BackendColor(white: 0.375, opacity: 0.375) : .white
            pass.encoder.setScissorRect(ScissorRect(x: index * 8, y: 0, width: 8, height: 32))
            let result = reference
                ? context.referenceBlendTexturesCommand(
                    renderPass: pass, source: source, backdrop: backdrop,
                    textureFrame: frame, blendMode: blendMode, color: tint)
                : context.drawingBackend.encodeBlendTexturesCommand(
                    renderPass: pass, source: source, backdrop: backdrop,
                    textureFrame: frame, blendMode: blendMode, color: tint)
            XCTAssertTrue(result)
        }
        pass.end()
        // Later mutations must not change the resources of already recorded draws.
        context.bindingSet2.setTexture(textures[0], binding: 0)
        context.bindingSet2.setTexture(textures[0], binding: 1)
        try waitForCompletion(context.commandBuffer)
        let staging = try XCTUnwrap(deviceContext.makeCPUAccessible(texture: context.sourceTexture))
        let pointer = try XCTUnwrap(staging.contents())
        return Array(UnsafeRawBufferPointer(start: pointer, count: 32 * 32 * 4))
    }

    func testBlendPreservesModesSamplingOpacityAndMSAAOnGPU() throws {
        let device = try makeDeviceContext()
        let textures = try makePatternTextures(device)
        for msaa in [false, true] {
            var normalOutputs: [[UInt8]] = []
            for rawValue in Int32(0)...28 {
                var outputs: [[UInt8]] = []
                for varied in [false, true] {
                    let expected = try renderBlendSequence(
                        deviceContext: device, textures: textures, blendMode: .init(rawValue: rawValue),
                        varied: varied, msaa: msaa, reference: true)
                    let actual = try renderBlendSequence(
                        deviceContext: device, textures: textures, blendMode: .init(rawValue: rawValue),
                        varied: varied, msaa: msaa, reference: false)
                    XCTAssertEqual(actual, expected)
                    if rawValue == 0 || rawValue == 17 || rawValue == 28 {
                        let colors = Set(stride(from: 0, to: actual.count, by: 4).map {
                            Array(actual[$0..<($0 + 4)])
                        })
                        XCTAssertGreaterThan(colors.count, 4)
                        XCTAssertTrue(colors.contains { $0[3] > 0 })
                    }
                    outputs.append(actual)
                }
                if rawValue == 0 { normalOutputs = outputs }
                if rawValue == 28 { XCTAssertEqual(outputs, normalOutputs) }
                if rawValue == 0 || rawValue == 17 {
                    XCTAssertNotEqual(outputs[0], outputs[1])
                }
            }
        }
    }
}

// The original encoder explicitly selects the original shaders, independently
// of any bounded production shader selection.
extension GraphicsContext {
    func referenceBlendTexturesCommand(renderPass: RenderCommandPass,
                                    source: Texture,
                                    backdrop: Texture,
                                    textureFrame: CGRect,
                                    blendMode: BlendMode,
                                    color: BackendColor) -> Bool {
        if source.dimensions != backdrop.dimensions {
            Log.error("GraphicsContext.encodeBlendTexturesCommand failed.")
            return false
        }

        let shader: _Shader
        switch blendMode {
        case .normal:           shader = .blendNormal
        case .multiply:         shader = .blendMultiply
        case .screen:           shader = .blendScreen
        case .overlay:          shader = .blendOverlay
        case .darken:           shader = .blendDarken
        case .lighten:          shader = .blendLighten
        case .colorDodge:       shader = .blendColorDodge
        case .colorBurn:        shader = .blendColorBurn
        case .softLight:        shader = .blendSoftLight
        case .hardLight:        shader = .blendHardLight
        case .difference:       shader = .blendDifference
        case .exclusion:        shader = .blendExclusion
        case .hue:              shader = .blendHue
        case .saturation:       shader = .blendSaturation
        case .color:            shader = .blendColor
        case .luminosity:       shader = .blendLuminosity
        case .clear:            shader = .blendClear
        case .copy:             shader = .blendCopy
        case .sourceIn:         shader = .blendSourceIn
        case .sourceOut:        shader = .blendSourceOut
        case .sourceAtop:       shader = .blendSourceAtop
        case .destinationOver:  shader = .blendDestinationOver
        case .destinationIn:    shader = .blendDestinationIn
        case .destinationOut:   shader = .blendDestinationOut
        case .destinationAtop:  shader = .blendDestinationAtop
        case .xor:              shader = .blendXor
        case .plusDarker:       shader = .blendPlusDarker
        case .plusLighter:      shader = .blendPlusLighter
        default:                shader = .blendNormal
        }

        let color = color.float4
        let makeVertex = { (x: Scalar, y: Scalar, u: Scalar, v: Scalar) in
            _Vertex(position: Vector2(x, y).float2,
                    texcoord: Vector2(u, v).float2,
                    color: color)
        }

        let invW = 1.0 / CGFloat(source.width)
        let invH = 1.0 / CGFloat(source.height)
        let u1 = textureFrame.minX * invW
        let u2 = textureFrame.maxX * invW
        let v1 = textureFrame.minY * invH
        let v2 = textureFrame.maxY * invH
        let vertices = [
            makeVertex(-1, -1, u1, v2),
            makeVertex(-1,  1, u1, v1),
            makeVertex( 1, -1, u2, v2),
            makeVertex( 1, -1, u2, v2),
            makeVertex(-1,  1, u1, v1),
            makeVertex( 1,  1, u2, v1)
        ]

        guard let renderState = deviceResources.renderState(
            shader: shader,
            colorFormat: renderPass.colorFormat,
            depthFormat: renderPass.depthFormat,
            blendState: .opaque,
            sampleCount: renderPass.sampleCount) else {
            Log.err("GraphicsContext error: deviceResources.renderState failed.")
            return false
        }
        guard let depthState = deviceResources.depthStencilState(.ignore) else {
            Log.err("GraphicsContext error: deviceResources.depthStencilState failed.")
            return false
        }
        guard let vertexBuffer = self.makeBuffer(vertices) else {
            Log.err("GraphicsContext error: _makeBuffer failed.")
            return false
        }

        let encoder = renderPass.encoder
        encoder.setRenderPipelineState(renderState)
        encoder.setDepthStencilState(depthState)
        self.bindingSet2.setTexture(source, binding: 0)
        self.bindingSet2.setTexture(backdrop, binding: 1)
        encoder.setResource(self.bindingSet2, index: 0)
        if blendMode.requiresSourceCoverage {
            self.bindingSet1.setTexture(deviceResources.defaultMaskTexture, binding: 0)
            encoder.setResource(self.bindingSet1, index: 1)
        }

        encoder.setCullMode(.none)
        encoder.setVertexBuffer(
            vertexBuffer.buffer,
            offset: vertexBuffer.offset,
            index: 0
        )

        encoder.draw(vertexStart: 0,
                     vertexCount: vertices.count,
                     instanceCount: 1,
                     baseInstance: 0)
        return true
    }
}
