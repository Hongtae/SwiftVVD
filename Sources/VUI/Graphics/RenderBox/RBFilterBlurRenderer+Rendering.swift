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
                index: Int, origin: SIMD2<Int32>, source: RBTexture,
                sourceOrigin: SIMD2<Int32>, flags: UInt32) -> Bool? {
        precondition(flags == 0)
        precondition(variance.x.isFinite && variance.y.isFinite)
        // Reduction updates the renderer for the next operation. The current
        // sampling pass still consumes the previous source's complete extent.
        let minimum = sourceMinimum
        let maximum = sourceMaximum
        guard let step = nextPass() else {
            preconditionFailure("A completed blur renderer cannot encode another pass.")
        }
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
            var sourceOptions: UInt32
        }
        let sourceOffset = SIMD2(Float(sourceOrigin.x), Float(sourceOrigin.y))
        let sourceOptions: UInt32 =
            ([.rgba8Unorm, .bgra8Unorm].contains(source.texture.pixelFormat) ? 1 :
                [.rgba8Unorm_srgb, .bgra8Unorm_srgb].contains(source.texture.pixelFormat) ? 2 : 0) |
                ([.rgba8Unorm_srgb, .bgra8Unorm_srgb].contains(pass.colorFormat) ? 4 : 0) |
                (pass.colorFormat == .r16Float ? 16 : 0)
        let shader: _Shader
        let constants: Data
        let kind: UInt32
        if step.resampling == 0 {
            let storesUNorm8 = pass.colorFormat == .rgba8Unorm || pass.colorFormat == .bgra8Unorm
            let globals = Globals(offsets0: step.kernel.offsets.lowHalf,
                offsets1: step.kernel.offsets.highHalf, weights0: step.kernel.weights.lowHalf,
                weights1: step.kernel.weights.highHalf,
                sampleOffset: sourceOffset - SIMD2(Float(origin.x), Float(origin.y)),
                sourceMinimum: sourceOffset + SIMD2(repeating: 0.5) + minimum,
                sourceMaximum: sourceOffset - SIMD2(repeating: 0.5) + maximum,
                direction: step.axis == 0 ? SIMD2(1, 0) : SIMD2(0, 1),
                pairCount: step.kernel.pairCount,
                // Opaque normalization belongs to the final Y operation,
                // before a remaining upscale samples its result.
                sourceOptions: sourceOptions | (opaque && remaining == 0 ? 8 : 0) | (storesUNorm8 ? 32 : 0))
            constants = withUnsafeBytes(of: globals) { Data($0) }
            shader = .taskBlur
            kind = step.kernel.kind
        } else {
            struct ResampleGlobals {
                var sampleScale: Float
                var sourceOptions: UInt32
                var sampleOffset: SIMD2<Float>
                var sourceMinimum: SIMD2<Float>
                var sourceMaximum: SIMD2<Float>
            }
            let globals = ResampleGlobals(sampleScale: step.sampleScale,
                sourceOptions: sourceOptions | (step.resampling == 2 ? 8 : 0),
                sampleOffset: SIMD2(
                    sourceOffset.x.addingProduct(-Float(origin.x), step.sampleScale),
                    sourceOffset.y.addingProduct(-Float(origin.y), step.sampleScale)),
                sourceMinimum: sourceOffset + SIMD2(repeating: 0.5) + minimum,
                sourceMaximum: sourceOffset - SIMD2(repeating: 0.5) + maximum)
            constants = withUnsafeBytes(of: globals) { Data($0) }
            shader = .taskBlurResample
            kind = step.resampling
        }
        pass.bounds = RBBounds(origin: origin, size: SIMD2(Int32(step.size.x), Int32(step.size.y)))
        guard let scissor = pass.scissor else { return step.completes }
        let rectangle = CGRect(x: Int(origin.x), y: Int(origin.y), width: step.size.x, height: step.size.y)
        let resources = pass.deviceResources
        guard sourceOptions & 6 == 0 || resources.srgbTransportBuffer != nil else { return nil }
        let transport = resources.srgbTransportBuffer ?? resources.colorTransferBuffer ?? resources.gradientNoiseBuffer
        guard let bindings = pass.imageBindings(source.texture, pixelCoordinates: true,
                                                transport: transport) else { return nil }
        let sourceID = pass.device.withQueueContext { pass.frame.textureID(source) }
        let encoded = pass.append(shader: shader,
            vertices: pass.planeVertices(rectangle, transform: pass.pixelToClip,
                                      color: SIMD4(repeating: 1)),
            blend: .opaque, constants: constants,
            state: SIMD2(30, pass.blendStateBits(opaque: true) | kind << 16),
            bounds: rectangle, scissor: scissor, read: 0, write: 2, bindings: bindings,
            textures: [.init(identifier: sourceID, state: 0)])
        return encoded ? step.completes : nil
    }
}
