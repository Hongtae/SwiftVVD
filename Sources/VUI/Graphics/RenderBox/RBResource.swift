//
//  File: RBResource.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Synchronization
import VVD

class RBResource {
    let object: AnyObject?
    private(set) var parent: RBResource?
    private var parentOwner: RBResourceOwner<RBResource>?
    private(set) var frameID: UInt32 = 0
    private(set) var age: UInt32 = 0
    var index: UInt32 = 0
    private(set) var ownerCount = 0
    private(set) var isVolatile = false
    // All recordings using this backing share a token. The collector can
    // discard its own owner even while GPU commands still retain the storage.
    final class RecordingResidency: Sendable {}
    private weak var recordingResidency: RecordingResidency?
    var purgeableBacking: RBResource? { canPurge ? self : parent?.purgeableBacking }

    func retainRecordingResidency() -> RecordingResidency {
        precondition(canPurge)
        if let recordingResidency { return recordingResidency }
        let residency = RecordingResidency()
        recordingResidency = residency
        return residency
    }

    func makeVolatileIfUnrecorded() {
        if recordingResidency == nil { setVolatile(true) }
    }

    let canPurge: Bool
    // Unpooled owners also retire on their logical Device queue. This weak
    // bridge is independent of whether the resource has a recycling target.
    weak var ownerContext: RBDevice.Device?

    init(object: AnyObject?, parent: RBResource? = nil, parentOwner: RBResourceOwner<RBResource>? = nil,
         canPurge: Bool = false) {
        self.object = object
        self.canPurge = canPurge
        self.parent = parent
        self.parentOwner = parentOwner
    }

    deinit {
        // A view's backing resource retires before its own backend object.
        parent = nil
        parentOwner = nil
    }

    func retainOwner() { ownerCount += 1 }

    func releaseOwner() {
        precondition(ownerCount > 0)
        ownerCount -= 1
        if ownerCount == 0 { finalize() }
    }

    func finalize() {}

    func withRecyclingContext<Result>(_ body: () -> Result) -> Result {
        if let device = ownerContext { return device.withQueueContext(body) }
        return body()
    }

    func setPurgeableState(_ state: TexturePurgeableState) -> TexturePurgeableState {
        preconditionFailure("A purgeable resource must provide its backend state receiver.")
    }

    // Zero/one preserve the requested flag or report discarded old contents;
    // two means restoration failed without publishing the requested flag.
    @discardableResult
    func setVolatile(_ value: Bool) -> UInt32 {
        if value == isVolatile { return value ? 1 : 0 }
        guard canPurge else {
            isVolatile = value
            return value ? 1 : 0
        }
        let old = setPurgeableState(value ? .volatile : .nonVolatile)
        if !value && setPurgeableState(.keepCurrent) != .nonVolatile { return 2 }
        isVolatile = value
        return old == .empty || value ? 1 : 0
    }

    func setFrameID(_ frameID: UInt32, age: UInt32) {
        // Zero denotes an unregistered resource. Retiring a recording and
        // entering the free pool are distinct transitions even if both
        // clear the stamp. Expiration starts at free-list insertion.
        guard frameID == 0 || self.frameID != frameID else { return }
        self.frameID = frameID
        self.age = age
        index = 0
        parent?.setFrameID(frameID, age: age)
    }
}

final class RBBuffer: RBResource {
    var buffer: GPUBuffer { object as! GPUBuffer }
    let length: Int
    private var mapping: UnsafeMutableRawPointer?
    var contents: UnsafeMutableRawPointer { mapping! }
    let isShared: Bool
    typealias Owner = RBResourceOwner<RBBuffer>
    typealias Pool = RBResourcePool<RBBuffer>

    init?(buffer: GPUBuffer, shared: Bool = false) {
        guard let contents = buffer.contents() else { return nil }
        self.length = buffer.length
        self.mapping = contents
        self.isShared = shared
        super.init(object: buffer, canPurge: true)
    }

    override func setPurgeableState(_ state: TexturePurgeableState) -> TexturePurgeableState {
        buffer.setPurgeableState(state)
    }

    @discardableResult
    override func setVolatile(_ value: Bool) -> UInt32 {
        let result = super.setVolatile(value)
        if value { mapping = nil }
        else if result != 2 && mapping == nil {
            // Restored storage may have a different CPU mapping.
            mapping = buffer.contents()
            if mapping == nil { return 2 }
        }
        return result
    }

    override func releaseOwner() {
        super.releaseOwner()
        if isShared && ownerCount == 1 { ownerContext?.requestBufferCollection() }
    }
}

final class RBTexture: RBResource {
    final class Upload: Sendable {
        enum State: Sendable {
            case pending(GPUSemaphore, CommandQueue)
            case succeeded, failed
        }
        private let state: Mutex<State>

        init(ready: GPUSemaphore, producer: CommandQueue) {
            state = Mutex(.pending(ready, producer))
        }

        var failed: Bool {
            state.withLock {
                if case .failed = $0 { return true }
                return false
            }
        }

        func prepare(_ texture: Texture, on commands: CommandBuffer, beforeNextPass: Bool = false) -> Bool {
            switch state.withLock({ $0 }) {
            case .pending(let ready, let producer):
                if beforeNextPass, commands.status == .ready {
                    guard texture.device as AnyObject === commands.device as AnyObject else { return false }
                    if producer as AnyObject !== commands.commandQueue as AnyObject {
                        commands.encodeWaitSemaphore(ready, value: 1)
                    }
                    return true
                }
                return ImageTexture.texture(texture, ready: ready, producer: producer, for: commands) != nil
            case .succeeded: return true
            case .failed: return false
            }
        }

        func complete(error: CommandBufferError?) {
            state.withLock {
                guard case .pending = $0 else { return }
                $0 = error == nil ? .succeeded : .failed
            }
        }
    }

    // Rendered cache entries can be published while their recording is still
    // unsubmitted. Sharing them requires the same recording, or an accepted
    // earlier submission on the same queue. Keep this separate from uploads,
    // which submit before publication and carry an explicit GPU dependency.
    final class Preparation: @unchecked Sendable {
        weak var producer: AnyObject?
        let queue: AnyObject
        let source: Preparation?
        let upload: Upload?
        let encodingStatus = RBRenderPass.EncodingStatus()
        let completed = Mutex<Bool?>(nil)

        init(_ commands: CommandBuffer, source: RBTexture) {
            self.source = source.preparedSource
            self.upload = source.sourceUpload
            producer = commands as AnyObject
            queue = commands.commandQueue as AnyObject
        }

        func canSample(on commands: CommandBuffer) -> Bool {
            guard queue === commands.commandQueue as AnyObject, upload?.failed != true,
                  source?.canSample(on: commands) != false else { return false }
            let available: Bool
            if let success = completed.withLock({ $0 }) {
                available = success
            } else if let producer = producer as? CommandBuffer {
                available = producer as AnyObject === commands as AnyObject || producer.status == .committed
            } else {
                return false
            }
            // Once submission or completion is visible, also observe any CPU
            // encoding failure published before that submission.
            return available && !encodingStatus.droppedCommands
        }
    }

    private var preparation: Preparation?
    // Portable uploads submit independently before cache publication. Their
    // completion state does not add a parent to the prepared resource.
    private var upload: Upload?
    var gpuTexture: Texture? { object as? Texture }
    // Allocated targets and prepared source entries require GPU storage. The
    // Device default can instead retain a logical owner with no GPU object;
    // sampled consumers transport that value through gpuTexture.
    var texture: Texture { gpuTexture! }
    // Allocated task textures and prepared images carry their resolved encoding.
    // Supplied targets may leave it to the receiving pass.
    private(set) var colorSpace: RBColorSpace?
    // Only allocation paths with checked Usage inputs enter the shared pool.
    let sharedUsage: UInt8?
    let usage: UInt8
    let swizzle: UInt8
    let isView: Bool
    // The backend view retains its backing wrapper. This weak identity is
    // used by the Device view list without adding a logical Resource parent.
    weak var viewSource: (any Texture)?
    private weak var viewBacking: RBResource?
    override var purgeableBacking: RBResource? { viewBacking ?? super.purgeableBacking }
    weak var recyclingDevice: RBDevice.Device?
    // Scratch storage can be reused before completion only on this queue.
    // Retain its identity so another queue cannot acquire the same address.
    var reuseQueue: AnyObject?
    typealias Owner = RBResourceOwner<RBTexture>
    typealias Pool = RBResourcePool<RBTexture>
    let allocatedSize: UInt32

    init(texture: Texture?, colorSpace: RBColorSpace? = nil, heap: RBResourceHeap? = nil,
         parent: RBResource? = nil, sharedUsage: UInt8? = nil, usage: UInt8 = 6, swizzle: UInt8 = 0,
         viewSource: RBTexture? = nil) {
        precondition(heap == nil || parent == nil)
        self.colorSpace = colorSpace
        self.sharedUsage = sharedUsage
        self.usage = sharedUsage ?? usage
        self.swizzle = swizzle
        self.isView = parent is RBTexture || viewSource != nil
        self.viewSource = viewSource?.gpuTexture
        self.viewBacking = viewSource?.purgeableBacking
        let isTransient = texture?.isTransient ?? false
        self.allocatedSize = isTransient ? 0 : UInt32(truncatingIfNeeded: texture?.allocatedSize ?? 0)
        // Finish the optional owner construction before delegating initialization.
        // Keeping its branch in the super call can extend self ownership in
        // optimized builds.
        let backing: RBResource? = parent ?? heap as RBResource?
        let parentOwner = backing.map(RBResourceOwner<RBResource>.init)
        let canPurge = texture != nil && backing == nil && viewSource == nil && self.usage != 6 && !isTransient
        super.init(object: texture, parent: backing, parentOwner: parentOwner, canPurge: canPurge)
    }

    override func withRecyclingContext<Result>(_ body: () -> Result) -> Result {
        if let device = recyclingDevice { return device.withQueueContext(body) }
        if let parent { return parent.withRecyclingContext(body) }
        return super.withRecyclingContext(body)
    }

    override func finalize() {
        if let device = recyclingDevice {
            recyclingDevice = nil
            device.recycleTexture(self)
        } else if parent is RBResourceHeap {
            makeAliasable()
        }
    }

    override func setPurgeableState(_ state: TexturePurgeableState) -> TexturePurgeableState {
        texture.setPurgeableState(state)
    }

    func prepareForReuse(colorSpace: RBColorSpace?) { self.colorSpace = colorSpace }

    func setUpload(ready: GPUSemaphore, producer: CommandQueue) -> Upload {
        let upload = Upload(ready: ready, producer: producer)
        self.upload = upload
        return upload
    }

    private var sourceUpload: Upload? {
        upload ?? preparation?.upload ?? (parent as? RBTexture)?.sourceUpload
    }

    var hasFailedUpload: Bool { sourceUpload?.failed == true }

    @discardableResult
    func setPreparation(on commands: CommandBuffer, source: RBTexture) -> Preparation {
        // Preserve the input result, rather than its resource owner, when
        // later levels are scheduled before an earlier pass has encoded.
        let state = Preparation(commands, source: source)
        preparation = state
        commands.addCompletedHandler { _, error in
            state.completed.withLock { $0 = error == nil }
        }
        return state
    }

    private var preparedSource: Preparation? {
        preparation ?? (parent as? RBTexture)?.preparedSource
    }

    func canSample(on commands: CommandBuffer) -> Bool {
        if upload?.failed == true { return false }
        if let parent = parent as? RBTexture, !parent.canSample(on: commands) { return false }
        return preparation?.canSample(on: commands) ?? true
    }

    func prepareForSampling(on commands: CommandBuffer) -> Bool {
        if let preparation, !preparation.canSample(on: commands) { return false }
        if let parent = parent as? RBTexture, !parent.prepareForSampling(on: commands) { return false }
        return upload?.prepare(texture, on: commands) ?? true
    }

    func makeAliasable() {
        guard let heap = parent as? RBResourceHeap else { return }
        heap.withRecyclingContext { texture.makeAliasable() }
    }

    static func makeTaskDescriptor(format: PixelFormat, size: SIMD2<Int32>,
                                   mipLevels: UInt32) -> TextureDescriptor? {
        guard size.x > 0, size.y > 0 else { return nil }
        var usage: TextureUsage = [.renderTarget, .sampled, .copySource]
        if [.rgba8Unorm, .bgra8Unorm, .rgba8Unorm_srgb, .bgra8Unorm_srgb].contains(format) {
            usage.insert(.pixelFormatView)
        }
        return TextureDescriptor(textureType: .type2D, pixelFormat: format,
            width: Int(size.x), height: Int(size.y), mipmapLevels: Int(mipLevels),
            usage: usage)
    }


}

struct RBBufferRegion {
    // The Device or Frame owns the wrapper; a region only borrows it.
    unowned let resource: RBBuffer
    let offset: Int
    let size: Int

    var buffer: GPUBuffer { resource.buffer }
}
