//
//  File: RBDevice.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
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
        let queue = DispatchQueue(label: "renderbox.device", qos: .userInteractive)
        let encoderQueue = DispatchQueue(label: "renderbox.encoder", qos: .userInteractive)
        private let queueContext = DispatchSpecificKey<UInt8>()
        private var frameID: UInt32 = 0
        private var glyphAccess: GlyphLock?
        private let completionLock = NSLock()
        private var completedFrameID: UInt32 = 0
        private let collectionLock = NSLock()
        private var collectionRequested = false
        private var collectionTimes: [UInt32] = []
        private(set) var textureCaches: [ObjectIdentifier: RBTextureCache] = [:]
        private(set) var indexBuffer: RBBuffer?
        private(set) var indexRegions: [RBBufferRegion] = []

        struct Entry {
            weak var source: RBCustomShader.Library?
            let library: RBFunctionLibrary?
        }
        private(set) var functionLibraries: [UInt32: Entry] = [:]

        init(device: GraphicsDevice?) {
            graphicsDevice = device
            queue.setSpecific(key: queueContext, value: 1)
        }

        // A synchronous receiving call may already run on this logical
        // Device. Reuse that scope; a physical GPU shared by another Device
        // does not establish this queue's resource-table ownership.
        func withQueueContext<Result>(_ body: () throws -> Result) rethrows -> Result {
            if DispatchQueue.getSpecific(key: queueContext) != nil { return try body() }
            return try queue.sync(execute: body)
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
            UInt32(truncatingIfNeeded: UInt64(ProcessInfo.processInfo.systemUptime * 60 + 0.5))
        }

        func textureCache(_ source: Texture, create: Bool) -> RBTextureCache? {
            dispatchPrecondition(condition: .onQueue(queue))
            precondition(graphicsDevice != nil &&
                         source.device as AnyObject === graphicsDevice! as AnyObject)
            let key = ObjectIdentifier(source)
            if let cache = textureCaches[key] { return cache }
            guard create else { return nil }
            let cache = RBTextureCache(source: source)
            textureCaches[key] = cache
            return cache
        }

        func completeFrame(_ identifier: UInt32) {
            completionLock.withLock {
                if Int32(bitPattern: identifier &- completedFrameID) > 0 {
                    completedFrameID = identifier
                }
            }
            scheduleCollection(after: 0)
        }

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
                             expired: now &- 600, nextCollection: &next)
            }
            if next != .max { scheduleCollection(after: next) }
            else { collectionLock.withLock { collectionRequested = false } }
        }

        func allocateFrameID() -> UInt32 {
            queue.sync {
                makeIndexBuffer()
                frameID &+= 1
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

        private func makeIndexBuffer() {
            dispatchPrecondition(condition: .onQueue(queue))
            // A reflection-only device has no GPU allocations.
            guard indexBuffer == nil, let graphicsDevice else { return }
            var triangles: [UInt16] = []
            for i in UInt16(0)..<21 {
                triangles.append(contentsOf: [4 * i + 1, 4 * i, 4 * i + 2])
            }
            var quads: [UInt16] = []
            for i in UInt16(0)..<13 {
                if i != 0 { quads.append(.max) }
                quads.append(contentsOf: [4 * i + 1, 4 * i, 4 * i + 2, 4 * i + 3])
            }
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
                preconditionFailure("Unable to create the shared index buffer.")
            }
            bytes.withUnsafeBytes {
                buffer.contents.copyMemory(from: $0.baseAddress!, byteCount: $0.count)
            }
            gpu.flush()
            indexBuffer = buffer
            indexRegions = regions.map { RBBufferRegion(resource: buffer, offset: $0.offset, size: $0.size) }
        }

        deinit {
            for entry in functionLibraries.values {
                entry.source?.removeObserver(self)
            }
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

        func renderPipelineState(function: RBFunction, deviceResources: RenderDeviceResources,
                                 renderPass: RenderCommandPass, blendState: BlendState,
                                 dithersColor: Bool, primitiveKind: UInt32?, taskMasked: Bool? = nil,
                                 accumulatorCoverage: RBShader.AccumulatorCoverageState? = nil, colorOutput: Int = 0,
                                 effectFlags: UInt8 = 0)
            throws -> (function: RBFunction.Backend, state: RenderPipelineState) {
            dispatchPrecondition(condition: .onQueue(encoderQueue))
            let backend = try function.loadFunction(on: self)
            guard let state = try backend.renderState(deviceResources: deviceResources,
                colorFormat: renderPass.colorFormat, depthFormat: renderPass.depthFormat,
                blendState: blendState, sampleCount: renderPass.sampleCount,
                dithersColor: dithersColor, primitiveKind: primitiveKind, taskMasked: taskMasked,
                accumulatorCoverage: accumulatorCoverage,
                layerFormat: renderPass.layerFormat, colorOutput: colorOutput, effectFlags: effectFlags) else {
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
                      source.retainForDeferredError() else { return }
                DispatchQueue.main.async {
                    defer { source.release() }
                    source.logError(error)
                }
            }
        }
    }
}
