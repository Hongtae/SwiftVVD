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

    func setBuffer(_ buffer: GPUBuffer?, offset: Int, length: Int, binding: Int) {
        self.setBufferArray([buffer.map { BufferBindingInfo(buffer: $0, offset: offset, length: length) }],
                            binding: binding)
    }

    func setBufferArray(_ buffers: [BufferBindingInfo?], binding: Int) {
        guard !buffers.isEmpty else { return }
        updateBinding(binding) { value in
            switch value.descriptorType {
            case VK_DESCRIPTOR_TYPE_UNIFORM_TEXEL_BUFFER,
                 VK_DESCRIPTOR_TYPE_STORAGE_TEXEL_BUFFER,
                 VK_DESCRIPTOR_TYPE_UNIFORM_BUFFER,
                 VK_DESCRIPTOR_TYPE_STORAGE_BUFFER,
                 VK_DESCRIPTOR_TYPE_UNIFORM_BUFFER_DYNAMIC,
                 VK_DESCRIPTOR_TYPE_STORAGE_BUFFER_DYNAMIC:
                let selected = buffers.prefix(value.arrayLength)
                precondition(!selected.contains(where: { $0 == nil }) || device.features.contains(.nullResourceBindings),
                             "This device does not support null resource bindings.")
                value.value = .buffers(selected.map { info in
                    guard let info else { return nil }
                    let resource = info.buffer as! VulkanBufferView
                    return VulkanDescriptorBinding.Buffer(resource: resource, view: resource.captureBacking(),
                                                          offset: info.offset, length: info.length)
                })
            default:
                Log.err("Invalid buffer descriptor type.")
                assertionFailure("Invalid buffer descriptor type.")
            }
        }
    }

    func setTexture(_ texture: Texture?, binding: Int) {
        self.setTextureArray([texture], binding: binding)
    }

    func setTextureArray(_ textures: [Texture?], binding: Int) {
        guard !textures.isEmpty else { return }
        updateBinding(binding) { value in
            let selected = textures.prefix(value.arrayLength)
            if selected.contains(where: { $0 == nil }) {
                precondition(device.features.contains(.nullResourceBindings),
                             "This device does not support null resource bindings.")
                precondition(value.descriptorType == VK_DESCRIPTOR_TYPE_SAMPLED_IMAGE ||
                             value.descriptorType == VK_DESCRIPTOR_TYPE_STORAGE_IMAGE ||
                             value.descriptorType == VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER,
                             "This descriptor type does not support a null image view.")
            }
            let views: [VulkanDescriptorBinding.Texture?] = selected.map { texture in
                guard let texture else { return nil }
                if let bufferView = texture as? VulkanBufferTextureView {
                    precondition(value.descriptorType == VK_DESCRIPTOR_TYPE_SAMPLED_IMAGE ||
                                 value.descriptorType == VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER,
                                 "A buffer texture cannot be used as storage or an attachment.")
                    return VulkanDescriptorBinding.Texture(bufferView: bufferView,
                        backing: bufferView.source.captureBacking())
                }
                if let sampled = texture as? VulkanSampledTextureView {
                    precondition(value.descriptorType == VK_DESCRIPTOR_TYPE_SAMPLED_IMAGE ||
                                 value.descriptorType == VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER,
                                 "A sampled texture view cannot be used as storage or an attachment.")
                    return VulkanDescriptorBinding.Texture(view: sampled.parent.captureBacking(),
                                                           samplingConverter: sampled.converter, swizzle: sampled.swizzle)
                }
                let view = texture as! VulkanImageView
                if view.sampledOnly {
                    precondition(value.descriptorType == VK_DESCRIPTOR_TYPE_SAMPLED_IMAGE ||
                                 value.descriptorType == VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER,
                                 "A sampled texture view cannot be used as storage or an attachment.")
                }
                return VulkanDescriptorBinding.Texture(view: view.captureBacking())
            }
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
                var textures: [VulkanDescriptorBinding.Texture?] = []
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

    func makeDescriptorSet() -> VulkanDescriptorSet? {
        let values = bindings.withLock { $0 }
        let device = self.device as! VulkanGraphicsDevice
        let resolved = values.compactMap { $0.materializingSampledViews() }
        guard resolved.count == values.count,
              let descriptorSet = device.makeDescriptorSet(layout: layout) else { return nil }
        descriptorSet.updateBindings(resolved)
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
