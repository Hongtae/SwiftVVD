//
//  File: GraphicsContext+Coverage.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

extension GraphicsContext {
    // Destructive composition needs raster coverage independently of paint alpha.
    // These are draw-local backend inputs, never retained drawing-state resources.
    enum SourceCoverage {
        case viewport
        case fill(Path, FillStyle, scissor: ScissorRect? = nil, mask: Texture? = nil)
        case stroke(Path, StrokeStyle, antialiased: Bool)
        case rectangles([CGRect], CGAffineTransform)
        case primitive(FilledPrimitive, coversMesh: Bool = false, includesPlaneAlpha: Bool = false)
        case glyphs([ResolvedTextSource.Drawing.Batch], [[_Vertex]], ScissorRect?)
        case quads([[_Vertex]], ScissorRect?)
    }

    // Bounds are independent of paint alpha: a threshold can make transparent
    // pixels inside an item visible without extending its nonnegative domain.
    fileprivate static func coverageBounds(_ coverage: SourceCoverage, context: GraphicsContext) -> CGRect? {
        switch coverage {
        case .viewport: return nil
        case let .fill(path, _, _, _): return path.boundingBoxOfPath.applying(context.transform)
        case let .stroke(path, style, _):
            let radius = style.lineWidth * 0.5 * max(1, style.miterLimit)
            return path.boundingBoxOfPath.insetBy(dx: -radius, dy: -radius).applying(context.transform)
        case let .rectangles(rects, transform):
            return rects.reduce(CGRect.null) { $0.union($1.applying(transform.concatenating(context.transform))) }
        case let .primitive(primitive, _, _):
            if primitive.strokeLine != nil { return primitive.bounds(transform: context.transform) }
            // Ellipses store a radial rect. Restore its aspect before filters
            // consume the geometry's bounds in world coordinates.
            let rect = CGRect(
                x: CGFloat(Float(primitive.rect.minX) * primitive.aspect),
                y: CGFloat(Float(primitive.rect.minY)),
                width: CGFloat(Float(primitive.rect.width) * primitive.aspect),
                height: CGFloat(Float(primitive.rect.height)))
            return rect.applying(context.transform)
        case let .quads(vertices, _), let .glyphs(_, vertices, _):
            let positions = vertices.flatMap { $0 }.map { $0.position }
            guard let first = positions.first else { return .null }
            var left = first.0, right = first.0, top = first.1, bottom = first.1
            for point in positions {
                left = min(left, point.0)
                right = max(right, point.0)
                top = min(top, point.1)
                bottom = max(bottom, point.1)
            }
            let rect = CGRect(x: CGFloat(left), y: CGFloat(top), width: CGFloat(right - left), height: CGFloat(bottom - top))
            return rect.applying(context.viewTransform.inverted())
        }
    }

    var needsSourceCoverage: Bool { blendMode.requiresSourceCoverage }

    func isTransparentNormalSource(_ shading: Shading) -> Bool {
        guard blendMode == .normal, filters.isEmpty, shading.properties.count == 1,
              case let .color(color) = shading.properties[0] else { return false }
        return color.resolve(in: environment).opacity == 0
    }

    func makeSourceCoverage(_ coverage: SourceCoverage) -> Texture? {
        // Independent shadows do not turn the foreground into a texture group.
        let groupsSource = (storage.state.pointee.style?.executionStyles ?? []).contains {
            if $0.isIdentityColorFilter { return false }
            if case let .shadow(_, _, _, _, options) = $0.executionFilter.style {
                return options.intersection([.shadowOnly, .disablesGroup]).isEmpty
            }
            return true
        }
        let coverage = groupsSource ? .viewport : coverage
        if case let .fill(_, _, _, mask?) = coverage { return mask }
        let antialiased: Bool
        switch coverage {
        case let .fill(_, style, _, _):
            antialiased = style.isAntialiased && !environment.disableMSAA
        case let .stroke(_, _, enabled):
            antialiased = enabled && !environment.disableMSAA
        default:
            antialiased = false
        }
        return drawingBackend.makeSourceCoverage(coverage, antialiased: antialiased,
                                                 coordinates: drawingCoordinates)
    }
}

extension GraphicsContext.SourceCoverage {
    func bounds(in context: GraphicsContext) -> CGRect? {
        GraphicsContext.coverageBounds(self, context: context)
    }
}
