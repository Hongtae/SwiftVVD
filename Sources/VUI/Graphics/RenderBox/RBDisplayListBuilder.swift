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
            guard let layer = layerState?.layer,
                  layer.identifier == state.pointee.layerIdentifier else {
                preconditionFailure("Drawing state does not belong to the active layer")
            }
            return layer
        }

        func append(_ item: Item, state: RBDrawingState) {
            let layer = currentLayer(state)
            if profile.rawValue == 0 { layer.appendItem(item) }
            else { draw(item, in: layer) }
        }

        func draw(_ item: Item, in layer: Layer) {
            if profile.rawValue == 0 {
                layer.append(item, using: self)
            } else if let style = item.style {
                style.draw(item, in: layer, using: self)
            } else {
                nullStyleDraw(item, in: layer)
            }
        }

        func nullStyleDraw(_ item: Item, in layer: Layer) {
            if profile.rawValue != 0, item.alpha == 0, item.blendMode.mayDiscardAlpha {
                item.destroy()
                return
            }
            guard let simplified = item.simplify(using: self) else { return }
            if profile.rawValue != 0, let wrapper = simplified as? LayerItem,
               wrapper.blendMode == .normal, let child = wrapper.layer, !child.isEmpty,
               child.items.allSatisfy({ $0.style == nil }) {
                let factor = lowerColorFilters(in: child, extractingAlpha: true)
                if factor != 1 {
                    wrapper.alpha = Float16(Float(wrapper.alpha) * factor)
                    if wrapper.recording != nil { wrapper.recording!.state.opacity = Double(wrapper.alpha) }
                }
            }
            if profile.rawValue != 0, let wrapper = simplified as? LayerItem,
               wrapper.alpha == 1, wrapper.blendMode == .normal, wrapper.clip == nil,
               wrapper.effect.isEmpty, let child = wrapper.layer,
               child.firstItem?.next != nil, child.scale == 0, child.flags & 0x484f == 0,
               child.items.allSatisfy({ item in
                   item.style == nil && item.blendMode == .normal &&
                       (item is GenericItem1<RBCoverage.Primitive, RBFill.Color> ||
                        item is GenericItem1<RBCoverage.Path, RBFill.Color>)
               }),
               child.firstFilter == nil, child.itemColorInfo != nil, layer.itemColorInfo != nil {
                layer.appendLayerItems(from: child)
                wrapper.destroy()
                return
            }
            if profile.rawValue != 0, let wrapper = simplified as? LayerItem,
               wrapper.blendMode == .normal, let child = wrapper.layer,
               let merged = mergeLayerItem(child, effect: wrapper.effect, flags: 0) {
                merged.alpha = Float16(Float(merged.alpha) * Float(wrapper.alpha))
                if merged.recording != nil {
                    merged.recording!.state.opacity = Double(merged.alpha)
                }
                merged.blendMode = wrapper.blendMode
                merged.clip = joinClipLists(merged.clip, wrapper.clip)
                layer.append(merged, using: self)
                wrapper.destroy()
                return
            }
            layer.append(simplified, using: self)
        }

        func draw(_ source: Contents, in context: GraphicsContext) {
            draw(source.rootLayer, sourceProfile: source.profile, in: context)
        }

        func draw(_ source: Layer, sourceProfile: Contents.Profile? = nil,
                  in context: GraphicsContext) {
            let items = source.items
            let selected = profile.rawValue != 0 && sourceProfile?.rawValue == 0
                ? items.filter { !$0.hasNoEffect() } : items
            if selected.count == items.count, items.contains(where: { $0 is LayerItem }),
               context.drawPreparedRoot(source) { return }
            var context = context
            if let filter = source.singleOperationColorMatrixFilter {
                context.copyOnWrite()
                let style = filter.executionStyle(bounds: context.deviceClipBoundingRect, using: self)
                context.storage.state.pointee.installPreparedStyle(style)
            }
            draw(selected, flags: source.flags, hasFilters: source.firstFilter != nil, in: context)
        }

        // Prepare an independent command tree before attempting task admission.
        // Rejection leaves the original commands available to their executor.
        func drawPreparedCommands(_ source: Contents, in context: GraphicsContext) -> Bool {
            let root = source.rootLayer
            guard root.firstFilter == nil else { return false }
            let copying = Builder()
            copying.setProfile(profile)
            let prepared = Layer(flags: root.flags)
            for item in root.items {
                // Contents selection precedes copying and Style consumption.
                // Child Layer copies have a separate preparation boundary.
                if profile.rawValue != 0, source.profile.rawValue == 0, item.hasNoEffect() { continue }
                copying.draw(item.copy(using: copying), in: prepared)
            }
            defer { withExtendedLifetime(copying) {} }
            return context.drawPreparedRoot(prepared)
        }

        // The immediate command adapter uses the same prepared singleton
        // reduction as list replay. Only the receiving copy is consumed.
        func drawSingletonLayer(_ contents: any RBLayerExecutionContents,
                                transform: CGAffineTransform, in context: GraphicsContext) -> Bool {
            guard profile.rawValue != 0, context.recording == nil,
                  context.storage.state.pointee.style == nil, context.blendMode == .normal,
                  Style.isFiniteInvertible(transform), let source = contents.rootLayer,
                  canMergeLayerItem(source, effect: .init(), flags: 0) else { return false }
            let copy = source.copy(using: self)
            copy.applyTransform(CachedTransform(builder: self, transform: transform))
            let wrapper = LayerItem(layer: copy, profile: profile)
            wrapper.alpha = Float16(context.opacity)
            wrapper.clip = context.storage.state.pointee.clip
            let prepared = Layer(flags: 0x100)
            draw(wrapper, in: prepared)
            guard prepared.firstItem == nil || prepared.singleItem !== wrapper else { return false }

            var receiver = context
            receiver.copyOnWrite()
            receiver.transform = .identity
            receiver.opacity = 1
            receiver.storage.state.pointee.clip = nil
            receiver.storage.state.pointee.maskTexture = nil
            receiver.storage.state.pointee.maskCoverageRect = nil
            receiver.storage.state.pointee.clipScissorRect = nil
            if receiver.drawPreparedRoot(prepared) { return true }
            let receiving = CachedTransform(builder: self)
            for item in prepared.items { item.draw(in: receiver, copyingStylesWith: receiving) }
            return true
        }

        // Keep the recorded commands intact until the complete typed copy has
        // passed task admission. An unsupported child returns to command replay.
        func drawPreparedLayer(_ contents: any RBLayerExecutionContents,
                               transform: CGAffineTransform, in context: GraphicsContext) -> Bool {
            guard profile.rawValue != 0, context.recording == nil,
                  context.storage.state.pointee.style == nil || context.storage.state.pointee.style is ColorMatrixStyle ||
                    context.storage.state.pointee.style is AlphaThresholdStyle ||
                    context.storage.state.pointee.style is ShadowStyle,
                  context.storage.state.pointee.maskTexture == nil || context.storage.state.pointee.clip != nil,
                  context.storage.state.pointee.clipScissorRect == nil || context.storage.state.pointee.clip != nil,
                  Style.isFiniteInvertible(transform), let source = contents.rootLayer else { return false }
            let copying = Builder()
            let copy = source.copy(using: copying)
            copy.applyTransform(CachedTransform(builder: copying, transform: transform))
            let wrapper = LayerItem(layer: copy, profile: copying.profile)
            wrapper.recording = .init(state: .init(context), contents: nil, geometryBounds: copy.boundingRect)
            wrapper.recording!.state.transform = .identity
            wrapper.alpha = Float16(context.opacity)
            wrapper.blendMode = context.blendMode
            wrapper.clip = context.storage.state.pointee.clip
            wrapper.style = context.storage.state.pointee.style
            let root = Layer(flags: 0x100)
            root.appendItem(wrapper)
            var receiver = context
            receiver.copyOnWrite()
            receiver.transform = .identity
            receiver.opacity = 1
            receiver.blendMode = .normal
            receiver.storage.state.pointee.style = nil
            receiver.storage.state.pointee.clip = nil
            receiver.storage.state.pointee.maskTexture = nil
            receiver.storage.state.pointee.maskCoverageRect = nil
            receiver.storage.state.pointee.clipScissorRect = nil
            defer { withExtendedLifetime(copying) {} }
            return receiver.drawPreparedRoot(root)
        }

        // Immediate layer drawing and recorded replay share the same prepared
        // Style receiver. Allocate a receiving copy before consuming anything.
        func drawColorFunctionLayer(_ contents: any RBLayerExecutionContents,
                                    transform: CGAffineTransform, in context: GraphicsContext) -> Bool {
            guard profile.rawValue != 0, context.recording == nil,
                  let style = context.storage.state.pointee.style,
                  let function = style.colorMatrixFunction,
                  Style.isFiniteInvertible(transform), let source = contents.rootLayer else { return false }
            let copy = source.copy(using: self)
            copy.applyTransform(CachedTransform(builder: self, transform: transform))
            let wrapper = LayerItem(layer: copy, profile: profile)
            wrapper.recording = .init(state: .init(context), contents: nil,
                                      geometryBounds: copy.boundingRect)
            wrapper.recording!.state.transform = .identity
            wrapper.alpha = Float16(context.opacity)
            wrapper.blendMode = context.blendMode
            wrapper.clip = context.storage.state.pointee.clip
            wrapper.style = style
            guard canApplyColorFunction(function, style: style, to: wrapper) else { return false }
            let prepared = Layer(flags: 0x100)
            draw(wrapper, in: prepared)

            var receiver = context
            receiver.copyOnWrite()
            receiver.transform = .identity
            receiver.opacity = 1
            receiver.blendMode = .normal
            receiver.deviceClipBoundingRect = style.executionStyles.last!.clipBoundingRect
            receiver.storage.state.pointee.style = nil
            receiver.storage.state.pointee.clip = nil
            receiver.storage.state.pointee.maskTexture = nil
            receiver.storage.state.pointee.maskCoverageRect = nil
            receiver.storage.state.pointee.clipScissorRect = nil
            if receiver.drawPreparedRoot(prepared) { return true }
            let receiving = CachedTransform(builder: self)
            for item in prepared.items { item.draw(in: receiver, copyingStylesWith: receiving) }
            return true
        }

        // The mask executor can replay an ItemClip without a second owning
        // Layer. Only the receiving copy enters the destination's Item chain.
        func draw(_ item: Item, in context: GraphicsContext) {
            draw([item], flags: 2, hasFilters: false, in: context)
        }

        private func draw(_ items: [Item], flags: UInt32, hasFilters: Bool,
                          in context: GraphicsContext) {
            let transform = CachedTransform(builder: self,
                transform: context.transform,
                outerStyle: context.storage.state.pointee.style,
                outerClipBounds: context.deviceClipBoundingRect,
                outerClip: context.storage.state.pointee.clip)
            if context.recording != nil, !hasFilters,
               context.opacity == 1, context.blendMode == .normal,
               context.storage.state.pointee.style == nil,
               context.storage.state.pointee.clip == nil,
               Style.isFiniteInvertible(context.transform),
               items.allSatisfy({ item in
                   item.recording != nil && item.style == nil && item.blendMode == .normal &&
                       (item is GenericItem1<RBCoverage.Primitive, RBFill.Color> ||
                        item is GenericItem1<RBCoverage.Glyphs, RBFill.Color> ||
                        item is GenericItem1<RBCoverage.Primitive, RBFill.Image> ||
                        item is GenericItem1<RBCoverage.Primitive, RBFill.Gradient>)
               }) {
                // Preserve receiving paint and Clip owners through recording.
                // Reissuing frontend commands would reconstruct reduced Clips
                // and share the source command's borrowed arena payloads.
                for item in items {
                    let copy = item.copy(using: self)
                    copy.applyTransform(transform, applyingOuterState: false)
                    copy.recording!.state.deviceClipBoundingRect = copy.recording!.state.deviceClipBoundingRect
                        .intersection(context.deviceClipBoundingRect)
                    append(copy, state: context.storage.state)
                }
                return
            }
            var context = context
            var receiving: CachedTransform?
            var sourceBuilder: Builder?
            if context.recording == nil, !hasFilters,
               context.storage.state.pointee.style == nil,
               Style.isFiniteInvertible(context.transform),
               items.allSatisfy({ item in
                   item.style == nil && item.blendMode == .normal &&
                       (item is GenericItem1<RBCoverage.Primitive, RBFill.Color> ||
                        item is GenericItem1<RBCoverage.Primitive, RBFill.Image>)
               }) {
                // Coverage containment is tested in the receiving coordinates.
                // Copy the records without preparation, apply that basis, then
                // let draw simplify them. Preparing before this step can consume
                // a Clip whose transformed bounds no longer fit the Image.
                sourceBuilder = Builder()
                receiving = CachedTransform(builder: sourceBuilder!, transform: context.transform)
                context.transform = .identity
            }
            let preparation = CachedTransform(builder: self)
            let prepared = Layer(flags: flags & 0xfffc07ff)
            // Select root sources before consuming their Styles. An admitted
            // group's children are copied by Layer.copy without this root gate.
            // Other Style families still perform selection in their executor.
            for item in items {
                if context.recording == nil, !context.drawingBackend.copiesLayerContents,
                   context.storage.state.pointee.style == nil,
                   canPrepare(item.style, blendMode: item.blendMode),
                   Style.isFiniteInvertible(context.transform) {
                    let bounds = item.styledBounds(item.style, flags: [])
                    if bounds.isEmpty || !bounds.cgRect.applying(receiving?.clipTransform ?? context.transform)
                        .intersects(context.deviceClipBoundingRect) { continue }
                }
                var copy = item.copy(using: sourceBuilder ?? self)
                if let receiving {
                    copy.applyTransform(receiving, applyingOuterState: false)
                    copy = copy.copy(using: self)
                    copy.applyTransform(preparation, applyingOuterState: false)
                }
                draw(copy, in: prepared)
            }
            // Independent items also permit replay into the same source list.
            if context.drawPreparedRoot(prepared) { return }
            func containsCustomEffect(_ item: Item) -> Bool {
                guard let group = item as? LayerItem else { return false }
                return group.effect.layerEffect is GenericEffect<RBCustomEffect> ||
                    group.layer?.items.contains(where: containsCustomEffect) == true
            }
            if prepared.items.contains(where: containsCustomEffect) {
                // An unadmitted effect tree has consumed its Styles. Replay
                // the original commands, whose Style owners are still intact.
                for item in items { item.draw(in: context, copyingStylesWith: transform) }
                return
            }
            let replay = receiving == nil ? transform : CachedTransform(builder: self,
                transform: .identity,
                outerClipBounds: context.deviceClipBoundingRect,
                outerClip: context.storage.state.pointee.clip)
            for item in prepared.items { item.draw(in: context, copyingStylesWith: replay) }
            withExtendedLifetime(sourceBuilder) {}
        }

        // Admission for the command-to-prepared execution adapter. Other
        // Styles retain their existing raster execution until prepared.
        func canPrepare(_ style: Style?, blendMode: GraphicsContext.BlendMode,
                        includingColorMatrix: Bool = false) -> Bool {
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
                    .intersection(clipBounds)
            }
            draw(item, in: layer)
            return true
        }

        func ensureLayer(_ item: Item, flags: UInt32, scale: Float) -> LayerItem {
            precondition(flags == 0x300 || flags == 0x30a || flags == 0x280 || flags == 0x209 || flags == 0x80 || flags == 0x1a0 || flags == 0x180)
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
                return layerItem
            }
            let style = item.style
            item.style = nil
            let layer = makeLayer(flags: 0x80 | (flags & 1 != 0 ? 0x400 : 0))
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
                    // The command adapter still needs its original target
                    // transition even when preparation removes the operation.
                    item.recording?.preservesColorFunctionRange = true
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
                precondition(gaussian.filter.options.isEmpty)
                scale = gaussian.filter.layerScale(basis.scale())
                flags |= 9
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
            guard (item.recording == nil || style.clips.isEmpty), Style.isFiniteInvertible(style.transform),
                  item.blendMode.mayDiscardAlpha else { return false }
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
                return layer.items.contains { $0.style != nil || hasPendingChildStyles($0) }
            }
            // A partially prepared command tree can still contain a Style
            // owned by its raster adapter. Do not move an outer function ahead
            // of that unconsumed child operation.
            guard !hasPendingChildStyles(item) else { return false }
            let flags = RBColorFilterFlags(options: style.filterOptions,
                                           isPremultiplied: style.isPremultipliedColorFilter)
            return function.test(.identity, flags: flags) || function.test(.alphaZero, flags: flags) ||
                (!function.test(.hasAlphaOffset, flags: flags) &&
                    item.canAppendColorFunction(function, flags: flags))
        }

        // Recorded commands admit primitive color or sampled paint. Typed
        // paints retain alpha-producing matrices as separate Layer filters.
        func canLowerColorMatrix(_ item: Item, style: ColorMatrixStyle) -> Bool {
            guard style.next == nil, item.recording == nil || style.clips.isEmpty, !style.isPremultiplied,
                  !style.usesDefaultColorSpace, Style.isFiniteInvertible(style.transform),
                  Float16(style.matrix.a5) != 0, item.blendMode == .normal,
                  item.hasSampledColorFilterInput || item.hasPrimitiveColorFilterInput ||
                    item.recording == nil && (item is GenericItem1<RBCoverage.Path, RBFill.Color> ||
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
                    .intersection(clipBounds)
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

        // The source Layer must be unfiltered and zero-scale. A typed nested
        // LayerItem transfers intact, including the filters owned by its child;
        // this does not merge filter chains or combine Effects/scales.
        func mergeLayerItem(_ layer: Layer, effect: Layer.Effect, flags: UInt8) -> Item? {
            guard canMergeLayerItem(layer, effect: effect, flags: flags) else { return nil }
            return layer.takeSingleItem()
        }

        // Command adapters query admission before allocating a receiving copy.
        // Extraction itself remains exclusive to the prepared Builder.
        func canMergeLayerItem(_ layer: Layer, effect: Layer.Effect, flags: UInt8) -> Bool {
            guard flags == 0, effect.isEmpty,
                  layer.firstFilter == nil, layer.scale == 0, layer.flags & 0x144f == 0,
                  let item = layer.singleItem, item.style == nil, item.blendMode == .normal,
                  item is GenericItem1<RBCoverage.Primitive, RBFill.Color> ||
                  item is GenericItem1<RBCoverage.Path, RBFill.Color> ||
                  item is GenericItem1<RBCoverage.Stroke<RBCoverage.StrokeablePath>, RBFill.Color> ||
                  item is GenericItem1<RBCoverage.Glyphs, RBFill.Color> ||
                  item is GenericItem1<RBCoverage.Primitive, RBFill.Gradient> ||
                  item is GenericItem1<RBCoverage.Path, RBFill.Gradient> ||
                  item is GenericItem1<RBCoverage.Path, RBFill.Image> ||
                  item is GenericItem1<RBCoverage.Primitive, RBFill.Image> ||
                  item.recording == nil && item is LayerItem else { return false }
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

        // This receiver handles unfiltered clip layers without an Effect.
        // The Item has already passed through preparation in Layer.copy.
        func simplifyClipLayer(_ layer: Layer, inverse: Bool) -> (layer: Layer?, item: Item?) {
            precondition(layer.firstFilter == nil)
            if layer.isEmpty, layer.flags & 0x1001 == 0 {
                layer.destroy()
                return (nil, nil)
            }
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

        func beginLayer(_ source: RBDrawingState) -> RBDrawingState {
            _ = currentLayer(source)
            layerIdentifier &+= 1
            let layer = Layer(identifier: layerIdentifier)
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
            // Retain the existing raster receiving domain while style ROI
            // remains represented by the command's filter chain.
            frame.bounds = source.pointee.clipBoundingRect
            layerState = frame
            let state = allocateState()
            state.initialize(to: State(layerIdentifier: layer.identifier,
                                       source: source.pointee, bounds: frame.bounds))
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
            // Retained filter metadata has its own query path. Until that
            // receiver is available, keep it outside complete-chain admission.
            guard firstFilter == nil, var result = itemColorInfo else { return nil }
            result.includeHeadroom(headroom)
            return result
        }
        private var cachedBounds: CGRect?
        private var cachedMinScale: Float = -1
        var boundingRect: CGRect {
            if let cachedBounds { return cachedBounds }
            let bounds = computeBounds().cgRect
            cachedBounds = bounds
            return bounds
        }

        func computeBounds(root: RBBounds? = nil) -> RBRect {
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

        // A snapshot permits replay into a destination that appends to this
        // same layer. The links themselves belong to the layer, not the view.
        var items: [Item] {
            var result: [Item] = []
            var current = firstItem
            while let item = current {
                result.append(item)
                current = item.next
            }
            return result
        }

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
                builder.draw(item.copy(using: builder), in: copy)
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
            items.contains { item in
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

        fileprivate func removeSingleFilter(_ filter: LayerFilter) {
            precondition(firstFilter === filter && filter.next == nil)
            filter.destroy()
            firstFilter = nil
            cachedBounds = nil
        }

        func discardColor() {
            guard flags & 2 == 0 else { return }
            flags |= 2
            for item in items {
                if let item = item as? LayerItem, item.effect.layerEffect?.permitsAlphaOnlyInput != false {
                    item.layer?.discardColor()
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
            // Empty-destination blend reduction remains in the command
            // executor. Prepared ordinary draws can prune covering clips.
            guard builder.profile.rawValue != 0,
                  lastItem != nil || item.blendMode == .normal || flags & 0x101 != 0,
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
            guard let tail = source.lastItem,
                  let incoming = source.itemColorInfo, itemColorInfo != nil else {
                preconditionFailure("A chain transfer requires nonempty, complete source metadata.")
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
            itemColorInfo!.info(incoming)
            source.itemColorInfo = .init()
            // Filters, scale and headroom stay with their original Layer.
        }

        func invalidateBounds() {
            cachedBounds = nil
            cachedMinScale = -1
        }
    }
}
