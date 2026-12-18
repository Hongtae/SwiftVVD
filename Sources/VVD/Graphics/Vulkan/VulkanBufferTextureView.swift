//
//  File: VulkanBufferTextureView.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#if ENABLE_VULKAN
import Vulkan

// A buffer remains the content owner. Each recorded consumer has a private
// image and copy, so sampling never introduces a writer shared across queues.
final class VulkanBufferTextureView: Texture, @unchecked Sendable {
    let source: VulkanTextureBuffer
    let pixelFormat: PixelFormat
    let swizzle: TextureSwizzle
    private let converter: VulkanSampledTextureView.Converter?
    private let textureID = TextureID()

    var revision: Revision {
        Revision(textureID: textureID, sharingGenerationOf: source.revision)
    }

    func markContentChanged() {
        source.markContentChanged()
    }

    var device: GraphicsDevice { source.device }
    var width: Int { source.width }
    var height: Int { source.height }
    let depth = 1
    let mipmapCount = 1
    let arrayLength = 1
    let sampleCount = 1
    let type = TextureType.type2D
    let isTransient = false
    var allocatedSize: Int { source.length }

    init?(source: VulkanTextureBuffer, pixelFormat: PixelFormat,
          swizzle: TextureSwizzle = .identity) {
        let device = source.device as! VulkanGraphicsDevice
        let convert = pixelFormat == .r8Unorm_srgb || pixelFormat == .rg8Unorm_srgb
        if convert {
            guard let converter = VulkanSampledTextureView.Converter(device: device, type: .type2D) else { return nil }
            self.converter = converter
        } else {
            guard Self.supports(pixelFormat: pixelFormat, device: device) else { return nil }
            self.converter = nil
        }
        self.source = source
        self.pixelFormat = pixelFormat
        self.swizzle = swizzle
    }

    static func supports(pixelFormat: PixelFormat, device: VulkanGraphicsDevice) -> Bool {
        var properties = VkFormatProperties()
        vkGetPhysicalDeviceFormatProperties(device.physicalDevice.device, pixelFormat.vkFormat(), &properties)
        let required = UInt32(VK_FORMAT_FEATURE_SAMPLED_IMAGE_BIT.rawValue |
                              VK_FORMAT_FEATURE_SAMPLED_IMAGE_FILTER_LINEAR_BIT.rawValue |
                              VK_FORMAT_FEATURE_TRANSFER_DST_BIT.rawValue)
        return properties.optimalTilingFeatures & required == required
    }

    func makeTextureView(pixelFormat: PixelFormat) -> Texture? {
        makeSampledTextureView(pixelFormat: pixelFormat, swizzle: .identity)
    }

    func makeSampledTextureView(pixelFormat: PixelFormat, swizzle: TextureSwizzle) -> Texture? {
        let formats: [PixelFormat]
        switch self.pixelFormat {
        case .r8Unorm, .r8Unorm_srgb: formats = [.r8Unorm, .r8Unorm_srgb]
        case .rg8Unorm, .rg8Unorm_srgb: formats = [.rg8Unorm, .rg8Unorm_srgb]
        case .rgba8Unorm, .rgba8Unorm_srgb: formats = [.rgba8Unorm, .rgba8Unorm_srgb]
        case .bgra8Unorm, .bgra8Unorm_srgb: formats = [.bgra8Unorm, .bgra8Unorm_srgb]
        default: formats = [self.pixelFormat]
        }
        guard formats.contains(pixelFormat),
              source.setPurgeableState(.keepCurrent) == .nonVolatile else { return nil }
        return VulkanBufferTextureView(source: source, pixelFormat: pixelFormat,
                                       swizzle: self.swizzle.appending(swizzle))
    }

    @discardableResult
    func setPurgeableState(_ state: TexturePurgeableState) -> TexturePurgeableState {
        source.setPurgeableState(state)
    }

    func makeBacking(source: VulkanBufferViewBacking) -> VulkanImageViewBacking? {
        let device = self.device as! VulkanGraphicsDevice
        let storageFormat: PixelFormat
        if converter != nil {
            storageFormat = pixelFormat == .r8Unorm_srgb ? .r8Unorm : .rg8Unorm
        } else {
            storageFormat = pixelFormat
        }
        let descriptor = TextureDescriptor(textureType: .type2D, pixelFormat: storageFormat,
            width: width, height: height, usage: [.sampled, .copyDestination])
        guard let destination = device.makeImage(descriptor: descriptor) else { return nil }
        let preparation = Preparation(source: source, destination: destination,
                                      bytesPerRow: self.source.bytesPerRow)
        guard let backing = destination.makeViewBacking(format: storageFormat,
            usage: UInt32(VK_IMAGE_USAGE_SAMPLED_BIT.rawValue),
            swizzle: converter == nil ? swizzle : .identity,
            sampledOnly: true, samplingPreparation: preparation) else { return nil }
        if let converter { return converter.makeBacking(source: backing, swizzle: swizzle) }
        return backing
    }

    final class Preparation: VulkanSamplingPreparation, @unchecked Sendable {
        let requiredQueueFlags = CommandQueueFlags.copy
        let pipelineStages = VK_PIPELINE_STAGE_2_COPY_BIT
        let source: VulkanBufferViewBacking
        let destination: VulkanImage
        let bytesPerRow: Int

        init(source: VulkanBufferViewBacking, destination: VulkanImage, bytesPerRow: Int) {
            self.source = source
            self.destination = destination
            self.bytesPerRow = bytesPerRow
        }

        func encode(commandBuffer: VkCommandBuffer, queueFamily: UInt32) {
            let buffer = source.buffer!
            var barrier = VkBufferMemoryBarrier2()
            barrier.sType = VK_STRUCTURE_TYPE_BUFFER_MEMORY_BARRIER_2
            barrier.srcStageMask = VK_PIPELINE_STAGE_2_HOST_BIT
            barrier.srcAccessMask = VK_ACCESS_2_HOST_WRITE_BIT
            barrier.dstStageMask = VK_PIPELINE_STAGE_2_COPY_BIT
            barrier.dstAccessMask = VK_ACCESS_2_TRANSFER_READ_BIT
            barrier.srcQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED
            barrier.dstQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED
            barrier.buffer = buffer.buffer
            barrier.offset = 0
            barrier.size = VK_WHOLE_SIZE
            var dependency = VkDependencyInfo()
            dependency.sType = VK_STRUCTURE_TYPE_DEPENDENCY_INFO
            withUnsafePointer(to: &barrier) {
                dependency.bufferMemoryBarrierCount = 1
                dependency.pBufferMemoryBarriers = $0
                vkCmdPipelineBarrier2(commandBuffer, &dependency)
            }
            destination.setLayout(VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, discardOldLayout: true,
                accessMask: VK_ACCESS_2_TRANSFER_WRITE_BIT, stageBegin: VK_PIPELINE_STAGE_2_COPY_BIT,
                stageEnd: VK_PIPELINE_STAGE_2_COPY_BIT, queueFamilyIndex: queueFamily,
                commandBuffer: commandBuffer)
            var region = VkBufferImageCopy()
            region.bufferRowLength = UInt32(bytesPerRow / destination.pixelFormat.bytesPerPixel)
            region.bufferImageHeight = UInt32(destination.height)
            region.imageSubresource = VkImageSubresourceLayers(
                aspectMask: UInt32(VK_IMAGE_ASPECT_COLOR_BIT.rawValue), mipLevel: 0,
                baseArrayLayer: 0, layerCount: 1)
            region.imageExtent = destination.extent
            vkCmdCopyBufferToImage(commandBuffer, buffer.buffer, destination.image!,
                VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, 1, &region)
        }
    }
}
#endif
