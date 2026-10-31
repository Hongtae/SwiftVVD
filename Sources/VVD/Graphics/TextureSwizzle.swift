//
//  File: TextureSwizzle.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

/// Selects the logical components returned by a sampled texture view.
/// Pixel-format interpretation precedes component selection. This does not
/// change stored bytes, perform color conversion or associate alpha. Missing
/// source components use the pixel format's logical zero/one values, including
/// when the sampler supplies border texels.
public struct TextureSwizzle: Hashable, Sendable {
    public enum Component: Hashable, Sendable {
        case zero
        case one
        case red
        case green
        case blue
        case alpha
    }

    public var red: Component
    public var green: Component
    public var blue: Component
    public var alpha: Component

    public init(red: Component, green: Component, blue: Component, alpha: Component) {
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
    }

    public static let identity = Self(red: .red, green: .green, blue: .blue, alpha: .alpha)

    // A child selects from its parent's logical output, including constants.
    func appending(_ child: Self) -> Self {
        func select(_ component: Component) -> Component {
            switch component {
            case .zero, .one: component
            case .red: red
            case .green: green
            case .blue: blue
            case .alpha: alpha
            }
        }
        return Self(red: select(child.red), green: select(child.green),
                    blue: select(child.blue), alpha: select(child.alpha))
    }
}
