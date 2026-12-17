//
//  File: RecordedColor.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

// Half-precision color operands used by recorded command operations.
struct RecordedColor {
    var components: SIMD4<Float>
    let colorSpace: RBColorSpace
    let headroom: SIMD2<Float16>

    init(_ components: SIMD4<Float>, colorSpace: RBColorSpace,
         headroom: SIMD2<Float16> = .zero) {
        precondition(colorSpace == .sRGB || colorSpace == .linearSRGB)
        self.components = SIMD4(components.x, components.y, components.z, components.w)
        for i in 0..<4 { self.components[i] = Float(Float16(components[i])) }
        self.colorSpace = colorSpace
        self.headroom = headroom
    }

    init(_ color: Color.Resolved) {
        self.init(SIMD4(color.red, color.green, color.blue, color.opacity), colorSpace: .sRGB)
    }

    init(_ color: Color.ResolvedHDR, colorSpace: RBColorSpace = .sRGB) {
        let base = color.base
        let rgb = colorSpace == .linearSRGB
            ? SIMD3(base.linearRed, base.linearGreen, base.linearBlue)
            : SIMD3(base.red, base.green, base.blue)
        self.init(SIMD4(rgb, base.opacity),
                  colorSpace: colorSpace, headroom: SIMD2(Float16(color.headroom ?? 0), 0))
    }

    var resolved: Color.Resolved {
        Color.Resolved(colorSpace: colorSpace == .sRGB ? .sRGB : .sRGBLinear,
            red: components.x, green: components.y, blue: components.z, opacity: components.w)
    }

    func matches(_ source: RecordedColor) -> Bool {
        var pattern = components
        if colorSpace != source.colorSpace {
            let color = resolved
            pattern = source.colorSpace == .sRGB
                ? SIMD4(color.red, color.green, color.blue, color.opacity)
                : SIMD4(color.linearRed, color.linearGreen, color.linearBlue, color.opacity)
            for i in 0..<4 { pattern[i] = Float(Float16(pattern[i])) }
        }
        for i in 0..<4 where components[i] != -32768 {
            if !(abs(pattern[i] - source.components[i]) < Float(bitPattern: 0x3b008081)) {
                return false
            }
        }
        return true
    }
}
