//
//  File: RBLayerImageDraw.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

// Backend vertices for an identity-coverage rectangle receiving a packed
// layer image. Source projection and window belong to the transient Image.
struct RBLayerImageDraw {
    let matrixX: SIMD2<Float>
    let matrixY: SIMD2<Float>
    let matrixOrigin: SIMD2<Float>
    let clamp: SIMD4<Float>
    let vertices: [_Vertex]

    init?(paint: RBFill.Image, textureSize: SIMD2<Int32>, viewport: CGRect,
          rectangle: RBRect, filtered: Bool) {
        guard viewport.origin == .zero, viewport.width > 0, viewport.height > 0 else { return nil }
        var inverse = RBAffineTransform(paint.transform)
        guard inverse.invert() else { return nil }
        let halfSize = SIMD2(Double(viewport.width) * 0.5, Double(viewport.height) * 0.5)
        matrixX = SIMD2(Float(inverse.x.x * halfSize.x), Float(inverse.x.y * halfSize.x))
        matrixY = SIMD2(Float(inverse.y.x * -halfSize.y), Float(inverse.y.y * -halfSize.y))
        matrixOrigin = SIMD2(
            Float((inverse.x.x * halfSize.x + inverse.origin.x).addingProduct(inverse.y.x, halfSize.y)),
            Float((inverse.x.y * halfSize.x + inverse.origin.y).addingProduct(inverse.y.y, halfSize.y)))
        let size = SIMD2(Float(textureSize.x), Float(textureSize.y))
        let inset = SIMD2(RBFloatMath.reciprocal(size.x) * 0.5, RBFloatMath.reciprocal(size.y) * 0.5)
        let lower = paint.window.origin + inset
        let upper = paint.window.origin + paint.window.size - inset
        var window = SIMD4(lower.x, lower.y, upper.x, upper.y)
        if filtered { window *= SIMD4(size.x, size.y, size.x, size.y) }
        clamp = window

        let sx = Float(2) / Float(viewport.width), sy = Float(-2) / Float(viewport.height)
        let xAxis = SIMD2(rectangle.size.x * sx, -Float.zero)
        let yAxis = SIMD2(Float.zero, rectangle.size.y * sy)
        let origin = SIMD2(Float(-1).addingProduct(rectangle.origin.x, sx),
                           Float(1).addingProduct(rectangle.origin.y, sy))
        let x = matrixX, y = matrixY, o = matrixOrigin
        func vertex(_ u: Float, _ v: Float) -> _Vertex {
            let p = SIMD2(origin.x.addingProduct(v, yAxis.x).addingProduct(u, xAxis.x),
                          origin.y.addingProduct(v, yAxis.y).addingProduct(u, xAxis.y))
            let uv = SIMD2(o.x.addingProduct(p.y, y.x).addingProduct(p.x, x.x),
                           o.y.addingProduct(p.y, y.y).addingProduct(p.x, x.y))
            return _Vertex(position: (p.x, p.y), texcoord: (uv.x, uv.y), color: (1, 1, 1, 1))
        }
        vertices = [vertex(0, 0), vertex(1, 0), vertex(1, 1), vertex(0, 1)]
    }
}
