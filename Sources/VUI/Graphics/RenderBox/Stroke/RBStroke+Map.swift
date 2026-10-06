//
//  File: RBStroke+Map.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation

extension RBStroke {
    // The path mapper and its destinations are synchronous. The retained path
    // and borrowed dash buffer stay with the caller until the entire chain ends.
    static func flattenPoints<Consumer: RBStrokeLineConsumer>(
        _ path: RBPath, transform: CGAffineTransform, width: Float,
        lineCap: CGLineCap, lineJoin: CGLineJoin, miterLimit: Float,
        flatness: Float, clip: RBRect, pattern: UnsafeBufferPointer<Float>,
        phase: Float, consumer: Consumer
    ) -> Bool {
        func map<Target: RBStrokeLineConsumer>(_ target: Target, clip: RBRect) -> Bool {
            let adaptor = Adaptor(consumer: target, width: width, lineCap: lineCap,
                                  lineJoin: lineJoin, miterLimit: miterLimit,
                                  flatness: flatness, clip: clip)
            path.map(to: adaptor, transform: transform)
            return adaptor.isValid
        }
        if pattern.isEmpty { return map(consumer, clip: clip) }
        guard let dasher = RBStrokeDasher(consumer: consumer, pattern: pattern,
                                         phase: phase, clip: clip) else { return false }
        // Dash progress includes invisible source segments. Only the Dasher
        // clips its resulting pieces; its upstream Flattener stays unclipped.
        return map(dasher, clip: .infinite)
    }

    final class Adaptor<Consumer: RBStrokeLineConsumer>: RBPathConsumer {
        private var flattener: RBStrokeFlattener<Consumer>
        private let attribute: Point
        private(set) var isValid = true

        init(consumer: Consumer, width: Float, lineCap: CGLineCap,
             lineJoin: CGLineJoin, miterLimit: Float, flatness: Float, clip: RBRect) {
            let countScale = sqrt(max(width * Float(0.05), 1) * Float(0.75)
                * RBFloatMath.reciprocal(flatness))
            attribute = Point(radius: width * 0.5, alpha: 1)
            flattener = RBStrokeFlattener(consumer: consumer, lineCap: lineCap,
                lineJoin: lineJoin, miterLimit: miterLimit, countScale: countScale,
                flatness: flatness, clip: clip)
        }

        private func point(_ value: SIMD2<Double>) -> SIMD2<Float> {
            SIMD2(Float(value.x), Float(value.y))
        }

        func endpath() {
            if isValid { flattener.endpath() }
        }

        func closepath() {
            if isValid { flattener.closepath() }
        }

        func moveto(_ value: SIMD2<Double>) {
            if isValid { flattener.moveto(point(value), attribute) }
        }

        func lineto(_ value: SIMD2<Double>) {
            if isValid { flattener.lineto(point(value), attribute) }
        }

        func quadto(_ control: SIMD2<Double>, _ end: SIMD2<Double>) {
            if isValid { isValid = flattener.quadto(point(control), point(end), attribute) }
        }

        func cubeto(_ first: SIMD2<Double>, _ second: SIMD2<Double>, _ end: SIMD2<Double>) {
            if isValid {
                isValid = flattener.cubeto(point(first), point(second), point(end), attribute)
            }
        }
    }
}
