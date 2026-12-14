//
//  File: SymbolGlyph.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import Synchronization
import VVD

// A vector payload retains its catalog independently of image value metadata.
struct SymbolImageContents: Equatable {
    let symbol: ResolvedVectorSymbol
    private let glyph: SymbolGlyph?
    private let catalog: SymbolAssetCatalog?
    let animator: RBSymbolAnimator?
    let animatorVersion: UInt32?
    let layoutDirection: LayoutDirection
    private let location: Image.Location?
    var flipsRightToLeft: Bool { animator?.flipsRightToLeft ?? false }

    init(symbol: ResolvedVectorSymbol) {
        self.symbol = symbol
        self.glyph = nil
        self.catalog = nil
        self.animator = nil
        self.animatorVersion = nil
        self.layoutDirection = .leftToRight
        self.location = nil
    }

    init(glyph: SymbolGlyph, variableValue: Double?, catalog: SymbolAssetCatalog, location: Image.Location,
         flipsRightToLeft: Bool = false, resolutionContext: ImageResolutionContext? = nil) {
        var symbol = glyph.symbol
        symbol.identity.variableValue = variableValue
        self.symbol = symbol
        self.glyph = glyph
        self.catalog = catalog
        self.location = location
        self.layoutDirection = resolutionContext?.environment.layoutDirection ?? .leftToRight
        self.animator = glyph.renditionMetrics.map { _ in
            if let retained = resolutionContext?.symbolAnimator {
                retained.setGlyph(glyph)
                retained.setVariableValue(variableValue.map(Float.init) ?? .infinity)
                retained.setFlipsRightToLeft(flipsRightToLeft)
                return retained
            }
            return RBSymbolAnimator(glyph: glyph, flipsRightToLeft: flipsRightToLeft,
                                    variableValue: variableValue.map(Float.init) ?? .infinity)
        }
        if let animator, let resolutionContext { resolutionContext.updateSymbolAnimator(animator) }
        self.animatorVersion = animator?.version
    }

    func image(at size: CGSize?, imageScale: CGFloat, in context: GraphicsContext) -> ImageTexture? {
        if let glyph {
            return glyph.image(at: size, imageScale: imageScale,
                variableValue: symbol.identity.variableValue, in: context)
        }
        let size = size ?? symbol.viewport.size * symbol.intrinsicScale
        return context.rasterizeImage(size: size, imageScale: imageScale, prefersMask: false) { drawing in
            var image = ImageDrawing(symbol: symbol, shading: .color(.black))
            image.resizingMode = .stretch
            drawing.draw(image, in: CGRect(origin: .zero, size: size))
        }
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        switch (lhs.animator, rhs.animator) {
        case let (.some(left), .some(right)):
            // A resolved value compares the state captured at resolution.
            // Reading mutable presentation properties would change old values.
            return left === right && lhs.animatorVersion == rhs.animatorVersion &&
                lhs.layoutDirection == rhs.layoutDirection && lhs.location == rhs.location
        case (.none, .none):
            return lhs.symbol == rhs.symbol
        default:
            return false
        }
    }
}

final class SymbolGlyph: @unchecked Sendable {
    struct GeometryKey: Hashable {
        var name: String
        var resource: String
        var pointSize: CGFloat
        var scale: CGFloat
        var weight: CGFloat
        var glyphSize: Int
    }

    var geometryKey: GeometryKey {
        GeometryKey(name: symbol.identity.name, resource: symbol.identity.resource, pointSize: pointSize,
                    scale: scale, weight: weight, glyphSize: glyphSize)
    }
    let symbol: ResolvedVectorSymbol
    let scale: CGFloat
    let pointSize: CGFloat
    let weight: CGFloat
    let glyphSize: Int
    let renditionMetrics: SymbolRenditionMetrics?
    let layoutDirection: LayoutDirection?
    let isFlippable: Bool
    private weak var catalog: SymbolAssetCatalog?
    private let cachedImage = Mutex<ImageTexture?>(nil)

    init?(symbol: ResolvedVectorSymbol, key: NamedImage.VectorKey, catalog: SymbolAssetCatalog,
          layoutDirection: LayoutDirection? = nil, isFlippable: Bool = false) {
        var symbol = symbol
        let requestedWeight = Font.Weight(value: key.weight).glyphContinuousWeight
        let selectedWeight: CGFloat
        if let renditions = symbol.renditions {
            guard let selection = renditions.select(weight: Double(requestedWeight), imageScale: key.imageScale),
                  let regular = selection.regular.decodedPaths(), regular.count == symbol.layers.count else { return nil }
            let paths: [Path]
            if let ultra = selection.ultralight, let black = selection.black {
                guard let ultralight = ultra.decodedPaths(), let heavy = black.decodedPaths(),
                      ultralight.count == regular.count, heavy.count == regular.count else { return nil }
                let scalars = SymbolGlyphMutator.scalars(weight: selection.weight, size: selection.size)
                var result: [Path] = []
                for index in regular.indices {
                    guard let mutator = SymbolGlyphMutator(pointSize: renditions.referencePointSize,
                        regular: regular[index], ultralight: ultralight[index], black: heavy[index]) else { return nil }
                    result.append(mutator.path(scalars: scalars, transform: SIMD2(selection.size, 0)))
                }
                paths = result
            } else {
                paths = regular
            }
            let metrics = SymbolRenditionMetrics(referencePointSize: renditions.referencePointSize, selection: selection)
            self.renditionMetrics = metrics
            selectedWeight = CGFloat(selection.weight)
            for index in paths.indices { symbol.layers[index].path = paths[index] }
            symbol.artworkBounds = paths.reduce(CGRect.null) { $0.union($1.boundingRect) }
            symbol.viewport = CGRect(x: 0, y: 0, width: metrics.canvasSize.x, height: metrics.canvasSize.y)
            symbol.intrinsicScale = CGFloat(metrics.pointSizeRatio(key.pointSize))
        } else if key.pointSize.isFinite, key.pointSize >= 0,
           symbol.viewport.height.isFinite, symbol.viewport.height > 0 {
            symbol.intrinsicScale = key.pointSize * 1.2 / symbol.viewport.height
            self.renditionMetrics = nil
            selectedWeight = requestedWeight
        } else {
            self.renditionMetrics = nil
            selectedWeight = requestedWeight
        }
        self.symbol = symbol
        self.scale = key.scale
        self.pointSize = key.pointSize
        self.weight = selectedWeight
        self.glyphSize = key.imageScale.glyphSize
        self.layoutDirection = layoutDirection
        self.isFlippable = isFlippable
        self.catalog = catalog
    }

    func image(at size: CGSize?, imageScale: CGFloat, variableValue: Double?,
               in context: GraphicsContext) -> ImageTexture? {
        guard let queue = context.storage.inputs.resourceCommandQueue else { return nil }
        if let size {
            return rasterize(size: size, imageScale: imageScale, variableValue: variableValue, in: context)
        }
        let resolve = { self.catalog?.image(for: self, variableValue: variableValue, in: context) }
        if variableValue != nil { return resolve() }
        return cachedImage.withLock { cached in
            // Looking up a pending header must not wait for GPU submission.
            if let cached, cached.isReusable(with: queue) {
                return cached
            }
            let image = resolve()
            cached = image
            return image
        }
    }

    func rasterize(size: CGSize, imageScale: CGFloat, variableValue: Double?,
                   in context: GraphicsContext) -> ImageTexture? {
        if renditionMetrics != nil, let catalog {
            return context.rasterizeImage(size: size, imageScale: imageScale, prefersMask: false) { drawing in
                let image = GraphicsImage(glyph: self, variableValue: variableValue, catalog: catalog,
                    location: catalog === SymbolAssetCatalog.system ? .system : .bundle(catalog.bundle))
                var resolved = ImageDrawing(Image.Resolved(image: image, decorative: true))
                resolved.shading = .color(.black)
                resolved.resizingMode = .stretch
                drawing.draw(resolved, in: CGRect(origin: .zero, size: size))
            }
        }
        var symbol = symbol
        symbol.identity.variableValue = variableValue
        return context.rasterizeImage(size: size, imageScale: imageScale, prefersMask: false) { drawing in
            var image = ImageDrawing(symbol: symbol, shading: .color(.black))
            image.resizingMode = .stretch
            drawing.draw(image, in: CGRect(origin: .zero, size: size))
        }
    }
}

final class SymbolAssetCatalog: @unchecked Sendable {
    static let system = SymbolAssetCatalog(bundle: .module, subdirectory: "Symbols")
    let bundle: Bundle
    let subdirectory: String?

    private struct RasterKey: Hashable {
        var name: String
        var resource: String
        var pointSize: CGFloat
        var scale: CGFloat
        var weight: CGFloat
        var glyphSize: Int
        var variableValue: Double?
        var device: ObjectIdentifier
    }

    private final class Key: NSObject {
        let value: RasterKey
        init(_ value: RasterKey) { self.value = value }
        override var hash: Int { value.hashValue }
        override func isEqual(_ object: Any?) -> Bool { (object as? Key)?.value == value }
    }

    private let localObjectCache = NSCache<Key, ImageTexture>()
    private let rasterLock = NSLock()

    init(bundle: Bundle, subdirectory: String? = nil) {
        self.bundle = bundle
        self.subdirectory = subdirectory
        localObjectCache.countLimit = 100
        localObjectCache.evictsObjectsWithDiscardedContent = false
    }

    func glyph(for key: NamedImage.VectorKey) -> SymbolGlyph? {
        let metadata = metadata(name: key.name)
        if let variants = metadata?.directionalVariants {
            // A single authored direction mirrors for the opposite request.
            // A complete pair selects its own artwork and disables mirroring.
            guard (1...2).contains(variants.count),
                  Set(variants.map(\.direction)).count == variants.count,
                  let selected = variants.first(where: { $0.direction.layoutDirection == key.layoutDirection }) ?? variants.first,
                  var symbol = load(name: selected.resource, variableValue: nil),
                  symbol.renditions != nil else { return nil }
            symbol.identity.name = key.name
            return SymbolGlyph(symbol: symbol, key: key, catalog: self,
                layoutDirection: selected.direction.layoutDirection, isFlippable: variants.count == 1)
        }
        guard let symbol = load(name: key.name, variableValue: nil, metadata: metadata) else { return nil }
        return SymbolGlyph(symbol: symbol, key: key, catalog: self)
    }

    func image(for glyph: SymbolGlyph, variableValue: Double?,
               in context: GraphicsContext) -> ImageTexture? {
        // Configured glyphs keep appearance and direction in their lookup key.
        // The same monochrome artwork can still share its raw raster here.
        guard let queue = context.storage.inputs.resourceCommandQueue else { return nil }
        let key = Key(RasterKey(name: glyph.symbol.identity.name, resource: glyph.symbol.identity.resource,
            pointSize: glyph.pointSize, scale: glyph.scale, weight: glyph.weight,
            glyphSize: glyph.glyphSize,
            variableValue: variableValue,
            device: ObjectIdentifier(queue.device as AnyObject)))
        return rasterLock.withLock {
            if let image = localObjectCache.object(forKey: key), image.isReusable(with: queue) {
                return image
            }
            let size = glyph.renditionMetrics?.alignmentRect(pointSize: glyph.pointSize,
                scale: glyph.scale, rounded: true).size ??
                (glyph.symbol.viewport.size * glyph.symbol.intrinsicScale)
            let image = glyph.rasterize(size: size, imageScale: glyph.scale,
                variableValue: variableValue, in: context)
            if let image { localObjectCache.setObject(image, forKey: key) }
            return image
        }
    }

    static func resolve(name: String, variableValue: Double?, bundle: Bundle?) -> ResolvedVectorSymbol? {
        NamedImage.sharedCache.catalog(for: bundle).load(name: name, variableValue: variableValue)
    }

    private func load(name: String, variableValue: Double?) -> ResolvedVectorSymbol? {
        load(name: name, variableValue: variableValue, metadata: metadata(name: name))
    }

    private func load(name: String, variableValue: Double?, metadata: SymbolAssetMetadata?) -> ResolvedVectorSymbol? {
        guard let url = bundle.url(forResource: name, withExtension: "svg", subdirectory: subdirectory),
              let source = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        return SVGSymbolDocument.parse(source,
            identity: .init(name: name, variableValue: variableValue, resource: url.absoluteString),
            metadata: metadata)
    }

    private func metadata(name: String) -> SymbolAssetMetadata? {
        bundle.url(forResource: "\(name).layers", withExtension: "json",
                subdirectory: subdirectory)
            .flatMap { try? Data(contentsOf: $0) }
            .flatMap { try? JSONDecoder().decode(SymbolAssetMetadata.self, from: $0) }
    }
}
