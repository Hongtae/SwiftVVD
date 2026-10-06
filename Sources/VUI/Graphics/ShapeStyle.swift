//
//  File: ShapeStyle.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation

public protocol ShapeStyle: Sendable {
    static func _makeView<S>(view: _GraphValue<_ShapeView<S, Self>>, inputs: _ViewInputs) -> _ViewOutputs where S: Shape

    func _apply(to shape: inout _ShapeStyle_Shape)
    static func _apply(to type: inout _ShapeStyle_ShapeType)

    associatedtype Resolved: ShapeStyle = Never
    func resolve(in environment: EnvironmentValues) -> Self.Resolved
}

protocol PrimitiveShapeStyle: ShapeStyle {
}

extension Never: ShapeStyle {
    public typealias Resolved = Never
}

extension ShapeStyle where Self.Resolved == Never {
    public func resolve(in environment: EnvironmentValues) -> Never {
        fatalError()
    }
    public static func _apply(to type: inout _ShapeStyle_ShapeType) {
        fatalError()
    }
}

extension ShapeStyle {
    public static func _makeView<S>(view: _GraphValue<_ShapeView<S, Self>>, inputs: _ViewInputs) -> _ViewOutputs where S: Shape {
        fatalError()
    }
    public func _apply(to shape: inout _ShapeStyle_Shape) {
        fatalError()
    }
    public static func _apply(to type: inout _ShapeStyle_ShapeType) {
        fatalError()
    }

    func copyStyle(
        name: _ShapeStyle_Name = .foreground,
        in environment: EnvironmentValues,
        foregroundStyle: AnyShapeStyle? = nil
    ) -> AnyShapeStyle {
        var shape = _ShapeStyle_Shape(
            operation: .copyStyle(name: name),
            environment: environment,
            foregroundStyle: foregroundStyle
        )
        _apply(to: &shape)
        if case let .style(style) = shape.result {
            return style
        }
        return AnyShapeStyle(self)
    }
}

public struct _ShapeStyle_Shape {
    enum Operation {
        case prepareText(level: Int)
        case resolveStyle(name: _ShapeStyle_Name, levels: Range<Int>)
        case fallbackColor(level: Int)
        case copyStyle(name: _ShapeStyle_Name)
        case modifyBackground(level: Int)
        case multiLevel
        case primaryStyle
    }

    enum PreparedTextResult {
        case foregroundColor(Color)
        case foregroundKeyColor

        func apply(to text: Text) -> Text {
            switch self {
            case let .foregroundColor(color): text.foregroundColor(color)
            case .foregroundKeyColor: text.modified(with: .anyTextModifier(TextForegroundKeyColorModifier.shared))
            }
        }
    }

    enum Result {
        case preparedText(PreparedTextResult)
        case pack(_ShapeStyle_Pack)
        case style(AnyShapeStyle)
        case color(Color)
        case bool(Bool)
        case none
    }

    struct RecursiveStyles: OptionSet {
        var rawValue: UInt8

        static let content = Self(rawValue: 1 << 0)
        static let foreground = Self(rawValue: 1 << 1)
        static let background = Self(rawValue: 1 << 2)
        static let materialProvider = Self(rawValue: 1 << 3)
    }

    var operation: Operation
    var result: Result
    var environment: EnvironmentValues
    var foregroundStyle: AnyShapeStyle?
    var bounds: CGRect?
    var role: ShapeRole
    var substrate: _ShapeStyle_Substrate?
    var activeRecursiveStyles: RecursiveStyles

    init(
        operation: Operation,
        result: Result = .none,
        environment: EnvironmentValues,
        foregroundStyle: AnyShapeStyle? = nil,
        bounds: CGRect? = nil,
        role: ShapeRole = .fill,
        substrate: _ShapeStyle_Substrate? = nil
    ) {
        self.operation = operation
        self.result = result
        self.environment = environment
        self.foregroundStyle = foregroundStyle
        self.bounds = bounds
        self.role = role
        self.substrate = substrate
        self.activeRecursiveStyles = []
    }

    // The renderer consumes the operation result through its shading
    // vocabulary. This bridge carries no additional style-resolution state.
    var resolvedShading: GraphicsContext.Shading? {
        get {
            switch result {
            case let .preparedText(.foregroundColor(color)):
                return .color(color)
            case .preparedText(.foregroundKeyColor):
                return nil
            case let .pack(pack):
                guard let style = pack.styles.first(where: {
                    $0.key.name == .foreground && $0.key._level == 0
                })?.style else { return nil }
                switch style.fill {
                case var .color(color):
                    color.opacity *= style.opacity
                    return .color(Color(color))
                case let .paint(paint):
                    return GraphicsContext.Shading(property: .resolvedPaint(
                        paint: paint, bounds: bounds, opacity: style.opacity
                    ))
                }
            case let .style(style):
                return Self.shading(for: style)
            case let .color(color):
                return .color(color)
            case .bool, .none:
                return nil
            }
        }
        set {
            guard let newValue, newValue.properties.count == 1 else {
                result = .none
                return
            }
            switch newValue.properties[0] {
            case let .color(color):
                result = .color(color)
            case let .style(style):
                result = .style(AnyShapeStyle(style))
            case let .meshGradient(mesh):
                result = .style(AnyShapeStyle(mesh))
            case let .shader(shader, _):
                result = .style(AnyShapeStyle(shader))
            case let .resolvedPaint(paint, paintBounds, opacity):
                var style = _ShapeStyle_Pack.Style(.paint(paint))
                style.opacity = opacity
                result = .pack(.init(styles: [(.init(.foreground, 0), style)]))
                bounds = paintBounds ?? bounds
            case let .resolved(.style(style)):
                result = .pack(.init(styles: [(.init(.foreground, 0), style)]))
            default:
                result = .none
            }
        }
    }

    func opacity(at level: Int) -> Float {
        environment.systemColorDefinition.base.opacity(
            at: level,
            environment: environment
        )
    }

    var effectiveForegroundStyle: AnyShapeStyle {
        foregroundStyle ?? environment.currentForegroundStyle ?? AnyShapeStyle(HierarchicalShapeStyle.primary)
    }

    mutating func storeStyle(_ style: _ShapeStyle_Pack.Style, name: _ShapeStyle_Name, level: Int) {
        var pack: _ShapeStyle_Pack
        if case let .pack(value) = result {
            pack = value
            result = .none
        } else {
            pack = .init()
        }
        let key = _ShapeStyle_Pack.Key(name, level)
        let index = pack.styles.firstIndex { $0.key >= key } ?? pack.styles.endIndex
        if index < pack.styles.endIndex && pack.styles[index].key == key {
            pack.styles[index].style = style
        } else {
            pack.styles.insert((key, style), at: index)
        }
        result = .pack(pack)
    }

    func opacity(for color: Color, at level: Int) -> Float {
        color.provider.opacity(at: level, environment: environment)
    }

    func applyingOpacity(at level: Int, to color: Color) -> Color {
        guard level > 0 else { return color }
        return color.opacity(Double(opacity(for: color, at: level)))
    }

    func applyingOpacity(
        at level: Int,
        to color: Color.Resolved
    ) -> Color.Resolved {
        guard level > 0 else { return color }
        var color = color
        color.opacity *= opacity(at: level)
        return color
    }

    private static func shading(
        for style: AnyShapeStyle
    ) -> GraphicsContext.Shading? {
        let box = style.storage.box
        if let box = box as? AnyColorBox { return .color(Color(box)) }
        if let box = box as? ShapeStyleBox<Color.Resolved> { return .color(Color(box.base)) }
        if let box = box as? ShapeStyleBox<MeshGradient> { return .meshGradient(box.base) }
        if let box = box as? ShapeStyleBox<Shader> { return .shader(box.base, bounds: .null) }
        return .style(style)
    }

    private static func shading(
        for style: any ShapeStyle
    ) -> GraphicsContext.Shading? {
        if let color = style as? Color {
            return .color(color)
        }
        if let color = style as? Color.Resolved {
            return .color(Color(color))
        }
        if let mesh = style as? MeshGradient {
            return .meshGradient(mesh)
        }
        if let shader = style as? Shader {
            return .shader(shader, bounds: .null)
        }
        if let erased = style as? AnyShapeStyle {
            return shading(for: erased)
        }
        return .style(style)
    }
}

extension _ShapeStyle_Shape.Operation {
    var levelOffset: Int {
        switch self {
        case let .prepareText(level),
             let .fallbackColor(level),
             let .modifyBackground(level):
            return level
        case let .resolveStyle(_, levels):
            return levels.lowerBound
        case .copyStyle, .multiLevel, .primaryStyle:
            return 0
        }
    }

    func replacingLevelOffset(with level: Int) -> Self {
        switch self {
        case .prepareText:
            return .prepareText(level: level)
        case let .resolveStyle(name, levels):
            let count = levels.count
            return .resolveStyle(name: name, levels: level..<(level + count))
        case .fallbackColor:
            return .fallbackColor(level: level)
        case let .copyStyle(name):
            return .copyStyle(name: name)
        case .modifyBackground:
            return .modifyBackground(level: level)
        case .multiLevel:
            return .multiLevel
        case .primaryStyle:
            return .primaryStyle
        }
    }
}

enum _ShapeStyle_Substrate: Hashable, Sendable {
    case caLayer
    case graphicsContext
    case archive
}

struct _ShapeStyle_ResolverMode: Hashable, Sendable {
    struct Options: OptionSet, Hashable, Sendable {
        var rawValue: UInt8

        init(rawValue: UInt8) {
            self.rawValue = rawValue
        }

        static let foregroundPalette = Options(rawValue: 1 << 0)
        static let background = Options(rawValue: 1 << 1)
        static let multicolor = Options(rawValue: 1 << 2)
    }

    var bundle: Bundle?
    var foregroundLevels: UInt16
    var options: Options

    init(
        foregroundLevels: UInt16 = 1,
        options: Options = []
    ) {
        self.bundle = nil
        self.foregroundLevels = foregroundLevels
        self.options = options
    }

    mutating func formUnion(_ other: Self) {
        if bundle == nil {
            bundle = other.bundle
        }
        foregroundLevels = max(foregroundLevels, other.foregroundLevels)
        options.formUnion(other.options)
    }
}

public struct _ShapeStyle_ShapeType {
    enum Operation: Hashable {
        case modifiesBackground
    }

    enum Result {
        case bool(Bool)
        case none
    }

    var operation: Operation
    var result: Result

    init(operation: Operation = .modifiesBackground, result: Result = .none) {
        self.operation = operation
        self.result = result
    }
}

public struct ForegroundStyle: ShapeStyle {
    @inlinable public init() {}
    public static func _makeView<S>(view: _GraphValue<_ShapeView<S, ForegroundStyle>>, inputs: _ViewInputs) -> _ViewOutputs where S: Shape {
        _ShapeView<S, ForegroundStyle>._makeView(view: view, inputs: inputs)
    }
    public func _apply(to shape: inout _ShapeStyle_Shape) {
        if shape.activeRecursiveStyles.contains(.foreground) {
            SystemColorsStyle()._apply(to: &shape)
            return
        }

        shape.activeRecursiveStyles.insert(.foreground)
        defer { shape.activeRecursiveStyles.remove(.foreground) }
        if let foregroundStyle = shape.foregroundStyle ??
            shape.environment.currentForegroundStyle {
            foregroundStyle._apply(to: &shape)
            return
        }
        HierarchicalShapeStyle.primary._apply(to: &shape)
    }
    public static func _apply(to type: inout _ShapeStyle_ShapeType) {
        type.result = .bool(true)
    }
    public typealias Resolved = Never
}

public struct BackgroundStyle: ShapeStyle {
    @inlinable public init() {}
    public static func _makeView<S>(view: _GraphValue<_ShapeView<S, BackgroundStyle>>, inputs: _ViewInputs) -> _ViewOutputs where S: Shape {
        _ShapeView<S, BackgroundStyle>._makeView(view: view, inputs: inputs)
    }
    public func _apply(to shape: inout _ShapeStyle_Shape) {
        Color(
            .sRGB,
            white: shape.environment.colorScheme.contentBackgroundWhite(
                contrast: shape.environment.colorSchemeContrast
            )
        )._apply(to: &shape)
    }
    public static func _apply(to type: inout _ShapeStyle_ShapeType) {
        type.result = .bool(true)
    }

    public typealias Resolved = Never
}

public struct SeparatorShapeStyle: ShapeStyle {
    public init() {
    }
    public static func _makeView<S>(view: _GraphValue<_ShapeView<S, SeparatorShapeStyle>>, inputs: _ViewInputs) -> _ViewOutputs where S: Shape {
        _ShapeView<S, SeparatorShapeStyle>._makeView(view: view, inputs: inputs)
    }
    public func _apply(to shape: inout _ShapeStyle_Shape) {
        // Separator resolution is environment-defined. Clear the semantic role
        // before applying the hierarchy style so the recursive separator branch
        // cannot select the default a second time.
        shape.role = .fill
        shape.environment.defaultSeparatorShapeStyle._apply(to: &shape)
    }
    public static func _apply(to type: inout _ShapeStyle_ShapeType) {
        type.result = .bool(true)
    }
    public typealias Resolved = Never
}

public struct _ImplicitShapeStyle: PrimitiveShapeStyle {
    @inlinable init() {}
    public func _apply(to shape: inout _ShapeStyle_Shape) {
        if case let .copyStyle(name) = shape.operation {
            let style: AnyShapeStyle
            if name == .background {
                style = shape.environment.backgroundStyle ?? AnyShapeStyle(BackgroundStyle())
            } else {
                style = shape.foregroundStyle ?? shape.environment.currentForegroundStyle ??
                    AnyShapeStyle(HierarchicalShapeStyle.primary)
            }
            shape.result = .style(style)
        } else {
            ForegroundStyle()._apply(to: &shape)
        }
    }
    public static func _apply(to type: inout _ShapeStyle_ShapeType) {}
    public typealias Resolved = Never
}

public struct HierarchicalShapeStyle: ShapeStyle {
    var id: UInt32

    public static let primary = HierarchicalShapeStyle(id: 0)
    public static let secondary = HierarchicalShapeStyle(id: 1)
    public static let tertiary = HierarchicalShapeStyle(id: 2)
    public static let quaternary = HierarchicalShapeStyle(id: 3)
    public static let quinary = HierarchicalShapeStyle(id: 4)

    public func _apply(to shape: inout _ShapeStyle_Shape) {
        if shape.role == .separator {
            shape.role = .fill
            shape.environment.defaultSeparatorShapeStyle._apply(to: &shape)
            return
        }

        if shape.activeRecursiveStyles.contains(.content) {
            OffsetShapeStyle(
                base: SystemColorsStyle(),
                offset: Int(id)
            )._apply(to: &shape)
            return
        }

        shape.activeRecursiveStyles.insert(.content)
        defer { shape.activeRecursiveStyles.remove(.content) }

        let levels = shape.environment.foregroundStyleLevels
        let primary = shape.foregroundStyle ??
            shape.environment.currentForegroundStyle
        if let primary {
            let requestedLevel = shape.operation.levelOffset + Int(id)
            if let tertiary = levels?.tertiary, requestedLevel >= 2 {
                shape.operation = shape.operation.replacingLevelOffset(with: 0)
                tertiary._apply(to: &shape)
            } else if let secondary = levels?.secondary, requestedLevel >= 1 {
                shape.operation = shape.operation.replacingLevelOffset(with: 0)
                secondary._apply(to: &shape)
            } else {
                OffsetShapeStyle(
                    base: primary,
                    offset: Int(id)
                )._apply(to: &shape)
            }
            return
        }

        OffsetShapeStyle(
            base: SystemColorsStyle(),
            offset: Int(id)
        )._apply(to: &shape)
    }

    public static func _makeView<S>(view: _GraphValue<_ShapeView<S, HierarchicalShapeStyle>>, inputs: _ViewInputs) -> _ViewOutputs where S: Shape {
        _ShapeView<S, HierarchicalShapeStyle>._makeView(view: view, inputs: inputs)
    }

    public static func _apply(to type: inout _ShapeStyle_ShapeType) {
        type.result = .bool(true)
    }

    public typealias Resolved = Never

}

extension ShapeStyle where Self == HierarchicalShapeStyle {
    public static var primary: HierarchicalShapeStyle {
        HierarchicalShapeStyle.primary
    }

    public static var secondary: HierarchicalShapeStyle {
        HierarchicalShapeStyle.secondary
    }

    public static var tertiary: HierarchicalShapeStyle {
        HierarchicalShapeStyle.tertiary
    }

    public static var quaternary: HierarchicalShapeStyle {
        HierarchicalShapeStyle.quaternary
    }

    public static var quinary: HierarchicalShapeStyle {
        HierarchicalShapeStyle.quinary
    }
}

extension EnvironmentValues {
    struct DefaultSeparatorShapeStyleKey: EnvironmentKey {
        static let defaultValue = HierarchicalShapeStyle.quaternary
    }

    var defaultSeparatorShapeStyle: HierarchicalShapeStyle {
        get { self[DefaultSeparatorShapeStyleKey.self] }
        set { self[DefaultSeparatorShapeStyleKey.self] = newValue }
    }
}

public struct _BlendModeShapeStyle<Style: ShapeStyle>: ShapeStyle {
    public var style: Style
    public var blendMode: BlendMode

    @inlinable public init(style: Style, blendMode: BlendMode) {
        self.style = style
        self.blendMode = blendMode
    }

    public func _apply(to shape: inout _ShapeStyle_Shape) {
        switch shape.operation {
        case .prepareText:
            if blendMode == .normal {
                style._apply(to: &shape)
            } else {
                shape.result = .preparedText(.foregroundKeyColor)
            }
        case let .resolveStyle(name, levels):
            style._apply(to: &shape)
            var pack: _ShapeStyle_Pack
            if case let .pack(value) = shape.result { pack = value }
            else { pack = _ShapeStyle_Pack() }
            let blend = blendMode.graphicsContextBlendMode
            for index in pack.styles.indices where pack.styles[index].key.name == name &&
                levels.contains(Int(pack.styles[index].key._level)) {
                pack.styles[index].style.applyBlend(blend)
            }
            shape.result = .pack(pack)
        case .copyStyle:
            style._apply(to: &shape)
            if case let .style(copied) = shape.result {
                shape.result = .style(AnyShapeStyle(
                    _BlendModeShapeStyle<AnyShapeStyle>(style: copied, blendMode: blendMode)
                ))
            }
        case .primaryStyle:
            break
        case .fallbackColor, .modifyBackground, .multiLevel:
            style._apply(to: &shape)
        }
    }

    public static func _apply(to type: inout _ShapeStyle_ShapeType) {
        Style._apply(to: &type)
    }

    public typealias Resolved = Never
}

extension ShapeStyle {
    @inlinable @_disfavoredOverload
    public func blendMode(_ mode: BlendMode) -> some ShapeStyle {
        _BlendModeShapeStyle(style: self, blendMode: mode)
    }
}

extension ShapeStyle where Self == AnyShapeStyle {
    public static func blendMode(_ mode: BlendMode) -> some ShapeStyle {
        _BlendModeShapeStyle(style: _ImplicitShapeStyle(), blendMode: mode)
    }
}

public struct _OpacityShapeStyle<Style: ShapeStyle>: ShapeStyle {
    public var style: Style
    public var opacity: Float

    @inlinable public init(style: Style, opacity: Float) {
        self.style = style
        self.opacity = opacity
    }

    public func _apply(to shape: inout _ShapeStyle_Shape) {
        if opacity == 1 {
            style._apply(to: &shape)
            return
        }
        switch shape.operation {
        case .prepareText:
            shape.result = .preparedText(.foregroundKeyColor)
        case let .resolveStyle(name, levels):
            style._apply(to: &shape)
            var pack: _ShapeStyle_Pack
            if case let .pack(value) = shape.result { pack = value }
            else { pack = _ShapeStyle_Pack() }
            for index in pack.styles.indices where pack.styles[index].key.name == name &&
                levels.contains(Int(pack.styles[index].key._level)) {
                pack.styles[index].style.opacity *= opacity
                for effect in pack.styles[index].style.effects.indices {
                    pack.styles[index].style.effects[effect].opacity *= opacity
                }
            }
            shape.result = .pack(pack)
        case .copyStyle:
            style._apply(to: &shape)
            if case let .style(copied) = shape.result {
                shape.result = .style(AnyShapeStyle(
                    _OpacityShapeStyle<AnyShapeStyle>(style: copied, opacity: opacity)
                ))
            }
        case .fallbackColor:
            style._apply(to: &shape)
            if case let .color(color) = shape.result {
                shape.result = .color(color.opacity(Double(opacity)))
            }
        case .primaryStyle:
            break
        case .modifyBackground, .multiLevel:
            style._apply(to: &shape)
        }
    }

    public static func _apply(to type: inout _ShapeStyle_ShapeType) {
        Style._apply(to: &type)
    }

    public typealias Resolved = Never
}

extension ShapeStyle {
    @inlinable @_disfavoredOverload
    public func opacity(_ opacity: Double) -> some ShapeStyle {
        _OpacityShapeStyle(style: self, opacity: Float(opacity))
    }
}

extension ShapeStyle where Self == AnyShapeStyle {
    public static func opacity(_ opacity: Double) -> some ShapeStyle {
        _OpacityShapeStyle(style: _ImplicitShapeStyle(), opacity: Float(opacity))
    }
}

struct OffsetShapeStyle<Base: ShapeStyle>: ShapeStyle {
    var base: Base
    var offset: Int

    func _apply(to shape: inout _ShapeStyle_Shape) {
        var resolvedName: _ShapeStyle_Name?
        switch shape.operation {
        case let .prepareText(level):
            shape.operation = .prepareText(level: level + offset)
        case let .resolveStyle(name, levels):
            resolvedName = name
            shape.operation = .resolveStyle(
                name: name,
                levels: (levels.lowerBound + offset)..<(levels.upperBound + offset)
            )
        case let .fallbackColor(level):
            shape.operation = .fallbackColor(level: level + offset)
        case let .modifyBackground(level):
            shape.operation = .modifyBackground(level: level + offset)
        case .copyStyle:
            base._apply(to: &shape)
            if offset != 0, case let .style(style) = shape.result {
                // A copied style carries the offset with it because resolution
                // occurs after the current operation has finished.
                shape.result = .style(AnyShapeStyle(OffsetShapeStyle<AnyShapeStyle>(
                    base: style,
                    offset: offset
                )))
            }
            return
        case .multiLevel, .primaryStyle:
            break
        }

        // Shift the operation into the base style's hierarchy. Pack keys are
        // expressed in the caller's hierarchy, so translate them back after
        // the base style has produced its result.
        base._apply(to: &shape)
        if let resolvedName, case var .pack(pack) = shape.result {
            pack.adjustLevelIndices(of: resolvedName, by: -offset)
            shape.result = .pack(pack)
        }
    }

    static func _apply(to type: inout _ShapeStyle_ShapeType) {
        Base._apply(to: &type)
    }

    typealias Resolved = Never
}

public struct HierarchicalShapeStyleModifier<Base: ShapeStyle>: ShapeStyle {
    @usableFromInline
    var base: Base
    @usableFromInline
    var level: Int

    @usableFromInline
    init(base: Base, level: Int) {
        self.base = base
        self.level = level
    }

    public func _apply(to shape: inout _ShapeStyle_Shape) {
        OffsetShapeStyle(base: base, offset: level)._apply(to: &shape)
    }

    public static func _apply(to type: inout _ShapeStyle_ShapeType) {
        type.result = .bool(true)
    }

    public typealias Resolved = Never
}

extension ShapeStyle {
    public var secondary: some ShapeStyle {
        HierarchicalShapeStyleModifier(base: self, level: 1)
    }

    public var tertiary: some ShapeStyle {
        HierarchicalShapeStyleModifier(base: self, level: 2)
    }

    public var quaternary: some ShapeStyle {
        HierarchicalShapeStyleModifier(base: self, level: 3)
    }

    public var quinary: some ShapeStyle {
        HierarchicalShapeStyleModifier(base: self, level: 4)
    }
}

extension ShapeStyle where Self == ForegroundStyle {
    public static var foreground: ForegroundStyle { .init() }
}

extension ShapeStyle where Self == BackgroundStyle {
    public static var background: BackgroundStyle { .init() }
}

extension ShapeStyle where Self == SeparatorShapeStyle {
    public static var separator: SeparatorShapeStyle { .init() }
}

extension ShapeStyle where Self == Color {
    public static var red: Color    { .red }
    public static var orange: Color { .orange }
    public static var yellow: Color { .yellow }
    public static var green: Color  { .green }
    public static var mint: Color   { .mint }
    public static var teal: Color   { .teal }
    public static var cyan: Color   { .cyan }
    public static var blue: Color   { .blue }
    public static var indigo: Color { .indigo }
    public static var purple: Color { .purple }
    public static var pink: Color   { .pink }
    public static var brown: Color  { .brown }
    public static var white: Color  { .white }
    public static var gray: Color   { .gray }
    public static var black: Color  { .black }
    public static var clear: Color  { .clear }
}

extension ShapeStyle where Self: View, Self.Body == _ShapeView<Rectangle, Self> {
    public var body: _ShapeView<Rectangle, Self> {
        .init(shape: Rectangle(), style: self)
    }
}

public struct AnyShapeStyle: ShapeStyle {
    @usableFromInline
    struct Storage: Equatable, @unchecked Sendable {
        var box: AnyShapeStyleBox
        @usableFromInline
        static func == (lhs: AnyShapeStyle.Storage, rhs: AnyShapeStyle.Storage) -> Bool {
            lhs.box === rhs.box || lhs.box.isEqual(to: rhs.box)
        }
    }
    var storage: Storage
    public init<S>(_ style: S) where S: ShapeStyle {
        if let style = style as? AnyShapeStyle {
            self.storage = style.storage
        } else if let color = style as? Color {
            self.storage = Storage(box: color.provider)
        } else if let gradient = style as? AnyGradient {
            self.storage = Storage(box: gradient.provider)
        } else {
            self.storage = Storage(box: ShapeStyleBox(base: style))
        }
    }

    public func _apply(to shape: inout _ShapeStyle_Shape) {
        storage.box.apply(to: &shape)
    }

    public static func _apply(to type: inout _ShapeStyle_ShapeType) {
        type.result = .bool(true)
    }
}

class AnyShapeStyleBox: @unchecked Sendable {
    func apply(to shape: inout _ShapeStyle_Shape) {}
    func isEqual(to other: AnyShapeStyleBox) -> Bool { false }
}

final class ShapeStyleBox<S: ShapeStyle>: AnyShapeStyleBox, @unchecked Sendable {
    let base: S

    init(base: S) { self.base = base }

    override func apply(to shape: inout _ShapeStyle_Shape) {
        base._apply(to: &shape)
    }

    override func isEqual(to other: AnyShapeStyleBox) -> Bool {
        guard let other = other as? ShapeStyleBox<S> else { return false }
        return compareValues(base, other.base, mode: .storedRepresentation)
    }
}
