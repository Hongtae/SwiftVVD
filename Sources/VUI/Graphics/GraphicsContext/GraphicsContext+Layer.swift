//
//  File: GraphicsContext+Layer.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

extension GraphicsContext {
    func makeLayerContext(copiesLayerContents: Bool = true,
                          pixelExtent: CGRect? = nil,
                          pixelScale: CGFloat = 1,
                          discardsColor: Bool = false,
                          colorFormat: PixelFormat? = nil,
                          environment: EnvironmentValues? = nil,
                          sharingResourcesFrom source: Storage? = nil) -> Self? {
        let extent = pixelExtent ?? viewport
        var worldToPixels = viewTransform.concatenating(RBAffineTransform.clipToPixels(in: viewport))
        if pixelScale != 1 {
            worldToPixels = worldToPixels.concatenating(
                CGAffineTransform(scaleX: pixelScale, y: pixelScale))
        }
        let scale = contentScaleFactor * pixelScale
        guard let backend = drawingBackend.makeChild(
            resolution: pixelExtent == nil ? resolution : extent.size,
            colorFormat: discardsColor ? .rgba16Float : colorFormat ?? self.colorFormat
        ), var context = GraphicsContext(
            sceneResources: self.sceneResources,
            environment: environment ?? self.environment,
            viewport: pixelExtent == nil ? viewport : CGRect(origin: .zero, size: extent.size),
            contentOffset: pixelExtent == nil ? contentOffset : CGPoint(
                x: (worldToPixels.tx - extent.minX) / scale,
                y: (worldToPixels.ty - extent.minY) / scale),
            contentScaleFactor: scale,
            backend: backend,
            sharingResourcesFrom: source) else {
            contentBoundsState.hasFailedPaint = true
            return nil
        }
        if pixelExtent != nil {
            context.viewTransform = worldToPixels
                .concatenating(CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
                .concatenating(CGAffineTransform(a: 2 / extent.width, b: 0,
                                                c: 0, d: -2 / extent.height,
                                                tx: -1, ty: 1))
        }
        // Each consumer selects its raster coordinate space before drawing.
        // Texture-based effects can keep this identity basis; public layers
        // explicitly inherit the caller's transform.
        context.deviceClipBoundingRect = deviceClipBoundingRect
        context.drawingBackend.copiesLayerContents = copiesLayerContents
        context.drawingBackend.discardsColor = discardsColor
        context.symbols = self.symbols
        // The child has its own pass owner but shares the submission frame.
        // Finish the parent's queued draws before the child starts encoding.
        finish()
        guard context.clear(with: .clear) else {
            contentBoundsState.hasFailedPaint = true
            return nil
        }
        return context
    }

    func makeLayerContext(_ size: CGSize) -> Self? {
        let width = size.width * self.contentScaleFactor
        let height = size.height * self.contentScaleFactor

        guard width > 0 && height > 0 else { return nil }

        guard let backend = drawingBackend.makeChild(
            resolution: CGSize(width: width, height: height), colorFormat: colorFormat
        ), var context = GraphicsContext(
            sceneResources: self.sceneResources,
            environment: self.environment,
            viewport: CGRect(x: 0, y: 0, width: width, height: height),
            contentOffset: .zero,
            contentScaleFactor: self.contentScaleFactor,
            backend: backend) else {
            contentBoundsState.hasFailedPaint = true
            return nil
        }
        context.symbols = self.symbols
        finish()
        guard context.clear(with: .clear) else {
            contentBoundsState.hasFailedPaint = true
            return nil
        }
        return context
    }

    func drawLayer(in frame: CGRect, content: (inout GraphicsContext, CGSize) throws -> Void) rethrows {
        if recording != nil {
            var layer = recordingContext(size: frame.size)
            try content(&layer, frame.size)
            let contents = layer.recording!.moveContents()
            record(bounds: frame, .layer(contents, frame: frame))
            return
        }
        try rasterizeLayer(in: frame) { receiver, size in
            // The callback owns one recording destination. Prepare its complete
            // root only after every consumer has contributed its clip domain.
            var layer = receiver.recordingContext(size: size)
            try content(&layer, size)
            let contents = layer.recording!.moveContents()
            contents.draw(in: receiver)
        }
    }

    // Do not submit a layer's initialization clear as the result of a
    // rejected paint. A completed sibling or a valid transparent command
    // still supplies the layer. Read bounds only after pending draws finish.
    func layerOutput(_ layer: GraphicsContext) -> Texture? {
        let texture = layer.backdrop
        let state = layer.contentBoundsState
        let backend = layer.drawingBackend
        if (state.hasFailedPaint || backend.hasDroppedCommands) &&
            !state.hasFilterInput && !backend.hasQueuedFilterInput {
            contentBoundsState.hasFailedPaint = true
            return nil
        }
        return texture
    }

    // Execution-only input for the sized compositor. Drawing callbacks enter
    // through drawLayer, which records them before replay into this receiver.
    func rasterizeLayer(in frame: CGRect, content: (inout GraphicsContext, CGSize) throws -> Void) rethrows {
        precondition(recording == nil)
        // Recording must retain the layer for its eventual destination. Only
        // unfiltered execution can be culled from the source geometry alone.
        if !hasFilters {
            // Use the texture composite's clip-space mapping, including the
            // caller transform, content offset and logical-to-pixel scale.
            let bounds = frame.applying(transform.concatenating(viewTransform))
            if bounds.maxX < -1 || bounds.minX > 1 ||
                bounds.maxY < -1 || bounds.minY > 1 {
                return
            }
        }

        if var context = self.makeLayerContext(frame.size) {
            let size = context.resolution / context.contentScaleFactor
            try content(&context, size)
            guard let texture = layerOutput(context) else { return }
            if texture.pixelFormat == .rgba16Float && !preserveExtendedColor() { return }

            if drawingBackend.copyTexture(texture, to: renderTargets.source,
                viewport: viewport, frame: frame,
                transform: CGAffineTransform.identity.concatenating(transform).concatenating(viewTransform),
                textureFrame: context.viewport, scissor: sourceScissorRect) {
                guard self.drawSource(extendedColor: texture.pixelFormat == .rgba16Float, sourceBounds: frame.applying(transform)) else { return }
                self.recordContentBounds(frame)
            }
        } else {
            Log.error("GraphicsContext error: failed to create new context.")
        }
    }

    public func drawLayer(content: (inout GraphicsContext) throws -> Void) rethrows {
        try drawLayer(flags: 0, content: content)
    }

    func drawLayer(flags: UInt32, content: (inout GraphicsContext) throws -> Void) rethrows {
        let source = recordingLayerContext(flags: flags)
        var layer = source
        defer {
            // Release the callback's resulting value before closing the
            // original borrowed child, including on replacement or an error.
            layer = source
            let contents = source.finishRecordingLayer()
            if recording == nil {
                drawRecordedLayer(contents)
            } else {
                // Child commands already retain the caller's transform.
                var composite = self
                composite.transform = .identity
                composite.record(bounds: contents.boundingRect, .layer(contents, frame: nil))
            }
        }
        try content(&layer)
    }

    func drawRecordedLayer(_ contents: any RBLayerExecutionContents,
                           transform contentsTransform: CGAffineTransform = .identity,
                           effect: RBDisplayList.Layer.Effect = .init(),
                           isMaskPlane: Bool = false) {
        let bounds = contents.boundingRect.applying(contentsTransform)
        if !drawingBackend.copiesLayerContents, blendMode.mayDiscardAlpha,
           storage.state.pointee.style != nil,
           isSourceBoundsOutsideDestination(bounds.applying(transform.inverted())) {
            return
        }
        // A lone backdrop reads the receiving destination through its clip.
        // An isolated destructive group still composites its transparent exterior.
        if effect.isEmpty, blendMode.mayDiscardAlpha,
           let layer = contents.rootLayer, layer.firstFilter == nil, layer.scale == 0,
           layer.flags & 0x144f == 0, let item = layer.singleItem,
           item.style == nil, item.blendMode == .normal,
           case let .shading(shading, bounds)? = item.recording?.contents,
           case .backdrop = shading.properties.first {
            var receiver = self
            receiver.copyOnWrite()
            receiver.transform = contentsTransform
            item.state.apply(to: &receiver)
            receiver.draw(shading: shading, bounds: bounds)
            return
        }
        // The blur input has already been sized from the receiving clip.
        // Preparing another filtered layer here would expand its ROI again.
        let hasBlurInput = drawingBackend.hasExtendedFilterInput &&
            storage.state.pointee.style is RBDisplayList.FilterStyle<RBFilter.GaussianBlur>
        if effect.isEmpty, !hasBlurInput,
           drawPreparedLayer(contents, transform: contentsTransform) {
            return
        }
        if effect.isEmpty,
           drawSingletonLayer(contents, transform: contentsTransform) { return }
        if effect.isEmpty,
           drawColorFunctionLayer(contents, transform: contentsTransform) { return }
        if effect.isEmpty, !hasBlurInput, drawWithPreparedStyle(content: { receiver in
            var receiver = receiver
            let source: any RBLayerExecutionContents
            if let layer = contents.rootLayer {
                let builder = receiver.storage.destinationList.builder
                // The temporary recording owns its LayerItem. A rejected
                // preparation must leave the original group available.
                let copied = layer.copy(using: builder)
                if contentsTransform != .identity {
                    copied.applyTransform(RBDisplayList.CachedTransform(builder: builder,
                                                                        transform: contentsTransform))
                }
                source = RBLayerExecutionView(layer: copied, profile: builder.profile)
            } else {
                source = contents
            }
            // Child coordinates carry the receiving basis. Keep the retained
            // group's clipped bounds instead of re-recording its children.
            receiver.transform = .identity
            receiver.record(bounds: source.boundingRect, .layer(source, frame: nil))
        }) { return }
        if !drawingBackend.copiesLayerContents, blendMode.mayDiscardAlpha,
           storage.state.pointee.style == nil, bounds.isNull || bounds.isEmpty { return }
        // Move compatible functions into child paints without flattening
        // its group. Keep group opacity, clipping and destination blending at
        // the existing raster/composite boundary.
        func lowerColorFunctions() -> Bool {
            guard let first = storage.state.pointee.style,
                  !contents.isEmpty,
                  RBDisplayList.Style.isFiniteInvertible(contentsTransform) else { return false }
            let styles = first.executionStyles.filter { !$0.isIdentityColorFilter }
            // Destructive groups lower only a single retained color filter.
            // Alpha offsets and other effects require their texture inputs.
            guard !styles.isEmpty,
                  (blendMode.mayDiscardAlpha || styles.count == 1),
                  styles.allSatisfy({ style in
                      guard let function = style.colorMatrixFunction else { return false }
                      let matrix = function.colorMatrix(options: style.filterOptions)
                      return RBDisplayList.Style.isFiniteInvertible(style.transform) &&
                          Float16(matrix.a5) == 0 &&
                          (contents.singleItem != nil ||
                              (Float16(matrix.a4) == 1 &&
                                  [matrix.a1, matrix.a2, matrix.a3].allSatisfy { Float16($0) == 0 }))
                  }) else { return false }
            var items = contents.items
            for item in items {
                guard item.recording != nil, item.style == nil, item.blendMode == .normal,
                      Float16(item.state.opacity) == 1,
                      RBDisplayList.Style.isFiniteInvertible(item.state.transform),
                      case let .fill(path, shading, _) = item.contents,
                      case .color? = shading.singleProperty,
                      let color = item.color,
                      FilledPrimitive(path: path, color: color.resolved)?.aspect == 1 else { return false }
            }
            if blendMode.mayDiscardAlpha, styles.allSatisfy({ style in
                let matrix = style.colorMatrixFunction!.colorMatrix(options: style.filterOptions)
                return [matrix.a1, matrix.a2, matrix.a3].allSatisfy { Float16($0) == 0 }
            }) {
                items.removeAll { $0.color!.components.w == 0 }
            }
            if items.isEmpty { return true }
            // Lowering changes the child paints, not the wrapper's mask.
            var clips = recordedClipValues
            var clipBounds = deviceClipBoundingRect
            for style in styles {
                clips += style.clipValues
                clipBounds = clipBounds.intersectionBounds(style.clipBoundingRect)
            }
            for index in items.indices {
                // Lower into an independent command so replay preserves the
                // retained group's original paint and prepared item payload.
                let item = items[index].copy(using: storage.destinationList.builder)
                var paint = RBFill.Color(value: item.color!)
                for style in styles {
                    paint.appendColorFunction(style.colorMatrixFunction!, options: style.filterOptions,
                                              isPremultiplied: style.isPremultipliedColorFilter)
                }
                guard preserveColorFunctionRange(paint.value) else { return true }
                drawingBackend.colorInfo.include(paint.value.components,
                                                 linear: paint.value.colorSpace == .linearSRGB)
                item.color = paint.value
                item.replaceShading(Shading(storage: .resolved(.fillColor(paint))))
                items[index] = item
            }
            var output = self
            output.copyOnWrite()
            output.storage.state.pointee.style = nil
            output.deviceClipBoundingRect = clipBounds
            guard let output = output.resolvingClips(clips) else { return true }
            let lowered = RBLayerExecutionView(taking: items, boundingRect: contents.boundingRect,
                                               profile: .init(rawValue: 0))
            // This group already passed selection. Re-entering the selection
            // gate after consuming its styles would prune retained children.
            output.rasterizeLayer(hasContents: lowered.hasLayerContents) { layer in
                layer.transform = contentsTransform
                lowered.draw(in: layer)
            }
            return true
        }
        if effect.isEmpty, lowerColorFunctions() { return }
        if storage.state.pointee.style != nil,
           !drawingBackend.hasExtendedFilterInput,
           drawWithExtendedFilterInput(
            bounds: bounds.applying(transform.inverted()),
            minimumScale: contents.blurInputMinimumScale,
            // The group already tried preparation with its recording bridge.
            // This closure is the raster executor and requires a backend.
            preparesStyle: false,
            content: { $0.drawRecordedLayer(contents, transform: contentsTransform, effect: effect, isMaskPlane: isMaskPlane) }) { return }
        // Keep the unmasked input extent separate from the final group domain.
        // A cropped source still composites transparent pixels over the entire
        // receiving viewport for destructive blend modes.
        func primitiveBounds(_ contents: any RBLayerExecutionContents,
                             transform: CGAffineTransform) -> CGRect? {
            guard let item = contents.singleItem, item.recording != nil, item.blendMode == .normal,
                  RBDisplayList.Style.isFiniteInvertible(item.state.transform),
                  item.state.style?.executionStyles.allSatisfy({
                      $0.isIdentityColorFilter && RBDisplayList.Style.isFiniteInvertible($0.transform)
                  }) ?? true else { return nil }
            let matrix = item.state.transform.concatenating(transform)
            switch item.contents {
            case let .stroke(path, shading, style, isAntialiased, _):
                guard !isAntialiased,
                      FilledPrimitive.supportsRectangularStroke(path, style: style),
                      case .color? = shading.singleProperty else { return nil }
                return item.geometryBounds.applying(matrix)
            case let .layer(children, frame: nil):
                return primitiveBounds(children, transform: matrix)
            default:
                return nil
            }
        }
        let pixelExtent: CGRect?
        if let first = storage.state.pointee.style,
           first is RBDisplayList.FilterStyle<RBFilter.Custom> || first is RBDisplayList.CustomEffectStyle {
            // The padded input pass establishes both sampling clamps and the
            // pixel-pair basis used by hard curved coverage derivatives.
            let pixels = viewTransform.concatenating(RBAffineTransform.clipToPixels(in: viewport))
            let domain = bounds.intersectionBounds(deviceClipBoundingRect)
            let extent = domain.applying(pixels).integral.insetBy(dx: -1, dy: -1)
            if !domain.isNull, !domain.isEmpty,
               [extent.minX, extent.minY, extent.width, extent.height].allSatisfy(\.isFinite),
               extent.width > 0, extent.height > 0,
               extent.width < CGFloat(Int32.max), extent.height < CGFloat(Int32.max) {
                pixelExtent = extent
            } else {
                pixelExtent = nil
            }
        } else if blendMode == .copy,
           let sourceBounds = primitiveBounds(contents, transform: contentsTransform) {
            let worldToPixels = viewTransform.concatenating(RBAffineTransform.clipToPixels(in: viewport))
            let extent = sourceBounds.applying(worldToPixels).intersectionBounds(viewport)
                .integral.insetBy(dx: -1, dy: -1)
            if [extent.minX, extent.minY, extent.width, extent.height].allSatisfy(\.isFinite),
               extent.width > 0, extent.height > 0,
               extent.width < CGFloat(Int32.max), extent.height < CGFloat(Int32.max) {
                pixelExtent = extent
            } else {
                pixelExtent = nil
            }
        } else {
            pixelExtent = nil
        }
        var receiver = self
        if effect.isEmpty, let clip = vectorGlyphClip, clip.clip.contains(RBRect(bounds)),
           contents.rootLayer?.firstFilter == nil,
           contents.linkedItems.allSatisfy({ item in
               guard item.style == nil, case let .text(drawing, _)? = item.recording?.contents,
                     case .vectorGlyphs = drawing.contents else { return false }
               return true
           }) {
            // Test the layer's original geometry, before its ink has been
            // intersected with the receiving clip during rasterization.
            guard let unclipped = resolvingClips(nil, primitiveBounds: bounds) else { return }
            receiver = unclipped
        }
        receiver.rasterizeLayer(hasContents: contents.hasLayerContents, pixelExtent: pixelExtent,
                                effect: effect, inputBounds: effect.projection == nil ? nil : bounds,
                                isMaskPlane: isMaskPlane) { layer in
            layer.transform = contentsTransform
            contents.draw(in: layer)
        }
    }

    private func rasterizeLayer(hasContents: Bool = true,
                                pixelExtent: CGRect? = nil,
                                effect: RBDisplayList.Layer.Effect = .init(),
                                inputBounds: CGRect? = nil, isMaskPlane: Bool = false,
                                environment: EnvironmentValues? = nil,
                                sharingResourcesFrom source: Storage? = nil,
                                content: (inout GraphicsContext) throws -> Void) rethrows {
        if var context = self.makeLayerContext(pixelExtent: pixelExtent, environment: environment,
                                              sharingResourcesFrom: source) {
            context.transform = transform
            // A retained Effect receives its layer before the outer clip.
            // Its input region follows the children, not the output scissor.
            context.deviceClipBoundingRect = inputBounds ?? deviceClipBoundingRect
            // Keep the original destination independent of callback value
            // replacement, and retain its borrowed state until scope exit.
            let source = context
            defer { compositeRasterizedLayer(source, hasContents: hasContents, effect: effect,
                                             projectionInput: isMaskPlane ? nil : inputBounds) }
            try content(&context)
        } else {
            Log.error("GraphicsContext error: failed to create new context.")
        }
    }

    private func clippedLayerStyle(_ clip: RBDisplayList.ClipNode) -> RBDisplayList.Style? {
        guard let first = storage.state.pointee.style else { return nil }
        let styles: [RBDisplayList.Style]
        if first is RBDisplayList.AlphaThresholdStyle {
            styles = [first]
        } else {
            guard needsSourceCoverage else { return nil }
            // A retained layer keeps its clip across consecutive color
            // filters, even when they require separate texture passes.
            // Identity functions do not execute and cannot receive a mask.
            styles = first.executionStyles.prefix { $0.colorMatrixFunction != nil }
                .filter { !$0.isIdentityColorFilter }
        }
        guard let last = styles.last else { return nil }

        // Only the output of the last commuting operation owns the wrapper
        // clip. Copy its prefix without changing the caller's shared chain.
        let builder = storage.destinationList.builder
        var next = last.next
        for style in styles.reversed() {
            let copy = style.copy(using: builder)
            copy.transform = style.transform
            copy.clipBoundingRect = style.clipBoundingRect
            copy.clip = style.clip
            copy.hasClip = style.hasClip
            if style === last {
                copy.clipBoundingRect = style.clipBoundingRect.intersectionBounds(deviceClipBoundingRect)
                copy.clip = builder.joinClipLists(clip, style.clip)
                copy.hasClip = true
            }
            copy.next = next
            builder.heap.ownObject(copy)
            next = copy
        }
        return next
    }

    private func compositeRasterizedLayer(_ context: GraphicsContext, hasContents: Bool,
                                          effect: RBDisplayList.Layer.Effect, projectionInput: CGRect?) {
        guard let texture = layerOutput(context) else { return }
        if storage.state.pointee.style == nil,
           !drawingBackend.copiesLayerContents, blendMode.mayDiscardAlpha,
           context.contentBoundsState.bounds.isNull || context.contentBoundsState.bounds.isEmpty {
            return
        }
        if needsSourceCoverage && !hasContents { return }
        let offset = -context.contentOffset
        let scale = context.viewport.size / context.contentScaleFactor
        if texture.pixelFormat == .rgba16Float && !preserveExtendedColor() { return }

        // A retained group receives analytic clips over its integer drawing
        // domain, just like a primitive. The mask made when the public clip was
        // recorded does not carry this receiving geometry.
        var destination = self
        if let clip = storage.state.pointee.clip, let output = clippedLayerStyle(clip) {
            destination.copyOnWrite()
            destination.storage.state.pointee.style = output
            destination.storage.state.pointee.clip = nil
            destination.storage.state.pointee.maskTexture = nil
            destination.storage.state.pointee.maskCoverageRect = nil
            destination.storage.state.pointee.clipScissorRect = nil
        } else if let clip = storage.state.pointee.clip {
            // A destructive group also replaces the destination where its
            // source is transparent. The child's ink only limits blends
            // that can discard those pixels.
            let bounds = needsSourceCoverage ? deviceClipBoundingRect :
                context.contentBoundsState.bounds.intersectionBounds(deviceClipBoundingRect)
            guard let clipped = resolvingClips(clip, primitiveBounds: bounds) else { return }
            destination = clipped
        }
        // The projection consumes the complete layer input. The outer scissor
        // belongs to its transformed output, not to this source-texture copy.
        if destination.drawingBackend.copyTexture(texture, to: renderTargets.source,
            viewport: viewport, frame: CGRect(origin: offset, size: scale),
            transform: CGAffineTransform.identity.concatenating(destination.viewTransform),
            textureFrame: context.viewport,
            scissor: effect.projection == nil ? destination.sourceScissorRect : nil) {
            if let projection = effect.projection {
                guard destination.applyFilter(filter: .projectionTransform(projection.value.projectionTransform),
                    options: [], sourceDiscarded: false, projectionInput: projectionInput) else { return }
            }
            // A custom shader can create alpha from a retained transparent
            // command. Keep its geometric group domain independently of ink.
            let shaderInput = storage.state.pointee.style?.executionStyles.contains {
                $0 is RBDisplayList.FilterStyle<RBFilter.Custom> || $0 is RBDisplayList.CustomEffectStyle
            } ?? false
            guard destination.drawSource(extendedColor: texture.pixelFormat == .rgba16Float,
                                         sourceBounds: shaderInput ? context.contentBoundsState.bounds :
                    context.contentBoundsState.compositableBounds,
                                         sourceIsFiltered: effect.projection != nil) else { return }
            self.recordContentBounds(context.contentBoundsState.bounds.applying(transform.inverted()),
                transparent: !hasFilters && !context.contentBoundsState.hasCompositableContent)
        }
    }

    /// Renders local contents once, then composites them with homogeneous clip
    /// coordinates. Keeping the projective divide in the vertex stage gives the
    /// texture sampler perspective-correct coordinates while the caller's mask
    /// and blend state remain the final presentation boundary.
    func drawProjectiveLayer(
        transform: ProjectionTransform,
        contentBounds: CGRect,
        content: (GraphicsContext) -> Void
    ) {
        if recording != nil {
            let layer = recordingContext(size: viewport.size / contentScaleFactor)
            content(layer)
            let contents = layer.recording!.moveContents()
            record(bounds: contentBounds, .projectiveLayer(contents, transform, contentBounds))
            return
        }
        guard transform.isInvertible,
              let sourceBounds = projectiveSourceBounds(
                  transform: transform,
                  contentBounds: contentBounds
              ),
              var layer = makeLayerContext(sourceBounds.size) else {
            return
        }

        layer.translateBy(x: -sourceBounds.minX, y: -sourceBounds.minY)
        content(layer)
        guard let texture = layerOutput(layer) else { return }
        if layer.colorFormat == .rgba16Float && !preserveExtendedColor() { return }

        guard drawingBackend.copyProjectiveTexture(texture,
            viewport: viewport, sourceBounds: sourceBounds, projection: transform,
            affine: self.transform, viewportTransform: viewTransform,
            scissor: sourceScissorRect) else { return }
        guard drawSource(extendedColor: layer.colorFormat == .rgba16Float) else { return }

        let renderedBounds = layer.contentBoundingRect
        if let projectedBounds = Self.projectiveBounds(
            renderedBounds,
            applying: transform
        ) {
            recordContentBounds(projectedBounds)
        } else {
            recordContentBounds(clipBoundingRect)
        }
    }

    private func projectiveSourceBounds(
        transform: ProjectionTransform,
        contentBounds: CGRect
    ) -> CGRect? {
        guard !contentBounds.isNull,
              !contentBounds.isEmpty,
              contentBounds.minX.isFinite,
              contentBounds.minY.isFinite,
              contentBounds.maxX.isFinite,
              contentBounds.maxY.isFinite else {
            return nil
        }
        let inverse = transform.inverted()
        let visibleBounds = Self.projectiveBounds(
            clipBoundingRect,
            applying: inverse
        ) ?? contentBounds
        var sourceBounds = visibleBounds.intersectionBounds(contentBounds)
        guard !sourceBounds.isNull, !sourceBounds.isEmpty else { return nil }

        let pixelLength = 1 / contentScaleFactor
        sourceBounds = sourceBounds.insetBy(dx: -pixelLength, dy: -pixelLength)
            .intersectionBounds(contentBounds.insetBy(dx: -pixelLength, dy: -pixelLength))
        let minX = floor(sourceBounds.minX * contentScaleFactor) / contentScaleFactor
        let minY = floor(sourceBounds.minY * contentScaleFactor) / contentScaleFactor
        let maxX = ceil(sourceBounds.maxX * contentScaleFactor) / contentScaleFactor
        let maxY = ceil(sourceBounds.maxY * contentScaleFactor) / contentScaleFactor
        let result = CGRect(
            x: minX,
            y: minY,
            width: maxX - minX,
            height: maxY - minY
        )
        return result.isEmpty ? nil : result
    }

    static func projectiveBounds(
        _ rect: CGRect,
        applying transform: ProjectionTransform
    ) -> CGRect? {
        guard !rect.isNull,
              !rect.isEmpty,
              rect.minX.isFinite,
              rect.minY.isFinite,
              rect.maxX.isFinite,
              rect.maxY.isFinite else {
            return nil
        }
        let corners = [
            CGPoint(x: rect.minX, y: rect.minY),
            CGPoint(x: rect.maxX, y: rect.minY),
            CGPoint(x: rect.maxX, y: rect.maxY),
            CGPoint(x: rect.minX, y: rect.maxY),
        ]
        var projected: [CGPoint] = []
        projected.reserveCapacity(corners.count)
        var hasPositiveW = false
        var hasNegativeW = false
        for point in corners {
            let x = point.x * transform.m11
                + point.y * transform.m21
                + transform.m31
            let y = point.x * transform.m12
                + point.y * transform.m22
                + transform.m32
            let w = point.x * transform.m13
                + point.y * transform.m23
                + transform.m33
            guard w.isFinite, !w.isZero else { return nil }
            hasPositiveW = hasPositiveW || w > 0
            hasNegativeW = hasNegativeW || w < 0
            let result = CGPoint(x: x / w, y: y / w)
            guard result.x.isFinite, result.y.isFinite else { return nil }
            projected.append(result)
        }
        // A sign change means the mapped rectangle crosses the projective
        // horizon, so its finite corner bounds do not enclose the full image.
        guard !(hasPositiveW && hasNegativeW) else { return nil }
        guard let first = projected.first else { return nil }
        return projected.dropFirst().reduce(
            CGRect(origin: first, size: .zero)
        ) { bounds, point in
            bounds.union(CGRect(origin: point, size: .zero))
        }
    }
}
