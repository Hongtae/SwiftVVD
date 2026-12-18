import Dispatch
import Foundation
import XCTest
@testable import VVD
@testable import VUI
#if os(macOS)
import Metal
#endif

final class RBSharedTexturePoolTests: GraphicsDeviceTestCase {
    private var context: GraphicsDeviceContext { device }

    private static func wait(_ semaphore: DispatchSemaphore, until timeout: DispatchTime) async -> Bool {
        await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                continuation.resume(returning: semaphore.wait(timeout: timeout) == .success)
            }
        }
    }

    func testSharedViewListRetainsBackingWithoutLogicalParentAndScansAllAges() throws {
        let owner = RBDevice(device: context.device)
        try owner.rbDevice.withQueueContext {
            let descriptor = try XCTUnwrap(RBTexture.makeTaskDescriptor(format: .rgba8Unorm,
                size: SIMD2(8, 8), mipLevels: 1))
            var firstGPU = try XCTUnwrap(context.device.makeTexture(descriptor: descriptor)) as Texture?
            var secondGPU = try XCTUnwrap(context.device.makeTexture(descriptor: descriptor)) as Texture?
            weak var firstBacking = firstGPU
            weak var secondBacking = secondGPU
            var firstSource: RBTexture? = RBTexture(texture: firstGPU, colorSpace: .sRGB, usage: 1)
            var secondSource: RBTexture? = RBTexture(texture: secondGPU, colorSpace: .sRGB, usage: 1)
            weak var firstLogicalSource = firstSource
            var first = try XCTUnwrap(owner.rbDevice.allocateSharedTextureView(firstSource!,
                format: .rgba8Unorm_srgb, colorSpace: .linearSRGB)) as RBTexture.Owner?
            var second = try XCTUnwrap(owner.rbDevice.allocateSharedTextureView(secondSource!,
                format: .rgba8Unorm_srgb, colorSpace: .linearSRGB)) as RBTexture.Owner?
            weak var firstView = first?.resource
            weak var secondView = second?.resource
            XCTAssertEqual(firstView?.ownerCount, 2)
            XCTAssertNil(firstView?.parent)
            XCTAssertNil(firstView?.recyclingDevice)
            XCTAssertTrue(firstView?.isView == true)
            do {
                let reused = try XCTUnwrap(owner.rbDevice.allocateSharedTextureView(firstSource!,
                    format: .rgba8Unorm_srgb, colorSpace: .linearSRGB))
                XCTAssertTrue(reused.resource === firstView)
                XCTAssertEqual(reused.resource.ownerCount, 3)
                withExtendedLifetime(reused) {}
            }
            firstView!.setFrameID(1, age: 100)
            secondView!.setFrameID(1, age: 90)
            firstSource = nil
            secondSource = nil
            firstGPU = nil
            secondGPU = nil
            first = nil
            second = nil
            XCTAssertNil(firstLogicalSource)
            XCTAssertNotNil(firstBacking)
            XCTAssertNotNil(secondBacking)
            XCTAssertEqual(firstView?.ownerCount, 1)
            XCTAssertEqual(owner.rbDevice.sharedTextureViews.count, 2)
            var next = UInt32.max
            owner.rbDevice.pruneSharedTextureViews(now: 119, nextCollection: &next)
            XCTAssertEqual(next, 1)
            XCTAssertEqual(owner.rbDevice.sharedTextureViews.count, 2)
            next = .max
            owner.rbDevice.pruneSharedTextureViews(now: 120, nextCollection: &next)
            XCTAssertEqual(next, 10)
            XCTAssertEqual(owner.rbDevice.sharedTextureViews.count, 1)
            XCTAssertNotNil(firstView)
            XCTAssertNotNil(firstBacking)
            XCTAssertNil(secondView)
            XCTAssertNil(secondBacking)
            next = .max
            owner.rbDevice.pruneSharedTextureViews(now: 130, nextCollection: &next)
            XCTAssertEqual(next, .max)
            XCTAssertEqual(owner.rbDevice.sharedTextureViews.count, 0)
            XCTAssertNil(firstView)
            XCTAssertNil(firstBacking)
            XCTAssertEqual(owner.rbDevice.texturePool.count, 0)
        }
    }

    private final class MetadataTexture: Texture, @unchecked Sendable {
        private let currentRevision = TestTextureRevision()
        var revision: Revision { currentRevision.value }
        func markContentChanged() { currentRevision.advance() }

        var device: GraphicsDevice { preconditionFailure("No GPU use in a metadata control") }
        let width: Int
        let height: Int
        let pixelFormat: PixelFormat
        let allocatedSize: Int
        let isTransient: Bool
        let mipmapCount: Int
        let depth = 1, arrayLength = 1, sampleCount = 1
        let type = TextureType.type2D
        var state = TexturePurgeableState.nonVolatile
        var restorationFails = false
        var calls: [TexturePurgeableState] = []
        var onSet: ((TexturePurgeableState) -> Void)?

        init(width: Int = 64, height: Int = 64, format: PixelFormat = .rgba8Unorm,
             bytes: Int = 4096, transient: Bool = false, mipLevels: Int = 1) {
            self.width = width
            self.height = height
            self.pixelFormat = format
            self.allocatedSize = bytes
            self.isTransient = transient
            self.mipmapCount = mipLevels
        }

        func makeTextureView(pixelFormat: PixelFormat) -> Texture? { nil }
        func setPurgeableState(_ requested: TexturePurgeableState) -> TexturePurgeableState {
            onSet?(requested)
            calls.append(requested)
            let old = state
            if requested == .volatile || requested == .empty { state = .empty }
            if requested == .nonVolatile && !restorationFails { state = .nonVolatile }
            return old
        }
    }

    private final class InvalidAllocationTrackingDevice: GraphicsDeviceFeatureMask, @unchecked Sendable {
        var invalidFactoryCalls = 0

        override func makeTexture(descriptor: TextureDescriptor) -> Texture? {
            if descriptor.pixelFormat == .invalid {
                invalidFactoryCalls += 1
                return nil
            }
            return super.makeTexture(descriptor: descriptor)
        }

        override func makeTransientRenderTarget(type: TextureType, pixelFormat: PixelFormat,
                                               width: Int, height: Int, depth: Int,
                                               sampleCount: Int) -> Texture? {
            if pixelFormat == .invalid {
                invalidFactoryCalls += 1
                return nil
            }
            return super.makeTransientRenderTarget(type: type, pixelFormat: pixelFormat,
                width: width, height: height, depth: depth, sampleCount: sampleCount)
        }
    }

    func testInvalidFormatIsRejectedBeforePoolSelectionAndBackendCreation() throws {
        for usage: UInt8 in [1, 3, 4, 5] {
            for populated in [false, true] {
                for viaFrame in usage == 1 ? [false] : [false, true] {
                    let gpu = InvalidAllocationTrackingDevice(context.device, features: context.device.features)
                    let owner = RBDevice(device: gpu)
                    try owner.rbDevice.withQueueContext {
                        let texture = MetadataTexture(width: 12, height: 12, format: .invalid,
                            transient: usage != 1)
                        let resource = RBTexture(texture: texture, colorSpace: .linearSRGB, sharedUsage: usage)
                        if populated { owner.rbDevice.texturePool.append(RBTexture.Owner(resource)) }
                        let count = owner.rbDevice.texturePool.count
                        let bytes = owner.rbDevice.texturePool.bytes
                        let frame = viaFrame ? RBRenderFrame(device: owner.rbDevice) : nil
                        let allocation: RBTexture.Owner?
                        if let frame {
                            XCTAssertFalse(frame.hasInvalidResults)
                            allocation = frame.allocatePassAttachment(format: .invalid,
                                size: SIMD2(12, 12), colorSpace: .sRGB, usage: usage)
                        } else {
                            allocation = owner.rbDevice.allocateSharedTexture(format: .invalid,
                                size: SIMD2(12, 12), mipLevels: 1, colorSpace: .sRGB,
                                usage: usage, exactSize: usage != 1)
                        }
                        withExtendedLifetime(allocation) {
                            XCTAssertNil(allocation)
                            XCTAssertEqual(gpu.invalidFactoryCalls, 0)
                            XCTAssertEqual(owner.rbDevice.texturePool.count, count)
                            XCTAssertEqual(owner.rbDevice.texturePool.bytes, bytes)
                            XCTAssertEqual(resource.ownerCount, populated ? 1 : 0)
                            XCTAssertEqual(resource.colorSpace, .linearSRGB)
                            XCTAssertNil(resource.recyclingDevice)
                            XCTAssertTrue(texture.calls.isEmpty)
                            if populated {
                                XCTAssertTrue(owner.rbDevice.texturePool.first?.owner?.resource === resource)
                            }
                            if let frame { XCTAssertTrue(frame.hasInvalidResults) }
                        }
                        if let frame {
                            let valid = try XCTUnwrap(frame.allocatePassAttachment(format: .stencil8,
                                size: SIMD2(12, 12), colorSpace: .sRGB, usage: 3))
                            XCTAssertEqual(valid.resource.texture.pixelFormat, .stencil8)
                            XCTAssertEqual(valid.resource.texture.width, 12)
                            XCTAssertEqual(valid.resource.texture.height, 12)
                            XCTAssertTrue(frame.hasInvalidResults)
                            XCTAssertEqual(gpu.invalidFactoryCalls, 0)
                        }
                    }
                }
            }
        }
    }

    func testOldestMatchingCandidateKeepsIdentityAndPublishesIncomingEncoding() throws {
        let owner = RBDevice(device: context.device)
        try owner.rbDevice.withQueueContext {
            let wrong = RBTexture(texture: MetadataTexture(format: .r16Float), sharedUsage: 1)
            let oldest = RBTexture(texture: MetadataTexture(), colorSpace: .linearSRGB, sharedUsage: 1)
            let newer = RBTexture(texture: MetadataTexture(width: 32, height: 32), sharedUsage: 1)
            for resource in [wrong, oldest, newer] { owner.rbDevice.texturePool.append(RBTexture.Owner(resource)) }
            let selected = try XCTUnwrap(owner.rbDevice.allocateSharedTexture(format: .rgba8Unorm,
                size: SIMD2(12, 12), mipLevels: 1, colorSpace: .sRGB, usage: 1))
            XCTAssertTrue(selected.resource === oldest)
            XCTAssertEqual(selected.resource.texture.width, 64)
            XCTAssertEqual(selected.resource.allocatedSize, 4096)
            XCTAssertEqual(selected.resource.colorSpace, .sRGB)
            XCTAssertEqual(selected.resource.ownerCount, 1)
            XCTAssertTrue(selected.resource.recyclingDevice === owner.rbDevice)
            XCTAssertTrue(owner.rbDevice.texturePool.first?.owner?.resource === wrong)
            XCTAssertTrue(owner.rbDevice.texturePool.last?.owner?.resource === newer)
            XCTAssertEqual(owner.rbDevice.texturePool.count, 2)
            XCTAssertEqual(owner.rbDevice.texturePool.bytes, 8192)
        }
    }

    func testFailedRestorationRemovesCandidateBeforeRetryAndKeepsVolatileFlag() throws {
        let owner = RBDevice(device: context.device)
        try owner.rbDevice.withQueueContext {
            let failedGPU = MetadataTexture()
            failedGPU.restorationFails = true
            let restoredGPU = MetadataTexture()
            let failed = RBTexture(texture: failedGPU, sharedUsage: 1)
            let restored = RBTexture(texture: restoredGPU, sharedUsage: 1)
            XCTAssertEqual(failed.setVolatile(true), 1)
            XCTAssertEqual(restored.setVolatile(true), 1)
            for resource in [failed, restored] { owner.rbDevice.texturePool.append(RBTexture.Owner(resource)) }
            failedGPU.onSet = { [unowned owner] state in
                if state == .nonVolatile { XCTAssertEqual(owner.rbDevice.texturePool.count, 1) }
            }
            restoredGPU.onSet = { [unowned owner] state in
                if state == .nonVolatile { XCTAssertEqual(owner.rbDevice.texturePool.count, 0) }
            }
            defer {
                failedGPU.onSet = nil
                restoredGPU.onSet = nil
            }
            let selected = try XCTUnwrap(owner.rbDevice.allocateSharedTexture(format: .rgba8Unorm,
                size: SIMD2(12, 12), mipLevels: 1, colorSpace: .linearSRGB, usage: 1))
            XCTAssertTrue(selected.resource === restored)
            XCTAssertEqual(failed.ownerCount, 0)
            XCTAssertTrue(failed.isVolatile)
            XCTAssertFalse(restored.isVolatile)
            XCTAssertEqual(failedGPU.calls, [.volatile, .nonVolatile, .keepCurrent])
            XCTAssertEqual(restoredGPU.calls, [.volatile, .nonVolatile, .keepCurrent])
            XCTAssertEqual(owner.rbDevice.texturePool.bytes, 0)
        }
    }

    func testCollectionUsesPerCandidateAllocationAndOldestPendingPrefix() {
        let owner = RBDevice(device: nil)
        owner.rbDevice.withQueueContext {
            let zero = RBTexture(texture: MetadataTexture(bytes: 0, transient: true), sharedUsage: 1)
            let allocated = RBTexture(texture: MetadataTexture(bytes: 8 * 1024 * 1024), sharedUsage: 1)
            let behind = RBTexture(texture: MetadataTexture(bytes: 0, transient: true), sharedUsage: 1)
            zero.setFrameID(1, age: 960)
            allocated.setFrameID(1, age: 500)
            behind.setFrameID(1, age: 0)
            for resource in [zero, allocated, behind] { owner.rbDevice.texturePool.append(RBTexture.Owner(resource)) }
            var next = UInt32.max
            owner.rbDevice.pruneTextures(completed: 1, now: 1000, nextCollection: &next)
            XCTAssertEqual(zero.ownerCount, 0)
            XCTAssertTrue(owner.rbDevice.texturePool.first?.owner?.resource === allocated)
            XCTAssertEqual(owner.rbDevice.texturePool.count, 2)
            XCTAssertEqual(next, 100)
            XCTAssertTrue(allocated.isVolatile)
            XCTAssertTrue(behind.isVolatile)
            next = .max
            owner.rbDevice.pruneTextures(completed: 1, now: 1101, nextCollection: &next)
            XCTAssertEqual(owner.rbDevice.texturePool.count, 0)
            XCTAssertEqual(owner.rbDevice.texturePool.bytes, 0)

            let pendingGPU = MetadataTexture()
            let pending = RBTexture(texture: pendingGPU, sharedUsage: 1)
            let older = RBTexture(texture: MetadataTexture(), sharedUsage: 1)
            pending.setFrameID(12, age: 0)
            older.setFrameID(9, age: 0)
            for resource in [pending, older] { owner.rbDevice.texturePool.append(RBTexture.Owner(resource)) }
            next = .max
            owner.rbDevice.pruneTextures(completed: 10, now: 1000, nextCollection: &next)
            XCTAssertEqual(owner.rbDevice.texturePool.count, 2)
            XCTAssertEqual(next, .max)
            XCTAssertTrue(pendingGPU.calls.isEmpty)
            XCTAssertFalse(pending.isVolatile)
            XCTAssertFalse(older.isVolatile)
        }
    }

    func testCollectionPreservesFrameWrapAndExactPressureAndAgeBoundaries() {
        let owner = RBDevice(device: nil)
        let device = owner.rbDevice
        device.withQueueContext {
            let capacity = 128 * 1024 * 1024
            func append(frame: UInt32, age: UInt32) -> RBTexture {
                let texture = RBTexture(texture: MetadataTexture(bytes: capacity / 4), sharedUsage: 1)
                texture.setFrameID(frame, age: age)
                device.texturePool.append(.init(texture))
                return texture
            }

            let previous = append(frame: .max, age: 970)
            let current = append(frame: 1, age: 999)
            let pending = append(frame: 2, age: 0)
            let behind = append(frame: 1, age: 0)
            XCTAssertEqual(device.texturePool.bytes, capacity)
            var next = UInt32.max
            device.pruneTextures(completed: 1, now: 1000, nextCollection: &next)
            XCTAssertEqual(device.texturePool.count, 4)
            XCTAssertTrue(previous.isVolatile)
            XCTAssertFalse(current.isVolatile)
            XCTAssertFalse(pending.isVolatile)
            XCTAssertFalse(behind.isVolatile)
            XCTAssertEqual(next, 1)

            next = .max
            device.pruneTextures(completed: 1, now: 1001, nextCollection: &next)
            XCTAssertTrue(current.isVolatile)
            XCTAssertEqual(next, 569)

            next = .max
            device.pruneTextures(completed: 1, now: 1570, nextCollection: &next)
            XCTAssertEqual(device.texturePool.count, 3)
            XCTAssertEqual(previous.ownerCount, 0)
            XCTAssertEqual(next, 29)

            next = .max
            device.pruneTextures(completed: 2, now: 1599, nextCollection: &next)
            XCTAssertEqual(device.texturePool.count, 0)
            XCTAssertEqual(device.texturePool.bytes, 0)
            XCTAssertEqual(next, .max)
        }
    }

    func testPressureRecomputedAfterEvictionAndNonpurgeableFlagsMakeNoGPUCall() {
        let owner = RBDevice(device: nil)
        owner.rbDevice.withQueueContext {
            let resources = (0..<2).map { _ in RBTexture(texture: MetadataTexture(bytes: 70 * 1024 * 1024), sharedUsage: 1) }
            for resource in resources {
                resource.setFrameID(1, age: 960)
                owner.rbDevice.texturePool.append(RBTexture.Owner(resource))
            }
            var next = UInt32.max
            owner.rbDevice.pruneTextures(completed: 1, now: 1000, nextCollection: &next)
            XCTAssertEqual(owner.rbDevice.texturePool.count, 1)
            XCTAssertEqual(owner.rbDevice.texturePool.bytes, 70 * 1024 * 1024)
            XCTAssertEqual(resources[0].ownerCount, 0)
            XCTAssertEqual(resources[1].ownerCount, 1)
            XCTAssertEqual(next, 560)
            let gpu = MetadataTexture()
            let supplied = RBTexture(texture: gpu)
            XCTAssertEqual(supplied.setVolatile(true), 1)
            XCTAssertEqual(supplied.setVolatile(true), 1)
            XCTAssertEqual(supplied.setVolatile(false), 0)
            XCTAssertTrue(gpu.calls.isEmpty)
        }
    }

    private final class NoHeapDevice: GraphicsDeviceFeatureMask, @unchecked Sendable {
        override func textureHeapRequirements(descriptor: TextureDescriptor) -> TextureHeapRequirements? { nil }
    }

    func testExactAttachmentSelectionRejectsLargerCandidateAndKeepsUsageSeparate() throws {
        let owner = RBDevice(device: context.device)
        let frame = RBRenderFrame(device: owner.rbDevice)
        try owner.rbDevice.withQueueContext {
            let larger = RBTexture(texture: MetadataTexture(width: 64, height: 64,
                format: .rg16Float, bytes: 0, transient: true), sharedUsage: 4)
            let differentUsage = RBTexture(texture: MetadataTexture(width: 12, height: 12,
                format: .rg16Float, bytes: 0, transient: true), sharedUsage: 5)
            for resource in [larger, differentUsage] { owner.rbDevice.texturePool.append(RBTexture.Owner(resource)) }
            var allocation = try XCTUnwrap(frame.allocatePassAttachment(format: .rg16Float,
                size: SIMD2(12, 12), colorSpace: .linearSRGB, usage: 4)) as RBTexture.Owner?
            weak let resource = allocation?.resource
            XCTAssertFalse(resource === larger)
            XCTAssertFalse(resource === differentUsage)
            XCTAssertEqual(resource?.texture.width, 12)
            XCTAssertEqual(resource?.texture.height, 12)
            XCTAssertEqual(resource?.allocatedSize, resource?.texture.isTransient == true
                ? 0 : resource.map { UInt32($0.texture.allocatedSize) })
            XCTAssertEqual(resource?.ownerCount, 1)
            XCTAssertEqual(resource?.frameID, 0, "Allocation does not publish attachment use")
            XCTAssertEqual(owner.rbDevice.texturePool.count, 2)
            allocation = nil
            let reused = try XCTUnwrap(frame.allocatePassAttachment(format: .rg16Float,
                size: SIMD2(12, 12), colorSpace: .sRGB, usage: 4))
            XCTAssertTrue(reused.resource === resource)
            XCTAssertEqual(reused.resource.colorSpace, .sRGB)
            XCTAssertEqual(owner.rbDevice.texturePool.count, 2)
        }
    }

    @MainActor
    func testPassAuxiliaryOwnersReuseExactBackingsBeforeGPUCompletion() async throws {
        let owner = RBDevice(device: context.device)
        let queue = try XCTUnwrap(context.renderQueue())
        let commands = try XCTUnwrap(queue.makeCommandBuffer())
        let resources = try XCTUnwrap(RenderDeviceResources.sharedInstance(commandQueue: queue,
            renderDevice: owner.rbDevice))
        let target = try XCTUnwrap(context.device.makeTexture(descriptor: .init(textureType: .type2D,
            pixelFormat: .rgba8Unorm, width: 54, height: 46, usage: [.renderTarget, .copySource])))
        var frame: RBRenderFrame? = RBRenderFrame(device: owner.rbDevice, commandBuffer: commands)
        let frameID = frame!.frameID
        let age = frame!.age
        var firstBackings: [Texture] = []
        for iteration in 0..<2 {
            do {
                let pass = try XCTUnwrap(RBRenderPass(frame: frame!, commandBuffer: commands,
                    backdrop: target, viewport: CGRect(x: 0, y: 0, width: 54, height: 46),
                    deviceResources: resources, uploadBufferArena: RenderUploadBufferArena(frame: frame!),
                    initialState: .clear, extraAttachments: [.coverage, .layer, .depthStencil], colorSpace: .sRGB))
                let descriptor = pass.descriptor.value
                let backings = try [XCTUnwrap(descriptor.colorAttachments[1].renderTarget),
                                    XCTUnwrap(descriptor.colorAttachments[2].renderTarget),
                                    XCTUnwrap(descriptor.depthStencilAttachment.renderTarget)]
                XCTAssertEqual(backings.map(\.width), [54, 54, 54])
                XCTAssertEqual(backings.map(\.height), [46, 46, 46])
                XCTAssertEqual(backings.map(\.pixelFormat), [.rg16Float, .rgba8Unorm, .depth32Float_stencil8])
                if iteration == 0 { firstBackings = backings }
                else { XCTAssertTrue(zip(backings, firstBackings).allSatisfy { $0.0 === $0.1 }) }
                XCTAssertEqual(frame!.textureSnapshot.count, 1, "Attachments do not register sampled table entries")
                XCTAssertEqual(owner.rbDevice.texturePool.count, 0)
                pass.descriptor.value.colorAttachments[0].clearColor = iteration == 0
                    ? AnyColor(1, 0, 0, 1, colorSpace: SRGB.descriptor)
                    : AnyColor(0, 1, 0, 1, colorSpace: SRGB.descriptor)
                if iteration == 0 { pass.finish() }
            }
            try owner.rbDevice.withQueueContext {
                XCTAssertEqual(owner.rbDevice.texturePool.count, 3)
                XCTAssertEqual(owner.rbDevice.texturePool.bytes, firstBackings.reduce(0) {
                    $0 + ($1.isTransient ? 0 : $1.allocatedSize)
                })
                var node = owner.rbDevice.texturePool.first
                for usage in [UInt8(3), 5, 4] {
                    let resource = try XCTUnwrap(node?.owner?.resource)
                    XCTAssertEqual(resource.sharedUsage, usage)
                    XCTAssertEqual(resource.ownerCount, 1)
                    XCTAssertNil(resource.recyclingDevice)
                    XCTAssertEqual(resource.frameID, frameID)
                    XCTAssertEqual(resource.age, age)
                    XCTAssertEqual(resource.index, 0)
                    XCTAssertEqual(resource.canPurge, !resource.texture.isTransient)
                    node = node?.next
                }
                XCTAssertNil(node)
            }
        }
        weak let observedFrame = frame
        frame = nil
        XCTAssertNil(observedFrame)
        let completed = DispatchSemaphore(value: 0)
        commands.addCompletedHandler { _ in completed.signal() }
        XCTAssertNoThrow(try commands.commit())
        let finished = await Self.wait(completed, until: .now() + 30)
        XCTAssertTrue(finished)
        if !finished { _ = await Self.wait(completed, until: .distantFuture) }
        let actual = try readGraphicsRGBA8(target, device: context, clampsRGBToAlpha: false)
        XCTAssertEqual(actual, Array(repeating: [UInt8(0), 255, 0, 255], count: 54*46).flatMap { $0 })
        if let directory = ProcessInfo.processInfo.environment["VUI_SHARED_TEXTURE_POOL_CAPTURE_DIRECTORY"] {
            let root = URL(fileURLWithPath: directory)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try Data(actual).write(to: root.appendingPathComponent("auxiliary_passes.rgba"))
        }
    }

    func testSharedFreshPaddingAndSameFrameReuseKeepBorrowedRegistration() throws {
        let gpu = NoHeapDevice(context.device, features: context.device.features)
        let owner = RBDevice(device: gpu)
        let commands = try XCTUnwrap(gpu.makeCommandQueue(flags: .render)?.makeCommandBuffer())
        let frame = RBRenderFrame(device: owner.rbDevice, commandBuffer: commands)
        var allocation = try XCTUnwrap(frame.allocateTaskTexture(format: .rgba8Unorm,
            size: SIMD2(106, 97), mipLevels: 1, colorSpace: .sRGB, commandBuffer: commands)) as RBTexture.Owner?
        weak let resource = allocation?.resource
        let originalGPU = try XCTUnwrap(resource?.texture)
        XCTAssertEqual(originalGPU.width, 128)
        XCTAssertEqual(originalGPU.height, 128)
        try owner.rbDevice.withQueueContext {
            XCTAssertEqual(frame.textureID(resource), 1)
            XCTAssertEqual(frame.textureSnapshot[1] & 1, 0)
            XCTAssertEqual(resource?.ownerCount, 1)
            allocation = nil
            XCTAssertNil(resource?.recyclingDevice)
            XCTAssertEqual(resource?.ownerCount, 1)
            XCTAssertEqual(owner.rbDevice.texturePool.count, 1)
            XCTAssertEqual(frame.textureSnapshot[1] & 1, 0)
            let reused = try XCTUnwrap(owner.rbDevice.allocateSharedTexture(format: .rgba8Unorm,
                size: SIMD2(100, 90), mipLevels: 1, colorSpace: .linearSRGB, usage: 1,
                commandQueue: commands.commandQueue))
            XCTAssertTrue(reused.resource === resource)
            XCTAssertTrue(reused.resource.texture === originalGPU)
            XCTAssertEqual(reused.resource.colorSpace, .linearSRGB)
            XCTAssertEqual(frame.textureID(reused.resource), 1)
            XCTAssertEqual(frame.textureSnapshot.count, 2)
            XCTAssertEqual(frame.textureSnapshot[1] & 1, 0)
            XCTAssertEqual(owner.rbDevice.texturePool.count, 0)
        }
    }
    @MainActor
    func testPendingFramesReuseBorrowedTextureAndClearCompleteBacking() async throws {
        let gpu = NoHeapDevice(context.device, features: context.device.features)
        let owner = RBDevice(device: gpu)
        let optionalAttachments = gpu.features.contains(.transientAttachmentMemory) ? 3 : 1
        let queue = try XCTUnwrap(gpu.makeCommandQueue(flags: .render))
        let firstCommands = try XCTUnwrap(queue.makeCommandBuffer())
        let secondCommands = try XCTUnwrap(queue.makeCommandBuffer())
        let gate: GPUSemaphore
        let releaseGate: () -> Void
#if os(macOS)
        let metal = try XCTUnwrap(context.device as? MetalGraphicsDevice)
        let event = try XCTUnwrap(metal.device.makeSharedEvent())
        gate = MetalSemaphore(device: metal, event: event)
        releaseGate = { event.signaledValue = 1 }
#else
        let timeline = try XCTUnwrap(context.device.makeSemaphore() as? VulkanTimelineSemaphore)
        gate = timeline
        releaseGate = { timeline.signal(1) }
#endif
        var gateReleased = false
        defer { if !gateReleased { releaseGate() } }
        firstCommands.encodeWaitSemaphore(gate, value: 1)
        let resources = try XCTUnwrap(RenderDeviceResources.sharedInstance(
            commandQueue: queue, renderDevice: owner.rbDevice))
        let readback = try XCTUnwrap(gpu.makeBuffer(length: 12288,
            storageMode: .shared, cpuCacheMode: .defaultCache))
        let bytes = try XCTUnwrap(readback.contents())
        bytes.initializeMemory(as: UInt8.self, repeating: 0, count: 12288)
        bytes.advanced(by: 4096).initializeMemory(as: UInt8.self, repeating: 0xa5, count: 4096)
        readback.flush()
        var firstFrame: RBRenderFrame? = RBRenderFrame(device: owner.rbDevice, commandBuffer: firstCommands)
        weak let observedFirstFrame = firstFrame
        var allocation = try XCTUnwrap(firstFrame!.allocateTaskTexture(format: .rgba8Unorm,
            size: SIMD2(12, 12), mipLevels: 1, colorSpace: .sRGB,
            commandBuffer: firstCommands)) as RBTexture.Owner?
        weak let resource = allocation?.resource
        let originalGPU = try XCTUnwrap(resource?.texture)
        var task: RBRenderTaskTexture? = RBRenderTaskTexture(heap: .make(inlineCapacity: 256))
        task!.install(try XCTUnwrap(allocation))
        allocation = nil
        do {
            let pass = try XCTUnwrap(RBRenderPass(frame: firstFrame!, commandBuffer: firstCommands,
                backdrop: originalGPU, viewport: CGRect(x: 0, y: 0, width: 12, height: 12),
                deviceResources: resources, uploadBufferArena: RenderUploadBufferArena(frame: firstFrame!),
                initialState: .clear, colorSpace: .sRGB, backdropResource: resource))
            pass.descriptor.value.colorAttachments[0].clearColor = AnyColor(1, 0, 0, 1, colorSpace: SRGB.descriptor)
            XCTAssertEqual(resource?.ownerCount, 2)
            owner.rbDevice.withQueueContext { _ = firstFrame!.textureID(resource) }
            XCTAssertEqual(resource?.ownerCount, 2, "A borrowed registration adds no CPU owner")
            pass.finish()
        }
        XCTAssertEqual(resource?.ownerCount, 1)
        let firstTable = firstFrame!.textureSnapshot
        XCTAssertEqual(firstTable[1] & 1, 0)
        do {
            let copy = try XCTUnwrap(firstCommands.makeCopyCommandEncoder())
            copy.copy(from: originalGPU, sourceOffset: .init(layer: 0, level: 0, x: 0, y: 0, z: 0),
                      to: readback, destinationOffset: .init(offset: 0, imageWidth: 32, imageHeight: 32),
                      size: .init(width: 32, height: 32, depth: 1))
            copy.endEncoding()
        }
        task = nil
        XCTAssertEqual(owner.rbDevice.texturePool.count, 1 + optionalAttachments)
        XCTAssertNil(resource?.recyclingDevice)
        XCTAssertEqual(firstTable[1] & 1, 0)
        let firstComplete = DispatchSemaphore(value: 0)
        firstCommands.addCompletedHandler { _ in firstComplete.signal() }
        XCTAssertNoThrow(try firstCommands.commit())
        let pending = await Self.wait(firstComplete, until: .now() + 0.05)
        XCTAssertFalse(pending)
        owner.rbDevice.withQueueContext {
            var next = UInt32.max
            owner.rbDevice.pruneTextures(completed: firstFrame!.frameID &- 1,
                now: firstFrame!.age &+ 1000, nextCollection: &next)
            XCTAssertEqual(owner.rbDevice.texturePool.count, 1 + optionalAttachments)
            XCTAssertFalse(resource!.isVolatile)
        }
        var secondFrame: RBRenderFrame? = RBRenderFrame(device: owner.rbDevice, commandBuffer: secondCommands)
        weak let observedSecondFrame = secondFrame
        var reused = try XCTUnwrap(secondFrame!.allocateTaskTexture(format: .rgba8Unorm,
            size: SIMD2(12, 12), mipLevels: 1, colorSpace: .linearSRGB,
            commandBuffer: secondCommands)) as RBTexture.Owner?
        XCTAssertTrue(reused?.resource === resource)
        XCTAssertTrue(reused?.resource.texture === originalGPU)
        XCTAssertEqual(owner.rbDevice.texturePool.count, optionalAttachments)
        do {
            let pass = try XCTUnwrap(RBRenderPass(frame: secondFrame!, commandBuffer: secondCommands,
                backdrop: originalGPU, viewport: CGRect(x: 0, y: 0, width: 12, height: 12),
                deviceResources: resources, uploadBufferArena: RenderUploadBufferArena(frame: secondFrame!),
                initialState: .clear, colorSpace: .linearSRGB, backdropResource: resource))
            owner.rbDevice.withQueueContext { _ = secondFrame!.textureID(resource) }
            XCTAssertEqual(secondFrame!.textureSnapshot[1] & 1, 0)
            pass.finish()
            let copy = try XCTUnwrap(secondCommands.makeCopyCommandEncoder())
            copy.copy(from: originalGPU, sourceOffset: .init(layer: 0, level: 0, x: 0, y: 0, z: 0),
                      to: readback, destinationOffset: .init(offset: 4096, imageWidth: 32, imageHeight: 32),
                      size: .init(width: 32, height: 32, depth: 1))
            copy.endEncoding()
        }
        let frameID = secondFrame!.frameID
        let age = secondFrame!.age
        let secondComplete = DispatchSemaphore(value: 0)
        secondCommands.addCompletedHandler { _ in secondComplete.signal() }
        XCTAssertNoThrow(try secondCommands.commit())
        firstFrame = nil
        secondFrame = nil
        XCTAssertNil(observedFirstFrame)
        XCTAssertNil(observedSecondFrame)
        releaseGate()
        gateReleased = true
        for completion in [firstComplete, secondComplete] {
            let result = await Self.wait(completion, until: .now() + 30)
            XCTAssertTrue(result)
            if !result { _ = await Self.wait(completion, until: .distantFuture) }
        }
        let actual = Array(UnsafeRawBufferPointer(start: bytes, count: 12288))
        let expected = Array(repeating: [UInt8(255), 0, 0, 255], count: 1024).flatMap { $0 }
            + Array(repeating: UInt8(0), count: 8192)
        XCTAssertEqual(actual, expected, "Both Frames cover the complete 32-by-32 backing and preserve the zero sentinel")
        if let directory = ProcessInfo.processInfo.environment["VUI_SHARED_TEXTURE_POOL_CAPTURE_DIRECTORY"] {
            let root = URL(fileURLWithPath: directory)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try Data(actual).write(to: root.appendingPathComponent("pending_frame_reuse.rgba"))
        }
        owner.rbDevice.withQueueContext {
            reused = nil
            XCTAssertEqual(owner.rbDevice.texturePool.count, 1 + optionalAttachments)
            var next = UInt32.max
            owner.rbDevice.pruneTextures(completed: frameID, now: age &+ 1000, nextCollection: &next)
            XCTAssertEqual(owner.rbDevice.texturePool.count, 0)
        }
        XCTAssertNil(resource)
    }

    @MainActor
    func testCompletedPoolVolatilityRestoresActualTextureAndInitializesAllRGBA() async throws {
        let gpu = NoHeapDevice(context.device, features: context.device.features)
        let owner = RBDevice(device: gpu)
        let queue = try XCTUnwrap(gpu.makeCommandQueue(flags: .render))
        let resources = try XCTUnwrap(RenderDeviceResources.sharedInstance(
            commandQueue: queue, renderDevice: owner.rbDevice))
        let readback = try XCTUnwrap(gpu.makeBuffer(length: 32768,
            storageMode: .shared, cpuCacheMode: .defaultCache))
        var firstCommands = queue.makeCommandBuffer()
        weak var recording = firstCommands as AnyObject?
        var frame: RBRenderFrame? = RBRenderFrame(device: owner.rbDevice, commandBuffer: firstCommands)
        var allocation = try XCTUnwrap(frame!.allocateTaskTexture(format: .rgba8Unorm,
            size: SIMD2(240, 16), mipLevels: 1, colorSpace: .sRGB,
            commandBuffer: try XCTUnwrap(firstCommands))) as RBTexture.Owner?
        weak let resource = allocation?.resource
        let originalGPU = try XCTUnwrap(resource?.texture)
        let bytesAllocated = try XCTUnwrap(resource?.allocatedSize)
        XCTAssertTrue(resource!.canPurge)
        XCTAssertEqual(originalGPU.width, 256)
        XCTAssertEqual(originalGPU.height, 32)
        let frameID = frame!.frameID
        let age = frame!.age
        // A completed backend command may outlive the device wrapper.
        // Observe the recording lease without extending its lifetime.
        weak var residency: RBResource.RecordingResidency?
        owner.rbDevice.withQueueContext {
            _ = frame!.textureID(resource)
            residency = resource!.retainRecordingResidency()
        }
        XCTAssertNotNil(residency)
        do {
            let fill = try XCTUnwrap(firstCommands?.makeCopyCommandEncoder())
            fill.fill(buffer: readback, offset: 0, length: 32768, value: 0xa5)
            fill.endEncoding()
        }
        owner.rbDevice.withQueueContext { allocation = nil }
        frame = nil
        let completed = DispatchSemaphore(value: 0)
        firstCommands?.addCompletedHandler { _ in completed.signal() }
        XCTAssertNoThrow(try XCTUnwrap(firstCommands).commit())
        let didComplete = await Self.wait(completed, until: .now() + 30)
        XCTAssertTrue(didComplete)
        if !didComplete { _ = await Self.wait(completed, until: .distantFuture) }
        owner.rbDevice.withQueueContext {
            var next = UInt32.max
            owner.rbDevice.pruneTextures(completed: frameID, now: age &+ 2, nextCollection: &next)
            XCTAssertFalse(resource!.isVolatile)
        }
        firstCommands = nil
        let deadline = ContinuousClock.now + .seconds(5)
        while (recording != nil || residency != nil) && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(1))
        }
        XCTAssertNil(recording)
        XCTAssertNil(residency)
        try owner.rbDevice.withQueueContext {
            var next = UInt32.max
            owner.rbDevice.pruneTextures(completed: frameID, now: age &+ 2, nextCollection: &next)
            XCTAssertEqual(owner.rbDevice.texturePool.count, 1)
            XCTAssertEqual(owner.rbDevice.texturePool.bytes, Int(bytesAllocated))
            XCTAssertTrue(resource!.isVolatile)
            XCTAssertEqual(resource?.allocatedSize, bytesAllocated)
            let actualState = originalGPU.setPurgeableState(.keepCurrent)
            XCTAssertTrue([TexturePurgeableState.nonVolatile, .volatile, .empty].contains(actualState))
#if !os(macOS)
            XCTAssertEqual(actualState, .empty)
#endif
            allocation = try XCTUnwrap(owner.rbDevice.allocateSharedTexture(format: .rgba8Unorm,
                size: SIMD2(240, 16), mipLevels: 1, colorSpace: .linearSRGB, usage: 1,
                commandQueue: queue))
            XCTAssertTrue(allocation?.resource === resource)
            XCTAssertTrue(allocation?.resource.texture === originalGPU)
            XCTAssertEqual(allocation?.resource.allocatedSize, bytesAllocated)
            XCTAssertFalse(resource!.isVolatile)
            XCTAssertEqual(originalGPU.setPurgeableState(.keepCurrent), .nonVolatile)
        }
        let commands = try XCTUnwrap(queue.makeCommandBuffer())
        let restoredFrame = RBRenderFrame(device: owner.rbDevice, commandBuffer: commands)
        do {
            let pass = try XCTUnwrap(RBRenderPass(frame: restoredFrame, commandBuffer: commands,
                backdrop: originalGPU, viewport: CGRect(x: 0, y: 0, width: 240, height: 16),
                deviceResources: resources, uploadBufferArena: RenderUploadBufferArena(frame: restoredFrame),
                initialState: .clear, colorSpace: .linearSRGB, backdropResource: resource))
            pass.finish()
            let copy = try XCTUnwrap(commands.makeCopyCommandEncoder())
            copy.copy(from: originalGPU, sourceOffset: .init(layer: 0, level: 0, x: 0, y: 0, z: 0),
                      to: readback, destinationOffset: .init(offset: 0, imageWidth: 256, imageHeight: 32),
                      size: .init(width: 256, height: 32, depth: 1))
            copy.endEncoding()
        }
        let restored = DispatchSemaphore(value: 0)
        commands.addCompletedHandler { _ in restored.signal() }
        XCTAssertNoThrow(try commands.commit())
        let restoredComplete = await Self.wait(restored, until: .now() + 30)
        XCTAssertTrue(restoredComplete)
        if !restoredComplete { _ = await Self.wait(restored, until: .distantFuture) }
        let bytes = try XCTUnwrap(readback.contents())
        let actual = Array(UnsafeRawBufferPointer(start: bytes, count: 32768))
        XCTAssertEqual(actual, Array(repeating: UInt8(0), count: 32768))
        if let directory = ProcessInfo.processInfo.environment["VUI_SHARED_TEXTURE_POOL_CAPTURE_DIRECTORY"] {
            let root = URL(fileURLWithPath: directory)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try Data(actual).write(to: root.appendingPathComponent("restored_pool.rgba"))
        }
        owner.rbDevice.withQueueContext { allocation = nil }
    }

    func testPreparedImageOwnersSurviveCachePruningBeforeFrameRegistration() throws {
        for custom in [false, true] {
            let owner = RBDevice(device: context.device)
            let queue = try XCTUnwrap(context.renderQueue())
            let commands = try XCTUnwrap(queue.makeCommandBuffer())
            let resources = try XCTUnwrap(RenderDeviceResources.sharedInstance(commandQueue: queue,
                renderDevice: owner.rbDevice))
            var frame: RBRenderFrame? = RBRenderFrame(device: owner.rbDevice, commandBuffer: commands)
            var state: RBDisplayList.RenderState? = RBDisplayList.RenderState(frame: frame!)
            state!.params = RBRenderParams(frame: frame!, commandBuffer: commands,
                deviceResources: resources, uploadBufferArena: RenderUploadBufferArena(frame: frame!),
                format: .rgba8Unorm, size: SIMD2(8, 8))
            let source = try XCTUnwrap(context.device.makeTexture(descriptor: .init(
                textureType: .type2D, pixelFormat: .rgba8Unorm, width: 8, height: 8, usage: [.sampled])))
            let image = ImageTexture(source, colorSpace: .sRGB, metadataSource: .gpuTexture)
            let item = RBDisplayList.Item()
            if custom {
                let library = ShaderLibrary(data: Data([0]))
                let shader = Shader(function: library[dynamicMember: "uncompiled"], arguments: []).makeRBShader(in: nil)
                var argument = RBCustomShader.Value()
                argument.type = .image
                argument.count = 1
                argument.image = image
                let closure = RBCustomShader.Closure(function: shader.closure.function, arguments: [argument])
                state!.prepareCustomImages(closure, for: item)
            } else {
                let graphics = GraphicsImage(contents: .texture(image), scale: 1,
                    unrotatedPixelSize: CGSize(width: 8, height: 8))
                let paint = RBFill.Image(image: graphics, transform: .identity,
                    tint: SIMD4(repeating: 1), usesImageAlpha: false)
                XCTAssertTrue(state!.prepareImage(paint, receiving: .identity, for: item))
            }
            weak var resource: RBTexture?
            try owner.rbDevice.withQueueContext {
                let cache = try XCTUnwrap(owner.rbDevice.textureCache(source, colorSpace: .sRGB, create: false))
                resource = try XCTUnwrap(cache.resource)
                XCTAssertEqual(resource?.ownerCount, 2, "Cache and prepared storage each own a reference")
                XCTAssertEqual(frame!.textureSnapshot.count, 1)
                var next = UInt32.max
                XCTAssertTrue(cache.prune(completed: 0, recent: .max, expired: .max, nextCollection: &next))
                XCTAssertEqual(resource?.ownerCount, 1, "Prepared storage must not cross logical owner zero")
                if custom {
                    XCTAssertTrue(try state!.preparedCustomImages(for: item)[0].get().resource === resource)
                } else {
                    XCTAssertTrue(state!.preparedImage(for: item) === resource)
                }
                XCTAssertEqual(frame!.textureID(resource), 1)
                XCTAssertEqual(resource?.ownerCount, 2)
            }
            XCTAssertTrue(state!.finish())
            state = nil
            XCTAssertEqual(resource?.ownerCount, 1)
            frame = nil
            XCTAssertNil(resource)
            withExtendedLifetime(owner) {}
        }
    }

}
