//
//  File: RBBlendFunction.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

struct RBBlendFunction: Equatable {
    let rawValue: UInt64

    private init(_ rawValue: UInt64) { self.rawValue = rawValue }

    private static let publicFunctions: [UInt64] = [
        10, 102, 50, 106, 110, 114, 118, 122, 126, 130, 134, 58,
        146, 150, 154, 158, 6, 2, 14, 18, 22, 26, 30, 34, 38, 42, 178, 174
    ]

    init?(blendMode: GraphicsContext.BlendMode) {
        let index = Int(blendMode.rawValue)
        guard Self.publicFunctions.indices.contains(index) else { return nil }
        self.rawValue = Self.publicFunctions[index]
    }

    var function: UInt32 {
        rawValue & 2 != 0 ? UInt32(truncatingIfNeeded: rawValue >> 2) : 54 + UInt32(rawValue & 1)
    }

    var hasPDFBlend: Bool {
        let code = function
        return code < 40 && UInt64(0x00f3ff005004) & (1 << code) != 0
    }

    var hasCGBlend: Bool {
        let code = function
        return code < 45 && UInt64(0x18f3ff005fff) & (1 << code) != 0
    }

    var isPublicColorBlend: Bool { Self.publicFunctions.contains(rawValue) }

    var publicBlendMode: GraphicsContext.BlendMode? {
        Self.publicFunctions.firstIndex(of: rawValue).map {
            GraphicsContext.BlendMode(rawValue: Int32($0))
        }
    }

    func blendingIntoZero() -> Self {
        let code = function
        guard code <= 56 else { return Self(6) }
        let bit = UInt64(1) << code
        if bit & 0x000b5fffff04fe55 != 0 { return .normal }
        if bit & 0x00c4000000020000 != 0 { return self }
        precondition(bit & 0x0100000000f80000 == 0,
                     "An attachment blend cannot be reduced as an ordinary paint.")
        return Self(6)
    }

    var ignoresAlpha: Bool { function >= 48 && function < 51 }

    // Public blend-mode values belong to a separate representation.
    static let normal = Self(10)
    static let multiply = Self(102)
    static let plusLighter = Self(174)

    static func layerStart(flags: UInt32) -> Self {
        Self(UInt64(flags & 1) << 2 ^ 6)
    }

    static func clip(mode: UInt8, first: Bool) -> Self {
        Self(2 | UInt64(mode == 1 ? (first ? 21 : 22) : (first ? 19 : 20)) << 2)
    }

    var clipMode: UInt8? {
        switch rawValue {
        case 78, 82: 0
        case 86, 90: 1
        default: nil
        }
    }

    var clipFirst: Bool? {
        clipMode.map { _ in rawValue == 78 || rawValue == 86 }
    }
}
