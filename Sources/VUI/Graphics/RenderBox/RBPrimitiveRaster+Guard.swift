//
//  File: RBPrimitiveRaster+Guard.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation

extension RBPrimitiveRaster {
    // Intersections carry weights relative to the submitted triangle.
    // Each cut uses the original signed distances to the remaining planes.
    struct GuardTriangle {
        struct Vertex {
            let position: SIMD2<Int>
            let uv: SIMD2<Float>
        }

        let a: Vertex
        let b: Vertex
        let c: Vertex
        let parent: Int

        var signedArea: Int {
            let p = b.position &- a.position
            let q = c.position &- a.position
            return p.x * q.y - p.y * q.x
        }

        private struct Cut {
            let weights: SIMD3<Float>
            let distances: SIMD4<Float>
            let planes: Int

            func vertex(_ points: [SIMD4<Float>],
                        origin: SIMD2<Float>, scale: SIMD2<Float>) -> Vertex? {
                // Evaluate the original attributes in submission order.
                // The active plane fixes a coordinate even at a tie.
                var value = SIMD4<Float>.zero
                for axis in 0..<4 {
                    for i in 0..<3 {
                        value[axis] += RBRasterAxis.clipProduct(points[i][axis], weights[i])
                    }
                    guard value[axis].isFinite else { return nil }
                }
                var xy = SIMD2<Int>.zero
                for axis in 0..<2 {
                    var v = value[axis]
                    if planes & (1 << (axis * 2)) != 0 { v = -guardBand }
                    if planes & (2 << (axis * 2)) != 0 { v = guardBand }
                    let pixel = origin[axis] + RBRasterAxis.clipProduct(v, scale[axis])
                    let ticks = pixel * Float(RBRasterAxis.ticksPerPixel)
                    guard let tick = Int(exactly: ticks.rounded()),
                          RBRasterAxis.positionRange.contains(tick) else { return nil }
                    xy[axis] = tick
                }
                return Vertex(position: xy, uv: SIMD2(value.z, value.w))
            }
        }

        private static func intersection(_ a: Cut, _ b: Cut, plane: Int,
                                         distances: [SIMD4<Float>], last: Int) -> Cut? {
            let start = abs(a.distances[plane])
            let end = abs(b.distances[plane])
            let span = start + end
            guard span.isNormal else { return nil }
            let reciprocal = RBRasterAxis.clipReciprocal(span)
            guard reciprocal.isNormal else { return nil }
            var weights = SIMD3<Float>.zero
            for index in 0..<3 {
                let u = RBRasterAxis.clipProduct(a.weights[index], end)
                let v = RBRasterAxis.clipProduct(b.weights[index], start)
                weights[index] = RBRasterAxis.clipProduct(u + v, reciprocal)
                guard weights[index].isFinite else { return nil }
            }
            // Sum the opposite pair before the last term. Changing this
            // order can move the next intersection across a snapped edge.
            let i = (last + 1) % 3
            let j = (last + 2) % 3
            var remaining = SIMD4<Float>.zero
            for axis in 0..<plane {
                let x = RBRasterAxis.clipProduct(distances[i][axis], weights[i])
                let y = RBRasterAxis.clipProduct(distances[j][axis], weights[j])
                let z = RBRasterAxis.clipProduct(distances[last][axis], weights[last])
                remaining[axis] = (x + y) + z
                guard remaining[axis].isFinite else { return nil }
            }
            return Cut(weights: weights, distances: remaining,
                       planes: (1 << plane) | (a.planes & b.planes))
        }

        private static func polygon(_ points: [SIMD4<Float>], last: Int) -> [Cut]? {
            // Left, right, bottom, top bits. Intersect in reverse order.
            let distances = points.map {
                SIMD4(guardBand + $0.x, guardBand - $0.x,
                      guardBand + $0.y, guardBand - $0.y)
            }
            var cuts = points.indices.map { index in
                var basis = SIMD3<Float>.zero
                basis[index] = 1
                return Cut(weights: basis, distances: distances[index], planes: 0)
            }
            for plane in (0..<4).reversed() {
                guard var a = cuts.last else { break }
                var next: [Cut] = []
                for b in cuts {
                    let outside = b.distances[plane] < 0
                    if (a.distances[plane] < 0) != outside {
                        guard let cut = intersection(a, b, plane: plane,
                                                     distances: distances, last: last)
                        else { return nil }
                        next.append(cut)
                    }
                    if !outside { next.append(b) }
                    a = b
                }
                cuts = next
            }
            return cuts
        }

        static func clipped(_ input: [SIMD4<Float>], in viewport: CGRect) -> [Self]? {
            guard input.count == 4, viewport.width > 0, viewport.height > 0 else { return nil }
            let origin = SIMD2(Float(viewport.midX), Float(viewport.midY))
            let scale = SIMD2(Float(viewport.width), -Float(viewport.height)) * 0.5
            let center = input[0] + input[2]
            let preferTop = center.y <= 0
            let preferLeft = center.x <= 0
            var output: [Self] = []
            for (parent, indices) in [[1, 0, 2], [0, 3, 2]].enumerated() {
                let points = indices.map { input[$0] }
                let last = points.indices.max { a, b in
                    let p = points[a]
                    let q = points[b]
                    if p.y != q.y { return preferTop ? p.y > q.y : p.y < q.y }
                    return preferLeft ? p.x > q.x : p.x < q.x
                }!
                guard let cuts = polygon(points, last: last) else { return nil }
                guard cuts.count >= 3 else { continue }
                let vertices = cuts.compactMap { $0.vertex(points, origin: origin, scale: scale) }
                guard vertices.count == cuts.count else { return nil }

                // The off-diagonal vertex selects the row if one parent
                // contains all four guard corners.
                let outer = input[1 + 2 * parent]
                let corners = cuts.indices.filter { cuts[$0].planes.nonzeroBitCount == 2 }
                let topRow = corners.count == 4 ? outer.y > 0 : preferTop
                guard let pivot = corners.min(by: { a, b in
                    let p = cuts[a].planes
                    let q = cuts[b].planes
                    if p & 8 != q & 8 { return (p & 8 != 0) == topRow }
                    return p & 1 != q & 1 && (p & 1 != 0) == preferLeft
                }) else { return nil }

                // Adjacent faces can share derivatives. Preserve the fan
                // order when the local axes are reflected or exchanged.
                let swapped = input[0].x == input[1].x
                let reversed = ((outer.x < 0) == preferLeft) != swapped
                let count = vertices.count
                for step in 1..<(count - 1) {
                    let i = reversed ? count - 1 - step : step
                    output.append(Self(a: vertices[pivot],
                                       b: vertices[(pivot + i) % count],
                                       c: vertices[(pivot + i + 1) % count],
                                       parent: parent))
                }
            }
            return output
        }
    }
}
