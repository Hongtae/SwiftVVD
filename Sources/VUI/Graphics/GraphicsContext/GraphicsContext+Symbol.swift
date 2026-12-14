//
//  File: GraphicsContext+Symbol.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation

extension GraphicsContext {
    func draw(
        _ symbol: ResolvedVectorSymbol,
        image: ImageDrawing,
        in rect: CGRect,
        style: FillStyle,
        opacityMultiplier: Double = 1
    ) {
        if let replacement = image.symbolReplacementPresentation {
            drawSymbolReplacement(replacement, in: rect, style: style)
            return
        }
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

    private func drawSymbolReplacement(_ presentation: ImageDrawing.SymbolReplacementPresentation,
                                       in rect: CGRect, style: FillStyle) {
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

    func symbolShading(for semanticLevel: Int) -> Shading {
        let level = UInt32(clamping: max(semanticLevel, 0))
        let style = HierarchicalShapeStyle(id: min(level, 4))
        var shape = _ShapeStyle_Shape(
            operation: .fallbackColor(level: 0),
            environment: environment
        )
        style._apply(to: &shape)
        return shape.resolvedShading ?? .style(ForegroundStyle())
    }
}
