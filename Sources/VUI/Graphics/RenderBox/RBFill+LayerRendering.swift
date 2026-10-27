//
//  File: RBFill+LayerRendering.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

extension RBFill.Image {
    func layerConstants(window: SIMD4<Float>, alpha: Float16,
                        sourceFormat: PixelFormat, scalarOutput: Bool, coverageIsInverse: Bool = false,
                        noiseOffset: SIMD2<Float> = .zero) -> Data {
        var constants = withUnsafeBytes(of: window) { Data($0) }
        constants.append(withUnsafeBytes(of: SIMD4(repeating: alpha)) { Data($0) })
        let channels: UInt32 = (sourceFormat == .r16Float ? 1 : 0) |
            (scalarOutput ? 2 : 0) | (dithersColor ? 4 : 0) | (coverageIsInverse ? 8 : 0)
        constants.append(withUnsafeBytes(of: channels) { Data($0) })
        constants.append(withUnsafeBytes(of: noiseOffset) { Data($0) })
        return constants
    }

    func renderLayer(in pass: RBRenderPass, source: RBTexture,
                     rectangle: RBRect, filtered: Bool,
                     masked: Bool = false, alpha: Float = 1) -> Bool {
        let linearFloating = pass.colorSpace == .linearSRGB && pass.colorFormat == .rgba16Float &&
            source.texture.pixelFormat == .rgba16Float && !filtered
        guard !usesImageAlpha, tint == SIMD4(repeating: 1),
              pass.colorSpace == .sRGB || linearFloating,
              alpha.isFinite, (0...1).contains(alpha),
              [.rgba8Unorm, .bgra8Unorm, .rgba16Float, .r16Float].contains(source.texture.pixelFormat),
              let draw = RBLayerImageDraw(paint: self,
                textureSize: SIMD2(Int32(source.texture.width), Int32(source.texture.height)),
                viewport: pass.viewport, rectangle: rectangle, filtered: filtered) else { return false }
        guard let scissor = pass.scissor else { return true }
        guard let bindings = pass.imageBindings(source.texture, pixelCoordinates: filtered,
            nearest: !filtered, transport: pass.deviceResources.gradientNoiseBuffer)
        else { return false }
        let opacity = Float16(alpha)
        // A floating child already contains linear color. Keep its sampling
        // domain through receiving; opacity still applies after sampling.
        let flags: UInt32 = (filtered ? 25 : linearFloating ? 1 : 17) |
            (opacity == 1 ? 0 : 1024) | (dithersColor ? 1 << 13 : 0)
        let identifier = pass.frame.textureID(source)
        // The transient Image keeps its white source tint. Receiving opacity
        // is narrowed once and applied after either sampling path.
        let constants = layerConstants(window: draw.clamp, alpha: opacity,
            sourceFormat: source.texture.pixelFormat, scalarOutput: pass.usesScalarColor)
        let attachment: UInt8 = pass.outputAttachment == 2 ? 4 : 2
        return pass.append(shader: masked ? (filtered ? .layerImageFilteredMasked : .layerImageMasked) :
                filtered ? .layerImageFiltered : .layerImage,
            vertices: draw.vertices, blend: pass.colorBlend,
            constants: constants, state: SIMD2(7 | 1 << 6 | 1 << 10 | flags << 16,
                pass.blendStateBits(opaque: false) | (masked ? 1 << 14 : 0)),
            bounds: rectangle.cgRect, scissor: scissor, read: attachment | (masked ? 1 : 0),
            write: attachment, bindings: bindings,
            textures: [.init(identifier: identifier, state: filtered ? 5 : 1)])
    }
}
