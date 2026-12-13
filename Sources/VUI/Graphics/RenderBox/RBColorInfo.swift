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
        includeColor(input, colorSpace: color.colorSpace)
        includeHeadroom(color.headroom)
    }

    mutating func image(component: UInt8, headroom: SIMD2<Float16>) {
        switch component {
        case 2, 4: flags |= 1
        case 3: flags |= 3
        case 5:
            if headroom.x == 0 { flags |= 4 }
        default: break
        }
        includeHeadroom(headroom)
    }

    mutating func colors(_ colors: UnsafeRawPointer?, count: Int, stride: Int,
                         colorSpace: RBColorSpace?, headroom: SIMD2<Float16>) {
        if flags & 2 == 0, let colorSpace, count > 0 {
            precondition(colors != nil)
            for index in 0..<count {
                let color = colors!.advanced(by: index * stride)
                    .loadUnaligned(as: SIMD4<Float16>.self)
                includeColor(color, colorSpace: colorSpace)
                if flags & 2 != 0 { break }
            }
        }
        includeHeadroom(headroom)
    }

    private mutating func includeColor(_ input: SIMD4<Float16>, colorSpace: RBColorSpace) {
        guard flags & 2 == 0 else { return }
        let linear = colorSpace == .linearSRGB
        if Self.exceedsStandardRange(SIMD3(input.x, input.y, input.z), linear: linear) {
            flags |= 2
        }
    }

    // Each producer converts to its working space before classifying the
    // rounded RGB components. Headroom and GPU publication stay independent.
    static func exceedsStandardRange(_ rgb: SIMD3<Float16>, linear: Bool) -> Bool {
        let lower: SIMD3<Float16> = linear
            ? SIMD3(-0.050872802734375, -0.033111572265625, -0.0100250244140625)
            : SIMD3(-0.25, -0.199951171875, -0.0999755859375)
        let upper: SIMD3<Float16> = linear
            ? SIMD3(1.0693359375, 1.1171875, 1.0458984375)
            : SIMD3(1.0302734375, 1.0498046875, 1.01953125)
        return (0..<3).contains { rgb[$0] < lower[$0] || rgb[$0] > upper[$0] }
    }
}
