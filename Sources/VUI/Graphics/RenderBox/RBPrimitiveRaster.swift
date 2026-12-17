//
//  File: RBPrimitiveRaster.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

enum RBPrimitiveRaster {
    // A filled rectangle needs no radii. Both the solid and custom
    // pipelines can use those words for the four boundary samples.
    static func cornerParameters(_ lowering: RBCoverage.Primitive.Lowering,
                                 vertices: [_Vertex], halfWidth: Float, viewport: CGRect) -> SIMD4<Float> {
        guard lowering.kind == 2, lowering.mode == 0, lowering.strokeRadius == 0,
              let centers = rectangleEdgeCenters(for: vertices, in: viewport,
                                                  halfWidth: halfWidth, edges: lowering.edges)
        else { return lowering.cornerRadii }
        return centers
    }

    // The strip lists its four corners clockwise from the top left.
    // The triangle list repeats the diagonal. Both use index 2 at bottom right.
    struct AxisAlignedQuad {
        let start: SIMD2<Int>
        let end: SIMD2<Int>
        let topLeft: Int
        let topRight: Int
        let bottomLeft: Int
    }

    static func axisAlignedQuad(_ vertices: [_Vertex], in viewport: CGRect) -> AxisAlignedQuad? {
        guard vertices.count == 4 || vertices.count == 6,
              vertices.allSatisfy({ abs($0.position.0) <= guardBand && abs($0.position.1) <= guardBand })
        else { return nil }
        let leading = vertices.count == 4 ? 0 : 1
        let trailing = vertices.count == 4 ? 1 : 5
        let bottom = vertices.count == 4 ? 3 : 0
        let ticks = RBRasterAxis.ticksPerPixel
        func point(_ index: Int) -> SIMD2<Int>? {
            let p = snappedFramebufferPosition(vertices[index].position, in: viewport)
            guard let x = Int(exactly: p.0 * Float(ticks)),
                  let y = Int(exactly: p.1 * Float(ticks)),
                  RBRasterAxis.positionRange.contains(x),
                  RBRasterAxis.positionRange.contains(y) else { return nil }
            return SIMD2(x, y)
        }
        guard let start = point(leading), let end = point(2),
              start.x < end.x, start.y < end.y,
              point(trailing) == SIMD2(end.x, start.y),
              point(bottom) == SIMD2(start.x, end.y) else { return nil }
        if vertices.count == 6 {
            guard point(3) == end, point(4) == start else { return nil }
        }
        return AxisAlignedQuad(start: start, end: end, topLeft: leading,
                               topRight: trailing, bottomLeft: bottom)
    }

    // The two triangle planes share the top-left vertex. Retain the
    // normalized coordinates of the centers nearest the four boundaries.
    // At a corner the maximum of two nearly equal distances can have
    // zero derivative. A one-bit interpolation change then flips coverage.
    static func rectangleEdgeCenters(for vertices: [_Vertex], in viewport: CGRect,
                                     halfWidth: Float, edges: SIMD2<Float>) -> SIMD4<Float>? {
        guard vertices.count == 4, halfWidth.isFinite, halfWidth > 0,
              edges.x > 0, edges.y > 0, edges.x <= halfWidth, edges.y <= 0.5,
              let quad = axisAlignedQuad(vertices, in: viewport) else { return nil }
        let ticks = RBRasterAxis.ticksPerPixel
        let start = quad.start
        let end = quad.end
        let size = end &- start
        let area = RBRasterAxis.normalizedArea(UInt64(size.x * size.y), rounding: .raster)
        func samples(_ axis: Int, half: Float) -> SIMD2<Float>? {
            let perpendicular = UInt64(size[1 - axis])
            guard let plane = RBRasterAxis.prepare(delta: 2 * half, perpendicular: perpendicular,
                                                   area: area) else { return nil }
            let inset = (1 - Double(edges[axis]) / Double(half)) * Double(size[axis]) * 0.5
            func coordinate(_ location: Double) -> Float? {
                guard location >= 0 else { return nil }
                let pixel = Int(location / Double(ticks))
                return plane.center(from: -half, at: start[axis], pixel: pixel)
            }
            guard let low = coordinate(Double(start[axis]) + inset),
                  let high = coordinate(Double(end[axis]) - inset),
                  low < 0, high > 0 else { return nil }
            return SIMD2(low, high)
        }
        guard let x = samples(0, half: halfWidth), let y = samples(1, half: 0.5) else { return nil }
        return SIMD4(x.x, y.x, x.y, y.y)
    }

    static func viewport(for lowering: RBCoverage.Primitive.Lowering,
                         in viewport: CGRect) -> CGRect? {
        guard lowering.innerInsets == .zero,
              lowering.kind == 3 || lowering.kind == 2 && lowering.strokeRadius > 0 else { return nil }
        return self.viewport(in: viewport)
    }

    static func viewport(in viewport: CGRect) -> CGRect {
        // A dyadic extent carries the fixed raster grid through clip space
        // without another division by the semantic viewport's extent.
        return CGRect(origin: viewport.origin,
                      size: CGSize(width: pow(2, ceil(log2(viewport.width))),
                                   height: pow(2, ceil(log2(viewport.height)))))
    }

    static func hardRectangleViewport(bounds: CGRect, in viewport: CGRect) -> CGRect? {
        // Clip-space intersection can round an oblique edge through a pixel
        // center. Keep both its endpoints on the raster grid until scissoring.
        return enclosingViewport(bounds: bounds, in: viewport)
    }

    static func enclosingViewport(bounds: CGRect, in viewport: CGRect) -> CGRect? {
        let region = viewport.union(bounds).integral
        guard !region.isInfinite, !region.isNull else { return nil }
        let raster = self.viewport(in: region)
        // Stay within the guaranteed graphics viewport limits or the extents
        // already established by the receiving pass.
        return isSupported(raster, relativeTo: viewport) ? raster : nil
    }

    static let guardBand: Float = 1.5

    static func guardViewport(for vertices: [_Vertex], in viewport: CGRect,
                              dyadic: Bool = false, onlyWithinGuardBand: Bool = false) -> CGRect? {
        let boundary: Float = onlyWithinGuardBand ? 1 : guardBand
        guard vertices.allSatisfy({ $0.position.0.isFinite && $0.position.1.isFinite }),
              vertices.contains(where: {
                  abs($0.position.0) > boundary || abs($0.position.1) > boundary
              }) else { return nil }
        if onlyWithinGuardBand && vertices.contains(where: {
            abs($0.position.0) > guardBand || abs($0.position.1) > guardBand
        }) { return nil }
        // The scissor continues to restrict writes to the original clip.
        // Use a wider raster viewport to keep cut vertices inside clip space.
        var raster = viewport.insetBy(dx: -viewport.width / 2, dy: -viewport.height / 2)
        if dyadic {
            let size = self.viewport(in: raster).size
            raster = CGRect(x: viewport.midX - size.width / 2,
                            y: viewport.midY - size.height / 2,
                            width: size.width, height: size.height)
        }
        return isSupported(raster, relativeTo: viewport) ? raster : nil
    }

    static func guardClippedPolygons(_ input: [_Vertex], triangles: [[Int]],
                                     viewport: CGRect, rasterViewport: CGRect,
                                     inverseRectangle: Bool = false) -> [[_Vertex]] {
        guardClippedPolygons(input, triangles: triangles, viewport: viewport,
                            rasterViewport: rasterViewport,
                            order: inverseRectangle ? .clipFan : .polygon) ?? []
    }

    static func guardClippedImageTile(_ input: [_Vertex], viewport: CGRect,
                                     rasterViewport: CGRect) -> [[_Vertex]] {
        guardClippedPolygons(input, triangles: [[0, 1, 2], [2, 1, 3]], viewport: viewport,
                            rasterViewport: rasterViewport, order: .imageTile) ?? []
    }

    struct GuardClippedQuad {
        let polygons: [[_Vertex]]
        let viewport: CGRect

        static func fan(_ polygon: [_Vertex]) -> [[_Vertex]] {
            (1..<(polygon.count - 1)).map { [polygon[0], polygon[$0], polygon[$0 + 1]] }
        }

        var triangles: [[_Vertex]] { polygons.flatMap(Self.fan) }
        var vertices: [_Vertex] { RBPrimitiveRaster.triangleStrip(for: triangles) }

        func coveragePlane(_ triangle: [_Vertex], relativeTo sampleOrigin: SIMD2<Float>)
            -> (origin: SIMD2<Float>, gradients: SIMD4<Float>)? {
            let center = SIMD2(Double(viewport.midX), Double(viewport.midY))
            let scale = SIMD2(Double(viewport.width) * 0.5, Double(viewport.height) * -0.5)
            let reference = SIMD2<Double>(sampleOrigin)
            let points = triangle.map { center + SIMD2(Double($0.position.0), Double($0.position.1)) * scale }
            let coordinates = triangle.map { SIMD2(Double($0.texcoord.0), Double($0.texcoord.1)) }
            let ab = points[1] - points[0]
            let ac = points[2] - points[0]
            let area = ab.x * ac.y - ab.y * ac.x
            guard area != 0 else { return nil }
            // Compute the affine plane from the clipped, snapped triangle.
            // Rounding its Float coefficients after rebasing preserves the
            // distance on either side of a hard Half threshold.
            let uvAB = coordinates[1] - coordinates[0]
            let uvAC = coordinates[2] - coordinates[0]
            let dx = (uvAB * ac.y - uvAC * ab.y) / area
            let dy = (uvAC * ab.x - uvAB * ac.x) / area
            let offset = reference - points[0]
            let origin = SIMD2<Float>(coordinates[0] + dx * offset.x + dy * offset.y)
            let gradients = SIMD4(Float(dx.x), Float(dx.y), Float(dy.x), Float(dy.y))
            return (origin, gradients)
        }
    }

    static func guardClippedQuad(_ input: [_Vertex], in viewport: CGRect) -> GuardClippedQuad? {
        guard let raster = guardViewport(for: input, in: viewport, dyadic: true),
              let polygons = guardClippedPolygons(input, triangles: [[1, 0, 2], [2, 0, 3]],
                  viewport: viewport, rasterViewport: raster, order: .guardCorner) else {
            return nil
        }
        return GuardClippedQuad(polygons: polygons, viewport: raster)
    }

    static func guardClippedEllipse(_ input: [_Vertex],
                                    for lowering: RBCoverage.Primitive.Lowering,
                                    in viewport: CGRect) -> (vertices: [_Vertex], viewport: CGRect)? {
        guard lowering.kind == 5, lowering.mode == 1, lowering.strokeRadius == 0,
              input.count == 4, lowering.extraIndices.isEmpty,
              let raster = guardViewport(for: input, in: viewport, dyadic: true) else {
            return nil
        }
        // Cut the two original faces before snapping. The mask edge uses
        // derivatives of the interpolated distance. Changing the diagonal
        // after snapping can move a sample across the hard threshold.
        let faces = guardClippedPolygons(input, triangles: [[1, 0, 2], [2, 0, 3]],
                                        viewport: viewport, rasterViewport: raster,
                                        order: .clipFan)
        guard let faces else { return nil }
        return (triangleStrip(for: faces), raster)
    }

    private enum GuardPolygonOrder {
        case polygon
        case guardCorner
        case clipFan
        case imageTile
    }

    private static func guardClippedPolygons(_ input: [_Vertex], triangles: [[Int]],
                                             viewport: CGRect, rasterViewport: CGRect,
                                             order: GuardPolygonOrder) -> [[_Vertex]]? {
        typealias Interpolants = (position: SIMD2<Double>, uv: SIMD2<Double>, color: SIMD4<Double>,
                                  onSharedDiagonal: Bool, atRightIntersection: Bool)
        let imageTile = order == .imageTile
        let authored: [Interpolants] = input.enumerated().map { index, vertex in
            (.init(Double(vertex.position.0), Double(vertex.position.1)),
             .init(Double(vertex.texcoord.0), Double(vertex.texcoord.1)),
             .init(Double(vertex.color.0), Double(vertex.color.1), Double(vertex.color.2), Double(vertex.color.3)),
             imageTile && (index == 1 || index == 2), false)
        }
        let limit = Double(guardBand)
        let planes: [(Int, Double)] = imageTile
            ? [(1, 1), (1, -1), (0, 1), (0, -1)]
            : [(0, -1), (0, 1), (1, -1), (1, 1)]
        var result: [[_Vertex]] = []
        for triangle in triangles {
            let original = triangle.map { authored[$0] }
            var polygon = original
            for (axis, sign) in planes {
                guard var previous = polygon.last else { break }
                var clipped: [Interpolants] = []
                for next in polygon {
                    let a = limit - previous.position[axis] * sign
                    let b = limit - next.position[axis] * sign
                    if (a < 0) != (b < 0) {
                        let t = a / (a - b)
                        var position = previous.position + t * (next.position - previous.position)
                        position[axis] = sign * limit
                        if imageTile {
                            // Carry the rounded position into the following guard cut.
                            position = .init(Double(Float(position.x)), Double(Float(position.y)))
                        }
                        let uv = previous.uv + t * (next.uv - previous.uv)
                        let color = previous.color + t * (next.color - previous.color)
                        let onSharedDiagonal = previous.onSharedDiagonal && next.onSharedDiagonal
                        let atRightIntersection = onSharedDiagonal && axis == 0 && sign == 1
                        clipped.append((position, uv, color, onSharedDiagonal, atRightIntersection))
                    }
                    if b >= 0 { clipped.append(next) }
                    previous = next
                }
                polygon = clipped
            }
            guard polygon.count >= 3 else { continue }
            if order == .clipFan, polygon.count > 3 {
                // The outer two triangles share the diagonal from vertex 0
                // to vertex 2. Both must use the same corner ordering before
                // snapping, or the interpolated hard edge can change sides.
                let center = authored[0].position + authored[2].position
                let preferTop = center.y <= 0
                let preferLeft = center.x <= 0
                let corners = polygon.indices.filter { i in
                    abs(polygon[i].position.x) == limit && abs(polygon[i].position.y) == limit
                }
                if let anchor = corners.min(by: { a, b in
                    let p = polygon[a].position
                    let q = polygon[b].position
                    if p.y != q.y { return preferTop ? p.y > q.y : p.y < q.y }
                    return preferLeft ? p.x < q.x : p.x > q.x
                }) {
                    polygon = Array(polygon[anchor...]) + polygon[..<anchor]
                }
            }
            if order == .guardCorner, polygon.count > 3 {
                // Select the fan from the original triangle. Swapping the
                // diagonal changes the planes after snapping clipped vertices.
                let nearest = original.map(\.position).min { lhs, rhs in
                    let left = abs(lhs.y)
                    let right = abs(rhs.y)
                    return left == right ? lhs.y > rhs.y : left < right
                }!
                let y = nearest.y >= 0 ? limit : -limit
                let corners = polygon.indices.filter { i in
                    polygon[i].position.y == y && abs(polygon[i].position.x) == limit
                }
                guard let anchor = corners.min(by: {
                    abs(polygon[$0].position.x - nearest.x) <
                    abs(polygon[$1].position.x - nearest.x)
                }) else { return nil }
                polygon = Array(polygon[anchor...]) + polygon[..<anchor]
            }
            let vertices = polygon.map { point in
                let position = RBPrimitiveRaster.position((Float(point.position.x), Float(point.position.y)),
                    viewport: viewport, rasterViewport: rasterViewport)
                return _Vertex(position: position,
                    texcoord: (Float(point.uv.x), Float(point.uv.y)),
                    color: (Float(point.color.x), Float(point.color.y), Float(point.color.z), Float(point.color.w)))
            }
            var fanAnchor: Int? = order == .clipFan ? 0 : nil
            if imageTile, polygon.count == 5 {
                if triangle == triangles.first,
                   polygon.contains(where: { $0.onSharedDiagonal && $0.position.y == limit }),
                   polygon.contains(where: { $0.onSharedDiagonal && $0.position.y == -limit }),
                   let corner = polygon.first(where: {
                       abs($0.position.x) == limit && abs($0.position.y) == limit
                   }) {
                    // The shared edge crosses both horizontal guards. Pivot
                    // around the other endpoint on the corner's vertical guard.
                    fanAnchor = polygon.firstIndex {
                        $0.position.x == corner.position.x &&
                            abs($0.position.y) < limit && !$0.onSharedDiagonal
                    }
                } else if triangle == triangles.last {
                    // Pivot around the right guard cut of the shared edge.
                    fanAnchor = polygon.firstIndex { $0.atRightIntersection }
                }
            }
            if let fanAnchor {
                let fan = Array(vertices[fanAnchor...]) + vertices[..<fanAnchor]
                result.append(contentsOf: (1..<(fan.count - 1)).map { [fan[0], fan[$0], fan[$0 + 1]] })
            } else {
                result.append(vertices)
            }
        }
        return result
    }

    struct ImagePaintPlane {
        let firstVertex: Int
        let xSlope: SIMD2<Float>
        let ySlope: SIMD2<Float>
        let offset: SIMD2<Float>
    }

    static func imagePaintPlanes(for vertices: [_Vertex], in viewport: CGRect,
                                 origin: CGPoint) -> [ImagePaintPlane]? {
        let center = SIMD2(Double(viewport.midX), Double(viewport.midY))
        let scale = SIMD2(Double(viewport.width) / 2, -Double(viewport.height) / 2)
        let origin = SIMD2(Double(origin.x), Double(origin.y))
        let positions = vertices.map {
            center + SIMD2(Double($0.position.0), Double($0.position.1)) * scale - origin
        }
        let paint = vertices.map { SIMD2(Double($0.color.0), Double($0.color.1)) }
        return imagePaintPlanes(positions: positions, paint: paint)
    }

    // The shared index strip uses TR, TL, BR, BL. On an oblique primitive
    // the submitted UVs were computed before the positions reached the
    // framebuffer grid. Each triangle can cross a different repeat boundary.
    static func obliqueImagePaintPlanes(for vertices: [_PrimitiveGradientVertex],
                                        in viewport: CGRect, origin: SIMD2<Float>)
        -> (first: ImagePaintPlane, second: ImagePaintPlane)? {
        guard vertices.count == 4 else { return nil }
        let edge = vertices[1].position - vertices[0].position
        guard edge.x != 0, edge.y != 0 else { return nil }
        let strip = [vertices[1], vertices[0], vertices[2], vertices[3]]
        let positions = strip.map { vertex in
            let point = snappedFramebufferPosition((vertex.position.x, vertex.position.y), in: viewport)
            return SIMD2(Double(point.0), Double(point.1)) - SIMD2<Double>(origin)
        }
        let paint = strip.map { SIMD2<Double>($0.coordinate) }
        guard let planes = imagePaintPlanes(positions: positions, paint: paint),
              planes.count == 2 else { return nil }
        return (planes[0], planes[1])
    }

    private static func imagePaintPlanes(positions: [SIMD2<Double>],
                                         paint: [SIMD2<Double>]) -> [ImagePaintPlane]? {
        var planes: [ImagePaintPlane] = []
        for first in 0 ..< (positions.count - 2) {
            let a = positions[first + 1] - positions[first]
            let b = positions[first + 2] - positions[first]
            let area = a.x * b.y - a.y * b.x
            if area == 0 { continue }
            let c = paint[first + 1] - paint[first]
            let d = paint[first + 2] - paint[first]
            let slopeX = (c * b.y - d * a.y) / area
            let slopeY = (d * a.x - c * b.x) / area
            let offset = paint[first] - (slopeX * positions[first].x + slopeY * positions[first].y)
            let xSlope = SIMD2(Float(slopeX.x), Float(slopeX.y))
            let ySlope = SIMD2(Float(slopeY.x), Float(slopeY.y))
            let translation = SIMD2(Float(offset.x), Float(offset.y))
            guard xSlope.x.isFinite, xSlope.y.isFinite,
                  ySlope.x.isFinite, ySlope.y.isFinite,
                  translation.x.isFinite, translation.y.isFinite else { return nil }
            planes.append(ImagePaintPlane(firstVertex: first, xSlope: xSlope,
                                          ySlope: ySlope, offset: translation))
        }
        return planes
    }

    static func triangleStrip(for polygons: [[_Vertex]]) -> [_Vertex] {
        var vertices: [_Vertex] = []
        for polygon in polygons {
            let first = polygon[0]
            if let last = vertices.last {
                // Keep the first real triangle of each polygon even in the strip.
                vertices.append(contentsOf: [last, first])
                if !vertices.count.isMultiple(of: 2) { vertices.append(first) }
            }
            vertices.append(first)
            var front = 1
            var back = polygon.count - 1
            while front <= back {
                vertices.append(polygon[front])
                front += 1
                if front <= back {
                    vertices.append(polygon[back])
                    back -= 1
                }
            }
        }
        return vertices
    }

    private static func isSupported(_ raster: CGRect, relativeTo viewport: CGRect) -> Bool {
        let coordinates = CGRect(x: -8192, y: -8192, width: 16383, height: 16383).union(viewport)
        return raster.width <= max(4096, viewport.width) &&
            raster.height <= max(4096, viewport.height) && coordinates.contains(raster)
    }

    static func viewport(containing geometry: CGRect, in viewport: CGRect) -> CGRect {
        let raster = self.viewport(in: viewport)
        let origin = CGPoint(x: min(raster.minX, floor(geometry.minX)),
                             y: min(raster.minY, floor(geometry.minY)))
        let shifted = CGRect(origin: origin, size: raster.size)
        // This viewport is used only while accumulating the Path geometry.
        // Its paint restores the semantic viewport before resolving coverage.
        // Keep the geometry inside the existing raster extent so clipping
        // cannot introduce new rounded edge endpoints.
        guard shifted.intersects(viewport),
              shifted.maxX >= geometry.maxX,
              shifted.maxY >= geometry.maxY else { return raster }
        return shifted
    }

    static func setViewport(_ viewport: CGRect, on encoder: RenderCommandEncoder) {
        encoder.setViewport(Viewport(x: viewport.minX, y: viewport.minY,
                                     width: viewport.width, height: viewport.height,
                                     nearZ: 0, farZ: 1))
    }

    // Five scalar push-constant words. A zero scale keeps the interpolated
    // position for draws that do not have an axis-aligned hard capsule.
    struct AxisCoverage {
        var centerX: Float = 0
        var centerY: Float = 0
        var scaleU: Float = 0
        var scaleV: Float = 0
        var swapped: UInt32 = 0
    }

    static func axisCoverage(in viewport: CGRect, unitWidth: Float,
                             position: (Int) -> Float2) -> AxisCoverage? {
        // Both paints use centered local coordinates with a unit height.
        // Keep the submitted quad for rasterization and reconstruct only
        // the distance inputs, including reflections and quarter turns.
        func point(_ index: Int) -> SIMD2<Double> {
            let p = snappedFramebufferPosition(position(index), in: viewport)
            return SIMD2(Double(p.0), Double(p.1))
        }
        let start = point(0), end = point(2)
        let u = point(1) - start, v = point(3) - start
        guard end == start + u + v else { return nil }
        let swapped = u.x == 0 && v.y == 0
        guard swapped || u.y == 0 && v.x == 0 else { return nil }
        let spanU = swapped ? u.y : u.x
        let spanV = swapped ? v.x : v.y
        guard spanU != 0, spanV != 0 else { return nil }
        let center = (start + end) * 0.5
        let scaleU = Float(Double(unitWidth) / spanU)
        let scaleV = Float(1 / spanV)
        guard scaleU.isFinite, scaleV.isFinite, scaleU != 0, scaleV != 0 else { return nil }
        return AxisCoverage(centerX: Float(center.x), centerY: Float(center.y),
                            scaleU: scaleU, scaleV: scaleV, swapped: swapped ? 1 : 0)
    }

    static func snappedFramebufferPosition(_ position: Float2, in viewport: CGRect) -> Float2 {
        let scaleX = Float(viewport.width) * 0.5
        let scaleY = Float(viewport.height) * -0.5
        let originX = Float(viewport.minX) + scaleX
        let originY = Float(viewport.minY) - scaleY
        // Quantize framebuffer positions, retaining the original paint and
        // coverage varyings. Ties round away from zero on both axes.
        let x = originX.addingProduct(position.0, scaleX)
        let y = originY.addingProduct(position.1, scaleY)
        let snappedX = abs(x) >= 32768 ? x : (x * 256).rounded(.toNearestOrAwayFromZero) / 256
        let snappedY = abs(y) >= 32768 ? y : (y * 256).rounded(.toNearestOrAwayFromZero) / 256
        return (snappedX, snappedY)
    }

    static func position(_ position: Float2, viewport: CGRect,
                         rasterViewport: CGRect? = nil) -> Float2 {
        let (snappedX, snappedY) = snappedFramebufferPosition(position, in: viewport)
        let rasterViewport = rasterViewport ?? viewport
        let rasterX = Float(rasterViewport.width) * 0.5
        let rasterY = Float(rasterViewport.height) * -0.5
        return ((snappedX - (Float(rasterViewport.minX) + rasterX)) / rasterX,
                (snappedY - (Float(rasterViewport.minY) - rasterY)) / rasterY)
    }
}
