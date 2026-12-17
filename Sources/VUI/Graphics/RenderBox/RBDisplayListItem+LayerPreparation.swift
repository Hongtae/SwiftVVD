//
//  File: RBDisplayListItem+LayerPreparation.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation

extension RBDisplayList.LayerItem {
    // A retained matrix can use the linear floating attachment. Keep
    // unrelated zero-scale groups on their own admission path.
    var canReceiveLinearColorMatrix: Bool {
        guard effect.isEmpty, style == nil, blendMode == .normal,
              let layer, !layer.isEmpty, layer.scale == 0, layer.flags & 2 == 0,
              let filter = layer.firstFilter as? RBDisplayList.GenericFilter<RBFilter.ColorMatrix>,
              filter.next == nil, filter.canRenderPrepared,
              filter.filter.options.isEmpty, !filter.filter.isPremultiplied else { return false }
        return layer.linkedItems.allSatisfy { item in
            guard let paint = item as? RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Color>
            else { return false }
            return paint.style == nil && paint.blendMode == .normal &&
                paint.coverage.strokeWidth == 0 && paint.coverage.blurDistance == 0 &&
                paint.fill.value.colorSpace == .sRGB &&
                paint.fill.canRenderComponents(allowingExtended: false)
        }
    }

    // Zero-scale preparation can splice a child into its parent. Admit only
    // paint families with a connected layer-output consumer before selecting
    // that path; unsupported families must not silently become separate targets.
    func canPrepareChild(options: RBDisplayList.RenderingOptions) -> Bool {
        guard let layer, style == nil, alpha.isFinite, (0...1).contains(alpha),
              blendMode == .normal || blendMode == .copy ||
                layer.canCompositeImage && effect.isEmpty &&
                RBBlendFunction(blendMode: blendMode) != nil,
              effect.isEmpty || effect.layerEffect?.canRenderPrepared == true,
              layer.scale.isFinite, layer.scale >= 0,
              layer.scale == 0 || layer.scale == 1 || alpha == 1 ||
                effect.isEmpty && layer.firstFilter is RBDisplayList.GenericFilter<RBFilter.GaussianBlur> &&
                layer.firstFilter?.next == nil &&
                (layer.singleItem is RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Color> ||
                 layer.singleItem is RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Image> ||
                 layer.singleItem is RBDisplayList.GenericItem1<RBCoverage.Path, RBFill.Image>),
              layer.flags & 0xc == 0,
              options.transform == .identity, options.pixels == .identity,
              options.opacity == 1 else { return false }

        if blendMode == .copy && !layer.canCompositeImage {
            guard canCopyChild(layer) else { return false }
        }
        if let clip, !clip.isRectangular {
            guard canPrepareMaskedChild(layer, clip: clip, options: options) else { return false }
        }
        var filter = layer.firstFilter
        while let current = filter {
            guard current.canRenderPrepared else { return false }
            filter = current.next
        }
        return canPrepareItems(in: layer, options: options)
    }

    private func canCopyChild(_ layer: RBDisplayList.Layer) -> Bool {
        // Copy replaces the complete receiving window, including the
        // transparent pixels outside the child paints.
        guard effect.isEmpty, layer.scale == 0, layer.flags & 0x2803 == 0,
              clip?.isRectangular != false else { return false }
        if let filter = layer.firstFilter {
            guard filter is RBDisplayList.GenericFilter<RBAlphaThresholdEffect>,
                  filter.next == nil, layer.hasMultipleItems else { return false }
            return layer.linkedItems.allSatisfy {
                $0 is RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Color> && $0.clip == nil
            }
        }

        // Flat paints use the same attachment-two and ending-Spill
        // consumers as a normal child. Keep nested scopes separate.
        return !layer.isEmpty && layer.linkedItems.allSatisfy {
            !($0 is RBDisplayList.LayerItem) && $0.style == nil &&
                $0.clip == nil && $0.blendMode == .normal
        }
    }

    private func canPrepareMaskedChild(_ layer: RBDisplayList.Layer,
                                       clip: RBDisplayList.ClipNode,
                                       options: RBDisplayList.RenderingOptions) -> Bool {
        // Inline children consume the mask at their ending Spill. Retained
        // child textures forward it to their final Image receiver instead.
        let hasImageBlur = effect.isEmpty && layer.hasClippedImageBlur
        let compositesImage = effect.isEmpty && layer.canCompositeImage
        let hasColorBlur = effect.isEmpty && layer.canPreparePrimitiveColorGaussian
        let hasCustomBlur = effect.isEmpty && layer.flags & 0x2801 == 0 && layer.canPrepareCustomGaussian
        let hasCustomClipPair = hasCustomBlur && clip.next != nil && clip.next?.next == nil &&
            clip.containsOnlyColorGaussianClips() && clip.containsOnlyCoverageClips()
        let clipsSupported = hasColorBlur ? clip.containsOnlyColorGaussianClips() :
            clip.containsOnlyCoverageClips(allowingInverse: hasImageBlur || compositesImage,
                                           allowingPaths: hasImageBlur) ||
            hasImageBlur && clip.next == nil && clip.clip is RBDisplayList.LayerClip
        guard clipsSupported, hasImageBlur || hasColorBlur || hasCustomClipPair || clip.next == nil,
              canRenderClips(options: options, allowsPath: hasImageBlur || hasColorBlur) else { return false }

        let hasPrimitiveBlur = effect.isEmpty && layer.canBlurPrimitives(under: clip)
        guard layer.scale == 0 || layer.scale == 1 ||
            (hasImageBlur || hasColorBlur || hasPrimitiveBlur) && layer.scale <= 1 else { return false }
        if !effect.isEmpty { return canPrepareMaskedEffect(layer) }
        if hasImageBlur || hasColorBlur || hasPrimitiveBlur || hasCustomBlur || compositesImage {
            return true
        }
        return layer.canEndMaskedSpill(under: clip)
    }

    private func canPrepareMaskedEffect(_ layer: RBDisplayList.Layer) -> Bool {
        // The scalar Effect consumes a retained alpha-only input. Its
        // inner filtered child stays separate from the receiving mask.
        if effect.layerEffect is RBDisplayList.GenericEffect<RBCustomEffect> {
            return layer.flags & 0x2801 == 0 && layer.firstFilter == nil &&
                layer.singleItem is RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Color>
        }
        guard effect.layerEffect is RBDisplayList.GenericEffect<RBAlphaThresholdEffect>,
              layer.flags & 0x2803 == 2, layer.firstFilter == nil,
              let child = layer.singleItem as? RBDisplayList.LayerItem else { return false }
        return child.clip == nil
    }

    private func canPrepareItems(in layer: RBDisplayList.Layer,
                                 options: RBDisplayList.RenderingOptions) -> Bool {
        let childOptions = RBDisplayList.RenderingOptions(transform: .identity, pixels: .identity,
            opacity: 1, viewport: options.viewport,
            permitsExtendedPrimitiveColor: options.permitsExtendedPrimitiveColor)
        if layer.scale == 0 {
            guard layer.flags & 1 == 0 else { return false }
            return layer.linkedItems.allSatisfy { source in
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
        return layer.linkedItems.allSatisfy { $0.canRenderPrepared(options: childOptions) }
    }
}

private extension RBDisplayList.Layer {
    var hasClippedImageBlur: Bool {
        guard flags & 0x2801 == 0, let blur = imageBlurFilter,
              blur.next == nil, blur.canRenderPrepared, singleItem?.clip == nil else { return false }
        return singleItem is RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Image> ||
            singleItem is RBDisplayList.GenericItem1<RBCoverage.Path, RBFill.Image>
    }

    func canBlurPrimitives(under clip: RBDisplayList.ClipNode) -> Bool {
        guard flags & 0x2801 == 0,
              let blur = firstFilter as? RBDisplayList.GenericFilter<RBFilter.GaussianBlur>,
              blur.canRenderPrepared, !isEmpty,
              let primitive = clip.clip as? RBDisplayList.GenericClip<RBCoverage.Primitive>
        else { return false }
        let matrix = blur.next as? RBDisplayList.GenericFilter<RBFilter.ColorMatrix>
        let following = matrix?.next as? RBDisplayList.GenericFilter<RBFilter.GaussianBlur>
        let followingGaussian = flags == 0x400 && hasMultipleItems &&
            matrix?.filter.function.hasAlphaOffset == false &&
            following?.next == nil && following?.canRenderPrepared == true
        let filteredShadow = scale == 1 && matrix != nil &&
            (matrix?.next == nil || followingGaussian)
        guard blur.next == nil || filteredShadow, singleItem != nil || flags & 2 == 0,
              primitive.alpha == 1, primitive.coverage.isHardLayerRectangle else { return false }
        return linkedItems.allSatisfy { source in
            guard let paint = source as?
                RBDisplayList.GenericItem<RBCoverage.Primitive, RBFill.Color> else { return false }
            let coverage = paint.coverage
            let hardRectangle = coverage.kind == 2 && coverage.flags == 0 &&
                coverage.blurDistance == 0 && coverage.cornerRadii == .zero
            // A grouped filtered shadow keeps hard source paints;
            // only the enclosing Layer consumes the captured mask.
            return (singleItem != nil && blur.next == nil || hardRectangle) &&
                (singleItem != nil || paint.blendMode == .normal) &&
                paint.clip == nil && paint.alpha == 1 &&
                // Reduced paint carries the internal scale while
                // the captured clip keeps its parent-space basis.
                (scale != 0 && scale != 1 ||
                 primitive.transform.a == paint.transform.a && primitive.transform.b == paint.transform.b &&
                 primitive.transform.c == paint.transform.c && primitive.transform.d == paint.transform.d) &&
                coverage.mode == 1 && coverage.aspect == 1 && coverage.strokeWidth == 0 &&
                (coverage.kind == 2 && coverage.flags == 0 && coverage.blurDistance == 0 ||
                 coverage.kind == 3 && coverage.flags == 6 && coverage.blurDistance.isFinite &&
                    coverage.blurDistance > 0)
        }
    }

    func canEndMaskedSpill(under clip: RBDisplayList.ClipNode) -> Bool {
        let singleThreshold = canApplyClippedThreshold(under: clip)
        let singleCustomColorFilter = hasClippedCustomMatrix
        guard flags & 0x2803 == 0, hasMultipleItems || singleThreshold || singleCustomColorFilter
        else { return false }
        if let filter = firstFilter {
            // Threshold consumes the unmasked child attachment. The
            // ending Spill applies the wrapper's coverage afterward.
            guard scale == 0,
                  singleCustomColorFilter || filter is RBDisplayList.GenericFilter<RBAlphaThresholdEffect>,
                  filter.next == nil,
                  singleCustomColorFilter || linkedItems.allSatisfy({
                      $0 is RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Color>
                  }) else { return false }
        }

        func hasConnectedPaint(_ source: RBDisplayList.Item) -> Bool {
            guard source.clip == nil else { return false }
            if let group = source as? RBDisplayList.LayerItem, let child = group.layer {
                guard group.style == nil, group.effect.isEmpty, child.scale == 0,
                      child.firstFilter == nil else { return false }
                return child.linkedItems.allSatisfy(hasConnectedPaint)
            }
            return source is RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Color> ||
                source is RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Image> ||
                source is RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Custom> ||
                source is RBDisplayList.GenericItem1<RBCoverage.Path, RBFill.Custom>
        }
        return linkedItems.allSatisfy(hasConnectedPaint)
    }

    private func canApplyClippedThreshold(under clip: RBDisplayList.ClipNode) -> Bool {
        guard firstFilter is RBDisplayList.GenericFilter<RBAlphaThresholdEffect>,
              let paint = singleItem as? RBDisplayList.GenericItem<RBCoverage.Primitive, RBFill.Color>,
              let primitive = clip.clip as? RBDisplayList.GenericClip<RBCoverage.Primitive>,
              paint.style == nil, paint.clip == nil, paint.alpha == 1,
              paint.blendMode == .normal, primitive.alpha == 1,
              primitive.transform.a == paint.transform.a, primitive.transform.b == paint.transform.b,
              primitive.transform.c == paint.transform.c, primitive.transform.d == paint.transform.d,
              paint.fill.value.colorSpace == .sRGB,
              paint.coverage.isHardLayerRectangle, primitive.coverage.isHardLayerRectangle
        else { return false }
        let components = paint.fill.value.components
        return components.indices.allSatisfy {
            components[$0].isFinite && (0...1).contains(components[$0])
        }
    }

    private var hasClippedCustomMatrix: Bool {
        guard scale == 0,
              let filter = firstFilter as? RBDisplayList.GenericFilter<RBFilter.ColorMatrix>,
              filter.next == nil, filter.filter.function.next == nil,
              filter.filter.canRenderPreparedCustomPaint,
              let paint = singleItem, paint.style == nil, paint.clip == nil,
              paint.blendMode == .normal else { return false }
        return paint is RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Custom> ||
            paint is RBDisplayList.GenericItem1<RBCoverage.Path, RBFill.Custom>
    }
}

private extension RBCoverage.Primitive {
    var isHardLayerRectangle: Bool {
        kind == 2 && mode == 1 && flags == 0 && aspect == 1 &&
            cornerRadii == .zero && strokeWidth == 0 && blurDistance == 0
    }
}
