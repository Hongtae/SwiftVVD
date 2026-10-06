//
//  File: RBImageMaskDraw.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

// Immutable backend vertex/uniform representation of a prepared scalar image.
// Paint, source texture and sampling window remain owned by Image.
struct RBImageMaskDraw {
    let matrixX: SIMD2<Float>
    let matrixY: SIMD2<Float>
    let matrixOrigin: SIMD2<Float>
    let clamp: SIMD4<Float>
    let vertices: [_Vertex]

    init?(transform: CGAffineTransform, window: RBRect, tint: SIMD4<Float>,
          textureSize: SIMD2<Int32>, viewport: CGRect, rectangle: CGRect) {
        var inverse = RBAffineTransform(transform)
        guard inverse.invert() else { return nil }
        let half = SIMD2(Double(viewport.width) * 0.5, Double(viewport.height) * 0.5)
        matrixX = SIMD2(Float(inverse.x.x * half.x), Float(inverse.x.y * half.x))
        matrixY = SIMD2(Float(inverse.y.x * -half.y), Float(inverse.y.y * -half.y))
        matrixOrigin = SIMD2(Float((inverse.x.x * half.x + inverse.origin.x).addingProduct(inverse.y.x, half.y)),
                             Float((inverse.x.y * half.x + inverse.origin.y).addingProduct(inverse.y.y, half.y)))
        let inset = SIMD2(RBFloatMath.reciprocal(Float(textureSize.x)) * 0.5,
                          RBFloatMath.reciprocal(Float(textureSize.y)) * 0.5)
        let lower = window.origin + inset
        let upper = window.origin + window.size - inset
        clamp = SIMD4(lower.x, lower.y, upper.x, upper.y)
        let pixelToClip = CGAffineTransform(a: 2 / viewport.width, b: 0, c: 0,
            d: -2 / viewport.height, tx: -1 - 2 * viewport.minX / viewport.width,
            ty: 1 + 2 * viewport.minY / viewport.height)
        let x = matrixX, y = matrixY, origin = matrixOrigin
        func vertex(_ px: CGFloat, _ py: CGFloat) -> _Vertex {
            let p = Vector2(px, py).applying(pixelToClip).float2
            let uv = SIMD2(origin.x.addingProduct(p.1, y.x).addingProduct(p.0, x.x),
                           origin.y.addingProduct(p.1, y.y).addingProduct(p.0, x.y))
            return _Vertex(position: p, texcoord: (uv.x, uv.y),
                color: (tint.x, tint.y, tint.z, tint.w))
        }
        vertices = [vertex(rectangle.minX, rectangle.minY), vertex(rectangle.maxX, rectangle.minY),
                    vertex(rectangle.maxX, rectangle.maxY), vertex(rectangle.minX, rectangle.maxY)]
    }
}
