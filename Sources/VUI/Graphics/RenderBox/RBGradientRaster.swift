//
//  File: RBGradientRaster.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation

enum RBGradientRaster {
    private static let ticksPerPixel = RBRasterAxis.ticksPerPixel

    // A separable rectangle has one coordinate per column and row. Prepare
    // the center values on the CPU so the fragment reads the same plane
    // regardless of the backend's varying interpolation.
    static func coordinates(for vertices: [_PrimitiveGradientVertex], in viewport: CGRect,
                            permitsViewportClipping: Bool = false) -> [UInt32]? {
        guard vertices.count == 4,
              vertices.allSatisfy({
                  $0.position.x.isFinite && $0.position.y.isFinite &&
                  $0.coordinate.x.isFinite && $0.coordinate.y.isFinite &&
                  (permitsViewportClipping || abs($0.position.x) <= 1 && abs($0.position.y) <= 1)
              }) else { return nil }
        let points = vertices.map {
            RBPrimitiveRaster.snappedFramebufferPosition(($0.position.x, $0.position.y), in: viewport)
        }
        let first = vertices[0].coordinate, last = vertices[2].coordinate
        guard points[0].0 == points[3].0, points[1].0 == points[2].0,
              points[0].1 == points[1].1, points[2].1 == points[3].1,
              vertices[3].coordinate.x == first.x, vertices[1].coordinate.x == last.x,
              vertices[1].coordinate.y == first.y, vertices[3].coordinate.y == last.y,
              let left = Int(exactly: Double(points[0].0) * Double(ticksPerPixel)),
              let top = Int(exactly: Double(points[0].1) * Double(ticksPerPixel)),
              let right = Int(exactly: Double(points[2].0) * Double(ticksPerPixel)),
              let bottom = Int(exactly: Double(points[2].1) * Double(ticksPerPixel)),
              left >= 0, top >= 0, right > left, bottom > top,
              right < 32768 * ticksPerPixel, bottom < 32768 * ticksPerPixel else { return nil }

        let width = UInt64(right - left), height = UInt64(bottom - top)
        let area = RBRasterAxis.normalizedArea(width * height)
        guard let x = axis(from: left, to: right, first: first.x, last: last.x,
                           perpendicular: height, area: area),
              let y = axis(from: top, to: bottom, first: first.y, last: last.y,
                           perpendicular: width, area: area) else { return nil }
        let header = [UInt32(left / ticksPerPixel), UInt32(top / ticksPerPixel),
                      UInt32(x.count), UInt32(y.count)]
        return header + x + y
    }

    static func conicCoordinates(primitive: RBShader.PrimitiveGlobals,
                                 gradient: RBShader.GradientGlobals,
                                 in viewport: CGRect) -> [UInt32]? {
        let position = primitive.viewMatrix
        let paint = gradient.geometry
        let vertices = [(Float(0), Float(0)), (1, 0), (1, 1), (0, 1)].map { u, v in
            let p = SIMD2(position[4].addingProduct(v, position[2]).addingProduct(u, position[0]),
                          position[5].addingProduct(v, position[3]).addingProduct(u, position[1]))
            let coordinate = SIMD2(paint[4].addingProduct(p.y, paint[2]).addingProduct(p.x, paint[0]),
                                   paint[5].addingProduct(p.y, paint[3]).addingProduct(p.x, paint[1]))
            return _PrimitiveGradientVertex(position: p, coordinate: coordinate, primitivePosition: .zero)
        }
        return coordinates(for: vertices, in: viewport, permitsViewportClipping: true)
    }

    private static func axis(from start: Int, to end: Int, first: Float, last: Float,
                             perpendicular: UInt64, area: RBRasterAxis.AreaReciprocal) -> [UInt32]? {
        let lower = start / ticksPerPixel
        let upper = (end + ticksPerPixel - 1) / ticksPerPixel
        let delta = last - first
        guard delta.isFinite else { return nil }
        if delta == 0 { return Array(repeating: first.bitPattern, count: upper - lower) }

        guard let axis = RBRasterAxis.prepare(delta: delta, perpendicular: perpendicular, area: area)
        else { return nil }
        return axis.centerWords(from: first, at: start, pixels: lower..<upper)
    }
}
