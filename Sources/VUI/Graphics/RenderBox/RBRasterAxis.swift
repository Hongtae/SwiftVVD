//
//  File: RBRasterAxis.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

// A separable triangle has a constant rate along each framebuffer axis.
// Keep the perpendicular edge and the tile origin on the raster grid until
// their respective products have been rounded.
struct RBRasterAxis {
    static let tileWidth = 32
    static let ticksPerPixel = 256
    static let positionRange = (-32768 * ticksPerPixel)..<(32768 * ticksPerPixel)

    enum Rounding {
        case lower, upper, nearest, raster
    }

    struct AreaReciprocal {
        var significand: UInt64
        var exponent: Int
    }

    // A normalized 25-bit area has two adjacent reciprocal candidates.
    // The compressed bit set marks the significands whose raster plane
    // takes the other candidate after nearest-even integer division.
    private static let reciprocalCorrections = roundingBits("raster_reciprocal", bytes: 1 << 21)

    private static func roundingBits(_ name: String, bytes: Int) -> Data {
        let output = OutputStream.toMemory()
        guard let url = Bundle.module.url(forResource: name,
                                          withExtension: "bin", subdirectory: "Data"),
              let input = InputStream(url: url),
              case .success = decompress(input: input, output: output, algorithm: .zstd),
              let bits = output.property(forKey: .dataWrittenToMemoryStreamKey) as? Data,
              bits.count == bytes else {
            preconditionFailure("Invalid raster coefficients for \(name)")
        }
        return bits
    }

    // Guard cuts use binary32 reciprocals. Store only the exceptions
    // to nearest division for each normalized significand.
    private static let clipCorrections = roundingBits("clip_reciprocal", bytes: 1 << 20)

    static func clipReciprocal(_ span: Float) -> Float {
        precondition(span.isNormal && span > 0)
        let near = 1 / span
        let i = Int(span.significandBitPattern)
        guard clipCorrections[i >> 3] & (1 << (i & 7)) != 0 else { return near }
        return Double(near) * Double(span) < 1 ? near.nextUp : near.nextDown
    }

    // Guard clipping truncates to a binary32 significand after the
    // partial products. The 27 retained bits include every output bit.
    static func clipProduct(_ x: Float, _ y: Float) -> Float {
        if x == 0 || y == 0 { return x * y }
        guard x.isNormal, y.isNormal else { return .nan }
        let a = UInt64(x.significandBitPattern | 0x800000)
        let b = UInt64(y.significandBitPattern | 0x800000)
        let sum = retainedProduct(a, b, drop: 18, bias: 17)
        let shift = sum >= 1 << 29 ? 1 : 0
        return Float(sign: x.sign == y.sign ? .plus : .minus,
                     exponent: x.exponent + y.exponent + shift,
                     significand: Float(sum >> (5 + shift)) * 0x1p-23)
    }

    private static let strokeCorrections = roundingBits("stroke_axis_reciprocal", bytes: 1 << 20)

    // The segment shader rounds the squared length before taking its
    // reciprocal square root. Scaling an axis by a power of two changes
    // only the exponent of the reciprocal. Each significand selects one
    // of the two adjacent binary32 values bounding the exact result.
    static func inverseAxisLength(_ length: Float, squared: Float) -> Float {
        precondition(squared.isNormal)
        let value = Double(squared)
        let near = Float(1 / sqrt(value))
        let i = Int(length.significandBitPattern)
        guard strokeCorrections[i >> 3] & (1 << (i & 7)) != 0 else { return near }
        return value * Double(near) * Double(near) > 1 ? near.nextDown : near.nextUp
    }

    static func normalizedArea(_ area: UInt64, rounding: Rounding = .nearest) -> AreaReciprocal {
        var exponent = bitWidth(area) - 25
        var normalized = exponent > 0 ? (area + (1 << (exponent - 1))) >> exponent : area << -exponent
        if normalized == 1 << 25 {
            normalized >>= 1
            exponent += 1
        }
        let quotient = (UInt64(1) << 49).quotientAndRemainder(dividingBy: normalized)
        let roundUp: Bool
        switch rounding {
        case .lower:
            roundUp = false
        case .upper:
            roundUp = quotient.remainder != 0
        case .nearest, .raster:
            let twiceRemainder = 2 * quotient.remainder
            let nearest = twiceRemainder > normalized ||
                (twiceRemainder == normalized && quotient.quotient & 1 != 0)
            let index = Int(normalized) - (1 << 24)
            let adjust = rounding == .raster && reciprocalCorrections[index >> 3] & (1 << (index & 7)) != 0
            roundUp = nearest != adjust
        }
        let cells = 2 * (quotient.quotient + (roundUp ? 1 : 0))
        let shift = bitWidth(cells) - 25
        return AreaReciprocal(significand: cells >> shift, exponent: shift - 38 - exponent)
    }

    private let numerator: UInt64
    private let scale: Int
    private let area: AreaReciprocal
    let slope: Float

    static func prepare(delta: Float, perpendicular: UInt64, area: AreaReciprocal) -> Self? {
        guard delta.isFinite, delta != 0, perpendicular != 0 else { return nil }
        let edgeShift = bitWidth(perpendicular) - 13
        let edge = shifted(perpendicular, toExponent: edgeShift)
        // The perpendicular edge must fit the raster numerator's lattice.
        guard shifted(edge, toExponent: -edgeShift) == perpendicular else { return nil }
        let mantissa = UInt64(abs(delta).significand * 0x800000)
        let numerator = retainedProduct(mantissa, edge, drop: 5, bias: 15) >> 3
        let numeratorShift = bitWidth(numerator) - 28
        let numeratorCells = shifted(numerator, toExponent: numeratorShift)
        let scale = delta.exponent + 1 + edgeShift + numeratorShift + area.exponent
        let slopeCells = retainedProduct(numeratorCells, area.significand, drop: 20, bias: 20)
        let slope = Float(Double(sign: delta.sign, exponent: scale, significand: Double(slopeCells)))
        guard slope.isFinite else { return nil }

        return Self(numerator: numeratorCells, scale: scale, area: area, slope: slope)
    }

    func origin(at distance: Int, from first: Float) -> Float {
        let slopeSign = slope.sign
        guard distance != 0 else { return first }
        let magnitude = UInt64(distance.magnitude)
        let distanceShift = Self.bitWidth(magnitude) - 25
        let distanceCells = Self.shifted(magnitude, toExponent: distanceShift)
        let weighted = Self.retainedProduct(numerator, distanceCells, drop: 20, bias: 20)
        let weightedShift = Self.bitWidth(weighted) - 28
        let cells = Self.shifted(weighted, toExponent: weightedShift)
        let term = Self.retainedProduct(cells, area.significand, drop: 20, bias: 20)
        let termScale = scale + distanceShift - 8 + 20 + weightedShift
        let sign: FloatingPointSign = (distance < 0) == (slopeSign == .minus) ? .plus : .minus
        return Self.roundedOrigin(first, term: term, exponent: termScale, sign: sign)
    }

    func centerWords(from first: Float, at start: Int, pixels range: Range<Int>) -> [UInt32]? {
        var words: [UInt32] = []
        words.reserveCapacity(range.count)
        let valid = forEachCenter(from: first, at: start, pixels: range) {
            words.append($0.bitPattern)
        }
        return valid ? words : nil
    }

    func center(from first: Float, at start: Int, pixel: Int) -> Float? {
        var result: Float?
        guard forEachCenter(from: first, at: start, pixels: pixel..<(pixel + 1),
                            consume: { result = $0 }) else { return nil }
        return result
    }

    // A 2x2 group rounds the even sample's center and the additional
    // one-pixel step separately. Keep the half-pixel in the first product.
    private static func contribution(_ index: Int, rate: Double) -> Double {
        let centered = floor((Double(index & ~1) + 0.5) * rate)
        return index & 1 == 0 ? centered : centered + floor(rate)
    }

    private static func truncatedFloat(_ value: Double) -> Float {
        let result = Float(value)
        guard abs(Double(result)) > abs(value) else { return result }
        return result.sign == .minus ? result.nextUp : result.nextDown
    }

    // A rectangle needs only one sample per edge. Share the same tile and
    // lane rounding with full stroke runs without allocating an array for it.
    private func forEachCenter(from first: Float, at start: Int, pixels range: Range<Int>,
                               consume: (Float) -> Void) -> Bool {
        var pixel = range.lowerBound
        while pixel < range.upperBound {
            let corner = pixel / Self.tileWidth * Self.tileWidth
            let distance = corner * Self.ticksPerPixel - start
            let base = origin(at: distance, from: first)
            guard base.isFinite else { return false }
            let limit = min(range.upperBound, corner + Self.tileWidth)
            let exponent = max(base.exponent, slope.exponent)
            if base == 0 && slope == 0 {
                for _ in pixel..<limit { consume(0) }
            } else {
                let quantum = Double(sign: .plus, exponent: exponent - 35, significand: 1)
                let tileBase = floor(Double(base) / quantum)
                let rate = Double(slope) / quantum
                for index in pixel..<limit {
                    let offset = Self.contribution(index - corner, rate: rate)
                    consume(Self.truncatedFloat((tileBase + offset) * quantum))
                }
            }
            pixel = limit
        }
        return true
    }

    // A triangle's two slopes use deltas relative to the same leading
    // vertex. Quantize their edge products separately before subtraction.
    static func difference(_ a: Float, _ b: Float, from first: Float,
                           direction: Float, perpendicular: UInt64, area: AreaReciprocal) -> Self? {
        guard a != b else { return Self(numerator: 0, scale: 0, area: area, slope: 0) }
        if a == first || b == first {
            return prepare(delta: (a - b) * direction, perpendicular: perpendicular, area: area)
        }
        guard let p = prepare(delta: (a - first) * direction, perpendicular: perpendicular, area: area),
              let q = prepare(delta: (b - first) * direction, perpendicular: perpendicular, area: area)
        else { return nil }
        let difference = p.signedNumerator - q.signedNumerator
        guard difference.isFinite else { return nil }
        if difference == 0 { return Self(numerator: 0, scale: 0, area: area, slope: 0) }
        return makeSlope(difference, area: area)
    }

    // Both endpoint differences use the same anchor. Keep all bits of
    // an oblique edge until its individual partial products are shifted.
    static func derivative(_ delta: Float, along edge: Int,
                           minus other: Float, along otherEdge: Int,
                           area: AreaReciprocal) -> Self? {
        func product(_ delta: Float, _ edge: Int) -> Double {
            guard delta.isFinite else { return .nan }
            if delta == 0 || edge == 0 { return 0 }
            let magnitude = UInt64(edge.magnitude)
            // A difference of two grid positions fits the 25-bit input.
            guard magnitude < 1 << 25 else { return .nan }
            let shift = bitWidth(magnitude) - 13
            let bits = magnitude << max(0, -shift)
            let mantissa = UInt64(abs(delta).significand * 0x800000)
            let cells = retainedProduct(mantissa, bits, drop: 5 + max(0, shift), bias: 15) >> 3
            let positive = (delta > 0) == (edge > 0)
            return Double(sign: positive ? .plus : .minus, exponent: delta.exponent + 1 + shift,
                          significand: Double(cells))
        }
        let value = product(delta, edge) - product(other, otherEdge)
        guard value.isFinite else { return nil }
        if value == 0 { return Self(numerator: 0, scale: 0, area: area, slope: 0) }
        return makeSlope(value, area: area)
    }

    private static func makeSlope(_ difference: Double, area: AreaReciprocal) -> Self? {
        let value = Self.roundedPlaneValue(difference)
        let cells = UInt64(value.significand * 0x8000000)
        let scale = value.exponent - 27 + area.exponent
        let term = retainedProduct(cells, area.significand, drop: 20, bias: 20)
        let slope = Float(Double(sign: value.sign, exponent: scale, significand: Double(term)))
        guard slope.isFinite else { return nil }
        return Self(numerator: cells, scale: scale, area: area, slope: slope)
    }

    private var signedNumerator: Double {
        Double(sign: slope.sign, exponent: scale - area.exponent, significand: Double(numerator))
    }

    private static func roundedPlaneValue(_ value: Double) -> Double {
        guard value != 0 else { return 0 }
        let quantum = Double(sign: .plus, exponent: value.exponent - 27, significand: 1)
        return (value / quantum).rounded(.toNearestOrEven) * quantum
    }

    private func weight(at distance: Int) -> Double {
        guard distance != 0, numerator != 0 else { return 0 }
        let shift = Self.bitWidth(UInt64(distance.magnitude)) - 25
        let steps = Self.shifted(UInt64(distance.magnitude), toExponent: shift)
        let weight = Self.retainedProduct(numerator, steps, drop: 20, bias: 20)
        let exponent = scale + shift - 8 + 20 - area.exponent
        let sign: FloatingPointSign = (distance < 0) == (slope.sign == .minus) ? .plus : .minus
        return Double(sign: sign, exponent: exponent, significand: Double(weight))
    }

    struct Plane {
        private let rateX: Double
        private let rateY: Double
        private let quantum: Double
        private let base: Double

        init?(a: RBRasterAxis, b: RBRasterAxis, offset: SIMD2<Int>, first: Float) {
            let value = roundedPlaneValue(a.weight(at: offset.x) + b.weight(at: offset.y))
            let term: Double
            if value == 0 {
                term = 0
            } else {
                let cells = UInt64(value.significand * 0x8000000)
                let result = retainedProduct(cells, a.area.significand, drop: 20, bias: 20)
                term = Double(sign: value.sign, exponent: value.exponent - 27 + a.area.exponent,
                              significand: Double(result))
            }
            let origin = Float(roundedPlaneValue(Double(first) + term))
            guard origin.isFinite else { return nil }
            let exponent = max(origin.exponent, a.slope.exponent, b.slope.exponent)
            guard exponent != Int.min else { return nil }
            quantum = Double(sign: .plus, exponent: exponent - 35, significand: 1)
            base = floor(Double(origin) / quantum)
            rateX = Double(a.slope) / quantum
            rateY = Double(b.slope) / quantum
        }

        func sample(_ x: Int, _ y: Int) -> UInt32 {
            let horizontal = contribution(x, rate: rateX)
            let vertical = contribution(y, rate: rateY)
            return truncatedFloat((base + horizontal + vertical) * quantum).bitPattern
        }
    }

    private static func roundedOrigin(_ first: Float, term: UInt64, exponent: Int,
                                      sign: FloatingPointSign) -> Float {
        // Retain the tile's 28-bit origin rounding separately from binary32.
        guard term != 0 else { return first }
        let termValue = Double(sign: sign, exponent: exponent, significand: Double(term))
        guard first != 0 else { return Float(termValue) }
        let base = UInt64(abs(first).significand * 0x800000)
        let baseExponent = first.exponent - 23
        let termTop = exponent + bitWidth(term) - 1
        if abs(first.exponent - termTop) > 32 {
            return first.exponent > termTop ? first : Float(termValue)
        }
        // At most 32 bits separate the leading bits of two operands with
        // at most 27 significant bits each, so their aligned sum fits Int64.
        let zeroBits = term.trailingZeroBitCount
        let termExponent = exponent + zeroBits
        let common = min(baseExponent, termExponent)
        let left = Int64(base) << (baseExponent - common)
        let right = Int64(term >> zeroBits) << (termExponent - common)
        let sum = (first.sign == .minus ? -left : left) + (sign == .minus ? -right : right)
        let magnitude = sum.magnitude
        let dropped = max(0, bitWidth(magnitude) - 28)
        var kept = magnitude >> dropped
        if dropped > 0 {
            let halfway: UInt64 = 1 << (dropped - 1)
            let remainder = magnitude - (kept << dropped)
            if remainder > halfway || (remainder == halfway && kept & 1 != 0) { kept += 1 }
        }
        return Float(Double(sign: sum < 0 ? .minus : .plus, exponent: common + dropped,
                            significand: Double(kept)))
    }

    private static func retainedProduct(_ left: UInt64, _ right: UInt64, drop: Int, bias: UInt64) -> UInt64 {
        var bits = right
        var sum = bias
        while bits != 0 {
            sum += (left << bits.trailingZeroBitCount) >> drop
            bits &= bits - 1
        }
        let discarded = max(0, bitWidth(sum) - 27)
        return (sum >> discarded) << discarded
    }

    private static func bitWidth(_ x: UInt64) -> Int { UInt64.bitWidth - x.leadingZeroBitCount }

    private static func shifted(_ x: UInt64, toExponent exponent: Int) -> UInt64 {
        exponent < 0 ? x << -exponent : x >> exponent
    }
}
