//
//  File: BitmapComponentTransfer.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation

struct BitmapComponentTransfer {
    let exponential: SIMD3<Float>
    let gamma: Float
    let linear: SIMD2<Float>
    let boundary: Float

    static let decode = Self(exponential: SIMD3(Float(1.0/1.055),Float(0.055/1.055),0),
                             gamma: 2.4, linear: SIMD2(Float(1.0/12.92),0), boundary: 0.04045)
    static let encode = Self(exponential: SIMD3(pow(decode.exponential.x,-decode.gamma),0,
                                                -decode.exponential.y/decode.exponential.x),
                             gamma: 1/decode.gamma, linear: SIMD2(1/decode.linear.x,0),
                             boundary: decode.boundary*decode.linear.x)

    func apply(_ component: Float) -> Float {
        let sign = component.bitPattern & 0x80000000
        let magnitude = Float(bitPattern: component.bitPattern & 0x7fffffff)
        let result: Float
        if magnitude < boundary {
            result = linear.y.addingProduct(magnitude,linear.x)
        } else {
            // Reduce log2 around one, keeping each fused polynomial operation
            // separate from the following multiplication or addition.
            let base = exponential.y.addingProduct(magnitude,exponential.x)
            let mantissa = Float(bitPattern: (base.bitPattern & 0x7fffff) | 0x3f800000)
            let upper = mantissa >= Float(bitPattern: 0x3fb504f3)
            let integer = Int(base.bitPattern >> 23)-127+(upper ? 1 : 0)
            let x = Float(-1).addingProduct(mantissa,upper ? 0.5 : 1)
            let square = x*x
            let c0 = Float(bitPattern: upper ? 0x3f126e04 : 0x3d8c36cf)
            let c1 = Float(bitPattern: upper ? 0x3d7a7ec7 : 0x3e383a67)
            let c2 = Float(bitPattern: upper ? 0x3ea80bd4 : 0x3e8c16d1)
            let c3 = Float(bitPattern: upper ? 0x3eb66ff3 : 0x3eb7a5bf)
            let c4 = Float(bitPattern: upper ? 0x3ef6559b : 0x3ef62766)
            let c5 = Float(bitPattern: upper ? 0x3f38a9f3 : 0x3f38aa06)
            var even = c2.addingProduct(c0,square)
            var odd = c3.addingProduct(c1,square)
            even = c4.addingProduct(even,square)
            odd = c5.addingProduct(odd,square)
            even = Float(bitPattern: 0x3fb8aa3b).addingProduct(even,square)
            let logarithm = x*even.addingProduct(-odd,x)+Float(integer)
            let power = logarithm*gamma
            let integral = power.rounded(.down)
            let fraction = power-integral
            var scale = Float(bitPattern: UInt32(truncatingIfNeeded: (Int(integral) << 23)+0x3f800000))
            if power < -126 { scale = 0 }
            if power >= 128 { scale = .infinity }
            var polynomial = Float(bitPattern: 0x3aa648ee)
                .addingProduct(Float(bitPattern: 0x395a873d),fraction)
            polynomial = Float(bitPattern: 0x3c1e264e).addingProduct(polynomial,fraction)
            polynomial = Float(bitPattern: 0x3d634f9d).addingProduct(polynomial,fraction)
            polynomial = Float(bitPattern: 0x3e75fe20).addingProduct(polynomial,fraction)
            polynomial = Float(bitPattern: 0x3f317218).addingProduct(polynomial,fraction)
            result = scale.addingProduct(fraction*polynomial,scale)+exponential.z
        }
        return Float(bitPattern: max(result,0).bitPattern ^ sign)
    }

    static let decodedBytes: [Int] = (0..<256).map { index in
        let value = index < Int((decode.boundary*255).rounded(.up))
            ? Float(index)*decode.linear.x/255+decode.linear.y
            : pow(Float(index)*decode.exponential.x/255+decode.exponential.y,decode.gamma)+decode.exponential.z
        // Byte decode-table construction uses signed bias before truncation.
        return Int(Float(0.5).addingProduct(value,4096))
    }

    static let encodedBytes: [UInt8] = (0..<256).map { index in
        let fixed = ((index << 12)+127)/255
        return encode.fixedByte(fixed)
    }

    static let decodedEncodedBytes: [UInt8] = decodedBytes.map { encode.fixedByte($0) }

    private func fixedByte(_ fixed: Int) -> UInt8 {
        // Lookup construction narrows Float with nearest-even rounding.
        let value = apply(Float(fixed)/4096)
        let quantized = Int((value*4096).rounded(.toNearestOrEven))
        return UInt8((min(max(quantized,0),4096)*255+2048) >> 12)
    }
}
