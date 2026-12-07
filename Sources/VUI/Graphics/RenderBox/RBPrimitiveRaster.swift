//
//  File: RBPrimitiveRaster.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

enum RBPrimitiveRaster {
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
        let region = viewport.union(bounds).integral
        guard !region.isInfinite, !region.isNull else { return nil }
        let raster = self.viewport(in: region)
        // Stay within the guaranteed graphics viewport limits or the extents
        // already established by the receiving pass.
        return isSupported(raster, relativeTo: viewport) ? raster : nil
    }

    private static let guardBand: Float = 1.5

    static func guardViewport(for vertices: [_Vertex], in viewport: CGRect,
                              dyadic: Bool = false) -> CGRect? {
        guard vertices.allSatisfy({ $0.position.0.isFinite && $0.position.1.isFinite }),
              vertices.contains(where: {
                  abs($0.position.0) > guardBand || abs($0.position.1) > guardBand
              }) else { return nil }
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
                                     viewport: CGRect, rasterViewport: CGRect) -> [[_Vertex]] {
        guardClippedPolygons(input, triangles: triangles, viewport: viewport,
                            rasterViewport: rasterViewport, startsAtGuardCorner: false) ?? []
    }

    struct GuardClippedQuad {
        let triangles: [[_Vertex]]
        let viewport: CGRect

        var vertices: [_Vertex] { RBPrimitiveRaster.triangleStrip(for: triangles) }
    }

    static func guardClippedQuad(_ input: [_Vertex], in viewport: CGRect) -> GuardClippedQuad? {
        guard let raster = guardViewport(for: input, in: viewport, dyadic: true),
              let polygons = guardClippedPolygons(input, triangles: [[1, 0, 2], [2, 0, 3]],
                  viewport: viewport, rasterViewport: raster, startsAtGuardCorner: true) else {
            return nil
        }
        let triangles = polygons.flatMap { polygon in
            (1..<(polygon.count - 1)).map { [polygon[0], polygon[$0], polygon[$0 + 1]] }
        }
        return GuardClippedQuad(triangles: triangles, viewport: raster)
    }

    private static func guardClippedPolygons(_ input: [_Vertex], triangles: [[Int]],
                                             viewport: CGRect, rasterViewport: CGRect,
                                             startsAtGuardCorner: Bool) -> [[_Vertex]]? {
        typealias Interpolants = (position: SIMD2<Double>, uv: SIMD2<Double>, color: SIMD4<Double>)
        let authored: [Interpolants] = input.map {
            (.init(Double($0.position.0), Double($0.position.1)),
             .init(Double($0.texcoord.0), Double($0.texcoord.1)),
             .init(Double($0.color.0), Double($0.color.1), Double($0.color.2), Double($0.color.3)))
        }
        let limit = Double(guardBand)
        let planes: [(Int, Double)] = [(0, -1), (0, 1), (1, -1), (1, 1)]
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
                        let uv = previous.uv + t * (next.uv - previous.uv)
                        let color = previous.color + t * (next.color - previous.color)
                        clipped.append((position, uv, color))
                    }
                    if b >= 0 { clipped.append(next) }
                    previous = next
                }
                polygon = clipped
            }
            guard polygon.count >= 3 else { continue }
            if startsAtGuardCorner, polygon.count > 3 {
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
            result.append(vertices)
        }
        return result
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
