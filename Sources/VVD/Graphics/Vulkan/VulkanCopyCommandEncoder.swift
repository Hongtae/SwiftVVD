//
//  File: VulkanCopyCommandEncoder.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2025 Hongtae Kim. All rights reserved.
//

#if ENABLE_VULKAN
import Foundation
import Vulkan

final class VulkanCopyCommandEncoder: CopyCommandEncoder {

    struct EncodingState {}

    final class Encoder: VulkanCommandEncoder {
        unowned let commandBuffer: VulkanCommandBuffer

        // Retain public identities as well as the storage captured by each use.
        var buffers: [GPUBuffer] = []
        var bufferBackings: [VulkanBufferViewBacking] = []
        var images: [VulkanImage] = []
        var events: [GPUEvent] = []
        var semaphores: [GPUSemaphore] = []

        typealias Command = (VkCommandBuffer, inout EncodingState)->Void
        var commands: [Command] = []
        var setupCommands: [Command] = []
        var cleanupCommands: [Command] = []

        init(commandBuffer: VulkanCommandBuffer) {
            self.commandBuffer = commandBuffer
            super.init()

            self.commands.reserveCapacity(self.initialNumberOfCommands)
            self.setupCommands.reserveCapacity(self.initialNumberOfCommands)
            self.cleanupCommands.reserveCapacity(self.initialNumberOfCommands)
        }

        override func encode(commandBuffer: VkCommandBuffer) -> Bool {
            var state = EncodingState()

            for cmd in self.setupCommands {
                cmd(commandBuffer, &state)
            }
            for cmd in self.commands {
                cmd(commandBuffer, &state)
            }
            for cmd in self.cleanupCommands {
                cmd(commandBuffer, &state)
            }
            return true
        }
    }

    private var encoder: Encoder?
    let commandBuffer: CommandBuffer

    init(buffer: VulkanCommandBuffer) {   
        self.commandBuffer = buffer
        self.encoder = Encoder(commandBuffer: buffer)
    }

    func reset(descriptor: RenderPassDescriptor) {   
        self.encoder = Encoder(commandBuffer: self.commandBuffer as! VulkanCommandBuffer)
    }

    func endEncoding() {
        let commandBuffer = self.commandBuffer as! VulkanCommandBuffer
        commandBuffer.endEncoder(self.encoder!)
        self.encoder = nil
    }

    var isCompleted: Bool { self.encoder == nil }

    func waitEvent(_ event: GPUEvent) {
        assert(event is VulkanSemaphore)
        if let semaphore = event as? VulkanSemaphore {
            let pipelineStages = VK_PIPELINE_STAGE_2_ALL_TRANSFER_BIT
            self.encoder!.addWaitSemaphore(semaphore.semaphore, value: semaphore.nextWaitValue, flags: pipelineStages)
            self.encoder!.events.append(event)
        }
    }

    func signalEvent(_ event: GPUEvent) {
        assert(event is VulkanSemaphore)
        if let semaphore = event as? VulkanSemaphore {
            let pipelineStages = VK_PIPELINE_STAGE_2_ALL_TRANSFER_BIT 
            self.encoder!.addSignalSemaphore(semaphore.semaphore, value: semaphore.nextWaitValue, flags: pipelineStages)
            self.encoder!.events.append(event)
        }
    }

    func waitSemaphoreValue(_ sema: GPUSemaphore, value: UInt64) {
        assert(sema is VulkanTimelineSemaphore)
        if let semaphore = sema as? VulkanTimelineSemaphore {
            let pipelineStages = VK_PIPELINE_STAGE_2_ALL_TRANSFER_BIT
            self.encoder!.addWaitSemaphore(semaphore.semaphore, value: value, flags: pipelineStages)
            self.encoder!.semaphores.append(sema)
        }
    }

    func signalSemaphoreValue(_ sema: GPUSemaphore, value: UInt64) {
        assert(sema is VulkanTimelineSemaphore)
        if let semaphore = sema as? VulkanTimelineSemaphore {
            let pipelineStages = VK_PIPELINE_STAGE_2_ALL_TRANSFER_BIT 
            self.encoder!.addSignalSemaphore(semaphore.semaphore, value: value, flags: pipelineStages)
            self.encoder!.semaphores.append(sema)
        }
    }

    func waitSemaphore(_ semaphore: VkSemaphore, value: UInt64, flags: VkPipelineStageFlags2) {
        self.encoder!.addWaitSemaphore(semaphore, value: value, flags: flags)
    }

    func signalSemaphore(_ semaphore: VkSemaphore, value: UInt64, flags: VkPipelineStageFlags2) {
        self.encoder!.addSignalSemaphore(semaphore, value: value, flags: flags)
    }
    
    func copy(from src: GPUBuffer,
              sourceOffset srcOffset: Int,
              to dst: GPUBuffer,
              destinationOffset dstOffset: Int,
              size: Int) {
        assert(src is VulkanBufferView)
        assert(dst is VulkanBufferView)

        let source = (src as! VulkanBufferView).captureBacking()
        let destination = (dst as! VulkanBufferView).captureBacking()
        let srcBuffer = source.buffer!
        let dstBuffer = destination.buffer!

        if srcOffset + size > srcBuffer.length || dstOffset + size > dstBuffer.length {
            Log.err("VulkanCopyCommandEncoder.\(#function) failed: Invalid buffer region")
            return
        }

        var region = VkBufferCopy(srcOffset: VkDeviceSize(srcOffset),
                                  dstOffset: VkDeviceSize(dstOffset),
                                       size: VkDeviceSize(size))
        let command = { (commandBuffer: VkCommandBuffer, state: inout EncodingState) in
            vkCmdCopyBuffer(commandBuffer, srcBuffer.buffer, dstBuffer.buffer, 1, &region)
        }
        self.encoder!.commands.append(command)
        self.encoder!.buffers.append(src)
        self.encoder!.buffers.append(dst)
        self.encoder!.bufferBackings.append(source)
        self.encoder!.bufferBackings.append(destination)
    }

    func copy(from src: GPUBuffer,
              sourceOffset srcOffset: BufferImageOrigin,
              to dst: Texture,
              destinationOffset dstOffset: TextureOrigin,
              size: TextureSize) {
        assert(src is VulkanBufferView)
        assert(dst is VulkanImageView)
        assert(srcOffset.offset % 4 == 0)

        let backing = (src as! VulkanBufferView).captureBacking()
        let buffer = backing.buffer!
        let image = (dst as! VulkanImageView).image!

        let mipDimensions = TextureSize(
            width: max(image.width >> dstOffset.level, 1),
            height: max(image.height >> dstOffset.level, 1),
            depth: max(image.depth >> dstOffset.level, 1)
        )

        if dstOffset.x + size.width > mipDimensions.width ||
           dstOffset.y + size.height > mipDimensions.height ||
           dstOffset.z + size.depth > mipDimensions.depth {
            Log.err("VulkanCopyCommandEncoder.\(#function) failed: Invalid texture region")
            return
        }
        if size.width > srcOffset.imageWidth ||
           size.height > srcOffset.imageHeight {
            Log.err("VulkanCopyCommandEncoder.\(#function) failed: Invalid buffer region")
            return
        }

        let pixelFormat = image.pixelFormat
        let bufferLength = buffer.length
        let bytesPerPixel = pixelFormat.bytesPerPixel
        assert(bytesPerPixel > 0)

        let requiredBufferLengthForCopy = srcOffset.imageWidth * srcOffset.imageHeight * size.depth * bytesPerPixel + srcOffset.offset
        if requiredBufferLengthForCopy > bufferLength {
            Log.err("VulkanCopyCommandEncoder.\(#function) failed: buffer is too small!")
            return
        }

        var region = VkBufferImageCopy()
        region.bufferOffset = VkDeviceSize(srcOffset.offset)
        region.bufferRowLength = UInt32(srcOffset.imageWidth)
        region.bufferImageHeight = UInt32(srcOffset.imageHeight)
        region.imageOffset = VkOffset3D(x: Int32(dstOffset.x), y: Int32(dstOffset.y), z: Int32(dstOffset.z))
        region.imageExtent = VkExtent3D(width: UInt32(size.width), height: UInt32(size.height), depth: UInt32(size.depth))
        self.setupSubresource(&region.imageSubresource, origin: dstOffset, layerCount: 1, pixelFormat: pixelFormat)

        let discardOldLayout = dstOffset.x == 0 && dstOffset.y == 0 && dstOffset.z == 0 &&
                               size.width == mipDimensions.width &&
                               size.height == mipDimensions.height &&
                               size.depth == mipDimensions.depth

        let queueFamilyIndex = self.encoder!.commandBuffer.queueFamily.familyIndex

        let command = { (commandBuffer: VkCommandBuffer, state: inout EncodingState) in

            image.setLayout(VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL,
                            discardOldLayout: discardOldLayout,
                            accessMask: VK_ACCESS_2_TRANSFER_WRITE_BIT,
                            stageBegin: VK_PIPELINE_STAGE_2_TRANSFER_BIT,
                            stageEnd: VK_PIPELINE_STAGE_2_TRANSFER_BIT,
                            queueFamilyIndex: queueFamilyIndex,
                            commandBuffer: commandBuffer)

            vkCmdCopyBufferToImage(commandBuffer,
                                   buffer.buffer,
                                   image.image,
                                   VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL,
                                   1, &region)
        }
        self.encoder!.commands.append(command)
        self.encoder!.buffers.append(src)
        self.encoder!.bufferBackings.append(backing)
        self.encoder!.images.append(image)
    }
    
    func copy(from src: Texture,
              sourceOffset srcOffset: TextureOrigin,
              to dst: GPUBuffer,
              destinationOffset dstOffset: BufferImageOrigin,
              size: TextureSize) {
        assert(src is VulkanImageView)
        assert(dst is VulkanBufferView)
        assert(dstOffset.offset % 4 == 0)

        let image = (src as! VulkanImageView).image!
        let backing = (dst as! VulkanBufferView).captureBacking()
        let buffer = backing.buffer!

        let mipDimensions = TextureSize(
            width: max(image.width >> srcOffset.level, 1),
            height: max(image.height >> srcOffset.level, 1),
            depth: max(image.depth >> srcOffset.level, 1)
        )
        if srcOffset.x + size.width > mipDimensions.width ||
           srcOffset.y + size.height > mipDimensions.height ||
           srcOffset.z + size.depth > mipDimensions.depth {
            Log.err("VulkanCopyCommandEncoder.\(#function) failed: Invalid texture region")
            return
        }
        if size.width > dstOffset.imageWidth ||
           size.height > dstOffset.imageHeight {
            Log.err("VulkanCopyCommandEncoder.\(#function) failed: Invalid buffer region")
            return
        }

        let pixelFormat = image.pixelFormat
        let bufferLength = buffer.length
        let bytesPerPixel = pixelFormat.bytesPerPixel
        assert(bytesPerPixel > 0)   // Unsupported texture format!

        let requiredBufferLengthForCopy = dstOffset.imageWidth * dstOffset.imageHeight * size.depth * bytesPerPixel + dstOffset.offset
        if requiredBufferLengthForCopy > bufferLength {
            Log.err("VulkanCopyCommandEncoder.\(#function) failed: buffer is too small!")
            return
        }

        var region = VkBufferImageCopy()
        region.bufferOffset = VkDeviceSize(dstOffset.offset)
        region.bufferRowLength = UInt32(dstOffset.imageWidth)
        region.bufferImageHeight = UInt32(dstOffset.imageHeight)
        region.imageOffset = VkOffset3D(x: Int32(srcOffset.x), y: Int32(srcOffset.y), z: Int32(srcOffset.z))
        region.imageExtent = VkExtent3D(width: UInt32(size.width), height: UInt32(size.height), depth: UInt32(size.depth))
        self.setupSubresource(&region.imageSubresource, origin: srcOffset, layerCount: 1, pixelFormat: pixelFormat)

        let queueFamilyIndex = self.encoder!.commandBuffer.queueFamily.familyIndex

        let command = { (commandBuffer: VkCommandBuffer, state: inout EncodingState) in

            image.setLayout(VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL,
                            discardOldLayout: false,
                            accessMask: VK_ACCESS_2_TRANSFER_READ_BIT,
                            stageBegin: VK_PIPELINE_STAGE_2_TRANSFER_BIT,
                            stageEnd: VK_PIPELINE_STAGE_2_TRANSFER_BIT,
                            queueFamilyIndex: queueFamilyIndex,
                            commandBuffer: commandBuffer)

            vkCmdCopyImageToBuffer(commandBuffer,
                                   image.image,
                                   VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL,
                                   buffer.buffer,
                                   1, &region)
        }
        self.encoder!.commands.append(command)
        self.encoder!.images.append(image)
        self.encoder!.buffers.append(dst)
        self.encoder!.bufferBackings.append(backing)
    }

    func copy(from src: Texture,
              sourceOffset srcOffset: TextureOrigin,
              to dst: Texture,
              destinationOffset dstOffset: TextureOrigin,
              size: TextureSize) {
        assert(src is VulkanImageView)
        assert(dst is VulkanImageView)

        let srcImage = (src as! VulkanImageView).image!
        let dstImage = (dst as! VulkanImageView).image!

        let srcMipDimensions = TextureSize(
            width: max(srcImage.width >> srcOffset.level, 1),
            height: max(srcImage.height >> srcOffset.level, 1),
            depth: max(srcImage.depth >> srcOffset.level, 1)
        )
        let dstMipDimensions = TextureSize(
            width: max(dstImage.width >> dstOffset.level, 1),
            height: max(dstImage.height >> dstOffset.level, 1),
            depth: max(dstImage.depth >> dstOffset.level, 1)
        )

        if srcOffset.x + size.width > srcMipDimensions.width ||
           srcOffset.y + size.height > srcMipDimensions.height ||
           srcOffset.z + size.depth > srcMipDimensions.depth {
            Log.err("VulkanCopyCommandEncoder.\(#function) failed: Invalid source texture region")
            return
        }
        if dstOffset.x + size.width > dstMipDimensions.width ||
           dstOffset.y + size.height > dstMipDimensions.height ||
           dstOffset.z + size.depth > dstMipDimensions.depth {
            Log.err("VulkanCopyCommandEncoder.\(#function) failed: Invalid destination texture region")
            return
        }

        let srcPixelFormat = srcImage.pixelFormat
        let dstPixelFormat = dstImage.pixelFormat
        let srcBytesPerPixel = srcPixelFormat.bytesPerPixel
        let dstBytesPerPixel = dstPixelFormat.bytesPerPixel
        assert(srcBytesPerPixel > 0)    // Unsupported texture format!
        assert(dstBytesPerPixel > 0)    // Unsupported texture format!

        if srcBytesPerPixel != dstBytesPerPixel {
            Log.err("VulkanCopyCommandEncoder.\(#function) failed: Incompatible pixel formats")
            return
        }

        var region = VkImageCopy()
        self.setupSubresource(&region.srcSubresource, origin: srcOffset, layerCount: 1, pixelFormat: srcPixelFormat)
        self.setupSubresource(&region.dstSubresource, origin: dstOffset, layerCount: 1, pixelFormat: dstPixelFormat)
        assert(region.srcSubresource.aspectMask != 0)
        assert(region.dstSubresource.aspectMask != 0)

        region.srcOffset = VkOffset3D(x: Int32(srcOffset.x), y: Int32(srcOffset.y), z: Int32(srcOffset.z))
        region.dstOffset = VkOffset3D(x: Int32(dstOffset.x), y: Int32(dstOffset.y), z: Int32(dstOffset.z))
        region.extent = VkExtent3D(width: UInt32(size.width), height: UInt32(size.height), depth: UInt32(size.depth))

        let discardOldLayout = dstOffset.x == 0 && dstOffset.y == 0 && dstOffset.z == 0 &&
                               size.width == dstMipDimensions.width &&
                               size.height == dstMipDimensions.height &&
                               size.depth == dstMipDimensions.depth

        let queueFamilyIndex = self.encoder!.commandBuffer.queueFamily.familyIndex

        let command = { (commandBuffer: VkCommandBuffer, state: inout EncodingState) in

            srcImage.setLayout(VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL,
                               discardOldLayout: false,
                               accessMask: VK_ACCESS_2_TRANSFER_READ_BIT,
                               stageBegin: VK_PIPELINE_STAGE_2_TRANSFER_BIT,
                               stageEnd: VK_PIPELINE_STAGE_2_TRANSFER_BIT,
                               queueFamilyIndex: queueFamilyIndex,
                               commandBuffer: commandBuffer)

            dstImage.setLayout(VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL,
                               discardOldLayout: discardOldLayout,
                               accessMask: VK_ACCESS_2_TRANSFER_WRITE_BIT,
                               stageBegin: VK_PIPELINE_STAGE_2_TRANSFER_BIT,
                               stageEnd: VK_PIPELINE_STAGE_2_TRANSFER_BIT,
                               queueFamilyIndex: queueFamilyIndex,
                               commandBuffer: commandBuffer)

            vkCmdCopyImage(commandBuffer,
                           srcImage.image,
                           VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL,
                           dstImage.image,
                           VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL,
                           1, &region)
        }
        self.encoder!.commands.append(command)
        self.encoder!.images.append(srcImage)
        self.encoder!.images.append(dstImage)
    }

    func fill(buffer: GPUBuffer, offset: Int, length: Int, value: UInt8) {
        assert(buffer is VulkanBufferView)
        let backing = (buffer as! VulkanBufferView).captureBacking()
        let buf = backing.buffer!

        let bufferLength = buf.length
        if offset + length > bufferLength {
            Log.err("VulkanCopyCommandEncoder.\(#function) failed: Invalid buffer region")
            return       
        }

        let data: UInt32 = UInt32(value) << 24 | UInt32(value) << 16 | UInt32(value) << 8 | UInt32(value)

        let command = { (commandBuffer: VkCommandBuffer, state: inout EncodingState) in
            vkCmdFillBuffer(commandBuffer,
                            buf.buffer,
                            VkDeviceSize(offset),
                            VkDeviceSize(length),
                            data)
        }
        self.encoder!.commands.append(command)
        self.encoder!.buffers.append(buffer)
        self.encoder!.bufferBackings.append(backing)
    }

    func callback(_ fn: @escaping (_:VkCommandBuffer)->Void) {
        let command = { (commandBuffer: VkCommandBuffer, state: inout EncodingState) in
            fn(commandBuffer)
        }
        self.encoder!.commands.append(command)
    }

    private func setupSubresource(_ subresource: inout VkImageSubresourceLayers,
                                  origin: TextureOrigin,
                                  layerCount: Int, 
                                  pixelFormat: PixelFormat) {
        if pixelFormat.isColorFormat {
            subresource.aspectMask = VkImageAspectFlags(VK_IMAGE_ASPECT_COLOR_BIT.rawValue)
        } else {
            subresource.aspectMask = 0
            if pixelFormat.isDepthFormat {
                subresource.aspectMask |= VkImageAspectFlags(VK_IMAGE_ASPECT_DEPTH_BIT.rawValue)
            }
            if pixelFormat.isStencilFormat {
                subresource.aspectMask |= VkImageAspectFlags(VK_IMAGE_ASPECT_STENCIL_BIT.rawValue)
            }
        }
        subresource.mipLevel = UInt32(origin.level)
        subresource.baseArrayLayer = UInt32(origin.layer)
        subresource.layerCount = UInt32(layerCount)
    }

    private func setupSubresource(_ subresource: inout VkImageSubresourceRange,
                                  origin: TextureOrigin,
                                  layerCount: Int,
                                  levelCount: Int,
                                  pixelFormat: PixelFormat) {
        if pixelFormat.isColorFormat {
            subresource.aspectMask = VkImageAspectFlags(VK_IMAGE_ASPECT_COLOR_BIT.rawValue)
        } else {
            subresource.aspectMask = 0
            if pixelFormat.isDepthFormat {
                subresource.aspectMask |= VkImageAspectFlags(VK_IMAGE_ASPECT_DEPTH_BIT.rawValue)
            }
            if pixelFormat.isStencilFormat {
                subresource.aspectMask |= VkImageAspectFlags(VK_IMAGE_ASPECT_STENCIL_BIT.rawValue)
            }
        }
        subresource.baseMipLevel = UInt32(origin.level)
        subresource.baseArrayLayer = UInt32(origin.layer)
        subresource.layerCount = UInt32(layerCount)
        subresource.levelCount = UInt32(levelCount)
    }
}
#endif //if ENABLE_VULKAN
