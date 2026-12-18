//
//  File: RBDevice.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import Synchronization
import VVD

final class RBDevice: @unchecked Sendable {
    let rbDevice: Device

    init(device: GraphicsDevice?) {
        rbDevice = Device(device: device)
        rbDevice.wrapper = self
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var sharedDevices: [ObjectIdentifier: RBDevice] = [:]
    private static let reflectionDevice = RBDevice(device: nil)

    static func sharedDevice(_ device: GraphicsDevice?) -> RBDevice {
        guard let device else { return reflectionDevice }
        lock.lock()
        defer { lock.unlock() }
        let key = ObjectIdentifier(device as AnyObject)
        if let shared = sharedDevices[key] { return shared }
        let shared = RBDevice(device: device)
        sharedDevices[key] = shared
        return shared
    }

    static func purgeSharedDevices() {
        lock.lock()
        let retired = sharedDevices
        sharedDevices = [:]
        lock.unlock()
        // Release only the selector's ownership, outside its lock. Pending
        // work and explicit owners retain their logical Devices independently.
        withExtendedLifetime(retired) {}
    }

    private static let compilationQueue = DispatchQueue(label: "renderbox.shader-compilation",
                                                        qos: .userInitiated)

    func compileShader(_ shader: RBShader) throws {
        guard let usage = shader.type else { throw RBShaderError.missingType() }
        _ = try RBFunctionLibrary.compileShader(device: rbDevice, closure: shader.closure, usage: usage)
    }

    func compileShader(_ shader: RBShader, completionQueue: DispatchQueue? = nil,
                       handler: @escaping @Sendable ((any Error)?) -> Void) {
        let compilation = Compilation(device: self, shader: shader, queue: completionQueue, handler: handler)
        Self.compilationQueue.async { compilation.run() }
    }

    // The shader is immutable after publication to the compilation worker.
    // Only the worker reads this captured state; completion owns error/handler.
    private final class Compilation: @unchecked Sendable {
        private var device: RBDevice?
        private var shader: RBShader?
        private var handler: (@Sendable ((any Error)?) -> Void)?
        private var queue: DispatchQueue?

        init(device: RBDevice, shader: RBShader, queue: DispatchQueue?,
             handler: @escaping @Sendable ((any Error)?) -> Void) {
            self.device = device
            self.shader = shader
            self.handler = handler
            self.queue = queue
        }

        deinit {
            queue = nil
            handler = nil
            shader = nil
            device = nil
        }

        func run() {
            let error: (any Error)?
            do {
                try device!.compileShader(shader!)
                error = nil
            } catch let failure {
                error = failure
            }
            let handler = handler!
            (queue ?? .main).async { [handler, error] in handler(error) }
        }
    }

    // The wrapper, logical cache owner, and backend GPU have distinct lifetimes.
    final class Device: @unchecked Sendable {
        weak var wrapper: RBDevice?
        let graphicsDevice: GraphicsDevice?
        // Hits need not wait for queued frame work. Only the device queue
        // creates and publishes resources, and counts failed window attempts.
        let drawingResources = Mutex(WeakObject<RenderDeviceResources>(nil))
        var consecutiveWindowResourceFailures = 0
        let transientAttachmentMemory: Bool
        let defaultDepth: Bool
        let defaultStencil: Bool
        let queue = DispatchQueue(label: "renderbox.device", qos: .userInteractive)
        let encoderQueue = DispatchQueue(label: "renderbox.encoder", qos: .userInteractive)
        private let queueContext = DispatchSpecificKey<UInt8>()
        private let encoderContext = DispatchSpecificKey<UInt8>()
        private var frameID: UInt32 = 0
        private var glyphAccess: GlyphLock?
        private let completionLock = NSLock()
        private var completedFrameID: UInt32 = 0
        private var latestCompletedFrameID: UInt32 = 0
        private var outstandingFrameIDs: Set<UInt32> = []
        private let collectionLock = NSLock()
        private var collectionRequested = false
        private var collectionTimes: [UInt32] = []
        struct TextureCacheKey: Hashable {
            let source: UInt64
            let type: UInt8
            let colorSpace: UInt32?
        }
        private(set) var textureCaches: [TextureCacheKey: RBTextureCache] = [:]
        let heapPool = RBResourceHeap.Pool(byteSize: { $0.size })
        let texturePool = RBTexture.Pool(byteSize: { Int($0.allocatedSize) })
        let sharedTextureViews = RBTexture.Pool(byteSize: { _ in 0 })
        let sharedBufferCapacity = 65_536
        let freeBuffers = RBBuffer.Pool(byteSize: { $0.length })
        let busyBuffers = RBBuffer.Pool(byteSize: { $0.length })
        var allocatedBufferBytes = 0
        private(set) var indexBuffer: RBBuffer?
        private(set) var indexRegions: [RBBufferRegion] = []
        private(set) var defaultLibrary: RBDefaultLibrary?
        private var preloadError: (any Error)?
        private var invalidTextureOwner: RBTexture.Owner?

        struct Entry {
            weak var source: RBCustomShader.Library?
            let library: RBFunctionLibrary?
        }
        private(set) var functionLibraries: [UInt32: Entry] = [:]

        // Portable descriptors retain all compiler and attachment variants;
        // prepared Function identifiers replace Frame-local indices in keys.
        enum RenderPipelineKey: Hashable {
            case builtin(RenderDeviceResources.RenderStateDescriptor)
            case custom(UInt32, RBFunction.Backend.RenderStateKey)
        }

        final class RenderPipelineEntry {
            let state: RenderPipelineState
            private(set) var frameID: UInt32 = 0
            private(set) var age: UInt32 = 0
            private(set) var useCount: UInt32 = 0

            init(state: RenderPipelineState) { self.state = state }

            func markUse(frameID: UInt32, age: UInt32) {
                guard self.frameID != frameID else { return }
                self.frameID = frameID
                self.age = age
                useCount &+= 1
            }
        }

        private(set) var renderPipelines: [RenderPipelineKey: RenderPipelineEntry] = [:]

        init(device: GraphicsDevice?) {
            graphicsDevice = device
            transientAttachmentMemory = device?.features.contains(.transientAttachmentMemory) == true
            // Depth scheduling belongs to the common command stream. The
            // availability of transient storage only selects memory placement.
            defaultDepth = true
            defaultStencil = true
            queue.setSpecific(key: queueContext, value: 1)
            encoderQueue.setSpecific(key: encoderContext, value: 1)
            // Initialization has its own strong logical-Device lease. A queued
            // collection still resolves only its weak wrapper when it executes.
            queue.async { [self] in
                _ = RBColorTransferTables.shared
                guard let graphicsDevice else { return }
                do {
                    _ = try acquireDrawingLibrary(on: graphicsDevice)
                } catch {
                    preloadError = error
                    Log.error("Unable to preload drawing resources: \(error)")
                }
            }
        }

        func depthStencilFormat(depth: Bool, stencil: Bool) -> RBDepthStencilFormat {
            switch (depth || defaultDepth, stencil || defaultStencil) {
            case (false, false): .none
            case (false, true): .stencil
            case (true, false): .depth
            case (true, true): .depthStencil
            }
        }

        func invalidTexture(on commands: CommandBuffer) -> RBTexture? {
            dispatchPrecondition(condition: .onQueue(queue))
            if invalidTextureOwner == nil || invalidTextureOwner?.resource.hasFailedUpload == true {
                // The Device owns this texel independently of any source cache.
                let pixel: [UInt8] = [0, 255, 255, 255]
                let texture: RBTexture?
                if let gpu = commands.device.makeTexture(descriptor: TextureDescriptor(
                    textureType: .type2D, pixelFormat: .bgra8Unorm, width: 1, height: 1,
                    usage: [.sampled, .copySource, .copyDestination, .pixelFormatView])) {
                    texture = pixel.withUnsafeBytes {
                        RBTexture.uploading($0.baseAddress!, width: 1, height: 1, bytesPerRow: 4,
                            format: .bgra8Unorm, colorSpace: .sRGB, swizzle: 0,
                            on: commands.commandQueue, owner: self, into: gpu)
                    }
                } else {
                    // The CPU default is still published when GPU creation
                    // fails. Its allocation is ordinary nonfailable construction.
                    let resource = RBTexture(texture: nil, colorSpace: .sRGB, usage: 0)
                    resource.ownerContext = self
                    texture = resource
                }
                guard let texture else { return nil }
                invalidTextureOwner = RBTexture.Owner(texture)
            }
            let texture = invalidTextureOwner!.resource
            return texture.prepareForSampling(on: commands) ? texture : nil
        }

        func acquireDrawingLibrary(on device: GraphicsDevice) throws -> RBDefaultLibrary {
            dispatchPrecondition(condition: .onQueue(queue))
            // Deliver a failed eager attempt once. The following acquisition
            // retries only the resources that the device still needs.
            if let preloadError {
                self.preloadError = nil
                throw preloadError
            }
            if indexBuffer == nil { try makeIndexBuffer(on: device) }
            if let defaultLibrary { return defaultLibrary }
            let library = try RBDefaultLibrary(device: device)
            defaultLibrary = library
            return library
        }

        // A synchronous receiving call may already run on this logical
        // Device. Reuse that scope; a physical GPU shared by another Device
        // does not establish this queue's resource-table ownership.
        var isOnQueue: Bool { DispatchQueue.getSpecific(key: queueContext) != nil }

        func withQueueContext<Result>(_ body: () throws -> Result) rethrows -> Result {
            if isOnQueue { return try body() }
            return try queue.sync(execute: body)
        }

        // Builtin preparation can run on the producer; Custom receiving already
        // runs on Encoder. Both access the same logical Device table in order.
        func withEncoderContext<Result>(_ body: () throws -> Result) rethrows -> Result {
            if DispatchQueue.getSpecific(key: encoderContext) != nil { return try body() }
            return try encoderQueue.sync(execute: body)
        }

        func renderPipelineState(key: RenderPipelineKey, frameID: UInt32, age: UInt32,
                                 make: () throws -> RenderPipelineState?) rethrows -> RenderPipelineState? {
            dispatchPrecondition(condition: .onQueue(encoderQueue))
            let entry: RenderPipelineEntry
            if let cached = renderPipelines[key] {
                entry = cached
            } else {
                guard let state = try make() else { return nil }
                entry = RenderPipelineEntry(state: state)
                renderPipelines[key] = entry
            }
            entry.markUse(frameID: frameID, age: age)
            return entry.state
        }

        private func pruneRenderPipelines(completed: UInt32, now: UInt32, nextCollection: inout UInt32) {
            dispatchPrecondition(condition: .onQueue(encoderQueue))
            let threshold = now &- 1200
            renderPipelines = renderPipelines.filter { _, entry in
                if Int32(bitPattern: entry.frameID &- completed) > 0 { return true }
                if entry.age <= threshold { return false }
                nextCollection = min(nextCollection, entry.age &- threshold)
                return true
            }
        }

        func glyphLock() -> GlyphLock {
            dispatchPrecondition(condition: .onQueue(queue))
            if glyphAccess == nil { glyphAccess = GlyphLock() }
            return glyphAccess!
        }

        func withGlyphAccess<Result>(font: RBGlyphFont, linear: SIMD4<Double>,
                                     translation: SIMD2<Double> = .zero, style: UInt32 = 0x43d,
                                     dilation: SIMD2<Double>,
                                     _ body: (GlyphLock) throws -> Result) rethrows -> Result? {
            try withQueueContext {
                let lock = glyphLock()
                guard lock.access(font: font.backend, linear: linear, translation: translation,
                                  style: style, dilation: dilation) else { return nil }
                defer { lock.unlock() }
                return try body(lock)
            }
        }

        static var currentAge: UInt32 {
            UInt32(truncatingIfNeeded: UInt64(0.5.addingProduct(ProcessInfo.processInfo.systemUptime, 60)))
        }

        func textureCache(_ source: Texture, colorSpace: RBColorSpace? = nil,
                          create: Bool) -> RBTextureCache? {
            dispatchPrecondition(condition: .onQueue(queue))
            precondition(graphicsDevice != nil &&
                         source.device as AnyObject === graphicsDevice! as AnyObject)
            let colorSpace = colorSpace ?? RBRenderParams.defaultColorSpace(for: source.pixelFormat)
            let key = TextureCacheKey(source: UInt64(UInt(bitPattern: ObjectIdentifier(source))),
                                      type: ImageTexture.SourceKind.gpuTexture.rawValue,
                                      colorSpace: colorSpace.rawValue)
            // A new texture can reuse an expired source's address before pruning.
            if let cache = textureCaches[key], cache.source === source { return cache }
            guard create else { return nil }
            let cache = RBTextureCache(source: source, device: self, colorSpace: colorSpace)
            textureCaches[key] = cache
            return cache
        }

        func textureCache(_ source: ImageTexture, create: Bool) -> RBTextureCache? {
            dispatchPrecondition(condition: .onQueue(queue))
            guard source.sourceKind == .bitmap else {
                guard let texture = source.texture, let graphicsDevice,
                      texture.device as AnyObject === graphicsDevice as AnyObject else { return nil }
                return textureCache(texture, colorSpace: source.colorSpace, create: create)
            }
            let key = TextureCacheKey(source: source.bitmapIdentifier!,
                                      type: ImageTexture.SourceKind.bitmap.rawValue,
                                      colorSpace: nil)
            if let cache = textureCaches[key] { return cache }
            guard create else { return nil }
            let cache = RBTextureCache(source: source, device: self)
            textureCaches[key] = cache
            return cache
        }

        func completeFrame(_ identifier: UInt32) {
            completionLock.withLock {
                outstandingFrameIDs.remove(identifier)
                if Int32(bitPattern: identifier &- latestCompletedFrameID) > 0 {
                    latestCompletedFrameID = identifier
                }
                advanceCompletedFrameID()
            }
            scheduleCollection(after: 0)
        }

        func releaseFrameRecording(_ identifier: UInt32) {
            let removed = completionLock.withLock {
                guard outstandingFrameIDs.remove(identifier) != nil else { return false }
                advanceCompletedFrameID()
                return true
            }
            if removed { scheduleCollection(after: 0) }
        }

        // External command buffers can be submitted on different GPU queues or
        // in a different order from Frame allocation. Collection may advance
        // only past recordings that completed or were finally discarded.
        // The lock protects this frontier and its outstanding IDs together.
        private func advanceCompletedFrameID() {
            var completed = latestCompletedFrameID
            for identifier in outstandingFrameIDs {
                if Int32(bitPattern: identifier &- completed) <= 0 {
                    completed = identifier &- 1
                }
            }
            if Int32(bitPattern: completed &- completedFrameID) > 0 {
                completedFrameID = completed
            }
        }

        var completedBufferFrameID: UInt32 {
            completionLock.withLock { completedFrameID }
        }

        func requestBufferCollection() { scheduleCollection(after: 0) }

        private func scheduleCollection(after delay: UInt32) {
            guard delay < 3600 else { return }
            let time = delay == 0 ? 0 : Self.currentAge &+ delay
            let enqueue = collectionLock.withLock {
                collectionRequested = true
                if let first = collectionTimes.first,
                   first <= time || (delay >= 60 && first &- time < 31) {
                    return false
                }
                collectionTimes.insert(time, at: 0)
                return true
            }
            guard enqueue else { return }
            // A delayed collection must not keep the wrapper or logical Device
            // alive. Completion handlers have their own strong Device capture.
            let collect: @Sendable () -> Void = { [weak wrapper] in
                guard let wrapper else { return }
                let device = wrapper.rbDevice
                let requested = device.collectionLock.withLock {
                    if let index = device.collectionTimes.firstIndex(of: time) {
                        device.collectionTimes.remove(at: index)
                    }
                    let requested = device.collectionRequested
                    device.collectionRequested = false
                    return requested
                }
                if requested { device.pruneCaches() }
            }
            if delay == 0 { queue.async(execute: collect) }
            else { queue.asyncAfter(deadline: .now() + .nanoseconds(Int(delay) * 16_666_666), execute: collect) }
        }

        private func pruneCaches() {
            dispatchPrecondition(condition: .onQueue(queue))
            let completed = completionLock.withLock { completedFrameID }
            let now = Self.currentAge
            var next = UInt32.max
            textureCaches = textureCaches.filter { _, cache in
                !cache.prune(completed: completed, recent: now &- 30,
                             expired: now &- 600, volatile: now &- 2, nextCollection: &next)
            }
            pruneHeaps(completed: completed, now: now, nextCollection: &next)
            pruneTextures(completed: completed, now: now, nextCollection: &next)
            pruneBuffers(now: now, nextCollection: &next)
            pruneSharedTextureViews(now: now, nextCollection: &next)
            // Frame tables borrow Functions. Finish earlier CPU encoding before
            // removing their prepared owners and backend resources.
            encoderQueue.sync {
                pruneRenderPipelines(completed: completed, now: now, nextCollection: &next)
            }
            let threshold = now &- 1200
            functionLibraries = functionLibraries.filter { _, entry in
                guard let library = entry.library else { return true }
                if library.isProtected {
                    library.prune(before: threshold)
                } else if library.age <= threshold {
                    // Finalization calls Device while holding the source lock.
                    // Acquire an active logical lease before taking that lock;
                    // a source already at zero will remove its own observers.
                    if let source = entry.source, source.retainIfActive() {
                        source.removeObserver(self)
                        source.release()
                    }
                    return false
                }
                if library.age > threshold { next = min(next, library.age &- threshold) }
                return true
            }
            if next != .max { scheduleCollection(after: next) }
            else { collectionLock.withLock { collectionRequested = false } }
        }

        func allocateFrameID(hasCommandBuffer: Bool) -> UInt32 {
            withQueueContext {
                frameID &+= 1
                // Register before publishing the ID, so a newer completion
                // cannot pass an earlier Frame whose callback is not set yet.
                if hasCommandBuffer {
                    completionLock.withLock { _ = outstandingFrameIDs.insert(frameID) }
                }
                return frameID
            }
        }

        // Select immutable geometry for the portable primitive vertex layout.
        // Counts remain separate from the borrowed regions: the quad consumes
        // only the first four entries of the shared restart strip.
        func primitiveIndexDraws(hasInnerMesh: Bool) -> [(region: RBBufferRegion, count: Int)] {
            hasInnerMesh
                ? [(indexRegions[3], 10), (indexRegions[4], 4)]
                : [(indexRegions[2], 4)]
        }

        static func quadIndices(count: Int) -> [UInt16] {
            precondition((1...Int(UInt16.max) / 4).contains(count))
            var quads: [UInt16] = []
            quads.reserveCapacity(count * 5 - 1)
            for i in UInt16(0)..<UInt16(count) {
                if i != 0 { quads.append(.max) }
                quads.append(contentsOf: [4 * i + 1, 4 * i, 4 * i + 2, 4 * i + 3])
            }
            return quads
        }

        private func makeIndexBuffer(on graphicsDevice: GraphicsDevice) throws {
            dispatchPrecondition(condition: .onQueue(queue))
            var triangles: [UInt16] = []
            for i in UInt16(0)..<21 {
                triangles.append(contentsOf: [4 * i + 1, 4 * i, 4 * i + 2])
            }
            let quads = Self.quadIndices(count: 13)
            let sequences: [[UInt16]] = [
                Array(0..<64), triangles, quads,
                [4, 0, 5, 1, 6, 2, 7, 3, 4, 0],
                [5, 4, 6, 7]
            ]
            var bytes = Data()
            var regions: [(offset: Int, size: Int)] = []
            for sequence in sequences {
                // Both GPU backends accept these UInt16 index offsets.
                bytes.append(Data(count: (4 - bytes.count % 4) % 4))
                let offset = bytes.count
                sequence.withUnsafeBytes { bytes.append(contentsOf: $0) }
                regions.append((offset, bytes.count - offset))
            }
            guard let gpu = graphicsDevice.makeBuffer(length: bytes.count,
                storageMode: .shared, cpuCacheMode: .writeCombined),
                  let buffer = RBBuffer(buffer: gpu) else {
                throw RenderDeviceResources.LoadError(message: "Unable to create the shared index buffer")
            }
            bytes.withUnsafeBytes {
                buffer.contents.copyMemory(from: $0.baseAddress!, byteCount: $0.count)
            }
            gpu.flush()
            indexBuffer = buffer
            indexRegions = regions.map { RBBufferRegion(resource: buffer, offset: $0.offset, size: $0.size) }
        }

        deinit {
            // Retire earlier CPU encoding before releasing cache membership
            // and pooled resources. This is independent of GPU completion.
            withEncoderContext {}
            glyphAccess = nil
            for entry in functionLibraries.values {
                entry.source?.removeObserver(self)
            }
            // Retire prepared membership before its resource lists, while
            // immutable default storage and the backend device are still alive.
            functionLibraries.removeAll()
            textureCaches.removeAll()
            renderPipelines.removeAll()
            sharedTextureViews.removeAll()
            texturePool.removeAll()
            heapPool.removeAll()
            busyBuffers.removeAll()
            freeBuffers.removeAll()
            invalidTextureOwner = nil
            indexRegions.removeAll()
            indexBuffer = nil
            defaultLibrary = nil
        }

        func functionLibrary(_ source: RBCustomShader.Library, name: String,
                             usage: Shader.UsageType) -> RBFunctionLibrary? {
            dispatchPrecondition(condition: .onQueue(queue))
            if let entry = functionLibraries[source.identifier] { return entry.library }
            let library: RBFunctionLibrary?
            do {
                library = try RBFunctionLibrary(device: self, source: source, name: name, usage: usage)
            } catch {
                library = nil
                functionLibraryError(sourceIdentifier: source.identifier,
                                     error: RBShaderError.libraryLoadFailed(underlying: error))
            }
            functionLibraries[source.identifier] = Entry(source: source, library: library)
            source.addObserver(self) { library, context in
                (context as! Device).removeFunctionLibrary(library)
            }
            return library
        }

        func renderPipelineState(function: RBFunction, frameID: UInt32, age: UInt32,
                                 deviceResources: RenderDeviceResources,
                                 renderPass: RenderCommandPass, blendState: BlendState,
                                 dithersColor: Bool, primitiveKind: UInt32?, paintBlend: UInt32? = nil, taskMasked: Bool? = nil,
                                 accumulatorCoverage: RBShader.AccumulatorCoverageState? = nil, colorOutput: Int = 0,
                                 effectFlags: UInt8 = 0,
                                 rasterInputs: RBCustomPlaneDraw.Inputs = [])
            throws -> (function: RBFunction.Backend, state: RenderPipelineState) {
            dispatchPrecondition(condition: .onQueue(encoderQueue))
            precondition(deviceResources.renderDevice === self)
            let backend = try function.loadFunction(on: self)
            let key = RBFunction.Backend.RenderStateKey(
                colorFormat: renderPass.colorFormat, depthFormat: renderPass.depthFormat,
                blendState: blendState, sampleCount: renderPass.sampleCount,
                dithersColor: dithersColor, primitiveKind: primitiveKind, paintBlend: paintBlend,
                taskMasked: taskMasked, accumulatorCoverage: accumulatorCoverage,
                coverageFormat: renderPass.coverageFormat, layerFormat: renderPass.layerFormat,
                colorOutput: colorOutput, effectFlags: effectFlags, rasterInputs: rasterInputs)
            guard let state = try renderPipelineState(key: .custom(function.identifier, key),
                frameID: frameID, age: age, make: {
                    try backend.makeRenderState(for: key, deviceResources: deviceResources)
                }) else {
                throw ShaderLibrary.BackendError.pipelineCreationFailed(function.info.name)
            }
            return (backend, state)
        }

        func removeFunctionLibrary(_ source: RBCustomShader.Library) {
            queue.sync {
                // An unsuccessful source retains its negative entry. Its weak
                // source link never becomes a pointer to a retired allocation.
                if let library = functionLibraries[source.identifier]?.library {
                    // Explicit compilation protects prepared functions beyond
                    // ordinary frame use. Drain earlier CPU encoding before
                    // retiring their library and backend resources.
                    if library.isProtected {
                        encoderQueue.sync {}
                    }
                    functionLibraries.removeValue(forKey: source.identifier)
                }
            }
        }

        func functionLibraryError(sourceIdentifier: UInt32, error: any Error) {
            queue.async { [self] in
                guard let source = functionLibraries[sourceIdentifier]?.source,
                      source.retainIfActive() else { return }
                DispatchQueue.main.async {
                    defer { source.release() }
                    source.logError(error)
                }
            }
        }
    }
}
