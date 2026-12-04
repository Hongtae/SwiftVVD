//
//  File: RBRenderPass+Layer.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

extension RBRenderPass {
    // This admission has one hard plane, one inline filter and source-over
    // composition. Preparation for other layer kinds selects their own path.
    func renderThresholdLayer(rect: CGRect,
                              color: SIMD4<Float>,
                              transform: CGAffineTransform,
                              inputBounds: CGRect,
                              outputBounds: CGRect,
                              effect: RBAlphaThresholdEffect,
                              opacity: Float16) -> Bool {
        precondition(outputAttachment == 0)
        let scissor = effect.minimum < 0 ? nil : SIMD4(
            UInt32(outputBounds.minX), UInt32(outputBounds.minY),
            UInt32(outputBounds.width), UInt32(outputBounds.height))
        pushLayer()
        // Failure must not leave the receiving pass targeting its layer.
        defer {
            if outputAttachment != 0 { popLayer() }
        }
        let opaque = color.w == 1
        let vertices = planeVertices(rect, transform: transform, color: color)
        let predecessor = scissor == nil
            ? RBThresholdNeighborCoverage.Plane(vertices: vertices, viewport: viewport, scissor: nil)
            : nil
        guard append(
            shader: .layerPlane,
            vertices: vertices,
            blend: opaque ? .opaque : .premultipliedAlphaBlend,
            state: SIMD2(1090, blendStateBits(opaque: opaque)),
            bounds: inputBounds, scissor: scissor,
            read: opaque ? 0 : 4, write: 4),
              effect.renderInline(in: self, bounds: outputBounds,
                                  scissor: scissor, predecessor: predecessor) else { return false }
        // Filters consume the accumulated layer before the end spill switches
        // its output back to the receiving attachment.
        popLayer()
        return append(
            shader: .layerSpill,
            vertices: planeVertices(outputBounds, transform: pixelToClip,
                                    color: SIMD4(repeating: Float(opacity))),
            blend: .premultipliedAlphaBlend,
            state: SIMD2(35, blendStateBits(opaque: false)),
            bounds: outputBounds, scissor: scissor, read: 6, write: 2)
    }

    var pixelToClip: CGAffineTransform {
        CGAffineTransform(a: 2 / viewport.width, b: 0, c: 0,
                          d: -2 / viewport.height,
                          tx: -1 - 2 * viewport.minX / viewport.width,
                          ty: 1 + 2 * viewport.minY / viewport.height)
    }

    func planeVertices(_ rect: CGRect,
                       transform: CGAffineTransform,
                       color: SIMD4<Float>) -> [_Vertex] {
        func vertex(_ x: CGFloat, _ y: CGFloat) -> _Vertex {
            _Vertex(position: Vector2(x, y).applying(transform).float2,
                    texcoord: (0, 0),
                    color: (color.x, color.y, color.z, color.w))
        }
        return [vertex(rect.minX, rect.minY), vertex(rect.maxX, rect.minY),
                vertex(rect.maxX, rect.maxY), vertex(rect.minX, rect.maxY)]
    }
}
