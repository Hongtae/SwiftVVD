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
        let destinationOrigin = outputBounds.origin &+ offset
        let source = RBRect(origin: SIMD2(Float(sourceOrigin.x), Float(sourceOrigin.y)),
                            size: SIMD2(Float(outputBounds.size.x), Float(outputBounds.size.y)))
        let destination = RBRect(origin: SIMD2(Float(destinationOrigin.x), Float(destinationOrigin.y)),
                                 size: source.size)
        return layer.blitMask(in: pass, texture: texture, source: source,
            destination: destination, alpha: alpha, inverse: inverse, first: first)
    }
}

extension RBDisplayList.Layer {
    func blitMask(in pass: RBRenderPass, texture: Texture, source: RBRect,
                  destination: RBRect, alpha: Float, inverse: Bool, first: Bool) -> Bool {
        // Unit-scale receiving keeps source, destination and complete texture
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
        return paint.renderMask(in: pass, rectangle: rectangle, inverse: inverse, first: first)
    }
}
