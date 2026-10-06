//
//  File: RBProjectionMatrix.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation

struct RBProjectionMatrix: Equatable {
    var m11: Float
    var m12: Float
    var m13: Float
    var m21: Float
    var m22: Float
    var m23: Float
    var m31: Float
    var m32: Float
    var m33: Float

    init(_ values: [Float]) {
        precondition(values.count == 9)
        (m11, m12, m13) = (values[0], values[1], values[2])
        (m21, m22, m23) = (values[3], values[4], values[5])
        (m31, m32, m33) = (values[6], values[7], values[8])
    }

    var values: [Float] { [m11, m12, m13, m21, m22, m23, m31, m32, m33] }

    @discardableResult
    func unapply(to point: inout SIMD2<Float>) -> Bool {
        let x = point.x, y = point.y
        let left = (-m12).addingProduct(m13, y)
        let cross = (-(m22 * m13)).addingProduct(m23, m12)
        let determinant = (left * m21).addingProduct(cross, x)
            .addingProduct(m22 - m23 * y, m11)
        guard determinant != 0 else { return false }

        let first = (-(m32 * m23)).addingProduct(m33, m22)
        let second = m32.addingProduct(-m33, y)
        let sourceX = (m31 * (m23 * y - m22)).addingProduct(first, x)
            .addingProduct(second, m21) / determinant
        let third = (-(m33 * m12)).addingProduct(m32, m13)
        let intermediate = (-(third * x)).addingProduct(m31, left)
        let sourceY = (-intermediate).addingProduct(-second, m11) / determinant
        let depth = m33.addingProduct(sourceY, m23).addingProduct(sourceX, m13)
        guard depth > 0 else { return false }
        point = SIMD2(sourceX, sourceY)
        return true
    }

    static func * (lhs: RBAffineTransform, rhs: Self) -> Self {
        let p = rhs.values.map(Double.init)
        let (a, b, c, d, x, y) = (lhs.x.x, lhs.x.y, lhs.y.x, lhs.y.y,
                                 lhs.origin.x, lhs.origin.y)
        return Self([
            (b * p[3]).addingProduct(a, p[0]), (a * p[1]).addingProduct(b, p[4]),
            (b * p[5]).addingProduct(a, p[2]), (c * p[0]).addingProduct(d, p[3]),
            (c * p[1]).addingProduct(d, p[4]), (d * p[5]).addingProduct(c, p[2]),
            p[6].addingProduct(y, p[3]) + x * p[0],
            (x * p[1]).addingProduct(y, p[4]) + p[7],
            p[8].addingProduct(y, p[5]).addingProduct(x, p[2])
        ].map(Float.init))
    }

    static func * (lhs: Self, rhs: RBAffineTransform) -> Self {
        let values = lhs.values
        let p = values.map(Double.init)
        var result: [Float] = []
        result.reserveCapacity(9)
        for i in stride(from: 0, to: 9, by: 3) {
            result.append(Float((p[i+2] * rhs.origin.x)
                .addingProduct(p[i+1], rhs.y.x).addingProduct(p[i], rhs.x.x)))
            result.append(Float((p[i+2] * rhs.origin.y)
                .addingProduct(p[i+1], rhs.y.y).addingProduct(p[i], rhs.x.y)))
            result.append(values[i+2])
        }
        return Self(result)
    }

    static func * (lhs: Self, rhs: Self) -> Self {
        let a = lhs.values, b = rhs.values
        let order = [(0, 2, 1), (2, 1, 0), (1, 2, 0),
                     (2, 1, 0), (1, 2, 0), (1, 2, 0),
                     (2, 1, 0), (1, 2, 0), (2, 1, 0)]
        return Self(order.enumerated().map { i, terms in
            let row = i / 3, column = i % 3
            return (a[row*3+terms.0] * b[terms.0*3+column])
                .addingProduct(a[row*3+terms.1], b[terms.1*3+column])
                .addingProduct(a[row*3+terms.2], b[terms.2*3+column])
        })
    }

    init(_ projection: ProjectionTransform) {
        m11 = Float(projection.m11)
        m12 = Float(projection.m12)
        m13 = Float(projection.m13)
        m21 = Float(projection.m21)
        m22 = Float(projection.m22)
        m23 = Float(projection.m23)
        m31 = Float(projection.m31)
        m32 = Float(projection.m32)
        m33 = Float(projection.m33)
    }

    var affineTransform: RBAffineTransform? {
        guard m13 == 0, m23 == 0, m33 == 1 else { return nil }
        return RBAffineTransform(x: SIMD2(Double(m11), Double(m12)),
                                 y: SIMD2(Double(m21), Double(m22)),
                                 origin: SIMD2(Double(m31), Double(m32)))
    }

    var projectionTransform: ProjectionTransform {
        var value = ProjectionTransform()
        value.m11 = CGFloat(m11)
        value.m12 = CGFloat(m12)
        value.m13 = CGFloat(m13)
        value.m21 = CGFloat(m21)
        value.m22 = CGFloat(m22)
        value.m23 = CGFloat(m23)
        value.m31 = CGFloat(m31)
        value.m32 = CGFloat(m32)
        value.m33 = CGFloat(m33)
        return value
    }
}
