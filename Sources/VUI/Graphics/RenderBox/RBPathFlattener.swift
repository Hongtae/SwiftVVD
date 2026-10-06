//
//  File: RBPathFlattener.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation

protocol RBPathFlattenedConsumer {
    mutating func beginSubpath()
    mutating func cullSubpath() -> Bool
    mutating func popBack() -> Bool
    mutating func pushBack(_ start: SIMD2<Float>, _ end: SIMD2<Float>)
    mutating func pushBack(_ start: SIMD2<Float>, _ control: SIMD2<Float>,
                           _ end: SIMD2<Float>, count: Int)
    mutating func pushBack(_ p0: SIMD2<Float>, _ p1: SIMD2<Float>,
                           _ p2: SIMD2<Float>, _ p3: SIMD2<Float>, count: Int)
}

extension RBPathFlattenedConsumer {
    mutating func pushBack(_ start: SIMD2<Float>, _ control: SIMD2<Float>,
                           _ end: SIMD2<Float>, count: Int) {
        let twice = control + control
        pushBack(start, (twice + start) * (Float(1) / 3),
                 (end + twice) * (Float(1) / 3), end, count: count)
    }
}

struct RBPathFlattener {
    var flatness: Float = 0.25

    private var clipMinimum = SIMD2<Float>(repeating: -.infinity)
    private var clipMaximum = SIMD2<Float>(repeating: .infinity)
    private var minimum = SIMD2<Float>(repeating: .infinity)
    private var maximum = SIMD2<Float>(repeating: -.infinity)
    private var subpathMinimum = SIMD2<Float>(repeating: .infinity)
    private var subpathMaximum = SIMD2<Float>(repeating: -.infinity)
    private var current = SIMD2<Float>.zero
    private var start = SIMD2<Float>.zero
    private var cropped = false
    private var croppedStart = SIMD2<Float>.zero

    init(flatness: Float = 0.25) { self.flatness = flatness }

    var bounds: CGRect {
        var extent = maximum - minimum
        // Keep the reconstructed Float rectangle enclosing both endpoints.
        if minimum.x + extent.x < maximum.x { extent.x = extent.x.nextUp }
        if minimum.y + extent.y < maximum.y { extent.y = extent.y.nextUp }
        return CGRect(x: CGFloat(minimum.x), y: CGFloat(minimum.y),
                      width: CGFloat(extent.x), height: CGFloat(extent.y))
    }

    private func outside(_ low: SIMD2<Float>, _ high: SIMD2<Float>) -> Bool {
        low.x > clipMaximum.x || low.y > clipMaximum.y ||
            high.x < clipMinimum.x || high.y < clipMinimum.y
    }

    private mutating func extend(_ low: SIMD2<Float>, _ high: SIMD2<Float>) {
        subpathMinimum = SIMD2(min(subpathMinimum.x, low.x), min(subpathMinimum.y, low.y))
        subpathMaximum = SIMD2(max(subpathMaximum.x, high.x), max(subpathMaximum.y, high.y))
    }

    private mutating func pushCropped<C: RBPathFlattenedConsumer>(
        _ p0: SIMD2<Float>, _ end: SIMD2<Float>, consumer: inout C) {
        var start = p0
        let low = SIMD2(min(croppedStart.x, end.x), min(croppedStart.y, end.y))
        let high = SIMD2(max(croppedStart.x, end.x), max(croppedStart.y, end.y))
        if cropped && outside(low, high) && consumer.popBack() { start = croppedStart }
        consumer.pushBack(start, end)
        cropped = true
        croppedStart = start
    }

    private mutating func lineTo<C: RBPathFlattenedConsumer>(
        _ end: SIMD2<Float>, consumer: inout C) {
        let p0 = current
        current = end
        guard p0 != end else { return }
        let low = SIMD2(min(p0.x, end.x), min(p0.y, end.y))
        let high = SIMD2(max(p0.x, end.x), max(p0.y, end.y))
        extend(low, high)
        if outside(low, high) { pushCropped(p0, end, consumer: &consumer) }
        else {
            consumer.pushBack(p0, end)
            cropped = false
        }
    }

    private mutating func close<C: RBPathFlattenedConsumer>(consumer: inout C) {
        lineTo(start, consumer: &consumer)
        if !outside(subpathMinimum, subpathMaximum) || !consumer.cullSubpath() {
            minimum = SIMD2(min(minimum.x, subpathMinimum.x), min(minimum.y, subpathMinimum.y))
            maximum = SIMD2(max(maximum.x, subpathMaximum.x), max(maximum.y, subpathMaximum.y))
        }
        subpathMinimum = SIMD2(repeating: .infinity)
        subpathMaximum = SIMD2(repeating: -.infinity)
        cropped = false
        consumer.beginSubpath()
    }

    private mutating func curveTo<C: RBPathFlattenedConsumer>(
        _ p1: SIMD2<Float>, _ p2: SIMD2<Float>, _ end: SIMD2<Float>,
        quadratic: Bool, consumer: inout C) {
        let p0 = current
        current = end
        let low = SIMD2(min(min(p0.x, p1.x), min(p2.x, end.x)),
                        min(min(p0.y, p1.y), min(p2.y, end.y)))
        let high = SIMD2(max(max(p0.x, p1.x), max(p2.x, end.x)),
                         max(max(p0.y, p1.y), max(p2.y, end.y)))
        extend(low, high)
        if outside(low, high) {
            pushCropped(p0, end, consumer: &consumer)
            return
        }
        let curvature: SIMD2<Float>
        if quadratic {
            curvature = SIMD2(end.x.addingProduct(-2, p1.x),
                              end.y.addingProduct(-2, p1.y)) + p0
        } else {
            let first = p2 - (p1 + p1) + p0
            let second = p1 - (p2 + p2) + end
            curvature = SIMD2(max(abs(first.x), abs(second.x)),
                              max(abs(first.y), abs(second.y)))
        }
        let count = segmentCount(curvature: curvature, factor: quadratic ? 0.5 : 0.75,
                                 start: p0, end: end)
        guard count > 0 else { return }
        if quadratic {
            consumer.pushBack(p0, p1, end, count: count)
        } else { consumer.pushBack(p0, p1, p2, end, count: count) }
        cropped = false
    }

    mutating func map<C: RBPathFlattenedConsumer>(
        _ path: Path, transform: CGAffineTransform, clip: CGRect, consumer: inout C) -> Bool {
        path.withRBPath { map($0, transform: transform, clip: clip, consumer: &consumer) }
    }

    mutating func map<C: RBPathFlattenedConsumer>(
        _ path: RBPath, transform: CGAffineTransform, clip: CGRect, consumer: inout C) -> Bool {
        clipMinimum = SIMD2(Float(clip.minX), Float(clip.minY))
        clipMaximum = SIMD2(Float(clip.maxX), Float(clip.maxY))
        var finite = true
        func mapped(_ point: CGPoint) -> SIMD2<Float> {
            let x = transform.tx.addingProduct(transform.a, point.x)
                .addingProduct(transform.c, point.y)
            let y = transform.ty.addingProduct(transform.b, point.x)
                .addingProduct(transform.d, point.y)
            let result = SIMD2(Float(x), Float(y))
            finite = finite && result.x.isFinite && result.y.isFinite
            return result
        }
        path.forEach { element in
            switch element {
            case let .move(point):
                close(consumer: &consumer)
                current = mapped(point)
                start = current
                cropped = false
                consumer.beginSubpath()
            case let .line(point): lineTo(mapped(point), consumer: &consumer)
            case let .curve(point, control1, control2):
                curveTo(mapped(control1), mapped(control2), mapped(point),
                        quadratic: false, consumer: &consumer)
            case let .quadCurve(point, control):
                let p1 = mapped(control)
                let end = mapped(point)
                curveTo(p1, p1, end, quadratic: true, consumer: &consumer)
            case .closeSubpath: close(consumer: &consumer)
            }
        }
        close(consumer: &consumer)
        return finite
    }

    func segmentCount(curvature: SIMD2<Float>, factor: Float,
                              start: SIMD2<Float>, end: SIMD2<Float>) -> Int {
        // Quantized reciprocal-root seeds retain the subdivision decision at
        // integer boundaries. Keep the same arithmetic on every backend.
        func reciprocalRoot(_ value: Float) -> Float {
            if value == 0 { return .infinity }
            guard value > 0 else { return .nan }
            if value.isInfinite { return 0 }
            var exponent = Int((value.bitPattern >> 23) & 255)
            var fraction = value.bitPattern & 0x7fffff
            if exponent == 0 {
                let shift = fraction.leadingZeroBitCount - 8
                fraction = (fraction << shift) & 0x7fffff
                exponent = 1 - shift
            }
            let midpoint = (Double(128 + (fraction >> 16)) + 0.5) /
                (exponent & 1 == 1 ? 512 : 256)
            let estimate = UInt32((256 / sqrt(midpoint)).rounded())
            let seed = Float(bitPattern: UInt32((380 - exponent) / 2) << 23 |
                             (estimate & 255) << 15)
            let squared = seed * seed
            let step = Float(3).addingProduct(-value, squared) * 0.5
            return seed * step
        }
        let squaredLength = curvature.x * curvature.x + curvature.y * curvature.y
        let count = ceil(sqrt(factor / flatness) * reciprocalRoot(reciprocalRoot(squaredLength)))
        guard count.isFinite else { return 0 }
        if count < 1 { return start == end ? 0 : 1 }
        return Int(min(count, 1024))
    }

    func quadratic(_ p0: SIMD2<Float>, _ p1: SIMD2<Float>, _ p2: SIMD2<Float>,
                   emit: (SIMD2<Float>) -> Void) {
        let curvature = SIMD2(p2.x.addingProduct(-2, p1.x),
                              p2.y.addingProduct(-2, p1.y)) + p0
        let count = segmentCount(curvature: curvature, factor: 0.5,
                                 start: p0, end: p2)
        let twiceControl = p1 + p1
        emitCubic(p0, (twiceControl + p0) * (Float(1) / 3),
                  (p2 + twiceControl) * (Float(1) / 3), p2,
                  count: count, emit: emit)
    }

    func cubic(_ p0: SIMD2<Float>, _ p1: SIMD2<Float>, _ p2: SIMD2<Float>,
               _ p3: SIMD2<Float>, emit: (SIMD2<Float>) -> Void) {
        let first = (p2 - (p1 + p1)) + p0
        let second = (p1 - (p2 + p2)) + p3
        let curvature = SIMD2(max(abs(first.x), abs(second.x)),
                              max(abs(first.y), abs(second.y)))
        let count = segmentCount(curvature: curvature, factor: 0.75,
                                 start: p0, end: p3)
        emitCubic(p0, p1, p2, p3, count: count, emit: emit)
    }

    private func emitCubic(_ p0: SIMD2<Float>, _ p1: SIMD2<Float>,
                           _ p2: SIMD2<Float>, _ p3: SIMD2<Float>,
                           count: Int, emit: (SIMD2<Float>) -> Void) {
        guard count > 0 else { return }
        var iterator = RBCubicIterator(p0, p1, p2, p3, count: count)
        emit(p0)
        for _ in 1..<count {
            iterator.advance()
            emit(iterator.position)
        }
        emit(p3)
    }
}

struct RBCubicIterator {
    var position: SIMD2<Float>
    var firstDifference: SIMD2<Float>
    var secondDifference: SIMD2<Float>
    let thirdDifference: SIMD2<Float>

    init(_ p0: SIMD2<Float>, _ p1: SIMD2<Float>, _ p2: SIMD2<Float>,
         _ p3: SIMD2<Float>, count: Int) {
        let linear = (p1 - p0) * 3
        let delta = p2 - p1
        let quadratic = SIMD2((-linear.x).addingProduct(3, delta.x),
                              (-linear.y).addingProduct(3, delta.y))
        let cubic = p3 - ((p0 + linear) + quadratic)
        let step = 1 / Float(count)
        let step2 = step * step
        let step3 = step2 * step
        self.thirdDifference = (cubic * 6) * step3
        let second = quadratic * step2
        self.secondDifference = SIMD2(
            self.thirdDifference.x.addingProduct(2, second.x),
            self.thirdDifference.y.addingProduct(2, second.y))
        self.firstDifference = SIMD2(
            second.x.addingProduct(linear.x, step).addingProduct(cubic.x, step3),
            second.y.addingProduct(linear.y, step).addingProduct(cubic.y, step3))
        self.position = p0
    }

    mutating func advance() {
        position += firstDifference
        firstDifference += secondDifference
        secondDifference += thirdDifference
    }
}
