//
//  File: GraphicsContext+Replay.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation

extension GraphicsContext {
    func replay(_ source: RBDisplayList.Contents) {
        if recording == nil,
           drawPreparedRoot(source.rootLayer, sourceProfile: source.profile) != .rejected { return }
        replay(source.rootLayer, sourceProfile: source.profile)
    }

    func replay(_ source: RBDisplayList.Layer, sourceProfile: RBDisplayList.Contents.Profile? = nil,
                filterClip: RBDisplayList.ClipNode? = nil) {
        let builder = storage.destinationList.builder
        let items = source.items
        let selected = builder.selectedItems(items, sourceProfile: sourceProfile)
        if selected.count == items.count, items.contains(where: { $0 is RBDisplayList.LayerItem }),
           drawPreparedRoot(source) != .rejected { return }
        var context = self
        if let filter = source.singleOperationColorMatrixFilter {
            context.copyOnWrite()
            let style = filter.executionStyle(bounds: context.deviceClipBoundingRect, using: builder)
            style.clip = filterClip
            style.hasClip = filterClip != nil
            context.storage.state.pointee.installPreparedStyle(style)
        }
        context.replay(selected, flags: source.flags, hasFilters: source.firstFilter != nil)
    }

    // Prepare an independent command tree before attempting task admission.
    // Rejection leaves the original commands available to their executor.
    func drawPreparedCommands(_ source: RBDisplayList.Contents, receivingProfile: RBDisplayList.Contents.Profile) -> Bool {
        let root = source.rootLayer
        guard root.firstFilter == nil else { return false }
        let copying = RBDisplayList.Builder()
        copying.setProfile(receivingProfile)
        // This receiving copy consumes Styles. Command preservation
        // belongs to the source list, which remains available on rejection.
        let prepared = RBDisplayList.Layer(flags: root.flags)
        for item in copying.selectedItems(root.items, sourceProfile: source.profile) {
            copying.draw(item.copy(using: copying), in: prepared)
        }
        defer { withExtendedLifetime(copying) {} }
        return drawPreparedRoot(prepared) != .rejected
    }

    // The immediate command adapter uses the same prepared singleton
    // reduction as list replay. Only the receiving copy is consumed.
    func drawSingletonLayer(_ contents: any RBLayerExecutionContents,
                            transform: CGAffineTransform) -> Bool {
        let builder = storage.destinationList.builder
        guard builder.profile.rawValue != 0, recording == nil,
              storage.state.pointee.style == nil, blendMode == .normal,
              RBDisplayList.Style.isFiniteInvertible(transform), let source = contents.rootLayer else { return false }
        let preparesImage = (source.singleItem is RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Image> ||
            source.singleItem is RBDisplayList.GenericItem1<RBCoverage.Path, RBFill.Image>) &&
            (source.singleItem?.style as? RBDisplayList.FilterStyle<RBFilter.GaussianBlur>)?.canPrepareImageLayerFilter == true
        let preparesColor: Bool
        if let paint = source.singleItem as? RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Color>,
           let style = paint.style as? RBDisplayList.FilterStyle<RBFilter.GaussianBlur> {
            preparesColor = style.canPreparePrimitiveLayerFilter || style.canPreparePrimitiveColor(paint)
        } else { preparesColor = false }
        let preparesGroup = source.singleItem is RBDisplayList.LayerItem &&
            (source.singleItem?.style as? RBDisplayList.FilterStyle<RBFilter.GaussianBlur>)?.canPreparePrimitiveLayerFilter == true
        guard preparesImage || preparesColor || preparesGroup ||
            builder.canMergeLayerItem(source, effect: .init(), flags: 0) else { return false }
        let copy: RBDisplayList.Layer = {
            let preservesCommands = builder.preservesExecutionCommands
            builder.preservesExecutionCommands = false
            defer { builder.preservesExecutionCommands = preservesCommands }
            return source.copy(using: builder)
        }()
        // Original recorded paints retain their Style. Select singleton
        // merging only after the receiving copy has prepared that child.
        guard builder.canMergeLayerItem(copy, effect: .init(), flags: 0) else { return false }
        copy.applyTransform(RBDisplayList.CachedTransform(builder: builder, transform: transform))
        let wrapper = RBDisplayList.LayerItem(layer: copy, profile: builder.profile)
        wrapper.alpha = Float16(opacity)
        wrapper.clip = storage.state.pointee.clip
        let prepared = RBDisplayList.Layer(flags: 0x100)
        builder.draw(wrapper, in: prepared)
        guard prepared.firstItem == nil || prepared.singleItem !== wrapper else { return false }

        let receiver = layerReplayReceiver()
        if receiver.drawPreparedRoot(prepared) != .rejected { return true }
        if prepared.linkedItems.contains(where: containsPreparedGaussian) { return false }
        let receiving = RBDisplayList.CachedTransform(builder: builder)
        for item in prepared.items { item.draw(in: receiver, copyingStylesWith: receiving) }
        return true
    }

    // Keep the recorded commands intact until the complete typed copy has
    // passed task admission. An unsupported child returns to command replay.
    func drawPreparedLayer(_ contents: any RBLayerExecutionContents,
                           transform: CGAffineTransform) -> Bool {
        let builder = storage.destinationList.builder
        let state = storage.state.pointee
        guard builder.profile.rawValue != 0, recording == nil,
              state.style == nil || state.style is RBDisplayList.ColorMatrixStyle ||
                state.style is RBDisplayList.ColorFilterStyle<RBColorStyle.ColorMultiply> ||
                state.style is RBDisplayList.FilterStyle<RBFilter.GaussianBlur> ||
                state.style is RBDisplayList.AlphaThresholdStyle ||
                state.style is RBDisplayList.ShadowStyle,
              state.maskTexture == nil || state.clip != nil,
              state.clipScissorRect == nil || state.clip != nil,
              RBDisplayList.Style.isFiniteInvertible(transform), let source = contents.rootLayer else { return false }
        let copying = RBDisplayList.Builder()
        copying.setProfile(builder.profile)
        copying.copiesPreparedLayerContents = contents.profile.rawValue != 0
        let copy = source.copy(using: copying)
        copy.applyTransform(RBDisplayList.CachedTransform(builder: copying, transform: transform))
        let wrapper = RBDisplayList.LayerItem(layer: copy, profile: copying.profile)
        wrapper.recording = .init(state: .init(self), contents: nil, geometryBounds: copy.boundingRect)
        wrapper.recording!.state.transform = .identity
        wrapper.alpha = Float16(opacity)
        wrapper.blendMode = blendMode
        wrapper.clip = storage.state.pointee.clip
        wrapper.style = storage.state.pointee.style
        let root = RBDisplayList.Layer(flags: 0x100)
        builder.draw(wrapper, in: root)
        let receiver = layerReplayReceiver()
        defer { withExtendedLifetime(copying) {} }
        // Prepare child Styles in their source basis before installing
        // the outer LayerItem state and entering pixel receiving.
        // The copy already consumed the logical receiving transform. Keep
        // the complete source's color-range eligibility for pixel preparation.
        let singleColorSource = contents.profile.rawValue != 0 && source.permitsSingleColorFunctionSource
        return receiver.drawPreparedRoot(root, fromSingleColorFunctionSource: singleColorSource,
                                         preparedLayerContents: true) != .rejected
    }

    // Immediate layer drawing and recorded replay share the same prepared
    // Style receiver. Allocate a receiving copy before consuming anything.
    func drawColorFunctionLayer(_ contents: any RBLayerExecutionContents,
                                transform: CGAffineTransform) -> Bool {
        let builder = storage.destinationList.builder
        guard builder.profile.rawValue != 0, recording == nil,
              let style = storage.state.pointee.style,
              let function = style.colorMatrixFunction,
              RBDisplayList.Style.isFiniteInvertible(transform), let source = contents.rootLayer else { return false }
        let copy = source.copy(using: builder)
        copy.applyTransform(RBDisplayList.CachedTransform(builder: builder, transform: transform))
        let wrapper = RBDisplayList.LayerItem(layer: copy, profile: builder.profile)
        wrapper.recording = .init(state: .init(self), contents: nil,
                                  geometryBounds: copy.boundingRect)
        wrapper.recording!.state.transform = .identity
        wrapper.alpha = Float16(opacity)
        wrapper.blendMode = blendMode
        wrapper.clip = storage.state.pointee.clip
        wrapper.style = style
        let prepared = RBDisplayList.Layer(flags: 0x100)
        if builder.canApplyColorFunction(function, style: style, to: wrapper) {
            builder.draw(wrapper, in: prepared)
        } else if !prepareNestedColorLayer(wrapper, in: prepared) {
            return false
        }

        var receiver = layerReplayReceiver()
        receiver.deviceClipBoundingRect = style.executionStyles.last!.clipBoundingRect
        if receiver.drawPreparedRoot(prepared) != .rejected { return true }
        let receiving = RBDisplayList.CachedTransform(builder: builder)
        for item in prepared.items { item.draw(in: receiver, copyingStylesWith: receiving) }
        return true
    }

    // Keep group alpha outside the color passes. Materializing the inner
    // opacity before a change of color space changes the filter's input.
    private func prepareNestedColorLayer(_ wrapper: RBDisplayList.LayerItem,
                                         in root: RBDisplayList.Layer) -> Bool {
        guard wrapper.blendMode == .copy, let style = wrapper.style, style.next != nil,
              let layer = wrapper.layer, layer.firstFilter == nil,
              let nested = layer.singleItem as? RBDisplayList.LayerItem,
              nested.recording != nil, nested.clip == nil, let child = nested.layer,
              child.firstFilter == nil, !child.isEmpty, child.singleItem == nil,
              child.linkedItems.allSatisfy({
                  $0.style == nil && $0.blendMode == .normal && $0.hasPrimitiveColorFilterInput
              }) else { return false }

        // Only the receiving copy is consumed. Leave the recorded layer
        // and its styles intact if any operation requires another receiver.
        let builder = storage.destinationList.builder
        wrapper.style = nil
        for current in style.executionStyles {
            guard current.clip == nil, !current.isPremultipliedColorFilter,
                  RBDisplayList.Style.isFiniteInvertible(current.transform),
                  let function = current.colorMatrixFunction,
                  function.test(.alphaIdentity, flags: .init(options: current.filterOptions)),
                  builder.applyColorMatrixFunction(function, options: current.filterOptions,
                      to: wrapper, transform: current.transform, clip: nil) === wrapper
            else { return false }
        }
        guard layer.firstFilter?.next != nil else { return false }
        let preservesCommands = builder.preservesExecutionCommands
        builder.preservesExecutionCommands = false
        defer { builder.preservesExecutionCommands = preservesCommands }
        guard builder.canMergeLayerItem(layer, effect: wrapper.effect, flags: 1) else { return false }
        builder.draw(wrapper, in: root)
        return root.singleItem === nested
    }

    // The copied layer owns the outer transform, opacity, blend and clips.
    func layerReplayReceiver() -> GraphicsContext {
        var receiver = self
        receiver.copyOnWrite()
        receiver.transform = .identity
        receiver.opacity = 1
        receiver.blendMode = .normal
        receiver.storage.state.pointee.style = nil
        receiver.storage.state.pointee.clip = nil
        receiver.storage.state.pointee.maskTexture = nil
        receiver.storage.state.pointee.maskCoverageRect = nil
        receiver.storage.state.pointee.clipScissorRect = nil
        return receiver
    }

    // An ItemClip records a mask without a second owning Layer. A live
    // color receiver still needs a color root when replaying one command.
    func replay(_ item: RBDisplayList.Item) {
        let mask = recording != nil || drawingBackend.discardsColor
        replay([item], flags: mask ? 2 : 0x100, hasFilters: false)
    }

    private func replay(_ items: [RBDisplayList.Item], flags: UInt32, hasFilters: Bool) {
        let builder = storage.destinationList.builder
        let transform = RBDisplayList.CachedTransform(builder: builder,
            transform: self.transform,
            outerStyle: storage.state.pointee.style,
            outerClipBounds: deviceClipBoundingRect,
            outerClip: storage.state.pointee.clip)
        if recording != nil, !hasFilters, opacity == 1, blendMode == .normal,
           storage.state.pointee.style == nil, RBDisplayList.Style.isFiniteInvertible(self.transform),
           builder.profile.rawValue != 0 || (storage.state.pointee.clip == nil && items.allSatisfy({ item in
               item.recording != nil && item.style == nil && item.blendMode == .normal &&
                   (item is RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Color> ||
                    item is RBDisplayList.GenericItem1<RBCoverage.Glyphs, RBFill.Color> ||
                    item is RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Image> ||
                    item is RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Gradient>)
           })) {
            builder.draw(items, transform: transform, in: storage.state)
            return
        }
        var context = self
        var receiving: RBDisplayList.CachedTransform?
        var sourceBuilder: RBDisplayList.Builder?
        if context.recording == nil, !hasFilters,
           context.storage.state.pointee.style == nil,
           RBDisplayList.Style.isFiniteInvertible(context.transform),
           items.allSatisfy({ item in
               item.style == nil && item.blendMode == .normal &&
                   (item is RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Color> ||
                    item is RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Image>)
           }) {
            // Coverage containment is tested in the receiving coordinates.
            // Copy the records without preparation, apply that basis, then
            // let draw simplify them. Preparing before this step can consume
            // a Clip whose transformed bounds no longer fit the Image.
            sourceBuilder = RBDisplayList.Builder()
            receiving = RBDisplayList.CachedTransform(builder: sourceBuilder!, transform: context.transform)
            context.transform = .identity
        }
        let preparation = RBDisplayList.CachedTransform(builder: builder)
        let prepared = RBDisplayList.Layer(flags: flags & 0xfffc07ff)
        // Select root sources before consuming their Styles. An admitted
        // group's children are copied by Layer.copy without this root gate.
        // Other Style families still perform selection in their executor.
        for item in items {
            if context.recording == nil, !context.drawingBackend.copiesLayerContents,
               context.storage.state.pointee.style == nil,
               builder.canPrepare(item.style, blendMode: item.blendMode),
               RBDisplayList.Style.isFiniteInvertible(context.transform) {
                let bounds = item.styledBounds(item.style, flags: [])
                if bounds.isEmpty || !bounds.cgRect.applying(receiving?.clipTransform ?? context.transform)
                    .intersects(context.deviceClipBoundingRect) { continue }
            }
            var copy = item.copy(using: sourceBuilder ?? builder)
            if let receiving {
                copy.applyTransform(receiving, applyingOuterState: false)
                copy = copy.copy(using: builder)
                copy.applyTransform(preparation, applyingOuterState: false)
            }
            builder.draw(copy, in: prepared)
        }
        // Independent items also permit replay into the same source list.
        if context.drawPreparedRoot(prepared) != .rejected { return }
        func containsCustomEffect(_ item: RBDisplayList.Item) -> Bool {
            guard let group = item as? RBDisplayList.LayerItem else { return false }
            return group.effect.layerEffect is RBDisplayList.GenericEffect<RBCustomEffect> ||
                group.layer?.linkedItems.contains(where: containsCustomEffect) == true
        }
        if prepared.linkedItems.contains(where: { containsCustomEffect($0) || containsPreparedGaussian($0) }) {
            // An unadmitted prepared tree has consumed its Styles. Replay
            // the original commands, whose Style owners are still intact.
            for item in items { item.draw(in: context, copyingStylesWith: transform) }
            return
        }
        let replay = receiving == nil ? transform : RBDisplayList.CachedTransform(builder: builder,
            transform: .identity,
            outerClipBounds: context.deviceClipBoundingRect,
            outerClip: context.storage.state.pointee.clip)
        for item in prepared.items { item.draw(in: context, copyingStylesWith: replay) }
        withExtendedLifetime(sourceBuilder) {}
    }

    private func containsPreparedGaussian(_ item: RBDisplayList.Item) -> Bool {
        guard let child = (item as? RBDisplayList.LayerItem)?.layer else { return false }
        return child.firstFilter is RBDisplayList.GenericFilter<RBFilter.GaussianBlur> ||
            child.linkedItems.contains(where: containsPreparedGaussian)
    }
}
