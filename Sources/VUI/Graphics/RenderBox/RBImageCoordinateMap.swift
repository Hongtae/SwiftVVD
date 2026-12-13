//
//  File: RBImageCoordinateMap.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation

// Backend transport for image and coverage interpolation planes. Keep each
// triangle anchored at an uploaded vertex to avoid a global plane intercept.
struct RBImageCoordinateMap {
    let words: [Float]

    private init(words: [Float]) {
        self.words = words
    }

    // Inverse masks interpolate their texture coordinates. The same buffer
    // can carry the two shape planes of each clipped quadrilateral.
    static func inverseMask(_ quad: RBPrimitiveRaster.GuardClippedQuad, in viewport: CGRect)
        -> (vertices: [_Vertex], coordinates: Self) {
        let sampleOrigin = SIMD2(Float(viewport.minX) + 0.5, Float(viewport.minY) + 0.5)
        var triangles: [[_Vertex]] = []
        var words: [Float] = []
        for polygon in quad.polygons {
            var fan = RBPrimitiveRaster.GuardClippedQuad.fan(polygon)
            if fan.count == 2 {
                let planes = fan.compactMap { quad.coveragePlane($0, relativeTo: sampleOrigin) }
                if planes.count == 2, planes.allSatisfy({ plane in
                    plane.origin.x.isFinite && plane.origin.y.isFinite &&
                        plane.gradients.indices.allSatisfy { plane.gradients[$0].isFinite }
                }) {
                    for (side, plane) in planes.enumerated() {
                        // Negative W denotes a one-based plane index. Z is
                        // the weight of the vertex off the shared diagonal.
                        let tag = -Float(words.count / 8 + 1)
                        let g = plane.gradients
                        words.append(contentsOf: [g.x, g.y, g.z, g.w, plane.origin.x, plane.origin.y,
                                                  sampleOrigin.x, sampleOrigin.y])
                        for vertex in 0..<3 {
                            fan[side][vertex].color.2 = vertex == side + 1 ? 1 : 0
                            fan[side][vertex].color.3 = tag
                        }
                    }
                }
            }
            triangles.append(contentsOf: fan)
        }
        // Preserve a valid binding even when all polygons are triangles.
        return (RBPrimitiveRaster.triangleStrip(for: triangles),
                Self(words: words.isEmpty ? Array(repeating: 0, count: 16) : words))
    }

    init(vertices: [_Vertex], indices: UnsafeBufferPointer<UInt16>, viewport: CGRect, snapsToRasterGrid: Bool = false) {
        for start in 0..<max(0, indices.count - 2) {
            let triangle = [indices[start + 1], indices[start + 2], indices[start]]
            if triangle.contains(.max) { continue }
            let values = triangle.map { vertices[Int($0)] }
            let positions = values.map { vertex in
                let position = SIMD2<Double>((Double(vertex.position.0) + 1) * viewport.width * 0.5 + viewport.minX,
                                             (1 - Double(vertex.position.1)) * viewport.height * 0.5 + viewport.minY)
                if !snapsToRasterGrid { return position }
                return SIMD2(floor(position.x * 256 + 0.5) / 256,
                             floor(position.y * 256 + 0.5) / 256)
            }
            let a = positions[1] - positions[0]
            let b = positions[2] - positions[0]
            let determinant = a.x * b.y - b.x * a.y
            precondition(determinant.isFinite)
            // A zero-area strip triangle contributes no fragments. Its next
            // triangle can still supply the same affine plane.
            if determinant == 0 { continue }
            func plane(_ coordinates: [SIMD2<Double>]) -> [Float] {
                let da = coordinates[1] - coordinates[0]
                let db = coordinates[2] - coordinates[0]
                var dx = SIMD2<Float>.zero
                var dy = SIMD2<Float>.zero
                for channel in 0..<2 {
                    dx[channel] = Float((da[channel] * b.y - db[channel] * a.y) / determinant)
                    dy[channel] = Float((a.x * db[channel] - b.x * da[channel]) / determinant)
                }
                return [dx.x, dx.y, dy.x, dy.y, Float(coordinates[0].x), Float(coordinates[0].y),
                        Float(positions[0].x), Float(positions[0].y)]
            }
            words = plane(values.map { SIMD2(Double($0.color.0), Double($0.color.1)) }) +
                plane(values.map { SIMD2(Double($0.texcoord.0), Double($0.texcoord.1)) })
            return
        }
        // No complete, nondegenerate triangle can consume these coordinates.
        // Still record the original draw and preserve its pass/lifetime flow.
        words = Array(repeating: 0, count: 16)
    }
}
