//
//  File: GraphicsContext+Image.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

extension GraphicsContext {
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
              let prepared = drawingBackend.prepareImageTexture(resource),
              drawingBackend.encodeImagePaint(renderPass: renderPass, image: image,
                  source: prepared, stencil: stencil, blendState: blendState,
                  coordinates: drawingCoordinates) else { return contentBoundsState.rejectPaint() }
        return true
    }

    @discardableResult
    func encodeRepeatedImage(renderPass: RenderCommandPass, image: GraphicsImage,
                             origin: CGPoint, sourceRect: CGRect, scale: CGFloat,
                             stencil: _Stencil, blendState: BlendState,
                             primitive: FilledPrimitive? = nil,
                             imagePaint: RBFill.Image? = nil) -> RenderBackend.PaintResult {
        let bitmap: ImageTexture?
        if case let .texture(resource) = image.contents {
            bitmap = resource
        } else if image.contents != nil {
            bitmap = renderImage(size: image.size) { context in
                context.draw(ResolvedImage(resolved: image, baseline: 0),
                             in: CGRect(origin: .zero, size: image.size))
            }
        } else {
            bitmap = nil
        }
        guard let bitmap, let source = drawingBackend.prepareImageTexture(bitmap) else {
            contentBoundsState.hasFailedPaint = true
            return .failed
        }
        let tint = image.maskColor.map { Color($0.base).backendColor(in: environment).float4 }
        let paint = RenderBackend.TiledImagePaint(image: image, origin: origin,
            sourceRect: sourceRect, scale: scale, tint: tint, prepared: imagePaint)
        let result = drawingBackend.encodeRepeatedImage(renderPass: renderPass,
            paint: paint, source: source, stencil: stencil, blendState: blendState,
            primitive: primitive, coordinates: drawingCoordinates)
        if result == .failed { contentBoundsState.hasFailedPaint = true }
        return result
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
