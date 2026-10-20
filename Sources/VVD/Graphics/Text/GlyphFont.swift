//
//  File: GlyphFont.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import Synchronization

// Immutable CPU face. Neither its selected outline input nor its strike keys
// retain a texture font, graphics device or mutable caller configuration.
package final class GlyphFont: @unchecked Sendable {
    package let source: Font.Source
    package let faceIndex: Int
    package let coordinates: [UInt32: CGFloat]
    package let pointSize: CGFloat
    package let dpi: Font.DPI
    package let unitsPerEm: Int
    package let boundingBox: CGRect
    private let face: Font
    private enum OutlineInput {
        case legacy
        case precise(GlyphOutlineSource)
        case invalid
    }
    private let outlineInput: OutlineInput
    private static let identifiers = Atomic<UInt32>(0)
    private let identifier = Mutex<UInt32>(0)

    var cacheIdentifier: UInt32 {
        identifier.withLock {
            if $0 == 0 { $0 = Self.identifiers.wrappingAdd(1, ordering: .relaxed).newValue }
            return $0
        }
    }

    package init?(snapshot font: Font) {
        // Preserve the already loaded bytes even if the original path changes.
        // Reconstruct a plain face so a TextureFont copy cannot retain its GPU.
        guard let copy = font.copy(), let data = copy.fontData,
              let face = Font(data: data, faceIndex: copy.faceIndex) else { return nil }
        let coordinates = copy.variationCoordinates
        if face.variationCoordinates != coordinates,
           !face.setVariationCoordinates(coordinates) { return nil }
        guard let metrics = face.designMetrics, metrics.unitsPerEM > 0,
              let box = face.designBoundingBox else { return nil }
        self.source = copy.source
        self.faceIndex = copy.faceIndex
        self.coordinates = coordinates
        self.pointSize = copy.pointSize
        self.dpi = copy.dpi
        self.unitsPerEm = metrics.unitsPerEM
        self.boundingBox = box
        self.face = face
        do {
            if let source = try face.glyphOutlineSource() { outlineInput = .precise(source) }
            else { outlineInput = .legacy }
        } catch { outlineInput = .invalid }
    }

    deinit {
        let token = identifier.withLock { $0 }
        if token != 0 { GlyphFontCache.shared.removeFont(token) }
    }

    package func idealBounds(at glyph: UInt32) -> CGRect? {
        switch outlineInput {
        case .legacy: face.designGlyphBounds(at: glyph)
        case .invalid: nil
        case .precise(let source): try? source.idealBounds(at: glyph)
        }
    }

    // Return owned table bytes from the retained face, without reopening its
    // original path or exposing the face lock to a consumer.
    package func tableData(for tag: UInt32) -> Data? { face.tableData(for: tag) }

    // Admission includes phase-zero hint metadata, before any bitmap is built.
    package func supportsBitmap(linear: SIMD4<Double>) -> Bool {
        guard case .precise(let source) = outlineInput else { return false }
        if case .unsupported = hintInput(identifier: 0, linear: linear, source: source) {
            return false
        }
        return true
    }

    // Phase coordinates have already been divided by the access quantization.
    // Unsupported metadata remains a failed preparation, distinct from empty.
    package func bitmap(for identifier: UInt32, linear: SIMD4<Double>, phase: SIMD2<Double>,
                        dilation: SIMD2<Double>) -> GlyphOutlineRasterizer.Bitmap? {
        guard case .precise(let source) = outlineInput,
              let outline = try? source.outline(at: identifier & 0xffff) else { return nil }
        let hint: GlyphOutlineRasterizer.Metrics?
        switch hintInput(identifier: identifier, linear: linear, source: source) {
        case .none: hint = nil
        case let .metrics(value): hint = value
        case .unsupported: return nil
        }
        return GlyphOutlineRasterizer.rasterize(
            outline, unitsPerEm: Double(unitsPerEm), linear: linear,
            phase: phase, dilation: dilation, hint: hint)
    }

    private enum HintInput {
        case none
        case metrics(GlyphOutlineRasterizer.Metrics)
        case unsupported
    }

    private func hintInput(identifier: UInt32, linear: SIMD4<Double>,
                           source: GlyphOutlineSource) -> HintInput {
        if identifier & 0xff00_0000 == 0,
           linear.x > 0, linear.x == linear.w, linear.y == 0, linear.z == 0,
           linear.x == linear.x.rounded(.towardZero), (7...18).contains(linear.x) {
            let lowerID = face.glyphIndex(named: "o")
            let upperID = face.glyphIndex(named: "X")
            guard let lower = try? source.idealBounds(at: lowerID),
                  let upper = try? source.idealBounds(at: upperID) else { return .unsupported }
            let lowerTop = Double(lower.maxY)
            let upperTop = Double(upper.maxY)
            if lowerTop != upperTop {
                guard let stem = horizontalStem(format: source.format) else { return .unsupported }
                return .metrics(.init(unitsPerEm: Double(unitsPerEm), lowerTop: lowerTop,
                                      upperTop: upperTop, fontTop: Double(boundingBox.maxY), stem: stem))
            }
        }
        return .none
    }

    private func horizontalStem(format: GlyphOutlineSource.Format) -> Double? {
        switch format {
        case .variableTrueType, .staticTrueType: return 0
        case .cff2:
            // CFF1 operands do not describe selected CFF2 hint metadata.
            return nil
        case .cff1:
            // The admitted default matrix leaves the stem point unchanged.
            // Fixed, primary integer and descriptor conversions stay separate.
            guard let metrics = face.cffMetrics,
                  let fixed = Int32(exactly: (metrics.standardHorizontalStem * 65536).rounded()) else {
                return nil
            }
            let primary = Int16(truncatingIfNeeded: Int32((Double(fixed) / 65536).rounded()))
            return (Double(primary) * 1000 / Double(unitsPerEm)).rounded()
        }
    }
}
