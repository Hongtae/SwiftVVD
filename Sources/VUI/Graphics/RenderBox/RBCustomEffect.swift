//
//  File: RBCustomEffect.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

struct RBCustomEffect: RBLayerEffectValue {
    let closure: RBCustomShader.Closure
    var layer: RBDisplayList.Layer?
    var border: SIMD2<Float>
    var layerBorder: SIMD2<Float>
    var transform: CGAffineTransform
    var rect: RBRect
    let options: Shader.Options

    static var ownsResources: Bool { true }
    var permitsAlphaOnlyInput: Bool { options.contains(.distortionFilter) }
    var needsZeroAlpha: Bool { false }
    var canRenderPrepared: Bool {
        layer == nil && rect == RBRect(.zero) &&
            options.subtracting(.distortionFilter).isEmpty &&
            RBDisplayList.Style.isFiniteInvertible(transform) &&
            border.x.isFinite && border.y.isFinite
    }

    func copy(using builder: RBDisplayList.Builder) -> Self {
        var copy = self
        copy.layer = layer?.copy(using: builder)
        return copy
    }

    mutating func destroy() {
        let child = layer
        layer = nil
        child?.destroy()
    }

    mutating func applyTransform(_ basis: RBDisplayList.CachedTransform) {
        border = Self.transformBorder(border, by: basis.clipTransform)
        layerBorder = Self.transformBorder(layerBorder, by: basis.clipTransform)
        transform = basis.transformCTM(transform)
        layer?.applyTransform(basis)
    }

    static func transformBorder(_ border: SIMD2<Float>, by transform: CGAffineTransform) -> SIMD2<Float> {
        if transform.a == 1 && transform.d == 1 && transform.b == 0 && transform.c == 0 { return border }
        return SIMD2(Float(abs(Double(border.x) * transform.a) + abs(Double(border.y) * transform.c)),
                     Float(abs(Double(border.x) * transform.b) + abs(Double(border.y) * transform.d)))
    }

    func roi(_ bounds: inout RBRect) {
        bounds.outset(by: SIMD2(abs(border.x), abs(border.y)))
    }

    func dod(_ bounds: inout RBRect) {
        roi(&bounds)
        if let layer, !options.contains(.ignoresSecondaryDOD) {
            var child = RBRect(layer.boundingRect)
            child.outset(by: SIMD2(abs(layerBorder.x), abs(layerBorder.y)))
            bounds.formUnion(child)
        }
    }

    func prepare(_ state: RBDisplayList.RenderState) -> Bool {
        guard canRenderPrepared else { return false }
        state.prepareCustomImages(closure, for: closure)
        return true
    }

    func render(_ state: RBDisplayList.RenderState, in pass: RBRenderPass,
                source: RBTexture, transform textureTransform: CGAffineTransform, window: RBRect,
                bounds: RBRect, filtered: Bool, masked: Bool, alpha: Float,
                offset: SIMD2<Int32>, blend: RBBlendFunction) -> Bool {
        guard canRenderPrepared, !filtered, let params = state.params else { return false }
        let receiving = transform.concatenating(CGAffineTransform(
            translationX: CGFloat(offset.x), y: CGFloat(offset.y)))
        let plane = CGAffineTransform(a: pass.viewport.width * 0.5, b: 0,
            c: 0, d: -pass.viewport.height * 0.5, tx: pass.viewport.midX, ty: pass.viewport.midY)
        let position = plane.concatenating(receiving.inverted())
        let input = receiving.concatenating(textureTransform.inverted())
        let halfTexel = SIMD2(RBFloatMath.reciprocal(Float(source.texture.width)),
                             RBFloatMath.reciprocal(Float(source.texture.height))) * 0.5
        let context = RBShader.DrawingContext(vectors: [
            SIMD2(Float(position.a), Float(position.b)), SIMD2(Float(position.c), Float(position.d)),
            SIMD2(Float(position.tx), Float(position.ty)),
            SIMD2(Float(input.a), Float(input.b)), SIMD2(Float(input.c), Float(input.d)),
            SIMD2(Float(input.tx), Float(input.ty)),
            window.origin + halfTexel, (window.origin - halfTexel) + window.size
        ])
        let clip = blend.clipMode
        var rectangle = bounds
        dod(&rectangle)
        rectangle.intersect(pass.bounds.rect)
        let blendState: BlendState = clip == nil ? pass.colorBlend :
            blend.clipFirst == true ? .opaque : .multiply
        let vertices = pass.planeVertices(rectangle.cgRect, transform: pass.pixelToClip,
            color: SIMD4(repeating: 1)).map { vertex in
                var vertex = vertex
                let x = vertex.position.0, y = vertex.position.1
                let px = context.vectors[2].x.addingProduct(y, context.vectors[1].x).addingProduct(x, context.vectors[0].x)
                let py = context.vectors[2].y.addingProduct(y, context.vectors[1].y).addingProduct(x, context.vectors[0].y)
                vertex.color = (0, 0, px, py)
                return vertex
            }
        return pass.frame.recordCustomShader(.init(
            target: .task(pass),
            deviceResources: params.deviceResources,
            uploadBufferArena: params.uploadBufferArena,
            paint: .init(
                closure: closure,
                dithersColor: options.contains(.dithersColor),
                usage: permitsAlphaOnlyInput ? .distortionEffect : .layerEffect,
                preparedImages: state.preparedCustomImages(for: closure)),
            geometry: .init(
                boundingRect: rectangle.cgRect,
                vertices: vertices,
                drawingContext: context,
                primitiveIndexDraws: pass.device.primitiveIndexDraws(hasInnerMesh: false)),
            taskAlpha: Float16(alpha),
            taskMasked: masked,
            effectBlend: blend,
            sourceTexture: source.texture,
            sourceResource: source,
            stencil: .ignore,
            blendState: blendState)).handled
    }
}
