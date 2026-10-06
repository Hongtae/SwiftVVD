//
//  File: RBRenderPass+Plane.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

extension RBRenderPass {
    func renderPlane(rect: CGRect, transform: CGAffineTransform, color: SIMD4<Float>,
                     bounds: CGRect, scissor: SIMD4<UInt32>) -> Bool {
        let origin = Vector2(CGFloat(Float(rect.minX)), CGFloat(Float(rect.minY))).applying(transform).float2
        let width = CGFloat(Float(rect.width)), height = CGFloat(Float(rect.height))
        let axisX = SIMD2(Float(width * transform.a), Float(width * transform.b))
        let axisY = SIMD2(Float(height * transform.c), Float(height * transform.d))
        func vertex(_ x: Float, _ y: Float) -> _Vertex {
            _Vertex(position: (origin.0.addingProduct(y, axisY.x).addingProduct(x, axisX.x),
                               origin.1.addingProduct(y, axisY.y).addingProduct(x, axisX.y)),
                    texcoord: (0, 0), color: (color.x, color.y, color.z, color.w))
        }
        let opaque = color.w == 1
        let output: UInt8 = outputAttachment == 2 ? 4 : 2
        return append(shader: outputAttachment == 2 ? .layerPlane : usesScalarColor ? .planeScalarColor : .passPlane,
            vertices: [vertex(0, 0), vertex(1, 0), vertex(1, 1), vertex(0, 1)],
            blend: opaque ? .opaque : colorBlend,
            state: SIMD2(2, blendStateBits(opaque: opaque)), bounds: bounds, scissor: scissor,
            read: opaque ? 0 : output, write: output, depthState: opaque ? .write : .read)
    }
}
