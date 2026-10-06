//
//  File: ImageSymbolRenderingOptions.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import VVD

// The command context supplies backend resources separately from the common
// resolution inputs, so a portable provider can also resolve without a GPU.
protocol ImageProvider: Equatable {
    func resolve(in context: ImageResolutionContext, using drawing: GraphicsContext?) -> Image.Resolved
}

// Resource admission belongs to the portable host adapter, independently of
// the provider's common value-resolution contract.
protocol ImageProviderBackend {
    var backendProvider: AnyImageProviderBox { get }
}

final class ImageProviderBox<Provider: ImageProvider & ImageProviderBackend>: AnyImageProviderBox, @unchecked Sendable {
    let base: Provider

    init(_ base: Provider) { self.base = base }
    override var requiresBackendResolution: Bool { base.backendProvider.requiresBackendResolution }
    override var usesSymbolFontMetrics: Bool { base.backendProvider.usesSymbolFontMetrics }
    override var resizingProvider: ResizableProvider? { base.backendProvider.resizingProvider }
    override func makeVectorSymbol() -> ResolvedVectorSymbol? { base.backendProvider.makeVectorSymbol() }
    override func makeSVG() -> SVG? { base.backendProvider.makeSVG() }
    override func makeTexture(_ context: GraphicsContext) -> Texture? { resolveImage(in: context).image.texture }

    override func resolve(in context: ImageResolutionContext, using drawing: GraphicsContext?) -> Image.Resolved {
        base.resolve(in: context, using: drawing)
    }

    override func resolveImage(in context: GraphicsContext) -> Image.Resolved {
        var inputs = ImageResolutionContext(environment: context.environment)
        inputs.options = []
        return resolve(in: inputs, using: context)
    }

    override func isEqual(to other: AnyImageProviderBox) -> Bool {
        guard let other = other as? Self else { return false }
        return base == other.base
    }
}

extension Image {
    struct SymbolRenderingOptionsProvider: ImageProvider, ImageProviderBackend {
        struct Properties: OptionSet {
            let rawValue: UInt8
            static let renderingMode = Self(rawValue: 1)
            static let variableValueMode = Self(rawValue: 2)
            static let colorMode = Self(rawValue: 4)
        }

        var base: Image
        var options: SymbolRenderingOptions
        var properties: Properties
        var backendProvider: AnyImageProviderBox { base.provider }

        func resolve(in context: ImageResolutionContext, using drawing: GraphicsContext?) -> Image.Resolved {
            var context = context
            if properties.contains(.renderingMode) { context.symbolRenderingOptions.renderingMode = options.renderingMode }
            if properties.contains(.variableValueMode) { context.symbolRenderingOptions.variableValueMode = options.variableValueMode }
            if properties.contains(.colorMode) { context.symbolRenderingOptions.colorMode = options.colorMode }
            return base.provider.resolve(in: context, using: drawing)
        }
    }

    public func symbolRenderingMode(_ mode: SymbolRenderingMode?) -> Image {
        Image(provider: ImageProviderBox(SymbolRenderingOptionsProvider(base: self,
            options: SymbolRenderingOptions(renderingMode: mode), properties: .renderingMode)))
    }

    public func symbolVariableValueMode(_ mode: SymbolVariableValueMode?) -> Image {
        Image(provider: ImageProviderBox(SymbolRenderingOptionsProvider(base: self,
            options: SymbolRenderingOptions(variableValueMode: mode), properties: .variableValueMode)))
    }

    public func symbolColorRenderingMode(_ mode: SymbolColorRenderingMode?) -> Image {
        Image(provider: ImageProviderBox(SymbolRenderingOptionsProvider(base: self,
            options: SymbolRenderingOptions(colorMode: mode), properties: .colorMode)))
    }
}
