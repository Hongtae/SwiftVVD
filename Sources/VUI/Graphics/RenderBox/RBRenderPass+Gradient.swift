//
//  File: RBRenderPass+Gradient.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

extension RBRenderPass {
    func renderPrimitive(_ coverage: RBCoverage.Primitive, gradient: RBFill.Gradient,
                         transform: CGAffineTransform, alpha: Float, masked: Bool = false,
                         params: RBRenderParams) -> Bool {
        var primitive = RBShader.PrimitiveGlobals()
        guard let lowered = coverage.setGlobals(&primitive, transform: transform, in: self) else { return false }
        if lowered.drawBounds.isEmpty { return true }
        defer {
            bufferBindings[1] = .init()
            bufferBindings[3] = .init()
        }
        let opaque = alpha == 1 && gradient.isOpaque
        var prepared = RBShader.GradientGlobals()
        guard gradient.setGradient(&prepared, transform: RBAffineTransform(transform),
                                   alpha: alpha, in: self, params: params) else { return false }
        var bytes = primitive.data
        bytes.append(prepared.data)
        guard let region = bytes.withUnsafeBytes({ params.uploadBufferArena.copy($0, alignment: 4) }),
              let scissor else { return false }
        let identifier = frame.bufferID(region.resource), offset = region.offset, length = region.size
        bufferBindings[0] = .init(identifier: identifier, offset: offset, length: length)
        var coverageState = lowered.kind
        coverage.setCoverageState(&coverageState)
        var logicalState = 6 | coverageState << 6
        gradient.setFillState(&logicalState, alpha: alpha)
        let bounds = CGRect(x: Int(lowered.drawBounds.origin.x), y: Int(lowered.drawBounds.origin.y),
                            width: Int(lowered.drawBounds.size.x), height: Int(lowered.drawBounds.size.y))
        let stops = bufferBindings[3]
        let buffers = commandBuffers, textures = commandTextures
        let resources = params.deviceResources
        let read: UInt8 = outputAttachment == 2 ? 4 : 2
        for (index, mesh) in device.primitiveIndexDraws(hasInnerMesh: !lowered.extraIndices.isEmpty).enumerated() {
            let isOpaque = opaque && (index != 0 || lowered.kind == 1)
            if index != 0 { logicalState = (logicalState & ~UInt32(15 << 6)) | 1 << 6 }
            guard let pipeline = resources.renderState(shader: .primitiveGradientTask,
                colorFormat: colorFormat, depthFormat: depthFormat, blendState: isOpaque && !masked ? .opaque : colorBlend,
                sampleCount: 1, hasPassAttachments: true, layerFormat: descriptor.layerFormat,
                colorOutput: outputAttachment),
                let depth = resources.depthStencilState(depth: .read, stencil: .none) else { return false }
            let indexID = frame.bufferID(mesh.region.resource), indexOffset = mesh.region.offset
            let count = mesh.count, stateWord = logicalState
            let blendWord = blendStateBits(opaque: isOpaque) | (masked ? 16384 : 0)
            if queue == nil { queue = frame.acquireQueue() }
            queue!.operations.append(.init(bounds: bounds,
                state: SIMD2(stateWord, blendWord),
                scissor: commandScissor(scissor), indexBufferID: indexID, buffers: buffers,
                read: read | 0x20 | (masked ? 0x10 : 0), write: read,
                flags: 0x40 | RBDepthState.read.rawValue, textures: textures, encode: { state in
                    guard let encoder = state.renderPass?.encoder else {
                        preconditionFailure("A Primitive paint requires its active pass.")
                    }
                    let globals = state.buffer(at: identifier)!
                    let stopBuffer = state.buffer(at: stops.identifier == 0 ? identifier : stops.identifier)!
                    let layout = ShaderBindingSetLayout(bindings: [
                        ShaderBinding(binding: 0, type: .storageBuffer, arrayLength: 1),
                        ShaderBinding(binding: 1, type: .storageBuffer, arrayLength: 1)])
                    guard let bindings = globals.buffer.device.makeShaderBindingSet(layout: layout) else {
                        throw RBRenderQueue.EncodingFailure.unavailablePipeline
                    }
                    // Inline palettes do not read their placeholder descriptor.
                    bindings.setBuffer(stopBuffer.buffer, offset: stops.identifier == 0 ? offset : Int(stops.offset),
                        length: stops.identifier == 0 ? length : Int(stops.length), binding: 0)
                    bindings.setBuffer(resources.gradientNoiseBuffer, offset: 0, length: 4096, binding: 1)
                    encoder.setRenderPipelineState(pipeline)
                    encoder.setDepthStencilState(depth)
                    encoder.setCullMode(.none)
                    encoder.setFrontFacing(.clockwise)
                    encoder.setScissorRect(ScissorRect(x: Int(scissor.x), y: Int(scissor.y),
                        width: Int(scissor.z), height: Int(scissor.w)))
                    encoder.setResource(bindings, index: 0)
                    encoder.pushConstant(stages: [.vertex, .fragment], offset: 0,
                        data: UnsafeRawBufferPointer(start: globals.contents.advanced(by: offset), count: length))
                    withUnsafeBytes(of: SIMD2(stateWord, blendWord)) {
                        encoder.pushConstant(stages: [.vertex, .fragment], offset: 140, data: $0)
                    }
                    encoder.drawIndexed(indexCount: count, indexType: .uint16,
                        indexBuffer: state.buffer(at: indexID)!.buffer, indexBufferOffset: indexOffset,
                        instanceCount: 1, baseVertex: 0, baseInstance: 0)
                }))
        }
        return true
    }
}

extension RBDisplayList.GenericItem1 where Coverage == RBCoverage.Primitive, Fill == RBFill.Gradient {
    func canRenderGradient(options: RBDisplayList.RenderingOptions) -> Bool {
        guard style == nil, blendMode == .normal,
              (1...8).contains(coverage.kind), coverage.flags == 0, coverage.mode <= 1,
              coverage.blurDistance == 0, coverage.strokeWidth.isFinite, coverage.strokeWidth >= 0,
              alpha.isFinite, (0...1).contains(alpha), fill.colorSpace == .sRGB,
              fill.canPrepareGeometry, options.viewport.origin == .zero else { return false }
        let pixels = transform.concatenating(options.transform).concatenating(options.pixels)
        guard RBDisplayList.Style.isFiniteInvertible(pixels),
              fill.transform.map({ RBDisplayList.Style.isFiniteInvertible($0.pointee.cgAffineTransform) }) ?? true
        else { return false }
        if coverage.kind == 1 {
            return coverage.strokeWidth == 0 && canRenderClips(options: options, allowsPath: true)
        }
        guard clip == nil, options.receiverClip == nil else { return false }
        return coverage.lowering(pixelTransform: CGAffineTransform(scaleX: CGFloat(coverage.aspect), y: 1)
            .concatenating(pixels), clipBounds: options.viewport) != nil
    }

    func renderGradient(_ state: RBDisplayList.RenderState, in pass: RBRenderPass,
                        offset: SIMD2<Int32>, masked: Bool, blend: RBBlendFunction) -> Bool {
        precondition(blend == .normal)
        guard let context = state.context, let params = state.params else {
            preconditionFailure("A Primitive item requires its active task and rendering parameters.")
        }
        let options = context.pointee.task.options
        var pixels = transform.concatenating(options.transform).concatenating(options.pixels)
        pixels.tx += CGFloat(offset.x)
        pixels.ty += CGFloat(offset.y)
        return pass.renderPrimitive(coverage, gradient: fill, transform: pixels,
            alpha: Float(alpha * Float16(options.opacity)), masked: masked, params: params)
    }
}
