//
//  File: GraphicsContext+Shading.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

enum PathDrawingStyle {
    case fill(FillStyle)
    case stroke(StrokeStyle)
}

struct RBColor {
    var red: Float
    var green: Float
    var blue: Float
    var alpha: Float

    var resolved: Color.Resolved {
        .init(colorSpace: .sRGB, red: red, green: green, blue: blue, opacity: alpha)
    }
}

extension GraphicsContext {
    // The immediate receiver keeps these owners local to one draw. Resolve
    // nested paints before opening its pass so image conversion can record
    // its own work without borrowing the consuming encoder.
    func prepareShadingForDrawing(_ shading: Shading, bounds: CGRect)
        -> (shading: Shading, images: [Result<RBTexture.Owner, any Error>]) {
        let resolved = resolvedDrawingShading(shading, bounds: bounds)
        switch resolved.properties.first {
        case let .resolved(.shader(shader, _)):
            let images = shader.rbShader.map { drawingBackend.prepareCustomImages($0.closure) } ?? []
            return (resolved, images)
        case let .resolvedPaint(paint, paintBounds, opacity):
            guard let value = paint.renderingShading(in: paintBounds ?? bounds, opacity: opacity) else {
                return (resolved, [])
            }
            return prepareShadingForDrawing(value, bounds: bounds)
        case let .resolved(.style(style)):
            if case let .paint(paint) = style.fill,
               let value = paint.renderingShading(in: bounds, opacity: style.opacity) {
                return prepareShadingForDrawing(value, bounds: bounds)
            }
            return (resolved, [])
        default:
            return (resolved, [])
        }
    }

    func drawWithSolidColorFunctions(
        path: Path, shading: Shading, bounds sourceBounds: CGRect? = nil,
        content: (GraphicsContext, Shading, SourceCoverage?) -> Void
    ) -> Bool {
        guard RBCoverage.Primitive(path: path) != nil,
              Float16(opacity) == 1, let first = storage.state.pointee.style,
              blendMode == .normal || blendMode == .copy && first.next == nil,
              case let .color(color)? = shading.singleProperty else { return false }
        var paint = RBFill.Color(value: RecordedColor(color.resolve(in: environment)))
        var transparentInput = paint.value.components.w == 0
        var remaining: RBDisplayList.Style? = first
        var bounds = deviceClipBoundingRect
        let paintBounds = (sourceBounds ?? path.boundingBoxOfPath).applying(transform)
        func coversInput(_ style: RBDisplayList.Style) -> Bool {
            if style.clipBoundingRect.contains(paintBounds) { return true }
            // A blur requests only its input region. A clip-free color
            // operation can cover that whole region even when the original
            // rectangle extends beyond it. Keep the blur on the source.
            return style.next is RBDisplayList.FilterStyle<RBFilter.GaussianBlur> &&
                !bounds.isEmpty && !paintBounds.isInfinite &&
                style.clipBoundingRect.contains(bounds)
        }
        while let style = remaining, let function = style.colorMatrixFunction,
              RBDisplayList.Style.isFiniteInvertible(style.transform),
              !style.hasClip, style.clips.isEmpty,
              coversInput(style),
              Float16(function.colorMatrix(options: style.filterOptions).a5) == 0 {
            if !style.isIdentityColorFilter {
                paint.appendColorFunction(function, options: style.filterOptions,
                                          isPremultiplied: style.isPremultipliedColorFilter)
            }
            let matrix = function.colorMatrix(options: style.filterOptions)
            transparentInput = transparentInput &&
                [matrix.a1, matrix.a2, matrix.a3].allSatisfy { Float16($0) == 0 }
            bounds = bounds.intersectionBounds(style.clipBoundingRect)
            remaining = style.next
        }
        guard remaining !== first else { return false }
        if transparentInput && remaining == nil && blendMode.mayDiscardAlpha {
            recordContentBounds(sourceBounds ?? path.boundingBoxOfPath, transparent: true)
            return true
        }
        guard preserveColorFunctionRange(paint.value) else { return true }
        drawingBackend.colorInfo.include(paint.value.components,
                                         linear: paint.value.colorSpace == .linearSRGB)
        var output = self
        output.copyOnWrite()
        output.storage.state.pointee.style = remaining
        output.deviceClipBoundingRect = bounds
        // Each folded style is clip-free. Keep the drawing state's clip
        // attached to the geometry until the resolved paint is consumed.
        // The color function belongs to the paint. A converted copy still
        // replaces the transparent exterior of its input layer, whereas
        // an identity operation keeps only the primitive's coverage.
        let replacesLayer = blendMode == .copy && !first.isIdentityColorFilter
        content(output, Shading(storage: .resolved(.fillColor(paint))), replacesLayer ? .viewport : nil)
        return true
    }

    func drawWithGradientColorFunctions(
        shading: Shading, content: (GraphicsContext, Shading) -> Void
    ) -> Bool {
        guard blendMode.mayDiscardAlpha,
              let first = storage.state.pointee.style,
              first.colorMatrixFunction != nil else { return false }
        var gradient: ResolvedGradient
        let geometry: GradientGeometry
        let options: GradientOptions
        switch shading.storage {
        case let .gradient(value, shape, flags):
            gradient = value.resolve(in: environment)
            if case .gradient = value { gradient.colorSpace = .device }
            geometry = shape
            options = flags
        case let .resolved(.gradient(value, shape, flags)),
             let .resolved(.fillGradient(value, shape, flags)):
            gradient = value
            geometry = shape
            options = flags
        default: return false
        }
        let heap = RBHeap.Storage.make(inlineCapacity: 64)
        defer { withExtendedLifetime(heap) {} }
        guard !options.contains(.linearColor),
              var paint = RBFill.Gradient(gradient, geometry: geometry, in: heap) else { return false }
        var remaining: RBDisplayList.Style? = first
        var clips: [RBDisplayList.Clip] = []
        var bounds = deviceClipBoundingRect
        while let style = remaining, let function = style.colorMatrixFunction,
              RBDisplayList.Style.isFiniteInvertible(style.transform),
              Float16(function.colorMatrix(options: style.filterOptions).a5) == 0 {
            if function.colorMatrix(options: style.filterOptions).hasZeroAlpha { return true }
            paint.appendColorFunction(function, options: style.filterOptions,
                                      isPremultiplied: style.isPremultipliedColorFilter)
            clips += style.clipValues
            bounds = bounds.intersectionBounds(style.clipBoundingRect)
            remaining = style.next
        }
        guard remaining !== first else { return false }
        guard prepareGradientColorFunctionTarget(paint.colorInfo) else { return true }
        for stop in paint.stops {
            drawingBackend.colorInfo.include(stop.value.components,
                                             linear: stop.value.colorSpace == .linearSRGB)
        }
        var output = self
        output.copyOnWrite()
        output.storage.state.pointee.style = remaining
        output.deviceClipBoundingRect = bounds
        guard let output = output.resolvingClips(clips + recordedClipValues) else { return true }
        content(output, Shading(storage: .resolved(.gradient(paint.resolved, geometry, options))))
        return true
    }

    func draw(shading: Shading, bounds: CGRect) {
        if record(bounds: bounds, .shading(shading, bounds)) { return }
        if isSourceBoundsOutsideDestination(bounds) { return }
        if case let .backdrop(color) = shading.properties.first {
            let destination = backdrop
            guard let clipped = resolvingClips(recordedClipValues,
                                              primitiveBounds: bounds.applying(transform),
                                              solidFillCoverage: true) else { return }
            guard clipped.drawClippedBackdrop(color, destination: destination) else { return }
            recordContentBounds(bounds)
            return
        }
        if storage.state.pointee.style is RBDisplayList.ColorMatrixStyle,
           case .color? = shading.singleProperty,
           drawWithPreparedStyle(includingColorMatrix: true, content: {
               $0.draw(shading: shading, bounds: bounds)
           }) { return }
        if drawPlaneRoot(shading: shading, bounds: bounds) { return }
        if drawWithGradientColorFunctions(shading: shading, content: {
            $0.draw(shading: $1, bounds: bounds)
        }) { return }
        if !recordedClips.isEmpty {
            let shadowMinimum = recordedClips.reduce(Optional<Float>(0)) { minimum, clip in
                guard let minimum, let child = clip.sampledInputMinimumScale else { return nil }
                return max(minimum, child)
            }
            if let shadowMinimum,
               drawWithSampledShadowInput(bounds: bounds, minimumScale: shadowMinimum,
                   content: { $0.draw(shading: shading, bounds: bounds) }) { return }
        }
        var minimumScale: Float? = nil
        if drawingBackend.discardsColor, !recordedClips.isEmpty {
            minimumScale = recordedClips.reduce(Optional<Float>(0)) { minimum, clip in
                guard let minimum, let child = clip.sampledInputMinimumScale else { return nil }
                return max(minimum, child)
            }
        }
        if storage.state.pointee.style != nil,
           drawWithExtendedFilterInput(bounds: bounds, minimumScale: minimumScale, content: {
               $0.draw(shading: shading, bounds: bounds)
           }) { return }
        let drawing: GraphicsContext
        if recordedClips.isEmpty {
            drawing = self
        } else {
            guard let receiving = resolvingClips(recordedClipValues,
                primitiveBounds: bounds.applying(transform), solidFillCoverage: true)
            else { return }
            drawing = receiving
        }
        let resolved = drawing.resolvedDrawingShading(shading, bounds: bounds)
        let clippedGradient: Bool
        switch resolved.storage {
        case .gradient, .resolved(.gradient), .resolved(.fillGradient):
            clippedGradient = drawing.storage.state.pointee.style == nil &&
                [.normal, .colorDodge, .colorBurn, .hue, .plusDarker].contains(drawing.blendMode) &&
                drawing.maskTexture !== drawing.deviceResources.defaultMaskTexture
        default:
            clippedGradient = false
        }
        let prepared = drawing.prepareShadingForDrawing(resolved, bounds: bounds)
        let paint: Texture?
        let pass: RenderCommandPass?
        if clippedGradient {
            // The gradient is a Half paint operand before alpha clipping.
            // Only the completed draw is exported to the receiving format.
            paint = commandBuffer.device.makeTexture(descriptor: TextureDescriptor(
                textureType: .type2D, pixelFormat: .rgba16Float,
                width: drawing.renderTargets.width, height: drawing.renderTargets.height,
                usage: [.renderTarget, .sampled]))
            guard let paint else { return }
            pass = drawing.beginRenderPass(viewport: drawing.viewport, renderTarget: paint,
                loadAction: .clear, clearColor: .clear, useStencil: false, useMSAA: false)
        } else {
            guard drawing.prepareColorFilterInput() else { return }
            paint = nil
            pass = drawing.beginRenderPass(enableStencil: false)
        }
        guard let pass else { return }
        let painted: Bool
        if paint != nil, let gradient = drawing.lineStrokeGradient(resolved) {
            // A plane retains the receiving clip in local coordinates. Its
            // transformed corners also define gradient interpolation precision.
            let pixels = drawing.transform.concatenating(drawing.viewTransform)
                .concatenating(RBAffineTransform.clipToPixels(in: drawing.viewport))
            let receiving = drawing.storage.state.pointee.clipScissorRect
                .map { $0.intersectionBounds(drawing.viewport) } ?? drawing.viewport
            let local = RBRect(receiving).applying(pixels.inverted())
            painted = drawing.encodeGradient(renderPass: pass,
                gradient: gradient.gradient, geometry: gradient.geometry,
                options: gradient.options, stencil: .ignore, blendState: .opaque,
                bounds: CGRect(x: CGFloat(local.origin.x), y: CGFloat(local.origin.y),
                               width: CGFloat(local.size.x), height: CGFloat(local.size.y)),
                constantColor: gradient.constantColor, paintOpacity: Float(drawing.opacity)) == .encoded
        } else {
            painted = drawing.encodeShadingBoxCommand(
                renderPass: pass,
                resolvedShading: prepared.shading,
                preparedImages: prepared.images,
                stencil: .ignore,
                blendState: .opaque,
                bounds: bounds,
                coversViewport: true)
        }
        pass.end()
        guard painted else { return }
        if let paint {
            // Clip coverage interpolates the completed nonlinear blend. It
            // cannot move into paint alpha before the blend's epsilon test.
            guard let composite = drawing.beginRenderPassCompositionTarget() else { return }
            let fixedNormalized = drawing.drawingBackend.usesSuppliedColorFormat &&
                [.rgba8Unorm, .bgra8Unorm].contains(composite.colorFormat)
            let coverage = drawing.maskTexture
            let hasPixelCoverage = coverage.width == paint.width &&
                coverage.height == paint.height
            let encoded = drawing.drawingBackend.encodeBlendTexturesCommand(renderPass: composite,
                source: paint, backdrop: drawing.backdrop,
                textureFrame: drawing.viewport, shader: .blendGradientCoverage,
                color: (drawing.drawingBackend.initialColorFormat == .rgba8Unorm ? 1 : 0,
                        Float(drawing.blendMode.rawValue),
                        fixedNormalized ? 1 : 0, hasPixelCoverage ? 1 : 0),
                coverage: coverage)
            composite.end()
            guard encoded else { return }
            drawing.renderTargets.switchCompositedToBackdrop()
            recordContentBounds(bounds)
            return
        }
        let normalizesSource: Bool
        switch resolved.storage {
        case .gradient, .resolved(.gradient), .resolved(.fillGradient):
            normalizesSource = true
        default:
            normalizesSource = false
        }
        guard drawing.drawSource(coverage: .viewport,
                                 colorOperations: resolved.supportsColorOperations,
                                 colorInput: resolved.resolvedColorInput,
                                 normalizesSource: normalizesSource) else { return }
        recordContentBounds(bounds)
    }

    func pathStyle(_ shading: inout Shading) -> _ShapeStyle_Pack.Style? {
        switch shading.storage {
        case let .levels(children):
            guard let first = children.first else { return nil }
            shading = first
            return pathStyle(&shading)
        case let .resolved(.levels(children)):
            guard let first = children.first else { return nil }
            shading = Shading(storage: .resolved(first))
            return pathStyle(&shading)
        case let .resolved(.style(style)):
            return style
        case .foreground:
            guard let resolved = shading.resolve(in: storage, levels: 1) else { return nil }
            shading = Shading(storage: .resolved(resolved))
            return pathStyle(&shading)
        case let .style(style):
            var shape = _ShapeStyle_Shape(
                operation: .resolveStyle(name: .foreground, levels: 0..<1), environment: environment)
            style._apply(to: &shape)
            if case let .pack(pack) = shape.result,
               let value = pack.styles.first(where: { $0.key.name == .foreground && $0.key._level == 0 })?.style {
                shading = Shading(storage: .resolved(.style(value)))
                return value
            }
            if let resolved = shape.resolvedShading {
                shading = resolved
                return nil
            }
            let empty = _ShapeStyle_Pack.Style(.color(ResolvedShading.clearColor))
            shading = Shading(storage: .resolved(.style(empty)))
            return empty
        default:
            return nil
        }
    }

    func draw(_ path: Path, with shading: ResolvedShading, style: PathDrawingStyle) {
        switch style {
        case let .fill(style):
            fill(path,
                 with: Shading(storage: .resolved(shading)),
                 style: style)
        case let .stroke(style):
            stroke(path,
                   with: Shading(storage: .resolved(shading)),
                   style: style)
        }
    }

    enum GradientGeometry {
        case axial(CGPoint, CGPoint)
        case radial(CGPoint, CGFloat, CGFloat)
        case radial2(CGPoint, CGFloat, CGPoint, CGFloat)
        case elliptical(CGRect, CGFloat, CGFloat)
        case conic(CGPoint, Angle)
        case angular(CGPoint, Angle, Angle)
    }

    enum ResolvedShading {
        case backdrop(Color.ResolvedHDR)
        case color(Color.ResolvedHDR)
        case sRGBColor(RBColor)
        // Backend paint retains its operation space until the receiving draw.
        case fillColor(RBFill.Color)
        case shader(Shader.ResolvedShader, CGRect)
        case style(_ShapeStyle_Pack.Style)
        case gradient(ResolvedGradient, GradientGeometry, GradientOptions)
        // A prepared fill keeps the selected gradient paint after resolution.
        case fillGradient(ResolvedGradient, GradientGeometry, GradientOptions)
        case fillImage(RBFill.Image)
        case meshGradient(MeshGradient._Paint, CGRect)
        case tiledImage(GraphicsImage, CGPoint, CGRect, CGFloat)
        case levels([ResolvedShading])

        static var clearColor: Color.ResolvedHDR {
            Color.ResolvedHDR(
                Color.Resolved(red: 0, green: 0, blue: 0, opacity: 0))
        }

        init(_ style: _ShapeStyle_Pack.Style) {
            if case var .color(color) = style.fill, style.effects.isEmpty,
               style._blend == nil || style._blend == .normal {
                color.opacity *= style.opacity
                self = .color(color)
            } else {
                self = .style(style)
            }
        }

        var properties: [Shading.Property] {
            switch self {
            case let .backdrop(color):
                return [.backdrop(color)]
            case let .color(color):
                return [.color(color: Color(color))]
            case let .sRGBColor(color):
                return [.color(color: Color(color.resolved))]
            case let .levels(levels):
                return levels.compactMap { $0.properties.first }
            default:
                return [.resolved(self)]
            }
        }
    }
}

extension _ShapeStyle_Pack.Style {
    func draw(_ path: Path,
              style: PathDrawingStyle,
              in context: GraphicsContext,
              bounds: CGRect?) {
        var context = context
        // Outer effects precede the fill. Inner effects follow it. Each pass
        // consumes the stack from its most recently appended effect.
        for inner in [false, true] {
            if inner {
                var drawing = context
                drawing.opacity = Double(context.storage.opacity * opacity)
                context.blendMode = _blend ?? .normal
                fill.draw(path, style: style, in: &drawing, bounds: bounds)
            }
            for effect in effects.reversed() {
                guard case let .shadow(shadow) = effect.kind,
                      shadow.kind.contains(.inner) == inner else { continue }
                let blend = effect._blend ?? .normal
                if effects.count == 1, !inner,
                   shadow.kind.intersection([.ignoresFill, .requiresKnockout]).isEmpty {
                    var color = shadow.color
                    color.opacity *= opacity
                    context.addFilter(.shadow(color: Color(color),
                                              radius: shadow.radius,
                                              x: shadow.offset.width,
                                              y: shadow.offset.height,
                                              blendMode: blend))
                    continue
                }

                var composite = context
                composite.opacity = Double(context.storage.opacity * effect.opacity)
                composite.blendMode = blend
                composite.drawLayer { layer in
                    var options: GraphicsContext.ShadowOptions = .shadowOnly
                    var shadowBlend = GraphicsContext.BlendMode.normal
                    var ignoresFill = shadow.kind.contains(.ignoresFill)
                    if inner {
                        shadowBlend = .sourceIn
                        if ignoresFill {
                            options = [.shadowAbove, .invertsAlpha]
                        } else {
                            switch style {
                            case let .fill(fillStyle):
                                layer.clip(to: path, style: fillStyle)
                            case let .stroke(strokeStyle):
                                layer.clip(to: path.strokedPath(strokeStyle))
                            }
                            // The infinite background is bounded by the layer's
                            // effective clip before reaching the raster backend.
                            fill.draw(Path(layer.clipBoundingRect),
                                      style: .fill(FillStyle()),
                                      in: &layer,
                                      bounds: bounds)
                            options.insert(.invertsAlpha)
                            ignoresFill = true
                        }
                    } else if shadow.kind.contains(.requiresKnockout) {
                        switch style {
                        case let .fill(fillStyle):
                            layer.clip(to: path,
                                       style: fillStyle,
                                       options: .inverse)
                        case let .stroke(strokeStyle):
                            layer.clip(to: path.strokedPath(strokeStyle),
                                       options: .inverse)
                        }
                    }
                    layer.addFilter(.shadow(color: Color(shadow.color),
                                            radius: shadow.radius,
                                            x: shadow.offset.width,
                                            y: shadow.offset.height,
                                            blendMode: shadowBlend,
                                            options: options))
                    if ignoresFill {
                        layer.draw(
                            path,
                            with: .color(Color.ResolvedHDR(
                                Color.Resolved(red: 1, green: 1, blue: 1))),
                            style: style)
                    } else {
                        fill.draw(path, style: style, in: &layer, bounds: bounds)
                    }
                }
            }
        }
    }
}

extension _ShapeStyle_Pack.Fill {
    func draw(_ path: Path, style: PathDrawingStyle, in context: inout GraphicsContext, bounds: CGRect?) {
        switch self {
        case let .color(color):
            context.draw(path, with: .color(color), style: style)
        case let .paint(paint):
            if let mesh = paint as? _AnyResolvedPaint<MeshGradient._Paint> {
                context.draw(path, with: .meshGradient(mesh.paint, bounds ?? path.boundingBoxOfPath), style: style)
            } else if let shading = paint.renderingShading(in: bounds ?? path.boundingBoxOfPath, opacity: 1) {
                switch style {
                case let .fill(style): context.fill(path, with: shading, style: style)
                case let .stroke(style): context.stroke(path, with: shading, style: style)
                }
            }
        }
    }
}

extension GraphicsContext.Shading {
    enum Storage {
        case backdrop(Color.ResolvedHDR)
        case color(Color)
        case sRGBColor(RBColor)
        case shader(Shader, CGRect)
        case style(AnyShapeStyle)
        case gradient(EitherGradient, GraphicsContext.GradientGeometry, GraphicsContext.GradientOptions)
        case meshGradient(MeshGradient)
        case tiledImage(Image, CGPoint, CGRect, CGFloat)
        case levels([GraphicsContext.Shading])
        indirect case resolved(GraphicsContext.ResolvedShading)
        case foreground
    }

    func resolve(in storage: GraphicsContext.Storage, levels: Int) -> GraphicsContext.ResolvedShading? {
        let context = GraphicsContext(storage: storage)
        switch self.storage {
        case let .backdrop(color): return .backdrop(color)
        case let .color(color): return .color(color.resolveHDR(in: context.environment))
        case let .sRGBColor(color): return .sRGBColor(color)
        case let .shader(shader, bounds):
            return .shader(shader.resolvePaint(in: context.environment, context: context), bounds)
        case let .gradient(gradient, geometry, options):
            return .gradient(gradient.resolve(in: context.environment), geometry, options)
        case let .meshGradient(mesh):
            return .meshGradient(mesh.resolvePaint(in: context.environment), CGRect(x: 0, y: 0, width: 1, height: 1))
        case let .tiledImage(image, origin, sourceRect, scale):
            return .tiledImage(context.resolve(image).resolved, origin, sourceRect, scale)
        case let .resolved(shading): return shading
        case let .levels(children):
            let values = children.prefix(levels).compactMap { $0.resolve(in: storage, levels: 1) }
            if values.count == 1 { return values[0] }
            return values.isEmpty ? nil : .levels(values)
        case .foreground:
            return Self.style(ForegroundStyle()).resolve(in: storage, levels: levels)
        case let .style(style):
            var shape = _ShapeStyle_Shape(
                operation: .resolveStyle(name: .foreground, levels: 0..<levels),
                environment: context.environment)
            style._apply(to: &shape)
            if case let .pack(pack) = shape.result {
                let values = pack.styles.filter { $0.key.name == .foreground && Int($0.key._level) < levels }
                    .map { GraphicsContext.ResolvedShading($0.style) }
                if values.count == 1 { return values[0] }
                return values.isEmpty ? nil : .levels(values)
            }
            // Some paint producers still return their concrete style through
            // the operation result. Resolve that resource without retaining the
            // environment-dependent provider in the saved shading.
            guard let shading = shape.resolvedShading else { return nil }
            if case let .meshGradient(mesh) = shading.storage {
                return .style(_ShapeStyle_Pack.Style(.paint(_AnyResolvedPaint(mesh.resolvePaint(in: context.environment)))))
            }
            return shading.resolve(in: storage, levels: levels)
        }
    }
}

extension GraphicsContext {
    func encodeResolvedShadingBoxCommand(
        renderPass: RenderCommandPass,
        shading: ResolvedShading,
        preparedImages: [Result<RBTexture.Owner, any Error>] = [],
        stencil: _Stencil,
        blendState: BlendState,
        bounds: CGRect,
        solidColorBounds: CGRect?,
        shaderGeometryBounds: CGRect? = nil,
        coversViewport: Bool = false) -> Bool {
        switch shading {
        case let .fillColor(paint):
            let color = SIMD4<Float>(paint.prepare(in: renderTargets.colorSpace))
            return encodeDrawCommand(renderPass: renderPass, shader: .solidColor,
                stencil: stencil,
                vertices: solidColorVertices((color.x, color.y, color.z, color.w),
                    bounds: solidColorBounds,
                    opaqueTarget: blendState == .opaque ? renderPass.colorFormat : nil),
                texture: nil, blendState: blendState)
        case let .tiledImage(image, origin, sourceRect, scale):
            return encodeRepeatedImage(renderPass: renderPass, image: image, origin: origin,
                sourceRect: sourceRect, scale: scale, stencil: stencil, blendState: blendState).succeeded
        case let .fillImage(image):
            return encodeImagePaint(renderPass: renderPass, image: image,
                                    stencil: stencil, blendState: blendState)
        case let .meshGradient(paint, meshBounds):
            let vertices = meshGradientVertices(paint.meshGradient, bounds: meshBounds)
            return encodeDrawCommand(renderPass: renderPass, shader: .vertexColor, stencil: stencil,
                vertices: vertices, texture: nil, blendState: blendState)
        case let .shader(shader, shaderBounds):
            guard let shader = shader.rbShader else { return false }
            return encodeCustomShaderShadingCommand(renderPass: renderPass, shader: shader,
                preparedImages: preparedImages,
                boundingRect: shaderBounds.isNull ? bounds : shaderBounds, stencil: stencil,
                blendState: blendState, geometryBounds: shaderGeometryBounds).succeeded
        case let .fillGradient(gradient, geometry, options):
            return encodeGradient(renderPass: renderPass,
                                  gradient: gradient, geometry: geometry, options: options,
                                  stencil: stencil, blendState: blendState,
                                  bounds: coversViewport ? .null : bounds) == .encoded
        case let .gradient(gradient, geometry, options):
            if let color = gradient.constantColor {
                return encodeResolvedShadingBoxCommand(
                    renderPass: renderPass,
                    shading: .color(color),
                    preparedImages: preparedImages,
                    stencil: stencil,
                    blendState: blendState,
                    bounds: bounds,
                    solidColorBounds: solidColorBounds,
                    shaderGeometryBounds: shaderGeometryBounds,
                    coversViewport: coversViewport)
            }
            return encodeGradient(renderPass: renderPass,
                                  gradient: gradient,
                                  geometry: geometry,
                                  options: options,
                                  stencil: stencil,
                                  blendState: blendState,
                                  bounds: coversViewport ? .null : bounds) == .encoded
        case let .style(style):
            let value: Shading?
            switch style.fill {
            case var .color(color):
                color.opacity *= style.opacity
                value = .color(Color(color))
            case let .paint(paint):
                value = paint.renderingShading(in: bounds, opacity: style.opacity)
            }
            guard let value else { return false }
            return encodeShadingBoxCommand(renderPass: renderPass,
                                           shading: value,
                                           preparedImages: preparedImages,
                                           stencil: stencil,
                                           blendState: blendState,
                                           bounds: bounds,
                                           solidColorBounds: solidColorBounds,
                                           shaderGeometryBounds: shaderGeometryBounds,
                                           coversViewport: coversViewport)
        case .backdrop:
            preconditionFailure("Backdrop shading requires a clipped destination layer.")
        case let .levels(levels):
            precondition(!levels.isEmpty, "A resolved palette requires at least one level.")
            return encodeResolvedShadingBoxCommand(
                renderPass: renderPass,
                shading: levels[0],
                preparedImages: preparedImages,
                stencil: stencil,
                blendState: blendState,
                bounds: bounds,
                solidColorBounds: solidColorBounds,
                shaderGeometryBounds: shaderGeometryBounds,
                coversViewport: coversViewport)
        case .color, .sRGBColor:
            return encodeShadingBoxCommand(
                renderPass: renderPass,
                resolvedShading: .init(storage: .resolved(shading)),
                preparedImages: preparedImages,
                stencil: stencil,
                blendState: blendState,
                bounds: bounds,
                solidColorBounds: solidColorBounds,
                shaderGeometryBounds: shaderGeometryBounds,
                coversViewport: coversViewport)
        }
    }

    func drawBackdrop(_ color: Color.ResolvedHDR, coverage: SourceCoverage, bounds: CGRect) {
        // A backdrop layer starts with the destination, then presents that
        // snapshot through the shape's clip using the caller's composition.
        // Retain the texture before any target exchange performed by filters.
        let destination = backdrop
        var clipped = GraphicsContext(storage: Storage(
            shared: storage.shared, state: RBDrawingStateInit(storage.state),
            inputs: storage.inputs, backend: storage.backend, stateSource: .copy))
        clipped.storage.environmentOverride = storage.environmentOverride
        clipped.storage.opacity = storage.opacity
        clipped.storage.blendMode = storage.blendMode
        clipped.storage.shapeDistance = storage.shapeDistance
        switch coverage {
        case let .fill(path, style, _, _):
            clipped.clip(to: path, style: style)
        case let .stroke(path, style, antialiased):
            clipped.clipToLayer { layer in
                layer.stroke(path, with: .color(.white), style: style, isAntialiased: antialiased)
            }
        default:
            preconditionFailure("A backdrop layer requires path coverage.")
        }
        guard !clipped.deviceClipBoundingRect.isNull,
              clipped.drawClippedBackdrop(color, destination: destination) else { return }
        recordContentBounds(bounds)
    }

    private func drawClippedBackdrop(_ color: Color.ResolvedHDR, destination: Texture) -> Bool {
        guard prepareColorFilterInput(),
              let pass = beginRenderPass(enableStencil: false) else { return false }
        var source = self
        source.transform = .identity
        guard source.encodeDrawTextureCommand(renderPass: pass, texture: destination,
            frame: CGRect(origin: -contentOffset, size: viewport.size / contentScaleFactor),
            textureFrame: viewport, blendState: .opaque, color: .white) else {
            pass.end()
            return false
        }
        let painted = color.opacity == 0 || source.encodeShadingBoxCommand(
            renderPass: pass, shading: .color(Color(color)), stencil: .ignore, blendState: .alphaBlend)
        pass.end()
        return painted && drawSource(extendedColor: destination.pixelFormat == .rgba16Float)
    }
}
