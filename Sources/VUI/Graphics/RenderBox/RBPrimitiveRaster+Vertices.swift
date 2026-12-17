//
//  File: RBPrimitiveRaster+Vertices.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

extension RBPrimitiveRaster {
    // Paint receives the unsnapped position. Each consumer can then move
    // its submitted vertex to the raster grid without shifting the paint.
    struct VertexBasis {
        private let origin: SIMD2<Float>
        private let axisX: SIMD2<Float>
        private let axisY: SIMD2<Float>

        // The frame and scale operands belong to the caller. Some paints
        // use the minimum corner and others retain the signed frame origin.
        init(origin: CGPoint, size: CGSize, pixelTransform matrix: CGAffineTransform,
             viewport: CGRect, scale: SIMD2<Float>) {
            let x = Float(matrix.tx.addingProduct(matrix.a, origin.x)
                .addingProduct(matrix.c, origin.y)) - Float(viewport.minX)
            let y = Float(matrix.ty.addingProduct(matrix.b, origin.x)
                .addingProduct(matrix.d, origin.y)) - Float(viewport.minY)
            self.origin = SIMD2(Float(-1).addingProduct(x, scale.x), Float(1).addingProduct(y, scale.y))
            axisX = SIMD2(Float(size.width * matrix.a) * scale.x,
                          Float(size.width * matrix.b) * scale.y)
            axisY = SIMD2(Float(size.height * matrix.c) * scale.x,
                          Float(size.height * matrix.d) * scale.y)
        }

        init(frame: CGRect, clipTransform matrix: CGAffineTransform) {
            let point = Vector2(frame.origin.x, frame.origin.y).applying(matrix).float2
            origin = SIMD2(point.0, point.1)
            axisX = SIMD2(Float(frame.size.width * matrix.a), Float(frame.size.width * matrix.b))
            axisY = SIMD2(Float(frame.size.height * matrix.c), Float(frame.size.height * matrix.d))
        }

        func vertices<Vertex>(
            for lowering: RBCoverage.Primitive.Lowering,
            makeVertex: (SIMD2<Float>, SIMD2<Float>) -> Vertex
        ) -> [Vertex] {
            func corner(_ u: Float, _ v: Float, _ x: Float, _ y: Float) -> Vertex {
                // Apply Y before X, with one rounding per fused operation.
                let point = SIMD2(origin.x.addingProduct(v, axisY.x).addingProduct(u, axisX.x),
                                  origin.y.addingProduct(v, axisY.y).addingProduct(u, axisX.y))
                return makeVertex(point, SIMD2(x, y))
            }
            let insets = lowering.innerInsets
            let width = lowering.unitWidth
            let half = width * 0.5
            // The index strips reference the outer four corners clockwise
            // from the top left, followed by the inner four in the same order.
            var result = [Vertex]()
            result.reserveCapacity(insets == .zero ? 4 : 8)
            result.append(corner(0, 0, -half, -0.5))
            result.append(corner(1, 0, half, -0.5))
            result.append(corner(1, 1, half, 0.5))
            result.append(corner(0, 1, -half, 0.5))
            if insets != .zero {
                result.append(corner(insets.x / width, insets.x,
                                     -half + insets.x, -0.5 + insets.x))
                result.append(corner(1 - insets.y / width, insets.y,
                                     half - insets.y, -0.5 + insets.y))
                result.append(corner(1 - insets.z / width, 1 - insets.z,
                                     half - insets.z, 0.5 - insets.z))
                result.append(corner(insets.w / width, 1 - insets.w,
                                     -half + insets.w, 0.5 - insets.w))
            }
            return result
        }
    }
}
