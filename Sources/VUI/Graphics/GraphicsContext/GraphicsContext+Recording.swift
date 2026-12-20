//
//  File: GraphicsContext+Recording.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation

extension GraphicsContext {
    struct DrawingClip {
        enum Contents {
            case path(Path, FillStyle, ClipOptions)
            case layer(any RBLayerExecutionContents, Double, ClipOptions)
            case item(RBDisplayList.ItemClip)
            case glyphs(RBDisplayList.GenericClip<RBCoverage.Glyphs>)
        }

        let transform: CGAffineTransform
        let contents: Contents
        var alpha: Float = 1
        var effect = RBDisplayList.Layer.Effect()

        // Sampled mask input queries the retained child without requiring
        // another owning Layer around an ItemClip.
        var sampledInputMinimumScale: Float? {
            switch contents {
            case .path:
                return nil
            case let .layer(contents, _, _):
                return contents.blurInputMinimumScale
            case let .item(clip):
                guard let item = clip.item else { preconditionFailure("ItemClip has retired") }
                return item.blurInputMinimumScale
            case let .glyphs(clip):
                return clip.minScale()
            }
        }

        func apply(to context: inout GraphicsContext, receivingBounds: CGRect? = nil,
                   hasNonrectangularPaintClip: Bool = false) -> Bool {
            switch contents {
            case let .path(path, style, options):
                context.storage.shared.shape.setPath(path, style: style, shapeDistance: context.storage.shapeDistance)
                return context.clip(to: path, style: style, options: options, primitiveBounds: nil,
                                    opacity: alpha, source: context.storage.shared.shape.data)
            case let .item(clip):
                guard let item = clip.item else { preconditionFailure("ItemClip has retired") }
                let size = CGSize(width: context.viewport.width / context.contentScaleFactor,
                                  height: context.viewport.height / context.contentScaleFactor)
                var layer = context.recordingContext(size: size)
                layer.transform = context.transform
                layer.deviceClipBoundingRect = context.deviceClipBoundingRect
                layer.replay(item)
                return context.clip(toLayer: layer.recording!.moveContents(), opacity: 1,
                                    options: clip.mode == 1 ? .inverse : [], receivingBounds: receivingBounds,
                                    hasNonrectangularPaintClip: hasNonrectangularPaintClip)
            case let .layer(contents, opacity, options):
                let size = CGSize(width: context.viewport.width / context.contentScaleFactor,
                                  height: context.viewport.height / context.contentScaleFactor)
                var layer = context.recordingContext(size: size)
                layer.transform = context.transform
                layer.deviceClipBoundingRect = context.deviceClipBoundingRect
                contents.draw(in: layer)
                var effect = effect.copy(using: context.storage.destinationList.builder)
                effect.applyTransform(RBDisplayList.CachedTransform(
                    builder: context.storage.destinationList.builder, transform: context.transform))
                return context.clip(toLayer: layer.recording!.moveContents(), opacity: opacity,
                                    options: options, receivingBounds: receivingBounds, effect: effect,
                                    hasNonrectangularPaintClip: hasNonrectangularPaintClip)
            case let .glyphs(clip):
                let result = context.applyGlyphClip(clip, layerBounds: clip.bounds.cgRect)
                if result != .unsupported { return result.succeeded }
                guard let mask = clip.recordedGlyphMask else {
                    preconditionFailure("A Glyph Clip requires its active batch executor.")
                }
                return mask.apply(to: &context, mode: clip.mode, receivingBounds: receivingBounds)
            }
        }
    }

    struct DrawingState {
        var transform: CGAffineTransform
        var opacity: Double
        var blendMode: BlendMode
        var environment: EnvironmentValues
        var style: RBDisplayList.Style?
        var filters: [(Filter, FilterOptions)] { style?.executionFilters ?? [] }
        var clip: RBDisplayList.ClipNode?
        var clips: [DrawingClip] { clip?.commands ?? [] }
        var clipValues: [RBDisplayList.Clip] { clip?.values ?? [] }
        var deviceClipBoundingRect: CGRect
        var clipBoundingRect: CGRect { deviceClipBoundingRect.applying(transform.inverted()) }

        init(_ context: GraphicsContext) {
            transform = context.transform
            opacity = context.opacity
            blendMode = context.blendMode
            environment = context.environment.untrackedCopy()
            style = context.storage.state.pointee.style
            clip = context.storage.state.pointee.clip
            deviceClipBoundingRect = context.deviceClipBoundingRect
        }

        func apply(to context: inout GraphicsContext) {
            let baseTransform = context.transform
            if context.recording != nil, style == nil {
                // Re-recording must preserve an inherited box even when no
                // path command represents that boundary.
                context.deviceClipBoundingRect = context.deviceClipBoundingRect
                    .intersectionBounds(deviceClipBoundingRect.applying(baseTransform))
            }
            if let style {
                var inputBounds = context.deviceClipBoundingRect
                for style in style.executionStyles.reversed() {
                    let basis = style.transform.concatenating(baseTransform)
                    if RBDisplayList.Style.isFiniteInvertible(basis) {
                        let local = inputBounds.applying(basis.inverted())
                        let expanded = GraphicsContext.filterInputBounds(local, style: style)
                        if expanded != local { inputBounds = expanded.applying(basis) }
                    }
                }
                context.deviceClipBoundingRect = inputBounds
            }
            if style != nil, context.hasRecordedClips {
                context.copyOnWrite()
                context.storage.state.pointee.clip = nil
                context.storage.state.pointee.maskTexture = nil
                context.storage.state.pointee.maskCoverageRect = nil
                context.storage.state.pointee.clipScissorRect = nil
            }
            for clip in clips {
                context.transform = clip.transform.concatenating(baseTransform)
                guard clip.apply(to: &context) else { break }
            }
            context.transform = transform.concatenating(baseTransform)
            context.opacity *= opacity
            if blendMode != .normal { context.blendMode = blendMode }
            context.environment = environment
        }

        func bounds(_ geometry: CGRect) -> CGRect {
            guard opacity > 0, !geometry.isNull, !geometry.isEmpty else { return .null }
            guard let style, RBDisplayList.Style.isFiniteInvertible(transform) else {
                return geometry.applying(transform).intersectionBounds(deviceClipBoundingRect)
            }
            let clip = deviceClipBoundingRect
            return GraphicsContext.filteredContentBounds(geometry.applying(transform).intersectionBounds(clip),
                styles: style.executionStyles, limit: clip)
        }
    }

    init(recording list: RBDisplayList, environment: EnvironmentValues, inputs: DrawingInputs,
         sharingResourcesFrom source: Storage? = nil) {
        precondition(inputs.contentScaleFactor.isFinite && inputs.contentScaleFactor > 0,
                     "Recording requires a positive finite content scale.")
        self.init(displayList: list, inputs: inputs, backend: nil, environment: environment,
                  sharingResourcesFrom: source)
        storage.state.pointee.isRecording = true
    }

    func recordingContext(size: CGSize, environment: EnvironmentValues? = nil,
                          sharingResourcesFrom source: Storage? = nil) -> GraphicsContext {
        var context = GraphicsContext(
            recording: RBDisplayList(
                viewport: viewport,
                colorSpace: RBDrawingStateGetDefaultColorSpace(storage.state)
            ),
            environment: environment ?? self.environment,
            inputs: storage.inputs,
            sharingResourcesFrom: source
        )
        context.symbols = symbols
        context.contentOffset = contentOffset
        context.clipBoundingRect = CGRect(origin: .zero, size: size)
        return context
    }

    @discardableResult
    func record(bounds: CGRect, _ contents: RBDisplayList.Item.Contents, source: RBShape? = nil) -> Bool {
        guard let recording else { return false }
        var command = RBDisplayList.Item.Recording(state: DrawingState(self), contents: contents,
                                                   geometryBounds: bounds)
        if let shading = command.shading {
            let resolved = resolvedDrawingShading(shading, bounds: command.shadingBounds)
            command.replaceShading(resolved)
            if case let .color(color)? = resolved.properties.first {
                command.color = RecordedColor(color.resolveHDR(in: environment))
            } else if case let .resolved(.fillColor(paint)) = resolved.storage {
                command.color = paint.value
            }
        }
        command.usesCommandColorFunctionInput = recording.builder.profile.rawValue == 0 ||
            recording.builder.preservesExecutionCommands
        if recording.builder.profile.rawValue != 0,
           !recording.builder.preservesExecutionCommands,
           command.state.blendMode.mayDiscardAlpha,
           Float(command.state.opacity) == 0 || command.color?.components.w == 0 {
            switch command.contents {
            case .fill, .stroke: return true
            default: break
            }
        }
        // The execution adapter retains commands for its receiving copy.
        // The ordinary source list selects which commands to record.
        let culling = recording.builder.preservesExecutionCommands ? nil :
            recording.builder.cullingBounds(storage.state)
        guard let item = RBDisplayList.Item.make(recording: command, using: recording.builder.heap,
            cullingBounds: culling, source: source) else { return true }
        recording.builder.append(item, state: storage.state)
        return true
    }

    func recordingLayerContext(flags: UInt32 = 0) -> GraphicsContext {
        let state = storage.destinationList.builder.beginLayer(storage.state, flags: flags)
        let shared: Storage.Shared
        if storage.shared.colorSpace == state.pointee.defaultColorSpace {
            shared = storage.shared
        } else {
            shared = Storage.Shared(list: storage.destinationList, environment: storage.shared._environment)
        }
        let child = Storage(shared: shared, state: state, inputs: storage.inputs,
                            backend: nil, stateSource: .layer)
        child.environmentOverride = storage.environmentOverride
        return GraphicsContext(storage: child)
    }

    func finishRecordingLayer() -> RBLayerExecutionView {
        let builder = storage.destinationList.builder
        let layer = builder.endLayer(storage.state)
        // Closing the frame is scoped to the callback. Its Storage can still
        // have aliases, so the slot returns to the Builder when Storage retires.
        return RBLayerExecutionView(layer: layer, profile: builder.profile)
    }
}

extension RBDisplayList.Item {
    var hasCompositableContent: Bool {
        if recording == nil, let item = self as?
            RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Color> {
            guard item.alpha > 0 else { return false }
            let styles = item.style?.executionStyles ?? []
            if item.fill.value.components.w == 0, !styles.contains(where: {
                switch $0.executionFilter.style {
                case let .colorMatrix(matrix): matrix.a5 > 0
                case let .shadow(_, _, _, _, options): options.contains(.invertsAlpha)
                default: false
                }
            }) { return false }
            return item.blendMode != .clear || styles.contains {
                guard case let .shadow(_, _, _, mode, options) = $0.executionFilter.style else { return false }
                return mode != .clear && !options.intersection([.shadowOnly, .disablesGroup]).isEmpty
            }
        }
        guard state.opacity > 0 else { return false }
        if case let .layer(contents, _) = self.contents,
           !contents.hasCompositableContent { return false }
        if color?.components.w == 0 {
            let generatesAlpha = (state.style?.executionStyles ?? []).contains {
                switch $0.executionFilter.style {
                case let .colorMatrix(matrix): matrix.a5 > 0
                case let .shadow(_, _, _, _, options): options.contains(.invertsAlpha)
                default: false
                }
            }
            if !generatesAlpha { return false }
        }
        return state.blendMode != .clear || (state.style?.executionStyles ?? []).contains {
            guard case let .shadow(_, _, _, mode, options) = $0.executionFilter.style else { return false }
            return mode != .clear && !options.intersection([.shadowOnly, .disablesGroup]).isEmpty
        }
    }

    func prepareRecordedColor(in context: GraphicsContext) -> Bool {
        guard context.recording == nil else { return true }
        if let recording, recording.preservesColorFunctionRange {
            let prepared: Bool
            if case .resolved(.fillGradient)? = recording.shading?.storage {
                prepared = context.prepareGradientColorFunctionTarget(colorInfo)
            } else {
                prepared = context.preserveColorFunctionRange(recording.color)
            }
            guard prepared else { return false }
            if let color = recording.color {
                context.drawingBackend.colorInfo.include(color.components, linear: color.colorSpace == .linearSRGB)
            }
            if !context.drawingBackend.discardsColor, let info = colorInfo {
                context.drawingBackend.colorInfo.include(info)
            }
        }
        if let item = self as? RBDisplayList.LayerItem, let layer = item.layer {
            for child in layer.linkedItems {
                if !child.prepareRecordedColor(in: context) { return false }
            }
        }
        return true
    }

    func draw(in context: GraphicsContext, copyingStylesWith transform: RBDisplayList.CachedTransform) {
        if recording == nil, let item = self as?
            RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Color> {
            context.drawPreparedPrimitive(item, copyingStylesWith: transform)
            return
        }
        guard prepareRecordedColor(in: context) else { return }
        var context = context
        let receivingTransform = context.transform
        // Environment overrides write directly to storage, so detach before
        // installing captured state even when transform and opacity match.
        context.copyOnWrite()
        if context.recording == nil, let item = self as? RBDisplayList.LayerItem,
           item.style == nil, item.effect.isEmpty, let layer = item.layer,
           layer.scale == 0 || layer.scale == 1,
           let blur = layer.firstFilter as? RBDisplayList.GenericFilter<RBFilter.GaussianBlur>,
           blur.next == nil {
            // The retained blur has already consumed its Style. Restore the
            // wrapper clip on the output, then replay only the unfiltered
            // children. Reusing the filtered Layer would append its variance
            // again if the intermediate target accepts prepared commands.
            let builder = context.storage.destinationList.builder
            var state = self.state
            let bounds = state.clip.map {
                state.deviceClipBoundingRect.intersectionBounds($0.bounds.cgRect)
            } ?? state.deviceClipBoundingRect
            let style = blur.executionStyle(bounds: bounds, using: builder)
            builder.heap.ownObject(style)
            style.clip = state.clip
            style.hasClip = state.clip != nil
            state.clip = nil
            state.style = style
            state.apply(to: &context)
            context.storage.state.pointee.style = transform.transformStyle(style)
            let input = RBLayerExecutionView(taking: layer.linkedItems.map { $0.copy(using: builder) },
                                             profile: .init(rawValue: 0))
            context.drawRecordedLayer(input, transform: context.transform)
            return
        }
        if context.recording == nil, context.storage.state.pointee.style == nil,
           context.storage.state.pointee.clip == nil, context.storage.state.pointee.maskTexture == nil,
           context.storage.state.pointee.clipScissorRect == nil,
           let item = self as? RBDisplayList.LayerItem, item.style == nil,
           item.effect.isEmpty, item.blendMode == .normal,
           let captured = item.clip, let layer = item.layer,
           let filter = layer.singleOperationColorMatrixFilter,
           let child = layer.singleItem, child.hasSampledColorFilterInput, child.clip == nil,
           filter.filter.function.test(.alphaIdentity, flags: filter.filter.colorFlags) {
            // The wrapper owns the filter's output coverage. Install it
            // on the executing Style after separating it from the source.
            var state = self.state
            state.clip = nil
            state.apply(to: &context)
            context.replay(layer, filterClip: transform.transformClip(captured, includeOuter: false))
            return
        }
        state.apply(to: &context)
        if context.recording == nil, state.style == nil {
            context.storage.state.pointee.clip = transform.transformClip(state.clip)
        }
        context.storage.state.pointee.style = transform.transformStyle(state.style)
        if let item = self as? RBDisplayList.LayerItem,
           item.effect.projection != nil || item.layer?.firstFilter != nil {
            if let recording = context.recording {
                let copy = item.copy(using: recording.builder) as! RBDisplayList.LayerItem
                copy.applyTransform(transform, applyingOuterState: false)
                var state = GraphicsContext.DrawingState(context)
                // The retained children and Effect now own the receiving
                // coordinates; replay must not apply that basis twice.
                state.transform = .identity
                copy.state = state
                recording.builder.append(copy, state: context.storage.state)
                return
            } else if item.effect.projection != nil {
                var effect = item.effect
                effect.applyTransform(RBDisplayList.CachedTransform(
                    builder: context.storage.destinationList.builder, transform: receivingTransform))
                let contents = RBLayerExecutionView(layer: item.layer, profile: .init(rawValue: 0))
                context.drawRecordedLayer(contents, transform: context.transform, effect: effect)
                return
            }
        }
        switch contents {
        case let .shading(shading, bounds):
            context.draw(shading: shading, bounds: bounds)
        case let .fill(path, shading, style):
            context.fill(path, with: shading, style: style)
        case let .stroke(path, shading, style, antialiased, primitiveAntialiased):
            context.stroke(path, with: shading, style: style, isAntialiased: antialiased,
                           primitiveIsAntialiased: primitiveAntialiased)
        case let .image(image, rect, style):
            context.draw(image, in: rect, style: style)
        case let .text(value, shading):
            var drawing = value
            if let item = self as? RBDisplayList.GenericItem1<RBCoverage.Glyphs, RBFill.Color>,
               let font = item.coverage.font, let basis = drawing.glyphBasis {
                if context.recording != nil {
                    drawing.glyphSource = RBGlyphSource(font: font,
                        glyphs: Array(item.coverage.glyphs), positions: Array(item.coverage.positions), transform: basis,
                        dilationVector: item.coverage.dilationVector,
                        shouldDrawBitmapRuns: item.coverage.flags & 1 != 0)
                } else if context.drawGlyphRoot(drawing, shading: shading, retained: item) {
                    return
                }
            }
            context.draw(drawing, shading: shading)
        case let .layer(contents, frame):
            // Retained filters belong to the layer. The command executor
            // supplies their raster boundary until its task path is admitted.
            if let item = self as? RBDisplayList.LayerItem, let layer = item.layer {
                // A single operation consumes its Layer's filter in replay.
                // This also supports a Clip that directly owns that Layer.
                if layer.singleOperationColorMatrixFilter != nil {
                    contents.draw(in: context)
                    return
                }
                var filter = layer.firstFilter
                var first: RBDisplayList.Style?
                var last: RBDisplayList.Style?
                while let current = filter {
                    let style = current.executionStyle(bounds: context.deviceClipBoundingRect,
                        using: context.storage.destinationList.builder)
                    if let last { last.next = style }
                    else { first = style }
                    last = style
                    filter = current.next
                }
                if let first {
                    last!.next = context.storage.state.pointee.style
                    var owned: RBDisplayList.Style? = first
                    while let style = owned, style !== last!.next {
                        context.storage.destinationList.builder.heap.ownObject(style)
                        owned = style.next
                    }
                    context.storage.state.pointee.style = first
                }
            }
            if let frame {
                context.drawLayer(in: frame) { layer, _ in contents.draw(in: layer) }
            } else if context.recording == nil {
                // Retain the recorded group's clipped bounds. Re-recording
                // its children into an expanded input changes selection.
                context.drawRecordedLayer(contents, transform: context.transform)
            } else {
                context.drawLayer { contents.draw(in: $0) }
            }
        case let .projectiveLayer(contents, transform, bounds):
            context.drawProjectiveLayer(transform: transform, contentBounds: bounds) {
                contents.draw(in: $0)
            }
        case let .shaderLayer(contents, shader, frame):
            // Re-record the layer as a typed group when the receiver is another list.
            if context.record(bounds: frame, .shaderLayer(contents, shader, frame)) { return }
            context.drawCustomShaderLayer(shader, frame: frame) { layer in
                contents.draw(in: layer)
            }
        }
    }
}
