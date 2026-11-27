//
//  File: VulkanImage.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#if ENABLE_VULKAN
import Foundation
import Vulkan

final class VulkanImage {

    var image: VkImage?
    var imageType: VkImageType
    let createFlags: VkImageCreateFlags
    var format: VkFormat
    var extent: VkExtent3D
    var mipLevels: UInt32
    var arrayLayers: UInt32
    var samples: Int32
    var usage: VkImageUsageFlags
 
    let allocation: VulkanMemoryAllocation?
    let heapAllocation: VulkanTextureHeapAllocation?
    let device: GraphicsDevice

    var isTransient: Bool {
        if let flags = allocation?.block.propertyFlags, flags & UInt32(VK_MEMORY_PROPERTY_LAZILY_ALLOCATED_BIT.rawValue) != 0 {
            return true
        }
        return usage & UInt32(VK_IMAGE_USAGE_TRANSIENT_ATTACHMENT_BIT.rawValue) != 0
    }

    fileprivate struct LayoutAccessInfo {
        var layout: VkImageLayout
        var accessMask: VkAccessFlags2
        var stageMaskBegin: VkPipelineStageFlags2
        var stageMaskEnd: VkPipelineStageFlags2
        var queueFamilyIndex: UInt32
        var queue: VulkanCommandQueue? = nil
        var lastUpdatedThread: Platform.ThreadID
    }
    private let layoutLock = NSLock()
    private var layoutInfo: LayoutAccessInfo
    // A submitted release survives a failed consumer submission. Keep its
    // matching acquire and signal until a later consumer accepts ownership.
    private var pendingOwnership: OwnershipTransfer?

    final class OwnershipTransfer {
        fileprivate let state: LayoutAccessInfo
        fileprivate let barrier: VkImageMemoryBarrier2
        private let source: VulkanCommandQueue
        private let previous: OwnershipTransfer?
        private(set) var ready: VulkanTimelineSemaphore?

        fileprivate init(state: LayoutAccessInfo, barrier: VkImageMemoryBarrier2,
                         source: VulkanCommandQueue, previous: OwnershipTransfer?) {
            self.state = state
            self.barrier = barrier
            self.source = source
            self.previous = previous
        }

        func submit(image: VulkanImage) throws(CommandBufferError) {
            guard let commands = source.makeCommandBuffer(),
                  let semaphore = source.device.makeSemaphore() as? VulkanTimelineSemaphore,
                  let encoder = commands.makeCopyCommandEncoder() as? VulkanCopyCommandEncoder else {
                throw .submissionFailed(message: "Unable to prepare an image ownership release.")
            }
            encoder.callback { image.accessHeap(in: $0) }
            if let previous {
                guard let ready = previous.ready else {
                    throw .submissionFailed(message: "Previous image ownership release has no completion signal.")
                }
                encoder.waitSemaphore(ready.semaphore, value: 1, flags: VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT)
                var acquire = previous.barrier
                acquire.srcAccessMask = VK_ACCESS_2_NONE
                acquire.srcStageMask = VK_PIPELINE_STAGE_2_NONE
                acquire.dstAccessMask = VK_ACCESS_2_MEMORY_READ_BIT | VK_ACCESS_2_MEMORY_WRITE_BIT
                acquire.dstStageMask = VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT
                encoder.callback { VulkanImage.encodeBarrier(acquire, in: $0) }
            }
            var release = barrier
            release.dstAccessMask = VK_ACCESS_2_NONE
            release.dstStageMask = VK_PIPELINE_STAGE_2_NONE
            encoder.callback { VulkanImage.encodeBarrier(release, in: $0) }
            encoder.endEncoding()
            commands.encodeSignalSemaphore(semaphore, value: 1)
            // Completion only keeps these submitted-resource leases alive;
            // it does not access their mutable ownership state.
            let leases = UnsafeSendableBox((image, previous))
            commands.addCompletedHandler { _ in
                withExtendedLifetime(leases) {}
            }
            try commands.commit()
            ready = semaphore
        }
    }

    static func encodeBarrier(_ barrier: VkImageMemoryBarrier2, in commandBuffer: VkCommandBuffer) {
        withUnsafePointer(to: barrier) { pointer in
            var dependency = VkDependencyInfo()
            dependency.sType = VK_STRUCTURE_TYPE_DEPENDENCY_INFO
            dependency.imageMemoryBarrierCount = 1
            dependency.pImageMemoryBarriers = pointer
            vkCmdPipelineBarrier2(commandBuffer, &dependency)
        }
    }

    private func accessHeap(in commandBuffer: VkCommandBuffer) {
        if let heapAllocation {
            guard let accesses = VulkanCommandBuffer.heapAccesses else {
                preconditionFailure("Heap image accesses require their command submission context.")
            }
            accesses.access(heapAllocation, in: commandBuffer)
        }
    }

    func didReleaseOwnership(_ transfer: OwnershipTransfer) {
        layoutLock.withLock { pendingOwnership = transfer }
    }

    func didAcquireOwnership() {
        layoutLock.withLock { pendingOwnership = nil }
    }

    func recoverReleasedOwnership() {
        layoutLock.withLock {
            if let pendingOwnership { layoutInfo = pendingOwnership.state }
        }
    }

    convenience init(device: VulkanGraphicsDevice, memory: VulkanMemoryBlock,
                     image: VkImage, imageCreateInfo: VkImageCreateInfo) {
        self.init(allocation: VulkanMemoryAllocation(device: device, taking: memory),
                  image: image, imageCreateInfo: imageCreateInfo)
    }

    init(allocation: VulkanMemoryAllocation, image: VkImage,
         imageCreateInfo: VkImageCreateInfo,
         heapAllocation: VulkanTextureHeapAllocation? = nil) {
        self.device = allocation.device
        self.allocation = allocation
        self.heapAllocation = heapAllocation

        self.image = image
        self.imageType = imageCreateInfo.imageType
        self.createFlags = imageCreateInfo.flags
        self.format = imageCreateInfo.format
        self.extent = imageCreateInfo.extent
        self.mipLevels = imageCreateInfo.mipLevels
        self.arrayLayers = imageCreateInfo.arrayLayers
        self.samples = Int32(imageCreateInfo.samples.rawValue)
        self.usage = imageCreateInfo.usage

        self.layoutInfo = LayoutAccessInfo(layout: imageCreateInfo.initialLayout,
                                           accessMask: VK_ACCESS_2_NONE,
                                           stageMaskBegin: VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT,
                                           stageMaskEnd: VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT,
                                           queueFamilyIndex: VK_QUEUE_FAMILY_IGNORED,
                                           lastUpdatedThread: 0)

        if layoutInfo.layout == VK_IMAGE_LAYOUT_UNDEFINED || layoutInfo.layout == VK_IMAGE_LAYOUT_PREINITIALIZED {
            layoutInfo.stageMaskEnd = VK_PIPELINE_STAGE_2_HOST_BIT
        }

        assert(extent.width > 0)
        assert(extent.height > 0)
        assert(extent.depth > 0)
        assert(mipLevels > 0)
        assert(arrayLayers > 0)
        assert(samples > 0)
        assert(format != VK_FORMAT_UNDEFINED)
    }

    init(device: VulkanGraphicsDevice, image: VkImage) {
        self.device = device
        self.allocation = nil
        self.heapAllocation = nil
        
        self.image = image

        self.imageType = VK_IMAGE_TYPE_1D
        self.createFlags = 0
        self.format = VK_FORMAT_UNDEFINED
        self.extent = VkExtent3D(width: 0, height: 0, depth: 0)
        self.mipLevels = 1
        self.arrayLayers = 1
        self.samples = 1
        self.usage = 0

        self.layoutInfo = LayoutAccessInfo(layout: VK_IMAGE_LAYOUT_UNDEFINED,
                                           accessMask: VK_ACCESS_2_NONE,
                                           stageMaskBegin: VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT,
                                           stageMaskEnd: VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT,
                                           queueFamilyIndex: VK_QUEUE_FAMILY_IGNORED,
                                           lastUpdatedThread: 0)
    }

    deinit {
        if let image = self.image {
            let device = self.device as! VulkanGraphicsDevice
            vkDestroyImage(device.device, image, device.allocationCallbacks)
        }
        // Stored owners are released after the image handle is destroyed.
        // Other images or explicit leases can keep the allocation alive.
    }

    func makeImageView(format: PixelFormat, descriptor: TextureDescriptor? = nil) -> VulkanImageView? {
        guard let backing = makeViewBacking(format: format) else { return nil }
        return VulkanImageView(backing: backing, descriptor: descriptor)
    }

    func makeViewBacking(format: PixelFormat, baseMip: UInt32 = 0, levelCount: UInt32? = nil,
                         viewType: VkImageViewType? = nil, usage: VkImageUsageFlags? = nil,
                         swizzle: TextureSwizzle = .identity, sampledOnly: Bool = false,
                         samplingPreparation: (any VulkanSamplingPreparation)? = nil) -> VulkanImageViewBacking? {
        if self.usage & (UInt32(VK_IMAGE_USAGE_SAMPLED_BIT.rawValue) |
                         UInt32(VK_IMAGE_USAGE_STORAGE_BIT.rawValue) |
                         UInt32(VK_IMAGE_USAGE_INPUT_ATTACHMENT_BIT.rawValue) |
                         UInt32(VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT.rawValue) |
                         UInt32(VK_IMAGE_USAGE_DEPTH_STENCIL_ATTACHMENT_BIT.rawValue)) != 0 {

            var imageViewCreateInfo = VkImageViewCreateInfo()
            imageViewCreateInfo.sType = VK_STRUCTURE_TYPE_IMAGE_VIEW_CREATE_INFO
            imageViewCreateInfo.image = self.image

            switch self.type {
            case .type1D:
                if self.arrayLayers > 1 {
                    imageViewCreateInfo.viewType = VK_IMAGE_VIEW_TYPE_1D_ARRAY
                } else {
                    imageViewCreateInfo.viewType = VK_IMAGE_VIEW_TYPE_1D
                }
            case .type2D:
                if self.arrayLayers > 1 {
                    imageViewCreateInfo.viewType = VK_IMAGE_VIEW_TYPE_2D_ARRAY
                } else {
                    imageViewCreateInfo.viewType = VK_IMAGE_VIEW_TYPE_2D
                }
            case .type3D:
                imageViewCreateInfo.viewType = VK_IMAGE_VIEW_TYPE_3D
            case .typeCube:
                if self.arrayLayers > 6 {
                    imageViewCreateInfo.viewType = VK_IMAGE_VIEW_TYPE_CUBE_ARRAY
                } else {
                    imageViewCreateInfo.viewType = VK_IMAGE_VIEW_TYPE_CUBE
                }
            default:
                assertionFailure("Unknown texture type!")
                return nil
            }

            imageViewCreateInfo.format = format.vkFormat()
            if let viewType { imageViewCreateInfo.viewType = viewType }
            imageViewCreateInfo.components = VkComponentMapping(
                r: swizzle.red.vkComponent,
                g: swizzle.green.vkComponent,
                b: swizzle.blue.vkComponent,
                a: swizzle.alpha.vkComponent)

            let pixelFormat = self.pixelFormat
            if pixelFormat.isColorFormat {
                imageViewCreateInfo.subresourceRange.aspectMask |= UInt32(VK_IMAGE_ASPECT_COLOR_BIT.rawValue)
            }
            if pixelFormat.isDepthFormat {
                imageViewCreateInfo.subresourceRange.aspectMask |= UInt32(VK_IMAGE_ASPECT_DEPTH_BIT.rawValue)
            }
            if pixelFormat.isStencilFormat {
                imageViewCreateInfo.subresourceRange.aspectMask |= UInt32(VK_IMAGE_ASPECT_STENCIL_BIT.rawValue)
            }

            imageViewCreateInfo.subresourceRange.baseMipLevel = baseMip
            imageViewCreateInfo.subresourceRange.baseArrayLayer = 0
            imageViewCreateInfo.subresourceRange.layerCount = self.arrayLayers
            imageViewCreateInfo.subresourceRange.levelCount = levelCount ?? self.mipLevels

            var imageView: VkImageView? = nil
            let device = self.device as! VulkanGraphicsDevice
            var viewUsage = VkImageViewUsageCreateInfo()
            viewUsage.sType = VK_STRUCTURE_TYPE_IMAGE_VIEW_USAGE_CREATE_INFO
            viewUsage.usage = usage ?? self.usage
            let result = withUnsafePointer(to: &viewUsage) {
                imageViewCreateInfo.pNext = usage == nil ? nil : UnsafeRawPointer($0)
                return vkCreateImageView(device.device, &imageViewCreateInfo, device.allocationCallbacks, &imageView)
            }
            if result != VK_SUCCESS {
               Log.err("vkCreateImageView failed: \(result)")
               return nil
            }
            return VulkanImageViewBacking(image: self, imageView: imageView!, pixelFormat: format,
                                          swizzle: swizzle, sampledOnly: sampledOnly,
                                          samplingPreparation: samplingPreparation)
        }
        return nil
    }
    
    @discardableResult
    func setLayout(_ layout: VkImageLayout,
                   discardOldLayout: Bool,
                   accessMask: VkAccessFlags2,
                   stageBegin: VkPipelineStageFlags2, // this barrier's dst-stage
                   stageEnd: VkPipelineStageFlags2,   // next barrier's src-stage
                   queueFamilyIndex: UInt32 = VK_QUEUE_FAMILY_IGNORED,
                   commandBuffer: VkCommandBuffer) -> VkImageLayout {
        assert(layout != VK_IMAGE_LAYOUT_UNDEFINED)
        assert(layout != VK_IMAGE_LAYOUT_PREINITIALIZED)

        self.layoutLock.lock()
        defer { self.layoutLock.unlock() }
        guard let ownership = VulkanCommandBuffer.imageOwnership else {
            preconditionFailure("Image transitions require their command submission context.")
        }
        let queue = ownership.queue
        precondition(queueFamilyIndex == queue.family.familyIndex)
        accessHeap(in: commandBuffer)

        var barrier = VkImageMemoryBarrier2()
        barrier.sType = VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER_2
        barrier.srcAccessMask = layoutInfo.accessMask
        barrier.dstAccessMask = accessMask
        barrier.oldLayout = discardOldLayout ? VK_IMAGE_LAYOUT_UNDEFINED : layoutInfo.layout
        barrier.newLayout = layout
        barrier.srcQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED
        barrier.dstQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED
        barrier.image = image

        let pixelFormat = self.pixelFormat
        if pixelFormat.isColorFormat {
            barrier.subresourceRange.aspectMask = VkImageAspectFlags(VK_IMAGE_ASPECT_COLOR_BIT.rawValue)
        } else {
            if pixelFormat.isDepthFormat {
                barrier.subresourceRange.aspectMask |= UInt32(VK_IMAGE_ASPECT_DEPTH_BIT.rawValue)
            }
            if pixelFormat.isStencilFormat {
                barrier.subresourceRange.aspectMask |= UInt32(VK_IMAGE_ASPECT_STENCIL_BIT.rawValue)
            }
        }
        barrier.subresourceRange.baseMipLevel = 0
        barrier.subresourceRange.levelCount = VK_REMAINING_MIP_LEVELS
        barrier.subresourceRange.baseArrayLayer = 0
        barrier.subresourceRange.layerCount = VK_REMAINING_ARRAY_LAYERS

        barrier.srcStageMask = self.layoutInfo.stageMaskEnd

        if barrier.srcStageMask == VK_PIPELINE_STAGE_2_BOTTOM_OF_PIPE_BIT  {
            barrier.srcStageMask = VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT
        }
        if heapAllocation != nil {
            // A layout transition can itself access aliased memory. Join the
            // preceding whole-memory dependency, not just this image's most
            // recent stage; another image can have read the same backing.
            barrier.srcStageMask = VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT
            barrier.srcAccessMask = VK_ACCESS_2_MEMORY_READ_BIT | VK_ACCESS_2_MEMORY_WRITE_BIT
        }
        barrier.dstStageMask = stageBegin

        let pending = ownership.contains(self) ? nil : pendingOwnership
        if let pending, pending.state.queueFamilyIndex == queueFamilyIndex {
            guard let ready = pending.ready else {
                preconditionFailure("An ownership acquire requires its submitted release.")
            }
            var acquire = pending.barrier
            acquire.srcAccessMask = VK_ACCESS_2_NONE
            acquire.srcStageMask = VK_PIPELINE_STAGE_2_NONE
            acquire.dstAccessMask = VK_ACCESS_2_MEMORY_READ_BIT | VK_ACCESS_2_MEMORY_WRITE_BIT
            acquire.dstStageMask = VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT
            Self.encodeBarrier(acquire, in: commandBuffer)
            ownership.acquire(self, waitingFor: ready)
        }
        if let source = layoutInfo.queue, source.family.familyIndex != queueFamilyIndex {
            // Both halves use the same layouts and range. Discarding contents
            // does not replace the ownership release on the previous family.
            barrier.oldLayout = layoutInfo.layout
            barrier.srcQueueFamilyIndex = source.family.familyIndex
            barrier.dstQueueFamilyIndex = queueFamilyIndex
            if pending != nil {
                barrier.srcAccessMask = VK_ACCESS_2_MEMORY_READ_BIT | VK_ACCESS_2_MEMORY_WRITE_BIT
                barrier.srcStageMask = VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT
            }
            var acquiredState = layoutInfo
            acquiredState.layout = layout
            acquiredState.accessMask = accessMask
            acquiredState.stageMaskBegin = stageBegin
            acquiredState.stageMaskEnd = stageEnd
            acquiredState.queueFamilyIndex = queueFamilyIndex
            acquiredState.queue = queue
            acquiredState.lastUpdatedThread = Platform.currentThreadID()
            let transfer = OwnershipTransfer(state: acquiredState, barrier: barrier,
                                             source: source, previous: pending)
            ownership.transfer(self, using: transfer)
            var acquire = barrier
            acquire.srcAccessMask = VK_ACCESS_2_NONE
            acquire.srcStageMask = VK_PIPELINE_STAGE_2_NONE
            Self.encodeBarrier(acquire, in: commandBuffer)
        } else {
            Self.encodeBarrier(barrier, in: commandBuffer)
        }

        let oldLayoutInfo = self.layoutInfo
        self.layoutInfo.layout = layout
        self.layoutInfo.stageMaskBegin = stageBegin
        self.layoutInfo.stageMaskEnd = stageEnd
        self.layoutInfo.accessMask = accessMask
        self.layoutInfo.queueFamilyIndex = queueFamilyIndex
        self.layoutInfo.queue = queue
        self.layoutInfo.lastUpdatedThread = Platform.currentThreadID()

        if let recovery = VulkanCommandBuffer.recovery {
            recovery.addHandler { [weak self] in
                guard let self = self else { return }
                self.layoutLock.withLock {
                    if self.layoutInfo.lastUpdatedThread != Platform.currentThreadID() {
                        Log.err("VulkanImage layout recovery failed: accessed from different thread.")
                        return
                    }
                    self.layoutInfo = oldLayoutInfo
                }
            }
        }
        return oldLayoutInfo.layout
    }

    func layout() -> VkImageLayout {
        self.layoutLock.withLock { self.layoutInfo.layout }
    }

#if DEBUG
    // When a submit waits on a later timeline signal, Khronos layer 1.4.363
    // can still report its writes as pending after the host observes its fence.
    // Reuse the last queue for the readback barrier and copy only when it can
    // perform the copy and no queue family ownership transfer is pending or needed.
    //
    // TODO(Vulkan SDK): When upgrading from 1.4.363.1, confirm the packaged layer
    // includes the fence fix below. Disable this workaround and rerun both tests
    // on independent queues in Debug with synchronization validation enabled:
    //   testPendingBitmapUploadAndCachedViewWaitForRealProducerQueue
    //   testCopyWaitsForTheDefaultMaskFromAnotherQueue
    // If both pass without hazards, remove this method and its call in
    // GraphicsDeviceContext.makeCPUAccessible(texture:timeout:).
    // https://github.com/KhronosGroup/Vulkan-ValidationLayers/pull/13718
    func workaround_syncval_1_4_363_readbackQueue(defaultingTo queue: any CommandQueue) -> any CommandQueue {
        // The SDK's enumerated layer version also covers Debug runs with validation disabled.
        guard let copyQueue = queue as? VulkanCommandQueue,
              let device = device as? VulkanGraphicsDevice,
              device.instance.layers["VK_LAYER_KHRONOS_validation"]?.specVersion == VK_MAKE_VERSION(1, 4, 363) else {
            return queue
        }
        return device.submissionLock.withLock {
            layoutLock.withLock {
                guard pendingOwnership == nil, let lastQueue = layoutInfo.queue,
                      lastQueue.family === copyQueue.family, lastQueue.flags.contains(.copy) else { return queue }
                return lastQueue
            }
        }
    }
#endif

    var width: Int       { Int(self.extent.width) }
    var height: Int      { Int(self.extent.height) }
    var depth: Int       { Int(self.extent.depth) }
    var mipmapCount: Int { Int(self.mipLevels) }
    var arrayLength: Int { type == .typeCube ? Int(arrayLayers / 6) : Int(arrayLayers) }
    var sampleCount: Int { Int(self.samples) }

    var type: TextureType {
        if createFlags & UInt32(VK_IMAGE_CREATE_CUBE_COMPATIBLE_BIT.rawValue) != 0 { return .typeCube }
        return switch self.imageType {
        case VK_IMAGE_TYPE_1D:  .type1D
        case VK_IMAGE_TYPE_2D:  .type2D
        case VK_IMAGE_TYPE_3D:  .type3D
        default:                .unknown
        }
    }
    var pixelFormat: PixelFormat { .from(vkFormat: self.format) }

    static func commonAccessMask(forLayout layout: VkImageLayout) -> VkAccessFlags2 {
        switch layout {
        case VK_IMAGE_LAYOUT_UNDEFINED:
            return VK_ACCESS_2_NONE
        case VK_IMAGE_LAYOUT_GENERAL:
            return VK_ACCESS_2_SHADER_READ_BIT | VK_ACCESS_2_SHADER_WRITE_BIT
        case VK_IMAGE_LAYOUT_PREINITIALIZED:
            return VK_ACCESS_2_HOST_WRITE_BIT
        case VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL:
            return VK_ACCESS_2_COLOR_ATTACHMENT_WRITE_BIT
        case VK_IMAGE_LAYOUT_DEPTH_STENCIL_ATTACHMENT_OPTIMAL:
            return VK_ACCESS_2_DEPTH_STENCIL_ATTACHMENT_WRITE_BIT
        case VK_IMAGE_LAYOUT_DEPTH_STENCIL_READ_ONLY_OPTIMAL,
             VK_IMAGE_LAYOUT_DEPTH_READ_ONLY_STENCIL_ATTACHMENT_OPTIMAL,
             VK_IMAGE_LAYOUT_DEPTH_ATTACHMENT_STENCIL_READ_ONLY_OPTIMAL:
            return VK_ACCESS_2_DEPTH_STENCIL_ATTACHMENT_READ_BIT
        case VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL:
            return VK_ACCESS_2_SHADER_READ_BIT
        case VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL:
            return VK_ACCESS_2_TRANSFER_READ_BIT
        case VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL:
            return VK_ACCESS_2_TRANSFER_WRITE_BIT
        case VK_IMAGE_LAYOUT_PRESENT_SRC_KHR:
            return VK_ACCESS_2_NONE
        default:
            return VK_ACCESS_2_NONE
        }
    }
}
private extension TextureSwizzle.Component {
    var vkComponent: VkComponentSwizzle {
        switch self {
        case .zero: VK_COMPONENT_SWIZZLE_ZERO
        case .one: VK_COMPONENT_SWIZZLE_ONE
        case .red: VK_COMPONENT_SWIZZLE_R
        case .green: VK_COMPONENT_SWIZZLE_G
        case .blue: VK_COMPONENT_SWIZZLE_B
        case .alpha: VK_COMPONENT_SWIZZLE_A
        }
    }
}

#endif //if ENABLE_VULKAN
