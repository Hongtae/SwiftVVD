//
//  File: RBFill+MaskRendering.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

extension RBFill.Image {
    func renderMask(in pass: RBRenderPass, rectangle: CGRect, filtered: Bool = false,
                    inverse: Bool, first: Bool) -> Bool {
        guard usesImageAlpha, let texture = image.texture, texture.pixelFormat == .r16Float,
              let scissor = pass.scissor else { return false }
        if filtered {
            guard let draw = RBLayerImageDraw(paint: self,
                textureSize: SIMD2(Int32(texture.width), Int32(texture.height)),
                viewport: pass.viewport, rectangle: RBRect(rectangle), filtered: true),
                  let bindings = pass.imageBindings(texture, pixelCoordinates: true,
                    transport: pass.deviceResources.gradientNoiseBuffer) else { return false }
            let alpha = Float16(prepareTint(in: pass.colorSpace).w)
            var constants = layerConstants(window: draw.clamp, alpha: alpha,
                sourceFormat: texture.pixelFormat, scalarOutput: false, coverageIsInverse: inverse)
            if pass.clipDepthState == .write {
                withUnsafeBytes(of: pass.depth) { constants.append(contentsOf: $0) }
            }
            let blend = first ? BlendState(sourceBlendFactor: .one, destinationBlendFactor: .zero,
                                          blendOperation: .add) : .multiply
            return pass.append(shader: pass.clipDepthState == .write ? .imageMaskFilteredCoverageDepth : .imageMaskFilteredCoverage,
                vertices: draw.vertices, blend: blend, constants: constants,
                state: SIMD2(4, UInt32(inverse ? (first ? 21 : 22) : (first ? 19 : 20)) << 16),
                bounds: rectangle, scissor: scissor, read: first ? 0 : 1, write: 1,
                bindings: bindings, depthState: pass.clipDepthState)
        }
        guard let draw = RBImageMaskDraw(transform: transform, window: window, tint: prepareTint(in: pass.colorSpace),
            textureSize: SIMD2(Int32(texture.width), Int32(texture.height)),
            viewport: pass.viewport, rectangle: rectangle),
              let bindings = pass.imageBindings(texture) else { return false }
        let values = (draw.clamp.x, draw.clamp.y, draw.clamp.z, draw.clamp.w, UInt32(inverse ? 1 : 0))
        var constants = withUnsafeBytes(of: values) { Data($0) }
        if pass.clipDepthState == .write {
            withUnsafeBytes(of: pass.depth) { constants.append(contentsOf: $0) }
        }
        let blend = first ? BlendState(sourceBlendFactor: .one, destinationBlendFactor: .zero,
                                      blendOperation: .add) : .multiply
        return pass.append(shader: pass.clipDepthState == .write ? .imageMaskCoverageDepth : .imageMaskCoverage, vertices: draw.vertices, blend: blend,
            constants: constants, state: SIMD2(4, UInt32(inverse ? (first ? 21 : 22) : (first ? 19 : 20)) << 16),
            bounds: rectangle, scissor: scissor, read: first ? 0 : 1, write: 1, bindings: bindings, depthState: pass.clipDepthState)
    }
}
