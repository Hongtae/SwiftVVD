//
//  File: RBPathMaskRenderer.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

struct RBPathMaskRenderer {
    let context: GraphicsContext

    func renderCoverage(_ buffer: RBPathAccumulator.Buffer,
                        style: FillStyle, inverse: Bool, opacity: Float) -> Texture? {
        let device = context.commandBuffer.device
        let width = context.renderTargets.width
        let height = context.renderTargets.height
        let viewport = CGRect(x: 0, y: 0, width: width, height: height)
        let clip = buffer.clipBounds.intersectionBounds(viewport)
        guard !clip.isNull, !clip.isEmpty else { return nil }
        let scissor = ScissorRect(x: Int(clip.minX), y: Int(clip.minY),
                                  width: Int(clip.width), height: Int(clip.height))
        guard let accumulator = device.makeTexture(descriptor: TextureDescriptor(
            textureType: .type2D, pixelFormat: .rg16Float, width: width, height: height,
            usage: [.renderTarget, .sampled])),
            let mask = device.makeTexture(descriptor: TextureDescriptor(
                textureType: .type2D, pixelFormat: .r16Float, width: width, height: height,
                usage: [.renderTarget, .sampled])),
            let state = context.deviceResources.renderState(frame: context.drawingBackend.renderFrame, shader: .pathExterior,
                colorFormat: .rg16Float, depthFormat: .invalid,
                blendState: BlendState(sourceBlendFactor: .one, destinationBlendFactor: .one,
                                       blendOperation: .add, writeMask: .green), sampleCount: 1),
            let resolveState = context.deviceResources.renderState(frame: context.drawingBackend.renderFrame, shader: .pathResolve,
                colorFormat: .r16Float, depthFormat: .invalid, blendState: .opaque, sampleCount: 1),
            let data = buffer.data.withUnsafeBytes({ context.makeBuffer($0) }),
            let inputs = device.makeShaderBindingSet(layout: ShaderBindingSetLayout(bindings: [
                ShaderBinding(binding: 0, type: .storageBuffer, arrayLength: 1)
            ])),
            let coverage = device.makeShaderBindingSet(layout: ShaderBindingSetLayout(bindings: [
                ShaderBinding(binding: 0, type: .texture, arrayLength: 1)
            ])) else { return nil }

        let frame = context.drawingBackend.renderFrame
        let indexBuffer = frame.device.indexRegions[2]
        _ = frame.bufferID(indexBuffer.resource)
        guard let pass = context.beginRenderPass(viewport: viewport, renderTarget: accumulator,
                loadAction: .clear, clearColor: .clear, useStencil: false, useMSAA: false)
        else { return nil }
        inputs.setBuffer(data.buffer, offset: data.offset, length: buffer.data.count, binding: 0)
        let globals: (Float, Float, Float, Float, Float, Float, Float, Float,
                      Float, Float, Float, Float, Float, UInt32) = (
            1, 0, 0, 1, 0, 0, 2 / Float(width), 2 / Float(height),
            Float(buffer.bounds.midX), Float(buffer.bounds.midY), 1, Float(buffer.bounds.maxX), 0,
            buffer.containsLines ? 1 : 0)
        let encoder = pass.encoder
        encoder.setScissorRect(scissor)
        encoder.setRenderPipelineState(state)
        encoder.setDepthStencilState(context.deviceResources.depthStencilState(.ignore))
        encoder.setCullMode(.none)
        encoder.setResource(inputs, index: 0)
        withUnsafeBytes(of: globals) { encoder.pushConstant(stages: .vertex, offset: 0, data: $0) }
        if context.deviceResources.usesOrderedPathAccumulation {
            for edge in 0..<buffer.edges {
                encoder.drawIndexed(indexCount: 4, indexType: .uint16,
                    indexBuffer: indexBuffer.buffer, indexBufferOffset: indexBuffer.offset,
                    instanceCount: 1, baseVertex: edge * 4, baseInstance: 0)
            }
        } else {
            encoder.drawIndexed(indexCount: 64, indexType: .uint16,
                indexBuffer: indexBuffer.buffer, indexBufferOffset: indexBuffer.offset,
                instanceCount: (buffer.edges + 12) / 13, baseVertex: 0, baseInstance: 0)
        }
        pass.end()

        guard let resolve = context.beginRenderPass(viewport: viewport, renderTarget: mask,
            loadAction: .clear, clearColor: .clear, useStencil: false, useMSAA: false)
        else { return nil }
        coverage.setTexture(accumulator, binding: 0)
        let flags = (UInt32(style.isEOFilled ? 1 : 0), UInt32(inverse ? 1 : 0), Float(Float16(opacity)))
        let output = resolve.encoder
        output.setScissorRect(scissor)
        output.setRenderPipelineState(resolveState)
        output.setDepthStencilState(context.deviceResources.depthStencilState(.ignore))
        output.setCullMode(.none)
        output.setResource(coverage, index: 0)
        withUnsafeBytes(of: flags) { output.pushConstant(stages: .fragment, offset: 0, data: $0) }
        output.draw(vertexStart: 0, vertexCount: 3, instanceCount: 1, baseInstance: 0)
        resolve.end()
        return mask
    }
}
