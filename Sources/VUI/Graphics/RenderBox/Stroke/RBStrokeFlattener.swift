//
//  File: RBStrokeFlattener.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation

struct RBStrokeFlattener<Consumer: RBStrokeLineConsumer> {
    let consumer: Consumer
    let lineCap: CGLineCap
    let lineJoin: CGLineJoin
    let squaredMiterLimit: Float
    let countScale: Float
    let flatness: Float
    private let lower: SIMD2<Float>
    private let upper: SIMD2<Float>
    private let clipped: Bool
    private var initialPosition = SIMD2<Float>.zero
    private var initialAttribute = RBStroke.Point(radius: 0, alpha: 1)
    private var initialDirection = SIMD2<Float>.zero
    private var currentPosition = SIMD2<Float>.zero
    private var currentAttribute = RBStroke.Point(radius: 0, alpha: 1)
    private var pendingPosition: SIMD2<Float>?
    private var pendingAttribute = RBStroke.Point(radius: 0, alpha: 1)
    private var pendingDirection = SIMD2<Float>.zero
    private var pendingJoin: Int16 = 1
    private var initialTangentPending = true
    private var finalTangentPending = false
    private var emptyLine = false
    private var emptyLinePending = false
    private var hasLine = false

    init(consumer: Consumer, lineCap: CGLineCap, lineJoin: CGLineJoin,
         miterLimit: Float, countScale: Float, flatness: Float = 0.25,
         clip: RBRect = .infinite) {
        self.consumer = consumer
        self.lineCap = lineCap
        self.lineJoin = lineJoin
        squaredMiterLimit = miterLimit * miterLimit
        self.countScale = countScale
        self.flatness = flatness
        lower = clip.origin
        upper = clip.origin + clip.size
        clipped = !(abs(clip.size.x) >= .greatestFiniteMagnitude ||
                    abs(clip.size.y) >= .greatestFiniteMagnitude)
    }

    private func outside(_ first: SIMD2<Float>, _ second: SIMD2<Float>) -> Bool {
        min(first.x, second.x) > upper.x || max(first.x, second.x) < lower.x ||
            min(first.y, second.y) > upper.y || max(first.y, second.y) < lower.y
    }

    private mutating func clearTangent() {
        initialTangentPending = false
        finalTangentPending = false
    }

    private mutating func firstTangent(_ direction: SIMD2<Float>) {
        if initialTangentPending {
            initialDirection = direction
            consumer.tangent(direction, 0)
            clearTangent()
        }
    }

    private mutating func finalTangent(_ direction: SIMD2<Float>) {
        pendingDirection = direction
        initialTangentPending = false
        finalTangentPending = true
    }

    private var styleJoin: Int16 {
        lineJoin == .miter ? 0 : lineJoin == .round ? 1 : 2
    }

    private mutating func hold(_ position: SIMD2<Float>, _ attribute: RBStroke.Point,
                               _ join: Int16) {
        pendingPosition = position
        pendingAttribute = attribute
        pendingJoin = join
        emptyLinePending = false
    }

    mutating func moveto(_ position: SIMD2<Float>, _ attribute: RBStroke.Point) {
        flush(terminal: true)
        if finalTangentPending { consumer.tangent(pendingDirection, 1) }
        initialPosition = position
        initialAttribute = attribute
        initialDirection = .zero
        currentPosition = position
        currentAttribute = attribute
        initialTangentPending = true
        finalTangentPending = false
        emptyLine = true
        emptyLinePending = false
        hasLine = false
        consumer.moveto(position, attribute)
    }

    mutating func lineto(_ position: SIMD2<Float>, _ attribute: RBStroke.Point) {
        let start = currentPosition
        guard position != start else {
            if emptyLine, lineCap == .round { emptyLinePending = true }
            return
        }
        currentPosition = position
        currentAttribute = attribute
        emptyLine = false
        let direction = position - start
        flush(terminal: false, direction: direction)
        if clipped, outside(start, position) {
            clearTangent()
            consumer.skipto(position, attribute)
            return
        }
        firstTangent(direction)
        hold(position, attribute, attribute.radius > flatness ? styleJoin : 1)
        finalTangent(direction)
    }

    mutating func quadto(_ control: SIMD2<Float>, _ end: SIMD2<Float>,
                         _ attribute: RBStroke.Point) -> Bool {
        let twice = control * 2
        return cubeto((currentPosition + twice) * (Float(1) / 3),
                      (end + twice) * (Float(1) / 3), end, attribute)
    }

    mutating func cubeto(_ first: SIMD2<Float>, _ second: SIMD2<Float>,
                         _ end: SIMD2<Float>, _ attribute: RBStroke.Point) -> Bool {
        let start = currentPosition
        if first == start, second == start, end == start {
            lineto(end, attribute)
            return true
        }
        func tangent(_ a: SIMD2<Float>, _ b: SIMD2<Float>, _ c: SIMD2<Float>) -> SIMD2<Float> {
            if a.x * a.x + a.y * a.y >= 0.00001 { return a }
            return b.x * b.x + b.y * b.y >= 0.00001 ? b : c
        }
        let initial = tangent(first - start, second - start, end - start)
        let final = tangent(end - second, end - first, end - start)
        let startAttribute = currentAttribute
        currentPosition = end
        currentAttribute = attribute
        emptyLine = false
        flush(terminal: false, direction: initial)

        var clipSegments = false
        if clipped {
            let hullLower = SIMD2(min(start.x, first.x, second.x, end.x),
                                  min(start.y, first.y, second.y, end.y))
            let hullUpper = SIMD2(max(start.x, first.x, second.x, end.x),
                                  max(start.y, first.y, second.y, end.y))
            if outside(hullLower, hullUpper) {
                clearTangent()
                consumer.skipto(end, attribute)
                return true
            }
            var lo = SIMD2(min(start.x, end.x), min(start.y, end.y))
            var hi = SIMD2(max(start.x, end.x), max(start.y, end.y))
            if min(first.x, second.x) < lo.x || max(first.x, second.x) > hi.x ||
                min(first.y, second.y) < lo.y || max(first.y, second.y) > hi.y {
                (lo, hi) = RBPathBoundingRect.cubic(start, first, second, end)
            }
            if outside(lo, hi) {
                clearTangent()
                consumer.skipto(end, attribute)
                return true
            }
            clipSegments = lo.x < lower.x || lo.y < lower.y || hi.x > upper.x || hi.y > upper.y
        }
        let a = (second - (first + first)) + start
        let b = (first - (second + second)) + end
        let curvature = SIMD2(max(abs(a.x), abs(b.x)), max(abs(a.y), abs(b.y)))
        let squared = curvature.x * curvature.x + curvature.y * curvature.y
        let root = squared == 0 ? 0 : Self.reciprocalRoot(Self.reciprocalRoot(squared, steps: 1), steps: 1)
        guard root.isFinite else { return false }
        let count = Int(min((root * countScale).rounded(.up), 1024))
        if count < 1, start == end { return true }

        var skipped: (SIMD2<Float>, RBStroke.Point)?
        func segment(_ previous: SIMD2<Float>, _ position: SIMD2<Float>,
                     _ point: RBStroke.Point, last: Bool = false) {
            if clipSegments, outside(previous, position) {
                skipped = (position, point)
                clearTangent()
                return
            }
            flush(terminal: false)
            if let pending = skipped {
                clearTangent()
                consumer.skipto(pending.0, pending.1)
                skipped = nil
            }
            firstTangent(initial)
            hold(position, point, last && point.radius > flatness ? styleJoin : 1)
        }
        var previous = start
        if count > 1 {
            var iterator = RBCubicIterator(start, first, second, end, count: count)
            let inverseCount = RBFloatMath.reciprocal(Float(count))
            let step = RBStroke.Point(radius: (attribute.radius - startAttribute.radius) * inverseCount,
                                      alpha: (attribute.alpha - startAttribute.alpha) * inverseCount)
            var point = startAttribute
            for _ in 1..<count {
                previous = iterator.position
                iterator.advance()
                point.radius += step.radius
                point.alpha += step.alpha
                segment(previous, iterator.position, point)
            }
            previous = iterator.position
        }
        segment(previous, end, attribute, last: true)
        if let skipped {
            flush(terminal: false)
            consumer.skipto(skipped.0, skipped.1)
        } else {
            finalTangent(final)
        }
        return true
    }

    private static func reciprocalRoot(_ value: Float, steps: Int = 2) -> Float {
        if value == 0 { return .infinity }
        if value == .infinity { return 0 }
        guard value > 0 && value.isFinite else { return .nan }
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
            result *= Float(3).addingProduct(-value, result * result) * 0.5
        }
        return result
    }

    private func limitedJoin(_ incoming: SIMD2<Float>, _ outgoing: SIMD2<Float>) -> Int16 {
        let a = incoming * incoming
        let b = outgoing * outgoing
        let product = Self.reciprocalRoot(b.x + b.y) * Self.reciprocalRoot(a.x + a.y)
        let cosine = ((incoming.x * outgoing.x) * product) + ((incoming.y * outgoing.y) * product)
        if cosine > 0.99 { return 1 }
        return (1 + cosine) * squaredMiterLimit < 2 ? 2 : 0
    }

    private mutating func flush(terminal: Bool, direction: SIMD2<Float>? = nil) {
        if terminal, flushEmptyLine() { return }
        guard let position = pendingPosition else { return }
        var join: Int16 = terminal ? 1 : pendingJoin
        if !terminal, join == 0, finalTangentPending, let direction {
            join = limitedJoin(pendingDirection, direction)
        }
        consumer.lineto(position, pendingAttribute, join)
        pendingPosition = nil
        hasLine = true
    }

    private mutating func flushEmptyLine() -> Bool {
        guard emptyLine, emptyLinePending else { return false }
        let direction = SIMD2<Float>(1, 0)
        consumer.tangent(direction, 0)
        consumer.lineto(initialPosition, initialAttribute, 1)
        consumer.tangent(direction, 1)
        clearTangent()
        emptyLinePending = false
        hasLine = true
        return true
    }

    mutating func endpath() {
        flush(terminal: true)
        if finalTangentPending {
            consumer.tangent(pendingDirection, 1)
            clearTangent()
        }
    }

    mutating func closepath() {
        let previous = currentPosition
        lineto(initialPosition, initialAttribute)
        flush(terminal: false, direction: initialDirection)
        var join: Int16 = 1
        if hasLine {
            join = pendingJoin
            if join == 0 {
                var direction = initialPosition - previous
                if direction == .zero { direction = finalTangentPending ? pendingDirection : .zero }
                join = limitedJoin(direction, initialDirection)
            }
        }
        consumer.closepath(join)
    }
}
