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
                                preservesZeroAlphaColor: Bool,
                                layerFilter: RBFilter.ColorMatrix? = nil) -> Bool {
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
            preservesZeroAlphaColor: preservesZeroAlphaColor,
            layerFilter: layerFilter)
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

        let vertices = Self.textureQuad(texture, source: textureFrame, color: color.float4)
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
        return encodeFilterQuad(renderPass: renderPass, shader: .filterProjectionTransform,
                                vertices: vertices, texture: texture, blendState: blendState,
                                sampler: sampler, usesColorInfo: false, constants: data)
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
                                 layerFilter: RBFilter.ColorMatrix? = nil,
                                 sampler: SamplerState? = nil) -> Bool {
        let vertices = Self.textureQuad(texture, source: textureFrame, color: color.float4,
                                        destination: (frame, viewTransform))
        if linearColor, normalized, layerInput,
           let layerFilter, layerFilter.canRenderPrepared {
            // Sampled layer pixels are encoded. The filter selects the
            // operation space independently of the texture format.
            return encodeFilterQuad(renderPass: renderPass, shader: .filterLayerColorMatrix,
                                    vertices: vertices, texture: texture, blendState: blendState,
                                    sampler: sampler, usesColorInfo: true,
                                    constants: layerFilter.globals(in: .sRGB))
        }
        let shader: _Shader = normalized
            ? (linearColor ? .filterColorMatrixLinearNormalized : .filterColorMatrixNormalized)
            : (linearColor ? .filterColorMatrixLinear : .filterColorMatrix)
        let needsStraightInput = linearColor || (!isPremultiplied && colorMatrix.filterUsesUnpremultipliedInput)
        let roundOutput = !linearColor && !normalized &&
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
        return encodeFilterQuad(renderPass: renderPass, shader: shader,
                                vertices: vertices, texture: texture, blendState: blendState,
                                sampler: sampler, usesColorInfo: normalized, constants: (colorMatrix, inputFlags))
    }

    func encodeAlphaThresholdFilter(renderPass: RenderCommandPass,
                                    frame: CGRect, viewTransform: CGAffineTransform,
                                    texture: Texture,
                                    textureFrame: CGRect,
                                    effect: RBAlphaThresholdEffect,
                                    blendState: BlendState,
                                    color: BackendColor,
                                    normalized: Bool = false,
                                    sampler: SamplerState? = nil) -> Bool {
        let vertices = Self.textureQuad(texture, source: textureFrame, color: color.float4,
                                        destination: (frame, viewTransform))
        let data = (effect.premultipliedTint, effect.scale, effect.bias,
                    UInt32(effect.maximum == .infinity ? 1 : 0), UInt32(normalized ? 1 : 0))
        return encodeFilterQuad(renderPass: renderPass, shader: .filterAlphaThreshold,
                                vertices: vertices, texture: texture, blendState: blendState,
                                sampler: sampler, usesColorInfo: true, constants: data)
    }

    private func encodeFilterQuad<Constants>(renderPass: RenderCommandPass, shader: _Shader,
                                             vertices: [_Vertex], texture: Texture, blendState: BlendState,
                                             sampler: SamplerState?, usesColorInfo: Bool,
                                             constants: Constants) -> Bool {
        guard let buffer = prepareDraw(renderPass: renderPass, shader: shader, stencil: .ignore,
                                       vertices: vertices, blendState: blendState),
              let bindings = usesColorInfo ? makeColorInputBindings() : bindingSet1 else { return false }
        if let sampler { bindings.setSamplerState(sampler, binding: 0) }
        defer {
            if sampler != nil { bindings.setSamplerState(deviceResources.defaultSampler, binding: 0) }
        }
        bindings.setTexture(texture, binding: 0)
        renderPass.encoder.setResource(bindings, index: 0)
        if shader == .filterLayerColorMatrix {
            guard let transfer = deviceResources.imageTransferBindings else { return false }
            renderPass.encoder.setResource(transfer, index: 1)
        }
        withUnsafeBytes(of: constants) {
            renderPass.encoder.pushConstant(stages: .fragment, offset: 0, data: $0)
        }
        renderPass.drawTriangles(buffer, count: vertices.count)
        return true
    }
}
