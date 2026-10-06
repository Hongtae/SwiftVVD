//
//  File: ImageResolutionContext.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

struct ImageResolutionContext {
    struct Options: OptionSet {
        let rawValue: UInt8
        static let inferSymbolRenderingMode = Self(rawValue: 1)
    }

    var environment: EnvironmentValues
    var symbolAnimator: RBSymbolAnimator?
    var textStyle: Text.Style?
    var transaction: OptionalAttribute<Transaction>
    var symbolRenderingOptions = SymbolRenderingOptions()
    var allowedDynamicRange: Image.DynamicRange?
    var options: Options = .inferSymbolRenderingMode

    init(environment: EnvironmentValues, textStyle: Text.Style? = nil,
         transaction: OptionalAttribute<Transaction> = .init()) {
        self.environment = environment
        self.textStyle = textStyle
        self.transaction = transaction
    }

    func updateSymbolAnimator(_ animator: RBSymbolAnimator) {
        let mode = symbolRenderingOptions.renderingMode ?? environment.symbolRenderingMode
        let resolvedMode: UInt32
        if let mode {
            resolvedMode = mode.renderingMode
        } else if environment.foregroundStyleLevels?.secondary != nil ||
                    environment.foregroundStyleLevels?.tertiary != nil {
            resolvedMode = 4
        } else {
            resolvedMode = options.contains(.inferSymbolRenderingMode) ? 0 : 255
        }
        animator.setRenderingMode(resolvedMode)

        let colorMode = symbolRenderingOptions.colorMode ?? environment.symbolColorRenderingMode
        let variableMode = symbolRenderingOptions.variableValueMode ?? environment.symbolVariableValueMode
        var flags: UInt32 = 0
        if let colorMode { flags |= colorMode == .flat ? 2 : 1 }
        if let variableMode { flags |= variableMode == .color ? 16 : 32 }
        animator.setRenderingOptions(flags)
    }
}
