//
//  File: VulkanBufferViewBacking.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#if ENABLE_VULKAN
import Vulkan

// A recorded buffer binding owns its handles and allocation until it retires.
// Destroy a texel view before releasing its parent buffer.
final class VulkanBufferViewBacking: @unchecked Sendable {
    let device: GraphicsDevice
    let buffer: VulkanBuffer?
    let bufferView: VkBufferView?

    init(buffer: VulkanBuffer, bufferView: VkBufferView? = nil) {
        self.device = buffer.device
        self.buffer = buffer
        self.bufferView = bufferView
    }

    init(device: VulkanGraphicsDevice, bufferView: VkBufferView) {
        self.device = device
        self.buffer = nil
        self.bufferView = bufferView
    }

    deinit {
        if let bufferView {
            let device = self.device as! VulkanGraphicsDevice
            vkDestroyBufferView(device.device, bufferView, device.allocationCallbacks)
        }
    }
}
#endif
