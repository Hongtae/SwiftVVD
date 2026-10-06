//
//  File: NamedImage.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import Synchronization

struct CatalogKey: Hashable {
    var colorScheme: ColorScheme
    var contrast: ColorSchemeContrast
}

enum NamedImage {
    struct VectorKey: Hashable {
        var catalogKey: CatalogKey
        var name: String
        var scale: CGFloat
        var layoutDirection: LayoutDirection
        var locale: Locale
        var weight: CGFloat
        var imageScale: Image.HashableScale
        var pointSize: CGFloat
        var location: Image.Location

        init(name: String, location: Image.Location, in environment: EnvironmentValues, textStyle: Text.Style? = nil) {
            let traits = textStyle?.fontTraits(in: environment) ?? environment.effectiveSymbolFont
                .resolveTraits(in: environment.fontResolutionContext)
            self.catalogKey = CatalogKey(colorScheme: environment.colorScheme,
                contrast: environment.colorSchemeContrast)
            self.name = name
            self.scale = environment.displayScale
            self.layoutDirection = environment.layoutDirection
            self.locale = environment.locale
            self.weight = environment.legibilityWeight == .bold
                ? FontWeightScale.accessibilityBoldWeight(for: traits.weight)
                : traits.weight
            self.pointSize = traits.pointSize
            self.imageScale = Image.HashableScale(environment.imageScale)
            self.location = location
        }
    }

    struct VectorInfo {
        var glyph: SymbolGlyph
        var flipsRightToLeft: Bool
        var layoutMetrics: Image.LayoutMetrics?
        weak var catalog: SymbolAssetCatalog?
    }

    final class Cache: @unchecked Sendable {
        struct Data {
            var vectors: [VectorKey: VectorInfo] = [:]
            var catalogs: [URL: WeakObject<SymbolAssetCatalog>] = [:]
        }

        private let data = Mutex(Data())

        func catalog(for bundle: Bundle?) -> SymbolAssetCatalog {
            guard let bundle else { return SymbolAssetCatalog.system }
            return data.withLock { data in
                let url = bundle.bundleURL.standardizedFileURL
                if let catalog = data.catalogs[url]?.value { return catalog }
                let catalog = SymbolAssetCatalog(bundle: bundle)
                data.catalogs[url] = WeakObject(catalog)
                return catalog
            }
        }

        subscript(key: VectorKey, catalog: SymbolAssetCatalog) -> VectorInfo? {
            if let value = data.withLock({ $0.vectors[key] }), value.catalog === catalog {
                return value
            }
            guard let glyph = catalog.glyph(for: key) else { return nil }
            let flip = glyph.isFlippable && glyph.layoutDirection != nil && glyph.layoutDirection != key.layoutDirection
            let value = VectorInfo(glyph: glyph, flipsRightToLeft: flip,
                layoutMetrics: glyph.renditionMetrics?.layoutMetrics(
                    pointSize: glyph.pointSize, scale: glyph.scale, flipsRightToLeft: flip),
                catalog: catalog)
            data.withLock { $0.vectors[key] = value }
            return value
        }
    }

    static let sharedCache = Cache()
}
