//
//  File: GraphicsContext+Path.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

extension GraphicsContext {
    @inline(__always)
    static func premultipliedVertexColor(_ color: BackendColor) -> Float4 {
        let alpha = Float32(color.a)
        return (Float32(color.r) * alpha,
                Float32(color.g) * alpha,
                Float32(color.b) * alpha,
                alpha)
    }

    // Copies own their value metadata. Resolved resources are published before
    // handoff; providers and resource caches supply their own synchronization.
    public struct Shading: @unchecked Sendable {
        var singleProperty: Property? {
            let values = properties
            return values.count == 1 ? values[0] : nil
        }

        var supportsColorOperations: Bool {
            guard let property = singleProperty else { return false }
            return switch property {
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
            guard case let .color(color)? = singleProperty,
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

    public func stroke(_ path: Path, with shading: Shading, style: StrokeStyle, isAntialiased: Bool) {
        stroke(path, with: shading, style: style, isAntialiased: isAntialiased,
               primitiveIsAntialiased: storage.shared.shape.isAntialiased)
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
        } else if case .color? = drawingShading.singleProperty,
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

    func lineStrokeImage(_ shading: Shading)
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
            let window = paint.coordinateMode == 2 ? paint.window.cgRect
                : CGRect(x: 0, y: 0, width: 1, height: 1)
            return (paint.image, .zero, window, 1, paint)
        default: return nil
        }
    }

    func lineStrokeShader(_ shading: Shading)
        -> (resolve: (GraphicsContext) -> RBShader, bounds: CGRect)? {
        let clips = recordedClips
        let hardRectangles = clips.allSatisfy { clip in
            if case let .path(path, style, options) = clip.contents,
               !style.isAntialiased, !options.contains(.inverse),
               case .rect = path.storage { return true }
            return false
        }
        // Retain the line's own geometry when a draw-local mask owns clipping.
        // Layer consumers without a known line mask retain the fallback.
        guard !clips.isEmpty || storage.state.pointee.maskTexture == nil,
              hardRectangles || storage.state.pointee.style == nil &&
                (blendMode == .normal || blendMode == .copy),
              clips.allSatisfy({ clip in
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

    @discardableResult
    func encodeShadingBoxCommand(renderPass: RenderCommandPass,
                                shading: GraphicsContext.Shading,
                                preparedImages: [Result<RBTexture.Owner, any Error>] = [],
                                stencil: _Stencil,
                                blendState: BlendState,
                                bounds: CGRect = .null,
                                solidColorBounds: CGRect? = nil,
                                shaderGeometryBounds: CGRect? = nil,
                                coversViewport: Bool = false) -> Bool {

        if shading.properties.isEmpty { return false }
        return encodeShadingBoxCommand(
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

    @discardableResult
    func encodeShadingBoxCommand(renderPass: RenderCommandPass,
                                resolvedShading: GraphicsContext.Shading,
                                preparedImages: [Result<RBTexture.Owner, any Error>] = [],
                                stencil: _Stencil,
                                blendState: BlendState,
                                bounds: CGRect = .null,
                                solidColorBounds: CGRect? = nil,
                                shaderGeometryBounds: CGRect? = nil,
                                coversViewport: Bool = false) -> Bool {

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
                return encodeShadingBoxCommand(
                    renderPass: renderPass,
                    resolvedShading: .init(storage: .resolved(resolved)),
                    preparedImages: preparedImages,
                    stencil: stencil,
                    blendState: blendState,
                    bounds: bounds,
                    solidColorBounds: solidColorBounds,
                    shaderGeometryBounds: shaderGeometryBounds,
                    coversViewport: coversViewport)
            case let .resolved(value):
                return encodeResolvedShadingBoxCommand(
                    renderPass: renderPass,
                    shading: value,
                    preparedImages: preparedImages,
                    stencil: stencil,
                    blendState: blendState,
                    bounds: bounds,
                    solidColorBounds: solidColorBounds,
                    shaderGeometryBounds: shaderGeometryBounds,
                    coversViewport: coversViewport)
            case .foreground:
                break
            case let .resolvedPaint(paint, paintBounds, opacity):
                guard let shading = paint.renderingShading(in: paintBounds ?? bounds, opacity: opacity) else {
                    return false
                }
                return encodeShadingBoxCommand(renderPass: renderPass, shading: shading,
                                               preparedImages: preparedImages,
                                               stencil: stencil, blendState: blendState,
                                               bounds: bounds, shaderGeometryBounds: shaderGeometryBounds,
                                               coversViewport: coversViewport)
            case let .color(c):
                shader = .solidColor
                let color = solidShadingColor(c)
                vertices = solidColorVertices(color, bounds: solidColorBounds,
                    opaqueTarget: blendState == .opaque ? renderPass.colorFormat : nil)
            case let .style(style):
                Log.err("ShapeStyle:\(style) not supported.")
                fatalError("ShapeStyle:\(style) should be resolved to GraphicsContext.Shading")

            case let .linearGradient(gradient, startPoint, endPoint, options):
                var value = gradient.resolve(in: environment)
                value.colorSpace = .device
                return encodeLinearGradient(renderPass: renderPass,
                                            gradient: value,
                                            startPoint: startPoint,
                                            endPoint: endPoint,
                                            options: options,
                                            stencil: stencil,
                                            blendState: blendState,
                                            bounds: coversViewport ? .null : bounds)
            case let .radialGradient(gradient, center, startRadius, endRadius, options):
                var value = gradient.resolve(in: environment)
                value.colorSpace = .device
                return encodeGradient(renderPass: renderPass,
                                      gradient: value,
                                      geometry: .radial(center, startRadius, endRadius),
                                      options: options,
                                      stencil: stencil,
                                      blendState: blendState,
                                      bounds: coversViewport ? .null : bounds) == .encoded
            case let .conicGradient(gradient, center, angle, options):
                var value = gradient.resolve(in: environment)
                value.colorSpace = .device
                return encodeGradient(renderPass: renderPass,
                                      gradient: value,
                                      geometry: .conic(center, angle),
                                      options: options,
                                      stencil: stencil,
                                      blendState: blendState,
                                      bounds: coversViewport ? .null : bounds) == .encoded
            case let .shader(shader, shaderBounds):
                return encodeCustomShaderShadingCommand(
                    renderPass: renderPass,
                    shader: shader.makeRBShader(in: environment, context: self),
                    preparedImages: preparedImages,
                    boundingRect: shaderBounds.isNull ? bounds : shaderBounds,
                    stencil: stencil,
                    blendState: blendState,
                    geometryBounds: shaderGeometryBounds).succeeded
            case let .meshGradient(mesh):
                vertices = meshGradientVertices(mesh, bounds: bounds)
            case let .tiledImage(image, origin, sourceRect, scale):
                return encodeRepeatedImage(renderPass: renderPass,
                                           image: resolve(image).resolved,
                                           origin: origin,
                                           sourceRect: sourceRect,
                                           scale: scale,
                                           stencil: stencil,
                                           blendState: blendState).succeeded
            }
        }

        return self.encodeDrawCommand(renderPass: renderPass,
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
        var result = Self.premultipliedVertexColor(color.backendColor(in: self.environment))
        if maskTexture.pixelFormat == .r16Float ||
           (storage.state.pointee.style?.executionStyles ?? []).contains(where: { $0 is RBDisplayList.AlphaThresholdStyle }) {
            let source = RecordedColor(color.resolveHDR(in: environment)).components
            result = (Float(Float16(source.x * source.w)), Float(Float16(source.y * source.w)),
                     Float(Float16(source.z * source.w)), source.w)
        }
        return result
    }

    func solidColorVertices(_ color: Float4, bounds: CGRect?,
                            opaqueTarget: PixelFormat? = nil) -> [_Vertex] {
        var color = color
        // A replacement stores the same paint at every covered sample.
        // sRGB conversion affects only RGB. Choose the linear alpha byte
        // before the multisample resolve, preserving the original RGB.
        if (opaqueTarget == .bgra8Unorm_srgb || opaqueTarget == .rgba8Unorm_srgb),
           color.3.isFinite, color.3 > 0, color.3 < 1 {
            color.3 = (color.3 * 255).rounded(.toNearestOrEven) / 255
        }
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
