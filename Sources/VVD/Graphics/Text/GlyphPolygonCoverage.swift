//
//  File: GlyphPolygonCoverage.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation

// Integrates the nonzero winding region of an already flattened polygon.
// Splitting at edge endpoints, crossings and pixel boundaries makes each
// occupied interval linear in Y, so its midpoint gives its exact band area.
enum GlyphPolygonCoverage {
    private struct Edge {
        let lower: CGPoint
        let upper: CGPoint
        let slope: Double
        let winding: Int

        func x(at y: Double) -> Double {
            Double(lower.x) + (y - Double(lower.y)) * slope
        }
    }

    static func rasterize(_ commands: [Font.OutlineCommand]) -> (bytes: [UInt8], info: Font.BitmapInfo)? {
        var edges: [Edge] = []
        var first: CGPoint?
        var previous = CGPoint.zero
        var lower = SIMD2<Double>(repeating: .infinity)
        var upper = SIMD2<Double>(repeating: -.infinity)
        var pointCount = 0

        func appendEdge(from a: CGPoint, to b: CGPoint) -> Bool {
            guard a.y != b.y else { return true }
            let ascending = a.y < b.y
            let low = ascending ? a : b
            let high = ascending ? b : a
            let slope = Double(high.x - low.x) / Double(high.y - low.y)
            guard slope.isFinite else { return false }
            edges.append(Edge(lower: low, upper: high, slope: slope, winding: ascending ? 1 : -1))
            return true
        }

        for command in commands {
            let point: CGPoint
            switch command {
            case .move(let p):
                if let first, !appendEdge(from: previous, to: first) { return nil }
                first = p
                point = p
            case .line(let p):
                guard first != nil else { return nil }
                guard appendEdge(from: previous, to: p) else { return nil }
                point = p
            default: return nil
            }
            guard point.x.isFinite, point.y.isFinite,
                  Int32(exactly: (point.x * 256).rounded()) != nil,
                  Int32(exactly: (point.y * 256).rounded()) != nil,
                  pointCount < Int(UInt16.max) else { return nil }
            pointCount += 1
            let value = SIMD2(Double(point.x), Double(point.y))
            lower = SIMD2(min(lower.x, value.x), min(lower.y, value.y))
            upper = SIMD2(max(upper.x, value.x), max(upper.y, value.y))
            previous = point
        }
        if let first, !appendEdge(from: previous, to: first) { return nil }
        guard pointCount > 0 else {
            return ([], .init(left: 0, top: 0, width: 0, rows: 0, pixelMode: .gray))
        }
        let left = Int(floor(lower.x)), bottom = Int(floor(lower.y))
        let right = Int(ceil(upper.x)), top = Int(ceil(upper.y))
        let width = right - left, height = top - bottom
        guard let bitmapWidth = UInt32(exactly: width), let bitmapHeight = UInt32(exactly: height)
        else { return nil }
        let info = Font.BitmapInfo(left: left, top: top, width: bitmapWidth,
                                   rows: bitmapHeight, pixelMode: .gray)
        if width == 0 || height == 0 { return ([], info) }
        let (count, overflow) = width.multipliedReportingOverflow(by: height)
        guard !overflow, let storage = calloc(count, 1) else { return nil }
        defer { free(storage) }
        let pixels = storage.assumingMemoryBound(to: UInt8.self)
        var active: [Edge] = []
        var cuts: [Double] = []
        var crossings: [(x: Double, winding: Int)] = []
        var areas = [Double](repeating: 0, count: width)

        for row in 0..<height {
            let y0 = Double(top - row - 1), y1 = y0 + 1
            active.removeAll(keepingCapacity: true)
            cuts.removeAll(keepingCapacity: true)
            cuts.append(contentsOf: [y0, y1])
            for edge in edges where Double(edge.upper.y) > y0 && Double(edge.lower.y) < y1 {
                active.append(edge)
                let lo = max(y0, Double(edge.lower.y)), hi = min(y1, Double(edge.upper.y))
                cuts.append(contentsOf: [lo, hi])
                if edge.slope != 0 {
                    let a = edge.x(at: lo), b = edge.x(at: hi)
                    let start = max(left, Int(ceil(min(a, b))))
                    let end = min(right, Int(floor(max(a, b))))
                    if start <= end {
                        for x in start...end {
                            let y = Double(edge.lower.y) + (Double(x) - Double(edge.lower.x)) / edge.slope
                            if y > lo && y < hi { cuts.append(y) }
                        }
                    }
                }
            }
            // Overlapping contours and self-intersections can change edge order
            // inside a pixel row. Split there before accumulating winding spans.
            for i in active.indices {
                let a = active[i]
                for j in (i + 1)..<active.count {
                    let b = active[j]
                    let slope = a.slope - b.slope
                    guard slope != 0 else { continue }
                    let lo = max(y0, Double(a.lower.y), Double(b.lower.y))
                    let hi = min(y1, Double(a.upper.y), Double(b.upper.y))
                    guard lo < hi else { continue }
                    let y = lo + (b.x(at: lo) - a.x(at: lo)) / slope
                    if y > lo && y < hi { cuts.append(y) }
                }
            }
            cuts.sort()
            for column in areas.indices { areas[column] = 0 }
            for band in 1..<cuts.count {
                let lo = cuts[band - 1], hi = cuts[band]
                let mid = lo + (hi - lo) * 0.5
                guard mid > lo && mid < hi else { continue }
                crossings.removeAll(keepingCapacity: true)
                for edge in active where mid >= Double(edge.lower.y) && mid < Double(edge.upper.y) {
                    crossings.append((edge.x(at: mid), edge.winding))
                }
                crossings.sort { $0.x < $1.x }
                var winding = 0
                var lastX = 0.0
                for crossing in crossings {
                    let x = crossing.x
                    if winding != 0 && x > lastX {
                        let first = max(left, Int(floor(lastX)))
                        let last = min(right - 1, Int(floor(x)))
                        if first <= last {
                            for column in first...last {
                                let length = min(x, Double(column + 1)) - max(lastX, Double(column))
                                areas[column - left] += length * (hi - lo)
                            }
                        }
                    }
                    winding += crossing.winding
                    lastX = x
                }
            }
            for column in 0..<width {
                pixels[row * width + column] = UInt8(min(max((areas[column] * 255).rounded(), 0), 255))
            }
        }
        return (Array(UnsafeBufferPointer(start: pixels, count: count)), info)
    }
}
