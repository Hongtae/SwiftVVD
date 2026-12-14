//
//  File: GraphicsContext+Image.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

extension GraphicsContext {
    func rasterizeImage(size: CGSize, imageScale: CGFloat, prefersMask: Bool,
                        renderer: (inout GraphicsContext) -> Void) -> ImageTexture? {
        let pixels = CGSize(width: ceil(size.width * imageScale), height: ceil(size.height * imageScale))
        guard size.width > 0, size.height > 0,
              pixels.width.isFinite, pixels.height.isFinite,
              pixels.width >= 1, pixels.height >= 1,
              pixels.width < CGFloat(Int.max), pixels.height < CGFloat(Int.max) else { return nil }
        guard let queue = storage.inputs.resourceCommandQueue else { return nil }
        let viewport = CGRect(origin: .zero, size: pixels)
        let environment = EnvironmentValues()
        let inputs = DrawingInputs(sceneResources: sceneResources,
                                   viewport: viewport,
                                   contentScaleFactor: 1,
                                   resourceCommandQueue: queue,
                                   renderDevice: storage.inputs.renderDevice)
        let displayList = RBDisplayList(viewport: viewport)
        var drawing = GraphicsContext(recording: displayList,
                                      environment: environment,
                                      inputs: inputs)
        drawing.scaleBy(x: pixels.width / size.width, y: pixels.height / size.height)
        renderer(&drawing)
        return RenderBackend.rasterizeImage(displayList.moveContents(),
                                            inputs: inputs,
                                            environment: environment,
                                            commandQueue: queue,
                                            prefersMask: prefersMask)
    }

    func renderImage(size: CGSize, environment: EnvironmentValues? = nil,
                     options: RasterizationOptions? = nil,
                     renderer: (inout GraphicsContext) -> Void) -> ImageTexture? {
        let environment = environment ?? self.environment
        let scale = environment.displayScale
        let pixelSize = CGSize(width: ceil(size.width * scale), height: ceil(size.height * scale))
        guard scale.isFinite, scale > 0, pixelSize.width > 0, pixelSize.height > 0,
              Int32(exactly: pixelSize.width) != nil, Int32(exactly: pixelSize.height) != nil
        else { return nil }
        guard let queue = storage.inputs.resourceCommandQueue else { return nil }
        let viewport = CGRect(origin: .zero, size: pixelSize)
        let inputs = DrawingInputs(sceneResources: sceneResources,
                                   viewport: viewport,
                                   contentScaleFactor: scale,
                                   resourceCommandQueue: queue,
                                   renderDevice: storage.inputs.renderDevice)
        let displayList = RBDisplayList(viewport: viewport)
        displayList.builder.setProfile(.init(rawValue: 1))
        var recording = GraphicsContext(recording: displayList,
                                        environment: environment,
                                        inputs: inputs)
        recording.scaleBy(x: scale, y: scale)
        recording.clipBoundingRect = CGRect(origin: .zero, size: pixelSize / scale)
        renderer(&recording)
        let renderingInputs = DrawingInputs(sceneResources: sceneResources,
                                            viewport: viewport,
                                            contentScaleFactor: 1,
                                            resourceCommandQueue: queue,
                                            renderDevice: storage.inputs.renderDevice)
        return RenderBackend.rasterizeImage(displayList.moveContents(),
                                            inputs: renderingInputs,
                                            environment: environment,
                                            commandQueue: queue,
                                            prefersMask: false, options: options)
    }

    public struct ResolvedImage {
        var resolved: GraphicsImage
        public let baseline: CGFloat
        public var shading: Shading?

        public var size: CGSize { resolved.size }
        var texture: Texture? { resolved.texture }
    }

    public func resolve(_ image: Image) -> ResolvedImage {
        var inputs = ImageResolutionContext(environment: environment)
        inputs.options = []
        let resolved = image.provider.resolve(in: inputs, using: self)
        return ResolvedImage(resolved: resolved.image,
                             baseline: resolved.size.height - resolved.baselineOffset)
    }

    func resolveImageDrawing(_ image: Image) -> ImageDrawing {
        var inputs = ImageResolutionContext(environment: environment)
        inputs.options = []
        return ImageDrawing(image.provider.resolve(in: inputs, using: self))
    }

    public func draw(_ image: ResolvedImage, in rect: CGRect, style: FillStyle = FillStyle()) {
        draw(ImageDrawing(image), in: rect, style: style)
    }

    public func draw(_ image: ResolvedImage, at point: CGPoint, anchor: UnitPoint = .center) {
        draw(ImageDrawing(image), at: point, anchor: anchor)
    }

    func draw(_ image: ImageDrawing, in rect: CGRect, style: FillStyle = FillStyle(),
              preparedPaint: RBFill.Image? = nil) {
        if case .texture = image.image.contents {
            let colorOnly: Bool
            if let shading = image.shading {
                if case .color = shading.storage { colorOnly = true }
                else { colorOnly = false }
            } else { colorOnly = true }
            if colorOnly {
                storage.shared.shape.setRenderingMode(style: style, shapeDistance: storage.shapeDistance)
                let tint = image.tintColor(in: environment).float4
                let adjustsCoordinates = image.image.resizingInfo.map {
                    $0.mode == .tile || $0.capInsets != EdgeInsets()
                } ?? false
                let destination = adjustsCoordinates ? CGRect(
                    x: 0, y: 0,
                    width: CGFloat(Float(rect.width) / Float(image.size.width)),
                    height: CGFloat(Float(rect.height) / Float(image.size.height))) : nil
                // Shared paint is prepared even when this draw is culled or
                // has empty coverage. Later inherited paint uses its own state.
                storage.shared.fill.setImage(RBFill.Image(
                    image: image.image,
                    transform: RBFill.Image.imageTransform(image.image, in: rect),
                    tint: SIMD4(tint.0, tint.1, tint.2, tint.3),
                    usesImageAlpha: image.shading != nil, destinationRect: destination))
                storage.shared._fillStyle = nil
            }
        }
        if recording == nil, storage.state.pointee.style != nil,
           isSourceBoundsOutsideDestination(rect) { return }
        if let shading = image.shading, rect.width > 0, rect.height > 0 {
            switch shading.storage {
            case .color:
                break
            case _ where image.hasRasterSource || image.svg != nil:
                // General paint uses a clip layer; a concrete color can sample
                // image alpha directly without changing that coverage contract.
                var clipped = GraphicsContext(
                    storage: Storage(shared: storage.shared,
                                     state: RBDrawingStateInit(storage.state),
                                     inputs: storage.inputs,
                                     backend: storage.backend,
                                     stateSource: .copy))
                clipped.storage.environmentOverride = storage.environmentOverride
                clipped.storage.opacity = storage.opacity
                clipped.storage.blendMode = storage.blendMode
                clipped.storage.shapeDistance = storage.shapeDistance
                var mask = image
                mask.shading = nil
                let clipCount = clipped.recordedClips.count
                clipped.clipToLayer { layer in
                    // This child supplies the intrinsic image alpha. The receiving
                    // paint owns any clip captured by its filters.
                    layer.deviceClipBoundingRect = rect.applying(layer.transform)
                    layer.draw(mask, in: rect, style: style)
                }
                guard clipped.recordedClips.count > clipCount else { return }
                // General shading replaces the paint prepared by the image mask.
                let prepared = clipped.resolvedDrawingShading(shading, bounds: rect)
                let paint = clipped.storage.shared.setShading(prepared, in: clipped)
                clipped.draw(shading: paint, bounds: rect)
                return
            default:
                break
            }
        }
        if recording != nil {
            var image = image
            if case let .color(color)? = image.shading?.storage {
                image.shading = .color(Color(color.resolveHDR(in: environment)))
            }
            if record(bounds: rect, .image(image, rect, style)) { return }
        }
        if recording == nil, preparedPaint == nil, rect.width > 0, rect.height > 0,
           case .texture = image.image.contents,
           case let .fillImage(paint)? = storage.shared.fill.contents,
           drawImageRoot(Path(rect), paint: paint, style: style, imageRect: rect) { return }
        if image.hasRasterSource, image.image.interpolation == .low,
           drawWithSampledShadowInput(bounds: rect,
               minimumScale: style.isAntialiased ? 0.5 : 1,
               imageStyle: style,
               content: { $0.draw(image, in: rect, style: style) }) { return }
        if recording == nil, preparedPaint == nil, image.hasRasterSource,
           blendMode.mayDiscardAlpha,
           Float16(opacity) == 1 || canCompositeImagePrimitive(blendMode: blendMode),
           recordedClips.isEmpty,
           RBDrawingStateGetDefaultColorSpace(storage.state) == .sRGB,
           let colorStyle = storage.state.pointee.style as? RBDisplayList.ColorMatrixStyle,
           colorStyle.usesDefaultColorSpace,
           colorStyle.next == nil, colorStyle.clips.isEmpty,
           colorStyle.filterOptions.isEmpty, !colorStyle.isPremultipliedColorFilter,
           let function = colorStyle.colorMatrixFunction,
           case var .fillImage(paint)? = storage.shared.fill.contents {
            let matrix = function.colorMatrix(options: [])
            if matrix.filterIsAlphaMultiply {
                paint.appendAlphaColorFunction(matrix)
                var output = self
                output.copyOnWrite()
                output.storage.state.pointee.style = nil
                output.deviceClipBoundingRect = deviceClipBoundingRect
                    .intersectionBounds(colorStyle.clipBoundingRect)
                output.draw(image, in: rect, style: style, preparedPaint: paint)
                return
            }
        }
        switch drawCompositedImage(image, rect: rect, style: style, paint: preparedPaint) {
        case .unsupported:
            break
        case .encoded:
            recordContentBounds(rect)
            return
        case .failed:
            contentBoundsState.hasFailedPaint = true
            return
        case .empty:
            return
        }
        if storage.state.pointee.style != nil, drawWithExtendedFilterInput(
            bounds: rect,
            minimumScale: image.hasRasterSource && image.image.interpolation == .low
                ? max(style.isAntialiased ? 0 : 1, 0.5) : nil,
            content: { $0.draw(image, in: rect, style: style) }) {
            return
        }
        if let symbol = image.symbol, rect.width > 0, rect.height > 0 {
            if let replacement = image.symbolReplacementPresentation {
                drawSymbolReplacement(targetSymbol: symbol,
                                      targetImage: image,
                                      presentation: replacement,
                                      in: rect,
                                      style: style)
                return
            }
            draw(symbol, image: image, in: rect, style: style)
            return
        }
        if let svg = image.svg, rect.width > 0, rect.height > 0 {
            draw(svg,
                 shading: image.shading,
                 in: rect,
                 stretchesToFill: image.resizingMode == .stretch)
            return
        }
        if image.hasRasterSource, let format = image.pixelFormat, (rect.width > 0 && rect.height > 0) {
            if format == .rgba16Float && !preserveExtendedColor() { return }
            let drawing: GraphicsContext
            if recordedClips.isEmpty {
                drawing = self
            } else {
                guard let receiving = resolvingClips(storage.state.pointee.clip,
                    primitiveBounds: rect.applying(transform))
                else { return }
                drawing = receiving
            }

            guard let prepared = drawing.prepareImage(image, rect: rect, paint: preparedPaint) else {
                contentBoundsState.hasFailedPaint = true
                return
            }
            if let renderPass = drawing.beginRenderPass(enableStencil: false) {
                // Hard and smooth images share the prepared paint coordinates.
                let result = drawing.encodeImagePrimitive(
                    renderPass: renderPass,
                    image: image,
                    source: prepared,
                    rect: rect,
                    style: style,
                    color: preparedPaint.map {
                        let tint = $0.prepareTint(in: drawing.renderTargets.colorSpace)
                        return BackendColor(tint.x, tint.y, tint.z, tint.w)
                    } ?? image.premultipliedTintColor(in: environment,
                        colorSpace: drawing.renderTargets.colorSpace),
                    usesImageAlpha: preparedPaint?.usesImageAlpha)
                renderPass.end()
                guard result == .encoded else {
                    if result == .failed { contentBoundsState.hasFailedPaint = true }
                    return
                }
                let coverage: SourceCoverage
                if needsSourceCoverage, style.isAntialiased,
                   var primitive = FilledPrimitive(
                    path: Path(rect), color: .init(red: 1, green: 1, blue: 1)) {
                    primitive.rect = rect
                    primitive.isAntialiased = true
                    coverage = .primitive(primitive)
                } else {
                    coverage = .rectangles([rect], .identity)
                }
                guard drawing.drawSource(coverage: coverage,
                                         extendedColor: format == .rgba16Float) else { return }
                self.recordContentBounds(rect)
            }
        }
    }

    private func draw(
        _ symbol: ResolvedVectorSymbol,
        image: ImageDrawing,
        in rect: CGRect,
        style: FillStyle,
        opacityMultiplier: Double = 1
    ) {
        let viewport = symbol.viewport
        guard viewport.width > 0, viewport.height > 0 else { return }
        let scaleX: CGFloat
        let scaleY: CGFloat
        let configured: Bool
        let flipped: Bool
        if case let .vectorGlyph(contents) = image.image.contents {
            configured = contents.animator != nil
            flipped = contents.flipsRightToLeft
        } else {
            configured = false
            flipped = false
        }
        if configured {
            guard image.size.width > 0, image.size.height > 0 else { return }
            scaleX = symbol.intrinsicScale * rect.width / image.size.width
            scaleY = symbol.intrinsicScale * rect.height / image.size.height
        } else if image.resizingMode == .stretch {
            scaleX = rect.width / viewport.width
            scaleY = rect.height / viewport.height
        } else {
            let scale = min(
                rect.width / viewport.width,
                rect.height / viewport.height
            )
            scaleX = scale
            scaleY = scale
        }
        var transform = CGAffineTransform(
            a: scaleX,
            b: 0,
            c: 0,
            d: scaleY,
            tx: configured ? rect.minX : rect.midX - viewport.midX * scaleX,
            ty: configured ? rect.minY : rect.midY - viewport.midY * scaleY
        )
        if flipped {
            transform.a = -transform.a
            transform.tx = rect.minX + rect.maxX - transform.tx
        }
        let layers: [RBSymbol.Presentation.Layer]?
        if case let .vectorGlyph(contents) = image.resolved.image.contents {
            layers = contents.animator?.presentation.symbols.first?.layers
        } else {
            layers = nil
        }
        let drawingLayers = layers?.map(\.glyphLayer.catalogLayer) ?? symbol.layers
        for (index, layer) in drawingLayers.enumerated() where layer.opacity > 0 {
            let effectOpacity = image.symbolLayerOpacities.flatMap { opacities in
                opacities.indices.contains(layer.effectLevel)
                    ? opacities[layer.effectLevel]
                    : nil
            } ?? 1
            let replacementOpacity = image.symbolReplacementLayerOpacities.flatMap {
                opacities in
                opacities.indices.contains(layer.replacementLevel)
                    ? opacities[layer.replacementLevel]
                    : nil
            } ?? 1
            let variableColorOpacity = layer.variableColorLevel.flatMap { level in
                image.symbolVariableColorOpacities.flatMap { opacities in
                    opacities.indices.contains(level) ? opacities[level] : nil
                }
            } ?? 1
            var presentationOpacity = effectOpacity * replacementOpacity *
                variableColorOpacity *
                (image.symbolDrawFallbackOpacity ?? 1)
            if let draw = layer.draw,
               draw.guides.isEmpty,
               let progresses = image.symbolDrawFallbackProgresses,
               progresses.indices.contains(draw.motionGroup) {
                presentationOpacity *= min(
                    max(progresses[draw.motionGroup], 0),
                    1
                )
            }
            guard presentationOpacity > 0 else { continue }
            let layerOpacity = layer.opacity * Double(layers?[index].alpha ?? 1) * presentationOpacity *
                opacityMultiplier
            let layerPath = layer.path.applying(transform)
            let shading: Shading
            if let override = image.shading { shading = override }
            else if let renderedLayer = layers?[index].glyphLayer {
                if renderedLayer.style == 9, let color = layer.color { shading = .color(Color(color)) }
                else { shading = symbolShading(for: renderedLayer.styleColorIndex ?? 0) }
            } else { shading = symbolShading(for: layer.semanticLevel) }
            let fillStyle = FillStyle(
                eoFill: layer.isEOFilled || style.isEOFilled,
                antialiased: style.isAntialiased
            )
            if let draw = layer.draw, !draw.guides.isEmpty {
                if let intervalGroups = image.symbolDrawPathIntervals,
                   intervalGroups.indices.contains(draw.motionGroup) {
                    let intervals = intervalGroups[draw.motionGroup]
                    if !intervals.contains(where: {
                        $0.from <= 0 && $0.to >= 1
                    }) {
                        for interval in intervals where interval.to > interval.from {
                            let revealPath = draw.clipPath(
                                from: interval.from,
                                to: interval.to
                            ).applying(transform)
                            guard !revealPath.isEmpty else { continue }
                            var context = self
                            context.opacity *= layerOpacity
                            context.clip(to: revealPath)
                            context.fill(
                                layerPath,
                                with: shading,
                                style: fillStyle
                            )
                        }
                        continue
                    }
                } else if let progresses = image.symbolDrawProgresses,
                          progresses.indices.contains(draw.motionGroup) {
                    let progress = min(
                        max(progresses[draw.motionGroup], 0),
                        1
                    )
                    guard progress > 0 else { continue }
                    if progress < 1 {
                        let revealPath = draw.clipPath(
                            progress: progress,
                            reversed: image.symbolDrawsReversed
                        ).applying(transform)
                        guard !revealPath.isEmpty else { continue }
                        let boundaryOpacities = draw.clipBoundaryOpacities(
                            progress: progress,
                            reversed: image.symbolDrawsReversed
                        )
                        if boundaryOpacities.completion > 0 {
                            var completionContext = self
                            completionContext.opacity *= layerOpacity *
                                boundaryOpacities.completion
                            completionContext.clip(
                                to: revealPath,
                                options: .inverse
                            )
                            completionContext.fill(
                                layerPath,
                                with: shading,
                                style: fillStyle
                            )
                        }
                        guard boundaryOpacities.reveal > 0 else { continue }
                        var revealContext = self
                        revealContext.opacity *= layerOpacity *
                            boundaryOpacities.reveal
                        revealContext.clip(to: revealPath)
                        revealContext.fill(
                            layerPath,
                            with: shading,
                            style: fillStyle
                        )
                        continue
                    }
                }
            }
            var context = self
            context.opacity *= layerOpacity
            context.fill(
                layerPath,
                with: shading,
                style: fillStyle
            )
        }
    }

    private func drawSymbolReplacement(
        targetSymbol _: ResolvedVectorSymbol,
        targetImage _: ImageDrawing,
        presentation: ImageDrawing.SymbolReplacementPresentation,
        in rect: CGRect,
        style: FillStyle
    ) {
        for symbolPresentation in presentation.symbols.reversed() {
            guard let symbol = symbolPresentation.image.symbol else {
                preconditionFailure(
                    "A symbol replacement presentation requires symbol input."
                )
            }
            for (level, values) in
                symbolPresentation.levels.enumerated()
                where values.opacity > 0 {
                var image = symbolPresentation.image
                image.symbolReplacementPresentation = nil
                image.symbolReplacementLayerOpacities = replacementLayerMask(
                    for: symbol,
                    level: level,
                    isLayered: symbolPresentation.isLayered
                )
                if let progresses = symbolPresentation.drawProgresses {
                    image.symbolDrawProgresses = progresses
                    image.symbolDrawFallbackProgresses = progresses
                }
                draw(symbol,
                     image: image,
                     in: centeredScaledRect(rect, scale: values.scale),
                     style: style,
                     opacityMultiplier: values.opacity)
            }
        }
    }

    private func replacementLayerMask(
        for symbol: ResolvedVectorSymbol,
        level: Int,
        isLayered: Bool
    ) -> [Double]? {
        guard isLayered else { return nil }
        let count = max(symbol.replacementLevelCount, 1)
        guard level < count else { return nil }
        var opacities = [Double](repeating: 0, count: count)
        opacities[level] = 1
        return opacities
    }

    private func centeredScaledRect(
        _ rect: CGRect,
        scale: CGFloat
    ) -> CGRect {
        CGRect(x: rect.midX - rect.width * scale * 0.5,
               y: rect.midY - rect.height * scale * 0.5,
               width: rect.width * scale,
               height: rect.height * scale)
    }

    private func symbolShading(for semanticLevel: Int) -> Shading {
        let level = UInt32(clamping: max(semanticLevel, 0))
        let style = HierarchicalShapeStyle(id: min(level, 4))
        var shape = _ShapeStyle_Shape(
            operation: .fallbackColor(level: 0),
            environment: environment
        )
        style._apply(to: &shape)
        return shape.resolvedShading ?? .style(ForegroundStyle())
    }

    public func draw(_ svg: SVG, in rect: CGRect) {
        draw(svg, shading: nil, in: rect, stretchesToFill: false)
    }

    public func draw(_ layer: SVG.Layer) {
        draw(layer, opacity: layer.opacity, applying: .identity, shading: nil)
    }

    private func draw(_ svg: SVG,
                      shading: Shading?,
                      in rect: CGRect,
                      stretchesToFill: Bool
    ) {
        guard svg.viewBox.width > 0, svg.viewBox.height > 0,
              rect.width > 0, rect.height > 0 else {
            return
        }
        let scaleX: CGFloat
        let scaleY: CGFloat
        if stretchesToFill {
            scaleX = rect.width / svg.viewBox.width
            scaleY = rect.height / svg.viewBox.height
        } else {
            let scale = min(rect.width / svg.viewBox.width,
                            rect.height / svg.viewBox.height)
            scaleX = scale
            scaleY = scale
        }
        let viewportTransform = CGAffineTransform(
            a: scaleX,
            b: 0,
            c: 0,
            d: scaleY,
            tx: rect.midX - svg.viewBox.midX * scaleX,
            ty: rect.midY - svg.viewBox.midY * scaleY
        )
        let imageBounds = svg.viewBox.applying(viewportTransform)
        func drawContents(in image: inout GraphicsContext) {
            image.clip(to: Path(imageBounds))
            image.environment = environment
            image.draw(svg.drawings, layers: svg.layers, applying: viewportTransform, shading: shading)
        }
        if opacity != 1 || hasFilters || blendMode != .normal {
            drawLayer(content: drawContents)
        } else {
            var image = self
            drawContents(in: &image)
        }
    }

    private func draw(_ drawings: [SVG.Drawing], layers: [SVG.Layer], applying transform: CGAffineTransform,
                      shading: Shading?) {
        for drawing in drawings {
            switch drawing {
            case let .layer(index, opacity):
                draw(layers[index], opacity: opacity, applying: transform, shading: shading)
            case let .group(opacity, children):
                guard opacity > 0 else { continue }
                var group = self
                group.opacity *= opacity
                group.drawLayer { child in
                    child.environment = environment
                    child.draw(children, layers: layers, applying: transform, shading: shading)
                }
            }
        }
    }

    private func draw(_ layer: SVG.Layer, opacity: Double,
                      applying outerTransform: CGAffineTransform,
                      shading override: Shading?
    ) {
        guard opacity > 0 else { return }
        let transform = layer.transform.concatenating(outerTransform)
        var layerContext = self
        layerContext.opacity *= opacity

        if layer.styles.count > 1 && (layerContext.opacity != 1 || hasFilters || blendMode != .normal) {
            layerContext.drawLayer { child in
                child.environment = environment
                child.draw(layer.styles, path: layer.path, applying: transform, shading: override)
            }
        } else {
            if layerContext.storage !== storage { layerContext.environment = environment }
            layerContext.draw(layer.styles, path: layer.path, applying: transform, shading: override)
        }
    }

    private func draw(_ styles: [SVG.Style], path: Path, applying transform: CGAffineTransform,
                      shading override: Shading?) {
        for style in styles {
            switch style {
            case let .fill(paint, fillStyle, opacity):
                guard opacity > 0 else { continue }
                var context = self
                context.opacity *= opacity
                context.fill(
                    path.applying(transform),
                    with: override ?? svgShading(for: paint),
                    style: fillStyle
                )

            case let .stroke(paint, strokeStyle, opacity):
                guard opacity > 0, strokeStyle.lineWidth > 0 else { continue }
                var context = self
                context.opacity *= opacity
                let outline = path
                    .strokedPath(strokeStyle)
                    .applying(transform)
                context.fill(
                    outline,
                    with: override ?? svgShading(for: paint)
                )
            }
        }
    }

    private func svgShading(for paint: SVG.Paint) -> Shading {
        switch paint {
        case let .color(color):
            return .color(color)
        case .currentColor, .foregroundStyle:
            return symbolShading(for: 0)
        case .backgroundStyle:
            guard let style = environment.backgroundStyle else {
                return .style(BackgroundStyle())
            }
            var shape = _ShapeStyle_Shape(
                operation: .fallbackColor(level: 0),
                environment: environment
            )
            style._apply(to: &shape)
            return shape.resolvedShading ?? .style(BackgroundStyle())
        }
    }
    func draw(_ image: ImageDrawing, at point: CGPoint, anchor: UnitPoint = .center) {
        let size = image.size
        let x = point.x - anchor.x * size.width
        let y = point.y - anchor.y * size.height
        let rect = CGRect(x: x, y: y, width: size.width, height: size.height)
        return draw(image, in: rect, style: FillStyle())
    }
    public func draw(_ image: Image, in rect: CGRect, style: FillStyle = FillStyle()) {
        draw(resolve(image), in: rect, style: style)
    }
    public func draw(_ image: Image, at point: CGPoint, anchor: UnitPoint = .center) {
        draw(resolve(image), at: point, anchor: anchor)
    }

    @discardableResult
    func encodeImagePaint(renderPass: RenderCommandPass, image: RBFill.Image,
                          stencil: _Stencil, blendState: BlendState) -> Bool {
        if image.coordinateMode == 2 {
            return encodeRepeatedImage(renderPass: renderPass, image: image.image, origin: .zero,
                sourceRect: image.window.cgRect, scale: 1, stencil: stencil,
                blendState: blendState, imagePaint: image).succeeded
        }
        guard case let .texture(resource) = image.image.contents,
              let prepared = drawingBackend.prepareImageTexture(resource) else { return contentBoundsState.rejectPaint() }
        let texture = prepared.gpuTexture
        let mapping = image.destinationRect.map {
            ImageTextureMapping(image: image.image,
                destinationSize: SIMD2(Float($0.size.width), Float($0.size.height)),
                usesImageAlpha: image.usesImageAlpha)
        }
        let viewportToImage = imagePaintTransform(image.transform)
        let tint = image.prepareTint(in: .sRGB)
        func vertex(_ x: CGFloat, _ y: CGFloat) -> _Vertex {
            let point = CGPoint(x: x, y: y).applying(viewportToImage)
            return _Vertex(position: (Float(x), Float(y)),
                texcoord: (Float(point.x), Float(point.y)),
                color: (tint.x, tint.y, tint.z, tint.w))
        }
        let vertices = [vertex(-1, -1), vertex(-1, 1), vertex(1, -1),
                        vertex(1, -1), vertex(-1, 1), vertex(1, 1)]
        bindingSet1.setSamplerState(image.image.interpolation == .none
            ? deviceResources.nearestSampler : deviceResources.defaultSampler, binding: 0)
        defer { bindingSet1.setSamplerState(deviceResources.defaultSampler, binding: 0) }
        if let mapping {
            return withUnsafeBytes(of: mapping) {
                encodeDrawCommand(renderPass: renderPass, shader: .resizableImage,
                    stencil: stencil, vertices: vertices, texture: texture,
                    blendState: blendState, fragmentConstants: $0, bindsTexture: true)
            }
        }
        return encodeDrawCommand(renderPass: renderPass,
            shader: image.usesImageAlpha ? .imageAlpha : .image,
            stencil: stencil, vertices: vertices, texture: texture, blendState: blendState, bindsTexture: true)
    }

    @discardableResult
    func encodeRepeatedImage(renderPass: RenderCommandPass, image: GraphicsImage,
                             origin: CGPoint, sourceRect: CGRect, scale: CGFloat,
                             stencil: _Stencil, blendState: BlendState,
                             primitive: FilledPrimitive? = nil,
                             imagePaint: RBFill.Image? = nil) -> RenderBackend.PaintResult {
        func fail() -> RenderBackend.PaintResult {
            contentBoundsState.hasFailedPaint = true
            return .failed
        }
        let prepared: RBTexture?
        if case let .texture(bitmap) = image.contents {
            prepared = drawingBackend.prepareImageTexture(bitmap)
        } else if image.contents != nil {
            let bitmap = renderImage(size: image.size) { context in
                context.draw(ResolvedImage(resolved: image, baseline: 0),
                             in: CGRect(origin: .zero, size: image.size))
            }
            guard let bitmap else { return fail() }
            prepared = drawingBackend.prepareImageTexture(bitmap)
        } else {
            return fail()
        }
        guard let prepared else { return fail() }
        let texture = prepared.gpuTexture
        guard texture != nil || deviceResources.device.features.contains(.nullResourceBindings) else { return fail() }

        // Keep the source rectangle in image coordinates. Its origin also
        // changes the image-to-user translation before periodic sampling.
        let width = Float(sourceRect.size.width), height = Float(sourceRect.size.height)
        let imageToUser = imagePaint?.transform ?? RBFill.Image.orientedTransform(
            RBFill.Image.tiledTransform(image, origin: origin, sourceRect: sourceRect, scale: scale),
            orientation: image.orientation)
        let valid = imagePaint != nil || RBDisplayList.Style.isFiniteInvertible(imageToUser)
        var mapping = imagePaint?.destinationRect.map {
            ImageTextureMapping(image: image,
                destinationSize: SIMD2(Float($0.size.width), Float($0.size.height)),
                usesImageAlpha: imagePaint?.usesImageAlpha == true)
        }
        let viewportToImage = imagePaintTransform(imageToUser)
        var rasterPaintOrigin: SIMD2<Float>?
        if primitive != nil, var rasterMapping = mapping, rasterMapping.mode == 1,
           image.interpolation == .low,
           (viewportToImage.b == 0 && viewportToImage.c == 0) ||
               (viewportToImage.a == 0 && viewportToImage.d == 0),
           RBDisplayList.Style.isFiniteInvertible(viewportToImage) {
            // A repeating Image needs the same paint coordinate at a tile
            // boundary regardless of the receiving primitive's geometry.
            let xScale = 2 / viewport.width
            let yScale = -2 / viewport.height
            let origin = SIMD2(Float(viewport.midX), Float(viewport.midY))
            let xSlope = SIMD2(Float(viewportToImage.a * xScale / sourceRect.width),
                               Float(viewportToImage.b * xScale / sourceRect.height))
            let ySlope = SIMD2(Float(viewportToImage.c * yScale / sourceRect.width),
                               Float(viewportToImage.d * yScale / sourceRect.height))
            let offset = SIMD2(Float((viewportToImage.tx - sourceRect.minX) / sourceRect.width),
                               Float((viewportToImage.ty - sourceRect.minY) / sourceRect.height))
            if [origin.x, origin.y, xSlope.x, xSlope.y, ySlope.x, ySlope.y, offset.x, offset.y]
                .allSatisfy(\.isFinite) {
                rasterMapping.orientationX = xSlope
                rasterMapping.orientationY = ySlope
                rasterMapping.orientationOffset = offset
                mapping = rasterMapping
                rasterPaintOrigin = origin
            }
        }
        func vertex(_ x: CGFloat, _ y: CGFloat) -> _Vertex {
            let uv = valid ? CGPoint(x: x, y: y).applying(viewportToImage) : .zero
            return _Vertex(position: (Float(x), Float(y)),
                texcoord: (Float(uv.x), Float(uv.y)), color: (1, 1, 1, 1))
        }
        let vertices = [vertex(-1, -1), vertex(-1, 1), vertex(1, -1),
                        vertex(1, -1), vertex(-1, 1), vertex(1, 1)]
        var primitiveVertices: [_PrimitiveGradientVertex] = []
        var primitiveIndexDraws: [(region: RBBufferRegion, count: Int)] = []
        var primitiveConstants: Data?
        var capsulePlane: RBCapsuleCoveragePlane?
        if let primitive {
            guard valid else { return fail() }
            let pixels = CGAffineTransform(scaleX: CGFloat(primitive.aspect), y: 1)
                .concatenating(transform)
                .concatenating(CGAffineTransform(translationX: contentOffset.x, y: contentOffset.y))
                .concatenating(CGAffineTransform(scaleX: contentScaleFactor, y: contentScaleFactor))
                .concatenating(CGAffineTransform(translationX: viewport.minX, y: viewport.minY))
            guard let lowering = primitive.lowering(pixelTransform: pixels, clipBounds: viewport),
                  (1...11).contains(lowering.kind), lowering.mode <= 1 else { return .unsupported }
            if lowering.drawBounds.isEmpty { return .empty }
            let matrix = lowering.pixelTransform ?? pixels
            let sx = Float(2 / viewport.width), sy = Float(-2 / viewport.height)
            let x = Float(matrix.tx.addingProduct(matrix.a, lowering.frame.minX)
                .addingProduct(matrix.c, lowering.frame.minY)) - Float(viewport.minX)
            let y = Float(matrix.ty.addingProduct(matrix.b, lowering.frame.minX)
                .addingProduct(matrix.d, lowering.frame.minY)) - Float(viewport.minY)
            let origin = SIMD2(Float(-1).addingProduct(x, sx), Float(1).addingProduct(y, sy))
            let axisX = SIMD2(Float(lowering.frame.width * matrix.a) * sx,
                              Float(lowering.frame.width * matrix.b) * sy)
            let axisY = SIMD2(Float(lowering.frame.height * matrix.c) * sx,
                              Float(lowering.frame.height * matrix.d) * sy)
            let unitWidth = lowering.expandedWidth * lowering.reciprocalHeight
            func corner(_ u: Float, _ v: Float, _ local: SIMD2<Float>? = nil) -> _PrimitiveGradientVertex {
                let position = SIMD2(origin.x.addingProduct(v, axisY.x).addingProduct(u, axisX.x),
                                     origin.y.addingProduct(v, axisY.y).addingProduct(u, axisX.y))
                let paint = SIMD2(Float(viewportToImage.tx)
                    .addingProduct(position.y, Float(viewportToImage.c))
                    .addingProduct(position.x, Float(viewportToImage.a)),
                    Float(viewportToImage.ty)
                    .addingProduct(position.y, Float(viewportToImage.d))
                    .addingProduct(position.x, Float(viewportToImage.b)))
                // Periodic coordinates are normalized before interpolation;
                // wrapping and source-window reconstruction happen per fragment.
                let window = SIMD2(Float(sourceRect.minX), Float(sourceRect.minY))
                let size = SIMD2(width, height)
                return _PrimitiveGradientVertex(position: position,
                    coordinate: (paint - window) / size,
                    primitivePosition: local ?? SIMD2((u - 0.5) * unitWidth, v - 0.5))
            }
            primitiveVertices = [corner(0, 0), corner(1, 0), corner(1, 1), corner(0, 1)]
            if primitive.strokeLine?.cap == .round, lowering.kind == 3, lowering.mode == 1,
               !primitive.isAntialiased, lowering.innerInsets == .zero, renderPass.sampleCount == 1 {
                capsulePlane = RBCapsuleCoveragePlane.prepare(primitiveVertices.map(\.position),
                                                              viewport: viewport)
            }
            if lowering.innerInsets != .zero {
                let insets = lowering.innerInsets
                let halfWidth = unitWidth * 0.5
                primitiveVertices += [
                    corner(insets.x / unitWidth, insets.x,
                           SIMD2(-halfWidth + insets.x, -0.5 + insets.x)),
                    corner(1 - insets.y / unitWidth, insets.y,
                           SIMD2(halfWidth - insets.y, -0.5 + insets.y)),
                    corner(1 - insets.z / unitWidth, 1 - insets.z,
                           SIMD2(halfWidth - insets.z, 0.5 - insets.z)),
                    corner(insets.w / unitWidth, 1 - insets.w,
                           SIMD2(-halfWidth + insets.w, 0.5 - insets.w)),
                ]
            }
            if var resized = mapping, resized.mode == 0 || resized.mode == 2,
               image.interpolation == .low, lowering.extraIndices.isEmpty,
               let plane = RBPrimitiveRaster.exactImageTilePlane(for: primitiveVertices, in: viewport) {
                // Stretch caps and whole-image repeats can be discontinuous
                // at the center. Keep the vertex rounding before the lookup.
                resized.orientationX = plane.x
                resized.orientationY = plane.y
                resized.orientationOffset = plane.offset
                mapping = resized
                rasterPaintOrigin = plane.origin
            }
            primitiveIndexDraws = drawingBackend.renderFrame.device.primitiveIndexDraws(
                hasInnerMesh: !lowering.extraIndices.isEmpty)
            let constants = (lowering.edges.x, lowering.edges.y,
                             lowering.cornerRadii.x, capsulePlane?.first ?? lowering.cornerRadii.y,
                             capsulePlane?.last ?? lowering.cornerRadii.z, lowering.cornerRadii.w,
                             lowering.alpha, lowering.kind)
            primitiveConstants = withUnsafeBytes(of: constants) { Data($0) }
        }
        let shader: _Shader = primitive == nil ? .tiledImage :
            capsulePlane == nil ? .tiledImagePrimitive : .tiledImageCapsule
        guard let renderState = drawingBackend.pipeline(for: renderPass,
                                                        shader: shader,
                                                        blendState: blendState),
              let depth = drawingBackend.depthStencilState(stencil),
              let vertexBuffer = primitive == nil ? makeBuffer(vertices) : makeBuffer(primitiveVertices) else { return fail() }
        for draw in primitiveIndexDraws {
            _ = drawingBackend.renderFrame.bufferID(draw.region.resource)
        }
        let tint = image.maskColor?.base
        let color = tint.map { Color($0).backendColor(in: environment).float4 }
            ?? (1, 1, 1, 1)
        let preparedTint = imagePaint?.prepareTint(in: .sRGB) ?? SIMD4(
            color.0 * color.3, color.1 * color.3, color.2 * color.3, color.3)
        let flags: UInt32 = (imagePaint?.usesImageAlpha ?? (tint != nil) ? 1 : 0)
            | (imagePaint != nil ? 2 : 0)
            | (primitive?.isAntialiased == true ? 4 : 0)
            | (mapping.map { 8 | ($0.mode << 4) } ?? 0)
            | (rasterPaintOrigin != nil ? 64 : 0)
        let window = mapping.map { SIMD4($0.firstCaps.x, $0.firstCaps.y, $0.lastCaps.x, $0.lastCaps.y) }
            ?? SIMD4(Float(sourceRect.origin.x), Float(sourceRect.origin.y), width, height)
        let constants = (window.x, window.y, window.z, window.w,
                         preparedTint.x, preparedTint.y, preparedTint.z, preparedTint.w, flags)
        let encoder = renderPass.encoder
        encoder.setRenderPipelineState(renderState)
        encoder.setDepthStencilState(depth)
        bindingSet1.setSamplerState(image.interpolation == .none
            ? deviceResources.nearestSampler : deviceResources.defaultSampler, binding: 0)
        defer { bindingSet1.setSamplerState(deviceResources.defaultSampler, binding: 0) }
        bindingSet1.setTexture(texture, binding: 0)
        encoder.setResource(bindingSet1, index: 0)
        withUnsafeBytes(of: constants) {
            encoder.pushConstant(stages: .fragment, offset: 0, data: $0)
        }
        if let samples = capsulePlane?.samples {
            guard let slice = samples.withUnsafeBytes({
                drawingBackend.upload($0, alignment: 256, transport: true)
            }), let binding = deviceResources.device.makeShaderBindingSet(layout: .init(bindings: [
                .init(binding: 0, type: .storageBuffer, arrayLength: 1)
            ])) else { return fail() }
            binding.setBuffer(slice.buffer, offset: slice.offset,
                              length: samples.count * MemoryLayout<UInt32>.stride, binding: 0)
            encoder.setResource(binding, index: 1)
        }
        if let primitiveConstants {
            primitiveConstants.withUnsafeBytes {
                encoder.pushConstant(stages: .fragment, offset: 36, data: $0)
            }
            let origin = rasterPaintOrigin ?? .zero
            let adjustment = (mapping?.trailingOffset.x ?? 0, mapping?.trailingOffset.y ?? 0,
                              mapping?.centerScale.x ?? 0, mapping?.centerScale.y ?? 0,
                              mapping?.centerOffset.x ?? 0, mapping?.centerOffset.y ?? 0,
                              mapping?.orientationX.x ?? 1, mapping?.orientationX.y ?? 0,
                              mapping?.orientationY.x ?? 0, mapping?.orientationY.y ?? 1,
                              mapping?.orientationOffset.x ?? 0, mapping?.orientationOffset.y ?? 0,
                              origin.x, origin.y)
            withUnsafeBytes(of: adjustment) {
                encoder.pushConstant(stages: .fragment, offset: 68, data: $0)
            }
        }
        encoder.setCullMode(.none)
        encoder.setVertexBuffer(vertexBuffer.buffer, offset: vertexBuffer.offset, index: 0)
        if let main = primitiveIndexDraws.first {
            encoder.drawIndexed(indexCount: main.count, indexType: .uint16,
                indexBuffer: main.region.buffer, indexBufferOffset: main.region.offset,
                instanceCount: 1, baseVertex: 0, baseInstance: 0)
            if primitiveIndexDraws.count > 1 {
                let interior = primitiveIndexDraws[1]
                var planeKind: UInt32 = 1
                withUnsafeBytes(of: &planeKind) {
                    encoder.pushConstant(stages: .fragment, offset: 64, data: $0)
                }
                encoder.drawIndexed(indexCount: interior.count,
                    indexType: .uint16, indexBuffer: interior.region.buffer,
                    indexBufferOffset: interior.region.offset,
                    instanceCount: 1, baseVertex: 0, baseInstance: 0)
            }
        } else {
            encoder.draw(vertexStart: 0, vertexCount: vertices.count,
                         instanceCount: 1, baseInstance: 0)
        }
        return .encoded
    }

    @discardableResult
    func encodeDrawTextureCommand(renderPass: RenderCommandPass,
                                  texture: Texture,
                                  frame: CGRect,
                                  transform: CGAffineTransform = .identity,
                                  textureFrame: CGRect,
                                  textureTransform: CGAffineTransform = .identity,
                                  blendState: BlendState,
                                  color: BackendColor,
                                  usesImageAlpha: Bool = false,
                                  quadraticSamplingBounds: CGRect? = nil) -> Bool {
        drawingBackend.encodeTexture(renderPass: renderPass, texture: texture,
            frame: frame,
            transform: transform.concatenating(self.transform).concatenating(viewTransform),
            textureFrame: textureFrame, textureTransform: textureTransform,
            blendState: blendState, color: color, usesImageAlpha: usesImageAlpha,
            quadraticSamplingBounds: quadraticSamplingBounds)
    }
}

extension ImageDrawing {
    func tintColor(in environment: EnvironmentValues) -> BackendColor {
        guard let shading,
              case let .color(color)? = shading.singleProperty else {
            return .white
        }
        return color.backendColor(in: environment)
    }

    func premultipliedTintColor(in environment: EnvironmentValues,
                               colorSpace: RBColorSpace = .sRGB) -> BackendColor {
        let backendColor = tintColor(in: environment)
        if colorSpace == .linearSRGB {
            let color = RBFill.Color(value: RecordedColor(
                SIMD4(Float(backendColor.r), Float(backendColor.g),
                      Float(backendColor.b), Float(backendColor.a)), colorSpace: .sRGB))
            let prepared = color.prepare(in: colorSpace)
            return BackendColor(Float(prepared.x), Float(prepared.y), Float(prepared.z), Float(prepared.w))
        }
        return BackendColor(
            backendColor.r * backendColor.a,
            backendColor.g * backendColor.a,
            backendColor.b * backendColor.a,
            backendColor.a
        )
    }
}
