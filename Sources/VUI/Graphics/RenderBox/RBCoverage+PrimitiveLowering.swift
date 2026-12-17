//
//  File: RBCoverage+PrimitiveLowering.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation

extension RBCoverage.Primitive {
    static func reciprocalHeight(_ height: Float) -> Float {
        RBFloatMath.reciprocal(height)
    }

    static func hasIntegralBounds(_ rect: CGRect) -> Bool {
        let x = Float(rect.minX), y = Float(rect.minY)
        // Only the small interval above an integer boundary elides coverage.
        // Keep the bounds and endpoint additions in the shader's Float domain.
        return [x, y, x + Float(rect.width), y + Float(rect.height)].allSatisfy {
            $0.isFinite && abs($0 - floor($0)) <= Float(0.005)
        }
    }

    struct Lowering {
        let frame: CGRect
        let drawBounds: RBBounds
        let expandedWidth: Float
        let expandedHeight: Float
        let reciprocalHeight: Float
        var unitWidth: Float { expandedWidth * reciprocalHeight }
        let edges: SIMD2<Float>
        let cornerRadii: SIMD4<Float>
        let distanceScale: Float
        let strokeRadius: Float
        var kind: UInt32
        let mode: UInt32
        let innerInsets: SIMD4<Float>
        let mainIndices: [UInt16]
        let extraIndices: [UInt16]
        var pixelTransform: CGAffineTransform?
        var alpha: Float = 1
    }

    func lowering(pixelTransform: CGAffineTransform, clipBounds: CGRect? = nil,
                  mayDiscardAlpha: Bool = true, requiresClipCoverage: Bool = false,
                  scaleOverride: Float? = nil) -> Lowering? {
        if (6...8).contains(kind) {
            return lowerLine(pixelTransform: pixelTransform, clipBounds: clipBounds,
                             mayDiscardAlpha: mayDiscardAlpha,
                             requiresClipCoverage: requiresClipCoverage)
        }
        let rect = self.rect.cgRect
        let isAntialiased = mode == 0
        let inverted = flags & 1 != 0
        let blurRadius = blurDistance
        let kind = UInt32(self.kind)
        let radius = blurRadius
        let scale = scaleOverride ?? Float(max(max(abs(pixelTransform.a), abs(pixelTransform.b)),
                                              max(abs(pixelTransform.c), abs(pixelTransform.d))))
        let aligned = (pixelTransform.b == 0 && pixelTransform.c == 0) ||
                      (pixelTransform.a == 0 && pixelTransform.d == 0)
        let pixelRect = self.rect.applying(pixelTransform).cgRect
        let extendsOutside = inverted || requiresClipCoverage
        let plane = !extendsOutside && strokeWidth == 0 && kind == 2 &&
            (!isAntialiased || aligned && Self.hasIntegralBounds(pixelRect))
        var outset: Float = plane ? 0 : radius > 0 ? Float(1).addingProduct(2.8, radius) : Self.reciprocalHeight(scale)
        outset += strokeWidth * 0.5
        if extendsOutside, let clipBounds {
            let expanded = CGRect(x: CGFloat(Float(rect.minX) - outset),
                                  y: CGFloat(Float(rect.minY) - outset),
                                  width: CGFloat(Float(rect.width) + 2 * outset),
                                  height: CGFloat(Float(rect.height) + 2 * outset))
            if !mayDiscardAlpha || !expanded.applying(pixelTransform).integral.contains(clipBounds) {
                // Clip and inverse coverage contribute beyond the shape. Keep a
                // centered quad that covers the clip in primitive coordinates.
                var inverse = RBAffineTransform(pixelTransform)
                _ = inverse.invert()
                var bounds = RBRect(clipBounds).applying(inverse.cgAffineTransform)
                bounds.formUnion(self.rect)
                outset = fmaxf(outset, fmaxf(bounds.size.x, bounds.size.y))
            }
        }
        guard outset.isFinite else { return nil }

        let width = Float(rect.size.width)
        let height = Float(rect.size.height)
        let expandedWidth = width + 2 * outset
        let expandedHeight = height + 2 * outset
        let reciprocalHeight = Self.reciprocalHeight(expandedHeight)
        let frame = CGRect(x: CGFloat(Float(rect.origin.x) - outset),
                           y: CGFloat(Float(rect.origin.y) - outset),
                           width: CGFloat(expandedWidth), height: CGFloat(expandedHeight))
        let corners = cornerRadii
        let equalCorners = corners.x == corners.y && corners.x == corners.z && corners.x == corners.w
        let hasCorner = corners.x >= 0.01 || corners.y >= 0.01 ||
            corners.z >= 0.01 || corners.w >= 0.01
        var loweredKind = plane ? UInt32(1) : !hasCorner && radius == 0 ? UInt32(2) : kind
        if !equalCorners {
            let limit = min(width, height) * 0.5
            let overlaps = corners.x > limit || corners.y > limit ||
                corners.z > limit || corners.w > limit
            if loweredKind == 3 { loweredKind = overlaps ? 8 : 6 }
            if loweredKind == 4 { loweredKind = overlaps ? 9 : 7 }
        }
        var secondRadius: Float = 0
        var weights = SIMD2<Float>(repeating: 0)

        if loweredKind == 4 {
            let corner = corners.x
            secondRadius = corner * 0.7843137383460999
            let denominator = corner * 0.4146391749382019
            let ratios = SIMD2((width * 0.5 - aspect * secondRadius) / denominator,
                               (height * 0.5 - secondRadius) / denominator)
            if (ratios.x > -0.0001 && ratios.x < 1) ||
               (ratios.y > -0.0001 && ratios.y < 1) {
                loweredKind = 10
                weights = SIMD2(1 - min(max(ratios.y, 0), 1),
                                1 - min(max(ratios.x, 0), 1))
            }
        }

        // Small smooth shapes integrate the pixel footprint directly. The
        // short-axis test precedes corner-distance lowering, including caps.
        let axisX = SIMD2(CGFloat(width) * pixelTransform.a, CGFloat(width) * pixelTransform.b)
        let axisY = SIMD2(CGFloat(height) * pixelTransform.c, CGFloat(height) * pixelTransform.d)
        let xLength = axisX.x * axisX.x + axisX.y * axisX.y
        let yLength = axisY.x * axisY.x + axisY.y * axisY.y
        if !plane, !extendsOutside, radius == 0, strokeWidth == 0, isAntialiased,
           (2...4).contains(kind), min(xLength, yLength) < 6.25 {
            loweredKind = 11
        }
        let edgeInset: Float = (3...5).contains(loweredKind) ? corners.x : 0
        let edges = SIMD2((width * 0.5 - edgeInset) * reciprocalHeight,
                          (height * 0.5 - edgeInset) * reciprocalHeight)
        let normalizedCornerRadii: SIMD4<Float>
        if loweredKind == 10 {
            normalizedCornerRadii = SIMD4(
                corners.x * reciprocalHeight,
                secondRadius * reciprocalHeight,
                weights.x, weights.y)
        } else if (6...9).contains(loweredKind) {
            normalizedCornerRadii = corners * SIMD4(repeating: reciprocalHeight)
        } else if loweredKind == 11 {
            normalizedCornerRadii = .zero
        } else {
            normalizedCornerRadii = SIMD4(corners.x * reciprocalHeight, 0, 0, 0)
        }
        let distanceScale = radius > 0
            ? Float(Float16(Float(Float16(0.1695573329925537 / radius)) * expandedHeight)) : 0

        let cornerInsets = SIMD4(
            max(corners.x * 0.2928932309150696, 0),
            max(corners.y * 0.2928932309150696, 0),
            max(corners.z * 0.2928932309150696, 0),
            max(corners.w * 0.2928932309150696, 0))
        let cornerLimit = min(width, height) * 0.5
        let supportsInnerMesh = (6...10).contains(loweredKind)
        let usesInnerMesh = supportsInnerMesh && scale * width * height > 4096 &&
            cornerLimit > cornerInsets.x + outset &&
            cornerLimit > cornerInsets.y + outset &&
            cornerLimit > cornerInsets.z + outset &&
            cornerLimit > cornerInsets.w + outset
        // Inner vertices use a separately divided reciprocal and two rounded
        // outset additions; the normalized corner fields use reciprocalHeight.
        let innerReciprocal = 1 / expandedHeight
        let innerInsets = usesInnerMesh
            ? SIMD4(
                ((cornerInsets.x + outset) + outset) * innerReciprocal,
                ((cornerInsets.y + outset) + outset) * innerReciprocal,
                ((cornerInsets.z + outset) + outset) * innerReciprocal,
                ((cornerInsets.w + outset) + outset) * innerReciprocal)
            : .zero
        let mainIndices: [UInt16] = usesInnerMesh
            ? [4, 0, 5, 1, 6, 2, 7, 3, 4, 0] : [1, 0, 2, 3]
        let extraIndices: [UInt16] = usesInnerMesh ? [5, 4, 6, 7] : []
        var strokeRadius = strokeWidth * 0.5
        var alpha: Float = 1
        if strokeWidth > 0, mode != 1 {
            // Keep the nominal width in the enclosing mesh. Only distance
            // coverage widens to a pixel, with a separate Half alpha factor.
            let minimum = 0.5 * Self.reciprocalHeight(scale)
            if strokeRadius < minimum {
                strokeRadius = minimum
                alpha = Float(Float16(strokeWidth * scale))
            }
        }
        return Lowering(frame: frame, drawBounds: RBBounds(RBRect(frame).applying(pixelTransform)),
            expandedWidth: expandedWidth, expandedHeight: expandedHeight,
            reciprocalHeight: reciprocalHeight, edges: edges, cornerRadii: normalizedCornerRadii,
            distanceScale: distanceScale, strokeRadius: strokeRadius * reciprocalHeight,
            kind: loweredKind, mode: radius > 0 ? 2 : isAntialiased ? 0 : 1,
            innerInsets: innerInsets, mainIndices: mainIndices, extraIndices: extraIndices, alpha: alpha)
    }

    private func lowerLine(pixelTransform: CGAffineTransform, clipBounds: CGRect?,
                           mayDiscardAlpha: Bool, requiresClipCoverage: Bool) -> Lowering? {
        let direction = rect.size
        let length = (direction.x * direction.x + direction.y * direction.y).squareRoot()
        // Radius and fringe use the receiving scale before the line basis is
        // rotated. The stored rectangle carries a start and direction here.
        let scale = Float(max(max(abs(pixelTransform.a), abs(pixelTransform.b)),
                              max(abs(pixelTransform.c), abs(pixelTransform.d))))
        guard scale.isFinite, scale > 0, length.isFinite,
              length > 0.00001 || kind == 7 else { return nil }
        let minimum = 0.5 * Self.reciprocalHeight(scale)
        let nominal = strokeWidth * 0.5
        let radius = max(nominal, minimum)
        let extensionX: Float = kind == 6 ? 0 : radius
        var shape = self
        shape.rect = RBRect(origin: SIMD2(-extensionX, -radius),
                            size: SIMD2(length + 2 * extensionX, 2 * radius))
        shape.kind = kind == 7 ? 3 : 2
        shape.cornerRadii = SIMD4(repeating: kind == 7 ? radius : 0)
        shape.strokeWidth = 0
        var matrix = pixelTransform
        matrix.tx = pixelTransform.tx.addingProduct(pixelTransform.a, CGFloat(rect.origin.x))
            .addingProduct(pixelTransform.c, CGFloat(rect.origin.y))
        matrix.ty = pixelTransform.ty.addingProduct(pixelTransform.b, CGFloat(rect.origin.x))
            .addingProduct(pixelTransform.d, CGFloat(rect.origin.y))
        if length > 0.00001 {
            let inverse = Self.reciprocalHeight(length)
            let x = CGFloat(direction.x * inverse)
            let y = CGFloat(direction.y * inverse)
            matrix.a = (x * pixelTransform.a).addingProduct(y, pixelTransform.c)
            matrix.b = (x * pixelTransform.b).addingProduct(y, pixelTransform.d)
            matrix.c = (-y * pixelTransform.a).addingProduct(x, pixelTransform.c)
            matrix.d = (-y * pixelTransform.b).addingProduct(x, pixelTransform.d)
        }
        guard var result = shape.lowering(pixelTransform: matrix, clipBounds: clipBounds,
            mayDiscardAlpha: mayDiscardAlpha, requiresClipCoverage: requiresClipCoverage,
            scaleOverride: scale) else { return nil }
        result.pixelTransform = matrix
        result.alpha = Float(Float16(nominal < minimum ? strokeWidth * scale : 1))
        return result
    }
}
