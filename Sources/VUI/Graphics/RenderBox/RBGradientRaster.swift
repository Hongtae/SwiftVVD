//
//  File: RBGradientRaster.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation

enum RBGradientRaster {
    private static let tileWidth = 32
    private static let ticksPerPixel = 256

    // A separable rectangle has one coordinate per column and row. Prepare
    // the center values on the CPU so the fragment reads the same plane
    // regardless of the backend's varying interpolation.
    static func coordinates(for vertices: [_PrimitiveGradientVertex], in viewport: CGRect,
                            permitsViewportClipping: Bool = false) -> [UInt32]? {
        guard vertices.count == 4,
              vertices.allSatisfy({
                  $0.position.x.isFinite && $0.position.y.isFinite &&
                  $0.coordinate.x.isFinite && $0.coordinate.y.isFinite &&
                  (permitsViewportClipping || abs($0.position.x) <= 1 && abs($0.position.y) <= 1)
              }) else { return nil }
        let points = vertices.map {
            RBPrimitiveRaster.snappedFramebufferPosition(($0.position.x, $0.position.y), in: viewport)
        }
        let first = vertices[0].coordinate, last = vertices[2].coordinate
        guard points[0].0 == points[3].0, points[1].0 == points[2].0,
              points[0].1 == points[1].1, points[2].1 == points[3].1,
              vertices[3].coordinate.x == first.x, vertices[1].coordinate.x == last.x,
              vertices[1].coordinate.y == first.y, vertices[3].coordinate.y == last.y,
              let left = Int(exactly: Double(points[0].0) * Double(ticksPerPixel)),
              let top = Int(exactly: Double(points[0].1) * Double(ticksPerPixel)),
              let right = Int(exactly: Double(points[2].0) * Double(ticksPerPixel)),
              let bottom = Int(exactly: Double(points[2].1) * Double(ticksPerPixel)),
              left >= 0, top >= 0, right > left, bottom > top,
              right < 32768 * ticksPerPixel, bottom < 32768 * ticksPerPixel else { return nil }

        let width = UInt64(right - left), height = UInt64(bottom - top)
        let area = normalizedArea(width * height)
        guard let x = axis(from: left, to: right, first: first.x, last: last.x,
                           perpendicular: height, area: area),
              let y = axis(from: top, to: bottom, first: first.y, last: last.y,
                           perpendicular: width, area: area) else { return nil }
        let header = [UInt32(left / ticksPerPixel), UInt32(top / ticksPerPixel),
                      UInt32(x.count), UInt32(y.count)]
        return header + x + y
    }

    static func conicCoordinates(primitive: RBShader.PrimitiveGlobals,
                                 gradient: RBShader.GradientGlobals,
                                 in viewport: CGRect) -> [UInt32]? {
        let position = primitive.viewMatrix
        let paint = gradient.geometry
        let vertices = [(Float(0), Float(0)), (1, 0), (1, 1), (0, 1)].map { u, v in
            let p = SIMD2(position[4].addingProduct(v, position[2]).addingProduct(u, position[0]),
                          position[5].addingProduct(v, position[3]).addingProduct(u, position[1]))
            let coordinate = SIMD2(paint[4].addingProduct(p.y, paint[2]).addingProduct(p.x, paint[0]),
                                   paint[5].addingProduct(p.y, paint[3]).addingProduct(p.x, paint[1]))
            return _PrimitiveGradientVertex(position: p, coordinate: coordinate, primitivePosition: .zero)
        }
        return coordinates(for: vertices, in: viewport, permitsViewportClipping: true)
    }

    private struct AreaReciprocal {
        var significand: UInt64
        var exponent: Int
    }

    private static func normalizedArea(_ area: UInt64) -> AreaReciprocal {
        var exponent = bitWidth(area) - 25
        var normalized = exponent > 0 ? (area + (1 << (exponent - 1))) >> exponent : area << -exponent
        if normalized == 1 << 25 {
            normalized >>= 1
            exponent += 1
        }
        let quotient = (UInt64(1) << 49).quotientAndRemainder(dividingBy: normalized)
        let twiceRemainder = 2 * quotient.remainder
        let roundUp = twiceRemainder > normalized || (twiceRemainder == normalized && quotient.quotient & 1 != 0)
        let cells = 2 * (quotient.quotient + (roundUp ? 1 : 0))
        let shift = bitWidth(cells) - 25
        return AreaReciprocal(significand: cells >> shift, exponent: shift - 38 - exponent)
    }

    private static func axis(from start: Int, to end: Int, first: Float, last: Float,
                             perpendicular: UInt64, area: AreaReciprocal) -> [UInt32]? {
        let lower = start / ticksPerPixel
        let upper = (end + ticksPerPixel - 1) / ticksPerPixel
        let delta = last - first
        guard delta.isFinite else { return nil }
        if delta == 0 { return Array(repeating: first.bitPattern, count: upper - lower) }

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

        var words: [UInt32] = []
        words.reserveCapacity(upper - lower)
        var pixel = lower
        while pixel < upper {
            let corner = pixel / tileWidth * tileWidth
            let distance = corner * ticksPerPixel - start
            let base = tileStart(first: first, numerator: numeratorCells, scale: scale,
                                 area: area, distance: distance, slopeSign: delta.sign)
            guard base.isFinite else { return nil }
            let limit = min(upper, corner + tileWidth)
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

    private static func tileStart(first: Float, numerator: UInt64, scale: Int,
                                  area: AreaReciprocal, distance: Int,
                                  slopeSign: FloatingPointSign) -> Float {
        guard distance != 0 else { return first }
        let magnitude = UInt64(distance.magnitude)
        let distanceShift = bitWidth(magnitude) - 25
        let distanceCells = shifted(magnitude, toExponent: distanceShift)
        let weighted = retainedProduct(numerator, distanceCells, drop: 20, bias: 20)
        let weightedShift = bitWidth(weighted) - 28
        let cells = shifted(weighted, toExponent: weightedShift)
        let term = retainedProduct(cells, area.significand, drop: 20, bias: 20)
        let termScale = scale + distanceShift - 8 + 20 + weightedShift
        let sign: FloatingPointSign = (distance < 0) == (slopeSign == .minus) ? .plus : .minus
        return roundedOrigin(first, term: term, exponent: termScale, sign: sign)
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
