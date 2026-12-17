//
//  File: RBStroke.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation

enum RBStroke {
    struct Point {
        var radius: Float
        var alpha: Float
    }

    struct LinePoint {
        var position: SIMD2<Float>
        var radius: Float
        var alpha: Float16
        var join: Int16
    }

    static func polyline(_ path: Path, style: StrokeStyle,
                         offset: SIMD2<Float> = .zero,
                         nonlinear: Bool = false,
                         pixelScale: Float = 1,
                         dashBounds: CGRect? = nil) -> [LinePoint]? {
        let dashed = !style.dash.isEmpty
        guard [CGLineCap.butt, .square, .round].contains(style.lineCap),
              !dashed || dashBounds != nil, style.lineWidth.isFinite, style.lineWidth > 0,
              style.miterLimit.isFinite, style.miterLimit > 0 else { return nil }
        let radius = Float(style.lineWidth * 0.5)
        let miterLimit = Float(style.miterLimit)
        guard pixelScale.isFinite, pixelScale > 0,
              radius.isFinite, radius > 0.25 / pixelScale,
              miterLimit.isFinite, (miterLimit * miterLimit).isFinite else { return nil }
        if dashed {
            // Only interior controls are admitted here. The Dasher still
            // receives the original commands and its own expanded clip.
            guard let bounds = dashBounds, !bounds.isNull, !bounds.isInfinite,
                  bounds.width.isFinite, bounds.height.isFinite,
                  bounds.width > 0, bounds.height > 0,
                  style.dash.count.isMultiple(of: 2), style.dashPhase.isFinite else { return nil }
        }

        // Check the source in one traversal. The flattener below must still
        // see every command, including coincident edges and contour moves.
        let bounds = dashed ? dashBounds : nil
        var contour = PolylineContour()
        var group = PolylineGroup()
        var supported = true
        path.forEach { element in
            guard supported else { return }
            if case .move = element, contour.count > 0 {
                guard group.append(contour) else {
                    supported = false
                    return
                }
                contour = PolylineContour()
            }
            supported = contour.append(element, offset: offset, bounds: bounds)
        }
        guard supported, contour.count > 0 else { return nil }

        let checkMiterCaps: Bool
        if group.count > 0 {
            guard group.append(contour),
                  group.supports(style: style, nonlinear: nonlinear,
                                 offset: offset, pixelScale: pixelScale, radius: radius)
            else { return nil }
            checkMiterCaps = false
        } else {
            guard contour.supports(style: style, dashed: dashed, nonlinear: nonlinear,
                                   pixelScale: pixelScale, radius: radius)
            else { return nil }
            checkMiterCaps = !dashed && style.lineJoin == .miter &&
                !contour.isLineContour && !(contour.isNonlinear && contour.activeCount == 3)
        }

        let consumer = RBStrokeLines(lineCap: style.lineCap, pixelScale: pixelScale)
        let pattern = style.dash.map { Float($0) }
        let width = Float(style.lineWidth)
        var expansion = width * Float(0.7071067690849304)
        if style.lineJoin == .miter {
            expansion = max(expansion, (width * 0.5) * max(Float(style.miterLimit), 1))
        }
        var clip = dashBounds.map(RBRect.init) ?? .infinite
        clip.outset(by: SIMD2(repeating: expansion))
        let flattened = pattern.withUnsafeBufferPointer { pattern in
            path.withRBPath { path in
                flattenPoints(path, transform: CGAffineTransform(translationX: CGFloat(offset.x),
                    y: CGFloat(offset.y)), width: width, lineCap: style.lineCap,
                    lineJoin: style.lineJoin, miterLimit: Float(style.miterLimit),
                    flatness: Float(0.25) * RBFloatMath.reciprocal(pixelScale), clip: clip,
                    pattern: pattern, phase: Float(style.dashPhase), consumer: consumer)
            }
        }
        guard flattened else { return nil }
        consumer.finishSubpath()
        if checkMiterCaps {
            for index in consumer.points.indices where consumer.points[index].join == 2 {
                let capBoundary = (index > 0 && consumer.points[index - 1].join == -2) ||
                    (index + 1 < consumer.points.count && consumer.points[index + 1].join == -2)
                if !capBoundary { return nil }
            }
        }
        guard consumer.points.count <= 4096,
              consumer.points.allSatisfy({ (-3...2).contains($0.join) }) else { return nil }
        return consumer.points
    }

    // Admission needs the first and previous positions, never an array of
    // copied vertices. An exact duplicate edge leaves the active endpoint intact.
    private struct PolylineContour {
        private var first = SIMD2<Float>.zero
        private var previous = SIMD2<Float>.zero
        private var closed = false
        private var hasControls = false
        private(set) var count = 0
        private(set) var activeCount = 0
        private(set) var hasCurve = false
        private(set) var isNonlinear = false
        private(set) var displacedConstant = false

        mutating func append(
            _ element: Path.Element, offset: SIMD2<Float>, bounds: CGRect?
        ) -> Bool {
            func raster(_ point: CGPoint) -> SIMD2<Float> {
                SIMD2(Float(point.x), Float(point.y)) + offset
            }
            func inside(_ point: SIMD2<Float>) -> Bool {
                guard point.x.isFinite, point.y.isFinite else { return false }
                guard let bounds else { return true }
                return CGFloat(point.x) >= bounds.minX && CGFloat(point.x) <= bounds.maxX &&
                    CGFloat(point.y) >= bounds.minY && CGFloat(point.y) <= bounds.maxY
            }
            guard !closed else { return false }
            let end: SIMD2<Float>
            let controls: (SIMD2<Float>, SIMD2<Float>)?
            var constantQuadratic = false
            switch element {
            case let .move(point):
                first = raster(point)
                previous = first
                count = 1
                activeCount = 1
                return inside(first)
            case .closeSubpath:
                guard count > 0 else { return false }
                closed = true
                let delta = first - previous
                return (delta.x * delta.x + delta.y * delta.y).isFinite
            case let .line(point):
                end = raster(point)
                controls = nil
            case let .quadCurve(point, control):
                end = raster(point)
                let control = raster(control)
                let twiceControl = control * 2
                controls = ((previous + twiceControl) * (Float(1) / 3),
                            (end + twiceControl) * (Float(1) / 3))
                constantQuadratic = end == previous && control == previous
            case let .curve(point, a, b):
                end = raster(point)
                controls = (raster(a), raster(b))
            }
            guard count > 0, inside(end) else { return false }
            count += 1
            let direction = end - previous
            let squaredLength = direction.x * direction.x + direction.y * direction.y
            guard squaredLength.isFinite else { return false }
            if let (first, second) = controls {
                hasControls = true
                guard inside(first), inside(second) else { return false }
                if end == previous && first == previous && second == previous { return true }
                // A constant quadratic can acquire displaced Float controls
                // during cubic conversion. Only the multi-contour route admits it.
                if constantQuadratic {
                    displacedConstant = true
                    return true
                }
                let a = first - previous
                let b = second - previous
                let firstProjection = a.x * direction.x + a.y * direction.y
                let secondProjection = b.x * direction.x + b.y * direction.y
                guard firstProjection >= 0, secondProjection <= squaredLength,
                      firstProjection <= secondProjection else { return false }
                hasCurve = true
                if a.x * direction.y - a.y * direction.x != 0 ||
                    b.x * direction.y - b.y * direction.x != 0 {
                    isNonlinear = true
                }
            } else if end == previous {
                return true
            }
            guard squaredLength > 0 else { return false }
            activeCount += 1
            previous = end
            return true
        }

        private var openLineWithZeroCommands: Bool {
            !closed && activeCount == 2 && count > activeCount && !hasControls
        }

        var isLineContour: Bool {
            (!hasCurve && activeCount >= (closed ? 2 : 3)) || openLineWithZeroCommands
        }

        func supports(
            style: StrokeStyle, dashed: Bool, nonlinear: Bool, pixelScale: Float, radius: Float
        ) -> Bool {
            guard !displacedConstant else { return false }
            let lineContour = isLineContour
            let solidLineContour = !dashed && lineContour
            // A single solid open line belongs to the primitive consumer,
            // including a coincident one.
            let primitiveLine = !closed && !dashed && count == 2 && !hasControls
            let emptyContour = !primitiveLine && count > 1 && activeCount == 1 &&
                style.lineCap == .round
            guard !closed || lineContour || emptyContour,
                  activeCount >= 2 || emptyContour,
                  activeCount >= 3 || hasCurve || dashed || solidLineContour || emptyContour,
                  style.lineCap == .butt || hasCurve || dashed || solidLineContour || emptyContour,
                  nonlinear == isNonlinear || (dashed && !isNonlinear) ||
                    solidLineContour || emptyContour,
                  !isNonlinear || activeCount == 2 || (!dashed && activeCount == 3),
                  pixelScale >= 1 || solidLineContour || (closed && lineContour) ||
                    openLineWithZeroCommands || emptyContour,
                  !isNonlinear || radius <= 10 else { return false }
            return true
        }
    }

    private struct PolylineGroup {
        private(set) var count = 0
        private var hasCurve = false
        private var hasCoincidentEdge = false
        private var degenerateCount = 0

        mutating func append(_ contour: PolylineContour) -> Bool {
            count += 1
            hasCurve = hasCurve || contour.hasCurve
            if contour.activeCount < contour.count {
                guard contour.count <= 6,
                      !contour.displacedConstant || contour.count == 2 else { return false }
                hasCoincidentEdge = true
                degenerateCount += 1
            } else if contour.count == 1 {
                degenerateCount += 1
            }
            return degenerateCount <= 1
        }

        func supports(
            style: StrokeStyle, nonlinear: Bool, offset: SIMD2<Float>,
            pixelScale: Float, radius: Float
        ) -> Bool {
            guard [CGLineJoin.miter, .round, .bevel].contains(style.lineJoin) else { return false }
            if hasCurve || degenerateCount > 0 {
                guard offset == .zero, pixelScale >= 0.25, radius <= 12,
                      style.lineJoin == .miter, count <= 3 else { return false }
            }
            if hasCurve {
                guard nonlinear, count == 2 || (count == 3 && hasCoincidentEdge) else { return false }
            }
            return true
        }
    }
}

protocol RBStrokeLineConsumer: AnyObject {
    func closepath(_ join: Int16)
    func moveto(_ position: SIMD2<Float>, _ attribute: RBStroke.Point)
    func lineto(_ position: SIMD2<Float>, _ attribute: RBStroke.Point, _ join: Int16)
    func skipto(_ position: SIMD2<Float>, _ attribute: RBStroke.Point)
    func tangent(_ direction: SIMD2<Float>, _ kind: Int)
}
