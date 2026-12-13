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
    private static let reciprocalCorrections: Data = {
        let output = OutputStream.toMemory()
        guard let url = Bundle.module.url(forResource: "raster_reciprocal",
                                          withExtension: "bin", subdirectory: "Data"),
              let input = InputStream(url: url),
              case .success = decompress(input: input, output: output, algorithm: .zstd),
              let bits = output.property(forKey: .dataWrittenToMemoryStreamKey) as? Data,
              bits.count == 1 << 21 else {
            preconditionFailure("Invalid raster reciprocal coefficients")
        }
        return bits
    }()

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
        var pixel = range.lowerBound
        while pixel < range.upperBound {
            let corner = pixel / Self.tileWidth * Self.tileWidth
            let distance = corner * Self.ticksPerPixel - start
            let base = origin(at: distance, from: first)
            guard base.isFinite else { return nil }
            let limit = min(range.upperBound, corner + Self.tileWidth)
            let exponent = max(base.exponent, slope.exponent)
            if base == 0 && slope == 0 {
                words.append(contentsOf: repeatElement(0, count: limit - pixel))
            } else {
                let quantum = Double(sign: .plus, exponent: exponent - 35, significand: 1)
                let tileBase = floor(Double(base) / quantum)
                let rate = Double(slope) / quantum
                let center = floor(rate * 0.5), lane = floor(rate)
                for index in pixel..<limit {
                    let local = index - corner
                    let even = (Double(local & ~1) * rate).rounded(.towardZero)
                    let value = (tileBase + even + center + Double(local & 1) * lane) * quantum
                    var sampled = Float(value)
                    if abs(Double(sampled)) > abs(value) {
                        sampled = sampled.sign == .minus ? sampled.nextUp : sampled.nextDown
                    }
                    words.append(sampled.bitPattern)
                }
            }
            pixel = limit
        }
        return words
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
