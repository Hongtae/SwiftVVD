//
//  File: GraphicsContext+ClipResolution.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

extension GraphicsContext {
    // Bridge a prepared Glyph Clip to paint consumers that still sample masks.
    // The mask pass belongs to the Frame. State owns an independent copy of
    // the typed clip for prepared drawing and command replay.
    mutating func applyGlyphClip(_ clip: RBDisplayList.GenericClip<RBCoverage.Glyphs>,
                                layerBounds: CGRect) -> RenderBackend.PaintResult {
        guard recording == nil else { return .unsupported }
        let pixels = CGAffineTransform(translationX: contentOffset.x, y: contentOffset.y)
            .concatenating(CGAffineTransform(scaleX: contentScaleFactor, y: contentScaleFactor))
            .concatenating(CGAffineTransform(translationX: viewport.minX, y: viewport.minY))
        let logicalSize = viewport.size / contentScaleFactor
        let canonicalView = CGAffineTransform(translationX: contentOffset.x, y: contentOffset.y)
            .concatenating(CGAffineTransform(scaleX: 1 / logicalSize.width, y: 1 / logicalSize.height))
            .concatenating(CGAffineTransform(scaleX: 2, y: -2))
            .concatenating(CGAffineTransform(translationX: -1, y: 1))
        guard viewTransform == canonicalView else { return .unsupported }
        finish()
        let mask: Texture
        switch drawingBackend.preparedGlyphClipMask(clip, pixels: pixels, viewport: viewport) {
        case .unsupported: return .unsupported
        case .failed:
            rejectClip()
            return .failed
        case let .texture(texture): mask = texture
        }
        guard let combined = _resolveR8MaskTexture(maskTexture, mask) else {
            rejectClip()
            return .failed
        }
        setMaskPreservingClipBounds(combined)
        deviceClipBoundingRect = Self.resolvedLayerClipBoundingRect(deviceClipBoundingRect,
            layerBounds: layerBounds, opacity: Double(clip.alpha), options: clip.mode == 1 ? .inverse : [])
        storage.state.pointee.clip = RBDisplayList.CachedTransform(builder: storage.destinationList.builder)
            .transformClip(clip, tail: storage.state.pointee.clip)
        return .encoded
    }

    func resolvingClips(_ clip: RBDisplayList.ClipNode?,
                        primitiveBounds: CGRect) -> GraphicsContext? {
        func resolveMasks() -> GraphicsContext? {
            let values = clip?.values ?? []
            let alphas = values.map { ($0 as? RBDisplayList.GenericClip<RBCoverage.Primitive>)?.alpha ?? 1 }
            return resolvingClips(values, primitiveBounds: primitiveBounds,
                                  solidFillCoverage: true, clipAlphas: alphas)
        }
        guard let clip, clip.isRectangular else {
            return resolveMasks()
        }
        let pixels = viewTransform.concatenating(RBAffineTransform.clipToPixels(in: viewport))
        var node: RBDisplayList.ClipNode? = clip
        while let current = node {
            guard let primitive = current.clip as? RBDisplayList.GenericClip<RBCoverage.Primitive>,
                  primitive.coverage.rectangular(transform:
                    (RBAffineTransform(primitive.transform) * RBAffineTransform(pixels)).cgAffineTransform)
            else {
                return resolveMasks()
            }
            node = current.next
        }
        var context = self
        context.copyOnWrite()
        context.storage.state.pointee.maskTexture = nil
        context.storage.state.pointee.maskCoverageRect = nil
        context.storage.state.pointee.clip = clip
        // Rectangular clip prefixes are represented entirely by their outward
        // integer scissor. The item's analytic geometry may extend beyond its
        // semantic bounds, so those bounds must not further trim this scissor.
        context.storage.state.pointee.clipScissorRect =
            clip.bounds.applying(pixels).cgRect.integral.intersectionBounds(viewport)
        return context
    }

    // A style owns the clip that preceded it. Rebuild its backend mask in the
    // receiving coordinate space; recorded state never retains GPU resources.
    func resolvingClips(_ clips: [RBDisplayList.Clip], roundingRectangles: Bool = false,
                        primitiveBounds: CGRect? = nil, customLineCoverage: Bool = false,
                        solidFillCoverage: Bool = false, clipAlphas: [Float]? = nil,
                        rasterReceiver: RenderBackend.StyleRasterReceiver? = nil) -> GraphicsContext? {
        func solidPrimitiveLayer(_ clip: DrawingClip) -> (path: Path, style: FillStyle, options: ClipOptions, transform: CGAffineTransform, opacity: Float)? {
            guard clip.effect.projection == nil,
                  case let .layer(contents, opacity, options) = clip.contents,
                  contents.rootLayer?.firstFilter == nil,
                  options.subtracting(.inverse).isEmpty, (0...1).contains(opacity), let item = contents.singleItem, item.recording != nil, item.state.style == nil,
                  item.state.clip == nil, item.state.blendMode == .normal,
                  (0...1).contains(item.state.opacity),
                  RBDisplayList.Style.isFiniteInvertible(item.state.transform),
                  case let .fill(path, shading, style) = item.contents,
                  case let .color(color)? = shading.singleProperty,
                  item.state.deviceClipBoundingRect.contains(path.boundingBoxOfPath.applying(item.state.transform))
            else { return nil }
            switch path.storage {
            case .rect, .ellipse: break
            default: return nil
            }
            let alpha = Float(color.resolve(in: item.state.environment).opacity)
            guard (0...1).contains(alpha) else { return nil }
            let clipAlpha = Float(opacity) * Float(Float16(alpha)) * Float(Float16(item.state.opacity))
            return (path, style, options, item.state.transform.concatenating(clip.transform), clipAlpha)
        }

        var context = self
        context.copyOnWrite()
        let style = context.storage.state.pointee.style
        // Styles retain paint clips while clip rasterization uses neutral state.
        let hasNonrectangularPaintClip = style?.executionStyles.contains {
            $0.clip?.isRectangular == false
        } == true
        context.storage.state.pointee.style = nil
        context.storage.state.pointee.maskTexture = nil
        context.storage.state.pointee.maskCoverageRect = nil
        context.storage.state.pointee.clipScissorRect = nil
        context.storage.state.pointee.clip = nil
        context.clipBoundingRect = .infinite
        for (index, source) in clips.enumerated() {
            let clip = source.drawingCommand
            context.transform = clip.transform
            let count = context.recordedClipCount
            if solidFillCoverage, case let .path(_, _, options) = clip.contents,
               options == .inverse,
               clips.contains(where: {
                   if case .item = $0.drawingCommand.contents { return true }
                   // An immediate bitmap mask can still own its single image
                   // through a LayerClip when replay has reduced it to an ItemClip.
                   guard let layer = $0 as? RBDisplayList.LayerClip, layer.effect.isEmpty,
                         layer.contents.rootLayer?.firstFilter == nil,
                         let image = layer.contents.singleItem as? RBDisplayList.GenericItem<RBCoverage.Primitive, RBFill.Image>
                   else { return false }
                   return image.style == nil && image.clip == nil && image.blendMode == .normal
               }),
               let primitive = source as? RBDisplayList.GenericClip<RBCoverage.Primitive> {
                let pixels = CGAffineTransform(translationX: contentOffset.x, y: contentOffset.y)
                    .concatenating(CGAffineTransform(scaleX: contentScaleFactor, y: contentScaleFactor))
                    .concatenating(CGAffineTransform(translationX: viewport.minX, y: viewport.minY))
                guard let mask = context.drawingBackend.preparedPrimitiveClipMask(primitive, pixels: pixels,
                        viewport: context.viewport, preservesOutside: true),
                      let combined = context._resolveR8MaskTexture(context.maskTexture, mask) else {
                    context.rejectClip()
                    return nil
                }
                context.maskTexture = combined
                context.pushClip(clip)
            } else if roundingRectangles, clip.alpha == 1,
               case let .path(path, fillStyle, options) = clip.contents,
               !fillStyle.isAntialiased,
               context.lowerRectangularClip(path, options: options, roundingOutward: true) {
                context.pushClip(clip)
            } else if let primitiveBounds, case let .path(path, fillStyle, options) = clip.contents {
                let bounds = options.contains(.inverse) ? primitiveBounds
                    : primitiveBounds.intersectionBounds(path.boundingBoxOfPath.applying(clip.transform))
                guard context.clip(to: path, style: fillStyle, options: options, primitiveBounds: bounds,
                             opacity: clipAlphas?[index] ?? clip.alpha,
                             customLineCoverage: customLineCoverage,
                             solidFillCoverage: solidFillCoverage,
                             rasterReceiver: rasterReceiver) else { return nil }
            } else if solidFillCoverage, let primitiveBounds, let layer = solidPrimitiveLayer(clip) {
                context.transform = layer.transform
                let bounds = layer.options.contains(.inverse) ? primitiveBounds
                    : primitiveBounds.intersectionBounds(layer.path.boundingBoxOfPath.applying(context.transform))
                guard context.clip(to: layer.path, style: layer.style, options: layer.options,
                             primitiveBounds: bounds, opacity: layer.opacity, solidFillCoverage: true,
                             rasterReceiver: rasterReceiver) else { return nil }
            } else if customLineCoverage, let primitiveBounds, let layer = clip.hardRectangleLayer {
                context.transform = layer.transform
                let bounds = primitiveBounds.intersectionBounds(layer.path.boundingBoxOfPath.applying(context.transform))
                guard context.clip(to: layer.path, style: layer.style, options: [],
                             primitiveBounds: bounds, opacity: layer.opacity,
                             customLineCoverage: true) else { return nil }
                if context.recordedClipCount > count {
                    context.storage.state.pointee.replaceLastClip(with: source)
                }
            } else {
                guard clip.apply(to: &context, receivingBounds: solidFillCoverage ? primitiveBounds : nil,
                                 hasNonrectangularPaintClip: hasNonrectangularPaintClip) else { return nil }
            }
            if context.recordedClipCount == count {
                if case let .path(path, _, options) = clip.contents,
                   path.boundingBoxOfPath.isEmpty, options.contains(.inverse) { continue }
                if case let .layer(contents, _, options) = clip.contents,
                   options == .inverse, contents.isEmptyAlphaMask { continue }
                return nil
            }
        }
        context.transform = transform
        context.deviceClipBoundingRect = deviceClipBoundingRect
        context.storage.state.pointee.style = style
        if solidFillCoverage, context.hasRecordedClips, let primitiveBounds {
            let pixels = viewTransform.concatenating(RBAffineTransform.clipToPixels(in: viewport))
            let bounds = primitiveBounds.applying(pixels).integral.intersectionBounds(viewport)
            // Expanded hard geometry still receives clips only in the integer
            // domain of the item being drawn.
            context.storage.state.pointee.clipScissorRect =
                context.storage.state.pointee.clipScissorRect.map { $0.intersectionBounds(bounds) } ?? bounds
        }
        return context
    }
}

extension GraphicsContext.DrawingClip {
    // A single opaque hard rectangle retains primitive coverage and the layer
    // opacity. Complex layer contents continue to own a rendered mask.
    var hardRectangleLayer: (path: Path, style: FillStyle, transform: CGAffineTransform, opacity: Float)? {
        guard effect.projection == nil,
              case let .layer(contents, opacity, options) = self.contents,
              contents.rootLayer?.firstFilter == nil,
              options.isEmpty, (0...1).contains(opacity), let item = contents.singleItem,
              item.recording != nil, item.style == nil,
              item.state.clip == nil, item.state.blendMode == .normal,
              (0...1).contains(item.state.opacity),
              RBDisplayList.Style.isFiniteInvertible(item.state.transform),
              case let .fill(path, shading, style) = item.contents,
              !style.isAntialiased, case .rect = path.storage,
              case let .color(color)? = shading.singleProperty,
              color.resolve(in: item.state.environment).opacity == 1,
              item.state.deviceClipBoundingRect.contains(path.boundingBoxOfPath.applying(item.state.transform))
        else { return nil }
        let alpha = Float(Float16(Float(opacity) * Float(Float16(item.state.opacity))))
        return (path, style, item.state.transform.concatenating(transform), alpha)
    }
}
