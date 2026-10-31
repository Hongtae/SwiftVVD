//
//  File: VulkanRenderPipelineState.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#if ENABLE_VULKAN
import Foundation
import Vulkan

final class VulkanRenderPipelineState: RenderPipelineState, @unchecked Sendable {
    struct ResourceSet {
        let layout: VulkanDescriptorSetLayout
        let activeResourceBindings: Set<UInt32>
    }
    // Static binding definitions shared by draws using this pipeline.
    struct AttachmentInputSet {
        let layout: VulkanDescriptorSetLayout
        let colorAttachmentIndices: [UInt32: Int]
        let activeResourceBindings: Set<UInt32>
    }

    let device: GraphicsDevice
    let pipeline: VkPipeline
    let layout: VkPipelineLayout
    let pushConstantRanges: [VkPushConstantRange]

    // Ordinary resources retain their complete static layout independently of values.
    let ordinaryResourceSets: [Int: ResourceSet]
    let attachmentInputSets: [Int: AttachmentInputSet]

    init(device: VulkanGraphicsDevice, pipeline: VkPipeline, layout: VkPipelineLayout,
         pushConstantRanges: [VkPushConstantRange],
         ordinaryResourceSets: [Int: ResourceSet],
         attachmentInputSets: [Int: AttachmentInputSet]) {
        self.device = device
        self.pipeline = pipeline
        self.layout = layout
        self.pushConstantRanges = pushConstantRanges
        self.ordinaryResourceSets = ordinaryResourceSets
        self.attachmentInputSets = attachmentInputSets
    }

    deinit {
        let device = self.device as! VulkanGraphicsDevice
        vkDestroyPipeline(device.device, pipeline, device.allocationCallbacks)
        vkDestroyPipelineLayout(device.device, layout, device.allocationCallbacks)
    }
}
#endif //if ENABLE_VULKAN
