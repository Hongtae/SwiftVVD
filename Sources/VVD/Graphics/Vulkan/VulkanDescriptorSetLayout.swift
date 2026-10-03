//
//  File: VulkanDescriptorSetLayout.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#if ENABLE_VULKAN
import Vulkan

final class VulkanDescriptorSetLayout: @unchecked Sendable {
    let device: VulkanGraphicsDevice
    let descriptorSetLayout: VkDescriptorSetLayout
    let bindings: [VkDescriptorSetLayoutBinding]
    let poolID: VulkanDescriptorPoolID

    init(device: VulkanGraphicsDevice, layout: VkDescriptorSetLayout,
         bindings: [VkDescriptorSetLayoutBinding]) {
        self.device = device
        self.descriptorSetLayout = layout
        self.bindings = bindings.sorted { $0.binding < $1.binding }
        self.poolID = VulkanDescriptorPoolID(poolSizes: bindings.map {
            VkDescriptorPoolSize(type: $0.descriptorType, descriptorCount: $0.descriptorCount)
        })
    }

    func isCompatible(with other: VulkanDescriptorSetLayout) -> Bool {
        if descriptorSetLayout == other.descriptorSetLayout { return true }
        guard bindings.count == other.bindings.count else { return false }
        return zip(bindings, other.bindings).allSatisfy { lhs, rhs in
            lhs.binding == rhs.binding && lhs.descriptorType == rhs.descriptorType &&
            lhs.descriptorCount == rhs.descriptorCount && lhs.stageFlags == rhs.stageFlags &&
            lhs.pImmutableSamplers == rhs.pImmutableSamplers
        }
    }

    deinit {
        vkDestroyDescriptorSetLayout(device.device, descriptorSetLayout, device.allocationCallbacks)
    }
}
#endif //if ENABLE_VULKAN
