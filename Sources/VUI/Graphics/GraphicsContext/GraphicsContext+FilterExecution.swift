//
//  File: GraphicsContext+FilterExecution.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

extension GraphicsContext {
    // Only the initial operation can use primitive or path geometry. Subsequent
    // operations carry the receiving bounds and color properties of the source.
    struct FilteredSource {
        let blendMode: BlendMode
        let coverage: Texture?
        let extendedColor: Bool
        var bounds: CGRect?
        var colorOperations = false
        var colorInput: SIMD4<Float>?
        var colorInputLinear = false
        var preservesZeroAlphaColor = false

        // A threshold or shader produces new pixels, ending direct paint
        // evaluation and the preceding zero-alpha color association.
        fileprivate func sampled(bounds: CGRect?) -> Self {
            Self(blendMode: blendMode, coverage: coverage, extendedColor: extendedColor, bounds: bounds)
        }
    }

    func drawFilteredSource(_ styles: ArraySlice<RBDisplayList.Style>,
                            source: FilteredSource,
                            primitive: FilledPrimitive? = nil,
                            pathSource: RenderBackend.PathSource? = nil) -> Bool {
        guard let style = styles.first else {
            includeFilterColor(source)
            return applyBlendMode(blendMode: source.blendMode,
                                  applyMask: true,
                                  coverage: source.coverage,
                                  sourceIsMasked: true,
                                  preservesZeroAlphaColor: source.preservesZeroAlphaColor)
        }
        let remaining = styles.dropFirst()
        if let function = style.colorMatrixFunction {
            return drawColorMatrixChain(function, style: style, following: remaining, source: source)
        }

        var output = self
        output.deviceClipBoundingRect = style is RBDisplayList.AlphaThresholdStyle
            ? deviceClipBoundingRect.intersectionBounds(style.clipBoundingRect) : style.clipBoundingRect
        guard let output = output.resolvingClips(style.clipValues,
                                                primitiveBounds: style.clipBoundingRect,
                                                solidFillCoverage: true,
                                                rasterReceiver: drawingBackend.styleRasterReceiver)
        else { return false }

        // Prepared layers can have different radii per axis. Preserve both
        // before converting other styles into their command representation.
        if let blur = style as? RBDisplayList.FilterStyle<RBFilter.GaussianBlur>,
           blur.filter.radii.x != blur.filter.radii.y {
            return drawAnisotropicBlur(blur, source: source, output: output, remaining: remaining)
        }
        let filter = style.executionFilter
        let noOp: Bool
        switch filter.style {
        case let .blur(radius, _): noOp = radius <= 0
        case let .projectionTransform(matrix): noOp = matrix.isIdentity && source.blendMode.mayDiscardAlpha
        default: noOp = false
        }
        if !noOp { includeFilterColor(source) }
        if let threshold = style as? RBDisplayList.AlphaThresholdStyle {
            return drawFilteredThreshold(threshold, source: source, output: output, remaining: remaining)
        }
        if let custom = style as? RBDisplayList.FilterStyle<RBFilter.Custom> {
            return drawFilteredShader(custom.filter.closure, options: custom.filter.options,
                                      style: style, source: source, output: output, remaining: remaining)
        }
        if let effect = style as? RBDisplayList.CustomEffectStyle {
            return drawFilteredShader(effect.closure, options: effect.options,
                                      style: effect, source: source, output: output, remaining: remaining)
        }
        if case let .shadow(_, _, _, shadowBlend, options) = filter.style,
           !options.intersection([.shadowOnly, .disablesGroup]).isEmpty {
            return drawShadowBranches(filter, style: style, primitive: primitive,
                                      shadowBlend: shadowBlend, options: options,
                                      source: source, output: output, remaining: remaining)
        }

        guard applyFilter(filter: filter, options: style.filterOptions,
                          sourceDiscarded: false, styleTransform: style.transform,
                          primitive: primitive, pathSource: pathSource,
                          primitiveClipBounds: style.clipBoundingRect,
                          sourceBounds: source.bounds) else { return false }
        let linearBlur: Bool
        if case .blur = filter.style {
            linearBlur = style.filterOptions.contains(.linearColor)
        } else {
            linearBlur = false
        }
        return output.continueFilteredSource(source, after: style, remaining: remaining,
                                             noOp: noOp, linearBlur: linearBlur)
    }

    private func includeFilterColor(_ source: FilteredSource) {
        if let color = source.colorInput {
            drawingBackend.colorInfo.include(color, linear: source.colorInputLinear)
        }
    }

    private func continueFilteredSource(_ source: FilteredSource,
                                        after style: RBDisplayList.Style,
                                        remaining: ArraySlice<RBDisplayList.Style>,
                                        noOp: Bool,
                                        linearBlur: Bool) -> Bool {
        guard applyMaskToSource() else { return false }
        var next = source
        if !noOp {
            next.colorOperations = false
            next.colorInput = nil
        }
        next.bounds = source.bounds.map {
            Self.filteredContentBounds($0, style: style, limit: style.clipBoundingRect)
        }
        next.preservesZeroAlphaColor = source.preservesZeroAlphaColor || linearBlur
        return drawFilteredSource(remaining, source: next)
    }

    private func drawColorMatrixChain(_ function: RBColorMatrixFn,
                                      style: RBDisplayList.Style,
                                      following: ArraySlice<RBDisplayList.Style>,
                                      source: FilteredSource) -> Bool {
        let matrix = function.colorMatrix(options: style.filterOptions)
        let mayDiscard = source.blendMode.mayDiscardAlpha
        let direct = source.colorOperations && mayDiscard && matrix.a5 == 0
        var chain = RBFilter.ColorMatrix(options: style.filterOptions, function: function,
                                        isPremultiplied: style.isPremultipliedColorFilter)
        var remaining = following
        var clips = style.clipValues
        var bounds = style.clipBoundingRect
        if mayDiscard && matrix.hasZeroAlpha { return true }
        while let next = remaining.first, let function = next.colorMatrixFunction {
            let matrix = function.colorMatrix(options: next.filterOptions)
            let filter = RBFilter.ColorMatrix(options: next.filterOptions, function: function,
                                             isPremultiplied: next.isPremultipliedColorFilter)
            if mayDiscard && matrix.hasZeroAlpha { return true }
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
        guard let output = output.resolvingClips(clips, primitiveBounds: bounds, solidFillCoverage: true)
        else { return false }
        let combined = remaining.startIndex == following.startIndex
            ? matrix : chain.function.colorMatrix(options: chain.options)
        let linear = chain.options.contains(.linearColor)
        let color = direct ? source.colorInput.map {
            combined.applying(to: $0, linear: linear, isPremultiplied: chain.isPremultiplied)
        } : nil
        if !direct { includeFilterColor(source) }

        // An alpha offset needs a rasterized input. Only an existing texture
        // takes the sampled filter, even when a paint also requires a layer.
        let inputBounds = combined.a5 == 0
            ? (!mayDiscard && remaining.first?.colorMatrixFunction != nil ? bounds : source.bounds)
            : nil
        guard applyColorMatrixFilter(
            combined,
            options: chain.options,
            normalized: !direct && !source.extendedColor && !drawingBackend.discardsColor,
            layerInput: !source.colorOperations || combined.a5 != 0,
            layerFilter: source.colorOperations ? nil : chain,
            isPremultiplied: chain.isPremultiplied,
            preservesZeroAlphaColor: source.preservesZeroAlphaColor,
            sourceBounds: inputBounds) else { return false }
        guard output.applyMaskToSource() else { return false }

        var next = source
        next.colorOperations = direct
        next.colorInput = color
        next.colorInputLinear = linear
        // An alpha offset creates coverage. Destructive multi-pass composition
        // can also require the whole intermediate plane's RGB at zero alpha.
        if combined.a5 > 0 || (!mayDiscard && !direct &&
            (chain.isPremultiplied || remaining.first?.isPremultipliedColorFilter == true)) {
            next.bounds = bounds
        }
        next.preservesZeroAlphaColor = source.preservesZeroAlphaColor || chain.isPremultiplied
        return output.drawFilteredSource(remaining, source: next)
    }

    private func drawAnisotropicBlur(_ style: RBDisplayList.FilterStyle<RBFilter.GaussianBlur>,
                                     source: FilteredSource,
                                     output: GraphicsContext,
                                     remaining: ArraySlice<RBDisplayList.Style>) -> Bool {
        let radii = style.filter.radii * RBDisplayList.Style.axisScales(style.transform) *
            Float(contentScaleFactor)
        let noOp = style.filter.radii.x <= 0 && style.filter.radii.y <= 0
        if !noOp { includeFilterColor(source) }
        let linear = style.filterOptions.contains(.linearColor)
        if max(radii.x, radii.y) >= 0.25 {
            let bounds = source.bounds.map {
                Self.filterInputBounds($0.applying(style.transform.inverted()), style: style)
                    .applying(style.transform)
            }
            guard applyBlur(radii: radii, options: style.filter.options, outputBounds: bounds,
                            linearColor: linear) else { return false }
        }
        return output.continueFilteredSource(source, after: style, remaining: remaining,
                                             noOp: noOp, linearBlur: linear)
    }

    private func drawFilteredThreshold(_ threshold: RBDisplayList.AlphaThresholdStyle,
                                       source: FilteredSource,
                                       output: GraphicsContext,
                                       remaining: ArraySlice<RBDisplayList.Style>) -> Bool {
        // Derivative neighbors outside the clipped layer read transparent
        // input. Fractional coverage itself only masks the result.
        if let clip = output.storage.state.pointee.clipScissorRect, clip != viewport {
            guard drawingBackend.applyMask(to: sourceTexture, mask: deviceResources.defaultMaskTexture,
                                           viewport: viewport, clip: clip) else { return false }
        }
        let inputBounds = source.bounds.map {
            Self.filteredContentBounds($0, styles: remaining, limit: output.deviceClipBoundingRect)
        }
        guard output.applyAlphaThresholdFilter(threshold.effect, sourceBounds: inputBounds,
                                                normalized: !source.extendedColor),
              output.applyMaskToSource() else { return false }
        let bounds = threshold.effect.bounds(source.bounds ?? .infinite)
        return output.drawFilteredSource(remaining, source: source.sampled(bounds: bounds))
    }

    private func drawFilteredShader(_ closure: RBCustomShader.Closure,
                                    options: Shader.Options,
                                    style: RBDisplayList.Style,
                                    source: FilteredSource,
                                    output: GraphicsContext,
                                    remaining: ArraySlice<RBDisplayList.Style>) -> Bool {
        let effect = style is RBDisplayList.CustomEffectStyle
        let input = source.bounds.map { bounds -> CGRect in
            let bounds = bounds.intersectionBounds(deviceClipBoundingRect)
            guard effect || storage.state.pointee.clipScissorRect != nil,
                  storage.state.pointee.maskTexture == nil,
                  !bounds.isNull, !bounds.isEmpty, !bounds.isInfinite else { return bounds }
            let pixels = viewTransform.concatenating(RBAffineTransform.clipToPixels(in: viewport))
            guard RBDisplayList.Style.isFiniteInvertible(pixels),
                  pixels.b == 0, pixels.c == 0 else { return bounds }
            return bounds.applying(pixels).integral.applying(pixels.inverted())
        }
        // Color filters operate on the input domain. A layer effect may
        // extend it by the shader's declared sampling border.
        let bounds = effect ? input.map {
            Self.filteredContentBounds($0, style: style, limit: style.clipBoundingRect)
        } : input
        guard applyCustomShaderFilter(closure, options: options, styleTransform: style.transform,
                                      inputBounds: input, outputBounds: bounds),
              output.applyMaskToSource() else { return false }
        return output.drawFilteredSource(remaining, source: source.sampled(bounds: bounds))
    }

    private func drawShadowBranches(_ filter: Filter,
                                    style: RBDisplayList.Style,
                                    primitive: FilledPrimitive?,
                                    shadowBlend: BlendMode,
                                    options: ShadowOptions,
                                    source: FilteredSource,
                                    output: GraphicsContext,
                                    remaining: ArraySlice<RBDisplayList.Style>) -> Bool {
        let foreground = sourceTexture
        guard applyFilter(filter: filter, options: style.filterOptions,
                          sourceDiscarded: false, styleTransform: style.transform,
                          primitive: primitive, shadowSourceOnly: true,
                          primitiveClipBounds: style.clipBoundingRect,
                          sourceBounds: source.bounds) else { return false }
        guard sourceTexture !== foreground else { return false }
        let shadow = sourceTexture
        let shadowSource = FilteredSource(blendMode: shadowBlend, coverage: nil,
                                          extendedColor: source.extendedColor)
        if options.contains(.shadowOnly) {
            guard output.applyMaskToSource() else { return false }
            return output.drawFilteredSource(remaining, source: shadowSource)
        }
        if !remaining.isEmpty, !drawingBackend.isolateFilterBranchInputs() { return false }
        let foregroundSource = source.sampled(bounds: nil)
        let branches = options.contains(.shadowAbove)
            ? [(foreground, foregroundSource), (shadow, shadowSource)]
            : [(shadow, shadowSource), (foreground, foregroundSource)]
        var composed = false
        for (texture, branch) in branches {
            drawingBackend.selectFilterSource(texture)
            guard output.applyMaskToSource() else { return composed }
            let rendered = output.drawFilteredSource(remaining, source: branch)
            composed = composed || rendered
        }
        return composed
    }
}
