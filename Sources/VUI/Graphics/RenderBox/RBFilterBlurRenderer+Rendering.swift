//
//  File: RBFilterBlurRenderer+Rendering.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

extension RBFilter.BlurRenderer: RBFilter.MultipassRenderer {
    func render(_ state: RBDisplayList.RenderState, in pass: RBRenderPass,
                index: Int, origin: SIMD2<Int32>, source: Texture,
                sourceOrigin: SIMD2<Int32>, flags: UInt32) -> Bool? {
        // Reduction and nondefault quality modes require separate sampling
        // and attachment preparation. This executor admits ordinary axes only.
        precondition(flags == 0 && scale == SIMD2(repeating: 1) && remaining == 1)
        precondition(variance.x.isFinite && variance.y.isFinite &&
                     variance.x >= 0 && variance.y >= 0 &&
                     variance.x <= varianceLimit && variance.y <= varianceLimit)
        guard let step = nextPass() else {
            preconditionFailure("A completed blur renderer cannot encode another pass.")
        }
        precondition(step.resampling == 0 && step.size == size)
        struct Globals {
            var offsets0: SIMD4<Float>
            var offsets1: SIMD4<Float>
            var weights0: SIMD4<Float>
            var weights1: SIMD4<Float>
            var sampleOffset: SIMD2<Float>
            var sourceMinimum: SIMD2<Float>
            var sourceMaximum: SIMD2<Float>
            var direction: SIMD2<Float>
            var pairCount: UInt32
        }
        let sourceOffset = SIMD2(Float(sourceOrigin.x), Float(sourceOrigin.y))
        let globals = Globals(offsets0: step.kernel.offsets.lowHalf,
            offsets1: step.kernel.offsets.highHalf, weights0: step.kernel.weights.lowHalf,
            weights1: step.kernel.weights.highHalf,
            sampleOffset: sourceOffset - SIMD2(Float(origin.x), Float(origin.y)),
            sourceMinimum: sourceOffset + SIMD2(repeating: 0.5) + sourceMinimum,
            sourceMaximum: sourceOffset - SIMD2(repeating: 0.5) + sourceMaximum,
            direction: step.axis == 0 ? SIMD2(1, 0) : SIMD2(0, 1),
            pairCount: step.kernel.pairCount)
        pass.bounds = RBBounds(origin: origin, size: SIMD2(Int32(size.x), Int32(size.y)))
        guard let scissor = pass.scissor else { return step.completes }
        let rectangle = CGRect(x: Int(origin.x), y: Int(origin.y), width: size.x, height: size.y)
        guard let bindings = pass.imageBindings(source, pixelCoordinates: true) else { return nil }
        let encoded = withUnsafeBytes(of: globals) { constants in
            pass.append(shader: .taskBlur,
                vertices: pass.planeVertices(rectangle, transform: pass.pixelToClip,
                                              color: SIMD4(repeating: 1)),
                blend: .opaque, constants: Data(constants),
                state: SIMD2(30, pass.blendStateBits(opaque: true) | step.kernel.kind << 16),
                bounds: rectangle, scissor: scissor, read: 0, write: 2, bindings: bindings)
        }
        return encoded ? step.completes : nil
    }
}
