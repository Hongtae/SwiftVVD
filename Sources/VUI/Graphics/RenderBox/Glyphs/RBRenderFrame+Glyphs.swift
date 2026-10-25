//
//  File: RBRenderFrame+Glyphs.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import VVD

extension RBRenderFrame {
    func glyphBitmapRegion(_ bitmap: GlyphBitmap,
                           using arena: RenderUploadBufferArena) -> RBBufferRegion? {
        precondition(arena.frame === self)
        let width = Int(bitmap.info.width)
        let height = Int(bitmap.info.rows)
        guard width != 0 && height != 0 else { return nil }
        if let region = cachedRegion(type: .glyphBitmap, identifier: bitmap.generation) {
            return region
        }
        guard let region = arena.allocate(length: width * height, alignment: 1) else { return nil }
        let destination = region.resource.contents.advanced(by: region.offset)
        bitmap.bytes.withUnsafeBytes { source in
            for row in 0..<height {
                destination.advanced(by: row * width).copyMemory(
                    from: source.baseAddress!.advanced(by: row * bitmap.pitch), byteCount: width)
            }
        }
        region.buffer.flush()
        setCachedRegion(region, type: .glyphBitmap, identifier: bitmap.generation)
        return region
    }
}
