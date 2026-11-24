//
//  File: BitmapReduction.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

// A cold bitmap samples its converted, associated components directly into the
// requested level. The two separable passes each narrow to the storage precision.
struct BitmapReduction {
    let width: Int
    let height: Int
    let level: UInt8

    private struct Kernel<Weight> {
        var first: Int
        var weights: [Weight]
    }

    private func kernels<Weight: AdditiveArithmetic>(source: Int, destination: Int,
                                                     normalize: ([Double], Double) -> [Weight]) -> [Kernel<Weight>] {
        let scale = Double(destination - 1) / Double(source - 1)
        let step = 1 / scale
        let angleScale = Double.pi / 2
        let stepSine = sin(scale * angleScale)
        let stepCosine = cos(scale * angleScale)
        var center = 0.0
        return (0..<destination).map { _ in
            let nearest = Int(floor(center))
            let fraction = (Double(nearest) - center) * scale
            let preceding = Int((fraction + 2) / scale)
            var lower = nearest - preceding
            var distance = fraction.addingProduct(-Double(preceding), scale)
            if distance <= -2 {
                lower += 1
                distance += scale
            }
            var count = Int((2 - distance) / scale)
            if distance.addingProduct(Double(count), scale) < 2 { count += 1 }
            let upper = lower + count
            var sine = sin(distance * angleScale)
            var cosine = cos(distance * angleScale)
            var values = [Double]()
            values.reserveCapacity(count)
            var sum = 0.0
            for _ in 0..<count {
                var value = 1.0
                if abs(distance) >= 0.5 * scale {
                    value = sine * sine * cosine / (distance * distance * angleScale * angleScale)
                }
                values.append(value)
                sum += value
                distance += scale
                let nextCosine = (-sine * stepSine).addingProduct(cosine, stepCosine)
                sine = (stepSine * cosine).addingProduct(sine, stepCosine)
                cosine = nextCosine
            }
            center += step
            let weights = normalize(values, sum)
            let first = max(lower, 0)
            let last = min(upper, source)
            var folded = Array(weights[(first - lower)..<(last - lower)])
            // Out-of-bounds taps use the nearest edge component.
            let left = weights.prefix(first - lower).reduce(.zero, +)
            let right = weights.suffix(upper - last).reversed().reduce(.zero, +)
            folded[0] += left
            folded[folded.count - 1] += right
            return Kernel(first: first, weights: folded)
        }
    }

    private static func fixedWeights(_ values: [Double], sum: Double) -> [Int] {
        let scale = 16384 / sum
        var weights = values.map { Int(($0 * scale).rounded()) }
        let remainder = 16384 - weights.reduce(0, +)
        if remainder != 0 {
            let peak = weights.max()!
            let first = weights.firstIndex(of: peak)!
            let count = weights[first...].prefix(while: { $0 == peak }).count
            for i in first..<(first + count) { weights[i] += remainder / count }
            weights[first + count / 2] += remainder % count
        }
        return weights
    }

    private static func floatWeights(_ values: [Double], sum: Double) -> [Float] {
        let scale = 1 / sum
        var weights = values.map { Float($0 * scale) }
        let remainder = 1 - weights.reduce(0, +)
        if remainder != 0 {
            let peak = weights.max()!
            let first = weights.firstIndex(of: peak)!
            let count = weights[first...].prefix(while: { $0 == peak }).count
            let adjustment = remainder / Float(count)
            for i in first..<(first + count) { weights[i] += adjustment }
            weights[first + count / 2] += remainder.addingProduct(-adjustment, Float(count))
        }
        return weights
    }

    func write(format: PixelFormat, to contents: UnsafeMutableRawPointer, bytesPerRow: Int,
               convert: (UnsafeMutableRawPointer, Int) -> Void) {
        switch format {
        case .rgba16Float:
            filter(channels: 4, contents: contents, bytesPerRow: bytesPerRow, convert: convert,
                   normalize: Self.floatWeights,
                   dot: { weights, pixel, horizontal -> Float16 in
                       var sums = SIMD4<Float>.zero
                       for i in weights.indices {
                           let lane = horizontal ? i & 3 : 0
                           sums[lane] = sums[lane].addingProduct(weights[i], Float(pixel(i)))
                       }
                       return Float16((sums.x + sums.z) + (sums.y + sums.w))
                   }, fixAlpha: { pixel in
                       pixel[3] = min(1, max(0, pixel[0], pixel[1], pixel[2], pixel[3]))
                   })
        case .r16Unorm:
            filterInteger(UInt16.self, channels: 1, contents: contents,
                          bytesPerRow: bytesPerRow, convert: convert)
        case .r8Unorm, .rg8Unorm, .bgra8Unorm, .bgra8Unorm_srgb:
            filterInteger(UInt8.self, channels: format.bytesPerPixel, contents: contents,
                          bytesPerRow: bytesPerRow, convert: convert)
            if format == .r8Unorm {
                // The single-channel copy bounds its final byte address by the
                // last four-byte window of the filtered image.
                let width = self.width >> level
                let lastRow = contents + ((height >> level) - 1) * bytesPerRow
                let lastWindow = lastRow.advanced(by: width - 4).assumingMemoryBound(to: UInt8.self)
                for i in 1..<4 { lastWindow[i] = lastWindow[0] }
            }
        default:
            preconditionFailure("Unsupported bitmap storage format")
        }
    }

    private func filterInteger<T: FixedWidthInteger & UnsignedInteger>(
        _ type: T.Type, channels: Int, contents: UnsafeMutableRawPointer, bytesPerRow: Int,
        convert: (UnsafeMutableRawPointer, Int) -> Void
    ) {
        filter(channels: channels, contents: contents, bytesPerRow: bytesPerRow, convert: convert,
               normalize: Self.fixedWeights, dot: { weights, pixel, _ -> T in
                   var sum = 8192
                   for i in weights.indices { sum += weights[i] * Int(pixel(i)) }
                   return T(clamping: sum >> 14)
               }, fixAlpha: { pixel in
                   for c in 0..<(channels - 1) { pixel[channels - 1] = max(pixel[channels - 1], pixel[c]) }
               })
    }

    private func filter<T, Weight: AdditiveArithmetic>(
        channels: Int, contents: UnsafeMutableRawPointer, bytesPerRow: Int,
        convert: (UnsafeMutableRawPointer, Int) -> Void,
        normalize: ([Double], Double) -> [Weight],
        dot: ([Weight], (Int) -> T, Bool) -> T, fixAlpha: (UnsafeMutablePointer<T>) -> Void
    ) {
        let outputWidth = width >> level
        let outputHeight = height >> level
        let horizontal = kernels(source: width, destination: outputWidth, normalize: normalize)
        let vertical = width == height ? horizontal :
            kernels(source: height, destination: outputHeight, normalize: normalize)
        let capacity = vertical.map { $0.weights.count }.max()!
        let rowLength = outputWidth * channels
        let row = UnsafeMutablePointer<T>.allocate(capacity: width * channels)
        let ring = UnsafeMutablePointer<T>.allocate(capacity: capacity * rowLength)
        defer {
            ring.deallocate()
            row.deallocate()
        }
        var nextRow = 0
        var rows = [UnsafeMutablePointer<T>]()
        rows.reserveCapacity(capacity)
        for (y, column) in vertical.enumerated() {
            let end = column.first + column.weights.count
            while nextRow < end {
                convert(UnsafeMutableRawPointer(row), nextRow)
                let filtered = ring + (nextRow % capacity) * rowLength
                for (x, kernel) in horizontal.enumerated() {
                    let source = row + kernel.first * channels
                    for c in 0..<channels {
                        filtered[x * channels + c] = dot(kernel.weights, { source[$0 * channels + c] }, true)
                    }
                }
                nextRow += 1
            }
            rows.removeAll(keepingCapacity: true)
            for i in column.first..<end { rows.append(ring + (i % capacity) * rowLength) }
            let output = (contents + y * bytesPerRow).assumingMemoryBound(to: T.self)
            for x in 0..<outputWidth {
                let pixel = output + x * channels
                for c in 0..<channels {
                    let offset = x * channels + c
                    pixel[c] = dot(column.weights, { rows[$0][offset] }, false)
                }
                fixAlpha(pixel)
            }
        }
    }
}
