//
//  File: VulkanImageView.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#if ENABLE_VULKAN
import Foundation
import Vulkan

final class VulkanImageView: Texture, @unchecked Sendable {
    let device: GraphicsDevice
    let parent: Texture?
    private let storage: VulkanTextureStorage
    private let view: VulkanTextureStorage.View
    private let viewID: TextureID?

    var revision: Revision {
        let source = storage.revision
        guard let viewID else { return source }
        return Revision(textureID: viewID, sharingGenerationOf: source)
    }

    func markContentChanged() {
        storage.markContentChanged()
    }

    let width: Int
    let height: Int
    let depth: Int
    let mipmapCount: Int
    let arrayLength: Int
    let sampleCount: Int
    let type: TextureType
    let pixelFormat: PixelFormat
    let isTransient: Bool

    convenience init(backing: VulkanImageViewBacking, descriptor: TextureDescriptor? = nil) {
        let image = backing.image!
        let storage = VulkanTextureStorage(image: image, descriptor: descriptor)
        self.init(storage: storage, view: storage.register(backing), parent: nil)
    }

    private init(storage: VulkanTextureStorage, view: VulkanTextureStorage.View,
                 parent: VulkanImageView?) {
        let backing = storage.backing(for: view)!
        let image = backing.image!
        self.storage = storage
        self.view = view
        self.parent = parent
        self.viewID = parent == nil ? nil : TextureID()
        self.device = image.device
        self.width = image.width
        self.height = image.height
        self.depth = image.depth
        self.mipmapCount = image.mipmapCount
        self.arrayLength = image.arrayLength
        self.sampleCount = image.sampleCount
        self.type = image.type
        self.pixelFormat = backing.pixelFormat
        self.isTransient = image.isTransient
    }

    // Every receiving path captures a lease, never a mutable texture identity.
    func captureBacking() -> VulkanImageViewBacking {
        guard let backing = storage.backing(for: view) else {
            preconditionFailure("Restore texture storage before recording a GPU use.")
        }
        return backing
    }

    var swizzle: TextureSwizzle { view.swizzle }
    var sampledOnly: Bool { view.sampledOnly }

    var image: VulkanImage? { storage.backing(for: view)?.image }
    var imageView: VkImageView { captureBacking().imageView }

    // Swapchain synchronization remains owned by its existing external resource path.
    var waitSemaphore: VkSemaphore? {
        get { captureBacking().waitSemaphore }
        set { captureBacking().waitSemaphore = newValue }
    }
    var signalSemaphore: VkSemaphore? {
        get { captureBacking().signalSemaphore }
        set { captureBacking().signalSemaphore = newValue }
    }

    var allocatedSize: Int {
        let image = self.image
        if let allocation = image?.heapAllocation { return allocation.range.count }
        return Int(image?.allocation?.block.size ?? 0)
    }

    func setPurgeableState(_ state: TexturePurgeableState) -> TexturePurgeableState {
        storage.setPurgeableState(state)
    }

    var isAliasable: Bool { image?.heapAllocation?.isAliasable ?? false }
    func makeAliasable() { image?.heapAllocation?.makeAliasable() }

    func makeTextureView(pixelFormat: PixelFormat) -> Texture? {
        guard let view = storage.makeView(format: pixelFormat, swizzle: view.swizzle,
                                          sampledOnly: view.sampledOnly) else { return nil }
        return VulkanImageView(storage: storage, view: view, parent: self)
    }

    func makeSampledTextureView(pixelFormat: PixelFormat) -> Texture? {
        if (pixelFormat == .r8Unorm_srgb || pixelFormat == .rg8Unorm_srgb) && pixelFormat != self.pixelFormat {
            return VulkanSampledTextureView(parent: self, pixelFormat: pixelFormat)
        }
        return makeTextureView(pixelFormat: pixelFormat)
    }

    func makeSampledTextureView(pixelFormat: PixelFormat, swizzle: TextureSwizzle) -> Texture? {
        guard pixelFormat != .invalid, pixelFormat.bytesPerPixel == self.pixelFormat.bytesPerPixel else { return nil }
        if swizzle == .identity { return makeSampledTextureView(pixelFormat: pixelFormat) }
        guard pixelFormat.isColorFormat, self.pixelFormat.isColorFormat,
              let image, !isTransient,
              image.usage & UInt32(VK_IMAGE_USAGE_SAMPLED_BIT.rawValue) != 0 else { return nil }
        if (pixelFormat == .r8Unorm_srgb || pixelFormat == .rg8Unorm_srgb) && pixelFormat != self.pixelFormat {
            return VulkanSampledTextureView(parent: self, pixelFormat: pixelFormat, swizzle: swizzle)
        }
        guard let selected = storage.makeView(format: pixelFormat,
            swizzle: view.swizzle.appending(swizzle), sampledOnly: true) else { return nil }
        return VulkanImageView(storage: storage, view: selected, parent: self)
    }
}
#endif
