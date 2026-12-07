//
//  File: RenderBackend+Filter.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

extension RenderBackend {
    // Quantize only a complete replacement. Source-over has that property
    // on the first draw into a transparent layer, even with a load action.
    static func roundsRGBA8FilterOutput(format: PixelFormat, sampleCount: Int,
                                        blendState: BlendState, destinationIsClear: Bool) -> Bool {
        format == .rgba8Unorm && sampleCount == 1 &&
            (blendState == .opaque || (destinationIsClear && blendState == .premultipliedAlphaBlend))
    }

    @discardableResult
    func clearFilteredSource(viewport: CGRect) -> Bool {
        guard let pass = beginRenderPass(viewport: viewport,
            renderTarget: renderTargets.composited, loadAction: .clear,
            clearColor: .clear, useStencil: false, useMSAA: false) else { return false }
        pass.end()
        renderTargets.switchSourceToComposited()
        return true
    }

    @discardableResult
    func applyProjectionFilter(_ sampling: ProjectionTransform, viewport: CGRect, scissor: ScissorRect? = nil) -> Bool {
        guard let sampler = commandBuffer.device.makeSamplerState(
            descriptor: SamplerDescriptor(addressModeU: .clampToZero,
                                          addressModeV: .clampToZero,
                                          minFilter: .linear, magFilter: .linear))
        else { return false }
        guard let pass = beginRenderPass(viewport: viewport,
                                         renderTarget: renderTargets.composited,
                                         loadAction: scissor == nil ? .dontCare : .clear, clearColor: .clear,
                                         useStencil: false, useMSAA: false) else {
            Log.error("RenderBackend projection pass creation failed.")
            return false
        }
        if let scissor { pass.encoder.setScissorRect(scissor) }
        // Identity and nonidentity projection layers retain the same
        // high-order texture reconstruction.
        let encoded = encodeProjectionTransformFilter(renderPass: pass,
            texture: renderTargets.source, textureFrame: viewport,
            projectionTransform: sampling, blendState: .opaque, color: .white,
            sampler: sampler, quadraticSampling: true)
        pass.end()
        guard encoded else {
            Log.error("RenderBackend.encodeProjectionTransformFilter failed.")
            return false
        }
        renderTargets.switchSourceToComposited()
        return true
    }

    func applyColorMatrixFilter(_ matrix: ColorMatrix, viewport: CGRect,
                                frame: CGRect, viewTransform: CGAffineTransform,
                                scissor: ScissorRect?, linearColor: Bool,
                                normalized: Bool, layerInput: Bool,
                                isPremultiplied: Bool,
                                preservesZeroAlphaColor: Bool) -> Bool {
        // The next composition samples the full texture, including pixels
        // outside a bounded filter's selected input domain.
        guard let pass = beginRenderPass(viewport: viewport,
            renderTarget: renderTargets.composited,
            loadAction: scissor == nil ? .dontCare : .clear,
            clearColor: .clear, useStencil: false, useMSAA: false) else { return false }
        if let scissor { pass.encoder.setScissorRect(scissor) }
        let encoded = encodeColorMatrixFilter(renderPass: pass,
            frame: frame, viewTransform: viewTransform,
            texture: renderTargets.source, textureFrame: viewport, colorMatrix: matrix,
            blendState: .opaque, color: .white, linearColor: linearColor,
            normalized: normalized, layerInput: layerInput,
            isPremultiplied: isPremultiplied,
            preservesZeroAlphaColor: preservesZeroAlphaColor)
        pass.end()
        guard encoded else { return false }
        renderTargets.switchSourceToComposited()
        return true
    }

    func encodeProjectionTransformFilter(renderPass: RenderCommandPass,
                                         texture: Texture,
                                         textureFrame: CGRect,
                                         projectionTransform: ProjectionTransform,
                                         blendState: BlendState,
                                         color: BackendColor,
                                         sampler: SamplerState? = nil,
                                         quadraticSampling: Bool = false) -> Bool {

        let invW = 1.0 / CGFloat(texture.width)
        let invH = 1.0 / CGFloat(texture.height)
        let uvMinX = Float(textureFrame.minX * invW)
        let uvMaxX = Float(textureFrame.maxX * invW)
        let uvMinY = Float(textureFrame.minY * invH)
        let uvMaxY = Float(textureFrame.maxY * invH)

        let color = color.float4
        let makeVertex = { x, y, u, v in
            _Vertex(position: (x, y), texcoord: (u, v), color: color)
        }
        // Reuse corners without changing the six-vertex triangle order.
        let bottomLeft = makeVertex(-1, -1, uvMinX, uvMaxY)
        let topLeft = makeVertex(-1,  1, uvMinX, uvMinY)
        let bottomRight = makeVertex( 1, -1, uvMaxX, uvMaxY)
        let topRight = makeVertex( 1,  1, uvMaxX, uvMinY)
        let vertices = [
            bottomLeft, topLeft, bottomRight,
            bottomRight, topLeft, topRight
        ]

        guard let renderState = deviceResources.renderState(frame: renderFrame,
            shader: .filterProjectionTransform,
            colorFormat: renderPass.colorFormat,
            depthFormat: renderPass.depthFormat,
            blendState: blendState,
            sampleCount: renderPass.sampleCount) else {
            Log.err("RenderBackend error: deviceResources.renderState failed.")
            return false
        }
        guard let depthState = deviceResources.depthStencilState(.ignore) else {
            Log.err("RenderBackend error: deviceResources.depthStencilState failed.")
            return false
        }
        guard let vertexBuffer = uploadBufferArena.copy(vertices) else {
            Log.err("RenderBackend error: _makeBuffer failed.")
            return false
        }

        let encoder = renderPass.encoder
        encoder.setRenderPipelineState(renderState)
        encoder.setDepthStencilState(depthState)

        if let sampler { self.bindingSet1.setSamplerState(sampler, binding: 0) }
        defer {
            if sampler != nil {
                self.bindingSet1.setSamplerState(deviceResources.defaultSampler, binding: 0)
            }
        }
        self.bindingSet1.setTexture(texture, binding: 0)
        encoder.setResource(self.bindingSet1, index: 0)

        let data = (Float32(projectionTransform.m11),
                    Float32(projectionTransform.m12),
                    Float32(projectionTransform.m13), Float32(0),
                    Float32(projectionTransform.m21),
                    Float32(projectionTransform.m22),
                    Float32(projectionTransform.m23), Float32(0),
                    Float32(projectionTransform.m31),
                    Float32(projectionTransform.m32),
                    Float32(projectionTransform.m33), Float32(0),
                    UInt32(quadraticSampling ? 1 : 0))
        withUnsafeBytes(of: data) {
            encoder.pushConstant(stages: .fragment, offset: 0, data: $0)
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

    func encodeColorMatrixFilter(renderPass: RenderCommandPass,
                                 frame: CGRect,
                                 viewTransform: CGAffineTransform,
                                 texture: Texture,
                                 textureFrame: CGRect,
                                 colorMatrix: ColorMatrix,
                                 blendState: BlendState,
                                 color: BackendColor,
                                 linearColor: Bool = false,
                                 normalized: Bool = false,
                                 layerInput: Bool = false,
                                 isPremultiplied: Bool = false,
                                 preservesZeroAlphaColor: Bool = false,
                                 halfAlphaTransform: Bool = false,
                                 destinationIsClear: Bool = false,
                                 sampler: SamplerState? = nil) -> Bool {
        let invW = 1.0 / CGFloat(texture.width)
        let invH = 1.0 / CGFloat(texture.height)
        let uvMinX = Float(textureFrame.minX * invW)
        let uvMaxX = Float(textureFrame.maxX * invW)
        let uvMinY = Float(textureFrame.minY * invH)
        let uvMaxY = Float(textureFrame.maxY * invH)

        let color = color.float4
        let makeVertex = { (x: Scalar, y: Scalar, u: Float, v: Float) in
            _Vertex(position: Vector2(x, y).applying(viewTransform).float2,
                    texcoord: (u, v),
                    color: color)
        }
        let frame = frame.standardized
        // Reuse corners without changing the six-vertex triangle order.
        let bottomLeft = makeVertex(frame.minX, frame.maxY, uvMinX, uvMaxY)
        let topLeft = makeVertex(frame.minX, frame.minY, uvMinX, uvMinY)
        let bottomRight = makeVertex(frame.maxX, frame.maxY, uvMaxX, uvMaxY)
        let topRight = makeVertex(frame.maxX, frame.minY, uvMaxX, uvMinY)
        let vertices = [
            bottomLeft, topLeft, bottomRight,
            bottomRight, topLeft, topRight
        ]

        let shader: _Shader = normalized
            ? (linearColor ? .filterColorMatrixLinearNormalized : .filterColorMatrixNormalized)
            : (linearColor ? .filterColorMatrixLinear : .filterColorMatrix)
        guard let renderState = deviceResources.renderState(frame: renderFrame,
            shader: shader,
            colorFormat: renderPass.colorFormat,
            depthFormat: renderPass.depthFormat,
            blendState: blendState,
            sampleCount: renderPass.sampleCount)
        else {
            Log.err("RenderBackend error: deviceResources.renderState failed.")
            return false
        }
        guard let depthState = deviceResources.depthStencilState(.ignore) else {
            Log.err("RenderBackend error: deviceResources.depthStencilState failed.")
            return false
        }
        guard let vertexBuffer = uploadBufferArena.copy(vertices) else {
            Log.err("RenderBackend error: _makeBuffer failed.")
            return false
        }

        let encoder = renderPass.encoder
        encoder.setRenderPipelineState(renderState)
        encoder.setDepthStencilState(depthState)

        let bindings: ShaderBindingSet
        if normalized {
            if colorMatrixBindings == nil {
                colorMatrixBindings = deviceResources.makeColorMatrixBindings()
            }
            guard let colorBindings = colorMatrixBindings,
                  let buffer = colorInfo.makeBuffer(device: commandBuffer.device) else { return false }
            colorBindings.setBuffer(buffer, offset: 0, length: 16, binding: 1)
            bindings = colorBindings
        } else { bindings = bindingSet1 }
        if let sampler { bindings.setSamplerState(sampler, binding: 0) }
        defer {
            if sampler != nil {
                bindings.setSamplerState(deviceResources.defaultSampler, binding: 0)
            }
        }
        bindings.setTexture(texture, binding: 0)
        encoder.setResource(bindings, index: 0)

        let needsStraightInput = linearColor || (!isPremultiplied && colorMatrix.filterUsesUnpremultipliedInput)
        let roundOutput = halfAlphaTransform && !linearColor && !normalized &&
            Self.roundsRGBA8FilterOutput(format: renderPass.colorFormat, sampleCount: renderPass.sampleCount,
                                         blendState: blendState, destinationIsClear: destinationIsClear)
        let inputFlags: UInt32 = (layerInput ? 1 | (needsStraightInput ? 2 : 0) : 0)
            | (isPremultiplied ? 4 : 0)
            | (!linearColor && !isPremultiplied && !colorMatrix.filterUsesUnpremultipliedInput
                && (layerInput || preservesZeroAlphaColor) ? 8 : 0)
            | (linearColor && !isPremultiplied && layerInput && colorMatrix.filterIsAlphaMultiply ? 16 : 0)
            | (linearColor && !isPremultiplied && layerInput && !colorMatrix.filterHasAlpha ? 32 : 0)
            | (halfAlphaTransform ? 64 : 0)
            | (roundOutput ? 128 : 0)
        withUnsafeBytes(of: (colorMatrix, inputFlags)) {
            encoder.pushConstant(stages: .fragment, offset: 0, data: $0)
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
