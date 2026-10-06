//
//  File: RBStrokeDasher.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation

final class RBStrokeDasher<Consumer: RBStrokeLineConsumer>: RBStrokeLineConsumer {
    private let consumer: Consumer
    private let pattern: UnsafeBufferPointer<Float>
    private let total: Float
    private let seedIndex: Int
    private let seedPaint: Bool
    private let seedRemaining: Float
    private let lower: SIMD2<Float>
    private let upper: SIMD2<Float>
    private var index = 0
    private var paint = true
    private var remaining: Float = 0
    private var newPiece = true
    private var position = SIMD2<Float>.zero
    private var attribute = RBStroke.Point(radius: 0, alpha: 1)
    private var initialPosition = SIMD2<Float>.zero
    private var initialAttribute = RBStroke.Point(radius: 0, alpha: 1)
    private var initialTangent: SIMD2<Float>?
    private var finalTangent: SIMD2<Float>?
    private var latestTangent: SIMD2<Float>?

    // The caller owns the pattern and must keep it alive for this consumer's
    // synchronous scope. No pattern allocation or copy belongs to the Dasher.
    init?(consumer: Consumer, pattern: UnsafeBufferPointer<Float>, phase: Float, clip: RBRect = .infinite) {
        guard !pattern.isEmpty, pattern.allSatisfy({ $0.isFinite && $0 > 0 }),
              phase.isFinite else { return nil }
        let total = pattern.reduce(Float(0), +)
        guard total.isFinite, total > 0 else { return nil }
        self.consumer = consumer
        self.pattern = pattern
        self.total = total
        lower = clip.origin
        upper = clip.origin + clip.size
        var phase = phase.truncatingRemainder(dividingBy: total)
        if phase < 0 { phase += total }
        var index = 0
        var paint = true
        while phase >= pattern[index] {
            phase -= pattern[index]
            paint.toggle()
            index = index + 1 == pattern.count ? 0 : index + 1
        }
        seedIndex = index
        seedPaint = paint
        seedRemaining = pattern[index] - phase
    }

    func moveto(_ position: SIMD2<Float>, _ attribute: RBStroke.Point) {
        initialPosition = position
        initialAttribute = attribute
        index = seedIndex
        paint = seedPaint
        remaining = seedRemaining
        self.position = position
        self.attribute = attribute
        newPiece = true
    }

    func tangent(_ direction: SIMD2<Float>, _ kind: Int) {
        if kind == 0 {
            initialTangent = direction
            latestTangent = direction
        } else if kind == 1 {
            finalTangent = direction
        }
    }

    func skipto(_ position: SIMD2<Float>, _ attribute: RBStroke.Point) {
        // Clipping before dash subdivision loses the distance needed to
        // advance the pattern. The dasher must receive every source segment.
        fatalError("A dash consumer cannot receive skipped source segments")
    }

    func closepath(_ join: Int16) {
        if !newPiece {
            if let latestTangent { consumer.tangent(latestTangent, 1) }
            initialTangent = nil
            finalTangent = nil
            latestTangent = nil
        }
        index = seedIndex
        paint = seedPaint
        remaining = seedRemaining
        position = initialPosition
        attribute = initialAttribute
        newPiece = true
    }

    func lineto(_ position: SIMD2<Float>, _ attribute: RBStroke.Point, _ join: Int16) {
        let direction = position - self.position
        let delta = RBStroke.Point(radius: attribute.radius - self.attribute.radius,
                                   alpha: attribute.alpha - self.attribute.alpha)
        let length = sqrt(direction.x * direction.x + direction.y * direction.y)
        if length <= remaining {
            if paint {
                addPiece(direction, delta, start: 0, end: 1, join: join)
                newPiece = false
            }
            // A fully consumed entry stays current until the next segment.
            // Its zero-length boundary piece still transports the tangent.
            remaining -= length
        } else if length < total * 8192 {
            let inverseLength = Float(1) / length
            var start: Float = 0
            var end = remaining
            while end < length {
                if paint {
                    addPiece(direction, delta, start: start * inverseLength,
                             end: end * inverseLength, join: end == length ? join : 1)
                }
                paint.toggle()
                index = index + 1 == pattern.count ? 0 : index + 1
                remaining = pattern[index]
                newPiece = true
                start = end
                end = start + remaining
            }
            if start < length {
                if paint {
                    addPiece(direction, delta, start: start * inverseLength, end: 1, join: join)
                    newPiece = false
                }
                remaining = (start - length) + remaining
            }
        }
        self.position = position
        self.attribute = attribute
    }

    private func addPiece(_ direction: SIMD2<Float>, _ delta: RBStroke.Point,
                          start: Float, end: Float, join: Int16) {
        func position(_ fraction: Float) -> SIMD2<Float> {
            SIMD2(self.position.x.addingProduct(direction.x, fraction),
                  self.position.y.addingProduct(direction.y, fraction))
        }
        func attribute(_ fraction: Float) -> RBStroke.Point {
            .init(radius: self.attribute.radius.addingProduct(delta.radius, fraction),
                  alpha: self.attribute.alpha.addingProduct(delta.alpha, fraction))
        }
        let first = position(start)
        let last = position(end)
        if newPiece {
            consumer.tangent(start < 0.00001 ? (initialTangent ?? direction) : direction, 0)
            consumer.moveto(first, attribute(start))
        }
        if min(first.x, last.x) > upper.x || max(first.x, last.x) < lower.x ||
            min(first.y, last.y) > upper.y || max(first.y, last.y) < lower.y {
            consumer.skipto(last, attribute(end))
        } else {
            consumer.lineto(last, attribute(end), join)
        }
        consumer.tangent(end > 0.99999 ? (finalTangent ?? direction) : direction, 1)
    }
}
