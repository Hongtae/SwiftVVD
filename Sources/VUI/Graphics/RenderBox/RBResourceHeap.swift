//
//  File: RBResourceHeap.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

final class RBResourceHeap: RBResource {
    var heap: TextureHeap { object as! TextureHeap }
    var size: Int { heap.size }
    weak var recyclingDevice: RBDevice.Device?
    // Aliased ranges keep their original queue's submission ordering.
    var reuseQueue: AnyObject?
    typealias Owner = RBResourceOwner<RBResourceHeap>
    typealias Pool = RBResourcePool<RBResourceHeap>

    init(heap: TextureHeap) {
        super.init(object: heap, canPurge: true)
    }

    override func finalize() {
        if let device = recyclingDevice {
            recyclingDevice = nil
            device.recycleHeap(self)
        }
    }

    override func withRecyclingContext<Result>(_ body: () -> Result) -> Result {
        if let device = recyclingDevice { return device.withQueueContext(body) }
        return super.withRecyclingContext(body)
    }

    override func setPurgeableState(_ state: TexturePurgeableState) -> TexturePurgeableState {
        heap.setPurgeableState(state)
    }

}

extension RBDevice.Device {
    func allocateSharedHeap(requirements: TextureHeapRequirements,
                            commandQueue: CommandQueue? = nil) -> RBResourceHeap.Owner? {
        dispatchPrecondition(condition: .onQueue(queue))
        guard let graphicsDevice,
              requirements.size > 0,
              requirements.supportsHeapAllocation,
              requirements.device as AnyObject === graphicsDevice as AnyObject else { return nil }
        let (padded, overflow) = requirements.size.addingReportingOverflow(65_535)
        guard !overflow else { return nil }
        let lower = padded & ~65_535
        let queueIdentity = commandQueue.map { $0 as AnyObject }
        while true {
            var upper = UInt64(lower) * 2 + 1
            var selected: RBResourceHeap.Pool.Node?
            var node = heapPool.last
            while let candidate = node {
                let resource = candidate.owner!.resource
                let size = resource.size
                if (resource.reuseQueue == nil || resource.reuseQueue === queueIdentity),
                   size >= lower && UInt64(size) < upper {
                    selected = candidate
                    if size == lower { break }
                    upper = UInt64(size)
                }
                node = candidate.previous
            }
            guard let selected else {
                guard let gpuHeap = graphicsDevice.makeTextureHeap(size: lower, requirements: requirements)
                else { return nil }
                let resource = RBResourceHeap(heap: gpuHeap)
                resource.ownerContext = self
                resource.recyclingDevice = self
                resource.reuseQueue = queueIdentity
                return RBResourceHeap.Owner(resource)
            }
            let owner = heapPool.remove(selected)
            if owner.resource.setVolatile(false) == 2 { continue }
            owner.resource.recyclingDevice = self
            owner.resource.reuseQueue = queueIdentity
            return owner
        }
    }

    func recycleHeap(_ heap: RBResourceHeap) {
        dispatchPrecondition(condition: .onQueue(queue))
        precondition(heap.ownerCount == 0 && heap.recyclingDevice == nil)
        heapPool.append(RBResourceHeap.Owner(heap))
    }

    func pruneHeaps(completed: UInt32, now: UInt32, nextCollection: inout UInt32) {
        dispatchPrecondition(condition: .onQueue(queue))
        while let node = heapPool.first {
            let heap = node.owner!.resource
            if Int32(bitPattern: heap.frameID &- completed) > 0 { break }
            let threshold = now &- (heapPool.bytes > 134_217_728 ? 30 : 600)
            if heap.age > threshold {
                nextCollection = min(nextCollection, heap.age &- threshold)
                break
            }
            _ = heapPool.remove(node)
        }
        let threshold = now &- 2
        var node = heapPool.first
        while let entry = node {
            let heap = entry.owner!.resource
            if Int32(bitPattern: heap.frameID &- completed) > 0 { break }
            if heap.age <= threshold { heap.makeVolatileIfUnrecorded() }
            else { nextCollection = min(nextCollection, heap.age &- threshold) }
            node = entry.next
        }
    }
}
