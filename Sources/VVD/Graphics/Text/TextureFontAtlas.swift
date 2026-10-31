//
//  File: TextureFontAtlas.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation

// All access is serialized by the owning TextureFont's face lock.
final class TextureFontAtlas {
    private typealias GlyphData = TextureFont.GlyphData
    private typealias SizeMetrics = Font.SizeMetrics
    private typealias BitmapPixelMode = Font.BitmapPixelMode

    private struct GlyphTextureAtlas {
        let texture: Texture
        var filledVertical: Int
        var currentLineWidth: Int
        var currentLineMaxHeight: Int
    }

    private enum GlyphAtlasKind: Hashable {
        case gray
        case bgra

        init(pixelMode: BitmapPixelMode) {
            switch pixelMode {
            case .gray: self = .gray
            case .bgra: self = .bgra
            }
        }

        var pixelFormat: PixelFormat {
            switch self {
            case .gray: .r8Unorm
            case .bgra: .bgra8Unorm
            }
        }
    }

    private var glyphMap: [UInt32: GlyphData] = [:]
    private var textures: [GlyphAtlasKind: [GlyphTextureAtlas]] = [:]
    private var numGlyphsLoaded: Int = 0

    private let deviceContext: GraphicsDeviceContext

    init(deviceContext: GraphicsDeviceContext) {
        self.deviceContext = deviceContext
    }

    func clear() {
        glyphMap.removeAll()
        textures.removeAll()
        numGlyphsLoaded = 0
    }

    func glyphData(
        at index: UInt32,
        font: Font,
        using lockedFace: Font.LockedFace,
        boldStrength: CGFloat,
        outlineThickness: CGFloat
    ) -> TextureFont.GlyphData? {
        if let cachedData = self.glyphMap[index] {
            return cachedData
        }

        guard let bitmap = font.loadGlyphBitmap(
            at: index,
            embolden: boldStrength,
            outline: outlineThickness,
            using: lockedFace
        ) else { return nil }

        var frame: CGRect = .zero
        let info = bitmap.bitmapInfo
        let metrics = bitmap.glyphMetrics
        do {
            let texture = try self.cacheGlyphTexture(
                width: info.width,
                height: info.rows,
                data: bitmap.data,
                metrics: bitmap.sizeMetrics,
                pixelMode: info.pixelMode,
                glyphCount: font.numGlyphs,
                frame: &frame
            )
            let glyph = GlyphData(
                texture: texture,
                offset: CGPoint(x: info.left, y: info.top),
                advance: metrics.advance,
                frame: frame,
                ascender: metrics.ascender,
                descender: metrics.descender
            )
            self.glyphMap[index] = glyph
            return glyph
        } catch {
            Log.error("Failed to cache glyph \(index): \(error)")
        }
        return nil
    }

    private func cacheGlyphTexture(width: UInt32,
                                   height: UInt32,
                                   data: UnsafePointer<UInt8>?,
                                   metrics: SizeMetrics,
                                   pixelMode: BitmapPixelMode,
                                   glyphCount: Int,
                                   frame: inout CGRect) throws(CommandBufferError) -> Texture? {
        // keep padding between each glyphs.
        if width == 0 || height == 0 {
            frame = .zero
            return nil
        }
        guard let data else {
            throw .invalidResource(message: "Glyph bitmap has no pixel data.")
        }
        let width = Int(width)
        let height = Int(height)
        let atlasKind = GlyphAtlasKind(pixelMode: pixelMode)
        let pixelFormat = atlasKind.pixelFormat
        let bytesPerPixel = pixelFormat.bytesPerPixel

        let device = deviceContext.device
        guard let queue = deviceContext.copyQueue() else {
            throw .submissionFailed(message: "Unable to create a glyph upload queue.")
        }
        var texture: Texture? = nil
        // Preserve a concrete submission error until this cache operation throws.
        var uploadError: CommandBufferError?

        let updateTexture = { (queue: CommandQueue, texture: Texture, rect: CGRect, data: UnsafePointer<UInt8>) -> Bool in
            let x = Int(rect.minX.rounded())
            let y = Int(rect.minY.rounded())
            let width = Int(rect.width.rounded())
            let height = Int(rect.height.rounded())

            let bufferLength = width * height * bytesPerPixel

            let device = queue.device
            if let stagingBuffer = device.makeBuffer(length: bufferLength, storageMode: .shared, cpuCacheMode: .writeCombined),
               let buff = stagingBuffer.contents() {
                let rowBytes = width * bytesPerPixel

                for i in 0..<height {
                    let src = data.advanced(by: i * rowBytes)
                    let dst = buff.advanced(by: i * rowBytes)

                    dst.copyMemory(from: src, byteCount: rowBytes)
                }
                stagingBuffer.flush()

                guard let cb = queue.makeCommandBuffer(),
                      let encoder = cb.makeCopyCommandEncoder() else { return false }
                encoder.copy(from: stagingBuffer,
                             sourceOffset: BufferImageOrigin(offset: 0, imageWidth: width, imageHeight: height),
                             to: texture,
                             destinationOffset: TextureOrigin(layer: 0, level: 0, x: x, y: y, z: 0),
                             size: TextureSize(width: width, height: height, depth: 1))
                encoder.endEncoding()
                do {
                    try cb.commit()
                    return true
                } catch {
                    uploadError = error as? CommandBufferError
                    return false
                }
            }
            return false
        }

        let haveEnoughSpace = { (atlas: GlyphTextureAtlas, width: Int, height: Int) -> Bool in
            let texWidth = atlas.texture.width
            let texHeight = atlas.texture.height

            if texWidth < width || texHeight < (atlas.filledVertical + height) {
                return false
            }

            if texWidth < (atlas.currentLineWidth + width) {
                if texHeight < (atlas.filledVertical + atlas.currentLineMaxHeight + height) {
                    // not enough space.
                    return false
                }
            }
            return true
        }

        let leftMargin: Int = 1
        let rightMargin: Int = 1
        let topMargin: Int = 1
        let bottomMargin: Int = 1
        let hPadding = leftMargin + rightMargin
        let vPadding = topMargin + bottomMargin

        var createNewTexture = true
        var textures = self.textures[atlasKind] ?? []

        for i in 0..<textures.count {
            var gta: GlyphTextureAtlas = textures[i]
            if haveEnoughSpace(gta, width + hPadding, height + vPadding) {
                if (gta.currentLineWidth + width + leftMargin + rightMargin) > gta.texture.width {
                    // move to next line!
                    assert(gta.currentLineMaxHeight > 0)
                    gta.filledVertical += gta.currentLineMaxHeight
                    gta.currentLineWidth = 0
                    gta.currentLineMaxHeight = 0
                }
                frame = CGRect(x: gta.currentLineWidth + leftMargin,
                               y: gta.filledVertical + topMargin,
                               width: width,
                               height: height)
                guard updateTexture(queue, gta.texture, frame, data) else {
                    throw uploadError ?? .submissionFailed(message: "Unable to upload a glyph to the texture atlas.")
                }

                gta.currentLineWidth += width + hPadding
                if (height + vPadding > gta.currentLineMaxHeight) {
                    gta.currentLineMaxHeight = height + vPadding
                }
                textures[i] = gta  // update
                texture = gta.texture
                createNewTexture = false
                break
            }
        }
        if createNewTexture {
            // create new texture.
            let glyphWidth = Int(ceil(metrics.maxAdvance)) + hPadding
            let glyphHeight = Int(ceil(metrics.height)) + vPadding
            let glyphsToLoad = glyphCount - self.numGlyphsLoaded
            assert(glyphsToLoad > 0)

            let desiredArea: Int = glyphWidth * glyphHeight * glyphsToLoad
            // let maxTextureSize:Int = 4096
            let maxTextureSize:Int = 1024
            let minTextureSize = { (minReq: Int) -> Int in
                assert(maxTextureSize > minReq)
                var size = 32
                while (size < maxTextureSize && size < minReq) {
                    size = size * 2
                }
                return size
            } (max(glyphWidth, glyphHeight))

            var desiredWidth = minTextureSize
            var desiredHeight = minTextureSize
            while (desiredWidth * desiredHeight) < desiredArea {
                if desiredWidth > desiredHeight {
                    desiredHeight = desiredHeight << 1
                } else if desiredHeight > desiredWidth {
                    desiredWidth = desiredWidth << 1
                } else if desiredWidth < maxTextureSize {
                    desiredWidth = desiredWidth << 1
                } else if desiredHeight < maxTextureSize {
                    desiredHeight = desiredHeight << 1
                } else { break }
            }
            Log.info("Create new \(pixelFormat) texture atlas with resolution: \(desiredWidth) x \(desiredHeight)")

            // create texture object..
            let desc = TextureDescriptor(textureType: .type2D,
                                         pixelFormat: pixelFormat,
                                         width: desiredWidth,
                                         height: desiredHeight,
                                         depth: 1,
                                         mipmapLevels: 1,
                                         sampleCount: 1,
                                         arrayLength: 1,
                                         usage: [.copyDestination, .sampled])
            texture = device.makeTexture(descriptor: desc)

            if let texture = texture {
                let initialized = Array<UInt8>(repeating: 0, count: desc.width * desc.height * bytesPerPixel).withUnsafeBytes {
                    let ptr = $0.baseAddress!.assumingMemoryBound(to: UInt8.self)
                    return updateTexture(queue,
                                         texture,
                                         CGRect(x: 0, y: 0, width: desc.width, height: desc.height),
                                         ptr)
                }
                guard initialized else {
                    throw uploadError ?? .submissionFailed(message: "Unable to initialize the glyph texture atlas.")
                }

                frame = CGRect(x: CGFloat(leftMargin),
                               y: CGFloat(topMargin),
                               width: CGFloat(width),
                               height: CGFloat(height))
                guard updateTexture(queue, texture, frame, data) else {
                    throw uploadError ?? .submissionFailed(message: "Unable to upload a glyph to the texture atlas.")
                }

                let gta = GlyphTextureAtlas(
                    texture: texture,
                    filledVertical: 0,
                    currentLineWidth: width + hPadding,
                    currentLineMaxHeight: height + vPadding)
                textures.append(gta)
            } else {
                throw .submissionFailed(message: "Failed to create glyph texture atlas with resolution: \(desc.width)x\(desc.height).")
            }
        }
        assert(texture != nil)
        // Publish space usage only after every required upload is accepted.
        self.textures[atlasKind] = textures
        self.numGlyphsLoaded += 1
        return texture
    }
}
