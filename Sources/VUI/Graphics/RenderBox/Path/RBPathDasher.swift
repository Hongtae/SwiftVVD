//
//  File: RBPathDasher.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation

final class RBPathDasher: RBPathConsumer {
    typealias Point = SIMD2<Double>
    let destination: any RBPathConsumer
    private let dash: [Double]
    private let inverse = SIMD4<Double>(1, -0.0, -0.0, 1)
    private let initialOn: Bool
    private let initialIndex: Int
    private let initialRemaining: Double
    private var start = Point.zero
    private var current = Point.zero
    private var on: Bool
    private var index: Int
    private var remaining: Double
    private var needsMove = true

    init(dash input: [Double], phase initialPhase: Double, destination: any RBPathConsumer) {
        self.destination = destination
        var dash = input.map(abs)
        if dash.count % 2 != 0 { dash += dash }
        var total = 0.0
        for d in dash { total = d + total }
        var phase = initialPhase, on = true, index = 0, remaining = 0.0
        if total < 0x1p-52 { dash.removeAll() }
        else if !dash.isEmpty {
            phase = phase.truncatingRemainder(dividingBy: total)
            if !phase.isFinite { phase = 0 }
            while phase < 0 { phase += total }
            while phase >= dash[index] {
                if phase == 0 && dash[index] == 0 { break }
                phase -= dash[index]
                on.toggle()
                index = (index + 1) % dash.count
            }
            remaining = dash[index] - phase
        }
        self.dash = dash
        initialOn = on
        initialIndex = index
        initialRemaining = remaining
        self.on = on
        self.index = index
        self.remaining = remaining
    }
    private func reset() {
        on = initialOn
        index = initialIndex
        remaining = initialRemaining
        current = start
        needsMove = true
    }
    func moveto(_ p: Point) {
        if dash.isEmpty { destination.moveto(p) }
        else {
            start = p
            reset()
        }
    }
    func lineto(_ p: Point) {
        if dash.isEmpty { destination.lineto(p) }
        else {
            append(RBPathLineSegment(start: current, end: p))
            current = p
        }
    }
    func quadto(_ c: Point, _ p: Point) {
        if dash.isEmpty { destination.quadto(c, p) }
        else {
            append(RBPathQuadratic(current, c, p))
            current = p
        }
    }
    func cubeto(_ a: Point, _ b: Point, _ p: Point) {
        if dash.isEmpty { destination.cubeto(a, b, p) }
        else {
            append(RBPathCubic(current, a, b, p))
            current = p
        }
    }
    func closepath() {
        if dash.isEmpty { destination.closepath() }
        else {
            append(RBPathLineSegment(start: current, end: start))
            reset()
        }
    }
    func endpath() { destination.endpath() }

    private func emit<C: RBPathCurve>(_ curve: C, from start: Double, to end: Double) {
        let t = curve.transformed(inverse).index(start)
        let (_, right) = curve.split(t)
        if needsMove { destination.moveto(right.start) }
        if start == end {
            var d = right.derivative(0)
            if d != .zero {
                let square = curve.fusedDerivativeLength
                    ? (d.x * d.x).addingProduct(d.y, d.y) : RBPathGeometry.lengthSquared(d)
                d /= sqrt(square)
            }
            destination.lineto(RBPathGeometry.fused(right.start, d, 0x1p-16))
        } else {
            let t = right.transformed(inverse).index(end - start)
            let (left, _) = right.split(t)
            left.emit(to: destination)
        }
    }
    private func append<C: RBPathCurve>(_ curve: C) {
        let length = curve.measuredLength(inverse)
        if length == 0 { return }
        if length <= remaining {
            if on {
                emit(curve, from: 0, to: length)
                needsMove = false
            }
            remaining -= length
            return
        }
        var position = 0.0
        while position + remaining < length {
            if on { emit(curve, from: position, to: position + remaining) }
            position = remaining + position
            on.toggle()
            index = (index + 1) % dash.count
            remaining = dash[index]
            needsMove = true
        }
        if position < length {
            if on {
                emit(curve, from: position, to: length)
                needsMove = false
            }
            remaining = (position - length) + remaining
        }
    }
}

final class RBPathDasherStroker: RBPathConsumer {
    let stroker: RBPathStroker
    let dasher: RBPathDasher

    init(width: Float, cap: CGLineCap, join: CGLineJoin, miterLimit: Float,
         dash: [Double], phase: Float, destination: any RBPathConsumer) {
        stroker = RBPathStroker(width: Double(width), cap: cap, join: join,
                               miterLimit: Double(miterLimit), destination: destination)
        dasher = RBPathDasher(dash: dash, phase: Double(phase), destination: stroker)
    }
    func endpath() { dasher.endpath() }
    func closepath() { dasher.closepath() }
    func moveto(_ p: SIMD2<Double>) { dasher.moveto(p) }
    func lineto(_ p: SIMD2<Double>) { dasher.lineto(p) }
    func quadto(_ c: SIMD2<Double>, _ p: SIMD2<Double>) { dasher.quadto(c, p) }
    func cubeto(_ a: SIMD2<Double>, _ b: SIMD2<Double>, _ p: SIMD2<Double>) {
        dasher.cubeto(a, b, p)
    }
}
