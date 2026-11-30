//
//  File: RBPathBounds.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation

struct RBPathShapeBounds {
    let rect: CGRect

    init?(_ data: Path.PathData) {
        guard let result = RBPath.withStorage(data, { Self.bounds($0, transform: .identity) }) else { return nil }
        rect = result
    }

    private static func bounds(_ path: RBPath, transform: AffineTransform) -> CGRect? {
        guard let command = path.singleCommand else { return nil }
        switch command {
        case .pushAffine(let matrix):
            return bounds(path.nested(), transform: concatenate(matrix, transform))
        case .pushStroke(let stroke):
            let consumer = RBPathFixedWidthLineBounds(width: Float(stroke.width), cap: stroke.cap,
                                                      join: stroke.join, miterLimit: Float(stroke.miterLimit))
            let destination: any RBPathConsumer
            if transform.isIdentity {
                destination = consumer
            } else {
                let matrix = CGAffineTransform(a: transform.a, b: transform.b,
                                               c: transform.c, d: transform.d,
                                               tx: transform.tx, ty: transform.ty)
                destination = RBPathAffineTransformer(matrix: matrix, destination: consumer)
            }
            path.nested().map(to: destination)
            return consumer.rect
        case let .primitive(_, arguments, matrix):
            let transform = concatenate(matrix ?? .identity, transform)
            let rect = CGRect(x: arguments[0], y: arguments[1], width: arguments[2], height: arguments[3])
            return transform.isIdentity ? rect : rect.applying(transform)
        default:
            return nil
        }
    }

    private static func concatenate(_ first: CGAffineTransform, _ second: AffineTransform) -> AffineTransform {
        let a = Double(first.a), b = Double(first.b)
        let c = Double(first.c), d = Double(first.d)
        let tx = Double(first.tx), ty = Double(first.ty)
        let x = Double(second.a), y = Double(second.b)
        let z = Double(second.c), w = Double(second.d)
        return AffineTransform(
            a: (x * a).addingProduct(z, b), b: (y * a).addingProduct(w, b),
            c: (x * c).addingProduct(z, d), d: (y * c).addingProduct(w, d),
            tx: Double(second.tx).addingProduct(z, ty).addingProduct(x, tx),
            ty: Double(second.ty).addingProduct(w, ty).addingProduct(y, tx))
    }
}

struct RBPathBoundingRect {
    typealias Point = SIMD2<Float>

    private var lower = Point(repeating: .infinity)
    private var upper = Point(repeating: -.infinity)
    private var current: Point?

    mutating func append(_ element: Path.Element) {
        func point(_ value: CGPoint) -> Point {
            Point(Float(value.x), Float(value.y))
        }
        var bounds: (Point, Point)
        switch element {
        case let .move(value), let .line(value):
            let end = point(value)
            bounds = (end, end)
            current = end
        case let .quadCurve(value, control):
            let end = point(value)
            guard let start = current else { return }
            let control = point(control)
            bounds = (Self.minimum(start, end), Self.maximum(start, end))
            if control.x < bounds.0.x || control.x > bounds.1.x
                || control.y < bounds.0.y || control.y > bounds.1.y {
                bounds = Self.quadratic(start, control, end)
            }
            current = end
        case let .curve(value, control1, control2):
            let end = point(value)
            guard let start = current else { return }
            let first = point(control1)
            let second = point(control2)
            bounds = (Self.minimum(start, end), Self.maximum(start, end))
            if first.x < bounds.0.x || first.x > bounds.1.x
                || first.y < bounds.0.y || first.y > bounds.1.y
                || second.x < bounds.0.x || second.x > bounds.1.x
                || second.y < bounds.0.y || second.y > bounds.1.y {
                bounds = Self.cubic(start, first, second, end)
            }
            current = end
        case .closeSubpath:
            // Closing does not reset the bounds consumer's current point.
            return
        }
        lower = Self.minimum(lower, bounds.0)
        upper = Self.maximum(upper, bounds.1)
    }

    var rect: CGRect {
        guard lower.x.isFinite else { return .null }
        guard upper.x >= lower.x, upper.y >= lower.y else { return .zero }
        var extent = upper - lower
        for axis in 0..<2 where lower[axis] + extent[axis] < upper[axis] {
            extent[axis] = Float(bitPattern: extent[axis].bitPattern + 1)
        }
        // Preserve finite-width arithmetic through the outward rounding
        // step before widening the public rectangle.
        return CGRect(x: Double(lower.x), y: Double(lower.y),
                      width: Double(extent.x), height: Double(extent.y))
    }

    private static func minimum(_ a: Float, _ b: Float) -> Float {
        if a.isNaN { return b }
        if b.isNaN { return a }
        if a == 0 && b == 0 { return Float(bitPattern: a.bitPattern | b.bitPattern) }
        return min(a, b)
    }

    private static func maximum(_ a: Float, _ b: Float) -> Float {
        if a.isNaN { return b }
        if b.isNaN { return a }
        if a == 0 && b == 0 { return Float(bitPattern: a.bitPattern & b.bitPattern) }
        return max(a, b)
    }

    private static func minimum(_ a: Point, _ b: Point) -> Point {
        Point(minimum(a.x, b.x), minimum(a.y, b.y))
    }

    private static func maximum(_ a: Point, _ b: Point) -> Point {
        Point(maximum(a.x, b.x), maximum(a.y, b.y))
    }

    private static func fused(_ sum: Point, _ a: Point, _ b: Point) -> Point {
        Point(sum.x.addingProduct(a.x, b.x), sum.y.addingProduct(a.y, b.y))
    }

    private static func estimate(_ input: Float) -> Float {
        let bits = input.bitPattern
        let sign = bits & 0x80000000
        let magnitude = bits & 0x7fffffff
        if magnitude == 0 { return Float(bitPattern: sign | 0x7f800000) }
        if magnitude == 0x7f800000 { return Float(bitPattern: sign) }
        // Negative-discriminant lanes produce an internal NaN before their
        // invalid roots are replaced by -1.
        if magnitude > 0x7f800000 { return .nan }
        var exponent = Int(magnitude >> 23)
        var fraction = magnitude & 0x7fffff
        if exponent == 0 && fraction < 0x200000 {
            return Float(bitPattern: sign | 0x7f800000)
        }
        if exponent == 0 {
            let shift = fraction < 0x400000 ? 2 : 1
            fraction = (fraction << shift) & 0x7fffff
            exponent = 1 - shift
        }
        let bucket = 256 + (fraction >> 15)
        let significand = (262144 + bucket) / (2 * bucket + 1)
        let resultExponent = 253 - exponent
        let result = resultExponent > 0
            ? UInt32(resultExponent) << 23 | (significand - 256) << 15
            : (significand << 15) >> (1 - resultExponent)
        return Float(bitPattern: sign | result)
    }

    private static func step(_ input: Float, _ reciprocal: Float) -> Float {
        if (input == 0 && reciprocal.isInfinite) || (input.isInfinite && reciprocal == 0) {
            return 2
        }
        return Float(2).addingProduct(-input, reciprocal)
    }

    private static func quotient(_ numerator: Float, _ denominator: Float) -> Float {
        let initial = estimate(denominator)
        let first = initial * step(denominator, initial)
        let secondStep = step(denominator, first)
        // The numerator multiplication is rounded before the second step.
        return (numerator * first) * secondStep
    }

    private static func quotient(_ numerator: Point, _ denominator: Point) -> Point {
        Point(quotient(numerator.x, denominator.x), quotient(numerator.y, denominator.y))
    }

    private static let low = Float(bitPattern: 0x358637bd)
    private static let high = Float(bitPattern: 0x3f7fffef)

    private static func quadratic(_ p0: Point, _ p1: Point, _ p2: Point) -> (Point, Point) {
        var lo = minimum(p0, p2)
        var hi = maximum(p0, p2)
        let twiceControl = p1 + p1
        let denominator = (p2 - twiceControl) + p0
        if denominator.x == 0 && denominator.y == 0 { return (lo, hi) }
        var t = quotient(p0 - p1, denominator)
        for axis in 0..<2 {
            if denominator[axis] == 0 { t[axis] = -1 }
            if t[axis] < low { t[axis] = 2 }
        }
        let valid = [t.x > low && t.x < high, t.y > low && t.y < high]
        if valid.contains(true) {
            let u = Point(repeating: 1) - t
            let partial = fused(t * twiceControl, p0, u)
            let value = fused((t * t) * p2, u, partial)
            for axis in 0..<2 where valid[axis] {
                lo[axis] = minimum(lo[axis], value[axis])
                hi[axis] = maximum(hi[axis], value[axis])
            }
        }
        return (lo, hi)
    }

    static func cubic(_ p0: Point, _ p1: Point, _ p2: Point, _ p3: Point) -> (Point, Point) {
        var lo = minimum(p0, p3)
        var hi = maximum(p0, p3)
        let negativeThree = Point(repeating: -3)
        let a = fused(p3 - fused(p0, negativeThree, p1), negativeThree, p2)
        let halfB = (p0 - (p1 + p1)) + p2
        var b = halfB + halfB
        let c = p1 - p0
        let discriminant = fused((c * -4) * a, b, b)
        if discriminant.x < 0 && discriminant.y < 0 { return (lo, hi) }
        let sign = Point(Float(bitPattern: (b.x.bitPattern & 0x80000000) | 0x3f800000),
                         Float(bitPattern: (b.y.bitPattern & 0x80000000) | 0x3f800000))
        b = fused(b, sign, Point(discriminant.x.squareRoot(), discriminant.y.squareRoot())) * -0.5
        var first = quotient(b, a)
        var second = quotient(c, b)
        for axis in 0..<2 {
            if a[axis] == 0 || discriminant[axis] < 0 { first[axis] = -1 }
            if b[axis] == 0 || discriminant[axis] < 0 { second[axis] = -1 }
        }
        let sortedFirst = minimum(first, second)
        second = maximum(first, second)
        first = sortedFirst
        var replaced = [false, false]
        for axis in 0..<2 where first[axis] < low {
            first[axis] = second[axis]
            replaced[axis] = true
        }
        let valid = [first.x > low && first.x < high, first.y > low && first.y < high]
        guard valid.contains(true) else { return (lo, hi) }
        for axis in 0..<2 where replaced[axis] { second[axis] = 2 }
        func evaluate(_ t: Point, _ u: Point) -> Point {
            let start = (u * u) * p0
            let middle = fused(t * p2, p1, u)
            let partial = fused(start, middle, t * 3)
            let end = (t * p3) * (t * t)
            return fused(end, u, partial)
        }
        let value = evaluate(first, Point(repeating: 1) - first)
        for axis in 0..<2 where valid[axis] {
            lo[axis] = minimum(lo[axis], value[axis])
            hi[axis] = maximum(hi[axis], value[axis])
        }
        let u = Point(repeating: 1) - second
        if u.x > low || u.y > low {
            let value = evaluate(second, u)
            for axis in 0..<2 where u[axis] > low {
                lo[axis] = minimum(lo[axis], value[axis])
                hi[axis] = maximum(hi[axis], value[axis])
            }
        }
        return (lo, hi)
    }

}

private typealias Point = SIMD2<Float>

private func minimum(_ a: Float, _ b: Float) -> Float {
    if a.isNaN { return b }
    if b.isNaN { return a }
    if a == 0 && b == 0 { return Float(bitPattern: a.bitPattern | b.bitPattern) }
    return min(a, b)
}

private func maximum(_ a: Float, _ b: Float) -> Float {
    if a.isNaN { return b }
    if b.isNaN { return a }
    if a == 0 && b == 0 { return Float(bitPattern: a.bitPattern & b.bitPattern) }
    return max(a, b)
}

private func minimum(_ a: Point, _ b: Point) -> Point {
    Point(minimum(a.x, b.x), minimum(a.y, b.y))
}

private func maximum(_ a: Point, _ b: Point) -> Point {
    Point(maximum(a.x, b.x), maximum(a.y, b.y))
}

private func fused(_ sum: Point, _ a: Point, _ b: Point) -> Point {
    Point(sum.x.addingProduct(a.x, b.x), sum.y.addingProduct(a.y, b.y))
}

private func reciprocalRoot(_ value: Float) -> Float {
    guard value > 0, value.isFinite else { return 1 / value.squareRoot() }
    var exponent = Int(value.bitPattern >> 23)
    var fraction = value.bitPattern & 0x7fffff
    if exponent == 0 {
        while fraction & 0x400000 == 0 {
            fraction <<= 1
            exponent -= 1
        }
        fraction = (fraction & 0x3fffff) << 1
    }
    let midpoint = exponent & 1 != 0
        ? (128 + Int(fraction >> 16)) * 2 + 1
        : ((256 + Int(fraction >> 15)) & ~1) * 2 + 2
    let significand = Int((8192 / sqrt(Double(midpoint))).rounded())
    var result = Float(bitPattern: UInt32((380 - exponent) / 2) << 23 |
                       UInt32(significand - 256) << 15)
    for _ in 0..<2 {
        let square = result * result
        result *= Float(3).addingProduct(-value, square) * 0.5
    }
    return result
}

private func norm(_ p: Point) -> Point {
    if p == .zero { return p }
    let square = p * p
    return p * reciprocalRoot(square.x + square.y)
}
private func perpendicular(_ p: Point) -> Point { Point(-p.y, p.x) }
private func absolute(_ p: Point) -> Point { Point(abs(p.x), abs(p.y)) }

private struct RBPathLineBounds {
    let cap: UInt8
    let join: UInt8
    let miter: Float
    private var lo = Point(repeating: .infinity)
    private var hi = Point(repeating: -.infinity)
    private var current = Point.zero
    private var start = Point.zero
    private var first = Point.zero
    private var last = Point.zero
    private var width: Float = 0
    private var initialWidth: Float = 0
    private var needsMove: UInt8 = 1
    private var maxWidth: Float = 0

    init(cap: CGLineCap, join: CGLineJoin, miterLimit: Float) {
        self.cap = cap == .butt ? 2 : cap == .square ? 1 : 0
        self.join = join == .miter ? 0 : join == .round ? 1 : 2
        miter = miterLimit * miterLimit
    }
    mutating func addPoint(_ p: Point, _ r: Point) {
        var a = p - r, b = p + r
        for axis in 0..<2 where r[axis] > 0 {
            if !(a[axis] < p[axis]) { a[axis] = a[axis].nextDown }
            if !(b[axis] > p[axis]) { b[axis] = b[axis].nextUp }
        }
        lo = minimum(lo, a)
        hi = maximum(hi, b)
    }
    mutating func addCap(_ p: Point, _ w: Float, _ direction: Point, _ end: Bool) {
        if cap == 0 {
            addPoint(p, Point(repeating: w))
            return
        }
        let n = norm(end ? direction : -direction)
        let q = cap == 1 ? fused(p, n, Point(repeating: w)) : p
        precondition(cap == 1 || cap == 2)
        addPoint(q, absolute(perpendicular(n) * w))
    }
    mutating func addJoin(_ p: Point, _ w: Float, _ incoming: Point, _ outgoing: Point) {
        if join == 2 {
            addPoint(p, absolute(perpendicular(norm(incoming)) * w))
            addPoint(p, absolute(perpendicular(norm(outgoing)) * w))
            return
        }
        if join == 0 {
            let a = norm(incoming), b = norm(outgoing)
            let product = a * b
            let d = product.x + product.y
            if d < Float(bitPattern: 0x3f7d70a4), abs(d) > Float(bitPattern: 0x3727c5ac),
               miter * (d + 1) >= 2 {
                let length = (w * Float(bitPattern: 0x3fb504f3)) * reciprocalRoot(d + 1)
                // The bisector normalization intentionally has no zero-input guard.
                let sum = a + b, squared = sum * sum
                let normal = sum * reciprocalRoot(squared.x + squared.y)
                let offset = perpendicular(normal) * length
                let x = p - offset, y = p + offset
                lo = minimum(lo, minimum(x, y))
                hi = maximum(hi, maximum(x, y))
            }
        }
        addPoint(p, Point(repeating: w))
    }
    mutating func end() {
        if needsMove == 0 {
            addCap(start, initialWidth, first, false)
            addCap(current, width, last, true)
        }
    }
    mutating func move(_ p: Point, _ w: Float) {
        end()
        needsMove = 1
        current = p
        start = p
        width = w
        initialWidth = w
        if maxWidth < w { maxWidth = w }
    }
    mutating func line(_ p: Point, _ w: Float) {
        let delta = p - current
        if needsMove == 1 {
            first = delta
            needsMove = 0
        }
        else { addJoin(current, width, last, delta) }
        current = p
        width = w
        last = delta
        if maxWidth < w { maxWidth = w }
    }
    mutating func close() {
        if needsMove != 0 { return }
        let delta = start - current
        addJoin(current, width, last, delta)
        current = start
        width = initialWidth
        last = delta
        if maxWidth < initialWidth { maxWidth = initialWidth }
        addJoin(start, initialWidth, delta, first)
        needsMove = 1
    }
    mutating func curve(_ a: Point, _ b: Point, _ p: Point, _ w: Float) {
        func tangent(_ first: Point, _ second: Point, _ fallback: Point) -> Point {
            let square = first * first
            if square.x + square.y >= Float(bitPattern: 0x3727c5ac) { return first }
            let next = second * second
            return next.x + next.y >= Float(bitPattern: 0x3727c5ac) ? second : fallback
        }
        let incoming = tangent(a - current, b - current, p - current)
        let outgoing = tangent(p - b, p - a, p - current)
        if needsMove == 1 {
            first = incoming
            needsMove = 0
        }
        else { addJoin(current, width, last, incoming) }
        var lower = minimum(current, p), upper = maximum(current, p)
        if a.x < lower.x || a.y < lower.y || b.x < lower.x || b.y < lower.y ||
           a.x > upper.x || a.y > upper.y || b.x > upper.x || b.y > upper.y {
            (lower, upper) = RBPathBoundingRect.cubic(current, a, b, p)
        }
        let extent = Point(repeating: width < w ? w : width)
        lo = minimum(lo, lower - extent)
        hi = maximum(hi, upper + extent)
        current = p
        width = w
        last = outgoing
        if maxWidth < w { maxWidth = w }
    }
    mutating func quad(_ c: Point, _ p: Point, _ w: Float) {
        let twice = c + c
        let third = Float(bitPattern: 0x3eaaaaab)
        curve((current + twice) * third, (p + twice) * third, p, w)
    }
    var coverageBounds: RBRect { RBRect(lower: lo, upper: hi) }

    var rect: CGRect {
        guard hi.x > lo.x, hi.y > lo.y else { return .null }
        var size = hi - lo
        for axis in 0..<2 where lo[axis] + size[axis] < hi[axis] {
            size[axis] = size[axis].nextUp
        }
        return CGRect(x: Double(lo.x), y: Double(lo.y),
                      width: Double(size.x), height: Double(size.y))
    }
}

final class RBPathFixedWidthLineBounds: RBPathConsumer {
    private let halfWidth: Float
    private var bounds: RBPathLineBounds

    init(width: Float, cap: CGLineCap, join: CGLineJoin, miterLimit: Float) {
        halfWidth = width * 0.5
        bounds = RBPathLineBounds(cap: cap, join: join, miterLimit: miterLimit)
    }
    private func point(_ p: SIMD2<Double>) -> SIMD2<Float> { SIMD2(Float(p.x), Float(p.y)) }
    var rect: CGRect { bounds.rect }
    var coverageBounds: RBRect { bounds.coverageBounds }
    func endpath() { bounds.end() }
    func closepath() { bounds.close() }
    func moveto(_ p: SIMD2<Double>) { bounds.move(point(p), halfWidth) }
    func lineto(_ p: SIMD2<Double>) { bounds.line(point(p), halfWidth) }
    func quadto(_ c: SIMD2<Double>, _ p: SIMD2<Double>) { bounds.quad(point(c), point(p), halfWidth) }
    func cubeto(_ a: SIMD2<Double>, _ b: SIMD2<Double>, _ p: SIMD2<Double>) {
        bounds.curve(point(a), point(b), point(p), halfWidth)
    }
}
