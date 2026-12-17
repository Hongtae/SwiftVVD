//
//  File: RBDisplayListBuilder.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

extension RBDisplayList {
    final class Builder {
        final class LayerState {
            var layer: Layer?
            var next: LayerState?
            var bounds = CGRect.null
            var serial: UInt32 = 0
        }

        let drawingState = RBDrawingState.allocate(capacity: 1)
        private var stateIsInitialized = false
        private var initialClipBounds = CGRect.null
        private(set) var freeState: RBDrawingState?
        let rootLayerState = LayerState()
        private(set) var layerState: LayerState?
        private(set) var freeLayerState: LayerState?
        private(set) var serial: UInt32 = 0
        private(set) var layerIdentifier: UInt32 = 0
        private(set) var ownedStateCount = 0
        private(set) var contents: Contents?
        private(set) var profile = Contents.Profile(rawValue: 0)
        // The execution adapter needs original commands until it can admit
        // their complete task input. CPU recording prepares both profiles.
        var preservesExecutionCommands = false
        // Transport copies of a prepared layer must preserve the result of
        // its first-item blend reduction across coordinate spaces.
        var copiesPreparedLayerContents = false

        var heap: RBHeap.Storage {
            ensureContents()
            return contents!.heap
        }

        func setProfile(_ profile: Contents.Profile) {
            guard self.profile != profile else { return }
            self.profile = profile
            contents?.profile = profile
        }

        deinit {
            precondition(ownedStateCount == 0)
            precondition(layerState == nil || layerState === rootLayerState)
            clearCaches()
            if stateIsInitialized { drawingState.deinitialize(count: 1) }
            drawingState.deallocate()
        }

        func initializeState(_ state: State) {
            precondition(!stateIsInitialized)
            drawingState.initialize(to: state)
            initialClipBounds = state.clipBoundingRect
            stateIsInitialized = true
        }

        private func ensureContents() {
            guard contents == nil else { return }
            layerIdentifier &+= 1
            let root = Layer(identifier: layerIdentifier, flags: 0x100)
            contents = Contents(rootLayer: root, profile: profile)
            serial &+= 1
            rootLayerState.layer = root
            if stateIsInitialized {
                rootLayerState.bounds = drawingState.pointee.clipBoundingRect
            }
            rootLayerState.serial = serial
            layerState = rootLayerState
        }

        fileprivate func makeLayer(flags: UInt32) -> Layer {
            ensureContents()
            layerIdentifier &+= 1
            return Layer(identifier: layerIdentifier, flags: flags)
        }

        func currentLayer(_ state: RBDrawingState) -> Layer {
            precondition(state.pointee.list.builder === self)
            ensureContents()
            // A new recording starts the layer identifiers over. A retained
            // child or its COW copy belongs only to its original frame.
            guard let frame = layerState, let layer = frame.layer,
                  layer.identifier == state.pointee.layerIdentifier,
                  state.pointee.childFrameSerial.map({ $0 == frame.serial }) ?? true else {
                preconditionFailure("Drawing state does not belong to the active layer")
            }
            return layer
        }

        func cullingBounds(_ state: RBDrawingState) -> RBRect? {
            guard profile.rawValue != 0 else { return nil }
            let bounds = cropBounds(state)
            if abs(bounds.size.x) >= .greatestFiniteMagnitude ||
               abs(bounds.size.y) >= .greatestFiniteMagnitude { return nil }
            return bounds
        }

        private func cropBounds(_ state: RBDrawingState) -> RBRect {
            precondition(state.pointee.list.builder === self)
            ensureContents()
            let frame = layerState!
            if state.pointee.cropBoundsSerial != frame.serial {
                var basis = RBAffineTransform.identity
                var bounds = inputBounds(state, bounds: RBRect(frame.bounds), basis: &basis)
                bounds.move(&basis, to: RBAffineTransform(state.pointee.transform))
                state.pointee.cachedCropBounds = bounds
                state.pointee.cropBoundsSerial = frame.serial
            }
            return state.pointee.cachedCropBounds
        }

        private func inputBounds(_ state: RBDrawingState, bounds: RBRect,
                                 basis: inout RBAffineTransform) -> RBRect {
            var bounds = bounds
            state.pointee.style?.roi(&bounds, basis: &basis)
            if let clip = state.pointee.clip {
                bounds.moveIdentity(&basis)
                bounds.intersect(clip.bounds)
            }
            return bounds
        }

        // The command executor still needs its input domain in fixed space.
        // Keep that receiving aid separate from the State's source-basis cache.
        func inputBounds(_ state: RBDrawingState) -> RBRect {
            precondition(state.pointee.list.builder === self)
            ensureContents()
            var basis = RBAffineTransform.identity
            var bounds = inputBounds(state, bounds: RBRect(layerState!.bounds), basis: &basis)
            bounds.moveIdentity(&basis)
            return bounds
        }

        func clipBounds(_ state: RBDrawingState) -> CGRect {
            var bounds = state.pointee.clip?.bounds ?? .infinite
            if bounds.isEmpty { return .null }
            if abs(bounds.size.x) < .greatestFiniteMagnitude,
               abs(bounds.size.y) < .greatestFiniteMagnitude {
                var inverse = RBAffineTransform(state.pointee.transform)
                inverse.invert()
                bounds = bounds.applying(inverse.cgAffineTransform)
            }
            let crop = cropBounds(state)
            if abs(crop.size.x) < .greatestFiniteMagnitude,
               abs(crop.size.y) < .greatestFiniteMagnitude {
                bounds.intersect(crop)
            }
            return bounds.isEmpty ? .null : bounds.cgRect
        }

        func append(_ item: Item, state: RBDrawingState) {
            let layer = currentLayer(state)
            // The immediate adapter still records children before it knows
            // their complete target and task admission. Keep the original
            // Image Style until a receiving copy can own the prepared filter.
            let retainsImageBlur = profile.rawValue == 2 && item.recording != nil &&
                item.style is FilterStyle<RBFilter.GaussianBlur> &&
                (item is GenericItem1<RBCoverage.Primitive, RBFill.Image> ||
                 item is GenericItem1<RBCoverage.Path, RBFill.Image>)
            if profile.rawValue == 0 || retainsImageBlur { layer.appendItem(item) }
            else { draw(item, in: layer) }
        }

        func draw(_ item: Item, in layer: Layer) {
            if profile.rawValue == 0 {
                layer.append(item, using: self)
            } else if let style = item.style {
                item.style = nil
                style.draw(item, in: layer, using: self)
            } else {
                nullStyleDraw(item, in: layer)
            }
        }

        func selectedItems(_ items: [Item], sourceProfile: Contents.Profile?) -> [Item] {
            if profile.rawValue != 0, sourceProfile?.rawValue == 0 {
                return items.filter { !$0.hasNoEffect() }
            }
            return items
        }

        // Copy into the receiving heap before consuming a Style. The caller
        // supplies a snapshot so source and destination may be the same list.
        func draw(_ items: [Item], transform: CachedTransform, in state: RBDrawingState) {
            let preparesStyles = profile.rawValue != 0
            let destination = preparesStyles ? currentLayer(state) : nil
            for item in items {
                let copy = item.copy(using: self)
                copy.applyTransform(transform, applyingOuterState: preparesStyles)
                if copy.recording != nil {
                    copy.recording!.state.deviceClipBoundingRect = copy.recording!.state.deviceClipBoundingRect
                        .intersectionBounds(state.pointee.clipBoundingRect)
                }
                if let destination {
                    draw(copy, in: destination)
                } else {
                    append(copy, state: state)
                }
            }
        }

        func nullStyleDraw(_ item: Item, in layer: Layer) {
            if profile.rawValue != 0, item.alpha == 0, item.blendMode.mayDiscardAlpha {
                item.destroy()
                return
            }
            guard let simplified = item.simplify(using: self) else { return }
            if profile.rawValue != 0, let wrapper = simplified as? LayerItem,
               wrapper.blendMode == .normal || wrapper.blendMode == .copy,
               let child = wrapper.layer, !child.isEmpty,
               child.linkedItems.allSatisfy({ $0.style == nil }) {
                let factor = lowerColorFilters(in: child, extractingAlpha: true)
                if factor != 1 {
                    wrapper.alpha = Float16(Float(wrapper.alpha) * factor)
                    if wrapper.recording != nil { wrapper.recording!.state.opacity = Double(wrapper.alpha) }
                }
                // Periodic Image coordinates interpolate over the child's
                // original vertices. Keep an inherited crop on the layer so
                // Primitive simplification cannot replace those vertices.
                if wrapper.blendMode == .normal, let clip = wrapper.clip, clip.isRectangular,
                   child.firstFilter == nil,
                   let paint = child.singleItem as? GenericItem1<RBCoverage.Primitive, RBFill.Image>,
                   paint.coverage.kind == 2, paint.fill.coordinateMode == 2,
                   !clip.bounds.contains(paint.bounds(flags: []), transform: .identity) {
                    layer.append(wrapper, using: self)
                    return
                }
                // A remaining child Style still owns its input. Moving the group
                // clip onto the child would apply it before the filter.
                if wrapper.blendMode == .normal, wrapper.alpha == 1,
                   wrapper.clip == nil || wrapper.clip?.isRectangular == true,
                   wrapper.effect.isEmpty, child.scale == 0, child.flags & 0x484f == 0,
                   child.firstFilter == nil {
                    if let clip = wrapper.clip {
                        var previous: ClipNode?
                        var joined: ClipNode? = clip
                        for item in child.items {
                            let source = item.clip
                            if source !== previous {
                                joined = joinClipLists(source, clip)
                                previous = source
                            }
                            item.clip = joined
                        }
                    }
                    layer.appendLayerItems(from: child)
                    wrapper.destroy()
                    return
                }
            }
            if profile.rawValue != 0, let wrapper = simplified as? LayerItem,
               let child = wrapper.layer,
               let merged = mergeLayerItem(child, effect: wrapper.effect,
                                           flags: wrapper.blendMode.mayDiscardAlpha ? 0 : 1) {
                merged.alpha = Float16(Float(merged.alpha) * Float(wrapper.alpha))
                if merged.recording != nil {
                    merged.recording!.state.opacity = Double(merged.alpha)
                }
                merged.blendMode = wrapper.blendMode
                if merged.recording != nil { merged.recording!.state.blendMode = wrapper.blendMode }
                merged.clip = joinClipLists(merged.clip, wrapper.clip)
                layer.append(merged, using: self)
                wrapper.destroy()
                return
            }
            layer.append(simplified, using: self)
        }

        // Admission for the command-to-prepared execution adapter. Other
        // Styles retain their existing raster execution until prepared.
        func canPrepare(_ style: Style?, blendMode: GraphicsContext.BlendMode,
                        includingColorMatrix: Bool = false, includingGaussianBlur: Bool = false) -> Bool {
            if includingGaussianBlur, profile.rawValue != 0, blendMode == .normal,
               let blur = style as? FilterStyle<RBFilter.GaussianBlur>,
               blur.canPrepareImageLayerFilter { return true }
            if includingGaussianBlur, profile.rawValue != 0, blendMode == .normal,
               let style, style.canPrepareLayerFilterChain,
               style.executionStyles.contains(where: { $0 is FilterStyle<RBFilter.GaussianBlur> }) {
                return true
            }
            if includingColorMatrix, profile.rawValue != 0, blendMode == .normal,
               let matrix = style as? ColorMatrixStyle, matrix.next == nil,
               !matrix.isPremultiplied, !matrix.usesDefaultColorSpace,
               matrix.filterOptions.isEmpty, Style.isFiniteInvertible(matrix.transform),
               let function = matrix.colorMatrixFunction,
               function.test(.hasAlphaOffset, flags: .init(options: matrix.filterOptions)) {
                return true
            }
            guard profile.rawValue != 0,
                  let style = style as? GeometryMatrixStyle<RBGeometryStyle.Projection>
            else { return false }
            if blendMode.mayDiscardAlpha && style.geometry.matrix.affineTransform != nil { return true }
            return Style.isFiniteInvertible(style.transform) &&
                style.geometry.matrix.values.allSatisfy(\.isFinite) &&
                style.geometry.matrix.projectionTransform.isInvertible
        }

        func projectionStyleDraw(_ item: Item, in layer: Layer, matrix: RBProjectionMatrix,
                                 basis: RBAffineTransform, clip: ClipNode?, clipBounds: CGRect) -> Bool {
            if item.blendMode.mayDiscardAlpha, let affine = matrix.affineTransform {
                affineStyleDraw(item, in: layer, transform: affine, basis: basis,
                                clip: clip, clipBounds: clipBounds)
                return true
            }
            // Filtered inputs keep their existing executor until the Effect
            // bridge supplies retained root filters to its source pass.
            if let item = item as? LayerItem, item.layer?.firstFilter != nil { return false }
            guard Style.isFiniteInvertible(basis.cgAffineTransform),
                  matrix.values.allSatisfy(\.isFinite), matrix.projectionTransform.isInvertible
            else { return false }
            var inverse = basis
            inverse.invert()
            let compound = (inverse * matrix) * basis
            let item = ensureLayer(item, flags: 0x30a, scale: 0)
            let combined = item.effect.projection.map { $0.value * compound } ?? compound
            item.effect = Layer.Effect(projection: combined)
            item.clip = joinClipLists(item.clip, clip)
            if item.recording != nil {
                item.recording!.state.deviceClipBoundingRect = item.recording!.state.deviceClipBoundingRect
                    .intersectionBounds(clipBounds)
            }
            draw(item, in: layer)
            return true
        }

        func ensureLayer(_ item: Item, flags: UInt32, scale: Float) -> LayerItem {
            precondition(flags == 0x300 || flags == 0x30a || flags == 0x280 || flags == 0x209 || flags == 0x289 || flags == 0x249 || flags == 0x2c9 || flags == 0x80 || flags == 0x1a0 || flags == 0x180)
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
            if let layerItem = item as? LayerItem,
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
                    let basis = CachedTransform(builder: self,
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
                item.applyTransform(CachedTransform(builder: self,
                    transform: CGAffineTransform(scaleX: CGFloat(selected), y: CGFloat(selected))),
                    applyingOuterState: false)
            }
            let wrapper = LayerItem(layer: layer, profile: profile)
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

        // Color functions first try the existing Item receiver. Other filters
        // and rejected color functions keep their retained Layer boundary.
        func applyLayerFilter(_ filter: LayerFilter, to item: Item,
                              basis: RBAffineTransform, clip: ClipNode?) -> Item? {
            if let color = filter as? GenericFilter<RBFilter.ColorMatrix> {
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
            if let gaussian = filter as? GenericFilter<RBFilter.GaussianBlur> {
                precondition(gaussian.filter.options.subtracting([.opaque, .dithersResult]).isEmpty)
                scale = gaussian.filter.layerScale(basis.scale())
                flags |= 9 | UInt32(gaussian.filter.flags & 8) << 3
            } else {
                precondition(filter is GenericFilter<RBFilter.ColorMatrix> ||
                             filter is GenericFilter<RBAlphaThresholdEffect>)
            }
            let item = ensureLayer(item, flags: flags, scale: scale)
            item.clip = joinClipLists(item.clip, clip)
            let layer = item.layer!
            let effectiveScale = Double(layer.scale != 0 ? layer.scale : 1)
            let folded = RBAffineTransform(x: basis.x * effectiveScale,
                                          y: basis.y * effectiveScale,
                                          origin: basis.origin * effectiveScale)
            filter.applyTransform(CachedTransform(builder: self, transform: folded.cgAffineTransform))
            layer.appendFilter(filter)
            return item
        }

        static func canLowerColorFunction(_ function: RBColorMatrixFn, flags: RBColorFilterFlags,
                                   in layer: Layer) -> Bool {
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

        func lowerColorFunction(_ function: RBColorMatrixFn, flags: RBColorFilterFlags,
                                in layer: Layer) -> Float {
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

        func lowerColorFilters(in layer: Layer, extractingAlpha: Bool) -> Float {
            guard let filter = layer.firstFilter as? GenericFilter<RBFilter.ColorMatrix>,
                  filter.next == nil, layer.flags & 0x1001 == 0 else { return 1 }
            var flags = filter.filter.colorFlags
            if extractingAlpha { flags.insert(.extractAlpha) }
            let function = filter.filter.function
            guard Self.canLowerColorFunction(function, flags: flags, in: layer) else { return 1 }
            let factor = lowerColorFunction(function, flags: flags, in: layer)
            layer.removeSingleFilter(filter)
            return factor
        }

        func canApplyColorFunction(_ function: RBColorMatrixFn, style: Style, to item: Item) -> Bool {
            guard Style.isFiniteInvertible(style.transform) else { return false }
            let flags = RBColorFilterFlags(options: style.filterOptions,
                                           isPremultiplied: style.isPremultipliedColorFilter)
            // Only an unfiltered, single-paint group can transfer its
            // function without crossing a child operation.
            let singlePaint: Item?
            if let group = item as? LayerItem, group.effect.isEmpty,
               let layer = group.layer, layer.firstFilter == nil,
               let child = layer.singleItem, child.style == nil {
                singlePaint = child
            } else {
                singlePaint = nil
            }
            let tiled = item.hasTiledImagePaint || singlePaint?.hasTiledImagePaint == true ||
                (item as? LayerItem)?.layer?.hasInlineTiledColorFilter == true
            if tiled, (style as? ColorMatrixStyle)?.usesDefaultColorSpace != true,
               function.test(.alphaIdentity, flags: flags), !function.test(.identity, flags: flags),
               RBBlendFunction(blendMode: item.blendMode) != nil {
                return true
            }
            guard item.blendMode.mayDiscardAlpha else { return false }
            let hasImagePaint = item is GenericItem1<RBCoverage.Primitive, RBFill.Image> ||
                item is GenericItem1<RBCoverage.Path, RBFill.Image> ||
                singlePaint?.hasTiledImagePaint == true
            let hasCustomPaint = item is GenericItem1<RBCoverage.Primitive, RBFill.Custom> ||
                item is GenericItem1<RBCoverage.Path, RBFill.Custom>
            if hasCustomPaint,
               (style as? ColorMatrixStyle)?.usesDefaultColorSpace != true,
               style is ColorMatrixStyle ||
                style is ColorFilterStyle<RBColorStyle.Brightness> ||
                style is ColorFilterStyle<RBColorStyle.Saturation> ||
                style is ColorFilterStyle<RBColorStyle.Contrast> ||
                style is ColorFilterStyle<RBColorStyle.HueRotation> ||
                style is ColorFilterStyle<RBColorStyle.AlphaMultiply> ||
                style is ColorFilterStyle<RBColorStyle.ColorMultiply>,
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
            if style is ColorFilterStyle<RBColorStyle.Brightness> ||
                style is ColorFilterStyle<RBColorStyle.Saturation> ||
                style is ColorFilterStyle<RBColorStyle.Contrast> ||
                style is ColorFilterStyle<RBColorStyle.HueRotation> ||
                style is ColorFilterStyle<RBColorStyle.AlphaMultiply> ||
                style is ColorFilterStyle<RBColorStyle.ColorMultiply> ||
                style is ColorMatrixStyle, style.next == nil,
               (style as? ColorMatrixStyle)?.usesDefaultColorSpace != true,
               style.filterOptions.isEmpty || style.filterOptions == .linearColor,
               item.alpha == 1, item.blendMode == .normal,
               let wrapper = item as? LayerItem, wrapper.effect.isEmpty,
               wrapper.clip == nil || wrapper.clip?.next == nil &&
                wrapper.clip?.clip is GenericClip<RBCoverage.Primitive> &&
                wrapper.clip?.containsOnlyColorGaussianClips(transform: style.transform) == true,
               let child = wrapper.layer, child.canPrepareCustomGaussian,
               let blur = child.firstFilter as? GenericFilter<RBFilter.GaussianBlur>,
               blur.next == nil {
                // Preserve the Gaussian target before appending the outer
                // color filter; it cannot be folded into the source paint.
                return RBFilter.ColorMatrix(options: style.filterOptions, function: function,
                    isPremultiplied: style.isPremultipliedColorFilter).canRenderPrepared
            }
            // Nonidentity alpha-preserving scalar functions retain the Image
            // clip on their filter Layer. No-op functions keep the original
            // command selection gate before their target transition is removed.
            if hasImagePaint, !(style is ColorMatrixStyle),
               function.test(.alphaIdentity, flags: flags), !function.test(.identity, flags: flags) {
                return true
            }
            // A mixed Gradient Style chain keeps its original input boundary;
            // only a complete single function enters the typed paint receiver.
            let hasGradientPaint = item is GenericItem1<RBCoverage.Primitive, RBFill.Gradient> ||
                item is GenericItem1<RBCoverage.Path, RBFill.Gradient> ||
                item is GenericItem1<RBCoverage.Stroke<RBCoverage.StrokeablePath>, RBFill.Gradient>
            if hasGradientPaint, style.next != nil { return false }
            guard item.recording == nil || style.clips.isEmpty else { return false }
            if let matrix = style as? ColorMatrixStyle, matrix.usesDefaultColorSpace { return false }
            // The projection adapter still establishes an intermediate texture
            // boundary. Keep its complete color chain until that receiver owns
            // the corresponding function and precision state.
            if style.next?.executionStyles.contains(where: {
                $0 is GeometryMatrixStyle<RBGeometryStyle.Projection>
            }) == true { return false }
            func hasPendingChildStyles(_ item: Item) -> Bool {
                // Recorded Path commands keep their target transition. A
                // command-free task copy has its own typed paint receiver.
                if item.recording != nil, item is GenericItem1<RBCoverage.Path, RBFill.Color> { return true }
                guard let item = item as? LayerItem, let layer = item.layer,
                      layer.firstFilter == nil else { return false }
                return layer.linkedItems.contains { $0.style != nil || hasPendingChildStyles($0) }
            }
            // A partially prepared command tree can still contain a Style
            // owned by its raster adapter. Do not move an outer function ahead
            // of that unconsumed child operation.
            guard singlePaint is GenericItem1<RBCoverage.Path, RBFill.Color> ||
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
        func canLowerColorMatrix(_ item: Item, style: ColorMatrixStyle) -> Bool {
            // A matrix with an alpha offset can paint the cleared attachment
            // of an empty child. Preserve the Layer as its filter input.
            let group = item as? LayerItem
            let filtersEmptyLayer = group?.layer?.isEmpty == true && group?.layer?.firstFilter == nil &&
                group?.effect.isEmpty == true && Float16(style.matrix.a5) != 0
            if item.blendMode == .copy,
               let paint = item as? GenericItem1<RBCoverage.Primitive, RBFill.Color>,
               paint.coverage.kind == 2, paint.coverage.mode == 1, paint.coverage.flags == 0,
               !style.isPremultiplied, !style.usesDefaultColorSpace, style.next == nil,
               style.clip == nil, item.clip == nil, Style.isFiniteInvertible(style.transform),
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
            let colorChain = item.hasPrimitiveColorFilterInput && style.next is ColorMatrixStyle &&
                style.canPrepareLayerFilterChain && style.executionStyles.allSatisfy {
                    $0 is ColorMatrixStyle && !$0.isPremultipliedColorFilter &&
                        $0.filterOptions == style.filterOptions
                }
            guard style.next == nil || colorChain, item.recording == nil || style.clips.isEmpty,
                  !style.usesDefaultColorSpace, Style.isFiniteInvertible(style.transform),
                  item.blendMode == .normal,
                  item is LayerItem || !style.isPremultiplied && Float16(style.matrix.a5) != 0,
                  filtersEmptyLayer || preparedColors || item.hasSampledColorFilterInput ||
                    item.hasPrimitiveColorFilterInput ||
                    item.recording == nil && (item is LayerItem ||
                        item is GenericItem1<RBCoverage.Path, RBFill.Color> ||
                        item is GenericItem1<RBCoverage.Primitive, RBFill.Color> ||
                        item is GenericItem1<RBCoverage.Path, RBFill.Image> ||
                        item is GenericItem1<RBCoverage.Primitive, RBFill.Image> ||
                        item is GenericItem1<RBCoverage.Path, RBFill.Gradient> ||
                        item is GenericItem1<RBCoverage.Primitive, RBFill.Gradient> ||
                        item is GenericItem1<RBCoverage.Path, RBFill.Custom> ||
                        item is GenericItem1<RBCoverage.Primitive, RBFill.Custom>) else { return false }
            return true
        }

        func applyColorMatrixFunction(_ function: RBColorMatrixFn, options: GraphicsContext.FilterOptions,
                                      to item: Item, transform: CGAffineTransform, clip: ClipNode?,
                                      isPremultiplied: Bool = false) -> Item? {
            let filter = GenericFilter(RBFilter.ColorMatrix(options: options, function: function,
                                                           isPremultiplied: isPremultiplied))
            return applyLayerFilter(filter, to: item, basis: RBAffineTransform(transform), clip: clip)
        }

        func affineStyleDraw(_ item: Item, in layer: Layer, transform: RBAffineTransform,
                             basis: RBAffineTransform, clip: ClipNode?, clipBounds: CGRect) {
            var inverse = basis
            inverse.invert()
            let compound = (inverse * transform) * basis
            if compound != .identity {
                let style = item.style
                item.style = nil
                item.applyTransform(CachedTransform(builder: self, transform: compound.cgAffineTransform),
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

        func joinClipLists(_ first: ClipNode?, _ second: ClipNode?) -> ClipNode? {
            guard var current = first else { return second }
            guard var result = second else { return first }
            while true {
                result = ClipNode(clip: current.clip, next: result, heap: heap)
                guard let next = current.next else { return result }
                current = next
            }
        }

        // A plain singleton transfers directly. A nested LayerItem can also
        // receive the outer filter chain without copying its owned nodes.
        func mergeLayerItem(_ layer: Layer, effect: Layer.Effect, flags: UInt8) -> Item? {
            guard canMergeLayerItem(layer, effect: effect, flags: flags) else { return nil }
            if flags & 1 != 0 || layer.firstFilter != nil || layer.flags & 0x144f != 0 {
                let item = layer.singleItem as! LayerItem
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
        func canMergeLayerItem(_ layer: Layer, effect: Layer.Effect, flags: UInt8) -> Bool {
            guard flags <= 1, effect.isEmpty, layer.scale == 0,
                  let item = layer.singleItem, item.headerFlags & 0x1c == 0,
                  item.style == nil, item.blendMode == .normal
            else { return false }
            let permitsRecordedLayer: Bool
            if let child = (item as? LayerItem)?.layer,
               let blur = child.firstFilter as? GenericFilter<RBFilter.GaussianBlur>,
               blur.next == nil, blur.canRenderPrepared,
               child.singleItem is GenericItem1<RBCoverage.Primitive, RBFill.Image> ||
                child.singleItem is GenericItem1<RBCoverage.Path, RBFill.Image> ||
                !child.isEmpty && child.linkedItems.allSatisfy({ $0 is GenericItem1<RBCoverage.Primitive, RBFill.Color> }) {
                permitsRecordedLayer = true
            } else {
                permitsRecordedLayer = item.recording == nil || !preservesExecutionCommands
            }
            if flags & 1 == 0, layer.firstFilter == nil, layer.flags & 0x144f == 0,
               item is GenericItem1<RBCoverage.Primitive, RBFill.Color> ||
                  item is GenericItem1<RBCoverage.Path, RBFill.Color> ||
                  item is GenericItem1<RBCoverage.Stroke<RBCoverage.StrokeablePath>, RBFill.Color> ||
                  item is GenericItem1<RBCoverage.Glyphs, RBFill.Color> ||
                  item is GenericItem1<RBCoverage.Primitive, RBFill.Gradient> ||
                  item is GenericItem1<RBCoverage.Primitive, RBFill.Custom> ||
                  item is GenericItem1<RBCoverage.Path, RBFill.Custom> ||
                  item is GenericItem1<RBCoverage.Path, RBFill.Gradient> ||
                  item is GenericItem1<RBCoverage.Path, RBFill.Image> ||
                  item is GenericItem1<RBCoverage.Primitive, RBFill.Image> ||
                  permitsRecordedLayer && item is LayerItem { return true }
            // Scale and tagged Effect composition need their separate receivers.
            guard permitsRecordedLayer, item.headerFlags & 0x1c == 0,
                  let item = item as? LayerItem, item.effect.isEmpty,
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
                    if let blur = current as? GenericFilter<RBFilter.GaussianBlur>,
                       !blur.filter.options.subtracting([.opaque, .dithersResult]).isEmpty { return false }
                    guard current.commutesWithClip else { return false }
                    filter = current.next
                }
            }
            return true
        }

        // This extraction is for the isolated unstyled clip-conversion path.
        // A clipped inverse item and a multi-item group retain their layer.
        func mergeLayerItem(_ layer: Layer, inverse: Bool) -> Item? {
            guard let item = layer.singleItem,
                  item.style == nil, item.blendMode == .normal, item.canMakeClip,
                  !inverse || item.clip == nil else { return nil }
            return layer.takeSingleItem()
        }

        // Prepared mask children keep their retained filter when the outer
        // unfiltered wrapper transfers ownership into its Clip.
        func clipLayer(_ layer: Layer, in state: inout State, opacity: Float, mode: UInt8) -> Bool {
            guard profile.rawValue != 0, opacity.isFinite, opacity > 0, opacity <= 1,
                  mode <= 1, layer.firstFilter == nil, layer.scale == 0, layer.flags & 0x144d == 0,
                  let wrapper = layer.singleItem as? LayerItem,
                  wrapper.style == nil, wrapper.blendMode == .normal,
                  wrapper.effect.isEmpty, let child = wrapper.layer,
                  child.scale.isFinite, child.scale >= 0, child.flags & 0xe == 0
            else { return false }
            let hasImageBlur = child.firstFilter is GenericFilter<RBFilter.GaussianBlur> &&
                (child.singleItem is GenericItem1<RBCoverage.Primitive, RBFill.Image> ||
                    child.singleItem is GenericItem1<RBCoverage.Path, RBFill.Image>)
            let hasPrimitiveBlur = child.firstFilter is GenericFilter<RBFilter.GaussianBlur> &&
                child.singleItem is GenericItem1<RBCoverage.Primitive, RBFill.Color>
            let hasPrimitiveThreshold = mode == 0 &&
                child.firstFilter is GenericFilter<RBAlphaThresholdEffect> &&
                child.singleItem is GenericItem1<RBCoverage.Primitive, RBFill.Color>
            let hasColorFilter: Bool
            if let filter = child.firstFilter as? GenericFilter<RBFilter.ColorMatrix>,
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
                var clips = RBVector<4, Clip>()
                item.makeClip(using: self, alpha: opacity, mode: mode, into: &clips)
                for index in 0..<clips.count { state.push(clips[index]) }
            }
            if let retained = simplified.layer {
                retained.discardColor()
                let contents = RBLayerExecutionView(layer: retained, profile: profile)
                let command = GraphicsContext.DrawingClip(transform: .identity,
                    contents: .layer(contents, Double(opacity), mode == 1 ? .inverse : []))
                state.push(LayerClip(heap: heap, contents: contents, opacity: opacity,
                    mode: mode, command: command, ownsPrimaryLayer: true))
            }
            return true
        }

        // The Item has already passed through preparation in Layer.copy.
        // A retained Threshold filter owns its primitive; only an unfiltered
        // outer wrapper can transfer the single Item out of its Layer.
        func simplifyClipLayer(_ layer: Layer, inverse: Bool) -> (layer: Layer?, item: Item?) {
            precondition(layer.firstFilter == nil ||
                layer.firstFilter is GenericFilter<RBAlphaThresholdEffect> &&
                layer.firstFilter?.next == nil &&
                layer.singleItem is GenericItem1<RBCoverage.Primitive, RBFill.Color>)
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

        // The retained command operators assemble their copied root directly.
        // Transfer that root with the same Heap used by their copy operations.
        func moveContents(taking items: [Item]) -> Contents? {
            ensureContents()
            precondition(contents!.rootLayer.isEmpty)
            for item in items { contents!.rootLayer.appendItem(item) }
            return moveContents()
        }

        func moveContents() -> Contents? {
            precondition(layerState == nil || layerState === rootLayerState)
            if stateIsInitialized {
                // Only the embedded root State is reset. Independently copied
                // States and the published Items keep their recorded values.
                drawingState.pointee.transform = .identity
                drawingState.pointee.clip = nil
                drawingState.pointee.style = nil
                drawingState.pointee.layerIdentifier = 1
                // Finite viewport and eager mask fields carry the clip into
                // the raster adapter; they must not survive a new recording.
                drawingState.pointee.clipBoundingRect = initialClipBounds
                drawingState.pointee.maskTexture = nil
                drawingState.pointee.maskCoverageRect = nil
                drawingState.pointee.clipScissorRect = nil
            }
            let result = contents
            contents = nil
            layerState = nil
            rootLayerState.layer = nil
            layerIdentifier = 0
            return result
        }

        private func allocateState() -> RBDrawingState {
            guard let state = freeState else {
                return RBDrawingState.allocate(capacity: 1)
            }
            let allocation = UnsafeMutableRawPointer(state)
            let link = allocation.assumingMemoryBound(to: RBDrawingState?.self)
            freeState = link.pointee
            link.deinitialize(count: 1)
            return allocation.bindMemory(to: State.self, capacity: 1)
        }

        func deleteState(_ state: RBDrawingState) {
            precondition(state != drawingState && state.pointee.list.builder === self)
            // A free slot contains only its next link. Release Swift-owned
            // payloads before rebinding the allocation as that free-list header.
            state.deinitialize(count: 1)
            UnsafeMutableRawPointer(state)
                .bindMemory(to: RBDrawingState?.self, capacity: 1)
                .initialize(to: freeState)
            freeState = state
        }

        private func clearCaches() {
            while let state = freeState {
                let allocation = UnsafeMutableRawPointer(state)
                let link = allocation.assumingMemoryBound(to: RBDrawingState?.self)
                freeState = link.pointee
                link.deinitialize(count: 1)
                allocation.deallocate()
            }
            while let frame = freeLayerState {
                freeLayerState = frame.next
                frame.next = nil
            }
        }

        func copyState(_ source: RBDrawingState) -> RBDrawingState {
            precondition(source.pointee.list.builder === self)
            let state = allocateState()
            var copy = source.pointee
            copy.next = nil
            state.initialize(to: copy)
            ownedStateCount += 1
            return state
        }

        func destroyState(_ state: RBDrawingState) {
            precondition(state != drawingState && state.pointee.list.builder === self)
            precondition(ownedStateCount > 0)
            deleteState(state)
            ownedStateCount -= 1
        }

        func beginLayer(_ source: RBDrawingState, flags: UInt32 = 0) -> RBDrawingState {
            _ = currentLayer(source)
            let parentBounds = RBRect(layerState!.bounds)
            layerIdentifier &+= 1
            let layer = Layer(identifier: layerIdentifier, flags: flags)
            let frame: LayerState
            if let free = freeLayerState {
                freeLayerState = free.next
                frame = free
            } else {
                frame = LayerState()
            }
            serial &+= 1
            frame.layer = layer
            frame.next = layerState
            frame.serial = serial
            layerState = frame
            var basis = RBAffineTransform.identity
            var bounds = inputBounds(source, bounds: parentBounds, basis: &basis)
            bounds.moveIdentity(&basis)
            frame.bounds = bounds.cgRect
            let state = allocateState()
            // The retained command executor carries its own raster input box.
            // Source crop queries use the LayerState domain above instead.
            state.initialize(to: State(layerIdentifier: layer.identifier, frameSerial: frame.serial,
                                       source: source.pointee, bounds: source.pointee.clipBoundingRect))
            return state
        }

        func endLayer(_ state: RBDrawingState) -> Layer {
            let layer = currentLayer(state)
            guard let frame = layerState, frame !== rootLayerState else {
                preconditionFailure("The root layer is not a child scope")
            }
            layerState = frame.next
            frame.next = freeLayerState
            // Free frames do not own the completed layer's retained commands.
            frame.layer = nil
            freeLayerState = frame
            return layer
        }
    }

    final class Contents {
        struct Profile: RawRepresentable, Equatable {
            let rawValue: UInt8
        }

        // Moving these owners out of deinit lets a worker retire the graph
        // without capturing or resurrecting the Contents identity itself.
        private final class Retirement {
            var root: Layer?
            var heap: RBHeap.Storage?
            var profile: Profile

            init(root: Layer, profile: Profile) {
                self.root = root
                self.heap = .make(inlineCapacity: 256)
                self.profile = profile
            }

            func destroy() {
                root?.destroy()
                root = nil
                heap = nil
            }
        }

        private var retirement: Retirement?
        var rootLayer: Layer { retirement!.root! }
        var heap: RBHeap.Storage { retirement!.heap! }
        var profile: Profile {
            get { retirement!.profile }
            set { retirement!.profile = newValue }
        }

        init(rootLayer: Layer = Layer(), profile: Profile = Profile(rawValue: 0)) {
            self.retirement = Retirement(root: rootLayer, profile: profile)
        }

        func getImage(size: CGSize, colorSpace: RBColorSpace) -> ImageTexture? {
            let root = rootLayer
            guard root.scale == 0, root.firstFilter == nil, root.flags & 0x1001 == 0,
                  let item = root.singleItem, item.clip == nil, item.style == nil,
                  item.alpha == 1, item.blendMode == .normal,
                  let image = item as? GenericItem1<RBCoverage.Primitive, RBFill.Image>,
                  image.coverage.contains(RBRect(CGRect(origin: .zero, size: size)),
                                          transform: image.transform) else { return nil }
            return image.fill.getImage(size: size, transform: RBAffineTransform(image.transform),
                                       colorSpace: colorSpace)
        }

        deinit {
            let owners = retirement!
            retirement = nil
            let deferred = owners.heap!.withUnsafeMutablePointerToHeader { heap in
                guard let head = heap.pointee.head else { return false }
                return head.pointee.link > 3
            }
            if deferred {
                let transfer = UnsafeSendableBox(owners)
                DispatchQueue.global().async { transfer.value.destroy() }
            } else {
                owners.destroy()
            }
        }
    }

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
