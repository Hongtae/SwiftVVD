//
//  File: RenderBackend+Shadow.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

extension RenderBackend {
    // Fully resolved draw operands; no drawing state or environment is retained.
    enum ShadowSource {
        case primitive(FilledPrimitive, transform: CGAffineTransform,
                       clipBounds: CGRect?, mayDiscardAlpha: Bool)
        case image(frame: CGRect, textureFrame: CGRect, inverted: Bool)
    }

    func makeShadowSource(_ source: ShadowSource, coordinates: DrawingCoordinates) -> Bool {
        guard let pass = beginRenderPass(viewport: coordinates.viewport,
            renderTarget: renderTargets.temporary, loadAction: .clear,
            clearColor: .clear, useStencil: false, useMSAA: false) else { return false }
        let encoded: Bool
        switch source {
        case let .primitive(primitive, transform, clipBounds, mayDiscardAlpha):
            encoded = encodePrimitive(renderPass: pass, primitive: primitive,
                transform: transform, clipBounds: clipBounds,
                mayDiscardAlpha: mayDiscardAlpha, coordinates: coordinates).succeeded
        case let .image(frame, textureFrame, inverted):
            let sampler = inverted ? commandBuffer.device.makeSamplerState(descriptor:
                SamplerDescriptor(addressModeU: .clampToZero, addressModeV: .clampToZero,
                    minFilter: .linear, magFilter: .linear)) : nil
            if inverted && sampler == nil {
                pass.end()
                return false
            }
            if let sampler { bindingSet1.setSamplerState(sampler, binding: 0) }
            defer {
                if sampler != nil { bindingSet1.setSamplerState(deviceResources.defaultSampler, binding: 0) }
            }
            encoded = encodeTexture(renderPass: pass,
                texture: renderTargets.source, frame: frame,
                transform: coordinates.viewTransform, textureFrame: textureFrame,
                blendState: .opaque, color: .white)
        }
        pass.end()
        guard encoded else { return false }
        // Preserve the foreground in temporary until grouping or both
        // independent branches have consumed it.
        renderTargets.switchTemporaryToSource()
        return true
    }

    @discardableResult
    func composeShadowGroup(blendMode: GraphicsContext.BlendMode,
                            shadowAbove: Bool, coordinates: DrawingCoordinates,
                            pathSource: PathSource? = nil,
                            rasterReceiver: StyleRasterReceiver? = nil) -> Bool {
        if !shadowAbove, blendMode == .normal, let pathSource, let rasterReceiver,
           renderTargets.colorFormat == .rgba8Unorm {
            let original = rasterReceiver.coordinates
            let pixels = coordinates.transform.concatenating(original.viewTransform)
                .concatenating(RBAffineTransform.clipToPixels(in: original.viewport))
            if let geometry = RBPathImmediateRenderer.Geometry(
                coverage: pathSource.coverage, transform: pixels, viewport: original.viewport) {
                let encoded = composeShadowPathGroup(geometry, color: pathSource.color,
                    coordinates: coordinates, receiver: rasterReceiver)
                if !encoded { finishShadowComposition() }
                return encoded
            }
        }
        let viewport = coordinates.viewport
        // The first item of an isolated group blends against transparency.
        if !shadowAbove, blendMode != .normal {
            guard blendIntoEmptyGroup(blendMode: blendMode, viewport: viewport) else {
                finishShadowComposition()
                return false
            }
        }
        renderTargets.switchTemporaryToBackdrop()
        // source: shadow, backdrop: foreground, temporary: parent backdrop.
        if !shadowAbove { renderTargets.switchSourceToBackdrop() }
        let groupBlend: GraphicsContext.BlendMode = shadowAbove ? blendMode : .normal
        let coverage = groupBlend.requiresSourceCoverage
            ? makeSourceCoverage(.viewport, antialiased: false, coordinates: coordinates) : nil
        let encoded = (!groupBlend.requiresSourceCoverage || coverage != nil)
            && compose(viewport: viewport, blendMode: groupBlend, opacity: 1,
                       coverage: coverage, preservesZeroAlphaColor: false,
                       normalizesSource: false)
        if !encoded {
            // A failed pass never publishes its target. Undo the item-order
            // exchange before restoring the parent and original foreground.
            if !shadowAbove { renderTargets.switchSourceToBackdrop() }
        }
        renderTargets.switchTemporaryToBackdrop()
        finishShadowComposition()
        return encoded
    }

    private func composeShadowPathGroup(_ geometry: RBPathImmediateRenderer.Geometry,
                                        color: RecordedColor, coordinates: DrawingCoordinates,
                                        receiver: StyleRasterReceiver) -> Bool {
        let original = receiver.coordinates
        guard let group = commandBuffer.device.makeTexture(descriptor: TextureDescriptor(
            textureType: .type2D, pixelFormat: renderTargets.colorFormat,
            width: receiver.size.x, height: receiver.size.y,
            usage: [.renderTarget, .sampled])) else { return false }
        let inputFrame = CGRect(origin: -coordinates.contentOffset,
            size: coordinates.viewport.size / coordinates.contentScaleFactor)
        guard copyTexture(renderTargets.source, to: group, viewport: original.viewport,
            frame: inputFrame, transform: original.viewTransform, textureFrame: coordinates.viewport)
        else { return false }
        // Foreground paint is evaluated in the receiving pass. Reusing its
        // quantized filter-input pixels changes a later nonlinear group blend.
        guard renderPathLayerPaint(geometry, color: color, viewport: original.viewport, target: group)
        else { return false }
        let groupFrame = CGRect(origin: -original.contentOffset,
            size: original.viewport.size / original.contentScaleFactor)
        guard copyTexture(group, to: renderTargets.composited, viewport: coordinates.viewport,
            frame: groupFrame, transform: coordinates.viewTransform, textureFrame: original.viewport)
        else { return false }
        renderTargets.switchSourceToComposited()
        return true
    }

    func finishShadowComposition() {
        renderTargets.switchTemporaryToSource()
    }

    func isolateFilterBranchInputs() -> Bool {
        // Both retained branch inputs must stay outside scratch rotation while
        // the first branch traverses the remaining filters.
        guard let scratch = commandBuffer.device.makeTexture(descriptor: TextureDescriptor(
            textureType: .type2D, pixelFormat: renderTargets.colorFormat,
            width: renderTargets.width, height: renderTargets.height,
            usage: [.renderTarget, .sampled, .copySource])) else { return false }
        renderTargets.temporary = scratch
        return true
    }

    func selectFilterSource(_ texture: Texture) {
        if renderTargets.temporary === texture {
            renderTargets.switchTemporaryToSource()
        } else {
            renderTargets.source = texture
        }
    }

    func prepareSampledShadowInput() {
        finish()
        renderTargets.switchSourceToBackdrop()
    }

    func drawShadowColor(_ texture: Texture, viewport: CGRect, frame: CGRect,
                         viewTransform: CGAffineTransform, textureFrame: CGRect,
                         matrix: ColorMatrix, blendState: BlendState, destinationIsClear: Bool,
                         scissor: ScissorRect? = nil) -> Bool {
        guard let pass = beginRenderPass(viewport: viewport,
            renderTarget: renderTargets.backdrop, loadAction: .load,
            clearColor: .clear, useStencil: false, useMSAA: false) else { return false }
        defer { pass.end() }
        if let scissor { pass.encoder.setScissorRect(scissor) }
        return encodeColorMatrixFilter(renderPass: pass, frame: frame,
            viewTransform: viewTransform, texture: texture, textureFrame: textureFrame,
            colorMatrix: matrix, blendState: blendState, color: .white,
            halfAlphaTransform: true, destinationIsClear: destinationIsClear)
    }

    func drawShadowTexture(_ texture: Texture, viewport: CGRect, frame: CGRect,
                           transform: CGAffineTransform, textureFrame: CGRect,
                           scissor: ScissorRect, quadraticSamplingBounds: CGRect) -> Bool {
        guard let pass = beginRenderPass(viewport: viewport,
            renderTarget: renderTargets.backdrop, loadAction: .load,
            clearColor: .clear, useStencil: false, useMSAA: false) else { return false }
        defer { pass.end() }
        pass.encoder.setScissorRect(scissor)
        return encodeTexture(renderPass: pass, texture: texture, frame: frame,
            transform: transform, textureFrame: textureFrame,
            blendState: .premultipliedAlphaBlend, color: .white,
            quadraticSamplingBounds: quadraticSamplingBounds)
    }

    func drawShadowGroup(viewport: CGRect, scissor: ScissorRect, opacity: Float) -> Bool {
        guard let pass = beginRenderPass(viewport: viewport,
            renderTarget: renderTargets.backdrop, loadAction: .load,
            clearColor: .clear, useStencil: false, useMSAA: false) else { return false }
        pass.encoder.setScissorRect(scissor)
        defer { pass.end() }
        return encodePrimitiveGroup(renderPass: pass, opacity: opacity)
    }

    func resetShadowSource(viewport: CGRect, scissor: ScissorRect?) {
        if let pass = beginRenderPass(viewport: viewport,
            renderTarget: renderTargets.source, loadAction: .clear,
            clearColor: .clear, useStencil: false, useMSAA: false) {
            if let scissor { pass.encoder.setScissorRect(scissor) }
            pass.end()
        }
    }
}
