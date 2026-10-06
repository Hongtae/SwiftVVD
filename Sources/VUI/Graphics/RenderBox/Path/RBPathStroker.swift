//
//  File: RBPathStroker.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation

final class RBPathStroker: RBPathConsumer {
    typealias Point = SIMD2<Double>
    private enum State { case initial, closed, moved, degenerate, active }
    private struct ReverseElement {
        enum Kind { case line, cubic }
        let kind: Kind
        let point: Point
    }

    let destination: any RBPathConsumer
    let lineWidth: Double
    let lineCap: CGLineCap
    let lineJoin: CGLineJoin
    let miterLimit: Double
    private let halfWidth: Double
    private var state = State.initial
    private var firstPoint = Point.zero
    private var firstDirection = Point.zero
    private var firstUnit = Point.zero
    private var accepted = Point.zero
    private var previousDirection = Point.zero
    private var previousUnit = Point.zero
    private var requested = Point.zero
    private var oppositeEnd = Point.zero
    private var opposite: [ReverseElement] = []
    private let kappa = 0.5522847498307935

    init(width: Double, cap: CGLineCap, join: CGLineJoin, miterLimit: Double,
         destination: any RBPathConsumer) {
        lineWidth = width
        halfWidth = width * 0.5
        lineCap = cap
        lineJoin = join
        self.miterLimit = miterLimit
        self.destination = destination
    }

    private func offset(_ n: Point) -> Point {
        Point((-(halfWidth * n.y)).addingProduct(0, n.x),
              (-(0.0 * n.y)).addingProduct(halfWidth, n.x))
    }
    private func tangent(_ n: Point) -> Point {
        Point((halfWidth * n.x).addingProduct(0, n.y),
              (0.0 * n.x).addingProduct(halfWidth, n.y))
    }
    private func unit(_ d: Point, fused: Bool = false) -> Point {
        var n = Point((-0.0 * d.y).addingProduct(d.x, halfWidth),
                      (-0.0 * d.x).addingProduct(d.y, halfWidth))
        if n != .zero {
            let square = fused ? (n.x * n.x).addingProduct(n.y, n.y) : RBPathGeometry.lengthSquared(n)
            n /= sqrt(square)
        }
        return n
    }
    private func push(_ point: Point) { opposite.append(.init(kind: .line, point: point)) }
    private func pushCubic(_ a: Point, _ b: Point, _ p: Point) {
        opposite.append(.init(kind: .cubic, point: a))
        opposite.append(.init(kind: .cubic, point: b))
        opposite.append(.init(kind: .cubic, point: p))
    }
    private func isShort(_ direction: Point, _ old: Point, _ new: Point) -> Bool {
        RBPathGeometry.length(previousDirection) < RBPathGeometry.length(old) ||
        RBPathGeometry.length(direction) < RBPathGeometry.length(new)
    }

    func moveto(_ p: Point) {
        if state == .degenerate || state == .active { endContour() }
        state = .moved
        requested = p
        accepted = p
        firstPoint = p
    }
    func lineto(_ p: Point) {
        if state == .initial { return }
        if state == .closed { state = .moved }
        requested = p
        if addLine(accepted, p) { accepted = p }
    }
    @discardableResult
    private func addLine(_ a: Point, _ b: Point) -> Bool {
        let direction = b - a
        if RBPathGeometry.lengthSquared(direction) <= 1e-8 {
            if state == .moved { state = .degenerate }
            return false
        }
        let n = unit(direction), off = offset(n)
        if state == .active { addJoin(a, direction, n) }
        else {
            state = .active
            firstDirection = direction
            firstUnit = n
            destination.moveto(a + off)
        }
        previousDirection = direction
        previousUnit = n
        push(a - off)
        destination.lineto(b + off)
        oppositeEnd = b - off
        return true
    }

    private func addJoin(_ p: Point, _ d: Point, _ n: Point) {
        switch lineJoin {
        case .miter: miterJoin(p, d, n)
        case .round: roundJoin(p, d, n)
        default: bevelJoin(p, d, n)
        }
    }
    private func bevelJoin(_ p: Point, _ d: Point, _ n: Point) {
        let old = offset(previousUnit), new = offset(n)
        if RBPathGeometry.lengthSquared(old - new) < 0.1 * 0.1 { return }
        oppositeEnd = p - new
        push(p - old)
        if isShort(d, old, new) {
            if previousUnit.y * n.x > previousUnit.x * n.y { push(p) }
            else { destination.lineto(p) }
        }
        destination.lineto(p + new)
    }
    private func miterJoin(_ p: Point, _ d: Point, _ n: Point) {
        let v = previousUnit, old = offset(v), new = offset(n)
        if RBPathGeometry.lengthSquared(old - new) < 0.05 {
            bevelJoin(p, d, n)
            return
        }
        oppositeEnd = p - new
        let dot = (1 + v.x * n.x) + v.y * n.y
        if miterLimit * miterLimit * dot < 2 {
            bevelJoin(p, d, n)
            return
        }
        push(p - old)
        if v.y * n.x > v.x * n.y {
            if isShort(d, old, new) { push(p) }
            if let hit = RBPathGeometry.intersection(p + old, previousDirection, p + new, d) {
                destination.lineto(hit)
            }
        } else {
            if let hit = RBPathGeometry.intersection(p - old, previousDirection, p - new, d) { push(hit) }
            if isShort(d, old, new) { destination.lineto(p) }
        }
        destination.lineto(p + new)
    }
    private func roundJoin(_ p: Point, _ d: Point, _ n: Point) {
        let v = previousUnit, old = offset(v), new = offset(n)
        if RBPathGeometry.lengthSquared(old - new) < 0.05 {
            bevelJoin(p, d, n)
            return
        }
        oppositeEnd = p - new
        let sum = v + n, norm = sqrt((sum.x * sum.x).addingProduct(sum.y, sum.y))
        var k = -1.3333333333333333
        if norm >= 0.001 {
            let factor = 2.6666666666666665 / norm + k
            k = abs(v.y - n.y) > abs(v.x - n.x)
                ? factor * sum.x / (v.y - n.y) : -(sum.y * factor) / (v.x - n.x)
        }
        let a0 = v.x.addingProduct(k, v.y), a1 = (-v.y).addingProduct(k, v.x)
        let c0 = Point((halfWidth * a1).addingProduct(0, a0),
                       (0.0 * a1).addingProduct(halfWidth, a0))
        let b0 = n.x.addingProduct(-k, n.y), b1 = n.y.addingProduct(k, n.x)
        let c1 = Point((-(halfWidth * b1)).addingProduct(0, b0),
                       (-0.0 * b1).addingProduct(halfWidth, b0))
        if v.x * n.y < v.y * n.x && norm >= 0.001 {
            push(p - old)
            if isShort(d, old, new) { push(p) }
            destination.cubeto(p + c0, p + c1, p + new)
        } else {
            pushCubic(p - c1, p - c0, p - old)
            if isShort(d, old, new) { destination.lineto(p) }
            destination.lineto(p + new)
        }
    }
    private func addCap(_ p: Point, _ n: Point, last: Bool) {
        let off = offset(n)
        if lineCap == .butt || RBPathGeometry.lengthSquared(off) <= 0.0025000000000000005 {
            destination.lineto(p - off)
            return
        }
        let t = tangent(n)
        if lineCap == .square {
            destination.lineto((t + off) + p)
            destination.lineto((t - off) + p)
            destination.lineto(p - off)
        } else {
            let kt = t * kappa, ko = off * kappa
            var end = p + t
            destination.cubeto((kt + off) + p, end + ko, end)
            end = p - off
            destination.cubeto((t - ko) + p, end + kt, end)
        }
    }
    private func addPoint(_ p: Point, _ direction: Point) {
        if lineCap == .butt { return }
        let n = unit(direction == .zero ? Point(repeating: 1) : direction)
        let off = offset(n), t = tangent(n)
        if lineCap == .square {
            destination.moveto((off - t) + p)
            destination.lineto((t + off) + p)
            destination.lineto((t - off) + p)
            destination.lineto(p - (t + off))
        } else {
            destination.moveto(p + off)
            let kt = t * kappa, ko = off * kappa
            var end = p + t
            destination.cubeto((kt + off) + p, end + ko, end)
            end = p - off
            destination.cubeto((t - ko) + p, end + kt, end)
            end = p - t
            destination.cubeto(p - (kt + off), end - ko, end)
            end = p + off
            destination.cubeto((ko - t) + p, end - kt, end)
        }
        destination.closepath()
    }
    private func unroll() {
        var count = opposite.count
        while count > 0 {
            switch opposite[count - 1].kind {
            case .line:
                destination.lineto(opposite[count - 1].point)
                count -= 1
            case .cubic:
                precondition(count >= 3)
                destination.cubeto(opposite[count - 3].point, opposite[count - 2].point,
                                   opposite[count - 1].point)
                count -= 3
            }
        }
        opposite.removeAll(keepingCapacity: true)
    }
    private func endContour() {
        if state == .degenerate { addPoint(firstPoint, requested - firstPoint) }
        else if state == .active {
            addCap(accepted, previousUnit, last: true)
            unroll()
            addCap(firstPoint, -firstUnit, last: false)
            destination.closepath()
        }
    }
    func closepath() {
        if state == .initial || state == .closed { return }
        if state == .active {
            addLine(accepted, firstPoint)
            accepted = firstPoint
            addJoin(firstPoint, firstDirection, firstUnit)
            destination.closepath()
            destination.moveto(oppositeEnd)
            unroll()
            destination.closepath()
        } else {
            addPoint(firstPoint, requested - firstPoint)
            accepted = firstPoint
        }
        state = .closed
        requested = firstPoint
    }
    func endpath() {
        if state == .degenerate || state == .active { endContour() }
        destination.endpath()
    }

    func quadto(_ control: Point, _ end: Point) {
        if state == .initial { return }
        if state == .closed { state = .moved }
        requested = end
        let a = RBPathGeometry.fused(control, accepted - control, 1.0 / 3.0)
        let b = RBPathGeometry.fused(control, end - control, 1.0 / 3.0)
        if addCubic(RBPathCubic(accepted, a, b, end)) { accepted = end }
    }
    func cubeto(_ a: Point, _ b: Point, _ end: Point) {
        if state == .initial { return }
        if state == .closed { state = .moved }
        requested = end
        if addCubic(RBPathCubic(accepted, a, b, end)) { accepted = end }
    }
    private func offsetNormal(_ curve: RBPathCubic, _ t: Double) -> Point {
        offset(unit(curve.derivative(t), fused: true))
    }
    private func addCubic(_ c: RBPathCubic) -> Bool {
        let first = c.p1 - c.p0, middle = c.p2 - c.p1, last = c.p3 - c.p2
        if [first, middle, last].allSatisfy({ RBPathGeometry.lengthSquared($0) <= 1e-8 }) {
            if state == .moved { state = .degenerate }
            return false
        }
        let d = c.derivative(0), n = unit(d)
        if state == .active { addJoin(c.p0, d, n) }
        else {
            state = .active
            firstDirection = d
            firstUnit = n
            destination.moveto(c.p0 + offset(n))
        }
        previousDirection = c.derivative(1)
        previousUnit = unit(previousDirection, fused: true)
        let v0 = (middle.y * (c.p2.x - c.p3.x)).addingProduct(c.p3.y - c.p2.y, middle.x)
        let v1 = (middle.x * (c.p0.y - c.p1.y)).addingProduct(c.p1.x - c.p0.x, middle.y)
        let roots = v0 * v1 > 0 ? (-1.0, -1.0) : c.inflectionPoints()
        if roots == (-1, -1) { roundCurve(c) }
        else {
            let (left, remainder) = c.split(roots.0)
            roundCurve(left)
            if roots.1 != -1 {
                let (middle, right) = remainder.split((roots.1 - roots.0) / (1 - roots.0))
                roundCurve(middle)
                roundCurve(right)
            } else { roundCurve(remainder) }
        }
        return true
    }
    private func samePoints(_ a: RBPathCubic, _ b: RBPathCubic) -> Bool {
        a.p0 == b.p0 && a.p1 == b.p1 && a.p2 == b.p2 && a.p3 == b.p3
    }
    private func roundCurve(_ c: RBPathCubic) {
        let a = c.p1 - c.p0, b = c.p2 - c.p1, d = c.p3 - c.p2
        if a.x * b.x + a.y * b.y < 0 || (d.x * b.x).addingProduct(d.y, b.y) < 0 {
            if RBPathGeometry.lengthSquared(a) <= 1e-8 && RBPathGeometry.lengthSquared(b) <= 1e-8 &&
                (d.x * d.x).addingProduct(d.y, d.y) <= 1e-8 {
                push(c.p0 - offsetNormal(c, 0))
                let off = offsetNormal(c, 1)
                destination.lineto(c.p3 + off)
                oppositeEnd = c.p3 - off
                return
            }
            let (left, right) = c.split(0.5)
            if samePoints(left, c) { return }
            roundCurve(left)
            if !samePoints(right, c) { roundCurve(right) }
        } else {
            offsetCurve(c, depth: 4, forward: true)
            offsetCurve(RBPathCubic(c.p3, c.p2, c.p1, c.p0), depth: 4, forward: false)
        }
    }
    private func offsetCurve(_ c: RBPathCubic, depth: Int, forward: Bool) {
        if RBPathGeometry.lengthSquared(c.p3 - c.p0) <= 1e-8 {
            let end = c.p3 + offsetNormal(c, 1)
            if forward { destination.lineto(end) }
            else {
                push(end)
                oppositeEnd = c.p0 + offsetNormal(c, 0)
            }
            return
        }
        let start = c.p0 + offsetNormal(c, 0), end = c.p3 + offsetNormal(c, 1)
        let mid = c.evaluate(0.5) + offsetNormal(c, 0.5)
        let ref = RBPathGeometry.fused(mid, RBPathGeometry.fused(-(start + end), mid, 2), 1.0 / 6.0)
        let a = RBPathGeometry.intersection(start, c.derivative(0), ref, c.derivative(0.5)) ?? ref
        let b = RBPathGeometry.intersection(end, c.derivative(1), ref, c.derivative(0.5)) ?? ref
        if depth > 0 {
            let candidate = RBPathCubic(start, a, b, end)
            for t in [0.5, 0.3, 0.7, 0.1, 0.9] {
                let p = t == 0.5 ? mid : c.evaluate(t) + offsetNormal(c, t)
                if !candidate.isNear(p, at: t, tolerance: 0.1) {
                    let (left, right) = c.split(0.5)
                    if forward {
                        offsetCurve(left, depth: depth - 1, forward: true)
                        offsetCurve(right, depth: depth - 1, forward: true)
                    } else {
                        offsetCurve(right, depth: depth - 1, forward: false)
                        offsetCurve(left, depth: depth - 1, forward: false)
                    }
                    return
                }
            }
        }
        if forward { destination.cubeto(a, b, end) }
        else {
            pushCubic(a, b, end)
            oppositeEnd = start
        }
    }
}
