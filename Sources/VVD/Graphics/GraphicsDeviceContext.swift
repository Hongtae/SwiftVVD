//
//  File: GraphicsDeviceContext.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import Synchronization

public class GraphicsDeviceContext: @unchecked Sendable {
    private struct State: @unchecked Sendable {
        var deviceResources: [String: AnyObject] = [:]
        var queues: [CommandQueue] = []
    }

    public let device: GraphicsDevice
    private let state = Mutex(State())

    public var cachedDeviceResources: [String: AnyObject] {
        get { state.withLock { $0.deviceResources } }
        set { state.withLock { $0.deviceResources = newValue } }
    }

    public var cachedQueues: [CommandQueue] {
        get { state.withLock { $0.queues } }
        set { state.withLock { $0.queues = newValue } }
    }

    public init(device: GraphicsDevice) {
        self.device = device
    }

    public func commandQueue(flags: CommandQueueFlags = []) -> CommandQueue? {
        state.withLock {
            if let queue = $0.queues.first(where: {
                $0.flags.intersection(flags) == flags
            }) {
                return queue
            }

            if let queue = device.makeCommandQueue(flags: flags) {
                $0.queues.append(queue)
                return queue
            }
            return nil
        }
    }

    public func renderQueue() -> CommandQueue? {
        commandQueue(flags: .render) 
    }

    public func computeQueue() -> CommandQueue? {
        commandQueue(flags: .compute)
    }

    public func copyQueue() -> CommandQueue? {
        commandQueue(flags: .copy)
    }

    public func makeCPUAccessible(buffer: GPUBuffer,
                                  timeout: TimeInterval = 2.0) -> GPUBuffer? {
        precondition(timeout.isFinite, "timeout must be finite")
        let timeout = max(timeout, 0.0)

        if buffer.contents() != nil {
            return buffer
        }
        guard let queue = copyQueue() else {
            fatalError("Unable to make command queue")
        }

        if let stgBuffer = device.makeBuffer(length: buffer.length,
                                             storageMode: .shared,
                                             cpuCacheMode: .defaultCache) {
            if let cbuffer = queue.makeCommandBuffer(),
               let encoder = cbuffer.makeCopyCommandEncoder() {

                let cond = NSCondition()
                // All accesses to completion state are protected by cond's lock.
                nonisolated(unsafe) var completed = false
                nonisolated(unsafe) var completionError: CommandBufferError?

                encoder.copy(from: buffer, sourceOffset: 0,
                             to: stgBuffer, destinationOffset: 0,
                             size: buffer.length)
                encoder.endEncoding()
                cbuffer.addCompletedHandler { _, error in
                    cond.lock()
                    defer { cond.unlock() }
                    completionError = error
                    completed = true
                    cond.signal()
                }

                cond.lock()
                defer { cond.unlock() }

                do {
                    try cbuffer.commit()
                } catch {
                    Log.error("Failed to commit command buffer: \(error)")
                    return nil
                }

                let deadline = Date(timeIntervalSinceNow: timeout)
                while completed == false {
                    if cond.wait(until: deadline) == false &&
                       completed == false {
                        Log.error("The operation timed out. Device did not respond to the command.")
                        return nil
                    }
                }
                if let completionError {
                    Log.error("Readback command execution failed: \(completionError)")
                    return nil
                }
                if stgBuffer.contents() != nil {
                    return stgBuffer
                }
            }
        }
        return nil
    }

    public func makeCPUAccessible(texture: Texture,
                                  timeout: TimeInterval = 2.0) -> GPUBuffer? {
        precondition(timeout.isFinite, "timeout must be finite")
        let timeout = max(timeout, 0.0)

        guard let copyQueue = copyQueue() else {
            fatalError("Unable to make command queue")
        }
#if DEBUG && ENABLE_VULKAN
        // Khronos layer 1.4.363 can report a false hazard when a different
        // queue reads the image. Restore direct copyQueue() use when removing
        // VulkanImage.workaround_syncval_1_4_363_readbackQueue(defaultingTo:) after the SDK update.
        // https://github.com/KhronosGroup/Vulkan-ValidationLayers/pull/13718
        let image = (texture as? VulkanImageView)?.image
        let queue = image?.workaround_syncval_1_4_363_readbackQueue(defaultingTo: copyQueue) ?? copyQueue
#else
        let queue = copyQueue
#endif

        let pixelFormat = texture.pixelFormat
        let bpp = pixelFormat.bytesPerPixel
        let width = texture.width
        let height = texture.height
        let bufferLength = width * height * bpp

        if let stgBuffer = device.makeBuffer(length: bufferLength,
                                             storageMode: .shared,
                                             cpuCacheMode: .defaultCache) {
            if let cbuffer = queue.makeCommandBuffer(),
               let encoder = cbuffer.makeCopyCommandEncoder() {

                let cond = NSCondition()
                // All accesses to completion state are protected by cond's lock.
                nonisolated(unsafe) var completed = false
                nonisolated(unsafe) var completionError: CommandBufferError?

                encoder.copy(from: texture,
                             sourceOffset: TextureOrigin(layer: 0, level: 0, x: 0, y: 0, z: 0),
                             to: stgBuffer, 
                             destinationOffset: BufferImageOrigin(offset: 0, imageWidth: width, imageHeight: height),
                             size: TextureSize(width: width, height: height, depth: 1))
                encoder.endEncoding()
                cbuffer.addCompletedHandler { _, error in
                    cond.lock()
                    defer { cond.unlock() }
                    completionError = error
                    completed = true
                    cond.signal()
                }

                cond.lock()
                defer { cond.unlock() }

                do {
                    try cbuffer.commit()
                } catch {
                    Log.error("Failed to commit command buffer: \(error)")
                    return nil
                }

                let deadline = Date(timeIntervalSinceNow: timeout)
                while completed == false {
                    if cond.wait(until: deadline) == false &&
                       completed == false {
                        Log.error("The operation timed out. Device did not respond to the command.")
                        return nil
                    }
                }
                if let completionError {
                    Log.error("Readback command execution failed: \(completionError)")
                    return nil
                }
                if stgBuffer.contents() != nil {
                    return stgBuffer
                }
            }
        }
        return nil
    }

    public static func makeDefault() -> GraphicsDeviceContext? {
        return makeGraphicsDeviceContext()
    }
}

public enum GraphicsAPI: Sendable {
    case auto, vulkan, metal
}

nonisolated(unsafe)
fileprivate var deviceNamePrefix: String? = {
    if let arg = CommandLine.arguments.first(where: { $0.lowercased().hasPrefix("--gpu-device-prefix=")}) {
        let parts = arg.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
        if parts.count == 2 {
            return String(parts[1]).lowercased()
        }
    }
    return nil
}()

/// Selects a device that provides every required feature, or returns nil.
/// Supported optional features are enabled at device creation. Check
/// `device.features` before using them. Backends can also enable features by default.
/// The selected backend loads the optional store at creation and saves at most
/// once at teardown. With no store, Metal skips explicit binary archives and
/// Vulkan uses an in-memory cache.
public func makeGraphicsDeviceContext(
    api: GraphicsAPI = .auto,
    required requiredFeatures: GraphicsDeviceFeatures = [],
    optional optionalFeatures: GraphicsDeviceFeatures = [],
    pipelineCache: (any PipelineCacheStorage)? = nil
) -> GraphicsDeviceContext? {
    if api == .vulkan || api == .auto {
#if ENABLE_VULKAN
        var enableValidation = false
        let validationFeatures: VulkanValidationFeatures = [.coreValidation,
                                                            .synchronizationValidation]
#if DEBUG
        if CommandLine.arguments.contains(where: { $0.lowercased() == "--disable-validation"}) == false {
            enableValidation = true
        }
#endif
        if let instance = VulkanInstance(enableValidation: enableValidation,
                                         validationFeatures: validationFeatures) {
            var device: VulkanGraphicsDevice? = nil
            if let deviceNamePrefix {
                for physicalDevice in instance.physicalDevices {
                    if physicalDevice.name.lowercased().hasPrefix(deviceNamePrefix) {
                        device = instance.makeDevice(identifier: physicalDevice.registryID,
                                                     requiredFeatures: requiredFeatures,
                                                     optionalFeatures: optionalFeatures,
                                                     pipelineCache: pipelineCache)
                        break
                    }
                }
            }
            if device == nil {
                device = instance.makeDevice(requiredFeatures: requiredFeatures,
                                             optionalFeatures: optionalFeatures,
                                             pipelineCache: pipelineCache)
            }
            if let device {
                return GraphicsDeviceContext(device: device)
            }
        }
#endif
    }
    if api == .metal || api == .auto {
#if ENABLE_METAL
        var device: MetalGraphicsDevice? = nil
        if let deviceNamePrefix {
            device = MetalGraphicsDevice(requiredFeatures: requiredFeatures,
                                         pipelineCache: pipelineCache) { name in
                name.lowercased().hasPrefix(deviceNamePrefix)
            }
        }
        if device == nil {
            device = MetalGraphicsDevice(requiredFeatures: requiredFeatures,
                                         pipelineCache: pipelineCache)
        }
        if let device {
            return GraphicsDeviceContext(device: device)
        }
#endif
    }
    return nil
}
