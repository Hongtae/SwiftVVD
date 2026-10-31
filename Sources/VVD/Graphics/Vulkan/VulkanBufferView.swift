//
//  File: VulkanBufferView.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#if ENABLE_VULKAN
import Foundation
import Synchronization
import Vulkan

class VulkanBufferView: GPUBuffer, @unchecked Sendable {
    let device: GraphicsDevice
    let length: Int
    private let allocation: (storageMode: StorageMode, cpuCacheMode: CPUCacheMode,
                             sampledTextureSource: Bool)?
    private struct State {
        var backing: VulkanBufferViewBacking?
        var purgeability: BufferPurgeableState = .nonVolatile
    }
    private let state: Mutex<State>

    init(buffer: VulkanBuffer, storageMode: StorageMode, cpuCacheMode: CPUCacheMode,
         sampledTextureSource: Bool = false) {
        self.device = buffer.device
        self.length = buffer.length
        self.allocation = (storageMode, cpuCacheMode, sampledTextureSource)
        self.state = Mutex(State(backing: VulkanBufferViewBacking(buffer: buffer)))
    }

    // Imported buffers and texel views keep storage controlled by their owner.
    init(buffer: VulkanBuffer) {
        self.device = buffer.device
        self.length = buffer.length
        self.allocation = nil
        self.state = Mutex(State(backing: VulkanBufferViewBacking(buffer: buffer)))
    }

    init(buffer: VulkanBuffer, bufferView: VkBufferView) {
        self.device = buffer.device
        self.length = buffer.length
        self.allocation = nil
        self.state = Mutex(State(backing: VulkanBufferViewBacking(buffer: buffer, bufferView: bufferView)))
    }

    init(device: VulkanGraphicsDevice, bufferView: VkBufferView) {
        self.device = device
        self.length = 0
        self.allocation = nil
        self.state = Mutex(State(backing: VulkanBufferViewBacking(device: device, bufferView: bufferView)))
    }

    // Bindings and commands own this generation independently of the public buffer.
    func captureBacking() -> VulkanBufferViewBacking {
        state.withLock {
            guard let backing = $0.backing else {
                preconditionFailure("Restore buffer storage before recording a GPU use.")
            }
            return backing
        }
    }

    var buffer: VulkanBuffer? { state.withLock { $0.backing?.buffer } }

    func contents() -> UnsafeMutableRawPointer? {
        state.withLock { $0.backing?.buffer?.contents() }
    }

    func flush() {
        state.withLock { $0.backing?.buffer?.flush(offset: 0, size: UInt(VK_WHOLE_SIZE)) }
    }

    func setPurgeableState(_ requested: BufferPurgeableState) -> BufferPurgeableState {
        state.withLock { state in
            let previous = state.purgeability
            guard let allocation, requested != .keepCurrent else { return previous }
            switch requested {
            case .keepCurrent:
                break
            case .volatile, .empty:
                // Vulkan has no native purgeable allocation. Release this owner's
                // backing now; recorded commands retain their captured storage.
                state.backing = nil
                state.purgeability = .empty
            case .nonVolatile:
                guard previous != .nonVolatile else { return previous }
                let device = self.device as! VulkanGraphicsDevice
                guard let replacement = device.makeBufferBacking(length: length,
                    storageMode: allocation.storageMode, cpuCacheMode: allocation.cpuCacheMode,
                    sampledTextureSource: allocation.sampledTextureSource) else {
                    return previous
                }
                state.backing = VulkanBufferViewBacking(buffer: replacement)
                state.purgeability = .nonVolatile
            }
            return previous
        }
    }
}
#endif //if ENABLE_VULKAN
