//
//  File: RBDisplayListGeometryStyle.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation

// Supplies the retained geometry value to the current filter execution bridge.
// Recording and copies keep the geometry payload independently of its basis.
protocol RBRecordedGeometry {
    var executionFilter: GraphicsContext.Filter { get }
    func bounds(_ bounds: RBRect) -> RBRect
    func roi(_ bounds: inout RBRect)
    func draw(_ item: RBDisplayList.Item, in layer: RBDisplayList.Layer,
              using builder: RBDisplayList.Builder, basis: CGAffineTransform,
              clip: RBDisplayList.ClipNode?, clipBounds: CGRect) -> Bool
}

enum RBGeometryStyle {
    struct Projection: RBRecordedGeometry {
        let matrix: RBProjectionMatrix

        var executionFilter: GraphicsContext.Filter {
            .projectionTransform(matrix.projectionTransform)
        }

        func bounds(_ bounds: RBRect) -> RBRect {
            if abs(bounds.size.x) >= .greatestFiniteMagnitude ||
               abs(bounds.size.y) >= .greatestFiniteMagnitude { return bounds }
            return bounds.applying(matrix)
        }

        func roi(_ bounds: inout RBRect) {
            if !bounds.unapply(matrix) { bounds = .infinite }
        }

        func draw(_ item: RBDisplayList.Item, in layer: RBDisplayList.Layer,
                  using builder: RBDisplayList.Builder, basis: CGAffineTransform,
                  clip: RBDisplayList.ClipNode?, clipBounds: CGRect) -> Bool {
            builder.projectionStyleDraw(item, in: layer, matrix: matrix,
                                        basis: RBAffineTransform(basis),
                                        clip: clip, clipBounds: clipBounds)
        }
    }
}

extension RBDisplayList {
    class GeometryMatrixStyle<Geometry: RBRecordedGeometry>: Style {
        var geometry: Geometry { value(as: Geometry.self).pointee }

        init(builder: Builder, geometry: Geometry, transform: CGAffineTransform, hasClip: Bool,
             filterOptions: GraphicsContext.FilterOptions) {
            super.init(builder: builder, value: geometry, transform: transform,
                       hasClip: hasClip, filterOptions: filterOptions)
        }

        override var executionFilter: GraphicsContext.Filter { geometry.executionFilter }
        override var supportsColorOperations: Bool { false }
        override var supportsFiniteSourceSelection: Bool {
            guard let projection = geometry as? RBGeometryStyle.Projection else { return false }
            return Self.isFiniteInvertible(transform) && projection.matrix.projectionTransform.isInvertible
        }
        override func mapROI(_ bounds: inout RBRect, basis: inout RBAffineTransform) {
            guard abs(bounds.size.x) < .greatestFiniteMagnitude,
                  abs(bounds.size.y) < .greatestFiniteMagnitude else { return }
            bounds.move(&basis, to: RBAffineTransform(transform))
            geometry.roi(&bounds)
        }
        override func bounds(_ operations: RBListNode<Style>?, item: Item, flags: BoundsFlags) -> RBRect {
            var bounds = nextBounds(operations, item: item, flags: flags)
            if abs(bounds.size.x) < .greatestFiniteMagnitude,
               abs(bounds.size.y) < .greatestFiniteMagnitude {
                var inverse = RBAffineTransform(transform)
                inverse.invert()
                bounds = geometry.bounds(bounds.applying(inverse.cgAffineTransform)).applying(transform)
            }
            return clippedBounds(bounds)
        }

        override func draw(_ item: Item, in layer: Layer, using builder: Builder) {
            let source = item.style
            item.style = next
            if geometry.draw(item, in: layer, using: builder, basis: transform,
                             clip: clip, clipBounds: clipBoundingRect) { return }
            // Preserve the execution Style until its retained Effect can be
            // prepared; an unconsumed geometry operation must still render.
            item.style = source
            super.draw(item, in: layer, using: builder)
        }

        override func copy(using builder: Builder) -> Style {
            GeometryMatrixStyle(builder: builder, geometry: geometry, transform: .identity, hasClip: false,
                                filterOptions: filterOptions)
        }
    }

    final class ProjectionStyle: GeometryMatrixStyle<RBGeometryStyle.Projection> {}
}
