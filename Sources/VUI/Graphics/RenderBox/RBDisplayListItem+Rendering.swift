//
//  File: RBDisplayListItem+Rendering.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

extension RBRenderPass {
    // Item paints that read destination color use the primary UNorm attachment.
    func supportsItemColorBlend(_ blend: RBBlendFunction) -> Bool {
        if blend == .normal { return true }
        guard blend.isPublicColorBlend, outputAttachment == 0 else { return false }
        let format = colorFormat
        return format == .rgba8Unorm || format == .bgra8Unorm
    }
}

extension RBFill.Color {
    // Color classification uses rounded Half components. Slight undershoot
    // can still belong to a standard-range target. Alpha is always coverage.
    func canRenderComponents(allowingExtended: Bool) -> Bool {
        let c = value.components
        guard (0...1).contains(c.w) else { return false }
        if (0...1).contains(c.x), (0...1).contains(c.y), (0...1).contains(c.z) { return true }
        let rgb = SIMD3<Float16>(Float16(c.x), Float16(c.y), Float16(c.z))
        guard rgb.x.isFinite, rgb.y.isFinite, rgb.z.isFinite,
              !(rgb.x == -1 && rgb.y == -1) else { return false }
        return allowingExtended ||
            !RBColorInfo.exceedsStandardRange(rgb, linear: value.colorSpace == .linearSRGB)
    }
}

extension RBDisplayList.GenericItem1 where Coverage == RBCoverage.Primitive, Fill == RBFill.Color {
    // Mapping options bridge resolved receiving state to the backend's pixels.
    func canRenderPrimitive(options: RBDisplayList.RenderingOptions) -> Bool {
        let shadow = coverage.kind == 3 && coverage.flags == 6 &&
            coverage.strokeWidth == 0 && coverage.blurDistance.isFinite && coverage.blurDistance > 0 &&
            options.receiverClip == nil && (clip?.canReceivePrimitiveShadow ?? true)
        guard style == nil,
              blendMode == .normal || RBBlendFunction(blendMode: blendMode) != nil &&
                (options.receiverClip == nil || options.receiverClip!.isRectangular),
              (1...8).contains(coverage.kind), (coverage.flags == 0 || shadow), coverage.mode <= 1,
              coverage.strokeWidth.isFinite, coverage.strokeWidth >= 0, (coverage.blurDistance == 0 || shadow),
              alpha.isFinite, (0...1).contains(alpha),
              // Both supported encodings are prepared in the receiving pass.
              // The attachment limits component range independently.
              fill.canRenderComponents(allowingExtended: options.permitsExtendedPrimitiveColor) else { return false }
        // A prepared shadow samples the same coverage as its foreground.
        // Keep the path in the clip list for both submissions.
        let allowsPath = blendMode == .normal && coverage.strokeWidth == 0 &&
            (coverage.blurDistance == 0 || shadow)
        guard canRenderClips(options: options, allowsPath: allowsPath) else { return false }
        // The normal masked primitive carries the stroke radius. Other
        // blend variants still need their separate coverage receiver.
        if coverage.strokeWidth > 0, blendMode != .normal,
           clip.map({ !$0.isRectangular }) == true || options.receiverClip.map({ !$0.isRectangular }) == true {
            return false
        }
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
        precondition(pass.supportsItemColorBlend(blend))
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
        let hardViewport = geometry.kind == 2 && geometry.mode == 1 && geometry.strokeWidth == 0 && !aligned
            ? RBPrimitiveRaster.hardRectangleViewport(bounds: bounds, in: pass.viewport) : nil
        if !masked, blend.function <= 24, geometry.kind == 2, geometry.strokeWidth == 0,
            geometry.mode == 1 || aligned &&
                (RBCoverage.Primitive.hasIntegralBounds(bounds) || bounds.contains(region)) {
            return pass.renderPlane(rect: geometry.rect.cgRect, transform: pixels.concatenating(pass.pixelToClip),
                                    color: color, bounds: bounds, scissor: scissor, blend: blend,
                                    rasterViewport: hardViewport)
        }
        guard var lowering = geometry.lowering(pixelTransform: pixels, clipBounds: region) else { return false }
        if lowering.pixelTransform == nil { lowering.pixelTransform = pixels }
        if lowering.drawBounds.isEmpty { return true }
        // An opaque Color reduces source-over to copy before coverage is mixed
        // with the destination. Keep this mix in the shader so mask coverage
        // and target storage round at their own boundaries.
        let maskedCopy = masked && blend == .normal && color.w == 1 &&
            pass.outputAttachment == 0 && [.rgba8Unorm, .bgra8Unorm].contains(pass.colorFormat)
        let factors = maskedCopy ? nil : blend == .normal ? pass.colorBlend :
            blend.colorBlendState(partialCoverage: masked || lowering.mode != 1 && lowering.kind != 1)
        let shaderBlend = factors == nil
        // Scalar masks and a Threshold's normalized source store depend on
        // the ellipse coverage interpolated from the framebuffer raster grid.
        let snapEllipse = lowering.kind == 5 &&
            (pass.usesScalarColor || pass.snapsLayerEllipseCoverage ||
             context.pointee.task.layer.hasSingleSmoothEllipseThreshold)
        // The same mask can be requested for one draw or for the union
        // of several draws. Clipping its expanded quad to a smaller task
        // changes interpolated distances before the Half coverage store.
        let shadowViewport = pass.usesScalarColor && coverage.flags == 6
            ? RBPrimitiveRaster.enclosingViewport(bounds: lowering.frame.applying(pixels), in: pass.viewport)
            : nil
        let rasterViewport = snapEllipse
            ? pass.viewport
            : shadowViewport ?? hardViewport ?? RBPrimitiveRaster.viewport(for: lowering, in: pass.viewport)
        let draw = RBPrimitiveColorDraw(lowering: lowering, color: color,
                                       transform: pixels.concatenating(pass.pixelToClip), viewport: pass.viewport,
                                       separateCoverageAlpha: shaderBlend,
                                       rasterViewport: rasterViewport)
        var constants = draw.constants
        if masked { constants.append(Data(count: max(0, 40 - constants.count))) }
        let shader: _Shader
        if shaderBlend {
            var function = maskedCopy ? 0 : blend.function
            withUnsafeBytes(of: &function) { constants.append(contentsOf: $0) }
            shader = masked ? .primitiveMaskedBlendColor : .primitiveBlendColor
        } else if pass.usesScalarColor {
            shader = masked ? .primitiveMaskedScalarColor :
                draw.shader == .primitiveColorHard ? .primitiveScalarColorHard : .primitiveScalarColor
        } else if !masked, draw.shader == .primitiveColor, lowering.kind == 5, lowering.mode == 0,
                  pass.outputAttachment == 2, [.rgba8Unorm, .bgra8Unorm].contains(pass.layerFormat),
                  factors == .premultipliedAlphaBlend, pass.deviceResources.hasPrimitiveEllipseLayer {
            shader = .primitiveEllipseLayer
        } else {
            shader = masked ? .primitiveMaskedColor : draw.shader
        }
        draw.appendCoverageCoordinates(to: &constants, shader: shader, viewport: pass.viewport)
        let blendBits = maskedCopy ? 0 : blend == .normal ? pass.blendStateBits(opaque: false) :
            (blend == .plusLighter ? 11 : blend.function) << 16
        return pass.append(shader: shader, vertices: draw.vertices,
            blend: factors ?? .opaque, constants: constants,
            state: SIMD2(5, blendBits | (masked ? 16384 : 0)),
            bounds: draw.bounds, scissor: scissor,
            read: (pass.outputAttachment == 2 ? 4 : 2) | (masked ? 1 : 0),
            write: pass.outputAttachment == 2 ? 4 : 2,
            indexDraws: pass.device.primitiveIndexDraws(hasInnerMesh: draw.hasInnerMesh),
            rasterViewport: draw.rasterViewport)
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
        let readsCoverage = (self is RBDisplayList.GenericItem<RBCoverage.Path, RBFill.Color> ||
            hasTiledImagePaint) && blendMode == .normal
        var current: RBDisplayList.ClipNode? = clip
        while let node = current {
            if let primitive = node.clip as? RBDisplayList.GenericClip<RBCoverage.Primitive> {
                guard readsCoverage && primitive.mode <= 1 || primitive.contains(bounds) else { return false }
            } else {
                // A single primitive Color in an ordinary clip layer reduces
                // to coverage when the receiving Builder copies the clip.
                guard readsCoverage, let mask = node.clip as? RBDisplayList.LayerClip,
                      (mask.mode == 0 || hasTiledImagePaint && mask.mode == 1),
                      mask.effect.isEmpty, let layer = mask.contents.rootLayer,
                      layer.firstFilter == nil,
                      layer.singleItem is RBDisplayList.GenericItem<RBCoverage.Primitive, RBFill.Color>
                else { return false }
            }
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
        if let gradient = self as? RBDisplayList.GenericItem1<RBCoverage.Stroke<RBCoverage.StrokeablePath>, RBFill.Gradient> {
            return gradient.canRenderStroke(options: options)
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
            // A normal filtered clip factors captured geometry into the tail;
            // its scalar mask stays at the head of the receiving list.
            let filteredPathTail: Bool = {
                guard let mask = clip.clip as? RBDisplayList.LayerClip, mask.mode == 0,
                      mask.effect.isEmpty, let layer = mask.contents.rootLayer,
                      let blur = layer.firstFilter as? RBDisplayList.GenericFilter<RBFilter.GaussianBlur>,
                      blur.next == nil, blur.canRenderPrepared,
                      let tail = clip.next
                else { return false }
                if layer.canPreparePrimitiveColorGaussian { return tail.containsOnlyColorGaussianClips() }
                return (layer.singleItem is RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Image> ||
                    layer.singleItem is RBDisplayList.GenericItem1<RBCoverage.Path, RBFill.Image>) &&
                    tail.containsOnlyCoverageClips(allowingInverse: true, allowingPaths: true)
            }()
            var node: RBDisplayList.ClipNode? = clip
            var count = 0
            while let current = node {
                guard count < 64 else { return false }
                if let primitive = current.clip as? RBDisplayList.GenericClip<RBCoverage.Primitive> {
                    guard primitive.canRenderCoverage(viewport: options.viewport) else { return false }
                } else if let path = current.clip as? RBDisplayList.GenericClip<RBCoverage.Path> {
                    guard allowsPath || filteredPathTail, path.canRenderCoverage(viewport: options.viewport) else { return false }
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

extension RBDisplayList.Layer {
    // The ending Spill owns the layer blend. Its single sampled paint
    // supplies coverage and, for tiled images, an optional color filter.
    var canCompositeImage: Bool {
        guard scale == 0, flags & 0x2803 == 0, let source = singleItem,
              source.style == nil, source.clip == nil, source.blendMode == .normal else { return false }
        if source.hasTiledImagePaint {
            guard let firstFilter else { return true }
            return firstFilter is RBDisplayList.GenericFilter<RBFilter.ColorMatrix> &&
                firstFilter.next == nil && firstFilter.canRenderPrepared
        }
        guard firstFilter == nil,
              let paint = source as? RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Image>
        else { return false }
        return paint.fill.coordinateMode == 1 && paint.fill.image.hasRasterSource
    }

    var canCompositeTiledImage: Bool {
        singleItem?.hasTiledImagePaint == true && canCompositeImage
    }

    var hasInlineTiledColorFilter: Bool {
        firstFilter != nil && canCompositeImage
    }

    // The matrix is evaluated on the sampled image before the blur.
    var imageBlurFilter: RBDisplayList.GenericFilter<RBFilter.GaussianBlur>? {
        var filter = firstFilter
        if singleItem?.hasTiledImagePaint == true,
           filter is RBDisplayList.GenericFilter<RBFilter.ColorMatrix>,
           filter?.canRenderPrepared == true {
            filter = filter?.next
        }
        return filter as? RBDisplayList.GenericFilter<RBFilter.GaussianBlur>
    }
}

extension RBDisplayList.GenericItem1 where Coverage == RBCoverage.Path {
    func canAccumulatePath(transform: CGAffineTransform, viewport: CGRect) -> Bool {
        let basis = coverage.transform.map { $0.concatenating(transform) } ?? transform
        return RBPathAccumulator.canAccumulate(coverage.path, transform: basis, clip: viewport)
    }

    // Prepare the shared coverage before requesting paint-specific resources.
    // The renderer borrows the pass for the duration of the draw.
    func withPathRenderer(
        _ state: RBDisplayList.RenderState,
        in pass: RBRenderPass,
        offset: SIMD2<Int32>,
        draw: (RBPathImmediateRenderer, CGAffineTransform, Float16, RBRenderParams) -> Bool
    ) -> Bool {
        guard let context = state.context, let params = state.params else {
            preconditionFailure("A Path item requires its active task and rendering parameters.")
        }
        let options = context.pointee.task.options
        let pixels = options.pixelTransform(for: transform, offset: offset)
        guard let renderer = RBPathImmediateRenderer(coverage: coverage,
                                                      transform: pixels,
                                                      pass: pass,
                                                      arena: params.uploadBufferArena) else { return false }
        return draw(renderer, pixels, alpha * Float16(options.opacity), params)
    }
}

extension RBDisplayList.GenericItem1 where Coverage == RBCoverage.Path, Fill == RBFill.Color {
    func canRenderPath(options: RBDisplayList.RenderingOptions) -> Bool {
        guard style == nil,
              blendMode == .normal || RBBlendFunction(blendMode: blendMode) != nil && options.receiverClip == nil,
              coverage.rule <= 1, coverage.mode <= 1,
              alpha.isFinite, (0...1).contains(alpha), fill.value.colorSpace == .sRGB,
              fill.canRenderComponents(allowingExtended: options.permitsExtendedPrimitiveColor), canRenderClips(options: options) else { return false }
        let pixels = options.pixelTransform(for: transform)
        return canAccumulatePath(transform: pixels, viewport: options.viewport)
    }

    func renderPath(_ state: RBDisplayList.RenderState, in pass: RBRenderPass,
                    offset: SIMD2<Int32>, masked: Bool, blend: RBBlendFunction) -> Bool {
        precondition(pass.supportsItemColorBlend(blend))
        return withPathRenderer(state, in: pass, offset: offset) { renderer, _, opacity, params in
            var color = fill
            color.value.components.w = Float(Float16(color.value.components.w) * opacity)
            return renderer.render(color, masked: masked, blend: blend, params: params)
        }
    }
}

extension RBDisplayList.GenericItem1 where Coverage == RBCoverage.Path, Fill == RBFill.Gradient {
    func canRenderGradient(options: RBDisplayList.RenderingOptions) -> Bool {
        guard style == nil,
              blendMode == .normal || RBBlendFunction(blendMode: blendMode) != nil && options.receiverClip == nil,
              coverage.rule <= 1, coverage.mode <= 1,
              alpha.isFinite, (0...1).contains(alpha), fill.transform == nil, fill.colorSpace == .sRGB,
              options.viewport.origin == .zero, canRenderClips(options: options) else { return false }
        guard fill.canPrepareGeometry else { return false }
        let pixels = options.pixelTransform(for: transform)
        guard RBDisplayList.Style.isFiniteInvertible(pixels) else { return false }
        return canAccumulatePath(transform: pixels, viewport: options.viewport)
    }

    func renderGradient(_ state: RBDisplayList.RenderState, in pass: RBRenderPass,
                        offset: SIMD2<Int32>, masked: Bool, blend: RBBlendFunction) -> Bool {
        precondition(pass.supportsItemColorBlend(blend))
        return withPathRenderer(state, in: pass, offset: offset) { renderer, pixels, opacity, params in
            renderer.render(fill, transform: RBAffineTransform(pixels),
                            masked: masked, alpha: Float(opacity), blend: blend, params: params)
        }
    }
}

extension RBDisplayList.GenericItem1 where Coverage == RBCoverage.Stroke<RBCoverage.StrokeablePath> {
    var hasValidStrokeInputs: Bool {
        coverage.kind == 0 && coverage.flags == 15 && coverage.mode <= 1 &&
            alpha.isFinite && (0...1).contains(alpha)
    }

    func canGenerateStroke(options: RBDisplayList.RenderingOptions) -> Bool {
        let pixels = options.pixelTransform(for: transform)
        guard RBDisplayList.Style.isFiniteInvertible(pixels) else { return false }
        return coverage.canGenerateLines(transform: pixels, clip: RBRect(options.viewport))
    }
}

extension RBDisplayList.GenericItem1 where Coverage == RBCoverage.Stroke<RBCoverage.StrokeablePath>, Fill == RBFill.Color {
    func canRenderStroke(options: RBDisplayList.RenderingOptions) -> Bool {
        guard style == nil,
              blendMode == .normal || RBBlendFunction(blendMode: blendMode) != nil && options.receiverClip == nil,
              hasValidStrokeInputs, fill.value.colorSpace == .sRGB,
              fill.canRenderComponents(allowingExtended: options.permitsExtendedPrimitiveColor),
              canRenderClips(options: options) else { return false }
        return canGenerateStroke(options: options)
    }

    func renderStroke(_ state: RBDisplayList.RenderState, in pass: RBRenderPass,
                      offset: SIMD2<Int32>, masked: Bool, blend: RBBlendFunction) -> Bool {
        precondition(pass.supportsItemColorBlend(blend))
        guard let context = state.context, let params = state.params else {
            preconditionFailure("A Stroke item requires its active task and rendering parameters.")
        }
        let options = context.pointee.task.options
        let pixels = options.pixelTransform(for: transform, offset: offset)
        var color = fill
        color.value.components.w = Float(Float16(color.value.components.w) * (alpha * Float16(options.opacity)))
        return RBStroke.render(coverage: coverage, transform: pixels, color: color,
                               masked: masked, blend: blend, in: pass, params: params)
    }
}

extension RBDisplayList.GenericItem1 where Coverage == RBCoverage.Stroke<RBCoverage.StrokeablePath>, Fill == RBFill.Gradient {
    func canRenderStroke(options: RBDisplayList.RenderingOptions) -> Bool {
        guard style == nil,
              blendMode == .normal || RBBlendFunction(blendMode: blendMode) != nil && options.receiverClip == nil,
              hasValidStrokeInputs, fill.transform == nil,
              fill.colorSpace == .sRGB, fill.stopStorage.count >= 2,
              fill.canPrepareGeometry,
              options.viewport.origin == .zero, canRenderClips(options: options) else { return false }
        return canGenerateStroke(options: options)
    }

    func renderStroke(_ state: RBDisplayList.RenderState, in pass: RBRenderPass,
                      offset: SIMD2<Int32>, masked: Bool, blend: RBBlendFunction) -> Bool {
        precondition(pass.supportsItemColorBlend(blend))
        guard let context = state.context, let params = state.params else {
            preconditionFailure("A Stroke item requires its active task and rendering parameters.")
        }
        let options = context.pointee.task.options
        let pixels = options.pixelTransform(for: transform, offset: offset)
        return RBStroke.render(coverage: coverage, transform: pixels, gradient: fill,
            alpha: Float(alpha * Float16(options.opacity)), masked: masked, blend: blend,
            in: pass, params: params)
    }
}
