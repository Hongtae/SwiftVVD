//
//  File: VulkanTextureHeap.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#if ENABLE_VULKAN
import Foundation
import Vulkan

// A range lease is distinct from its image handle and the heap's pool block.
// The image destroys its handle before dropping this lease. Explicit aliasing
// releases only the range reservation; views and pending commands still keep
// the heap's backing allocation alive through this lease.
final class VulkanTextureHeapAllocation {
    let heap: VulkanTextureHeap
    let backing: VulkanTextureHeapBacking
    let range: Range<Int>
    private let lock = NSLock()
    private var released = false

    var isAliasable: Bool { lock.withLock { released } }

    var memoryOffset: UInt64 { backing.allocation.block.offset + UInt64(range.lowerBound) }

    init(heap: VulkanTextureHeap, backing: VulkanTextureHeapBacking, range: Range<Int>) {
        self.heap = heap
        self.backing = backing
        self.range = range
    }

    func makeAliasable() {
        lock.withLock {
            if !released {
                backing.release(range)
                released = true
            }
        }
    }

    deinit {
        makeAliasable()
        heap.releaseAllocation(in: backing)
    }
}

// Each backing owns one allocation generation. Old image leases continue to
// use its ranges and submission ledger after the heap discards that generation.
final class VulkanTextureHeapBacking {
    let allocation: VulkanMemoryAllocation
    let size: Int

    private let lock = NSLock()
    private var freeRanges: [Range<Int>]
    private var allocationCount = 0

    // GPU use survives range release/reallocation. This ledger is accessed
    // only under the device submission lock, independently of allocation.
    var submittedAccesses: [VulkanTextureHeapAccesses.RangeUse] = []

    var usedSize: Int {
        lock.withLock { size - freeRanges.reduce(0) { $0 + $1.count } }
    }

    init(allocation: VulkanMemoryAllocation, size: Int) {
        self.allocation = allocation
        self.size = size
        self.freeRanges = [0..<size]
    }

    func reserve(size: Int, alignment: UInt64) -> Range<Int>? {
        lock.withLock {
            for (index, range) in freeRanges.enumerated() {
                // Alignment is relative to VkDeviceMemory, not to the pool block.
                let absolute = allocation.block.offset + UInt64(range.lowerBound)
                let remainder = absolute % alignment
                let padding = remainder == 0 ? 0 : alignment - remainder
                guard padding <= UInt64(range.count),
                      size <= range.count - Int(padding) else { continue }
                let lower = range.lowerBound + Int(padding)
                let reserved = lower..<(lower + size)
                var remaining: [Range<Int>] = []
                if range.lowerBound < reserved.lowerBound {
                    remaining.append(range.lowerBound..<reserved.lowerBound)
                }
                if reserved.upperBound < range.upperBound {
                    remaining.append(reserved.upperBound..<range.upperBound)
                }
                freeRanges.replaceSubrange(index...index, with: remaining)
                allocationCount += 1
                return reserved
            }
            return nil
        }
    }

    fileprivate func release(_ range: Range<Int>) {
        lock.withLock {
            let index = freeRanges.firstIndex { $0.lowerBound > range.lowerBound } ?? freeRanges.count
            assert(index == 0 || freeRanges[index - 1].upperBound <= range.lowerBound)
            assert(index == freeRanges.count || range.upperBound <= freeRanges[index].lowerBound)
            freeRanges.insert(range, at: index)
            var mergeIndex = max(0, index - 1)
            while mergeIndex + 1 < freeRanges.count {
                if freeRanges[mergeIndex].upperBound == freeRanges[mergeIndex + 1].lowerBound {
                    freeRanges[mergeIndex] = freeRanges[mergeIndex].lowerBound..<freeRanges[mergeIndex + 1].upperBound
                    freeRanges.remove(at: mergeIndex + 1)
                } else {
                    mergeIndex += 1
                }
            }
        }
    }

    var hasAllocations: Bool { lock.withLock { allocationCount != 0 } }

    func releaseAllocation() {
        lock.withLock {
            precondition(allocationCount > 0)
            allocationCount -= 1
        }
    }
}

final class VulkanTextureHeap: TextureHeap, @unchecked Sendable {
    var device: GraphicsDevice { graphicsDevice }
    let graphicsDevice: VulkanGraphicsDevice
    let size: Int
    let memoryTypeIndex: UInt32
    private let pool: VulkanMemoryPool
    private let lock = NSLock()
    private var state: TextureHeapPurgeableState = .nonVolatile
    private(set) var backing: VulkanTextureHeapBacking?

    var usedSize: Int { lock.withLock { backing?.usedSize ?? 0 } }

    init(allocation: VulkanMemoryAllocation, size: Int, memoryTypeIndex: UInt32) {
        self.graphicsDevice = allocation.device
        self.size = size
        self.memoryTypeIndex = memoryTypeIndex
        self.pool = allocation.block.chunk!.pool
        self.backing = VulkanTextureHeapBacking(allocation: allocation, size: size)
    }

    func setPurgeableState(_ requested: TextureHeapPurgeableState) -> TextureHeapPurgeableState {
        lock.withLock {
            let previous = state
            switch requested {
            case .keepCurrent:
                break
            case .nonVolatile:
                if backing == nil {
                    guard let block = pool.alloc(size: UInt64(size)) else { return previous }
                    let allocation = VulkanMemoryAllocation(device: graphicsDevice, taking: block)
                    backing = VulkanTextureHeapBacking(allocation: allocation, size: size)
                }
                state = .nonVolatile
            case .volatile:
                state = .volatile
                discardIdleBacking()
            case .empty:
                // Images, views and retained commands still own their original
                // generation. A restored heap can allocate a new generation
                // without returning the old block or reusing its ledger.
                backing = nil
                state = .empty
            }
            return previous
        }
    }

    private func discardIdleBacking() {
        if state == .volatile && backing?.hasAllocations != true {
            backing = nil
            state = .empty
        }
    }

    fileprivate func releaseAllocation(in retired: VulkanTextureHeapBacking) {
        lock.withLock {
            retired.releaseAllocation()
            if retired === backing { discardIdleBacking() }
        }
    }

    func makeTexture(requirements: TextureHeapRequirements) -> Texture? {
        let device = graphicsDevice
        guard let requirements = requirements as? VulkanTextureHeapRequirements,
              requirements.device as AnyObject === device,
              requirements.supportsHeapAllocation,
              requirements.heapMemoryTypeBits & (UInt32(1) << memoryTypeIndex) != 0,
              requirements.size <= size,
              var info = device.imageCreateInfo(for: requirements.descriptor, aliasing: true)
        else { return nil }

        var image: VkImage?
        var lease: VulkanTextureHeapAllocation?
        defer {
            if let image { vkDestroyImage(device.device, image, device.allocationCallbacks) }
            withExtendedLifetime(lease) {}
        }
        let creation = vkCreateImage(device.device, &info, device.allocationCallbacks, &image)
        guard creation == VK_SUCCESS, let handle = image else { return nil }
        let actual = VulkanImageMemoryRequirements(device: device, image: handle)
        guard !actual.requiresDedicatedAllocation,
              actual.memoryTypeBits & (UInt32(1) << memoryTypeIndex) != 0,
              let requiredSize = Int(exactly: actual.size), requiredSize > 0,
              actual.alignment > 0 else { return nil }
        lease = lock.withLock {
            guard state == .nonVolatile, let backing,
                  let range = backing.reserve(size: requiredSize, alignment: actual.alignment)
            else { return nil }
            return VulkanTextureHeapAllocation(heap: self, backing: backing, range: range)
        }
        guard let lease else { return nil }
        let allocation = lease.backing.allocation
        let binding = vkBindImageMemory(device.device, handle,
            allocation.block.chunk!.memory, lease.memoryOffset)
        guard binding == VK_SUCCESS else { return nil }
        let resource = VulkanImage(allocation: allocation, image: handle,
                                   imageCreateInfo: info, heapAllocation: lease)
        image = nil
        return resource.makeImageView(format: requirements.descriptor.pixelFormat)
    }
}
#endif
