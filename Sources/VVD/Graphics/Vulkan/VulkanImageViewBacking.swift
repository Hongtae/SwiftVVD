//
//  File: VulkanImageViewBacking.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#if ENABLE_VULKAN
import Vulkan

// A recorded binding or attachment owns this generation independently of the
// public texture. Destroy the view before releasing its image and allocation.
final class VulkanImageViewBacking: @unchecked Sendable {
    let imageView: VkImageView
    let image: VulkanImage?
    let pixelFormat: PixelFormat
    let swizzle: TextureSwizzle
    let sampledOnly: Bool
    let samplingPreparation: (any VulkanSamplingPreparation)?
    var waitSemaphore: VkSemaphore?
    var signalSemaphore: VkSemaphore?

    init(image: VulkanImage, imageView: VkImageView, pixelFormat: PixelFormat,
         swizzle: TextureSwizzle = .identity, sampledOnly: Bool = false,
         samplingPreparation: (any VulkanSamplingPreparation)? = nil) {
        self.image = image
        self.imageView = imageView
        self.pixelFormat = pixelFormat
        self.swizzle = swizzle
        self.sampledOnly = sampledOnly
        self.samplingPreparation = samplingPreparation
    }

    var type: TextureType { image!.type }
    var sampleCount: Int { image!.sampleCount }
    var arrayLength: Int { image!.arrayLength }
    var isTransient: Bool { image!.isTransient }

    deinit {
        let device = image!.device as! VulkanGraphicsDevice
        vkDestroyImageView(device.device, imageView, device.allocationCallbacks)
        if let signalSemaphore {
            vkDestroySemaphore(device.device, signalSemaphore, device.allocationCallbacks)
        }
        if let waitSemaphore {
            vkDestroySemaphore(device.device, waitSemaphore, device.allocationCallbacks)
        }
    }
}
#endif
