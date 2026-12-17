//
//  File: GraphicsContext+LayerClip.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

extension RBLayerExecutionContents {
    var isEmptyAlphaMask: Bool {
        if !hasCompositableContent { return true }
        guard rootLayer?.firstFilter == nil, let item = singleItem else { return false }
        if item.style == nil, (0...27).contains(item.blendMode.rawValue),
           item.blendMode.blendingIntoZero == .clear { return true }
        guard let shadow = item.style as? RBDisplayList.ShadowStyle,
              shadow.next == nil,
              shadow.options.contains(.shadowOnly),
              shadow.options.subtracting([.shadowOnly, .shadowAbove, .disablesGroup, .invertsAlpha]).isEmpty,
              (0...27).contains(shadow.blendMode.rawValue)
        else { return false }
        // A mask begins with transparent pixels. An isolated shadow that
        // requires destination alpha contributes no coverage to that mask.
        return shadow.blendMode.blendingIntoZero == .clear
    }
}

extension GraphicsContext {
    static func resolvedLayerClipBoundingRect(
        _ current: CGRect,
        layerBounds: CGRect,
        opacity: Double,
        options: ClipOptions
    ) -> CGRect {
        if options.contains(.inverse) { return current }
        if opacity <= 0 || layerBounds.isNull { return .null }
        return current.intersectionBounds(layerBounds)
    }

    public mutating func clipToLayer(opacity: Double = 1,
                                     options: ClipOptions = ClipOptions(),
                                     content: (inout GraphicsContext) throws -> Void) rethrows {
        copyOnWrite()
        let source = recordingLayerContext()
        var layer = source
        // The scope retains its original mask independently of callback value
        // replacement and finalizes submitted commands on either return path.
        defer {
            layer = source
            clip(toLayer: source.finishRecordingLayer(), opacity: opacity, options: options, rasterizeMask: false)
        }
        try content(&layer)
    }

    @discardableResult
    mutating func clip(toLayer contents: any RBLayerExecutionContents,
                       opacity: Double, options: ClipOptions,
                       receivingBounds: CGRect? = nil,
                       effect: RBDisplayList.Layer.Effect = .init(), rasterizeMask: Bool = true,
                       hasNonrectangularPaintClip: Bool = false) -> Bool {
        let contents: any RBLayerExecutionContents = {
            let builder = storage.destinationList.builder
            guard recording == nil, let source = contents.rootLayer,
                  contents.profile.rawValue == 0,
                  source.linkedItems.contains(where: { item in
                      guard let style = item.style as? RBDisplayList.ColorMatrixStyle else { return false }
                      return builder.canLowerColorMatrix(item, style: style)
                  }) else { return contents }
            return RBLayerExecutionView(layer: source.copy(using: builder), profile: builder.profile)
        }()
        if options == .inverse, contents.isEmptyAlphaMask {
            // Retain a recorded primitive with transparent paint. Receiving
            // preparation owns its conversion and subsequent clip elision.
            guard recording != nil, contents.rootLayer?.firstFilter == nil,
                  let item = contents.singleItem,
                  item is RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Color> ||
                    item is RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Gradient> ||
                    item is RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Image>,
                  item.style == nil, item.clip == nil, item.blendMode == .normal
            else { return true }
        }
        let layerBounds = contents.clipBounds.cgRect
        let bounds = contents.hasCompositableContent ? (effect.projection.map {
            Self.projectiveBounds(layerBounds, applying: $0.value.projectionTransform) ?? .infinite
        } ?? layerBounds) : .null
        if recording != nil {
            // Child commands already carry the inherited transform. Replay adds
            // only the receiving transform, including when the closure reset it.
            pushClip(DrawingClip(transform: .identity, contents: .layer(contents, opacity, options), effect: effect))
            deviceClipBoundingRect = Self.resolvedLayerClipBoundingRect(
                deviceClipBoundingRect, layerBounds: bounds,
                opacity: opacity, options: options
            )
            return true
        }
        let preparesFilteredMask: Bool = {
            guard let source = contents.rootLayer else { return false }
            if source.canPrepareImageGaussianMaskGroup { return true }
            let input = source.singleItem
            if let input = input as? RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Color> {
                if let style = input.style as? RBDisplayList.FilterStyle<RBFilter.GaussianBlur> {
                    return style.canPreparePrimitiveLayerFilter || style.canPreparePrimitiveColor(input)
                }
                return source.firstFilter is RBDisplayList.GenericFilter<RBFilter.GaussianBlur>
            }
            if input is RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Image> ||
                input is RBDisplayList.GenericItem1<RBCoverage.Path, RBFill.Image> {
                if let style = input?.style as? RBDisplayList.FilterStyle<RBFilter.GaussianBlur> {
                    return style.canPrepareImageLayerFilter
                }
                return source.firstFilter is RBDisplayList.GenericFilter<RBFilter.GaussianBlur>
            }
            if let wrapper = input as? RBDisplayList.LayerItem, let child = wrapper.layer {
                return child.firstFilter is RBDisplayList.GenericFilter<RBFilter.GaussianBlur> &&
                    (child.singleItem is RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Color> ||
                     child.singleItem is RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Image> ||
                     child.singleItem is RBDisplayList.GenericItem1<RBCoverage.Path, RBFill.Image>)
            }
            return false
        }()
        if !rasterizeMask, effect.isEmpty, options.subtracting(.inverse).isEmpty, preparesFilteredMask {
            let builder = storage.destinationList.builder
            // Consume Styles only in receiving copies. Keep those nodes in
            // the destination Heap and restore source command preservation.
            let preservesCommands = builder.preservesExecutionCommands
            builder.preservesExecutionCommands = false
            defer { builder.preservesExecutionCommands = preservesCommands }
            let command = DrawingClip(transform: .identity,
                contents: .layer(contents, opacity, options), effect: effect)
            let clip = RBDisplayList.Clip.make(command)
            let receiving = RBDisplayList.CachedTransform(builder: builder)
            let copied = receiving.transformClip(RBDisplayList.ClipNode(clip: clip, next: nil))
            let operands = RBDisplayList.RenderingOptions(transform: .identity, pixels: .identity,
                opacity: 1, viewport: viewport)
            let supported = copied?.values.allSatisfy { value in
                if let layer = value as? RBDisplayList.LayerClip { return layer.canMakeTask(options: operands) }
                if let primitive = value as? RBDisplayList.GenericClip<RBCoverage.Primitive> {
                    return primitive.canRenderCoverage(viewport: viewport)
                }
                if let path = value as? RBDisplayList.GenericClip<RBCoverage.Path> {
                    return path.canRenderCoverage(viewport: viewport)
                }
                return false
            } ?? false
            if supported {
                // Preparation transfers only the receiving copy into State.
                // Command replay explicitly requests a raster mask instead.
                storage.state.pointee.append(copied, inverse: false)
                deviceClipBoundingRect = Self.resolvedLayerClipBoundingRect(
                    deviceClipBoundingRect, layerBounds: bounds, opacity: opacity, options: options)
                return true
            }
        }
        let glyphSource = contents.rootLayer?.singleItem is RBDisplayList.GenericItem1<RBCoverage.Glyphs, RBFill.Color> ||
            (contents.rootLayer?.singleItem as? RBDisplayList.LayerItem)?.layer?.singleItem
                is RBDisplayList.GenericItem1<RBCoverage.Glyphs, RBFill.Color>
        if effect.isEmpty, options.subtracting(.inverse).isEmpty, glyphSource {
            let builder = RBDisplayList.Builder()
            builder.setProfile(.init(rawValue: 2))
            let command = DrawingClip(transform: .identity,
                contents: .layer(contents, opacity, options), effect: effect)
            let clip = RBDisplayList.Clip.make(command)
            let receiving = RBDisplayList.CachedTransform(builder: builder)
                .transformClip(RBDisplayList.ClipNode(clip: clip, next: nil))
            if let receiving, receiving.next == nil,
               let glyphs = receiving.clip as? RBDisplayList.GenericClip<RBCoverage.Glyphs> {
                let result = applyGlyphClip(glyphs, layerBounds: bounds)
                withExtendedLifetime(builder) {}
                if result != .unsupported { return result.succeeded }
            }
        }
        if effect.projection == nil, options.subtracting(.inverse).isEmpty {
            let pixels = CGAffineTransform(translationX: contentOffset.x, y: contentOffset.y)
                .concatenating(CGAffineTransform(scaleX: contentScaleFactor, y: contentScaleFactor))
                .concatenating(CGAffineTransform(translationX: viewport.minX, y: viewport.minY))
            switch drawingBackend.preparedImageClipMask(contents, builder: storage.destinationList.builder,
                pixels: pixels, viewport: viewport, opacity: opacity, inverse: options.contains(.inverse)) {
            case .unsupported: break
            case .failed: return rejectClip()
            case let .texture(imageMask):
                guard let combined = _resolveR8MaskTexture(maskTexture, imageMask) else { return rejectClip() }
                installLayerMask(combined, contents: contents, bounds: bounds,
                                 opacity: opacity, options: options, effect: effect)
                return true
            }
        }
        let commandInput = contents.singleItem.flatMap { item in
            item.recording == nil ? nil : item
        }
        // A child bounded by the inherited clip can still supply image alpha
        // directly throughout the receiving domain.
        let removedShadow: Bool = {
            guard let item = commandInput,
                  let shadow = item.state.style as? RBDisplayList.ShadowStyle,
                  shadow.next == nil, shadow.clip == nil,
                  shadow.options.subtracting([.disablesGroup, .invertsAlpha]).isEmpty,
                  shadow.filterOptions.subtracting(.linearColor).isEmpty,
                  shadow.blendMode.blendingIntoZero == .clear,
                  (0...27).contains(shadow.blendMode.rawValue)
            else { return false }
            return true
        }()
        let directShadow: RBDisplayList.ShadowStyle? = {
            guard let item = commandInput,
                  let shadow = item.state.style as? RBDisplayList.ShadowStyle,
                  shadow.next == nil, shadow.radius == 0,
                  shadow.options.contains(.shadowOnly),
                  shadow.options.subtracting([.shadowOnly, .shadowAbove, .disablesGroup]).isEmpty,
                  shadow.filterOptions.subtracting(.linearColor).isEmpty,
                  shadow.blendMode.blendingIntoZero == .normal,
                  (0...27).contains(shadow.blendMode.rawValue),
                  shadow.clip == nil,
                  RBDisplayList.Style.isFiniteInvertible(shadow.transform),
                  shadow.offset.x.isFinite, shadow.offset.y.isFinite
            else { return nil }
            return shadow
        }()
        if effect.projection == nil, contents.rootLayer?.firstFilter == nil,
           options.subtracting(.inverse).isEmpty, (0...1).contains(opacity), let item = commandInput,
           item.state.style == nil || directShadow != nil || removedShadow,
           (item.state.clip == nil || !options.contains(.inverse)),
           item.state.blendMode == .normal,
           (0...1).contains(item.state.opacity),
           RBDisplayList.Style.isFiniteInvertible(item.state.transform),
           case let .image(image, rect, style) = item.contents,
           image.shading == nil || (image.shading?.properties.count == 1 && image.shading?.properties.allSatisfy({
               if case .color = $0 { return true }
               return false
           }) == true),
           let sourceFormat = image.texture?.pixelFormat,
           sourceFormat == .rgba8Unorm || sourceFormat == .rgba16Float,
           rect.width > 0, rect.height > 0,
           (!options.contains(.inverse) || item.state.clip != nil ||
            item.state.deviceClipBoundingRect.contains(rect.applying(item.state.transform)) ||
            item.state.deviceClipBoundingRect.contains(deviceClipBoundingRect)) {
            var imageContext = self
            imageContext.deviceClipBoundingRect = deviceClipBoundingRect.intersectionBounds(
                item.state.deviceClipBoundingRect)
            var imageTransform = item.state.transform
            var imageAlpha = Float(Float16(image.premultipliedTintColor(in: item.state.environment).a))
            let itemOpacity = directShadow?.blendMode.requiresSourceCoverage == true
                ? 1 : item.state.opacity
            if let shadow = directShadow {
                let offset = CGPoint(
                    x: shadow.transform.a * shadow.offset.x + shadow.transform.c * shadow.offset.y,
                    y: shadow.transform.b * shadow.offset.x + shadow.transform.d * shadow.offset.y)
                imageTransform = imageTransform.concatenating(
                    CGAffineTransform(translationX: offset.x, y: offset.y))
                imageAlpha = Float(Float16(imageAlpha) * Float16(shadow.color.resolved.opacity))
                imageContext.deviceClipBoundingRect = imageContext.deviceClipBoundingRect
                    .intersectionBounds(shadow.clipBoundingRect)
            }
            guard let clipped = imageContext.resolvingClips(item.state.clipValues,
                primitiveBounds: rect.applying(imageTransform), solidFillCoverage: true),
                let imageMask = clipped.makeImageClipMask(
                image,
                rect: rect,
                style: style,
                transform: imageTransform,
                opacity: Float(Float16(Float(Float16(itemOpacity)) * Float(opacity))) * imageAlpha,
                inverse: options.contains(.inverse),
                hasNonrectangularClip: hasNonrectangularPaintClip ||
                    storage.state.pointee.clip?.isRectangular == false),
                let mask = item.state.clip == nil ? imageMask :
                    clipped._resolveR8MaskTexture(clipped.maskTexture, imageMask),
                let combined = _resolveR8MaskTexture(self.maskTexture, mask)
            else {
                return rejectClip()
            }
            installLayerMask(combined, contents: contents, bounds: bounds,
                             opacity: opacity, options: options, effect: effect)
            return true
        }
        let (pixelExtent, discardsColor) = layerMaskInput(contents, commandInput: commandInput,
            bounds: bounds, receivingBounds: receivingBounds, options: options,
            effect: effect, removedShadow: removedShadow)
        guard var context = makeLayerContext(copiesLayerContents: false, pixelExtent: pixelExtent,
                                             discardsColor: discardsColor) else {
            Log.error("GraphicsContext error: failed to create new context.")
            return rejectClip()
        }
        context.deviceClipBoundingRect = deviceClipBoundingRect
        if effect.projection != nil {
            context.drawRecordedLayer(contents, effect: effect, isMaskPlane: true)
        } else {
            contents.draw(in: context)
        }
        // A partial color layer may preserve successful siblings. A mask
        // needs every input before its alpha can be used or inverted.
        let texture = context.backdrop
        guard !context.contentBoundsState.hasFailedPaint,
              !context.drawingBackend.hasDroppedCommands,
              let resolved = _resolveMaskTexture(maskTexture, texture,
                                                  opacity: opacity, inverse: options.contains(.inverse),
                                                  sourceFrame: pixelExtent) else {
            Log.err("GraphicsContext error: unable to resolve mask image.")
            return rejectClip()
        }
        // Child content bounds already use the fixed drawing space.
        let ink = context.contentBoundsState
        installLayerMask(resolved, contents: contents, bounds: ink.hasCompositableContent ? ink.bounds : .null,
                         opacity: opacity, options: options, effect: effect)
        return true
    }

    private mutating func installLayerMask(_ texture: Texture, contents: any RBLayerExecutionContents,
                                           bounds: CGRect, opacity: Double, options: ClipOptions,
                                           effect: RBDisplayList.Layer.Effect) {
        setMaskPreservingClipBounds(texture)
        deviceClipBoundingRect = Self.resolvedLayerClipBoundingRect(
            deviceClipBoundingRect, layerBounds: bounds, opacity: opacity, options: options)
        pushClip(DrawingClip(transform: .identity, contents: .layer(contents, opacity, options), effect: effect))
    }

    // A single image contributes sampled alpha directly to coverage. Avoid
    // quantizing it through a color layer before the paint consumes the mask.
    private func makeImageClipMask(_ image: ImageDrawing, rect: CGRect,
                                   style: FillStyle, transform: CGAffineTransform, opacity: Float,
                                   inverse: Bool, hasNonrectangularClip: Bool) -> Texture? {
        var drawing = self
        drawing.transform = transform
        guard let source = drawing.prepareImage(image, rect: rect) else { return nil }
        guard let texture = commandBuffer.device.makeTexture(descriptor: TextureDescriptor(
            textureType: .type2D, pixelFormat: .r16Float,
            width: renderTargets.width, height: renderTargets.height,
            usage: [.renderTarget, .sampled])),
            let pass = beginRenderPass(viewport: viewport, renderTarget: texture,
                loadAction: .clear, clearColor: inverse ? .white : .clear, useStencil: false, useMSAA: false)
        else { return nil }
        defer { pass.end() }
        let alpha = Float(Float16(opacity))
        let result = drawing.encodeImagePrimitive(
            renderPass: pass,
            image: image,
            source: source,
            rect: rect,
            style: style,
            color: .white,
            clipOpacity: alpha,
            inverse: inverse,
            hasNonrectangularClip: hasNonrectangularClip)
        // Empty geometry leaves the clear value as the complete mask, zero
        // for a regular clip and one for an inverse clip.
        return result.succeeded ? texture : nil
    }
}
