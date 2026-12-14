//
//  File: GraphicsContext+SVG.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation

extension GraphicsContext {
    public func draw(_ svg: SVG, in rect: CGRect) {
        draw(svg, shading: nil, in: rect, stretchesToFill: false)
    }

    public func draw(_ layer: SVG.Layer) {
        draw(layer, opacity: layer.opacity, applying: .identity, shading: nil)
    }

    func draw(_ svg: SVG, shading: Shading?, in rect: CGRect, stretchesToFill: Bool) {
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
}
