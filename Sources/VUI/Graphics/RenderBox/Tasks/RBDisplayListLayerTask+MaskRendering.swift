//
//  File: RBDisplayListLayerTask+MaskRendering.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

extension RBDisplayList.LayerTask {
    func renderMask(in pass: RBRenderPass, offset: SIMD2<Int32>,
                    alpha: Float, inverse: Bool, first: Bool) -> Bool {
        guard let texture = texture?.texture else { return false }
        let sourceOrigin = origin &+ outputBounds.origin &- inputOrigin
        let reciprocalScale = layer.scale == 0 ? 1 : 1 / layer.scale
        guard reciprocalScale.isFinite, reciprocalScale > 0 else { return false }
        let source = RBRect(origin: SIMD2(Float(sourceOrigin.x), Float(sourceOrigin.y)),
                            size: SIMD2(Float(outputBounds.size.x), Float(outputBounds.size.y)))
        let destination = RBRect(origin: SIMD2(Float(outputBounds.origin.x), Float(outputBounds.origin.y)) * reciprocalScale
            + SIMD2(Float(offset.x), Float(offset.y)), size: source.size * reciprocalScale)
        return layer.blitMask(in: pass, texture: texture, source: source,
            destination: destination, filtered: reciprocalScale != 1, alpha: alpha, inverse: inverse, first: first)
    }
}

extension RBDisplayList.Layer {
    func blitMask(in pass: RBRenderPass, texture: Texture, source: RBRect,
                  destination: RBRect, filtered: Bool = false, alpha: Float, inverse: Bool, first: Bool) -> Bool {
        // Receiving keeps source, destination and complete texture
        // extents separate. Window arithmetic retains Float rounding.
        let size = SIMD2(Float(texture.width), Float(texture.height))
        let scale = size * destination.size / source.size
        let translation = destination.origin - destination.size * source.origin / source.size
        var paint = RBFill.Image(image: GraphicsImage(texture: texture, scale: 1),
            transform: CGAffineTransform(a: CGFloat(scale.x), b: 0, c: 0, d: CGFloat(scale.y),
                tx: CGFloat(translation.x), ty: CGFloat(translation.y)),
            tint: SIMD4(1, 1, 1, Float(Float16(alpha))), usesImageAlpha: true)
        let reciprocal = SIMD2(RBFloatMath.reciprocal(size.x), RBFloatMath.reciprocal(size.y))
        paint.window = RBRect(origin: (source.origin - SIMD2(repeating: 1)) * reciprocal,
            size: (source.size + SIMD2(repeating: 2)) * reciprocal)
        let rectangle = inverse && !first ? destination.cgRect :
            CGRect(x: Int(pass.bounds.origin.x), y: Int(pass.bounds.origin.y),
                   width: Int(pass.bounds.size.x), height: Int(pass.bounds.size.y))
        return paint.renderMask(in: pass, rectangle: rectangle, filtered: filtered, inverse: inverse, first: first)
    }
}
