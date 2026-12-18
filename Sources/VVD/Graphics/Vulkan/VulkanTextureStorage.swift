//
//  File: VulkanTextureStorage.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#if ENABLE_VULKAN
import Foundation
import Synchronization
import Vulkan

// The root texture and its views share one purgeability state. Weak view
// registrations let discarded backing go without keeping dead views cached.
final class VulkanTextureStorage {
    final class View {
        let format: PixelFormat
        let swizzle: TextureSwizzle
        let sampledOnly: Bool
        fileprivate var backing: VulkanImageViewBacking?

        init(_ backing: VulkanImageViewBacking) {
            self.format = backing.pixelFormat
            self.swizzle = backing.swizzle
            self.sampledOnly = backing.sampledOnly
            self.backing = backing
        }
    }

    private struct WeakView {
        weak var value: View?
    }

    // The root snapshot survives backing replacement. Reading it does not
    // need to wait for image allocation or restoration of the native views.
    private let contentRevision = Mutex(TextureRevision(textureID: TextureID()))
    private let lock = NSLock()
    private let device: VulkanGraphicsDevice
    private let descriptor: TextureDescriptor?
    private var image: VulkanImage?
    private var state: TexturePurgeableState = .nonVolatile
    private var views: [WeakView] = []

    var revision: TextureRevision { contentRevision.withLock { $0 } }

    func markContentChanged() {
        contentRevision.withLock { $0 = $0.nextRevision() }
    }

    init(image: VulkanImage, descriptor: TextureDescriptor?) {
        self.device = image.device as! VulkanGraphicsDevice
        self.image = image
        self.descriptor = descriptor
    }

    func register(_ backing: VulkanImageViewBacking) -> View {
        lock.withLock {
            let view = View(backing)
            views.removeAll { $0.value == nil }
            views.append(WeakView(value: view))
            return view
        }
    }

    func makeView(format: PixelFormat, swizzle: TextureSwizzle = .identity,
                  sampledOnly: Bool = false) -> View? {
        lock.withLock {
            guard state == .nonVolatile,
                  let backing = image?.makeViewBacking(format: format,
                    usage: sampledOnly ? UInt32(VK_IMAGE_USAGE_SAMPLED_BIT.rawValue) : nil,
                    swizzle: swizzle, sampledOnly: sampledOnly) else { return nil }
            let view = View(backing)
            views.removeAll { $0.value == nil }
            views.append(WeakView(value: view))
            return view
        }
    }

    func backing(for view: View) -> VulkanImageViewBacking? {
        lock.withLock { view.backing }
    }

    func setPurgeableState(_ requested: TexturePurgeableState) -> TexturePurgeableState {
        lock.withLock {
            let previous = state
            guard let descriptor, requested != .keepCurrent else { return previous }
            switch requested {
            case .keepCurrent:
                break
            case .volatile, .empty:
                // Vulkan has no native purgeable allocation. Drop this owner's
                // leases now; recorded commands retain their original generation.
                for view in views { view.value?.backing = nil }
                image = nil
                state = .empty
            case .nonVolatile:
                guard state != .nonVolatile else { return previous }
                guard let replacement = device.makeImage(descriptor: descriptor) else { return previous }
                let liveViews = views.compactMap(\.value)
                var replacements: [VulkanImageViewBacking] = []
                for view in liveViews {
                    guard let backing = replacement.makeViewBacking(format: view.format,
                        usage: view.sampledOnly ? UInt32(VK_IMAGE_USAGE_SAMPLED_BIT.rawValue) : nil,
                        swizzle: view.swizzle, sampledOnly: view.sampledOnly) else {
                        return previous
                    }
                    replacements.append(backing)
                }
                // No view sees a partial restoration if allocation/view creation fails.
                for (view, backing) in zip(liveViews, replacements) { view.backing = backing }
                views = liveViews.map { WeakView(value: $0) }
                image = replacement
                state = .nonVolatile
            }
            return previous
        }
    }
}
#endif
