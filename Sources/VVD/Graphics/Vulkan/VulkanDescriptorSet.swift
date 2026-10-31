//
//  File: VulkanDescriptorSet.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#if ENABLE_VULKAN
import Foundation
import Vulkan

final class VulkanDescriptorSet {
    let device: VulkanGraphicsDevice
    let descriptorSet: VkDescriptorSet
    let descriptorPool: VulkanDescriptorPool
    let layout: VulkanDescriptorSetLayout

    private(set) var bindings: [VulkanDescriptorBinding] = []
    // Resolved layouts belong to this descriptor, not to the captured binding values.
    private var resolvedImageLayouts: [VkImageView: VkImageLayout] = [:]

    init(device: VulkanGraphicsDevice, descriptorPool: VulkanDescriptorPool, descriptorSet: VkDescriptorSet,
         layout: VulkanDescriptorSetLayout) {
        self.device = device
        self.descriptorPool = descriptorPool
        self.descriptorSet = descriptorSet
        self.layout = layout
    }

    deinit {
        device.releaseDescriptorSets([self.descriptorSet], pool: self.descriptorPool)
    }

    func updateBindings(_ bindings: [VulkanDescriptorBinding], imageLayouts: ImageViewLayoutMap = [:]) {
        self.bindings = bindings
        self.resolvedImageLayouts.removeAll(keepingCapacity: true)
        for binding in bindings {
            for view in binding.imageViews {
                if let layout = imageLayouts[view.imageView] {
                    resolvedImageLayouts[view.imageView] = layout.layout
                }
            }
        }
        writeBindings(bindings)
    }

    private func imageLayout(for view: VulkanImageViewBacking, type: VkDescriptorType) -> VkImageLayout {
        if let layout = resolvedImageLayouts[view.imageView] { return layout }
        switch type {
        case VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER, VK_DESCRIPTOR_TYPE_SAMPLED_IMAGE:
            return VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL
        default:
            return VK_IMAGE_LAYOUT_GENERAL
        }
    }

    private func writeBindings(_ bindings: [VulkanDescriptorBinding]) {
        let tempHolder = TemporaryBufferHolder(label: "VulkanDescriptorSet.writeBindings")
        var descriptorWrites: [VkWriteDescriptorSet] = []
        descriptorWrites.reserveCapacity(bindings.count)

        for binding in bindings {
            guard let value = binding.value, binding.count > 0 else { continue }
            var write = VkWriteDescriptorSet()
            write.sType = VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET
            write.dstSet = descriptorSet
            write.dstBinding = binding.binding
            write.descriptorType = binding.descriptorType
            write.descriptorCount = UInt32(binding.count)

            let makeImageInfo = { (view: VulkanImageViewBacking?, sampler: VulkanSampler?) in
                guard let view else {
                    return VkDescriptorImageInfo(sampler: sampler?.sampler, imageView: nil,
                                                 imageLayout: VK_IMAGE_LAYOUT_GENERAL)
                }
                if binding.descriptorType == VK_DESCRIPTOR_TYPE_INPUT_ATTACHMENT,
                   let image = view.image,
                   image.usage & UInt32(VK_IMAGE_USAGE_INPUT_ATTACHMENT_BIT.rawValue) == 0 {
                    Log.err("ImageView image does not have usage flag:VK_IMAGE_USAGE_INPUT_ATTACHMENT_BIT")
                }
                return VkDescriptorImageInfo(sampler: sampler?.sampler, imageView: view.imageView,
                    imageLayout: self.imageLayout(for: view, type: binding.descriptorType))
            }

            switch value {
            case .buffers(let buffers):
                switch binding.descriptorType {
                case VK_DESCRIPTOR_TYPE_UNIFORM_TEXEL_BUFFER, VK_DESCRIPTOR_TYPE_STORAGE_TEXEL_BUFFER:
                    // Only an explicitly empty slot may omit its typed view.
                    let views: [VkBufferView?] = buffers.map { $0.map { $0.view.bufferView! } }
                    write.pTexelBufferView = unsafePointerCopy(collection: views, holder: tempHolder)
                default:
                    let infos = buffers.map { info in
                        guard let info else {
                            return VkDescriptorBufferInfo(buffer: nil, offset: 0, range: VK_WHOLE_SIZE)
                        }
                        return VkDescriptorBufferInfo(buffer: info.view.buffer!.buffer,
                                                      offset: VkDeviceSize(info.offset), range: VkDeviceSize(info.length))
                    }
                    write.pBufferInfo = unsafePointerCopy(collection: infos, holder: tempHolder)
                }
            case .textures(let textures):
                let infos = textures.map { makeImageInfo($0?.view, nil) }
                write.pImageInfo = unsafePointerCopy(collection: infos, holder: tempHolder)
            case .samplers(let samplers):
                let infos = samplers.map {
                    VkDescriptorImageInfo(sampler: $0.sampler, imageView: nil, imageLayout: VK_IMAGE_LAYOUT_UNDEFINED)
                }
                write.pImageInfo = unsafePointerCopy(collection: infos, holder: tempHolder)
            case .textureSamplers(let textures, let samplers):
                let infos = zip(textures, samplers).map { makeImageInfo($0.0?.view, $0.1) }
                write.pImageInfo = unsafePointerCopy(collection: infos, holder: tempHolder)
            }
            descriptorWrites.append(write)
        }

        if !descriptorWrites.isEmpty {
            vkUpdateDescriptorSets(device.device, UInt32(descriptorWrites.count), &descriptorWrites, 0, nil)
        }
    }

    struct ImageLayoutInfo {
        let image: VulkanImage
        var layout: VkImageLayout
    }
    struct ImageViewLayoutInfo {
        let imageView: VulkanImageViewBacking
        var layout: VkImageLayout
    }
    typealias ImageLayoutMap = [VkImage: ImageLayoutInfo]
    typealias ImageViewLayoutMap = [VkImageView: ImageViewLayoutInfo]

    var samplingPreparationStages: VkPipelineStageFlags2 {
        bindings.reduce(0) { stages, binding in
            binding.imageViews.reduce(stages) { $0 | ($1.samplingPreparation?.pipelineStages ?? 0) }
        }
    }

    func refreshSampledViews(commandBuffer: VkCommandBuffer, queue: VulkanCommandQueue) -> Bool {
        for binding in bindings {
            for view in binding.imageViews {
                if let preparation = view.samplingPreparation {
                    guard queue.flags.contains(preparation.requiredQueueFlags) else {
                        Log.err("The queue does not support this sampled-view preparation.")
                        return false
                    }
                    preparation.encode(commandBuffer: commandBuffer, queueFamily: queue.family.familyIndex)
                }
            }
        }
        return true
    }

    func collectImageViewLayouts(_ imageLayouts: inout ImageLayoutMap,
                                 _ imageViewLayouts: inout ImageViewLayoutMap) {
        for binding in bindings {
            for view in binding.imageViews {
                let image = view.image!
                let layout = imageLayout(for: view, type: binding.descriptorType)
                if var previous = imageLayouts[image.image!] {
                    if previous.layout != layout {
                        previous.layout = VK_IMAGE_LAYOUT_GENERAL
                        imageLayouts[image.image!] = previous
                    }
                } else {
                    imageLayouts[image.image!] = ImageLayoutInfo(image: image, layout: layout)
                }
                imageViewLayouts[view.imageView] = ImageViewLayoutInfo(imageView: view, layout: layout)
            }
        }
    }

    func updateImageViewLayouts(_ imageLayouts: ImageViewLayoutMap) {
        var changedViews: Set<VkImageView> = []
        for binding in bindings {
            for view in binding.imageViews {
                if let layout = imageLayouts[view.imageView] {
                    if imageLayout(for: view, type: binding.descriptorType) != layout.layout {
                        changedViews.insert(view.imageView)
                    }
                } else {
                    Log.err("Cannot find proper image layout!")
                }
            }
        }
        for view in changedViews {
            resolvedImageLayouts[view] = imageLayouts[view]!.layout
        }
        // A view can occur in several bindings; update each affected descriptor.
        writeBindings(bindings.filter { binding in
            binding.imageViews.contains { changedViews.contains($0.imageView) }
        })
    }
}
#endif //if ENABLE_VULKAN
