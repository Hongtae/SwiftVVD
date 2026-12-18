//
//  File: Path.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import Synchronization
import VVD

public enum RoundedCornerStyle: Equatable, Hashable {
    case circular
    case continuous
}

public struct FillStyle: Equatable, Sendable {
    public var isEOFilled: Bool // true: even-odd rule, false: non-zero winding number rule.
    public var isAntialiased: Bool

    public init(eoFill: Bool = false, antialiased: Bool = true) {
        self.isEOFilled = eoFill
        self.isAntialiased = antialiased
    }
}

struct FixedRoundedRect: Equatable {
    enum Radii: Equatable {
        case uniform(CGFloat)
        case elliptic(width: CGFloat, height: CGFloat)
        case uneven(topLeft: CGFloat, topRight: CGFloat,
                    bottomRight: CGFloat, bottomLeft: CGFloat)

        var isZero: Bool {
            switch self {
            case .uniform(let radius): radius == 0
            case let .elliptic(width, height):
                width == 0 && height == 0
            case let .uneven(topLeft, topRight, bottomRight, bottomLeft):
                topLeft == 0 && topRight == 0 && bottomRight == 0 && bottomLeft == 0
            }
        }

        init(cornerSize: CGSize) {
            self = cornerSize.width == cornerSize.height ? .uniform(cornerSize.width) :
                .elliptic(width: cornerSize.width, height: cornerSize.height)
        }

        init(cornerRadii: RectangleCornerRadii) {
            if cornerRadii.topLeft == cornerRadii.topRight &&
                cornerRadii.topRight == cornerRadii.bottomRight &&
                cornerRadii.bottomRight == cornerRadii.bottomLeft {
                self = .uniform(cornerRadii.topLeft)
            } else {
                self = .uneven(topLeft: cornerRadii.topLeft, topRight: cornerRadii.topRight,
                               bottomRight: cornerRadii.bottomRight, bottomLeft: cornerRadii.bottomLeft)
            }
        }

        var cornerSize: CGSize? {
            switch self {
            case .uniform(let radius): CGSize(width: radius, height: radius)
            case let .elliptic(width, height): CGSize(width: width, height: height)
            case .uneven: nil
            }
        }
    }

    var rect: CGRect
    var radii: Radii
    var style: RoundedCornerStyle
}

public struct Path: Equatable {
    public enum Element: Equatable, Sendable {
        case move(to: CGPoint)
        case line(to: CGPoint)
        case quadCurve(to: CGPoint, control: CGPoint)
        case curve(to: CGPoint, control1: CGPoint, control2: CGPoint)
        case closeSubpath
    }

    private struct Projection {
        var boundingBox: CGRect = .null
        var boundingBoxOfPath: CGRect = .null
        var initialPoint: CGPoint?
        var currentPoint: CGPoint?

        mutating func append(_ element: Element) {
            switch element {
            case .move(let p): move(to: p)
            case .line(let p): addLine(to: p)
            case .quadCurve(let p, let c): addQuadCurve(to: p, control: c)
            case .curve(let p, let a, let b): addCurve(to: p, control1: a, control2: b)
            case .closeSubpath: closeSubpath()
            }
        }
        private static func pointBounds(
            _ first: CGPoint,
            _ second: CGPoint
        ) -> (minimum: CGPoint, maximum: CGPoint) {
            (.minimum(first, second), .maximum(first, second))
        }

        private static func pointBounds(
            _ first: CGPoint,
            _ second: CGPoint,
            _ third: CGPoint
        ) -> (minimum: CGPoint, maximum: CGPoint) {
            (
                .minimum(.minimum(first, second), third),
                .maximum(.maximum(first, second), third)
            )
        }

        private static func pointBounds(
            _ first: CGPoint,
            _ second: CGPoint,
            _ third: CGPoint,
            _ fourth: CGPoint
        ) -> (minimum: CGPoint, maximum: CGPoint) {
            (
                .minimum(.minimum(first, second), .minimum(third, fourth)),
                .maximum(.maximum(first, second), .maximum(third, fourth))
            )
        }

        private static func expand(
            _ rect: inout CGRect,
            minimum: CGPoint,
            maximum: CGPoint
        ) {
            guard !rect.isInfinite else { return }
            if rect.isNull {
                rect = CGRect(
                    origin: minimum,
                    size: CGSize(maximum - minimum)
                )
            } else {
                let minX = min(minimum.x, rect.minX)
                let minY = min(minimum.y, rect.minY)
                let maxX = max(maximum.x, rect.maxX)
                let maxY = max(maximum.y, rect.maxY)
                rect = CGRect(
                    x: minX,
                    y: minY,
                    width: maxX - minX,
                    height: maxY - minY
                )
            }
        }

        mutating func move(to point: CGPoint) {
            initialPoint = point
            currentPoint = point
            Self.expand(&boundingBox, minimum: point, maximum: point)
            Self.expand(&boundingBoxOfPath, minimum: point, maximum: point)
        }

        mutating func addLine(to point: CGPoint) {
            if let currentPoint {
                self.currentPoint = point
                let bounds = Self.pointBounds(currentPoint, point)
                Self.expand(
                    &boundingBox,
                    minimum: bounds.minimum,
                    maximum: bounds.maximum
                )
                Self.expand(
                    &boundingBoxOfPath,
                    minimum: bounds.minimum,
                    maximum: bounds.maximum
                )
            }
        }

        mutating func addQuadCurve(to point: CGPoint, control: CGPoint) {
            if let currentPoint {
                self.currentPoint = point
                let bounds = Self.pointBounds(currentPoint, control, point)
                Self.expand(
                    &boundingBox,
                    minimum: bounds.minimum,
                    maximum: bounds.maximum
                )
                boundingBoxOfPath = boundingBoxOfPath.union(
                    QuadraticBezier(
                        p0: currentPoint,
                        p1: control,
                        p2: point
                    ).boundingBox
                )
            }
        }

        mutating func addCurve(
            to point: CGPoint,
            control1: CGPoint,
            control2: CGPoint
        ) {
            if let currentPoint {
                self.currentPoint = point
                let bounds = Self.pointBounds(
                    currentPoint,
                    control1,
                    control2,
                    point
                )
                Self.expand(
                    &boundingBox,
                    minimum: bounds.minimum,
                    maximum: bounds.maximum
                )
                boundingBoxOfPath = boundingBoxOfPath.union(
                    CubicBezier(
                        p0: currentPoint,
                        p1: control1,
                        p2: control2,
                        p3: point
                    ).boundingBox
                )
            }
        }

        mutating func closeSubpath() {
            currentPoint = initialPoint
        }
    }

    struct PathData: Equatable {
        var commands: [Command] = []

        private var projection: Projection {
            var result = Projection()
            Mapper.apply(commands) { result.append($0) }
            return result
        }
        var elements: [Element] {
            var result: [Element] = []
            Mapper.apply(commands) { result.append($0) }
            return result
        }
        var boundingBox: CGRect { projection.boundingBox }
        var boundingBoxOfPath: CGRect { projection.boundingBoxOfPath }
        var initialPoint: CGPoint? { projection.initialPoint }
        var currentPoint: CGPoint? { projection.currentPoint }

        mutating func reserveCapacity(_ minimumCapacity: Int) {
            commands.reserveCapacity(minimumCapacity)
        }

        mutating func appendScalar(_ element: Element) {
            // All operands in a scalar command share one storage format.
            // Projection and transformed append must not re-encode their
            // already stored operands through this scalar-write boundary.
            var format: UInt8 = 0x60
            func admit(_ value: CGFloat) {
                let magnitude = abs(value)
                if !magnitude.isFinite || magnitude > 32767 {
                    format = 0
                } else if abs(floor(magnitude + 0.5) - magnitude) > CGFloat(Float(1e-5)) {
                    format &= ~0x20
                }
            }
            func admit(_ point: CGPoint) {
                admit(point.x)
                admit(point.y)
            }
            func stored(_ point: CGPoint) -> CGPoint {
                if format & 0x20 != 0 {
                    return CGPoint(x: floor(point.x + 0.5), y: floor(point.y + 0.5))
                }
                if format & 0x40 != 0 {
                    return CGPoint(x: CGFloat(Float(point.x)), y: CGFloat(Float(point.y)))
                }
                return point
            }
            switch element {
            case let .move(point):
                admit(point)
                move(to: stored(point))
            case let .line(point):
                admit(point)
                addLine(to: stored(point))
            case let .quadCurve(point, control):
                admit(point)
                admit(control)
                addQuadCurve(to: stored(point), control: stored(control))
            case let .curve(point, control1, control2):
                admit(point)
                admit(control1)
                admit(control2)
                addCurve(to: stored(point), control1: stored(control1), control2: stored(control2))
            case .closeSubpath:
                closeSubpath()
            }
        }

        mutating func move(to point: CGPoint) { appendElement(.move(to: point)) }
        mutating func addLine(to point: CGPoint) { appendElement(.line(to: point)) }
        mutating func addQuadCurve(to point: CGPoint, control: CGPoint) {
            appendElement(.quadCurve(to: point, control: control))
        }
        mutating func addCurve(to point: CGPoint, control1: CGPoint, control2: CGPoint) {
            appendElement(.curve(to: point, control1: control1, control2: control2))
        }
        mutating func closeSubpath() {
            guard let last = commands.last else { return }
            switch last {
            case .primitive, .element(.closeSubpath): break
            default: commands.append(.element(.closeSubpath))
            }
        }

        mutating func addRect(
            _ rect: CGRect,
            transform: CGAffineTransform
        ) {
            commands.reserveCapacity(commands.count + 1)
            appendRect(rect, transform: transform)
        }

        mutating func appendRect(
            _ rect: CGRect,
            transform: CGAffineTransform
        ) {
            appendPrimitive(kind: 5,
                            arguments: [rect.origin.x, rect.origin.y, rect.size.width, rect.size.height],
                            transform: transform)
        }

        mutating func addEllipse(
            in rect: CGRect,
            transform: CGAffineTransform
        ) {
            commands.reserveCapacity(commands.count + 1)
            appendPrimitive(kind: 7,
                            arguments: [rect.origin.x, rect.origin.y, rect.size.width, rect.size.height],
                            transform: transform)
        }

        mutating func addRelativeArc(
            center: CGPoint,
            radius: CGFloat,
            startAngle: Angle,
            delta: Angle,
            transform: CGAffineTransform
        ) {
            var delta = delta.radians
            if delta.magnitude < .ulpOfOne { return }

            var arcTransform = CGAffineTransform(
                scaleX: radius,
                y: radius
            )
            if delta < 0 {
                arcTransform = arcTransform.scaledBy(x: 1, y: -1)
                delta = delta.magnitude
            }
            arcTransform = arcTransform.concatenating(
                CGAffineTransform(rotationAngle: startAngle.radians)
            )
            arcTransform = arcTransform.concatenating(
                CGAffineTransform(
                    translationX: center.x,
                    y: center.y
                )
            )
            arcTransform = arcTransform.concatenating(transform)

            let startPoint = CGPoint(x: 1, y: 0)
                .applying(arcTransform)
            let oneQuarter = CubicBezier(
                p0: CGPoint(x: 1, y: 0),
                p1: CGPoint(x: 1, y: _r),
                p2: CGPoint(x: _r, y: 1),
                p3: CGPoint(x: 0, y: 1)
            )

            let halfPi: Double = .pi * 0.5
            if let last = elements.last, last != .closeSubpath {
                addLine(to: startPoint)
            } else {
                move(to: startPoint)
            }

            var rotation = CGAffineTransform.identity
            while delta > 0 {
                let curveTransform = rotation.concatenating(arcTransform)
                if delta >= halfPi {
                    addCurve(
                        to: oneQuarter.p3.applying(curveTransform),
                        control1: oneQuarter.p1.applying(curveTransform),
                        control2: oneQuarter.p2.applying(curveTransform)
                    )
                } else {
                    let curve = oneQuarter.split(delta / halfPi).0
                    addCurve(
                        to: curve.p3.applying(curveTransform),
                        control1: curve.p1.applying(curveTransform),
                        control2: curve.p2.applying(curveTransform)
                    )
                    break
                }
                delta -= halfPi
                rotation = rotation.concatenating(
                    CGAffineTransform(rotationAngle: halfPi)
                )
            }
        }

        mutating func append(
            contentsOf source: PathData,
            transform: CGAffineTransform
        ) {
            commands.reserveCapacity(commands.count + source.commands.count)
            appendCommands(source.commands, transform: transform)
        }

        mutating func append(_ element: Element) {
            switch element {
            case .move(let point):
                move(to: point)
            case .line(let point):
                addLine(to: point)
            case .quadCurve(let point, let control):
                addQuadCurve(to: point, control: control)
            case .curve(let point, let control1, let control2):
                addCurve(
                    to: point,
                    control1: control1,
                    control2: control2
                )
            case .closeSubpath:
                closeSubpath()
            }
        }


    }

    final class PathBox: Equatable {
        enum Kind: Equatable {
            case buffer
        }

        var kind: Kind
        var data: PathData
        let cachedBounds = Mutex<CGRect?>(nil)

        init(kind: Kind = .buffer, data: PathData = PathData()) {
            self.kind = kind
            self.data = data
        }

        static func == (lhs: PathBox, rhs: PathBox) -> Bool {
            lhs === rhs || (lhs.kind == rhs.kind && lhs.data == rhs.data)
        }
    }

    enum Storage: Equatable {
        case empty
        case rect(CGRect)
        case ellipse(CGRect)
        indirect case roundedRect(FixedRoundedRect)
        case path(PathBox)
    }

    var storage: Storage

    public init() {
        storage = .empty
    }

    private init(storage: Storage) {
        self.storage = storage
    }

    public var isEmpty: Bool {
        switch storage {
        case .empty:
            return true
        case .path(let box):
            return box.data.commands.isEmpty
        case .rect, .ellipse, .roundedRect:
            return false
        }
    }

    private static func rectContains(_ rect: CGRect, point: CGPoint) -> Bool {
        rect.contains(point)
    }

    private static func ellipseContains(_ rect: CGRect, point: CGPoint) -> Bool {
        // Signed half-extents carry the center toward the opposite corner.
        let rx = rect.size.width * 0.5
        let ry = rect.size.height * 0.5
        guard !rect.isNull, rx != 0, ry != 0 else { return false }
        let x = (point.x - rect.origin.x - rx) / rx
        let y = (point.y - rect.origin.y - ry) / ry
        let distance = x * x + y * y
        // Two differences, division and squaring can each lose bits near
        // the rim. This bound selects the calculation, never the hit.
        guard abs(distance - 1) <= 16 * CGFloat.ulpOfOne else { return distance < 1 }
        return ellipseBoundaryContains(point, origin: rect.origin, rx: rx, ry: ry)
    }

    private static func ellipseBoundaryContains(
        _ point: CGPoint,
        origin: CGPoint,
        rx: CGFloat,
        ry: CGFloat
    ) -> Bool {
        typealias Pair = (high: CGFloat, low: CGFloat)

        // Recover the part of a subtraction that rounded away.
        func difference(_ a: CGFloat, _ b: CGFloat) -> Pair {
            let high = a - b
            let delta = high - a
            return (high, (a - (high - delta)) - (b + delta))
        }

        func axis(_ value: CGFloat, _ start: CGFloat, _ radius: CGFloat) -> (Pair, CGFloat) {
            let offset = difference(value, start)
            let centered = difference(offset.high, radius)
            // Keep the fourth-degree terms in range and leave room
            // for small residuals when the sample is next to zero.
            let limit = CGFloat.greatestFiniteMagnitude.exponent
            let exponent = min(limit, limit / 8 - radius.exponent)
            let scale = CGFloat(sign: .plus, exponent: exponent, significand: 1)
            let delta = (centered.high * scale, (offset.low + centered.low) * scale)
            return (delta, radius * scale)
        }

        func squaredProduct(_ a: Pair, _ b: CGFloat) -> Pair {
            let product = a.high * b
            let residual = (-product).addingProduct(a.high, b) + a.low * b
            let square = product * product
            let error = (-square).addingProduct(product, product)
            return (square, error + 2 * product * residual)
        }

        // Compare (dx * ry)² + (dy * rx)² < (rx * ry)² without division.
        let (dx, sx) = axis(point.x, origin.x, rx)
        let (dy, sy) = axis(point.y, origin.y, ry)
        let limit = squaredProduct((sx, 0), sy)
        let xx = squaredProduct(dx, sy)
        let yy = squaredProduct(dy, sx)
        let first = difference(limit.high, xx.high)
        let second = difference(first.high, yy.high)
        let residual = first.low + second.low + limit.low - xx.low - yy.low
        return second.high + residual > 0
    }

    @inline(__always)
    private static func edgeDeterminant(_ p0: CGPoint, _ p1: CGPoint, at point: CGPoint) -> CGFloat {
        // Test the side of the directed edge before rounding its x
        // coordinate. Recover the low bits of the subtracted product.
        let x0 = p0.x - point.x, x1 = p1.x - point.x
        let y0 = p0.y - point.y, y1 = p1.y - point.y
        let second = x1 * y0
        let error = (-second).addingProduct(x1, y0)
        return (-second).addingProduct(x0, y1) - error
    }

    @inline(__always)
    private static func accumulateLineWinding(
        from p0: CGPoint,
        to p1: CGPoint,
        at point: CGPoint,
        into winding: inout Int
    ) {
        if min(p0.y, p1.y) <= point.y
            && max(p0.y, p1.y) > point.y
            && min(p0.x, p1.x) < point.x {
            let dy = p1.y - p0.y
            let crosses: Bool
            if max(p0.x, p1.x) <= point.x {
                crosses = true
            } else {
                let determinant = edgeDeterminant(p0, p1, at: point)
                crosses = dy > 0 ? determinant <= 0 : determinant >= 0
            }
            if crosses {
                // Reversing an edge reverses its crossing sign but preserves its slope.
                winding += dy > 0 ? -1 : 1
            }
        }
    }

    // Evaluate each subcurve relative to the sample. When the ray covers
    // the whole control hull, its signed crossings reduce to the change of
    // side between endpoints. This also counts a stationary crossing once.
    @inline(__always)
    private static func boundedCurveWinding(
        _ a: SIMD2<Double>,
        _ b: SIMD2<Double>,
        _ c: SIMD2<Double>,
        _ d: SIMD2<Double>,
        quadratic: Bool,
        remaining: Int
    ) -> Int? {
        let minY = min(min(a.y, b.y), min(c.y, d.y))
        guard minY <= 0 && max(max(a.y, b.y), max(c.y, d.y)) > 0,
              min(min(a.x, b.x), min(c.x, d.x)) <= 0 else { return 0 }
        if minY == 0 {
            // Only endpoints on the lower side contribute, including a
            // stationary endpoint shared with the adjacent edge.
            let start = a.y == 0 && a.x <= 0
            let end = d.y == 0 && d.x <= 0
            return (end ? 1 : 0) - (start ? 1 : 0)
        }
        if max(max(a.x, b.x), max(c.x, d.x)) <= 0 {
            return (d.y <= 0 ? 1 : 0) - (a.y <= 0 ? 1 : 0)
        }
        return splitCurveWinding(a, b, c, d, quadratic: quadratic, remaining: remaining)
    }

    // Bisect only ambiguous hulls. Retain the original segment solver for
    // boundary cases that remain undecided at the subdivision limit.
    private static func splitCurveWinding(
        _ a: SIMD2<Double>,
        _ b: SIMD2<Double>,
        _ c: SIMD2<Double>,
        _ d: SIMD2<Double>,
        quadratic: Bool,
        remaining: Int
    ) -> Int? {
        guard remaining > 0 else { return nil }
        let ab = (a + b) * 0.5
        let cd = (c + d) * 0.5
        let left: SIMD2<Double>, right: SIMD2<Double>
        if quadratic {
            left = ab
            right = cd
        } else {
            let bc = (b + c) * 0.5
            left = (ab + bc) * 0.5
            right = (bc + cd) * 0.5
        }
        let mid = (left + right) * 0.5
        guard let first = boundedCurveWinding(a, ab, left, mid,
                                              quadratic: quadratic,
                                              remaining: remaining - 1),
              let second = boundedCurveWinding(mid, right, cd, d,
                                               quadratic: quadratic,
                                               remaining: remaining - 1) else { return nil }
        return first + second
    }

    @inline(__always)
    private static func curveWinding(
        from p0: CGPoint,
        control1 p1: CGPoint,
        control2: CGPoint? = nil,
        to p3: CGPoint,
        at point: CGPoint
    ) -> Int? {
        func relative(_ p: CGPoint) -> SIMD2<Double> {
            SIMD2(Double(p.x - point.x), Double(p.y - point.y))
        }
        // A single parameter-width budget can still straddle a sample
        // one coordinate step from a tangent. Allow a second width while
        // keeping the recursion bounded for exact contacts.
        return boundedCurveWinding(relative(p0),
                                   relative(p1),
                                   relative(control2 ?? p1),
                                   relative(p3),
                                   quadratic: control2 == nil,
                                   remaining: 2 * Double.significandBitCount)
    }

    @inline(__always)
    private static func accumulateQuadraticWinding(
        from p0: CGPoint,
        control p1: CGPoint,
        to p2: CGPoint,
        at point: CGPoint,
        into winding: inout Int
    ) {
        if let count = curveWinding(from: p0, control1: p1, to: p2, at: point) {
            winding += count
            return
        }
        let minX = min(min(p0.x, p1.x), p2.x)
        let curve = QuadraticBezier(p0: p0, p1: p1, p2: p2)
        let intersections = curve.intersectLineSegment(
            CGPoint(x: minX, y: point.y),
            point
        )
        // A double root touches the row without crossing it.
        if intersections.count == 2 && intersections[0] == intersections[1] { return }
        var index = 0
        while index < intersections.count {
            let t = intersections[index]
            if curve.interpolate(t).x <= point.x {
                // The lower y endpoint is inclusive in either direction.
                let tangent = curve.tangent(t).y
                if tangent > 0 && t < 1 {
                    winding -= 1
                } else if tangent < 0 && t > 0 {
                    winding += 1
                }
            }
            index += 1
        }
    }

    @inline(__always)
    private static func accumulateCubicWinding(
        from p0: CGPoint,
        control1 p1: CGPoint,
        control2 p2: CGPoint,
        to p3: CGPoint,
        at point: CGPoint,
        into winding: inout Int
    ) {
        if let count = curveWinding(from: p0, control1: p1, control2: p2, to: p3, at: point) {
            winding += count
            return
        }
        let minX = min(min(p0.x, p1.x), min(p2.x, p3.x))
        let curve = CubicBezier(p0: p0, p1: p1, p2: p2, p3: p3)
        let intersections = curve.intersectLineSegment(
            CGPoint(x: minX, y: point.y),
            point
        )
        var index = 0
        while index < intersections.count {
            let t = intersections[index]
            // Interior double roots touch the row and turn back.
            let first = index
            repeat {
                index += 1
            } while index < intersections.count && intersections[index] == t
            guard curve.interpolate(t).x <= point.x else { continue }

            // At a join, inspect the first control off the row. The
            // endpoint counts once only on its increasing-y side.
            if t == 0 {
                let y = p1.y == p0.y ? p2.y : p1.y
                if y > p0.y { winding -= 1 }
            } else if t == 1 {
                let y = p2.y == p3.y ? p1.y : p2.y
                if y > p3.y { winding += 1 }
            } else if index - first == 3 {
                // An interior triple root crosses with a zero tangent.
                winding += p3.y > p0.y ? -1 : 1
            } else if index - first == 1 {
                let tangent = curve.tangent(t).y
                if tangent > 0 {
                    winding -= 1
                } else if tangent < 0 {
                    winding += 1
                }
            }
        }
    }

    public func contains(_ p: CGPoint, eoFill: Bool = false) -> Bool {
        switch storage {
        case .empty:
            return false
        case .rect(let rect):
            return Self.rectContains(rect, point: p)
        case .ellipse(let rect):
            return Self.ellipseContains(rect, point: p)
        case .roundedRect, .path:
            break
        }

        return withWindingElements { bounds, elements in
            Self.contains(p, eoFill: eoFill, bounds: bounds, elements: elements)
        }
    }

    // A curve confined to a line has the same signed crossings as its
    // directed edge. Excursions beyond either endpoint cancel on return.
    // Test the controls separately when the endpoints coincide, since a
    // cubic can still enclose a loop.
    @inline(__always)
    private static func windingElement(_ element: Element, from start: CGPoint?) -> Element {
        guard let start else { return element }
        switch element {
        case .quadCurve(let end, let control):
            if edgeDeterminant(start, end, at: control) == 0 {
                return .line(to: end)
            }
        case .curve(let end, let a, let b):
            if start == end {
                if edgeDeterminant(a, b, at: start) == 0 { return .line(to: end) }
            } else if edgeDeterminant(start, end, at: a) == 0,
                      edgeDeterminant(start, end, at: b) == 0 {
                return .line(to: end)
            }
        default:
            break
        }
        return element
    }

    // Bounds and crossings must use the same expansion of retained commands.
    // Keep every emitted element, including closes between nested subpaths.
    private func withWindingElements<Result>(
        _ body: (CGRect, UnsafeBufferPointer<Element>) -> Result
    ) -> Result {
        var projection = Projection()
        var elements: [Element] = []
        switch storage {
        case .roundedRect(let rounded):
            // One move, four lines, one or three cubic arcs per corner and a close.
            elements.reserveCapacity(rounded.style == .circular ? 10 : 18)
        case .path(let box):
            elements.reserveCapacity(box.data.commands.count)
        default:
            break
        }
        // A fill closes each contour at the next move and at the end.
        // Both endpoints are already in the bounds. Keep these closes
        // local to the query so enumeration and stroking see the open path.
        @inline(__always)
        func closeOpenContour(_ projection: Projection, in elements: inout [Element]) {
            if projection.currentPoint != projection.initialPoint {
                elements.append(.closeSubpath)
            }
        }
        forEach { element in
            if case .move = element { closeOpenContour(projection, in: &elements) }
            elements.append(Self.windingElement(element, from: projection.currentPoint))
            projection.append(element)
        }
        closeOpenContour(projection, in: &elements)
        return elements.withUnsafeBufferPointer { body(projection.boundingBoxOfPath, $0) }
    }

    private static func contains(
        _ p: CGPoint,
        eoFill: Bool,
        bounds: CGRect,
        elements: UnsafeBufferPointer<Element>
    ) -> Bool {
        guard !bounds.isNull,
              p.x >= bounds.minX, p.x <= bounds.maxX,
              p.y >= bounds.minY, p.y <= bounds.maxY else {
            return false
        }

        var winding: Int = 0

        var startPoint: CGPoint? = nil
        var currentPoint: CGPoint? = nil
        for element in elements {
            switch element {
            case .move(let to):
                startPoint = to
                currentPoint = to
            case .line(let p1):
                if let p0 = currentPoint {
                    Self.accumulateLineWinding(
                        from: p0,
                        to: p1,
                        at: p,
                        into: &winding
                    )
                    currentPoint = p1
                }
            case .quadCurve(let p2, let p1):
                if let p0 = currentPoint {
                    Self.accumulateQuadraticWinding(
                        from: p0,
                        control: p1,
                        to: p2,
                        at: p,
                        into: &winding
                    )
                    currentPoint = p2
                }
            case .curve(let p3, let p1, let p2):
                if let p0 = currentPoint {
                    Self.accumulateCubicWinding(
                        from: p0,
                        control1: p1,
                        control2: p2,
                        to: p3,
                        at: p,
                        into: &winding
                    )
                    currentPoint = p3
                }
            case .closeSubpath:
                if let p0 = currentPoint, let p1 = startPoint {
                    Self.accumulateLineWinding(
                        from: p0,
                        to: p1,
                        at: p,
                        into: &winding
                    )
                }
                currentPoint = startPoint
            }
        }

        if eoFill { return winding % 2 != 0 }
        return winding != 0 // non zero fill
    }

    func contains(
        points: UnsafeBufferPointer<CGPoint>,
        eoFill: Bool,
        origin: CGPoint
    ) -> BitVector64 {
        contains(points: points, eoFill: eoFill, origin: origin, checkCloudBounds: true)
    }

    // Content shapes evaluate each local point independently. A collinear
    // group can contain hits even when its enclosing rectangle is empty.
    func contains(
        independentPoints points: UnsafeBufferPointer<CGPoint>,
        eoFill: Bool
    ) -> BitVector64 {
        contains(points: points, eoFill: eoFill, origin: .zero, checkCloudBounds: false)
    }

    private func contains(
        points: UnsafeBufferPointer<CGPoint>,
        eoFill: Bool,
        origin: CGPoint,
        checkCloudBounds: Bool
    ) -> BitVector64 {
        let pointCount = min(points.count, 64)
        guard pointCount > 0 else { return BitVector64() }

        switch storage {
        case .empty:
            return BitVector64()
        case .rect(let rect):
            var result = BitVector64()
            for index in 0..<pointCount {
                let point = CGPoint(
                    x: points[index].x - origin.x,
                    y: points[index].y - origin.y
                )
                result[index] = Self.rectContains(rect, point: point)
            }
            return result
        case .ellipse(let rect):
            var result = BitVector64()
            for index in 0..<pointCount {
                let point = CGPoint(
                    x: points[index].x - origin.x,
                    y: points[index].y - origin.y
                )
                result[index] = Self.ellipseContains(rect, point: point)
            }
            return result
        case .roundedRect, .path:
            guard !checkCloudBounds || pointCloudIntersectsPathBounds(
                points: points,
                count: pointCount,
                origin: origin
            ) else {
                return BitVector64()
            }
        }

        return withWindingElements { bounds, elements in
            var result = BitVector64()
            for index in 0..<pointCount {
                let point = points[index]
                let local = CGPoint(x: point.x - origin.x, y: point.y - origin.y)
                result[index] = Self.contains(local, eoFill: eoFill, bounds: bounds, elements: elements)
            }
            return result
        }
    }

    private func pointCloudIntersectsPathBounds(
        points: UnsafeBufferPointer<CGPoint>,
        count: Int,
        origin: CGPoint
    ) -> Bool {
        let bounds = boundingRect
        guard !bounds.isNull else { return false }

        var minimumX = Float.infinity
        var minimumY = Float.infinity
        var maximumX = -Float.infinity
        var maximumY = -Float.infinity
        for index in 0..<count {
            let x = Float(points[index].x - origin.x)
            let y = Float(points[index].y - origin.y)
            minimumX = min(minimumX, x)
            minimumY = min(minimumY, y)
            maximumX = max(maximumX, x)
            maximumY = max(maximumY, y)
        }

        let standardizedBounds = bounds.standardized
        let boundsMinimumX = Float(standardizedBounds.minX)
        let boundsMinimumY = Float(standardizedBounds.minY)
        let boundsMaximumX = Float(standardizedBounds.maxX)
        let boundsMaximumY = Float(standardizedBounds.maxY)

        if minimumX == maximumX && minimumY == maximumY {
            return minimumX >= boundsMinimumX && minimumX <= boundsMaximumX
                && minimumY >= boundsMinimumY && minimumY <= boundsMaximumY
        }

        guard minimumX < maximumX, minimumY < maximumY else {
            return false
        }
        return minimumX < boundsMaximumX && maximumX > boundsMinimumX
            && minimumY < boundsMaximumY && maximumY > boundsMinimumY
    }

    // Smallest rectangle enclosing all points, including curve controls.
    private var boundingBox: CGRect {
        materializedData().boundingBox
    }

    // Smallest rectangle enclosing the path geometry, excluding controls.
    var boundingBoxOfPath: CGRect {
        materializedData().boundingBoxOfPath
    }

    public var boundingRect: CGRect {
        switch storage {
        case .empty:
            return .null
        case .rect(let rect), .ellipse(let rect):
            return rect
        case .roundedRect(let roundedRect):
            return roundedRect.rect
        case .path(let box):
            return box.boundingRect
        }
    }

    public var initialPoint: CGPoint? {
        materializedData().initialPoint
    }

    public var currentPoint: CGPoint? {
        switch storage {
        case .empty:
            return nil
        case .rect(let rect):
            return rect.origin
        case .ellipse(let rect):
            let rect = rect.standardized
            return CGPoint(x: rect.maxX, y: rect.midY)
        case .roundedRect(let roundedRect):
            let rect = roundedRect.rect.standardized
            switch roundedRect.radii {
            case .uniform, .elliptic:
                let size = roundedRect.radii.cornerSize!
                let width = size.width, height = size.height
                guard width > 0, height > 0 else { return roundedRect.rect.origin }
                let corner = PathData.Mapper.clampedCornerSize(CGSize(width: width, height: height),
                                                              in: rect)
                return CGPoint(x: rect.maxX, y: ((rect.minY + corner.height) + (rect.maxY - corner.height)) * 0.5)
            case let .uneven(_, topRight, bottomRight, _):
                guard !roundedRect.radii.isZero else { return roundedRect.rect.origin }
                return CGPoint(x: rect.maxX,
                               y: (rect.minY + topRight + rect.maxY - bottomRight) * 0.5)
            }
        case .path(let box):
            return box.data.currentPoint
        }
    }

    private func materializedData() -> PathData {
        if case .path(let box) = storage {
            return box.data
        }
        var data = PathData()
        append(to: &data, transform: .identity, encoded: false)
        return data
    }

    @discardableResult
    private mutating func ensureUniquePathBox() -> PathBox {
        if case .path(var box) = storage {
            storage = .empty
            if !isKnownUniquelyReferenced(&box) {
                box = PathBox(kind: box.kind, data: box.data)
            }
            storage = .path(box)
            return box
        }

        var data = PathData()
        append(to: &data, transform: .identity)
        let box = PathBox(data: data)
        storage = .path(box)
        return box
    }

    @discardableResult
    private mutating func withMutableBuffer<Result>(
        _ body: (inout PathData) throws -> Result
    ) rethrows -> Result {
        let box = ensureUniquePathBox()
        box.cachedBounds.withLock { $0 = nil }
        return try body(&box.data)
    }

    private func append(
        to data: inout PathData,
        transform: CGAffineTransform,
        encoded: Bool = true
    ) {
        if !transform.isIdentity {
            if case .path(let box) = storage {
                data.append(contentsOf: box.data, transform: transform)
                return
            }
            var source = PathData()
            append(to: &source, transform: .identity, encoded: encoded)
            data.append(contentsOf: source, transform: transform)
            return
        }
        switch storage {
        case .empty:
            break
        case .path(let box):
            data.append(contentsOf: box.data, transform: transform)
        case .rect(let rect), .ellipse(let rect):
            let kind: UInt8
            if case .rect = storage { kind = 5 } else { kind = 7 }
            data.appendPrimitive(kind: kind,
                                 arguments: [rect.origin.x, rect.origin.y, rect.size.width, rect.size.height],
                                 transform: transform, encoded: encoded)
        case .roundedRect(let roundedRect):
            let rect = roundedRect.rect
            switch roundedRect.radii {
            case .uniform, .elliptic:
                let size = roundedRect.radii.cornerSize!
                let width = size.width, height = size.height
                data.appendPrimitive(kind: roundedRect.style == .circular ? 8 : 9,
                                     arguments: [rect.origin.x, rect.origin.y, rect.size.width, rect.size.height,
                                                 width, height],
                                     transform: transform, encoded: encoded)
            case let .uneven(topLeft, topRight, bottomRight, bottomLeft):
                data.appendPrimitive(kind: roundedRect.style == .circular ? 10 : 11,
                                     arguments: [rect.origin.x, rect.origin.y, rect.size.width, rect.size.height,
                                                 topLeft, topRight, bottomRight, bottomLeft],
                                     transform: transform, encoded: encoded)
            }
        }
    }

    public func forEach(_ body: (Path.Element) -> Void) {
        // Standalone shapes are unencoded. Feed the same mapper directly
        // without creating a command buffer just to read it back.
        switch storage {
        case .empty: break
        case .rect(let rect): PathData.Mapper.apply(rect: rect, body)
        case .ellipse(let rect): PathData.Mapper.apply(ellipseIn: rect, body)
        case .roundedRect(let rounded): PathData.Mapper.apply(rounded, body)
        case .path(let box): PathData.Mapper.apply(box.data.commands, body)
        }
    }

    func withRBPath<Result>(_ body: (RBPath) throws -> Result) rethrows -> Result {
        if case .path(let box) = storage { return try body(RBPath(box)) }
        return try RBPath.withStorage(materializedData(), body)
    }

    public func strokedPath(_ style: StrokeStyle) -> Path {
        guard !isEmpty else { return Path() }
        var source = PathData()
        append(to: &source, transform: .identity)
        var data = PathData()
        data.commands.reserveCapacity(source.commands.count + 2)
        data.commands.append(.pushStroke(.init(style)))
        data.commands.append(contentsOf: source.commands)
        data.commands.append(.pop)
        return Path(storage: .path(PathBox(data: data)))
    }

    @inline(__always)
    private static func trimmedElementFractions(
        distance: Double,
        progress: Double,
        start: Double,
        end: Double
    ) -> (start: Double, end: Double) {
        let startFraction = start <= progress
            ? 0
            : (start - progress) / distance
        let endFraction = end >= progress + distance
            ? 1
            : (end - progress) / distance
        return (startFraction, endFraction)
    }

    public func trimmedPath(from: CGFloat, to: CGFloat) -> Path {
        let from = clamp(from, min: 0, max: 1)
        let to = clamp(to, min: 0, max: 1)

        if from == 0, to == 1 {
            return self
        }

        let quadraticBezierSubdivision = 2
        let cubicBezierSubdivision = 3

        var path = PathData()
        let sourceElements = materializedData().elements
        if to > from {
            path.reserveCapacity(sourceElements.count + 1)

            // calculate total length
            var length: Double = 0
            var sourceLengths = [Double](
                repeating: 0,
                count: sourceElements.count
            )

            var startPoint: CGPoint? = nil
            var currentPoint: CGPoint? = nil
            sourceLengths.withUnsafeMutableBufferPointer { lengths in
                sourceElements.withUnsafeBufferPointer { elements in
                    var index = 0
                    while index < elements.count {
                        let sourceLength: Double
                        switch elements[index] {
                        case .move(let to):
                            startPoint = to
                            currentPoint = to
                            sourceLength = 0
                        case .line(let p1):
                            if let p0 = currentPoint {
                                sourceLength = (p1 - p0).magnitude
                                length += sourceLength
                                currentPoint = p1
                            } else {
                                sourceLength = 0
                            }
                        case .quadCurve(let p2, let p1):
                            if let p0 = currentPoint {
                                let curve = QuadraticBezier(
                                    p0: p0,
                                    p1: p1,
                                    p2: p2
                                )
                                sourceLength = curve.approximateLength(
                                    subdivide: quadraticBezierSubdivision
                                )
                                length += sourceLength
                                currentPoint = p2
                            } else {
                                sourceLength = 0
                            }
                        case .curve(let p3, let p1, let p2):
                            if let p0 = currentPoint {
                                let curve = CubicBezier(
                                    p0: p0,
                                    p1: p1,
                                    p2: p2,
                                    p3: p3
                                )
                                sourceLength = curve.approximateLength(
                                    subdivide: cubicBezierSubdivision
                                )
                                length += sourceLength
                                currentPoint = p3
                            } else {
                                sourceLength = 0
                            }
                        case .closeSubpath:
                            currentPoint = startPoint
                            sourceLength = 0
                        }
                        lengths[index] = sourceLength
                        index += 1
                    }
                }
            }

            let start = length * from
            let end = length * to

            startPoint = nil
            currentPoint = nil
            var progress: Double = 0

            sourceLengths.withUnsafeBufferPointer { lengths in
                sourceElements.withUnsafeBufferPointer { elements in
                    var index = 0
                    elementLoop: while index < elements.count {
                        let element = elements[index]
                        let sourceLength = lengths[index]
                        index += 1
                        switch element {
                        case .move(let to):
                            startPoint = to
                            currentPoint = to
                            if progress >= start {
                                path.move(to: to)
                            }
                        case .line(let p1):
                            if let p0 = currentPoint {
                                if end <= progress { break elementLoop }
                                currentPoint = p1
                                if start >= progress + sourceLength {
                                    progress += sourceLength
                                    continue
                                }

                                let (t0, t1) = Self.trimmedElementFractions(
                                    distance: sourceLength,
                                    progress: progress,
                                    start: start,
                                    end: end
                                )
                                if t0 > 0 {
                                    path.move(to: lerp(p0, p1, t0))
                                } else if path.currentPoint != p0 {
                                    path.move(to: p0)
                                }
                                if t1 < 1 {
                                    path.addLine(to: lerp(p0, p1, t1))
                                    break elementLoop
                                } else {
                                    path.addLine(to: p1)
                                }
                                // `progress` tracks the source path, not the
                                // emitted portion of this element. The next
                                // element therefore starts after the full
                                // source segment even when this one was
                                // trimmed at its leading edge.
                                progress += sourceLength
                            }
                        case .quadCurve(let p2, let p1):
                            if let p0 = currentPoint {
                                if end <= progress { break elementLoop }
                                currentPoint = p2
                                var curve = QuadraticBezier(
                                    p0: p0,
                                    p1: p1,
                                    p2: p2
                                )
                                if start >= progress + sourceLength {
                                    progress += sourceLength
                                    continue
                                }

                                let (t0, originalT1) = Self.trimmedElementFractions(
                                    distance: sourceLength,
                                    progress: progress,
                                    start: start,
                                    end: end
                                )
                                var t1 = originalT1
                                let endsWithinElement = t1 < 1
                                if t0 > 0 {
                                    path.move(to: curve.interpolate(t0))
                                    curve = curve.split(t0).1
                                    t1 = clamp(
                                        (t1 - t0) / (1 - t0),
                                        min: 0,
                                        max: 1
                                    )
                                } else if path.currentPoint != p0 {
                                    path.move(to: p0)
                                }
                                if endsWithinElement {
                                    curve = curve.split(t1).0
                                    path.addQuadCurve(
                                        to: curve.p2,
                                        control: curve.p1
                                    )
                                    break elementLoop
                                } else {
                                    path.addQuadCurve(
                                        to: curve.p2,
                                        control: curve.p1
                                    )
                                }
                                progress += sourceLength
                            }
                        case .curve(let p3, let p1, let p2):
                            if let p0 = currentPoint {
                                if end <= progress { break elementLoop }
                                currentPoint = p3
                                var curve = CubicBezier(
                                    p0: p0,
                                    p1: p1,
                                    p2: p2,
                                    p3: p3
                                )
                                if start >= progress + sourceLength {
                                    progress += sourceLength
                                    continue
                                }

                                let (t0, originalT1) = Self.trimmedElementFractions(
                                    distance: sourceLength,
                                    progress: progress,
                                    start: start,
                                    end: end
                                )
                                var t1 = originalT1
                                let endsWithinElement = t1 < 1
                                if t0 > 0 {
                                    path.move(to: curve.interpolate(t0))
                                    curve = curve.split(t0).1
                                    t1 = clamp(
                                        (t1 - t0) / (1 - t0),
                                        min: 0,
                                        max: 1
                                    )
                                } else if path.currentPoint != p0 {
                                    path.move(to: p0)
                                }
                                if endsWithinElement {
                                    curve = curve.split(t1).0
                                    path.addCurve(
                                        to: curve.p3,
                                        control1: curve.p1,
                                        control2: curve.p2
                                    )
                                    break elementLoop
                                } else {
                                    path.addCurve(
                                        to: curve.p3,
                                        control1: curve.p1,
                                        control2: curve.p2
                                    )
                                }
                                progress += sourceLength
                            }
                        case .closeSubpath:
                            currentPoint = startPoint
                            if progress > start {
                                path.closeSubpath()
                            }
                        }
                    }
                }
            }
        }
        guard !path.elements.isEmpty else { return Path() }
        return Path(storage: .path(PathBox(data: path)))
    }

    var approximateLength: CGFloat {
        var length: CGFloat = 0
        var subpathStart: CGPoint?
        var current: CGPoint?
        let data = materializedData()
        data.elements.withUnsafeBufferPointer { elements in
            var index = 0
            while index < elements.count {
                switch elements[index] {
                case let .move(to: point):
                    subpathStart = point
                    current = point
                case let .line(to: point):
                    if let current {
                        length += (point - current).magnitude
                    }
                    current = point
                case let .quadCurve(to: point, control: control):
                    if let current {
                        length += QuadraticBezier(
                            p0: current,
                            p1: control,
                            p2: point
                        ).approximateLength(subdivide: 2)
                    }
                    current = point
                case let .curve(
                    to: point,
                    control1: control1,
                    control2: control2
                ):
                    if let current {
                        length += CubicBezier(
                            p0: current,
                            p1: control1,
                            p2: control2,
                            p3: point
                        ).approximateLength(subdivide: 3)
                    }
                    current = point
                case .closeSubpath:
                    current = subpathStart
                }
                index += 1
            }
        }
        return length
    }
}

// Creating a circle with a cubic Bezier curve
// The cubic bezier curve must be a circular sector of 1/4 of a circle. (pi/2)
// https://stackoverflow.com/a/27863181
// (4/3)*tan(pi/8) = 4*(sqrt(2)-1)/3 = 0.552284749830793
private let _r: Double = 0.552284749830793

extension Path {
    public mutating func move(to p: CGPoint) {
        withMutableBuffer { data in
            data.appendScalar(.move(to: p))
        }
    }

    public mutating func addLine(to p1: CGPoint) {
        withMutableBuffer { data in
            data.appendScalar(.line(to: p1))
        }
    }

    public mutating func addQuadCurve(to p2: CGPoint, control p1: CGPoint) {
        withMutableBuffer { data in
            data.appendScalar(.quadCurve(to: p2, control: p1))
        }
    }

    public mutating func addCurve(to p3: CGPoint, control1 p1: CGPoint, control2 p2: CGPoint) {
        withMutableBuffer { data in
            data.appendScalar(.curve(to: p3, control1: p1, control2: p2))
        }
    }

    public mutating func closeSubpath() {
        withMutableBuffer { data in
            data.closeSubpath()
        }
    }

}

extension Path {
    public init(_ rect: CGRect) {
        if rect.isNull {
            storage = .empty
        } else {
            storage = .rect(rect)
        }
    }

    public init(roundedRect rect: CGRect,
                cornerSize: CGSize,
                style: RoundedCornerStyle = .continuous) {
        if rect.isNull {
            storage = .empty
        } else if cornerSize == .zero {
            storage = .rect(rect)
        } else {
            storage = .roundedRect(FixedRoundedRect(
                rect: rect,
                radii: .init(cornerSize: cornerSize),
                style: style
            ))
        }
    }

    public init(roundedRect rect: CGRect,
                cornerRadius: CGFloat,
                style: RoundedCornerStyle = .continuous) {
        self.init(
            roundedRect: rect,
            cornerSize: CGSize(width: cornerRadius, height: cornerRadius),
            style: style
        )
    }

    public init(roundedRect rect: CGRect,
                cornerRadii: RectangleCornerRadii,
                style: RoundedCornerStyle = .continuous) {
        if rect.isNull {
            storage = .empty
        } else if cornerRadii == RectangleCornerRadii() {
            storage = .rect(rect)
        } else {
            storage = .roundedRect(FixedRoundedRect(
                rect: rect,
                radii: .init(cornerRadii: cornerRadii),
                style: style
            ))
        }
    }

    public init(ellipseIn rect: CGRect) {
        if rect.isNull {
            storage = .empty
        } else {
            storage = .ellipse(rect)
        }
    }

    public init(_ callback: (inout Path) -> ()) {
        self.init()
        callback(&self)
    }

    private static func preservesAxisAlignment(
        _ transform: CGAffineTransform
    ) -> Bool {
        (transform.b == 0 && transform.c == 0)
            || (transform.a == 0 && transform.d == 0)
    }

    private static func transformedCornerSize(
        _ cornerSize: CGSize,
        by transform: CGAffineTransform
    ) -> CGSize {
        if transform.b == 0 && transform.c == 0 {
            return CGSize(
                width: cornerSize.width * abs(transform.a),
                height: cornerSize.height * abs(transform.d)
            )
        }
        return CGSize(
            width: cornerSize.height * abs(transform.c),
            height: cornerSize.width * abs(transform.b)
        )
    }

    public mutating func addRect(_ rect: CGRect,
                                 transform: CGAffineTransform = .identity) {
        if rect.isNull { return }
        if case .empty = storage,
           Self.preservesAxisAlignment(transform) {
            storage = .rect(rect.applying(transform).standardized)
            return
        }
        withMutableBuffer { data in
            data.addRect(rect, transform: transform)
        }
    }

    public mutating func addRoundedRect(in rect: CGRect,
                                        cornerSize: CGSize,
                                        style: RoundedCornerStyle = .continuous,
                                        transform: CGAffineTransform = .identity) {
        if rect.isNull { return }
        if case .empty = storage,
           Self.preservesAxisAlignment(transform) {
            let transformedRect = rect.applying(transform).standardized
            let transformedCornerSize = Self.transformedCornerSize(
                cornerSize,
                by: transform
            )
            if transformedCornerSize == .zero {
                storage = .rect(transformedRect)
            } else {
                storage = .roundedRect(FixedRoundedRect(
                    rect: transformedRect,
                    radii: .init(cornerSize: transformedCornerSize),
                    style: style
                ))
            }
            return
        }

        withMutableBuffer { data in
            data.reserveCapacity(data.commands.count + 18)
            data.appendPrimitive(kind: style == .circular ? 8 : 9,
                                 arguments: [rect.origin.x, rect.origin.y, rect.size.width, rect.size.height,
                                             cornerSize.width, cornerSize.height],
                                 transform: transform)
        }
    }

    public mutating func addRoundedRect(
        in rect: CGRect,
        cornerRadii: RectangleCornerRadii,
        style: RoundedCornerStyle = .continuous,
        transform: CGAffineTransform = .identity
    ) {
        if rect.isNull { return }
        let radii = SIMD4(Double(cornerRadii.topLeft), Double(cornerRadii.topRight),
                          Double(cornerRadii.bottomRight), Double(cornerRadii.bottomLeft))
        if radii.x == radii.y && radii.y == radii.z && radii.z == radii.w {
            addRoundedRect(in: rect, cornerSize: CGSize(width: radii.x, height: radii.x),
                           style: style, transform: transform)
            return
        }
        let uniform = (transform.a == transform.d && transform.b == 0 && transform.c == 0) ||
            (transform.a == 0 && transform.d == 0 && transform.b == transform.c)
        if case .empty = storage, uniform {
            let scale = abs(transform.b == 0 ? transform.a : transform.b)
            let rect = rect.applying(transform).standardized
            if radii == .zero {
                storage = .rect(rect)
            } else {
                storage = .roundedRect(FixedRoundedRect(rect: rect,
                    radii: .uneven(topLeft: CGFloat(radii[0]) * scale,
                                   topRight: CGFloat(radii[1]) * scale,
                                   bottomRight: CGFloat(radii[2]) * scale,
                                   bottomLeft: CGFloat(radii[3]) * scale), style: style))
            }
            return
        }
        withMutableBuffer { data in
            data.appendPrimitive(kind: style == .circular ? 10 : 11,
                                 arguments: [rect.origin.x, rect.origin.y, rect.size.width, rect.size.height,
                                             radii[0], radii[1], radii[2], radii[3]],
                                 transform: transform)
        }
    }

    public mutating func addEllipse(in rect: CGRect,
                                    transform: CGAffineTransform = .identity) {
        if rect.isNull { return }
        if case .empty = storage,
           Self.preservesAxisAlignment(transform) {
            storage = .ellipse(rect.applying(transform).standardized)
            return
        }
        withMutableBuffer { data in
            data.addEllipse(in: rect, transform: transform)
        }
    }

    public mutating func addRects(_ rects: [CGRect],
                                  transform: CGAffineTransform = .identity) {
        guard let firstIndex = rects.firstIndex(where: { !$0.isNull }) else {
            return
        }
        addRect(rects[firstIndex], transform: transform)

        let remainingStart = rects.index(after: firstIndex)
        guard remainingStart != rects.endIndex,
              let secondIndex = rects[remainingStart...].firstIndex(
                where: { !$0.isNull }
              ) else {
            return
        }

        withMutableBuffer { data in
            data.reserveCapacity(
                data.commands.count + (rects.count - secondIndex) * 5
            )
            rects.withUnsafeBufferPointer { rects in
                var index = secondIndex
                while index < rects.count {
                    let rect = rects[index]
                    if !rect.isNull {
                        data.appendRect(rect, transform: transform)
                    }
                    index += 1
                }
            }
        }
    }

    public mutating func addLines(_ lines: [CGPoint]) {
        guard let first = lines.first else { return }
        withMutableBuffer { data in
            data.reserveCapacity(data.commands.count + lines.count)
            data.appendScalar(.move(to: first))
            lines.withUnsafeBufferPointer { lines in
                var index = 1
                while index < lines.count {
                    data.appendScalar(.line(to: lines[index]))
                    index += 1
                }
            }
        }
    }

    public mutating func addRelativeArc(center: CGPoint,
                                        radius: CGFloat,
                                        startAngle: Angle,
                                        delta: Angle,
                                        transform: CGAffineTransform = .identity) {
        withMutableBuffer { data in
            data.addRelativeArc(
                center: center,
                radius: radius,
                startAngle: startAngle,
                delta: delta,
                transform: transform
            )
        }
    }

    public mutating func addArc(center: CGPoint,
                                radius: CGFloat,
                                startAngle: Angle,
                                endAngle: Angle,
                                clockwise: Bool,
                                transform: CGAffineTransform = .identity) {
        let pi2: Double = .pi * 2
        var delta = endAngle.radians - startAngle.radians
        if clockwise {
            if delta > 0 { delta -= pi2 }
        } else {
            if delta < 0 { delta += pi2 }
        }
        if delta.magnitude < .ulpOfOne { return }

        addRelativeArc(center: center,
                       radius: radius,
                       startAngle: startAngle,
                       delta: .radians(delta),
                       transform: transform)
    }

    public mutating func addArc(tangent1End p1: CGPoint,
                                tangent2End p2: CGPoint,
                                radius: CGFloat,
                                transform: CGAffineTransform = .identity) {
        if radius < .ulpOfOne { return }

        // Transform p1, p2 into path space to match currentPoint.
        // After this, all geometry is computed in path space — no transform passed to addRelativeArc.
        let p1 = p1.applying(transform)
        let p2 = p2.applying(transform)
        let current = currentPoint ?? .zero

        // Tangent directions at p1
        let tan1 = (current - p1).normalized()
        let tan2 = (p2 - p1).normalized()
        let d = CGPoint.dot(tan1, tan2)

        // Nearly parallel or opposite — no arc to draw
        if (1.0 - d.magnitude) < .ulpOfOne { return }

        let clockwise = CGPoint.cross(tan1, tan2) < 0

        let halfAngle = acos(clamp(d, min: -1, max: 1)) * 0.5
        let distanceToStart = radius / tan(halfAngle)

        // Tangent points on each line
        let arcStart = p1 + tan1 * distanceToStart
        let arcEnd   = p1 + tan2 * distanceToStart

        // Arc center along the angle bisector
        let bisector = (tan1 + tan2).normalized()
        let distanceToCenter = radius / sin(halfAngle)
        let center = p1 + bisector * distanceToCenter

        let startVec = arcStart - center
        let startAngle = atan2(startVec.y, startVec.x)

        let endVec = arcEnd - center
        var delta = atan2(endVec.y, endVec.x) - startAngle
        if clockwise {
            if delta < 0 { delta += .pi * 2 }
        } else {
            if delta > 0 { delta -= .pi * 2 }
        }

        self.addRelativeArc(center: center,
                            radius: radius,
                            startAngle: .radians(startAngle),
                            delta: .radians(delta))
    }

    public mutating func addPath(_ path: Path, transform: CGAffineTransform = .identity) {
        guard !path.isEmpty else { return }
        if case .empty = storage {
            if transform.isIdentity {
                self = path
                return
            }
            if Self.preservesAxisAlignment(transform) {
                switch path.storage {
                case .empty:
                    return
                case .rect(let rect):
                    addRect(rect, transform: transform)
                    return
                case .ellipse(let rect):
                    addEllipse(in: rect, transform: transform)
                    return
                case .roundedRect(let roundedRect):
                    switch roundedRect.radii {
                    case .uniform, .elliptic:
                        let size = roundedRect.radii.cornerSize!
                        let width = size.width, height = size.height
                        addRoundedRect(
                            in: roundedRect.rect,
                            cornerSize: CGSize(width: width, height: height),
                            style: roundedRect.style,
                            transform: transform
                        )
                        return
                    case let .uneven(topLeft, topRight, bottomRight, bottomLeft):
                        guard (transform.a == transform.d && transform.b == 0 && transform.c == 0) ||
                            (transform.a == 0 && transform.d == 0 && transform.b == transform.c) else { break }
                        addRoundedRect(
                            in: roundedRect.rect,
                            cornerRadii: RectangleCornerRadii(
                                topLeft: topLeft, topRight: topRight,
                                bottomRight: bottomRight, bottomLeft: bottomLeft),
                            style: roundedRect.style,
                            transform: transform
                        )
                        return
                    }
                case .path:
                    break
                }
            }
        }
        withMutableBuffer { data in
            path.append(to: &data, transform: transform)
        }
    }

    public func applying(_ transform: CGAffineTransform) -> Path {
        if transform.isIdentity {
            return self
        }

        var path = Path()
        path.addPath(self, transform: transform)
        return path
    }

    public func offsetBy(dx: CGFloat, dy: CGFloat) -> Path {
        self.applying(CGAffineTransform(translationX: dx, y: dy))
    }
}

extension Path: LosslessStringConvertible {
    public init?(_ string: String) {
        self.init()
        let commands = string.components(separatedBy: .whitespacesAndNewlines)
        var floats: [Double] = []
        for str in commands {
            if str == "m" {
                if floats.count == 2 {
                    self.move(to: CGPoint(x: floats[0], y: floats[1]))
                    floats.removeAll(keepingCapacity: true)
                } else {
                    Log.err("Insufficient arguments to command.")
                    return nil
                }
            } else if str == "l" {
                if floats.count == 2 {
                    self.addLine(to: CGPoint(x: floats[0], y: floats[1]))
                    floats.removeAll(keepingCapacity: true)
                } else {
                    Log.err("Insufficient arguments to command.")
                    return nil
                }
            } else if str == "q" {
                if floats.count == 4 {
                    self.addQuadCurve(to: CGPoint(x: floats[2], y: floats[3]),
                                      control: CGPoint(x: floats[0], y: floats[1]))
                    floats.removeAll(keepingCapacity: true)
                } else {
                    Log.err("Insufficient arguments to command.")
                    return nil
                }
            } else if str == "c" {
                if floats.count == 6 {
                    self.addCurve(to: CGPoint(x: floats[4], y: floats[5]),
                                  control1: CGPoint(x: floats[0], y: floats[1]),
                                  control2: CGPoint(x: floats[2], y: floats[3]))
                    floats.removeAll(keepingCapacity: true)
                } else {
                    Log.err("Insufficient arguments to command.")
                    return nil
                }
            } else if str == "h" {
                if floats.count == 0 {
                    self.closeSubpath()
                } else {
                    Log.err("There are unknown arguments to this command.")
                    return nil
                }
            } else {
                if let d = Double(str) {
                    floats.append(d)
                } else {
                    Log.err("Unable to parse as numeric: \(str)")
                    return nil
                }
            }
        }
    }

    public var description: String {
        let format = { (val: CGFloat) in
            if val.truncatingRemainder(dividingBy: 1) == 0.0 {
                return "\(Int(val))"
            }
            return String(format: "%.4f", val)
        }
        var desc: [String] = []
        self.forEach { element in
            switch element {
            case .move(let to):
                desc.append("\(format(to.x)) \(format(to.y)) m")
            case .line(let to):
                desc.append("\(format(to.x)) \(format(to.y)) l")
            case .quadCurve(let to, let c):
                desc.append("\(format(c.x)) \(format(c.y)) \(format(to.x)) \(format(to.y)) q")
            case .curve(let to, let c1, let c2):
                desc.append("\(format(c1.x)) \(format(c1.y)) \(format(c2.x)) \(format(c2.y)) \(format(to.x)) \(format(to.y)) c")
            case .closeSubpath:
                desc.append("h")
            }
        }
        return desc.joined(separator: " ")
    }
}

extension Path: Shape {
    public func path(in frame: CGRect) -> Path {
        let frame = frame.standardized
        if frame.isNull == false && frame.width > 0 && frame.height > 0 {
            let bbox = self.boundingBoxOfPath.standardized
            if bbox.isNull == false && bbox.width > 0 && bbox.height > 0 {
                let scaleX = frame.width / bbox.width
                let scaleY = frame.height / bbox.height

                var transform = CGAffineTransform(scaleX: scaleX, y: scaleY)
                transform = transform.translatedBy(x: frame.origin.x, y: frame.origin.y)

                return self.applying(transform)
            }
        }
        return Path()
    }

    public typealias AnimatableData = EmptyAnimatableData

    public var animatableData: EmptyAnimatableData {
        get { EmptyAnimatableData() }
        set { fatalError() }
    }

    public var body: _ShapeView<Self, ForegroundStyle> {
        _ShapeView<Self, ForegroundStyle>(shape: self, style: ForegroundStyle())
    }
}
