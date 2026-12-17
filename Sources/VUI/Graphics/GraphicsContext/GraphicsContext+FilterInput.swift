//
//  File: GraphicsContext+FilterInput.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

extension GraphicsContext {
    // Construct commands with the public drawing state, then let the receiving
    // Builder consume supported Styles before the raster execution adapter.
    func drawWithPreparedStyle(includingColorMatrix: Bool = false,
                               preparesFilteredPaint: Bool = false,
                               preparesAlphaThreshold: Bool = false,
                               content: (GraphicsContext) -> Void) -> Bool {
        let builder = storage.destinationList.builder
        guard recording == nil, builder.profile.rawValue != 0 else { return false }
        let state = storage.state.pointee
        let copyMatrix = includingColorMatrix && blendMode == .copy && state.maskTexture == nil &&
            state.clipScissorRect == nil ? state.style as? RBDisplayList.ColorMatrixStyle : nil
        guard preparesFilteredPaint || preparesAlphaThreshold ||
                copyMatrix.map({ !$0.isIdentityColorFilter }) == true ||
                builder.canPrepare(state.style, blendMode: blendMode,
                                   includingColorMatrix: includingColorMatrix,
                                   includingGaussianBlur: true)
        else { return false }
        var recorder = recordingContext(size: resolution / contentScaleFactor,
                                        sharingResourcesFrom: storage)
        recorder.transform = transform
        recorder.opacity = opacity
        recorder.blendMode = blendMode
        recorder.deviceClipBoundingRect = deviceClipBoundingRect
        recorder.storage.state.pointee.style = storage.state.pointee.style
        recorder.storage.state.pointee.clip = storage.state.pointee.clip
        content(recorder)
        let contents = recorder.recording!.moveContents()

        // The retained commands now own these values. Replay into a neutral
        // receiver so opacity, coordinates and clips are applied once.
        var receiver = layerReplayReceiver()
        // The public state exposes the required input region after adding
        // filters. Prepared commands return to the outermost output domain.
        if let outer = storage.state.pointee.style?.executionStyles.last {
            receiver.deviceClipBoundingRect = outer.clipBoundingRect
        }
        if let copyMatrix {
            // Copy replaces the destination over the converted child's full
            // extent. Keep the original paint until its receiving copy.
            guard let source = contents.contents, let item = source.rootLayer.singleItem,
                  builder.canLowerColorMatrix(item, style: copyMatrix) else { return false }
            return receiver.drawPreparedRoot(source.rootLayer, sourceProfile: source.profile) != .rejected
        }
        if preparesFilteredPaint || preparesAlphaThreshold ||
            storage.state.pointee.style is RBDisplayList.ColorMatrixStyle ||
            storage.state.pointee.style is RBDisplayList.FilterStyle<RBFilter.GaussianBlur> {
            guard let source = contents.contents else { return true }
            if includingColorMatrix && preparesFilteredPaint {
                // Retain the input profile until the Builder has selected
                // the source and applied the outer Style to its receiving copy.
                return receiver.drawPreparedRoot(source.rootLayer, sourceProfile: source.profile) != .rejected
            }
            return receiver.drawPreparedCommands(source, receivingProfile: storage.destinationList.builder.profile)
        }
        contents.draw(in: receiver)
        return true
    }

    func drawWithTiledImageFilter(_ paint: RBFill.Image, content: (GraphicsContext) -> Void) -> Bool {
        let state = storage.state.pointee
        guard paint.coordinateMode == 2, paint.image.hasRasterSource,
              RBBlendFunction(blendMode: blendMode) != nil,
              state.style?.colorMatrixFunction != nil ||
                (state.style as? RBDisplayList.FilterStyle<RBFilter.GaussianBlur>)?.canPrepareImageLayerFilter == true,
              state.clip != nil || state.maskTexture == nil && state.clipScissorRect == nil
        else { return false }
        return drawWithPreparedStyle(preparesFilteredPaint: true, content: content)
    }

    // A filter can move source pixels into the destination from outside its
    // viewport. Preserve those inputs in a draw-local target before filtering;
    // copies of the drawing state never retain this expanded backend.
    func drawWithExtendedFilterInput(
        bounds: CGRect, minimumScale: Float? = nil,
        requiresInputLayer: Bool = false,
        preparesStyle: Bool = true,
        content: (GraphicsContext) -> Void
    ) -> Bool {
        guard recording == nil, !drawingBackend.hasExtendedFilterInput,
              let style = storage.state.pointee.style,
              !bounds.isNull, !bounds.isEmpty, !bounds.isInfinite,
              RBDisplayList.Style.isFiniteInvertible(transform),
              RBDisplayList.Style.isFiniteInvertible(viewTransform) else { return false }
        if preparesStyle, drawWithPreparedStyle(content: content) { return true }
        let styles = style.executionStyles.filter { !$0.isIdentityColorFilter }
        if let minimumScale, let first = styles.first,
            let blur = first as? RBDisplayList.FilterStyle<RBFilter.GaussianBlur>,
            styles.count > 1
        {
            // Compatible Gaussian filters share a layer. Combine variances
            // only when no intervening clip, transform or color-space boundary
            // changes their input. The layer scale is selected before append.
            var combined = blur.filter
            let axes = RBDisplayList.Style.axisScales(blur.transform)
            let density = (axes.x + axes.y) * 0.5 * Float(contentScaleFactor)
            var scale = combined.layerScale(density, minimum: minimumScale)
            var compatible = true
            for index in styles.indices.dropFirst() {
                guard let next = styles[index] as? RBDisplayList.FilterStyle<RBFilter.GaussianBlur>,
                      styles[index - 1].clip == nil,
                      next.transform == blur.transform,
                      next.filterOptions == blur.filterOptions,
                      next.filter.radii.x.isFinite, next.filter.radii.y.isFinite,
                      min(next.filter.radii.x, next.filter.radii.y) >= 0.25,
                      combined.append(next.filter),
                      combined.radii.x.isFinite, combined.radii.y.isFinite
                else {
                    compatible = false
                    break
                }
                scale = min(scale, next.filter.layerScale(density, minimum: minimumScale))
            }
            if compatible, let outer = styles.last,
               blur.filter.radii.x.isFinite, blur.filter.radii.y.isFinite,
               min(blur.filter.radii.x, blur.filter.radii.y) >= 0.25 {
                let merged = RBDisplayList.FilterStyle(builder: storage.destinationList.builder, filter: combined,
                    transform: outer.transform, hasClip: outer.hasClip,
                    filterOptions: outer.filterOptions)
                merged.clip = outer.clip
                merged.clipBoundingRect = outer.clipBoundingRect
                storage.destinationList.builder.heap.ownObject(merged)
                if drawWithBlurInput(bounds: bounds, style: merged,
                    minimumScale: minimumScale, layerScale: scale,
                    requiresInputLayer: requiresInputLayer, content: content) {
                    return true
                }
                // Appending is independent of whether the input needs a new
                // target. Execute the merged node without changing the
                // published chain when the existing target already fits.
                var context = self
                context.copyOnWrite()
                context.storage.state.pointee.style = merged
                content(context)
                return true
            }
        }
        if let minimumScale, styles.count == 1,
            let blur = styles[0]
                as? RBDisplayList.FilterStyle<RBFilter.GaussianBlur>,
            blur.filter.radii.x.isFinite, blur.filter.radii.y.isFinite,
            min(blur.filter.radii.x, blur.filter.radii.y) >= 0.25,
            drawWithBlurInput(
                bounds: bounds, style: blur, minimumScale: minimumScale,
                requiresInputLayer: requiresInputLayer,
                content: content)
        {
            return true
        }
        guard styles.contains(where: {
            if $0 is RBDisplayList.FilterStyle<RBFilter.GaussianBlur> { return true }
            switch $0.executionFilter.style {
            case .shadow, .blur, .projectionTransform: return true
            case let .shader(shader, _): return !shader.options.contains(.colorFilter)
            case let .resolvedShader(_, options, _): return !options.contains(.colorFilter)
            default: return false
            }
        }) else { return false }
        let clipToPixels = RBAffineTransform.clipToPixels(in: viewport)
        let worldToPixels = viewTransform.concatenating(clipToPixels)
        let worldBounds = bounds.applying(transform)
        let sourcePixels = worldBounds.applying(worldToPixels)
        guard [sourcePixels.minX, sourcePixels.minY, sourcePixels.maxX, sourcePixels.maxY]
            .allSatisfy(\.isFinite) else { return false }

        let limit = viewport.applying(worldToPixels.inverted())
        if styles.count == 1, styles[0] is RBDisplayList.CustomEffectStyle {
            // A finite sampled input needs padding around its own crop, not
            // around every transparent pixel of the receiving viewport.
            let input = worldBounds.intersectionBounds(deviceClipBoundingRect)
            let padded = input.applying(worldToPixels).integral.insetBy(dx: -1, dy: -1)
            let output = Self.filteredContentBounds(input, styles: styles, limit: limit)
                .applying(worldToPixels)
            if viewport.contains(padded.union(output)) { return false }
        }
        // Work backwards from the receiving region. A source outside these
        // dependencies cannot contribute, regardless of its geometric size.
        var inputs = [CGRect](repeating: .null, count: styles.count)
        var receiving = limit
        for index in styles.indices.reversed() {
            let style = styles[index]
            guard RBDisplayList.Style.isFiniteInvertible(style.transform) else { return false }
            let output = receiving.intersectionBounds(style.clipBoundingRect)
            let local = output.applying(style.transform.inverted())
            receiving = Self.filterInputBounds(local, style: style)
                .applying(style.transform)
            inputs[index] = receiving
        }
        var filtered = worldBounds.intersectionBounds(receiving)
        var required = filtered
        if !filtered.isNull, !filtered.isEmpty {
            // Transparent inputs are required too: dropping this padding
            // replaces off-source blur samples with clamped edge texels.
            for input in inputs { required = required.union(input) }
        }
        for index in styles.indices {
            filtered = Self.filteredContentBounds(filtered,
                styles: [styles[index]], limit: limit)
            let receiving = index + 1 < inputs.count ? inputs[index + 1] : limit
            filtered = filtered.intersectionBounds(receiving)
            required = required.union(filtered)
        }
        let requested = required.applying(worldToPixels).union(viewport)
        guard !viewport.contains(requested) else { return false }
        let extent = CGRect(x: floor(requested.minX), y: floor(requested.minY),
            width: ceil(requested.maxX) - floor(requested.minX),
            height: ceil(requested.maxY) - floor(requested.minY))
        // Once the expanded receiver is selected, a failed copy or allocation
        // must not expose the enclosing layer's initial clear as output.
        var published = false
        defer {
            if !published { contentBoundsState.hasFailedPaint = true }
        }
        guard [extent.minX, extent.minY, extent.width, extent.height].allSatisfy(\.isFinite),
              extent.width > 0, extent.height > 0,
              extent.width < CGFloat(Int32.max), extent.height < CGFloat(Int32.max) else {
            Log.error("GraphicsContext filter input extent is invalid.")
            return true
        }
        let offset = CGPoint(x: (viewport.minX - extent.minX) / contentScaleFactor,
                             y: (viewport.minY - extent.minY) / contentScaleFactor)
        guard let backend = drawingBackend.makeChild(resolution: extent.size, colorFormat: colorFormat),
              var expanded = GraphicsContext(sceneResources: sceneResources,
                                              environment: environment,
                                              viewport: CGRect(origin: .zero, size: extent.size),
                                              contentOffset: contentOffset + offset,
                                              contentScaleFactor: contentScaleFactor,
                                              backend: backend)
        else {
            Log.error("GraphicsContext could not allocate the extended filter input.")
            return true
        }
        let pixelsToClip = CGAffineTransform(translationX: -extent.minX, y: -extent.minY)
            .concatenating(CGAffineTransform(a: 2 / extent.width, b: 0, c: 0,
                                             d: -2 / extent.height, tx: -1, ty: 1))
        expanded.viewTransform = worldToPixels.concatenating(pixelsToClip)
        expanded.transform = transform
        expanded.deviceClipBoundingRect = deviceClipBoundingRect
        expanded.opacity = opacity
        expanded.blendMode = blendMode
        expanded.symbols = symbols
        expanded.storage.state.pointee.style = style
        // The input now fits. Avoid reevaluating its bounds after floating-point
        // normalization, which can place an edge just beyond the expanded target.
        expanded.drawingBackend.hasExtendedFilterInput = true
        if styles.count == 1,
           styles[0] is RBDisplayList.ShadowStyle || styles[0] is RBDisplayList.FilterStyle<RBFilter.GaussianBlur>,
           viewport.origin == .zero, viewport.size == resolution {
            expanded.drawingBackend.styleRasterReceiver = RenderBackend.StyleRasterReceiver(
                coordinates: drawingCoordinates,
                size: SIMD2(renderTargets.width, renderTargets.height))
        }
        if styles.count == 1, styles[0] is RBDisplayList.CustomEffectStyle,
           viewport.origin == .zero, viewport.size == resolution {
            expanded.drawingBackend.customFilterReceiver = RenderBackend.FilterReceiver(
                viewport: viewport,
                viewTransform: viewTransform, contentOffset: contentOffset,
                fragmentOutputOffset: drawingBackend.fragmentOutputOffset)
        }
        expanded.drawingBackend.fragmentOutputOffset = drawingBackend.fragmentOutputOffset +
            CGPoint(x: extent.minX - viewport.minX, y: extent.minY - viewport.minY)
        expanded.drawingBackend.copiesLayerContents = drawingBackend.copiesLayerContents

        let frame = CGRect(origin: -contentOffset, size: viewport.size / contentScaleFactor)
        guard expanded.drawingBackend.copyTexture(backdrop, to: expanded.renderTargets.backdrop,
            viewport: expanded.viewport, frame: frame,
            transform: CGAffineTransform.identity.concatenating(expanded.viewTransform),
            textureFrame: viewport) else { return true }

        if !recordedClips.isEmpty {
            guard let clipped = expanded.resolvingClips(recordedClipValues) else { return true }
            expanded = clipped
        } else if let mask = storage.state.pointee.maskTexture {
            guard let texture = expanded.drawingBackend.copyMask(mask,
                viewport: expanded.viewport, frame: frame,
                transform: CGAffineTransform.identity.concatenating(expanded.viewTransform),
                textureFrame: viewport) else { return true }
            expanded.maskTexture = texture
        }
        if recordedClips.isEmpty {
            expanded.storage.state.pointee.clipScissorRect = storage.state.pointee.clipScissorRect?
                .offsetBy(dx: -extent.minX, dy: -extent.minY)
        }
        content(expanded)
        guard let texture = layerOutput(expanded) else { return true }
        if expanded.colorFormat == .rgba16Float && !preserveExtendedColor() { return true }

        if drawingBackend.publishBackdrop(texture,
            viewport: viewport, frame: frame,
            transform: CGAffineTransform.identity.concatenating(viewTransform),
            textureFrame: viewport.offsetBy(dx: -extent.minX, dy: -extent.minY)) {
            published = true
            contentBoundsState.bounds = contentBoundsState.bounds.union(expanded.contentBoundsState.bounds)
            contentBoundsState.compositableBounds = contentBoundsState.compositableBounds.union(expanded.contentBoundsState.compositableBounds)
            contentBoundsState.hasCompositableContent = contentBoundsState.hasCompositableContent ||
                expanded.contentBoundsState.hasCompositableContent
        }
        return true
    }
}
