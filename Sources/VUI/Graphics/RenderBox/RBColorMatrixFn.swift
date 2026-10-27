//
//  File: RBColorMatrixFn.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation

struct RBColorFilterFlags: OptionSet {
    let rawValue: UInt8
    static let linear = Self(rawValue: 1)
    static let nonlinear = Self(rawValue: 2)
    static let premultiplied = Self(rawValue: 4)
    static let extractAlpha = Self(rawValue: 16)

    init(rawValue: UInt8) { self.rawValue = rawValue }
    init(options: GraphicsContext.FilterOptions, isPremultiplied: Bool = false,
         usesDefaultColorSpace: Bool = false) {
        self = usesDefaultColorSpace ? [] : options.contains(.linearColor) ? .linear : .nonlinear
        if isPremultiplied { insert(.premultiplied) }
    }

    func colorSpace(_ source: RBColorSpace) -> RBColorSpace {
        if contains(.linear) { return .linearSRGB }
        if contains(.nonlinear) { return .sRGB }
        return source
    }
}

protocol RBColorStyleValue {
    var isIdentity: Bool { get }
    func colorMatrix(options: GraphicsContext.FilterOptions) -> ColorMatrix
    func test(_ property: RBColorMatrixFn.Property, flags: RBColorFilterFlags) -> Bool
}

extension RBColorStyleValue {
    // Scalar adjustments preserve alpha even when their generated RGB matrix
    // has an offset. Their properties belong to the typed operand.
    func test(_ property: RBColorMatrixFn.Property, flags: RBColorFilterFlags) -> Bool {
        switch property {
        case .identity: isIdentity
        case .alphaIdentity: true
        default: false
        }
    }
}

class RBColorMatrixFn {
    enum Property: CaseIterable {
        case identity, alphaIdentity, alphaZero, diagonal, alphaMultiply
        case alphaColorDependent, hasOffset, hasAlphaOffset
    }

    func test(_ property: Property, flags: RBColorFilterFlags) -> Bool {
        preconditionFailure("Abstract color matrix function")
    }
    var next: RBColorMatrixFn?
    var isBrightnessContrastPair: Bool {
        guard let next, next.next == nil else { return false }
        return self is RBColorStyle.MatrixFn<RBColorStyle.Brightness> &&
                next is RBColorStyle.MatrixFn<RBColorStyle.Contrast> ||
            self is RBColorStyle.MatrixFn<RBColorStyle.Contrast> &&
                next is RBColorStyle.MatrixFn<RBColorStyle.Brightness>
    }
    var hasKnownColorInfo: Bool { false }
    func colorInfo(_ info: inout RBColorInfo) {
        preconditionFailure("This color function has no metadata receiver.")
    }
    var hasAlphaOffset: Bool { preconditionFailure("Abstract color matrix function") }
    func copy() -> RBColorMatrixFn { preconditionFailure("Abstract color matrix function") }
    // Float command carriers remain separate from prepared Half execution.
    func colorMatrix(options: GraphicsContext.FilterOptions) -> ColorMatrix {
        preconditionFailure("Abstract color matrix function")
    }
    func materialize(options: GraphicsContext.FilterOptions) -> RBColorMatrix {
        preconditionFailure("Abstract color matrix function")
    }

    @discardableResult
    func append(_ function: RBColorMatrixFn?) -> RBColorMatrixFn {
        // Attach this chain after the existing functions and retain their head.
        guard let function else { return self }
        var tail = function
        while let next = tail.next { tail = next }
        tail.next = self
        return function
    }
}

enum RBColorStyle {
    struct Matrix: RBColorStyleValue {
        let matrix: ColorMatrix
        var isIdentity: Bool { matrix.isFilterIdentity }
        func colorMatrix(options: GraphicsContext.FilterOptions) -> ColorMatrix { matrix }
        func test(_ property: RBColorMatrixFn.Property, flags: RBColorFilterFlags) -> Bool {
            matrix.testColorFunctionProperty(property, flags: flags)
        }
    }

    struct Brightness: RBColorStyleValue {
        let amount: Float
        var isIdentity: Bool { amount == 0 }
        func colorMatrix(options: GraphicsContext.FilterOptions) -> ColorMatrix {
            var matrix = ColorMatrix.identity
            matrix.r5 = amount
            matrix.g5 = amount
            matrix.b5 = amount
            return matrix
        }
    }

    struct Contrast: RBColorStyleValue {
        let amount: Float
        var isIdentity: Bool { amount == 1 }
        func colorMatrix(options: GraphicsContext.FilterOptions) -> ColorMatrix {
            let offset = (1 - amount) * 0.5
            var matrix = ColorMatrix.identity
            matrix.r1 = amount
            matrix.g2 = amount
            matrix.b3 = amount
            matrix.r5 = offset
            matrix.g5 = offset
            matrix.b5 = offset
            return matrix
        }
    }

    struct Saturation: RBColorStyleValue {
        let amount: Float
        var isIdentity: Bool { amount == 1 }
        func colorMatrix(options: GraphicsContext.FilterOptions) -> ColorMatrix {
            let s = amount < 0 ? Float(0) : amount
            let sr: Float = 0.2126 - s * 0.2126
            let sg: Float = 0.7152 - s * 0.7152
            let sb = Float(0.0722).addingProduct(-s, 0.0722)
            var matrix = ColorMatrix.identity
            matrix.r1 = 0.2126 + s * 0.7874
            matrix.r2 = sg
            matrix.r3 = sb
            matrix.g1 = sr
            matrix.g2 = 0.7152 + s * 0.2848
            matrix.g3 = sb
            matrix.b1 = sr
            matrix.b2 = sg
            matrix.b3 = Float(0.0722).addingProduct(s, 0.9278)
            return matrix
        }
    }

    struct HueRotation: RBColorStyleValue {
        let radians: Float
        var isIdentity: Bool { radians == 0 }
        func colorMatrix(options: GraphicsContext.FilterOptions) -> ColorMatrix {
            let c = cos(radians)
            let s = sin(radians)
            var matrix = ColorMatrix.identity
            matrix.r1 = 0.213 + c * 0.787 - s * 0.213
            matrix.r2 = 0.715 - c * 0.715 - s * 0.715
            matrix.r3 = 0.072 - c * 0.072 + s * 0.928
            matrix.g1 = 0.213 - c * 0.213 + s * 0.143
            matrix.g2 = 0.715 + c * 0.285 + s * 0.140
            matrix.g3 = 0.072 - c * 0.072 - s * 0.283
            matrix.b1 = 0.213 - c * 0.213 - s * 0.787
            matrix.b2 = 0.715 - c * 0.715 + s * 0.715
            matrix.b3 = 0.072 + c * 0.928 + s * 0.072
            return matrix
        }
    }

    struct ColorMultiply: RBColorStyleValue {
        let color: RecordedColor
        // This operand always retains a color operation, even for white.
        var isIdentity: Bool { false }
        func colorMatrix(options: GraphicsContext.FilterOptions) -> ColorMatrix {
            let resolved = color.resolved
            let linear = options.contains(.linearColor)
            var matrix = ColorMatrix.identity
            matrix.r1 = linear ? resolved.linearRed : resolved.red
            matrix.g2 = linear ? resolved.linearGreen : resolved.green
            matrix.b3 = linear ? resolved.linearBlue : resolved.blue
            matrix.a4 = resolved.opacity
            return matrix
        }
        func test(_ property: RBColorMatrixFn.Property, flags: RBColorFilterFlags) -> Bool {
            switch property {
            case .identity, .alphaColorDependent, .hasOffset, .hasAlphaOffset: false
            case .alphaIdentity: flags.contains(.extractAlpha) || Float16(color.components.w) == 1
            case .alphaZero: Float16(color.components.w) == 0
            case .diagonal: true
            case .alphaMultiply: false
            }
        }
    }

    struct AlphaMultiply: RBColorStyleValue {
        let color: RecordedColor
        var isIdentity: Bool { false }
        func colorMatrix(options: GraphicsContext.FilterOptions) -> ColorMatrix {
            let resolved = color.resolved
            let linear = options.contains(.linearColor)
            var matrix = ColorMatrix.zero
            matrix.r5 = linear ? resolved.linearRed : resolved.red
            matrix.g5 = linear ? resolved.linearGreen : resolved.green
            matrix.b5 = linear ? resolved.linearBlue : resolved.blue
            matrix.a4 = resolved.opacity
            return matrix
        }
        func test(_ property: RBColorMatrixFn.Property, flags: RBColorFilterFlags) -> Bool {
            switch property {
            case .identity, .alphaColorDependent, .hasOffset, .hasAlphaOffset: false
            case .alphaIdentity: flags.contains(.extractAlpha) || Float16(color.components.w) == 1
            case .alphaZero: Float16(color.components.w) == 0
            case .diagonal: false
            case .alphaMultiply: true
            }
        }
    }

    final class MatrixFn<Style: RBColorStyleValue>: RBColorMatrixFn {
        let style: Style
        init(_ style: Style) { self.style = style }
        override var hasKnownColorInfo: Bool {
            // Scalar matrix functions contribute only the successor's info.
            (style is Matrix || style is Brightness || style is Contrast || style is Saturation ||
                style is HueRotation || style is AlphaMultiply || style is ColorMultiply) &&
                (next?.hasKnownColorInfo ?? true)
        }
        override func colorInfo(_ info: inout RBColorInfo) {
            precondition(hasKnownColorInfo)
            if let color = style as? ColorMultiply { info.color(color.color) }
            else if let alpha = style as? AlphaMultiply { info.color(alpha.color) }
            next?.colorInfo(&info)
        }
        override var hasAlphaOffset: Bool {
            test(.hasAlphaOffset, flags: [])
        }
        override func test(_ property: Property, flags: RBColorFilterFlags) -> Bool {
            let current = style.test(property, flags: flags)
            switch property {
            case .identity, .alphaIdentity, .alphaZero, .diagonal:
                return current && (next?.test(property, flags: flags) ?? true)
            case .alphaMultiply:
                return current && next == nil
            case .alphaColorDependent, .hasOffset, .hasAlphaOffset:
                return current || (next?.test(property, flags: flags) ?? false)
            }
        }
        override func copy() -> RBColorMatrixFn {
            let copy = MatrixFn(style)
            copy.next = next?.copy()
            return copy
        }
        override func colorMatrix(options: GraphicsContext.FilterOptions) -> ColorMatrix {
            let matrix = style.colorMatrix(options: options)
            guard let next else { return matrix }
            return next.colorMatrix(options: options).concatenating(matrix)
        }
        override func materialize(options: GraphicsContext.FilterOptions) -> RBColorMatrix {
            let matrix = RBColorMatrix(style.colorMatrix(options: options))
            guard let next else { return matrix }
            return next.materialize(options: options) * matrix
        }
    }
}

extension RBFilter {
    struct ColorMatrix {
        let options: GraphicsContext.FilterOptions
        var function: RBColorMatrixFn
        var isPremultiplied = false
        var colorFlags: RBColorFilterFlags {
            .init(options: options, isPremultiplied: isPremultiplied)
        }

        mutating func append(_ other: Self) -> Bool {
            guard options == other.options, isPremultiplied == other.isPremultiplied else { return false }
            function = other.function.append(function)
            return true
        }
    }
}

extension ColorMatrix {
    private var isColorFunctionDiagonal: Bool {
        [r2, r3, r4, r5, g1, g3, g4, g5, b1, b2, b4, b5, a1, a2, a3, a5]
            .allSatisfy { Float16($0) == 0 }
    }

    private func isColorFunctionAlphaMultiply(premultiplied: Bool) -> Bool {
        let rgb = [r1, r2, r3, g1, g2, g3, b1, b2, b3, a1, a2, a3]
        let remaining = premultiplied ? [r5, g5, b5, a5] : [r4, g4, b4, a5]
        return (rgb + remaining).allSatisfy { Float16($0) == 0 }
    }

    mutating func removeAlphaFactor(premultiplied: Bool) -> Float {
        guard isColorFunctionDiagonal || isColorFunctionAlphaMultiply(premultiplied: premultiplied)
        else { return 1 }
        let factor = Float(Float16(a4))
        a4 = 1
        return factor
    }

    fileprivate func testColorFunctionProperty(_ property: RBColorMatrixFn.Property,
                                               flags: RBColorFilterFlags) -> Bool {
        switch property {
        case .identity: return isFilterIdentity
        case .alphaIdentity:
            var matrix = self
            if flags.contains(.extractAlpha) {
                _ = matrix.removeAlphaFactor(premultiplied: flags.contains(.premultiplied))
            }
            return Float16(matrix.a4) == 1 &&
                [matrix.a1, matrix.a2, matrix.a3, matrix.a5].allSatisfy { Float16($0) == 0 }
        case .alphaZero: return [a1, a2, a3, a4, a5].allSatisfy { Float16($0) == 0 }
        case .diagonal: return isColorFunctionDiagonal
        case .alphaMultiply: return isColorFunctionAlphaMultiply(premultiplied: flags.contains(.premultiplied))
        case .alphaColorDependent: return [a1, a2, a3].contains { Float16($0) != 0 }
        case .hasOffset: return [r5, g5, b5, a5].contains { Float16($0) != 0 }
        case .hasAlphaOffset: return Float16(a5) != 0
        }
    }

    var isFilterIdentity: Bool {
        Float16(r1) == 1 && Float16(g2) == 1 && Float16(b3) == 1 && Float16(a4) == 1 &&
        [r2, r3, r4, r5, g1, g3, g4, g5, b1, b2, b4, b5, a1, a2, a3, a5]
            .allSatisfy { Float16($0) == 0 }
    }

    var hasZeroAlpha: Bool { a1 == 0 && a2 == 0 && a3 == 0 && a4 == 0 && a5 == 0 }

    var filterHasAlpha: Bool {
        Float16(a4) != 1 || [r4, g4, b4, a1, a2, a3, a5].contains { Float16($0) != 0 }
    }

    var filterIsAlphaMultiply: Bool {
        [r1, r2, r3, r4, g1, g2, g3, g4, b1, b2, b3, b4, a1, a2, a3, a5]
            .allSatisfy { Float16($0) == 0 }
    }

    var filterUsesUnpremultipliedInput: Bool {
        func zero(_ values: [Float]) -> Bool { values.allSatisfy { Float16($0) == 0 } }
        let diagonal = zero([r2, r3, r4, r5, g1, g3, g4, g5,
                             b1, b2, b4, b5, a1, a2, a3, a5])
        let alphaMultiply = zero([r1, r2, r3, r4, g1, g2, g3, g4,
                                  b1, b2, b3, b4, a1, a2, a3, a5])
        if diagonal || alphaMultiply { return false }
        return !zero([r4, g4, b4, a1, a2, a3, a5]) || Float16(a4) != 1
    }

    func applying(to color: SIMD4<Float>, linear: Bool, isPremultiplied: Bool = false) -> SIMD4<Float> {
        func decode(_ value: Float) -> Float {
            let magnitude = abs(value)
            let result = magnitude <= 0.04045 ? magnitude / 12.92 : pow((magnitude + 0.055) / 1.055, 2.4)
            return value < 0 ? -result : result
        }
        func encode(_ value: Float) -> Float {
            let magnitude = abs(value)
            let result = magnitude <= 0.0031308 ? magnitude * 12.92 : 1.055 * pow(magnitude, 1 / 2.4) - 0.055
            return value < 0 ? -result : result
        }
        var input = linear ? SIMD4(decode(color.x), decode(color.y), decode(color.z), color.w) : color
        if isPremultiplied { input = SIMD4(input.x * input.w, input.y * input.w, input.z * input.w, input.w) }
        var result = SIMD4(
            r1 * input.x + r2 * input.y + r3 * input.z + r4 * input.w + r5,
            g1 * input.x + g2 * input.y + g3 * input.z + g4 * input.w + g5,
            b1 * input.x + b2 * input.y + b3 * input.z + b4 * input.w + b5,
            a1 * input.x + a2 * input.y + a3 * input.z + a4 * input.w + a5)
        if isPremultiplied {
            result = result.w > 0.0010004043579101562
                ? SIMD4(result.x / result.w, result.y / result.w, result.z / result.w, result.w) : .zero
        }
        return linear ? SIMD4(encode(result.x), encode(result.y), encode(result.z), result.w) : result
    }
}
