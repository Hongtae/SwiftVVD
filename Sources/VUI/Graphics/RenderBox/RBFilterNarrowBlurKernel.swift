//
//  File: RBFilterNarrowBlurKernel.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation

extension RBFilter {
    struct NarrowBlurKernel {
        private(set) var variance: Float = -1
        private(set) var weights = SIMD8<Float>(repeating: 0)
        private(set) var offsets = SIMD8<Float>(repeating: 0)
        private(set) var width: UInt32 = 7
        private(set) var kind: UInt32 = 4

        private static let maximum15 = NarrowBlurKernel(variance: 12.25)
        private static let maximum23 = NarrowBlurKernel(variance: 27.5625)
        private static let maximum31 = NarrowBlurKernel(variance: 49)

        init() {}

        private init(variance: Float) { construct(variance) }

        mutating func get(_ variance: Float) -> Self {
            if abs(variance - 12.25) < 0.01 { return Self.maximum15 }
            if abs(variance - 27.5625) < 0.01 { return Self.maximum23 }
            if abs(variance - 49) < 0.01 { return Self.maximum31 }
            if self.variance != variance { construct(variance) }
            return self
        }

        private mutating func construct(_ variance: Float) {
            let inverse = 1 / Double(variance + variance)
            var samples = [Double](repeating: 0, count: 16)
            var total = 0.0
            for index in 0..<15 {
                let distance = Double(15 - index)
                samples[index] = exp(-distance * distance * inverse)
                total += samples[index]
            }
            samples[15] = 1
            let normalization = 1 / (1.0.addingProduct(total, 2))
            for index in samples.indices { samples[index] *= normalization }
            // The central texel is split between the two symmetric samples.
            samples[15] *= 0.5
            total = 0
            for index in 0..<8 {
                let pair = 14 - index * 2
                let weight = Float(samples[pair] + samples[pair + 1])
                if Double(weight) < 0.002 || (index > 3 && variance <= 12.25)
                    || (index > 5 && variance <= 27.5625)
                {
                    weights[index] = 0
                    offsets[index] = 0
                } else {
                    weights[index] = weight
                    offsets[index] = Float(
                        Double(index * 2) + samples[pair] / Double(weight))
                    total += Double(weight)
                }
            }
            weights[0] = Float(0.5 - total + Double(weights[0]))
            (width, kind) =
                weights[6] > 0
                ? (31, 7)
                : weights[4] > 0 ? (23, 6) : weights[2] > 0 ? (15, 5) : (7, 4)
            self.variance = variance
        }

        var pairCount: UInt32 { (kind - 3) * 2 }
    }
}
