//
//  File: GlyphOutlineDilation.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation

struct GlyphOutlineDilation {
    typealias Element = GlyphOutlineSource.Element
    private let amount: SIMD2<Float>
    private var current = SIMD2<Float>.zero
    private var start = SIMD2<Float>.zero
    private var closed = true
    private var output: [Element] = []

    init(amount: SIMD2<Double>) { self.amount = SIMD2<Float>(amount) }

    mutating func apply(_ path: [Element]) -> [Element] {
        for element in path {
            switch element {
            case .move(let p):
                close()
                current = SIMD2(Float(p.x), Float(p.y))
                start = current
            case .line(let p): leaf([p])
            case .quad(let p, let c):
                let x = Float((c.x + c.x) / 3)
                let y = Float((c.y + c.y) / 3)
                cube([CGPoint(x: Double(current.x / 3 + x), y: Double(current.y / 3 + y)),
                      CGPoint(x: p.x / 3 + Double(x), y: p.y / 3 + Double(y)), p])
            case .cubic(let p, let a, let b): cube([a, b, p])
            case .close: close()
            }
        }
        close()
        return output
    }

    private mutating func close() {
        if !closed {
            leaf([CGPoint(x: Double(start.x), y: Double(start.y))])
            output.append(.close)
            closed = true
        }
    }

    private mutating func leaf(_ points: [CGPoint]) {
        let end = points.last!
        let dx = Float(end.x - Double(current.x))
        let dy = Float(end.y - Double(current.y))
        let ox: Float = dy < 0 ? -amount.x : dy > 0 ? amount.x : 0
        let oy: Float = dx < 0 ? amount.y : dx > 0 ? -amount.y : 0
        let p = CGPoint(x: Double((current.x + ox) + 0),
                        y: Double((current.y + oy) + amount.y))
        output.append(closed ? .move(p) : .line(p))
        closed = false
        let shifted = points.map {
            CGPoint(x: ($0.x + Double(ox)) + 0,
                    y: ($0.y + Double(oy)) + Double(amount.y))
        }
        if shifted.count == 1 { output.append(.line(shifted[0])) }
        else { output.append(.cubic(shifted[2], shifted[0], shifted[1])) }
        current = SIMD2(Float(end.x), Float(end.y))
    }

    // Split at X extrema, then Y extrema. Each monotonic piece receives its
    // directional offset, and the next piece starts from stored Float state.
    private mutating func cube(_ points: [CGPoint], axis: Int = 0) {
        if axis == 2 {
            leaf(points)
            return
        }
        let start = CGPoint(x: Double(current.x), y: Double(current.y))
        func coordinate(_ p: CGPoint) -> Double { axis == 0 ? p.x : p.y }
        let roots = Self.roots(coordinate(start), coordinate(points[0]),
                               coordinate(points[1]), coordinate(points[2]))
        guard let first = roots.first else {
            cube(points, axis: axis + 1)
            return
        }
        var (left, right) = Self.split(start, points, at: first)
        cube(left, axis: axis + 1)
        if roots.count == 2 {
            (left, right) = Self.split(left[2], right, at: (roots[1] - first) / (1 - first))
            cube(left, axis: axis + 1)
        }
        cube(right, axis: axis + 1)
    }

    private static func roots(_ p0: Double, _ p1: Double,
                              _ p2: Double, _ p3: Double) -> [Double] {
        let discriminant = (p1 * (p1 - p2)).addingProduct(p2, p2 - p0)
            .addingProduct(p3, p0 - p1)
        if discriminant < 0 { return [] }
        let a = (p3 - p0).addingProduct(p1 - p2, 3)
        let b = (p2 + p0).addingProduct(p1, -2)
        var first: Double
        var second: Double
        if a == 0 {
            if b == 0 { return [] }
            first = (0.5 * (p0 - p1)) / b
            second = 2
        } else if b == 0 && discriminant == 0 {
            first = 0
            second = 0
        } else {
            let q = -b.addingProduct(b < 0 ? -1 : 1, sqrt(discriminant))
            let r0 = q / a
            let r1 = (p1 - p0) / q
            first = min(r0, r1)
            second = max(r0, r1)
        }
        if first < 1e-10 {
            first = second
            second = 2
        }
        if first < 1e-10 || first > 0.9999999999 { return [] }
        return 1 - second >= 1e-10 ? [first, second] : [first]
    }

    private static func split(_ p0: CGPoint, _ p: [CGPoint], at t: Double) -> ([CGPoint], [CGPoint]) {
        func axis(_ p0: Double, _ p1: Double, _ p2: Double, _ p3: Double) -> ([Double], [Double]) {
            let a = p1 - p0
            let b = p2 - p1
            let c = p3 - p2
            let second = p2 + p0.addingProduct(p1, -2)
            let left1 = p0.addingProduct(a, t)
            let left2 = p0.addingProduct((second * t).addingProduct(a, 2), t)
            let third = p3.addingProduct(b, -3) - p0
            let term = (third * t).addingProduct(second, 3)
            let endpoint = p0.addingProduct((t * term).addingProduct(a, 3), t)
            let u = 1 - t
            let reverseSecond = p1 + p3.addingProduct(p2, -2)
            let right1 = p3.addingProduct((reverseSecond * u).addingProduct(c, -2), u)
            let right2 = p3.addingProduct(-c, u)
            return ([left1, left2, endpoint], [right1, right2, p3])
        }
        let (x, rx) = axis(p0.x, p[0].x, p[1].x, p[2].x)
        let (y, ry) = axis(p0.y, p[0].y, p[1].y, p[2].y)
        return ((0..<3).map { CGPoint(x: x[$0], y: y[$0]) },
                (0..<3).map { CGPoint(x: rx[$0], y: ry[$0]) })
    }
}
