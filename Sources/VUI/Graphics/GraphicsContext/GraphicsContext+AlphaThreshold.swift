//
//  File: GraphicsContext+AlphaThreshold.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

extension GraphicsContext {
    @discardableResult
    func applyAlphaThresholdFilter(_ effect: RBAlphaThresholdEffect, sourceBounds: CGRect? = nil,
                                   normalized: Bool = true) -> Bool {
        let frame = CGRect(x: -contentOffset.x, y: -contentOffset.y,
            width: viewport.width / contentScaleFactor, height: viewport.height / contentScaleFactor)
        guard let pass = beginRenderPass(viewport: viewport, renderTarget: renderTargets.composited,
            loadAction: .clear, clearColor: .clear, useStencil: false, useMSAA: false) else { return false }
        let bounds = effect.bounds(sourceBounds ?? frame).intersectionBounds(frame).intersectionBounds(deviceClipBoundingRect)
        let scissor = filterScissorRect(bounds: bounds)
        if scissor.width == 0 || scissor.height == 0 {
            pass.end()
            renderTargets.switchSourceToComposited()
            return true
        }
        pass.encoder.setScissorRect(scissor)
        let encoded = drawingBackend.encodeAlphaThresholdFilter(renderPass: pass, frame: frame,
            viewTransform: viewTransform,
            texture: sourceTexture, textureFrame: viewport, effect: effect,
            blendState: .opaque, color: .white, normalized: normalized)
        pass.end()
        guard encoded else { return false }
        renderTargets.switchSourceToComposited()
        return true
    }
}
