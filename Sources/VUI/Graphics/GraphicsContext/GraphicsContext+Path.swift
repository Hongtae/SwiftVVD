//
//  File: GraphicsContext+Path.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

@inline(__always)
private func _premultipliedVertexColor(_ color: BackendColor) -> Float4 {
    let alpha = Float32(color.a)
    return (Float32(color.r) * alpha,
            Float32(color.g) * alpha,
            Float32(color.b) * alpha,
            alpha)
}

extension GraphicsContext {
    // Copies own their value metadata. Resolved resources are published before
    // handoff; providers and resource caches supply their own synchronization.
    public struct Shading: @unchecked Sendable {
        var supportsColorOperations: Bool {
            guard properties.count == 1 else { return false }
            return switch properties[0] {
            case .color, .linearGradient, .radialGradient, .conicGradient, .meshGradient,
                 .gradient, .resolved(.gradient), .resolved(.fillGradient), .resolved(.meshGradient),
                 .resolved(.fillColor): true
            default: false
            }
        }
        var resolvedColorInput: SIMD4<Float>? {
            if case let .resolved(.fillColor(paint)) = storage {
                let value = paint.value.resolved
                return SIMD4(value.red, value.green, value.blue, value.opacity)
            }
            guard properties.count == 1, case let .color(color) = properties[0],
                  let provider = color.provider.as(ResolvedColorProvider.self) else { return nil }
            let value = provider.color
            return SIMD4(value.red, value.green, value.blue, value.opacity)
        }
        enum Property {
            case backdrop(Color.ResolvedHDR)
            case foreground
            case color(color: Color)
            case style(style: any ShapeStyle)
            case linearGradient(gradient: Gradient, startPoint: CGPoint, endPoint: CGPoint, options: GradientOptions)
            case radialGradient(gradient: Gradient, center: CGPoint, startRadius: CGFloat, endRadius: CGFloat, options: GradientOptions)
            case conicGradient(gradient: Gradient, center: CGPoint, angle: Angle, options: GradientOptions)
            case tiledImage(image: Image, origin: CGPoint, sourceRect: CGRect, scale: CGFloat)
            case shader(shader: Shader, bounds: CGRect)
            case meshGradient(mesh: MeshGradient)
            case resolvedPaint(paint: AnyResolvedPaint, bounds: CGRect?, opacity: Float)
            case resolved(ResolvedShading)
            case gradient(EitherGradient, GradientGeometry, GradientOptions)
        }
        var storage: Storage

        // Backend consumers inspect a projection of the typed carrier. Resource
        // ownership and palette nesting live in Storage and ResolvedShading.
        var properties: [Property] {
            switch storage {
            case let .backdrop(color): return [.backdrop(color)]
            case .foreground: return [.foreground]
            case let .color(color): return [.color(color: color)]
            case let .sRGBColor(color): return [.color(color: Color(color.resolved))]
            case let .style(style): return [.style(style: style)]
            case let .shader(shader, bounds): return [.shader(shader: shader, bounds: bounds)]
            case let .meshGradient(mesh): return [.meshGradient(mesh: mesh)]
            case let .tiledImage(image, origin, sourceRect, scale):
                return [.tiledImage(image: image, origin: origin, sourceRect: sourceRect, scale: scale)]
            case let .levels(levels): return levels.compactMap { $0.properties.first }
            case let .resolved(shading): return shading.properties
            case let .gradient(gradient, geometry, options):
                if case let .gradient(value) = gradient {
                    switch geometry {
                    case let .axial(start, end):
                        return [.linearGradient(gradient: value, startPoint: start, endPoint: end, options: options)]
                    case let .radial(center, start, end):
                        return [.radialGradient(gradient: value, center: center, startRadius: start, endRadius: end, options: options)]
                    case let .conic(center, angle):
                        return [.conicGradient(gradient: value, center: center, angle: angle, options: options)]
                    default: break
                    }
                }
                return [.gradient(gradient, geometry, options)]
            }
        }

        init(property: Property) {
            switch property {
            case let .backdrop(color): storage = .backdrop(color)
            case .foreground: storage = .foreground
            case let .color(color): storage = .color(color)
            case let .style(style): storage = .style(AnyShapeStyle(style))
            case let .linearGradient(gradient, start, end, options):
                storage = .gradient(.gradient(gradient), .axial(start, end), options)
            case let .radialGradient(gradient, center, start, end, options):
                storage = .gradient(.gradient(gradient), .radial(center, start, end), options)
            case let .conicGradient(gradient, center, angle, options):
                storage = .gradient(.gradient(gradient), .conic(center, angle), options)
            case let .tiledImage(image, origin, sourceRect, scale):
                storage = .tiledImage(image, origin, sourceRect, scale)
            case let .shader(shader, bounds): storage = .shader(shader, bounds)
            case let .meshGradient(mesh): storage = .meshGradient(mesh)
            case let .resolvedPaint(paint, _, opacity):
                var style = _ShapeStyle_Pack.Style(.paint(paint))
                style.opacity = opacity
                storage = .resolved(.style(style))
            case let .resolved(shading): storage = .resolved(shading)
            case let .gradient(gradient, geometry, options):
                storage = .gradient(gradient, geometry, options)
            }
        }
        init(storage: Storage) { self.storage = storage }
        init(palette: [Shading]) {
            self.storage = .levels(palette)
        }

        public static var backdrop: Shading     { .init(storage: .backdrop(ResolvedShading.clearColor)) }
        public static var foreground: Shading   { .init(property: .foreground) }

        public static func palette(_ array: [Shading]) -> Shading {
            precondition(!array.isEmpty, "A shading palette requires at least one level.")
            return Shading(palette: array)
        }
        public static func color(_ color: Color) -> Shading {
            Shading(property: .color(color: color))
        }
        public static func color(_ colorSpace: Color.RGBColorSpace = .sRGB, red: Double, green: Double, blue: Double, opacity: Double = 1) -> Shading {
            if colorSpace == .sRGB {
                return Shading(storage: .sRGBColor(RBColor(red: Float(red), green: Float(green),
                    blue: Float(blue), alpha: Float(opacity))))
            }
            let color = Color.Resolved(colorSpace: colorSpace, red: Float(red),
                green: Float(green), blue: Float(blue), opacity: Float(opacity))
            return Shading(storage: .sRGBColor(RBColor(red: color.red, green: color.green,
                blue: color.blue, alpha: color.opacity)))
        }
        public static func color(_ colorSpace: Color.RGBColorSpace = .sRGB, white: Double, opacity: Double = 1) -> Shading {
            color(colorSpace, red: white, green: white, blue: white, opacity: opacity)
        }
        public static func style<S>(_ style: S) -> Shading where S: ShapeStyle {
            Shading(property: .style(style: style))
        }
        public static func linearGradient(_ gradient: Gradient, startPoint: CGPoint, endPoint: CGPoint, options: GradientOptions = GradientOptions()) -> Shading {
            Shading(property: .linearGradient(gradient: gradient, startPoint: startPoint, endPoint: endPoint, options: options))
        }
        public static func linearGradient(_ gradient: AnyGradient, startPoint: CGPoint, endPoint: CGPoint, options: GradientOptions = GradientOptions()) -> Shading {
            Shading(storage: .gradient(.anyGradient(gradient), .axial(startPoint, endPoint), options))
        }
        public static func radialGradient(_ gradient: Gradient, center: CGPoint, startRadius: CGFloat, endRadius: CGFloat, options: GradientOptions = GradientOptions()) -> Shading {
            Shading(property: .radialGradient(gradient: gradient, center: center, startRadius: startRadius, endRadius: endRadius, options: options))
        }
        public static func radialGradient(_ gradient: Gradient,
                                          startCenter: CGPoint, startRadius: CGFloat,
                                          endCenter: CGPoint, endRadius: CGFloat,
                                          options: GradientOptions = GradientOptions()) -> Shading {
            Shading(storage: .gradient(.gradient(gradient),
                                      .radial2(startCenter, startRadius, endCenter, endRadius), options))
        }
        public static func radialGradient(_ gradient: AnyGradient,
                                          center: CGPoint, startRadius: CGFloat, endRadius: CGFloat,
                                          options: GradientOptions = GradientOptions()) -> Shading {
            Shading(storage: .gradient(.anyGradient(gradient), .radial(center, startRadius, endRadius), options))
        }
        public static func radialGradient(_ gradient: AnyGradient,
                                          startCenter: CGPoint, startRadius: CGFloat,
                                          endCenter: CGPoint, endRadius: CGFloat,
                                          options: GradientOptions = GradientOptions()) -> Shading {
            Shading(storage: .gradient(.anyGradient(gradient),
                                      .radial2(startCenter, startRadius, endCenter, endRadius), options))
        }
        public static func conicGradient(_ gradient: Gradient, center: CGPoint, angle: Angle = Angle(), options: GradientOptions = GradientOptions()) -> Shading {
            Shading(property: .conicGradient(gradient: gradient, center: center, angle: angle, options: options))
        }
        public static func conicGradient(_ gradient: AnyGradient, center: CGPoint,
                                         angle: Angle = Angle(), options: GradientOptions = GradientOptions()) -> Shading {
            Shading(storage: .gradient(.anyGradient(gradient), .conic(center, angle), options))
        }
        public static func tiledImage(_ image: Image, origin: CGPoint = .zero, sourceRect: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1), scale: CGFloat = 1) -> Shading {
            Shading(property: .tiledImage(image: image, origin: origin, sourceRect: sourceRect, scale: scale))
        }
        public static func shader(_ shader: Shader, bounds: CGRect = .zero) -> Shading {
            Shading(property: .shader(shader: shader, bounds: bounds))
        }
        public static func meshGradient(_ mesh: MeshGradient) -> Shading {
            Shading(property: .meshGradient(mesh: mesh))
        }
    }

    public func resolve(_ shading: Shading) -> Shading {
        Shading(storage: .resolved(shading.resolve(in: storage, levels: 256) ?? .color(ResolvedShading.clearColor)))
    }

    public struct GradientOptions: OptionSet, Sendable {
        public let rawValue: UInt32
        public init(rawValue: UInt32) { self.rawValue = rawValue }

        public static var `repeat`      : GradientOptions { .init(rawValue: 1) }
        public static var mirror        : GradientOptions { .init(rawValue: 2) }
        public static var linearColor   : GradientOptions { .init(rawValue: 4) }
    }

    public func fill(_ path: Path, with shading: Shading, style: FillStyle = FillStyle()) {
        if shading.properties.isEmpty { return }
        storage.shared.shape.setPath(path, style: style, shapeDistance: storage.shapeDistance)
        var shading = shading
        if let resolvedStyle = pathStyle(&shading) {
            resolvedStyle.draw(path, style: .fill(style), in: self, bounds: nil)
            return
        }
        shading = storage.shared.setShading(shading, in: self)
        drawPreparedFill(path, shading: shading, style: style, source: storage.shared.shape)
    }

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
        if storage.state.pointee.style is RBDisplayList.ColorMatrixStyle,
           RBCoverage.Primitive(path: path) != nil,
           shading.properties.count == 1, case .color = shading.properties[0],
           drawWithPreparedStyle(includingColorMatrix: true, content: {
               $0.fill(path, with: shading, style: style)
           }) { return }
        if drawCustomRoot(path, shading: shading, style: style) { return }
        if drawPathRoot(path, shading: shading, style: style) { return }
        if let paint = RBFill.Image.recording(shading),
           drawImageRoot(path, paint: paint, style: style) { return }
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
            if bounds.isEmpty { return }
            if var receiver = resolvingClips(item.clip, primitiveBounds: bounds) {
                receiver.transform = item.transform
                primitive.coverage = item.coverage
                let images = receiver.drawingBackend.prepareCustomImages(item.fill.closure)
                if let pass = receiver.beginRenderPass(enableStencil: false, enableMSAA: false) {
                    let encoded = receiver.encodeCustomShaderShadingCommand(renderPass: pass,
                        shader: shader, preparedImages: images, boundingRect: paintBounds, stencil: .ignore,
                        blendState: .opaque, primitive: primitive, customFill: item.fill)
                    pass.end()
                    if encoded {
                        guard receiver.drawSource(coverage: .primitive(primitive, coversMesh: !style.isAntialiased)) else { return }
                        recordContentBounds(path.boundingBoxOfPath)
                        return
                    }
                }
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
            let usesCustomColor = storage.state.pointee.style?.executionStyles.first is
                RBDisplayList.FilterStyle<RBFilter.Custom>
            let usesCustomEffect = storage.state.pointee.style?.executionStyles.first is
                RBDisplayList.CustomEffectStyle
            if usesCustomPaint || usesCustomColor || usesCustomEffect,
               let context = resolvingClips(recordedClipValues, roundingRectangles: true),
               context.storage.state.pointee.maskTexture == nil {
                context.fill(path, with: shading, style: style)
                return
            }
        }
        if drawThresholdLayer(path, shading: shading, fillStyle: style) {
            recordContentBounds(path.boundingBoxOfPath)
            return
        }
        finish()
        if isSourceBoundsOutsideDestination(path.boundingBoxOfPath) {
            recordContentBounds(path.boundingBoxOfPath)
            return
        }
        if drawWithGradientColorFunctions(shading: shading, content: {
            $0.fill(path, with: $1, style: style)
        }) { return }
        if drawWithSolidColorFunctions(path: path, shading: shading, content: {
            $0.fill(path, with: $1, style: style)
        }) { return }
        func drawSampledPrimitiveShadow() -> Bool {
            let styles = storage.state.pointee.style?.executionStyles ?? []
            guard recording == nil, !drawingBackend.hasExtendedFilterInput,
                  styles.count == 1,
                  let shadow = styles[0] as? RBDisplayList.ShadowStyle,
                  shadow.options.isEmpty, shadow.filterOptions.isEmpty,
                  shadow.blendMode == .normal,
                  shadow.radius.isFinite, shadow.radius > 0,
                  shadow.offset.x.isFinite, shadow.offset.y.isFinite,
                  RBDisplayList.Style.isFiniteInvertible(shadow.transform),
                  blendMode == .normal, colorFormat == .rgba8Unorm,
                  RBDrawingStateGetDefaultColorSpace(storage.state) == .sRGB,
                  storage.state.pointee.maskTexture == nil,
                  storage.state.pointee.clipScissorRect == nil,
                  recordedClips.isEmpty, !style.isEOFilled, style.isAntialiased,
                  opacity.isFinite, opacity > 0, opacity <= 1,
                  RBDisplayList.Style.isFiniteInvertible(transform),
                  RBDisplayList.Style.isFiniteInvertible(viewTransform),
                  shading.properties.count == 1,
                  case let .color(color) = shading.properties[0],
                  var source = FilledPrimitive(path: path, color: color.resolve(in: environment)),
                  source.aspect != 1 else { return false }
            if let clip = shadow.clip {
                // A hard rectangular output clip covering the entire receiver
                // does not change either item in the shadow group. Keep that
                // clip on the recorded Style while using the same raster basis
                // as the otherwise identical unclipped group.
                guard clip.isRectangular else { return false }
                let pixels = viewTransform.concatenating(CGAffineTransform(
                    a: viewport.width * 0.5, b: 0, c: 0, d: -viewport.height * 0.5,
                    tx: viewport.midX, ty: viewport.midY))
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
            func drawPair(in destination: GraphicsContext) -> Bool {
                let worldToPixels = destination.viewTransform.concatenating(
                    CGAffineTransform(a: destination.viewport.width * 0.5, b: 0,
                        c: 0, d: -destination.viewport.height * 0.5,
                        tx: destination.viewport.midX, ty: destination.viewport.midY))
                let offset = CGPoint(
                    x: shadow.transform.a * shadow.offset.x + shadow.transform.c * shadow.offset.y,
                    y: shadow.transform.b * shadow.offset.x + shadow.transform.d * shadow.offset.y)
                let pixelOffset = CGPoint(x: worldToPixels.a * offset.x + worldToPixels.c * offset.y,
                                          y: worldToPixels.b * offset.x + worldToPixels.d * offset.y)
                guard var input = destination.makeLayerContext(pixelExtent:
                    destination.viewport.offsetBy(dx: -pixelOffset.x, dy: -pixelOffset.y)) else { return false }
                input.transform = transform
                input.opacity = 1
                input.blendMode = .normal
                let inputStyle = RBDisplayList.FilterStyle(builder: input.storage.destinationList.builder,
                    filter: RBFilter.GaussianBlur(radius: shadow.radius, options: []),
                    transform: shadow.transform, hasClip: false, filterOptions: shadow.filterOptions)
                input.storage.state.pointee.installPreparedStyle(inputStyle)
                var sourceEncoded = false
                func drawInput(_ context: GraphicsContext) {
                    guard let pass = context.beginRenderPass(enableStencil: false) else { return }
                    sourceEncoded = context.encodePrimitive(renderPass: pass, primitive: source,
                        transform: transform, blendState: .opaque, mayDiscardAlpha: false)
                    pass.end()
                    if sourceEncoded { sourceEncoded = context.drawSource(coverage: .primitive(source)) }
                }
                if !input.drawWithExtendedFilterInput(bounds: path.boundingBoxOfPath,
                    // This closure encodes an already resolved Primitive and
                    // requires a raster backend, not a recording context.
                    minimumScale: 0, preparesStyle: false, content: drawInput) {
                    drawInput(input)
                }
                guard sourceEncoded else { return false }
                input.finish()
                let color = Color(shadow.color.resolved).backendColor(in: environment)
                var matrix = ColorMatrix.zero
                matrix.r5 = Float(color.r)
                matrix.g5 = Float(color.g)
                matrix.b5 = Float(color.b)
                matrix.a4 = Float(color.a)
                var receiver = destination
                receiver.transform = .identity
                guard let shadowPass = receiver.beginRenderPass(viewport: receiver.viewport,
                    renderTarget: receiver.backdrop, loadAction: .load, clearColor: .clear,
                    useStencil: false, useMSAA: false) else { return false }
                let frame = CGRect(origin: -receiver.contentOffset,
                                   size: receiver.viewport.size / receiver.contentScaleFactor)
                let shadowEncoded = receiver.encodeColorMatrixFilter(renderPass: shadowPass,
                    frame: frame, texture: input.backdrop, textureFrame: input.viewport,
                    colorMatrix: matrix, blendState: .premultipliedAlphaBlend, color: .white)
                shadowPass.end()
                guard shadowEncoded else { return false }
                // The foreground keeps the receiving layer's raster basis;
                // copying the expanded filter source changes its edge coverage.
                guard let pass = destination.beginRenderPass(viewport: destination.viewport,
                    renderTarget: destination.backdrop, loadAction: .load, clearColor: .clear,
                    useStencil: false, useMSAA: false) else { return false }
                let encoded = destination.encodePrimitive(renderPass: pass, primitive: source,
                    transform: transform, blendState: .premultipliedAlphaBlend)
                pass.end()
                return encoded
            }
            if groupOpacity == 1 {
                _ = drawPair(in: self)
                return true
            }
            guard var group = makeLayerContext(pixelExtent: viewport) else { return true }
            group.transform = transform
            guard drawPair(in: group), let copy = beginRenderPass(enableStencil: false) else { return true }
            let frame = CGRect(origin: -contentOffset, size: viewport.size / contentScaleFactor)
            var receiver = self
            receiver.transform = .identity
            let copied = receiver.encodeDrawTextureCommand(renderPass: copy, texture: group.backdrop,
                frame: frame, transform: .identity, textureFrame: group.viewport,
                blendState: .opaque, color: .white)
            copy.end()
            guard copied, let output = beginRenderPassBackdropTarget() else { return true }
            drawingBackend.encodePrimitiveGroup(renderPass: output, opacity: groupOpacity)
            output.end()
            if let reset = beginRenderPass(enableStencil: false) { reset.end() }
            return true
        }
        if drawSampledPrimitiveShadow() {
            recordContentBounds(path.boundingBoxOfPath)
            return
        }
        let shadowPrimitive = analyticShadowPrimitive(path, shading: shading, style: style)
        if let shadowPrimitive, let group = PrimitiveShadowGroup(source: shadowPrimitive, context: self) {
            // Both paints have analytic coverage. Their vertices and opacity
            // composite belong to the receiving viewport.
            group.draw(in: self)
            recordContentBounds(path.boundingBoxOfPath)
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

        if drawPrimitiveRoot(path, shading: shading, style: style) { return }

        if let plane = SolidColorPlane(path: path, shading: shading, style: style, context: self) {
            plane.draw(in: self)
            recordContentBounds(path.boundingBoxOfPath,
                                transparent: plane.primitive.color.w == 0)
            return
        }

        if let primitive = shadowPrimitive {
            if let renderPass = beginRenderPass(enableStencil: false, enableMSAA: false) {
                let encoded = encodePrimitive(renderPass: renderPass, primitive: primitive, transform: transform)
                renderPass.end()
                if encoded {
                    let alpha = primitive.color.w
                    let color = alpha == 0 ? SIMD4<Float>.zero : SIMD4(
                        primitive.color.x / alpha, primitive.color.y / alpha, primitive.color.z / alpha, alpha)
                    guard drawSource(primitive: primitive, colorOperations: true, colorInput: color) else { return }
                    recordContentBounds(path.boundingBoxOfPath)
                    return
                }
            }
        }

        // Retained shader inputs use analytic hard coverage even at a curved
        // boundary. An ellipse is a radial primitive with a separate x aspect.
        func drawHardShaderEllipse() -> Bool {
            guard !style.isEOFilled, !style.isAntialiased, case .ellipse = path.storage,
                  blendMode == .normal, RBDisplayList.Style.isFiniteInvertible(transform),
                  drawingBackend.copiesLayerContents ||
                    storage.state.pointee.style?.executionStyles.first.map({
                        $0 is RBDisplayList.FilterStyle<RBFilter.Custom> || $0 is RBDisplayList.CustomEffectStyle
                    }) == true,
                  shading.properties.count == 1, case let .color(color) = shading.properties[0],
                  var primitive = FilledPrimitive(path: path, color: color.resolve(in: environment),
                                                  colorSpace: renderTargets.colorSpace) else { return false }
            primitive.isAntialiased = false
            var input = self
            let cropped = storage.state.pointee.style != nil
            if cropped {
                let pixels = viewTransform.concatenating(CGAffineTransform(
                    a: viewport.width * 0.5, b: 0, c: 0, d: -viewport.height * 0.5,
                    tx: viewport.midX, ty: viewport.midY))
                let bounds = path.boundingBoxOfPath.applying(transform).intersectionBounds(deviceClipBoundingRect)
                let extent = bounds.applying(pixels).integral.insetBy(dx: -1, dy: -1)
                guard !bounds.isNull, !bounds.isEmpty,
                      [extent.minX, extent.minY, extent.width, extent.height].allSatisfy(\.isFinite),
                      extent.width > 0, extent.height > 0,
                      extent.width < CGFloat(Int32.max), extent.height < CGFloat(Int32.max),
                      var layer = makeLayerContext(pixelExtent: extent) else { return false }
                layer.transform = transform
                guard let clipped = layer.resolvingClips(recordedClipValues) else { return false }
                input = clipped
            }
            guard let pass = input.beginRenderPass(enableStencil: false, enableMSAA: false) else { return false }
            let encoded = input.encodePrimitive(renderPass: pass, primitive: primitive, transform: transform)
            pass.end()
            if encoded {
                if cropped {
                    guard input.applyMaskToSource(),
                          let output = beginRenderPass(enableStencil: false) else { return false }
                    let copied = encodeDrawTextureCommand(renderPass: output, texture: input.sourceTexture,
                        frame: CGRect(origin: -input.contentOffset, size: input.viewport.size / contentScaleFactor),
                        transform: .identity, textureFrame: input.viewport, blendState: .opaque, color: .white)
                    output.end()
                    guard copied else { return false }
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
        if drawHardShaderEllipse() { return }

        var geometry: StencilPathFillGeometry?
        var resolvedShading: Shading?
        var primitiveItem: RBDisplayList.GenericItem<RBCoverage.Primitive, RBFill.Color>?
        let receiving: GraphicsContext?
        let receivesNormalizedMask = colorFormat == .rgba8Unorm ||
            (colorFormat == .bgra8Unorm && blendMode == .normal)
        if storage.state.pointee.style == nil, (blendMode == .normal || blendMode == .copy),
           opacity.isFinite, (0...1).contains(opacity),
           receivesNormalizedMask, !recordedClips.isEmpty,
           maskTexture !== deviceResources.defaultMaskTexture || storage.state.pointee.clipScissorRect != nil,
           RBDisplayList.Style.isFiniteInvertible(transform),
           shading.properties.count == 1, case let .color(color) = shading.properties[0] {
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
            if let primitiveItem { output?.transform = primitiveItem.transform }
            receiving = output
        } else { receiving = nil }
        let hasFiniteFillState = opacity.isFinite && (0...1).contains(opacity) &&
            RBDisplayList.Style.isFiniteInvertible(transform)
        let drawsUnmaskedFiniteFill = hasFiniteFillState &&
            ((storage.state.pointee.maskTexture == nil && recordedClips.isEmpty) || receiving != nil)
        let drawsNormalPrimitive = blendMode == .normal && drawsUnmaskedFiniteFill
        let drawsShadowPathSource: Bool
        if case .path = path.storage,
           let styles = storage.state.pointee.style?.executionStyles,
           styles.count == 1, styles[0] is RBDisplayList.ShadowStyle {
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
           shading.properties.count == 1,
           case let .color(color) = shading.properties[0] {
            let resolvedColor = primitiveItem?.fill.value.resolved ?? color.resolve(in: environment)
            if var primitive = FilledPrimitive(path: path, color: resolvedColor, colorSpace: renderTargets.colorSpace),
               primitive.aspect == 1 || drawsReplacementPrimitive || drawsNormalPrimitive ||
                (style.isAntialiased && drawsDestructivePath) {
                primitive.isAntialiased = style.isAntialiased
                if let primitiveItem { primitive.coverage = primitiveItem.coverage }
                if let pass = (receiving ?? self).beginRenderPass(enableStencil: false, enableMSAA: false) {
                    let encoded = encodePrimitive(renderPass: pass,
                                                  primitive: primitive,
                                                  transform: primitiveItem?.transform ?? transform,
                                                  blendState: .opaque,
                                                  mayDiscardAlpha: false)
                    pass.end()
                    if encoded {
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
        }
        if drawsNormalPrimitive || drawsReplacementPrimitive || drawsDestructivePath,
           !hasFilters, colorFormat == .rgba8Unorm,
           RBDrawingStateGetDefaultColorSpace(storage.state) == .sRGB,
           shading.properties.count == 1,
           var primitive = FilledPrimitive(path: path, color: Color.white.resolve(in: environment)),
           let image = lineStrokeImage(shading) {
            primitive.isAntialiased = style.isAntialiased
            if let pass = beginRenderPass(enableStencil: false, enableMSAA: false) {
                let encoded = encodeRepeatedImage(renderPass: pass, image: image.image,
                    origin: image.origin, sourceRect: image.sourceRect, scale: image.scale,
                    stencil: .ignore, blendState: .opaque, primitive: primitive, imagePaint: image.paint)
                pass.end()
                if encoded {
                    guard drawSource(coverage: .primitive(primitive, coversMesh: !style.isAntialiased)) else { return }
                    recordContentBounds(path.boundingBoxOfPath)
                    return
                }
            }
        }
        if drawsNormalPrimitive || drawsReplacementPrimitive,
           !hasFilters, colorFormat == .rgba8Unorm,
           RBDrawingStateGetDefaultColorSpace(storage.state) == .sRGB,
           shading.properties.count == 1,
           var primitive = FilledPrimitive(path: path, color: Color.white.resolve(in: environment)),
           let gradient = lineStrokeGradient(shading) {
            primitive.isAntialiased = style.isAntialiased
            if let pass = beginRenderPass(enableStencil: false, enableMSAA: false) {
                let encoded = encodeGradient(renderPass: pass, gradient: gradient.gradient,
                    geometry: gradient.geometry, options: gradient.options, stencil: .ignore,
                    blendState: .opaque, bounds: .null, primitive: primitive,
                    constantColor: gradient.constantColor)
                pass.end()
                if encoded {
                    guard drawSource(coverage: .primitive(primitive, coversMesh: drawsHardReplacement),
                                     colorOperations: shading.supportsColorOperations,
                                     colorInput: shading.resolvedColorInput) else { return }
                    recordContentBounds(path.boundingBoxOfPath)
                    return
                }
            }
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
            let clipToPixels = CGAffineTransform(
                a: viewport.width * 0.5, b: 0,
                c: 0, d: -viewport.height * 0.5,
                tx: viewport.midX, ty: viewport.midY)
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
                            if drawingBackend.renderPathSource(source.coverage, color: source.color,
                                coordinates: drawingCoordinates) {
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
                        if let plane = gradientPlaneBounds,
                           let gradient = lineStrokeGradient(resolved) {
                            masked.encodeGradient(renderPass: pass, gradient: gradient.gradient,
                                geometry: gradient.geometry, options: gradient.options,
                                stencil: .ignore, blendState: .opaque, bounds: .null,
                                planeBounds: plane, constantColor: gradient.constantColor)
                        } else {
                            masked.encodeShadingBoxCommand(renderPass: pass,
                                                           resolvedShading: prepared.shading,
                                                           preparedImages: prepared.images,
                                                           stencil: .ignore,
                                                           blendState: .opaque,
                                                           bounds: path.boundingBoxOfPath,
                                                           coversViewport: true)
                        }
                        pass.end()
                        guard masked.applyMaskToSource() else { return }
                        guard (receiving ?? self).drawSource(coverage: .fill(path, style, mask: mask),
                                                             colorOperations: resolved.supportsColorOperations,
                                                             colorInput: resolved.resolvedColorInput) else { return }
                        recordContentBounds(path.boundingBoxOfPath,
                                            transparent: isTransparentNormalSource(resolved))
                        return
                    }
                }
            }
        }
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
                    if constant.color.opacity == 0, compositeTransparentSource() {
                        recordContentBounds(path.boundingBoxOfPath,
                                            transparent: true)
                        return
                    }
                    if !style.isEOFilled, drawSolidRoundedSource(path: path,
                        geometry: prepared, color: color,
                        antialiased: !environment.disableMSAA && style.isAntialiased) {
                        guard drawSource() else { return }
                        recordContentBounds(path.boundingBoxOfPath)
                        return
                    }
                }
            }
        }

        let isAntialiased = self.environment.disableMSAA == false && style.isAntialiased
        let resolved = resolvedShading ?? resolvedDrawingShading(shading, bounds: path.boundingBoxOfPath)
        let prepared = prepareShadingForDrawing(resolved, bounds: path.boundingBoxOfPath)
        if let renderPass = self.beginRenderPass(enableStencil: true, enableMSAA: isAntialiased) {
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
                if let plane = gradientPlaneBounds,
                   let gradient = lineStrokeGradient(resolved) {
                    encodeGradient(renderPass: renderPass, gradient: gradient.gradient,
                        geometry: gradient.geometry, options: gradient.options,
                        stencil: stencil, blendState: .opaque, bounds: .null,
                        planeBounds: plane, constantColor: gradient.constantColor)
                } else {
                    encodeShadingBoxCommand(renderPass: renderPass,
                                            resolvedShading: prepared.shading,
                                            preparedImages: prepared.images,
                                            stencil: stencil,
                                            blendState: .opaque,
                                            bounds: path.boundingBoxOfPath,
                                            shaderGeometryBounds: shaderGeometryBounds)
                }
                guard drawingBackend.endSourcePass(renderPass, scissor: sourceScissorRect,
                                                   target: sourceTexture) else { return }
                guard self.drawSource(coverage: .fill(path, style),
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
                                        color: Color, antialiased: Bool) -> Bool {
        guard case let .roundedRect(shape) = path.storage, shape.style == .circular,
              let cornerSize = shape.radii.cornerSize else { return false }
        let width = cornerSize.width, height = cornerSize.height
        guard width.isFinite, height.isFinite, width > 0, height > 0,
              width <= shape.rect.width * 0.5, height <= shape.rect.height * 0.5,
              RBDisplayList.Style.isFiniteInvertible(transform.concatenating(viewTransform)),
              geometry.vertices.allSatisfy({ $0.0.isFinite && $0.1.isFinite }) else { return false }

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
            if positive && negative { return false }
        }
        guard positive || negative else { return false }
        let color = _premultipliedVertexColor(color.backendColor(in: environment))
        let vertices = geometry.vertices.map {
            _Vertex(position: $0, texcoord: (0, 0), color: color)
        }
        // Keep per-sample color storage and resolve before normal composition.
        guard let vertexBuffer = makeBuffer(vertices),
              let indexBuffer = makeBuffer(geometry.triangleIndices),
              let pass = beginRenderPass(enableStencil: false, enableMSAA: antialiased) else { return false }
        defer { pass.end() }
        guard let state = deviceResources.renderState(frame: drawingBackend.renderFrame, shader: .solidColor,
                                               colorFormat: pass.colorFormat,
                                               depthFormat: pass.depthFormat,
                                               blendState: .opaque,
                                               sampleCount: pass.sampleCount),
            let depth = deviceResources.depthStencilState(.ignore) else { return false }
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
        return drawingBackend.endSourcePass(pass, scissor: sourceScissorRect, target: sourceTexture)
    }

    public func stroke(_ path: Path, with shading: Shading, style: StrokeStyle, isAntialiased: Bool) {
        stroke(path, with: shading, style: style, isAntialiased: isAntialiased,
               primitiveIsAntialiased: storage.shared.shape.isAntialiased)
    }

    func stroke(_ path: Path, with shading: Shading, style: StrokeStyle,
                isAntialiased: Bool, primitiveIsAntialiased: Bool,
                preparesShading: Bool = true, preparesGeometry: Bool = true) {
        if shading.properties.isEmpty { return }
        let halfWidth = style.lineWidth * 0.5
        // Selection and offscreen inputs must include caps and joins, not just
        // the centerline. Dash subdivision does not narrow this geometry bound.
        var boundsStyle = style
        boundsStyle.dash = []
        boundsStyle.dashPhase = 0
        let strokeBounds = path.boundingBoxOfPath.insetBy(dx: -halfWidth, dy: -halfWidth)
            .union(path.strokedPath(boundsStyle).boundingBoxOfPath)
        var shading = shading
        if isAntialiased, let resolvedStyle = pathStyle(&shading) {
            resolvedStyle.draw(path, style: .stroke(style), in: self, bounds: nil)
            return
        }
        if preparesGeometry {
            // Direct/replay adapters carry a captured mode. Restore that input
            // before constructing geometry instead of reading later scratch.
            storage.shared.shape.setRenderingMode(
                style: .init(antialiased: primitiveIsAntialiased), shapeDistance: storage.shapeDistance)
            storage.shared.shape.setStrokedPath(path, style: style)
        }
        if preparesShading { shading = storage.shared.setShading(shading, in: self) }
        if shading.properties.isEmpty { return }
        if recording != nil, record(bounds: strokeBounds,
                                    .stroke(path, shading, style, isAntialiased: isAntialiased,
                                            primitiveIsAntialiased: primitiveIsAntialiased),
                                    source: storage.shared.shape) { return }
        drawingBackend.device.withQueueContext {
            drawPreparedStroke(path, shading: shading, style: style,
                               isAntialiased: isAntialiased,
                               primitiveIsAntialiased: primitiveIsAntialiased, bounds: strokeBounds)
        }
    }

    // Keep prepared image owners stable until their consuming passes register
    // Frame references, including immediate execution and recorded fallback.
    private func drawPreparedStroke(_ path: Path, shading: Shading, style: StrokeStyle,
                                    isAntialiased: Bool, primitiveIsAntialiased: Bool,
                                    bounds strokeBounds: CGRect) {
        if drawStrokeRoot(path, shading: shading, style: style, isAntialiased: isAntialiased,
                          primitiveIsAntialiased: primitiveIsAntialiased, bounds: strokeBounds) { return }
        if isAntialiased, encodeSmoothStrokeSource(path, style: style, shading: shading) {
            guard drawSource() else { return }
            recordContentBounds(strokeBounds, transparent: isTransparentNormalSource(shading))
            return
        }
        if drawWithGradientColorFunctions(shading: shading, content: {
            $0.stroke(path, with: $1, style: style, isAntialiased: isAntialiased,
                      primitiveIsAntialiased: primitiveIsAntialiased)
        }) { return }
        if case let .backdrop(color) = shading.properties.first {
            drawBackdrop(color, coverage: .stroke(path, style, antialiased: isAntialiased),
                bounds: strokeBounds)
            return
        }
        if storage.state.pointee.style != nil,
           isSourceBoundsOutsideDestination(strokeBounds) {
            return
        }
        let imageLine = !isAntialiased && FilledPrimitive.StrokeLine(path: path, style: style)
            .map { $0.length > 0.00001 } == true ? lineStrokeImage(shading) : nil
        let shaderLine = !isAntialiased && FilledPrimitive.StrokeLine(path: path, style: style)
            .map { $0.length > 0.00001 } == true ? lineStrokeShader(shading) : nil
        let needsLineInput = imageLine != nil || shaderLine != nil
        if storage.state.pointee.style != nil, drawWithExtendedFilterInput(bounds: strokeBounds,
            minimumScale: needsLineInput ? 1 : nil, requiresInputLayer: needsLineInput,
            content: { $0.stroke(path, with: shading, style: style, isAntialiased: isAntialiased,
                                  primitiveIsAntialiased: primitiveIsAntialiased) }) { return }
        guard prepareColorFilterInput() else { return }

        if !isAntialiased, let gradient = lineStrokeGradient(shading),
           var primitive = FilledPrimitive(stroke: path, style: style,
                                           color: Color.white.resolve(in: environment)),
           let line = primitive.strokeLine, line.length > 0.00001 {
            guard var output = recordedClips.isEmpty ? self
                : resolvingClips(recordedClipValues, roundingRectangles: true,
                                 primitiveBounds: strokeBounds.applying(transform)) else { return }
            if output.storage.state.pointee.maskTexture != nil {
                let pixels = viewTransform.concatenating(CGAffineTransform(
                    a: viewport.width * 0.5, b: 0, c: 0, d: -viewport.height * 0.5,
                    tx: viewport.midX, ty: viewport.midY))
                let bounds = strokeBounds.applying(transform)
                    .intersectionBounds(output.deviceClipBoundingRect).applying(pixels).integral
                    .intersectionBounds(viewport)
                guard !bounds.isNull, !bounds.isEmpty else { return }
                output.copyOnWrite()
                output.storage.state.pointee.clipScissorRect =
                    output.storage.state.pointee.clipScissorRect.map { $0.intersectionBounds(bounds) } ?? bounds
            }
            // Rectangular clips remain a draw-scoped scissor. A mask instead
            // retains analytic edge coverage even for the hard line entry.
            primitive.isAntialiased = output.storage.state.pointee.maskTexture != nil &&
                output.recordedClips.contains {
                    if case let .path(path, style, options) = $0.contents,
                       style.isAntialiased, !options.contains(.inverse) {
                        switch path.storage {
                        case .rect, .ellipse: return true
                        default: break
                        }
                    }
                    return false
                }
            // A hard plane with opaque paint replaces its mesh domain even
            // when minimum-width geometry attenuates its output alpha. Keep
            // that receiving path separate from source-over composition.
            let replacesPlane = line.cap != .round && !gradient.gradient.stops.isEmpty &&
                gradient.gradient.stops.allSatisfy { Float16($0.color.opacity) == 1 } &&
                opacity == 1 && blendMode == .normal &&
                output.storage.state.pointee.style == nil &&
                output.storage.state.pointee.maskTexture == nil
            let pass = replacesPlane ? output.beginRenderPassBackdropTarget()
                : output.beginRenderPass(enableStencil: false, enableMSAA: false)
            guard let pass else { return }
            if replacesPlane {
                pass.encoder.setScissorRect(output.clippedSourceScissor(ScissorRect(
                    x: Int(viewport.minX), y: Int(viewport.minY),
                    width: Int(viewport.width), height: Int(viewport.height))))
            }
            let encoded = output.encodeGradient(renderPass: pass, gradient: gradient.gradient,
                geometry: gradient.geometry, options: gradient.options, stencil: .ignore,
                blendState: .opaque, bounds: .null, primitive: primitive,
                constantColor: gradient.constantColor)
            pass.end()
            if encoded {
                if !replacesPlane {
                    guard output.drawSource(coverage: .primitive(primitive, coversMesh: !primitive.isAntialiased),
                                            colorOperations: shading.supportsColorOperations,
                                            colorInput: shading.resolvedColorInput,
                                            sourceBounds: strokeBounds.applying(transform)) else { return }
                }
                recordContentBounds(strokeBounds, transparent: isTransparentNormalSource(shading))
                return
            }
        }

        if !isAntialiased, let image = imageLine,
           var primitive = FilledPrimitive(stroke: path, style: style,
                                           color: Color.white.resolve(in: environment)),
           let line = primitive.strokeLine, line.length > 0.00001,
           let output = recordedClips.isEmpty ? self
                : resolvingClips(recordedClipValues, roundingRectangles: true,
                                 primitiveBounds: strokeBounds.applying(transform)),
           output.storage.state.pointee.maskTexture == nil,
           let pass = output.beginRenderPass(enableStencil: false, enableMSAA: false) {
            primitive.isAntialiased = primitiveIsAntialiased
            let encoded = output.encodeRepeatedImage(renderPass: pass, image: image.image,
                origin: image.origin, sourceRect: image.sourceRect, scale: image.scale,
                stencil: .ignore, blendState: .opaque, primitive: primitive, imagePaint: image.paint)
            pass.end()
            if encoded {
                guard output.drawSource(coverage: .primitive(primitive, coversMesh: !primitive.isAntialiased),
                                        sourceBounds: strokeBounds.applying(transform)) else { return }
                recordContentBounds(strokeBounds, transparent: false)
                return
            }
        }

        if !isAntialiased, let shader = shaderLine,
           var primitive = FilledPrimitive(stroke: path, style: style,
                                           color: Color.white.resolve(in: environment)),
           var output = recordedClips.isEmpty ? self
                : resolvingClips(recordedClipValues, roundingRectangles: true,
                                 primitiveBounds: strokeBounds.applying(transform),
                                 customLineCoverage: true) {
            let hasMask = output.storage.state.pointee.maskTexture != nil
            if hasMask {
                let pixels = viewTransform.concatenating(CGAffineTransform(
                    a: viewport.width * 0.5, b: 0, c: 0, d: -viewport.height * 0.5,
                    tx: viewport.midX, ty: viewport.midY))
                let bounds = strokeBounds.applying(transform)
                    .intersectionBounds(output.deviceClipBoundingRect).applying(pixels).integral
                    .intersectionBounds(viewport)
                guard !bounds.isNull, !bounds.isEmpty else { return }
                output.copyOnWrite()
                output.storage.state.pointee.clipScissorRect =
                    output.storage.state.pointee.clipScissorRect.map { $0.intersectionBounds(bounds) } ?? bounds
            }
            // The source shape selected this mode before clip preparation.
            // Removing a covering inverse clip must not reset the line mode.
            primitive.isAntialiased = primitiveIsAntialiased
            let resolvedShader = shader.resolve(output)
            let images = output.drawingBackend.prepareCustomImages(resolvedShader.closure)
            guard let pass = output.beginRenderPass(enableStencil: false, enableMSAA: false) else { return }
            let encoded = output.encodeCustomShaderShadingCommand(
                renderPass: pass, shader: resolvedShader, preparedImages: images,
                boundingRect: shader.bounds.isNull ? path.boundingBoxOfPath : shader.bounds,
                stencil: .ignore, blendState: .opaque, primitive: primitive)
            pass.end()
            if encoded {
                // Smooth line coverage preserves the receiving mesh's uncovered pixels.
                guard output.drawSource(coverage: .primitive(primitive,
                                                     coversMesh: !hasMask && !primitive.isAntialiased,
                                                     includesPlaneAlpha: hasMask),
                    sourceBounds: strokeBounds.applying(transform)) else { return }
                recordContentBounds(strokeBounds, transparent: false)
                return
            }
        }

        if !isAntialiased, shading.properties.count == 1,
           case let .color(color) = shading.properties[0],
           var primitive = FilledPrimitive(stroke: path, style: style,
                                           color: color.resolve(in: environment)),
           let pass = beginRenderPass(enableStencil: false, enableMSAA: false) {
            // Preserve the mode selected before replayed clips or offscreen
            // inputs prepare another path in the shared scratch shape.
            primitive.isAntialiased = primitive.isAntialiased && primitiveIsAntialiased
            if primitive.kind == 2, primitive.strokeWidth > 0,
               storage.state.pointee.maskTexture != nil {
                // A masked rectangle stroke receives its own integer bounds.
                // The expanded hard mesh can otherwise paint an extra column
                // outside the stroke when the clip preserves outside pixels.
                let pixels = CGAffineTransform(translationX: contentOffset.x, y: contentOffset.y)
                    .concatenating(CGAffineTransform(scaleX: contentScaleFactor, y: contentScaleFactor))
                    .concatenating(CGAffineTransform(translationX: viewport.minX, y: viewport.minY))
                if let bounds = Self.pathClipBounds(for: Path(strokeBounds),
                    transform: transform.concatenating(pixels), viewport: viewport) {
                    let scissor = bounds.isNull || bounds.isEmpty
                        ? ScissorRect(x: 0, y: 0, width: 0, height: 0)
                        : ScissorRect(x: Int(bounds.minX), y: Int(bounds.minY),
                                      width: Int(bounds.width), height: Int(bounds.height))
                    pass.encoder.setScissorRect(clippedSourceScissor(scissor))
                }
            }
            let encoded = encodePrimitive(renderPass: pass, primitive: primitive,
                                          transform: transform, blendState: .opaque)
            pass.end()
            if encoded {
                let alpha = primitive.color.w
                let color = alpha == 0 ? SIMD4<Float>.zero : SIMD4(
                    primitive.color.x / alpha, primitive.color.y / alpha, primitive.color.z / alpha, alpha)
                guard drawSource(coverage: .primitive(primitive, coversMesh: !primitive.isAntialiased),
                                 colorOperations: true, colorInput: color,
                                 sourceBounds: strokeBounds.applying(transform)) else { return }
                recordContentBounds(strokeBounds,
                                     transparent: isTransparentNormalSource(shading))
                return
            }
        }

        let isAntialiased = self.environment.disableMSAA == false && isAntialiased
        let resolved = resolvedDrawingShading(shading, bounds: path.boundingBoxOfPath)
        let prepared = prepareShadingForDrawing(resolved, bounds: path.boundingBoxOfPath)
        if let renderPass = self.beginRenderPass(enableStencil: true, enableMSAA: isAntialiased) {
            if self.encodeStencilPathStrokeCommand(renderPass: renderPass,
                                                   path: path,
                                                   style: style) {
                self.encodeShadingBoxCommand(renderPass: renderPass,
                                             resolvedShading: prepared.shading,
                                             preparedImages: prepared.images,
                                             stencil: .testNonZero,
                                             blendState: .opaque,
                                             bounds: path.boundingBoxOfPath,
                                             coversViewport: true)
                guard drawingBackend.endSourcePass(renderPass, scissor: sourceScissorRect,
                                                   target: sourceTexture) else { return }
                guard self.drawSource(coverage: .stroke(path, style, antialiased: isAntialiased),
                                      colorOperations: resolved.supportsColorOperations, colorInput: resolved.resolvedColorInput) else { return }
                self.recordContentBounds(strokeBounds,
                                         transparent: isTransparentNormalSource(resolved))
            } else {
                renderPass.end()
            }
        }
    }

    public func stroke(_ path: Path, with shading: Shading, style: StrokeStyle) {
        storage.shared.shape.setStrokedPath(path, style: style)
        // Provider preparation can retain a different kind of paint. Select
        // its receiver after the shared setter has completed exactly once.
        let drawingShading: Shading
        let preparesShading: Bool
        if case .gradient = shading.storage {
            drawingShading = storage.shared.setShading(shading, in: self)
            preparesShading = false
        } else {
            drawingShading = shading
            preparesShading = true
        }
        let isAntialiased: Bool
        if let line = FilledPrimitive.StrokeLine(path: path, style: style), line.length > 0.00001,
           (lineStrokeGradient(drawingShading) != nil || lineStrokeImage(drawingShading) != nil ||
            lineStrokeShader(drawingShading) != nil) {
            isAntialiased = false
        } else if drawingShading.properties.count == 1, case .color = drawingShading.properties[0],
           FilledPrimitive.supportsStroke(path, style: style) {
            isAntialiased = false
        } else {
            isAntialiased = environment.pathStrokeAntialiasing && storage.shared.shape.isAntialiased
        }
        stroke(path, with: drawingShading, style: style, isAntialiased: isAntialiased,
               primitiveIsAntialiased: storage.shared.shape.isAntialiased,
               preparesShading: preparesShading, preparesGeometry: false)
    }

    public func stroke(_ path: Path, with shading: Shading, lineWidth: CGFloat = 1) {
        stroke(path, with: shading, style: StrokeStyle(lineWidth: lineWidth))
    }

    private func lineStrokeImage(_ shading: Shading)
        -> (image: GraphicsImage, origin: CGPoint, sourceRect: CGRect, scale: CGFloat,
            paint: RBFill.Image?)? {
        switch shading.storage {
        case let .tiledImage(image, origin, sourceRect, scale):
            let resolved = resolve(image).resolved
            guard resolved.maskColor == nil else { return nil }
            return (resolved, origin, sourceRect, scale, nil)
        case let .resolved(.tiledImage(image, origin, sourceRect, scale)):
            guard image.maskColor == nil else { return nil }
            return (image, origin, sourceRect, scale, nil)
        case let .resolved(.fillImage(paint)):
            return (paint.image, .zero, CGRect(x: 0, y: 0, width: 1, height: 1), 1, paint)
        default: return nil
        }
    }

    private func lineStrokeShader(_ shading: Shading)
        -> (resolve: (GraphicsContext) -> RBShader, bounds: CGRect)? {
        let hardRectangles = recordedClips.allSatisfy { clip in
            if case let .path(path, style, options) = clip.contents,
               !style.isAntialiased, !options.contains(.inverse),
               case .rect = path.storage { return true }
            return false
        }
        // Retain the line's own geometry when a draw-local mask owns clipping.
        // Layer consumers without a known line mask retain the fallback.
        guard recordedClips.isEmpty ? storage.state.pointee.maskTexture == nil : true,
              hardRectangles || storage.state.pointee.style == nil &&
                (blendMode == .normal || blendMode == .copy),
              recordedClips.allSatisfy({ clip in
            switch clip.contents {
            case .path: return true
            case .layer, .item, .glyphs:
                return clip.hardRectangleLayer != nil
            }
        }) else { return nil }
        switch shading.storage {
        case let .shader(shader, bounds):
            // Admission does not resolve paint resources. The selected source
            // context owns that resolution once, immediately before encoding.
            return ({ shader.makeRBShader(in: $0.environment, context: $0) }, bounds)
        case let .resolved(.shader(shader, bounds)):
            guard let resolved = shader.rbShader else { return nil }
            return ({ _ in resolved }, bounds)
        default: return nil
        }
    }

    public func stroke(_ path: Path, with shading: Shading, lineWidth: CGFloat = 1, isAntialiased: Bool) {
        stroke(path, with: shading, style: StrokeStyle(lineWidth: lineWidth), isAntialiased: isAntialiased)
    }

    func encodeStencilPathStrokeCommand(renderPass: RenderCommandPass,
                                        path: Path, style: StrokeStyle) -> Bool {
        drawingBackend.encodeStencilPathStrokeCommand(renderPass: renderPass,
            path: path, style: style, coordinates: drawingCoordinates)
    }

    func encodeTessellatedPathStrokeCommand(renderPass: RenderCommandPass,
                                        path: Path, style: StrokeStyle) -> Bool {
        drawingBackend.encodeTessellatedPathStrokeCommand(renderPass: renderPass,
            path: path, style: style, coordinates: drawingCoordinates)
    }

    func encodeStencilPathFillCommand(
        renderPass: RenderCommandPass,
        path: Path,
        pathTransform: CGAffineTransform? = nil
    ) -> Bool {
        drawingBackend.encodeStencilPathFillCommand(renderPass: renderPass, path: path,
            pathTransform: pathTransform, coordinates: drawingCoordinates)
    }

    func resolvedDrawingShading(_ shading: Shading, bounds: CGRect) -> Shading {
        switch shading.storage {
        case let .levels(levels):
            guard let first = levels.first else { return Shading(palette: []) }
            return resolvedDrawingShading(first, bounds: bounds)
        case let .resolved(.levels(levels)):
            guard let first = levels.first else { return Shading(palette: []) }
            return Shading(storage: .resolved(first))
        case .resolved:
            return shading
        default: break
        }
        var property = shading.properties.first
        if case .foreground = property {
            property = .style(style: ForegroundStyle())
        }
        if case let .style(style) = property {
            var shape = _ShapeStyle_Shape(
                operation: .resolveStyle(name: .foreground, levels: 0..<1),
                environment: environment
            )
            style._apply(to: &shape)
            if case let .pack(pack) = shape.result,
               let value = pack.styles.first(where: { $0.key.name == .foreground && $0.key._level == 0 })?.style {
                property = .resolved(.style(value))
            } else {
                property = shape.resolvedShading?.properties.first
                    ?? .resolved(.style(_ShapeStyle_Pack.Style(.color(ResolvedShading.clearColor))))
            }
        }

        if case let .color(color) = property {
            property = .color(color: Color(color.resolveHDR(in: environment)))
        } else if case let .shader(shader, shaderBounds) = property {
            property = .resolved(.shader(shader.resolvePaint(in: environment, context: self), shaderBounds))
        }
        return property.map(Shading.init(property:)) ?? Shading(palette: [])
    }

    func encodeShadingBoxCommand(renderPass: RenderCommandPass,
                                shading: GraphicsContext.Shading,
                                preparedImages: [Result<RBTexture.Owner, any Error>] = [],
                                stencil: _Stencil,
                                blendState: BlendState,
                                bounds: CGRect = .null,
                                solidColorBounds: CGRect? = nil,
                                shaderGeometryBounds: CGRect? = nil,
                                coversViewport: Bool = false) {

        if shading.properties.isEmpty { return }
        encodeShadingBoxCommand(
            renderPass: renderPass,
            resolvedShading: resolvedDrawingShading(shading, bounds: bounds),
            preparedImages: preparedImages,
            stencil: stencil,
            blendState: blendState,
            bounds: bounds,
            solidColorBounds: solidColorBounds,
            shaderGeometryBounds: shaderGeometryBounds,
            coversViewport: coversViewport)
    }

    func encodeShadingBoxCommand(renderPass: RenderCommandPass,
                                resolvedShading: GraphicsContext.Shading,
                                preparedImages: [Result<RBTexture.Owner, any Error>] = [],
                                stencil: _Stencil,
                                blendState: BlendState,
                                bounds: CGRect = .null,
                                solidColorBounds: CGRect? = nil,
                                shaderGeometryBounds: CGRect? = nil,
                                coversViewport: Bool = false) {

        var vertices: [_Vertex] = []
        var shader: _Shader = .vertexColor

        let property = resolvedShading.properties.first

        if let property {
            switch property {
            case .backdrop:
                preconditionFailure("Backdrop shading requires a clipped destination layer.")
            case let .gradient(gradient, geometry, options):
                var value = gradient.resolve(in: environment)
                if case .gradient = gradient { value.colorSpace = .device }
                let resolved = ResolvedShading.gradient(value, geometry, options)
                encodeShadingBoxCommand(
                    renderPass: renderPass,
                    resolvedShading: .init(storage: .resolved(resolved)),
                    preparedImages: preparedImages,
                    stencil: stencil,
                    blendState: blendState,
                    bounds: bounds,
                    solidColorBounds: solidColorBounds,
                    shaderGeometryBounds: shaderGeometryBounds,
                    coversViewport: coversViewport)
                return
            case let .resolved(value):
                encodeResolvedShadingBoxCommand(
                    renderPass: renderPass,
                    shading: value,
                    preparedImages: preparedImages,
                    stencil: stencil,
                    blendState: blendState,
                    bounds: bounds,
                    solidColorBounds: solidColorBounds,
                    shaderGeometryBounds: shaderGeometryBounds,
                    coversViewport: coversViewport)
                return
            case .foreground:
                break
            case let .resolvedPaint(paint, paintBounds, opacity):
                guard let shading = paint.renderingShading(in: paintBounds ?? bounds, opacity: opacity) else {
                    return
                }
                encodeShadingBoxCommand(renderPass: renderPass, shading: shading,
                                        preparedImages: preparedImages,
                                        stencil: stencil, blendState: blendState,
                                        bounds: bounds, shaderGeometryBounds: shaderGeometryBounds,
                                        coversViewport: coversViewport)
                return
            case let .color(c):
                shader = .solidColor
                let color = solidShadingColor(c)
                vertices = solidColorVertices(color, bounds: solidColorBounds)
            case let .style(style):
                Log.err("ShapeStyle:\(style) not supported.")
                fatalError("ShapeStyle:\(style) should be resolved to GraphicsContext.Shading")

            case let .linearGradient(gradient, startPoint, endPoint, options):
                var value = gradient.resolve(in: environment)
                value.colorSpace = .device
                encodeLinearGradient(renderPass: renderPass,
                                     gradient: value,
                                     startPoint: startPoint,
                                     endPoint: endPoint,
                                     options: options,
                                     stencil: stencil,
                                     blendState: blendState,
                                     bounds: coversViewport ? .null : bounds)
                return
            case let .radialGradient(gradient, center, startRadius, endRadius, options):
                var value = gradient.resolve(in: environment)
                value.colorSpace = .device
                encodeGradient(renderPass: renderPass,
                               gradient: value,
                               geometry: .radial(center, startRadius, endRadius),
                               options: options,
                               stencil: stencil,
                               blendState: blendState,
                               bounds: coversViewport ? .null : bounds)
                return
            case let .conicGradient(gradient, center, angle, options):
                var value = gradient.resolve(in: environment)
                value.colorSpace = .device
                encodeGradient(renderPass: renderPass,
                               gradient: value,
                               geometry: .conic(center, angle),
                               options: options,
                               stencil: stencil,
                               blendState: blendState,
                               bounds: coversViewport ? .null : bounds)
                return
            case let .shader(shader, shaderBounds):
                _ = encodeCustomShaderShadingCommand(
                    renderPass: renderPass,
                    shader: shader.makeRBShader(in: environment, context: self),
                    preparedImages: preparedImages,
                    boundingRect: shaderBounds.isNull ? bounds : shaderBounds,
                    stencil: stencil,
                    blendState: blendState,
                    geometryBounds: shaderGeometryBounds)
                return
            case let .meshGradient(mesh):
                vertices = meshGradientVertices(mesh, bounds: bounds)
            case let .tiledImage(image, origin, sourceRect, scale):
                _ = encodeRepeatedImage(renderPass: renderPass,
                                        image: resolve(image).resolved,
                                        origin: origin,
                                        sourceRect: sourceRect,
                                        scale: scale,
                                        stencil: stencil,
                                        blendState: blendState)
                return
            }
        }

        self.encodeDrawCommand(renderPass: renderPass,
                               shader: shader,
                               stencil: stencil,
                               vertices: vertices,
                               texture: nil,
                               blendState: blendState)
    }
    func solidShadingColor(_ color: Color) -> Float4 {
        if renderTargets.colorSpace == .linearSRGB {
            let paint = RBFill.Color(value: RecordedColor(color.resolveHDR(in: environment)))
            let value = SIMD4<Float>(paint.prepare(in: .linearSRGB))
            return (value.x, value.y, value.z, value.w)
        }
        var result = _premultipliedVertexColor(color.backendColor(in: self.environment))
        if maskTexture.pixelFormat == .r16Float ||
           (storage.state.pointee.style?.executionStyles ?? []).contains(where: { $0 is RBDisplayList.AlphaThresholdStyle }) {
            let source = RecordedColor(color.resolveHDR(in: environment)).components
            result = (Float(Float16(source.x * source.w)), Float(Float16(source.y * source.w)),
                     Float(Float16(source.z * source.w)), source.w)
        }
        return result
    }

    func solidColorVertices(_ color: Float4, bounds: CGRect?) -> [_Vertex] {
        let box = bounds ?? CGRect(x: -1, y: -1, width: 2, height: 2)
        let vertex = { (x: Scalar, y: Scalar) in
            _Vertex(position: Vector2(x, y).float2, texcoord: (0, 0), color: color)
        }
        return [
            vertex(box.minX, box.minY), vertex(box.minX, box.maxY), vertex(box.maxX, box.minY),
            vertex(box.maxX, box.minY), vertex(box.minX, box.maxY), vertex(box.maxX, box.maxY)
        ]
    }
}

// (default) antialiase option for path-stroke
private struct PathStrokeAntialiasingKey: EnvironmentKey {
    static let defaultValue: Bool = true
}

extension EnvironmentValues {
    public var pathStrokeAntialiasing: Bool {
        get { self[PathStrokeAntialiasingKey.self] }
        set { self[PathStrokeAntialiasingKey.self] = newValue }
    }
}

// Option to disable MSAA for all drawings.
private struct DisableMSAAKey: EnvironmentKey {
    static let defaultValue: Bool = false
}

extension EnvironmentValues {
    public var disableMSAA: Bool {
        get { self[DisableMSAAKey.self] }
        set { self[DisableMSAAKey.self] = newValue }
    }
}
