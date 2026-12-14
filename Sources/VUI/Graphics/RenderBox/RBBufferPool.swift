//
//  File: RBBufferPool.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

extension RBDevice.Device {
    func allocateBuffer(length: Int, shared: Bool = false) -> RBBuffer.Owner? {
        dispatchPrecondition(condition: .onQueue(queue))
        guard let gpu = graphicsDevice?.makeBuffer(length: length, storageMode: .shared,
                                                   cpuCacheMode: .writeCombined),
              let resource = RBBuffer(buffer: gpu, shared: shared) else { return nil }
        resource.ownerContext = self
        return RBBuffer.Owner(resource)
    }

    func allocateSharedBuffer() -> RBBuffer.Owner? {
        dispatchPrecondition(condition: .onQueue(queue))
        while true {
            if let node = freeBuffers.last {
                // The temporary and pool references have independent lifetimes.
                let temporary = RBBuffer.Owner(node.owner!.resource)
                if temporary.resource.setVolatile(false) == 2 {
                    _ = freeBuffers.remove(node)
                    // Rejection does not subtract from allocation accounting.
                    continue
                }
                busyBuffers.append(freeBuffers.remove(node))
                temporary.resource.setFrameID(0, age: 0)
                return temporary
            }
            if recycleBuffers() { continue }
            guard let temporary = allocateBuffer(length: sharedBufferCapacity, shared: true) else { return nil }
            busyBuffers.append(RBBuffer.Owner(temporary.resource))
            allocatedBufferBytes += sharedBufferCapacity
            return temporary
        }
    }

    @discardableResult
    func recycleBuffers(now: UInt32 = 0) -> Bool {
        dispatchPrecondition(condition: .onQueue(queue))
        let completed = completedBufferFrameID
        var age = now
        var recycled = false
        var node = busyBuffers.first
        while let entry = node {
            let buffer = entry.owner!.resource
            node = entry.next
            // A discarded recording can retire out of order, even while an
            // earlier command buffer still awaits its first submission.
            if buffer.frameID != 0 && Int32(bitPattern: buffer.frameID &- completed) > 0 { continue }
            // Completion retires one submission, not a reusable recording or
            // a still-live Frame. Keep its storage pinned without obstructing
            // later completed recordings that have released their owners.
            if buffer.ownerCount != 1 { continue }
            if age == 0 { age = Self.currentAge }
            buffer.setFrameID(0, age: age)
            freeBuffers.append(busyBuffers.remove(entry))
            recycled = true
        }
        return recycled
    }

    func pruneBuffers(now: UInt32, nextCollection: inout UInt32) {
        dispatchPrecondition(condition: .onQueue(queue))
        recycleBuffers(now: now)
        while let node = freeBuffers.first {
            let buffer = node.owner!.resource
            let threshold = now &- (allocatedBufferBytes > 67_108_864 ? 30 : 600)
            if buffer.age > threshold {
                nextCollection = min(nextCollection, buffer.age &- threshold)
                break
            }
            allocatedBufferBytes -= buffer.length
            _ = freeBuffers.remove(node)
        }
        let threshold = now &- 2
        var node = freeBuffers.first
        while let entry = node {
            let buffer = entry.owner!.resource
            if buffer.age <= threshold { buffer.makeVolatileIfUnrecorded() }
            else { nextCollection = min(nextCollection, buffer.age &- threshold) }
            node = entry.next
        }
    }
}
