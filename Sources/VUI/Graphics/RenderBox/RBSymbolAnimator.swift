//
//  File: RBSymbolAnimator.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import Synchronization

final class RBSymbolAnimator {
    private let animator: Mutex<RBSymbol.Animator>

    init(glyph: SymbolGlyph, flipsRightToLeft: Bool, variableValue: Float = .infinity) {
        animator = Mutex(RBSymbol.Animator(glyph: glyph, flipsRightToLeft: flipsRightToLeft,
                                           variableValue: variableValue))
    }

    var alignmentRect: CGRect { animator.withLock { $0.model.glyphInfo.alignmentRect } }
    var unroundedAlignmentRect: CGRect { animator.withLock { $0.model.glyphInfo.unroundedAlignmentRect } }
    var flipsRightToLeft: Bool { animator.withLock { $0.model.flipsRightToLeft } }
    var renderingMode: UInt32 { animator.withLock { $0.model.renderingMode } }
    var renderingOptions: UInt8 { animator.withLock { $0.model.renderingOptions } }
    var version: UInt32 { animator.withLock { $0.version } }
    var variableValue: Float { animator.withLock { $0.variableValue } }
    var styleMask: UInt32 { animator.withLock { $0.model.glyphInfo.styleMask } }
    var presentation: RBSymbol.Presentation { animator.withLock { RBSymbol.Presentation(animator: $0) } }

    func setRenderingMode(_ value: UInt32) { animator.withLock { $0.setRenderingMode(value) } }
    func setRenderingOptions(_ value: UInt32) { animator.withLock { $0.setRenderingOptions(value) } }
    func setVariableValue(_ value: Float) { animator.withLock { $0.setVariableValue(value) } }
    func setGlyph(_ value: SymbolGlyph) { animator.withLock { $0.setGlyph(value) } }
    func setFlipsRightToLeft(_ value: Bool) { animator.withLock { $0.setFlipsRightToLeft(value) } }
}

enum RBSymbol {
    final class Animator {
        private(set) var model: Model
        private(set) var variableValue: Float
        private(set) var version: UInt32 = 0

        init(glyph: SymbolGlyph, flipsRightToLeft: Bool, variableValue: Float) {
            self.variableValue = variableValue
            model = Model(glyph: glyph, renderingMode: 0, flipsRightToLeft: flipsRightToLeft,
                          variableValue: variableValue)
        }

        private func makeModelUnique() {
            if !isKnownUniquelyReferenced(&model) { model = Model(copying: model) }
        }

        func setRenderingMode(_ value: UInt32) {
            guard model.renderingMode != value else { return }
            makeModelUnique()
            model.setRenderingMode(value, variableValue: variableValue)
            version &+= 1
        }

        func setRenderingOptions(_ value: UInt32) {
            guard UInt32(model.renderingOptions) != value else { return }
            makeModelUnique()
            model.renderingOptions = UInt8(truncatingIfNeeded: value)
            model.valueIndex = model.glyphValueIndex(variableValue)
            version &+= 1
        }

        func setVariableValue(_ value: Float) {
            guard variableValue != value else { return }
            variableValue = value
            let index = model.glyphValueIndex(value)
            guard model.valueIndex != index else { return }
            makeModelUnique()
            model.valueIndex = index
            version &+= 1
        }

        func setGlyph(_ value: SymbolGlyph) {
            guard model.glyph !== value else { return }
            makeModelUnique()
            model.glyph = value
            model.invalidateGlyph(variableValue: variableValue)
            version &+= 1
        }

        func setFlipsRightToLeft(_ value: Bool) {
            guard model.flipsRightToLeft != value else { return }
            makeModelUnique()
            model.flipsRightToLeft = value
            model.invalidateGlyph(variableValue: variableValue)
            version &+= 1
        }
    }

    final class Model {
        fileprivate(set) var glyph: SymbolGlyph
        private(set) var renderingMode: UInt32
        fileprivate(set) var flipsRightToLeft: Bool
        var renderingOptions: UInt8 = 0
        var valueIndex: Float = .nan
        private(set) var glyphVersion: UInt32 = 0
        private let alphas: SIMD4<UInt8> = SIMD4(255, 127, 63, 46)
        private let cachedGlyphInfo = Mutex<Glyph?>(nil)

        init(glyph: SymbolGlyph, renderingMode: UInt32, flipsRightToLeft: Bool,
             variableValue: Float = .infinity) {
            self.glyph = glyph
            self.renderingMode = renderingMode
            self.flipsRightToLeft = flipsRightToLeft
            self.valueIndex = glyphValueIndex(variableValue)
        }

        init(copying other: Model) {
            glyph = other.glyph
            renderingMode = other.renderingMode
            flipsRightToLeft = other.flipsRightToLeft
            renderingOptions = other.renderingOptions
            valueIndex = other.valueIndex
            glyphVersion = other.glyphVersion
            // Each model owns its reference to the shared geometry cache.
            // A copy acquires that reference lazily rather than copying the slot.
        }

        func setRenderingMode(_ value: UInt32, variableValue: Float) {
            guard renderingMode != value else { return }
            renderingMode = value
            invalidateGlyph(variableValue: variableValue)
        }

        fileprivate func invalidateGlyph(variableValue: Float) {
            glyphVersion &+= 1
            cachedGlyphInfo.withLock { cached in
                if let cached { GlyphCache.shared.unref(cached) }
                cached = nil
            }
            valueIndex = glyphValueIndex(variableValue)
        }

        func alpha(_ index: Int) -> Float {
            Float(alphas[min(index, 3)]) * (Float(1) / 255)
        }

        func glyphValueIndex(_ value: Float) -> Float {
            guard value.isFinite else { return .nan }
            var index: UInt32 = 0
            for layer in glyphInfo.layers where layer.valueIndex != .max && layer.valueIndex > index {
                let threshold = layer.valueThreshold
                if threshold.isFinite && (threshold > 0 ? value >= threshold : value > threshold) {
                    index = layer.valueIndex
                }
            }
            return Float(index)
        }

        var glyphInfo: Glyph {
            cachedGlyphInfo.withLock { value in
                if let value { return value }
                let info = GlyphCache.shared.ref(glyph: glyph, renderingMode: renderingMode,
                                                 flipsRightToLeft: flipsRightToLeft)
                value = info
                return info
            }
        }

        deinit {
            cachedGlyphInfo.withLock { value in
                if let value { GlyphCache.shared.unref(value) }
            }
        }
    }

    final class Glyph: @unchecked Sendable {
        struct Layer {
            let catalogLayer: ResolvedVectorSymbol.Layer
            let valueThreshold: Float
            let valueIndex: UInt32
            let style: UInt32
            let alphaIndex: Int

            var styleColorIndex: Int? {
                if style == 0 { return 0 }
                return (5...8).contains(style) ? Int(style - 4) : nil
            }
        }

        let key: GlyphCache.Key
        let catalogGlyph: SymbolGlyph
        let alignmentRect: CGRect
        let unroundedAlignmentRect: CGRect
        let layers: [Layer]
        let renderingMode: UInt32
        var styleMask: UInt32 { layers.reduce(0) { $0 | (1 << $1.style) } }

        init(key: GlyphCache.Key, glyph: SymbolGlyph) {
            self.key = key
            self.catalogGlyph = glyph
            var mode = key.renderingMode == 0 ? glyph.symbol.preferredRenderingMode : key.renderingMode
            let sourceLayers: [ResolvedVectorSymbol.Layer]
            if let family = glyph.symbol.renderingLayers[mode], !family.isEmpty {
                sourceLayers = family
            } else {
                mode = 1
                sourceLayers = glyph.symbol.renderingLayers[1] ?? glyph.symbol.layers
            }
            self.renderingMode = mode
            let thresholds = Set(sourceLayers.map(\.valueThreshold).filter(\.isFinite)).sorted()
            let indices = Dictionary(uniqueKeysWithValues: thresholds.enumerated().map { ($1, UInt32($0+1)) })
            self.layers = sourceLayers.map { layer in
                let style: UInt32
                if mode == 2, layer.color != nil { style = 9 }
                else if mode == 4, layer.hierarchyLevel > 0 { style = UInt32(min(layer.hierarchyLevel, 4)) + 4 }
                else { style = 0 }
                return Layer(catalogLayer: layer, valueThreshold: layer.valueThreshold,
                    valueIndex: indices[layer.valueThreshold] ?? .max, style: style,
                    alphaIndex: mode == 3 ? layer.hierarchyLevel & 255 : 0)
            }
            guard let metrics = glyph.renditionMetrics else {
                preconditionFailure("A configured rendering glyph requires rendition metrics.")
            }
            let rect = metrics.alignmentRect(pointSize: glyph.pointSize, scale: glyph.scale, rounded: false)
            var values = SIMD4(Float(rect.minX), Float(rect.minY), Float(rect.width), Float(rect.height))
            if key.flipsRightToLeft {
                let content = metrics.contentBounds(pointSize: glyph.pointSize, scale: glyph.scale, rounded: false)
                values.x = Float(Double(content.width) - Double(values.x + values.z))
            }
            self.unroundedAlignmentRect = Self.rectangle(values)
            let scale = Float(glyph.scale)
            let inverse = 1 / scale
            values *= scale
            values = SIMD4(values.x.rounded(), values.y.rounded(),
                           values.z.rounded(.up), values.w.rounded(.up)) * inverse
            self.alignmentRect = Self.rectangle(values)
        }

        private static func rectangle(_ values: SIMD4<Float>) -> CGRect {
            guard values.z != 0, values.w != 0 else { return .null }
            return CGRect(x: Double(values.x), y: Double(values.y),
                          width: Double(values.z), height: Double(values.w))
        }
    }

    final class GlyphCache: @unchecked Sendable {
        static let shared = GlyphCache()

        struct Key: Hashable {
            var glyph: SymbolGlyph.GeometryKey
            var renderingMode: UInt32
            var flipsRightToLeft: Bool
        }

        private struct Entry {
            var glyph: Glyph
            var references: Int
        }

        private let entries = Mutex<[Key: Entry]>([:])

        func ref(glyph: SymbolGlyph, renderingMode: UInt32, flipsRightToLeft: Bool) -> Glyph {
            let key = Key(glyph: glyph.geometryKey, renderingMode: renderingMode,
                          flipsRightToLeft: flipsRightToLeft)
            return entries.withLock { entries in
                if var entry = entries[key] {
                    entry.references += 1
                    entries[key] = entry
                    return entry.glyph
                }
                let value = Glyph(key: key, glyph: glyph)
                entries[key] = Entry(glyph: value, references: 1)
                return value
            }
        }

        func unref(_ glyph: Glyph) {
            entries.withLock { entries in
                guard var entry = entries[glyph.key], entry.glyph === glyph else {
                    preconditionFailure("Unbalanced rendering glyph reference.")
                }
                entry.references -= 1
                if entry.references == 0 { entries.removeValue(forKey: glyph.key) }
                else { entries[glyph.key] = entry }
            }
        }
    }
}
