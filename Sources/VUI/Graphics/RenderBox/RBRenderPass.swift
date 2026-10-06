//
//  File: RBRenderPass.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

final class RBRenderPass {
    enum InitialState: UInt8 {
        case preserve = 1
        case clear = 2
    }
    struct ExtraAttachments: OptionSet {
        let rawValue: UInt8
        static let coverage = Self(rawValue: 1)
        static let layer = Self(rawValue: 2)
    }
    let frame: RBRenderFrame
    // A detached pending pass can outlive all of its drawing contexts.
    // Its frame and encoder state borrow this owner while encoding.
    let device: RBDevice.Device
    let descriptor: RenderCommandPass.Descriptor
    var colorFormat: PixelFormat { descriptor.colorFormat }
    var depthFormat: PixelFormat { descriptor.depthFormat }
    private(set) var isFinished = false
    private let deviceResources: RenderDeviceResources
    private let uploadBufferArena: RenderUploadBufferArena
    let viewport: CGRect
    var bounds: RBBounds
    var depth: Float = 1
    var scale: Float = 0
    var clipDepthState: RBDepthState = .none
    let colorSpace: RBColorSpace
    private(set) var outputAttachment = 0
    var queue: RBRenderQueue?
    var bufferBindings: InlineArray<5, RBRenderQueue.Operation.BufferOperand> = .init { _ in .init() }
    var textureBindings: InlineArray<3, RBRenderQueue.Operation.TextureOperand> = .init { _ in .init(identifier: 0, state: 0) }

    var commandBuffers: [RBRenderQueue.Operation.BufferOperand] {
        var count = 5
        while count > 0 && bufferBindings[count - 1].identifier == 0 { count -= 1 }
        return (0..<count).map { bufferBindings[$0] }
    }

    var commandTextures: [RBRenderQueue.Operation.TextureOperand] {
        var count = 3
        while count > 0 && textureBindings[count - 1].identifier == 0 { count -= 1 }
        return (0..<count).map { textureBindings[$0] }
    }

    init?(frame: RBRenderFrame, commandBuffer: CommandBuffer,
          backdrop: Texture, viewport: CGRect,
          deviceResources: RenderDeviceResources,
          uploadBufferArena: RenderUploadBufferArena,
          initialState: InitialState = .preserve,
          usesDepth: Bool = false, extraAttachments: ExtraAttachments = [],
          colorSpace: RBColorSpace? = nil) {
        let device = commandBuffer.device
        // Shared pipeline layouts keep their attachment slots. Task requests
        // determine which transient inputs need defined initial contents.
        let layerFormat = usesDepth ? (backdrop.pixelFormat == .r16Float ? .rgba16Float : backdrop.pixelFormat) : .rgba8Unorm
        let depthTarget = usesDepth ? device.makeTransientRenderTarget(
            type: .type2D, pixelFormat: .depth32Float_stencil8, width: backdrop.width,
            height: backdrop.height, depth: 1, sampleCount: 1) : nil
        if usesDepth && depthTarget == nil { return nil }
        guard
            let coverage = device.makeTransientRenderTarget(
                type: .type2D, pixelFormat: .rg16Float,
                width: backdrop.width,
                height: backdrop.height,
                depth: 1, sampleCount: 1),
            let layer = device.makeTransientRenderTarget(
                type: .type2D, pixelFormat: layerFormat,
                width: backdrop.width,
                height: backdrop.height,
                depth: 1, sampleCount: 1)
        else { return nil }
        precondition((frame.commandBuffer as AnyObject?) === (commandBuffer as AnyObject))
        self.descriptor = RenderCommandPass.Descriptor(
            .init(colorAttachments: [
                .init(
                    renderTarget: backdrop,
                    loadAction: initialState == .clear ? .clear : .load,
                    storeAction: .store),
                .init(
                    renderTarget: coverage,
                    loadAction: extraAttachments.contains(.coverage) ? .clear : .dontCare,
                    storeAction: .dontCare),
                .init(
                    renderTarget: layer,
                    loadAction: !usesDepth || extraAttachments.contains(.layer) ? .clear : .dontCare,
                    storeAction: .dontCare)
            ], depthStencilAttachment: .init(renderTarget: depthTarget,
                loadAction: usesDepth ? .clear : .dontCare, storeAction: .dontCare,
                clearDepth: 0, clearStencil: 0)))
        self.colorSpace = colorSpace ?? RBRenderParams.defaultColorSpace(for: backdrop.pixelFormat)
        self.frame = frame
        self.device = frame.device
        self.deviceResources = deviceResources
        self.uploadBufferArena = uploadBufferArena
        self.viewport = viewport
        self.bounds = RBBounds(RBRect(viewport))
    }

    // Bounds stay in pass coordinates. Only the backend scissor conversion
    // clips them to the fixed viewport and produces unsigned encoder operands.
    var scissor: SIMD4<UInt32>? {
        let region = CGRect(x: Int(bounds.origin.x), y: Int(bounds.origin.y),
                            width: Int(bounds.size.x), height: Int(bounds.size.y))
            .intersection(viewport)
        guard !region.isEmpty, !region.isNull else { return nil }
        return SIMD4(UInt32(region.minX), UInt32(region.minY), UInt32(region.width), UInt32(region.height))
    }

    // A full attachment needs no scissor operand in a recorded command.
    // Keep the explicit rectangle for the GPU encoder, whose previous state
    // may have been restricted by another command.
    func commandScissor(_ scissor: SIMD4<UInt32>?) -> SIMD4<UInt32>? {
        guard let scissor else { return nil }
        let target = descriptor.value.colorAttachments[0].renderTarget!
        let full = SIMD4<UInt32>(0, 0, UInt32(target.width), UInt32(target.height))
        return scissor == full ? nil : scissor
    }

    func append(
        shader: _Shader, vertices: [_Vertex],
        blend: BlendState, constants: Data? = nil, state: SIMD2<UInt32>,
        bounds: CGRect, scissor: SIMD4<UInt32>?, read: UInt8, write: UInt8,
        indexDraws: [(region: RBBufferRegion, count: Int)]? = nil,
        bindings: ShaderBindingSet? = nil, depthState: RBDepthState = .read,
        textures: [RBRenderQueue.Operation.TextureOperand] = []
    ) -> Bool {
        precondition(!isFinished)
        let depthRole: RBDepthState = depthFormat.isDepthFormat ? depthState : .none
        guard
            let pipelineState = self.deviceResources.renderState(
                shader: shader,
                colorFormat: colorFormat, depthFormat: depthFormat,
                blendState: blend, sampleCount: 1, hasPassAttachments: true, layerFormat: descriptor.layerFormat,
                colorOutput: shader.supportsLayerOutput ? outputAttachment : 0),
            let depthState = self.deviceResources.depthStencilState(depth: depthRole),
            let buffer = depthFormat.isDepthFormat
                ? uploadBufferArena.copy(vertices.map { vertex in
                    _ProjectiveVertex(position: (vertex.position.0, vertex.position.1, depth * 0x1p-32, 1),
                        texcoord: vertex.texcoord, color: vertex.color)
                }) : uploadBufferArena.copy(vertices)
        else { return false }
        if indexDraws == nil {
            // Plane vertices use the canonical TL, TR, BR, BL order.
            precondition(vertices.count == 4)
        }
        let indexDraws = indexDraws ?? device.primitiveIndexDraws(hasInnerMesh: false)
        let fullScissor = ScissorRect(
            x: Int(viewport.minX), y: Int(viewport.minY),
            width: Int(viewport.width),
            height: Int(viewport.height))
        let vertexID = frame.bufferID(buffer.resource)
        let vertexOffset = buffer.offset
        let partitionsDepth = depthRole == .write && read == 0 && write == 2
        for draw in indexDraws where draw.count > 0 {
            precondition(draw.count <= draw.region.size / MemoryLayout<UInt16>.stride)
            if queue == nil { queue = frame.acquireQueue() }
            if queue!.operations.count >= 1024 {
                frame.flushPass(self, final: false)
                queue = frame.acquireQueue()
            }
            let indexID = frame.bufferID(draw.region.resource)
            let indexOffset = draw.region.offset
            let indexCount = draw.count
            queue!.operations.append(
                .init(
                    bounds: bounds, state: state, scissor: commandScissor(scissor),
                    indexBufferID: indexID, bufferIDs: [vertexID],
                    // Opaque color writes enter the scheduler with their
                    // logical masks. Its depth partition adds the depth bits
                    // and moves them into the prefix before regular commands.
                    read: (read & ~1) | (read & 1 == 0 ? 0 : 0x10)
                        | (depthRole == .none || partitionsDepth ? 0 : 0x20),
                    write: (write & ~1) | (write & 1 == 0 ? 0 : 0x10)
                        | (depthRole == .write && !partitionsDepth ? 0x20 : 0),
                    flags: depthRole.rawValue,
                    textures: textures,
                    encode: { state in
                        guard let encoder = state.renderPass?.encoder else {
                            preconditionFailure("A draw command requires its frame's active render encoder.")
                        }
                        encoder.setRenderPipelineState(pipelineState)
                        if let bindings { encoder.setResource(bindings, index: 0) }
                        encoder.setDepthStencilState(depthState)
                        encoder.setCullMode(.none)
                        encoder.setScissorRect(
                            scissor.map {
                                ScissorRect(
                                    x: Int($0.x), y: Int($0.y),
                                    width: Int($0.z), height: Int($0.w))
                            } ?? fullScissor)
                        if let constants {
                            encoder.pushConstant(
                                stages: .fragment, offset: 0, data: constants)
                        }
                        encoder.setVertexBuffer(
                            state.buffer(at: vertexID)!.buffer, offset: vertexOffset, index: 0)
                        let indexBuffer = state.buffer(at: indexID)!
                        encoder.drawIndexed(indexCount: indexCount, indexType: .uint16,
                            indexBuffer: indexBuffer.buffer, indexBufferOffset: indexOffset,
                            instanceCount: 1, baseVertex: 0, baseInstance: 0)
                    }))
        }
        return true
    }

    func imageBindings(_ texture: Texture, interpolation: Image.Interpolation? = nil,
                       pixelCoordinates: Bool = false, nearest: Bool = false) -> ShaderBindingSet? {
        precondition(!pixelCoordinates || interpolation == nil && !nearest)
        precondition(!nearest || interpolation == nil)
        if let interpolation {
            return deviceResources.makeImageBindingSet(texture, interpolation: interpolation)
        }
        guard let bindings = deviceResources.makeBindingSet1() else { return nil }
        bindings.setTexture(texture, binding: 0)
        if pixelCoordinates { bindings.setSamplerState(deviceResources.pixelSampler, binding: 0) }
        if nearest { bindings.setSamplerState(deviceResources.nearestSampler, binding: 0) }
        return bindings
    }

    var usesScalarColor: Bool { colorFormat == .r16Float }

    var colorBlend: BlendState {
        usesScalarColor ? BlendState(sourceRGBBlendFactor: .one,
                                    sourceAlphaBlendFactor: .zero,
                                    destinationRGBBlendFactor: .oneMinusSourceColor,
                                    destinationAlphaBlendFactor: .zero) : .premultipliedAlphaBlend
    }

    func fill(_ color: SIMD4<Float>, bounds: RBBounds) -> Bool {
        let sx = Float(2) / Float(viewport.width)
        let sy = Float(2) / Float(viewport.height)
        let x = Float(bounds.origin.x) - Float(viewport.minX)
        let y = Float(bounds.origin.y) - Float(viewport.minY)
        let width = Float(bounds.size.x) * sx
        let height = -Float(bounds.size.y) * sy
        let tx = Float(-1).addingProduct(x, sx)
        let ty = Float(1).addingProduct(y, -sy)
        let color = SIMD4<Float>(SIMD4<Float16>(color))
        func vertex(_ u: Float, _ v: Float) -> _Vertex {
            _Vertex(position: (tx.addingProduct(u, width),
                               ty.addingProduct(v, height)),
                    texcoord: (0, 0),
                    color: (color.x, color.y, color.z, color.w))
        }
        // The command writes only its plane, while its dependency covers the
        // entire pass so clears cannot move across earlier attachment writes.
        guard append(
            shader: outputAttachment == 2 ? .layerPlane : .passPlane,
            vertices: [vertex(0, 0), vertex(1, 0), vertex(1, 1), vertex(0, 1)],
            blend: .opaque,
            state: SIMD2(2, blendStateBits(opaque: true)),
            bounds: viewport, scissor: nil, read: 0,
            write: outputAttachment == 2 ? 4 : 2, depthState: .write) else { return false }
        depth += 1
        return true
    }

    func pushLayer() {
        outputAttachment = 2
    }

    func popLayer() {
        outputAttachment = 0
    }

    func blendStateBits(opaque: Bool) -> UInt32 {
        (outputAttachment == 2 ? 32768 : 0) | (opaque ? 0 : 131072)
    }

    func finish() {
        guard !isFinished else { return }
        frame.flushPass(self, final: true)
        isFinished = true
    }
}
