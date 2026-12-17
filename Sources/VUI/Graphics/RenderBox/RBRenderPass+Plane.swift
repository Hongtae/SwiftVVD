//
//  File: RBRenderPass+Plane.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

extension RBRenderPass {
    // Paint positions are translated before narrowing to Float. Coverage and
    // glyph callers independently round both framebuffer origins first.
    struct PlaneGlobals {
        private let width, height, tx, ty, depth: Float

        init(paint bounds: CGRect, viewport: CGRect, depth: Float) {
            self.init(bounds: bounds, viewport: viewport, depth: depth,
                      x: Float(bounds.minX - viewport.minX),
                      y: Float(bounds.minY - viewport.minY))
        }

        init(coverage bounds: CGRect, viewport: CGRect, depth: Float) {
            self.init(bounds: bounds, viewport: viewport, depth: depth,
                      x: Float(bounds.origin.x) - Float(viewport.minX),
                      y: Float(bounds.origin.y) - Float(viewport.minY))
        }

        private init(bounds: CGRect, viewport: CGRect, depth: Float, x: Float, y: Float) {
            let sx = 2 / Float(viewport.width)
            let sy = -2 / Float(viewport.height)
            self.width = Float(bounds.width) * sx
            self.height = Float(bounds.height) * sy
            self.tx = Float(-1).addingProduct(x, sx)
            self.ty = Float(1).addingProduct(y, sy)
            self.depth = depth
        }

        // Evaluate corners from the same rounded axes and origin as the
        // encoded plane. Converting the far edge separately can change
        // interpolated positions at a discontinuity in a sampled effect.
        func position(_ u: Float, _ v: Float) -> SIMD2<Float> {
            SIMD2(tx.addingProduct(u, width), ty.addingProduct(v, height))
        }

        // The two trailing words belong to the coverage operand. Keep the
        // next command-specific payload at byte 36, including for solid paints.
        func data(coverage: SIMD2<UInt32> = .zero) -> Data {
            let values = (width, -Float.zero, Float.zero, height, tx, ty, depth, coverage.x, coverage.y)
            return withUnsafeBytes(of: values) { Data($0) }
        }
    }

    func resolveSRGBAlpha() -> Bool {
        precondition(outputAttachment == 0)
        guard let bindings = deviceResources.colorTransportBindings else { return false }
        guard let scissor else { return true }
        var firstBank: UInt32 = [.rgba8Unorm_srgb, .bgra8Unorm_srgb].contains(colorFormat) ? 0 : 1
        if colorFormat == .rgba16Float { firstBank = colorSpace == .sRGB ? 2 : 3 }
        let rectangle = CGRect(x: Int(bounds.origin.x), y: Int(bounds.origin.y),
                               width: Int(bounds.size.x), height: Int(bounds.size.y))
        guard append(shader: .taskResolveAlpha,
            vertices: planeVertices(rectangle, transform: pixelToClip, color: SIMD4(repeating: 1)),
            blend: .opaque, constants: withUnsafeBytes(of: &firstBank) { Data($0) },
            state: SIMD2(0x62, 0), bounds: rectangle, scissor: scissor,
            read: 2, write: 2, bindings: bindings) else { return false }
        depth += 1
        return true
    }

    func renderPlane(rect: CGRect, transform: CGAffineTransform, color: SIMD4<Float>,
                     bounds: CGRect, scissor: SIMD4<UInt32>, blend: RBBlendFunction = .normal,
                     rasterViewport: CGRect? = nil) -> Bool {
        let origin = Vector2(CGFloat(Float(rect.minX)), CGFloat(Float(rect.minY))).applying(transform).float2
        let width = CGFloat(Float(rect.width)), height = CGFloat(Float(rect.height))
        let axisX = SIMD2(Float(width * transform.a), Float(width * transform.b))
        let axisY = SIMD2(Float(height * transform.c), Float(height * transform.d))
        func vertex(_ x: Float, _ y: Float) -> _Vertex {
            let clip = (origin.0.addingProduct(y, axisY.x).addingProduct(x, axisX.x),
                        origin.1.addingProduct(y, axisY.y).addingProduct(x, axisX.y))
            let position = rasterViewport.map { RBPrimitiveRaster.position(clip, viewport: viewport, rasterViewport: $0) }
            return _Vertex(position: position ?? clip, texcoord: (0, 0), color: (color.x, color.y, color.z, color.w))
        }
        let opaque = blend == .normal && color.w == 1
        let factors = blend == .normal ? (opaque ? .opaque : colorBlend) :
            blend.colorBlendState(partialCoverage: false)!
        let blendBits = blend == .normal ? blendStateBits(opaque: opaque) : blend.function << 16
        let output: UInt8 = outputAttachment == 2 ? 4 : 2
        let constants = outputAttachment == 0 && !usesScalarColor
            ? withUnsafeBytes(of: color) { Data($0) } : nil
        let shader: _Shader
        if outputAttachment == 2 {
            shader = .layerPlane
        } else if usesScalarColor {
            shader = .planeScalarColor
        } else if blendsThresholdInput && blend == .normal && !opaque {
            shader = .passPlaneSourceOver
        } else {
            shader = .passPlane
        }
        return append(shader: shader,
            vertices: [vertex(0, 0), vertex(1, 0), vertex(1, 1), vertex(0, 1)],
            blend: shader == .passPlaneSourceOver ? .opaque : factors, constants: constants,
            state: SIMD2(2, blendBits), bounds: bounds, scissor: scissor,
            read: opaque ? 0 : output, write: output, depthState: opaque ? .write : .read,
            rasterViewport: rasterViewport)
    }
}
