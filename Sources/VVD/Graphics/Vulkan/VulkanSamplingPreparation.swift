//
//  File: VulkanSamplingPreparation.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#if ENABLE_VULKAN
import Vulkan

// Each materialized descriptor owns its preparation and captured inputs.
protocol VulkanSamplingPreparation: AnyObject, Sendable {
    var requiredQueueFlags: CommandQueueFlags { get }
    var pipelineStages: VkPipelineStageFlags2 { get }
    func encode(commandBuffer: VkCommandBuffer, queueFamily: UInt32)
}
#endif
