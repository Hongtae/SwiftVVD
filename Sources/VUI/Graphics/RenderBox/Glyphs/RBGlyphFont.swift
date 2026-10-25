//
//  File: RBGlyphFont.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import Synchronization
import VVD

// Immutable CPU font input. The private face is independent of a caller's
// mutable size/variation state and does not acquire a texture font's Device.
final class RBGlyphFont: @unchecked Sendable {
    struct Input {
        let font: RBGlyphFont
        let pixelsPerEm: SIMD2<Double>
        var shouldDrawBitmapRuns: Bool?
    }

    // The selected Typeface owns this adapter. Recorded Glyphs receive only
    // the resulting CPU font, never this provider or its texture-font input.
    final class Provider {
        private enum State { case empty, prepared(Input?) }
        private let state = Mutex<State>(.empty)
        private let font: VVD.Font
        private let scale: CGFloat
        private let descriptor: SelectedFont.Descriptor?

        init(font: VVD.Font, scale: CGFloat, descriptor: SelectedFont.Descriptor?) {
            self.font = font
            self.scale = scale
            self.descriptor = descriptor
        }

        var value: Input? {
            state.withLock { value in
                if case let .prepared(input) = value { return input }
                var input = RBGlyphFont.snapshot(font: font, scale: scale)
                if let descriptor, let backend = input?.font.backend {
                    input?.shouldDrawBitmapRuns = FontBitmapRuns.classify(
                        backend, postScriptName: descriptor.postScriptName,
                        construction: descriptor.construction)
                }
                value = .prepared(input)
                return input
            }
        }
    }

    struct Key: Sendable {
        weak var source: VVD.Font.Source?
        let faceIndex: Int
        let coordinates: [UInt32: CGFloat]

        func matches(_ font: RBGlyphFont) -> Bool {
            source != nil && source === font.source && faceIndex == font.faceIndex &&
                coordinates == font.coordinates
        }
    }

    let backend: GlyphFont
    private var source: VVD.Font.Source { backend.source }
    private var faceIndex: Int { backend.faceIndex }
    private var coordinates: [UInt32: CGFloat] { backend.coordinates }
    private let fallback: RBRect
    private let reciprocalUnits: Float

    var key: Key { Key(source: source, faceIndex: faceIndex, coordinates: coordinates) }

    static func snapshot(font: VVD.Font, scale: CGFloat) -> Input? {
        guard let backend = GlyphFont(snapshot: font) else { return nil }
        let dpi = backend.dpi
        let pixels = SIMD2(Double(backend.pointSize * CGFloat(dpi.x) / 72 * scale),
                           Double(backend.pointSize * CGFloat(dpi.y) / 72 * scale))
        guard pixels.x.isFinite, pixels.y.isFinite, pixels.x > 0, pixels.y > 0 else { return nil }
        return Input(font: RBGlyphFont(backend: backend), pixelsPerEm: pixels)
    }

    private init(backend: GlyphFont) {
        self.backend = backend
        self.fallback = RBRect(backend.boundingBox)
        self.reciprocalUnits = RBFloatMath.reciprocal(Float(backend.unitsPerEm))
    }

    func metrics(for glyphs: [UInt16]) -> [RBRect] {
        let boxes = glyphs.map { backend.idealBounds(at: UInt32($0)).map(RBRect.init) }
        let complete = boxes.allSatisfy { $0 != nil }
        return boxes.map { box in
            let rect = complete ? box! : fallback
            return RBRect(origin: rect.origin * reciprocalUnits, size: rect.size * reciprocalUnits)
        }
    }

    func bitmap(for identifier: UInt32, linear: SIMD4<Double>, phase: SIMD2<Double>,
                dilation: SIMD2<Double>) -> GlyphOutlineRasterizer.Bitmap? {
        backend.bitmap(for: identifier, linear: linear, phase: phase, dilation: dilation)
    }
}
