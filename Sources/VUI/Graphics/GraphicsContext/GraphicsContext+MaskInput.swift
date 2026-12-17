//
//  File: GraphicsContext+MaskInput.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

extension GraphicsContext {
    private func maskColorMatrices(_ item: RBDisplayList.Item) -> [ColorMatrix]? {
        let styles = item.state.style?.executionStyles ?? []
        guard styles.allSatisfy({ $0.colorMatrixFunction != nil }) else { return nil }
        return styles.compactMap { $0.colorMatrixFunction?.colorMatrix(options: $0.filterOptions) }
    }

    func layerMaskInput(_ contents: any RBLayerExecutionContents,
                        commandInput: RBDisplayList.Item?,
                        bounds: CGRect,
                        receivingBounds: CGRect?,
                        options: ClipOptions,
                        effect: RBDisplayList.Layer.Effect,
                        removedShadow: Bool) -> (pixelExtent: CGRect?, discardsColor: Bool) {
        guard effect.projection == nil else { return (nil, false) }
        var pixelExtent: CGRect?
        var discardsColor = false
        let matrixInput: (filters: [RBFilter.ColorMatrix], isPrimitive: Bool)? = {
            if let layer = contents.rootLayer,
               let filter = layer.singleOperationColorMatrixFilter,
               let input = layer.singleItem, input.hasPrimitiveColorFilterInput,
               input.style == nil, filter.filter.function.hasAlphaOffset {
                return ([filter.filter], true)
            }
            let items = contents.items
            var filters: [RBFilter.ColorMatrix] = []
            var isPrimitive = false
            for command in items {
                guard let wrapper = command as? RBDisplayList.LayerItem, let layer = wrapper.layer,
                      let filter = layer.firstFilter as? RBDisplayList.GenericFilter<RBFilter.ColorMatrix>,
                      filter.next == nil, let input = layer.singleItem else { return nil }
                if input.hasPrimitiveColorFilterInput {
                    guard wrapper.effect.projection == nil, input.style == nil,
                          filter.filter.function.hasAlphaOffset else { return nil }
                    isPrimitive = true
                } else if items.count != 1 || !input.hasSampledColorFilterInput {
                    return nil
                }
                filters.append(filter.filter)
            }
            return filters.isEmpty ? nil : (filters, isPrimitive)
        }()
        if let matrixInput {
            let pixels = viewTransform.concatenating(RBAffineTransform.clipToPixels(in: viewport))
            let domain = bounds.intersectionBounds(deviceClipBoundingRect)
                .intersectionBounds(receivingBounds ?? .infinite).applying(pixels)
            // Clip the receiving domain before adding the sampling border.
            // Its resulting origin also fixes the primitive's raster basis.
            let extent = (matrixInput.isPrimitive ? domain.intersectionBounds(viewport) : domain)
                .integral.insetBy(dx: -1, dy: -1)
            if !extent.isNull, !extent.isEmpty,
               [extent.minX, extent.minY, extent.width, extent.height].allSatisfy(\.isFinite),
               extent.width < CGFloat(Int32.max), extent.height < CGFloat(Int32.max) {
                pixelExtent = extent
                discardsColor = matrixInput.filters.allSatisfy { filter in
                    let matrix = filter.function.colorMatrix(options: filter.options)
                    return [matrix.a1, matrix.a2, matrix.a3].allSatisfy { Float16($0) == 0 }
                }
            }
        } else if let item = commandInput, let matrices = maskColorMatrices(item) {
            let sampledPaint: Bool
            switch item.contents {
            case let .image(image, _, _): sampledPaint = image.hasRasterSource
            case .shading:
                // Normal paint coverage stays in the receiving coordinate
                // space; inversion requires a sampled layer operand.
                sampledPaint = options.contains(.inverse) || matrices.contains { $0.a5 != 0 }
            default: sampledPaint = false
            }
            let pixels = viewTransform.concatenating(RBAffineTransform.clipToPixels(in: viewport))
            let extent = bounds.intersectionBounds(deviceClipBoundingRect)
                .intersectionBounds(receivingBounds ?? .infinite).applying(pixels)
                .integral.insetBy(dx: -1, dy: -1)
            // A sampled clip owns its raster basis and one transparent border
            // pixel. Spatial effects retain their separate input-ROI selection.
            if sampledPaint, !extent.isNull, !extent.isEmpty,
               [extent.minX, extent.minY, extent.width, extent.height].allSatisfy(\.isFinite),
               extent.width < CGFloat(Int32.max), extent.height < CGFloat(Int32.max) {
                pixelExtent = extent
                // RGB-dependent alpha functions still require their color
                // input format. Other sampled masks retain unquantized alpha.
                discardsColor = matrices.allSatisfy {
                    $0.a1 == 0 && $0.a2 == 0 && $0.a3 == 0
                }
            } else {
                pixelExtent = nil
            }
        } else {
            pixelExtent = nil
        }
        if let item = commandInput,
           let blur = item.state.style as? RBDisplayList.FilterStyle<RBFilter.GaussianBlur>, blur.next == nil,
           blur.clip == nil {
            switch item.contents {
            case let .image(image, _, _): discardsColor = image.hasRasterSource
            case .shading: discardsColor = true
            default: break
            }
        }
        if let item = commandInput,
           let input = shadowMaskInput(item, contents: contents, receivingBounds: receivingBounds,
                                       options: options, removedShadow: removedShadow) {
            return input
        }
        return (pixelExtent, discardsColor)
    }

    private func shadowMaskInput(_ item: RBDisplayList.Item, contents: any RBLayerExecutionContents,
                                 receivingBounds: CGRect?, options: ClipOptions, removedShadow: Bool)
        -> (pixelExtent: CGRect?, discardsColor: Bool)? {
        if let shadow = item.state.style as? RBDisplayList.ShadowStyle, shadow.next == nil,
           shadow.options.subtracting([.shadowAbove, .shadowOnly, .disablesGroup, .invertsAlpha]).isEmpty,
           shadow.filterOptions.subtracting(.linearColor).isEmpty,
           (0...27).contains(shadow.blendMode.rawValue),
           item.state.blendMode == .normal,
           shadow.radius.isFinite, shadow.radius >= 0,
           shadow.offset.x.isFinite, shadow.offset.y.isFinite,
           item.state.opacity.isFinite, item.state.opacity > 0, item.state.opacity <= 1,
           RBDrawingStateGetDefaultColorSpace(storage.state) == .sRGB,
           RBDisplayList.Style.isFiniteInvertible(shadow.transform),
           RBDisplayList.Style.isFiniteInvertible(item.state.transform),
           RBDisplayList.Style.isFiniteInvertible(viewTransform) {
            let sampledPaint: Bool
            let sourceBounds: CGRect
            let directShadingMask: Bool
            switch item.contents {
            case let .image(image, rect, _):
                sampledPaint = image.hasRasterSource && image.image.interpolation == .low
                sourceBounds = rect
                directShadingMask = false
            case let .shading(_, rect):
                sampledPaint = item.state.clip != nil && item.state.clips.allSatisfy {
                    $0.sampledInputMinimumScale != nil
                }
                sourceBounds = rect
                directShadingMask = !options.contains(.inverse) &&
                    (removedShadow || (shadow.radius == 0 &&
                        shadow.options.contains(.shadowOnly) &&
                        !shadow.options.contains(.invertsAlpha)))
            default:
                sampledPaint = false
                sourceBounds = .null
                directShadingMask = false
            }
            let axes = RBDisplayList.Style.axisScales(shadow.transform)
            let density = (axes.x + axes.y) * 0.5 * Float(contentScaleFactor)
            let pixels = viewTransform.concatenating(RBAffineTransform.clipToPixels(in: viewport))
            let offset = CGPoint(
                x: shadow.transform.a * shadow.offset.x + shadow.transform.c * shadow.offset.y,
                y: shadow.transform.b * shadow.offset.x + shadow.transform.d * shadow.offset.y)
            let pixelOffset = CGPoint(x: pixels.a * offset.x + pixels.c * offset.y,
                                      y: pixels.b * offset.x + pixels.d * offset.y)
            let source = sourceBounds.applying(item.state.transform).applying(pixels)
            let blur = RBFilter.GaussianBlur(radius: shadow.radius, options: [])
            let layerScale = blur.layerScale(density, minimum: contents.blurInputMinimumScale ?? 1)
            let layerRadii = axes * (Float(contentScaleFactor) * layerScale * shadow.radius)
            let filterScale = min(1, 5.25 / max(layerRadii.x, layerRadii.y))
            let scale = layerScale * filterScale
            let radii = layerRadii * filterScale
            let shadowBounds = source.offsetBy(dx: pixelOffset.x, dy: pixelOffset.y)
                .insetBy(dx: -CGFloat(RBFilter.GaussianBlur.pixelMargin(radii.x) / scale),
                         dy: -CGFloat(RBFilter.GaussianBlur.pixelMargin(radii.y) / scale))
            let boundedByForeground = shadow.options.contains(.shadowAbove) &&
                shadow.options.intersection([.shadowOnly, .disablesGroup]).isEmpty &&
                [.clear, .sourceIn, .sourceAtop, .destinationIn, .destinationOut].contains(shadow.blendMode)
            let outputBounds = boundedByForeground ? source : shadow.options.contains(.invertsAlpha) ? CGRect.infinite
                : (shadow.options.contains(.shadowOnly) ? shadowBounds : shadowBounds.union(source))
            let extent = outputBounds
                .intersectionBounds(shadow.clipBoundingRect.applying(pixels))
                .intersectionBounds(deviceClipBoundingRect.applying(pixels))
                .intersectionBounds((receivingBounds ?? .infinite).applying(pixels))
                .integral.insetBy(dx: -1, dy: -1)
            if sampledPaint, scale.isFinite, scale > 0, scale <= 1,
               !sourceBounds.isNull, !sourceBounds.isEmpty, !sourceBounds.isInfinite,
               !extent.isNull, !extent.isEmpty,
               [extent.minX, extent.minY, extent.width, extent.height].allSatisfy(\.isFinite),
               extent.width < CGFloat(Int32.max), extent.height < CGFloat(Int32.max) {
                // The outer alpha group owns this border; its nested blur
                // input retains the Gaussian region without another border.
                // A single unblurred shaded mask uses the receiving pass's
                // pixel-pair basis. Sampling it from a cropped alpha task can
                // change hard image-edge derivatives.
                return (directShadingMask ? nil : extent, true)
            }
        }
        return nil
    }
}
