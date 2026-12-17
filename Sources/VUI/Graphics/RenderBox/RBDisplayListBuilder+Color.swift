//
//  File: RBDisplayListBuilder+Color.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

extension RBDisplayList.Builder {
    static func canLowerColorFunction(
        _ function: RBColorMatrixFn,
        flags: RBColorFilterFlags,
        in layer: RBDisplayList.Layer
    ) -> Bool {
        guard layer.flags & 2 == 0 else { return false }
        var flags = flags
        let singleton = layer.singleItem
        if singleton != nil { flags.remove(.extractAlpha) }
        guard !function.test(.hasAlphaOffset, flags: flags) else { return false }
        if singleton?.alpha != 1 {
            guard function.test(.alphaIdentity, flags: flags),
                  !flags.contains(.premultiplied) || !function.test(.hasOffset, flags: flags)
            else { return false }
        }
        var current = layer.firstItem
        while let item = current {
            // Public Porter-Duff modes map to the compatible internal
            // blend range; public raw values use a different ordering.
            switch item.blendMode {
            case .normal, .clear, .copy, .sourceIn, .sourceOut, .sourceAtop,
                 .destinationOver, .destinationIn, .destinationOut, .destinationAtop, .xor: break
            default: return false
            }
            guard item.canAppendColorFunction(function, flags: flags) else { return false }
            current = item.next
        }
        return true
    }

    func lowerColorFunction(_ function: RBColorMatrixFn,
                            flags: RBColorFilterFlags,
                            in layer: RBDisplayList.Layer) -> Float {
        var flags = flags
        if layer.singleItem != nil { flags.remove(.extractAlpha) }
        var factor: Float = 1
        var current = layer.firstItem
        while let item = current {
            factor = item.appendColorFunction(function, flags: flags, using: self)
            current = item.next
        }
        return factor
    }

    func canApplyColorFunction(_ function: RBColorMatrixFn,
                               style: RBDisplayList.Style,
                               to item: RBDisplayList.Item) -> Bool {
        guard RBDisplayList.Style.isFiniteInvertible(style.transform) else { return false }
        let flags = RBColorFilterFlags(options: style.filterOptions,
                                       isPremultiplied: style.isPremultipliedColorFilter)
        // Only an unfiltered, single-paint group can transfer its
        // function without crossing a child operation.
        let singlePaint: RBDisplayList.Item?
        if let group = item as? RBDisplayList.LayerItem, group.effect.isEmpty,
           let layer = group.layer, layer.firstFilter == nil,
           let child = layer.singleItem, child.style == nil {
            singlePaint = child
        } else {
            singlePaint = nil
        }
        let tiled = item.hasTiledImagePaint || singlePaint?.hasTiledImagePaint == true ||
            (item as? RBDisplayList.LayerItem)?.layer?.hasInlineTiledColorFilter == true
        if tiled, (style as? RBDisplayList.ColorMatrixStyle)?.usesDefaultColorSpace != true,
           function.test(.alphaIdentity, flags: flags), !function.test(.identity, flags: flags),
           RBBlendFunction(blendMode: item.blendMode) != nil {
            return true
        }
        guard item.blendMode.mayDiscardAlpha else { return false }
        let hasImagePaint = item is RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Image> ||
            item is RBDisplayList.GenericItem1<RBCoverage.Path, RBFill.Image> ||
            singlePaint?.hasTiledImagePaint == true
        let hasCustomPaint = item is RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Custom> ||
            item is RBDisplayList.GenericItem1<RBCoverage.Path, RBFill.Custom>
        if hasCustomPaint,
           (style as? RBDisplayList.ColorMatrixStyle)?.usesDefaultColorSpace != true,
           style is RBDisplayList.ColorMatrixStyle ||
            style is RBDisplayList.ColorFilterStyle<RBColorStyle.Brightness> ||
            style is RBDisplayList.ColorFilterStyle<RBColorStyle.Saturation> ||
            style is RBDisplayList.ColorFilterStyle<RBColorStyle.Contrast> ||
            style is RBDisplayList.ColorFilterStyle<RBColorStyle.HueRotation> ||
            style is RBDisplayList.ColorFilterStyle<RBColorStyle.AlphaMultiply> ||
            style is RBDisplayList.ColorFilterStyle<RBColorStyle.ColorMultiply>,
           style.next == nil || style.canPrepareCustomGaussianChain ||
            style.canPrepareBrightnessContrastChain,
           style.filterOptions.isEmpty || style.filterOptions == .linearColor,
           item.blendMode == .normal {
            // Custom paint retains the color function on a Layer filter.
            // Its captured Clip belongs to that wrapper, independently of
            // a Clip installed later on the source paint. Typed receiving
            // discards command snapshots after the logical copy prepares it.
            return RBFilter.ColorMatrix(options: style.filterOptions,
                function: function,
                isPremultiplied: style.isPremultipliedColorFilter).canRenderPrepared
        }
        if style is RBDisplayList.ColorFilterStyle<RBColorStyle.Brightness> ||
            style is RBDisplayList.ColorFilterStyle<RBColorStyle.Saturation> ||
            style is RBDisplayList.ColorFilterStyle<RBColorStyle.Contrast> ||
            style is RBDisplayList.ColorFilterStyle<RBColorStyle.HueRotation> ||
            style is RBDisplayList.ColorFilterStyle<RBColorStyle.AlphaMultiply> ||
            style is RBDisplayList.ColorFilterStyle<RBColorStyle.ColorMultiply> ||
            style is RBDisplayList.ColorMatrixStyle, style.next == nil,
           (style as? RBDisplayList.ColorMatrixStyle)?.usesDefaultColorSpace != true,
           style.filterOptions.isEmpty || style.filterOptions == .linearColor,
           item.alpha == 1, item.blendMode == .normal,
           let wrapper = item as? RBDisplayList.LayerItem, wrapper.effect.isEmpty,
           wrapper.clip == nil || wrapper.clip?.next == nil &&
            wrapper.clip?.clip is RBDisplayList.GenericClip<RBCoverage.Primitive> &&
            wrapper.clip?.containsOnlyColorGaussianClips(transform: style.transform) == true,
           let child = wrapper.layer, child.canPrepareCustomGaussian,
           let blur = child.firstFilter as? RBDisplayList.GenericFilter<RBFilter.GaussianBlur>,
           blur.next == nil {
            // Preserve the Gaussian target before appending the outer
            // color filter; it cannot be folded into the source paint.
            return RBFilter.ColorMatrix(options: style.filterOptions, function: function,
                isPremultiplied: style.isPremultipliedColorFilter).canRenderPrepared
        }
        // Nonidentity alpha-preserving scalar functions retain the Image
        // clip on their filter Layer. No-op functions keep the original
        // command selection gate before their target transition is removed.
        if hasImagePaint, !(style is RBDisplayList.ColorMatrixStyle),
           function.test(.alphaIdentity, flags: flags), !function.test(.identity, flags: flags) {
            return true
        }
        // A mixed Gradient Style chain keeps its original input boundary;
        // only a complete single function enters the typed paint receiver.
        let hasGradientPaint = item is RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Gradient> ||
            item is RBDisplayList.GenericItem1<RBCoverage.Path, RBFill.Gradient> ||
            item is RBDisplayList.GenericItem1<RBCoverage.Stroke<RBCoverage.StrokeablePath>, RBFill.Gradient>
        if hasGradientPaint, style.next != nil { return false }
        guard item.recording == nil || style.clips.isEmpty else { return false }
        if let matrix = style as? RBDisplayList.ColorMatrixStyle, matrix.usesDefaultColorSpace { return false }
        // The projection adapter still establishes an intermediate texture
        // boundary. Keep its complete color chain until that receiver owns
        // the corresponding function and precision state.
        if style.next?.executionStyles.contains(where: {
            $0 is RBDisplayList.GeometryMatrixStyle<RBGeometryStyle.Projection>
        }) == true { return false }
        func hasPendingChildStyles(_ item: RBDisplayList.Item) -> Bool {
            // Recorded Path commands keep their target transition. A
            // command-free task copy has its own typed paint receiver.
            if item.recording != nil, item is RBDisplayList.GenericItem1<RBCoverage.Path, RBFill.Color> { return true }
            guard let item = item as? RBDisplayList.LayerItem, let layer = item.layer,
                  layer.firstFilter == nil else { return false }
            return layer.linkedItems.contains { $0.style != nil || hasPendingChildStyles($0) }
        }
        // A partially prepared command tree can still contain a Style
        // owned by its raster adapter. Do not move an outer function ahead
        // of that unconsumed child operation.
        guard singlePaint is RBDisplayList.GenericItem1<RBCoverage.Path, RBFill.Color> ||
            !hasPendingChildStyles(item) else { return false }
        // Sampled Image paint retains the function on a filter Layer.
        // Other command inputs keep their raster receiver until they can
        // consume the function without changing the input boundary.
        return function.test(.identity, flags: flags) || function.test(.alphaZero, flags: flags) ||
            (!function.test(.hasAlphaOffset, flags: flags) &&
                (hasImagePaint || item.canAppendColorFunction(function, flags: flags)))
    }

    // Recorded commands admit primitive color or sampled paint. Typed
    // paints retain alpha-producing matrices as separate Layer filters.
    func canLowerColorMatrix(_ item: RBDisplayList.Item,
                             style: RBDisplayList.ColorMatrixStyle) -> Bool {
        // A matrix with an alpha offset can paint the cleared attachment
        // of an empty child. Preserve the Layer as its filter input.
        let group = item as? RBDisplayList.LayerItem
        let filtersEmptyLayer = group?.layer?.isEmpty == true && group?.layer?.firstFilter == nil &&
            group?.effect.isEmpty == true && Float16(style.matrix.a5) != 0
        if item.blendMode == .copy,
           let paint = item as? RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Color>,
           paint.coverage.kind == 2, paint.coverage.mode == 1, paint.coverage.flags == 0,
           !style.isPremultiplied, !style.usesDefaultColorSpace, style.next == nil,
           style.clip == nil, item.clip == nil, RBDisplayList.Style.isFiniteInvertible(style.transform),
           Float16(style.matrix.a5) == 0, !style.isIdentityColorFilter {
            // The converted paint belongs to a normal child. The outer
            // copy replaces the destination with that child's clear border.
            return true
        }
        // Once every child has consumed its paint Style, its group
        // supplies the source texture for the outer alpha function.
        let preparedColors = group?.effect.isEmpty == true && group?.layer.map { layer in
            guard layer.firstFilter == nil, !layer.isEmpty, layer.scale == 0, layer.flags & 2 == 0,
                  layer.linkedItems.allSatisfy({
                      $0.style == nil && $0.blendMode == .normal && $0.hasPrimitiveColorFilterInput
                  }) else { return false }
            // Replay can discard a transparent command. Keep the Style
            // on its group so the matrix still runs on the clear layer.
            return layer.singleItem?.hasCompositableContent != false
        } == true && style.next == nil && style.filterOptions.isEmpty &&
            !style.isPremultiplied && Float16(style.matrix.a5) != 0
        // Keep the remaining color operations on the filter produced
        // by the alpha offset. They cannot be folded into the input paint.
        let colorChain = item.hasPrimitiveColorFilterInput && style.next is RBDisplayList.ColorMatrixStyle &&
            style.canPrepareLayerFilterChain && style.executionStyles.allSatisfy {
                $0 is RBDisplayList.ColorMatrixStyle && !$0.isPremultipliedColorFilter &&
                    $0.filterOptions == style.filterOptions
            }
        guard style.next == nil || colorChain, item.recording == nil || style.clips.isEmpty,
              !style.usesDefaultColorSpace, RBDisplayList.Style.isFiniteInvertible(style.transform),
              item.blendMode == .normal,
              item is RBDisplayList.LayerItem || !style.isPremultiplied && Float16(style.matrix.a5) != 0,
              filtersEmptyLayer || preparedColors || item.hasSampledColorFilterInput ||
                item.hasPrimitiveColorFilterInput ||
                item.recording == nil && (item is RBDisplayList.LayerItem ||
                    item is RBDisplayList.GenericItem1<RBCoverage.Path, RBFill.Color> ||
                    item is RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Color> ||
                    item is RBDisplayList.GenericItem1<RBCoverage.Path, RBFill.Image> ||
                    item is RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Image> ||
                    item is RBDisplayList.GenericItem1<RBCoverage.Path, RBFill.Gradient> ||
                    item is RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Gradient> ||
                    item is RBDisplayList.GenericItem1<RBCoverage.Path, RBFill.Custom> ||
                    item is RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Custom>) else { return false }
        return true
    }

    func applyColorMatrixFunction(_ function: RBColorMatrixFn,
                                  options: GraphicsContext.FilterOptions,
                                  to item: RBDisplayList.Item,
                                  transform: CGAffineTransform,
                                  clip: RBDisplayList.ClipNode?,
                                  isPremultiplied: Bool = false) -> RBDisplayList.Item? {
        let filter = RBDisplayList.GenericFilter(
            RBFilter.ColorMatrix(options: options, function: function, isPremultiplied: isPremultiplied))
        return applyLayerFilter(filter, to: item, basis: RBAffineTransform(transform), clip: clip)
    }
}
