//
//  File: RBCoverage+Glyphs.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation

extension RBCoverage {
    struct Glyphs: RBCoverageValue {
        private let fontReference: Unmanaged<RBGlyphFont>?
        private let storage: UnsafeMutableRawPointer
        private let count: UInt32
        let renderingStyle: UInt32
        let dilationVector: SIMD2<Float>
        var cachedBounds = RBRect.infinite
        var dilation: Float
        var mode: UInt8
        var flags: UInt8

        var font: RBGlyphFont? { fontReference?.takeUnretainedValue() }
        var positions: UnsafeBufferPointer<SIMD2<Float>> {
            .init(start: storage.assumingMemoryBound(to: SIMD2<Float>.self), count: Int(count))
        }
        var glyphs: UnsafeBufferPointer<UInt16> {
            .init(start: storage.advanced(by: Int(count) * 8).assumingMemoryBound(to: UInt16.self),
                  count: Int(count))
        }

        init(font: RBGlyphFont?, glyphs: UnsafeBufferPointer<UInt16>,
             positions: UnsafeBufferPointer<SIMD2<Float>>, renderingStyle: UInt32,
             dilationVector: SIMD2<Float>, mode: UInt8, dilation: Float, flags: UInt8,
             heap: RBHeap.Storage) {
            precondition(glyphs.count == positions.count && glyphs.count <= Int(UInt32.max))
            precondition(renderingStyle == 0 || renderingStyle == 0x43d)
            let count = glyphs.count
            let bytes = heap.withUnsafeMutablePointerToHeader {
                $0.pointee.allocate(byteCount: max(count * 10, 1), alignmentMask: 7)
            }
            let points = bytes.bindMemory(to: SIMD2<Float>.self, capacity: count)
            let ids = bytes.advanced(by: count * 8).bindMemory(to: UInt16.self, capacity: count)
            if count != 0 {
                points.initialize(from: positions.baseAddress!, count: count)
                ids.initialize(from: glyphs.baseAddress!, count: count)
            }
            self.storage = bytes
            self.count = UInt32(count)
            if let font { heap.ownResource(font) }
            fontReference = font.map(Unmanaged.passUnretained)
            self.renderingStyle = renderingStyle
            self.dilationVector = dilationVector
            self.mode = mode
            self.dilation = dilation
            self.flags = flags
        }

        mutating func glyphBounds(start: Int = 0, count: Int = .max) -> RBRect {
            precondition(start >= 0 && count >= 0)
            guard start < glyphs.count, count > 0, font != nil else { return RBRect(.zero) }
            let length = min(count, glyphs.count - start)
            let full = start == 0 && length == glyphs.count
            if full, abs(cachedBounds.size.x) < Float.greatestFiniteMagnitude,
               abs(cachedBounds.size.y) < Float.greatestFiniteMagnitude { return cachedBounds }
            let bounds = RBGlyphBoundsCache.shared.fetch(font: font,
                glyphs: UnsafeBufferPointer(rebasing: glyphs[start..<(start + length)]),
                positions: UnsafeBufferPointer(rebasing: positions[start..<(start + length)]))
            if full { cachedBounds = bounds }
            return bounds
        }

        // Splitting a run into animated glyphs disables subpixel quantization.
        // Both forms keep the source dilation, only a quantized run needs
        // the additional pixel of padding.
        static func fontDilationParameters(
            renderingStyle: UInt32,
            vector: SIMD2<Float>,
            scale: Float
        ) -> SIMD2<Float> {
            guard renderingStyle == 0x43d || renderingStyle == 0x435 else { return .zero }
            let amount = (vector * Float(0.3)) * scale
            return SIMD2(fminf(amount.x, 0.3), fminf(amount.y, 0.3))
        }

        mutating func bounds(transform: CGAffineTransform, flags: RBDisplayList.BoundsFlags) -> RBRect {
            guard !glyphs.isEmpty, font != nil else { return RBRect(.zero) }
            var bounds = glyphBounds().applying(transform)
            if bounds.size.x == 0 || bounds.size.y == 0 { return RBRect(.zero) }
            let scale = RBAffineTransform(transform).scale()
            let margin: SIMD2<Float>
            if mode <= 2 {
                let bounded = Self.fontDilationParameters(
                    renderingStyle: renderingStyle,
                    vector: dilationVector,
                    scale: scale
                )
                let padding: Float = renderingStyle & 8 != 0 && flags.rawValue & 2 == 0 ? 1 : 0
                margin = SIMD2(bounded.x + padding, (bounded.y + bounded.y) + padding)
            } else {
                margin = SIMD2(repeating: fmaxf(dilation, 0) * scale)
            }
            bounds.outset(by: SIMD2(fmaxf(margin.x, 0), fmaxf(margin.y, 0)))
            return bounds
        }

        func minScale(transform: CGAffineTransform) -> Float { 0 }

        func copy(in heap: RBHeap.Storage) -> Self {
            var copy = Self(font: font, glyphs: glyphs, positions: positions,
                renderingStyle: renderingStyle, dilationVector: dilationVector,
                mode: mode, dilation: dilation, flags: flags, heap: heap)
            copy.cachedBounds = cachedBounds
            return copy
        }
    }
}
