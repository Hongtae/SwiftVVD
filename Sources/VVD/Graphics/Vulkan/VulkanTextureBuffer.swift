//
//  File: VulkanTextureBuffer.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#if ENABLE_VULKAN
import Synchronization
import Vulkan

final class VulkanTextureBuffer: VulkanBufferView, TextureBuffer, @unchecked Sendable {
    private let contentRevision = Mutex(TextureRevision(textureID: TextureID()))
    let pixelFormat: PixelFormat
    let width: Int
    let height: Int
    let bytesPerRow: Int

    var revision: TextureRevision { contentRevision.withLock { $0 } }

    func markContentChanged() {
        contentRevision.withLock { $0 = $0.nextRevision() }
    }

    init(buffer: VulkanBuffer, pixelFormat: PixelFormat, width: Int, height: Int,
         bytesPerRow: Int) {
        self.pixelFormat = pixelFormat
        self.width = width
        self.height = height
        self.bytesPerRow = bytesPerRow
        super.init(buffer: buffer, storageMode: .shared, cpuCacheMode: .writeCombined,
                   sampledTextureSource: true)
    }

    func makeTexture() -> Texture? {
        guard setPurgeableState(.keepCurrent) == .nonVolatile else { return nil }
        return VulkanBufferTextureView(source: self, pixelFormat: pixelFormat)
    }
}

extension VulkanGraphicsDevice {
    func makeTextureBuffer(pixelFormat: PixelFormat, width: Int, height: Int) -> TextureBuffer? {
        guard width <= properties.limits.maxImageDimension2D,
              height <= properties.limits.maxImageDimension2D,
              let alignment = Int(exactly: properties.limits.optimalBufferCopyRowPitchAlignment),
              let layout = VulkanTextureBuffer.layout(pixelFormat: pixelFormat,
                width: width, height: height, alignment: max(alignment, pixelFormat.bytesPerPixel)),
              layout.row <= Int32.max,
              VulkanBufferTextureView.supports(pixelFormat: pixelFormat, device: self),
              let buffer = makeBufferBacking(length: layout.length, storageMode: .shared,
                cpuCacheMode: .writeCombined, sampledTextureSource: true) else { return nil }
        return VulkanTextureBuffer(buffer: buffer, pixelFormat: pixelFormat, width: width,
                                   height: height, bytesPerRow: layout.row)
    }
}
#endif
