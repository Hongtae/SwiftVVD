//
//  File: RBDisplayList+Receiving.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

extension RBDisplayList {
    // Snapshot the receiving constraints for one copy stage. Root clip and
    // range permissions follow the source. Prepared layers and target formats
    // are sampled again after logical replay or target promotion.
    struct Receiving {
        let format: PixelFormat
        let workingColorSpace: RBColorSpace
        let colorSpace: RBColorSpace
        let receiverClip: ClipNode?
        let scalarRoot: Bool
        // Admission depends on the whole receiving root, including a
        // later unstyled group. Reclassify after each preparation stage.
        enum ChildLayers {
            case none, styledOnly, includesUnstyled

            init(in layer: Layer) {
                self = .none
                for item in layer.linkedItems where item is LayerItem {
                    guard item.style != nil else {
                        self = .includesUnstyled
                        return
                    }
                    self = .styledOnly
                }
            }
        }

        let childLayers: ChildLayers
        let singleColorSource: Bool
        let preparesExtendedTarget: Bool
        let preparedLayerContents: Bool

        private var extendedTarget: Bool { format == .rgba16Float && workingColorSpace == .sRGB }
        private var linearTarget: Bool {
            format == .rgba16Float && workingColorSpace == .linearSRGB && colorSpace == .linearSRGB
        }
        private var unorm8: Bool { format == .rgba8Unorm || format == .bgra8Unorm }
        private var ordinaryTarget: Bool { workingColorSpace == .sRGB && unorm8 }

        func accepts(_ layer: Layer, copying: Bool = false) -> Bool {
            if copying { return layer.linkedItems.allSatisfy(canCopy) }
            return layer.linkedItems.allSatisfy { canReceive($0) }
        }

        private func canCopy(_ item: Item) -> Bool {
            guard acceptsColorRange(of: item),
                  item.style?.executionStyles.allSatisfy({
                      Style.isFiniteInvertible($0.transform)
                  }) != false,
                  item.recording != nil || item is LayerItem || canReceive(item)
            else { return false }
            return (item as? LayerItem)?.layer?.linkedItems.allSatisfy(canCopy) ?? true
        }

        private func canReceive(_ source: Item, inChild: Bool = false, allowsChildPaint: Bool = true,
                                allowsInnerPaintFilter: Bool = false,
                                floatingCustomFilter: Bool = false) -> Bool {
            guard canReceiveColorAndClip(source, inChild: inChild) else { return false }
            let floatingCopy = isFloatingCopy(source)
            guard canReceiveBlend(source, inChild: inChild, floatingCopy: floatingCopy),
                  canReceiveStyle(source, inChild: inChild, allowsInnerPaintFilter: allowsInnerPaintFilter)
            else { return false }
            if let group = source as? LayerItem, let child = group.layer {
                return canReceiveLayer(group, child: child, inChild: inChild,
                                       allowsChildPaint: allowsChildPaint,
                                       allowsInnerPaintFilter: allowsInnerPaintFilter,
                                       floatingCopy: floatingCopy)
            }
            return canReceivePaint(source, inChild: inChild, allowsChildPaint: allowsChildPaint,
                                   allowsInnerPaintFilter: allowsInnerPaintFilter,
                                   floatingCustomFilter: floatingCustomFilter)
        }

        private func acceptsColorRange(of item: Item) -> Bool {
            singleColorSource || extendedTarget || preparesExtendedTarget ||
                !item.requiresCommandColorRange
        }

        private func isPathOrStrokeColorGradientOrImage(_ source: Item) -> Bool {
            source is GenericItem<RBCoverage.Path, RBFill.Color> ||
                source is GenericItem<RBCoverage.Stroke<RBCoverage.StrokeablePath>, RBFill.Color> ||
                source is GenericItem<RBCoverage.Stroke<RBCoverage.StrokeablePath>, RBFill.Gradient> ||
                source is GenericItem<RBCoverage.Path, RBFill.Gradient> ||
                source is GenericItem<RBCoverage.Path, RBFill.Image>
        }

        private func canReceiveColorAndClip(_ source: Item, inChild: Bool) -> Bool {
            guard acceptsColorRange(of: source) else { return false }
            if let paint = source as? GenericItem1<RBCoverage.Primitive, RBFill.Color>,
               (0..<3).contains(where: { !(0...1).contains(paint.fill.value.components[$0]) }) {
                let extended = extendedTarget || preparesExtendedTarget
                guard paint.blendMode == .normal, workingColorSpace == .sRGB,
                      unorm8 || extended,
                      paint.fill.canRenderComponents(allowingExtended: singleColorSource || extended)
                else { return false }
            }
            // The receiver clip belongs to the root Item. A child group
            // applies it when compositing, after its paints have rendered.
            let hasPaintClip = source.clip != nil || !inChild && receiverClip != nil
            if source is GenericItem<RBCoverage.Stroke<RBCoverage.StrokeablePath>, RBFill.Gradient> {
                guard !inChild, !scalarRoot else { return false }
            }
            if let gradient = source as? GenericItem<RBCoverage.Primitive, RBFill.Gradient>,
               gradient.coverage.kind != 1, hasPaintClip {
                guard !inChild, !scalarRoot, ordinaryTarget else { return false }
            }
            if hasPaintClip, isPathOrStrokeColorGradientOrImage(source) {
                // Child Path colors use the task's ClipInfo and coverage
                // attachment before the enclosing Layer's filter is applied.
                guard !inChild || source.hasTiledImagePaint ||
                    source is GenericItem<RBCoverage.Path, RBFill.Color>,
                      !scalarRoot, ordinaryTarget else { return false }
            }
            return true
        }

        // A color function can promote the backdrop before the next
        // command copies its converted rectangle and transparent border.
        private func isFloatingCopy(_ source: Item) -> Bool {
            if extendedTarget, let group = source as? LayerItem, group.blendMode == .copy,
               group.effect.isEmpty, group.style == nil, group.clip == nil,
               let child = group.layer, child.firstFilter == nil,
               let paint = child.singleItem as? GenericItem1<RBCoverage.Primitive, RBFill.Color> {
                return paint.coverage.kind == 2 && paint.coverage.mode == 1 &&
                    paint.coverage.flags == 0 && paint.coverage.strokeWidth == 0 &&
                    paint.coverage.blurDistance == 0 && paint.style == nil && paint.clip == nil &&
                    paint.blendMode == .normal
            }
            return false
        }

        private func canReceiveBlend(_ source: Item, inChild: Bool, floatingCopy: Bool) -> Bool {
            guard source.blendMode != .normal else { return true }
            let customMultiply = source.blendMode == .multiply &&
                (source is GenericItem1<RBCoverage.Primitive, RBFill.Custom> ||
                 source is GenericItem1<RBCoverage.Path, RBFill.Custom>)
            let customCopy = source.blendMode == .copy &&
                (source is GenericItem1<RBCoverage.Primitive, RBFill.Custom> ||
                 source is GenericItem1<RBCoverage.Stroke<RBCoverage.StrokeablePath>, RBFill.Custom>)
            let imageLayer = (source as? LayerItem)?.layer?.canCompositeImage == true
            let copyLayer = source is LayerItem && source.blendMode == .copy &&
                (source.style == nil || source.style is AlphaThresholdStyle) &&
                source.clip?.isRectangular != false
            let primitiveColor = source is GenericItem1<RBCoverage.Primitive, RBFill.Color>
            let acceptsRectangularClip = primitiveColor ||
                source is GenericItem1<RBCoverage.Primitive, RBFill.Gradient> ||
                source is GenericItem1<RBCoverage.Primitive, RBFill.Custom> ||
                source.blendMode == .difference && source is GenericItem1<RBCoverage.Primitive, RBFill.Image>
            // Connected paint blends keep their Item and prepared clip in
            // the complete root. Other paints and child targets retain
            // their separate receiving contracts.
            let tiled = source.hasTiledImagePaint
            guard RBBlendFunction(blendMode: source.blendMode) != nil,
                  !inChild || customMultiply || imageLayer || tiled,
                  imageLayer || copyLayer || customCopy || customMultiply || source is GenericItem<RBCoverage.Primitive, RBFill.Color> ||
                    source is GenericItem<RBCoverage.Primitive, RBFill.Image> ||
                    source is GenericItem<RBCoverage.Primitive, RBFill.Gradient> ||
                    (source as? GenericItem1<RBCoverage.Primitive, RBFill.Custom>).map({
                        $0.blendMode == .copy || $0.blendMode == .clear
                    }) == true ||
                    isPathOrStrokeColorGradientOrImage(source),
                  copyLayer || source.style == nil,
                  customCopy || tiled || receiverClip == nil ||
                    primitiveColor && receiverClip?.isGlyphClipWithRectangularTail == true ||
                    acceptsRectangularClip && receiverClip?.isRectangular == true,
                  !scalarRoot, workingColorSpace == .sRGB,
                  floatingCopy || unorm8 else { return false }
            return true
        }

        private func canReceiveStyle(_ source: Item, inChild: Bool, allowsInnerPaintFilter: Bool) -> Bool {
            let image = (source as? GenericItem1<RBCoverage.Path, RBFill.Image>)?.fill.image ??
                (source as? GenericItem1<RBCoverage.Primitive, RBFill.Image>)?.fill.image
            if let image, ![.none, .low].contains(image.interpolation) { return false }
            if let style = source.style {
                guard childLayers != .none, inChild || source is LayerItem,
                      Style.isFiniteInvertible(style.transform) else { return false }
                if let shadow = style as? ShadowStyle {
                    guard source is LayerItem, shadow.canPrepareLayer,
                          let threshold = shadow.next as? AlphaThresholdStyle,
                          threshold.next == nil, threshold.effect.canRenderPrepared,
                          threshold.filterOptions.isEmpty,
                          threshold.canPrepareLayerClip,
                          Style.isFiniteInvertible(threshold.transform) else { return false }
                } else if let matrix = style as? ColorMatrixStyle {
                    guard style.next == nil || source is LayerItem && style.canPrepareLayerFilterChain,
                          !matrix.usesDefaultColorSpace,
                          !matrix.isPremultiplied || source is LayerItem else { return false }
                } else if let multiply = style as? ColorFilterStyle<RBColorStyle.ColorMultiply> {
                    guard multiply.clip == nil, multiply.filterOptions.isEmpty else { return false }
                    if let threshold = multiply.next as? AlphaThresholdStyle {
                        // The receiving copy lowers RGB into the child paints
                        // and extracts alpha into the wrapper before Threshold.
                        guard source is LayerItem, threshold.next == nil,
                              threshold.effect.canRenderPrepared, threshold.filterOptions.isEmpty,
                              threshold.canPrepareLayerClip,
                              Style.isFiniteInvertible(threshold.transform) else { return false }
                    } else {
                        guard multiply.next == nil,
                              source is GenericItem<RBCoverage.Path, RBFill.Color> else { return false }
                    }
                } else if let blur = style as? FilterStyle<RBFilter.GaussianBlur> {
                    if source is LayerItem {
                        let tiled = (source as? LayerItem)?.layer?.canCompositeTiledImage == true
                        guard blur.canPrepareLayerFilter || blur.canPrepareLayerThreshold ||
                            tiled && blur.canPrepareImageLayerFilter else { return false }
                    } else {
                        guard allowsInnerPaintFilter, blur.canPrepareImageLayerFilter,
                              source is GenericItem1<RBCoverage.Path, RBFill.Image> ||
                                source is GenericItem1<RBCoverage.Primitive, RBFill.Image> else { return false }
                    }
                } else if let threshold = style as? AlphaThresholdStyle {
                    guard style.next == nil, source is LayerItem, threshold.effect.canRenderPrepared,
                          threshold.filterOptions.isEmpty,
                          threshold.canPrepareLayerClip else { return false }
                } else { return false }
            }
            return true
        }

        private func canReceivePaint(_ source: Item, inChild: Bool, allowsChildPaint: Bool,
                                     allowsInnerPaintFilter: Bool, floatingCustomFilter: Bool) -> Bool {
            let color = source is GenericItem<RBCoverage.Primitive, RBFill.Color> ||
                source is GenericItem<RBCoverage.Glyphs, RBFill.Color> ||
                source is GenericItem<RBCoverage.Path, RBFill.Color> ||
                source is GenericItem<RBCoverage.Stroke<RBCoverage.StrokeablePath>, RBFill.Color>
            if let primitive = source as? GenericItem<RBCoverage.Primitive, RBFill.Color>,
               primitive.coverage.strokeWidth > 0 || primitive.coverage.blurDistance > 0,
               !ordinaryTarget, !extendedTarget || primitive.coverage.blurDistance != 0 {
                return false
            }
            let childPaintStyle: Bool
            if let matrix = source.style as? ColorMatrixStyle {
                childPaintStyle = allowsInnerPaintFilter && Float16(matrix.matrix.a5) != 0
            } else if let blur = source.style as? FilterStyle<RBFilter.GaussianBlur> {
                childPaintStyle = allowsInnerPaintFilter && blur.canPrepareImageLayerFilter
            } else {
                childPaintStyle = source.style == nil
            }
            guard color || (!inChild || allowsChildPaint && childPaintStyle) && (source is GenericItem<RBCoverage.Primitive, RBFill.Gradient> ||
                source is GenericItem<RBCoverage.Stroke<RBCoverage.StrokeablePath>, RBFill.Gradient> ||
                source is GenericItem<RBCoverage.Path, RBFill.Gradient> ||
                source is GenericItem<RBCoverage.Path, RBFill.Image> ||
                source is GenericItem<RBCoverage.Primitive, RBFill.Image> ||
                source is GenericItem<RBCoverage.Primitive, RBFill.Custom> ||
                source is GenericItem<RBCoverage.Stroke<RBCoverage.StrokeablePath>, RBFill.Custom> ||
                source is GenericItem<RBCoverage.Path, RBFill.Custom>) else { return false }
            if ordinaryTarget { return true }
            guard source.style == nil else { return false }
            return source is GenericItem<RBCoverage.Primitive, RBFill.Color> ||
                source is GenericItem<RBCoverage.Primitive, RBFill.Image> ||
                extendedTarget && (source is GenericItem<RBCoverage.Glyphs, RBFill.Color> ||
                    source is GenericItem<RBCoverage.Path, RBFill.Color> ||
                    source is GenericItem<RBCoverage.Stroke<RBCoverage.StrokeablePath>, RBFill.Color>) ||
                floatingCustomFilter
        }

        private func canReceiveLayer(_ group: LayerItem, child: Layer, inChild: Bool,
                                     allowsChildPaint: Bool, allowsInnerPaintFilter: Bool,
                                     floatingCopy: Bool) -> Bool {
            // An empty child still owns its filters. Inline preparation
            // retains their full output bounds and consumes the cleared
            // layer attachment before the ending Spill composites it.
            // A separate Threshold samples the child texture after its filters.
            // Its outer LayerItem owns the effect even when the child has no Threshold filter.
            let thresholdEffect = group.effect.layerEffect as? GenericEffect<RBAlphaThresholdEffect>
            let customEffect = group.effect.layerEffect as? GenericEffect<RBCustomEffect>
            let hasThreshold = group.style is AlphaThresholdStyle || containsThreshold(child) || thresholdEffect != nil
            // The outer layer owns opacity even when its sole child has
            // already lowered Threshold onto an attachment filter.
            let wrapsPreparedThreshold = preparedLayerContents && child.firstFilter == nil &&
                (child.singleItem as? LayerItem)?.layer?.hasSingleHardRectangleThreshold == true
            // A connected color filter keeps the complete child target
            // transition, including a plain Primitive source.
            let hasColorFilter = child.firstFilter is GenericFilter<RBFilter.ColorMatrix>
            let hasPrimitiveBlur = group.style == nil && supportsPrimitiveBlur(child)
            if !inChild, group.style == nil, group.blendMode != .copy,
               !containsPreparedPaint(child), !hasThreshold, !wrapsPreparedThreshold,
               customEffect == nil {
                let primitiveColors = child.linkedItems.allSatisfy {
                    $0 is GenericItem<RBCoverage.Primitive, RBFill.Color>
                }
                guard hasPrimitiveBlur || hasColorFilter && primitiveColors ||
                      child.firstFilter == nil && child.hasMultipleItems else { return false }
            }
            // The receiving copy prepares children before applying an
            // outer color function. Alpha-producing matrices stay on
            // that Layer as filters after its child paint is prepared.
            // Connected retained filters preserve their task's target and
            // the wrapper's separate opacity consumer.
            let hasImageBlur: Bool
            if !inChild || allowsInnerPaintFilter,
               let blur = child.imageBlurFilter,
               blur.next == nil, blur.canRenderPrepared, child.scale.isFinite,
               child.scale >= 0, child.scale <= 1,
               child.singleItem is GenericItem1<RBCoverage.Path, RBFill.Image> ||
                child.singleItem is GenericItem1<RBCoverage.Primitive, RBFill.Image> {
                hasImageBlur = true
            } else {
                hasImageBlur = false
            }
            let hasImageColorFilter = child.hasInlineTiledColorFilter
            let hasCustomBlur = group.style == nil && child.canPrepareCustomGaussian
            let hasCustomColorFilter = group.style == nil && supportsCustomColorFilter(child)
            let hasThresholdBlur = group.style == nil && supportsThresholdBlur(child)
            if childLayers == .includesUnstyled {
                var filter = child.firstFilter
                while let current = filter {
                    guard current is GenericFilter<RBFilter.ColorMatrix> ||
                          current is GenericFilter<RBAlphaThresholdEffect> || hasImageBlur || hasPrimitiveBlur ||
                          hasCustomBlur ||
                          hasThresholdBlur && current is GenericFilter<RBFilter.GaussianBlur> else { return false }
                    filter = current.next
                }
            }
            let floatingImageBlur = hasImageBlur && format == .rgba16Float &&
                workingColorSpace == .linearSRGB && colorSpace == .linearSRGB
            let linearColor = linearTarget && !scalarRoot && group.canReceiveLinearColorMatrix
            let floatingPrimitiveBlur = hasPrimitiveBlur && extendedTarget && colorSpace == .sRGB
            // A retained color matrix can promote the target after replay.
            // Only its single prepared Custom primitive inherits that permission.
            let floatingCustomFilter = hasCustomColorFilter && extendedTarget && colorSpace == .sRGB &&
                group.effect.isEmpty && !scalarRoot &&
                child.singleItem is GenericItem1<RBCoverage.Primitive, RBFill.Custom>
            guard group.effect.isEmpty || thresholdEffect?.canRenderPrepared == true ||
                    customEffect?.canRenderPrepared == true,
                  child.scale == 0 || hasImageBlur || hasThresholdBlur || hasPrimitiveBlur || hasCustomBlur,
                  ordinaryTarget || floatingCopy || floatingImageBlur || floatingPrimitiveBlur ||
                    floatingCustomFilter || linearColor else { return false }
            // A single tiled paint can move under a blur either before or
            // after its matrix has been lowered into a child layer. Keep
            // both forms on the same receiving path as sibling paints.
            let innerMatrix = allowsInnerPaintFilter && hasColorFilter && child.firstFilter?.next == nil
            let tiledBlur = group.style is FilterStyle<RBFilter.GaussianBlur> && child.canCompositeTiledImage
            let allowsPaint = allowsChildPaint && (group.style == nil || tiledBlur) &&
                (child.firstFilter == nil || hasImageBlur || hasPrimitiveBlur ||
                 hasCustomBlur || hasCustomColorFilter || hasImageColorFilter || innerMatrix)
            let inner = child.singleItem
            let allowsInnerFilter = allowsPaint && child.firstFilter == nil &&
                (child.hasMultipleItems || inner?.hasTiledImagePaint == true ||
                    (inner as? LayerItem)?.layer?.singleItem?.hasTiledImagePaint == true)
            return child.linkedItems.allSatisfy {
                canReceive($0, inChild: true, allowsChildPaint: allowsPaint,
                           allowsInnerPaintFilter: allowsInnerFilter, floatingCustomFilter: floatingCustomFilter)
            }
        }

        private func supportsPrimitiveBlur(_ child: Layer) -> Bool {
            var retainedFilter = child.firstFilter
            while let current = retainedFilter {
                guard current.canRenderPrepared,
                      current is GenericFilter<RBFilter.GaussianBlur> ||
                        current is GenericFilter<RBFilter.ColorMatrix> else {
                    return false
                }
                retainedFilter = current.next
            }
            guard let blur = child.firstFilter as? GenericFilter<RBFilter.GaussianBlur>,
                  blur.canRenderPrepared, child.scale.isFinite,
                  child.scale >= 0, child.scale <= 1,
                  child.firstItem != nil, child.linkedItems.allSatisfy({ item in
                      guard let paint = item as? GenericItem1<RBCoverage.Primitive, RBFill.Color> else { return false }
                      return paint.style == nil && paint.clip == nil && paint.alpha == 1 && paint.blendMode == .normal
                  }) else { return false }
            return true
        }

        private func supportsCustomColorFilter(_ child: Layer) -> Bool {
            guard child.scale == 0,
                  let matrix = child.firstFilter as? GenericFilter<RBFilter.ColorMatrix>,
                  matrix.next == nil,
                  matrix.filter.function.next == nil ||
                   matrix.filter.options.isEmpty && !matrix.filter.isPremultiplied &&
                       matrix.filter.function.isBrightnessContrastPair,
                  matrix.filter.canRenderPreparedCustomPaint,
                  let paint = child.singleItem,
                  paint.style == nil, paint.blendMode == .normal,
                  paint is GenericItem1<RBCoverage.Primitive, RBFill.Custom> ||
                   paint is GenericItem1<RBCoverage.Path, RBFill.Custom> else { return false }
            return true
        }

        private func supportsThresholdBlur(_ child: Layer) -> Bool {
            guard let threshold = child.firstFilter as? GenericFilter<RBAlphaThresholdEffect>,
                  threshold.canRenderPrepared, threshold.next != nil,
                  child.scale == 0 || child.scale == 1 else { return false }
            var filter = threshold.next
            while let current = filter {
                guard let blur = current as? GenericFilter<RBFilter.GaussianBlur>,
                      blur.canRenderPrepared else { return false }
                filter = current.next
            }
            return true
        }

        private func containsPreparedPaint(_ layer: Layer) -> Bool {
            layer.linkedItems.contains { item in
                if item is GenericItem<RBCoverage.Path, RBFill.Color> ||
                   item is GenericItem<RBCoverage.Stroke<RBCoverage.StrokeablePath>, RBFill.Color> ||
                   item is GenericItem<RBCoverage.Path, RBFill.Image> ||
                   item is GenericItem<RBCoverage.Primitive, RBFill.Image> ||
                   item is GenericItem<RBCoverage.Stroke<RBCoverage.StrokeablePath>, RBFill.Gradient> ||
                   item is GenericItem<RBCoverage.Path, RBFill.Gradient> ||
                   item is GenericItem<RBCoverage.Primitive, RBFill.Gradient> ||
                   item is GenericItem<RBCoverage.Path, RBFill.Custom> ||
                   item is GenericItem<RBCoverage.Primitive, RBFill.Custom> { return true }
                return (item as? LayerItem)?.layer.map { containsPreparedPaint($0) } ?? false
            }
        }

        private func containsThreshold(_ layer: Layer) -> Bool {
            var filter = layer.firstFilter
            while let current = filter {
                if current is GenericFilter<RBAlphaThresholdEffect> { return true }
                filter = current.next
            }
            return false
        }
    }
}
