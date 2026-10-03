//
//  File: VulkanDescriptorBinding.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#if ENABLE_VULKAN
import Vulkan

// A binding value retains resources independently of any allocated descriptor set.
struct VulkanDescriptorBinding: Sendable {
    struct Buffer: Sendable {
        let view: VulkanBufferView
        let offset: Int
        let length: Int
    }

    enum Value: Sendable {
        case buffers([Buffer])
        case textures([VulkanImageView])
        case samplers([VulkanSampler])
        case textureSamplers(textures: [VulkanImageView], samplers: [VulkanSampler])

        func prefix(_ count: Int) -> Value {
            switch self {
            case .buffers(let values): .buffers(Array(values.prefix(count)))
            case .textures(let values): .textures(Array(values.prefix(count)))
            case .samplers(let values): .samplers(Array(values.prefix(count)))
            case .textureSamplers(let textures, let samplers):
                .textureSamplers(textures: Array(textures.prefix(count)), samplers: Array(samplers.prefix(count)))
            }
        }
    }

    let binding: UInt32
    let descriptorType: VkDescriptorType
    let arrayLength: Int
    var value: Value?

    init(layoutBinding: VkDescriptorSetLayoutBinding) {
        self.binding = layoutBinding.binding
        self.descriptorType = layoutBinding.descriptorType
        self.arrayLength = Int(layoutBinding.descriptorCount)
    }

    // Combined bindings expose only the prefix with both texture and sampler values.
    var count: Int {
        switch value {
        case .buffers(let buffers): buffers.count
        case .textures(let textures): textures.count
        case .samplers(let samplers): samplers.count
        case .textureSamplers(let textures, let samplers): min(textures.count, samplers.count)
        case nil: 0
        }
    }

    var imageViews: ArraySlice<VulkanImageView> {
        switch value {
        case .textures(let textures): textures[...]
        case .textureSamplers(let textures, _): textures.prefix(count)
        default: []
        }
    }
}
#endif //if ENABLE_VULKAN
