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

final class TexturePurgeabilityTests: XCTestCase {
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

    private func descriptor(width: Int = 256) -> TextureDescriptor {
        .init(textureType: .type2D, pixelFormat: .rgba8Unorm, width: width, height: 16,
              usage: [.renderTarget, .sampled, .copySource, .pixelFormatView])
    }

    private func encodeClearAndRead(_ target: Texture, from source: Texture,
                                    color: AnyColor, commands: CommandBuffer,
                                    readback: GPUBuffer) throws {
        let render = try XCTUnwrap(commands.makeRenderCommandEncoder(descriptor: .init(
            colorAttachments: [.init(renderTarget: target, loadAction: .clear,
                                    storeAction: .store, clearColor: color)])))
        render.endEncoding()
        let copy = try XCTUnwrap(commands.makeCopyCommandEncoder())
        copy.copy(from: source, sourceOffset: .init(layer: 0, level: 0, x: 0, y: 0, z: 0),
                  to: readback,
                  destinationOffset: .init(offset: 0, imageWidth: source.width, imageHeight: source.height),
                  size: .init(width: source.width, height: source.height, depth: 1))
        copy.endEncoding()
    }

    private func submitAndWait(_ commands: CommandBuffer) throws {
        let completed = DispatchSemaphore(value: 0)
        commands.addCompletedHandler { _ in completed.signal() }
        do {
            try commands.commit()
        } catch {
            XCTFail("GPU submission failed")
            throw NSError(domain: "TexturePurgeabilityTests", code: 1)
        }
        let result = completed.wait(timeout: .now() + 30)
        XCTAssertEqual(result, .success)
        if result != .success { completed.wait() }
    }

    private func check(_ buffer: GPUBuffer, width: Int, rgba: [UInt8], name: String) throws {
        let bytes = try XCTUnwrap(buffer.contents())
        let actual = Array(UnsafeRawBufferPointer(start: bytes, count: width * 16 * 4 + 256))
        let expected = Array(repeating: rgba, count: width * 16).flatMap { $0 }
            + Array(repeating: UInt8(0), count: 256)
        XCTAssertEqual(actual, expected)
        if let directory = ProcessInfo.processInfo.environment["VVD_TEXTURE_PURGE_CAPTURE_DIRECTORY"] {
            let url = URL(fileURLWithPath: directory, isDirectory: true)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            try Data(actual).write(to: url.appendingPathComponent(name + ".rgba"))
        }
    }

    @MainActor
    func testOrdinaryTextureViewsRestoreAndPreserveCompleteReadback() async throws {
        try await withDevice { device in
            let queue = try XCTUnwrap(device.makeCommandQueue(flags: .render))
            for width in [64, 256] {
                try autoreleasepool {
                    let texture = try XCTUnwrap(device.makeTexture(descriptor: descriptor(width: width)))
                    let view = try XCTUnwrap(texture.makeTextureView(pixelFormat: .rgba8Unorm_srgb))
                    XCTAssertEqual(view.pixelFormat, .rgba8Unorm_srgb)
                    let readback = try XCTUnwrap(device.makeBuffer(length: width * 16 * 4 + 256,
                        storageMode: .shared, cpuCacheMode: .defaultCache))
                    let bytes = try XCTUnwrap(readback.contents())
                    for (index, state) in [TexturePurgeableState.volatile, .empty, .volatile, .empty].enumerated() {
                        let previousTexture = texture.revision
                        let previousView = view.revision
                        XCTAssertEqual(texture.setPurgeableState(.keepCurrent), .nonVolatile)
                        XCTAssertEqual(view.setPurgeableState(state), .nonVolatile)
                        let current = texture.setPurgeableState(.keepCurrent)
                        XCTAssertEqual(view.setPurgeableState(.keepCurrent), current)
                        // Native drivers can decline a request or discard volatile storage immediately.
                        XCTAssertTrue([TexturePurgeableState.nonVolatile, .volatile, .empty].contains(current))
                        let previous = texture.setPurgeableState(.nonVolatile)
                        XCTAssertTrue(previous == current || (current == .volatile && previous == .empty))
                        XCTAssertEqual(texture.setPurgeableState(.keepCurrent), .nonVolatile)
                        XCTAssertEqual(view.setPurgeableState(.keepCurrent), .nonVolatile)
                        XCTAssertEqual(view.width, width)
                        XCTAssertEqual(view.height, 16)
                        XCTAssertEqual(view.pixelFormat, .rgba8Unorm_srgb)
                        XCTAssertGreaterThan(texture.allocatedSize, 0)
                        let rgba: [UInt8] = index % 2 == 0 ? [255, 0, 0, 255] : [0, 255, 0, 255]
                        let color = index % 2 == 0 ? AnyColor(1, 0, 0, 1, colorSpace: SRGB.descriptor)
                            : AnyColor(0, 1, 0, 1, colorSpace: SRGB.descriptor)
                        bytes.initializeMemory(as: UInt8.self, repeating: 0, count: width * 16 * 4 + 256)
                        readback.flush()
                        let commands = try XCTUnwrap(queue.makeCommandBuffer())
                        try encodeClearAndRead(view, from: texture, color: color, commands: commands, readback: readback)
                        try submitAndWait(commands)
                        try check(readback, width: width, rgba: rgba, name: "restore_\(width)_\(index)")
                        XCTAssertEqual(texture.revision, previousTexture)
                        XCTAssertEqual(view.revision, previousView)
                        view.markContentChanged()
                        XCTAssertEqual(texture.revision, previousTexture.nextRevision())
                        XCTAssertEqual(view.revision, previousView.nextRevision())
                    }
                }
            }
        }
    }

    @MainActor
    func testHeapAndTransientTexturesRetainTheirOwnerControlledState() async throws {
        try await withDevice { device in
            let requirements = try XCTUnwrap(device.textureHeapRequirements(descriptor: descriptor()))
            let heap = try XCTUnwrap(device.makeTextureHeap(size: requirements.size, requirements: requirements))
            let texture = try XCTUnwrap(heap.makeTexture(requirements: requirements))
            let view = try XCTUnwrap(texture.makeTextureView(pixelFormat: .rgba8Unorm_srgb))
            let transient = try XCTUnwrap(device.makeTransientRenderTarget(type: .type2D,
                pixelFormat: .rgba8Unorm, width: 256, height: 16, depth: 1, sampleCount: 1))
            for resource in [texture, view, transient] {
                XCTAssertEqual(resource.setPurgeableState(.empty), .nonVolatile)
                XCTAssertEqual(resource.setPurgeableState(.keepCurrent), .nonVolatile)
            }
            XCTAssertEqual(heap.setPurgeableState(.keepCurrent), .nonVolatile)
            XCTAssertGreaterThan(heap.usedSize, 0)
        }
    }

#if ENABLE_VULKAN
    @MainActor
    func testDiscardReturnsUnreferencedAllocationAndRestoresEveryLiveView() async throws {
        try await withDevice { device in
            var texture: VulkanImageView? = try XCTUnwrap(device.makeTexture(descriptor: descriptor()) as? VulkanImageView)
            var view: VulkanImageView? = try XCTUnwrap(texture?.makeTextureView(pixelFormat: .rgba8Unorm_srgb) as? VulkanImageView)
            weak let root = texture
            weak let oldBacking = view?.captureBacking()
            weak let oldImage = texture?.image
            weak let oldAllocation = oldImage?.allocation
            let pool = try XCTUnwrap(oldAllocation?.block.chunk?.pool)
            let count = pool.numAllocations
            texture = nil
            XCTAssertNotNil(root)
            XCTAssertEqual(view?.setPurgeableState(.empty), .nonVolatile)
            XCTAssertNil(oldBacking)
            XCTAssertNil(oldImage)
            XCTAssertNil(oldAllocation)
            XCTAssertEqual(pool.numAllocations, count - 1)
            XCTAssertEqual(root?.allocatedSize, 0)
            XCTAssertEqual(view?.allocatedSize, 0)
            XCTAssertEqual(view?.width, 256)
            XCTAssertEqual(view?.pixelFormat, .rgba8Unorm_srgb)
            XCTAssertEqual(view?.setPurgeableState(.nonVolatile), .empty)
            XCTAssertEqual(view?.setPurgeableState(.keepCurrent), .nonVolatile)
            XCTAssertTrue(root?.image === view?.image)
            XCTAssertGreaterThan(view?.allocatedSize ?? 0, 0)
            XCTAssertEqual(pool.numAllocations, count)
            view = nil
            XCTAssertNil(root)
            XCTAssertEqual(pool.numAllocations, count - 1)
        }
    }

    @MainActor
    func testDescriptorSnapshotsRetainDiscardedViewsUntilLastBindingRelease() async throws {
        try await withDevice { device in
            let texture = try XCTUnwrap(device.makeTexture(descriptor: descriptor()) as? VulkanImageView)
            let view = try XCTUnwrap(texture.makeTextureView(pixelFormat: .rgba8Unorm_srgb) as? VulkanImageView)
            weak let oldBacking = view.captureBacking()
            weak let oldImage = view.image
            weak let oldAllocation = oldImage?.allocation
            var bindings: VulkanShaderBindingSet? = try XCTUnwrap(device.makeShaderBindingSet(layout: .init(bindings: [
                .init(binding: 0, type: .texture, arrayLength: 1)
            ])) as? VulkanShaderBindingSet)
            bindings?.setTexture(view, binding: 0)
            var captured: VulkanDescriptorSet? = bindings?.makeDescriptorSet()
            XCTAssertEqual(texture.setPurgeableState(.empty), .nonVolatile)
            XCTAssertEqual(texture.setPurgeableState(.nonVolatile), .empty)
            XCTAssertFalse(view.image === oldImage)
            XCTAssertTrue(captured?.bindings[0].imageViews.first === oldBacking)
            bindings?.setTexture(view, binding: 0)
            XCTAssertNotNil(oldAllocation)
            captured = nil
            XCTAssertNil(oldBacking)
            XCTAssertNil(oldImage)
            XCTAssertNil(oldAllocation)
            let current = bindings?.makeDescriptorSet()
            XCTAssertTrue(current?.bindings[0].imageViews.first?.image === view.image)
            bindings = nil
        }
    }

    @MainActor
    func testPendingAndRecommittedCommandsKeepTheirCapturedImageGeneration() async throws {
        try await withDevice { device in
            let texture = try XCTUnwrap(device.makeTexture(descriptor: descriptor()) as? VulkanImageView)
            let view = try XCTUnwrap(texture.makeTextureView(pixelFormat: .rgba8Unorm_srgb) as? VulkanImageView)
            weak let oldBacking = view.captureBacking()
            weak let oldImage = texture.image
            weak let oldAllocation = oldImage?.allocation
            let queue = try XCTUnwrap(device.makeCommandQueue(flags: .render))
            let gate = try XCTUnwrap(device.makeSemaphore() as? VulkanTimelineSemaphore)
            defer { if gate.value < 1 { gate.signal(1) } }
            var oldCommands: CommandBuffer? = try XCTUnwrap(queue.makeCommandBuffer())
            oldCommands?.encodeWaitSemaphore(gate, value: 1)
            let oldReadback = try XCTUnwrap(device.makeBuffer(length: 16640,
                storageMode: .shared, cpuCacheMode: .defaultCache))
            let newReadback = try XCTUnwrap(device.makeBuffer(length: 16640,
                storageMode: .shared, cpuCacheMode: .defaultCache))
            for buffer in [oldReadback, newReadback] {
                try XCTUnwrap(buffer.contents()).initializeMemory(as: UInt8.self, repeating: 0, count: 16640)
                buffer.flush()
            }
            try encodeClearAndRead(view, from: texture,
                color: AnyColor(1, 0, 0, 1, colorSpace: SRGB.descriptor),
                commands: XCTUnwrap(oldCommands), readback: oldReadback)
            let completed = DispatchSemaphore(value: 0)
            oldCommands?.addCompletedHandler { _ in completed.signal() }
            XCTAssertNoThrow(try XCTUnwrap(oldCommands).commit())
            XCTAssertEqual(completed.wait(timeout: .now() + 0.05), .timedOut)
            // Backend lease control: public callers still synchronize purge with GPU uses.
            XCTAssertEqual(texture.setPurgeableState(.empty), .nonVolatile)
            XCTAssertEqual(view.setPurgeableState(.nonVolatile), .empty)
            XCTAssertFalse(texture.image === oldImage)
            XCTAssertNotNil(oldBacking)
            XCTAssertNotNil(oldImage)
            XCTAssertNotNil(oldAllocation)
            let newCommands = try XCTUnwrap(queue.makeCommandBuffer())
            try encodeClearAndRead(view, from: texture,
                color: AnyColor(0, 1, 0, 1, colorSpace: SRGB.descriptor),
                commands: newCommands, readback: newReadback)
            gate.signal(1)
            let result = completed.wait(timeout: .now() + 30)
            XCTAssertEqual(result, .success)
            if result != .success { completed.wait() }
            try submitAndWait(newCommands)
            try check(oldReadback, width: 256, rgba: [255, 0, 0, 255], name: "old_pending")
            try check(newReadback, width: 256, rgba: [0, 255, 0, 255], name: "new_generation")
            try submitAndWait(XCTUnwrap(oldCommands))
            try check(oldReadback, width: 256, rgba: [255, 0, 0, 255], name: "old_recommitted")
            try check(newReadback, width: 256, rgba: [0, 255, 0, 255], name: "new_after_recommit")
            oldCommands = nil
            let deadline = ContinuousClock.now.advanced(by: .seconds(3))
            while oldAllocation != nil && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertNil(oldBacking)
            XCTAssertNil(oldImage)
            XCTAssertNil(oldAllocation)
        }
    }
#endif
}
