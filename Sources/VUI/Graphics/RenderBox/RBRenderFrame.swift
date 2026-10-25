//
//  File: RBRenderFrame.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

final class RBRenderFrame {
    enum RegionType: UInt32 {
        case glyphBitmap = 1
    }

    private struct RegionKey: Hashable {
        let type: RegionType
        let identifier: UInt32
    }

    struct EncoderData {
        unowned let frame: RBRenderFrame
        let descriptor: RenderCommandPass.Descriptor
        let viewport: CGRect
        let final: Bool
        let buffers: RBSharedVector<Unmanaged<RBBuffer>?>.Snapshot
        let functions: RBSharedVector<Unmanaged<RBFunction>?>.Snapshot
        let textures: RBSharedVector<UInt>.Snapshot
    }

    unowned let device: RBDevice.Device
    let commandBuffer: CommandBuffer?
    let frameID: UInt32
    let age: UInt32
    private let buffers = RBSharedVector<Unmanaged<RBBuffer>?>()
    private var cachedRegions: [RegionKey: RBBufferRegion] = [:]
    var bufferSnapshot: RBSharedVector<Unmanaged<RBBuffer>?>.Snapshot { buffers.snapshot }
    private var functions: RBSharedVector<Unmanaged<RBFunction>?>? = .init()
    var functionSnapshot: RBSharedVector<Unmanaged<RBFunction>?>.Snapshot { functions!.snapshot }
    private var textures: RBSharedVector<UInt>? = .init()
    var textureSnapshot: RBSharedVector<UInt>.Snapshot { textures!.snapshot }
    private var renderPass: RenderCommandPass?
    private var descriptorIdentity: ObjectIdentifier?
    private let poolLock = NSLock()
    private var pool: [RBRenderQueue] = []
    private(set) var clipSerial: UInt32 = 0

    init(device: RBDevice.Device, commandBuffer: CommandBuffer? = nil) {
        self.device = device
        self.commandBuffer = commandBuffer
        self.frameID = device.allocateFrameID()
        self.age = RBDevice.Device.currentAge
        buffers.append(nil)
        functions!.append(nil)
        textures!.append(0)
        // A portable command buffer retains its commands and callbacks for
        // resubmission. The callback owns Device, never Frame, and reports only
        // completion; it does not authorize recycling GPU storage.
        commandBuffer?.addCompletedHandler { [device, frameID] _ in
            device.completeFrame(frameID)
        }
    }

    deinit {
        assert(renderPass == nil, "A frame cannot retire with an unfinished render pass.")
        // Function entries borrow their Library's ownership. Retire their
        // allocation chain before releasing resource-table owners.
        functions = nil
        let textureSnapshot = textures!.snapshot
        for index in 1..<textureSnapshot.count {
            let entry = textureSnapshot[index]
            if entry & 1 != 0 {
                Unmanaged<RBTexture>.fromOpaque(UnsafeRawPointer(bitPattern: entry & ~1)!).release()
            }
        }
        textures = nil
        let snapshot = buffers.snapshot
        for index in 1..<snapshot.count {
            snapshot[index]?.release()
        }
    }

    func nextClipSerial() -> UInt32 {
        clipSerial &+= 1
        return clipSerial
    }

    func bufferID(_ buffer: RBBuffer) -> UInt32 {
        buffer.setFrameID(frameID, age: age)
        if buffer.index == 0 {
            buffer.index = UInt32(buffers.append(.passRetained(buffer)))
        }
        return buffer.index
    }

    func cachedRegion(type: RegionType, identifier: UInt32) -> RBBufferRegion? {
        dispatchPrecondition(condition: .onQueue(device.queue))
        return cachedRegions[RegionKey(type: type, identifier: identifier)]
    }

    func setCachedRegion(_ region: RBBufferRegion, type: RegionType, identifier: UInt32) {
        dispatchPrecondition(condition: .onQueue(device.queue))
        // Allocation registers the resource before publication. The region
        // table borrows that owner and never retains the CPU bitmap.
        precondition(region.resource.frameID == frameID && region.resource.index != 0)
        cachedRegions[RegionKey(type: type, identifier: identifier)] = region
    }

    func functionID(_ function: RBFunction) -> UInt32 {
        dispatchPrecondition(condition: .onQueue(device.queue))
        if let library = function.library { precondition(library.device === device) }
        function.setFrameID(frameID, age: age)
        if function.index == 0 {
            function.index = UInt32(functions!.append(.passUnretained(function)))
        }
        return function.index
    }

    func textureID(_ texture: RBTexture?) -> UInt32 {
        dispatchPrecondition(condition: .onQueue(device.queue))
        guard let texture else { return 0 }
        texture.setFrameID(frameID, age: age)
        if texture.index == 0 {
            let pointer = UInt(bitPattern: Unmanaged.passRetained(texture).toOpaque())
            // Supplied images own their table reference. Pool-backed borrowing
            // remains a separate allocation and submission contract.
            texture.index = UInt32(textures!.append(pointer | 1))
        }
        return texture.index
    }

    func acquireQueue() -> RBRenderQueue {
        poolLock.withLock { pool.popLast() } ?? RBRenderQueue()
    }

    // The backend owns allocation. This scoped factory does not keep a
    // second texture cache or transfer task ownership to a drawing state.
    func allocateTaskTexture(format: PixelFormat, size: SIMD2<Int32>,
                             mipLevels: UInt32, commandBuffer: CommandBuffer) -> Texture? {
        guard size.x > 0, size.y > 0 else { return nil }
        return commandBuffer.device.makeTexture(descriptor: TextureDescriptor(
            textureType: .type2D, pixelFormat: format, width: Int(size.x), height: Int(size.y),
            mipmapLevels: Int(mipLevels), usage: [.renderTarget, .sampled, .copySource]))
    }

    func encode(_ queue: RBRenderQueue, depthEnabled: Bool = true) {
        let buffers = bufferSnapshot
        let functions = functionSnapshot
        let textures = textureSnapshot
        device.encoderQueue.sync {
            queue.encode(.init(device: device, buffers: buffers, functions: functions, textures: textures),
                         depthEnabled: depthEnabled)
            poolLock.withLock { pool.append(queue) }
        }
    }

    func flushPass(_ pass: RBRenderPass, final: Bool) {
        precondition(pass.frame === self)
        if pass.queue == nil && pass.descriptor.value.colorAttachments.first?.loadAction != .clear {
            if final {
                device.encoderQueue.sync {
                    // A logical pass can resume after another pass samples
                    // its attachment. Closing it again must not open an empty
                    // encoder or end a different pass's active encoder.
                    if descriptorIdentity == ObjectIdentifier(pass.descriptor) {
                        renderPass?.end()
                        renderPass = nil
                        descriptorIdentity = nil
                    }
                }
            }
            return
        }
        let queue = pass.queue ?? acquireQueue()
        pass.queue = nil
        precondition(queue.encoderData == nil)
        queue.encoderData = .init(frame: self, descriptor: pass.descriptor,
                                  viewport: pass.viewport, final: final, buffers: bufferSnapshot,
                                  functions: functionSnapshot, textures: textureSnapshot)
        device.encoderQueue.sync {
            encodePass(queue)
            queue.encoderData = nil
            poolLock.withLock { pool.append(queue) }
        }
    }

    private func encodePass(_ queue: RBRenderQueue) {
        dispatchPrecondition(condition: .onQueue(device.encoderQueue))
        let data = queue.encoderData!
        if renderPass == nil {
            guard let commandBuffer,
                  let pass = RenderCommandPass(commandBuffer: commandBuffer,
                                               descriptor: data.descriptor.value,
                                               viewport: data.viewport) else {
                queue.operations.removeAll(keepingCapacity: true)
                Log.error("Failed to create the frame's render command encoder.")
                return
            }
            renderPass = pass
            descriptorIdentity = ObjectIdentifier(data.descriptor)
            if !data.descriptor.value.colorAttachments.isEmpty {
                data.descriptor.value.colorAttachments[0].loadAction = .load
            }
        }
        precondition(descriptorIdentity == ObjectIdentifier(data.descriptor))
        let pass = renderPass!
        if !queue.operations.isEmpty {
            queue.encode(.init(device: device, renderPass: pass, buffers: data.buffers,
                               functions: data.functions, textures: data.textures),
                         depthEnabled: data.descriptor.depthFormat.isDepthFormat)
        }
        if data.final {
            pass.end()
            renderPass = nil
            descriptorIdentity = nil
        }
    }
}
