//
//  File: VulkanSampledTextureView.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#if ENABLE_VULKAN
import Foundation
import Vulkan

// Each recorded descriptor owns its expansion. Read-only consumers on different
// queues never share a hidden writer, and the source retains a sampled layout.
final class VulkanSampledTextureView: Texture, @unchecked Sendable {
    let parent: VulkanImageView
    let pixelFormat: PixelFormat
    let converter: Converter
    let swizzle: TextureSwizzle
    private let relativeSwizzle: TextureSwizzle
    private let textureID = TextureID()

    var revision: Revision {
        Revision(textureID: textureID, sharingGenerationOf: parent.revision)
    }

    func markContentChanged() {
        parent.markContentChanged()
    }

    var device: GraphicsDevice { parent.device }
    var width: Int { parent.width }
    var height: Int { parent.height }
    var depth: Int { parent.depth }
    var mipmapCount: Int { parent.mipmapCount }
    var arrayLength: Int { parent.arrayLength }
    var sampleCount: Int { parent.sampleCount }
    var type: TextureType { parent.type }
    var isTransient: Bool { parent.isTransient }
    var allocatedSize: Int { parent.allocatedSize }
    var isAliasable: Bool { parent.isAliasable }

    init?(parent: VulkanImageView, pixelFormat: PixelFormat, swizzle: TextureSwizzle = .identity) {
        guard (parent.pixelFormat == .r8Unorm && pixelFormat == .r8Unorm_srgb) ||
              (parent.pixelFormat == .rg8Unorm && pixelFormat == .rg8Unorm_srgb),
              parent.sampleCount == 1, !parent.isTransient,
              let image = parent.image,
              image.usage & UInt32(VK_IMAGE_USAGE_SAMPLED_BIT.rawValue) != 0 else { return nil }
        guard let converter = Converter(device: parent.device as! VulkanGraphicsDevice,
                                        type: parent.type) else { return nil }
        self.parent = parent
        self.pixelFormat = pixelFormat
        self.converter = converter
        self.relativeSwizzle = swizzle
        self.swizzle = parent.swizzle.appending(swizzle)
    }

    func makeTextureView(pixelFormat: PixelFormat) -> Texture? {
        makeSampledTextureView(pixelFormat: pixelFormat, swizzle: .identity)
    }

    func makeSampledTextureView(pixelFormat: PixelFormat, swizzle: TextureSwizzle) -> Texture? {
        parent.makeSampledTextureView(pixelFormat: pixelFormat,
                                     swizzle: relativeSwizzle.appending(swizzle))
    }

    func makeAliasable() { parent.makeAliasable() }

    @discardableResult
    func setPurgeableState(_ state: TexturePurgeableState) -> TexturePurgeableState {
        parent.setPurgeableState(state)
    }

    final class Converter: @unchecked Sendable {
        let pipeline: VulkanComputePipelineState
        let layout: VulkanDescriptorSetLayout
        let dimensions: Int
        let viewType: VkImageViewType

        init?(device: VulkanGraphicsDevice, type: TextureType) {
            var storageProperties = VkFormatProperties()
            var sampledProperties = VkFormatProperties()
            vkGetPhysicalDeviceFormatProperties(device.physicalDevice.device, VK_FORMAT_R8G8B8A8_UNORM, &storageProperties)
            vkGetPhysicalDeviceFormatProperties(device.physicalDevice.device, VK_FORMAT_R8G8B8A8_SRGB, &sampledProperties)
            let sampled = UInt32(VK_FORMAT_FEATURE_SAMPLED_IMAGE_BIT.rawValue |
                                 VK_FORMAT_FEATURE_SAMPLED_IMAGE_FILTER_LINEAR_BIT.rawValue)
            guard storageProperties.optimalTilingFeatures & UInt32(VK_FORMAT_FEATURE_STORAGE_IMAGE_BIT.rawValue) != 0,
                  sampledProperties.optimalTilingFeatures & sampled == sampled else { return nil }
            let dimensions: Int
            let viewType: VkImageViewType
            switch type {
            case .type1D:
                dimensions = 1
                viewType = VK_IMAGE_VIEW_TYPE_1D_ARRAY
            case .type2D, .typeCube:
                dimensions = 2
                viewType = VK_IMAGE_VIEW_TYPE_2D_ARRAY
            case .type3D:
                dimensions = 3
                viewType = VK_IMAGE_VIEW_TYPE_3D
            default: return nil
            }
            guard let code = VulkanSampledTextureShader.modules[dimensions],
                  let data = Data(base64Encoded: code), let shader = SPIRVModule(data: data),
                  let module = device.makeShaderModule(from: shader),
                  let function = module.makeFunction(name: "main", stage: .compute),
                  let pipeline = device.makeComputePipelineState(descriptor: .init(
                    computeFunction: function)) as? VulkanComputePipelineState,
                  let bindings = device.makeShaderBindingSet(layout: .init(bindings: [
                    .init(binding: 0, type: .texture, arrayLength: 1),
                    .init(binding: 1, type: .storageTexture, arrayLength: 1)
                  ])) as? VulkanShaderBindingSet else { return nil }
            self.pipeline = pipeline
            self.layout = bindings.layout
            self.dimensions = dimensions
            self.viewType = viewType
        }

        func makeBacking(source: VulkanImageViewBacking,
                         swizzle: TextureSwizzle = .identity) -> VulkanImageViewBacking? {
            guard let image = source.image else { return nil }
            let device = image.device as! VulkanGraphicsDevice
            let descriptor = TextureDescriptor(
                textureType: image.type, pixelFormat: .rgba8Unorm,
                width: image.width, height: image.height, depth: image.depth,
                mipmapLevels: image.mipmapCount, arrayLength: image.arrayLength,
                usage: [.sampled, .storage, .pixelFormatView])
            guard let expanded = device.makeImage(descriptor: descriptor),
                  let sourceView = image.makeViewBacking(format: source.pixelFormat,
                    viewType: viewType, usage: UInt32(VK_IMAGE_USAGE_SAMPLED_BIT.rawValue)) else { return nil }
            var descriptors: [VulkanDescriptorSet] = []
            for level in 0..<image.mipLevels {
                guard let target = expanded.makeViewBacking(format: .rgba8Unorm, baseMip: level,
                    levelCount: 1, viewType: viewType, usage: UInt32(VK_IMAGE_USAGE_STORAGE_BIT.rawValue)),
                      let descriptor = device.makeDescriptorSet(layout: layout) else { return nil }
                var values = layout.bindings.map { VulkanDescriptorBinding(layoutBinding: $0) }
                for index in values.indices {
                    values[index].value = .textures([.init(view: values[index].binding == 0 ? sourceView : target)])
                }
                descriptor.updateBindings(values)
                descriptors.append(descriptor)
            }
            let preparation = Preparation(converter: self, source: source, destination: expanded,
                                          descriptors: descriptors)
            // Expansion must retain the logical format's missing components,
            // including border texels supplied by the consuming sampler.
            let channels = TextureSwizzle(red: .red,
                green: source.pixelFormat == .r8Unorm ? .zero : .green,
                blue: .zero, alpha: .one)
            return expanded.makeViewBacking(format: .rgba8Unorm_srgb,
                usage: UInt32(VK_IMAGE_USAGE_SAMPLED_BIT.rawValue), swizzle: channels.appending(swizzle),
                sampledOnly: true, samplingPreparation: preparation)
        }
    }

    final class Preparation: VulkanSamplingPreparation, @unchecked Sendable {
        var requiredQueueFlags: CommandQueueFlags {
            .compute.union(source.samplingPreparation?.requiredQueueFlags ?? [])
        }
        var pipelineStages: VkPipelineStageFlags2 {
            VK_PIPELINE_STAGE_2_COMPUTE_SHADER_BIT | (source.samplingPreparation?.pipelineStages ?? 0)
        }
        let converter: Converter
        let source: VulkanImageViewBacking
        let destination: VulkanImage
        let descriptors: [VulkanDescriptorSet]

        init(converter: Converter, source: VulkanImageViewBacking, destination: VulkanImage,
             descriptors: [VulkanDescriptorSet]) {
            self.converter = converter
            self.source = source
            self.destination = destination
            self.descriptors = descriptors
        }

        func encode(commandBuffer: VkCommandBuffer, queueFamily: UInt32) {
            source.samplingPreparation?.encode(commandBuffer: commandBuffer, queueFamily: queueFamily)
            let image = source.image!
            image.setLayout(VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL, discardOldLayout: false,
                            accessMask: VK_ACCESS_2_SHADER_READ_BIT,
                            stageBegin: VK_PIPELINE_STAGE_2_COMPUTE_SHADER_BIT,
                            stageEnd: VK_PIPELINE_STAGE_2_COMPUTE_SHADER_BIT,
                            queueFamilyIndex: queueFamily, commandBuffer: commandBuffer)
            destination.setLayout(VK_IMAGE_LAYOUT_GENERAL, discardOldLayout: true,
                                  accessMask: VK_ACCESS_2_SHADER_WRITE_BIT,
                                  stageBegin: VK_PIPELINE_STAGE_2_COMPUTE_SHADER_BIT,
                                  stageEnd: VK_PIPELINE_STAGE_2_COMPUTE_SHADER_BIT,
                                  queueFamilyIndex: queueFamily, commandBuffer: commandBuffer)
            vkCmdBindPipeline(commandBuffer, VK_PIPELINE_BIND_POINT_COMPUTE, converter.pipeline.pipeline)
            for (index, descriptor) in descriptors.enumerated() {
                var set: VkDescriptorSet? = descriptor.descriptorSet
                vkCmdBindDescriptorSets(commandBuffer, VK_PIPELINE_BIND_POINT_COMPUTE,
                    converter.pipeline.layout, 0, 1, &set, 0, nil)
                var level = UInt32(index)
                withUnsafeBytes(of: &level) {
                    vkCmdPushConstants(commandBuffer, converter.pipeline.layout,
                        UInt32(VK_SHADER_STAGE_COMPUTE_BIT.rawValue), 0, 4, $0.baseAddress)
                }
                let width = max(image.extent.width >> level, 1)
                let height = converter.dimensions == 1 ? 1 : max(image.extent.height >> level, 1)
                let depth = converter.dimensions == 3 ? max(image.extent.depth >> level, 1) : image.arrayLayers
                vkCmdDispatch(commandBuffer, (width + 7) / 8, (height + 7) / 8, depth)
            }
        }
    }
}
#endif
