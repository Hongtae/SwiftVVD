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

    var premultipliedTint: SIMD4<Float> {
        let rgba = color.components
        let alpha = Float(Float16(rgba.w))
        return SIMD4(
            Float(Float16(Float(Float16(rgba.x)) * alpha)),
            Float(Float16(Float(Float16(rgba.y)) * alpha)),
            Float(Float16(Float(Float16(rgba.z)) * alpha)), alpha)
    }

    func bounds(_ bounds: CGRect) -> CGRect {
        guard minimum < maximum else { return .null }
        return minimum < 0 ? .infinite : bounds
    }

    func renderInline(in pass: RBRenderPass,
                      bounds: CGRect,
                      scissor: SIMD4<UInt32>?,
                      predecessor: RBThresholdNeighborCoverage.Plane?) -> Bool {
        precondition(pass.outputAttachment == 2)
        // The clipped single-rectangle source must stay visible to the
        // derivative helper lanes while the filter overwrites its attachment.
        return render(in: pass, bounds: bounds, scissor: scissor, shader: .layerThreshold,
                      isolatesDerivativeQuads: scissor != nil, predecessor: predecessor)
    }

    private func render(in pass: RBRenderPass, bounds: CGRect,
                        scissor: SIMD4<UInt32>?, shader: _Shader,
                        isolatesDerivativeQuads: Bool = false,
                        predecessor: RBThresholdNeighborCoverage.Plane? = nil) -> Bool {
        let sourceChannel: UInt32 = pass.usesScalarColor ? 0 : UInt32(channel)
        let constants = (premultipliedTint, scale, bias,
                         UInt32(maximum == .infinity ? 1 : 0),
                         sourceChannel | (pass.usesScalarColor ? 4 : 0))
        var data = withUnsafeBytes(of: constants) { Data($0) }
        var receivingShader = shader
        var coverageScissor = scissor
        var bindings: ShaderBindingSet?
        let layerOutput = pass.outputAttachment == 2
        let format = layerOutput ? pass.layerFormat : pass.colorFormat
        let plane = layerOutput && shader != .layerThreshold
            ? pass.layerThresholdPredecessor(fullDomain: minimum < 0)
            : predecessor
        // A negative minimum also filters transparent pixels. Use the full
        // pass extent to choose the derivative reads from its single plane.
        let neighborScissor = scissor ?? (shader == .layerThreshold ? pass.scissor : nil)
        if shader == .taskThreshold || shader == .layerThreshold,
           !isolatesDerivativeQuads, sourceChannel == 3,
           [.rgba8Unorm, .bgra8Unorm].contains(format), let scissor = neighborScissor,
           scissor.z > 0 && scissor.w > 0, bounds == CGRect(
              x: Int(scissor.x), y: Int(scissor.y), width: Int(scissor.z), height: Int(scissor.w)),
           let plane {
            let coverage = RBThresholdNeighborCoverage(bounds: scissor, predecessor: plane)
            guard let source = pass.thresholdNeighborBindings(coverage) else { return false }
            let tiles = SIMD4(coverage.origin.x, coverage.origin.y, coverage.width, UInt32(0))
            withUnsafeBytes(of: (scissor, tiles)) { data.append(contentsOf: $0) }
            receivingShader = .taskThresholdNeighbors
            coverageScissor = scissor
            bindings = source
        }
        let state = SIMD2(36 | sourceChannel << 6 | (maximum == .infinity ? 512 : 0),
                          pass.blendStateBits(opaque: true))
        let attachment: UInt8 = pass.outputAttachment == 2 ? 4 : 2
        func append(_ vertices: [_Vertex], bounds: CGRect, scissor: SIMD4<UInt32>?,
                    viewport: CGRect? = nil) -> Bool {
            pass.append(shader: receivingShader, vertices: vertices, blend: .opaque, constants: data,
                        state: state, bounds: bounds, scissor: scissor, read: attachment,
                        write: attachment, bindings: bindings, rasterViewport: viewport)
        }
        guard isolatesDerivativeQuads || receivingShader == .taskThresholdNeighbors else {
            return append(pass.planeVertices(bounds, transform: pass.pixelToClip,
                                             color: SIMD4(repeating: 1)), bounds: bounds, scissor: scissor)
        }
        guard let scissor = coverageScissor, scissor.z > 0, scissor.w > 0 else { return true }

        // The threshold reads and overwrites its attachment. A second triangle
        // can see the first triangle's output in its derivative helper lanes.
        // Keep each 2x2 pixel quad on one unclipped triangle.
        let tileSize = 2048 // A doubled tile fits the guaranteed 4096-pixel viewport.
        let left = Int(scissor.x), top = Int(scissor.y)
        let right = left + Int(scissor.z), bottom = top + Int(scissor.w)
        for y in stride(from: top / tileSize * tileSize, to: bottom, by: tileSize) {
            for x in stride(from: left / tileSize * tileSize, to: right, by: tileSize) {
                let x0 = max(left, x), y0 = max(top, y)
                let x1 = min(right, x + tileSize), y1 = min(bottom, y + tileSize)
                let width = x1 - x0, height = y1 - y0
                // Beyond the first tile, extend toward the attachment origin
                // so the raster viewport stays within supported coordinates.
                let viewport = CGRect(x: x == 0 ? x0 : x0 - width,
                                      y: y == 0 ? y0 : y0 - height,
                                      width: 2 * width, height: 2 * height)
                let sx: Float = x == 0 ? -1 : 1
                let sy: Float = y == 0 ? 1 : -1
                func vertex(_ x: Float, _ y: Float) -> _Vertex {
                    _Vertex(position: (x, y), texcoord: (0, 0), color: (1, 1, 1, 1))
                }
                let last = vertex(sx, -sy)
                let vertices = [vertex(sx, sy), vertex(-sx, sy), last, last]
                let tile = SIMD4(UInt32(x0), UInt32(y0), UInt32(width), UInt32(height))
                let region = CGRect(x: x0, y: y0, width: width, height: height)
                guard append(vertices, bounds: region, scissor: tile, viewport: viewport) else { return false }
            }
        }
        return true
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
        // Threshold derivatives need the original plane or completed filter
        // values. A single triangle keeps the helper reads on that input.
        let task = state.context?.pointee.task
        let filter = group.currentFilter?.takeUnretainedValue()
        let readsCompletedPass = filter != nil && task?.pendingFilter === filter && task?.layer.firstFilter !== filter
        let readsOwnPrimitives = filter != nil && task?.layer.firstFilter === filter &&
            (task?.hasHardRectangleThresholdInput == true ||
             task?.layer.hasSingleSmoothEllipseThreshold == true)
        let predecessor = filter != nil && task?.layer.firstFilter === filter
            ? task?.thresholdPredecessor : nil
        return render(in: pass, bounds: pass.bounds.rect.cgRect, scissor: pass.scissor,
                      shader: .taskThreshold,
                      isolatesDerivativeQuads: readsCompletedPass || group.isolatesThresholdDerivativeQuads ||
                          readsOwnPrimitives, predecessor: predecessor)
    }
    func executionStyle(bounds: CGRect, using builder: RBDisplayList.Builder) -> RBDisplayList.Style {
        let style = RBDisplayList.AlphaThresholdStyle(builder: builder, effect: self,
            transform: .identity, hasClip: false, filterOptions: [])
        style.clipBoundingRect = bounds
        return style
    }
}
