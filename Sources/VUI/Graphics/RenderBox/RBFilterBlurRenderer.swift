//
//  File: RBFilterBlurRenderer.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation

extension RBFilter {
    final class BlurRenderer {
        struct Pass {
            var size: SIMD2<Int>
            var sampleScale: Float
            var resampling: UInt32
            var axis: Int
            var kernel: NarrowBlurKernel
            var completes: Bool = false
        }

        private(set) var variance: SIMD2<Float>
        let opaque: Bool
        let varianceLimit: Float = 27.5625
        private(set) var remaining: Int
        let size: SIMD2<Int>
        private(set) var sourceMinimum = SIMD2<Float>.zero
        private(set) var sourceMaximum: SIMD2<Float>
        private(set) var scale = SIMD2<Float>(repeating: 1)
        private(set) var horizontal = true
        private(set) var kernel = NarrowBlurKernel()

        private var currentSize: SIMD2<Int>
        private var started = false
        private var completed = false

        init(radii: SIMD2<Float>, size: SIMD2<Int>, opaque: Bool = false) {
            variance = radii * radii
            self.opaque = opaque
            remaining = Self.passCount(variance)
            self.size = size
            currentSize = size
            sourceMaximum = SIMD2(Float(size.x), Float(size.y))
        }

        private static func passCount(_ variance: SIMD2<Float>) -> Int {
            let maximum =
                variance.x.isNaN
                ? variance.y
                : (variance.y.isNaN ? variance.x : max(variance.x, variance.y))
            let count = (maximum / 27.5625 - 0.001).rounded(.up)
            // Clamp before integer conversion so an overflowed variance or
            // nonnumeric input cannot trap during pass scheduling.
            guard count > 1 else { return 1 }
            guard count < 32 else { return 32 }
            return Int(count)
        }

        // Produce only the current operation. Kernel and axis state belong to
        // this renderer, so callers can interleave independent regions without
        // preparing later operations or copying an operation list.
        func nextPass() -> Pass? {
            guard !completed else { return nil }
            // Prepared inputs have finite variance. Preserve the legacy
            // adapter's bounded schedule for nonfinite input as well.
            let canReduce = !started || variance.x.isFinite && variance.y.isFinite
            started = true
            if remaining >= 3 && canReduce {
                let divisor = remaining >= 7 ? 4 : 2
                let factor: Float = divisor == 4 ? 0.0625 : 0.25
                let correction: Float = divisor == 4 ? -0.47265625 : -0.765625
                variance = SIMD2(
                    correction.addingProduct(factor, variance.x),
                    correction.addingProduct(factor, variance.y))
                currentSize = SIMD2(
                    (currentSize.x + divisor - 1) / divisor,
                    (currentSize.y + divisor - 1) / divisor)
                scale /= Float(divisor)
                sourceMinimum = SIMD2(
                    (sourceMinimum.x / Float(divisor)).rounded(.down),
                    (sourceMinimum.y / Float(divisor)).rounded(.down))
                sourceMaximum = SIMD2(
                    (sourceMaximum.x / Float(divisor)).rounded(.up),
                    (sourceMaximum.y / Float(divisor)).rounded(.up))
                remaining = Self.passCount(variance)
                return Pass(size: currentSize, sampleScale: Float(divisor),
                            resampling: divisor == 4 ? 2 : 1, axis: 0,
                            kernel: kernel)
            }
            if remaining > 0 {
                let axis = horizontal ? 0 : 1
                let value = (max(0, variance[axis]) - 0.001) / Float(remaining)
                let prepared = kernel.get(value)
                // Both axes consume the same residual variance. Only Y
                // advances the remaining count; the next invocation starts X.
                if !horizontal { remaining -= 1 }
                horizontal.toggle()
                completed = remaining == 0 && scale.x == 1
                return Pass(size: currentSize, sampleScale: 1,
                            resampling: 0, axis: axis, kernel: prepared,
                            completes: completed)
            }
            completed = true
            return Pass(size: size, sampleScale: scale.x,
                        resampling: 1, axis: 0, kernel: kernel, completes: true)
        }
    }
}
