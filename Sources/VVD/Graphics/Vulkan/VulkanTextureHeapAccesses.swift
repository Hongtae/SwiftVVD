//
//  File: VulkanTextureHeapAccesses.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#if ENABLE_VULKAN
import Vulkan

// One transaction per command submission, serialized by the device submission
// lock. Heap memory dependencies are separate from image layout and queue
// ownership. In particular, releasing a range must not erase its pending use.
final class VulkanTextureHeapAccesses: @unchecked Sendable {
    struct RangeUse {
        var range: Range<Int>
        let completion: VulkanTimelineSemaphore
    }

    var submissionIndex = 0
    private var accesses: [(allocation: VulkanTextureHeapAllocation, batch: Int)] = []
    private var pending: [ObjectIdentifier: (backing: VulkanTextureHeapBacking, uses: [RangeUse])] = [:]

    func access(_ allocation: VulkanTextureHeapAllocation, in commands: VkCommandBuffer) {
        accesses.append((allocation, submissionIndex))

        // Distinct optimal images can overlap the same bytes. An image-only
        // barrier cannot express that dependency. Keep this before the image
        // transition, including transitions that discard previous contents.
        var barrier = VkMemoryBarrier2()
        barrier.sType = VK_STRUCTURE_TYPE_MEMORY_BARRIER_2
        barrier.srcStageMask = VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT
        barrier.dstStageMask = VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT
        barrier.srcAccessMask = VK_ACCESS_2_MEMORY_READ_BIT | VK_ACCESS_2_MEMORY_WRITE_BIT
        barrier.dstAccessMask = VK_ACCESS_2_MEMORY_READ_BIT | VK_ACCESS_2_MEMORY_WRITE_BIT
        withUnsafePointer(to: barrier) { pointer in
            var dependency = VkDependencyInfo()
            dependency.sType = VK_STRUCTURE_TYPE_DEPENDENCY_INFO
            dependency.memoryBarrierCount = 1
            dependency.pMemoryBarriers = pointer
            vkCmdPipelineBarrier2(commands, &dependency)
        }
    }

    func prepare(device: VulkanGraphicsDevice, submits: inout [VkSubmitInfo2],
                 holder: TemporaryBufferHolder) -> [VulkanTimelineSemaphore]? {
        var signals: [Int: VulkanTimelineSemaphore] = [:]
        var waits: [Int: [VkSemaphore: VulkanTimelineSemaphore]] = [:]
        for (allocation, batch) in accesses {
            precondition(submits.indices.contains(batch))
            let completion: VulkanTimelineSemaphore
            if let existing = signals[batch] {
                completion = existing
            } else {
                guard let semaphore = device.makeSemaphore() as? VulkanTimelineSemaphore else { return nil }
                completion = semaphore
                signals[batch] = semaphore
            }

            let backing = allocation.backing
            let identity = ObjectIdentifier(backing)
            // Ownership releases may themselves submit GPU work. Snapshot only
            // after those submissions have published their range dependencies.
            let previous = pending[identity]?.uses ?? backing.submittedAccesses
            let range = allocation.range
            var next: [RangeUse] = []
            for use in previous {
                guard use.range.overlaps(range) else {
                    next.append(use)
                    continue
                }
                if use.completion !== completion {
                    waits[batch, default: [:]][use.completion.semaphore] = use.completion
                }
                if use.range.lowerBound < range.lowerBound {
                    next.append(.init(range: use.range.lowerBound..<range.lowerBound,
                                      completion: use.completion))
                }
                if range.upperBound < use.range.upperBound {
                    next.append(.init(range: range.upperBound..<use.range.upperBound,
                                      completion: use.completion))
                }
            }
            next.append(.init(range: range, completion: completion))
            next.sort { $0.range.lowerBound < $1.range.lowerBound }
            var merged: [RangeUse] = []
            for use in next {
                if let last = merged.last, last.range.upperBound == use.range.lowerBound,
                   last.completion === use.completion {
                    merged[merged.count - 1].range = last.range.lowerBound..<use.range.upperBound
                } else {
                    merged.append(use)
                }
            }
            pending[identity] = (backing, merged)
        }

        var retained: [VulkanTimelineSemaphore] = []
        for (batch, completion) in signals {
            var entries = Array(UnsafeBufferPointer(start: submits[batch].pSignalSemaphoreInfos,
                count: Int(submits[batch].signalSemaphoreInfoCount)))
            entries.append(Self.entry(completion))
            submits[batch].signalSemaphoreInfoCount = UInt32(entries.count)
            submits[batch].pSignalSemaphoreInfos = unsafePointerCopy(collection: entries, holder: holder)
            retained.append(completion)
        }
        for (batch, dependencies) in waits {
            var entries = Array(UnsafeBufferPointer(start: submits[batch].pWaitSemaphoreInfos,
                count: Int(submits[batch].waitSemaphoreInfoCount)))
            for semaphore in dependencies.values {
                if let index = entries.firstIndex(where: { $0.semaphore == semaphore.semaphore }) {
                    entries[index].value = max(entries[index].value, 1)
                    entries[index].stageMask |= VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT
                } else {
                    entries.append(Self.entry(semaphore))
                }
                retained.append(semaphore)
            }
            submits[batch].waitSemaphoreInfoCount = UInt32(entries.count)
            submits[batch].pWaitSemaphoreInfos = unsafePointerCopy(collection: entries, holder: holder)
        }
        return retained
    }

    func publish() {
        for (backing, uses) in pending.values { backing.submittedAccesses = uses }
    }

    private static func entry(_ semaphore: VulkanTimelineSemaphore) -> VkSemaphoreSubmitInfo {
        var entry = VkSemaphoreSubmitInfo()
        entry.sType = VK_STRUCTURE_TYPE_SEMAPHORE_SUBMIT_INFO
        entry.semaphore = semaphore.semaphore
        entry.value = 1
        entry.stageMask = VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT
        return entry
    }
}
#endif
