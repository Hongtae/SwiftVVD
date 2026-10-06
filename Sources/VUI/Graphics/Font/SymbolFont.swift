//
//  File: SymbolFont.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

struct SymbolFontKey: EnvironmentKey {
    static var defaultValue: Font? { nil }
}

struct DefaultSymbolFontKey: EnvironmentKey {
    static var defaultValue: Font? { nil }
}

extension EnvironmentValues {
    struct EffectiveSymbolFontKey: DerivedEnvironmentKey {
        static func value(in environment: EnvironmentValues) -> Font {
            environment[SymbolFontKey.self] ?? environment.font ??
                environment[DefaultSymbolFontKey.self] ?? environment.effectiveFont
        }
    }

    var effectiveSymbolFont: Font {
        self[EffectiveSymbolFontKey.self]
    }
}
