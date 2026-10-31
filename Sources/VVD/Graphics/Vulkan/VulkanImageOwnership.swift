//
//  File: VulkanImageOwnership.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#if ENABLE_VULKAN
import Vulkan

// Accessed only by synchronous encoding under the device submission lock.
final class VulkanImageOwnership: @unchecked Sendable {
    let queue: VulkanCommandQueue
    var submissionIndex = 0
    private var images: [ObjectIdentifier: VulkanImage] = [:]
    private var transfers: [(image: VulkanImage, transfer: VulkanImage.OwnershipTransfer,
                             submissionIndex: Int)] = []
    private var waits: [(semaphore: VulkanTimelineSemaphore, submissionIndex: Int)] = []

    init(queue: VulkanCommandQueue) { self.queue = queue }

    func contains(_ image: VulkanImage) -> Bool {
        images[ObjectIdentifier(image)] != nil
    }

    func acquire(_ image: VulkanImage, waitingFor semaphore: VulkanTimelineSemaphore) {
        images[ObjectIdentifier(image)] = image
        waits.append((semaphore, submissionIndex))
    }

    func transfer(_ image: VulkanImage, using transfer: VulkanImage.OwnershipTransfer) {
        images[ObjectIdentifier(image)] = image
        transfers.append((image, transfer, submissionIndex))
    }

    func prepare() throws(CommandBufferError) {
        for (image, transfer, index) in transfers {
            try transfer.submit(image: image)
            guard let ready = transfer.ready else {
                throw .submissionFailed(message: "Image ownership release has no completion signal.")
            }
            image.didReleaseOwnership(transfer)
            waits.append((ready, index))
        }
    }

    func addWaits(to submits: inout [VkSubmitInfo2], holder: TemporaryBufferHolder)
        -> [VulkanTimelineSemaphore] {
        // Earlier batches may signal work required by the source release.
        // Only the batch containing an acquire may wait for that release.
        let grouped = Dictionary(grouping: waits, by: { $0.submissionIndex })
        for (index, values) in grouped {
            precondition(submits.indices.contains(index))
            var entries = Array(UnsafeBufferPointer(start: submits[index].pWaitSemaphoreInfos,
                count: Int(submits[index].waitSemaphoreInfoCount)))
            for (semaphore, _) in values {
                if let existing = entries.firstIndex(where: { $0.semaphore == semaphore.semaphore }) {
                    entries[existing].value = max(entries[existing].value, 1)
                    entries[existing].stageMask |= VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT
                } else {
                    var entry = VkSemaphoreSubmitInfo()
                    entry.sType = VK_STRUCTURE_TYPE_SEMAPHORE_SUBMIT_INFO
                    entry.semaphore = semaphore.semaphore
                    entry.value = 1
                    entry.stageMask = VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT
                    entries.append(entry)
                }
            }
            submits[index].waitSemaphoreInfoCount = UInt32(entries.count)
            submits[index].pWaitSemaphoreInfos = unsafePointerCopy(collection: entries, holder: holder)
        }
        return waits.map { $0.semaphore }
    }

    func complete() {
        images.values.forEach { $0.didAcquireOwnership() }
    }

    func recover() {
        images.values.forEach { $0.recoverReleasedOwnership() }
    }
}
#endif
