//
//  File: RBAlphaThresholdEffect.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

struct RBAlphaThresholdEffect {
    let minimum: Float
    let maximum: Float
    let color: RecordedColor
    let channel: UInt8 = 3

    var scale: Float { maximum == .infinity ? 1 : 1 / (max(minimum, maximum) - minimum) }
    var bias: Float { -minimum * scale }

    func bounds(_ bounds: CGRect) -> CGRect {
        guard minimum < maximum else { return .null }
        return minimum < 0 ? .infinite : bounds
    }

    func renderInline(in pass: RBRenderPass,
                      bounds: CGRect,
                      scissor: SIMD4<UInt32>?) -> Bool {
        precondition(pass.outputAttachment == 2)
        return render(in: pass, bounds: bounds, scissor: scissor, shader: .layerThreshold)
    }

    private func render(in pass: RBRenderPass, bounds: CGRect,
                        scissor: SIMD4<UInt32>?, shader: _Shader) -> Bool {
        let rgba = color.components
        let alpha = Float(Float16(rgba.w))
        let tint = SIMD4(
            Float(Float16(Float(Float16(rgba.x)) * alpha)),
            Float(Float16(Float(Float16(rgba.y)) * alpha)),
            Float(Float16(Float(Float16(rgba.z)) * alpha)), alpha)
        let sourceChannel: UInt32 = pass.usesScalarColor ? 0 : UInt32(channel)
        let constants = (tint, scale, bias,
                         UInt32(maximum == .infinity ? 1 : 0),
                         sourceChannel | (pass.usesScalarColor ? 4 : 0))
        let data = withUnsafeBytes(of: constants) { Data($0) }
        return pass.append(
            shader: shader,
            vertices: pass.planeVertices(bounds, transform: pass.pixelToClip,
                                         color: SIMD4(repeating: 1)),
            blend: .opaque, constants: data,
            state: SIMD2(36 | sourceChannel << 6 | (maximum == .infinity ? 512 : 0),
                         pass.blendStateBits(opaque: true)),
            bounds: bounds, scissor: scissor, read: pass.outputAttachment == 2 ? 4 : 2,
            write: pass.outputAttachment == 2 ? 4 : 2)
    }
}

extension RBAlphaThresholdEffect: RBLayerEffectValue {
    var needsZeroAlpha: Bool { minimum <= 0 }

    func render(_ state: RBDisplayList.RenderState, in pass: RBRenderPass,
                source: RBTexture, transform: CGAffineTransform, window: RBRect,
                bounds: RBRect, filtered: Bool, masked: Bool, alpha: Float,
                offset: SIMD2<Int32>, blend: RBBlendFunction) -> Bool {
        precondition(canRenderPrepared && pass.colorSpace == .sRGB)
        let rectangle = minimum > 0 ? bounds : pass.bounds.rect
        let paint = RBFill.Image(image: GraphicsImage(texture: source.texture, scale: 1),
            transform: transform, tint: SIMD4(repeating: 1), usesImageAlpha: false)
        guard let draw = RBLayerImageDraw(paint: paint,
            textureSize: SIMD2(Int32(source.texture.width), Int32(source.texture.height)),
            viewport: pass.viewport, rectangle: rectangle, filtered: false),
              let bindings = pass.imageBindings(source.texture, nearest: !filtered) else { return false }
        guard let scissor = pass.scissor else { return true }
        // The receiving alpha is part of the color before premultiplication.
        // Multiplying the prepared color later would introduce another rounding.
        let rgba = color.components
        let opacity = Float(Float16(rgba.w) * Float16(alpha))
        let tint = SIMD4(Float(Float16(rgba.x * opacity)), Float(Float16(rgba.y * opacity)),
                         Float(Float16(rgba.z * opacity)), opacity)
        let end = window.origin + window.size
        let sourceChannel: UInt32 = source.texture.pixelFormat == .r16Float ? 0 : UInt32(channel)
        let constants = (SIMD4(window.origin.x, window.origin.y, end.x, end.y), tint,
                         scale, bias, UInt32(maximum == .infinity ? 1 : 0),
                         sourceChannel | (pass.usesScalarColor ? 4 : 0))
        let attachment: UInt8 = pass.outputAttachment == 2 ? 4 : 2
        return pass.append(shader: masked ? .textureThresholdMasked : .textureThreshold, vertices: draw.vertices, blend: pass.colorBlend,
            constants: withUnsafeBytes(of: constants) { Data($0) },
            state: SIMD2(4132 | sourceChannel << 6 | (maximum == .infinity ? 512 : 0),
                         pass.blendStateBits(opaque: false) | (masked ? 1 << 14 : 0)),
            bounds: rectangle.cgRect, scissor: scissor, read: attachment | (masked ? 1 : 0),
            write: attachment, bindings: bindings,
            textures: [.init(identifier: pass.frame.textureID(source), state: filtered ? 0 : 1)])
    }
}

extension RBAlphaThresholdEffect: RBLayerFilterValue {
    func canDiscardColor(_ remove: inout Bool) -> Bool { channel == 3 }
    var canRenderPrepared: Bool {
        minimum.isFinite && (maximum.isFinite || maximum == .infinity) && minimum < maximum &&
            scale.isFinite && bias.isFinite && color.colorSpace == .sRGB &&
            color.components.indices.allSatisfy { color.components[$0].isFinite && (0...1).contains(color.components[$0]) }
    }
    var canRenderInline: Bool { true }
    var commutesWithClip: Bool { true }
    var commutesWithScale: Bool { false }
    func copy() -> Self { self }
    func prepare(_ state: RBDisplayList.RenderState) -> Bool { true }
    mutating func append(_ other: Self) -> Bool { false }
    mutating func applyTransform(_ transform: RBDisplayList.CachedTransform) {}
    func adjustROI(_ bounds: inout RBRect) {}
    func roi(_ bounds: inout RBRect) {}
    func dod(_ bounds: inout RBRect) {
        if !(minimum < maximum) { bounds = RBRect(.zero) }
        else if minimum < 0 { bounds = .infinite }
    }
    func render(_ state: RBDisplayList.RenderState, in pass: RBRenderPass,
                group: RBFilter.RenderGroup, offset: SIMD2<Int32>) -> Bool {
        precondition(canRenderPrepared && pass.colorSpace == .sRGB)
        return render(in: pass, bounds: pass.bounds.rect.cgRect, scissor: pass.scissor, shader: .taskThreshold)
    }
    func executionStyle(bounds: CGRect, using builder: RBDisplayList.Builder) -> RBDisplayList.Style {
        let style = RBDisplayList.AlphaThresholdStyle(builder: builder, effect: self,
            transform: .identity, hasClip: false, filterOptions: [])
        style.clipBoundingRect = bounds
        return style
    }
}
