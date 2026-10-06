//
//  File: SymbolRenderingMode.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

public struct SymbolRenderingMode: Sendable {
    enum Storage: Equatable, Codable, Sendable {
        case monochrome, multicolor, hierarchical, palette, preferred
        case hierarchicalUnlessSlashed, hierarchicalSlashBadge, paletteSlashBadge, multicolorOrHierarchical
    }

    var storage: Storage
    public static let monochrome = Self(storage: .monochrome)
    public static let multicolor = Self(storage: .multicolor)
    public static let hierarchical = Self(storage: .hierarchical)
    public static let palette = Self(storage: .palette)

    var renderingMode: UInt32 {
        switch storage {
        case .monochrome: 1
        case .multicolor: 2
        case .hierarchical: 3
        case .palette: 4
        case .preferred: 0
        case .hierarchicalUnlessSlashed: 128
        case .hierarchicalSlashBadge: 129
        case .paletteSlashBadge: 130
        case .multicolorOrHierarchical: 131
        }
    }
}

public struct SymbolVariableValueMode: Equatable, Sendable {
    enum Storage: Equatable, Codable, Sendable { case color, draw }
    var storage: Storage
    public static let color = Self(storage: .color)
    public static let draw = Self(storage: .draw)
}

public struct SymbolColorRenderingMode: Equatable, Sendable {
    enum Storage: Equatable, Codable, Sendable { case flat, gradient }
    var storage: Storage
    public static let flat = Self(storage: .flat)
    public static let gradient = Self(storage: .gradient)
}

struct SymbolRenderingOptions: Equatable {
    var renderingMode: SymbolRenderingMode?
    var variableValueMode: SymbolVariableValueMode?
    var colorMode: SymbolColorRenderingMode?

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.renderingMode?.storage == rhs.renderingMode?.storage &&
        lhs.variableValueMode == rhs.variableValueMode && lhs.colorMode == rhs.colorMode
    }
}

private struct SymbolRenderingModeKey: EnvironmentKey {
    static var defaultValue: SymbolRenderingMode? { nil }
    static func valuesEqual(_ lhs: SymbolRenderingMode?, _ rhs: SymbolRenderingMode?) -> Bool {
        lhs?.storage == rhs?.storage
    }
}

private struct SymbolVariableValueModeKey: EnvironmentKey {
    static var defaultValue: SymbolVariableValueMode? { nil }
}

private struct SymbolColorRenderingModeKey: EnvironmentKey {
    static var defaultValue: SymbolColorRenderingMode? { nil }
}

extension EnvironmentValues {
    public var symbolRenderingMode: SymbolRenderingMode? {
        get { self[SymbolRenderingModeKey.self] }
        set { self[SymbolRenderingModeKey.self] = newValue }
    }

    public var symbolVariableValueMode: SymbolVariableValueMode? {
        get { self[SymbolVariableValueModeKey.self] }
        set { self[SymbolVariableValueModeKey.self] = newValue }
    }

    public var symbolColorRenderingMode: SymbolColorRenderingMode? {
        get { self[SymbolColorRenderingModeKey.self] }
        set { self[SymbolColorRenderingModeKey.self] = newValue }
    }
}

extension View {
    public func symbolRenderingMode(_ mode: SymbolRenderingMode?) -> some View {
        environment(\.symbolRenderingMode, mode)
    }

    public func symbolVariableValueMode(_ mode: SymbolVariableValueMode?) -> some View {
        environment(\.symbolVariableValueMode, mode)
    }

    public func symbolColorRenderingMode(_ mode: SymbolColorRenderingMode?) -> some View {
        environment(\.symbolColorRenderingMode, mode)
    }
}
