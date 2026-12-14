//
//  File: GraphicsContext+Primitive.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

// Solid paint and draw adapter for RenderBox primitive coverage. A line can
// also carry independent gradient paint coordinates.
// Complex paths use path drawing. Elliptic corners retain their axis ratio;
// circular radii may vary independently at each corner.
struct FilledPrimitive {
    var coverage = RBCoverage.Primitive()
    var color: SIMD4<Float> = .zero
    var strokeLine: StrokeLine?

    var rect: CGRect {
        get { coverage.rect.cgRect }
        set { coverage.rect = RBRect(newValue) }
    }
    var kind: UInt32 {
        get { UInt32(coverage.kind) }
        set { coverage.kind = UInt8(newValue) }
    }
    var cornerRadii: SIMD4<Float> {
        get { coverage.cornerRadii }
        set { coverage.cornerRadii = newValue }
    }
    var strokeWidth: Float {
        get { coverage.strokeWidth }
        set { coverage.strokeWidth = newValue }
    }
    var blurRadius: Float {
        get { coverage.blurDistance }
        set {
            if newValue > 0 { coverage.flags |= 4 }
            else { coverage.flags &= ~4 }
            coverage.blurDistance = newValue
        }
    }
    var isAntialiased: Bool {
        get { coverage.mode == 0 }
        set { coverage.mode = newValue ? 0 : 1 }
    }
    var inverted: Bool {
        get { coverage.flags & 1 != 0 }
        set { coverage.flags = newValue ? coverage.flags | 1 : coverage.flags & ~1 }
    }
    var aspect: Float {
        get { coverage.aspect }
        set { coverage.aspect = newValue }
    }

    struct StrokeLine {
        let start: SIMD2<Float>
        let direction: SIMD2<Float>
        let width: Float
        let cap: CGLineCap
        let preservesShapeMode: Bool

        init?(path: Path, style: StrokeStyle) {
            guard style.dash.isEmpty, style.lineWidth > 0,
                  Float(style.lineWidth).isFinite, Float(style.lineWidth) > 0 else { return nil }
            var points: [CGPoint] = []
            var supported = true
            var hasLeadingMove = false
            path.forEach { element in
                switch element {
                case let .move(to: point) where points.count <= 1:
                    hasLeadingMove = hasLeadingMove || !points.isEmpty
                    points = [point]
                case let .line(to: point) where points.count == 1:
                    points.append(point)
                default:
                    supported = false
                }
            }
            guard supported, points.count == 2 else { return nil }
            start = SIMD2(Float(points[0].x), Float(points[0].y))
            direction = SIMD2(Float(points[1].x - points[0].x),
                              Float(points[1].y - points[0].y))
            guard [start.x, start.y, direction.x, direction.y].allSatisfy(\.isFinite),
                  (direction.x * direction.x + direction.y * direction.y).isFinite else { return nil }
            width = Float(style.lineWidth)
            cap = style.lineCap
            preservesShapeMode = hasLeadingMove
        }

        var length: Float { (direction.x * direction.x + direction.y * direction.y).squareRoot() }
    }

    init(coverage: RBCoverage.Primitive, color: SIMD4<Float>) {
        self.coverage = coverage
        self.color = color
    }

    init?(path: Path, color: Color.Resolved, opacity: Float = 1, colorSpace: RBColorSpace = .sRGB) {
        guard let coverage = RBCoverage.Primitive(path: path) else { return nil }
        self.coverage = coverage
        let h = Self.half
        let alpha = h(h(color.opacity) * h(opacity))
        self.color = Self.premultiplied(color, alpha: alpha, in: colorSpace)
    }

    private static func premultiplied(_ color: Color.Resolved, alpha: Float, in space: RBColorSpace) -> SIMD4<Float> {
        let linear = space == .linearSRGB
        return SIMD4(half(half(linear ? color.linearRed : color.red) * alpha),
                     half(half(linear ? color.linearGreen : color.green) * alpha),
                     half(half(linear ? color.linearBlue : color.blue) * alpha), alpha)
    }

    private static func half(_ value: Float) -> Float { Float(Float16(value)) }

    static func supportsRectangularStroke(_ path: Path, style: StrokeStyle) -> Bool {
        guard case .rect = path.storage,
              style.lineWidth > 0, Float(style.lineWidth).isFinite,
              Float(style.lineWidth) > 0, style.dash.isEmpty,
              style.lineCap == .butt, style.lineJoin == .miter,
              style.miterLimit == 10 else { return false }
        return true
    }

    static func supportsStroke(_ path: Path, style: StrokeStyle) -> Bool {
        supportsRectangularStroke(path, style: style) || StrokeLine(path: path, style: style) != nil
    }

    private init(line: StrokeLine, premultipliedColor: SIMD4<Float>) {
        rect = CGRect(x: CGFloat(line.start.x), y: CGFloat(line.start.y),
                      width: CGFloat(line.direction.x), height: CGFloat(line.direction.y))
        kind = line.cap == .butt ? 6 : line.cap == .round ? 7 : 8
        cornerRadii = .zero
        strokeLine = line
        strokeWidth = line.width
        color = premultipliedColor
        // Simplified paths retain the selected shape mode. Direct ordinary
        // lines use hard coverage; a coincident round endpoint keeps its disk.
        isAntialiased = line.direction == .zero || line.preservesShapeMode
    }

    init?(stroke path: Path, style: StrokeStyle, color: Color.Resolved) {
        let rgba = Self.premultiplied(color, alpha: Self.half(color.opacity), in: .sRGB)
        self.init(stroke: path, style: style, premultipliedColor: rgba)
    }

    init?(stroke path: Path, style: StrokeStyle, premultipliedColor: SIMD4<Float>) {
        if let line = StrokeLine(path: path, style: style) {
            self.init(line: line, premultipliedColor: premultipliedColor)
            return
        }
        guard Self.supportsRectangularStroke(path, style: style),
              let coverage = RBCoverage.Primitive(path: path) else { return nil }
        self.init(coverage: coverage, color: premultipliedColor)
        if style.lineWidth >= max(rect.width, rect.height) {
            rect = rect.insetBy(dx: -style.lineWidth * 0.5, dy: -style.lineWidth * 0.5)
        } else {
            strokeWidth = Float(style.lineWidth)
        }
    }

    static func reciprocalHeight(_ height: Float) -> Float {
        RBCoverage.Primitive.reciprocalHeight(height)
    }

    static func hasIntegralBounds(_ rect: CGRect) -> Bool {
        RBCoverage.Primitive.hasIntegralBounds(rect)
    }

    typealias Lowering = RBCoverage.Primitive.Lowering

    func lowering(pixelTransform: CGAffineTransform, clipBounds: CGRect? = nil,
                  mayDiscardAlpha: Bool = true, requiresClipCoverage: Bool = false,
                  scaleOverride: Float? = nil) -> Lowering? {
        return coverage.lowering(pixelTransform: pixelTransform,
                                 clipBounds: clipBounds,
                                 mayDiscardAlpha: mayDiscardAlpha,
                                 requiresClipCoverage: requiresClipCoverage,
                                 scaleOverride: scaleOverride)
    }

    func bounds(transform: CGAffineTransform) -> CGRect {
        if strokeLine != nil, let result = lowering(pixelTransform: transform),
           let matrix = result.pixelTransform {
            return result.frame.applying(matrix)
        }
        let amount = max(0, blurRadius * 2.8) + strokeWidth * 0.5
        let x = Float(rect.origin.x) - amount, y = Float(rect.origin.y) - amount
        let width = Float(rect.size.width).addingProduct(2, amount)
        let height = Float(rect.size.height).addingProduct(2, amount)
        let transform = CGAffineTransform(scaleX: CGFloat(aspect), y: 1).concatenating(transform)
        if transform.a == 1 && transform.b == 0 && transform.c == 0 && transform.d == 1 {
            return CGRect(x: CGFloat(x + Float(transform.tx)), y: CGFloat(y + Float(transform.ty)),
                          width: CGFloat(width), height: CGFloat(height))
        }
        let corners = [(x, y), (x + width, y), (x + width, y + height), (x, y + height)].map { x, y in
            SIMD2(Float(transform.tx.addingProduct(transform.a, CGFloat(x)).addingProduct(transform.c, CGFloat(y))),
                  Float(transform.ty.addingProduct(transform.b, CGFloat(x)).addingProduct(transform.d, CGFloat(y))))
        }
        let lo = corners.reduce(corners[0]) { SIMD2(min($0.x, $1.x), min($0.y, $1.y)) }
        let hi = corners.reduce(corners[0]) { SIMD2(max($0.x, $1.x), max($0.y, $1.y)) }
        return CGRect(x: CGFloat(lo.x), y: CGFloat(lo.y),
                      width: CGFloat(hi.x - lo.x), height: CGFloat(hi.y - lo.y))
    }

    func shadow(radius: Float, color: Color.Resolved, itemTransform: CGAffineTransform,
                styleTransform: CGAffineTransform, offset: CGPoint,
                inverted: Bool = false) -> (primitive: Self, transform: CGAffineTransform)? {
        guard aspect == 1, radius.isFinite, radius >= 0,
              RBDisplayList.Style.isFiniteInvertible(itemTransform),
              RBDisplayList.Style.isFiniteInvertible(styleTransform) else { return nil }
        let relative = styleTransform.concatenating(itemTransform.inverted())
        let scales = RBDisplayList.Style.axisScales(relative)
        let sigma = radius * ((scales.x + scales.y) * 0.5)
        guard sigma.isFinite else { return nil }
        var result = self
        result.inverted = self.inverted != inverted
        result.blurRadius = sigma
        let minimum = min(Float(rect.width), Float(rect.height))
        let amount = Float(1.8) * sigma
        let amountSquared = amount * amount
        let expandedCorner = { (corner: Float, reciprocal: Float, multiplier: Float) in
            let radius = corner * reciprocal
            let combined = radius > 0
                ? amountSquared.addingProduct(radius, radius).squareRoot()
                : amount
            return min(combined, minimum * 0.5) * multiplier
        }
        if kind == 4 {
            // The coverage owner uses the vector reciprocal estimate followed
            // by two Newton refinements. Its result is one ULP above 1/1.275.
            let reciprocal = Float(bitPattern: 0x3f48c8ca)
            result.cornerRadii = SIMD4(
                expandedCorner(cornerRadii.x, reciprocal, 1.275),
                expandedCorner(cornerRadii.y, reciprocal, 1.275),
                expandedCorner(cornerRadii.z, reciprocal, 1.275),
                expandedCorner(cornerRadii.w, reciprocal, 1.275))
        } else if kind != 5 {
            result.cornerRadii = SIMD4(
                expandedCorner(cornerRadii.x, 1, 1), expandedCorner(cornerRadii.y, 1, 1),
                expandedCorner(cornerRadii.z, 1, 1), expandedCorner(cornerRadii.w, 1, 1))
            result.kind = 3
        }
        var alpha = self.color.w
        let diameter = Float(2.8) * sigma
        if minimum < diameter {
            let t = minimum / diameter
            alpha *= t / Float(0.41422712802886963).addingProduct(0.5857728719711304, t)
        }
        let h = Self.half
        alpha = h(alpha)
        let colorAlpha = h(color.opacity)
        result.color = SIMD4(h(h(h(color.red) * colorAlpha) * alpha),
                             h(h(h(color.green) * colorAlpha) * alpha),
                             h(h(h(color.blue) * colorAlpha) * alpha), h(colorAlpha * alpha))
        var transform = itemTransform
        transform.tx += styleTransform.a * offset.x + styleTransform.c * offset.y
        transform.ty += styleTransform.b * offset.x + styleTransform.d * offset.y
        return (result, transform)
    }
}

extension GraphicsContext {
    // An unfiltered rectangle whose coverage can be discarded. Admission also
    // requires a solid paint and a blend that needs no backdrop sampling.
    struct SolidColorPlane {
        let primitive: FilledPrimitive

        init?(path: Path, shading: Shading, style: FillStyle, context: GraphicsContext) {
            guard !style.isEOFilled, case .rect = path.storage,
                  context.storage.state.pointee.style == nil,
                  context.storage.state.pointee.maskTexture == nil,
                  context.storage.state.pointee.clipScissorRect == nil,
                  RBDrawingStateGetDefaultColorSpace(context.storage.state) == .sRGB,
                  context.blendMode == .normal,
                  context.opacity.isFinite, (0...1).contains(context.opacity),
                  RBDisplayList.Style.isFiniteInvertible(context.transform),
                  case let .color(color)? = shading.singleProperty else { return nil }
            let resolved = color.resolve(in: context.environment)
            guard [resolved.red, resolved.green, resolved.blue, resolved.opacity].allSatisfy({
                $0.isFinite && (0...1).contains($0)
            }), let primitive = FilledPrimitive(path: path, color: resolved,
                                                opacity: Float(context.opacity)) else { return nil }

            let pixels = context.transform
                .concatenating(CGAffineTransform(translationX: context.contentOffset.x, y: context.contentOffset.y))
                .concatenating(CGAffineTransform(scaleX: context.contentScaleFactor, y: context.contentScaleFactor))
                .concatenating(CGAffineTransform(translationX: context.viewport.minX, y: context.viewport.minY))
            let bounds = primitive.bounds(transform: pixels)
            guard [bounds.minX, bounds.minY, bounds.width, bounds.height].allSatisfy({ Float($0).isFinite }) else {
                return nil
            }
            let aligned = (pixels.b == 0 && pixels.c == 0) || (pixels.a == 0 && pixels.d == 0)
            let scissor = CGRect(x: Int(context.viewport.minX), y: Int(context.viewport.minY),
                                 width: Int(context.viewport.width), height: Int(context.viewport.height))
                .intersectionBounds(CGRect(origin: .zero, size: context.resolution))
            guard !style.isAntialiased || aligned &&
                (FilledPrimitive.hasIntegralBounds(bounds) || bounds.contains(scissor)) else { return nil }
            self.primitive = primitive
        }

        func draw(in context: GraphicsContext) -> Bool {
            guard let pass = context.beginRenderPassBackdropTarget() else {
                Log.error("GraphicsContext solid color pass creation failed.")
                return false
            }
            let matrix = context.transform.concatenating(context.viewTransform)
            let rect = primitive.rect
            let x = CGFloat(Float(rect.minX)), y = CGFloat(Float(rect.minY))
            let width = CGFloat(Float(rect.width)), height = CGFloat(Float(rect.height))
            let origin = Vector2(x, y).applying(matrix).float2
            let axisX = (Float(width * matrix.a), Float(width * matrix.b))
            let axisY = (Float(height * matrix.c), Float(height * matrix.d))
            let color = primitive.color
            let vertex = { (x: Float, y: Float) in
                _Vertex(position: (origin.0.addingProduct(y, axisY.0).addingProduct(x, axisX.0),
                                   origin.1.addingProduct(y, axisY.1).addingProduct(x, axisX.1)),
                        texcoord: (0, 0), color: (color.x, color.y, color.z, color.w))
            }
            defer { pass.end() }
            return context.encodeDrawCommand(renderPass: pass, shader: .planeColor, stencil: .ignore,
                vertices: [vertex(0, 1), vertex(0, 0), vertex(1, 1), vertex(1, 1), vertex(0, 0), vertex(1, 0)],
                texture: nil, blendState: color.w == 1 ? .opaque : .premultipliedAlphaBlend)
        }
    }

    // A scoped execution plan for one shadow and its solid source. The scratch
    // target belongs to this draw until it has been composited and reset.
    struct PrimitiveShadowGroup {
        let source: FilledPrimitive
        let sourceTransform: CGAffineTransform
        let shadow: FilledPrimitive
        let shadowTransform: CGAffineTransform
        let opacity: Float
        let scissor: ScissorRect?

        init?(source: FilledPrimitive, context: GraphicsContext) {
            let styles = context.storage.state.pointee.style?.executionStyles ?? []
            guard styles.count == 1, let style = styles[0] as? RBDisplayList.ShadowStyle,
                  style.supportsColorOperations, style.options.isEmpty,
                  context.blendMode == .normal, context.storage.state.pointee.maskTexture == nil,
                  context.storage.state.pointee.clipScissorRect == nil,
                  context.opacity.isFinite, context.opacity > 0, context.opacity <= 1,
                  let shadow = source.shadow(radius: style.radius, color: style.color.resolved,
                      itemTransform: context.transform, styleTransform: style.transform, offset: style.offset) else {
                return nil
            }
            let opacity = Float(Float16(Float(context.opacity)))
            guard opacity > 0 else { return nil }
            self.source = source
            self.sourceTransform = context.transform
            self.shadow = shadow.primitive
            self.shadowTransform = shadow.transform
            self.opacity = opacity
            if opacity == 1 {
                scissor = nil
            } else {
                let pixels = CGAffineTransform(translationX: context.contentOffset.x, y: context.contentOffset.y)
                    .concatenating(CGAffineTransform(scaleX: context.contentScaleFactor, y: context.contentScaleFactor))
                    .concatenating(CGAffineTransform(translationX: context.viewport.minX, y: context.viewport.minY))
                let a = source.bounds(transform: sourceTransform.concatenating(pixels))
                let b = shadow.primitive.bounds(transform: shadow.transform.concatenating(pixels))
                let x = min(Float(a.minX), Float(b.minX)), y = min(Float(a.minY), Float(b.minY))
                let width = max(Float(a.minX) + Float(a.width), Float(b.minX) + Float(b.width)) - x
                let height = max(Float(a.minY) + Float(a.height), Float(b.minY) + Float(b.height)) - y
                guard [x, y, width, height, x + width, y + height].allSatisfy(\.isFinite) else { return nil }
                let parent = CGRect(x: Int(context.viewport.minX), y: Int(context.viewport.minY),
                                    width: Int(context.viewport.width), height: Int(context.viewport.height))
                let bounds = CGRect(x: CGFloat(floor(x)), y: CGFloat(floor(y)),
                    width: CGFloat(ceil(x + width) - floor(x)), height: CGFloat(ceil(y + height) - floor(y)))
                    .intersectionBounds(parent).intersectionBounds(CGRect(origin: .zero, size: context.resolution))
                scissor = bounds.isNull || bounds.isEmpty ? ScissorRect(x: 0, y: 0, width: 0, height: 0)
                    : ScissorRect(x: Int(bounds.minX), y: Int(bounds.minY),
                                  width: Int(bounds.width), height: Int(bounds.height))
            }
        }

        @discardableResult
        func draw(in context: GraphicsContext) -> ShadowPairResult {
            if let scissor, scissor.width == 0 || scissor.height == 0 { return .failed }
            let grouped = scissor != nil
            guard let pass = context.beginRenderPass(viewport: context.viewport,
                renderTarget: grouped ? context.sourceTexture : context.backdrop,
                loadAction: grouped ? .clear : .load, clearColor: .clear,
                useStencil: false, useMSAA: false) else {
                Log.error("GraphicsContext primitive group pass creation failed.")
                return .failed
            }
            if let scissor { pass.encoder.setScissorRect(scissor) }
            let wroteShadow = context.encodePrimitive(renderPass: pass, primitive: shadow,
                transform: shadowTransform, blendState: .premultipliedAlphaBlend)
            let encoded = wroteShadow && context.encodePrimitive(renderPass: pass, primitive: source,
                transform: sourceTransform, blendState: .premultipliedAlphaBlend)
            pass.end()

            // A direct shadow survives a failed foreground. Scratch pixels
            // remain private until the whole group reaches the backdrop.
            guard let scissor else {
                if encoded { return .complete }
                return wroteShadow ? .shadowOnly : .failed
            }
            defer { context.drawingBackend.resetShadowSource(viewport: context.viewport, scissor: nil) }
            guard encoded, let output = context.beginRenderPassBackdropTarget() else { return .failed }
            output.encoder.setScissorRect(scissor)
            defer { output.end() }
            return context.drawingBackend.encodePrimitiveGroup(renderPass: output, opacity: opacity)
                ? .complete : .failed
        }
    }

    func analyticShadowPrimitive(_ path: Path, shading: Shading, style: FillStyle) -> FilledPrimitive? {
        guard !style.isEOFilled,
              storage.state.pointee.maskTexture == nil,
              storage.state.pointee.clipScissorRect == nil,
              RBDisplayList.Style.isFiniteInvertible(transform),
              let shadow = storage.state.pointee.style as? RBDisplayList.ShadowStyle,
              case let .color(color)? = shading.singleProperty,
              var primitive = FilledPrimitive(path: path, color: color.resolve(in: environment)),
              primitive.aspect == 1 else { return nil }
        if shadow.options.contains(.invertsAlpha) {
            guard shadow.radius.isFinite, shadow.radius >= 0,
                  shadow.offset.x.isFinite, shadow.offset.y.isFinite,
                  shadow.filterOptions.isEmpty,
                  shadow.options.rawValue & ~UInt32(15) == 0,
                  RBDisplayList.Style.isFiniteInvertible(shadow.transform) else { return nil }
        } else {
            guard shadow.supportsColorOperations, shadow.radius > 0,
                  [UInt32(0), 2].contains(shadow.options.rawValue) else { return nil }
        }
        if !style.isAntialiased {
            let pixels = transform
                .concatenating(CGAffineTransform(translationX: contentOffset.x, y: contentOffset.y))
                .concatenating(CGAffineTransform(scaleX: contentScaleFactor, y: contentScaleFactor))
                .concatenating(CGAffineTransform(translationX: viewport.minX, y: viewport.minY))
            let aligned = (pixels.b == 0 && pixels.c == 0) || (pixels.a == 0 && pixels.d == 0)
            // An integral rectangle has no body antialiasing fringe. Its
            // blurred shadow still uses the analytic coverage function.
            guard primitive.kind == 2, aligned,
                  FilledPrimitive.hasIntegralBounds(primitive.bounds(transform: pixels)) else { return nil }
        }
        primitive.isAntialiased = style.isAntialiased
        return primitive
    }

    func encodePrimitive(renderPass: RenderCommandPass, primitive: FilledPrimitive,
                         transform: CGAffineTransform, blendState: BlendState? = nil,
                         clipBounds: CGRect? = nil, mayDiscardAlpha: Bool = true,
                         coversMesh: Bool = false, requiresClipCoverage: Bool = false) -> Bool {
        encodePrimitivePaint(renderPass: renderPass, primitive: primitive, transform: transform,
            blendState: blendState, clipBounds: clipBounds, mayDiscardAlpha: mayDiscardAlpha,
            coversMesh: coversMesh, requiresClipCoverage: requiresClipCoverage).succeeded
    }

    func encodePrimitivePaint(renderPass: RenderCommandPass, primitive: FilledPrimitive,
                              transform: CGAffineTransform, blendState: BlendState? = nil,
                              clipBounds: CGRect? = nil, mayDiscardAlpha: Bool = true,
                              coversMesh: Bool = false, requiresClipCoverage: Bool = false)
        -> RenderBackend.PaintResult {
        drawingBackend.encodePrimitive(renderPass: renderPass, primitive: primitive,
            transform: transform, blendState: blendState, clipBounds: clipBounds,
            mayDiscardAlpha: mayDiscardAlpha, coversMesh: coversMesh,
            requiresClipCoverage: requiresClipCoverage, coordinates: drawingCoordinates)
    }
}
