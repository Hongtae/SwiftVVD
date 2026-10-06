//
//  File: RBPathCurve.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation

protocol RBPathCurve {
    var start: SIMD2<Double> { get }
    var end: SIMD2<Double> { get }
    func split(_ t: Double) -> (Self, Self)
    func derivative(_ t: Double) -> SIMD2<Double>
    func index(_ distance: Double) -> Double
    func length() -> Double
    func transformed(_ matrix: SIMD4<Double>) -> Self
    func measuredLength(_ matrix: SIMD4<Double>) -> Double
    func emit(to consumer: any RBPathConsumer)
    var fusedDerivativeLength: Bool { get }
}

extension RBPathCurve {
    func measuredLength(_ matrix: SIMD4<Double>) -> Double { transformed(matrix).length() }
    var fusedDerivativeLength: Bool { true }
}

enum RBPathGeometry {
    typealias Point = SIMD2<Double>

    static func lengthSquared(_ p: Point) -> Double { p.x * p.x + p.y * p.y }
    static func length(_ p: Point) -> Double { sqrt(lengthSquared(p)) }
    static func fused(_ sum: Point, _ value: Point, _ factor: Double) -> Point {
        Point(sum.x.addingProduct(value.x, factor), sum.y.addingProduct(value.y, factor))
    }
    static func map(_ p: Point, _ m: SIMD4<Double>) -> Point {
        Point((m.x * p.x).addingProduct(m.z, p.y),
              (m.y * p.x).addingProduct(m.w, p.y))
    }
    static func intersection(_ a: Point, _ da: Point, _ b: Point, _ db: Point) -> Point? {
        let determinant = da.y * db.x - da.x * db.y
        if abs(determinant) < 0.0001 { return nil }
        let delta = b - a
        let t = (delta.y * db.x - delta.x * db.y) / determinant
        return fused(a, da, t)
    }
}

struct RBPathCubic: RBPathCurve {
    typealias Point = SIMD2<Double>
    let p0: Point
    let p1: Point
    let p2: Point
    let p3: Point
    let c: Point
    let b: Point
    let a: Point

    var start: Point { p0 }
    var end: Point { p3 }

    init(_ p0: Point, _ p1: Point, _ p2: Point, _ p3: Point) {
        let d = p1 - p0, e = p2 - p1
        self.init(p0, p1, p2, p3, c: d * 3, b: (e - d) * 3,
                  a: ((d - p2) - (e + e)) + p3)
    }

    private init(_ p0: Point, _ p1: Point, _ p2: Point, _ p3: Point,
                 c: Point, b: Point, a: Point) {
        self.p0 = p0
        self.p1 = p1
        self.p2 = p2
        self.p3 = p3
        self.c = c
        self.b = b
        self.a = a
    }

    func evaluate(_ t: Double) -> Point {
        let first = RBPathGeometry.fused(b, a, t)
        let second = RBPathGeometry.fused(c, first, t)
        return RBPathGeometry.fused(p0, second, t)
    }

    func derivative(_ t: Double) -> Point {
        if t == 0 {
            for p in [p1, p2] where RBPathGeometry.lengthSquared(p - p0) > 1e-8 { return p - p0 }
            return p3 - p0
        }
        if t == 1 {
            for p in [p2, p1] where RBPathGeometry.lengthSquared(p3 - p) > 1e-8 { return p3 - p }
            return p3 - p0
        }
        return RBPathGeometry.fused(c, RBPathGeometry.fused(a * (3 * t), b, 2), t)
    }

    func split(_ t: Double) -> (Self, Self) {
        let d = (p1 - p0) * t, x = p0 + d
        let y = RBPathGeometry.fused(p1, p2 - p1, t)
        let e = (y - x) * t, left2 = x + e
        let z = RBPathGeometry.fused(p2, p3 - p2, t)
        let right1 = RBPathGeometry.fused(y, z - y, t)
        let mid = RBPathGeometry.fused(left2, right1 - left2, t)
        let left = Self(p0, x, left2, mid, c: d * 3, b: (e - d) * 3,
                        a: ((d - left2) - (e + e)) + mid)
        let rd = right1 - mid, re = z - right1
        let right = Self(mid, right1, z, p3, c: rd * 3, b: (re - rd) * 3,
                         a: ((p3 - z) - (re + re)) + rd)
        return (left, right)
    }

    func inflectionPoints() -> (Double, Double) {
        var roots: [Double] = []
        for i in 0..<2 {
            if a[i] != 0 && ((b[i] < 0 && a[i] * 3 > -b[i]) ||
                            (b[i] > 0 && a[i] * 3 < -b[i])) {
                roots.append(-b[i] / (a[i] * 3))
            }
        }
        if roots.isEmpty { return (-1, -1) }
        if roots.count == 1 || abs(roots[0] - roots[1]) < 1e-6 { return (roots[0], -1) }
        return (min(roots[0], roots[1]), max(roots[0], roots[1]))
    }

    func isNear(_ point: Point, at t: Double, tolerance: Double) -> Bool {
        let d = p0 - point, limit = tolerance * tolerance
        func value(_ u: Double) -> Point {
            RBPathGeometry.fused(d, RBPathGeometry.fused(c, RBPathGeometry.fused(b, a, u), u), u)
        }
        func squared(_ u: Double) -> Double {
            let v = value(u)
            return (v.x * v.x).addingProduct(v.y, v.y)
        }
        let f0 = RBPathGeometry.lengthSquared(value(0))
        if f0 < limit { return true }
        let x = (c.x + d.x) + (b.x + a.x), y = (a.y + d.y) + (b.y + c.y)
        let f1 = (x * x).addingProduct(y, y)
        if f1 < limit { return true }
        let ft = RBPathGeometry.lengthSquared(value(t))
        if ft < limit { return true }
        if !(ft < f0 && ft < f1) { return false }
        let golden = Double(bitPattern: 0x3fe3c6ef372fe950)
        var x1: Double, x2: Double, y1: Double, y2: Double
        if t > 0.5 {
            x1 = t.addingProduct(-(1 - golden), t)
            x2 = t
            y1 = squared(x1)
            y2 = ft
            if y1 < limit { return true }
        } else {
            x1 = t
            x2 = t.addingProduct(1 - golden, 1 - t)
            y1 = ft
            y2 = squared(x2)
            if y2 < limit { return true }
        }
        var lo = 0.0, hi = 1.0
        while hi - lo > (x1 + x2) * 3e-8 {
            let current: Double
            if y2 < y1 {
                lo = x1
                x1 = x2
                y1 = y2
                x2 = hi.addingProduct(golden, x2 - hi)
                y2 = squared(x2)
                current = y2
            } else {
                hi = x2
                x2 = x1
                y2 = y1
                x1 = lo.addingProduct(golden, x1 - lo)
                y1 = squared(x1)
                current = y1
            }
            if current <= limit { return true }
        }
        return false
    }

    func transformed(_ matrix: SIMD4<Double>) -> Self {
        Self(RBPathGeometry.map(p0, matrix), RBPathGeometry.map(p1, matrix),
             RBPathGeometry.map(p2, matrix), RBPathGeometry.map(p3, matrix))
    }
    func length() -> Double { RBPathCubicIterator.length(self) }
    func index(_ distance: Double) -> Double { RBPathCubicIterator.index(self, distance: distance) }
    func emit(to consumer: any RBPathConsumer) { consumer.cubeto(p1, p2, p3) }
}

struct RBPathQuadratic: RBPathCurve {
    typealias Point = SIMD2<Double>
    let p0: Point
    let p1: Point
    let p2: Point
    let c: Point
    let b: Point
    var start: Point { p0 }
    var end: Point { p2 }

    init(_ p0: Point, _ p1: Point, _ p2: Point) {
        let delta = p1 - p0
        self.init(p0, p1, p2, c: delta + delta, b: p2 - (p1 + delta))
    }
    private init(_ p0: Point, _ p1: Point, _ p2: Point, c: Point, b: Point) {
        self.p0 = p0
        self.p1 = p1
        self.p2 = p2
        self.c = c
        self.b = b
    }
    var cubic: RBPathCubic {
        RBPathCubic(p0, RBPathGeometry.fused(p1, p0 - p1, 1.0 / 3.0),
                    RBPathGeometry.fused(p1, p2 - p1, 1.0 / 3.0), p2)
    }
    func derivative(_ t: Double) -> Point { RBPathGeometry.fused(c, b, t + t) }
    func split(_ t: Double) -> (Self, Self) {
        let d = (p1 - p0) * t, x = d + p0
        let y = RBPathGeometry.fused(p1, p2 - p1, t)
        let e = (y - x) * t, mid = e + x
        let d2 = y - mid
        return (Self(p0, x, mid, c: d + d, b: e - d),
                Self(mid, y, p2, c: d2 + d2, b: p2 - (y + d2)))
    }
    func transformed(_ matrix: SIMD4<Double>) -> Self {
        Self(RBPathGeometry.map(p0, matrix), RBPathGeometry.map(p1, matrix),
             RBPathGeometry.map(p2, matrix))
    }
    func length() -> Double { cubic.length() }
    func index(_ distance: Double) -> Double { cubic.index(distance) }
    func emit(to consumer: any RBPathConsumer) { consumer.quadto(p1, p2) }
}

struct RBPathLineSegment: RBPathCurve {
    let start: SIMD2<Double>
    let end: SIMD2<Double>
    var fusedDerivativeLength: Bool { false }
    func derivative(_ t: Double) -> SIMD2<Double> { end - start }
    func split(_ t: Double) -> (Self, Self) {
        let mid = RBPathGeometry.fused(start, end - start, t)
        return (Self(start: start, end: mid), Self(start: mid, end: end))
    }
    func transformed(_ matrix: SIMD4<Double>) -> Self {
        Self(start: RBPathGeometry.map(start, matrix), end: RBPathGeometry.map(end, matrix))
    }
    func measuredLength(_ m: SIMD4<Double>) -> Double {
        let d = end - start
        let transformed = SIMD2((m.z * d.y).addingProduct(m.x, d.x),
                                (m.w * d.y).addingProduct(m.y, d.x))
        return RBPathGeometry.length(transformed)
    }
    func length() -> Double { RBPathGeometry.length(end - start) }
    func index(_ distance: Double) -> Double {
        if distance <= 0 { return 0 }
        let length = length()
        return distance < length ? distance / length : 1
    }
    func emit(to consumer: any RBPathConsumer) { consumer.lineto(end) }
}

private struct RBPathCubicIterator {
    var point: SIMD2<Double>
    var delta: SIMD2<Double>
    var delta2: SIMD2<Double>
    let delta3: SIMD2<Double>

    static func count(_ curve: RBPathCubic) -> Int {
        let a = (curve.p0 - (curve.p1 + curve.p1)) + curve.p2
        let b = (curve.p1 - (curve.p2 + curve.p2)) + curve.p3
        let magnitude = SIMD2(max(abs(a.x), abs(b.x)), max(abs(a.y), abs(b.y)))
        let count = sqrt(sqrt(RBPathGeometry.lengthSquared(magnitude))) * sqrt(0.75 / 0.5)
        if !count.isFinite { return 0 }
        let rounded = ceil(count)
        if rounded < 1 { return curve.p0 == curve.p3 ? 0 : 1 }
        return Int(min(rounded, 1024))
    }

    init(_ curve: RBPathCubic, count: Int) {
        let c = (curve.p1 - curve.p0) * 3
        let b = RBPathGeometry.fused(-c, curve.p2 - curve.p1, 3)
        let a = curve.p3 - ((curve.p0 + c) + b)
        let h = Float(1) / Float(count), h2 = h * h
        let h3 = h2 * h
        delta3 = (a * 6) * Double(h3)
        let scaledB = b * Double(h2)
        delta2 = RBPathGeometry.fused(delta3, scaledB, 2)
        delta = RBPathGeometry.fused(RBPathGeometry.fused(scaledB, c, Double(h)), a, Double(h3))
        point = curve.p0
    }
    mutating func advance() {
        point += delta
        delta = delta2 + delta
        delta2 = delta3 + delta2
    }
    static func length(_ curve: RBPathCubic) -> Double {
        let n = count(curve)
        if n < 1 { return 0 }
        var iterator = Self(curve, count: n), total = 0.0
        for _ in 0..<n {
            total = RBPathGeometry.length(iterator.delta) + total
            iterator.advance()
        }
        return total
    }
    static func index(_ curve: RBPathCubic, distance: Double) -> Double {
        if distance <= 0 { return 0 }
        let n = count(curve)
        if n < 1 { return 1 }
        var iterator = Self(curve, count: n), total = 0.0
        for i in 0..<n {
            let length = RBPathGeometry.length(iterator.delta), next = length + total
            if distance < next { return (Double(i) + (distance - total) / length) / Double(n) }
            iterator.advance()
            total = next
        }
        return 1
    }
}
