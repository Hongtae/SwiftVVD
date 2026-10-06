//
//  File: ImageScale.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

extension Image {
    public enum Scale: Hashable, Sendable {
        case small
        case medium
        case large
        @_spi(Internal) case _controlCenter_small
        @_spi(Internal) case _controlCenter_medium
        @_spi(Internal) case _controlCenter_large
        @_spi(Internal) case _watch_toolbar_medium
    }

    enum HashableScale: Hashable {
        case small
        case medium
        case large
        case ccSmall
        case ccMedium
        case ccLarge
        case wtMedium

        init(_ scale: Scale) {
            switch scale {
            case .small: self = .small
            case .medium: self = .medium
            case .large: self = .large
            case ._controlCenter_small: self = .ccSmall
            case ._controlCenter_medium: self = .ccMedium
            case ._controlCenter_large: self = .ccLarge
            case ._watch_toolbar_medium: self = .wtMedium
            }
        }

        var glyphSize: Int {
            switch self {
            case .small, .ccSmall: 1
            case .medium, .ccMedium, .wtMedium: 2
            case .large, .ccLarge: 3
            }
        }

        var glyphContinuousSize: Double {
            switch glyphSize {
            case 1: 1
            case 2: 1.276
            default: 1.647
            }
        }
    }
}

struct ImageScaleKey: EnvironmentKey {
    static var defaultValue: Image.Scale { .medium }
}

extension EnvironmentValues {
    public var imageScale: Image.Scale {
        get { self[ImageScaleKey.self] }
        set { self[ImageScaleKey.self] = newValue }
    }
}

extension View {
    public func imageScale(_ scale: Image.Scale) -> some View {
        environment(\.imageScale, scale)
    }
}
