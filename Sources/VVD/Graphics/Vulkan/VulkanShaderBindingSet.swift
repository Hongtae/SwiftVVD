//
//  File: VulkanShaderBindingSet.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#if ENABLE_VULKAN
import Foundation
import Synchronization
import Vulkan

final class VulkanShaderBindingSet: ShaderBindingSet, @unchecked Sendable {
    let device: GraphicsDevice
    let layout: VulkanDescriptorSetLayout
    private let bindings: Mutex<[VulkanDescriptorBinding]>

    init(device: VulkanGraphicsDevice, layout: VulkanDescriptorSetLayout) {
        self.device = device
        self.layout = layout
        self.bindings = Mutex(layout.bindings.map { VulkanDescriptorBinding(layoutBinding: $0) })
    }

    func setBuffer(_ buffer: GPUBuffer, offset: Int, length: Int, binding: Int) {
        self.setBufferArray([BufferBindingInfo(buffer: buffer, offset: offset, length: length)], binding: binding)
    }

    func setBufferArray(_ buffers: [BufferBindingInfo], binding: Int) {
        updateBinding(binding) { value in
            switch value.descriptorType {
            case VK_DESCRIPTOR_TYPE_UNIFORM_TEXEL_BUFFER,
                 VK_DESCRIPTOR_TYPE_STORAGE_TEXEL_BUFFER,
                 VK_DESCRIPTOR_TYPE_UNIFORM_BUFFER,
                 VK_DESCRIPTOR_TYPE_STORAGE_BUFFER,
                 VK_DESCRIPTOR_TYPE_UNIFORM_BUFFER_DYNAMIC,
                 VK_DESCRIPTOR_TYPE_STORAGE_BUFFER_DYNAMIC:
                value.value = .buffers(buffers.prefix(value.arrayLength).map {
                    VulkanDescriptorBinding.Buffer(view: $0.buffer as! VulkanBufferView,
                                                   offset: $0.offset, length: $0.length)
                })
            default:
                Log.err("Invalid buffer descriptor type.")
                assertionFailure("Invalid buffer descriptor type.")
            }
        }
    }

    func setTexture(_ texture: Texture, binding: Int) {
        self.setTextureArray([texture], binding: binding)
    }

    func setTextureArray(_ textures: [Texture], binding: Int) {
        updateBinding(binding) { value in
            let views = textures.prefix(value.arrayLength).map { $0 as! VulkanImageView }
            switch value.descriptorType {
            case VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER:
                // Texture and sampler setters can arrive independently, in either order.
                var samplers: [VulkanSampler] = []
                if case .textureSamplers(_, let captured)? = value.value { samplers = captured }
                value.value = .textureSamplers(textures: views, samplers: samplers)
            case VK_DESCRIPTOR_TYPE_SAMPLED_IMAGE,
                 VK_DESCRIPTOR_TYPE_STORAGE_IMAGE,
                 VK_DESCRIPTOR_TYPE_INPUT_ATTACHMENT:
                value.value = .textures(views)
            default:
                Log.err("Invalid texture descriptor type.")
                assertionFailure("Invalid texture descriptor type.")
            }
        }
    }

    func setSamplerState(_ sampler: SamplerState, binding: Int) {
        self.setSamplerStateArray([sampler], binding: binding)
    }

    func setSamplerStateArray(_ samplers: [SamplerState], binding: Int) {
        updateBinding(binding) { value in
            let samplers = samplers.prefix(value.arrayLength).map { $0 as! VulkanSampler }
            switch value.descriptorType {
            case VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER:
                var textures: [VulkanImageView] = []
                if case .textureSamplers(let captured, _)? = value.value { textures = captured }
                value.value = .textureSamplers(textures: textures, samplers: samplers)
            case VK_DESCRIPTOR_TYPE_SAMPLER:
                value.value = .samplers(samplers)
            default:
                Log.err("Invalid sampler descriptor type.")
                assertionFailure("Invalid sampler descriptor type.")
            }
        }
    }

    func makeDescriptorSet() -> VulkanDescriptorSet {
        let values = bindings.withLock { $0 }
        let device = self.device as! VulkanGraphicsDevice
        let descriptorSet = device.makeDescriptorSet(layout: layout)!
        descriptorSet.updateBindings(values)
        return descriptorSet
    }

    private func updateBinding(_ binding: Int, _ update: (inout VulkanDescriptorBinding) -> Void) {
        bindings.withLock { bindings in
            if let index = bindings.firstIndex(where: { $0.binding == binding }) {
                update(&bindings[index])
            }
        }
    }
}
#endif //if ENABLE_VULKAN
