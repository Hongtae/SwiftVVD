//
//  File: RBColorInfo.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation

// Value metadata accumulated by a Layer, independent of frame GPU bindings.
struct RBColorInfo: Equatable {
    var headroom: Float16 = 0
    var flags: UInt8 = 0

    mutating func info(_ other: Self) {
        flags |= other.flags & 7
        if other.headroom > headroom { headroom = other.headroom }
    }

    mutating func includeHeadroom(_ limits: SIMD2<Float16>) {
        let selected: Float16
        if limits.x == 0 { selected = limits.y }
        else if limits.y == 0 { selected = limits.x }
        else { selected = limits.x < limits.y ? limits.x : limits.y }
        if selected > headroom { headroom = selected }
    }

    mutating func color(_ color: RecordedColor) {
        let input = SIMD4<Float16>(color.components)
        if input.x == -1 && input.y == -1 { return }
        guard flags & 2 == 0 else { return }
        let linear = color.colorSpace == .linearSRGB
        let lower: SIMD3<Float16> = linear
            ? SIMD3(-0.050872802734375, -0.033111572265625, -0.0100250244140625)
            : SIMD3(-0.25, -0.199951171875, -0.0999755859375)
        let upper: SIMD3<Float16> = linear
            ? SIMD3(1.0693359375, 1.1171875, 1.0458984375)
            : SIMD3(1.0302734375, 1.0498046875, 1.01953125)
        for index in 0..<3 where input[index] < lower[index] || input[index] > upper[index] {
            flags |= 2
            break
        }
    }
}
