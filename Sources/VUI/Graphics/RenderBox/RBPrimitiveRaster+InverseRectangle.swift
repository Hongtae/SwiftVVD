//
//  File: RBPrimitiveRaster+InverseRectangle.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

extension RBPrimitiveRaster {
    struct InverseRectangle {
        typealias Point = SIMD2<Int>
        private typealias Plane = RBRasterAxis.Plane

        private struct Face {
            let anchor: GuardTriangle.Vertex
            let first: Point
            let second: Point
            let area: Int
            let parent: Int
            let ordinal: Int
            let du: (RBRasterAxis, RBRasterAxis)
            let dv: (RBRasterAxis, RBRasterAxis)

            init?(_ triangle: GuardTriangle, ordinal: Int) {
                let vertices = [triangle.a, triangle.b, triangle.c]
                let index = vertices.indices.min { a, b in
                    let p = vertices[a].position
                    let q = vertices[b].position
                    return (p.y, p.x) < (q.y, q.x)
                }!
                let a = vertices[index]
                var b = vertices[(index + 1) % 3]
                var c = vertices[(index + 2) % 3]
                let determinant = triangle.signedArea
                if determinant < 0 { swap(&b, &c) }
                let ab = b.position &- a.position
                let ac = c.position &- a.position
                let deltaB = b.uv - a.uv
                let deltaC = c.uv - a.uv
                let reciprocal = RBRasterAxis.normalizedArea(UInt64(determinant.magnitude), rounding: .raster)
                func axes(_ axis: Int) -> (RBRasterAxis, RBRasterAxis)? {
                    guard let x = RBRasterAxis.derivative(
                        deltaB[axis], along: ac.y, minus: deltaC[axis], along: ab.y,
                        area: reciprocal),
                          let y = RBRasterAxis.derivative(
                            deltaC[axis], along: ab.x, minus: deltaB[axis], along: ac.x,
                            area: reciprocal)
                    else { return nil }
                    return (x, y)
                }
                guard let du = axes(0), let dv = axes(1) else { return nil }
                self.anchor = a
                self.first = ab
                self.second = ac
                self.area = abs(determinant)
                self.parent = triangle.parent
                self.ordinal = ordinal
                self.du = du
                self.dv = dv
            }

            func contains(_ pixel: Point) -> Bool {
                let ticks = RBRasterAxis.ticksPerPixel
                let local = (pixel &* ticks &+ (ticks / 2)) &- anchor.position
                func inside(_ direction: Point, _ start: Int) -> Bool {
                    let value = direction.x * local.y - direction.y * local.x + start
                    if value != 0 { return value > 0 }
                    return direction.y < 0 || direction.y == 0 && direction.x > 0
                }
                return inside(first, 0) && inside(second &- first, area) && inside(.zero &- second, 0)
            }

            func planes(at origin: Point) -> Coordinates? {
                let offset = (origin &* RBRasterAxis.ticksPerPixel) &- anchor.position
                guard let u = Plane(a: du.0, b: du.1, offset: offset, first: anchor.uv.x),
                      let v = Plane(a: dv.0, b: dv.1, offset: offset, first: anchor.uv.y) else { return nil }
                return Coordinates(u: u, v: v)
            }
        }

        private struct Coordinates {
            let u: Plane
            let v: Plane

            func sample(_ pixel: Point) -> SIMD2<Float> {
                SIMD2(Float(bitPattern: u.sample(pixel.x, pixel.y)),
                      Float(bitPattern: v.sample(pixel.x, pixel.y)))
            }
        }

        private let faces: [Face]
        private let edges: SIMD2<Float>
        private let swapped: Bool

        private init?(_ vertices: [SIMD4<Float>], edges: SIMD2<Float>, in viewport: CGRect) {
            guard let triangles = GuardTriangle.clipped(vertices, in: viewport) else { return nil }
            // Only a zero-area face can disappear. If calculation of a
            // slope fails, the entire draw uses the polygon path.
            var faces: [Face] = []
            for (index, triangle) in triangles.enumerated() where triangle.signedArea != 0 {
                guard let face = Face(triangle, ordinal: index) else { return nil }
                faces.append(face)
            }
            guard !faces.isEmpty else { return nil }
            self.faces = faces
            self.edges = edges
            self.swapped = vertices[0].x == vertices[1].x
        }

        // The first adjacent pair of covered fan triangles can share one
        // group of derivatives. An uncovered lane uses the plane of the
        // first covered sample in that group, even across a parent edge.
        private func owners(_ indices: SIMD4<Int>, lane: Int) -> SIMD3<Int> {
            let own = indices[lane]
            let parent = faces[own].parent
            var low = own
            for i in 0..<4 where indices[i] >= 0 && faces[indices[i]].parent == parent {
                low = min(low, indices[i])
            }
            let high = low + 1
            guard own <= high, high < faces.count, faces[high].parent == parent,
                  faces[high].ordinal == faces[low].ordinal + 1, any(indices .== high)
            else { return SIMD3(repeating: own) }
            var first = own
            for i in 0..<4 where indices[i] == low || indices[i] == high {
                first = indices[i]
                break
            }
            func helper(_ index: Int) -> Int {
                if index == low || index == high { return index }
                return first
            }
            return SIMD3(own, helper(indices[lane ^ 1]), helper(indices[lane ^ 2]))
        }

        private func owners(at pixel: Point, in grid: Grid) -> SIMD4<Int>? {
            var ids = SIMD4<Int>.zero
            for i in 0..<4 {
                let point = pixel &+ Point(i & 1, i >> 1)
                guard grid.x.contains(point.x), grid.y.contains(point.y) else {
                    ids[i] = -1
                    continue
                }
                guard let id = faces.firstIndex(where: { $0.contains(point) }) else { return nil }
                ids[i] = id
            }
            return ids
        }
    }
}

extension RBPrimitiveRaster.InverseRectangle {
    // A raster tile spans one UInt32 per row. Only scissored lanes
    // participate in derivative ownership or receive a coverage bit.
    fileprivate struct Grid {
        let x: Range<Int>
        let y: Range<Int>
        let stride: Int
        var rows: [UInt32]

        init(x: Range<Int>, y: Range<Int>) {
            self.x = x
            self.y = y
            stride = (x.upperBound + 31) / 32 - x.lowerBound / 32
            rows = Array(repeating: 0, count: stride * y.count)
        }

        mutating func add(_ bits: UInt32, at tile: Point, row: Int) {
            guard bits != 0 else { return }
            let column = tile.x / 32 - x.lowerBound / 32
            let line = tile.y + row - y.lowerBound
            rows[line * stride + column] |= bits
        }
    }

    // Bound the signed distance on one screen axis using the largest
    // triangle's slope. The other faces, including all four helper lanes,
    // must remain within the same band across the entire scissor.
    private struct Band {
        let rate: Double
        let bias: Double
        let error: Double
        let edge: Double

        init(_ faces: [Face], component: Int, axis: Int, center: SIMD2<Double>,
             radius: SIMD2<Double>, edge: Float) {
            let best = faces.max { $0.area < $1.area }!
            func gradient(_ f: Face) -> SIMD2<Double> {
                let pair = component == 0 ? f.du : f.dv
                return SIMD2(Double(pair.0.slope), Double(pair.1.slope))
            }
            func position(_ f: Face) -> SIMD2<Double> {
                SIMD2<Double>(f.anchor.position) / Double(RBRasterAxis.ticksPerPixel)
            }
            let slope = gradient(best)[axis]
            let offset = Double(best.anchor.uv[component]) - slope * position(best)[axis]
            let target = offset + slope * center[axis]
            var maximum = 0.0
            for face in faces {
                let value = Double(face.anchor.uv[component])
                let delta = center - position(face)
                let s = gradient(face)
                let sample = value + s.x * delta.x + s.y * delta.y
                var diff = s
                diff[axis] -= slope
                let extent = abs(diff.x) * radius.x + abs(diff.y) * radius.y
                // A 28-by-25 bit product loses fewer than 2^-24 of
                // its magnitude, including partial truncation. Bound
                // both products, Float rounding, the five grid floors
                // and edge subtraction in units of the absolute sum,
                // so cancellation never shrinks the error estimate.
                let tile = Double(RBRasterAxis.tileWidth)
                let limit = abs(value) + abs(Double(edge))
                    + abs(s.x) * (abs(delta.x) + radius.x + tile)
                    + abs(s.y) * (abs(delta.y) + radius.y + tile)
                let rounding = 16 * Double(Float.ulpOfOne) * limit
                maximum = max(maximum, abs(target - sample) + extent + rounding)
            }
            self.rate = slope
            self.bias = offset
            self.edge = Double(edge)
            self.error = maximum
        }

        struct Tile {
            var inside: UInt32 = 0
            var possible: UInt32 = 0
        }

        func tiles(_ range: Range<Int>, threshold: Double) -> [Tile] {
            let first = range.lowerBound / 32
            var tiles = [Tile](repeating: Tile(), count: (range.upperBound + 31) / 32 - first)
            for i in range {
                let value = abs(bias + rate * (Double(i) + 0.5)) - edge
                let bit = UInt32(1) << (i & 31)
                if value < -error { tiles[i / 32 - first].inside |= bit }
                if value < threshold + error { tiles[i / 32 - first].possible |= bit }
            }
            return tiles
        }
    }

    private func grid(x: Range<Int>, y: Range<Int>) -> Grid? {
        var grid = Grid(x: x, y: y)
        let radius = SIMD2(Double(x.count), Double(y.count)) * 0.5
        let center = SIMD2(Double(x.lowerBound), Double(y.lowerBound)) + radius
        let u = swapped ? 1 : 0
        let columns = Band(faces, component: u, axis: 0, center: center, radius: radius + 1,
                           edge: edges[u])
        let rows = Band(faces, component: 1 - u, axis: 1, center: center, radius: radius + 1,
                        edge: edges[1 - u])
        // Each neighbor can deviate by the error of both samples.
        // Taking max and absolute value cannot increase their distance.
        let deviation = 2 * max(columns.error, rows.error)
        let dx = Float(abs(columns.rate) + deviation).nextUp
        let dy = Float(abs(rows.rate) + deviation).nextUp
        let upper = Double(threshold(dx + dy))
        let xTiles = columns.tiles(x, threshold: upper)
        let yTiles = rows.tiles(y, threshold: upper)
        for (j, row) in yTiles.enumerated() where row.possible != 0 {
            let ty = (y.lowerBound & ~31) + j * 32
            for (i, col) in xTiles.enumerated() where col.possible != 0 {
                let tx = (x.lowerBound & ~31) + i * 32
                let tile = Point(tx, ty)
                var set = row.inside
                while set != 0 {
                    let offset = set.trailingZeroBitCount + ty - y.lowerBound
                    grid.rows[offset * grid.stride + i] = col.inside
                    set &= set - 1
                }
                if row.inside == row.possible && col.inside == col.possible { continue }
                let planes = faces.compactMap { $0.planes(at: tile) }
                guard planes.count == faces.count else { return nil }
                var lines = row.possible
                while lines != 0 {
                    let py = lines.trailingZeroBitCount & ~1
                    let pair = UInt32(3) << py
                    let interior = (lines & pair & ~row.inside) == 0
                    var bits = interior ? col.possible & ~col.inside : col.possible
                    while bits != 0 {
                        let px = bits.trailingZeroBitCount & ~1
                        guard sample(&grid, tile, planes, Point(px, py)) else { return nil }
                        bits &= ~(3 << px)
                    }
                    lines &= ~pair
                }
            }
        }
        return grid
    }

    private func threshold(_ width: Float) -> Float {
        Float(Float16(width) * 0.5)
    }

    private func sample(_ grid: inout Grid, _ tile: Point,
                        _ planes: [Coordinates], _ start: Point) -> Bool {
        let at = tile &+ start
        guard let ids = owners(at: at, in: grid) else { return false }
        func distance(_ face: Int, _ index: Int) -> Float {
            if face < 0 { return 0 }
            let uv = planes[face].sample(start &+ Point(index & 1, index >> 1))
            return max(abs(uv.x) - edges.x, abs(uv.y) - edges.y)
        }
        let d = SIMD4(distance(ids[0], 0), distance(ids[1], 1), distance(ids[2], 2), distance(ids[3], 3))
        var bits: UInt32 = 0
        let single = all(ids .== ids.x)
        for i in 0..<4 where ids[i] >= 0 {
            let x = i ^ 1, y = i ^ 2
            let pair = single ? SIMD3(repeating: ids.x) : owners(ids, lane: i)
            let dx = (pair.y == ids[x] ? d[x] : distance(pair.y, x)) - d[i]
            let dy = (pair.z == ids[y] ? d[y] : distance(pair.z, y)) - d[i]
            if d[i] < threshold(abs(dx) + abs(dy)) { bits |= 1 << i }
        }
        grid.add((bits & 3) << start.x, at: tile, row: start.y)
        grid.add((bits >> 2) << start.x, at: tile, row: start.y + 1)
        return true
    }
}

extension RBPrimitiveRaster.InverseRectangle.Grid {
    // A first inverse clip replaces the whole scissor, including the
    // exterior. Coalesce equal rows and emit disjoint constant spans.
    func vertices(in viewport: CGRect, color: Float4) -> [_Vertex]? {
        let scaleX = Float(2 / viewport.width)
        let scaleY = Float(-2 / viewport.height)
        var result: [_Vertex] = []
        func at(_ x: Int, _ y: Int, _ covered: Bool) -> _Vertex {
            let u = Float(x) - Float(viewport.minX)
            let v = Float(y) - Float(viewport.minY)
            return _Vertex(position: (Float(-1).addingProduct(u, scaleX),
                                      Float(1).addingProduct(v, scaleY)),
                           texcoord: (0, 0), color: covered ? color : (0, 0, 0, 0))
        }
        var start = 0
        while start < y.count {
            let first = start * stride
            let row = rows[first..<(first + stride)]
            var end = start + 1
            while end < y.count, row.elementsEqual(rows[(end * stride)..<((end + 1) * stride)]) {
                end += 1
            }
            let top = start + y.lowerBound
            let bottom = end + y.lowerBound
            var left = x.lowerBound
            while left < x.upperBound {
                let index = left / 32 - x.lowerBound / 32
                let covered = (rows[first + index] >> (left & 31)) & 1 != 0
                var right = left
                while right < x.upperBound {
                    let i = right / 32 - x.lowerBound / 32
                    let word = rows[first + i]
                    let changes = (covered ? ~word : word) >> (right & 31)
                    let length = min(changes.trailingZeroBitCount, 32 - (right & 31))
                    right += length
                    if length == 0 || right & 31 != 0 { break }
                }
                right = min(right, x.upperBound)
                guard result.count <= Int(UInt16.max) - 4 else { return nil }
                result.append(at(left, top, covered))
                result.append(at(right, top, covered))
                result.append(at(right, bottom, covered))
                result.append(at(left, bottom, covered))
                left = right
            }
            start = end
        }
        return result
    }
}

extension RBPrimitiveRaster.InverseRectangle {
    static func mesh(_ vertices: [_Vertex], edges: SIMD2<Float>,
                     viewport: CGRect, scissor: SIMD4<UInt32>) -> [_Vertex]? {
        let x = Int(scissor.x)..<(Int(scissor.x) + Int(scissor.z))
        let y = Int(scissor.y)..<(Int(scissor.y) + Int(scissor.w))
        let limit = RBRasterAxis.positionRange.upperBound / RBRasterAxis.ticksPerPixel
        guard vertices.count == 4, !x.isEmpty, !y.isEmpty,
              x.upperBound <= limit, y.upperBound <= limit else { return nil }
        let inputs = vertices.map { SIMD4($0.position.0, $0.position.1, $0.texcoord.0, $0.texcoord.1) }
        let a = inputs[0], b = inputs[1], c = inputs[2], d = inputs[3]
        let aligned = a.x == d.x && b.x == c.x && a.y == b.y && c.y == d.y
        let swapped = a.y == d.y && b.y == c.y && a.x == b.x && c.x == d.x
        let band = RBPrimitiveRaster.guardBand
        // Both dimensions must enclose the entire guard rectangle.
        guard aligned || swapped,
              min(a.x, c.x) < -band, max(a.x, c.x) > band,
              min(a.y, c.y) < -band, max(a.y, c.y) > band,
              edges.x.isFinite, edges.y.isFinite,
              inputs.allSatisfy({ $0.x.isFinite && $0.y.isFinite && $0.z.isFinite && $0.w.isFinite }),
              let mask = Self(inputs, edges: edges, in: viewport),
              let grid = mask.grid(x: x, y: y) else { return nil }
        return grid.vertices(in: viewport, color: vertices[0].color)
    }
}
