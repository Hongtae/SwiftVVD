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

#if !canImport(ObjectiveC)
private func autoreleasepool<T>(invoking body: () throws -> T) rethrows -> T {
    try body()
}
#endif

final class TextureHeapTests: XCTestCase {
    private static func wait(_ semaphore: DispatchSemaphore, until timeout: DispatchTime) async -> Bool {
        await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                continuation.resume(returning: semaphore.wait(timeout: timeout) == .success)
            }
        }
    }

    private final class TextureOwners: @unchecked Sendable {
        private let lock = NSLock()
        private var textures: [Texture] = []

        func append(_ texture: Texture) { lock.withLock { textures.append(texture) } }
        func snapshot() -> [Texture] { lock.withLock { textures } }
        func removeLast() { lock.withLock { _ = textures.popLast() } }
    }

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

    private var descriptor: TextureDescriptor {
        .init(textureType: .type2D, pixelFormat: .rgba8Unorm, width: 64, height: 16,
              usage: [.renderTarget, .sampled, .copySource, .pixelFormatView])
    }

    @MainActor
    func testHeapAllocatesOriginalShapesAndNativeBacking() async throws {
        let descriptors: [TextureDescriptor] = [
            .init(textureType: .type1D, pixelFormat: .rgba8Unorm, width: 16, height: 1,
                  arrayLength: 3, usage: [.sampled]),
            .init(textureType: .type2D, pixelFormat: .rgba8Unorm, width: 16, height: 8,
                  arrayLength: 3, usage: [.sampled]),
            .init(textureType: .type3D, pixelFormat: .rgba8Unorm, width: 16, height: 8,
                  depth: 4, usage: [.sampled]),
            .init(textureType: .typeCube, pixelFormat: .rgba8Unorm, width: 16, height: 16,
                  usage: [.sampled]),
            .init(textureType: .typeCube, pixelFormat: .rgba8Unorm, width: 16, height: 16,
                  arrayLength: 2, usage: [.sampled]),
            .init(textureType: .type2D, pixelFormat: .bgra8Unorm, width: 103, height: 91,
                  usage: [.renderTarget, .sampled]),
            .init(textureType: .type2D, pixelFormat: .r16Float, width: 115, height: 101,
                  usage: [.renderTarget, .sampled]),
            .init(textureType: .type2D, pixelFormat: .rgba16Float, width: 64, height: 32,
                  mipmapLevels: 4, usage: [.sampled, .storage]),
            .init(textureType: .type2D, pixelFormat: .rgba8Unorm, width: 32, height: 16,
                  sampleCount: 4, usage: [.renderTarget]),
        ]
        try await withDevice { device in
            for descriptor in descriptors {
                try autoreleasepool {
                    let requirements = try XCTUnwrap(device.textureHeapRequirements(descriptor: descriptor))
                    XCTAssertTrue(requirements.supportsHeapAllocation)
                    let heap = try XCTUnwrap(device.makeTextureHeap(size: requirements.size * 2,
                                                                   requirements: requirements))
                    XCTAssertTrue(heap.device as AnyObject === device as AnyObject)
                    XCTAssertGreaterThanOrEqual(heap.size, requirements.size * 2)
                    XCTAssertEqual(heap.usedSize, 0)
                    let first = try XCTUnwrap(heap.makeTexture(requirements: requirements))
                    let second = try XCTUnwrap(heap.makeTexture(requirements: requirements))
                    for texture in [first, second] {
                        XCTAssertEqual(texture.type, descriptor.textureType)
                        XCTAssertEqual(texture.pixelFormat, descriptor.pixelFormat)
                        XCTAssertEqual(texture.width, descriptor.width)
                        XCTAssertEqual(texture.height, descriptor.height)
                        XCTAssertEqual(texture.depth, descriptor.depth)
                        XCTAssertEqual(texture.arrayLength, descriptor.arrayLength)
                        XCTAssertEqual(texture.mipmapCount, descriptor.mipmapLevels)
                        XCTAssertEqual(texture.sampleCount, descriptor.sampleCount)
                        XCTAssertFalse(texture.isTransient)
                    }
                    XCTAssertGreaterThan(heap.usedSize, 0)
                    XCTAssertLessThanOrEqual(heap.usedSize, heap.size)
#if ENABLE_METAL
                    let native = try XCTUnwrap(heap as? MetalTextureHeap)
                    XCTAssertEqual(native.heap.type, .automatic)
                    XCTAssertEqual(native.heap.hazardTrackingMode, .tracked)
                    for texture in [first, second] {
                        let texture = try XCTUnwrap(texture as? MetalTexture)
                        XCTAssertTrue(texture.heap === native)
                        XCTAssertTrue(texture.texture.heap === native.heap)
                        XCTAssertEqual(texture.texture.hazardTrackingMode, .tracked)
                    }
#endif
#if ENABLE_VULKAN
                    let native = try XCTUnwrap(heap as? VulkanTextureHeap)
                    let images = try [first, second].map {
                        try XCTUnwrap(($0 as? VulkanImageView)?.image)
                    }
                    let ranges = try images.map { try XCTUnwrap($0.heapAllocation) }
                    XCTAssertFalse(ranges[0].range.overlaps(ranges[1].range))
                    for (image, lease) in zip(images, ranges) {
                        XCTAssertTrue(image.allocation === native.backing!.allocation)
                        XCTAssertTrue(lease.heap === native)
                        let actual = VulkanImageMemoryRequirements(device: native.backing!.allocation.device,
                            image: try XCTUnwrap(image.image))
                        XCTAssertEqual(lease.memoryOffset % actual.alignment, 0)
                        XCTAssertGreaterThanOrEqual(lease.range.count, Int(actual.size))
                        XCTAssertLessThanOrEqual(lease.range.upperBound, heap.size)
                        XCTAssertNotEqual(actual.memoryTypeBits & (UInt32(1) << native.memoryTypeIndex), 0)
                    }
#endif
                }
            }
        }
    }

    @MainActor
    func testExhaustedHeapRetainsViewRangesAndReusesReleasedCapacity() async throws {
        try await withDevice { device in
            let requirements = try XCTUnwrap(device.textureHeapRequirements(descriptor: descriptor))
            let heap = try XCTUnwrap(device.makeTextureHeap(size: requirements.size * 4,
                                                           requirements: requirements))
            var textures: [Texture] = []
            for _ in 0..<(heap.size / requirements.size + 16) {
                guard let texture = autoreleasepool(invoking: { heap.makeTexture(requirements: requirements) })
                else { break }
                textures.append(texture)
            }
            XCTAssertGreaterThanOrEqual(textures.count, 4)
            XCTAssertNil(heap.makeTexture(requirements: requirements))
            let full = heap.usedSize
            var view: Texture? = try autoreleasepool {
                try XCTUnwrap(textures[0].makeTextureView(pixelFormat: .rgba8Unorm))
            }
            textures.removeFirst()
            withExtendedLifetime(view) {
                XCTAssertEqual(heap.usedSize, full)
                XCTAssertNil(heap.makeTexture(requirements: requirements))
            }
            view = nil
            XCTAssertLessThan(heap.usedSize, full)
            try autoreleasepool {
                let replacement = try XCTUnwrap(heap.makeTexture(requirements: requirements))
                textures.append(replacement)
                XCTAssertEqual(heap.usedSize, full)
            }
            textures.removeAll()
            XCTAssertEqual(heap.usedSize, 0)
            // Releasing all differently positioned ranges must recover the whole heap.
            var larger = descriptor
            larger.height *= 3
            let large = try XCTUnwrap(device.textureHeapRequirements(descriptor: larger))
            XCTAssertLessThanOrEqual(large.size, heap.size)
            let replacement = try XCTUnwrap(heap.makeTexture(requirements: large))
            withExtendedLifetime(replacement) { XCTAssertGreaterThan(heap.usedSize, 0) }
        }
    }

    @MainActor
    func testHeapRejectsInvalidSizesAndForeignRequirements() async throws {
        try await withDevice { device in
            let requirements = try XCTUnwrap(device.textureHeapRequirements(descriptor: descriptor))
            for size in [-1, 0, requirements.size - 1] {
                XCTAssertNil(device.makeTextureHeap(size: size, requirements: requirements))
            }
            let heap = try XCTUnwrap(device.makeTextureHeap(size: requirements.size, requirements: requirements))
            try await withDevice { other in
                XCTAssertFalse(other as AnyObject === device as AnyObject)
                let foreign = try XCTUnwrap(other.textureHeapRequirements(descriptor: descriptor))
                XCTAssertNil(device.makeTextureHeap(size: foreign.size, requirements: foreign))
                XCTAssertNil(heap.makeTexture(requirements: foreign))
                XCTAssertEqual(heap.usedSize, 0)
            }
        }
    }

    @MainActor
    func testLastViewRetainsHeapAndReturnsBackingOnce() async throws {
        try await withDevice { device in
            let requirements = try XCTUnwrap(device.textureHeapRequirements(descriptor: descriptor))
            var heap = try XCTUnwrap(device.makeTextureHeap(size: requirements.size, requirements: requirements)) as TextureHeap?
            weak let weakHeap = heap
            var texture: Texture? = try autoreleasepool {
                try XCTUnwrap(heap?.makeTexture(requirements: requirements))
            }
            var view: Texture? = try autoreleasepool {
                try XCTUnwrap(texture?.makeTextureView(pixelFormat: .rgba8Unorm))
            }
#if ENABLE_VULKAN
            let pool = try XCTUnwrap((heap as? VulkanTextureHeap)?.backing?.allocation.block.chunk?.pool)
            let count = pool.numAllocations
            XCTAssertGreaterThan(count, 0)
            weak let allocation = (heap as? VulkanTextureHeap)?.backing?.allocation
#endif
            heap = nil
            texture = nil
            withExtendedLifetime(view) { XCTAssertNotNil(weakHeap) }
#if ENABLE_VULKAN
            XCTAssertEqual(pool.numAllocations, count)
            XCTAssertNotNil(allocation)
#endif
            view = nil
            XCTAssertNil(weakHeap)
#if ENABLE_VULKAN
            XCTAssertNil(allocation)
            XCTAssertEqual(pool.numAllocations, count - 1)
#endif
        }
    }

    @MainActor
    func testConcurrentAllocationAndReleaseKeepRangesDistinct() async throws {
        try await withDevice { device in
            let requirements = try XCTUnwrap(device.textureHeapRequirements(descriptor: descriptor))
            let heap = try XCTUnwrap(device.makeTextureHeap(size: requirements.size * 32,
                                                           requirements: requirements))
            let owners = TextureOwners()
            DispatchQueue.concurrentPerform(iterations: 32) { _ in
                autoreleasepool {
                    if let texture = heap.makeTexture(requirements: requirements) {
                        owners.append(texture)
                    }
                }
            }
            XCTAssertEqual(owners.snapshot().count, 32)
            XCTAssertGreaterThan(heap.usedSize, 0)
#if ENABLE_VULKAN
            let ranges = try owners.snapshot().map {
                try XCTUnwrap(($0 as? VulkanImageView)?.image?.heapAllocation?.range)
            }.sorted { $0.lowerBound < $1.lowerBound }
            for pair in zip(ranges, ranges.dropFirst()) {
                XCTAssertLessThanOrEqual(pair.0.upperBound, pair.1.lowerBound)
            }
#endif
            DispatchQueue.concurrentPerform(iterations: 32) { _ in owners.removeLast() }
            XCTAssertTrue(owners.snapshot().isEmpty)
            XCTAssertEqual(heap.usedSize, 0)
            let texture = try XCTUnwrap(heap.makeTexture(requirements: requirements))
            withExtendedLifetime(texture) { XCTAssertGreaterThan(heap.usedSize, 0) }
        }
    }

    @MainActor
    func testPendingSubmissionRetainsHeapAndDistinctTextureContents() async throws {
        try await withDevice { device in
            let queue = try XCTUnwrap(device.makeCommandQueue(flags: .render))
            let gate: GPUSemaphore
            let releaseGate: () -> Void
#if ENABLE_METAL
            let metal = try XCTUnwrap(device as? MetalGraphicsDevice)
            let event = try XCTUnwrap(metal.device.makeSharedEvent())
            gate = MetalSemaphore(device: metal, event: event)
            releaseGate = { event.signaledValue = 1 }
#elseif ENABLE_VULKAN
            let timeline = try XCTUnwrap(device.makeSemaphore() as? VulkanTimelineSemaphore)
            gate = timeline
            releaseGate = { timeline.signal(1) }
#endif
            var gateReleased = false
            defer { if !gateReleased { releaseGate() } }
            let requirements = try XCTUnwrap(device.textureHeapRequirements(descriptor: descriptor))
            var heap = try XCTUnwrap(device.makeTextureHeap(size: requirements.size * 2,
                                                           requirements: requirements)) as TextureHeap?
            weak let weakHeap = heap
            var textures = try autoreleasepool {
                try (0..<2).map { _ in try XCTUnwrap(heap?.makeTexture(requirements: requirements)) }
            }
            let readback = try XCTUnwrap(device.makeBuffer(length: 12288,
                storageMode: .shared, cpuCacheMode: .defaultCache))
            let bytes = try XCTUnwrap(readback.contents())
            bytes.initializeMemory(as: UInt8.self, repeating: 0, count: 12288)
            readback.flush()
            var commands: CommandBuffer? = try XCTUnwrap(queue.makeCommandBuffer())
            commands?.encodeWaitSemaphore(gate, value: 1)
            try autoreleasepool {
                for (index, texture) in textures.enumerated() {
                    let color = index == 0 ? AnyColor(1, 0, 0, 1, colorSpace: SRGB.descriptor)
                        : AnyColor(0, 1, 0, 1, colorSpace: SRGB.descriptor)
                    let render = try XCTUnwrap(commands?.makeRenderCommandEncoder(descriptor: .init(
                        colorAttachments: [.init(renderTarget: texture, loadAction: .clear,
                            storeAction: .store, clearColor: color)])))
                    render.endEncoding()
                    let copy = try XCTUnwrap(commands?.makeCopyCommandEncoder())
                    copy.copy(from: texture, sourceOffset: .init(layer: 0, level: 0, x: 0, y: 0, z: 0),
                              to: readback,
                              destinationOffset: .init(offset: index * 4096, imageWidth: 64, imageHeight: 16),
                              size: .init(width: 64, height: 16, depth: 1))
                    copy.endEncoding()
                }
            }
            let completed = DispatchSemaphore(value: 0)
            commands?.addCompletedHandler { _ in completed.signal() }
            XCTAssertNoThrow(try XCTUnwrap(commands).commit())
            guard commands?.status == .committed else { return }
            textures.removeAll()
            heap = nil
            commands = nil
            let finishedEarly = await Self.wait(completed, until: .now() + 0.05)
            XCTAssertFalse(finishedEarly)
            XCTAssertNotNil(weakHeap)
            releaseGate()
            gateReleased = true
            let finished = await Self.wait(completed, until: .now() + 30)
            XCTAssertTrue(finished)
            // An observation timeout does not cancel the submission.
            if !finished { _ = await Self.wait(completed, until: .distantFuture) }
            let red: [UInt8] = Array(repeating: [255, 0, 0, 255], count: 1024).flatMap { $0 }
            let green: [UInt8] = Array(repeating: [0, 255, 0, 255], count: 1024).flatMap { $0 }
            let expected = red + green + Array(repeating: UInt8(0), count: 4096)
            XCTAssertEqual(Array(UnsafeRawBufferPointer(start: bytes, count: 12288)), expected)
            let deadline = ContinuousClock.now.advanced(by: .seconds(3))
            while weakHeap != nil && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertNil(weakHeap)
        }
    }

    @MainActor
    func testAliasableViewsReleaseCapacityOnceAndRetainBacking() async throws {
        try await withDevice { device in
            let ordinary = try XCTUnwrap(device.makeTexture(descriptor: descriptor))
            ordinary.makeAliasable()
            XCTAssertFalse(ordinary.isAliasable)
            let requirements = try XCTUnwrap(device.textureHeapRequirements(descriptor: descriptor))
            var heap = try XCTUnwrap(device.makeTextureHeap(size: requirements.size,
                                                           requirements: requirements)) as TextureHeap?
            weak let weakHeap = heap
            var original: Texture? = try autoreleasepool {
                try XCTUnwrap(heap?.makeTexture(requirements: requirements))
            }
            var view: Texture? = try autoreleasepool {
                try XCTUnwrap(original?.makeTextureView(pixelFormat: .rgba8Unorm))
            }
            XCTAssertFalse(try XCTUnwrap(view).isAliasable)
            DispatchQueue.concurrentPerform(iterations: 32) { [texture = original!] _ in
                texture.makeAliasable()
            }
            XCTAssertTrue(try XCTUnwrap(original).isAliasable)
            XCTAssertTrue(try XCTUnwrap(view).isAliasable)
            XCTAssertEqual(heap?.usedSize, 0)
            try autoreleasepool {
                let replacement = try XCTUnwrap(heap?.makeTexture(requirements: requirements))
                XCTAssertFalse(replacement.isAliasable)
                let used = heap?.usedSize
                view?.makeAliasable()
                XCTAssertEqual(heap?.usedSize, used)
#if ENABLE_VULKAN
                let first = try XCTUnwrap((original as? VulkanImageView)?.image?.heapAllocation)
                let second = try XCTUnwrap((replacement as? VulkanImageView)?.image?.heapAllocation)
                XCTAssertEqual(first.range, second.range)
                XCTAssertTrue(first.backing.allocation === second.backing.allocation)
#endif
            }
            XCTAssertEqual(heap?.usedSize, 0)
            original = nil
            heap = nil
            withExtendedLifetime(view) { XCTAssertNotNil(weakHeap) }
            view = nil
            XCTAssertNil(weakHeap)
        }
    }

    private func encodeClearAndRead(_ texture: Texture, index: Int,
                                    commands: CommandBuffer, readback: GPUBuffer) throws {
        let color = index == 0 ? AnyColor(1, 0, 0, 1, colorSpace: SRGB.descriptor)
            : AnyColor(0, 1, 0, 1, colorSpace: SRGB.descriptor)
        let render = try XCTUnwrap(commands.makeRenderCommandEncoder(descriptor: .init(
            colorAttachments: [.init(renderTarget: texture, loadAction: .clear,
                storeAction: .store, clearColor: color)])))
        render.endEncoding()
        let copy = try XCTUnwrap(commands.makeCopyCommandEncoder())
        copy.copy(from: texture, sourceOffset: .init(layer: 0, level: 0, x: 0, y: 0, z: 0),
                  to: readback,
                  destinationOffset: .init(offset: index * 4096, imageWidth: 64, imageHeight: 16),
                  size: .init(width: 64, height: 16, depth: 1))
        copy.endEncoding()
    }

    private func checkAliasReadback(_ buffer: GPUBuffer) throws {
        let bytes = try XCTUnwrap(buffer.contents())
        let red: [UInt8] = Array(repeating: [255, 0, 0, 255], count: 1024).flatMap { $0 }
        let green: [UInt8] = Array(repeating: [0, 255, 0, 255], count: 1024).flatMap { $0 }
        XCTAssertEqual(Array(UnsafeRawBufferPointer(start: bytes, count: 12288)),
                       red + green + Array(repeating: UInt8(0), count: 4096))
    }

#if ENABLE_VULKAN
    private final class InspectRejectedHeapSubmission: VulkanCommandEncoder {
        let device: VulkanGraphicsDevice
        let previous: VulkanTimelineSemaphore
        var reject = true
        let batches: Int
        let expectsPrevious: Bool

        init(device: VulkanGraphicsDevice, previous: VulkanTimelineSemaphore,
             batches: Int = 2, expectsPrevious: Bool = true) {
            self.device = device
            self.previous = previous
            self.batches = batches
            self.expectsPrevious = expectsPrevious
        }

        override func encode(commandBuffer: VkCommandBuffer) -> Bool {
            guard reject else { return true }
            // Inspect the actual prepared transaction, then reject encoding.
            // No fake driver failure or unsubmitted semaphore is published.
            guard let accesses = VulkanCommandBuffer.heapAccesses else { return false }
            var submits = Array(repeating: VkSubmitInfo2(), count: batches)
            let holder = TemporaryBufferHolder(label: "Rejected heap submission")
            let retained = accesses.prepare(device: device, submits: &submits, holder: holder)
            XCTAssertNotNil(retained)
            for submit in submits {
                let waits = Array(UnsafeBufferPointer(start: submit.pWaitSemaphoreInfos,
                    count: Int(submit.waitSemaphoreInfoCount)))
                // Both small ranges overlap the earlier large allocation;
                // neither small range depends on the other small range.
                XCTAssertEqual(waits.count, expectsPrevious ? 1 : 0)
                if expectsPrevious {
                    XCTAssertEqual(waits.first?.semaphore, previous.semaphore)
                    XCTAssertEqual(waits.first?.value, 1)
                }
                XCTAssertEqual(submit.signalSemaphoreInfoCount, 1)
            }
            if batches > 1 {
                XCTAssertNotEqual(submits[0].pSignalSemaphoreInfos?.pointee.semaphore,
                                  submits[1].pSignalSemaphoreInfos?.pointee.semaphore)
            }
            withExtendedLifetime(retained) {}
            return false
        }
    }

    @MainActor
    func testPartialAliasRangesKeepPriorDependenciesAcrossRejectedSubmissionAndRetry() async throws {
        try await withDevice { device in
            let device = try XCTUnwrap(device as? VulkanGraphicsDevice)
            var largeDescriptor = descriptor
            largeDescriptor.height = 128
            let large = try XCTUnwrap(device.textureHeapRequirements(descriptor: largeDescriptor))
            let small = try XCTUnwrap(device.textureHeapRequirements(descriptor: descriptor))
            XCTAssertGreaterThan(large.size, small.size * 2)
            let heap = try XCTUnwrap(device.makeTextureHeap(size: large.size,
                                                           requirements: large) as? VulkanTextureHeap)
            let original = try XCTUnwrap(heap.makeTexture(requirements: large))
            let queue = try XCTUnwrap(device.makeCommandQueue(flags: .render))
            let producer = try XCTUnwrap(queue.makeCommandBuffer())
            let render = try XCTUnwrap(producer.makeRenderCommandEncoder(descriptor: .init(
                colorAttachments: [.init(renderTarget: original, loadAction: .clear,
                    storeAction: .store, clearColor: AnyColor(0, 0, 1, 1, colorSpace: SRGB.descriptor))])))
            render.endEncoding()
            let firstDone = DispatchSemaphore(value: 0)
            producer.addCompletedHandler { _ in firstDone.signal() }
            do {
                try producer.commit()
            } catch { return XCTFail("Producer submission failed") }
            let firstFinished = await Self.wait(firstDone, until: .now() + 30)
            XCTAssertTrue(firstFinished)
            if !firstFinished { _ = await Self.wait(firstDone, until: .distantFuture) }
            XCTAssertEqual(heap.backing!.submittedAccesses.count, 1)
            let previous = try XCTUnwrap(heap.backing!.submittedAccesses.first)
            original.makeAliasable()
            let first = try XCTUnwrap(heap.makeTexture(requirements: small))
            let second = try XCTUnwrap(heap.makeTexture(requirements: small))
            let images = try [first, second].map { try XCTUnwrap(($0 as? VulkanImageView)?.image) }
            let ranges = try images.map { try XCTUnwrap($0.heapAllocation?.range) }
            XCTAssertFalse(ranges[0].overlaps(ranges[1]))
            XCTAssertTrue(ranges.allSatisfy { previous.range.overlaps($0) })
            let readback = try XCTUnwrap(device.makeBuffer(length: 12288,
                storageMode: .shared, cpuCacheMode: .defaultCache))
            try XCTUnwrap(readback.contents()).initializeMemory(as: UInt8.self, repeating: 0, count: 12288)
            readback.flush()
            let commands = try XCTUnwrap(queue.makeCommandBuffer() as? VulkanCommandBuffer)
            try encodeClearAndRead(first, index: 0, commands: commands, readback: readback)
            let boundary = try XCTUnwrap(device.makeSemaphore())
            commands.encodeSignalSemaphore(boundary, value: 1)
            try encodeClearAndRead(second, index: 1, commands: commands, readback: readback)
            let inspection = InspectRejectedHeapSubmission(device: device, previous: previous.completion)
            commands.endEncoder(inspection)
            XCTAssertThrowsError(try commands.commit())
            XCTAssertEqual(commands.status, .ready)
            XCTAssertTrue(images.allSatisfy { $0.layout() == VK_IMAGE_LAYOUT_UNDEFINED })
            XCTAssertEqual(heap.backing!.submittedAccesses.count, 1)
            XCTAssertEqual(heap.backing!.submittedAccesses.first?.range, previous.range)
            XCTAssertTrue(heap.backing!.submittedAccesses.first?.completion === previous.completion)
            inspection.reject = false
            let completed = DispatchSemaphore(value: 0)
            commands.addCompletedHandler { _ in completed.signal() }
            do {
                try commands.commit()
            } catch { return XCTFail("Retry submission failed") }
            let finished = await Self.wait(completed, until: .now() + 30)
            XCTAssertTrue(finished)
            if !finished { _ = await Self.wait(completed, until: .distantFuture) }
            try checkAliasReadback(readback)
            let residual = heap.backing!.submittedAccesses.filter { $0.completion === previous.completion }
            XCTAssertEqual(residual.map(\.range), [ranges[1].upperBound..<previous.range.upperBound])
        }
    }
#endif

    @MainActor
    func testEarlyAliasesWithinOneCommandBufferPreserveOrderedContents() async throws {
        for splitBatches in [false, true] {
            try await withDevice { device in
                let requirements = try XCTUnwrap(device.textureHeapRequirements(descriptor: descriptor))
                let heap = try XCTUnwrap(device.makeTextureHeap(size: requirements.size, requirements: requirements))
                let first = try XCTUnwrap(heap.makeTexture(requirements: requirements))
                first.makeAliasable()
                let second = try XCTUnwrap(heap.makeTexture(requirements: requirements))
                let readback = try XCTUnwrap(device.makeBuffer(length: 12288,
                    storageMode: .shared, cpuCacheMode: .defaultCache))
                try XCTUnwrap(readback.contents()).initializeMemory(as: UInt8.self, repeating: 0, count: 12288)
                readback.flush()
                let queue = try XCTUnwrap(device.makeCommandQueue(flags: .render))
                let commands = try XCTUnwrap(queue.makeCommandBuffer())
                // The old texture remains usable after aliasing, before the new
                // allocation's first use, with and without a submit boundary.
                try encodeClearAndRead(first, index: 0, commands: commands, readback: readback)
                if splitBatches {
                    let boundary = try XCTUnwrap(device.makeSemaphore())
                    commands.encodeSignalSemaphore(boundary, value: 1)
                }
                try encodeClearAndRead(second, index: 1, commands: commands, readback: readback)
                let completed = DispatchSemaphore(value: 0)
                commands.addCompletedHandler { _ in completed.signal() }
                do {
                    try commands.commit()
                } catch { return XCTFail("Submission failed") }
                let finished = await Self.wait(completed, until: .now() + 30)
                XCTAssertTrue(finished)
                if !finished { _ = await Self.wait(completed, until: .distantFuture) }
                try checkAliasReadback(readback)
            }
        }
    }

    @MainActor
    func testAliasWhileFirstSubmissionIsPendingRetainsBackingAndContents() async throws {
        try await withDevice { device in
            let queue = try XCTUnwrap(device.makeCommandQueue(flags: .render))
            let gate: GPUSemaphore
            let releaseGate: () -> Void
#if ENABLE_METAL
            let metal = try XCTUnwrap(device as? MetalGraphicsDevice)
            let event = try XCTUnwrap(metal.device.makeSharedEvent())
            gate = MetalSemaphore(device: metal, event: event)
            releaseGate = { event.signaledValue = 1 }
#elseif ENABLE_VULKAN
            let timeline = try XCTUnwrap(device.makeSemaphore() as? VulkanTimelineSemaphore)
            gate = timeline
            releaseGate = { timeline.signal(1) }
#endif
            var gateReleased = false
            defer { if !gateReleased { releaseGate() } }
            let requirements = try XCTUnwrap(device.textureHeapRequirements(descriptor: descriptor))
            var heap = try XCTUnwrap(device.makeTextureHeap(size: requirements.size,
                                                           requirements: requirements)) as TextureHeap?
            weak let weakHeap = heap
            var first: Texture? = try autoreleasepool {
                try XCTUnwrap(heap?.makeTexture(requirements: requirements))
            }
            let readback = try XCTUnwrap(device.makeBuffer(length: 12288,
                storageMode: .shared, cpuCacheMode: .defaultCache))
            try XCTUnwrap(readback.contents()).initializeMemory(as: UInt8.self, repeating: 0, count: 12288)
            readback.flush()
            var producer: CommandBuffer? = try XCTUnwrap(queue.makeCommandBuffer())
            producer?.encodeWaitSemaphore(gate, value: 1)
            try encodeClearAndRead(XCTUnwrap(first), index: 0,
                                   commands: XCTUnwrap(producer), readback: readback)
            let firstDone = DispatchSemaphore(value: 0)
            producer?.addCompletedHandler { _ in firstDone.signal() }
            do {
                try XCTUnwrap(producer).commit()
            } catch { return XCTFail("Producer submission failed") }
            let firstEarly = await Self.wait(firstDone, until: .now() + 0.05)
            XCTAssertFalse(firstEarly)
            first?.makeAliasable()
            XCTAssertEqual(heap?.usedSize, 0)
            var second: Texture? = try autoreleasepool {
                try XCTUnwrap(heap?.makeTexture(requirements: requirements))
            }
#if ENABLE_VULKAN
            XCTAssertEqual((first as? VulkanImageView)?.image?.heapAllocation?.range,
                           (second as? VulkanImageView)?.image?.heapAllocation?.range)
#endif
            var consumer: CommandBuffer? = try XCTUnwrap(queue.makeCommandBuffer())
            try encodeClearAndRead(XCTUnwrap(second), index: 1,
                                   commands: XCTUnwrap(consumer), readback: readback)
            let secondDone = DispatchSemaphore(value: 0)
            consumer?.addCompletedHandler { _ in secondDone.signal() }
            do {
                try XCTUnwrap(consumer).commit()
            } catch {
                releaseGate()
                gateReleased = true
                if !firstEarly { _ = await Self.wait(firstDone, until: .distantFuture) }
                return XCTFail("Consumer submission failed")
            }
            first = nil
            second = nil
            heap = nil
            producer = nil
            consumer = nil
            let secondEarly = await Self.wait(secondDone, until: .now() + 0.05)
            XCTAssertFalse(secondEarly)
            XCTAssertNotNil(weakHeap)
            releaseGate()
            gateReleased = true
            for (completion, early) in [(firstDone, firstEarly), (secondDone, secondEarly)] where !early {
                let finished = await Self.wait(completion, until: .now() + 30)
                XCTAssertTrue(finished)
                if !finished { _ = await Self.wait(completion, until: .distantFuture) }
            }
            try checkAliasReadback(readback)
            let deadline = ContinuousClock.now.advanced(by: .seconds(3))
            while weakHeap != nil && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertNil(weakHeap)
        }
    }

    @MainActor
    func testDiscardRestoreRetainsOldViewsAndIndependentSubmissionBacking() async throws {
        try await withDevice { device in
            let requirements = try XCTUnwrap(device.textureHeapRequirements(descriptor: descriptor))
            let heap = try XCTUnwrap(device.makeTextureHeap(size: requirements.size, requirements: requirements))
            XCTAssertEqual(heap.setPurgeableState(.keepCurrent), .nonVolatile)
            XCTAssertEqual(heap.setPurgeableState(.nonVolatile), .nonVolatile)
            var original: Texture? = try autoreleasepool {
                try XCTUnwrap(heap.makeTexture(requirements: requirements))
            }
            var oldView: Texture? = try autoreleasepool {
                try XCTUnwrap(original?.makeTextureView(pixelFormat: .rgba8Unorm))
            }
            let queue = try XCTUnwrap(device.makeCommandQueue(flags: .render))
            let readback = try XCTUnwrap(device.makeBuffer(length: 12288,
                storageMode: .shared, cpuCacheMode: .defaultCache))
            try XCTUnwrap(readback.contents()).initializeMemory(as: UInt8.self, repeating: 0, count: 12288)
            readback.flush()
            var commands: CommandBuffer? = try XCTUnwrap(queue.makeCommandBuffer())
            try encodeClearAndRead(XCTUnwrap(original), index: 0,
                                   commands: XCTUnwrap(commands), readback: readback)
            let firstDone = DispatchSemaphore(value: 0)
            commands?.addCompletedHandler { _ in firstDone.signal() }
            do {
                try XCTUnwrap(commands).commit()
            } catch { return XCTFail("Original submission failed") }
            let firstFinished = await Self.wait(firstDone, until: .now() + 30)
            XCTAssertTrue(firstFinished)
            if !firstFinished { _ = await Self.wait(firstDone, until: .distantFuture) }
            commands = nil
            original?.makeAliasable()
#if ENABLE_VULKAN
            let native = try XCTUnwrap(heap as? VulkanTextureHeap)
            weak var oldBacking = (original as? VulkanImageView)?.image?.heapAllocation?.backing
            weak var oldAllocation = oldBacking?.allocation
            let previous = try XCTUnwrap(oldBacking?.submittedAccesses.first?.completion)
#endif
            XCTAssertEqual(heap.setPurgeableState(.volatile), .nonVolatile)
            XCTAssertTrue([TextureHeapPurgeableState.volatile, .empty].contains(heap.setPurgeableState(.keepCurrent)))
            XCTAssertNil(heap.makeTexture(requirements: requirements))
            XCTAssertTrue([TextureHeapPurgeableState.volatile, .empty].contains(heap.setPurgeableState(.nonVolatile)))
            XCTAssertEqual(heap.setPurgeableState(.keepCurrent), .nonVolatile)
            XCTAssertEqual(heap.setPurgeableState(.empty), .nonVolatile)
            XCTAssertEqual(heap.setPurgeableState(.keepCurrent), .empty)
            XCTAssertNil(heap.makeTexture(requirements: requirements))
#if ENABLE_VULKAN
            XCTAssertNil(native.backing)
            XCTAssertNotNil(oldBacking)
            XCTAssertNotNil(oldAllocation)
#endif
            XCTAssertEqual(heap.setPurgeableState(.nonVolatile), .empty)
            XCTAssertEqual(heap.setPurgeableState(.keepCurrent), .nonVolatile)
            let replacement = try autoreleasepool {
                try XCTUnwrap(heap.makeTexture(requirements: requirements))
            }
            XCTAssertEqual(replacement.width, descriptor.width)
            XCTAssertEqual(replacement.height, descriptor.height)
            XCTAssertEqual(replacement.pixelFormat, descriptor.pixelFormat)
            let occupied = heap.usedSize
            oldView?.makeAliasable()
            XCTAssertEqual(heap.usedSize, occupied)
#if ENABLE_VULKAN
            XCTAssertFalse(native.backing === oldBacking)
            XCTAssertFalse(native.backing?.allocation === oldAllocation)
            XCTAssertTrue(try XCTUnwrap(native.backing).submittedAccesses.isEmpty)
#endif
            commands = try XCTUnwrap(queue.makeCommandBuffer())
            try encodeClearAndRead(replacement, index: 1,
                                   commands: XCTUnwrap(commands), readback: readback)
#if ENABLE_VULKAN
            let inspection = InspectRejectedHeapSubmission(device: try XCTUnwrap(device as? VulkanGraphicsDevice),
                previous: previous, batches: 1, expectsPrevious: false)
            try XCTUnwrap(commands as? VulkanCommandBuffer).endEncoder(inspection)
            XCTAssertThrowsError(try XCTUnwrap(commands).commit())
            XCTAssertTrue(try XCTUnwrap(native.backing).submittedAccesses.isEmpty)
            XCTAssertTrue(oldBacking?.submittedAccesses.first?.completion === previous)
            inspection.reject = false
#endif
            let secondDone = DispatchSemaphore(value: 0)
            commands?.addCompletedHandler { _ in secondDone.signal() }
            do {
                try XCTUnwrap(commands).commit()
            } catch { return XCTFail("Restored submission failed") }
            let secondFinished = await Self.wait(secondDone, until: .now() + 30)
            XCTAssertTrue(secondFinished)
            if !secondFinished { _ = await Self.wait(secondDone, until: .distantFuture) }
            commands = nil
            try checkAliasReadback(readback)
            if let directory = ProcessInfo.processInfo.environment["VVD_HEAP_CAPTURE_DIRECTORY"] {
                let url = URL(fileURLWithPath: directory)
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
                try Data(bytes: XCTUnwrap(readback.contents()), count: 12288)
                    .write(to: url.appendingPathComponent("purge_restore.rgba"))
            }
            original = nil
            withExtendedLifetime(oldView) {
#if ENABLE_VULKAN
                XCTAssertNotNil(oldBacking)
                XCTAssertNotNil(oldAllocation)
#endif
            }
            oldView = nil
#if ENABLE_VULKAN
            let deadline = ContinuousClock.now.advanced(by: .seconds(3))
            while oldBacking != nil && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertNil(oldBacking)
            XCTAssertNil(oldAllocation)
            XCTAssertNotNil(native.backing)
            XCTAssertFalse(try XCTUnwrap(native.backing).submittedAccesses.isEmpty)
#endif
        }
    }

#if ENABLE_VULKAN
    @MainActor
    func testDiscardedUnaliasedRangeCannotReleaseRestoredHeapCapacity() async throws {
        try await withDevice { device in
            let requirements = try XCTUnwrap(device.textureHeapRequirements(descriptor: descriptor))
            let heap = try XCTUnwrap(device.makeTextureHeap(size: requirements.size,
                requirements: requirements) as? VulkanTextureHeap)
            var oldTexture: Texture? = try XCTUnwrap(heap.makeTexture(requirements: requirements))
            var oldView: Texture? = try XCTUnwrap(oldTexture?.makeTextureView(pixelFormat: .rgba8Unorm))
            weak var oldBacking = (oldTexture as? VulkanImageView)?.image?.heapAllocation?.backing
            let previousRange = try XCTUnwrap((oldTexture as? VulkanImageView)?.image?.heapAllocation?.range)
            XCTAssertFalse(try XCTUnwrap(oldTexture).isAliasable)
            XCTAssertEqual(heap.setPurgeableState(.empty), .nonVolatile)
            XCTAssertEqual(heap.setPurgeableState(.nonVolatile), .empty)
            let replacement = try XCTUnwrap(heap.makeTexture(requirements: requirements))
            XCTAssertFalse(heap.backing === oldBacking)
            XCTAssertEqual((replacement as? VulkanImageView)?.image?.heapAllocation?.range, previousRange)
            let occupied = heap.usedSize
            XCTAssertGreaterThan(occupied, 0)
            oldView?.makeAliasable()
            XCTAssertTrue(try XCTUnwrap(oldTexture).isAliasable)
            XCTAssertEqual(heap.usedSize, occupied)
            oldTexture = nil
            oldView = nil
            XCTAssertNil(oldBacking)
            XCTAssertEqual(heap.usedSize, occupied)
            XCTAssertFalse(replacement.isAliasable)
        }
    }

    @MainActor
    func testVolatileHeapReturnsAllocationAfterLastViewAndRestoresCapacity() async throws {
        try await withDevice { device in
            let requirements = try XCTUnwrap(device.textureHeapRequirements(descriptor: descriptor))
            let heap = try XCTUnwrap(device.makeTextureHeap(size: requirements.size,
                requirements: requirements) as? VulkanTextureHeap)
            let pool = try XCTUnwrap(heap.backing?.allocation.block.chunk?.pool)
            let allocated = pool.numAllocations
            weak var originalAllocation = heap.backing?.allocation
            var original: Texture? = try XCTUnwrap(heap.makeTexture(requirements: requirements))
            var view: Texture? = try XCTUnwrap(original?.makeTextureView(pixelFormat: .rgba8Unorm))
            XCTAssertEqual(heap.setPurgeableState(.volatile), .nonVolatile)
            XCTAssertEqual(heap.setPurgeableState(.keepCurrent), .volatile)
            XCTAssertNil(heap.makeTexture(requirements: requirements))
            original = nil
            withExtendedLifetime(view) {
                XCTAssertEqual(pool.numAllocations, allocated)
                XCTAssertNotNil(originalAllocation)
            }
            view = nil
            XCTAssertEqual(heap.setPurgeableState(.keepCurrent), .empty)
            XCTAssertNil(originalAllocation)
            XCTAssertEqual(pool.numAllocations, allocated - 1)
            XCTAssertEqual(heap.usedSize, 0)
            XCTAssertEqual(heap.setPurgeableState(.nonVolatile), .empty)
            XCTAssertEqual(heap.setPurgeableState(.keepCurrent), .nonVolatile)
            XCTAssertEqual(pool.numAllocations, allocated)
            weak var restoredAllocation = heap.backing?.allocation
            try autoreleasepool {
                let first = try XCTUnwrap(heap.makeTexture(requirements: requirements))
                XCTAssertGreaterThan(heap.usedSize, 0)
                first.makeAliasable()
                let replacement = try XCTUnwrap(heap.makeTexture(requirements: requirements))
                XCTAssertEqual(replacement.width, descriptor.width)
            }
            XCTAssertEqual(heap.usedSize, 0)
            XCTAssertEqual(heap.setPurgeableState(.volatile), .nonVolatile)
            XCTAssertEqual(heap.setPurgeableState(.keepCurrent), .empty)
            XCTAssertNil(restoredAllocation)
            XCTAssertEqual(pool.numAllocations, allocated - 1)
        }
    }
#endif

    @MainActor
    func testMixedFormatsShareHeapAndPreserveCompleteReadback() async throws {
        try await withDevice { device in
            let descriptors: [TextureDescriptor] = [
                .init(textureType: .type2D, pixelFormat: .bgra8Unorm, width: 103, height: 91,
                      usage: [.renderTarget, .sampled, .copySource]),
                .init(textureType: .type2D, pixelFormat: .r16Float, width: 115, height: 101,
                      usage: [.renderTarget, .sampled, .copySource]),
            ]
            let requirements = try descriptors.map {
                try XCTUnwrap(device.textureHeapRequirements(descriptor: $0))
            }
            let capacity = requirements.reduce(0) { $0 + $1.size + $1.alignment }
            let heap = try XCTUnwrap(device.makeTextureHeap(size: capacity, requirements: requirements[0]))
            let textures = try requirements.map { try XCTUnwrap(heap.makeTexture(requirements: $0)) }
#if ENABLE_METAL
            let nativeHeap = try XCTUnwrap(heap as? MetalTextureHeap)
            for texture in textures {
                XCTAssertTrue((texture as? MetalTexture)?.texture.heap === nativeHeap.heap)
            }
#endif
#if ENABLE_VULKAN
            let nativeHeap = try XCTUnwrap(heap as? VulkanTextureHeap)
            for texture in textures {
                XCTAssertTrue((texture as? VulkanImageView)?.image?.allocation === nativeHeap.backing!.allocation)
            }
#endif
            let offsets = [0, 128 * 4 * 91]
            let byteCount = offsets[1] + 128 * 2 * 101
            let readback = try XCTUnwrap(device.makeBuffer(length: byteCount,
                storageMode: .shared, cpuCacheMode: .defaultCache))
            let bytes = try XCTUnwrap(readback.contents())
            bytes.initializeMemory(as: UInt8.self, repeating: 0, count: byteCount)
            readback.flush()
            let queue = try XCTUnwrap(device.makeCommandQueue(flags: .render))
            let commands = try XCTUnwrap(queue.makeCommandBuffer())
            for (index, texture) in textures.enumerated() {
                let render = try XCTUnwrap(commands.makeRenderCommandEncoder(descriptor: .init(
                    colorAttachments: [.init(renderTarget: texture, loadAction: .clear,
                        storeAction: .store, clearColor: AnyColor(1, 0, 0, 1, colorSpace: SRGB.descriptor))])))
                render.endEncoding()
                let copy = try XCTUnwrap(commands.makeCopyCommandEncoder())
                copy.copy(from: texture, sourceOffset: .init(layer: 0, level: 0, x: 0, y: 0, z: 0),
                          to: readback,
                          destinationOffset: .init(offset: offsets[index], imageWidth: 128,
                                                   imageHeight: texture.height),
                          size: .init(width: texture.width, height: texture.height, depth: 1))
                copy.endEncoding()
            }
            let completed = DispatchSemaphore(value: 0)
            commands.addCompletedHandler { _ in completed.signal() }
            do {
                try commands.commit()
            } catch {
                XCTFail("Submission failed")
                return
            }
            let finished = await Self.wait(completed, until: .now() + 30)
            XCTAssertTrue(finished)
            if !finished { _ = await Self.wait(completed, until: .distantFuture) }
            var expected = [UInt8](repeating: 0, count: byteCount)
            for row in 0..<91 {
                for column in 0..<103 {
                    let offset = row * 512 + column * 4
                    expected[offset + 2] = 255
                    expected[offset + 3] = 255
                }
            }
            for row in 0..<101 {
                for column in 0..<115 {
                    // IEEE binary16 1.0 is 0x3c00, stored in little-endian order.
                    expected[offsets[1] + row * 256 + column * 2 + 1] = 0x3c
                }
            }
            XCTAssertEqual(Array(UnsafeRawBufferPointer(start: bytes, count: byteCount)), expected)
        }
    }
}
