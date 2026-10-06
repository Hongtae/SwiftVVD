//
//  File: RBColorMatrix.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

struct RBColorMatrix {
    var c0: SIMD4<Float16>
    var c1: SIMD4<Float16>
    var c2: SIMD4<Float16>
    var c3: SIMD4<Float16>
    var bias: SIMD4<Float16>

    init(_ matrix: ColorMatrix) {
        c0 = SIMD4(matrix.r1, matrix.g1, matrix.b1, matrix.a1).narrowed
        c1 = SIMD4(matrix.r2, matrix.g2, matrix.b2, matrix.a2).narrowed
        c2 = SIMD4(matrix.r3, matrix.g3, matrix.b3, matrix.a3).narrowed
        c3 = SIMD4(matrix.r4, matrix.g4, matrix.b4, matrix.a4).narrowed
        bias = SIMD4(matrix.r5, matrix.g5, matrix.b5, matrix.a5).narrowed
    }

    var columns: [SIMD4<Float16>] { [c0, c1, c2, c3, bias] }
    var isFinite: Bool { columns.allSatisfy { column in (0..<4).allSatisfy { column[$0].isFinite } } }
    var isDiagonal: Bool {
        c0.y == 0 && c0.z == 0 && c0.w == 0 &&
        c1.x == 0 && c1.z == 0 && c1.w == 0 &&
        c2.x == 0 && c2.y == 0 && c2.w == 0 &&
        c3.x == 0 && c3.y == 0 && c3.z == 0 && bias == .zero
    }
    var hasAlpha: Bool {
        c0.w != 0 || c1.w != 0 || c2.w != 0 ||
        c3.x != 0 || c3.y != 0 || c3.z != 0 || c3.w != 1 || bias.w != 0
    }
    func isAlphaMultiply(premultiplied: Bool) -> Bool {
        c0 == .zero && c1 == .zero && c2 == .zero &&
        (premultiplied ? bias == .zero :
            c3.x == 0 && c3.y == 0 && c3.z == 0 && bias.w == 0)
    }

    static func * (left: Self, right: Self) -> Self {
        func column(_ value: SIMD4<Float16>, offset: Bool = false) -> SIMD4<Float16> {
            var result = SIMD4<Float16>.zero
            for i in 0..<4 {
                // The offset column includes the left bias in its first FMA.
                // Other columns start with a separately rounded product.
                var v = offset ? left.bias[i].addingProduct(left.c1[i], value.y) : left.c1[i] * value.y
                v = v.addingProduct(left.c0[i], value.x)
                v = v.addingProduct(left.c2[i], value.z)
                result[i] = v.addingProduct(left.c3[i], value.w)
            }
            return result
        }
        var result = right
        result.c0 = column(right.c0)
        result.c1 = column(right.c1)
        result.c2 = column(right.c2)
        result.c3 = column(right.c3)
        result.bias = column(right.bias, offset: true)
        return result
    }
}

private extension SIMD4<Float> {
    var narrowed: SIMD4<Float16> { SIMD4<Float16>(Float16(x), Float16(y), Float16(z), Float16(w)) }
}
