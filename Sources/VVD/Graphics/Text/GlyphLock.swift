//
//  File: GlyphLock.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation

// The owning Device serializes this wrapper. Independent wrappers share only
// the CPU cache; an active access retains its font and selected strike.
package final class GlyphLock {
    private(set) var builder: GlyphBuilder?

    package init() {}

    package func access(font: GlyphFont, linear: SIMD4<Double>, translation: SIMD2<Double>,
                        style: UInt32, dilation: SIMD2<Double>) -> Bool {
        precondition(builder == nil)
        builder = GlyphBuilder(font: font, linear: linear, translation: translation,
                               style: style, dilation: dilation)
        return builder != nil
    }

    package var quantization: SIMD2<UInt32> {
        precondition(builder != nil)
        return builder!.quantization
    }

    package func lockBitmaps(_ identifiers: [UInt32]) -> [GlyphBitmap]? {
        precondition(builder != nil)
        return builder!.lockBitmaps(identifiers)
    }

    package func unlock() {
        builder?.unlockBitmaps()
        builder = nil
    }
}

final class GlyphBuilder {
    let font: GlyphFont
    let linear: SIMD4<Double>
    let translation: SIMD2<Double>
    let dilation: SIMD2<Double>
    let style: UInt32
    let quantization: SIMD2<UInt32>
    let cache = GlyphFontCache.shared
    private(set) var strike: GlyphFontStrike?
    private var temporary: [GlyphBitmap] = []

    init?(font: GlyphFont, linear: SIMD4<Double>, translation: SIMD2<Double>,
          style: UInt32, dilation: SIMD2<Double>) {
        guard style == 0x43d || style == 0x40d,
              linear.indices.allSatisfy({ linear[$0].isFinite }),
              translation.x.isFinite, translation.y.isFinite,
              dilation.x.isFinite, dilation.y.isFinite,
              let quantization = Self.quantization(linear) else { return nil }
        self.font = font
        self.linear = linear
        self.translation = translation
        self.dilation = dilation
        self.style = 0x40d
        self.quantization = quantization
    }

    func lockBitmaps(_ identifiers: [UInt32]) -> [GlyphBitmap]? {
        precondition(strike == nil)
        let strike = cache.select(.init(font: font.cacheIdentifier, style: style,
                                        linear: linear, dilation: dilation))
        self.strike = strike
        var result = strike.lookup(identifiers)
        let misses = Set(identifiers.indices.compactMap { result[$0] == nil ? identifiers[$0] : nil })
        var prepared: [UInt32: GlyphBitmap] = [:]
        for identifier in misses.sorted(by: {
            let a = ($0 & 0xffff, $0 >> 16)
            let b = ($1 & 0xffff, $1 >> 16)
            return a < b
        }) {
            let phase = SIMD2(Double(identifier >> 16 & 255) / Double(quantization.x),
                              Double(identifier >> 24) / Double(quantization.y))
            guard let raster = font.bitmap(for: identifier, linear: linear,
                                           phase: phase, dilation: dilation) else { return nil }
            let bitmap = GlyphBitmap(identifier: identifier, style: style, raster: raster)
            temporary.append(bitmap)
            prepared[identifier] = bitmap
            strike.publish(bitmap)
        }
        for index in result.indices where result[index] == nil {
            result[index] = prepared[identifiers[index]]
        }
        return result.map { $0! }
    }

    func unlockBitmaps() {
        temporary.removeAll()
        cache.finish(&strike)
    }

    static func quantization(_ linear: SIMD4<Double>) -> SIMD2<UInt32>? {
        let a = linear.x, b = linear.y, c = linear.z, d = linear.w
        if b == 0 && c == 0 {
            guard a != 0, d != 0 else { return nil }
            if (a == d || a == -d), a.rounded(.towardZero) == a, (6...24).contains(a) {
                return SIMD2(a < 9 ? 5 : a < 12 ? 4 : a < 17 ? 3 : 2, a < 9 ? 2 : 1)
            }
            return SIMD2(UInt32(max(1, min(5, ceil(1 / (abs(a) * 0.03))))),
                         UInt32(max(1, min(5, ceil(1 / (abs(d) * 0.12))))))
        }
        let determinant = a * d - b * c
        guard determinant.isFinite, determinant != 0 else { return nil }
        func level(_ x: Double, _ y: Double, limit: Double) -> UInt32 {
            for level in UInt32(1)..<5 {
                let factor = 1 / Double(level)
                let vx = Double.zero.addingProduct(x, factor)
                let vy = Double.zero.addingProduct(y, factor)
                if (vy * vy).addingProduct(vx, vx) < limit { return level }
            }
            return 5
        }
        return SIMD2(level(d / determinant, -b / determinant, limit: 0.0009),
                     level(-c / determinant, a / determinant, limit: 0.0144))
    }
}
