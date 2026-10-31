import Dispatch
import Foundation
import XCTest
@testable import VVD

#if ENABLE_METAL
import Metal
#endif
#if ENABLE_VULKAN
import Vulkan
#endif

final class BufferPurgeabilityTests: XCTestCase {
    @MainActor
    private func withDevice(_ body: (GraphicsDevice) async throws -> Void) async throws {
        let existingTasks = Set(detachedServiceTasks.keys)
        var taskIDs: Set<Foundation.UUID> = []
        weak var releasedDevice: AnyObject?
        var failure: Error?
        do {
            let context = try XCTUnwrap(makeGraphicsDeviceContext(api: .auto))
            releasedDevice = context.device as AnyObject
#if DEBUG || ENABLE_VULKAN
            let deadline = ContinuousClock.now.advanced(by: .seconds(3))
            while Set(detachedServiceTasks.keys).subtracting(existingTasks).isEmpty &&
                  ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            taskIDs = Set(detachedServiceTasks.keys).subtracting(existingTasks)
            XCTAssertFalse(taskIDs.isEmpty)
#endif
            do { try await body(context.device) } catch { failure = error }
        }
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while (releasedDevice != nil || !Set(detachedServiceTasks.keys).isDisjoint(with: taskIDs)) &&
              ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertNil(releasedDevice)
        XCTAssertTrue(Set(detachedServiceTasks.keys).isDisjoint(with: taskIDs))
        if let failure { throw failure }
    }


    private func makeBuffer(_ device: GraphicsDevice, length: Int = 65536,
                            storage: StorageMode = .shared,
                            cache: CPUCacheMode = .defaultCache) throws -> GPUBuffer {
        try XCTUnwrap(device.makeBuffer(length: length, storageMode: storage, cpuCacheMode: cache))
    }

    private func restore(_ buffer: GPUBuffer, request: BufferPurgeableState) {
        let length = buffer.length
        XCTAssertEqual(buffer.setPurgeableState(.keepCurrent), .nonVolatile)
        XCTAssertEqual(buffer.setPurgeableState(request), .nonVolatile)
        let current = buffer.setPurgeableState(.keepCurrent)
        XCTAssertTrue([BufferPurgeableState.nonVolatile, .volatile, .empty].contains(current))
        let previous = buffer.setPurgeableState(.nonVolatile)
        XCTAssertTrue(previous == current || (current == .volatile && previous == .empty))
        XCTAssertEqual(buffer.setPurgeableState(.keepCurrent), .nonVolatile)
        XCTAssertEqual(buffer.length, length)
    }

    private func write<T>(_ values: [T], to buffer: GPUBuffer) throws {
        let memory = try XCTUnwrap(buffer.contents())
        memory.initializeMemory(as: UInt8.self, repeating: 0, count: buffer.length)
        values.withUnsafeBytes { memory.copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
        buffer.flush()
    }

    private func check(_ buffer: GPUBuffer, expected: [UInt8], name: String) throws {
        let memory = try XCTUnwrap(buffer.contents())
        try check(memory, expected: expected, name: name)
    }

    private func check(_ memory: UnsafeMutableRawPointer, expected: [UInt8], name: String) throws {
        let actual = Array(UnsafeRawBufferPointer(start: memory, count: expected.count))
        XCTAssertEqual(actual, expected, name)
        if let directory = ProcessInfo.processInfo.environment["VVD_BUFFER_PURGE_CAPTURE_DIRECTORY"] {
            let url = URL(fileURLWithPath: directory, isDirectory: true)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            try Data(actual).write(to: url.appendingPathComponent(name + ".bin"))
        }
    }

    private func submitAndWait(_ commands: CommandBuffer) throws {
        let completed = DispatchSemaphore(value: 0)
        commands.addCompletedHandler { _ in completed.signal() }
        do {
            try commands.commit()
        } catch {
            XCTFail("GPU submission failed")
            throw NSError(domain: "BufferPurgeabilityTests", code: 1)
        }
        let result = completed.wait(timeout: .now() + 30)
        XCTAssertEqual(result, .success)
        if result != .success { completed.wait() }
    }

    @MainActor
    func testRestoredSharedAndPrivateBuffersCopyCompleteOriginalInputs() async throws {
        try await withDevice { device in
            let queue = try XCTUnwrap(device.makeCommandQueue(flags: [.render, .copy]))
            for length in [256, 65536] {
                for (cacheIndex, cache) in [CPUCacheMode.defaultCache, .writeCombined].enumerated() {
                    let source = try makeBuffer(device, length: length, cache: cache)
                    let target = try makeBuffer(device, length: length, storage: .private)
                    let output = try makeBuffer(device, length: length + 256)
                    for (step, request) in [BufferPurgeableState.volatile, .empty, .volatile, .empty].enumerated() {
                        for buffer in [source, target, output] { restore(buffer, request: request) }
                        let expected = (0..<length).map { UInt8(truncatingIfNeeded: $0 * 37 + step * 19) }
                        try write(expected, to: source)
                        try write([UInt8(0)], to: output)
                        let commands = try XCTUnwrap(queue.makeCommandBuffer())
                        let upload = try XCTUnwrap(commands.makeCopyCommandEncoder())
                        upload.copy(from: source, sourceOffset: 0, to: target, destinationOffset: 0, size: length)
                        let uploaded = try XCTUnwrap(device.makeEvent())
                        upload.signalEvent(uploaded)
                        upload.endEncoding()
                        let read = try XCTUnwrap(commands.makeCopyCommandEncoder())
                        read.waitEvent(uploaded)
                        read.copy(from: target, sourceOffset: 0, to: output, destinationOffset: 0, size: length)
                        read.endEncoding()
                        try submitAndWait(commands)
                        try check(output, expected: expected + Array(repeating: 0, count: 256),
                                  name: "copy_\(length)_\(cacheIndex)_\(step)")
                    }
                }
            }
        }
    }

    private func encodeCompute(_ commands: CommandBuffer, bindings: ShaderBindingSet) throws {
        let device = commands.commandQueue.device
        let shader = try XCTUnwrap(device.makeShaderModule(from: BufferPurgeabilityShaderFixtures.shader("compute")))
        let pipeline = try XCTUnwrap(device.makeComputePipelineState(descriptor: .init(
            computeFunction: shader.makeFunction(name: "main", stage: .compute))))
        let compute = try XCTUnwrap(commands.makeComputeCommandEncoder())
        compute.setComputePipelineState(pipeline)
        compute.setResource(bindings, index: 0)
        compute.dispatch(numGroupX: 1, numGroupY: 1, numGroupZ: 1)
        compute.endEncoding()
    }

    @MainActor
    func testRestoredComputeUniformAndStorageBindingsPreservePadding() async throws {
        try await withDevice { device in
            let queue = try XCTUnwrap(device.makeCommandQueue(flags: .compute))
            let input = try makeBuffer(device, length: 256)
            let output = try makeBuffer(device, length: 256)
            let bindings = try XCTUnwrap(device.makeShaderBindingSet(layout: .init(bindings: [
                .init(binding: 0, type: .uniformBuffer, arrayLength: 1),
                .init(binding: 1, type: .storageBuffer, arrayLength: 1)
            ])))
            for (step, request) in [BufferPurgeableState.volatile, .empty].enumerated() {
                for buffer in [input, output] { restore(buffer, request: request) }
                let values: [UInt32] = [0x12345678, UInt32(step), 0xabcdef01, 0x87654321]
                try write(values, to: input)
                try write([UInt8(0)], to: output)
                bindings.setBuffer(input, offset: 0, length: 16, binding: 0)
                bindings.setBuffer(output, offset: 0, length: 16, binding: 1)
                let commands = try XCTUnwrap(queue.makeCommandBuffer())
                try encodeCompute(commands, bindings: bindings)
                try submitAndWait(commands)
                let expected = values.withUnsafeBytes { Array($0) } + Array(repeating: UInt8(0), count: 240)
                try check(output, expected: expected, name: "compute_\(step)")
            }
        }
    }

    @MainActor
    func testEncoderEventAndSemaphoreDependenciesCompleteBeforeTeardown() async throws {
        try await withDevice { device in
            let queue = try XCTUnwrap(device.makeCommandQueue(flags: [.render, .compute, .copy]))
            for kind in 0..<3 {
                let commands = try XCTUnwrap(queue.makeCommandBuffer())
                let before = try XCTUnwrap(device.makeEvent())
                let after = try XCTUnwrap(device.makeEvent())
                let timeline = try XCTUnwrap(device.makeSemaphore())
                commands.encodeSignalEvent(before)
                commands.encodeSignalSemaphore(timeline, value: 1)
                let encoder: CommandEncoder
                switch kind {
                case 0: encoder = try XCTUnwrap(commands.makeCopyCommandEncoder())
                case 1: encoder = try XCTUnwrap(commands.makeComputeCommandEncoder())
                default:
                    let texture = try XCTUnwrap(device.makeTexture(descriptor: .init(
                        textureType: .type2D, pixelFormat: .rgba8Unorm, width: 64, height: 4,
                        usage: [.renderTarget])))
                    encoder = try XCTUnwrap(commands.makeRenderCommandEncoder(descriptor: .init(
                        colorAttachments: [.init(renderTarget: texture, loadAction: .clear, storeAction: .store)])))
                }
                encoder.waitEvent(before)
                encoder.waitSemaphoreValue(timeline, value: 1)
                encoder.signalEvent(after)
                encoder.signalSemaphoreValue(timeline, value: 2)
                encoder.endEncoding()
                commands.encodeWaitEvent(after)
                commands.encodeWaitSemaphore(timeline, value: 2)
                try submitAndWait(commands)
            }
        }
    }

    private func pipeline(_ device: GraphicsDevice) throws -> RenderPipelineState {
        let vertex = try XCTUnwrap(device.makeShaderModule(from: BufferPurgeabilityShaderFixtures.shader("vertex")))
        let fragment = try XCTUnwrap(device.makeShaderModule(from: BufferPurgeabilityShaderFixtures.shader("fragment")))
        return try XCTUnwrap(device.makeRenderPipelineState(descriptor: .init(
            vertexFunction: vertex.makeFunction(name: "main", stage: .vertex),
            fragmentFunction: fragment.makeFunction(name: "main", stage: .fragment),
            vertexDescriptor: .init(attributes: [.init(format: .float2, offset: 0, bufferIndex: 0, location: 0)],
                                    layouts: [.init(stepRate: .vertex, stride: 8)]),
            colorAttachments: [.init(index: 0, pixelFormat: .rgba8Unorm, blendState: .opaque)],
            primitiveTopology: .triangle)))
    }

    private func encodeDraw(_ commands: CommandBuffer, pipeline: RenderPipelineState,
                            vertices: GPUBuffer, indices: GPUBuffer, bindings: ShaderBindingSet,
                            output: GPUBuffer) throws {
        let texture = try XCTUnwrap(output.device.makeTexture(descriptor: .init(
            textureType: .type2D, pixelFormat: .rgba8Unorm, width: 64, height: 4,
            usage: [.renderTarget, .copySource])))
        let render = try XCTUnwrap(commands.makeRenderCommandEncoder(descriptor: .init(
            colorAttachments: [.init(renderTarget: texture, loadAction: .clear, storeAction: .store)])))
        render.setRenderPipelineState(pipeline)
        render.setResource(bindings, index: 0)
        render.setVertexBuffer(vertices, offset: 0, index: 0)
        render.drawIndexed(indexCount: 3, indexType: .uint16, indexBuffer: indices,
                           indexBufferOffset: 0, instanceCount: 1, baseVertex: 0, baseInstance: 0)
        render.endEncoding()
        let copy = try XCTUnwrap(commands.makeCopyCommandEncoder())
        copy.copy(from: texture, sourceOffset: .init(layer: 0, level: 0, x: 0, y: 0, z: 0),
                  to: output, destinationOffset: .init(offset: 0, imageWidth: 64, imageHeight: 4),
                  size: .init(width: 64, height: 4, depth: 1))
        copy.endEncoding()
    }

    @MainActor
    func testRestoredVertexIndexAndUniformBindingsRenderWholeImages() async throws {
        try await withDevice { device in
            let queue = try XCTUnwrap(device.makeCommandQueue(flags: .render))
            let pipeline = try pipeline(device)
            let vertices = try makeBuffer(device, length: 24)
            let indices = try makeBuffer(device, length: 6)
            let color = try makeBuffer(device, length: 16)
            let output = try makeBuffer(device, length: 1280)
            let bindings = try XCTUnwrap(device.makeShaderBindingSet(layout: .init(bindings: [
                .init(binding: 0, type: .uniformBuffer, arrayLength: 1)
            ])))
            for (step, request) in [BufferPurgeableState.volatile, .empty, .volatile, .empty].enumerated() {
                for buffer in [vertices, indices, color, output] { restore(buffer, request: request) }
                try write([Float(-1), -1, 3, -1, -1, 3], to: vertices)
                try write([UInt16(0), 1, 2], to: indices)
                try write(step.isMultiple(of: 2) ? [Float(1), 0, 0, 1] : [Float(0), 1, 0, 1], to: color)
                try write([UInt8(0)], to: output)
                bindings.setBuffer(color, offset: 0, length: 16, binding: 0)
                let commands = try XCTUnwrap(queue.makeCommandBuffer())
                try encodeDraw(commands, pipeline: pipeline, vertices: vertices, indices: indices,
                               bindings: bindings, output: output)
                try submitAndWait(commands)
                let rgba: [UInt8] = step.isMultiple(of: 2) ? [255, 0, 0, 255] : [0, 255, 0, 255]
                try check(output, expected: Array(repeating: rgba, count: 256).flatMap { $0 }
                          + Array(repeating: 0, count: 256), name: "render_\(step)")
            }
        }
    }

#if ENABLE_METAL
    @MainActor
    func testStateQueriesObserveNativeBufferTransitions() async throws {
        try await withDevice { device in
            for storage in [StorageMode.shared, .private] {
                let buffer = try XCTUnwrap(makeBuffer(device, storage: storage) as? MetalBuffer)
                XCTAssertEqual(buffer.buffer.setPurgeableState(.volatile), .nonVolatile)
                let state = buffer.setPurgeableState(.keepCurrent)
                XCTAssertTrue(state == .volatile || state == .empty)
                _ = buffer.setPurgeableState(.nonVolatile)
                XCTAssertEqual(buffer.buffer.setPurgeableState(.keepCurrent), .nonVolatile)
                XCTAssertEqual(buffer.setPurgeableState(.empty), .nonVolatile)
                XCTAssertEqual(buffer.buffer.setPurgeableState(.keepCurrent), .empty)
                XCTAssertEqual(buffer.setPurgeableState(.nonVolatile), .empty)
            }
        }
    }
#endif

#if ENABLE_VULKAN
    private final class BufferReference {
        weak var value: GPUBuffer?
        init(_ value: GPUBuffer) { self.value = value }
    }

    @MainActor
    func testRecordedCommandsRetainLogicalBuffersAsWellAsDiscardedBacking() async throws {
        try await withDevice { device in
            let queue = try XCTUnwrap(device.makeCommandQueue(flags: [.render, .copy]))
            func record() throws -> (CommandBuffer, [BufferReference]) {
                let buffers = try [24, 6, 16, 1280, 256, 256].map { try makeBuffer(device, length: $0) }
                for buffer in buffers { try write([UInt8(0)], to: buffer) }
                let bindings = try XCTUnwrap(device.makeShaderBindingSet(layout: .init(bindings: [
                    .init(binding: 0, type: .uniformBuffer, arrayLength: 1)
                ])))
                bindings.setBuffer(buffers[2], offset: 0, length: 16, binding: 0)
                let commands = try XCTUnwrap(queue.makeCommandBuffer())
                try encodeDraw(commands, pipeline: pipeline(device), vertices: buffers[0], indices: buffers[1],
                               bindings: bindings, output: buffers[3])
                let copy = try XCTUnwrap(commands.makeCopyCommandEncoder())
                copy.copy(from: buffers[4], sourceOffset: 0, to: buffers[5], destinationOffset: 0, size: 256)
                copy.endEncoding()
                for buffer in buffers { _ = buffer.setPurgeableState(.empty) }
                return (commands, buffers.map(BufferReference.init))
            }
            var recording: (CommandBuffer, [BufferReference])? = try record()
            let references = try XCTUnwrap(recording?.1)
            XCTAssertEqual(references.count, 6)
            XCTAssertTrue(references.allSatisfy { $0.value != nil })
            recording = nil
            XCTAssertTrue(references.allSatisfy { $0.value == nil })
        }
    }

    @MainActor
    func testDiscardReleasesUnrecordedBackingAndPreservesLogicalShape() async throws {
        try await withDevice { device in
            var buffer: VulkanBufferView? = try XCTUnwrap(makeBuffer(device) as? VulkanBufferView)
            weak let oldBacking = buffer?.captureBacking()
            weak let oldBuffer = buffer?.buffer
            let pool = try XCTUnwrap(oldBuffer?.memory?.chunk?.pool)
            let count = pool.numAllocations
            XCTAssertEqual(buffer?.setPurgeableState(.volatile), .nonVolatile)
            XCTAssertEqual(buffer?.setPurgeableState(.keepCurrent), .empty)
            XCTAssertEqual(buffer?.length, 65536)
            XCTAssertNil(buffer?.contents())
            XCTAssertNil(oldBacking)
            XCTAssertNil(oldBuffer)
            XCTAssertEqual(pool.numAllocations, count - 1)
            XCTAssertEqual(buffer?.setPurgeableState(.nonVolatile), .empty)
            XCTAssertEqual(buffer?.setPurgeableState(.keepCurrent), .nonVolatile)
            XCTAssertNotNil(buffer?.contents())
            XCTAssertEqual(pool.numAllocations, count)
            buffer = nil
            XCTAssertEqual(pool.numAllocations, count - 1)
        }
    }

    @MainActor
    func testDescriptorArraysKeepCapturedBackingUntilTheirLastOwner() async throws {
        try await withDevice { device in
            let buffer = try XCTUnwrap(makeBuffer(device) as? VulkanBufferView)
            weak let oldBacking = buffer.captureBacking()
            weak let oldBuffer = buffer.buffer
            let bindings = try XCTUnwrap(device.makeShaderBindingSet(layout: .init(bindings: [
                .init(binding: 0, type: .uniformBuffer, arrayLength: 2)
            ])) as? VulkanShaderBindingSet)
            bindings.setBufferArray([.init(buffer: buffer, offset: 0, length: 16),
                                     .init(buffer: buffer, offset: 256, length: 16)], binding: 0)
            var snapshot: VulkanDescriptorSet? = bindings.makeDescriptorSet()
            restore(buffer, request: .empty)
            XCTAssertFalse(buffer.buffer === oldBuffer)
            if case .buffers(let values)? = snapshot?.bindings[0].value {
                XCTAssertEqual(values.map { $0?.offset }, [0, 256])
                XCTAssertTrue(values.allSatisfy { $0?.view === oldBacking })
            } else { XCTFail("Missing buffer descriptors") }
            bindings.setBuffer(buffer, offset: 0, length: 16, binding: 0)
            XCTAssertNotNil(oldBuffer)
            snapshot = nil
            XCTAssertNil(oldBacking)
            XCTAssertNil(oldBuffer)
        }
    }

    @MainActor
    func testTexelDescriptorsKeepOwnerControlledViewsAlive() async throws {
        try await withDevice { device in
            let buffer = try XCTUnwrap(makeBuffer(device) as? VulkanBufferView)
            weak let oldBuffer = buffer.buffer
            var view = try XCTUnwrap(buffer.buffer?.makeBufferView(pixelFormat: .rgba32Float,
                                                                  offset: 0, range: 256)) as VulkanBufferView?
            weak let oldView = view?.captureBacking()
            var bindings = try XCTUnwrap(device.makeShaderBindingSet(layout: .init(bindings: [
                .init(binding: 0, type: .uniformTexelBuffer, arrayLength: 1),
                .init(binding: 1, type: .storageTexelBuffer, arrayLength: 1)
            ])) as? VulkanShaderBindingSet) as VulkanShaderBindingSet?
            bindings?.setBuffer(try XCTUnwrap(view), offset: 0, length: 256, binding: 0)
            bindings?.setBuffer(try XCTUnwrap(view), offset: 0, length: 256, binding: 1)
            var snapshot: VulkanDescriptorSet? = bindings?.makeDescriptorSet()
            XCTAssertEqual(snapshot?.bindings.count, 2)
            restore(buffer, request: .empty)
            XCTAssertFalse(buffer.buffer === oldBuffer)
            XCTAssertEqual(view?.setPurgeableState(.empty), .nonVolatile)
            XCTAssertEqual(view?.setPurgeableState(.keepCurrent), .nonVolatile)
            view = nil
            bindings = nil
            XCTAssertNotNil(oldView)
            XCTAssertNotNil(oldBuffer)
            snapshot = nil
            XCTAssertNil(oldView)
            XCTAssertNil(oldBuffer)
        }
    }

    @MainActor
    func testPendingCopyAndRecommitKeepBothOriginalAllocations() async throws {
        try await withDevice { device in
            let queue = try XCTUnwrap(device.makeCommandQueue(flags: [.render, .copy]))
            let gate = try XCTUnwrap(device.makeSemaphore() as? VulkanTimelineSemaphore)
            defer { if gate.value < 1 { gate.signal(1) } }
            let source = try XCTUnwrap(makeBuffer(device) as? VulkanBufferView)
            let output = try XCTUnwrap(makeBuffer(device) as? VulkanBufferView)
            weak let oldSource = source.buffer
            weak let oldOutput = output.buffer
            let first = (0..<65536).map { UInt8(truncatingIfNeeded: $0 * 37) }
            let second = first.map { $0 ^ 0xa5 }
            try write(first, to: source)
            try write([UInt8(0)], to: output)
            var commands: CommandBuffer? = try XCTUnwrap(queue.makeCommandBuffer())
            commands?.encodeWaitSemaphore(gate, value: 1)
            do {
                let copy = try XCTUnwrap(commands?.makeCopyCommandEncoder())
                copy.copy(from: source, sourceOffset: 0, to: output, destinationOffset: 0, size: 65536)
                copy.endEncoding()
            }
            let completed = DispatchSemaphore(value: 0)
            commands?.addCompletedHandler { _ in completed.signal() }
            XCTAssertNoThrow(try XCTUnwrap(commands).commit())
            XCTAssertEqual(completed.wait(timeout: .now() + 0.05), .timedOut)
            // Backend lease control; public callers synchronize transitions with GPU uses.
            restore(source, request: .empty)
            restore(output, request: .empty)
            XCTAssertFalse(source.buffer === oldSource)
            XCTAssertFalse(output.buffer === oldOutput)
            try write(second, to: source)
            try write([UInt8(0)], to: output)
            let replacement = try XCTUnwrap(queue.makeCommandBuffer())
            let copy = try XCTUnwrap(replacement.makeCopyCommandEncoder())
            copy.copy(from: source, sourceOffset: 0, to: output, destinationOffset: 0, size: 65536)
            copy.endEncoding()
            gate.signal(1)
            let result = completed.wait(timeout: .now() + 30)
            XCTAssertEqual(result, .success)
            if result != .success { completed.wait() }
            try submitAndWait(replacement)
            try check(XCTUnwrap(oldOutput?.contents()), expected: first, name: "copy_old_pending")
            try check(output, expected: second, name: "copy_new")
            try submitAndWait(XCTUnwrap(commands))
            try check(XCTUnwrap(oldOutput?.contents()), expected: first, name: "copy_old_recommitted")
            try check(output, expected: second, name: "copy_new_after_recommit")
            commands = nil
            let deadline = ContinuousClock.now.advanced(by: .seconds(3))
            while (oldSource != nil || oldOutput != nil) && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertNil(oldSource)
            XCTAssertNil(oldOutput)
        }
    }

    @MainActor
    func testRecordedComputeKeepsUniformAndStorageGenerations() async throws {
        try await withDevice { device in
            let queue = try XCTUnwrap(device.makeCommandQueue(flags: .compute))
            let input = try XCTUnwrap(makeBuffer(device, length: 256) as? VulkanBufferView)
            let output = try XCTUnwrap(makeBuffer(device, length: 256) as? VulkanBufferView)
            weak let oldInput = input.buffer
            weak let oldOutput = output.buffer
            let bindings = try XCTUnwrap(device.makeShaderBindingSet(layout: .init(bindings: [
                .init(binding: 0, type: .uniformBuffer, arrayLength: 1),
                .init(binding: 1, type: .storageBuffer, arrayLength: 1)
            ])))
            let first: [UInt32] = [0x12345678, 2, 0xabcdef01, 0x87654321]
            let second: [UInt32] = [0, 3, 0, 1]
            try write(first, to: input)
            try write([UInt8(0)], to: output)
            bindings.setBuffer(input, offset: 0, length: 16, binding: 0)
            bindings.setBuffer(output, offset: 0, length: 16, binding: 1)
            var oldCommands: CommandBuffer? = try XCTUnwrap(queue.makeCommandBuffer())
            try encodeCompute(XCTUnwrap(oldCommands), bindings: bindings)
            for buffer in [input, output] { restore(buffer, request: .empty) }
            try write(second, to: input)
            try write([UInt8(0)], to: output)
            bindings.setBuffer(input, offset: 0, length: 16, binding: 0)
            bindings.setBuffer(output, offset: 0, length: 16, binding: 1)
            let newCommands = try XCTUnwrap(queue.makeCommandBuffer())
            try encodeCompute(newCommands, bindings: bindings)
            for iteration in 0..<2 {
                try submitAndWait(XCTUnwrap(oldCommands))
                try submitAndWait(newCommands)
                try check(XCTUnwrap(oldOutput?.contents()),
                          expected: first.withUnsafeBytes { Array($0) } + Array(repeating: 0, count: 240),
                          name: "compute_old_\(iteration)")
                try check(output, expected: second.withUnsafeBytes { Array($0) } + Array(repeating: 0, count: 240),
                          name: "compute_new_\(iteration)")
            }
            oldCommands = nil
            let deadline = ContinuousClock.now.advanced(by: .seconds(3))
            while (oldInput != nil || oldOutput != nil) && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertNil(oldInput)
            XCTAssertNil(oldOutput)
        }
    }

    @MainActor
    func testRecordedDrawKeepsVertexIndexAndDescriptorGenerations() async throws {
        try await withDevice { device in
            let queue = try XCTUnwrap(device.makeCommandQueue(flags: .render))
            let pipeline = try pipeline(device)
            let vertices = try XCTUnwrap(makeBuffer(device, length: 24) as? VulkanBufferView)
            let indices = try XCTUnwrap(makeBuffer(device, length: 6) as? VulkanBufferView)
            let color = try XCTUnwrap(makeBuffer(device, length: 16) as? VulkanBufferView)
            let oldOutput = try makeBuffer(device, length: 1280)
            let newOutput = try makeBuffer(device, length: 1280)
            weak let oldVertices = vertices.buffer
            weak let oldIndices = indices.buffer
            weak let oldColor = color.buffer
            let bindings = try XCTUnwrap(device.makeShaderBindingSet(layout: .init(bindings: [
                .init(binding: 0, type: .uniformBuffer, arrayLength: 1)
            ])))
            try write([Float(-1), -1, 3, -1, -1, 3], to: vertices)
            try write([UInt16(0), 1, 2], to: indices)
            try write([Float(1), 0, 0, 1], to: color)
            try write([UInt8(0)], to: oldOutput)
            try write([UInt8(0)], to: newOutput)
            bindings.setBuffer(color, offset: 0, length: 16, binding: 0)
            var oldCommands: CommandBuffer? = try XCTUnwrap(queue.makeCommandBuffer())
            try encodeDraw(XCTUnwrap(oldCommands), pipeline: pipeline, vertices: vertices, indices: indices,
                           bindings: bindings, output: oldOutput)
            for buffer in [vertices, indices, color] { restore(buffer, request: .empty) }
            XCTAssertFalse(vertices.buffer === oldVertices)
            XCTAssertFalse(indices.buffer === oldIndices)
            XCTAssertFalse(color.buffer === oldColor)
            // A valid but degenerate replacement triangle makes stale vertex/index use visible.
            try write([Float(-1), -1, -1, -1, -1, -1], to: vertices)
            try write([UInt16(0), 0, 0], to: indices)
            try write([Float(0), 1, 0, 1], to: color)
            bindings.setBuffer(color, offset: 0, length: 16, binding: 0)
            let newCommands = try XCTUnwrap(queue.makeCommandBuffer())
            try encodeDraw(newCommands, pipeline: pipeline, vertices: vertices, indices: indices,
                           bindings: bindings, output: newOutput)
            for iteration in 0..<2 {
                try submitAndWait(XCTUnwrap(oldCommands))
                try submitAndWait(newCommands)
                try check(oldOutput, expected: Array(repeating: [UInt8(255), 0, 0, 255], count: 256).flatMap { $0 }
                          + Array(repeating: 0, count: 256), name: "draw_old_\(iteration)")
                try check(newOutput, expected: Array(repeating: 0, count: 1280), name: "draw_new_\(iteration)")
            }
            oldCommands = nil
            let deadline = ContinuousClock.now.advanced(by: .seconds(3))
            while (oldVertices != nil || oldIndices != nil || oldColor != nil) && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertNil(oldVertices)
            XCTAssertNil(oldIndices)
            XCTAssertNil(oldColor)
        }
    }
#endif
}
