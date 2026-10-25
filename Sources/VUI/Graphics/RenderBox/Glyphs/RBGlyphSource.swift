//
//  File: RBGlyphSource.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation

// Backend-neutral text input before ready texture/vertex batch extraction.
// This adapter is consumed by the recorded Glyph Item factory.
struct RBGlyphSource {
    let font: RBGlyphFont
    let glyphs: [UInt16]
    let positions: [SIMD2<Float>]
    let transform: CGAffineTransform
    let dilationVector: SIMD2<Float>
    let shouldDrawBitmapRuns: Bool

    init(font: RBGlyphFont, glyphs: [UInt16], positions: [SIMD2<Float>],
         transform: CGAffineTransform, dilationVector: SIMD2<Float>, shouldDrawBitmapRuns: Bool) {
        self.font = font
        self.glyphs = glyphs
        self.positions = positions
        self.transform = transform
        self.dilationVector = dilationVector
        self.shouldDrawBitmapRuns = shouldDrawBitmapRuns
    }

    func makeCoverage(in heap: RBHeap.Storage) -> RBCoverage.Glyphs {
        glyphs.withUnsafeBufferPointer { ids in
            positions.withUnsafeBufferPointer { points in
                RBCoverage.Glyphs(font: font, glyphs: ids, positions: points,
                    renderingStyle: 0x43d, dilationVector: dilationVector,
                    mode: 0, dilation: 0, flags: shouldDrawBitmapRuns ? 1 : 0, heap: heap)
            }
        }
    }
}
