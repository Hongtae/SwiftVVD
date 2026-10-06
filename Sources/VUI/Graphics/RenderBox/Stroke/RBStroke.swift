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
        func flatten(_ consumer: RBStrokeLines) -> Bool {
            let pattern = style.dash.map { Float($0) }
            let width = Float(style.lineWidth)
            var expansion = width * Float(0.7071067690849304)
            if style.lineJoin == .miter {
                expansion = max(expansion, (width * 0.5) * max(Float(style.miterLimit), 1))
            }
            var clip = dashBounds.map(RBRect.init) ?? .infinite
            clip.outset(by: SIMD2(repeating: expansion))
            return pattern.withUnsafeBufferPointer { pattern in
                path.withRBPath { path in
                    flattenPoints(path, transform: CGAffineTransform(translationX: CGFloat(offset.x),
                        y: CGFloat(offset.y)), width: width, lineCap: style.lineCap,
                        lineJoin: style.lineJoin, miterLimit: Float(style.miterLimit),
                        flatness: Float(0.25) * RBFloatMath.reciprocal(pixelScale), clip: clip,
                        pattern: pattern, phase: Float(style.dashPhase), consumer: consumer)
                }
            }
        }
        var moveCount = 0
        path.forEach { element in
            if case .move = element { moveCount += 1 }
        }
        if moveCount > 1 {
            // Keep multiple-contour admission separate from the single-line
            // primitive route. One producer chain owns every
            // contour so move boundaries retain pending endpoints and tangents.
            func multipleContours() -> [LinePoint]? {
                typealias Vertex = (position: SIMD2<Float>,
                                    controls: (SIMD2<Float>, SIMD2<Float>)?,
                                    constantQuadratic: Bool)
                var contours: [(vertices: [Vertex], closed: Bool)] = []
                var supported = true
                func raster(_ point: CGPoint) -> SIMD2<Float> {
                    SIMD2(Float(point.x), Float(point.y)) + offset
                }
                func append(_ position: SIMD2<Float>,
                            controls: (SIMD2<Float>, SIMD2<Float>)? = nil,
                            constantQuadratic: Bool = false) {
                    guard let last = contours.indices.last, !contours[last].closed else {
                        supported = false
                        return
                    }
                    contours[last].vertices.append((position, controls, constantQuadratic))
                }
                path.forEach { element in
                    guard supported else { return }
                    switch element {
                    case let .move(point):
                        contours.append(([(raster(point), nil, false)], false))
                    case let .line(point):
                        append(raster(point))
                    case let .quadCurve(end, control):
                        guard let start = contours.last?.vertices.last?.position else {
                            supported = false
                            return
                        }
                        let end = raster(end)
                        let control = raster(control)
                        let twiceControl = control * 2
                        append(end, controls: ((start + twiceControl) * (Float(1) / 3),
                                               (end + twiceControl) * (Float(1) / 3)),
                               constantQuadratic: end == start && control == start)
                    case let .curve(end, first, second):
                        append(raster(end), controls: (raster(first), raster(second)))
                    case .closeSubpath:
                        guard let last = contours.indices.last, !contours[last].closed else {
                            supported = false
                            return
                        }
                        contours[last].closed = true
                    }
                }
                let radius = Float(style.lineWidth * 0.5)
                let miterLimit = Float(style.miterLimit)
                guard supported, contours.count >= 2,
                      [CGLineJoin.miter, .round, .bevel].contains(style.lineJoin),
                      pixelScale.isFinite, pixelScale > 0,
                      radius.isFinite, radius > 0.25 / pixelScale,
                      miterLimit.isFinite, (miterLimit * miterLimit).isFinite else { return nil }
                func isCoincident(_ vertex: Vertex, after start: SIMD2<Float>) -> Bool {
                    vertex.position == start &&
                        (vertex.controls.map { $0.0 == start && $0.1 == start } ?? true)
                }
                // Admission uses original quadratic identity. Float conversion
                // can displace its controls; the producer retains those values.
                func isDegenerate(_ vertex: Vertex, after start: SIMD2<Float>) -> Bool {
                    vertex.constantQuadratic || isCoincident(vertex, after: start)
                }
                let hasCurve = contours.contains { contour in
                    contour.vertices.indices.dropFirst().contains { index in
                        let vertex = contour.vertices[index]
                        return vertex.controls != nil &&
                            !isDegenerate(vertex, after: contour.vertices[index - 1].position)
                    }
                }
                let coincidentContours = contours.map { contour in
                    contour.vertices.indices.dropFirst().contains { index in
                        isDegenerate(contour.vertices[index],
                                     after: contour.vertices[index - 1].position)
                    }
                }
                let degenerateContourCount = contours.indices.reduce(0) { count, index in
                    let degenerate = contours[index].vertices.count == 1 || coincidentContours[index]
                    return count + (degenerate ? 1 : 0)
                }
                if hasCurve {
                    // Curved contours share the producer chain within the
                    // supported style, transform and scale range.
                    guard nonlinear, offset == .zero,
                          pixelScale >= 0.25, radius <= 12,
                          style.lineJoin == .miter,
                          contours.count == 2 ||
                            (contours.count == 3 && coincidentContours.contains(true)) else { return nil }
                }
                if degenerateContourCount > 0 {
                    // Keep coincident commands in the shared producer. Their
                    // empty-line and tangent state can cross contour moves.
                    guard degenerateContourCount == 1, contours.count <= 3,
                          style.lineJoin == .miter, offset == .zero,
                          pixelScale >= 0.25, radius <= 12 else { return nil }
                    if coincidentContours.contains(true) {
                        for index in contours.indices {
                            let vertices = contours[index].vertices
                            if coincidentContours[index] {
                                let convertedConstant = vertices.indices.dropFirst().contains { edge in
                                    vertices[edge].constantQuadratic &&
                                        !isCoincident(vertices[edge], after: vertices[edge - 1].position)
                                }
                                guard !convertedConstant || vertices.count == 2 else { return nil }
                                guard vertices.count <= 6 else { return nil }
                            } else {
                                // Companion contours may have a single outgoing edge.
                                guard vertices.count >= 2 else { return nil }
                            }
                        }
                    }
                }
                for contour in contours {
                    guard !contour.vertices.isEmpty,
                          contour.vertices.allSatisfy({ $0.position.x.isFinite && $0.position.y.isFinite }) else { return nil }
                    for index in 1..<contour.vertices.count {
                        let start = contour.vertices[index - 1].position
                        let vertex = contour.vertices[index]
                        let delta = vertex.position - start
                        let squaredLength = delta.x * delta.x + delta.y * delta.y
                        guard squaredLength.isFinite else { return nil }
                        if let controls = vertex.controls {
                            guard controls.0.x.isFinite, controls.0.y.isFinite,
                                  controls.1.x.isFinite, controls.1.y.isFinite else { return nil }
                        }
                        if isDegenerate(vertex, after: start) { continue }
                        guard squaredLength > 0 else { return nil }
                        if let controls = vertex.controls {
                            let a = controls.0 - start
                            let b = controls.1 - start
                            let firstProjection = a.x * delta.x + a.y * delta.y
                            let secondProjection = b.x * delta.x + b.y * delta.y
                            guard firstProjection >= 0, secondProjection <= squaredLength,
                                  firstProjection <= secondProjection else { return nil }
                        }
                    }
                    if contour.closed {
                        let delta = contour.vertices[0].position - contour.vertices[contour.vertices.count - 1].position
                        guard (delta.x * delta.x + delta.y * delta.y).isFinite else { return nil }
                    }
                }
                let consumer = RBStrokeLines(lineCap: style.lineCap, pixelScale: pixelScale)
                if dashed {
                    guard let bounds = dashBounds,
                          !bounds.isNull, !bounds.isInfinite,
                          bounds.width.isFinite, bounds.height.isFinite,
                          bounds.width > 0, bounds.height > 0,
                          style.dash.count.isMultiple(of: 2),
                          style.dashPhase.isFinite else { return nil }
                    func inside(_ point: SIMD2<Float>) -> Bool {
                        CGFloat(point.x) >= bounds.minX && CGFloat(point.x) <= bounds.maxX &&
                            CGFloat(point.y) >= bounds.minY && CGFloat(point.y) <= bounds.maxY
                    }
                    guard contours.allSatisfy({ contour in
                        contour.vertices.allSatisfy { vertex in
                            inside(vertex.position) &&
                                (vertex.controls.map { inside($0.0) && inside($0.1) } ?? true)
                        }
                    }) else { return nil }
                }
                guard flatten(consumer) else { return nil }
                consumer.finishSubpath()
                guard consumer.points.count <= 4096,
                      consumer.points.allSatisfy({ [-3, -2, -1, 0, 1, 2].contains($0.join) }) else { return nil }
                return consumer.points
            }
            return multipleContours()
        }
        var vertices: [(position: SIMD2<Float>, controls: (SIMD2<Float>, SIMD2<Float>)?)] = []
        var started = false
        var closed = false
        var supported = true
        func raster(_ point: CGPoint) -> SIMD2<Float> {
            SIMD2(Float(point.x), Float(point.y)) + offset
        }
        func appendCubic(_ first: SIMD2<Float>, _ second: SIMD2<Float>, _ end: SIMD2<Float>) {
            guard started, let start = vertices.last?.position,
                  first.x.isFinite, first.y.isFinite, second.x.isFinite, second.y.isFinite,
                  end.x.isFinite, end.y.isFinite else {
                supported = false
                return
            }
            let direction = end - start
            let squaredLength = direction.x * direction.x + direction.y * direction.y
            let a = first - start
            let b = second - start
            let firstProjection = a.x * direction.x + a.y * direction.y
            let secondProjection = b.x * direction.x + b.y * direction.y
            let coincident = first == start && second == start && end == start
            let monotonic = squaredLength.isFinite && squaredLength > 0 &&
                firstProjection >= 0 && secondProjection <= squaredLength &&
                firstProjection <= secondProjection
            guard coincident || monotonic else {
                supported = false
                return
            }
            vertices.append((end, (first, second)))
        }
        path.forEach { element in
            guard supported else { return }
            guard !closed else {
                supported = false
                return
            }
            switch element {
            case let .move(point):
                guard !started else {
                    supported = false
                    return
                }
                started = true
                vertices.append((raster(point), nil))
            case let .line(point):
                guard started else {
                    supported = false
                    return
                }
                let position = raster(point)
                vertices.append((position, nil))
            case let .quadCurve(end, control):
                guard let start = vertices.last?.position else {
                    supported = false
                    return
                }
                let end = raster(end)
                let twiceControl = raster(control) * 2
                appendCubic((start + twiceControl) * (Float(1) / 3),
                            (end + twiceControl) * (Float(1) / 3), end)
            case let .curve(end, first, second):
                appendCubic(raster(first), raster(second), raster(end))
            case .closeSubpath:
                guard started else {
                    supported = false
                    return
                }
                closed = true
            }
        }
        // Ignore coincident commands only for admission. The flattener still
        // receives every command and owns the empty-line state transition.
        let activeVertices = vertices.enumerated().filter { index, vertex in
            guard index > 0 else { return true }
            let previous = vertices[index - 1].position
            return vertex.position != previous ||
                (vertex.controls.map { $0.0 != previous || $0.1 != previous } ?? false)
        }.map(\.element)
        let positions = activeVertices.map(\.position)
        let hasCurve = activeVertices.contains(where: { $0.controls != nil })
        let hasNonlinearCurve = activeVertices.enumerated().dropFirst().contains { index, vertex in
            guard let controls = vertex.controls else { return false }
            let direction = vertex.position - activeVertices[index - 1].position
            let a = controls.0 - activeVertices[index - 1].position
            let b = controls.1 - activeVertices[index - 1].position
            return a.x * direction.y - a.y * direction.x != 0 ||
                b.x * direction.y - b.y * direction.x != 0
        }
        let nonlinearSegmentsSupported = activeVertices.count == 2 ||
            (!dashed && activeVertices.count == 3)
        let openLineWithZeroCommands = !closed && activeVertices.count == 2 &&
            vertices.count > activeVertices.count && vertices.allSatisfy { $0.controls == nil }
        let lineContour = (!hasCurve && activeVertices.count >= (closed ? 2 : 3)) ||
            openLineWithZeroCommands
        let solidLineContour = !dashed && lineContour
        // A single solid open line belongs to the primitive consumer, even
        // when coincident. Other empty command contours retain StrokeLines.
        let primitiveLine = !closed && !dashed && vertices.count == 2 &&
            vertices.last?.controls == nil
        let emptyContour = !primitiveLine && vertices.count > 1 && activeVertices.count == 1 &&
            style.lineCap == .round
        guard supported, !closed || lineContour || emptyContour,
              positions.count >= 2 || emptyContour,
              positions.count >= 3 || hasCurve || dashed || solidLineContour || emptyContour,
              style.lineCap == .butt || hasCurve || dashed || solidLineContour || emptyContour,
              nonlinear == hasNonlinearCurve || (dashed && !hasNonlinearCurve) ||
                solidLineContour || emptyContour,
              !hasNonlinearCurve || nonlinearSegmentsSupported,
              positions.allSatisfy({ $0.x.isFinite && $0.y.isFinite }) else { return nil }
        for index in 1..<positions.count {
            let delta = positions[index] - positions[index - 1]
            let lengthSquared = delta.x * delta.x + delta.y * delta.y
            guard lengthSquared.isFinite, lengthSquared > 0 else { return nil }
        }
        if closed, let first = positions.first, let last = positions.last {
            let delta = first - last
            guard (delta.x * delta.x + delta.y * delta.y).isFinite else { return nil }
        }
        let radius = Float(style.lineWidth * 0.5)
        let miterLimit = Float(style.miterLimit)
        guard pixelScale.isFinite, pixelScale > 0,
              pixelScale >= 1 || solidLineContour || (closed && lineContour) ||
                openLineWithZeroCommands || emptyContour,
              radius.isFinite, radius > 0.25 / pixelScale,
              !hasNonlinearCurve || radius <= 10,
              miterLimit.isFinite, (miterLimit * miterLimit).isFinite else { return nil }
        let consumer = RBStrokeLines(lineCap: style.lineCap, pixelScale: pixelScale)
        if dashed {
            // Interior convex controls cannot reach the dashed skip consumer.
            // Outside segments, closed curves and pattern
            // canonicalization retain the general stroking path.
            guard let bounds = dashBounds,
                  !bounds.isNull, !bounds.isInfinite,
                  bounds.width.isFinite, bounds.height.isFinite,
                  bounds.width > 0, bounds.height > 0,
                  style.dash.count.isMultiple(of: 2),
                  style.dashPhase.isFinite else { return nil }
            func inside(_ point: SIMD2<Float>) -> Bool {
                CGFloat(point.x) >= bounds.minX && CGFloat(point.x) <= bounds.maxX &&
                    CGFloat(point.y) >= bounds.minY && CGFloat(point.y) <= bounds.maxY
            }
            guard vertices.allSatisfy({ vertex in
                inside(vertex.position) && (vertex.controls.map { inside($0.0) && inside($0.1) } ?? true)
            }) else { return nil }
        }
        guard flatten(consumer) else { return nil }
        consumer.finishSubpath()
        // Supported solid line contours and two-segment nonlinear contours
        // carry limited joins through the same point consumer.
        let twoSegmentNonlinearContour = hasNonlinearCurve && activeVertices.count == 3
        if !dashed, style.lineJoin == .miter, !twoSegmentNonlinearContour, !solidLineContour {
            for index in consumer.points.indices where consumer.points[index].join == 2 {
                let capBoundary = (index > 0 && consumer.points[index - 1].join == -2) ||
                    (index + 1 < consumer.points.count && consumer.points[index + 1].join == -2)
                if !capBoundary { return nil }
            }
        }
        guard consumer.points.count <= 4096,
              consumer.points.allSatisfy({ [-3, -2, -1, 0, 1, 2].contains($0.join) }) else { return nil }
        return consumer.points
    }
}

protocol RBStrokeLineConsumer: AnyObject {
    func closepath(_ join: Int16)
    func moveto(_ position: SIMD2<Float>, _ attribute: RBStroke.Point)
    func lineto(_ position: SIMD2<Float>, _ attribute: RBStroke.Point, _ join: Int16)
    func skipto(_ position: SIMD2<Float>, _ attribute: RBStroke.Point)
    func tangent(_ direction: SIMD2<Float>, _ kind: Int)
}
