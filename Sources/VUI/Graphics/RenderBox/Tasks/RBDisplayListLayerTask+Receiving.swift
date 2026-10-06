//
//  File: RBDisplayListLayerTask+Receiving.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

extension RBDisplayList.LayerTask {
    func render(_ state: RBDisplayList.RenderState, in pass: RBRenderPass,
                offset: SIMD2<Int32>, bounds: RBBounds, effect: RBDisplayList.Layer.Effect,
                masked: Bool, alpha: Float, blend: RBBlendFunction) -> Bool {
        guard let source = texture?.resource else { return true }
        guard effect.projection == nil,
              alpha.isFinite, (0...1).contains(alpha),
              blend == .normal || blend.clipMode != nil && effect.layerEffect is RBDisplayList.GenericEffect<RBCustomEffect>,
              layer.flags >> 8 & 2 == 0 else { return false }
        let inverse = layer.scale == 0 ? 1 : 1 / layer.scale
        guard inverse.isFinite, inverse > 0, inverse == 1 || alpha == 1,
              !masked || inverse == 1 else { return false }
        let sourceOrigin = origin &+ bounds.origin &- inputOrigin
        let size = SIMD2(Float(bounds.size.x), Float(bounds.size.y))
        let sourceRect = RBRect(origin: SIMD2(Float(sourceOrigin.x), Float(sourceOrigin.y)), size: size)
        let destination = RBRect(
            origin: SIMD2(Float(bounds.origin.x), Float(bounds.origin.y)) * inverse
                + SIMD2(Float(offset.x), Float(offset.y)), size: size * inverse)
        // Resource IDs and queued operands belong to the receiving Frame's
        // logical Device, including calls originating in the task scheduler.
        return pass.device.withQueueContext {
            layer.blit(state, in: pass, effect: effect, source: source, rectangle: sourceRect,
                destination: destination, filtered: inverse != 1, outset: outsetsInput,
                masked: masked, alpha: alpha, offset: offset, blend: blend)
        }
    }
}

extension RBDisplayList.Layer {
    func blit(_ state: RBDisplayList.RenderState, in pass: RBRenderPass, effect: Effect,
              source: RBTexture, rectangle: RBRect,
              destination: RBRect, filtered: Bool, outset: Bool,
              masked: Bool = false, alpha: Float = 1,
              offset: SIMD2<Int32> = .zero, blend: RBBlendFunction = .normal) -> Bool {
        guard !masked || !filtered else { return false }
        guard rectangle.size.x > 0, rectangle.size.y > 0,
              destination.size.x > 0, destination.size.y > 0 else { return true }
        let size = SIMD2(Float(source.texture.width), Float(source.texture.height))
        let scale = size * destination.size / rectangle.size
        let translation = destination.origin - destination.size * rectangle.origin / rectangle.size
        // The Image borrows this task's resource for synchronous preparation.
        // Its presentation wrapper stays local; only Frame operands and the
        // queued backend binding survive the call.
        var paint = RBFill.Image(image: GraphicsImage(texture: source.texture, scale: 1),
            transform: CGAffineTransform(a: CGFloat(scale.x), b: 0, c: 0, d: CGFloat(scale.y),
                tx: CGFloat(translation.x), ty: CGFloat(translation.y)),
            tint: SIMD4(repeating: 1), usesImageAlpha: false)
        let reciprocal = SIMD2(RBFloatMath.reciprocal(size.x), RBFloatMath.reciprocal(size.y))
        let pad = SIMD2<Float>(repeating: outset ? 1 : 0)
        paint.window = RBRect(origin: (rectangle.origin - pad) * reciprocal,
                              size: (rectangle.size + pad * 2) * reciprocal)
        if let effect = effect.layerEffect {
            let effectBounds = blend.clipMode != nil &&
                !(blend.clipMode == 1 && blend.clipFirst == false) ? pass.bounds.rect : destination
            return effect.render(state, in: pass, source: source, transform: paint.transform,
                                 window: paint.window, bounds: effectBounds, filtered: filtered, masked: masked, alpha: alpha, offset: offset, blend: blend)
        }
        return paint.renderLayer(in: pass, source: source, rectangle: destination,
                                 filtered: filtered, masked: masked, alpha: alpha)
    }
}
