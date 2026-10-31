//
//  File: VulkanTextureHeapRequirements.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#if ENABLE_VULKAN
import Vulkan

struct VulkanImageMemoryRequirements: Sendable {
    let size: UInt64
    let alignment: UInt64
    let memoryTypeBits: UInt32
    let prefersDedicatedAllocation: Bool
    let requiresDedicatedAllocation: Bool

    init(device: VulkanGraphicsDevice, image: VkImage) {
        var dedicated = VkMemoryDedicatedRequirements()
        dedicated.sType = VK_STRUCTURE_TYPE_MEMORY_DEDICATED_REQUIREMENTS
        var requirements = VkMemoryRequirements2()
        requirements.sType = VK_STRUCTURE_TYPE_MEMORY_REQUIREMENTS_2
        withUnsafeMutablePointer(to: &dedicated) {
            requirements.pNext = UnsafeMutableRawPointer($0)
            var info = VkImageMemoryRequirementsInfo2()
            info.sType = VK_STRUCTURE_TYPE_IMAGE_MEMORY_REQUIREMENTS_INFO_2
            info.image = image
            vkGetImageMemoryRequirements2(device.device, &info, &requirements)
        }
        size = requirements.memoryRequirements.size
        alignment = requirements.memoryRequirements.alignment
        memoryTypeBits = requirements.memoryRequirements.memoryTypeBits
        prefersDedicatedAllocation = dedicated.prefersDedicatedAllocation != 0
        requiresDedicatedAllocation = dedicated.requiresDedicatedAllocation != 0
    }
}

final class VulkanTextureHeapRequirements: TextureHeapRequirements {
    let device: GraphicsDevice
    let descriptor: TextureDescriptor
    let size: Int
    let alignment: Int
    let requirements: VulkanImageMemoryRequirements
    let heapMemoryTypeBits: UInt32

    var supportsHeapAllocation: Bool {
        !requirements.requiresDedicatedAllocation && heapMemoryTypeBits != 0
    }

    init?(device: VulkanGraphicsDevice, descriptor: TextureDescriptor,
          requirements: VulkanImageMemoryRequirements) {
        guard let size = Int(exactly: requirements.size), size > 0,
              let alignment = Int(exactly: requirements.alignment), alignment > 0 else { return nil }
        self.device = device
        self.descriptor = descriptor
        self.size = size
        self.alignment = alignment
        self.requirements = requirements
        self.heapMemoryTypeBits = device.deviceMemoryTypes.enumerated().reduce(0) { bits, entry in
            let mask = UInt32(1) << entry.offset
            let isLocal = entry.element.propertyFlags & UInt32(VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT.rawValue) != 0
            return isLocal ? bits | (requirements.memoryTypeBits & mask) : bits
        }
    }
}

extension VulkanGraphicsDevice {
    func textureHeapRequirements(descriptor: TextureDescriptor) -> TextureHeapRequirements? {
        guard var info = imageCreateInfo(for: descriptor, aliasing: true) else { return nil }
        var image: VkImage?
        let result = vkCreateImage(device, &info, allocationCallbacks, &image)
        guard result == VK_SUCCESS, let image else { return nil }
        defer { vkDestroyImage(device, image, allocationCallbacks) }
        let requirements = VulkanImageMemoryRequirements(device: self, image: image)
        return VulkanTextureHeapRequirements(device: self, descriptor: descriptor,
                                             requirements: requirements)
    }

    func imageCreateInfo(for desc: TextureDescriptor, aliasing: Bool = false) -> VkImageCreateInfo? {
        guard desc.hasValidShape else { return nil }
        if desc.textureType == .typeCube && desc.arrayLength > 1 && deviceFeatures.imageCubeArray == VK_FALSE {
            return nil
        }
        var imageCreateInfo = VkImageCreateInfo()
        imageCreateInfo.sType = VK_STRUCTURE_TYPE_IMAGE_CREATE_INFO
        imageCreateInfo.flags = UInt32(VK_IMAGE_CREATE_MUTABLE_FORMAT_BIT.rawValue)
        switch desc.textureType {
        case .type1D:
            imageCreateInfo.imageType = VK_IMAGE_TYPE_1D
        case .type2D:
            imageCreateInfo.imageType = VK_IMAGE_TYPE_2D
        case .type3D:
            imageCreateInfo.imageType = VK_IMAGE_TYPE_3D
        case .typeCube:
            imageCreateInfo.imageType = VK_IMAGE_TYPE_2D
            imageCreateInfo.flags |= UInt32(VK_IMAGE_CREATE_CUBE_COMPATIBLE_BIT.rawValue)
        default:
            Log.err("VulkanGraphicsDevice.makeTexture(): Invalid texture type!")
            return nil
        }

        imageCreateInfo.arrayLayers = UInt32(desc.arrayLength * (desc.textureType == .typeCube ? 6 : 1))
        imageCreateInfo.format = desc.pixelFormat.vkFormat()
        guard imageCreateInfo.format != VK_FORMAT_UNDEFINED else { return nil }

        imageCreateInfo.extent.width = UInt32(desc.width)
        imageCreateInfo.extent.height = UInt32(desc.height)
        imageCreateInfo.extent.depth = UInt32(desc.depth)
        imageCreateInfo.mipLevels = UInt32(desc.mipmapLevels)

        if let sampleCount = VkSampleCountFlagBits(from: desc.sampleCount) {
            imageCreateInfo.samples = sampleCount
        } else {
            Log.err("VulkanGraphicsDevice.makeTexture(): Invalid sample count! (\(desc.sampleCount))")
            return nil
        }

        imageCreateInfo.tiling = VK_IMAGE_TILING_OPTIMAL

        if desc.usage.contains(.copySource){
            imageCreateInfo.usage |= UInt32(VK_IMAGE_USAGE_TRANSFER_SRC_BIT.rawValue)
        }
        if desc.usage.contains(.copyDestination) {
            imageCreateInfo.usage |= UInt32(VK_IMAGE_USAGE_TRANSFER_DST_BIT.rawValue)
        }
        if desc.usage.contains(.shaderRead) || desc.usage.contains(.sampled) {
            imageCreateInfo.usage |= UInt32(VK_IMAGE_USAGE_SAMPLED_BIT.rawValue)
        }
        if desc.usage.contains(.shaderWrite) || desc.usage.contains(.storage) {
            imageCreateInfo.usage |= UInt32(VK_IMAGE_USAGE_STORAGE_BIT.rawValue)
        }
        if desc.usage.contains(.renderTarget) {
            imageCreateInfo.usage |= UInt32(VK_IMAGE_USAGE_INPUT_ATTACHMENT_BIT.rawValue)
            if desc.pixelFormat.isDepthFormat || desc.pixelFormat.isStencilFormat {
                imageCreateInfo.usage |= UInt32(VK_IMAGE_USAGE_DEPTH_STENCIL_ATTACHMENT_BIT.rawValue)
            } else {
                imageCreateInfo.usage |= UInt32(VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT.rawValue)
            }
        }

        imageCreateInfo.sharingMode = VK_SHARING_MODE_EXCLUSIVE
        // Set initial layout of the image to undefined
        imageCreateInfo.initialLayout = VK_IMAGE_LAYOUT_UNDEFINED

        if aliasing { imageCreateInfo.flags |= UInt32(VK_IMAGE_CREATE_ALIAS_BIT.rawValue) }
        guard imageCreateInfo.usage != 0 else { return nil }
        var properties = VkImageFormatProperties()
        guard vkGetPhysicalDeviceImageFormatProperties(physicalDevice.device,
            imageCreateInfo.format, imageCreateInfo.imageType, imageCreateInfo.tiling,
            imageCreateInfo.usage, imageCreateInfo.flags, &properties) == VK_SUCCESS,
            imageCreateInfo.extent.width <= properties.maxExtent.width,
            imageCreateInfo.extent.height <= properties.maxExtent.height,
            imageCreateInfo.extent.depth <= properties.maxExtent.depth,
            imageCreateInfo.mipLevels <= properties.maxMipLevels,
            imageCreateInfo.arrayLayers <= properties.maxArrayLayers,
            properties.sampleCounts & UInt32(imageCreateInfo.samples.rawValue) != 0 else { return nil }
        return imageCreateInfo
    }
}
#endif
