//
//  File: RBCoverage.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation

enum RBCoverage {
    class Visitor {
        func visit(_ coverage: Primitive) { preconditionFailure("Missing Primitive coverage receiver.") }
        func visit(_ coverage: Stroke<StrokeablePath>) { preconditionFailure("Missing Stroke coverage receiver.") }
    }

    struct Path {
        var path: RBPath
        let transform: CGAffineTransform?
        let scalar: Float
        let rule: UInt8
        var mode: UInt8

        init(path: VUI.Path, style: FillStyle) {
            switch path.storage {
            case let .path(box): self.path = RBPath(box)
            case let .rect(rect): self.path = RBPath.rect(rect)
            default: preconditionFailure("Path coverage requires retained command storage.")
            }
            transform = nil
            scalar = 0
            rule = style.isEOFilled ? 1 : 0
            mode = style.isAntialiased ? 0 : 1
        }

        func bounds(transform: CGAffineTransform, flags: RBDisplayList.BoundsFlags) -> RBRect {
            let basis = self.transform.map { $0.concatenating(transform) } ?? transform
            return RBRect(path.boundingRect.applying(basis))
        }
    }

    struct Primitive: Equatable {
        var rect: RBRect = .init(.zero)
        var cornerRadii: SIMD4<Float> = .zero
        var aspect: Float = 1
        var strokeWidth: Float = 0
        var blurDistance: Float = 0
        var kind: UInt8 = 0
        var mode: UInt8 = 0
        var flags: UInt8 = 0

        init() {}

        func bounds(transform: CGAffineTransform, flags boundsFlags: RBDisplayList.BoundsFlags = []) -> RBRect {
            if kind == 1 { return .infinite }
            precondition(!(9...11).contains(kind), "Unsupported primitive coverage kind.")
            guard (2...8).contains(kind) else { return RBRect(.zero) }
            if flags & 1 != 0 { return .infinite }
            if kind == 6 || kind == 8, rect.size == .zero { return RBRect(.zero) }
            var bounds = RBRect(origin: SIMD2(rect.origin.x * aspect, rect.origin.y),
                                size: SIMD2(rect.size.x * aspect, rect.size.y)).standardized
            func expand(_ distance: Float) {
                let amount = fmaxf(distance, 0)
                for index in 0..<2 where bounds.size[index] < Float.greatestFiniteMagnitude {
                    bounds.origin[index] -= amount
                    bounds.size[index] = bounds.size[index].addingProduct(2, amount)
                }
            }
            if strokeWidth > 0 {
                expand(strokeWidth * (kind == 8 ? Float(0.7071067690849304) : 0.5))
            }
            if flags & 4 != 0 { expand(blurDistance * Float(2.8)) }
            else if mode >= 3 { expand(blurDistance) }
            return bounds.applying(transform)
        }

        func makeShadow(relative: CGAffineTransform, radius: Float,
                        inverted: Bool, alpha: inout Float) -> Self? {
            guard kind == 2, flags == 0, aspect == 1,
                  strokeWidth == 0, blurDistance == 0,
                  [relative.a, relative.b, relative.c, relative.d,
                   relative.tx, relative.ty].allSatisfy(\.isFinite),
                  radius.isFinite, rect.size.x > 0, rect.size.y > 0,
                  [rect.origin.x, rect.origin.y, rect.size.x, rect.size.y].allSatisfy(\.isFinite)
            else { return nil }
            var result = self
            result.kind = 3
            if radius == 0, inverted, mode <= 1 {
                result.flags = 7
                return result
            }
            // The source edge mode survives on the generated primitive.
            // Its blur distance controls the shadow coverage independently.
            guard mode <= 1, !inverted else { return nil }
            let radius = radius * RBAffineTransform(relative).scale()
            guard radius.isFinite, radius > 0 else { return nil }
            let minimum = min(rect.size.x, rect.size.y)
            result.cornerRadii = SIMD4(repeating: min(Float(1.8) * radius, minimum * 0.5))
            result.blurDistance = radius
            result.flags = 6
            let diameter = Float(2.8) * radius
            if minimum < diameter {
                let fraction = minimum / diameter
                alpha *= fraction / Float(0.41422712802886963)
                    .addingProduct(0.5857728719711304, fraction)
            }
            return result
        }

        func rectangular(transform: CGAffineTransform) -> Bool {
            if kind < 2 { return true }
            if flags & 5 != 0 || mode > 1 { return false }
            if strokeWidth > 0, strokeWidth < max(rect.size.x, rect.size.y) { return false }
            if kind == 5 || kind == 7 { return false }
            if kind == 6 || kind == 8, rect.size != .zero { return false }
            precondition(!(9...11).contains(kind), "Unsupported primitive coverage kind.")
            if kind == 3 || kind == 4, cornerRadii != .zero { return false }
            guard (transform.b == 0 && transform.c == 0) ||
                  (transform.a == 0 && transform.d == 0) else { return false }
            if mode == 1 { return true }
            var bounds = rect.applying(transform)
            if strokeWidth > 0 {
                let radius = max(strokeWidth * 0.5, 0)
                bounds.origin -= SIMD2(repeating: radius)
                bounds.size = SIMD2(bounds.size.x.addingProduct(2, radius),
                                    bounds.size.y.addingProduct(2, radius))
            }
            return bounds.isIntegral
        }

        func contains(_ bounds: RBRect, transform: CGAffineTransform) -> Bool {
            if kind == 0 { return false }
            if kind == 1 { return true }
            guard flags & 5 == 0, strokeWidth <= 0, mode <= 1 else { return false }
            var basis = transform
            basis.a *= CGFloat(aspect)
            basis.b *= CGFloat(aspect)
            if kind == 2 { return rect.contains(bounds, transform: basis) }
            if (3...5).contains(kind) {
                let radius = max(max(cornerRadii.x, cornerRadii.y),
                                 max(cornerRadii.z, cornerRadii.w))
                for inset in [SIMD2<Float>(0, radius), SIMD2<Float>(radius, 0)] {
                    let size = SIMD2(rect.size.x.addingProduct(-2, inset.x),
                                     rect.size.y.addingProduct(-2, inset.y))
                    if size.x >= 0, size.y >= 0,
                       RBRect(origin: rect.origin + inset, size: size).contains(bounds, transform: basis) {
                        return true
                    }
                }
                return false
            }
            precondition(!(9...11).contains(kind), "Unsupported primitive coverage kind.")
            return false
        }

        func simplify(transform: CGAffineTransform, coverage: inout Self,
                      coverageTransform: inout CGAffineTransform) -> Bool {
            if coverage.kind == 0 { return true }
            if coverage.kind != 1 {
                guard coverage.kind == 2, coverage.strokeWidth <= 0,
                      coverage.flags & 4 == 0, coverage.mode <= 1,
                      coverage.mode == mode,
                      coverage.contains(bounds(transform: transform), transform: coverageTransform)
                else { return false }
            }
            coverage = self
            coverageTransform = transform
            return true
        }

        // Path construction preserves Double normalization until the final
        // Float storage boundary, including signed elliptic extents.
        init?(path: VUI.Path) {
            switch path.storage {
            case let .rect(rect):
                self.rect = RBRect(rect.standardized)
                kind = 2
                cornerRadii = .zero
            case let .ellipse(rect):
                let rect = rect.standardized
                let ratio = rect.width / rect.height
                aspect = Float(ratio)
                guard aspect.isFinite, aspect > 0 else { return nil }
                let inverse = 1 / ratio
                self.rect = RBRect(origin: SIMD2(Float(rect.origin.x * inverse), Float(rect.origin.y)),
                                   size: SIMD2(Float(rect.size.width * inverse), Float(rect.size.height)))
                kind = 5
                cornerRadii = SIMD4(repeating: Float(rect.height * 0.5))
            case let .roundedRect(rounded):
                self.rect = RBRect(rounded.rect.standardized)
                let maximum = min(self.rect.size.x, self.rect.size.y) * 0.5
                let multiplier: Float
                switch rounded.style {
                case .circular:
                    kind = 3
                    multiplier = 1
                case .continuous:
                    kind = 4
                    multiplier = 1.275
                }
                switch rounded.radii {
                case .uniform, .elliptic:
                    let size = rounded.radii.cornerSize!
                    let width = size.width, height = size.height
                    guard width.isFinite, height.isFinite else { return nil }
                    let corner = VUI.Path.PathData.Mapper.clampedCornerSize(
                        CGSize(width: width, height: height), in: rounded.rect)
                    var rx = Double(corner.width)
                    var ry = Double(corner.height)
                    var inverse = 1.0
                    if rx > 0 && ry > 0 {
                        if rounded.style == .circular,
                           rounded.rect.size.width == rounded.rect.size.height,
                           rx == ry, rx * 2 == rounded.rect.size.width {
                            kind = 5
                        }
                        rx *= Double(multiplier)
                        ry *= Double(multiplier)
                        if rx != ry {
                            let ratio = rx / ry
                            aspect = Float(ratio)
                            inverse = 1 / ratio
                        }
                    } else {
                        kind = 2
                    }
                    guard aspect.isFinite, aspect > 0 else { return nil }
                    // Preserve signed extents and narrow only after normalization.
                    // The distance payload consumes those signs directly.
                    self.rect = RBRect(
                        origin: SIMD2(Float(rounded.rect.origin.x * inverse), Float(rounded.rect.origin.y)),
                        size: SIMD2(Float(rounded.rect.size.width * inverse), Float(rounded.rect.size.height)))
                    cornerRadii = SIMD4(repeating: Float(ry))
                case let .uneven(topLeft, topRight, bottomRight, bottomLeft):
                    cornerRadii = SIMD4(
                        min(max(0, Float(topLeft)), maximum) * multiplier,
                        min(max(0, Float(topRight)), maximum) * multiplier,
                        min(max(0, Float(bottomRight)), maximum) * multiplier,
                        min(max(0, Float(bottomLeft)), maximum) * multiplier)
                }
            default: return nil
            }
            guard rect.size.x != 0, rect.size.y != 0,
                  [rect.origin.x, rect.origin.y, rect.size.x, rect.size.y].allSatisfy(\.isFinite) else {
                return nil
            }
        }
    }
}
