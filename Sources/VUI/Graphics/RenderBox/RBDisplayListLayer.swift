//
//  File: RBDisplayListLayer.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

extension RBDisplayList {
    final class Layer {
        let identifier: UInt32
        fileprivate(set) var flags: UInt32
        private(set) var firstItem: Item?
        private(set) weak var lastItem: Item?
        private(set) var firstFilter: LayerFilter?
        var scale: Float
        var headroom: SIMD2<Float16> = .zero
        private(set) var itemColorInfo: RBColorInfo? = .init()
        var colorInfo: RBColorInfo? {
            guard var result = itemColorInfo else { return nil }
            result.includeHeadroom(headroom)
            var filter = firstFilter
            while let current = filter {
                guard current.hasKnownColorInfo else { return nil }
                current.colorInfo(&result)
                filter = current.next
            }
            return result
        }
        private var cachedBounds: CGRect?
        private var cachedMinScale: Float = -1
        var boundingRect: CGRect {
            var bounds = computeBounds()
            if scale != 0 {
                if abs(bounds.size.x) >= Float.greatestFiniteMagnitude ||
                    abs(bounds.size.y) >= Float.greatestFiniteMagnitude { return RBRect.infinite.cgRect }
                if scale != 1 {
                    let reciprocal = RBFloatMath.reciprocal(scale)
                    bounds.origin *= reciprocal
                    bounds.size *= reciprocal
                }
            }
            return bounds.cgRect
        }

        // The cache stays in the Layer's internal scale. Parent bounds
        // convert that value; task ROI consumes the same raw cache directly.
        func computeBounds() -> RBRect {
            if let cachedBounds { return RBRect(cachedBounds) }
            let bounds = computeBounds(root: nil)
            cachedBounds = bounds.cgRect
            return bounds
        }

        func computeBounds(root: RBBounds?) -> RBRect {
            var bounds = RBRect(.zero)
            if flags & 0x1001 != 0 {
                if let root, root.size != SIMD2(repeating: Int32.max) {
                    bounds = RBRect(origin: SIMD2(Float(root.origin.x), Float(root.origin.y)),
                                    size: SIMD2(Float(root.size.x), Float(root.size.y)))
                } else {
                    bounds = .infinite
                }
            }
            var current = flags & 0x1001 != 0 ? nil : firstItem
            while let item = current {
                // A destination-only operation cannot extend the layer's
                // source domain, even when its geometry reaches beyond it.
                switch item.blendMode {
                case .clear, .sourceIn, .sourceAtop, .destinationIn, .destinationOut:
                    break
                default:
                    bounds.formUnion(item.styledBounds(item.style, flags: .init(rawValue: 5)))
                }
                current = item.next
            }
            var filter = firstFilter
            while let current = filter {
                current.inputBounds = bounds
                current.dod(&bounds)
                filter = current.next
            }
            return bounds
        }

        var isEmpty: Bool { firstItem == nil }

        func minScale() -> Float {
            if cachedMinScale >= 0 { return cachedMinScale }
            var minimum: Float = 0
            var current = firstItem
            while let item = current {
                let value = item.minScale()
                if value > minimum { minimum = value }
                var clip = item.clip
                while let node = clip {
                    let value = node.clip.minScale()
                    if value > minimum { minimum = value }
                    clip = node.next
                }
                current = item.next
            }
            if flags & 1 != 0, minimum < 0.25 { minimum = 0.25 }
            cachedMinScale = minimum
            return minimum
        }
        var singleItem: Item? {
            guard let firstItem, firstItem.next == nil else { return nil }
            return firstItem
        }

        var canPreparePrimitiveColorGaussian: Bool {
            guard flags & 0x2801 == 0, scale.isFinite, scale >= 0, scale <= 1,
                  let blur = firstFilter as? GenericFilter<RBFilter.GaussianBlur>,
                  blur.next == nil, blur.canRenderPrepared,
                  let paint = singleItem as? GenericItem1<RBCoverage.Primitive, RBFill.Color>,
                  paint.style == nil, paint.clip == nil, paint.alpha == 1,
                  paint.blendMode == .normal, Style.isFiniteInvertible(paint.transform),
                  paint.coverage.kind == 2, paint.coverage.mode == 1,
                  paint.coverage.flags == 0, paint.coverage.aspect == 1,
                  paint.coverage.cornerRadii == .zero, paint.coverage.strokeWidth == 0,
                  paint.coverage.blurDistance == 0, paint.fill.value.colorSpace == .sRGB
            else { return false }
            return paint.fill.value.components.indices.allSatisfy {
                paint.fill.value.components[$0].isFinite &&
                    (0...1).contains(paint.fill.value.components[$0])
            }
        }

        var canPrepareCustomGaussian: Bool {
            let blur: GenericFilter<RBFilter.GaussianBlur>?
            let matrix: GenericFilter<RBFilter.ColorMatrix>?
            if let first = firstFilter as? GenericFilter<RBFilter.GaussianBlur> {
                blur = first
                matrix = first.next as? GenericFilter<RBFilter.ColorMatrix>
                guard first.next == nil || matrix?.next == nil && matrix != nil else { return false }
            } else if let first = firstFilter as? GenericFilter<RBFilter.ColorMatrix> {
                matrix = first
                blur = first.next as? GenericFilter<RBFilter.GaussianBlur>
                guard blur != nil, blur?.next == nil else { return false }
            } else { return false }
            if let matrix {
                guard matrix.filter.canRenderPreparedCustomPaint,
                      matrix.filter.function.next == nil else { return false }
            }
            guard scale == 0 || scale == 1, blur?.canRenderPrepared == true,
                  let source = singleItem, source.style == nil, source.alpha == 1,
                  source.blendMode == .normal
            else { return false }
            if let clip = source.clip {
                guard flags & 0x2801 == 0, clip.next == nil,
                      let primitive = clip.clip as? GenericClip<RBCoverage.Primitive>,
                      primitive.mode == 0, primitive.alpha == 1,
                      Style.isFiniteInvertible(primitive.transform),
                      primitive.coverage.kind == 2, primitive.coverage.mode == 1,
                      primitive.coverage.flags == 0, primitive.coverage.aspect == 1,
                      primitive.coverage.cornerRadii == .zero,
                      primitive.coverage.strokeWidth == 0,
                      primitive.coverage.blurDistance == 0 else { return false }
            }
            let paint: Item
            if let wrapper = source as? LayerItem {
                guard matrix == nil, flags & 0x2801 == 0, wrapper.clip != nil,
                      wrapper.effect.isEmpty, let child = wrapper.layer,
                      child.scale == 0, child.flags == 0x80,
                      let color = child.firstFilter as? GenericFilter<RBFilter.ColorMatrix>,
                      color.next == nil,
                      color.filter.canRenderPreparedCustomPaint,
                      color.filter.function.next == nil,
                      let input = child.singleItem, input.style == nil, input.clip == nil,
                      input.alpha == 1, input.blendMode == .normal else { return false }
                // Gaussian retains the clipped color scope as input.
                // Its task preparation transfers that scope between Spills.
                paint = input
            } else {
                paint = source
            }
            if let paint = paint as? GenericItem1<RBCoverage.Primitive, RBFill.Custom> {
                let coverage = paint.coverage
                return (scale == 1 && paint.clip == nil || flags & 0x2801 == 0) &&
                    Style.isFiniteInvertible(paint.transform) &&
                    coverage.kind == 2 && coverage.mode == 1 && coverage.flags == 0 &&
                    coverage.aspect == 1 && coverage.cornerRadii == .zero &&
                    coverage.strokeWidth == 0 && coverage.blurDistance == 0
            }
            if let paint = paint as? GenericItem1<RBCoverage.Path, RBFill.Custom> {
                return flags & 0x2801 == 0 && Style.isFiniteInvertible(paint.transform) &&
                    paint.coverage.rule <= 1 && paint.coverage.mode <= 1
            }
            return false
        }

        // An unfiltered mask can contain independent filtered Image items.
        // Their captured clips remain on each child, including shared lists.
        var canPrepareImageGaussianMaskGroup: Bool {
            guard firstFilter == nil, scale == 0, flags & ~UInt32(2) == 0,
                  firstItem?.next != nil else { return false }
            return linkedItems.allSatisfy { source in
                guard source.blendMode == .normal, source.alpha.isFinite,
                      (0...1).contains(source.alpha) else { return false }
                if let paint = (source as? GenericItem1<RBCoverage.Primitive, RBFill.Image>)?.fill ??
                    (source as? GenericItem1<RBCoverage.Path, RBFill.Image>)?.fill {
                    guard source.clip == nil,
                          let style = source.style as? FilterStyle<RBFilter.GaussianBlur>
                    else { return false }
                    return style.canPrepareImageLayerFilter && paint.destinationRect == nil &&
                        [.none, .low].contains(paint.image.interpolation)
                }
                guard source.style == nil, let wrapper = source as? LayerItem,
                      wrapper.effect.isEmpty, let child = wrapper.layer,
                      child.flags & 0xc == 0, child.scale.isFinite,
                      child.scale >= 0, child.scale <= 1,
                      let blur = child.firstFilter as? GenericFilter<RBFilter.GaussianBlur>,
                      blur.next == nil, blur.canRenderPrepared,
                      let image = child.singleItem, image.style == nil, image.clip == nil,
                      image is GenericItem1<RBCoverage.Primitive, RBFill.Image> ||
                        image is GenericItem1<RBCoverage.Path, RBFill.Image> else { return false }
                return wrapper.clip == nil || wrapper.clip!.containsOnlyCoverageClips(
                    allowingInverse: true, allowingPaths: true)
            }
        }

        var permitsSingleColorFunctionSource: Bool {
            guard firstFilter == nil, let item = singleItem,
                  item.alpha == 1, item.blendMode == .normal, item.style == nil else { return false }
            if let group = item as? LayerItem, let child = group.layer {
                return group.effect.isEmpty && (child.scale == 0 || child.scale == 1) &&
                    child.permitsSingleColorFunctionSource
            }
            guard let paint = item as? GenericItem1<RBCoverage.Primitive, RBFill.Color>,
                  paint.recording?.usesCommandColorFunctionInput == false,
                  paint.recording?.preservesColorFunctionRange == true,
                  paint.coverage.kind == 2, paint.coverage.mode == 1, paint.coverage.flags == 0,
                  paint.coverage.strokeWidth == 0, paint.coverage.blurDistance == 0,
                  paint.fill.value.colorSpace == .sRGB, paint.fill.value.components.w == 1
            else { return false }
            return (0..<3).allSatisfy {
                let value = paint.fill.value.components[$0]
                return value >= 0 && Float16(value).isFinite
            }
        }

        // Read the links without allocating an array. The layer detaches
        // those links on retirement, so the iterator retains their owner.
        // Callers must not splice or append to this chain while iterating.
        struct LinkedItems: Sequence, IteratorProtocol {
            private let owner: AnyObject
            private var current: Item?

            init(_ layer: Layer) {
                owner = layer
                current = layer.firstItem
            }

            init(_ contents: any RBLayerExecutionContents) {
                // Transferred contents detach the chain even if a reader
                // still holds the root layer itself.
                owner = contents
                current = contents.rootLayer?.firstItem
            }

            mutating func next() -> Item? {
                defer { withExtendedLifetime(owner) {} }
                let item = current
                current = item?.next
                return item
            }
        }

        var linkedItems: LinkedItems { LinkedItems(self) }
        var hasMultipleItems: Bool { firstItem?.next != nil }

        // A snapshot permits replay into a destination that appends to this
        // same layer. The links themselves belong to the layer, not the view.
        var items: [Item] { Array(linkedItems) }

        init(taking items: [Item] = [], boundingRect: CGRect? = nil,
             identifier: UInt32 = 0, flags: UInt32 = 0, scale: Float = 0) {
            self.identifier = identifier
            self.flags = flags
            self.scale = scale
            for item in items { appendItem(item) }
            self.cachedBounds = boundingRect
        }

        deinit {
            destroy()
        }

        func destroy() {
            // The owner retires children even when command views retain their
            // Swift wrappers. Save and detach each link before dispatching so
            // a long sibling chain never becomes recursive ARC teardown.
            while let item = firstItem {
                firstItem = item.next
                item.next = nil
                item.destroy()
            }
            while let filter = firstFilter {
                firstFilter = filter.next
                filter.next = nil
                filter.destroy()
            }
        }

        func copy(using builder: Builder) -> Layer {
            let copy = builder.makeLayer(flags: flags & 0xfffc07ff)
            copy.scale = scale
            copy.headroom = headroom
            var current = firstItem
            while let item = current {
                let child = item.copy(using: builder)
                // A copied singleton may just have consumed its Style and produced
                // a filtered LayerItem. Its wrapper still needs normal preparation.
                let copiedSingleton = (child as? LayerItem)?.layer?.singleItem
                let preparedSingleton = copiedSingleton != nil && copiedSingleton?.style == nil &&
                    (item as? LayerItem)?.layer?.singleItem?.style != nil
                if builder.copiesPreparedLayerContents, child.style == nil, !preparedSingleton {
                    copy.appendItem(child)
                } else {
                    builder.draw(child, in: copy)
                }
                current = item.next
            }
            var filter = firstFilter
            while let current = filter {
                copy.appendFilter(current.copy(using: builder))
                filter = current.next
            }
            return copy
        }

        var hasArenaGradientPaint: Bool {
            linkedItems.contains { item in
                if item is GenericItem1<RBCoverage.Primitive, RBFill.Gradient> { return true }
                if (item as? LayerItem)?.layer?.hasArenaGradientPaint == true { return true }
                var clip = item.clip
                while let current = clip {
                    if let layer = current.clip as? LayerClip, layer.contents.rootLayer?.hasArenaGradientPaint == true {
                        return true
                    }
                    if let value = current.clip as? ItemClip,
                       value.item is GenericItem1<RBCoverage.Primitive, RBFill.Gradient> { return true }
                    clip = current.next
                }
                var style = item.style
                while let current = style {
                    for command in current.clips {
                        if case let .layer(contents, _, _) = command.contents,
                           contents.rootLayer?.hasArenaGradientPaint == true { return true }
                        if case let .item(clip) = command.contents,
                           clip.item is GenericItem1<RBCoverage.Primitive, RBFill.Gradient> { return true }
                    }
                    style = current.next
                }
                return false
            }
        }

        func appendFilter(_ filter: LayerFilter) {
            var tail = firstFilter
            while let next = tail?.next { tail = next }
            if let tail, tail.append(filter) { return }
            if let tail { tail.next = filter }
            else { firstFilter = filter }
            filter.next = nil
            cachedBounds = nil
        }

        func moveFilters(from source: Layer) {
            guard let first = source.firstFilter else { return }
            precondition(source !== self)
            if var tail = firstFilter {
                while let next = tail.next { tail = next }
                tail.next = first
            } else {
                firstFilter = first
            }
            source.firstFilter = nil
            source.cachedBounds = nil
            cachedBounds = nil
        }

        fileprivate func removeSingleFilter(_ filter: LayerFilter) {
            precondition(firstFilter === filter && filter.next == nil)
            filter.destroy()
            firstFilter = nil
            cachedBounds = nil
        }

        func discardColor(_ effect: Effect = .init()) {
            guard flags & 2 == 0 else { return }
            guard effect.layerEffect?.permitsAlphaOnlyInput != false else { return }
            // Visit output filters first: a color-dependent alpha operation
            // requires the RGB produced by every preceding filter.
            var reversed: LayerFilter?
            var current = firstFilter
            while let filter = current {
                current = filter.next
                filter.next = reversed
                reversed = filter
            }
            firstFilter = nil
            var canDiscard = true
            current = reversed
            while let filter = current {
                current = filter.next
                var remove = false
                if canDiscard { canDiscard = filter.canDiscardColor(&remove) }
                if remove {
                    filter.next = nil
                    filter.destroy()
                } else {
                    filter.next = firstFilter
                    firstFilter = filter
                }
            }
            guard canDiscard else { return }
            flags |= 2
            for item in linkedItems {
                if let item = item as? LayerItem {
                    item.layer?.discardColor(item.effect)
                }
            }
        }

        func applyTransform(_ transform: CachedTransform) {
            let oldScale: Float = scale != 0 ? scale : 1
            if oldScale == 1 && flags & 0x400 == 0 {
                applyTransformContents(transform)
                return
            }
            let geometryScale: Float
            if flags & 0x400 != 0 {
                var candidate = transform.transformScale()
                var filter = firstFilter
                while let current = filter {
                    if let gaussian = current as? GenericFilter<RBFilter.GaussianBlur> {
                        candidate = gaussian.filter.layerScale(candidate)
                    }
                    filter = current.next
                }
                let minimum = minScale()
                var selected = candidate
                for _ in 0..<4 {
                    selected = candidate
                    candidate += candidate
                    if !(candidate <= minimum) { break }
                }
                let product = selected * oldScale
                scale = fminf(product, 1)
                geometryScale = product > 1 ? 1 / oldScale : selected
            } else {
                geometryScale = oldScale
            }
            let derived = CachedTransform(transform, geometryScale: geometryScale,
                                          outputScale: scale != 0 ? scale : 1)
            applyTransformContents(derived)
        }

        fileprivate func applyTransformContents(_ transform: CachedTransform) {
            var current = firstItem
            while let item = current {
                item.applyTransform(transform, applyingOuterState: false)
                current = item.next
            }
            var filter = firstFilter
            while let current = filter {
                current.applyTransform(transform)
                filter = current.next
            }
            cachedBounds = nil
            cachedMinScale = -1
        }

        func clearConsumedSingleItem(_ item: Item) {
            precondition(firstItem === item && item.next == nil)
            // The virtual conversion publishes its result before this owner
            // detaches the consumed child. The stale tail is not a live list.
            firstItem = nil
        }

        fileprivate func takeSingleItem() -> Item? {
            guard let item = firstItem, item.next == nil else { return nil }
            // Extraction consumes this layer. Its retained tail and any
            // previously computed bounds remain snapshots, not a live list.
            firstItem = nil
            return item
        }

        // The incoming item is detached or newly copied. A borrowed item from
        // another layer must be copied before transferring it to this owner.
        func append(_ item: Item, using builder: Builder) {
            if builder.profile.rawValue != 0, lastItem == nil,
               flags & 0x101 == 0, let blend = RBBlendFunction(blendMode: item.blendMode),
               blend.function != 2, blend.function != 24 {
                let reduced = blend.blendingIntoZero()
                if reduced.rawValue & 0x3fffffffe == 6 {
                    item.destroy()
                    return
                }
                item.blendMode = reduced.publicBlendMode!
            }
            guard builder.profile.rawValue != 0,
                  let source = item.clip else {
                appendItem(item)
                return
            }
            let bounds = item.bounds(flags: [])
            var retained: [Clip] = []
            var removed = false
            var current: ClipNode? = source
            while let node = current {
                if node.clip.contains(bounds) {
                    removed = true
                } else {
                    retained.append(node.clip)
                }
                current = node.next
            }
            if removed {
                var previous = lastItem?.clip
                var matches = true
                for clip in retained {
                    if previous?.clip !== clip { matches = false }
                    previous = previous?.next
                }
                if previous != nil { matches = false }
                if matches {
                    item.clip = lastItem?.clip
                } else {
                    var result: ClipNode?
                    for clip in retained.reversed() { result = ClipNode(clip: clip, next: result, heap: builder.heap) }
                    item.clip = result
                }
            }
            appendItem(item)
        }

        func appendItem(_ item: Item) {
            item.next = nil
            if let lastItem {
                lastItem.next = item
            } else {
                firstItem = item
            }
            lastItem = item
            if item.headerFlags & 0x20 != 0 {
                flags |= flags & 0x80 != 0 ? 0x1000 : 0x800
            }
            if item.headerFlags & 3 == 2 { flags |= 0x2000 }
            if let blend = RBBlendFunction(blendMode: item.blendMode),
               blend.function != 2, blend.function != 24 {
                flags |= 0x4000
                if !blend.hasPDFBlend {
                    flags |= 0x8000
                    if !blend.hasCGBlend { flags |= 0x10000 }
                    if blend.ignoresAlpha { flags |= 0x20000 }
                }
            }
            invalidateBounds()
            if let incoming = item.colorInfo { itemColorInfo?.info(incoming) }
            else { itemColorInfo = nil }
        }

        func appendLayerItems(from source: Layer) {
            precondition(source !== self)
            guard let head = source.firstItem else { return }
            guard let tail = source.lastItem else {
                preconditionFailure("A nonempty chain requires a tail.")
            }
            if let lastItem { lastItem.next = head }
            else { firstItem = head }
            lastItem = tail
            source.firstItem = nil
            source.lastItem = nil

            let sourceFlags = source.flags
            source.flags &= 0xfffc07ff
            let transferred: UInt32
            if ((0x1080 & ~sourceFlags) | (flags & 0x80)) == 0 {
                transferred = (sourceFlags & 0x3e000) | 0x800
            } else {
                transferred = sourceFlags & 0x3f800
            }
            flags |= transferred
            invalidateBounds()
            source.invalidateBounds()
            // Command metadata can be unavailable for a retained filter.
            // Preserve that state without changing the transferred owners.
            if let incoming = source.itemColorInfo { itemColorInfo?.info(incoming) }
            else { itemColorInfo = nil }
            source.itemColorInfo = .init()
            // Filters, scale and headroom stay with their original Layer.
        }

        func invalidateBounds() {
            cachedBounds = nil
            cachedMinScale = -1
        }
    }
}

// Keep the builder operations that mutate layer flags or detach links in the
// same file as their owner. Other callers can inspect the layer or copy it.
extension RBDisplayList.Builder {
    func ensureLayer(_ item: RBDisplayList.Item,
                     flags: UInt32,
                     scale: Float) -> RBDisplayList.LayerItem {
        precondition(flags == 0x300 || flags == 0x30a || flags == 0x280 ||
                     flags == 0x209 || flags == 0x289 || flags == 0x249 ||
                     flags == 0x2c9 || flags == 0x80 || flags == 0x1a0 || flags == 0x180)
        var selected = scale
        if scale != 0 {
            let minimum = item.minScale()
            if flags & 1 != 0 {
                var candidate = scale
                for _ in 0..<4 {
                    selected = candidate
                    candidate += candidate
                    if !(candidate <= minimum) { break }
                }
            } else if minimum > selected {
                selected = minimum
            }
        }
        if let layerItem = item as? RBDisplayList.LayerItem,
           item.clip == nil || flags & 0x84 != 0,
           layerItem.effect.isEmpty || layerItem.effect.projection != nil && flags & 2 != 0,
           let layer = layerItem.layer, layer.flags & 0x4c == 0,
           layer.flags & 2 == 0 || flags & 8 != 0,
           flags & 0x200 != 0 || layer.scale == 0 {
            let oldScale: Float = layer.scale != 0 ? layer.scale : 1
            if selected != 0 && selected != oldScale {
                // Reuse can reduce the retained input scale. It cannot
                // recover detail already discarded by a smaller layer.
                let factor = fminf(selected / oldScale, 1)
                let basis = RBDisplayList.CachedTransform(builder: self,
                    transform: CGAffineTransform(scaleX: CGFloat(factor), y: CGFloat(factor)))
                layer.applyTransformContents(basis)
                layer.scale = oldScale * factor
            }
            if flags & 1 != 0 { layer.flags |= 0x400 }
            if flags & 0x40 != 0 { layer.flags |= 0x200 }
            return layerItem
        }
        let style = item.style
        item.style = nil
        let layer = makeLayer(flags: 0x80 | (flags & 1 != 0 ? 0x400 : 0) |
            (flags & 0x40 != 0 ? 0x200 : 0))
        if selected != 0 && selected != 1 {
            layer.scale = selected
            item.applyTransform(RBDisplayList.CachedTransform(builder: self,
                transform: CGAffineTransform(scaleX: CGFloat(selected), y: CGFloat(selected))),
                applyingOuterState: false)
        }
        let wrapper = RBDisplayList.LayerItem(layer: layer, profile: profile)
        if var recording = item.recording {
            recording.state.transform = .identity
            recording.state.clip = nil
            recording.contents = nil
            recording.geometryBounds = .null
            wrapper.recording = recording
        }
        wrapper.style = style
        wrapper.alpha = item.alpha
        wrapper.blendMode = item.blendMode
        item.alpha = 1
        item.blendMode = .normal
        if item.recording != nil { item.recording!.state.opacity = 1 }
        if flags & 0x20 != 0 { layer.discardColor() }
        layer.append(item, using: self)
        if wrapper.recording != nil { wrapper.geometryBounds = layer.boundingRect }
        return wrapper
    }

    func lowerColorFilters(in layer: RBDisplayList.Layer, extractingAlpha: Bool) -> Float {
        guard let filter = layer.firstFilter as? RBDisplayList.GenericFilter<RBFilter.ColorMatrix>,
              filter.next == nil, layer.flags & 0x1001 == 0 else { return 1 }
        var flags = filter.filter.colorFlags
        if extractingAlpha { flags.insert(.extractAlpha) }
        let function = filter.filter.function
        guard Self.canLowerColorFunction(function, flags: flags, in: layer) else { return 1 }
        let factor = lowerColorFunction(function, flags: flags, in: layer)
        layer.removeSingleFilter(filter)
        return factor
    }

    // A plain singleton transfers directly. A nested LayerItem can also
    // receive the outer filter chain without copying its owned nodes.
    func mergeLayerItem(_ layer: RBDisplayList.Layer,
                        effect: RBDisplayList.Layer.Effect,
                        flags: UInt8) -> RBDisplayList.Item? {
        guard canMergeLayerItem(layer, effect: effect, flags: flags) else { return nil }
        if flags & 1 != 0 || layer.firstFilter != nil || layer.flags & 0x144f != 0 {
            let item = layer.singleItem as! RBDisplayList.LayerItem
            let child = item.layer!
            child.moveFilters(from: layer)
            child.flags |= layer.flags & ~0x1000
            if !(layer.headroom.x < child.headroom.x) { child.headroom.x = layer.headroom.x }
            child.headroom.y = layer.headroom.y
        }
        return layer.takeSingleItem()
    }

    // Command adapters query admission before allocating a receiving copy.
    // Extraction itself remains exclusive to the prepared Builder.
    func canMergeLayerItem(_ layer: RBDisplayList.Layer,
                           effect: RBDisplayList.Layer.Effect,
                           flags: UInt8) -> Bool {
        guard flags <= 1, effect.isEmpty, layer.scale == 0,
              let item = layer.singleItem, item.headerFlags & 0x1c == 0,
              item.style == nil, item.blendMode == .normal
        else { return false }
        let permitsRecordedLayer: Bool
        if let child = (item as? RBDisplayList.LayerItem)?.layer,
           let blur = child.firstFilter as? RBDisplayList.GenericFilter<RBFilter.GaussianBlur>,
           blur.next == nil, blur.canRenderPrepared,
           child.singleItem is RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Image> ||
            child.singleItem is RBDisplayList.GenericItem1<RBCoverage.Path, RBFill.Image> ||
            !child.isEmpty && child.linkedItems.allSatisfy({
                $0 is RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Color>
            }) {
            permitsRecordedLayer = true
        } else {
            permitsRecordedLayer = item.recording == nil || !preservesExecutionCommands
        }
        if flags & 1 == 0, layer.firstFilter == nil, layer.flags & 0x144f == 0,
           item is RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Color> ||
              item is RBDisplayList.GenericItem1<RBCoverage.Path, RBFill.Color> ||
              item is RBDisplayList.GenericItem1<RBCoverage.Stroke<RBCoverage.StrokeablePath>, RBFill.Color> ||
              item is RBDisplayList.GenericItem1<RBCoverage.Glyphs, RBFill.Color> ||
              item is RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Gradient> ||
              item is RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Custom> ||
              item is RBDisplayList.GenericItem1<RBCoverage.Path, RBFill.Custom> ||
              item is RBDisplayList.GenericItem1<RBCoverage.Path, RBFill.Gradient> ||
              item is RBDisplayList.GenericItem1<RBCoverage.Path, RBFill.Image> ||
              item is RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Image> ||
              permitsRecordedLayer && item is RBDisplayList.LayerItem { return true }
        // Scale and tagged Effect composition need their separate receivers.
        guard permitsRecordedLayer, item.headerFlags & 0x1c == 0,
              let item = item as? RBDisplayList.LayerItem, item.effect.isEmpty,
              let child = item.layer, child.scale == 0,
              child.firstFilter == nil || layer.flags & 1 == 0 else { return false }
        let difference = layer.flags ^ child.flags
        guard difference & 2 == 0 else { return false }
        let colorSpaceDifference = difference & 12
        guard colorSpaceDifference == 0 || colorSpaceDifference & (colorSpaceDifference - 1) == 0
        else { return false }
        if item.clip != nil {
            var filter = layer.firstFilter
            while let current = filter {
                if let blur = current as? RBDisplayList.GenericFilter<RBFilter.GaussianBlur>,
                   !blur.filter.options.subtracting([.opaque, .dithersResult]).isEmpty { return false }
                guard current.commutesWithClip else { return false }
                filter = current.next
            }
        }
        return true
    }

    // This extraction is for the isolated unstyled clip-conversion path.
    // A clipped inverse item and a multi-item group retain their layer.
    func mergeLayerItem(_ layer: RBDisplayList.Layer, inverse: Bool) -> RBDisplayList.Item? {
        guard let item = layer.singleItem,
              item.style == nil, item.blendMode == .normal, item.canMakeClip,
              !inverse || item.clip == nil else { return nil }
        return layer.takeSingleItem()
    }
}
