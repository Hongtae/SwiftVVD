//
//  File: GraphicsContext+Filter.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

extension GraphicsContext {
    public struct Filter: Sendable {
        enum FilterStyle {
            case projectionTransform(matrix: ProjectionTransform)
            case colorMatrix(matrix: ColorMatrix)
            case brightness(Float)
            case contrast(Float)
            case saturate(Float)
            case hueRotate(Angle)
            case colorMultiply(color: Color)
            case alphaMultiply(color: Color)
            case alphaThreshold(min: Float, max: Float, color: Color)
            case blur(radius: CGFloat, options: BlurOptions)
            case shadow(color: Color, radius: CGFloat, offset: CGPoint, blendMode: BlendMode, options: ShadowOptions)
            case shader(shader: Shader, border: CGSize)
            // Execution-only carrier for an already resolved recording operand.
            case resolvedShader(closure: RBCustomShader.Closure, options: Shader.Options, border: CGSize)
        }
        let style: FilterStyle
        var isPremultiplied = false

        public static func projectionTransform(_ matrix: ProjectionTransform) -> Filter {
            Filter(style: .projectionTransform(matrix: matrix))
        }

        public static func colorShader(_ shader: Shader) -> Filter {
            var shader = shader
            shader.options.insert(.colorFilter)
            return Filter(style: .shader(shader: shader, border: .zero))
        }

        public static func distortionShader(_ shader: Shader, maxSampleOffset: CGSize) -> Filter {
            var shader = shader
            shader.options.insert(.distortionFilter)
            return Filter(style: .shader(shader: shader, border: maxSampleOffset))
        }

        public static func layerShader(_ shader: Shader, maxSampleOffset: CGSize) -> Filter {
            Filter(style: .shader(shader: shader, border: maxSampleOffset))
        }

        public static func shadow(color: Color = Color(.sRGBLinear, white: 0, opacity: 0.33),
                                  radius: CGFloat,
                                  x: CGFloat = 0,
                                  y: CGFloat = 0,
                                  blendMode: BlendMode = .normal,
                                  options: ShadowOptions = ShadowOptions()) -> Filter {
            Filter(style: .shadow(color: color,
                                  radius: radius,
                                  offset: CGPoint(x: x, y: y),
                                  blendMode: blendMode,
                                  options: options))
        }

        public static func colorMultiply(_ color: Color) -> Filter {
            Filter(style: .colorMultiply(color: color))
        }

        public static func alphaMultiply(_ color: Color) -> Filter {
            Filter(style: .alphaMultiply(color: color))
        }

        public static func colorMatrix(_ matrix: ColorMatrix) -> Filter {
            colorMatrix(matrix, isPremultiplied: false)
        }

        public static func colorMatrix(_ matrix: ColorMatrix, isPremultiplied: Bool) -> Filter {
            Filter(style: .colorMatrix(matrix: matrix), isPremultiplied: isPremultiplied)
        }

        public static func hueRotation(_ angle: Angle) -> Filter {
            Filter(style: .hueRotate(angle))
        }

        public static func saturation(_ amount: Double) -> Filter {
            Filter(style: .saturate(Float(amount)))
        }

        public static func brightness(_ amount: Double) -> Filter {
            Filter(style: .brightness(Float(amount)))
        }

        public static func contrast(_ amount: Double) -> Filter {
            Filter(style: .contrast(Float(amount)))
        }

        public static func colorInvert(_ amount: Double = 1) -> Filter {
            let c = Float(amount)
            let r = 1.0 - c * 2.0
            var cm = ColorMatrix.identity
            cm.r1 = r
            cm.g2 = r
            cm.b3 = r
            cm.r5 = c
            cm.g5 = c
            cm.b5 = c
            return Filter(style: .colorMatrix(matrix: cm))
        }

        public static func grayscale(_ amount: Double) -> Filter {
            let a = Float(amount)
            // Infinite amounts produce invalid sums on the diagonal and
            // invalid products in the offsets. Their NaN sign varies by CPU.
            let inverse: Float = a.isInfinite ? .nan : 1 - a
            let red = a * Float(0.2126)
            let green = a * Float(0.7152)
            let blue = a * Float(0.0722)
            let offset: Float = a.isInfinite ? .nan : a * 0
            var cm = ColorMatrix.identity
            cm.r1 = inverse.addingProduct(a, 0.2126)
            cm.r2 = green
            cm.r3 = blue
            cm.g1 = red
            cm.g2 = inverse.addingProduct(a, 0.7152)
            cm.g3 = blue
            cm.b1 = red
            cm.b2 = green
            cm.b3 = inverse.addingProduct(a, 0.0722)
            // Preserve interpolation in every channel, including alpha and
            // offsets, for large and nonfinite scalar inputs.
            cm.a4 = inverse.addingProduct(a, 1)
            cm.r5 = offset
            cm.g5 = offset
            cm.b5 = offset
            return Filter(style: .colorMatrix(matrix: cm))
        }

        public static var luminanceToAlpha: Filter {
            var cm = ColorMatrix.zero
            cm.a1 = 0.2126
            cm.a2 = 0.7152
            cm.a3 = 0.0722
            return Filter(style: .colorMatrix(matrix: cm))
        }

        public static func blur(radius: CGFloat,
                                options: BlurOptions = BlurOptions()) -> Filter {
            Filter(style: .blur(radius: radius, options: options))
        }

        public static func alphaThreshold(min: Double,
                                          max: Double = 1,
                                          color: Color = Color.black) -> Filter {
            precondition(min < max, "The minimum alpha must be less than the maximum alpha.")
            return Filter(style: .alphaThreshold(min: Float(min), max: Float(max), color: color))
        }
    }

    public struct ShadowOptions: OptionSet, Sendable {
        public let rawValue: UInt32
        public init(rawValue: UInt32) { self.rawValue = rawValue }

        public static var shadowAbove: ShadowOptions    { .init(rawValue: 1) }
        public static var shadowOnly: ShadowOptions     { .init(rawValue: 2) }
        public static var invertsAlpha: ShadowOptions   { .init(rawValue: 4) }
        public static var disablesGroup: ShadowOptions  { .init(rawValue: 8) }
    }

    public struct BlurOptions: OptionSet, Sendable {
        public let rawValue: UInt32
        public init(rawValue: UInt32) { self.rawValue = rawValue }

        public static var opaque: BlurOptions           { .init(rawValue: 1) }
        public static var dithersResult: BlurOptions    { .init(rawValue: 2) }
    }

    public struct FilterOptions: OptionSet, Sendable {
        public let rawValue: UInt32
        public init(rawValue: UInt32) { self.rawValue = rawValue }

        public static var linearColor: FilterOptions { .init(rawValue: 1) }
    }

    public mutating func addFilter(_ filter: Filter,
                                   options: FilterOptions = FilterOptions()) {
        addFilter(filter, options: options, usesDefaultColorSpace: false)
    }

    mutating func addFilter(_ filter: Filter, options: FilterOptions,
                            usesDefaultColorSpace: Bool) {
        // A nonpositive blur does not capture or consume the current clips.
        if case let .blur(radius, _) = filter.style, radius <= 0 { return }
        copyOnWrite()
        let style: RBDisplayList.Style
        let hasClip = !recordedClips.isEmpty
        switch filter.style {
        case let .projectionTransform(matrix):
            style = RBDisplayList.ProjectionStyle(builder: storage.destinationList.builder,
                geometry: RBGeometryStyle.Projection(matrix: RBProjectionMatrix(matrix)),
                transform: transform, hasClip: hasClip, filterOptions: options)
        case let .colorMatrix(matrix):
            style = RBDisplayList.ColorMatrixStyle(builder: storage.destinationList.builder, matrix: matrix,
                transform: transform, hasClip: hasClip, filterOptions: options,
                isPremultiplied: filter.isPremultiplied,
                usesDefaultColorSpace: usesDefaultColorSpace)
        case let .brightness(amount):
            style = RBDisplayList.ColorFilterStyle(builder: storage.destinationList.builder, filter: RBColorStyle.Brightness(amount: amount),
                transform: transform, hasClip: hasClip, filterOptions: options)
        case let .contrast(amount):
            style = RBDisplayList.ColorFilterStyle(builder: storage.destinationList.builder, filter: RBColorStyle.Contrast(amount: amount),
                transform: transform, hasClip: hasClip, filterOptions: options)
        case let .saturate(amount):
            style = RBDisplayList.ColorFilterStyle(builder: storage.destinationList.builder, filter: RBColorStyle.Saturation(amount: amount),
                transform: transform, hasClip: hasClip, filterOptions: options)
        case let .hueRotate(angle):
            style = RBDisplayList.ColorFilterStyle(builder: storage.destinationList.builder, filter: RBColorStyle.HueRotation(radians: Float(angle.radians)),
                transform: transform, hasClip: hasClip, filterOptions: options)
        case let .colorMultiply(color):
            var retained = RBFill.Color(value: RecordedColor(color.resolve(in: environment)))
            retained.convert(to: options.contains(.linearColor) ? .linearSRGB : .sRGB)
            style = RBDisplayList.ColorFilterStyle(builder: storage.destinationList.builder,
                filter: RBColorStyle.ColorMultiply(color: retained.value),
                transform: transform, hasClip: hasClip, filterOptions: options)
        case let .alphaMultiply(color):
            var retained = RBFill.Color(value: RecordedColor(color.resolve(in: environment)))
            retained.convert(to: options.contains(.linearColor) ? .linearSRGB : .sRGB)
            style = RBDisplayList.ColorFilterStyle(builder: storage.destinationList.builder,
                filter: RBColorStyle.AlphaMultiply(color: retained.value),
                transform: transform, hasClip: hasClip, filterOptions: options)
        case let .shadow(color, radius, offset, blendMode, shadowOptions):
            style = RBDisplayList.ShadowStyle(builder: storage.destinationList.builder, color: RecordedColor(color.resolve(in: environment)),
                radius: Float(radius), offset: offset, blendMode: blendMode, options: shadowOptions,
                transform: transform, hasClip: hasClip, filterOptions: options)
        case let .blur(radius, blurOptions):
            style = RBDisplayList.FilterStyle(builder: storage.destinationList.builder, filter: RBFilter.GaussianBlur(radius: Float(radius), options: blurOptions),
                transform: transform, hasClip: hasClip, filterOptions: options)
        case let .alphaThreshold(minimum, maximum, color):
            style = RBDisplayList.AlphaThresholdStyle(builder: storage.destinationList.builder, effect: RBAlphaThresholdEffect(
                minimum: minimum, maximum: maximum >= 1 ? .infinity : maximum,
                color: RecordedColor(color.resolve(in: environment))),
                // Threshold consumes alpha directly; the color-operation
                // option must not change its Layer preparation or tint.
                transform: transform, hasClip: hasClip,
                filterOptions: options.subtracting(.linearColor))
        case let .shader(shader, border):
            let resolved = shader.makeRBShader(in: environment, context: self)
            if shader.options.contains(.colorFilter) {
                style = RBDisplayList.FilterStyle(builder: storage.destinationList.builder, filter: RBFilter.Custom(closure: resolved.closure, options: resolved.options),
                    transform: transform, hasClip: hasClip, filterOptions: options)
            } else {
                style = RBDisplayList.CustomEffectStyle(builder: storage.destinationList.builder, closure: resolved.closure, options: resolved.options, border: border,
                    transform: transform, hasClip: hasClip, filterOptions: options)
            }
        case let .resolvedShader(closure, shaderOptions, border):
            if shaderOptions.contains(.colorFilter) {
                style = RBDisplayList.FilterStyle(builder: storage.destinationList.builder,
                    filter: RBFilter.Custom(closure: closure, options: shaderOptions),
                    transform: transform, hasClip: hasClip, filterOptions: options)
            } else {
                style = RBDisplayList.CustomEffectStyle(builder: storage.destinationList.builder,
                    closure: closure, options: shaderOptions, border: border,
                    transform: transform, hasClip: hasClip, filterOptions: options)
            }
        }
        let builder = storage.destinationList.builder
        let commandInput = builder.profile.rawValue == 0 || builder.preservesExecutionCommands
        let localInput = deviceClipBoundingRect.applying(transform.inverted())
        style.clipBoundingRect = commandInput ? deviceClipBoundingRect : builder.inputBounds(storage.state).cgRect
        storage.state.pointee.addStyle(style)
        storage.state.pointee.maskTexture = nil
        storage.state.pointee.maskCoverageRect = nil
        storage.state.pointee.clipScissorRect = nil
        if commandInput {
            // The command receiver retains its scalar raster input until the
            // complete task boundary is prepared. Ordinary source recording
            // uses the Builder's basis-preserving input domain instead.
            let inputFilter: Filter
            if case .projectionTransform = filter.style { inputFilter = style.executionFilter }
            else { inputFilter = filter }
            let input = Self.filterInputBounds(localInput, filter: inputFilter)
            if input != localInput { deviceClipBoundingRect = input.applying(transform) }
        } else {
            storage.state.pointee.clipBoundingRect = builder.inputBounds(storage.state).cgRect
        }
    }

    static func filterInputBounds(_ bounds: CGRect, style: RBDisplayList.Style) -> CGRect {
        if let blur = style as? RBDisplayList.FilterStyle<RBFilter.GaussianBlur> {
            guard !bounds.isNull, !bounds.isEmpty, !bounds.isInfinite else { return bounds }
            let margin = SIMD2(max(0, RBFilter.GaussianBlur.pixelMargin(blur.filter.radii.x)),
                               max(0, RBFilter.GaussianBlur.pixelMargin(blur.filter.radii.y)))
            return CGRect(x: CGFloat(Float(bounds.minX) - margin.x),
                          y: CGFloat(Float(bounds.minY) - margin.y),
                          width: CGFloat(Float(bounds.width) + 2 * margin.x),
                          height: CGFloat(Float(bounds.height) + 2 * margin.y))
        }
        return filterInputBounds(bounds, filter: style.executionFilter)
    }

    static func filterInputBounds(_ bounds: CGRect, filter: Filter) -> CGRect {
        guard !bounds.isNull, !bounds.isEmpty else { return .null }
        switch filter.style {
        case let .projectionTransform(matrix):
            var input = RBRect(bounds)
            if abs(input.size.x) >= .greatestFiniteMagnitude ||
                abs(input.size.y) >= .greatestFiniteMagnitude {
                return input.cgRect
            }
            return input.unapply(RBProjectionMatrix(matrix)) ? input.cgRect : RBRect.infinite.cgRect
        case let .blur(radius, _):
            return RBDisplayList.Style.outset(bounds, by: max(0, RBFilter.GaussianBlur.pixelMargin(Float(radius))))
        case let .shadow(_, radius, offset, _, options):
            let shadow = RBDisplayList.Style.outset(bounds, by: max(0, Float(radius) * 2.8),
                                                   offset: -offset)
            return options.contains(.shadowOnly) ? shadow : bounds.union(shadow)
        case let .shader(shader, border):
            return shader.options.contains(.colorFilter) ? bounds :
                RBDisplayList.CustomEffectStyle.outset(bounds, border: border)
        case let .resolvedShader(_, options, border):
            return options.contains(.colorFilter) ? bounds :
                RBDisplayList.CustomEffectStyle.outset(bounds, border: border)
        default:
            return bounds
        }
    }

    func drawFilteredSource(
        _ styles: ArraySlice<RBDisplayList.Style>,
        blendMode: BlendMode,
        coverage: Texture?,
        primitive: FilledPrimitive? = nil,
        pathSource: RenderBackend.PathSource? = nil,
        colorOperations: Bool = false,
        extendedColor: Bool = false,
        colorInput: SIMD4<Float>? = nil,
        colorInputLinear: Bool = false, sourceBounds: CGRect? = nil,
        preservesZeroAlphaColor: Bool = false
    ) -> Bool {
        guard let style = styles.first else {
            if let colorInput { drawingBackend.colorInfo.include(colorInput, linear: colorInputLinear) }
            return applyBlendMode(blendMode: blendMode,
                           applyMask: true,
                           coverage: coverage,
                           sourceIsMasked: true,
                           preservesZeroAlphaColor: preservesZeroAlphaColor)
        }
        if let function = style.colorMatrixFunction {
            let matrix = function.colorMatrix(options: style.filterOptions)
            let direct = colorOperations && blendMode.mayDiscardAlpha && matrix.a5 == 0
            var chain = RBFilter.ColorMatrix(options: style.filterOptions, function: function,
                                            isPremultiplied: style.isPremultipliedColorFilter)
            var remaining = styles.dropFirst()
            var clips = style.clipValues
            var bounds = style.clipBoundingRect
            if blendMode.mayDiscardAlpha && function.colorMatrix(options: style.filterOptions).hasZeroAlpha { return true }
            while let next = remaining.first, let function = next.colorMatrixFunction {
                let matrix = function.colorMatrix(options: next.filterOptions)
                let filter = RBFilter.ColorMatrix(options: next.filterOptions, function: function,
                                                 isPremultiplied: next.isPremultipliedColorFilter)
                if blendMode.mayDiscardAlpha && matrix.hasZeroAlpha { return true }
                // An alpha offset needs a layer. Finish the preceding direct
                // color functions before selecting that layer's precision.
                if direct && matrix.a5 != 0 { break }
                guard chain.append(filter) else { break }
                clips += next.clipValues
                bounds = bounds.intersectionBounds(next.clipBoundingRect)
                remaining = remaining.dropFirst()
            }
            var output = self
            output.deviceClipBoundingRect = bounds
            guard let output = output.resolvingClips(clips,
                primitiveBounds: bounds, solidFillCoverage: true) else { return false }
            let combined = chain.function.colorMatrix(options: chain.options)
            let color = direct ? colorInput.map {
                combined.applying(to: $0, linear: chain.options.contains(.linearColor),
                                  isPremultiplied: chain.isPremultiplied)
            } : nil
            if !direct, let colorInput { drawingBackend.colorInfo.include(colorInput, linear: colorInputLinear) }
            // Color functions on compatible paint precede rasterization.
            // An alpha offset instead consumes a rasterized layer input.
            guard applyColorMatrixFilter(
                combined,
                options: chain.options,
                normalized: !direct && !extendedColor && !drawingBackend.discardsColor,
                layerInput: !colorOperations || combined.a5 != 0,
                // A paint function and an existing texture have different
                // inputs even when an alpha offset requires a layer.
                layerFilter: colorOperations ? nil : chain,
                isPremultiplied: chain.isPremultiplied,
                preservesZeroAlphaColor: preservesZeroAlphaColor,
                sourceBounds: combined.a5 == 0
                    ? (!blendMode.mayDiscardAlpha && remaining.first?.colorMatrixFunction != nil
                        ? bounds : sourceBounds) : nil) else { return false }
            guard output.applyMaskToSource() else { return false }
            return output.drawFilteredSource(
                remaining, blendMode: blendMode, coverage: coverage,
                colorOperations: direct, extendedColor: extendedColor,
                colorInput: color,
                colorInputLinear: chain.options.contains(.linearColor),
                // An alpha offset creates coverage. Otherwise retain the paint
                // domain, except for destructive multi-pass composition: its
                // intermediate plane also carries RGB at zero alpha.
                sourceBounds: combined.a5 > 0 || (!blendMode.mayDiscardAlpha && !direct &&
                    (chain.isPremultiplied || remaining.first?.isPremultipliedColorFilter == true))
                    ? bounds : sourceBounds,
                preservesZeroAlphaColor: preservesZeroAlphaColor || chain.isPremultiplied)
        }
        let remaining = styles.dropFirst()
        var output = self
        output.deviceClipBoundingRect = style is RBDisplayList.AlphaThresholdStyle
            ? deviceClipBoundingRect.intersectionBounds(style.clipBoundingRect) : style.clipBoundingRect
        guard let output = output.resolvingClips(style.clipValues,
            primitiveBounds: style.clipBoundingRect, solidFillCoverage: true,
            rasterReceiver: drawingBackend.styleRasterReceiver) else { return false }
        // A prepared Layer filter can already have different radii per axis.
        // Preserve those operands while the command executor receives it.
        if let blur = style as? RBDisplayList.FilterStyle<RBFilter.GaussianBlur>,
           blur.filter.radii.x != blur.filter.radii.y {
            let radii = blur.filter.radii * RBDisplayList.Style.axisScales(style.transform) *
                Float(contentScaleFactor)
            let noOp = blur.filter.radii.x <= 0 && blur.filter.radii.y <= 0
            if !noOp, let colorInput { drawingBackend.colorInfo.include(colorInput, linear: colorInputLinear) }
            if max(radii.x, radii.y) >= 0.25 {
                let bounds = sourceBounds.map {
                    Self.filterInputBounds($0.applying(style.transform.inverted()), style: style)
                        .applying(style.transform)
                }
                guard applyBlur(radii: radii, options: blur.filter.options, outputBounds: bounds,
                                linearColor: style.filterOptions.contains(.linearColor)) else { return false }
            }
            guard output.applyMaskToSource() else { return false }
            return output.drawFilteredSource(remaining, blendMode: blendMode, coverage: coverage,
                colorOperations: noOp && colorOperations, extendedColor: extendedColor,
                colorInput: noOp ? colorInput : nil, colorInputLinear: colorInputLinear,
                sourceBounds: sourceBounds.map {
                    Self.filteredContentBounds($0, styles: [style], limit: style.clipBoundingRect)
                }, preservesZeroAlphaColor: preservesZeroAlphaColor || style.filterOptions.contains(.linearColor))
        }
        let filter = style.executionFilter
        let noOp: Bool
        switch filter.style {
        case let .blur(radius, _): noOp = radius <= 0
        case let .projectionTransform(matrix): noOp = matrix.isIdentity && blendMode.mayDiscardAlpha
        default: noOp = false
        }
        if !noOp, let colorInput { drawingBackend.colorInfo.include(colorInput, linear: colorInputLinear) }
        if let threshold = style as? RBDisplayList.AlphaThresholdStyle {
            // Derivative neighbors outside the clipped layer read transparent
            // input. The fractional coverage itself only masks the result.
            if let clip = output.storage.state.pointee.clipScissorRect, clip != viewport {
                guard drawingBackend.applyMask(to: sourceTexture, mask: deviceResources.defaultMaskTexture,
                                               viewport: viewport, clip: clip) else { return false }
            }
            let inputBounds = sourceBounds.map { Self.filteredContentBounds($0,
                styles: Array(remaining), limit: output.deviceClipBoundingRect) }
            guard output.applyAlphaThresholdFilter(threshold.effect, sourceBounds: inputBounds,
                                                    normalized: !extendedColor),
                  output.applyMaskToSource() else { return false }
            return output.drawFilteredSource(remaining, blendMode: blendMode, coverage: coverage,
                extendedColor: extendedColor, sourceBounds: threshold.effect.bounds(sourceBounds ?? .infinite))
        }
        func invocationBounds(_ bounds: CGRect, renderBounds: Bool = false) -> CGRect {
            guard renderBounds || storage.state.pointee.clipScissorRect != nil,
                  storage.state.pointee.maskTexture == nil,
                  !bounds.isNull, !bounds.isEmpty, !bounds.isInfinite else { return bounds }
            let pixels = viewTransform.concatenating(RBAffineTransform.clipToPixels(in: viewport))
            guard RBDisplayList.Style.isFiniteInvertible(pixels),
                  pixels.b == 0, pixels.c == 0 else { return bounds }
            return bounds.applying(pixels).integral.applying(pixels.inverted())
        }
        if let custom = style as? RBDisplayList.FilterStyle<RBFilter.Custom> {
            let bounds = sourceBounds.map {
                invocationBounds($0.intersectionBounds(deviceClipBoundingRect))
            }
            guard applyCustomShaderFilter(custom.filter.closure, options: custom.filter.options, styleTransform: style.transform,
                                          inputBounds: bounds, outputBounds: bounds),
                  output.applyMaskToSource() else { return false }
            return output.drawFilteredSource(remaining, blendMode: blendMode, coverage: coverage,
                extendedColor: extendedColor, sourceBounds: bounds)
        }
        if let effect = style as? RBDisplayList.CustomEffectStyle {
            let input = sourceBounds.map {
                invocationBounds($0.intersectionBounds(deviceClipBoundingRect), renderBounds: true)
            }
            let bounds = input.map {
                Self.filteredContentBounds($0,
                    styles: [style], limit: style.clipBoundingRect)
            }
            guard applyCustomShaderFilter(effect.closure, options: effect.options, styleTransform: style.transform,
                                          inputBounds: input, outputBounds: bounds),
                  output.applyMaskToSource() else { return false }
            return output.drawFilteredSource(remaining, blendMode: blendMode, coverage: coverage,
                extendedColor: extendedColor, sourceBounds: bounds)
        }
        if case let .shadow(_, _, _, shadowBlend, options) = filter.style,
           !options.intersection([.shadowOnly, .disablesGroup]).isEmpty {
            let foreground = sourceTexture
            guard applyFilter(
                filter: filter, options: style.filterOptions,
                sourceDiscarded: false, styleTransform: style.transform,
                primitive: primitive, shadowSourceOnly: true,
                primitiveClipBounds: style.clipBoundingRect,
                sourceBounds: sourceBounds) else { return false }
            guard sourceTexture !== foreground else { return false }
            let shadow = sourceTexture
            if options.contains(.shadowOnly) {
                guard output.applyMaskToSource() else { return false }
                return output.drawFilteredSource(remaining,
                                          blendMode: shadowBlend,
                                          coverage: nil,
                                          extendedColor: extendedColor)
            }
            if !remaining.isEmpty, !drawingBackend.isolateFilterBranchInputs() { return false }
            let branches: [(Texture, BlendMode, Texture?)] = options.contains(.shadowAbove)
                ? [(foreground, blendMode, coverage), (shadow, shadowBlend, nil)]
                : [(shadow, shadowBlend, nil), (foreground, blendMode, coverage)]
            var composed = false
            for (source, mode, coverage) in branches {
                drawingBackend.selectFilterSource(source)
                guard output.applyMaskToSource() else { return composed }
                let branch = output.drawFilteredSource(remaining,
                                          blendMode: mode,
                                          coverage: coverage,
                                          extendedColor: extendedColor)
                composed = composed || branch
            }
            return composed
        } else {
            guard applyFilter(
                filter: filter, options: style.filterOptions,
                sourceDiscarded: false, styleTransform: style.transform,
                primitive: primitive, pathSource: pathSource,
                primitiveClipBounds: style.clipBoundingRect,
                sourceBounds: sourceBounds) else { return false }
            guard output.applyMaskToSource() else { return false }
            return output.drawFilteredSource(
                remaining, blendMode: blendMode, coverage: coverage,
                colorOperations: noOp && colorOperations,
                extendedColor: extendedColor,
                colorInput: noOp ? colorInput : nil,
                colorInputLinear: colorInputLinear,
                sourceBounds: sourceBounds.map {
                    Self.filteredContentBounds(
                        $0, styles: [style], limit: style.clipBoundingRect)
                },
                preservesZeroAlphaColor: preservesZeroAlphaColor
                    || {
                        if case .blur = filter.style {
                            return style.filterOptions.contains(.linearColor)
                        }
                        return false
                    }())
        }
    }

    // Content bounds follow the effect output before intersecting the final
    // clip. In particular, a shadow-only mask can be disjoint from its source.
    static func filteredContentBounds(_ bounds: CGRect,
                                      styles: [RBDisplayList.Style],
                                      limit: CGRect) -> CGRect {
        var bounds = bounds
        for style in styles {
            if style.isIdentityColorFilter { continue }
            guard !bounds.isNull, !bounds.isEmpty,
                  RBDisplayList.Style.isFiniteInvertible(style.transform) else { continue }
            let local = bounds.applying(style.transform.inverted())
            let outputLimit = style.clipBoundingRect.isInfinite ? limit : style.clipBoundingRect
            if style is RBDisplayList.FilterStyle<RBFilter.GaussianBlur> {
                bounds = filterInputBounds(local, style: style).applying(style.transform)
                    .intersectionBounds(style.clipBoundingRect)
                continue
            }
            switch style.executionFilter.style {
            case let .shadow(_, radius, offset, _, options):
                if options.contains(.invertsAlpha) {
                    bounds = outputLimit
                } else {
                    let amount = max(0, Float(radius) * 2.8)
                    let shadow = RBDisplayList.Style.outset(local, by: amount, offset: offset)
                        .applying(style.transform)
                    bounds = options.contains(.shadowOnly) ? shadow : bounds.union(shadow)
                }
            case let .blur(radius, _):
                let amount = max(0, RBFilter.GaussianBlur.pixelMargin(Float(radius)))
                bounds = RBDisplayList.Style.outset(local, by: amount).applying(style.transform)
            case let .projectionTransform(matrix):
                bounds = projectiveBounds(local, applying: matrix)?.applying(style.transform) ?? limit
            case let .colorMatrix(matrix):
                if matrix.a5 > 0 { bounds = outputLimit }
            case let .alphaThreshold(minimum, maximum, _):
                if minimum >= maximum { bounds = .null }
                else if minimum < 0 { bounds = outputLimit }
            case .colorMultiply, .alphaMultiply, .brightness, .contrast, .saturate, .hueRotate:
                break
            case let .shader(shader, border):
                if !shader.options.contains(.colorFilter) {
                    bounds = RBDisplayList.CustomEffectStyle.outset(local, border: border)
                        .applying(style.transform)
                }
            case let .resolvedShader(_, options, border):
                if !options.contains(.colorFilter) {
                    bounds = RBDisplayList.CustomEffectStyle.outset(local, border: border)
                        .applying(style.transform)
                }
            }
            bounds = bounds.intersectionBounds(style.clipBoundingRect)
        }
        return bounds
    }

    @discardableResult
    func applyFilter(
        filter: Filter,
        options filterOptions: FilterOptions,
        sourceDiscarded: Bool,
        styleTransform: CGAffineTransform = .identity,
        primitive: FilledPrimitive? = nil,
        pathSource: RenderBackend.PathSource? = nil,
        shadowSourceOnly: Bool = false,
        primitiveClipBounds: CGRect? = nil,
        sourceBounds: CGRect? = nil,
        projectionInput: CGRect? = nil
    ) -> Bool {
        // The source already contains the content offset. Cancel it when
        // placing the filtered viewport back into the same destination pixels.
        let frame = CGRect(x: -contentOffset.x, y: -contentOffset.y,
                           width: self.viewport.width / self.contentScaleFactor,
                           height: self.viewport.height / self.contentScaleFactor)

        switch filter.style {
        case .shader, .resolvedShader:
            preconditionFailure("Custom filters require their retained shader style.")
        case let .projectionTransform(matrix):
            if matrix.isIdentity && blendMode.mayDiscardAlpha { return true }
            if !matrix.isInvertible {
                // A collapsed projection retains its filter boundary while
                // replacing the source with transparent pixels.
                return drawingBackend.clearFilteredSource(viewport: viewport)
            }
            guard let sampling = projectionFilterSamplingTransform(matrix, styleTransform: styleTransform)
            else { return false }
            // A mask plane covers the receiver and supplies no finite item extent.
            let scissor = projectionInput.flatMap { bounds -> ScissorRect? in
                let pixels = viewTransform.concatenating(RBAffineTransform.clipToPixels(in: viewport))
                var input = bounds.applying(pixels).integral
                // A retained identity layer samples the source task's
                // one-texel transparent border through the quadratic kernel.
                if matrix.isIdentity { input = input.insetBy(dx: -1, dy: -1) }
                let pixelProjection = ProjectionTransform(pixels.inverted()).concatenating(matrix)
                    .concatenating(ProjectionTransform(pixels))
                guard let coverage = Self.projectiveBounds(input, applying: pixelProjection) else { return nil }
                let region = coverage.intersectionBounds(viewport)
                guard !region.isNull && !region.isEmpty else {
                    return ScissorRect(x: 0, y: 0, width: 0, height: 0)
                }
                // Rasterize the rectangle at pixel centers, including its leading edges.
                let x = Int(ceil(region.minX - 0.5))
                let y = Int(ceil(region.minY - 0.5))
                return ScissorRect(x: x, y: y, width: Int(ceil(region.maxX - 0.5)) - x,
                                   height: Int(ceil(region.maxY - 0.5)) - y)
            }
            return drawingBackend.applyProjectionFilter(sampling, viewport: viewport, scissor: scissor)
        case let .brightness(amount):
            return applyColorMatrixFilter(RBColorStyle.Brightness(amount: amount).colorMatrix(options: filterOptions),
                                   options: filterOptions)
        case let .contrast(amount):
            return applyColorMatrixFilter(RBColorStyle.Contrast(amount: amount).colorMatrix(options: filterOptions),
                                   options: filterOptions)
        case let .saturate(amount):
            return applyColorMatrixFilter(RBColorStyle.Saturation(amount: amount).colorMatrix(options: filterOptions),
                                   options: filterOptions)
        case let .hueRotate(angle):
            return applyColorMatrixFilter(RBColorStyle.HueRotation(radians: Float(angle.radians))
                .colorMatrix(options: filterOptions), options: filterOptions)
        case let .colorMatrix(matrix):
            return applyColorMatrixFilter(matrix, options: filterOptions, isPremultiplied: filter.isPremultiplied)
        case let .alphaThreshold(minimum, maximum, color):
            return applyAlphaThresholdFilter(RBAlphaThresholdEffect(minimum: minimum, maximum: maximum,
                color: RecordedColor(color.resolve(in: environment))))
        case let .colorMultiply(color):
            let resolved = color.resolve(in: environment)
            let linear = filterOptions.contains(.linearColor)
            var matrix = ColorMatrix.identity
            matrix.r1 = linear ? resolved.linearRed : resolved.red
            matrix.g2 = linear ? resolved.linearGreen : resolved.green
            matrix.b3 = linear ? resolved.linearBlue : resolved.blue
            matrix.a4 = resolved.opacity
            return applyColorMatrixFilter(matrix, options: filterOptions)
        case let .alphaMultiply(color):
            let function = RBColorStyle.AlphaMultiply(color: RecordedColor(color.resolve(in: environment)))
            return applyColorMatrixFilter(function.colorMatrix(options: filterOptions), options: filterOptions)
        case let .blur(radius, options):
            return applyBlurFilter(radius: radius, options: options, filterOptions: filterOptions,
                                styleTransform: styleTransform, sourceBounds: sourceBounds)
        case let .shadow(color, radius, offset, blendMode, options):
            let shadow = primitive?.shadow(radius: Float(radius), color: color.resolve(in: environment),
                itemTransform: transform, styleTransform: styleTransform, offset: offset,
                inverted: options.contains(.invertsAlpha))
            let offset = CGPoint(x: styleTransform.a * offset.x + styleTransform.c * offset.y,
                                 y: styleTransform.b * offset.x + styleTransform.d * offset.y)
            var colorMatrix = ColorMatrix.zero
            let color = color.backendColor(in: self.environment)
            colorMatrix.a4 = Float(color.a) // alpha factor (multiply)
            if options.contains(.invertsAlpha) {
                colorMatrix.a4 = -Float(color.a)
                colorMatrix.a5 = Float(color.a)
            }
            colorMatrix.r5 = Float(color.r) // constant
            colorMatrix.g5 = Float(color.g) // constant
            colorMatrix.b5 = Float(color.b) // constant
            let source: RenderBackend.ShadowSource
            if let shadow {
                source = .primitive(shadow.primitive, transform: shadow.transform,
                    clipBounds: primitiveClipBounds, mayDiscardAlpha: blendMode.mayDiscardAlpha)
            } else {
                let inverted = options.contains(.invertsAlpha)
                // Inverting zero alpha contributes even beyond the shifted
                // source texture. Keep the destination quad and shift its UVs.
                let pixelOffset = CGPoint(
                    x: (offset.x * viewTransform.a + offset.y * viewTransform.c) * viewport.width * 0.5,
                    y: -(offset.x * viewTransform.b + offset.y * viewTransform.d) * viewport.height * 0.5)
                source = .image(
                    frame: inverted ? frame : frame.offsetBy(dx: offset.x, dy: offset.y),
                    textureFrame: inverted ? viewport.offsetBy(dx: -pixelOffset.x, dy: -pixelOffset.y) : viewport,
                    inverted: inverted)
            }
            guard drawingBackend.makeShadowSource(source, coordinates: drawingCoordinates) else {
                Log.error("GraphicsContext shadow encoding failed.")
                return false
            }
            // Keep source alpha through both Gaussian axes before tinting.
            // Quantizing a tinted input changes the later grouped color.
            if shadow == nil {
                // The tint consumes the blurred alpha in the receiving color space.
                guard applyBlurFilter(radius: radius, options: [], filterOptions: filterOptions,
                                      styleTransform: styleTransform, sourceBounds: nil),
                      applyColorMatrixFilter(colorMatrix, options: []) else {
                    drawingBackend.finishShadowComposition()
                    Log.error("GraphicsContext shadow filtering failed.")
                    return false
                }
            }

            if shadowSourceOnly { return true }
            var disablesGroup = options.contains(.disablesGroup)
            if sourceDiscarded { disablesGroup = true }

            if disablesGroup {
                defer { drawingBackend.finishShadowComposition() }
                return applyBlendMode(blendMode: blendMode, opacity: opacity, applyMask: true)
            } else {
                return drawingBackend.composeShadowGroup(blendMode: blendMode,
                    shadowAbove: options.contains(.shadowAbove), coordinates: drawingCoordinates,
                    pathSource: options.isEmpty ? pathSource : nil,
                    rasterReceiver: drawingBackend.styleRasterReceiver)
            }
        }
    }

    private func applyBlurFilter(radius: CGFloat, options: BlurOptions, filterOptions: FilterOptions,
                                 styleTransform: CGAffineTransform, sourceBounds: CGRect?) -> Bool {
        let scales = RBDisplayList.Style.axisScales(styleTransform) * Float(contentScaleFactor)
        let radii = SIMD2<Float>(repeating: Float(radius)) * scales
        if max(radii.x, radii.y) < 0.25 { return true }
        let blurBounds = sourceBounds.map {
            let local = $0.applying(styleTransform.inverted())
            return RBDisplayList.Style.outset(
                local, by: max(0, RBFilter.GaussianBlur.pixelMargin(Float(radius)))
            )
            .applying(styleTransform)
        }
        return applyBlur(
            radii: radii, options: options, outputBounds: blurBounds,
            linearColor: filterOptions.contains(.linearColor))
    }

    func filterScissorRect(bounds: CGRect) -> ScissorRect {
        guard !bounds.isEmpty else { return ScissorRect(x: 0, y: 0, width: 0, height: 0) }
        let clipToPixels = RBAffineTransform.clipToPixels(in: viewport)
        let pixels = bounds.applying(viewTransform.concatenating(clipToPixels))
            .integral.intersectionBounds(viewport)
        if pixels.isNull || pixels.isEmpty {
            return ScissorRect(x: 0, y: 0, width: 0, height: 0)
        } else {
            return ScissorRect(
                x: Int(pixels.minX), y: Int(pixels.minY),
                width: Int(pixels.width), height: Int(pixels.height))
        }
    }

    // Filters capture their coordinate space when installed. Fragment sampling
    // traverses the inverse effect between full-texture UVs and that space.
    func projectionFilterSamplingTransform(_ projection: ProjectionTransform,
                                           styleTransform: CGAffineTransform) -> ProjectionTransform? {
        guard RBDisplayList.Style.isFiniteInvertible(styleTransform),
              RBDisplayList.Style.isFiniteInvertible(viewTransform) else { return nil }
        let worldToUV = viewTransform.concatenating(CGAffineTransform(
            a: viewport.width / (2 * resolution.width), b: 0,
            c: 0, d: -viewport.height / (2 * resolution.height),
            tx: viewport.midX / resolution.width, ty: viewport.midY / resolution.height))
        var inverse = projection
        guard inverse.invert() else { return nil }
        let mapping = ProjectionTransform(worldToUV.inverted())
            .concatenating(ProjectionTransform(styleTransform.inverted()))
            .concatenating(inverse)
            .concatenating(ProjectionTransform(styleTransform))
            .concatenating(ProjectionTransform(worldToUV))
        // The shader multiplies a column vector; public transforms use rows.
        var sampling = ProjectionTransform()
        sampling.m11 = mapping.m11
        sampling.m12 = mapping.m21
        sampling.m13 = mapping.m31
        sampling.m21 = mapping.m12
        sampling.m22 = mapping.m22
        sampling.m23 = mapping.m32
        sampling.m31 = mapping.m13
        sampling.m32 = mapping.m23
        sampling.m33 = mapping.m33
        return sampling
    }

    @discardableResult
    func applyColorMatrixFilter(_ matrix: ColorMatrix, options: FilterOptions,
                                normalized: Bool = false, layerInput: Bool = false,
                                layerFilter: RBFilter.ColorMatrix? = nil,
                                isPremultiplied: Bool = false,
                                preservesZeroAlphaColor: Bool = false, sourceBounds: CGRect? = nil) -> Bool {
        let frame = CGRect(x: -contentOffset.x, y: -contentOffset.y,
            width: viewport.width / contentScaleFactor, height: viewport.height / contentScaleFactor)
        // Select the integer input domain independently of a reusable texture's
        // antialias fringe. Alpha-producing offsets pass no finite bounds.
        return drawingBackend.applyColorMatrixFilter(matrix,
            viewport: viewport, frame: frame, viewTransform: viewTransform,
            scissor: sourceBounds.map { filterScissorRect(bounds: $0) },
            linearColor: options.contains(.linearColor), normalized: normalized,
            layerInput: layerInput, isPremultiplied: isPremultiplied,
            preservesZeroAlphaColor: preservesZeroAlphaColor, layerFilter: layerFilter)
    }

    func encodeColorMatrixFilter(renderPass: RenderCommandPass,
                                 frame: CGRect,
                                 texture: Texture,
                                 textureFrame: CGRect,
                                 colorMatrix: ColorMatrix,
                                 blendState: BlendState,
                                 color: BackendColor,
                                 linearColor: Bool = false,
                                 normalized: Bool = false,
                                 layerInput: Bool = false,
                                 isPremultiplied: Bool = false,
                                 preservesZeroAlphaColor: Bool = false,
                                 halfAlphaTransform: Bool = false,
                                 sampler: SamplerState? = nil) -> Bool {
        drawingBackend.encodeColorMatrixFilter(renderPass: renderPass,
            frame: frame, viewTransform: viewTransform, texture: texture,
            textureFrame: textureFrame, colorMatrix: colorMatrix,
            blendState: blendState, color: color, linearColor: linearColor,
            normalized: normalized, layerInput: layerInput,
            isPremultiplied: isPremultiplied,
            preservesZeroAlphaColor: preservesZeroAlphaColor,
            halfAlphaTransform: halfAlphaTransform, sampler: sampler)
    }

}
