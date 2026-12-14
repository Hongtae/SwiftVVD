//
//  File: RenderBackend+Composition.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

extension RenderBackend {
    func beginBackdropComposition(viewport: CGRect, copiesBackdrop: Bool = false) -> RenderCommandPass? {
        let backdrop = renderTargets.backdrop
        let full = CGRect(x: 0, y: 0, width: backdrop.width, height: backdrop.height)
        // A target exchange publishes the whole attachment. Pixels outside a
        // partial viewport must survive even when its blend replaces alpha.
        let preserve = copiesBackdrop || viewport != full
        guard var pass = beginRenderPass(viewport: preserve ? full : viewport,
                                         renderTarget: renderTargets.composited,
                                         loadAction: .dontCare, clearColor: .clear,
                                         useStencil: false, useMSAA: false) else { return nil }
        if preserve {
            guard encodeBlendTexturesCommand(renderPass: pass, source: backdrop,
                                             backdrop: backdrop, textureFrame: full,
                                             blendMode: .copy, color: .white) else {
                pass.end()
                return nil
            }
            if viewport != full { pass.setViewport(viewport) }
        }
        return pass
    }

    // Mask/coverage admission is complete before this receiver encodes the
    // composition. Publish the destination only after the output pass ends.
    func compose(viewport: CGRect, source: Texture? = nil, blendMode: GraphicsContext.BlendMode,
                 opacity: Double, coverage: Texture?, preservesZeroAlphaColor: Bool,
                 normalizesSource: Bool) -> Bool {
        let source = source ?? renderTargets.source
        let backdrop = renderTargets.backdrop
        let color = BackendColor(white: opacity, opacity: opacity)
        guard let pass = beginBackdropComposition(viewport: viewport) else {
            Log.error("RenderBackend composition pass creation failed.")
            return false
        }
        let encoded = encodeBlendTexturesCommand(renderPass: pass,
            source: source, backdrop: backdrop, textureFrame: viewport,
            blendMode: blendMode, color: color, coverage: coverage,
            preservesZeroAlphaColor: preservesZeroAlphaColor,
            normalizesSource: normalizesSource)
        pass.end()
        guard encoded else {
            Log.error("RenderBackend.encodeBlendTexturesCommand failed.")
            return false
        }
        renderTargets.switchCompositedToBackdrop()
        return true
    }

    func blendIntoEmptyGroup(blendMode: GraphicsContext.BlendMode, viewport: CGRect) -> Bool {
        guard let empty = commandBuffer.device.makeTexture(descriptor: TextureDescriptor(
            textureType: .type2D, pixelFormat: renderTargets.colorFormat,
            width: renderTargets.width, height: renderTargets.height,
            usage: [.renderTarget, .sampled])),
              let clear = beginRenderPass(viewport: viewport, renderTarget: empty,
                loadAction: .clear, clearColor: .clear, useStencil: false, useMSAA: false)
        else { return false }
        clear.end()
        guard let pass = beginRenderPass(viewport: viewport,
            renderTarget: renderTargets.composited, loadAction: .dontCare,
            clearColor: .clear, useStencil: false, useMSAA: false) else { return false }
        let encoded = encodeBlendTexturesCommand(renderPass: pass, source: renderTargets.source,
            backdrop: empty, textureFrame: viewport, blendMode: blendMode, color: .white)
        pass.end()
        if encoded { renderTargets.switchSourceToComposited() }
        return encoded
    }

    func encodeBlendTexturesCommand(
        renderPass: RenderCommandPass,
        source: Texture,
        backdrop: Texture,
        textureFrame: CGRect,
        blendMode: GraphicsContext.BlendMode,
        color: BackendColor,
        coverage: Texture? = nil,
        preservesZeroAlphaColor: Bool = false,
        normalizesSource: Bool = false
    ) -> Bool {
        let color = color.float4
        let shader: _Shader
        switch blendMode {
        case .normal:
            if preservesZeroAlphaColor || source.pixelFormat == .rgba16Float
                || backdrop.pixelFormat == .rgba16Float
            {
                shader = normalizesSource && !preservesZeroAlphaColor
                    ? .blendNormalNormalized : .blendNormalExtended
            } else if color == (1, 1, 1, 1),
               source.pixelFormat == .rgba8Unorm,
               backdrop.pixelFormat == .rgba8Unorm,
               renderPass.colorFormat == .rgba8Unorm {
                shader = .blendNormalZeroAlpha
            } else {
                shader = .blendNormal
            }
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

        return encodeBlendTexturesCommand(
            renderPass: renderPass,
            source: source,
            backdrop: backdrop,
            textureFrame: textureFrame,
            shader: shader, color: color,
            coverage: blendMode.requiresSourceCoverage
            ? (coverage ?? deviceResources.defaultMaskTexture) : nil)
    }

    func encodeZeroSourceCompositionCommand(renderPass: RenderCommandPass,
                                           backdrop: Texture,
                                           textureFrame: CGRect) -> Bool {
        encodeBlendTexturesCommand(renderPass: renderPass,
            source: backdrop, backdrop: backdrop, textureFrame: textureFrame,
            shader: .blendZeroSource, color: BackendColor.clear.float4)
    }

    func encodeBlendTexturesCommand(renderPass: RenderCommandPass,
                                    source: Texture,
                                    backdrop: Texture,
                                    textureFrame: CGRect,
                                    shader: _Shader,
                                    color: Float4,
                                    coverage: Texture? = nil) -> Bool {
        let sourceDimensions = source.dimensions
        if sourceDimensions != backdrop.dimensions {
            Log.error("RenderBackend.encodeBlendTexturesCommand failed.")
            return false
        }

        let vertices = Self.textureQuad(source, source: textureFrame, color: color)
        guard let vertexBuffer = prepareDraw(renderPass: renderPass, shader: shader,
                                             stencil: .ignore, vertices: vertices,
                                             blendState: .opaque) else { return false }
        let encoder = renderPass.encoder
        self.bindingSet2.setTexture(source, binding: 0)
        self.bindingSet2.setTexture(backdrop, binding: 1)
        // An identity pixel map consumes the original texel without mixing
        // its neighbors through interpolated coordinate rounding.
        let sampler = textureFrame.standardized == renderPass.viewport
            ? deviceResources.nearestSampler : deviceResources.defaultSampler
        self.bindingSet2.setSamplerState(sampler, binding: 0)
        self.bindingSet2.setSamplerState(sampler, binding: 1)
        encoder.setResource(self.bindingSet2, index: 0)
        if let coverage {
            if shader == .blendGradientCoverage {
                guard let bindings = makeColorInputBindings() else { return false }
                bindings.setTexture(coverage, binding: 0)
                encoder.setResource(bindings, index: 1)
            } else {
                self.bindingSet1.setTexture(coverage, binding: 0)
                encoder.setResource(self.bindingSet1, index: 1)
            }
        }

        renderPass.drawTriangles(vertexBuffer, count: vertices.count)
        return true
    }
}
