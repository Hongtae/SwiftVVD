//
//  File: GraphicsContext+ShadowInput.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

extension GraphicsContext {
    func drawWithSampledShadowInput(
        bounds: CGRect, minimumScale: Float, imageStyle: FillStyle? = nil,
        content: (GraphicsContext) -> Void
    ) -> Bool {
        guard recording == nil, !drawingBackend.hasExtendedFilterInput,
              let shadow = storage.state.pointee.style as? RBDisplayList.ShadowStyle,
              shadow.next == nil,
              shadow.options.subtracting([.shadowAbove, .shadowOnly, .disablesGroup, .invertsAlpha]).isEmpty,
              shadow.filterOptions.subtracting(.linearColor).isEmpty,
              (0...27).contains(shadow.blendMode.rawValue),
              blendMode == .normal,
              shadow.radius.isFinite, shadow.radius >= 0,
              shadow.offset.x.isFinite, shadow.offset.y.isFinite,
              colorFormat == .rgba8Unorm || colorFormat == .bgra8Unorm || drawingBackend.discardsColor,
              RBDrawingStateGetDefaultColorSpace(storage.state) == .sRGB,
              opacity.isFinite, opacity > 0, opacity <= 1,
              !bounds.isNull, !bounds.isEmpty, !bounds.isInfinite,
              RBDisplayList.Style.isFiniteInvertible(transform),
              RBDisplayList.Style.isFiniteInvertible(viewTransform),
              RBDisplayList.Style.isFiniteInvertible(shadow.transform)
        else { return false }
        let shadowOnly = shadow.options.contains(.shadowOnly)
        let shadowAbove = shadow.options.contains(.shadowAbove)
        let inverted = shadow.options.contains(.invertsAlpha)
        let grouped = shadow.options.intersection([.shadowOnly, .disablesGroup]).isEmpty
        let shadowBlend = grouped
            ? (shadowAbove ? shadow.blendMode : shadow.blendMode.blendingIntoZero)
            : .normal

        func drawUngroupedForeground() {
            var foreground = self
            foreground.copyOnWrite()
            foreground.storage.state.pointee.style = nil
            foreground.deviceClipBoundingRect = deviceClipBoundingRect.intersectionBounds(shadow.clipBoundingRect)
            if let foreground = foreground.resolvingClips(shadow.clipValues + recordedClipValues,
                primitiveBounds: bounds.applying(transform), solidFillCoverage: true) {
                content(foreground)
            }
        }
        if grouped, !shadowAbove, shadowBlend == .clear {
            drawUngroupedForeground()
            return true
        }
        guard let geometry = sampledShadowGeometry(shadow, bounds: bounds,
            minimumScale: minimumScale, grouped: grouped) else { return false }

        let offset = geometry.offset
        if !grouped, !shadowOnly, shadowAbove { drawUngroupedForeground() }
        let directImageBlend = shadow.radius == 0 && !inverted &&
            canCompositeImagePrimitive(blendMode: shadow.blendMode) &&
            shadow.clip == nil && !hasRecordedClips &&
            maskTexture === deviceResources.defaultMaskTexture &&
            storage.state.pointee.clipScissorRect == nil
        let directShadingBlend = shadow.radius == 0 && !inverted &&
            imageStyle == nil && shadow.blendMode == .colorDodge &&
            shadow.clip == nil && hasRecordedClips
        let directPaintBlend = directImageBlend || directShadingBlend
        if directPaintBlend, !grouped {
            var shifted = self
            shifted.copyOnWrite()
            shifted.storage.state.pointee.style = nil
            shifted.blendMode = shadow.blendMode
            shifted.contentOffset = CGPoint(x: contentOffset.x + offset.x, y: contentOffset.y + offset.y)
            shifted.viewTransform = CGAffineTransform(translationX: offset.x, y: offset.y)
                .concatenating(viewTransform)
            let matrix = shadowColorMatrix(shadow)
            shifted.addFilter(.colorMatrix(matrix), options: [], usesDefaultColorSpace: true)
            // Isolate this paint from earlier foreground and sibling metadata.
            shifted.storage.state.pointee.contentBoundsState = ContentBoundsState()
            content(shifted)
            if !shadowOnly, !shadowAbove { drawUngroupedForeground() }
            if shifted.contentBoundsState.hasFilterInput {
                recordContentBounds(bounds)
            } else if shifted.contentBoundsState.hasFailedPaint {
                contentBoundsState.hasFailedPaint = true
            }
            return true
        }

        // Independent destructive paint remains in the receiving pass's
        // coordinate basis; a folded inverse group owns the cropped target.
        let croppedInverseGroup = geometry.boundedInverseInput && shadow.blendMode.mayDiscardAlpha
        let groupExtent = croppedInverseGroup ||
            (grouped && !shadowAbove && shadow.radius == 0 && !drawingBackend.discardsColor &&
                shadow.blendMode.requiresSourceCoverage) ? geometry.groupOutput : viewport
        // Nonlinear independent paint must reach the blend in the same
        // coordinate system as the backdrop, without an intermediate UNorm
        // store. Keep the receiving viewport even on a padded target.
        let independentBlend = !grouped && shadow.blendMode != .normal
        let usesReceivingTarget = independentBlend && groupExtent == viewport &&
            shadow.clip == nil && maskTexture === deviceResources.defaultMaskTexture &&
            storage.state.pointee.clipScissorRect == nil
        guard var group = makeLayerContext(pixelExtent: usesReceivingTarget ? nil : groupExtent,
            discardsColor: drawingBackend.discardsColor,
            colorFormat: independentBlend && geometry.scale != 1 ? .rgba16Float : nil)
        else { return true }
        if usesReceivingTarget { group.viewTransform = viewTransform }
        group.transform = transform
        group.opacity = 1
        group.receiveClip(storage.state.pointee.clip)
        var shadowReceiver = group
        let shadowPaintExtent = sampledShadowPaintExtent(shadow,
            bounds: bounds, imageStyle: imageStyle, geometry: geometry,
            groupExtent: groupExtent, groupViewport: group.viewport, grouped: grouped)
        // A dropped pass in a private shadow target is terminal for this
        // draw. Keep any foreground already written to the receiver.
        func rejectShadow() -> Bool {
            contentBoundsState.hasFailedPaint = true
            return true
        }
        let separatePaint = shadowBlend != .normal && !directPaintBlend
        if separatePaint {
            guard var paint = group.makeLayerContext(pixelExtent: shadowPaintExtent,
                discardsColor: drawingBackend.discardsColor, colorFormat: geometry.scale != 1 ? .rgba16Float : nil)
            else { return rejectShadow() }
            paint.transform = transform
            paint.receiveClip(storage.state.pointee.clip)
            shadowReceiver = paint
        }
        let matrix = shadowColorMatrix(shadow, inverted: inverted)
        let foregroundFirst = grouped && shadowAbove
        if foregroundFirst { content(group) }
        if shadow.radius == 0 && !inverted {
            // A zero-radius shadow is another paint in the same group. Its
            // color function precedes coverage without a Gaussian input.
            var shifted = shadowReceiver
            if directPaintBlend { shifted.blendMode = shadowBlend }
            shifted.contentOffset = CGPoint(x: shadowReceiver.contentOffset.x + offset.x,
                                            y: shadowReceiver.contentOffset.y + offset.y)
            shifted.viewTransform = CGAffineTransform(translationX: offset.x, y: offset.y)
                .concatenating(shadowReceiver.viewTransform)
            shifted.addFilter(.colorMatrix(matrix), options: [], usesDefaultColorSpace: true)
            shifted.storage.state.pointee.contentBoundsState = ContentBoundsState()
            content(shifted)
            guard layerOutput(shifted) != nil, shifted.contentBoundsState.hasFilterInput else { return true }
        } else {
            let result = encodeFilteredShadow(shadow, geometry: geometry,
                receiver: shadowReceiver, matrix: matrix,
                destinationIsClear: separatePaint || !foregroundFirst, content: content)
            if result == .failed { return rejectShadow() }
            guard result == .encoded else { return true }
        }
        if separatePaint {
            guard composeSeparateShadow(shadowReceiver, into: group,
                paintExtent: shadowPaintExtent, groupExtent: groupExtent,
                worldToPixels: geometry.worldToPixels, blendMode: shadowBlend)
            else { return rejectShadow() }
        }
        // Grouped paint consumes opacity after both items. Ungrouped paint
        // keeps each item's opacity and the requested foreground order.
        if grouped, !shadowAbove { content(group) }

        let result = compositeShadowGroup(group, extent: groupExtent, shadow: shadow,
            geometry: geometry, independentBlend: independentBlend)
        if result == .failed { return rejectShadow() }
        guard result == .encoded else { return true }
        if !grouped, !shadowOnly, !shadowAbove { drawUngroupedForeground() }
        recordContentBounds(bounds)
        return true
    }

    // The filter input can have a different origin and texel density from
    // the receiving pass. Keep the two spaces together through composition.
    private struct SampledShadowGeometry {
        let scale: Float
        let radii: SIMD2<Float>
        let offset: CGPoint
        let pixelOffset: CGPoint
        let inputViewport: CGRect
        let worldToPixels: CGAffineTransform
        let worldToInput: CGAffineTransform
        let extent: CGRect
        let output: CGRect
        let outputWorld: CGRect
        let groupOutput: CGRect
        let boundedInverseInput: Bool
        let emptyInvertedInput: Bool
    }

    private func sampledShadowGeometry(
        _ shadow: RBDisplayList.ShadowStyle, bounds: CGRect,
        minimumScale: Float, grouped: Bool
    ) -> SampledShadowGeometry? {
        let shadowOnly = shadow.options.contains(.shadowOnly)
        let shadowAbove = shadow.options.contains(.shadowAbove)
        let inverted = shadow.options.contains(.invertsAlpha)
        let axes = RBDisplayList.Style.axisScales(shadow.transform)
        let density = (axes.x + axes.y) * 0.5 * Float(contentScaleFactor)
        let blur = RBFilter.GaussianBlur(radius: shadow.radius, options: [])
        let layerScale = blur.layerScale(density, minimum: minimumScale)
        let layerRadii = axes * (Float(contentScaleFactor) * layerScale * shadow.radius)
        // The layer chooses its density before the transformed Gaussian
        // normalizes its largest axis for the filter input.
        let transformsLayer = shadow.offset != .zero || drawingBackend.copiesLayerContents
            || drawingBackend.discardsColor
        let filterScale = transformsLayer ? min(1, 5.25 / max(layerRadii.x, layerRadii.y)) : 1
        let scale = layerScale * filterScale
        guard scale.isFinite, scale > 0, scale <= 1 else { return nil }
        let worldToPixels = viewTransform.concatenating(RBAffineTransform.clipToPixels(in: viewport))
        // A reduced layer has its own texel grid. Including destination
        // padding in the reduction changes the phase of every Gaussian tap.
        let inputViewport = scale == 1 ? viewport : CGRect(origin: .zero, size: viewport.size)
        let worldToInput = scale == 1 ? worldToPixels : viewTransform
            .concatenating(RBAffineTransform.clipToPixels(in: inputViewport))
            .concatenating(CGAffineTransform(scaleX: CGFloat(scale), y: CGFloat(scale)))
        let offset = CGPoint(
            x: shadow.transform.a * shadow.offset.x + shadow.transform.c * shadow.offset.y,
            y: shadow.transform.b * shadow.offset.x + shadow.transform.d * shadow.offset.y)
        let pixelOffset = CGPoint(
            x: worldToInput.a * offset.x + worldToInput.c * offset.y,
            y: worldToInput.b * offset.x + worldToInput.d * offset.y)
        let source = bounds.applying(transform).applying(worldToInput)
            .offsetBy(dx: pixelOffset.x, dy: pixelOffset.y)
        let radii = layerRadii * filterScale
        let margin = RBFilter.GaussianBlur.pixelMargins(radii)
        let outputBounds = source.insetBy(dx: -CGFloat(margin.x), dy: -CGFloat(margin.y))
        // A directly consumed alpha task has a transparent outer border.
        // Its requested output remains inside that allocation.
        let receiving = inverted && shadowOnly && drawingBackend.discardsColor
            ? inputViewport.insetBy(dx: 1, dy: 1) : inputViewport
        let clip = shadow.clipBoundingRect.applying(worldToInput).intersectionBounds(
            receiving.applying(CGAffineTransform(scaleX: CGFloat(scale), y: CGFloat(scale))))
        let finiteOutput = outputBounds.integral.intersectionBounds(clip.integral)
        let output = inverted ? clip.integral : finiteOutput
        guard !output.isNull, !output.isEmpty else { return nil }
        let outputWorld = output.applying(worldToInput.inverted())
        let shadowOutput = outputWorld.applying(worldToPixels)
        let foregroundBounds = bounds.applying(transform).applying(worldToPixels)
        let boundedByForeground = grouped && shadowAbove &&
            [.clear, .sourceIn, .sourceAtop, .destinationIn, .destinationOut].contains(shadow.blendMode)
        let groupOutput = (boundedByForeground ? foregroundBounds : shadowOnly ? shadowOutput : shadowOutput
            .union(foregroundBounds)).integral
            .intersectionBounds(shadow.clipBoundingRect.applying(worldToPixels).intersectionBounds(viewport).integral)
        let requiredSource = source.intersectionBounds(
            output.insetBy(dx: -CGFloat(margin.x), dy: -CGFloat(margin.y)))
        var extent = requiredSource.union(finiteOutput.intersectionBounds(outputBounds)
            .insetBy(dx: -1.5, dy: -1.5)).integral
        // Alpha inversion contributes outside the finite source. Preserve that
        // receiving domain without expanding its filter support a second time.
        if inverted { extent = extent.union(output) }
        let boundedInverseInput = inverted && shadow.radius == 0 &&
            boundedByForeground && !drawingBackend.discardsColor
        if boundedInverseInput {
            extent = groupOutput
        }
        if scale != 1 || (shadowOnly && drawingBackend.discardsColor) {
            // A shadow used directly as alpha owns its filter-input border.
            // A paired group instead keeps the border on its outer alpha task.
            extent = extent.insetBy(dx: -1, dy: -1)
        }
        if inverted || shadow.radius > 0, scale == 1,
           shadow.blendMode.requiresSourceCoverage,
           !grouped || shadowAbove,
           !(shadowOnly && drawingBackend.discardsColor) {
            // Independently sampled destructive paint owns a transparent
            // input border. Its pixel origin also fixes coverage derivatives.
            extent = extent.insetBy(dx: -1, dy: -1)
        }
        guard [extent.minX, extent.minY, extent.width, extent.height].allSatisfy(\.isFinite),
              extent.width > 0, extent.height > 0,
              extent.width < CGFloat(Int32.max), extent.height < CGFloat(Int32.max)
        else { return nil }
        return SampledShadowGeometry(
            scale: scale, radii: radii, offset: offset, pixelOffset: pixelOffset,
            inputViewport: inputViewport, worldToPixels: worldToPixels,
            worldToInput: worldToInput, extent: extent, output: output,
            outputWorld: outputWorld, groupOutput: groupOutput,
            boundedInverseInput: boundedInverseInput,
            emptyInvertedInput: inverted && finiteOutput.isEmpty)
    }

    private func sampledShadowPaintExtent(
        _ shadow: RBDisplayList.ShadowStyle, bounds: CGRect, imageStyle: FillStyle?,
        geometry: SampledShadowGeometry, groupExtent: CGRect,
        groupViewport: CGRect, grouped: Bool
    ) -> CGRect {
        let shadowAbove = shadow.options.contains(.shadowAbove)
        let inverted = shadow.options.contains(.invertsAlpha)
        let offset = geometry.offset
        let worldToPixels = geometry.worldToPixels
        if grouped, shadowAbove, shadow.radius == 0, !inverted,
           shadow.blendMode.requiresSourceCoverage, !drawingBackend.discardsColor,
           let imageStyle = imageStyle ?? sampledShadowImageClipStyle(bounds: bounds),
           var primitive = FilledPrimitive(path: Path(bounds), color: .init(red: 1, green: 1, blue: 1)) {
            primitive.rect = bounds
            primitive.isAntialiased = imageStyle.isAntialiased
            let pixels = transform.concatenating(
                CGAffineTransform(translationX: offset.x, y: offset.y))
                .concatenating(worldToPixels)
            if let lowering = primitive.lowering(pixelTransform: pixels,
                clipBounds: shadow.clipBoundingRect.applying(worldToPixels).intersectionBounds(viewport)) {
                let draw = lowering.drawBounds
                return CGRect(x: CGFloat(draw.origin.x) - groupExtent.minX,
                    y: CGFloat(draw.origin.y) - groupExtent.minY,
                    width: CGFloat(draw.size.x), height: CGFloat(draw.size.y))
            }
        }
        return groupViewport
    }

    private func shadowColorMatrix(
        _ shadow: RBDisplayList.ShadowStyle, inverted: Bool = false
    ) -> ColorMatrix {
        let color = Color(shadow.color.resolved).backendColor(in: environment)
        var matrix = ColorMatrix.zero
        matrix.r5 = Float(color.r)
        matrix.g5 = Float(color.g)
        matrix.b5 = Float(color.b)
        matrix.a4 = inverted ? -Float(color.a) : Float(color.a)
        matrix.a5 = inverted ? Float(color.a) : 0
        return matrix
    }

    private func encodeFilteredShadow(
        _ shadow: RBDisplayList.ShadowStyle, geometry: SampledShadowGeometry,
        receiver shadowReceiver: GraphicsContext, matrix: ColorMatrix,
        destinationIsClear: Bool, content: (GraphicsContext) -> Void
    ) -> RenderBackend.PaintResult {
        let extent = geometry.extent
        let scale = geometry.scale
        let pixelOffset = geometry.pixelOffset
        let offset = geometry.offset
        let inputViewport = geometry.inputViewport
        // Shifting the raster basis samples the source at its final shadow
        // position. Translating a finished texture resamples its edge alpha.
        let inputOrigin = CGPoint(x: (viewport.minX - inputViewport.minX) * CGFloat(scale),
                                  y: (viewport.minY - inputViewport.minY) * CGFloat(scale))
        let inputExtent = extent.offsetBy(dx: inputOrigin.x - pixelOffset.x,
                                          dy: inputOrigin.y - pixelOffset.y)
        guard var input = makeLayerContext(pixelExtent: inputExtent,
            pixelScale: CGFloat(scale),
            discardsColor: drawingBackend.discardsColor)
        else { return .failed }
        input.transform = transform
        input.opacity = 1
        input.receiveClip(storage.state.pointee.clip)
        input.drawingBackend.hasExtendedFilterInput = true
        content(input)
        // Fully offscreen geometry can still leave the entire inverted
        // receiving domain visible without rasterizing a source quad.
        guard layerOutput(input) != nil,
              input.contentBoundsState.hasFilterInput || input.drawingBackend.hasQueuedFilterInput ||
                geometry.emptyInvertedInput
        else { return .empty }
        input.drawingBackend.prepareSampledShadowInput()
        // Reduced receiving samples neighboring texels outside its ROI.
        // Keep the complete filtered input until that resampling finishes.
        if shadow.radius > 0 {
            guard input.applyBlur(radii: geometry.radii, options: [], outputBounds: scale == 1
                ? geometry.outputWorld.offsetBy(dx: -offset.x, dy: -offset.y) : nil) else { return .failed }
        }
        let shadowTexture: Texture
        if scale != 1 {
            guard let colored = input.makeLayerContext(pixelExtent: input.viewport,
                discardsColor: drawingBackend.discardsColor) else { return .failed }
            guard colored.drawingBackend.drawShadowColor(input.sourceTexture,
                viewport: colored.viewport,
                frame: extent.offsetBy(dx: -pixelOffset.x, dy: -pixelOffset.y)
                    .applying(geometry.worldToInput.inverted()),
                viewTransform: colored.viewTransform, textureFrame: input.viewport,
                matrix: matrix, blendState: .opaque, destinationIsClear: true) else { return .failed }
            shadowTexture = colored.backdrop
        } else { shadowTexture = input.sourceTexture }
        let scissor = shadowReceiver.filterScissorRect(bounds: geometry.outputWorld)
        let encoded: Bool
        if scale != 1 {
            encoded = shadowReceiver.drawingBackend.drawShadowTexture(shadowTexture,
                viewport: shadowReceiver.viewport,
                frame: extent.applying(geometry.worldToInput.inverted()),
                transform: CGAffineTransform.identity.concatenating(.identity)
                    .concatenating(shadowReceiver.viewTransform),
                textureFrame: input.viewport, scissor: scissor,
                quadraticSamplingBounds:
                    geometry.output.offsetBy(dx: -extent.minX, dy: -extent.minY).insetBy(dx: -0.5, dy: -0.5))
        } else {
            encoded = shadowReceiver.drawingBackend.drawShadowColor(shadowTexture,
                viewport: shadowReceiver.viewport,
                frame: extent.applying(geometry.worldToPixels.inverted()),
                viewTransform: shadowReceiver.viewTransform, textureFrame: input.viewport,
                matrix: matrix, blendState: .premultipliedAlphaBlend,
                destinationIsClear: destinationIsClear, scissor: scissor)
        }
        guard encoded else { return .failed }
        return .encoded
    }

    private func composeSeparateShadow(
        _ shadowReceiver: GraphicsContext, into group: GraphicsContext,
        paintExtent: CGRect, groupExtent: CGRect,
        worldToPixels: CGAffineTransform, blendMode: BlendMode
    ) -> Bool {
        var shadowTexture = shadowReceiver.backdrop
        if paintExtent != group.viewport {
            guard let expanded = group.makeLayerContext(pixelExtent: group.viewport)
            else { return false }
            guard expanded.drawingBackend.copyTexture(shadowTexture, to: expanded.backdrop,
                viewport: expanded.viewport,
                frame: paintExtent.offsetBy(dx: groupExtent.minX, dy: groupExtent.minY)
                    .applying(worldToPixels.inverted()),
                transform: CGAffineTransform.identity.concatenating(expanded.transform)
                    .concatenating(expanded.viewTransform),
                textureFrame: shadowReceiver.viewport, loadAction: .load) else { return false }
            shadowTexture = expanded.backdrop
        }
        return group.drawingBackend.compose(viewport: group.viewport, source: shadowTexture,
            blendMode: blendMode, opacity: 1, coverage: nil,
            preservesZeroAlphaColor: false, normalizesSource: false)
    }

    private func compositeShadowGroup(
        _ group: GraphicsContext, extent groupExtent: CGRect,
        shadow: RBDisplayList.ShadowStyle, geometry: SampledShadowGeometry,
        independentBlend: Bool
    ) -> RenderBackend.PaintResult {
        let worldToPixels = geometry.worldToPixels
        let groupOutput = geometry.groupOutput
        var receiver = self
        receiver.transform = .identity
        receiver.deviceClipBoundingRect = deviceClipBoundingRect.intersectionBounds(shadow.clipBoundingRect)
        guard let receiver = receiver.resolvingClips(shadow.clipValues,
            primitiveBounds: groupOutput.applying(worldToPixels.inverted()), solidFillCoverage: true)
        else { return .empty }
        let itemOpacity = Float(Float16(Float(opacity)))
        // Direct composition samples both textures in the same pixel space.
        // A cropped group needs the placement and scissor of the copy below.
        if independentBlend, groupExtent == receiver.viewport, group.viewport == receiver.viewport,
           group.renderTargets.dimensions == receiver.renderTargets.dimensions,
           receiver.maskTexture === receiver.deviceResources.defaultMaskTexture,
           receiver.storage.state.pointee.clipScissorRect == nil {
            // Nonlinear blending consumes the prepared paint before normalized
            // storage. Keep its fractional channels through that composition.
            guard receiver.drawingBackend.compose(viewport: receiver.viewport,
                source: group.backdrop, blendMode: shadow.blendMode,
                opacity: Double(itemOpacity), coverage: nil,
                preservesZeroAlphaColor: false, normalizesSource: false) else { return .failed }
            return .encoded
        }
        let groupScissor = receiver.filterScissorRect(bounds: groupOutput.applying(worldToPixels.inverted()))
        let copied = receiver.drawingBackend.copyTexture(group.backdrop,
            to: receiver.sourceTexture, viewport: receiver.viewport,
            frame: groupExtent.applying(worldToPixels.inverted()),
            transform: CGAffineTransform.identity.concatenating(receiver.transform)
                .concatenating(receiver.viewTransform),
            textureFrame: group.viewport, scissor: groupScissor)
        guard copied, receiver.applyMaskToSource() else { return .failed }
        if independentBlend {
            guard receiver.applyBlendMode(blendMode: shadow.blendMode,
                opacity: Double(itemOpacity), applyMask: false) else { return .failed }
        } else {
            guard receiver.drawingBackend.drawShadowGroup(viewport: receiver.viewport,
                scissor: groupScissor, opacity: itemOpacity) else { return .failed }
        }
        receiver.drawingBackend.resetShadowSource(viewport: receiver.viewport,
            scissor: receiver.sourceScissorRect)
        return .encoded
    }

    private func sampledShadowImageClipStyle(bounds: CGRect) -> FillStyle? {
        // Shaded Image paint keeps its geometry in a sampled clip. The
        // retained Image is also available when the shading command replays.
        guard let node = storage.state.pointee.clip, node.next == nil else { return nil }
        let clip = node.clip.drawingCommand
        guard clip.transform == .identity, clip.effect.isEmpty,
              case let .layer(contents, opacity, options) = clip.contents,
              opacity == 1, options.isEmpty, contents.rootLayer?.firstFilter == nil,
              let image = contents.singleItem as? RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Image>,
              image.clip == nil, image.style == nil, image.alpha == 1, image.blendMode == .normal,
              image.state.transform == transform,
              image.fill.image.hasRasterSource, image.fill.image.interpolation == .low
        else { return nil }
        let coverage = image.coverage
        guard coverage.kind == 2, coverage.mode <= 1, coverage.flags == 0,
              coverage.aspect == 1, coverage.strokeWidth == 0, coverage.blurDistance == 0,
              coverage.rect == RBRect(bounds)
        else { return nil }
        return FillStyle(antialiased: coverage.mode == 0)
    }
}

extension GraphicsContext {
    func drawSampledPrimitiveShadow(_ path: Path, shading: Shading, style: FillStyle) -> Bool {
        guard recording == nil, !drawingBackend.hasExtendedFilterInput,
              let shadow = storage.state.pointee.style as? RBDisplayList.ShadowStyle, shadow.next == nil,
              shadow.options.isEmpty, shadow.filterOptions.isEmpty,
              shadow.blendMode == .normal,
              shadow.radius.isFinite, shadow.radius > 0,
              shadow.offset.x.isFinite, shadow.offset.y.isFinite,
              RBDisplayList.Style.isFiniteInvertible(shadow.transform),
              blendMode == .normal, colorFormat == .rgba8Unorm,
              RBDrawingStateGetDefaultColorSpace(storage.state) == .sRGB,
              storage.state.pointee.maskTexture == nil,
              storage.state.pointee.clipScissorRect == nil,
              !hasRecordedClips, !style.isEOFilled, style.isAntialiased,
              opacity.isFinite, opacity > 0, opacity <= 1,
              RBDisplayList.Style.isFiniteInvertible(transform),
              RBDisplayList.Style.isFiniteInvertible(viewTransform),
              case let .color(color)? = shading.singleProperty,
              var source = FilledPrimitive(path: path, color: color.resolve(in: environment)),
              source.aspect != 1 else { return false }
        if let clip = shadow.clip {
            // A hard rectangular output clip covering the entire receiver
            // does not change either item in the shadow group. Keep that
            // clip on the recorded Style while using the same raster basis
            // as the otherwise identical unclipped group.
            guard clip.isRectangular else { return false }
            let pixels = viewTransform.concatenating(RBAffineTransform.clipToPixels(in: viewport))
            var node: RBDisplayList.ClipNode? = clip
            while let current = node {
                guard let primitive = current.clip as? RBDisplayList.GenericClip<RBCoverage.Primitive>,
                      primitive.mode == 0, primitive.alpha == 1,
                      primitive.coverage.rectangular(transform:
                        (RBAffineTransform(primitive.transform) * RBAffineTransform(pixels)).cgAffineTransform)
                else { return false }
                node = current.next
            }
            guard clip.bounds.applying(pixels).cgRect.integral.intersectionBounds(viewport) == viewport else {
                return false
            }
        } else if shadow.hasClip {
            return false
        }
        source.isAntialiased = true
        let groupOpacity = Float(Float16(Float(opacity)))
        guard groupOpacity > 0 else { return false }
        // Once selected, an encoding failure must not replay the source.
        // A shadow already written to the destination survives a failed foreground.
        let bounds = path.boundingBoxOfPath
        if groupOpacity == 1 {
            let result = encodeShadowPair(source, bounds: bounds, shadow: shadow, in: self)
            recordShadowPair(result, bounds: bounds, shadow: shadow)
            return true
        }
        guard var group = makeLayerContext(pixelExtent: viewport) else { return true }
        group.transform = transform
        guard encodeShadowPair(source, bounds: bounds, shadow: shadow, in: group) == .complete,
              let copy = beginRenderPass(enableStencil: false) else {
            contentBoundsState.hasFailedPaint = true
            return true
        }
        let frame = CGRect(origin: -contentOffset, size: viewport.size / contentScaleFactor)
        var receiver = self
        receiver.transform = .identity
        let copied = receiver.encodeDrawTextureCommand(renderPass: copy, texture: group.backdrop,
            frame: frame, transform: .identity, textureFrame: group.viewport,
            blendState: .opaque, color: .white)
        copy.end()
        guard copied, let output = beginRenderPassBackdropTarget() else {
            contentBoundsState.hasFailedPaint = true
            return true
        }
        let encoded = drawingBackend.encodePrimitiveGroup(renderPass: output, opacity: groupOpacity)
        output.end()
        if let reset = beginRenderPass(enableStencil: false) { reset.end() }
        if encoded { recordContentBounds(bounds) }
        else { contentBoundsState.hasFailedPaint = true }
        return true
    }

    func recordShadowPair(_ result: ShadowPairResult, bounds: CGRect, shadow: RBDisplayList.ShadowStyle) {
        switch result {
        case .complete:
            recordContentBounds(bounds)
        case .shadowOnly:
            let local = bounds.applying(transform).intersectionBounds(deviceClipBoundingRect)
                .applying(shadow.transform.inverted())
            let ink = RBDisplayList.Style.outset(local, by: shadow.radius * 2.8, offset: shadow.offset)
            var metadata = self
            metadata.copyOnWrite()
            metadata.storage.state.pointee.style = nil
            metadata.transform = shadow.transform
            metadata.recordContentBounds(ink)
        case .failed:
            contentBoundsState.hasFailedPaint = true
        }
    }

    enum ShadowPairResult {
        case failed
        case shadowOnly
        case complete
    }

    private func encodeShadowPair(_ source: FilledPrimitive, bounds: CGRect,
                                 shadow: RBDisplayList.ShadowStyle,
                                 in destination: GraphicsContext) -> ShadowPairResult {
        let worldToPixels = destination.viewTransform.concatenating(
            RBAffineTransform.clipToPixels(in: destination.viewport))
        let offset = CGPoint(
            x: shadow.transform.a * shadow.offset.x + shadow.transform.c * shadow.offset.y,
            y: shadow.transform.b * shadow.offset.x + shadow.transform.d * shadow.offset.y)
        let pixelOffset = CGPoint(x: worldToPixels.a * offset.x + worldToPixels.c * offset.y,
                                  y: worldToPixels.b * offset.x + worldToPixels.d * offset.y)
        guard var input = destination.makeLayerContext(pixelExtent:
            destination.viewport.offsetBy(dx: -pixelOffset.x, dy: -pixelOffset.y)) else { return .failed }
        input.transform = transform
        input.opacity = 1
        input.blendMode = .normal
        let inputStyle = RBDisplayList.FilterStyle(builder: input.storage.destinationList.builder,
            filter: RBFilter.GaussianBlur(radius: shadow.radius, options: []),
            transform: shadow.transform, hasClip: false, filterOptions: shadow.filterOptions)
        input.storage.state.pointee.installPreparedStyle(inputStyle)
        func drawInput(_ context: GraphicsContext) {
            guard let pass = context.beginRenderPass(enableStencil: false) else { return }
            let encoded = context.encodePrimitive(renderPass: pass, primitive: source,
                transform: transform, blendState: .opaque, mayDiscardAlpha: false).succeeded
            pass.end()
            guard encoded, context.drawSource(coverage: .primitive(source)) else { return }
            context.recordContentBounds(bounds)
        }
        if !input.drawWithExtendedFilterInput(bounds: bounds,
            // This closure encodes an already resolved Primitive and
            // requires a raster backend, not a recording context.
            minimumScale: 0, preparesStyle: false, content: drawInput) {
            drawInput(input)
        }
        input.finish()
        guard input.contentBoundsState.hasFilterInput else { return .failed }
        let matrix = shadowColorMatrix(shadow)
        var receiver = destination
        receiver.transform = .identity
        guard let shadowPass = receiver.beginRenderPass(viewport: receiver.viewport,
            renderTarget: receiver.backdrop, loadAction: .load, clearColor: .clear,
            useStencil: false, useMSAA: false) else { return .failed }
        let frame = CGRect(origin: -receiver.contentOffset,
                           size: receiver.viewport.size / receiver.contentScaleFactor)
        let shadowEncoded = receiver.encodeColorMatrixFilter(renderPass: shadowPass,
            frame: frame, texture: input.backdrop, textureFrame: input.viewport,
            colorMatrix: matrix, blendState: .premultipliedAlphaBlend, color: .white)
        shadowPass.end()
        guard shadowEncoded else { return .failed }
        // The foreground keeps the receiving layer's raster basis.
        // Copying the expanded filter source changes its edge coverage.
        guard let pass = destination.beginRenderPass(viewport: destination.viewport,
            renderTarget: destination.backdrop, loadAction: .load, clearColor: .clear,
            useStencil: false, useMSAA: false) else {
            return .shadowOnly
        }
        let encoded = destination.encodePrimitive(renderPass: pass, primitive: source,
            transform: transform, blendState: .premultipliedAlphaBlend).succeeded
        pass.end()
        return encoded ? .complete : .shadowOnly
    }
}
