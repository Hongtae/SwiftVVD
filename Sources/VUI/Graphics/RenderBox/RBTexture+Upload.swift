//
//  File: RBTexture+Upload.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import VVD

extension RBTexture {
    static func sampledBitmapTexture(_ texture: Texture, swizzle: UInt8) -> Texture? {
        guard swizzle != 0 else { return texture }
        precondition(swizzle == 3 || swizzle == 4)
        let mapping = TextureSwizzle(red: .red, green: .red, blue: .red,
                                    alpha: swizzle == 4 ? .green : .one)
        return texture.makeSampledTextureView(pixelFormat: texture.pixelFormat, swizzle: mapping)
    }

    static func uploading(_ bytes: UnsafeRawPointer, width: Int, height: Int, bytesPerRow: Int,
                          format: PixelFormat, colorSpace: RBColorSpace, swizzle: UInt8,
                          on queue: CommandQueue, owner: RBDevice.Device,
                          into destination: Texture? = nil) -> RBTexture? {
        let (packed, packedOverflow) = width.multipliedReportingOverflow(by: format.bytesPerPixel)
        let (padded, rowOverflow) = packed.addingReportingOverflow(255)
        let row = padded / 256 * 256
        let (length, lengthOverflow) = row.multipliedReportingOverflow(by: height)
        guard width > 0, height > 0, packed > 0, bytesPerRow >= packed,
              !packedOverflow, !rowOverflow, !lengthOverflow,
              let ready = queue.device.makeSemaphore(),
              let commands = queue.makeCommandBuffer(),
              let buffer = queue.device.makeBuffer(length: length, storageMode: .shared,
                                                   cpuCacheMode: .writeCombined),
              let contents = buffer.contents() else { return nil }
        let base = destination ?? queue.device.makeTexture(descriptor: TextureDescriptor(
                textureType: .type2D, pixelFormat: format, width: width, height: height,
                usage: [.sampled, .copySource, .copyDestination, .pixelFormatView]))
        guard let base,
              let texture = sampledBitmapTexture(base, swizzle: swizzle),
              let encoder = commands.makeCopyCommandEncoder() else { return nil }
        contents.initializeMemory(as: UInt8.self, repeating: 0, count: buffer.length)
        for y in 0..<height {
            contents.advanced(by: y * row).copyMemory(from: bytes.advanced(by: y * bytesPerRow), byteCount: packed)
        }
        buffer.flush()
        encoder.copy(from: buffer,
                     sourceOffset: .init(offset: 0, imageWidth: row / format.bytesPerPixel, imageHeight: height),
                     to: base, destinationOffset: .init(layer: 0, level: 0, x: 0, y: 0, z: 0),
                     size: .init(width: width, height: height, depth: 1))
        encoder.endEncoding()
        let resource = RBTexture(texture: texture, colorSpace: colorSpace, usage: 0, swizzle: swizzle)
        resource.ownerContext = owner
        resource.setUpload(ready: ready, producer: queue)
        commands.encodeSignalSemaphore(ready, value: 1)
        // The callback keeps the existing weak ownership and touches only
        // the resource's separately locked upload state.
        let completion = UnsafeSendableBox(WeakObject(resource))
        commands.addCompletedHandler { _ in
            completion.value.value?.completeUpload()
        }
        do {
            try commands.commit()
        } catch {
            Log.error("Command submission failed: \(error)")
            return nil
        }
        return resource
    }
}
