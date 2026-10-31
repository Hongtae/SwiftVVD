//
//  File: MetalTextureHeapRequirements.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#if ENABLE_METAL
import Metal

final class MetalTextureHeapRequirements: TextureHeapRequirements {
    let device: GraphicsDevice
    let descriptor: TextureDescriptor
    let size: Int
    let alignment: Int
    let supportsHeapAllocation = true

    init(device: MetalGraphicsDevice, descriptor: TextureDescriptor, sizeAndAlign: MTLSizeAndAlign) {
        self.device = device
        self.descriptor = descriptor
        self.size = sizeAndAlign.size
        self.alignment = sizeAndAlign.align
    }
}

extension MetalGraphicsDevice {
    func textureHeapRequirements(descriptor: TextureDescriptor) -> TextureHeapRequirements? {
        guard let native = makeTextureDescriptor(descriptor) else { return nil }
        let requirements = device.heapTextureSizeAndAlign(descriptor: native)
        guard requirements.size > 0, requirements.align > 0 else { return nil }
        return MetalTextureHeapRequirements(device: self, descriptor: descriptor,
                                            sizeAndAlign: requirements)
    }

    func makeTextureDescriptor(_ descriptor: TextureDescriptor) -> MTLTextureDescriptor? {
        guard descriptor.hasValidShape,
              descriptor.pixelFormat.mtlPixelFormat() != .invalid,
              device.supportsTextureSampleCount(descriptor.sampleCount) else { return nil }
        let desc = MTLTextureDescriptor()
        switch descriptor.textureType {
        case .type1D:
            desc.textureType = (descriptor.arrayLength > 1) ? .type1DArray : .type1D
        case .type2D:
            if descriptor.sampleCount > 1 {
                desc.textureType = (descriptor.arrayLength > 1) ? .type2DMultisampleArray : .type2DMultisample
            } else {
                desc.textureType = (descriptor.arrayLength > 1) ? .type2DArray : .type2D
            }
        case .typeCube:
            desc.textureType = (descriptor.arrayLength > 1) ? .typeCubeArray : .typeCube
        case .type3D:
            desc.textureType = .type3D
        case .unknown:
            Log.err("MetalGraphicsDevice.makeTexture error: Unknown texture type!")
            return nil
        }
        desc.pixelFormat = descriptor.pixelFormat.mtlPixelFormat()
        desc.width = descriptor.width
        desc.height = descriptor.height
        desc.depth = descriptor.depth
        desc.mipmapLevelCount = descriptor.mipmapLevels
        desc.sampleCount = descriptor.sampleCount
        desc.arrayLength = descriptor.arrayLength
        desc.cpuCacheMode = .defaultCache
        desc.storageMode = .private
        desc.allowGPUOptimizedContents = true

        desc.usage = [] // MTLTextureUsageUnknown
        if descriptor.usage.intersection([.sampled, .shaderRead]).isEmpty == false {
            desc.usage.insert(.shaderRead)
        }
        if descriptor.usage.intersection([.storage, .shaderWrite]).isEmpty == false {
            desc.usage.insert(.shaderWrite)
        }
        if descriptor.usage.contains(.renderTarget) {
            desc.usage.insert(.renderTarget)
        }
        if descriptor.usage.contains(.pixelFormatView) {
            desc.usage.insert(.pixelFormatView) // view with a different pixel format.
        }

        return desc
    }
}
#endif
