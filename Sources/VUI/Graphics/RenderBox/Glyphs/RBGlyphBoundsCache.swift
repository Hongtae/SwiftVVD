//
//  File: RBGlyphBoundsCache.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import Synchronization

final class RBGlyphBoundsCache: Sendable {
    static let shared = RBGlyphBoundsCache()

    private struct Entry: Sendable {
        var key: RBGlyphFont.Key?
        var glyph: UInt16 = 0
        var rect = RBRect(.zero)
    }
    private struct Bucket: Sendable {
        var entries: InlineArray<4, Entry> = .init(repeating: Entry())
        var cursor: UInt8 = 0
    }
    private let buckets = Mutex<InlineArray<256, Bucket>>(.init(repeating: Bucket()))

    func fetch(font: RBGlyphFont?, glyphs: UnsafeBufferPointer<UInt16>,
               positions: UnsafeBufferPointer<SIMD2<Float>>) -> RBRect {
        precondition(glyphs.count == positions.count)
        guard let font, !glyphs.isEmpty else { return RBRect(.zero) }
        var lower = SIMD2<Float>(repeating: .greatestFiniteMagnitude)
        var upper = SIMD2<Float>(repeating: -.greatestFiniteMagnitude)
        var found = false
        func include(_ rect: RBRect, at index: Int) {
            let origin = positions[index] + rect.origin
            let end = origin + rect.size
            lower = SIMD2(fminf(lower.x, origin.x), fminf(lower.y, origin.y))
            upper = SIMD2(fmaxf(upper.x, end.x), fmaxf(upper.y, end.y))
            found = true
        }
        var missing: [Int] = []
        buckets.withLock { table in
            for index in glyphs.indices {
                let glyph = glyphs[index]
                let bucket = Int(glyph & 255)
                var hit = false
                for way in 0..<4 {
                    let entry = table[bucket].entries[way]
                    if entry.glyph == glyph, entry.key?.matches(font) == true {
                        include(entry.rect, at: index)
                        hit = true
                        break
                    }
                }
                if !hit { missing.append(index) }
            }
        }
        // Font queries are outside the table lock. Repeated missing glyphs in
        // this batch are separate inputs to the metric provider and insertion.
        if !missing.isEmpty {
            let metrics = font.metrics(for: missing.map { glyphs[$0] })
            let key = font.key
            buckets.withLock { table in
                for (offset, index) in missing.enumerated() {
                    let glyph = glyphs[index]
                    let bucket = Int(glyph & 255)
                    let way = Int(table[bucket].cursor & 3)
                    table[bucket].cursor &+= 1
                    table[bucket].entries[way] = Entry(key: key, glyph: glyph, rect: metrics[offset])
                    include(metrics[offset], at: index)
                }
            }
        }
        return found ? RBRect(lower: lower, upper: upper) : RBRect(.zero)
    }
}
