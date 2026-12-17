//
//  File: AffineTransform.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

/*-------
  a  b  0
  c  d  0
  tx ty 1
  -------*/

public struct AffineTransform: Equatable, Sendable {
    public var a: CGFloat
    public var b: CGFloat
    public var c: CGFloat
    public var d: CGFloat
    public var tx: CGFloat
    public var ty: CGFloat

    public init() {
        self.a = 1.0
        self.b = 0.0
        self.c = 0.0
        self.d = 1.0
        self.tx = 0.0
        self.ty = 0.0
    }

    public init(a: CGFloat, b: CGFloat, c: CGFloat, d: CGFloat, tx: CGFloat, ty: CGFloat) {
        self.a = a
        self.b = b
        self.c = c
        self.d = d
        self.tx = tx
        self.ty = ty
    }

    public init(_ a: CGFloat, _ b: CGFloat, _ c: CGFloat, _ d: CGFloat, _ tx: CGFloat, _ ty: CGFloat) {
        self.a = a
        self.b = b
        self.c = c
        self.d = d
        self.tx = tx
        self.ty = ty
    }

    public init(rotationAngle r: CGFloat) {
        let cosR = cos(r)
        let sinR = sin(r)
        self.a = cosR
        self.b = sinR
        self.c = -sinR
        self.d = cosR
        self.tx = 0.0
        self.ty = 0.0
    }

    public init(scaleX x: CGFloat, y: CGFloat) {
        self.a = x
        self.b = 0.0
        self.c = 0.0
        self.d = y
        self.tx = 0.0
        self.ty = 0.0
    }

    public init(translationX x: CGFloat, y: CGFloat) {
        self.a = 1.0
        self.b = 0.0
        self.c = 0.0
        self.d = 1.0
        self.tx = x
        self.ty = y
    }

    public var isIdentity: Bool { self == Self.identity }
    
    public static var identity: Self { .init(a: 1.0, b: 0.0, c: 0.0, d: 1.0, tx: 0.0, ty: 0.0) }

    public func concatenating(_ t2: Self) -> Self {
        let a = (self.b * t2.c).addingProduct(self.a, t2.a)
        let b = (self.b * t2.d).addingProduct(self.a, t2.b)
        let c = (self.d * t2.c).addingProduct(self.c, t2.a)
        let d = (self.d * t2.d).addingProduct(self.c, t2.b)
        let tx = t2.tx + (self.ty * t2.c).addingProduct(self.tx, t2.a)
        let ty = t2.ty + (self.ty * t2.d).addingProduct(self.tx, t2.b)
        return .init(a: a, b: b, c: c, d: d, tx: tx, ty: ty)
    }

    public func inverted() -> Self {
        let determinant = (-(b * c)).addingProduct(a, d)
        guard determinant != 0 else { return self }

        let reciprocal = 1.0 / determinant
        let inverseA = d * reciprocal
        let scaledB = b * reciprocal
        let scaledC = c * reciprocal
        let inverseD = a * reciprocal
        let inverseX = (-(tx * inverseA)).addingProduct(scaledC, ty)
        let inverseY = (-(ty * inverseD)).addingProduct(scaledB, tx)
        return .init(a: inverseA, b: -scaledB, c: -scaledC, d: inverseD,
                     tx: inverseX, ty: inverseY)
    }

    public func rotated(by angle: CGFloat) -> Self {
        Self(rotationAngle: angle).concatenating(self)
    }

    public func scaledBy(x sx: CGFloat, y sy: CGFloat) -> Self {
        // Each basis vector has its own factor. Adding a zero product
        // would lose signed zeros and could mix in a nonfinite component.
        Self(a: a * sx, b: b * sx, c: c * sy, d: d * sy, tx: tx, ty: ty)
    }

    public func translatedBy(x tx: CGFloat, y ty: CGFloat) -> Self {
        Self(translationX: tx, y: ty).concatenating(self)
    }
}

extension AffineTransform {
    public var matrix3: Matrix3 {
        Matrix3(a, b, 0.0, c, d, 0.0, tx, ty, 1.0)
    }
}

extension CGPoint {
    public func applying(_ t: AffineTransform) -> CGPoint {
        let x = (t.c * self.y).addingProduct(t.a, self.x) + t.tx
        let y = (t.d * self.y).addingProduct(t.b, self.x) + t.ty
        return CGPoint(x: x, y: y)
    }
}

extension CGSize {
    public func applying(_ t: AffineTransform) -> CGSize {
        let w = (t.c * self.height).addingProduct(t.a, self.width)
        let h = (t.d * self.height).addingProduct(t.b, self.width)
        return CGSize(width: w, height: h)
    }
}

extension CGRect {
    public func applying(_ t: AffineTransform) -> CGRect {
        // These rectangles carry sentinel semantics, not transformable points.
        // Compare stored components; standardized equality also accepts
        // reversed extents that still need transformation.
        let infinite = CGRect.infinite
        if isNull || (origin == infinite.origin && size == infinite.size) {
            return self
        }

        var origin = self.origin
        var size = self.size
        if size.width < 0 || size.height < 0 {
            origin.x += CGFloat.minimum(size.width, 0)
            origin.y += CGFloat.minimum(size.height, 0)
            size.width = abs(size.width)
            size.height = abs(size.height)
        }
        let opposite = CGPoint(
            x: origin.x + size.width, y: origin.y + size.height)
        let diagonal = t.b == 0 && t.c == 0
        var transform = t
        if diagonal {
            transform.b = 0
            transform.c = 0
        }

        let first = origin.applying(transform)
        var minX = first.x
        var maxX = first.x
        var minY = first.y
        var maxY = first.y

        // Ordered comparisons leave existing bounds intact for NaN candidates.
        func include(_ point: CGPoint) {
            if point.x < minX {
                minX = point.x
            } else if point.x > maxX {
                maxX = point.x
            }
            if point.y < minY {
                minY = point.y
            } else if point.y > maxY {
                maxY = point.y
            }
        }

        if diagonal {
            include(opposite.applying(transform))
        } else {
            include(CGPoint(x: opposite.x, y: origin.y).applying(transform))
            include(opposite.applying(transform))
            include(CGPoint(x: origin.x, y: opposite.y).applying(transform))
        }
        return CGRect(
            x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }
}
