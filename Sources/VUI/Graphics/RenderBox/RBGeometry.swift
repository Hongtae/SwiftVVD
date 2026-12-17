//
//  File: RBGeometry.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation

enum RBFloatMath {
    // Bounds ignore one NaN and order negative zero before positive zero.
    // Library min/max can select either operand when both compare equal.
    static func minimum(_ a: Float, _ b: Float) -> Float {
        if a.isNaN { return b }
        if b.isNaN { return a }
        if a == 0 && b == 0 { return Float(bitPattern: a.bitPattern | b.bitPattern) }
        return min(a, b)
    }

    static func maximum(_ a: Float, _ b: Float) -> Float {
        if a.isNaN { return b }
        if b.isNaN { return a }
        if a == 0 && b == 0 { return Float(bitPattern: a.bitPattern & b.bitPattern) }
        return max(a, b)
    }

    static func minimum(_ a: SIMD2<Float>, _ b: SIMD2<Float>) -> SIMD2<Float> {
        SIMD2<Float>(minimum(a.x, b.x), minimum(a.y, b.y))
    }

    static func maximum(_ a: SIMD2<Float>, _ b: SIMD2<Float>) -> SIMD2<Float> {
        SIMD2<Float>(maximum(a.x, b.x), maximum(a.y, b.y))
    }

    static func reciprocalRoot(_ value: Float, steps: Int = 2) -> Float {
        if value == 0 { return .infinity }
        if value == .infinity { return 0 }
        guard value > 0 && value.isFinite else { return .nan }
        return refinedInverseLength(value, steps: steps)
    }

    // Gradients use ordinary division for non-normal inputs. Stroke and
    // path subdivision also refine positive subnormal lengths.
    static func gradientInverseLength(_ squared: Float) -> Float {
        guard squared.isNormal, squared > 0 else { return 1 / squared.squareRoot() }
        return refinedInverseLength(squared, steps: 2)
    }

    // Retain the quantized seed and separately rounded square. Exact sqrt
    // can shift cap endpoints, subdivision counts and periodic seams.
    static func refinedInverseLength(_ value: Float, steps: Int) -> Float {
        precondition(value > 0 && value.isFinite)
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
        for _ in 0..<steps {
            let square = result * result
            result *= Float(3).addingProduct(-value, square) * 0.5
        }
        return result
    }

    // Keep the estimate's sign for signed geometry extents, including zero
    // and infinity, before the two fused reciprocal corrections.
    static func reciprocal(_ value: Float) -> Float {
        if value.sign == .minus { return -reciprocal(-value) }
        if value == 0 { return .infinity }
        if value == .infinity { return 0 }
        let bits = value.bitPattern
        var exponent = Int(bits >> 23)
        var fraction = bits & 0x7fffff
        let estimate: Float
        if exponent == 0 && fraction < 0x200000 {
            estimate = .infinity
        } else {
            if exponent == 0 {
                let shift = fraction < 0x400000 ? 2 : 1
                fraction = (fraction << shift) & 0x7fffff
                exponent = 1 - shift
            }
            // Round the reciprocal of the significand bucket's midpoint.
            let bucket = 256 + (fraction >> 15)
            let significand = (262144 + bucket) / (2 * bucket + 1)
            let resultExponent = 253 - exponent
            let result = resultExponent > 0
                ? UInt32(resultExponent) << 23 | (significand - 256) << 15
                : (significand << 15) >> (1 - resultExponent)
            estimate = Float(bitPattern: result)
        }
        // Each correction is fused; the following multiplication rounds
        // separately. A division or an unfused correction changes coverage.
        let first = estimate * Float(2).addingProduct(-value, estimate)
        return first * Float(2).addingProduct(-value, first)
    }
}

struct RBRect: Equatable {
    var origin: SIMD2<Float>
    var size: SIMD2<Float>

    var cgRect: CGRect {
        CGRect(x: CGFloat(origin.x), y: CGFloat(origin.y),
               width: CGFloat(size.x), height: CGFloat(size.y))
    }

    init(_ rect: CGRect) {
        origin = SIMD2(Float(rect.origin.x), Float(rect.origin.y))
        size = SIMD2(Float(rect.size.width), Float(rect.size.height))
    }

    init(origin: SIMD2<Float>, size: SIMD2<Float>) {
        self.origin = origin
        self.size = size
    }

    static var infinite: Self {
        Self(origin: SIMD2(repeating: Float(bitPattern: 0xfeffffff)),
             size: SIMD2(repeating: .greatestFiniteMagnitude))
    }

    var isEmpty: Bool { size.x == 0 || size.y == 0 }

    mutating func outset(by margin: SIMD2<Float>) {
        // Preserve each unbounded lane independently, including after a move
        // into a nearly singular coordinate basis.
        for axis in 0..<2 where size[axis] < .greatestFiniteMagnitude {
            origin[axis] -= margin[axis]
            size[axis] = size[axis].addingProduct(2, margin[axis])
        }
    }

    var isIntegral: Bool {
        let end = origin + size
        return [origin.x, origin.y, end.x, end.y].allSatisfy {
            $0.isFinite && abs($0 - floor($0)) <= Float(0.005)
        }
    }

    mutating func formUnion(_ other: Self) {
        if other.isEmpty { return }
        if isEmpty {
            self = other
            return
        }
        let first = standardized, second = other.standardized
        let lower = SIMD2(fminf(first.origin.x, second.origin.x),
                          fminf(first.origin.y, second.origin.y))
        let firstEnd = first.origin + first.size
        let secondEnd = second.origin + second.size
        let upper = SIMD2(fmaxf(firstEnd.x, secondEnd.x),
                          fmaxf(firstEnd.y, secondEnd.y))
        self = Self(lower: lower, upper: upper)
    }

    mutating func intersect(_ other: Self) {
        if isEmpty { return }
        if other.isEmpty {
            self = other
            return
        }
        let first = standardized, second = other.standardized
        let lower = SIMD2(fmaxf(first.origin.x, second.origin.x),
                          fmaxf(first.origin.y, second.origin.y))
        let firstEnd = first.origin + first.size
        let secondEnd = second.origin + second.size
        let upper = SIMD2(fminf(firstEnd.x, secondEnd.x), fminf(firstEnd.y, secondEnd.y))
        guard upper.x > lower.x, upper.y > lower.y else {
            self = Self(.zero)
            return
        }
        var extent = upper - lower
        if extent.x == .infinity || extent.y == .infinity || extent.x.isNaN || extent.y.isNaN {
            self = .infinite
            return
        }
        if lower.x + extent.x > upper.x { extent.x = extent.x.nextDown }
        if lower.y + extent.y > upper.y { extent.y = extent.y.nextDown }
        self = Self(origin: lower, size: extent)
    }

    var standardized: Self {
        Self(origin: SIMD2(size.x < 0 ? origin.x + size.x : origin.x,
                           size.y < 0 ? origin.y + size.y : origin.y),
             size: SIMD2(abs(size.x), abs(size.y)))
    }

    func intersects(_ other: Self) -> Bool {
        if isEmpty || other.isEmpty { return false }
        let first = standardized, second = other.standardized
        let upper = SIMD2(fminf(first.origin.x + first.size.x, second.origin.x + second.size.x),
                          fminf(first.origin.y + first.size.y, second.origin.y + second.size.y))
        let lower = SIMD2(fmaxf(first.origin.x, second.origin.x),
                          fmaxf(first.origin.y, second.origin.y))
        return upper.x > lower.x && upper.y > lower.y
    }

    func contains(_ other: Self, transform: CGAffineTransform) -> Bool {
        if (transform.b == 0 && transform.c == 0) ||
           (transform.a == 0 && transform.d == 0) {
            let mapped = applying(transform)
            if mapped.isEmpty { return false }
            let first = mapped.standardized, second = other.standardized
            let firstEnd = first.origin + first.size
            let secondEnd = second.origin + second.size
            return second.origin.x >= first.origin.x && second.origin.y >= first.origin.y &&
                secondEnd.x <= firstEnd.x && secondEnd.y <= firstEnd.y
        }
        let vertices = corners.map { point in
            SIMD2(Float(transform.tx.addingProduct(transform.a, CGFloat(point.x))
                .addingProduct(transform.c, CGFloat(point.y))),
                  Float(transform.ty.addingProduct(transform.b, CGFloat(point.x))
                .addingProduct(transform.d, CGFloat(point.y))))
        }
        let reverse = (transform.a * transform.d - transform.b * transform.c) *
            CGFloat(size.x * size.y) < 0
        for point in other.corners {
            for index in 0..<4 {
                var edge = vertices[(index + 1) % 4] - vertices[index]
                if reverse { edge = -edge }
                let delta = point - vertices[index]
                // Separate Float products and addition define the half-plane
                // boundary; a fused cross product can change containment.
                if (-delta.y * edge.x) + (delta.x * edge.y) > 0 { return false }
            }
        }
        return true
    }

    private var corners: [SIMD2<Float>] {
        [origin, origin + SIMD2(size.x, 0), origin + size, origin + SIMD2(0, size.y)]
    }

    private init(enclosing first: SIMD2<Float>,
                 _ second: SIMD2<Float>,
                 _ third: SIMD2<Float>,
                 _ fourth: SIMD2<Float>) {
        let lower = RBFloatMath.minimum(RBFloatMath.minimum(first, second),
                                        RBFloatMath.minimum(third, fourth))
        let upper = RBFloatMath.maximum(RBFloatMath.maximum(first, second),
                                        RBFloatMath.maximum(third, fourth))
        self.init(lower: lower, upper: upper)
    }

    init(lower: SIMD2<Float>, upper: SIMD2<Float>) {
        guard upper.x >= lower.x, upper.y >= lower.y else {
            self.init(origin: .zero, size: .zero)
            return
        }
        var size = upper - lower
        // Round subtraction outward if adding the extent loses an endpoint.
        if lower.x + size.x < upper.x { size.x = size.x.nextUp }
        if lower.y + size.y < upper.y { size.y = size.y.nextUp }
        if size.x == .infinity || size.y == .infinity || size.x.isNaN || size.y.isNaN {
            self = .infinite
        } else {
            self.init(origin: lower, size: size)
        }
    }

    @discardableResult
    mutating func unapply(_ projection: RBProjectionMatrix) -> Bool {
        if var affine = projection.affineTransform {
            guard affine.invert() else { return false }
            self = applying(affine.cgAffineTransform)
            return true
        }
        var first = origin
        var second = origin + SIMD2(size.x, 0)
        var third = origin + size
        var fourth = origin + SIMD2(0, size.y)
        let validFirst = projection.unapply(to: &first)
        let validSecond = projection.unapply(to: &second)
        let validThird = projection.unapply(to: &third)
        let validFourth = projection.unapply(to: &fourth)
        // An invalid corner leaves the receiving rectangle untouched. The
        // caller chooses its unbounded input policy after a failed solve.
        guard validFirst && validSecond && validThird && validFourth else { return false }
        self = Self(enclosing: first, second, third, fourth)
        return true
    }

    mutating func move(_ current: inout RBAffineTransform, to target: RBAffineTransform) {
        if current == target { return }
        var inverse = target
        let determinant = target.x.x * target.y.y - target.x.y * target.y.x
        if determinant != 0 {
            let reciprocal = 1 / determinant
            let a = target.y.y * reciprocal, b = target.x.y * reciprocal
            let c = target.y.x * reciprocal, d = target.x.x * reciprocal
            // Coordinate moves round both translation products before their
            // subtraction. A singular target retains its forward mapping.
            inverse.x = SIMD2(a, -b)
            inverse.y = SIMD2(-c, d)
            inverse.origin = SIMD2(c * target.origin.y - a * target.origin.x,
                                   b * target.origin.x - d * target.origin.y)
        }
        self = applying((current * inverse).cgAffineTransform)
        current = target
    }

    mutating func moveIdentity(_ current: inout RBAffineTransform) {
        if current == .identity { return }
        self = applying(current.cgAffineTransform)
        current = .identity
    }

    func applying(_ projection: RBProjectionMatrix) -> Self {
        if let affine = projection.affineTransform {
            return applying(affine.cgAffineTransform)
        }
        func project(_ point: SIMD2<Float>) -> SIMD2<Float> {
            // Keep denominator products separate. The numerators use two
            // fused additions before the independently rounded reciprocal.
            let denominator = projection.m33 +
                (point.x * projection.m13 + point.y * projection.m23)
            let scale: Float = denominator == 1 ? 1 : denominator > 0
                ? RBFloatMath.reciprocal(denominator) : .infinity
            return SIMD2(
                projection.m31.addingProduct(point.x, projection.m11)
                    .addingProduct(point.y, projection.m21) * scale,
                projection.m32.addingProduct(point.x, projection.m12)
                    .addingProduct(point.y, projection.m22) * scale)
        }
        return Self(enclosing: project(origin),
                    project(origin + SIMD2(size.x, 0)),
                    project(origin + size),
                    project(origin + SIMD2(0, size.y)))
    }

    func applying(_ transform: CGAffineTransform) -> Self {
        if abs(size.x) >= .infinity || abs(size.y) >= .infinity { return self }
        func point(_ value: SIMD2<Float>) -> SIMD2<Float> {
            SIMD2(Float(transform.tx.addingProduct(transform.a, CGFloat(value.x))
                .addingProduct(transform.c, CGFloat(value.y))),
                  Float(transform.ty.addingProduct(transform.b, CGFloat(value.x))
                .addingProduct(transform.d, CGFloat(value.y))))
        }
        if size.x == 0 || size.y == 0 {
            return Self(origin: point(origin), size: .zero)
        }
        if transform.b == 0 && transform.c == 0 {
            if transform.a == 1 && transform.d == 1 {
                // Translation preserves signed extents. General mappings form
                // an enclosing box from transformed endpoints instead.
                return Self(origin: origin + SIMD2(Float(transform.tx), Float(transform.ty)), size: size)
            }
            // Diagonal mapping evaluates each coordinate independently.
            func scaledPoint(_ value: SIMD2<Float>) -> SIMD2<Float> {
                SIMD2(Float(transform.tx.addingProduct(transform.a, CGFloat(value.x))),
                      Float(transform.ty.addingProduct(transform.d, CGFloat(value.y))))
            }
            let first = scaledPoint(origin), last = scaledPoint(origin + size)
            return Self(lower: RBFloatMath.minimum(first, last),
                        upper: RBFloatMath.maximum(first, last))
        }
        return Self(enclosing: point(origin),
                    point(origin + SIMD2(size.x, 0)),
                    point(origin + size),
                    point(origin + SIMD2(0, size.y)))
    }
}

struct RBBounds {
    var origin: SIMD2<Int32>
    var size: SIMD2<Int32>

    init(origin: SIMD2<Int32>, size: SIMD2<Int32>) {
        self.origin = origin
        self.size = size
    }

    init(_ rect: RBRect) {
        let lower = SIMD2(floor(rect.origin.x), floor(rect.origin.y))
        let end = rect.origin + rect.size
        let size = SIMD2(ceil(end.x), ceil(end.y)) - lower
        guard size.x < 1_073_741_824, size.y < 1_073_741_824 else {
            origin = SIMD2(repeating: -1_073_741_823)
            self.size = SIMD2(repeating: .max)
            return
        }
        func integer(_ value: Float) -> Int32 {
            if value.isNaN { return 0 }
            if value >= Float(Int32.max) { return .max }
            if value <= Float(Int32.min) { return .min }
            return Int32(value)
        }
        origin = SIMD2(integer(lower.x), integer(lower.y))
        self.size = size.x > 0 && size.y > 0
            ? SIMD2(integer(size.x), integer(size.y)) : .zero
    }

    var isEmpty: Bool { size.x == 0 || size.y == 0 }

    static var infinite: Self {
        Self(origin: SIMD2(repeating: -1_073_741_823),
             size: SIMD2(repeating: .max))
    }

    var rect: RBRect {
        var origin = SIMD2(Float(origin.x), Float(origin.y))
        var extent = SIMD2(Float(size.x), Float(size.y))
        for axis in 0..<2 where size[axis] == .max {
            origin[axis] = Float(bitPattern: 0xfeffffff)
            extent[axis] = .greatestFiniteMagnitude
        }
        return RBRect(origin: origin, size: extent)
    }

    mutating func formUnion(_ other: Self) {
        if other.isEmpty { return }
        if isEmpty {
            self = other
            return
        }
        let lower = SIMD2(min(origin.x, other.origin.x), min(origin.y, other.origin.y))
        let firstEnd = origin &+ size, secondEnd = other.origin &+ other.size
        let upper = SIMD2(max(firstEnd.x, secondEnd.x), max(firstEnd.y, secondEnd.y))
        self = Self(origin: lower, size: upper &- lower)
    }

    mutating func intersect(_ other: Self) {
        if isEmpty { return }
        if other.isEmpty {
            self = other
            return
        }
        let lower = SIMD2(max(origin.x, other.origin.x), max(origin.y, other.origin.y))
        let firstEnd = origin &+ size, secondEnd = other.origin &+ other.size
        let upper = SIMD2(min(firstEnd.x, secondEnd.x), min(firstEnd.y, secondEnd.y))
        let extent = upper &- lower
        if extent.x <= 0 || extent.y <= 0 {
            self = Self(origin: .zero, size: .zero)
        } else {
            self = Self(origin: lower, size: extent)
        }
    }
}
