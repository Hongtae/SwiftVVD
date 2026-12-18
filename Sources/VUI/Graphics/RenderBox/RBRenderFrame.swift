//
//  File: RBRenderFrame.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

final class RBRenderFrame {
    private final class RecordingCompletion: @unchecked Sendable {
        let device: RBDevice.Device
        let frameID: UInt32
        var textureResidencies: [ObjectIdentifier: RBResource.RecordingResidency] = [:]
        var sharedBuffers: [RBBuffer.Owner] = []

        init(device: RBDevice.Device, frameID: UInt32) {
            self.device = device
            self.frameID = frameID
        }

        func completed() { device.completeFrame(frameID) }

        deinit {
            device.releaseFrameRecording(frameID)
            guard !sharedBuffers.isEmpty else { return }
            // The last recording owner retires both discarded and completed
            // commands, even if an older frame still holds the frontier back.
            // A later registration must keep its own stamp.
            device.withQueueContext {
                let age = RBDevice.Device.currentAge
                for owner in sharedBuffers where owner.resource.frameID == frameID {
                    owner.resource.setFrameID(0, age: age)
                }
            }
        }
    }

    private final class CurrentKey: @unchecked Sendable {}
    private static let currentKey = CurrentKey()
    private static var currentKeyPointer: UnsafeRawPointer {
        UnsafeRawPointer(Unmanaged.passUnretained(currentKey).toOpaque())
    }

    static var current: RBRenderFrame? {
        guard let pointer = ThreadLocalStorage.get(currentKeyPointer) else { return nil }
        return Unmanaged<RBRenderFrame>.fromOpaque(pointer).takeUnretainedValue()
    }

    // The portable Frame can outlive one encoding scope. Its current-thread
    // registration borrows that scope's owner and restores a nested predecessor.
    func withQueueContext<Result>(_ body: () throws -> Result) rethrows -> Result {
        try device.withQueueContext {
            try withExtendedLifetime(self) {
                let previous = ThreadLocalStorage.get(Self.currentKeyPointer)
                ThreadLocalStorage.set(Self.currentKeyPointer, Unmanaged.passUnretained(self).toOpaque())
                defer { ThreadLocalStorage.set(Self.currentKeyPointer, previous) }
                return try body()
            }
        }
    }

    // An on-demand window keeps the first observation of each supplied
    // image in the frame. Later uses must not hide a mid-frame publication.
    struct ImageRevisions {
        private struct Entry {
            weak var texture: (any Texture)?
            let revision: Texture.Revision
        }

        private var entries: [ObjectIdentifier: Entry] = [:]

        mutating func record(_ texture: Texture) {
            let key = ObjectIdentifier(texture)
            guard entries[key]?.texture !== texture else { return }
            entries[key] = Entry(texture: texture, revision: texture.revision)
        }

        var hasChanges: Bool {
            entries.values.contains { entry in
                guard let texture = entry.texture else { return false }
                return texture.revision != entry.revision
            }
        }
    }

    var imageRevisions: ImageRevisions?

    enum RegionType: UInt32 {
        case glyphBitmap = 1
    }

    private struct RegionKey: Hashable {
        let type: RegionType
        let identifier: UInt32
    }

    struct EncoderData {
        // Work borrows Frame even while its final release is draining Encoder.
        // A checked unowned load would reject that valid destructor scope.
        let frame: Unmanaged<RBRenderFrame>
        let descriptor: RenderCommandPass.Descriptor
        let viewport: CGRect
        let depthEnabled: Bool
        let discardedAttachments: UInt8
        let final: Bool
        let buffers: RBSharedVector<Unmanaged<RBBuffer>?>.Snapshot
        let functions: RBSharedVector<Unmanaged<RBFunction>?>.Snapshot
        let textures: RBSharedVector<UInt>.Snapshot
        let encodingStatus: RBRenderPass.EncodingStatus?
        let recordsBackdropBounds: Bool
    }

    unowned let device: RBDevice.Device
    let commandBuffer: CommandBuffer?
    private let recording: RecordingCompletion?
    let frameID: UInt32
    let age: UInt32
    private let buffers = RBSharedVector<Unmanaged<RBBuffer>?>()
    private unowned var currentBuffer: RBBuffer?
    private var bufferOffset = 0
    private var bufferReservation: RBBufferRegion?
    // Backend-only uploads share Frame/recording ownership, but must not move
    // the logical command allocator or participate in its resource numbering.
    private unowned var transportBuffer: RBBuffer?
    private var transportOffset = 0
    private var commandBufferIndices: [UInt32: UInt32] = [:]
    private var cachedRegions: [RegionKey: RBBufferRegion] = [:]
    var bufferSnapshot: RBSharedVector<Unmanaged<RBBuffer>?>.Snapshot { buffers.snapshot }
    private var functions: RBSharedVector<Unmanaged<RBFunction>?>? = .init()
    var functionSnapshot: RBSharedVector<Unmanaged<RBFunction>?>.Snapshot { functions!.snapshot }
    private var textures: RBSharedVector<UInt>? = .init()
    private var heaps = RBVector<8, RBResourceHeap.Owner>()
    var textureSnapshot: RBSharedVector<UInt>.Snapshot { textures!.snapshot }
    private var renderPass: RenderCommandPass?
    private var descriptorIdentity: ObjectIdentifier?
    private let poolLock = NSLock()
    private var pool: [RBRenderQueue] = []
    private(set) var encodesAsynchronously = false
    private(set) var clipSerial: UInt32 = 0
    private(set) var hasInvalidResults = false

    func invalidateResults() {
        device.withQueueContext { hasInvalidResults = true }
    }

    convenience init(device: RBDevice.Device, commandQueue: CommandQueue) {
        self.init(device: device, commandBuffer: commandQueue.makeCommandBuffer())
        // A receiving Frame owns this factory failure. Frames used only for
        // resource preparation can still be constructed without a submission.
        if commandBuffer == nil { hasInvalidResults = true }
    }

    init(device: RBDevice.Device, commandBuffer: CommandBuffer? = nil) {
        self.device = device
        self.commandBuffer = commandBuffer
        self.frameID = device.allocateFrameID(hasCommandBuffer: commandBuffer != nil)
        self.age = RBDevice.Device.currentAge
        buffers.append(nil)
        functions!.append(nil)
        textures!.append(0)
        // A portable command buffer retains its commands and callbacks for
        // resubmission. The callback owns Device, never Frame. Its token also
        // closes an unsubmitted Frame's collection boundary when the recording
        // is finally discarded; releasing Frame alone is too early.
        if let commandBuffer {
            let completion = RecordingCompletion(device: device, frameID: frameID)
            recording = completion
            commandBuffer.addCompletedHandler { _ in completion.completed() }
        } else {
            recording = nil
        }
    }

    deinit {
        endEncoding()
        if hasInvalidResults {
            Log.error("Frame \(frameID) may contain invalid results.")
        }
        // Function entries borrow their Library's ownership. Retire their
        // allocation chain before releasing resource-table owners.
        functions = nil
        // Frame owners retire before the Texture table's separate parents.
        heaps.removeAll()
        heaps = .init()
        let textureSnapshot = textures!.snapshot
        for index in 1..<textureSnapshot.count {
            let entry = textureSnapshot[index]
            if entry & 1 != 0 {
                let resource = Unmanaged<RBTexture>.fromOpaque(UnsafeRawPointer(bitPattern: entry & ~1)!).takeRetainedValue()
                resource.withRecyclingContext { resource.releaseOwner() }
            }
        }
        textures = nil
        let snapshot = buffers.snapshot
        for index in 1..<snapshot.count {
            if let resource = snapshot[index]?.takeRetainedValue() {
                resource.withRecyclingContext {
                    // CPU-only frames have no recording to retire their use.
                    if recording == nil && resource.isShared && resource.frameID == frameID {
                        resource.setFrameID(0, age: RBDevice.Device.currentAge)
                    }
                    resource.releaseOwner()
                }
            }
        }
    }

    func nextClipSerial() -> UInt32 {
        clipSerial &+= 1
        return clipSerial
    }

    func bufferID(_ buffer: RBBuffer) -> UInt32 {
        registerBuffer(buffer, command: true)
    }

    private func registerBuffer(_ buffer: RBBuffer, command: Bool) -> UInt32 {
        device.withQueueContext {
            if buffer.ownerContext == nil { buffer.ownerContext = device }
            buffer.setFrameID(frameID, age: age)
            if buffer.index == 0 {
                buffer.retainOwner()
                buffer.index = UInt32(buffers.append(.passRetained(buffer)))
                if buffer.isShared, let recording {
                    // Completed portable commands can be submitted again. Their
                    // separate storage owner retires only with the recording.
                    recording.sharedBuffers.append(RBBuffer.Owner(buffer))
                }
            }
            if command && commandBufferIndices[buffer.index] == nil {
                commandBufferIndices[buffer.index] = UInt32(commandBufferIndices.count + 1)
            }
            return buffer.index
        }
    }

    func commandBufferID(_ identifier: UInt32) -> UInt32 {
        commandBufferIndices[identifier] ?? identifier
    }

    func transportBufferID(_ buffer: RBBuffer) -> UInt32 {
        registerBuffer(buffer, command: false)
    }

    func allocateBufferRegion(length: Int, alignment: Int, reserve: Bool = false) -> RBBufferRegion? {
        allocateBufferRegion(length: length, alignment: alignment, reserve: reserve, transport: false)
    }

    func allocateTransportBufferRegion(length: Int, alignment: Int) -> RBBufferRegion? {
        allocateBufferRegion(length: length, alignment: alignment, reserve: false, transport: true)
    }

    private func allocateBufferRegion(length: Int, alignment: Int, reserve: Bool,
                                      transport: Bool) -> RBBufferRegion? {
        precondition(length > 0 && alignment.isPowerOfTwo)
        return device.withQueueContext {
            precondition(bufferReservation == nil)
            var currentBuffer = transport ? transportBuffer : self.currentBuffer
            var bufferOffset = transport ? transportOffset : self.bufferOffset
            defer {
                if transport {
                    transportBuffer = currentBuffer
                    transportOffset = bufferOffset
                } else {
                    self.currentBuffer = currentBuffer
                    self.bufferOffset = bufferOffset
                }
            }
            if length > device.sharedBufferCapacity {
                guard let temporary = device.allocateBuffer(length: length) else {
                    hasInvalidResults = true
                    return nil
                }
                _ = registerBuffer(temporary.resource, command: !transport)
                return RBBufferRegion(resource: temporary.resource, offset: 0, size: length)
            }
            // Callers retain their portable binding/copy alignment. Tight
            // bitmap uploads can request byte alignment independently.
            var offset = currentBuffer == nil ? 0 : bufferOffset.alignedUp(toMultipleOf: alignment)
            var remaining = currentBuffer.map { max(0, $0.length - offset) } ?? 0
            if length > remaining {
                guard let temporary = device.allocateSharedBuffer() else {
                    hasInvalidResults = true
                    return nil
                }
                let resource = temporary.resource
                _ = registerBuffer(resource, command: !transport)
                if !reserve && currentBuffer != nil && remaining > resource.length - length {
                    return RBBufferRegion(resource: resource, offset: 0, size: length)
                }
                currentBuffer = resource
                bufferOffset = 0
                offset = 0
                remaining = resource.length
            }
            let region = RBBufferRegion(resource: currentBuffer!, offset: offset,
                                        size: reserve ? remaining : length)
            if reserve { bufferReservation = region }
            else { bufferOffset = offset + length }
            return region
        }
    }

    func commitBufferRegion(_ region: RBBufferRegion, size: Int) -> RBBufferRegion {
        device.withQueueContext {
            precondition(size >= 0 && size <= region.size)
            if let reservation = bufferReservation {
                precondition(reservation.resource === region.resource && reservation.offset == region.offset)
                bufferOffset = region.offset + size
                bufferReservation = nil
            } else {
                // Dedicated allocations never change the shared cursor.
                precondition(region.resource.length > device.sharedBufferCapacity)
            }
            return RBBufferRegion(resource: region.resource, offset: region.offset, size: size)
        }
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

    func useTexture(_ texture: RBTexture) {
        dispatchPrecondition(condition: .onQueue(device.queue))
        if texture.ownerContext == nil { texture.ownerContext = device }
        texture.setFrameID(frameID, age: age)
        if let recording, let backing = texture.purgeableBacking {
            let residency = backing.retainRecordingResidency()
            recording.textureResidencies[ObjectIdentifier(residency)] = residency
        }
    }

    func textureID(_ texture: RBTexture?) -> UInt32 {
        dispatchPrecondition(condition: .onQueue(device.queue))
        guard let texture else { return 0 }
        useTexture(texture)
        if texture.index == 0 {
            let owns = texture.recyclingDevice == nil
            if owns { texture.retainOwner() }
            let reference = owns ? Unmanaged.passRetained(texture) : .passUnretained(texture)
            let pointer = UInt(bitPattern: reference.toOpaque())
            // Capture ownership once. Pool transfer can later clear the Device
            // pointer without changing the existing table entry's tag.
            texture.index = UInt32(textures!.append(pointer | (owns ? 1 : 0)))
        }
        return texture.index
    }

    func acquireQueue() -> RBRenderQueue {
        poolLock.withLock { pool.popLast() } ?? RBRenderQueue()
    }

    // The Frame forwards the task request and transfers the resulting resource.
    // Texture owns descriptor preparation, allocation and wrapper construction.
    func allocateTaskTexture(format: PixelFormat, size: SIMD2<Int32>,
                             mipLevels: UInt32, colorSpace: RBColorSpace,
                             commandBuffer: CommandBuffer) -> RBTexture.Owner? {
        let allocation: RBTexture.Owner? = device.withQueueContext {
            guard let descriptor = RBTexture.makeTaskDescriptor(format: format, size: size,
                                                                mipLevels: mipLevels) else { return nil }
            let gpu = commandBuffer.device
            let commandQueue = commandBuffer.commandQueue
            let queueIdentity = commandQueue as AnyObject
            precondition(device.graphicsDevice as AnyObject? === gpu as AnyObject)
            if let requirements = gpu.textureHeapRequirements(descriptor: descriptor),
               requirements.supportsHeapAllocation {
                let base = UInt64(size.x) * UInt64(size.y) &* UInt64(format.bytesPerPixel)
                let estimate = base == 0 ? UInt64(requirements.size)
                    : mipLevels < 2 ? base : base &+ base / 3
                var candidates = RBVector<32, RBHeapCandidate>()
                for index in 0..<heaps.count {
                    let owner = heaps[index]
                    let available = owner.resource.size - owner.resource.heap.usedSize
                    if (owner.resource.reuseQueue == nil || owner.resource.reuseQueue === queueIdentity),
                       available >= 0 && UInt64(available) >= estimate {
                        candidates.append(.init(index: UInt32(index), capacity: UInt32(truncatingIfNeeded: available)))
                    }
                }
                RBHeapCandidate.sort(&candidates)
                for index in 0..<candidates.count {
                    let candidate = candidates[index]
                    let heap = heaps[Int(candidate.index)].resource
                    if let texture = heap.heap.makeTexture(requirements: requirements) {
                        heap.reuseQueue = queueIdentity
                        return RBTexture.Owner(RBTexture(texture: texture, colorSpace: colorSpace, heap: heap))
                    }
                }
                var temporary = device.allocateSharedHeap(requirements: requirements,
                                                          commandQueue: commandQueue)
                if let owner = temporary,
                   let texture = owner.resource.heap.makeTexture(requirements: requirements) {
                    let result = RBTexture.Owner(RBTexture(texture: texture, colorSpace: colorSpace, heap: owner.resource))
                    heaps.append(owner)
                    temporary = nil
                    return result
                }
                // A failed factory returns its temporary Heap owner to the
                // Device pool before the standalone fallback is attempted.
                temporary = nil
            }
            return device.allocateSharedTexture(format: format, size: size, mipLevels: mipLevels,
                                                colorSpace: colorSpace, usage: 1,
                                                commandQueue: commandQueue)
        }
        if allocation == nil { invalidateResults() }
        return allocation
    }

    // Auxiliary attachments use exact dimensions and their separate shared
    // resource families. They do not enter the task Heap candidate search.
    func allocatePassAttachment(format: PixelFormat, size: SIMD2<Int32>,
                                colorSpace: RBColorSpace, usage: UInt8) -> RBTexture.Owner? {
        guard (3...5).contains(usage) else { return nil }
        return device.withQueueContext {
            let allocation = device.allocateSharedTexture(format: format, size: size, mipLevels: 1,
                colorSpace: colorSpace, usage: usage, exactSize: true,
                commandQueue: commandBuffer?.commandQueue)
            // Later successful requests cannot repair an earlier failed pass.
            if allocation == nil { hasInvalidResults = true }
            return allocation
        }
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
        if pass.queue == nil && pass.initialState != .clear {
            if final && pass.hasPendingEncoding {
                let identity = ObjectIdentifier(pass.descriptor)
                if encodesAsynchronously {
                    let owner = UnsafeSendableBox(Unmanaged.passUnretained(self))
                    device.encoderQueue.async {
                        owner.value.takeUnretainedValue().closeEncoder(matching: identity)
                    }
                } else {
                    device.withEncoderContext { closeEncoder(matching: identity) }
                }
                pass.hasPendingEncoding = false
            }
            return
        }
        let queue = pass.queue ?? acquireQueue()
        pass.queue = nil
        if !final && queue.operations.count >= 1024 { encodesAsynchronously = true }
        var discardedAttachments: UInt8 = 0
        if final {
            if pass.attachments[1].owner != nil && pass.readMask & 0x18 == 0 { discardedAttachments |= 1 }
            if pass.attachments[2].owner != nil && pass.readMask & 0x04 == 0 { discardedAttachments |= 2 }
            if pass.depthFormat.isStencilFormat && pass.readMask & 0x01 == 0 { discardedAttachments |= 4 }
        }
        precondition(queue.encoderData == nil)
        pass.descriptorWasPublished = true
        queue.encoderData = .init(frame: .passUnretained(self), descriptor: pass.descriptor,
                                  viewport: pass.viewport, depthEnabled: pass.depthFormat.isDepthFormat,
                                  discardedAttachments: discardedAttachments, final: final, buffers: bufferSnapshot,
                                  functions: functionSnapshot, textures: textureSnapshot,
                                  encodingStatus: pass.encodingStatus, recordsBackdropBounds: pass.recordsBackdropBounds)
        pass.initialState = .preserve
        if !final {
            // A later chunk shares the same descriptor and active encoder.
            // Keep the first chunk's initialization through final retirement.
            pass.readMask = 0x3f
            pass.writeMask = 0x3f
        }
        if encodesAsynchronously {
            let work = UnsafeSendableBox(queue)
            device.encoderQueue.async {
                // Do not retain Frame in the callback. Its destructor joins
                // this work before the borrowed tables or queue pool retire.
                work.value.encoderData!.frame.takeUnretainedValue().encodeAndRecycle(work.value)
            }
        } else {
            device.withEncoderContext { encodeAndRecycle(queue) }
        }
        pass.hasPendingEncoding = !final
    }

    // Portable callers can submit while their Backend still owns Frame. They
    // join CPU encoding at that boundary, independently of GPU completion.
    func endEncoding() {
        // A resource-only or already synchronous Frame has no reader to join.
        // In particular, an empty preparation Frame never needs its Device here.
        if !encodesAsynchronously && renderPass == nil { return }
        device.withEncoderContext { closeEncoder() }
    }

    private func closeEncoder(matching identity: ObjectIdentifier? = nil) {
        dispatchPrecondition(condition: .onQueue(device.encoderQueue))
        if let identity, descriptorIdentity != identity { return }
        renderPass?.end()
        renderPass = nil
        descriptorIdentity = nil
    }

    private func encodeAndRecycle(_ queue: RBRenderQueue) {
        encodePass(queue)
        queue.encoderData = nil
        poolLock.withLock { pool.append(queue) }
    }

    private func encodePass(_ queue: RBRenderQueue) {
        dispatchPrecondition(condition: .onQueue(device.encoderQueue))
        let data = queue.encoderData!
        // Swift's descriptor contains value arrays. Apply captured final-load
        // decisions on Encoder so repeated final flushes cannot race an older
        // chunk's descriptor read. The retained descriptor identity is shared.
        if data.discardedAttachments & 1 != 0 { data.descriptor.value.colorAttachments[1].loadAction = .dontCare }
        if data.discardedAttachments & 2 != 0 { data.descriptor.value.colorAttachments[2].loadAction = .dontCare }
        if data.discardedAttachments & 4 != 0 { data.descriptor.value.depthStencilAttachment.stencilLoadAction = .dontCare }
        if renderPass == nil {
            let createdPass = commandBuffer.flatMap { commandBuffer in
                RenderCommandPass(commandBuffer: commandBuffer,
                                  descriptor: data.descriptor.value,
                                  viewport: data.viewport)
            }
            // An encoder attempt consumes the initial load action, including
            // a dropped chunk. A later attempt preserves attachment contents.
            if commandBuffer != nil && !data.descriptor.value.colorAttachments.isEmpty {
                data.descriptor.value.colorAttachments[0].loadAction = .load
            }
            guard let pass = createdPass else {
                // CPU recording can fail even when the eventual submission
                // succeeds. Invalidate only this pass's prepared output.
                data.encodingStatus?.failEncoding()
                queue.operations.removeAll(keepingCapacity: true)
                Log.error("Failed to create the frame's render command encoder.")
                return
            }
            renderPass = pass
            descriptorIdentity = ObjectIdentifier(data.descriptor)
        }
        precondition(descriptorIdentity == ObjectIdentifier(data.descriptor))
        let pass = renderPass!
        if !queue.operations.isEmpty {
            let state = RBRenderQueue.EncoderState(device: device, renderPass: pass, buffers: data.buffers,
                                                   functions: data.functions, textures: data.textures)
            let encoded = queue.encode(state, depthEnabled: data.depthEnabled,
                trackingBackdrop: data.recordsBackdropBounds ? data.encodingStatus : nil)
            if !encoded { data.encodingStatus?.failEncoding() }
        }
        if data.final {
            closeEncoder()
        }
    }
}
