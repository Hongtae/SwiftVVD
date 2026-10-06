//
//  File: RBFill+LayerRendering.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

extension RBFill.Image {
    func renderLayer(in pass: RBRenderPass, source: RBTexture,
                     rectangle: RBRect, filtered: Bool,
                     masked: Bool = false, alpha: Float = 1) -> Bool {
        guard !usesImageAlpha, tint == SIMD4(repeating: 1), pass.colorSpace == .sRGB,
              alpha.isFinite, (0...1).contains(alpha), !filtered || alpha == 1,
              !masked || !filtered,
              [.rgba8Unorm, .bgra8Unorm, .rgba16Float, .r16Float].contains(source.texture.pixelFormat),
              let draw = RBLayerImageDraw(paint: self,
                textureSize: SIMD2(Int32(source.texture.width), Int32(source.texture.height)),
                viewport: pass.viewport, rectangle: rectangle, filtered: filtered) else { return false }
        guard let scissor = pass.scissor else { return true }
        guard let bindings = pass.imageBindings(source.texture, pixelCoordinates: filtered, nearest: !filtered)
        else { return false }
        let opacity = Float16(alpha)
        let flags: UInt32 = (filtered ? 25 : 17) | (opacity == 1 ? 0 : 1024)
        let identifier = pass.frame.textureID(source)
        var constants = withUnsafeBytes(of: draw.clamp) { Data($0) }
        if !filtered {
            // The transient Image keeps its white source tint. Receiving
            // opacity is narrowed once and applied after texture sampling.
            constants.append(withUnsafeBytes(of: SIMD4(repeating: opacity)) { Data($0) })
        }
        let channels: UInt32 = (source.texture.pixelFormat == .r16Float ? 1 : 0) | (pass.usesScalarColor ? 2 : 0)
        constants.append(withUnsafeBytes(of: channels) { Data($0) })
        let attachment: UInt8 = pass.outputAttachment == 2 ? 4 : 2
        return pass.append(shader: masked ? .layerImageMasked : filtered ? .layerImageFiltered : .layerImage,
            vertices: draw.vertices, blend: pass.colorBlend,
            constants: constants, state: SIMD2(7 | 1 << 6 | 1 << 10 | flags << 16,
                pass.blendStateBits(opaque: false) | (masked ? 1 << 14 : 0)),
            bounds: rectangle.cgRect, scissor: scissor, read: attachment | (masked ? 1 : 0),
            write: attachment, bindings: bindings,
            textures: [.init(identifier: identifier, state: filtered ? 5 : 1)])
    }
}
