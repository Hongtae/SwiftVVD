//
//  File: MetalTextureBuffer.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#if ENABLE_METAL
import Metal
import Synchronization

final class MetalTextureBuffer: MetalBuffer, TextureBuffer, @unchecked Sendable {
    private let contentRevision = Mutex(TextureRevision(textureID: TextureID()))
    let pixelFormat: PixelFormat
    let width: Int
    let height: Int
    let bytesPerRow: Int

    var revision: TextureRevision { contentRevision.withLock { $0 } }

    func markContentChanged() {
        contentRevision.withLock { $0 = $0.nextRevision() }
    }

    init(device: MetalGraphicsDevice, buffer: MTLBuffer, pixelFormat: PixelFormat,
         width: Int, height: Int, bytesPerRow: Int) {
        self.pixelFormat = pixelFormat
        self.width = width
        self.height = height
        self.bytesPerRow = bytesPerRow
        super.init(device: device, buffer: buffer)
    }

    func makeTexture() -> Texture? {
        guard setPurgeableState(.keepCurrent) == .nonVolatile else { return nil }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: pixelFormat.mtlPixelFormat(), width: width,
            height: height, mipmapped: false)
        descriptor.resourceOptions = buffer.resourceOptions
        descriptor.usage = [.shaderRead, .pixelFormatView]
        guard let texture = buffer.makeTexture(descriptor: descriptor,
            offset: 0, bytesPerRow: bytesPerRow) else { return nil }
        return MetalTexture(device: device as! MetalGraphicsDevice,
                            texture: texture, bufferParent: self)
    }
}

extension MetalGraphicsDevice {
    func makeTextureBuffer(pixelFormat: PixelFormat, width: Int, height: Int) -> TextureBuffer? {
        guard MetalTextureBuffer.layout(pixelFormat: pixelFormat, width: width,
            height: height, alignment: 1) != nil else { return nil }
        let maximumDimension = device.supportsFamily(.apple10) ? 32768
            : device.supportsFamily(.apple3) || device.supportsFamily(.apple7) ? 16384 : 8192
        guard width <= maximumDimension, height <= maximumDimension else { return nil }
        let alignment = device.minimumLinearTextureAlignment(for: pixelFormat.mtlPixelFormat())
        guard let layout = MetalTextureBuffer.layout(pixelFormat: pixelFormat,
            width: width, height: height, alignment: alignment),
              layout.length <= device.maxBufferLength,
              let buffer = device.makeBuffer(length: layout.length,
                options: [.storageModeShared, .cpuCacheModeWriteCombined]) else { return nil }
        return MetalTextureBuffer(device: self, buffer: buffer, pixelFormat: pixelFormat,
                                  width: width, height: height, bytesPerRow: layout.row)
    }
}
#endif
