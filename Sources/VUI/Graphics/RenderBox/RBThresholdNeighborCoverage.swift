//
//  File: RBThresholdNeighborCoverage.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation

struct RBThresholdNeighborCoverage {
    struct Plane {
        let origin: SIMD2<Double>
        let xAxis: SIMD2<Double>
        let yAxis: SIMD2<Double>
        let scissor: SIMD4<UInt32>?
        let determinant: Double

        init?(vertices: [_Vertex], viewport: CGRect, scissor: SIMD4<UInt32>?) {
            func point(_ vertex: _Vertex) -> SIMD2<Double> {
                SIMD2(Double(viewport.minX) + (Double(vertex.position.0) + 1) * Double(viewport.width) / 2,
                      Double(viewport.minY) + (1 - Double(vertex.position.1)) * Double(viewport.height) / 2)
            }
            let origin = point(vertices[0])
            self.origin = origin
            xAxis = point(vertices[1]) - origin
            yAxis = point(vertices[3]) - origin
            determinant = xAxis.x * yAxis.y - xAxis.y * yAxis.x
            guard determinant.isFinite, determinant > 0 else { return nil }
            self.scissor = scissor
        }

        func contains(x: Int, y: Int) -> Bool {
            if let scissor,
               (x < Int(scissor.x) || x >= Int(scissor.x) + Int(scissor.z) ||
                y < Int(scissor.y) || y >= Int(scissor.y) + Int(scissor.w)) {
                return false
            }
            let p = SIMD2(Double(x) + 0.5, Double(y) + 0.5) - origin
            let u = p.x * yAxis.y - p.y * yAxis.x
            let v = xAxis.x * p.y - xAxis.y * p.x
            return u >= 0 && u < determinant && v >= 0 && v < determinant
        }
    }

    private struct Predecessor {
        let x: Int
        let band: Int
        var columns: UInt32

        init(x: Int, y: Int, tileX: Int) {
            self.x = x
            band = y / 4
            columns = 1 << ((x - tileX) / 4)
        }
    }

    let origin: SIMD2<UInt32>
    let width: UInt32
    // One word vector per aligned device tile. The two bands around
    // the first predecessor carry the column masks used by the shader.
    let cells: [SIMD4<UInt32>]

    init(bounds: SIMD4<UInt32>, predecessor: Plane) {
        let left = Int(bounds.x), top = Int(bounds.y)
        let w = Int(bounds.z), h = Int(bounds.w)
        let right = left + w, bottom = top + h
        let tileLeft = left / 32, tileTop = top / 32
        let tileRight = (right + 31) / 32, tileBottom = (bottom + 31) / 32
        origin = SIMD2(UInt32(tileLeft), UInt32(tileTop))
        width = UInt32(tileRight - tileLeft)
        var cells = [SIMD4<UInt32>](repeating: .zero, count: (tileRight - tileLeft) * (tileBottom - tileTop))

        func earlier(x: Int, y: Int) -> Bool {
            (2 * (x - left) + 1) * h >= (2 * (y - top) + 1) * w
        }
        func ceilDiv(_ value: Int, _ divisor: Int) -> Int {
            value / divisor + (value % divisor > 0 ? 1 : 0)
        }

        for ty in tileTop..<tileBottom {
            let y0 = max(top, ty * 32), y1 = min(bottom, (ty + 1) * 32)
            for tx in tileLeft..<tileRight {
                let tileX = tx * 32
                let x0 = max(left, tileX), x1 = min(right, tileX + 32)
                // An aligned 32px tile that lies on one side of the
                // diagonal cannot have a quad reading the other triangle.
                guard earlier(x: x1 - 1, y: y0), !earlier(x: x0, y: y1 - 1) else { continue }
                var first: Predecessor?
                var second: Predecessor?
                for y in y0..<y1 {
                    if let first, y / 4 > first.band { break }
                    for x in x0..<x1 where predecessor.contains(x: x, y: y) {
                        if earlier(x: x, y: y) {
                            if first == nil {
                                first = Predecessor(x: x, y: y, tileX: tileX)
                            } else {
                                first!.columns |= 1 << ((x - tileX) / 4)
                            }
                        } else if second == nil {
                            second = Predecessor(x: x, y: y, tileX: tileX)
                        } else if second!.band == y / 4 {
                            second!.columns |= 1 << ((x - tileX) / 4)
                        }
                    }
                }
                guard let selected = first ?? second else { continue }
                let lowerLeft = first == nil
                func columns(_ band: Int) -> Range<Int> {
                    let lo = max(4 * band, top), hi = min(4 * band + 3, bottom - 1)
                    guard lo <= hi else { return 0..<0 }
                    var minX = x0, maxX = x1
                    // At the diagonal, the upper-right triangle owns the
                    // equality sample. Convert its edge to the first center.
                    let edgeY = lowerLeft ? hi : lo
                    let edge = left + ceilDiv(w * (2 * (edgeY - top) + 1) - h, 2 * h)
                    if lowerLeft { maxX = min(maxX, edge) } else { minX = max(minX, edge) }
                    guard minX < maxX else { return 0..<0 }
                    return (minX - tileX) / 4 ..< (maxX - 1 - tileX) / 4 + 1
                }
                let previous = columns(selected.band - 1)
                let current = columns(selected.band)
                let selectedColumn = (selected.x - tileX) / 4
                let fixedLeft = !previous.isEmpty && previous.lowerBound == current.lowerBound
                let carry = selected.band % 2 == 1 ? previous.count % 2 : 0
                let offset = lowerLeft || fixedLeft ? carry : 0
                let prefix = ((selectedColumn - current.lowerBound + offset) / 2) * 2 - offset
                let advancing = !lowerLeft && !previous.isEmpty &&
                    previous.lowerBound < current.lowerBound && carry != 0
                let start = !lowerLeft && !fixedLeft && carry != 0 ? 1 : 0
                var previousBits: UInt32 = 0xff
                if prefix < 0, let last = previous.last { previousBits &= ~(1 << last) }
                var topBits: UInt32 = 0
                var bottomBits: UInt32 = 0
                for column in current {
                    let relative = column - current.lowerBound
                    var before = relative >= start && relative < prefix
                    let occupied = selected.columns
                    if advancing && relative == 0 {
                        // Occupying either cell in the leading pair or the
                        // right cell in the following pair suppresses this read.
                        before = occupied & (0b1011 << current.lowerBound) == 0
                    } else if advancing && relative == 1 {
                        let empty = occupied & (1 << column) == 0
                        if empty && selectedColumn == current.lowerBound {
                            bottomBits |= 1 << column
                        }
                        before = before && empty
                    }
                    if before {
                        topBits |= 1 << column
                        bottomBits |= 1 << column
                    }
                }
                let index = (ty - tileTop) * Int(width) + tx - tileLeft
                cells[index] = SIMD4(UInt32(selected.band + 1), previousBits,
                                     topBits | bottomBits << 8, lowerLeft ? 1 : 0)
            }
        }
        self.cells = cells
    }
}
