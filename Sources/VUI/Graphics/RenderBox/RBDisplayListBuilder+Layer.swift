//
//  File: RBDisplayListBuilder+Layer.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

extension RBDisplayList.Builder {
    func projectionStyleDraw(_ item: RBDisplayList.Item,
                             in layer: RBDisplayList.Layer,
                             matrix: RBProjectionMatrix,
                             basis: RBAffineTransform,
                             clip: RBDisplayList.ClipNode?,
                             clipBounds: CGRect) -> Bool {
        if item.blendMode.mayDiscardAlpha, let affine = matrix.affineTransform {
            affineStyleDraw(item, in: layer, transform: affine, basis: basis,
                            clip: clip, clipBounds: clipBounds)
            return true
        }
        // Filtered inputs keep their existing executor until the Effect
        // bridge supplies retained root filters to its source pass.
        if let item = item as? RBDisplayList.LayerItem, item.layer?.firstFilter != nil { return false }
        guard RBDisplayList.Style.isFiniteInvertible(basis.cgAffineTransform),
              matrix.values.allSatisfy(\.isFinite), matrix.projectionTransform.isInvertible
        else { return false }
        var inverse = basis
        inverse.invert()
        let compound = (inverse * matrix) * basis
        let item = ensureLayer(item, flags: 0x30a, scale: 0)
        let combined = item.effect.projection.map { $0.value * compound } ?? compound
        item.effect = RBDisplayList.Layer.Effect(projection: combined)
        item.clip = joinClipLists(item.clip, clip)
        if item.recording != nil {
            item.recording!.state.deviceClipBoundingRect = item.recording!.state.deviceClipBoundingRect
                .intersectionBounds(clipBounds)
        }
        draw(item, in: layer)
        return true
    }

    func affineStyleDraw(_ item: RBDisplayList.Item,
                         in layer: RBDisplayList.Layer,
                         transform: RBAffineTransform,
                         basis: RBAffineTransform,
                         clip: RBDisplayList.ClipNode?,
                         clipBounds: CGRect) {
        var inverse = basis
        inverse.invert()
        let compound = (inverse * transform) * basis
        if compound != .identity {
            let style = item.style
            item.style = nil
            item.applyTransform(RBDisplayList.CachedTransform(builder: self, transform: compound.cgAffineTransform),
                                applyingOuterState: false)
            item.style = style
        }
        item.clip = joinClipLists(item.clip, clip)
        // The command adapter's receiving domain follows the consumed
        // Style boundary independently of the retained clip objects.
        if item.recording != nil {
            item.recording!.state.deviceClipBoundingRect = item.recording!.state.deviceClipBoundingRect
                .intersectionBounds(clipBounds)
        }
        draw(item, in: layer)
    }

    func joinClipLists(_ first: RBDisplayList.ClipNode?,
                       _ second: RBDisplayList.ClipNode?) -> RBDisplayList.ClipNode? {
        guard var current = first else { return second }
        guard var result = second else { return first }
        while true {
            result = RBDisplayList.ClipNode(clip: current.clip, next: result, heap: heap)
            guard let next = current.next else { return result }
            current = next
        }
    }

    // Color functions first try the existing Item receiver. Other filters
    // and rejected color functions keep their retained Layer boundary.
    func applyLayerFilter(_ filter: RBDisplayList.LayerFilter,
                          to item: RBDisplayList.Item,
                          basis: RBAffineTransform,
                          clip: RBDisplayList.ClipNode?) -> RBDisplayList.Item? {
        if let color = filter as? RBDisplayList.GenericFilter<RBFilter.ColorMatrix> {
            let function = color.filter.function
            let flags = color.filter.colorFlags
            if function.test(.identity, flags: flags) {
                // An identity does not change sampled paint. Keep the
                // original target and any range already required by an
                // earlier operation. Scalar color still uses its adapter.
                switch item.recording?.shading?.storage {
                case .gradient, .resolved(.gradient), .resolved(.fillGradient):
                    break
                default:
                    if !item.hasTiledImagePaint {
                        item.recording?.preservesColorFunctionRange = true
                    }
                }
                return item
            }
            if item.blendMode.mayDiscardAlpha {
                if function.test(.alphaZero, flags: flags) {
                    item.destroy()
                    return nil
                }
                if !function.test(.hasAlphaOffset, flags: flags),
                   item.canAppendColorFunction(function, flags: flags) {
                    _ = item.appendColorFunction(function, flags: flags, using: self)
                    item.clip = joinClipLists(item.clip, clip)
                    return item
                }
            }
        }
        var flags: UInt32 = 0
        if filter.commutesWithClip { flags |= 0x80 }
        if filter.commutesWithScale { flags |= 0x200 }
        var scale: Float = 0
        if let gaussian = filter as? RBDisplayList.GenericFilter<RBFilter.GaussianBlur> {
            precondition(gaussian.filter.options.subtracting([.opaque, .dithersResult]).isEmpty)
            scale = gaussian.filter.layerScale(basis.scale())
            flags |= 9 | UInt32(gaussian.filter.flags & 8) << 3
        } else {
            precondition(filter is RBDisplayList.GenericFilter<RBFilter.ColorMatrix> ||
                         filter is RBDisplayList.GenericFilter<RBAlphaThresholdEffect>)
        }
        let item = ensureLayer(item, flags: flags, scale: scale)
        item.clip = joinClipLists(item.clip, clip)
        let layer = item.layer!
        let effectiveScale = Double(layer.scale != 0 ? layer.scale : 1)
        let folded = RBAffineTransform(x: basis.x * effectiveScale,
                                      y: basis.y * effectiveScale,
                                      origin: basis.origin * effectiveScale)
        filter.applyTransform(RBDisplayList.CachedTransform(builder: self, transform: folded.cgAffineTransform))
        layer.appendFilter(filter)
        return item
    }

    // Prepared mask children keep their retained filter when the outer
    // unfiltered wrapper transfers ownership into its Clip.
    func clipLayer(_ layer: RBDisplayList.Layer,
                   in state: inout RBDisplayList.State,
                   opacity: Float,
                   mode: UInt8) -> Bool {
        guard profile.rawValue != 0, opacity.isFinite, opacity > 0, opacity <= 1,
              mode <= 1, layer.firstFilter == nil, layer.scale == 0, layer.flags & 0x144d == 0,
              let wrapper = layer.singleItem as? RBDisplayList.LayerItem,
              wrapper.style == nil, wrapper.blendMode == .normal,
              wrapper.effect.isEmpty, let child = wrapper.layer,
              child.scale.isFinite, child.scale >= 0, child.flags & 0xe == 0
        else { return false }
        let hasImageBlur = child.firstFilter is RBDisplayList.GenericFilter<RBFilter.GaussianBlur> &&
            (child.singleItem is RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Image> ||
                child.singleItem is RBDisplayList.GenericItem1<RBCoverage.Path, RBFill.Image>)
        let hasPrimitiveBlur = child.firstFilter is RBDisplayList.GenericFilter<RBFilter.GaussianBlur> &&
            child.singleItem is RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Color>
        let hasPrimitiveThreshold = mode == 0 &&
            child.firstFilter is RBDisplayList.GenericFilter<RBAlphaThresholdEffect> &&
            child.singleItem is RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Color>
        let hasColorFilter: Bool
        if let filter = child.firstFilter as? RBDisplayList.GenericFilter<RBFilter.ColorMatrix>,
           let input = child.singleItem, input.canMakeClip {
            // The drawable receiver samples the filtered mask in its own
            // raster domain. Canvas publication can discard the RGB filter
            // and reduce the Image clip during its receiving copy.
            let needsSampledMask = profile.rawValue == 2 && input.hasSampledColorFilterInput &&
                filter.filter.function.test(.alphaIdentity, flags: filter.filter.colorFlags)
            hasColorFilter = !needsSampledMask
        } else {
            hasColorFilter = false
        }
        let preparesImageClips = hasImageBlur
        let preparesColorClips = child.canPreparePrimitiveColorGaussian
        let clipsSupported = wrapper.clip.map { clips in
            if preparesColorClips { return clips.containsOnlyColorGaussianClips() }
            return clips.containsOnlyCoverageClips(allowingInverse: preparesImageClips,
                allowingPaths: preparesImageClips) && (preparesImageClips || clips.next == nil)
        } ?? true
        guard clipsSupported,
              child.scale == 0 || (hasImageBlur || hasPrimitiveBlur) && child.scale <= 1,
              let filter = child.firstFilter, filter.next == nil,
              (filter.canRenderPrepared && (hasImageBlur || hasPrimitiveBlur || hasPrimitiveThreshold)) ||
                (filter.canRenderInline && hasColorFilter) else { return false }
        let simplified = simplifyClipLayer(layer, inverse: mode == 1)
        if let item = simplified.item {
            state.append(item.clip, inverse: false)
            item.clip = nil
            var clips = RBVector<4, RBDisplayList.Clip>()
            item.makeClip(using: self, alpha: opacity, mode: mode, into: &clips)
            for index in 0..<clips.count { state.push(clips[index]) }
        }
        if let retained = simplified.layer {
            retained.discardColor()
            let contents = RBLayerExecutionView(layer: retained, profile: profile)
            let command = GraphicsContext.DrawingClip(transform: .identity,
                contents: .layer(contents, Double(opacity), mode == 1 ? .inverse : []))
            state.push(RBDisplayList.LayerClip(heap: heap, contents: contents, opacity: opacity,
                mode: mode, command: command, ownsPrimaryLayer: true))
        }
        return true
    }

    // The Item has already passed through preparation in Layer.copy.
    // A retained Threshold filter owns its primitive; only an unfiltered
    // outer wrapper can transfer the single Item out of its Layer.
    func simplifyClipLayer(
        _ layer: RBDisplayList.Layer,
        inverse: Bool
    ) -> (layer: RBDisplayList.Layer?, item: RBDisplayList.Item?) {
        precondition(layer.firstFilter == nil ||
            layer.firstFilter is RBDisplayList.GenericFilter<RBAlphaThresholdEffect> &&
            layer.firstFilter?.next == nil &&
            layer.singleItem is RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Color>)
        if layer.isEmpty, layer.flags & 0x1001 == 0 {
            layer.destroy()
            return (nil, nil)
        }
        _ = lowerColorFilters(in: layer, extractingAlpha: false)
        guard layer.firstFilter == nil else { return (layer, nil) }
        if let item = mergeLayerItem(layer, inverse: inverse) {
            layer.destroy()
            return (nil, item)
        }
        return (layer, nil)
    }
}
