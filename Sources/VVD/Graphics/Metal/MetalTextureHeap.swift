//
//  File: MetalTextureHeap.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#if ENABLE_METAL
import Metal

// The immutable wrapper delegates allocation and accounting to the native heap.
final class MetalTextureHeap: TextureHeap, @unchecked Sendable {
    let device: GraphicsDevice
    let heap: MTLHeap

    var size: Int { heap.size }
    var usedSize: Int { heap.usedSize }

    init(device: MetalGraphicsDevice, heap: MTLHeap) {
        self.device = device
        self.heap = heap
    }

    func setPurgeableState(_ state: TextureHeapPurgeableState) -> TextureHeapPurgeableState {
        let requested: MTLPurgeableState
        switch state {
        case .keepCurrent: requested = .keepCurrent
        case .nonVolatile: requested = .nonVolatile
        case .volatile: requested = .volatile
        case .empty: requested = .empty
        }
        switch heap.setPurgeableState(requested) {
        case .nonVolatile: return .nonVolatile
        case .volatile: return .volatile
        case .empty: return .empty
        case .keepCurrent:
            preconditionFailure("A heap state query must return a concrete state.")
        @unknown default:
            preconditionFailure("Unrecognized heap purgeability state.")
        }
    }

    func makeTexture(requirements: TextureHeapRequirements) -> Texture? {
        guard setPurgeableState(.keepCurrent) == .nonVolatile,
              let requirements = requirements as? MetalTextureHeapRequirements,
              let device = device as? MetalGraphicsDevice,
              requirements.device as AnyObject === device,
              requirements.size <= size,
              let descriptor = device.makeTextureDescriptor(requirements.descriptor),
              let texture = heap.makeTexture(descriptor: descriptor) else { return nil }
        return MetalTexture(device: device, texture: texture, heap: self)
    }
}

extension MetalGraphicsDevice {
    func makeTextureHeap(size: Int, requirements: TextureHeapRequirements) -> TextureHeap? {
        guard let requirements = requirements as? MetalTextureHeapRequirements,
              requirements.device as AnyObject === self,
              size >= requirements.size else { return nil }
        let descriptor = MTLHeapDescriptor()
        descriptor.size = size
        descriptor.storageMode = .private
        descriptor.cpuCacheMode = .defaultCache
        descriptor.type = .automatic
        descriptor.hazardTrackingMode = .tracked
        guard let heap = device.makeHeap(descriptor: descriptor) else { return nil }
        return MetalTextureHeap(device: self, heap: heap)
    }
}
#endif
