//
//  File: RBStrokeLines.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation

final class RBStrokeLines: RBStrokeLineConsumer {
    let lineCap: CGLineCap
    let pixelScale: Float
    private let boundsTransform: RBAffineTransform
    private let boundsRadiusScale: SIMD2<Float>
    private let miterLimit: Float
    private var minimum = SIMD2<Float>(repeating: .infinity)
    private var maximum = SIMD2<Float>(repeating: -.infinity)
    private(set) var hasJoins = false
    var drawBounds: RBRect { RBRect(lower: minimum, upper: maximum) }
    private var initialPosition = SIMD2<Float>.zero
    private var initialAttribute = RBStroke.Point(radius: 0, alpha: 1)
    private var initialTangent = SIMD2<Float>.zero
    private var finalTangent = SIMD2<Float>.zero
    private var pendingStart = false
    private var subpathStart = 0
    private var prefix: Int?
    private var skipped: (position: SIMD2<Float>, attribute: RBStroke.Point)?
    private(set) var points: [RBStroke.LinePoint] = []

    init(lineCap: CGLineCap, pixelScale: Float,
         transform: RBAffineTransform = .identity, miterLimit: Float = 1) {
        self.lineCap = lineCap
        self.pixelScale = pixelScale
        self.boundsTransform = transform
        self.boundsRadiusScale = transform.scale2() * Float(bitPattern: 0x3fb504f3)
        self.miterLimit = max(miterLimit, 1)
    }

    private func capCorrection(_ segment: SIMD2<Float>, tangent: SIMD2<Float>,
                               radius: Float) -> (direction: SIMD2<Float>, distance: Float)? {
        func normalized(_ value: SIMD2<Float>) -> SIMD2<Float> {
            let squaredLength = value.x * value.x + value.y * value.y
            guard squaredLength > 0, squaredLength.isFinite else {
                return value / sqrt(squaredLength)
            }
            var exponent = Int(squaredLength.bitPattern >> 23)
            var fraction = squaredLength.bitPattern & 0x7fffff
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
            var reciprocalRoot = Float(bitPattern: UInt32((380 - exponent) / 2) << 23 |
                                       UInt32(significand - 256) << 15)
            // Preserve the separately rounded squares and two reciprocal-root
            // refinements before the final vector product. Division by an
            // exact square root can shift the corrected endpoint by one ULP.
            for _ in 0..<2 {
                let square = reciprocalRoot * reciprocalRoot
                reciprocalRoot *= Float(3).addingProduct(-squaredLength, square) * 0.5
            }
            return value * reciprocalRoot
        }
        let direction = normalized(segment)
        let tangent = normalized(tangent)
        let cross = direction.y * tangent.x - direction.x * tangent.y
        let dot = direction.x * tangent.x + direction.y * tangent.y
        let distance = abs(radius * cross / dot)
        let length = sqrt(segment.x * segment.x + segment.y * segment.y)
        guard distance.isFinite, distance > (Float(0.001) * 10) / pixelScale,
              distance < length else { return nil }
        return (direction, distance)
    }

    func moveto(_ position: SIMD2<Float>, _ attribute: RBStroke.Point) {
        finishSubpath()
        subpathStart = points.count
        initialPosition = position
        initialAttribute = attribute
        pendingStart = true
        skipped = nil
    }

    func tangent(_ direction: SIMD2<Float>, _ kind: Int) {
        if kind == 0 { initialTangent = direction }
        else if kind == 1 { finalTangent = direction }
    }

    func lineto(_ position: SIMD2<Float>, _ attribute: RBStroke.Point, _ join: Int16) {
        if pendingStart {
            append(initialPosition - initialTangent, initialAttribute, -3)
            prefix = points.count - 1
            append(initialPosition, initialAttribute, 1)
            pendingStart = false
            if skipped == nil, lineCap == .butt,
               let correction = capCorrection(position - initialPosition,
                                              tangent: initialTangent,
                                              radius: initialAttribute.radius) {
                points[points.count - 1].join = -2
                let adjusted = SIMD2(
                    initialPosition.x.addingProduct(correction.direction.x, correction.distance),
                    initialPosition.y.addingProduct(correction.direction.y, correction.distance))
                append(adjusted, initialAttribute, 2)
            }
        }
        if let skipped {
            // A break inside the current subpath carries no endpoint cap.
            // The saved position supplies adjacency when visible output resumes.
            append(.zero, .init(radius: 0, alpha: 1), -1)
            append(skipped.position, skipped.attribute, 1)
            self.skipped = nil
        }
        append(position, attribute, join)
    }

    private func append(_ position: SIMD2<Float>, _ attribute: RBStroke.Point, _ join: Int16) {
        if attribute.radius > 0, join != -3, points.count > subpathStart,
           points.last?.position == position { return }
        if attribute.radius > 0, join != -3 {
            var extent = boundsRadiusScale * attribute.radius
            if join == 0 { extent *= miterLimit }
            let x = Double(position.x), y = Double(position.y)
            let center = SIMD2(Float(boundsTransform.origin.x.addingProduct(boundsTransform.x.x, x)
                .addingProduct(boundsTransform.y.x, y)),
                Float(boundsTransform.origin.y.addingProduct(boundsTransform.x.y, x)
                    .addingProduct(boundsTransform.y.y, y)))
            minimum = SIMD2(min(minimum.x, center.x - extent.x), min(minimum.y, center.y - extent.y))
            maximum = SIMD2(max(maximum.x, center.x + extent.x), max(maximum.y, center.y + extent.y))
        }
        if join == -2 || join == 0 || join == 2 { hasJoins = true }
        points.append(.init(position: position, radius: attribute.radius,
                            alpha: Float16(attribute.alpha), join: join))
    }

    func skipto(_ position: SIMD2<Float>, _ attribute: RBStroke.Point) {
        pendingStart = false
        skipped = (position, attribute)
    }

    func closepath(_ join: Int16) {
        finishSubpath(closed: true, join: join)
    }

    func finishSubpath(closed: Bool = false, join: Int16 = 1) {
        defer {
            subpathStart = points.count
            prefix = nil
        }
        let count = points.count - subpathStart
        guard count > 0 else { return }
        if count == 1 {
            guard lineCap == .round else {
                points.removeLast()
                subpathStart = points.count
                return
            }
            var repeated = points[points.count - 1]
            repeated.join = 1
            points.append(repeated)
            points.append(repeated)
        } else if count == 2, lineCap != .butt {
            // Coincident positions remain deduplicated while receiving.
            // Finishing supplies the repeated endpoint for a round dot.
            var repeated = points[points.count - 1]
            repeated.join = 1
            points.append(repeated)
        }
        if closed, var prefix = self.prefix {
            // Connect the final edge to the retained prefix rather than
            // adding open caps. The following point supplies seam adjacency.
            let previous = points[points.count - 2]
            if points[prefix + 1].join == -2 {
                // Discard the initial cap correction while retaining the
                // leading ghost and the original seam position.
                let ghost = points[prefix]
                let initial = points[prefix + 1]
                points[prefix + 1] = ghost
                points[prefix + 2] = initial
                points[prefix].join = -1
                prefix += 1
            }
            points[prefix] = previous
            points[prefix].join = -1
            points[prefix + 1].join = join
            hasJoins = hasJoins || join != 1
            var following = points[prefix + 2]
            following.join = -1
            points.append(following)
            subpathStart = points.count
            return
        }
        let index = points.count - 1
        points[index].join = 1
        if !closed, skipped == nil, lineCap == .butt,
           let correction = capCorrection(points[index].position - points[index - 1].position,
                                          tangent: finalTangent, radius: points[index].radius) {
            let end = points[index]
            points[index].position = SIMD2(
                end.position.x.addingProduct(-correction.direction.x, correction.distance),
                end.position.y.addingProduct(-correction.direction.y, correction.distance))
            points[index].join = 2
            hasJoins = true
            var cap = end
            cap.join = -2
            points.append(cap)
        }
        var ghost = points[index]
        ghost.position += finalTangent
        ghost.join = -3
        points.append(ghost)
        subpathStart = points.count
    }
}
