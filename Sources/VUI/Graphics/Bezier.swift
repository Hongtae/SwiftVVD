//
//  File: Bezier.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

struct BezierIntersections {
    private(set) var count = 0
    private var first: CGFloat = 0
    private var second: CGFloat = 0
    private var third: CGFloat = 0

    @inline(__always)
    mutating func append(_ value: CGFloat) {
        switch count {
        case 0: first = value
        case 1: second = value
        case 2: third = value
        default: preconditionFailure("Bezier intersections exceed cubic degree")
        }
        count += 1
    }

    @inline(__always)
    mutating func sort() {
        if count > 1, second < first {
            let value = first
            first = second
            second = value
        }
        if count > 2 {
            if third < second {
                let value = second
                second = third
                third = value
            }
            if second < first {
                let value = first
                first = second
                second = value
            }
        }
    }

    @inline(__always)
    subscript(index: Int) -> CGFloat {
        switch index {
        case 0 where count > 0: first
        case 1 where count > 1: second
        case 2 where count > 2: third
        default: preconditionFailure("Bezier intersection index out of range")
        }
    }

    // Retain multiplicity for a tangent. A constant equation has no
    // isolated roots, including a segment coincident with the curve.
    fileprivate static func quadraticRoots(a: CGFloat, b: CGFloat, c: CGFloat) -> Self {
        var roots = Self()
        if a == 0 {
            if b != 0 { roots.append(-c / b) }
            return roots
        }

        let discriminant = b * b - 4 * a * c
        guard discriminant >= 0 else { return roots }
        if discriminant == 0 {
            let t = -b / (2 * a)
            roots.append(t)
            roots.append(t)
        } else {
            // Recover the smaller root from the product of the roots.
            // This also handles a nearly linear projection without a cutoff.
            let d = sqrt(discriminant)
            let q = -0.5 * (b + (b < 0 ? -d : d))
            roots.append(q / a)
            roots.append(c / q)
        }
        return roots
    }
}

struct QuadraticBezier {
    let p0: CGPoint     // start point
    let p1: CGPoint     // control point
    let p2: CGPoint     // end point

    func split(_ t: CGFloat) -> (Self, Self) {
        let ab = lerp(p0, p1, t)
        let bc = lerp(p1, p2, t)
        let p = lerp(ab, bc, t)

        return (Self(p0: p0, p1: ab, p2: p), Self(p0: p, p1: bc, p2: p2))
    }

    func subdivide(_ subdivide: Int) -> [Self] {
        var curves: [Self] = []
        curves.append(self)
        var subdivide = subdivide
        while subdivide > 0 {
            var divided: [Self] = []
            divided.reserveCapacity(curves.count * 2)
            curves.forEach {
                let c = $0.split(0.5)
                divided.append(c.0)
                divided.append(c.1)
            }
            curves = divided
            subdivide = subdivide - 1
        }
        return curves
    }

    var lengthOfPointSegments: CGFloat {
        let a = (p0 - p1).magnitude
        let b = (p1 - p2).magnitude
        let c = (p2 - p0).magnitude
        return (a + b + c)
    }

    func approximateLength(subdivide: Int = 0) -> CGFloat {
        guard subdivide > 0 else {
            return lengthOfPointSegments * 0.5
        }

        var sumOfPointSegments: CGFloat = 0
        accumulatePointSegmentLength(
            subdivide: subdivide,
            into: &sumOfPointSegments
        )
        return sumOfPointSegments * 0.5
    }

    private func accumulatePointSegmentLength(
        subdivide: Int,
        into length: inout CGFloat
    ) {
        if subdivide > 0 {
            let halves = split(0.5)
            halves.0.accumulatePointSegmentLength(
                subdivide: subdivide - 1,
                into: &length
            )
            halves.1.accumulatePointSegmentLength(
                subdivide: subdivide - 1,
                into: &length
            )
        } else {
            length += lengthOfPointSegments
        }
    }

    func interpolate(_ t: CGFloat) -> CGPoint {
        let t2 = t * t
        let u = 1.0 - t
        let u2 = u * u
        let x = (p0.x * u2) + (p1.x * u * t * 2) + (p2.x * t2)
        let y = (p0.y * u2) + (p1.y * u * t * 2) + (p2.y * t2)
        return CGPoint(x: x, y: y)
    }

    func interpolate(_ t: CGPoint) -> CGPoint {
        let t2 = t * t
        let u = CGPoint(x: 1.0 - t.x, y: 1.0 - t.y)
        let u2 = u * u
        return (p0 * u2) + (p1 * u * t * 2) + (p2 * t2)
    }

    func tangent(_ t: CGFloat) -> CGPoint {
        // B'(t) = 2*(1-t)(p1-p0) + 2*(p2-p1)*t
        let u = 1.0 - t
        return ((p1 - p0) * u + (p2 - p1) * t) * 2
    }

    func tangent(_ t: CGPoint) -> CGPoint {
        let u = CGPoint(x: 1.0 - t.x, y: 1.0 - t.y)
        return ((p1 - p0) * u + (p2 - p1) * t) * 2
    }

    var boundingBox: CGRect {
        var minX = min(p0.x, p2.x)
        var minY = min(p0.y, p2.y)
        var maxX = max(p0.x, p2.x)
        var maxY = max(p0.y, p2.y)

        let dX = p0.x - 2 * p1.x + p2.x
        if dX.magnitude > .ulpOfOne {
            let tx = (p0.x - p1.x) / dX
            if tx > 0 && tx < 1 {
                let x = interpolate(tx).x
                minX = min(minX, x)
                maxX = max(maxX, x)
            }
        }

        let dY = p0.y - 2 * p1.y + p2.y
        if dY.magnitude > .ulpOfOne {
            let ty = (p0.y - p1.y) / dY
            if ty > 0 && ty < 1 {
                let y = interpolate(ty).y
                minY = min(minY, y)
                maxY = max(maxY, y)
            }
        }

        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    @inline(__always)
    private func isLineSegmentIntersection(
        _ t: CGFloat,
        begin: CGPoint,
        end: CGPoint
    ) -> Bool {
        guard t >= 0 && t <= 1 else { return false }

        // pt: intersection point with infinite line
        let point = interpolate(t)

        // line segment bound check.
        let s: CGFloat
        if end.x - begin.x != 0 { // not vertical line
            s = (point.x - begin.x) / (end.x - begin.x)
        } else {
            s = (point.y - begin.y) / (end.y - begin.y)
        }
        return s >= 0 && s <= 1
    }

    func intersectLineSegment(
        _ begin: CGPoint,
        _ end: CGPoint
    ) -> BezierIntersections {
        // Project the curve onto the segment normal in local coordinates.
        // Translating the curve and line together preserves all three terms.
        let nx = end.y - begin.y, ny = begin.x - end.x
        let dx = p1.x - p0.x, dy = p1.y - p0.y
        let a = nx * (p2.x - p1.x - dx) + ny * (p2.y - p1.y - dy)
        let b = 2 * (nx * dx + ny * dy)
        let c = nx * (p0.x - begin.x) + ny * (p0.y - begin.y)
        let roots = BezierIntersections.quadraticRoots(a: a, b: b, c: c)
        var intersections = BezierIntersections()
        for index in 0..<roots.count {
            let t = roots[index]
            if isLineSegmentIntersection(t, begin: begin, end: end) {
                intersections.append(t)
            }
        }
        intersections.sort()
        return intersections
    }

    func applying(_ t: CGAffineTransform) -> QuadraticBezier {
        QuadraticBezier(p0: self.p0.applying(t),
                        p1: self.p1.applying(t),
                        p2: self.p2.applying(t))
    }

    func reversed() -> QuadraticBezier {
        QuadraticBezier(p0: self.p2, p1: self.p1, p2: self.p0)
    }
}

struct CubicBezier {
    let p0: CGPoint     // start point
    let p1: CGPoint     // control point 1
    let p2: CGPoint     // control point 2
    let p3: CGPoint     // end point

    func split(_ t: CGFloat) -> (Self, Self) {
        let ab = lerp(p0, p1, t)
        let bc = lerp(p1, p2, t)
        let cd = lerp(p2, p3, t)

        let abbc = lerp(ab, bc, t)
        let bccd = lerp(bc, cd, t)

        let p = lerp(abbc, bccd, t)

        return (Self(p0: p0, p1: ab, p2: abbc, p3: p),
                Self(p0: p, p1: bccd, p2: cd, p3: p3))
    }

    func subdivide(_ subdivide: Int) -> [Self] {
        var curves: [Self] = []
        curves.append(self)
        var subdivide = subdivide
        while subdivide > 0 {
            var divided: [Self] = []
            divided.reserveCapacity(curves.count * 2)
            curves.forEach {
                let c = $0.split(0.5)
                divided.append(c.0)
                divided.append(c.1)
            }
            curves = divided
            subdivide = subdivide - 1
        }
        return curves
    }

    var lengthOfPointSegments: CGFloat {
        let a = (p0 - p1).magnitude
        let b = (p1 - p2).magnitude
        let c = (p2 - p3).magnitude
        let d = (p3 - p0).magnitude
        return (a + b + c + d)
    }

    func approximateLength(subdivide: Int = 0) -> CGFloat {
        guard subdivide > 0 else {
            return lengthOfPointSegments * 0.5
        }

        var sumOfPointSegments: CGFloat = 0
        accumulatePointSegmentLength(
            subdivide: subdivide,
            into: &sumOfPointSegments
        )
        return sumOfPointSegments * 0.5
    }

    private func accumulatePointSegmentLength(
        subdivide: Int,
        into length: inout CGFloat
    ) {
        if subdivide > 0 {
            let halves = split(0.5)
            halves.0.accumulatePointSegmentLength(
                subdivide: subdivide - 1,
                into: &length
            )
            halves.1.accumulatePointSegmentLength(
                subdivide: subdivide - 1,
                into: &length
            )
        } else {
            length += lengthOfPointSegments
        }
    }

    func interpolate(_ t: CGFloat) -> CGPoint {
        let t2 = t * t
        let t3 = t2 * t
        let u = 1.0 - t
        let u2 = u * u
        let u3 = u2 * u
        let x = (p0.x * u3) + (p1.x * t * u2 * 3)
            + (p2.x * t2 * u * 3) + (p3.x * t3)
        let y = (p0.y * u3) + (p1.y * t * u2 * 3)
            + (p2.y * t2 * u * 3) + (p3.y * t3)
        return CGPoint(x: x, y: y)
    }

    func interpolate(_ t: CGPoint) -> CGPoint {
        let t2 = t * t
        let t3 = t2 * t
        let u = CGPoint(x: 1.0 - t.x, y: 1.0 - t.y)
        let u2 = u * u
        let u3 = u2 * u
        return (p0 * u3) + (p1 * t * u2 * 3) + (p2 * t2 * u * 3) + (p3 * t3)
    }

    func tangent(_ t: CGFloat) -> CGPoint {
        // dP(t) / dt =  -3(1-t)^2 * P0 + 3(1-t)^2 * P1 - 6t(1-t) * P1 - 3t^2 * P2 + 6t(1-t) * P2 + 3t^2 * P3 
        let t2 = t * t
        let u = 1.0 - t
        let u2 = u * u
        return (p0 * u2 * -3) + (p1 * u2 * 3) - (p1 * u * t * 6) - (p2 * t2 * 3) + (p2 * u * t * 6) + (p3 * t2 * 3)
    }

    func tangent(_ t: CGPoint) -> CGPoint {
        let t2 = t * t
        let u = CGPoint(x: 1.0 - t.x, y: 1.0 - t.y)
        let u2 = u * u
        return (p0 * u2 * -3) + (p1 * u2 * 3) - (p1 * u * t * 6) - (p2 * t2 * 3) + (p2 * u * t * 6) + (p3 * t2 * 3)
    }

    @inline(__always)
    private static func derivativeRoots(
        a: CGFloat,
        b: CGFloat,
        c: CGFloat,
        determinant: CGFloat
    ) -> (count: Int, first: CGFloat, second: CGFloat) {
        if determinant < 0 { return (0, 0, 0) }
        if a.magnitude < .ulpOfOne {
            if b.magnitude < .ulpOfOne { return (0, 0, 0) }
            return (1, -c / b, 0)
        }
        if determinant.magnitude < .ulpOfOne {
            return (1, -b / (a * 2), 0)
        }

        let squareRoot = sqrt(determinant)
        let denominator = a * 2
        return (
            2,
            (-b + squareRoot) / denominator,
            (-b - squareRoot) / denominator
        )
    }

    var boundingBox: CGRect {
        //X = At^3 + Bt^2 + Ct + D
        //where A,B,C,D: (D = p0)
        let a = p3 - p2 * 3 + p1 * 3 - p0
        let b = p2 * 3 - p1 * 6 + p0 * 3
        let c = p1 * 3 - p0 * 3
        
        // Derivative coefficients: X'(t) = 3at^2 + 2bt + c = 0
        let a_der = a * 3
        let b_der = b * 2
        let c_der = c
        
        let determinant = b_der * b_der - a_der * c_der * 4

        let curve = {
            (p0: CGFloat, p1: CGFloat, p2: CGFloat, p3: CGFloat, t: CGFloat) -> CGFloat in
            let t2 = t * t
            let t3 = t2 * t
            return (p3 - 3 * p2 + 3 * p1 - p0) * t3
            + (3 * p2 - 6 * p1 + 3 * p0) * t2
            + (3 * p1 - 3 * p0) * t
            + (p0)
        }

        var minX = min(p0.x, p3.x)
        var minY = min(p0.y, p3.y)
        var maxX = max(p0.x, p3.x)
        var maxY = max(p0.y, p3.y)

        let xRoots = Self.derivativeRoots(
            a: a_der.x,
            b: b_der.x,
            c: c_der.x,
            determinant: determinant.x
        )
        if xRoots.count > 0 {
            let t = xRoots.first
            if t > 0 && t < 1 {
                let x = curve(p0.x, p1.x, p2.x, p3.x, t)
                minX = min(x, minX)
                maxX = max(x, maxX)
            }
        }
        if xRoots.count > 1 {
            let t = xRoots.second
            if t > 0 && t < 1 {
                let x = curve(p0.x, p1.x, p2.x, p3.x, t)
                minX = min(x, minX)
                maxX = max(x, maxX)
            }
        }

        let yRoots = Self.derivativeRoots(
            a: a_der.y,
            b: b_der.y,
            c: c_der.y,
            determinant: determinant.y
        )
        if yRoots.count > 0 {
            let t = yRoots.first
            if t > 0 && t < 1 {
                let y = curve(p0.y, p1.y, p2.y, p3.y, t)
                minY = min(y, minY)
                maxY = max(y, maxY)
            }
        }
        if yRoots.count > 1 {
            let t = yRoots.second
            if t > 0 && t < 1 {
                let y = curve(p0.y, p1.y, p2.y, p3.y, t)
                minY = min(y, minY)
                maxY = max(y, maxY)
            }
        }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    @inline(__always)
    private static func sign(_ value: CGFloat) -> CGFloat {
        value < 0 ? -1 : 1
    }

    private static func unitPolynomialRoots(
        a: CGFloat,
        b: CGFloat,
        c: CGFloat,
        d: CGFloat
    ) -> BezierIntersections {
        if a == 0 {
            let candidates = BezierIntersections.quadraticRoots(a: b, b: c, c: d)
            var roots = BezierIntersections()
            for index in 0..<candidates.count {
                let t = candidates[index]
                if t >= 0 && t <= 1 { roots.append(t) }
            }
            return roots
        }
        let invA = 1.0 / a
        let A = b * invA
        let B = c * invA
        let C = d * invA

        let Q = (3 * B - (A * A)) / 9
        let R = (9 * A * B - 27 * C - 2 * (A * A * A)) / 54
        let D = (Q * Q * Q) + (R * R) // polynomial discriminant

        let A3 = A/3
        var roots = BezierIntersections()

        if D >= 0 {
            // complex or duplicate roots
            let sqrt_D = sqrt(D)
            let S = sign(R + sqrt_D) * pow((R + sqrt_D).magnitude, 1.0/3)
            let T = sign(R - sqrt_D) * pow((R - sqrt_D).magnitude, 1.0/3)

            let first = -A3 + (S + T) // real root
            if first >= 0 && first <= 1 {
                roots.append(first)
            }

            let im = (sqrt(3) * (S - T)/2).magnitude // complex part of root pair
            if im == .zero {
                let duplicate = -A3 - (S + T)/2 // real part of complex root
                if duplicate >= 0 && duplicate <= 1 {
                    roots.append(duplicate)
                    roots.append(duplicate)
                }
            }
        } else {
            // distinct real roots
            let th = acos(R / sqrt(-(Q * Q * Q)))
            let sqrt_mQ = sqrt(-Q)
            let first = 2 * sqrt_mQ * cos(th/3) - A3
            let second = 2 * sqrt_mQ * cos((th + 2 * .pi)/3) - A3
            let third = 2 * sqrt_mQ * cos((th + 4 * .pi)/3) - A3
            if first >= 0 && first <= 1 { roots.append(first) }
            if second >= 0 && second <= 1 { roots.append(second) }
            if third >= 0 && third <= 1 { roots.append(third) }
        }
        return roots
    }

    func intersectLineSegment(
        _ begin: CGPoint,
        _ end: CGPoint
    ) -> BezierIntersections {
        let dx = end.x - begin.x, dy = end.y - begin.y
        guard dx != 0 || dy != 0 else { return BezierIntersections() }
        // Only the line determines the roots. In particular, sliding the
        // endpoint of a horizontal ray must not rescale its polynomial.
        let nx = dx == 0 ? 1 : dy
        let ny = dy == 0 ? 1 : -dx
        func project(_ point: CGPoint, from origin: CGPoint) -> CGFloat {
            nx * (point.x - origin.x) + ny * (point.y - origin.y)
        }
        let firstEdge = project(p1, from: p0)
        let secondEdge = project(p2, from: p1)
        let lastEdge = project(p3, from: p2)
        let P0 = (lastEdge - secondEdge) - (secondEdge - firstEdge)
        let P1 = 3 * (secondEdge - firstEdge)
        let P2 = 3 * firstEdge
        let P3 = project(p0, from: begin)

        // Factor an exact endpoint before solving. A root rounded just
        // inside or outside the interval changes which edge owns a join.
        let atStart = P3 == 0
        let atEnd = project(p3, from: begin) == 0
        var roots: BezierIntersections
        if atStart && atEnd {
            let first = project(p1, from: begin)
            let second = project(p2, from: begin)
            guard first != 0 || second != 0 else { return BezierIntersections() }
            roots = BezierIntersections()
            roots.append(0)
            roots.append(1)
            if first != second {
                let t = first / (first - second)
                if t >= 0 && t <= 1 { roots.append(t) }
            }
        } else if atStart {
            roots = Self.unitPolynomialRoots(a: 0, b: P0, c: P1, d: P2)
            roots.append(0)
        } else if atEnd {
            roots = Self.unitPolynomialRoots(a: 0, b: P0, c: P0 + P1, d: -P3)
            roots.append(1)
        } else {
            roots = Self.unitPolynomialRoots(a: P0, b: P1, c: P2, d: P3)
        }
        var intersections = BezierIntersections()
        var index = 0
        while index < roots.count {
            let t = roots[index]
            // Cancellation in the expanded polynomial can move a shared
            // endpoint just outside the segment.
            let pt = interpolate(t)

            // line segment bound check.
            let s: CGFloat
            if end.x - begin.x != 0 { // not vertical line
                s = (pt.x - begin.x) / (end.x - begin.x)
            } else {
                s = (pt.y - begin.y) / (end.y - begin.y)
            }
            if s >= 0 && s <= 1 {
                intersections.append(t)
            }
            index += 1
        }
        intersections.sort()
        return intersections
    }

    func applying(_ t: CGAffineTransform) -> CubicBezier {
        CubicBezier(p0: self.p0.applying(t),
                    p1: self.p1.applying(t),
                    p2: self.p2.applying(t),
                    p3: self.p3.applying(t))
    }

    func reversed() -> CubicBezier {
        CubicBezier(p0: self.p3, p1: self.p2, p2: self.p1, p3: self.p0)
    }
}

// MARK: - Extensions for stroke path offset

extension QuadraticBezier {
    var startDirection: CGPoint {
        var d = p1 - p0
        if d.magnitude < .ulpOfOne { d = p2 - p0 }
        let len = d.magnitude
        return len > .ulpOfOne ? d / len : .zero
    }

    var endDirection: CGPoint {
        var d = p2 - p1
        if d.magnitude < .ulpOfOne { d = p2 - p0 }
        let len = d.magnitude
        return len > .ulpOfOne ? d / len : .zero
    }

    func toCubic() -> CubicBezier {
        CubicBezier(p0: p0,
                     p1: p0 + (p1 - p0) * (2.0 / 3.0),
                     p2: p2 + (p1 - p2) * (2.0 / 3.0),
                     p3: p2)
    }
}

extension CubicBezier {
    var startDirection: CGPoint {
        var d = p1 - p0
        if d.magnitude < .ulpOfOne { d = p2 - p0 }
        if d.magnitude < .ulpOfOne { d = p3 - p0 }
        let len = d.magnitude
        return len > .ulpOfOne ? d / len : .zero
    }

    var endDirection: CGPoint {
        var d = p3 - p2
        if d.magnitude < .ulpOfOne { d = p3 - p1 }
        if d.magnitude < .ulpOfOne { d = p3 - p0 }
        let len = d.magnitude
        return len > .ulpOfOne ? d / len : .zero
    }

    /// Tiller-Hanson offset: offset control points along endpoint normals.
    /// Positive distance offsets to the left (in the direction of the normal).
    func offset(by distance: CGFloat) -> CubicBezier {
        let sd = startDirection
        let ed = endDirection
        if sd.magnitude < .ulpOfOne || ed.magnitude < .ulpOfOne { return self }
        let n0 = CGPoint(x: -sd.y, y: sd.x)
        let n1 = CGPoint(x: -ed.y, y: ed.x)
        return CubicBezier(
            p0: p0 + n0 * distance,
            p1: p1 + n0 * distance,
            p2: p2 + n1 * distance,
            p3: p3 + n1 * distance)
    }

    /// Subdivide then offset each piece for better accuracy.
    func forEachOffsetCurve(
        by distance: CGFloat,
        subdivisions: Int = 2,
        _ body: (CubicBezier) -> Void
    ) {
        if subdivisions > 0 {
            let halves = split(0.5)
            halves.0.forEachOffsetCurve(
                by: distance,
                subdivisions: subdivisions - 1,
                body
            )
            halves.1.forEachOffsetCurve(
                by: distance,
                subdivisions: subdivisions - 1,
                body
            )
        } else {
            body(offset(by: distance))
        }
    }
}
