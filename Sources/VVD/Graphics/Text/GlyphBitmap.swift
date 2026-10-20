//
//  File: GlyphBitmap.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Synchronization

package final class GlyphBitmap: Sendable {
    private static let generations = Atomic<UInt32>(0)
    package let generation: UInt32
    package let identifier: UInt32
    package let style: UInt32
    package let info: Font.BitmapInfo
    package let pitch: Int
    package let bytes: [UInt8]

    var cacheSize: UInt64 { 48 + UInt64(pitch) * UInt64(info.rows) }

    init(identifier: UInt32, style: UInt32, raster: GlyphOutlineRasterizer.Bitmap) {
        self.generation = Self.generations.wrappingAdd(1, ordering: .relaxed).newValue
        self.identifier = identifier
        self.style = style
        self.info = raster.info
        let width = Int(raster.info.width)
        let rows = Int(raster.info.rows)
        let pitch = (width + 15) & ~15
        self.pitch = pitch
        precondition(raster.bytes.count == width * rows)
        var bytes = [UInt8](repeating: 0, count: pitch * rows)
        for row in 0..<rows {
            bytes.replaceSubrange(row * pitch..<row * pitch + width,
                                  with: raster.bytes[row * width..<(row + 1) * width])
        }
        self.bytes = bytes
    }
}
