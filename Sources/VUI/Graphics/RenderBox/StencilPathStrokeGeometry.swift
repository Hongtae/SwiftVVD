//
//  File: StencilPathStrokeGeometry.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

// The stencil fallback emits triangles in clip space. Dash distances and
// tangents stay in user space until each triangle is placed.
struct StencilPathStrokeGeometryBuilder {
    private struct DashPhase {
        var index = 0
        var remaining: CGFloat = 0
        var isPainted: Bool { index.isMultiple(of: 2) }

        init(_ pattern: [CGFloat], length: CGFloat, phase: CGFloat) {
            guard !pattern.isEmpty, length > .ulpOfOne else { return }
            let cycle = pattern.count.isMultiple(of: 2) ? length : length * 2
            var offset = phase.truncatingRemainder(dividingBy: cycle)
            if offset < 0 { offset += cycle }
            remaining = pattern[0]
            if offset > .ulpOfOne {
                while offset > remaining { advance(in: pattern) }
                remaining -= offset
            }
            while remaining < .ulpOfOne && !isPaintedPoint(in: pattern) {
                advance(in: pattern)
            }
        }

        func isPaintedPoint(in pattern: [CGFloat]) -> Bool {
            isPainted && pattern[index % pattern.count] == 0
        }

        mutating func advance(in pattern: [CGFloat]) {
            index += 1
            remaining += pattern[index % pattern.count]
        }
    }

    private let style: StrokeStyle
    private let pixelScale: CGFloat
    private let transform: CGAffineTransform
    private let lineWidth: CGFloat
    private let halfWidth: CGFloat
    private let roundSegments: CGFloat
    private let pattern: [CGFloat]
    private let dashAvailable: Bool
    private let initialDash: DashPhase
    private var dash: DashPhase
    private var initialPoint: CGPoint?
    private var currentPoint: CGPoint?
    private var initialDir: CGPoint?
    private var currentDir: CGPoint?
    private var hasStrokeSegment = false
    var vertices: [Float2] = []

    init(style: StrokeStyle, pixelScale: CGFloat, transform: CGAffineTransform) {
        self.style = style
        self.pixelScale = pixelScale
        self.transform = transform
        lineWidth = style.lineWidth
        halfWidth = lineWidth * 0.5
        roundSegments = max(2, lineWidth * pixelScale)
        pattern = style.dash.map { $0.magnitude }
        let length = pattern.reduce(0, +)
        dashAvailable = !pattern.isEmpty && length / CGFloat(pattern.count) >= 1.0 / pixelScale
        initialDash = DashPhase(pattern, length: length, phase: style.dashPhase)
        dash = initialDash
    }

    private var continuesPaintedDash: Bool {
        !dashAvailable || (dash.isPainted && dash.remaining > .ulpOfOne)
    }

    mutating func tessellate(_ path: Path) {
        vertices.removeAll(keepingCapacity: true)
        resetContour(at: nil)
        path.forEach { element in
            switch element {
            case .move(let to):
                finishOpenContour()
                resetContour(at: to)
            case .line(let point):
                addLine(to: point)
            case .quadCurve(let p2, let p1):
                if let p0 = currentPoint {
                    let curve = QuadraticBezier(p0: p0, p1: p1, p2: p2)
                    addCurve(from: p0, to: p2, length: curve.approximateLength(),
                             startDirection: curve.startDirection, endDirection: curve.endDirection,
                             interpolate: curve.interpolate, tangent: curve.tangent)
                }
                currentPoint = p2
            case .curve(let p3, let p1, let p2):
                if let p0 = currentPoint {
                    let curve = CubicBezier(p0: p0, p1: p1, p2: p2, p3: p3)
                    addCurve(from: p0, to: p3, length: curve.approximateLength(),
                             startDirection: curve.startDirection, endDirection: curve.endDirection,
                             interpolate: curve.interpolate, tangent: curve.tangent)
                }
                currentPoint = p3
            case .closeSubpath:
                closeContour()
            }
        }
        finishOpenContour()
    }

    private mutating func resetContour(at point: CGPoint?) {
        initialPoint = point
        currentPoint = point
        initialDir = nil
        currentDir = nil
        hasStrokeSegment = false
        dash = initialDash
    }

    private mutating func finishOpenContour() {
        addDegenerateContour()
        if let p0 = initialPoint, let d0 = initialDir,
           let p1 = currentPoint, let d1 = currentDir {
            if dash.isPainted { addStrokeCap(p1, d1) }
            if initialDash.isPainted { addStrokeCap(p0, -d0) }
        }
    }

    private mutating func closeContour() {
        addDegenerateContour()
        if let p0 = currentPoint, let p1 = initialPoint {
            let diff = p1 - p0
            let length = diff.magnitude
            if length > .ulpOfOne {
                let d = diff / length
                if let d0 = currentDir, continuesPaintedDash {
                    addStrokeJoin(p0, d0, d)
                }
                addStrokeLine(p0, p1, d, d)
                if let d1 = initialDir {
                    if dash.isPainted && initialDash.isPainted {
                        addStrokeJoin(p1, d, d1)
                    } else if dash.isPainted {
                        addStrokeCap(p1, d)
                    } else if initialDash.isPainted {
                        addStrokeCap(p1, -d1)
                    }
                }
            } else if let d0 = currentDir, let d1 = initialDir, initialDash.isPainted {
                addStrokeJoin(p1, d0, d1)
            }
        }
        resetContour(at: initialPoint)
    }

    private mutating func addLine(to p1: CGPoint) {
        if let p0 = currentPoint {
            hasStrokeSegment = true
            let d = p1 - p0
            let length = d.magnitude
            if length > .ulpOfOne {
                let d1 = d / length
                // A consumed dash ends at this point even before the
                // next segment advances the pattern into its gap.
                if let d0 = currentDir, continuesPaintedDash {
                    addStrokeJoin(p0, d0, d1)
                }
                addStrokeLine(p0, p1, d1, d1)
                currentDir = d1
                initialDir = initialDir ?? currentDir
            }
        }
        currentPoint = p1
    }

    private mutating func addDegenerateContour() {
        // A move alone has no ink. A contour with only zero-length
        // segments has round-cap ink, independent of a closing edge.
        if hasStrokeSegment, currentDir == nil, style.lineCap == .round,
           initialDash.isPainted, let point = initialPoint {
            addStrokeCap(point, CGPoint(x: 1, y: 0))
            addStrokeCap(point, CGPoint(x: -1, y: 0))
        }
    }

    private mutating func addCurve(
        from start: CGPoint, to end: CGPoint, length: CGFloat,
        startDirection: @autoclosure () -> CGPoint, endDirection: @autoclosure () -> CGPoint,
        interpolate: (CGFloat) -> CGPoint, tangent: (CGFloat) -> CGPoint
    ) {
        hasStrokeSegment = true
        guard length > .ulpOfOne else { return }
        // Sample in pixels while stroke width, tangents and dash lengths stay in user space.
        let step = 1.0 / (length * pixelScale)
        var t = step
        var point = start
        var direction = startDirection()
        if let previous = currentDir, continuesPaintedDash {
            addStrokeJoin(start, previous, direction)
        }
        initialDir = initialDir ?? direction
        while t < 1.0 {
            let next = interpolate(t)
            let nextDirection = tangent(t).normalized()
            addStrokeLine(point, next, direction, nextDirection)
            point = next
            direction = nextDirection
            t += step
        }
        let last = endDirection()
        addStrokeLine(point, end, direction, last)
        currentDir = last
    }

    private mutating func addStrokeLine(_ p0: CGPoint, _ p1: CGPoint, _ d0: CGPoint, _ d1: CGPoint) {
        let d = p1 - p0
        let length = d.magnitude
        if length < .ulpOfOne { return }
        guard dashAvailable else {
            drawLineSegment(p0, p1, d0, d1)
            return
        }
        var drawn: CGFloat = 0
        var start = p0
        var dir0 = d0
        var drawLineCap = false
        while drawn < length {
            while dash.remaining < .ulpOfOne {
                // A zero-length painted dash still has two caps. Keep
                // it at the current point before advancing to its gap.
                if dash.isPaintedPoint(in: pattern) {
                    addStrokeCap(start, -dir0)
                    addStrokeCap(start, dir0)
                }
                dash.advance(in: pattern)
                drawLineCap = true
            }

            let remains = length - drawn
            let len = min(remains, dash.remaining)

            if len > .ulpOfOne {
                let t = (drawn + len) / length
                let end = lerp(p0, p1, t)
                let dir1 = lerp(d0, d1, t)

                if dash.isPainted {
                    if drawLineCap {
                        addStrokeCap(start, -dir1)
                        drawLineCap = false
                    }
                    drawLineSegment(start, end, dir0, dir1)
                    if len == dash.remaining {
                        addStrokeCap(end, dir1)
                    }
                }
                start = end
                dir0 = dir1
            }
            drawn += len
            dash.remaining -= len
        }
    }

    private func segmentTransform(at point: CGPoint, direction: CGPoint) -> CGAffineTransform {
        CGAffineTransform(a: direction.x, b: direction.y,
                          c: -lineWidth * direction.y, d: lineWidth * direction.x,
                          tx: point.x, ty: point.y)
    }

    private mutating func drawLineSegment(
        _ start: CGPoint, _ end: CGPoint, _ dir0: CGPoint, _ dir1: CGPoint
    ) {
        let t0 = segmentTransform(at: start, direction: dir0)
        let t1 = segmentTransform(at: end, direction: dir1)
        let p0 = Vector2(0, -0.5).applying(t0).applying(transform).float2
        let p1 = Vector2(0, -0.5).applying(t1).applying(transform).float2
        let p2 = Vector2(0,  0.5).applying(t0).applying(transform).float2
        let p3 = Vector2(0,  0.5).applying(t1).applying(transform).float2

        vertices.append(p2)
        vertices.append(p0)
        vertices.append(p3)
        vertices.append(p3)
        vertices.append(p0)
        vertices.append(p1)
    }

    private mutating func addStrokeCap(_ p: CGPoint, _ d: CGPoint) {
        switch style.lineCap {
        case .round:
            let trans = CGAffineTransform(a: d.x, b: d.y,
                                          c: -d.y, d: d.x,
                                          tx: p.x, ty: p.y)
                .concatenating(transform)

            let step = CGFloat.pi / roundSegments
            var progress = CGFloat.zero

            let center = Vector2(p).applying(transform)
            var pt0 = Vector2(0, -halfWidth).applying(trans)
            while progress < .pi {
                let pt1 = Vector2(0, -halfWidth).applying(
                        CGAffineTransform(rotationAngle: progress)
                            .concatenating(trans))

                vertices.append(center.float2)
                vertices.append(pt0.float2)
                vertices.append(pt1.float2)
                pt0 = pt1
                progress += step
            }
            let pt1 = Vector2(0, halfWidth).applying(trans)
            vertices.append(center.float2)
            vertices.append(pt0.float2)
            vertices.append(pt1.float2)
        case .square:
            let trans = CGAffineTransform(a: lineWidth * d.x,
                                          b: lineWidth * d.y,
                                          c: lineWidth * -d.y,
                                          d: lineWidth * d.x,
                                          tx: p.x, ty: p.y)
                .concatenating(transform)

            let p0 = Vector2(0.0,  0.5).applying(trans).float2
            let p1 = Vector2(0.0, -0.5).applying(trans).float2
            let p2 = Vector2(0.5,  0.5).applying(trans).float2
            let p3 = Vector2(0.5, -0.5).applying(trans).float2
            vertices.append(p0)
            vertices.append(p1)
            vertices.append(p2)
            vertices.append(p2)
            vertices.append(p1)
            vertices.append(p3)
        default:
            return
        }
    }

    private mutating func addStrokeJoin(_ p: CGPoint, _ dir0: CGPoint, _ dir1: CGPoint) {
        if 1.0 - CGPoint.dot(dir0, dir1) < .ulpOfOne { return }
        // Normalization can leave parallel forward tangents just below
        // unit length. They still have no join; intersecting their offset
        // lines would divide by a zero cross product.
        if dir0.x * dir1.y == dir0.y * dir1.x && CGPoint.dot(dir0, dir1) > 0 {
            return
        }

        var join = style.lineJoin
        if join == .miter {
            let dot = CGPoint.dot(-dir0, dir1)
            let angle = acos(dot)
            let s = sin(angle * 0.5)
            if s > .ulpOfOne {
                let miterLength = lineWidth / s
                if miterLength > style.miterLimit * lineWidth {
                    join = .bevel
                }
            } else {
                join = .bevel
            }
        }

        func angle(_ d: CGPoint) -> CGFloat {
            if d.y < 0 {
                return .pi * 2 - acos(d.x)
            }
            return acos(d.x)
        }
        var r1 = angle(dir0)
        var r2 = angle(dir1)
        if (r1 - r2).magnitude > .pi {
            if r1 > r2 { r2 += .pi * 2 }
            else { r1 += .pi * 2 }
        }

        let clockwise = r1 > r2
        switch join {
        case .bevel:
            let side: CGFloat = clockwise ? 0.5 : -0.5
            let t0 = segmentTransform(at: p, direction: dir0)
            let t1 = segmentTransform(at: p, direction: dir1)
            let p0 = Vector2(p).applying(transform).float2
            let p1 = Vector2(0, side).applying(t0).applying(transform).float2
            let p2 = Vector2(0, side).applying(t1).applying(transform).float2
            appendJoinTriangle(p0, p1, p2, clockwise: clockwise)
        case .round:
            addRoundJoin(at: p, from: r1, to: r2, clockwise: clockwise)
        case .miter:
            addMiterJoin(at: p, from: dir0, to: dir1, clockwise: clockwise)
        @unknown default:
            fatalError("Unknown stroke join")
        }
    }

    private mutating func appendJoinTriangle(
        _ center: Float2, _ first: Float2, _ second: Float2, clockwise: Bool
    ) {
        vertices.append(center)
        vertices.append(clockwise ? second : first)
        vertices.append(clockwise ? first : second)
    }

    private mutating func addRoundJoin(
        at p: CGPoint, from r1: CGFloat, to r2: CGFloat, clockwise: Bool
    ) {
        let radius = clockwise ? halfWidth : -halfWidth
        let step = 1.0 / roundSegments
        var progress = step
        // Adjacent triangles share their transformed center and endpoint.
        let p0 = Vector2(p)
        let center = p0.applying(transform).float2
        var previous = (Vector2(0, radius).rotated(by: r1) + p0).applying(transform).float2
        while progress < 1.0 {
            let r = lerp(r1, r2, progress)
            let next = (Vector2(0, radius).rotated(by: r) + p0).applying(transform).float2
            appendJoinTriangle(center, previous, next, clockwise: clockwise)
            progress += step
            previous = next
        }
        let last = (Vector2(0, radius).rotated(by: r2) + p0).applying(transform).float2
        appendJoinTriangle(center, previous, last, clockwise: clockwise)
    }

    private mutating func addMiterJoin(
        at p: CGPoint, from dir0: CGPoint, to dir1: CGPoint, clockwise: Bool
    ) {
        let side: CGFloat = clockwise ? 0.5 : -0.5
        let t0 = segmentTransform(at: p, direction: dir0)
        let t1 = segmentTransform(at: p, direction: dir1)
        let pt0 = Vector2(0, side).applying(t0)
        let pt1 = Vector2(0, side).applying(t1)
        let dir0 = Vector2(dir0)
        let dir1 = Vector2(dir1)
        let p0 = Vector2(p)
        let s = Vector2.cross(dir0, dir1)
        let t = Vector2.cross(pt1 - pt0, dir1) / s
        let p1 = pt0 + dir0 * t

        let v0 = p0.applying(transform).float2
        let v1 = p1.applying(transform).float2
        let v2 = pt0.applying(transform).float2
        let v3 = pt1.applying(transform).float2
        appendJoinTriangle(v0, v2, v1, clockwise: clockwise)
        appendJoinTriangle(v0, v1, v3, clockwise: clockwise)
    }
}
