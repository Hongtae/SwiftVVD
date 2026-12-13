//
//  File: RBAffineTransform.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation

struct RBAffineTransform: Equatable {
    // Compose this last at each consumer. Precomposing the view and pixel
    // transforms can change the rounded coordinate of a boundary.
    static func clipToPixels(in viewport: CGRect) -> CGAffineTransform {
        CGAffineTransform(a: viewport.width * 0.5, b: 0,
                          c: 0, d: -viewport.height * 0.5,
                          tx: viewport.midX, ty: viewport.midY)
    }

    var x: SIMD2<Double>
    var y: SIMD2<Double>
    var origin: SIMD2<Double>

    init(x: SIMD2<Double>, y: SIMD2<Double>, origin: SIMD2<Double>) {
        self.x = x
        self.y = y
        self.origin = origin
    }

    init(_ transform: CGAffineTransform) {
        x = SIMD2(Double(transform.a), Double(transform.b))
        y = SIMD2(Double(transform.c), Double(transform.d))
        origin = SIMD2(Double(transform.tx), Double(transform.ty))
    }

    static let identity = Self(x: SIMD2(1, 0), y: SIMD2(0, 1), origin: .zero)

    var cgAffineTransform: CGAffineTransform {
        CGAffineTransform(a: CGFloat(x.x), b: CGFloat(x.y),
                          c: CGFloat(y.x), d: CGFloat(y.y),
                          tx: CGFloat(origin.x), ty: CGFloat(origin.y))
    }

    func scale2() -> SIMD2<Float> {
        if (x.x == y.y && x.y == 0 && y.x == 0) ||
           (x.x == 0 && y.y == 0 && x.y == y.x) {
            return SIMD2(repeating: Float(abs(x.y == 0 ? x.x : x.y)))
        }
        // The squared norms narrow before the square roots. Computing a
        // Double length and then narrowing changes prepared filter radii.
        let squared = SIMD2(Float(x.x * x.x + x.y * x.y),
                            Float(y.x * y.x + y.y * y.y))
        return SIMD2(squared.x.squareRoot(), squared.y.squareRoot())
    }

    func scale() -> Float {
        if (x.x == y.y && x.y == 0 && y.x == 0) ||
           (x.x == 0 && y.y == 0 && x.y == y.x) {
            return Float(abs(x.y == 0 ? x.x : x.y))
        }
        let scales = scale2()
        return (scales.x + scales.y) * 0.5
    }

    static func * (lhs: Self, rhs: Self) -> Self {
        Self(x: SIMD2((rhs.x.x * lhs.x.x).addingProduct(rhs.y.x, lhs.x.y),
                      (rhs.x.y * lhs.x.x).addingProduct(rhs.y.y, lhs.x.y)),
             y: SIMD2((rhs.x.x * lhs.y.x).addingProduct(rhs.y.x, lhs.y.y),
                      (rhs.x.y * lhs.y.x).addingProduct(rhs.y.y, lhs.y.y)),
             origin: SIMD2(rhs.origin.x.addingProduct(rhs.y.x, lhs.origin.y)
                               .addingProduct(rhs.x.x, lhs.origin.x),
                           rhs.origin.y.addingProduct(rhs.y.y, lhs.origin.y)
                               .addingProduct(rhs.x.y, lhs.origin.x)))
    }

    @discardableResult
    mutating func invert() -> Bool {
        // Keep the determinant products separate. An epsilon or a fused
        // determinant changes which transforms preserve their forward basis.
        let determinant = x.x * y.y - x.y * y.x
        guard determinant != 0 else { return false }
        let reciprocal = 1 / determinant
        let c = y.x * reciprocal, b = x.y * reciprocal
        let d = y.y * reciprocal, a = x.x * reciprocal
        let translation = SIMD2((-(origin.x * d)).addingProduct(c, origin.y),
                                (-(origin.y * a)).addingProduct(b, origin.x))
        x = SIMD2(d, -b)
        y = SIMD2(-c, a)
        origin = translation
        return true
    }
}
