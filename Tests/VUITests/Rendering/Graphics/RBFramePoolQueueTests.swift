import Foundation
import Synchronization
import XCTest
@testable import VVD
@testable import VUI
#if os(macOS)
import Metal
#endif

private final class PoolQueueDevice: GraphicsDeviceFeatureMask, @unchecked Sendable {
    let usesHeaps: Bool
    init(_ base: GraphicsDevice, usesHeaps: Bool) {
        self.usesHeaps = usesHeaps
        super.init(base, features: base.features)
    }
    override func textureHeapRequirements(descriptor: TextureDescriptor) -> TextureHeapRequirements? {
        usesHeaps ? super.textureHeapRequirements(descriptor: descriptor) : nil
    }
}

final class RBFramePoolQueueTests: XCTestCase {
    private struct HostSignal {
        let semaphore: GPUSemaphore
        let value: () -> UInt64
        let release: () -> Void
    }

    private func signal(_ gpu: GraphicsDevice) throws -> HostSignal {
#if os(macOS)
        let metal = try XCTUnwrap(gpu as? MetalGraphicsDevice)
        let event = try XCTUnwrap(metal.device.makeSharedEvent())
        return HostSignal(semaphore: MetalSemaphore(device: metal, event: event),
                          value: { event.signaledValue }, release: { event.signaledValue = 1 })
#else
        let timeline = try XCTUnwrap(gpu.makeSemaphore() as? VulkanTimelineSemaphore)
        return HostSignal(semaphore: timeline, value: { timeline.value }, release: { timeline.signal(1) })
#endif
    }

    @MainActor
    private func wait(_ condition: () -> Bool, seconds: Double) -> Bool {
        let until = ContinuousClock.now.advanced(by: .seconds(seconds))
        while !condition(), ContinuousClock.now < until {
            Thread.sleep(forTimeInterval: 0.002)
        }
        return condition()
    }

    private func clear(_ texture: RBTexture, frame: RBRenderFrame, commands: CommandBuffer,
                       resources: RenderDeviceResources, color: AnyColor) throws {
        try frame.device.withQueueContext {
            let pass = try XCTUnwrap(RBRenderPass(frame: frame, commandBuffer: commands,
                backdrop: texture.texture,
                viewport: CGRect(x: 0, y: 0, width: texture.texture.width, height: texture.texture.height),
                deviceResources: resources, uploadBufferArena: RenderUploadBufferArena(frame: frame),
                initialState: .clear, colorSpace: .sRGB, backdropResource: texture))
            pass.descriptor.value.colorAttachments[0].clearColor = color
            _ = frame.textureID(texture)
            pass.finish()
        }
        frame.endEncoding()
    }

    private func copy(_ texture: Texture, commands: CommandBuffer, output: GPUBuffer, offset: Int) throws {
        let encoder = try XCTUnwrap(commands.makeCopyCommandEncoder())
        encoder.copy(from: texture, sourceOffset: .init(layer: 0, level: 0, x: 0, y: 0, z: 0),
                     to: output, destinationOffset: .init(offset: offset, imageWidth: 128, imageHeight: 128),
                     size: .init(width: 128, height: 128, depth: 1))
        encoder.endEncoding()
    }

    @MainActor
    private func check(heaps: Bool) async throws {
        try await withGraphicsTestDeviceContext { context in
            let device = PoolQueueDevice(context.device, usesHeaps: heaps)
            let firstQueue = try XCTUnwrap(device.makeCommandQueue(flags: .render))
            let secondQueue = device.makeCommandQueue(flags: .render)
            for separate in secondQueue == nil ? [false] : [false, true] {
                let queue = separate ? secondQueue! : firstQueue
                let owner = RBDevice(device: device)
                let resources = try XCTUnwrap(RenderDeviceResources.sharedInstance(
                    commandQueue: firstQueue, renderDevice: owner.rbDevice))
                let first = try XCTUnwrap(firstQueue.makeCommandBuffer())
                let second = try XCTUnwrap(queue.makeCommandBuffer())
                let ready = try signal(context.device)
                let gate = try signal(context.device)
                var released = false
                defer { if !released { gate.release() } }
                let output = try XCTUnwrap(device.makeBuffer(length: 135168, storageMode: .shared,
                                                            cpuCacheMode: .defaultCache))
                let pointer = try XCTUnwrap(output.contents())
                pointer.initializeMemory(as: UInt8.self, repeating: 0, count: output.length)
                output.flush()
                var firstFrame: RBRenderFrame? = RBRenderFrame(device: owner.rbDevice, commandBuffer: first)
                var a = try XCTUnwrap(firstFrame!.allocateTaskTexture(format: .rgba8Unorm,
                    size: SIMD2(128, 128), mipLevels: 1, colorSpace: .sRGB,
                    commandBuffer: first)) as RBTexture.Owner?
                let oldGPU = try XCTUnwrap(a?.resource.texture)
                weak var oldResource = a?.resource
                weak var oldHeap = a?.resource.parent as? RBResourceHeap
                let heapSize = oldHeap?.size ?? 0
                let heapUsed = oldHeap?.heap.usedSize ?? 0
                try clear(a!.resource, frame: firstFrame!, commands: first, resources: resources,
                          color: AnyColor(1, 0, 0, 1, colorSpace: SRGB.descriptor))
                first.encodeSignalSemaphore(ready.semaphore, value: 1)
                first.encodeWaitSemaphore(gate.semaphore, value: 1)
                try copy(oldGPU, commands: first, output: output, offset: 0)
                a = nil
                firstFrame = nil
                let completions = Mutex((first: false, second: false, errors: [CommandBufferError]()))
                first.addCompletedHandler { _, error in
                    completions.withLock {
                        $0.first = true
                        if let error { $0.errors.append(error) }
                    }
                }
                second.addCompletedHandler { _, error in
                    completions.withLock {
                        $0.second = true
                        if let error { $0.errors.append(error) }
                    }
                }
                try first.commit()
                XCTAssertTrue(wait({ ready.value() >= 1 }, seconds: 10))
                XCTAssertFalse(completions.withLock { $0.first })
                var secondFrame: RBRenderFrame? = RBRenderFrame(device: owner.rbDevice, commandBuffer: second)
                var b = try XCTUnwrap(secondFrame!.allocateTaskTexture(format: .rgba8Unorm,
                    size: SIMD2(128, 128), mipLevels: 1, colorSpace: .sRGB,
                    commandBuffer: second)) as RBTexture.Owner?
                let sameResource = b?.resource === oldResource
                let sameGPU = b?.resource.texture as AnyObject? === oldGPU as AnyObject
                let sameHeap = oldHeap != nil && b?.resource.parent === oldHeap
                let newGPU = try XCTUnwrap(b?.resource.texture)
                try clear(b!.resource, frame: secondFrame!, commands: second, resources: resources,
                          color: AnyColor(0, 0, 1, 1, colorSpace: SRGB.descriptor))
                try copy(newGPU, commands: second, output: output, offset: 65536)
                b = nil
                secondFrame = nil
                try second.commit()
                let early = wait({ completions.withLock { $0.second } }, seconds: 0.1)
                gate.release()
                released = true
                XCTAssertTrue(wait({ completions.withLock { $0.first && $0.second } }, seconds: 15))
                XCTAssertTrue(completions.withLock { $0.errors.isEmpty })
                let actual = Data(bytes: pointer, count: output.length)
                let expected = Data(Array(repeating: [UInt8(255), 0, 0, 255], count: 128 * 128).flatMap { $0 }
                    + Array(repeating: [UInt8(0), 0, 255, 255], count: 128 * 128).flatMap { $0 }
                    + Array(repeating: UInt8(0), count: 4096))
                let changed = zip(actual, expected).filter { $0 != $1 }.count
                if let path = ProcessInfo.processInfo.environment["VUI_FRAME_POOL_QUEUE_CAPTURE_DIRECTORY"] {
                    let root = URL(fileURLWithPath: path)
                    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                    let name = "\(heaps ? "heap" : "shared")-\(separate ? "separate" : "same")"
                    try actual.write(to: root.appendingPathComponent(name + ".rgba"))
                    let metadata: [String: Any] = ["usesHeaps": heaps, "separateQueue": separate,
                        "sameResource": sameResource, "sameGPU": sameGPU, "sameHeap": sameHeap,
                        "heapSize": heapSize, "heapUsed": heapUsed, "textureSize": oldGPU.allocatedSize,
                        "secondCompletedWhileFirstBlocked": early, "changedBytes": changed]
                    try JSONSerialization.data(withJSONObject: metadata, options: [.sortedKeys, .prettyPrinted])
                        .write(to: root.appendingPathComponent(name + ".json"))
                }
                XCTAssertEqual(actual, expected, "heaps=\(heaps), separate=\(separate), changed=\(changed)")
                withExtendedLifetime((owner, resources, oldGPU, newGPU, first, second)) {}
            }
        }
    }

    @MainActor
    func testSharedPoolPreservesPendingRecordingContents() async throws {
        try await check(heaps: false)
    }
    @MainActor
    func testHeapPoolPreservesPendingRecordingContents() async throws {
        try await check(heaps: true)
    }
}
