//
//  File: RBColorMode.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation

struct RBColorSpace: RawRepresentable, Equatable {
    var rawValue: UInt32
    static let sRGB = Self(rawValue: 1)
    static let linearSRGB = Self(rawValue: 2)
}

struct RBColorComponent: RawRepresentable, Comparable {
    var rawValue: UInt8

    static let normalized8 = Self(rawValue: 1)
    static let normalized16 = Self(rawValue: 2)
    static let extended = Self(rawValue: 3)
    static let floating = Self(rawValue: 5)

    static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

struct RBColorMode: Equatable {
    var component: RBColorComponent = .normalized8
    var workingColorSpace: RBColorSpace = .sRGB
    var colorSpace: RBColorSpace = .sRGB
    var flags: UInt8 = 0

    mutating func include(_ info: RBColorInfo, headroomLimit: Float) {
        var headroom = Float(info.headroom)
        if headroomLimit != 0 && (headroom == 0 || headroomLimit < headroom) {
            headroom = headroomLimit
        }
        let required: RBColorComponent
        if info.flags & 4 != 0 || headroom > Float(bitPattern: 1_070_964_728) {
            required = .floating
        } else if headroom > 1 || info.flags & 2 != 0 {
            // The supported working spaces retain the extended RGB range in
            // a distinct component class. Storage and transfer are selected later.
            precondition(workingColorSpace == .sRGB || workingColorSpace == .linearSRGB)
            required = .extended
        } else if info.flags & 1 != 0 {
            required = .normalized16
        } else {
            return
        }
        component = max(component, required)
    }
}
