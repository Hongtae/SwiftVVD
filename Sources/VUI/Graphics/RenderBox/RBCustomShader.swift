//
//  File: RBCustomShader.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation

enum RBCustomShader {
    enum ValueType: UInt8 {
        case data, float, float2, float3, float4, color, boundsRect, image
    }

    struct Value: Equatable {
        var type: ValueType = .data
        var count: Int = 0
        var flags: UInt16 = 0
        var colorSpace: RBColorSpace?
        var headroom: Float16 = 0
        var data = Data()
        var image: ImageTexture?

        var floats: [Float] {
            data.withUnsafeBytes { bytes in
                stride(from: 0, to: bytes.count, by: MemoryLayout<Float>.size).map {
                    bytes.loadUnaligned(fromByteOffset: $0, as: Float.self)
                }
            }
        }

        init() {}

        init(type: ValueType, floats: [Float], count: Int = 1, flags: UInt16 = 0) {
            self.type = type
            self.count = count
            self.flags = flags
            self.data = floats.withUnsafeBytes { Data($0) }
        }

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.type == rhs.type && lhs.count == rhs.count && lhs.flags == rhs.flags &&
                lhs.colorSpace == rhs.colorSpace && lhs.headroom == rhs.headroom &&
                lhs.data == rhs.data && lhs.image == rhs.image
        }
    }

    // Published closures are immutable. RBShader detaches shared storage before
    // changing arguments, including when a recording or filter retains it.
    final class Closure: @unchecked Sendable {
        let function: Function
        var arguments: [Value]

        init(function: Function, arguments: [Value] = []) {
            function.retain()
            self.function = function
            self.arguments = arguments
        }

        init(library: Library, name: String, arguments: [Value] = []) {
            function = library.internFunction(name)
            self.arguments = arguments
        }

        deinit { function.release() }

        func colorInfo(_ info: inout RBColorInfo) {
            // Arguments carry headroom independently of shader output values.
            // Ordered comparisons preserve the retained Half metadata contract.
            var maximum: Float = 0
            for argument in arguments {
                let headroom = Float(argument.headroom)
                if headroom > maximum { maximum = headroom }
            }
            if maximum > Float(info.headroom) { info.headroom = Float16(maximum) }
        }

        func copy() -> Closure {
            Closure(function: function, arguments: arguments)
        }
    }
}
