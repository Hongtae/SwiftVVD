//
//  File: RBDisplayListItem+Rendering.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

extension RBDisplayList.GenericItem1 where Coverage == RBCoverage.Primitive, Fill == RBFill.Color {
    // Mapping options bridge resolved receiving state to the backend's pixels.
    func canRenderPrimitive(options: RBDisplayList.RenderingOptions) -> Bool {
        guard style == nil, blendMode == .normal,
              (1...8).contains(coverage.kind), coverage.flags == 0, coverage.mode <= 1,
              coverage.strokeWidth.isFinite, coverage.strokeWidth >= 0, coverage.blurDistance == 0,
              alpha.isFinite, (0...1).contains(alpha), fill.value.colorSpace == .sRGB,
              fill.value.components.indices.allSatisfy({
                  let value = fill.value.components[$0]
                  return value.isFinite && (0...1).contains(value)
              }) else { return false }
        guard canRenderClips(options: options) else { return false }
        // Mask/scalar variants have separate stroke-radius payload contracts.
        // Keep those receivers on their existing executor until connected.
        if coverage.strokeWidth > 0, clip != nil || options.receiverClip != nil { return false }
        if coverage.kind == 1 { return true }
        let pixels = primitiveTransform(options: options)
        guard RBDisplayList.Style.isFiniteInvertible(pixels) else { return false }
        let bounds = coverage.rect.applying(pixels).cgRect
        guard [bounds.minX, bounds.minY, bounds.width, bounds.height].allSatisfy({ Float($0).isFinite })
        else { return false }
        return coverage.lowering(pixelTransform: pixels, clipBounds: options.viewport) != nil
    }

    func renderPrimitive(_ state: RBDisplayList.RenderState, in pass: RBRenderPass,
                         offset: SIMD2<Int32>, masked: Bool, blend: RBBlendFunction) -> Bool {
        precondition(blend == .normal)
        guard let context = state.context else {
            preconditionFailure("A prepared item requires its active task context.")
        }
        // Receiving transforms/opacity remain an explicit backend adapter.
        // The scoped pointer is consumed synchronously, before commands queue.
        let options = context.pointee.task.options
        guard let scissor = pass.scissor else { return true }
        let region = CGRect(x: Int(scissor.x), y: Int(scissor.y),
                            width: Int(scissor.z), height: Int(scissor.w))
        var pixels = primitiveTransform(options: options)
        pixels.tx += CGFloat(offset.x)
        pixels.ty += CGFloat(offset.y)
        var paint = fill
        // Item opacity modifies the unassociated Color before paint preparation.
        // Preserve each Half operand/product instead of applying a later scale.
        let opacity = alpha * Float16(options.opacity)
        paint.value.components.w = Float(Float16(paint.value.components.w) * opacity)
        let color = SIMD4<Float>(paint.prepare(in: pass.colorSpace))
        var geometry = coverage
        if coverage.kind == 1 {
            geometry = RBCoverage.Primitive(path: Path(region))!
            geometry.mode = 1
            pixels = .identity
        }
        let bounds = geometry.rect.applying(pixels).cgRect
        let aligned = (pixels.b == 0 && pixels.c == 0) || (pixels.a == 0 && pixels.d == 0)
        if !masked, geometry.kind == 2, geometry.strokeWidth == 0, geometry.mode == 1 || aligned &&
            (RBCoverage.Primitive.hasIntegralBounds(bounds) || bounds.contains(region)) {
            return pass.renderPlane(rect: geometry.rect.cgRect, transform: pixels.concatenating(pass.pixelToClip),
                                    color: color, bounds: bounds, scissor: scissor)
        }
        guard let lowering = geometry.lowering(pixelTransform: pixels, clipBounds: region) else { return false }
        if lowering.drawBounds.isEmpty { return true }
        let draw = RBPrimitiveColorDraw(lowering: lowering, color: color,
                                       transform: pixels.concatenating(pass.pixelToClip), viewport: pass.viewport)
        var constants = draw.constants
        if masked { constants.append(Data(count: max(0, 40 - constants.count))) }
        let shader: _Shader
        if pass.usesScalarColor {
            shader = masked ? .primitiveMaskedScalarColor :
                draw.shader == .primitiveColorHard ? .primitiveScalarColorHard : .primitiveScalarColor
        } else {
            shader = masked ? .primitiveMaskedColor : draw.shader
        }
        return pass.append(shader: shader, vertices: draw.vertices,
            blend: pass.colorBlend, constants: constants,
            state: SIMD2(5, pass.blendStateBits(opaque: false) | (masked ? 16384 : 0)),
            bounds: draw.bounds, scissor: scissor,
            read: (pass.outputAttachment == 2 ? 4 : 2) | (masked ? 1 : 0),
            write: pass.outputAttachment == 2 ? 4 : 2,
            indexDraws: pass.device.primitiveIndexDraws(hasInnerMesh: draw.hasInnerMesh))
    }

    private func primitiveTransform(options: RBDisplayList.RenderingOptions) -> CGAffineTransform {
        let basis = transform.concatenating(options.transform)
        return CGAffineTransform(scaleX: CGFloat(coverage.aspect), y: 1)
            .concatenating(basis).concatenating(options.pixels)
    }
}

extension RBDisplayList.Item {
    // Early admission must not flush a receiving pass before an unsupported
    // clip rejects the root. The Builder still owns actual clip reduction.
    func canReceivePath(clip: RBDisplayList.ClipNode?, transform: CGAffineTransform) -> Bool {
        guard let clip else { return true }
        let bounds = bounds(flags: []).applying(transform)
        var current: RBDisplayList.ClipNode? = clip
        while let node = current {
            guard let primitive = node.clip as? RBDisplayList.GenericClip<RBCoverage.Primitive>,
                  primitive.contains(bounds) else { return false }
            current = node.next
        }
        return true
    }

    func canRenderPrepared(options: RBDisplayList.RenderingOptions) -> Bool {
        if let item = self as? RBDisplayList.LayerItem {
            return item.canPrepareChild(options: options)
        }
        if let color = self as? RBDisplayList.GenericItem1<RBCoverage.Glyphs, RBFill.Color> {
            return color.canRenderGlyphs(options: options)
        }
        if let color = self as? RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Color> {
            return color.canRenderPrimitive(options: options)
        }
        if let color = self as? RBDisplayList.GenericItem1<RBCoverage.Stroke<RBCoverage.StrokeablePath>, RBFill.Color> {
            return color.canRenderStroke(options: options)
        }
        if let color = self as? RBDisplayList.GenericItem1<RBCoverage.Path, RBFill.Color> {
            return color.canRenderPath(options: options)
        }
        if let gradient = self as? RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Gradient> {
            return gradient.canRenderGradient(options: options)
        }
        if let gradient = self as? RBDisplayList.GenericItem1<RBCoverage.Path, RBFill.Gradient> {
            return gradient.canRenderGradient(options: options)
        }
        if let image = self as? RBDisplayList.GenericItem1<RBCoverage.Path, RBFill.Image> {
            return image.canRenderImage(options: options)
        }
        if let image = self as? RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Image> {
            return image.canRenderImage(options: options)
        }
        if let custom = self as? RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Custom> {
            return custom.canRenderCustom(options: options)
        }
        if let custom = self as? RBDisplayList.GenericItem1<RBCoverage.Stroke<RBCoverage.StrokeablePath>, RBFill.Custom> {
            return custom.canRenderCustom(options: options)
        }
        if let custom = self as? RBDisplayList.GenericItem1<RBCoverage.Path, RBFill.Custom> {
            return custom.canRenderCustom(options: options)
        }
        return false
    }

    func canRenderClips(options: RBDisplayList.RenderingOptions, allowsPath: Bool = false) -> Bool {
        if let clip {
            // Task clip bounds and geometry must already share pixel space.
            guard options.transform == .identity, options.pixels == .identity
            else { return false }
            var node: RBDisplayList.ClipNode? = clip
            var count = 0
            while let current = node {
                guard count < 64 else { return false }
                if let primitive = current.clip as? RBDisplayList.GenericClip<RBCoverage.Primitive> {
                    guard primitive.canRenderCoverage(viewport: options.viewport) else { return false }
                } else if let path = current.clip as? RBDisplayList.GenericClip<RBCoverage.Path> {
                    guard allowsPath, path.canRenderCoverage(viewport: options.viewport) else { return false }
                } else if let glyphs = current.clip as? RBDisplayList.GenericClip<RBCoverage.Glyphs> {
                    guard glyphs.canRenderCoverage() else { return false }
                } else if let mask = current.clip as? RBDisplayList.LayerClip {
                    guard mask.canMakeTask(options: options) else { return false }
                } else if let item = current.clip as? RBDisplayList.ItemClip {
                    guard item.canRender(options: options) else { return false }
                } else {
                    return false
                }
                count += 1
                node = current.next
            }
        }
        return true
    }
}

extension RBDisplayList.LayerItem {
    // Zero-scale preparation can splice a child into its parent. Admit only
    // paint families with a connected layer-output consumer before selecting
    // that path; unsupported families must not silently become separate targets.
    func canPrepareChild(options: RBDisplayList.RenderingOptions) -> Bool {
        guard let layer, style == nil, alpha.isFinite, (0...1).contains(alpha), blendMode == .normal,
              (effect.isEmpty || effect.layerEffect?.canRenderPrepared == true), layer.scale.isFinite, layer.scale >= 0,
              layer.scale == 0 || layer.scale == 1 || alpha == 1,
              layer.flags & 0x20c == 0,
              options.transform == .identity, options.pixels == .identity,
              options.opacity == 1 else { return false }
        if let clip, !clip.isRectangular {
            // Inline children consume the mask at their ending Spill. Retained
            // child textures forward it to their final Image receiver instead.
            guard layer.scale == 0 || layer.scale == 1, clip.next == nil,
                  clip.clip is RBDisplayList.GenericClip<RBCoverage.Primitive>,
                  clip.clip.mode == 0, canRenderClips(options: options) else { return false }
            if effect.isEmpty {
                guard layer.flags & 0x2803 == 0, layer.firstFilter == nil,
                      layer.items.count > 1 else { return false }
                func hasConnectedPaint(_ source: RBDisplayList.Item) -> Bool {
                    guard source.clip == nil else { return false }
                    if let group = source as? RBDisplayList.LayerItem, let child = group.layer {
                        guard group.style == nil, group.effect.isEmpty, child.scale == 0,
                              child.firstFilter == nil else { return false }
                        return child.items.allSatisfy(hasConnectedPaint)
                    }
                    return source is RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Color> ||
                        source is RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Image>
                }
                guard layer.items.allSatisfy(hasConnectedPaint) else { return false }
            } else {
                // The scalar Effect consumes a retained alpha-only input. Its
                // inner filtered child stays separate from the receiving mask.
                if effect.layerEffect is RBDisplayList.GenericEffect<RBCustomEffect> {
                    guard layer.flags & 0x2801 == 0, layer.firstFilter == nil,
                          layer.singleItem is RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Color>
                    else { return false }
                } else {
                    guard effect.layerEffect is RBDisplayList.GenericEffect<RBAlphaThresholdEffect>,
                          layer.flags & 0x2803 == 2, layer.firstFilter == nil,
                          let child = layer.singleItem as? RBDisplayList.LayerItem,
                          child.clip == nil else { return false }
                }
            }
        }
        var filter = layer.firstFilter
        while let current = filter {
            guard current.canRenderPrepared else { return false }
            filter = current.next
        }
        let childOptions = RBDisplayList.RenderingOptions(transform: .identity, pixels: .identity,
            opacity: 1, viewport: options.viewport)
        if layer.scale == 0 {
            guard layer.flags & 1 == 0 else { return false }
            return layer.items.allSatisfy { source in
                guard source is RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Color> ||
                      source is RBDisplayList.GenericItem1<RBCoverage.Path, RBFill.Color> ||
                      source is RBDisplayList.GenericItem1<RBCoverage.Stroke<RBCoverage.StrokeablePath>, RBFill.Color> ||
                      source is RBDisplayList.GenericItem1<RBCoverage.Path, RBFill.Gradient> ||
                      source is RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Gradient> ||
                      source is RBDisplayList.GenericItem1<RBCoverage.Path, RBFill.Image> ||
                      source is RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Image> ||
                      source is RBDisplayList.GenericItem1<RBCoverage.Path, RBFill.Custom> ||
                      source is RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Custom> ||
                      source is RBDisplayList.LayerItem else { return false }
                return source.canRenderPrepared(options: childOptions)
            }
        }
        return layer.items.allSatisfy { $0.canRenderPrepared(options: childOptions) }
    }
}

extension RBDisplayList.GenericItem1 where Coverage == RBCoverage.Path, Fill == RBFill.Color {
    func canRenderPath(options: RBDisplayList.RenderingOptions) -> Bool {
        guard style == nil, clip == nil, blendMode == .normal, coverage.rule <= 1, coverage.mode <= 1,
              alpha.isFinite, (0...1).contains(alpha), fill.value.colorSpace == .sRGB,
              fill.value.components.indices.allSatisfy({
                  let value = fill.value.components[$0]
                  return value.isFinite && (0...1).contains(value)
              }) else { return false }
        let pixels = transform.concatenating(options.transform).concatenating(options.pixels)
        let basis = coverage.transform.map { $0.concatenating(pixels) } ?? pixels
        return RBPathAccumulator.buffer(for: coverage.path, transform: basis, clip: options.viewport) != nil
    }

    func renderPath(_ state: RBDisplayList.RenderState, in pass: RBRenderPass,
                    offset: SIMD2<Int32>, masked: Bool, blend: RBBlendFunction) -> Bool {
        precondition(!masked && blend == .normal)
        guard let context = state.context, let params = state.params else {
            preconditionFailure("A Path item requires its active task and rendering parameters.")
        }
        let options = context.pointee.task.options
        var pixels = transform.concatenating(options.transform).concatenating(options.pixels)
        pixels.tx += CGFloat(offset.x)
        pixels.ty += CGFloat(offset.y)
        guard let immediate = RBPathImmediateRenderer(coverage: coverage, transform: pixels,
            pass: pass, arena: params.uploadBufferArena) else { return false }
        var color = fill
        let opacity = alpha * Float16(options.opacity)
        color.value.components.w = Float(Float16(color.value.components.w) * opacity)
        return immediate.render(color, params: params)
    }
}

extension RBDisplayList.GenericItem1 where Coverage == RBCoverage.Path, Fill == RBFill.Gradient {
    func canRenderGradient(options: RBDisplayList.RenderingOptions) -> Bool {
        guard style == nil, clip == nil, blendMode == .normal, coverage.rule <= 1, coverage.mode <= 1,
              alpha.isFinite, (0...1).contains(alpha), fill.transform == nil, fill.colorSpace == .sRGB,
              options.viewport.origin == .zero else { return false }
        guard fill.canPrepareGeometry else { return false }
        let pixels = transform.concatenating(options.transform).concatenating(options.pixels)
        let basis = coverage.transform.map { $0.concatenating(pixels) } ?? pixels
        guard RBDisplayList.Style.isFiniteInvertible(pixels) else { return false }
        return RBPathAccumulator.buffer(for: coverage.path, transform: basis, clip: options.viewport) != nil
    }

    func renderGradient(_ state: RBDisplayList.RenderState, in pass: RBRenderPass,
                        offset: SIMD2<Int32>, masked: Bool, blend: RBBlendFunction) -> Bool {
        precondition(!masked && blend == .normal)
        guard let context = state.context, let params = state.params else {
            preconditionFailure("A Path item requires its active task and rendering parameters.")
        }
        let options = context.pointee.task.options
        var pixels = transform.concatenating(options.transform).concatenating(options.pixels)
        pixels.tx += CGFloat(offset.x)
        pixels.ty += CGFloat(offset.y)
        guard let immediate = RBPathImmediateRenderer(coverage: coverage, transform: pixels,
            pass: pass, arena: params.uploadBufferArena) else { return false }
        return immediate.render(fill, transform: RBAffineTransform(pixels),
            alpha: Float(alpha * Float16(options.opacity)), params: params)
    }
}

extension RBDisplayList.GenericItem1 where Coverage == RBCoverage.Stroke<RBCoverage.StrokeablePath>, Fill == RBFill.Color {
    func canRenderStroke(options: RBDisplayList.RenderingOptions) -> Bool {
        guard style == nil, blendMode == .normal, coverage.kind == 0, coverage.flags == 15,
              coverage.mode <= 1, alpha.isFinite, (0...1).contains(alpha),
              fill.value.colorSpace == .sRGB,
              fill.value.components.indices.allSatisfy({
                  let value = fill.value.components[$0]
                  return value.isFinite && (0...1).contains(value)
              }), canRenderClips(options: options),
              clip == nil || clip!.isRectangular else { return false }
        let pixels = transform.concatenating(options.transform).concatenating(options.pixels)
        guard RBDisplayList.Style.isFiniteInvertible(pixels) else { return false }
        return coverage.lines(transform: pixels, clip: RBRect(options.viewport)) != nil
    }

    func renderStroke(_ state: RBDisplayList.RenderState, in pass: RBRenderPass,
                      offset: SIMD2<Int32>, masked: Bool, blend: RBBlendFunction) -> Bool {
        precondition(!masked && blend == .normal)
        guard let context = state.context, let params = state.params else {
            preconditionFailure("A Stroke item requires its active task and rendering parameters.")
        }
        let options = context.pointee.task.options
        var pixels = transform.concatenating(options.transform).concatenating(options.pixels)
        pixels.tx += CGFloat(offset.x)
        pixels.ty += CGFloat(offset.y)
        var color = fill
        color.value.components.w = Float(Float16(color.value.components.w) * (alpha * Float16(options.opacity)))
        return RBStroke.render(coverage: coverage, transform: pixels, color: color, in: pass, params: params)
    }
}
