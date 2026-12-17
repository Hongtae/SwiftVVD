//
//  File: RBPrimitiveRaster+ImageTile.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation

extension RBPrimitiveRaster {
    // A direct strip uses the raster reciprocal for its submitted area.
    // Each triangle can have a different origin on the same tile.
    struct ImageTilePlane: Equatable {
        var origin: SIMD2<Int32>
        var step: SIMD2<Int32>
        var exponent: SIMD2<Int32>
        var transposed: Bool
    }

    // A shape inheriting a resized image has one affine map for the entire
    // indexed strip. Use it only if both triangles and both reciprocal bounds
    // give the same coefficients, with exact binary32 centers.
    static func exactImageTilePlane(for vertices: [_PrimitiveGradientVertex], in viewport: CGRect)
        -> (origin: SIMD2<Float>, x: SIMD2<Float>, y: SIMD2<Float>, offset: SIMD2<Float>)? {
        guard vertices.count == 4 else { return nil }
        let strip = [1, 0, 2, 3].map { index in
            let v = vertices[index]
            return _Vertex(position: (v.position.x, v.position.y), texcoord: (0, 0),
                           color: (v.coordinate.x, v.coordinate.y, 0, 0))
        }
        guard let planes = imageTilePlanes(for: strip, in: viewport, rounding: .lower),
              let plane = planes.first, plane == planes.last,
              planes == imageTilePlanes(for: strip, in: viewport, rounding: .upper) else { return nil }
        let width = RBRasterAxis.tileWidth
        for axis in 0...1 {
            let base = plane.origin[axis]
            let last = base + Int32(width * 2 - 1) * plane.step[axis]
            guard max(abs(base), abs(last)) <= 1 << 24 else { return nil }
        }
        let a = snappedFramebufferPosition(strip[1].position, in: viewport)
        let b = snappedFramebufferPosition(strip[2].position, in: viewport)
        let origin = SIMD2(floor(min(a.0, b.0) / Float(width)), floor(min(a.1, b.1) / Float(width))) * Float(width)
        let unit = SIMD2(Float(sign: .plus, exponent: Int(plane.exponent.x), significand: 1),
                         Float(sign: .plus, exponent: Int(plane.exponent.y), significand: 1))
        let offset = SIMD2<Float>(plane.origin) * unit
        let rate = SIMD2<Float>(plane.step) * unit * 2
        let u = SIMD2(rate.x, 0)
        let v = SIMD2(0, rate.y)
        return plane.transposed ? (origin, v, u, offset) : (origin, u, v, offset)
    }

    private struct TileAxis {
        let origin: Int32
        let step: Int32
        let exponent: Int32

        init?(_ axis: RBRasterAxis, distance: Int, anchor: Float) {
            let start = axis.origin(at: distance, from: anchor)
            guard start.isFinite else { return nil }

            // Keep the exact origin and half-pixel step through the last
            // center of the tile, including the intermediate signed product.
            func unit(_ value: Float) -> Int {
                if value == 0 { return 0 }
                let bits = UInt32(abs(value).significand * 0x800000)
                return value.exponent - 23 + bits.trailingZeroBitCount
            }
            let power = min(0, unit(start), unit(axis.slope) - 1)
            guard power >= -126 else { return nil }
            let scale = Double(sign: .plus, exponent: -power, significand: 1)
            guard let base = Int32(exactly: Double(start) * scale),
                  let rate = Int32(exactly: Double(axis.slope) * 0.5 * scale) else { return nil }
            let last = Int64(2 * RBRasterAxis.tileWidth - 1) * Int64(rate)
            guard abs(last) <= Int32.max, abs(Int64(base) + last) <= Int32.max,
                  base != .min else { return nil }
            origin = base
            step = rate
            exponent = Int32(power)
        }
    }

    static func imageTilePlanes(for vertices: [_Vertex], in viewport: CGRect,
                                rounding: RBRasterAxis.Rounding = .raster) -> [ImageTilePlane]? {
        tilePlanes(for: vertices, in: viewport, rounding: rounding, textureCoordinates: false)
    }

    // Both indexed triangles share one set of paint constants. Keep the
    // interpolated UVs if the strip needs two different rounded origins.
    static func sharedImageTilePlane(for vertices: [_Vertex], in viewport: CGRect,
                                     scissor: CGRect? = nil) -> ImageTilePlane? {
        guard vertices.count == 4 else { return nil }
        let strip = [vertices[1], vertices[0], vertices[2], vertices[3]]
        guard let planes = tilePlanes(for: strip, in: viewport, rounding: .raster,
                                      textureCoordinates: false, scissor: scissor),
              let first = planes.first, first == planes.last else { return nil }
        return first
    }

    // Clip-space intersections introduce new endpoints before interpolation.
    // Keep the original mesh and let the semantic scissor cut the image.
    static func tiledImageViewport(for vertices: [_Vertex], in viewport: CGRect) -> CGRect? {
        guard vertices.contains(where: { abs($0.position.0) > 1 || abs($0.position.1) > 1 })
        else { return nil }
        var bounds = viewport
        for vertex in vertices {
            let (x, y) = snappedFramebufferPosition(vertex.position, in: viewport)
            guard x.isFinite, y.isFinite else { return nil }
            bounds = bounds.union(CGRect(x: CGFloat(x), y: CGFloat(y), width: 0, height: 0))
        }
        return hardRectangleViewport(bounds: bounds, in: viewport)
    }

    static func coverageTilePlane(for vertices: [_Vertex], in viewport: CGRect) -> ImageTilePlane? {
        // Clipping changes the interpolation endpoints. Use only complete strips.
        guard vertices.count == 4,
              vertices.allSatisfy({ abs($0.position.0) <= 1 && abs($0.position.1) <= 1 }),
              let planes = tilePlanes(for: vertices, in: viewport, rounding: .raster, textureCoordinates: true),
              let first = planes.first, first == planes.last else { return nil }
        return first
    }

    static func strokeTilePlane(for vertices: [_Vertex], in viewport: CGRect) -> ImageTilePlane? {
        guard vertices.count == 4 else { return nil }
        let strip = [vertices[1], vertices[0], vertices[2], vertices[3]]
        guard let planes = tilePlanes(for: strip, in: viewport, rounding: .raster, textureCoordinates: true),
              let plane = planes.first, plane == planes.last, !plane.transposed else { return nil }
        return plane
    }

    private static func tilePlanes(for vertices: [_Vertex], in viewport: CGRect,
                                   rounding: RBRasterAxis.Rounding, textureCoordinates: Bool,
                                   scissor: CGRect? = nil) -> [ImageTilePlane]? {
        guard vertices.count == 4 else { return nil }
        let ticks = RBRasterAxis.ticksPerPixel
        let tile = RBRasterAxis.tileWidth * ticks
        var points: [SIMD2<Int>] = []
        var uv: [SIMD2<Float>] = []
        for vertex in vertices {
            let p = snappedFramebufferPosition(vertex.position, in: viewport)
            let coordinate = textureCoordinates ? vertex.texcoord : (vertex.color.0, vertex.color.1)
            let minimum = textureCoordinates || scissor != nil ? -32768 * ticks : 0
            guard let x = Int(exactly: p.0 * Float(ticks)), let y = Int(exactly: p.1 * Float(ticks)),
                  x >= minimum, y >= minimum, x < 32768 * ticks, y < 32768 * ticks,
                  coordinate.0.isFinite, coordinate.1.isFinite else { return nil }
            points.append(SIMD2(x, y))
            uv.append(SIMD2(coordinate.0, coordinate.1))
        }

        // Vertices 1 and 2 form the shared diagonal of the original strip.
        let a = points[1], b = points[2]
        let c = SIMD2(a.x, b.y), d = SIMD2(b.x, a.y)
        guard a.x != b.x, a.y != b.y,
              (points[0] == c && points[3] == d) || (points[0] == d && points[3] == c)
        else { return nil }
        let start = SIMD2(min(a.x, b.x), min(a.y, b.y))
        let end = SIMD2(max(a.x, b.x), max(a.y, b.y))
        // Clip the visible domain to the draw scissor, keeping the original
        // endpoints for the slope. A strip can span many tiles even when
        // all of its visible samples share one rounded origin.
        var visible = SIMD2(max(start.x, 0), max(start.y, 0))
        var limit = end
        if let scissor {
            guard let x0 = Int(exactly: scissor.minX), let y0 = Int(exactly: scissor.minY),
                  let x1 = Int(exactly: scissor.maxX), let y1 = Int(exactly: scissor.maxY),
                  x0 >= 0, y0 >= 0, x1 <= 32768, y1 <= 32768 else { return nil }
            visible = SIMD2(max(visible.x, x0 * ticks), max(visible.y, y0 * ticks))
            limit = SIMD2(min(end.x, x1 * ticks), min(end.y, y1 * ticks))
            guard limit.x > visible.x, limit.y > visible.y else { return nil }
        }
        let corner = visible / tile &* tile
        guard limit.x - corner.x <= tile, limit.y - corner.y <= tile else { return nil }
        let extent = end &- start
        let area = RBRasterAxis.normalizedArea(UInt64(extent.x * extent.y), rounding: rounding)
        let horizontalNeighbor = points[0].y == a.y ? 1 : 2
        let transposed = uv[0].x == uv[horizontalNeighbor].x

        // Each triangle starts from its topmost, then leftmost vertex.
        func earlier(_ i: Int, _ j: Int) -> Int {
            (points[i].y, points[i].x) < (points[j].y, points[j].x) ? i : j
        }
        let diagonal = earlier(1, 2)
        let anchors = [earlier(0, diagonal), earlier(3, diagonal)]

        func axes(_ component: Int) -> [TileAxis]? {
            let axis = transposed ? 1 - component : component
            for i in [0, 3] {
                let source = points[i][axis] == a[axis] ? 1 : 2
                guard uv[i][component] == uv[source][component] else { return nil }
            }
            let delta = a[axis] < b[axis] ? uv[2][component] - uv[1][component]
                                          : uv[1][component] - uv[2][component]
            let edge = UInt64(extent[1 - axis])
            guard let rate = RBRasterAxis.prepare(delta: delta, perpendicular: edge, area: area) else { return nil }
            var values: [TileAxis] = []
            for index in anchors {
                guard let value = TileAxis(rate, distance: corner[axis] - points[index][axis],
                                           anchor: uv[index][component]) else { return nil }
                values.append(value)
            }
            return values
        }
        guard let u = axes(0), let v = axes(1) else { return nil }
        return zip(u, v).map { x, y in
            ImageTilePlane(origin: SIMD2(x.origin, y.origin), step: SIMD2(x.step, y.step),
                           exponent: SIMD2(x.exponent, y.exponent), transposed: transposed)
        }
    }
}
