//
//  File: GraphicsContext+Fill.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

extension GraphicsContext {
    // Item-local paint already has its geometry compensation. Executing it
    // must not republish that paint into the frontend's shared preparation.
    func drawPreparedFill(_ path: Path, shading: Shading, style: FillStyle, source: RBShape? = nil) {
        if shading.properties.isEmpty { return }
        if recording != nil, record(bounds: path.boundingBoxOfPath,
                                    .fill(path, shading, style), source: source) {
            return
        }
        drawingBackend.device.withQueueContext {
            drawPreparedFillOnDevice(path, shading: shading, style: style)
        }
    }

    // Immediate and replayed fallback fills share the prepared-image/cache
    // lifetime boundary with task execution, including deferred encoder work.
    private func drawPreparedFillOnDevice(_ path: Path, shading: Shading, style: FillStyle) {
        if case let .backdrop(color) = shading.properties.first {
            drawBackdrop(color, coverage: .fill(path, style), bounds: path.boundingBoxOfPath)
            return
        }
        if let filter = storage.state.pointee.style,
           filter is RBDisplayList.ColorMatrixStyle || filter is RBDisplayList.CustomEffectStyle,
           RBCoverage.Primitive(path: path) != nil, case .color? = shading.singleProperty {
            // A sampled effect owns the input bounds for its layer and
            // position globals. A supplied matrix chain also needs the
            // complete input before the receiver selects its working format.
            let matrix = filter is RBDisplayList.ColorMatrixStyle
            let effect = filter as? RBDisplayList.CustomEffectStyle
            let prepare = blendMode == .normal &&
                (effect?.canPrepareEffect == true || matrix && drawingBackend.usesSuppliedColorFormat)
            if drawWithPreparedStyle(includingColorMatrix: matrix,
                                     preparesFilteredPaint: prepare,
                                     content: { $0.drawPreparedFill(path, shading: shading, style: style) }) {
                return
            }
        }
        let image = RBFill.Image.recording(shading)
        if let image, drawWithTiledImageFilter(image, content: {
            $0.drawPreparedFill(path, shading: shading, style: style)
        }) { return }
        if drawCustomRoot(path, shading: shading, style: style) { return }
        if drawPathRoot(path, shading: shading, style: style) { return }
        if let image, drawImageRoot(path, paint: image, style: style) { return }
        if drawClippedCustomFill(path, shading: shading, style: style) { return }
        if drawThresholdLayer(path, shading: shading, fillStyle: style) { return }
        finish()
        if isSourceBoundsOutsideDestination(path.boundingBoxOfPath) {
            recordContentBounds(path.boundingBoxOfPath)
            return
        }
        if drawWithGradientColorFunctions(shading: shading, content: {
            $0.fill(path, with: $1, style: style)
        }) { return }
        if drawWithSolidColorFunctions(path: path, shading: shading, content: { output, paint, coverage in
            if let coverage {
                output.drawStencilFill(path, shading: paint, style: style, sourceCoverage: coverage)
            } else {
                output.fill(path, with: paint, style: style)
            }
        }) { return }
        // The direct analytic group cannot represent a captured mask or
        // a hard subpixel edge. Prepare both paints before applying the
        // captured clip and keep the unmasked smooth path independent.
        if !drawingBackend.hasExtendedFilterInput,
           let shadow = storage.state.pointee.style as? RBDisplayList.ShadowStyle,
           shadow.next == nil, shadow.options.isEmpty, shadow.filterOptions.isEmpty,
           shadow.blendMode == .normal, shadow.radius.isFinite, shadow.radius > 0,
           shadow.clip != nil || !style.isAntialiased,
           shadow.clip?.canReceivePrimitiveShadow != false,
           storage.state.pointee.clip == nil, blendMode == .normal, opacity == 1,
           case .rect = path.storage, !style.isEOFilled, case .color? = shading.singleProperty,
           drawWithPreparedStyle(preparesFilteredPaint: true, content: {
               $0.drawPreparedFill(path, shading: shading, style: style)
           }) { return }
        if drawSampledPrimitiveShadow(path, shading: shading, style: style) { return }
        let shadowPrimitive = analyticShadowPrimitive(path, shading: shading, style: style)
        if let shadowPrimitive, let shadow = storage.state.pointee.style as? RBDisplayList.ShadowStyle,
           let group = PrimitiveShadowGroup(source: shadowPrimitive, context: self) {
            // Both paints have analytic coverage. Their vertices and opacity
            // composite belong to the receiving viewport.
            recordShadowPair(group.draw(in: self), bounds: path.boundingBoxOfPath, shadow: shadow)
            return
        }
        if storage.state.pointee.style != nil,
            drawWithExtendedFilterInput(
                bounds: path.boundingBoxOfPath,
                minimumScale: style.isAntialiased ? 0 : 1,
                content: { $0.fill(path, with: shading, style: style) })
        {
            return
        }
        guard prepareColorFilterInput() else { return }

        // Keep the retained rectangle's original edges through Gaussian
        // input preparation. Rebuilding it as a Float plane here would
        // discard the coverage selected before the filter was installed.
        if drawingBackend.hasExtendedFilterInput,
           case .rect = path.storage, RBShape.usesPathCoverage(path),
           storage.state.pointee.style is RBDisplayList.FilterStyle<RBFilter.GaussianBlur>,
           case let .color(color)? = shading.singleProperty {
            let source = RenderBackend.PathSource(coverage: .init(path: path, style: style),
                color: RecordedColor(color.resolveHDR(in: environment)))
            switch drawingBackend.renderPathSource(source.coverage, color: source.color,
                                                   coordinates: drawingCoordinates) {
            case .failed:
                contentBoundsState.hasFailedPaint = true
                return
            case .encoded:
                guard drawSource(coverage: .fill(path, style), pathSource: source,
                                 colorOperations: shading.supportsColorOperations,
                                 colorInput: shading.resolvedColorInput) else { return }
                recordContentBounds(path.boundingBoxOfPath, transparent: isTransparentNormalSource(shading))
                return
            case .empty: return
            case .unsupported: break
            }
        }
        if drawPrimitiveRoot(path, shading: shading, style: style) { return }

        if let plane = SolidColorPlane(path: path, shading: shading, style: style, context: self) {
            guard plane.draw(in: self) else { return }
            recordContentBounds(path.boundingBoxOfPath,
                                transparent: plane.primitive.color.w == 0)
            return
        }

        if let primitive = shadowPrimitive {
            guard let renderPass = beginRenderPass(enableStencil: false, enableMSAA: false) else { return }
            let result = encodePrimitive(renderPass: renderPass, primitive: primitive, transform: transform)
            renderPass.end()
            if result == .failed { return }
            if result.succeeded {
                let alpha = primitive.color.w
                let color = alpha == 0 ? SIMD4<Float>.zero : SIMD4(
                    primitive.color.x / alpha, primitive.color.y / alpha, primitive.color.z / alpha, alpha)
                guard drawSource(primitive: primitive, colorOperations: true, colorInput: color) else { return }
                recordContentBounds(path.boundingBoxOfPath)
                return
            }
        }

        if drawHardShaderEllipse(path, shading: shading, style: style) { return }
        // Path fallback stores a separate source before composition. Match
        // the task renderer's order so the store cannot clip an amplified
        // paint alpha before applying the item's opacity.
        if storage.state.pointee.style == nil, blendMode == .normal,
           opacity > 0, opacity < 1, case let .resolved(resolved) = shading.storage,
           let paint = resolved.applyingFillOpacity(Float16(opacity)) {
            var drawing = self
            drawing.opacity = 1
            drawing.drawPathCoverage(path, shading: Shading(storage: .resolved(paint)), style: style)
        } else {
            drawPathCoverage(path, shading: shading, style: style)
        }
    }

    private func drawClippedCustomFill(_ path: Path, shading: Shading, style: FillStyle) -> Bool {
        // Geometry reduction retains its paint basis independently. Consume
        // the resulting coverage before rebuilding only the retained clips.
        if storage.state.pointee.style == nil, blendMode == .normal,
           opacity.isFinite, (0...1).contains(opacity), colorFormat == .rgba8Unorm,
           RBDrawingStateGetDefaultColorSpace(storage.state) == .sRGB,
           RBDisplayList.Style.isFiniteInvertible(transform),
           RBDisplayList.Style.isFiniteInvertible(viewTransform),
           shading.properties.count == 1,
           var primitive = FilledPrimitive(path: path, color: Color.white.resolve(in: environment)),
           let custom = lineStrokeShader(shading) {
            primitive.isAntialiased = style.isAntialiased
            let shader = custom.resolve(self)
            let paintBounds = custom.bounds.isNull ? path.boundingBoxOfPath : custom.bounds
            let item = RBDisplayList.GenericItem(coverage: primitive.coverage,
                fill: RBFill.Custom(closure: shader.closure, bounds: RBRect(paintBounds),
                    flags: shader.options.contains(.dithersColor) ? 1 : 0),
                transform: transform, clip: storage.state.pointee.clip)
            item.simplify(using: storage.destinationList.builder)
            let bounds = item.coverage.bounds(transform: item.transform).cgRect
            if bounds.isEmpty { return true }
            guard var receiver = resolvingClips(item.clip, primitiveBounds: bounds) else { return true }
            receiver.transform = item.transform
            primitive.coverage = item.coverage
            let images = receiver.drawingBackend.prepareCustomImages(item.fill.closure)
            guard let pass = receiver.beginRenderPass(enableStencil: false, enableMSAA: false) else {
                return true
            }
            let result = receiver.encodeCustomShaderShadingCommand(
                renderPass: pass, shader: shader, preparedImages: images,
                boundingRect: paintBounds, stencil: .ignore, blendState: .opaque,
                primitive: primitive, customFill: item.fill)
            pass.end()
            if result == .failed { return true }
            if result.succeeded {
                let coverage = SourceCoverage.primitive(primitive, coversMesh: !style.isAntialiased)
                guard receiver.drawSource(coverage: coverage) else { return true }
                recordContentBounds(path.boundingBoxOfPath)
                return true
            }
        }
        // Custom paint and filters retain hard rectangular
        // clips as invocation scissors, scoped to this draw's copied state.
        if !style.isAntialiased, case .rect = path.storage,
           storage.state.pointee.maskTexture != nil,
           !recordedClips.isEmpty {
            let usesCustomPaint = shading.properties.contains {
                switch $0 {
                case .shader, .resolved(.shader): return true
                default: return false
                }
            }
            let usesCustomColor = storage.state.pointee.style is
                RBDisplayList.FilterStyle<RBFilter.Custom>
            let usesCustomEffect = storage.state.pointee.style is
                RBDisplayList.CustomEffectStyle
            if usesCustomPaint || usesCustomColor || usesCustomEffect {
                guard let context = resolvingClips(recordedClipValues, roundingRectangles: true) else {
                    return true
                }
                if context.storage.state.pointee.maskTexture == nil {
                    context.fill(path, with: shading, style: style)
                    return true
                }
            }
        }
        return false
    }

    // Retained shader inputs use analytic hard coverage even at a curved
    // boundary. An ellipse is a radial primitive with a separate x aspect.
    private func drawHardShaderEllipse(_ path: Path, shading: Shading, style: FillStyle) -> Bool {
        guard !style.isEOFilled, !style.isAntialiased, case .ellipse = path.storage,
              blendMode == .normal, RBDisplayList.Style.isFiniteInvertible(transform),
              drawingBackend.copiesLayerContents ||
                storage.state.pointee.style.map({
                    $0 is RBDisplayList.FilterStyle<RBFilter.Custom> || $0 is RBDisplayList.CustomEffectStyle
                }) == true,
              case let .color(color)? = shading.singleProperty,
              var primitive = FilledPrimitive(path: path, color: color.resolve(in: environment),
                                              colorSpace: renderTargets.colorSpace) else { return false }
        primitive.isAntialiased = false
        var input = self
        let cropped = storage.state.pointee.style != nil
        if cropped {
            let pixels = viewTransform.concatenating(RBAffineTransform.clipToPixels(in: viewport))
            let bounds = path.boundingBoxOfPath.applying(transform).intersectionBounds(deviceClipBoundingRect)
            let extent = bounds.applying(pixels).integral.insetBy(dx: -1, dy: -1)
            guard !bounds.isNull, !bounds.isEmpty,
                  [extent.minX, extent.minY, extent.width, extent.height].allSatisfy(\.isFinite),
                  extent.width > 0, extent.height > 0,
                  extent.width < CGFloat(Int32.max), extent.height < CGFloat(Int32.max)
            else { return false }
            guard var layer = makeLayerContext(pixelExtent: extent) else { return true }
            layer.transform = transform
            guard let clipped = layer.resolvingClips(recordedClipValues) else {
                if layer.contentBoundsState.hasFailedPaint { contentBoundsState.hasFailedPaint = true }
                return true
            }
            input = clipped
        }
        guard let pass = input.beginRenderPass(enableStencil: false, enableMSAA: false) else {
            contentBoundsState.hasFailedPaint = true
            return true
        }
        let result = input.encodePrimitive(renderPass: pass, primitive: primitive, transform: transform)
        pass.end()
        if result == .failed {
            contentBoundsState.hasFailedPaint = true
            return true
        }
        if result.succeeded {
            if cropped {
                guard input.applyMaskToSource(),
                      let output = beginRenderPass(enableStencil: false) else {
                    contentBoundsState.hasFailedPaint = true
                    return true
                }
                let copied = encodeDrawTextureCommand(renderPass: output, texture: input.sourceTexture,
                    frame: CGRect(origin: -input.contentOffset, size: input.viewport.size / contentScaleFactor),
                    transform: .identity, textureFrame: input.viewport, blendState: .opaque, color: .white)
                output.end()
                guard copied else { return true }
            }
            let alpha = primitive.color.w
            let color = alpha == 0 ? SIMD4<Float>.zero : SIMD4(
                primitive.color.x / alpha, primitive.color.y / alpha, primitive.color.z / alpha, alpha)
            guard drawSource(colorOperations: true, colorInput: color,
                             sourceBounds: path.boundingBoxOfPath.applying(transform)) else { return true }
            recordContentBounds(path.boundingBoxOfPath, transparent: alpha == 0)
            return true
        }
        return false
    }

    private func drawPathCoverage(_ path: Path, shading: Shading, style: FillStyle) {
        var primitiveItem: RBDisplayList.GenericItem<RBCoverage.Primitive, RBFill.Color>?
        let receiving: GraphicsContext?
        let receivesNormalizedMask = colorFormat == .rgba8Unorm ||
            (colorFormat == .bgra8Unorm && blendMode == .normal)
        if storage.state.pointee.style == nil, (blendMode == .normal || blendMode == .copy),
           opacity.isFinite, (0...1).contains(opacity),
           receivesNormalizedMask, !recordedClips.isEmpty,
           maskTexture !== deviceResources.defaultMaskTexture || storage.state.pointee.clipScissorRect != nil,
           RBDisplayList.Style.isFiniteInvertible(transform),
           case let .color(color)? = shading.singleProperty {
            var clips = recordedClipValues
            var bounds = path.boundingBoxOfPath.applying(transform)
            if RBDrawingStateGetDefaultColorSpace(storage.state) == .sRGB,
               var coverage = RBCoverage.Primitive(path: path) {
                coverage.mode = style.isAntialiased ? 0 : 1
                let item = RBDisplayList.GenericItem(
                    coverage: coverage,
                    fill: RBFill.Color(value: RecordedColor(color.resolveHDR(in: environment))),
                    transform: transform,
                    clip: RBDisplayList.CachedTransform(builder: storage.destinationList.builder)
                        .transformClip(storage.state.pointee.clip))
                item.simplify(using: storage.destinationList.builder)
                primitiveItem = item
                clips = item.clip?.values ?? []
                bounds = item.coverage.bounds(transform: item.transform).cgRect
            }
            var output: GraphicsContext?
            if let primitiveItem {
                output = resolvingClips(primitiveItem.clip, primitiveBounds: bounds)
            } else {
                output = resolvingClips(clips, primitiveBounds: bounds, solidFillCoverage: true)
            }
            // An absent receiver after clip preparation is not an
            // unclipped draw. Neither the primitive nor the stencil fallback
            // may submit this command against the original state.
            guard var output else { return }
            if let primitiveItem { output.transform = primitiveItem.transform }
            receiving = output
        } else { receiving = nil }
        let hasFiniteFillState = opacity.isFinite && (0...1).contains(opacity) &&
            RBDisplayList.Style.isFiniteInvertible(transform)
        let drawsUnmaskedFiniteFill = hasFiniteFillState &&
            ((storage.state.pointee.maskTexture == nil && recordedClips.isEmpty) || receiving != nil)
        let drawsNormalPrimitive = blendMode == .normal && drawsUnmaskedFiniteFill
        let drawsShadowPathSource: Bool
        if case .path = path.storage,
           let shadow = storage.state.pointee.style as? RBDisplayList.ShadowStyle, shadow.next == nil {
            // The outer group blend does not choose its Path input's coverage.
            drawsShadowPathSource = drawsUnmaskedFiniteFill
        } else {
            drawsShadowPathSource = false
        }
        let drawsDestructivePath = (blendMode == .copy || blendMode == .destinationIn) &&
            !hasFilters && drawsUnmaskedFiniteFill
        let drawsReplacementPrimitive = (blendMode == .copy || blendMode == .clear) &&
            !hasFilters && drawsUnmaskedFiniteFill && colorFormat == .rgba8Unorm
        let drawsHardReplacement = !style.isAntialiased && drawsReplacementPrimitive
        let drawsHardDestinationIn = !style.isAntialiased && blendMode == .destinationIn &&
            !hasFilters && drawsUnmaskedFiniteFill && colorFormat == .rgba8Unorm
        // A fill rule changes compound coverage, not a single known primitive.
        if needsSourceCoverage || drawsNormalPrimitive,
           (!hasFilters || drawsNormalPrimitive),
           (!style.isEOFilled || drawsNormalPrimitive || drawsDestructivePath || drawsReplacementPrimitive),
           (style.isAntialiased || drawsHardReplacement || drawsHardDestinationIn || drawsNormalPrimitive),
           (colorFormat == .rgba8Unorm || colorFormat == .rgba16Float || receiving != nil),
           RBDrawingStateGetDefaultColorSpace(storage.state) == .sRGB,
           case let .color(color)? = shading.singleProperty {
            let resolvedColor = primitiveItem?.fill.value.resolved ?? color.resolve(in: environment)
            if var primitive = FilledPrimitive(path: path, color: resolvedColor, colorSpace: renderTargets.colorSpace),
               primitive.aspect == 1 || drawsReplacementPrimitive || drawsNormalPrimitive ||
                (style.isAntialiased && drawsDestructivePath) {
                primitive.isAntialiased = style.isAntialiased
                if let primitiveItem { primitive.coverage = primitiveItem.coverage }
                guard let pass = (receiving ?? self).beginRenderPass(enableStencil: false, enableMSAA: false) else { return }
                let result = encodePrimitive(
                    renderPass: pass, primitive: primitive,
                    transform: primitiveItem?.transform ?? transform,
                    blendState: .opaque, mayDiscardAlpha: false)
                pass.end()
                if result == .failed { return }
                if result.succeeded {
                    // Hard replacement and destination-in cover the expanded
                    // mesh, including transparent corners outside the shape.
                    guard (receiving ?? self).drawSource(coverage: .primitive(
                        primitive, coversMesh: drawsHardReplacement || drawsHardDestinationIn),
                        colorOperations: true,
                        colorInput: SIMD4(resolvedColor.red, resolvedColor.green,
                                          resolvedColor.blue, resolvedColor.opacity)) else { return }
                    recordContentBounds(path.boundingBoxOfPath)
                    return
                }
            }
        }
        if drawsNormalPrimitive || drawsReplacementPrimitive || drawsDestructivePath,
           !hasFilters, colorFormat == .rgba8Unorm,
           RBDrawingStateGetDefaultColorSpace(storage.state) == .sRGB,
           shading.properties.count == 1,
           var primitive = FilledPrimitive(path: path, color: Color.white.resolve(in: environment)),
           let image = lineStrokeImage(shading) {
            primitive.isAntialiased = style.isAntialiased
            guard let pass = beginRenderPass(enableStencil: false, enableMSAA: false) else { return }
            let result = encodeRepeatedImage(renderPass: pass, image: image.image,
                origin: image.origin, sourceRect: image.sourceRect, scale: image.scale,
                stencil: .ignore, blendState: .opaque, primitive: primitive, imagePaint: image.paint)
            pass.end()
            if result == .failed { return }
            if result.succeeded {
                guard drawSource(coverage: .primitive(primitive, coversMesh: !style.isAntialiased)) else { return }
                recordContentBounds(path.boundingBoxOfPath)
                return
            }
        }
        if drawsNormalPrimitive || drawsReplacementPrimitive,
           !hasFilters, colorFormat == .rgba8Unorm,
           RBDrawingStateGetDefaultColorSpace(storage.state) == .sRGB,
           shading.properties.count == 1,
           var primitive = FilledPrimitive(path: path, color: Color.white.resolve(in: environment)),
           let gradient = lineStrokeGradient(shading) {
            primitive.isAntialiased = style.isAntialiased
            guard let pass = beginRenderPass(enableStencil: false, enableMSAA: false) else { return }
            let result = encodeGradient(renderPass: pass, gradient: gradient.gradient,
                geometry: gradient.geometry, options: gradient.options, stencil: .ignore,
                blendState: .opaque, bounds: .null, primitive: primitive,
                constantColor: gradient.constantColor)
            pass.end()
            if result == .encoded {
                guard drawSource(coverage: .primitive(primitive, coversMesh: drawsHardReplacement),
                                 colorOperations: shading.supportsColorOperations,
                                 colorInput: shading.resolvedColorInput) else { return }
                recordContentBounds(path.boundingBoxOfPath)
            }
            if result != .unsupported { return }
        }
        let usesPathCoverage: Bool
        var usesGradientPathCoverage = false
        var gradientPlaneBounds: CGRect?
        var drawsPathCoverage = drawsNormalPrimitive || drawsDestructivePath ||
            drawsReplacementPrimitive || drawsShadowPathSource
        switch shading.properties.first {
        case .color?:
            usesPathCoverage = true
            if case .path = path.storage, blendMode == .normal,
               storage.state.pointee.style is RBDisplayList.FilterStyle<RBFilter.GaussianBlur>,
               storage.state.pointee.clip?.isRectangular == true,
               storage.state.pointee.clipScissorRect != nil, storage.state.pointee.maskTexture == nil {
                // The filter input applies its hard scissor before the blur.
                // The Path inside that scissor retains its analytic coverage.
                drawsPathCoverage = hasFiniteFillState
            }
        case .linearGradient?, .radialGradient?, .conicGradient?:
            usesGradientPathCoverage = true
            drawsPathCoverage = drawsNormalPrimitive || drawsReplacementPrimitive
            if case .path = path.storage { usesPathCoverage = drawsPathCoverage }
            else { usesPathCoverage = false }
        case let .gradient(_, geometry, _)?, let .resolved(.gradient(_, geometry, _))?,
             let .resolved(.fillGradient(_, geometry, _))?:
            switch geometry {
            case .axial, .radial, .radial2, .conic:
                usesGradientPathCoverage = true
                drawsPathCoverage = drawsNormalPrimitive || drawsReplacementPrimitive
                if case .path = path.storage { usesPathCoverage = drawsPathCoverage }
                else { usesPathCoverage = false }
            default: usesPathCoverage = false
            }
        default: usesPathCoverage = false
        }
        if drawsPathCoverage, (style.isAntialiased || usesGradientPathCoverage),
           (colorFormat == .rgba8Unorm || colorFormat == .rgba16Float),
           shading.properties.count == 1,
           usesPathCoverage {
            let clipToPixels = RBAffineTransform.clipToPixels(in: viewport)
            let pixels = transform.concatenating(viewTransform)
                .concatenating(clipToPixels)
            let clip = CGRect(origin: .zero, size: resolution)
            if let buffer = RBPathAccumulator.buffer(for: path, transform: pixels,
                                                      clip: clip) {
                if usesGradientPathCoverage {
                    let bounds = RBBounds(RBRect(buffer.bounds.intersectionBounds(clip)))
                    gradientPlaneBounds = CGRect(x: CGFloat(bounds.origin.x) - 1,
                                                 y: CGFloat(bounds.origin.y) - 1,
                                                 width: CGFloat(bounds.size.x) + 2,
                                                 height: CGFloat(bounds.size.y) + 2)
                }
                if style.isAntialiased {
                    var sourceShading: Shading?
                    if drawsShadowPathSource, case .color? = shading.properties.first {
                        let resolved = resolvedDrawingShading(shading, bounds: path.boundingBoxOfPath)
                        sourceShading = resolved
                        if case let .color(color)? = resolved.properties.first {
                            let source = RenderBackend.PathSource(coverage: .init(path: path, style: style),
                                color: RecordedColor(color.resolveHDR(in: environment)))
                            let result = drawingBackend.renderPathSource(
                                source.coverage, color: source.color, coordinates: drawingCoordinates)
                            if result == .failed {
                                contentBoundsState.hasFailedPaint = true
                                return
                            }
                            if result == .encoded {
                                guard drawSource(coverage: .fill(path, style), pathSource: source,
                                                 colorOperations: resolved.supportsColorOperations,
                                                 colorInput: resolved.resolvedColorInput) else { return }
                                recordContentBounds(path.boundingBoxOfPath, transparent: isTransparentNormalSource(resolved))
                                return
                            }
                        }
                    }
                    if let mask = RBPathMaskRenderer(context: self).renderCoverage(
                        buffer, style: style, inverse: false, opacity: 1) {
                        let resolved = sourceShading ?? resolvedDrawingShading(shading, bounds: path.boundingBoxOfPath)
                        var masked = self
                        masked.maskTexture = mask
                        let prepared = masked.prepareShadingForDrawing(resolved, bounds: path.boundingBoxOfPath)
                        guard let pass = (receiving ?? self).beginRenderPass(enableStencil: false) else { return }
                        let painted: Bool
                        if let plane = gradientPlaneBounds,
                           let gradient = lineStrokeGradient(resolved) {
                            painted = masked.encodeGradient(renderPass: pass, gradient: gradient.gradient,
                                geometry: gradient.geometry, options: gradient.options,
                                stencil: .ignore, blendState: .opaque, bounds: .null,
                                planeBounds: plane, constantColor: gradient.constantColor) == .encoded
                        } else {
                            painted = masked.encodeShadingBoxCommand(
                                renderPass: pass,
                                resolvedShading: prepared.shading,
                                preparedImages: prepared.images,
                                stencil: .ignore,
                                blendState: .opaque,
                                bounds: path.boundingBoxOfPath,
                                coversViewport: true)
                        }
                        pass.end()
                        guard painted, masked.applyMaskToSource() else { return }
                        guard (receiving ?? self).drawSource(coverage: .fill(path, style, mask: mask),
                                                             colorOperations: resolved.supportsColorOperations,
                                                             colorInput: resolved.resolvedColorInput) else { return }
                        recordContentBounds(path.boundingBoxOfPath,
                                            transparent: isTransparentNormalSource(resolved))
                        return
                    }
                    // This buffer covers a nonempty target. A missing mask
                    // means its pass failed after the coverage was selected.
                    contentBoundsState.hasFailedPaint = true
                    return
                }
            }
        }
        drawStencilFill(path, shading: shading, style: style, sourceCoverage: .fill(path, style),
                        gradientPlaneBounds: gradientPlaneBounds)
    }

    private func drawStencilFill(_ path: Path, shading: Shading, style: FillStyle,
                                 sourceCoverage: SourceCoverage, gradientPlaneBounds: CGRect? = nil) {
        var geometry: StencilPathFillGeometry?
        var resolvedShading: Shading?
        // Prepare geometry before resolving paint so empty fills keep their
        // evaluation boundary. Reuse both values if a source pass is still needed.
        if storage.state.pointee.style == nil, blendMode == .normal,
           opacity.isFinite, (0...1).contains(opacity), colorFormat == .rgba8Unorm,
           viewport.origin == .zero, viewport.size == resolution, !path.isEmpty {
            let prepared = pathGeometryScratch.makeGeometry(
                path: path,
                transform: transform.concatenating(viewTransform),
                viewport: viewport)
            geometry = prepared
            if prepared.vertices.count >= 3, !prepared.triangleIndices.isEmpty {
                let resolved = resolvedDrawingShading(shading, bounds: path.boundingBoxOfPath)
                resolvedShading = resolved
                if case let .color(color) = resolved.properties.first,
                   let constant = color.provider.as(ResolvedColorProvider.self),
                   [constant.color.linearRed, constant.color.linearGreen,
                    constant.color.linearBlue].allSatisfy({ (0...1).contains($0) }),
                   (0...1).contains(constant.color.opacity) {
                    if constant.color.opacity == 0 {
                        guard compositeTransparentSource() else {
                            contentBoundsState.hasFailedPaint = true
                            return
                        }
                        recordContentBounds(path.boundingBoxOfPath, transparent: true)
                        return
                    }
                    if !style.isEOFilled {
                        let result = drawSolidRoundedSource(
                            path: path, geometry: prepared, color: color,
                            antialiased: !environment.disableMSAA && style.isAntialiased)
                        switch result {
                        case .unsupported: break
                        case .empty: return
                        case .failed:
                            contentBoundsState.hasFailedPaint = true
                            return
                        case .encoded:
                            guard drawSource() else { return }
                            recordContentBounds(path.boundingBoxOfPath)
                            return
                        }
                    }
                }
            }
        }

        let isAntialiased = self.environment.disableMSAA == false && style.isAntialiased
        let resolved = resolvedShading ?? resolvedDrawingShading(shading, bounds: path.boundingBoxOfPath)
        let prepared = prepareShadingForDrawing(resolved, bounds: path.boundingBoxOfPath)
        let resolvesMesh: Bool = switch prepared.shading.singleProperty {
        case .meshGradient, .resolved(.meshGradient):
            isAntialiased && (colorFormat == .rgba8Unorm || colorFormat == .bgra8Unorm)
        default:
            false
        }
        let target: Texture
        if resolvesMesh {
            // Keep fractional mesh coverage until all samples have been
            // averaged. A fixed-point resolve can truncate half coverage.
            guard let floating = sourceTexture.device.makeTexture(descriptor: TextureDescriptor(
                textureType: .type2D, pixelFormat: .rgba16Float,
                width: sourceTexture.width, height: sourceTexture.height,
                usage: [.renderTarget, .sampled])) else {
                contentBoundsState.hasFailedPaint = true
                return
            }
            target = floating
        } else {
            target = sourceTexture
        }
        if let renderPass = beginRenderPass(enableStencil: true,
                                            enableMSAA: isAntialiased,
                                            target: target) {
            let encoded = if let geometry {
                drawingBackend.encodeStencilPathFillCommand(renderPass: renderPass,
                                                            geometry: geometry)
            } else {
                encodeStencilPathFillCommand(renderPass: renderPass,
                                             path: path)
            }
            if encoded {
                let stencil: _Stencil = style.isEOFilled ? .testEven : .testNonZero
                let shaderGeometryBounds: CGRect?
                if !style.isAntialiased, case .rect = path.storage {
                    shaderGeometryBounds = path.boundingBoxOfPath
                } else {
                    shaderGeometryBounds = nil
                }
                let painted: Bool
                if let plane = gradientPlaneBounds,
                   let gradient = lineStrokeGradient(resolved) {
                    painted = encodeGradient(renderPass: renderPass, gradient: gradient.gradient,
                        geometry: gradient.geometry, options: gradient.options,
                        stencil: stencil, blendState: .opaque, bounds: .null,
                        planeBounds: plane, constantColor: gradient.constantColor) == .encoded
                } else {
                    painted = encodeShadingBoxCommand(
                        renderPass: renderPass,
                        resolvedShading: prepared.shading,
                        preparedImages: prepared.images,
                        stencil: stencil,
                        blendState: .opaque,
                        bounds: path.boundingBoxOfPath,
                        shaderGeometryBounds: shaderGeometryBounds)
                }
                guard painted else {
                    renderPass.end()
                    return
                }
                if resolvesMesh {
                    renderPass.end()
                    // The copy owns the normalized store and the source
                    // scissor. No destination color participates in the copy.
                    guard let copy = beginRenderPass(enableStencil: false) else {
                        contentBoundsState.hasFailedPaint = true
                        return
                    }
                    let copied = drawingBackend.encodeBlendTexturesCommand(renderPass: copy,
                        source: target, backdrop: target, textureFrame: viewport,
                        blendMode: .copy, color: .white)
                    copy.end()
                    guard copied else {
                        contentBoundsState.hasFailedPaint = true
                        return
                    }
                } else {
                    guard drawingBackend.endSourcePass(renderPass, scissor: sourceScissorRect,
                                                       target: target) else { return }
                }
                var destination = self
                if case .resolved(.fillColor) = resolved.storage, case .rect = path.storage,
                   storage.state.pointee.style == nil, let clip = storage.state.pointee.clip {
                    let bounds = path.boundingBoxOfPath.applying(transform)
                    guard let clipped = resolvingClips(clip, primitiveBounds: bounds) else { return }
                    destination = clipped
                }
                guard destination.drawSource(coverage: sourceCoverage,
                                             colorOperations: resolved.supportsColorOperations,
                                             colorInput: resolved.resolvedColorInput) else { return }
                self.recordContentBounds(path.boundingBoxOfPath,
                                         transparent: isTransparentNormalSource(resolved))
            } else {
                renderPass.end()
            }
        }
    }

    private func compositeTransparentSource() -> Bool {
        // A zero source still requires full normal composition to normalize
        // hidden destination RGB and preserve quantization and target exchange.
        guard let pass = beginRenderPassCompositionTarget() else { return false }
        let encoded = drawingBackend.encodeZeroSourceCompositionCommand(renderPass: pass,
                                                         backdrop: backdrop,
                                                         textureFrame: viewport)
        pass.end()
        if encoded { renderTargets.switchCompositedToBackdrop() }
        return encoded
    }

    private func drawSolidRoundedSource(path: Path, geometry: StencilPathFillGeometry,
                                        color: Color, antialiased: Bool) -> RenderBackend.PaintResult {
        guard case let .roundedRect(shape) = path.storage, shape.style == .circular,
              let cornerSize = shape.radii.cornerSize else { return .unsupported }
        let width = cornerSize.width, height = cornerSize.height
        guard width.isFinite, height.isFinite, width > 0, height > 0,
              width <= shape.rect.width * 0.5, height <= shape.rect.height * 0.5,
              RBDisplayList.Style.isFiniteInvertible(transform.concatenating(viewTransform)),
              geometry.vertices.allSatisfy({ $0.0.isFinite && $0.1.isFinite }) else { return .unsupported }

        // A single convex contour needs coverage, not accumulated winding.
        // Keep the original fan and reject any opposing triangles introduced
        // by conversion to the uploaded vertex representation.
        var positive = false
        var negative = false
        for triangle in geometry.triangleIndices {
            let a = geometry.vertices[Int(triangle.0)]
            let b = geometry.vertices[Int(triangle.1)]
            let c = geometry.vertices[Int(triangle.2)]
            let cross = (Double(b.0) - Double(a.0)) * (Double(c.1) - Double(a.1))
                - (Double(b.1) - Double(a.1)) * (Double(c.0) - Double(a.0))
            positive = positive || cross > 0
            negative = negative || cross < 0
            if positive && negative { return .unsupported }
        }
        guard positive || negative else { return .unsupported }
        let color = Self.premultipliedVertexColor(color.backendColor(in: environment))
        let vertices = geometry.vertices.map {
            _Vertex(position: $0, texcoord: (0, 0), color: color)
        }
        // Keep per-sample color storage and resolve before normal composition.
        guard let vertexBuffer = makeBuffer(vertices),
              let indexBuffer = makeBuffer(geometry.triangleIndices),
              let pass = beginRenderPass(enableStencil: false, enableMSAA: antialiased) else { return .failed }
        defer { pass.end() }
        guard let state = drawingBackend.pipeline(for: pass, shader: .solidColor, blendState: .opaque),
              let depth = drawingBackend.depthStencilState(.ignore) else { return .failed }
        pass.encoder.setRenderPipelineState(state)
        pass.encoder.setDepthStencilState(depth)
        pass.encoder.setCullMode(.none)
        pass.encoder.setVertexBuffer(vertexBuffer.buffer, offset: vertexBuffer.offset, index: 0)
        pass.encoder.drawIndexed(indexCount: geometry.indexCount,
                                 indexType: .uint32,
                                 indexBuffer: indexBuffer.buffer,
                                 indexBufferOffset: indexBuffer.offset,
                                 instanceCount: 1,
                                 baseVertex: 0,
                                 baseInstance: 0)
        return drawingBackend.endSourcePass(pass, scissor: sourceScissorRect,
                                            target: sourceTexture) ? .encoded : .failed
    }
}

private extension GraphicsContext.ResolvedShading {
    func applyingFillOpacity(_ opacity: Float16) -> Self? {
        func adjusted(_ gradient: ResolvedGradient) -> ResolvedGradient {
            var gradient = gradient
            for index in gradient.stops.indices {
                let alpha = gradient.stops[index].color.opacity
                gradient.stops[index].color.opacity = Float(Float16(alpha) * opacity)
            }
            return gradient
        }
        switch self {
        case var .fillColor(paint):
            paint.value.components.w = Float(Float16(paint.value.components.w) * opacity)
            return .fillColor(paint)
        case let .gradient(gradient, geometry, options):
            return .gradient(adjusted(gradient), geometry, options)
        case let .fillGradient(gradient, geometry, options):
            return .fillGradient(adjusted(gradient), geometry, options)
        default:
            return nil
        }
    }
}
