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
    struct Texture: Sendable {
        private enum Source: Sendable {
            case image(VulkanImageViewBacking, VulkanSampledTextureView.Converter?, TextureSwizzle)
            case buffer(VulkanBufferTextureView, VulkanBufferViewBacking)
        }
        private let source: Source

        init(view: VulkanImageViewBacking,
             samplingConverter: VulkanSampledTextureView.Converter? = nil,
             swizzle: TextureSwizzle = .identity) {
            source = .image(view, samplingConverter, swizzle)
        }

        init(bufferView: VulkanBufferTextureView, backing: VulkanBufferViewBacking) {
            source = .buffer(bufferView, backing)
        }

        var view: VulkanImageViewBacking {
            guard case .image(let view, _, _) = source else {
                preconditionFailure("Materialize a buffer texture before using its image view.")
            }
            return view
        }

        func materialized() -> Self? {
            switch source {
            case .image(let view, let converter, let swizzle):
                guard let converter else { return self }
                guard let expanded = converter.makeBacking(source: view, swizzle: swizzle) else { return nil }
                return Self(view: expanded)
            case .buffer(let view, let backing):
                guard let expanded = view.makeBacking(source: backing) else { return nil }
                return Self(view: expanded)
            }
        }
    }

    struct Buffer: Sendable {
        let resource: VulkanBufferView
        let view: VulkanBufferViewBacking
        let offset: Int
        let length: Int
    }

    enum Value: Sendable {
        case buffers([Buffer?])
        case textures([Texture?])
        case samplers([VulkanSampler])
        case textureSamplers(textures: [Texture?], samplers: [VulkanSampler])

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

    var imageViews: [VulkanImageViewBacking] {
        switch value {
        case .textures(let textures): textures.compactMap { $0?.view }
        case .textureSamplers(let textures, _): textures.prefix(count).compactMap { $0?.view }
        default: []
        }
    }

    func materializingSampledViews() -> Self? {
        func resolve(_ textures: [Texture?]) -> [Texture?]? {
            var resolved: [Texture?] = []
            resolved.reserveCapacity(textures.count)
            for texture in textures {
                if let texture {
                    // A failed conversion is not an explicitly empty slot.
                    guard let materialized = texture.materialized() else { return nil }
                    resolved.append(materialized)
                } else {
                    resolved.append(nil)
                }
            }
            return resolved
        }
        var result = self
        switch value {
        case .textures(let textures):
            guard let resolved = resolve(textures) else { return nil }
            result.value = .textures(resolved)
        case .textureSamplers(let textures, let samplers):
            guard let resolved = resolve(textures) else { return nil }
            result.value = .textureSamplers(textures: resolved, samplers: samplers)
        default: break
        }
        return result
    }
}
#endif //if ENABLE_VULKAN
