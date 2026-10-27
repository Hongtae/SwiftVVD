import Foundation
@testable import VVD
import XCTest
@testable import VUI

private final class TextureRestoreFaultDevice: GraphicsDeviceFeatureMask, @unchecked Sendable {
    enum Mode: String, CaseIterable { case control, refuse, query }
    let mode: Mode
    private var target: ObjectIdentifier?
    private var armed = false
    private var pendingQuery = false
    private(set) var requests: [TexturePurgeableState] = []

    init(_ base: GraphicsDevice, mode: Mode) {
        self.mode = mode
        super.init(base, features: base.features)
    }

    func arm(_ texture: Texture) {
        target = ObjectIdentifier(Self.unwrappedTexture(texture))
        armed = true
    }

    override func setTexturePurgeableState(_ state: TexturePurgeableState,
                                          texture: Texture) -> TexturePurgeableState {
        if ObjectIdentifier(texture) == target {
            requests.append(state)
            if state == .nonVolatile && armed {
                armed = false
                pendingQuery = true
                if mode == .refuse { return texture.setPurgeableState(.keepCurrent) }
            } else if state == .keepCurrent && pendingQuery {
                pendingQuery = false
                if mode != .control { return .empty }
            }
        }
        return super.setTexturePurgeableState(state, texture: texture)
    }
}

final class RBTextureTests: XCTestCase {
    private var device: GraphicsDeviceContext!

    override func setUpWithError() throws {
        device = try makeGraphicsTestDeviceContext()
    }

    override func tearDown() async throws {
        device = nil
        // Let the backend service release its native Device before XCTest
        // unloads validation libraries at process exit.
        RBDevice.purgeSharedDevices()
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while await MainActor.run(body: { !detachedServiceTasks.isEmpty }),
              ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        let finished = await MainActor.run { detachedServiceTasks.isEmpty }
        XCTAssertTrue(finished)
    }

    private func texture() throws -> Texture {
        try XCTUnwrap(device.device.makeTexture(descriptor: .init(
            textureType: .type2D, pixelFormat: .rgba8Unorm,
            width: 1, height: 1, usage: [.sampled, .copyDestination])))
    }

    func testCopyTextureFastReturnsPreserveMipsSwizzleAndParentOwners() throws {
        final class MetadataTexture: Texture {
            let device: GraphicsDevice
            let width: Int
            let height: Int
            let depth = 1
            let mipmapCount: Int
            let arrayLength = 1
            let sampleCount = 1
            let type = TextureType.type2D
            let pixelFormat: PixelFormat
            let allocatedSize = 0
            let isTransient = false
            init(device: GraphicsDevice, size: SIMD2<Int32>, mips: Int, format: PixelFormat) {
                self.device = device
                width = Int(size.x)
                height = Int(size.y)
                mipmapCount = mips
                pixelFormat = format
            }
            func makeTextureView(pixelFormat: PixelFormat) -> Texture? {
                XCTFail("An existing owner return must not create a backend view")
                return nil
            }
        }
        let queue = try XCTUnwrap(device.renderQueue())
        let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(queue.makeCommandBuffer()))
        let owner = RBDevice(device: device.device)
        let frame = RBRenderFrame(device: owner.rbDevice)
        let params = try imageParams(frame: frame, commands: commands)
        let colors: [(RBColorSpace?, RBColorSpace?)] = [
            (nil, nil), (nil, .sRGB), (.sRGB, nil), (.sRGB, .sRGB),
            (.linearSRGB, .linearSRGB)]
        try owner.rbDevice.withQueueContext {
            for returnsParent in [false, true] {
                for (sourceColor, requestedColor) in returnsParent ? [(.sRGB, .linearSRGB)] : colors {
                    for size in [SIMD2<Int32>(16, 8), SIMD2(17, 9)] {
                        for mips in 1...4 {
                            for flags: UInt8 in [0, 1, 4, 5] {
                                if flags & 1 != 0 && mips < 2 { continue }
                                for swizzle: UInt8 in [0, 1, 7] {
                                    let parent = returnsParent ? RBTexture(texture: MetadataTexture(
                                        device: device.device, size: size, mips: mips,
                                        format: .rgba8Unorm_srgb), colorSpace: nil) : nil
                                    let source = RBTexture(texture: MetadataTexture(
                                        device: device.device, size: size, mips: mips,
                                        format: .rgba8Unorm), colorSpace: sourceColor,
                                        parent: parent, swizzle: swizzle)
                                    parent?.ownerContext = owner.rbDevice
                                    source.ownerContext = owner.rbDevice
                                    let held = RBTexture.Owner(source)
                                    let selected = parent ?? source
                                    let before = selected.ownerCount
                                    var result = frame.copyTexture(source,
                                        bounds: RBBounds(origin: .zero, size: size), colorSpace: requestedColor,
                                        flags: flags, reusable: nil, params: params)
                                    XCTAssertTrue(result?.resource === selected,
                                        "parent \(returnsParent), mips \(mips), flags \(flags), swizzle \(swizzle)")
                                    _ = try XCTUnwrap(result)
                                    XCTAssertEqual(selected.ownerCount, before + 1)
                                    XCTAssertEqual(source.colorSpace, sourceColor)
                                    XCTAssertEqual(source.swizzle, swizzle)
                                    XCTAssertEqual(source.texture.mipmapCount, mips)
                                    if returnsParent { XCTAssertNil(selected.colorSpace) }
                                    result = nil
                                    XCTAssertEqual(selected.ownerCount, before)
                                    withExtendedLifetime(held) {}
                                }
                            }
                        }
                    }
                }
            }
        }
        XCTAssertTrue(commands.descriptors.isEmpty)
        XCTAssertEqual(frame.textureSnapshot.count, 1,
            "Returning a retained owner does not register a Frame operand")
    }

    func testTextureAllocationMetadataPreservesTheReportedLowWord() {
        final class MetadataTexture: Texture {
            let allocatedSize: Int
            let isTransient: Bool
            let width = 1
            let height = 1
            let depth = 1
            let mipmapCount = 1
            let arrayLength = 1
            let sampleCount = 1
            let type = TextureType.type2D
            let pixelFormat = PixelFormat.rgba8Unorm
            var device: GraphicsDevice { fatalError("Metadata does not access a GPU") }
            init(bytes: Int, transient: Bool) {
                allocatedSize = bytes
                isTransient = transient
            }
            func makeTextureView(pixelFormat: PixelFormat) -> Texture? { nil }
        }
        for bytes in [0, 65_535, 131_072, Int(UInt32.max) + 7] {
            for transient in [false, true] {
                var stored: RBTexture? = RBTexture(texture: MetadataTexture(bytes: bytes, transient: transient))
                weak var observed = stored
                XCTAssertEqual(stored?.allocatedSize, transient ? 0 : UInt32(truncatingIfNeeded: bytes))
                stored = nil
                XCTAssertNil(observed, "Metadata preparation must not retain the initialized wrapper")
            }
        }
    }

    func testFrameAllocationTransfersEncodingAndIdentityThroughTaskAndFrameRetirement() throws {
        let owner = RBDevice(device: device.device)
        let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
        for encoding in [RBColorSpace.sRGB, .linearSRGB] {
            var frame: RBRenderFrame? = RBRenderFrame(device: owner.rbDevice)
            weak let observedFrame = frame
            weak var resource: RBTexture?
            do {
                var allocated = frame!.allocateTaskTexture(format: .rgba8Unorm,
                    size: SIMD2(8, 4), mipLevels: 1, colorSpace: encoding, commandBuffer: commands)
                XCTAssertNotNil(allocated)
                resource = allocated?.resource
                var task: RBRenderTaskTexture? = RBRenderTaskTexture(heap: .make(inlineCapacity: 256))
                weak let observedTask = task
                task!.install(try XCTUnwrap(allocated))
                XCTAssertTrue(task!.resource === allocated?.resource)
                XCTAssertTrue(task!.texture === allocated?.resource.texture)
                XCTAssertEqual(task!.resource?.colorSpace, encoding)
                XCTAssertEqual(allocated?.resource.frameID, 0, "Allocation alone does not register a Frame table entry")
                owner.rbDevice.queue.sync {
                    XCTAssertEqual(frame!.textureID(task!.resource), 1)
                }
                let state = RBRenderQueue.EncoderState(device: owner.rbDevice, textures: frame!.textureSnapshot)
                XCTAssertTrue(state.texture(at: 1) === allocated?.resource)
                task = nil
                XCTAssertNil(observedTask)
                allocated = nil
            }
            XCTAssertNotNil(resource, "The Frame table owns the same wrapper after the Task retires")
            XCTAssertEqual(resource?.colorSpace, encoding)
            frame = nil
            XCTAssertNil(observedFrame)
            XCTAssertNil(resource, "Allocation must not add an independent cache owner")
        }
        withExtendedLifetime(owner) {}
    }

    func testSameGPUHasIndependentLogicalTextureCachesAndFrameStamps() throws {
        let source = try texture()
        let owners = [RBDevice(device: device.device), RBDevice(device: device.device)]
        let frames = owners.map { RBRenderFrame(device: $0.rbDevice) }
        let resources = try owners.enumerated().map { index, owner in
            try owner.rbDevice.queue.sync {
                XCTAssertNil(owner.rbDevice.textureCache(source, create: false))
                let cache = try XCTUnwrap(owner.rbDevice.textureCache(source, create: true))
                XCTAssertTrue(cache === owner.rbDevice.textureCache(source, create: true))
                XCTAssertNil(cache.resource, "Source cache creation does not prepare a GPU resource")
                let resource = cache.prepare(source)
                XCTAssertTrue(cache.resource === resource)
                XCTAssertTrue(resource.texture === source)
                XCTAssertEqual(frames[index].textureID(nil), 0)
                XCTAssertEqual(frames[index].textureID(resource), 1)
                XCTAssertEqual(frames[index].textureID(resource), 1)
                XCTAssertEqual(frames[index].textureSnapshot.count, 2)
                XCTAssertEqual(frames[index].textureSnapshot[1] & 1, 1)
                return resource
            }
        }
        XCTAssertFalse(resources[0] === resources[1])
        XCTAssertEqual(resources.map(\.frameID), [1, 1])
        let next = RBRenderFrame(device: owners[0].rbDevice)
        owners[0].rbDevice.queue.sync {
            XCTAssertEqual(next.textureID(resources[0]), 1)
        }
        XCTAssertEqual(resources.map(\.frameID), [2, 1])
        withExtendedLifetime((owners, frames, next)) {}
    }

    func testTextureSnapshotKeepsItsPrefixAndFrameOwnsEntriesAfterCacheRemoval() throws {
        let owner = RBDevice(device: device.device)
        let source = try texture()
        let cache = RBTextureCache(source: source)
        _ = cache.prepare(source)
        weak var resource = cache.resource
        var frame: RBRenderFrame? = RBRenderFrame(device: owner.rbDevice)
        owner.rbDevice.queue.sync { XCTAssertEqual(frame!.textureID(cache.resource), 1) }
        let snapshot = frame!.textureSnapshot
        for _ in 0..<32 {
            let added = RBTexture(texture: try texture())
            owner.rbDevice.queue.sync { _ = frame!.textureID(added) }
        }
        XCTAssertEqual(snapshot.count, 2)
        XCTAssertEqual(frame!.textureSnapshot.count, 34)
        let state = RBRenderQueue.EncoderState(device: owner.rbDevice, textures: snapshot)
        XCTAssertNil(state.texture(at: 0))
        XCTAssertTrue(state.texture(at: 1) === resource)
        var next = UInt32.max
        XCTAssertTrue(cache.prune(completed: frame!.frameID, recent: frame!.age,
                                 expired: 0, nextCollection: &next))
        XCTAssertNil(cache.resource)
        XCTAssertNotNil(resource)
        XCTAssertTrue(state.texture(at: 1)?.texture === source)
        frame = nil
        XCTAssertNil(resource, "An unowned snapshot must not extend the Frame's resource ownership")
        withExtendedLifetime(owner) {}
    }

    func testPruningSeparatesCompletionFromRecentUseAndAllowsRepreparation() throws {
        let source = try texture()
        let cache = RBTextureCache(source: source)
        _ = cache.prepare(source)
        weak var resource = cache.resource
        cache.resource!.setFrameID(7, age: 1000)
        var next = UInt32.max
        XCTAssertFalse(cache.prune(completed: 6, recent: 2000, expired: 1500, nextCollection: &next))
        XCTAssertEqual(next, .max, "A still-busy entry does not schedule age-based retirement")
        XCTAssertFalse(cache.prune(completed: 7, recent: 990, expired: 420, nextCollection: &next))
        XCTAssertEqual(next, 10)
        XCTAssertNotNil(resource)
        XCTAssertTrue(cache.prune(completed: 7, recent: 1000, expired: 430, nextCollection: &next))
        XCTAssertNil(resource)
        XCTAssertTrue(cache.source === source)
        XCTAssertTrue(RBTextureCache(source: source).prepare(source).texture === source)
        let wrapped = RBTextureCache(source: source)
        _ = wrapped.prepare(source)
        wrapped.resource!.setFrameID(1, age: 1)
        next = .max
        XCTAssertFalse(wrapped.prune(completed: .max, recent: 200, expired: 100, nextCollection: &next))
        XCTAssertTrue(wrapped.prune(completed: 1, recent: 200, expired: 100, nextCollection: &next))
    }

    func testActualCompletionCollectsOnlyItsLogicalDevicePreparedEntries() throws {
        let source = try texture()
        let owners = [RBDevice(device: device.device), RBDevice(device: device.device)]
        for owner in owners {
            owner.rbDevice.queue.sync { _ = owner.rbDevice.textureCache(source, create: true)?.prepare(source) }
        }
        let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
        let frame = RBRenderFrame(device: owners[0].rbDevice, commandBuffer: commands)
        try XCTUnwrap(commands.makeCopyCommandEncoder()).endEncoding()
        let done = expectation(description: "actual command buffer completion")
        commands.addCompletedHandler { _ in done.fulfill() }
        XCTAssertNoThrow(try commands.commit())
        wait(for: [done], timeout: 10)
        owners[0].rbDevice.queue.sync {
            XCTAssertNil(owners[0].rbDevice.textureCache(source, create: false))
        }
        owners[1].rbDevice.queue.sync {
            XCTAssertNotNil(owners[1].rbDevice.textureCache(source, create: false))
        }
        withExtendedLifetime((owners, frame)) {}
    }

    func testAbandonedCommandBufferOwnsDeviceButNotWrapperOrFrame() throws {
        // Portable command buffers keep their handlers until disposal, also
        // when never submitted. A collection timer must not add another owner.
        var owner: RBDevice? = RBDevice(device: device.device)
        weak let logical = owner!.rbDevice
        weak let wrapper = owner
        var commands = device.renderQueue()?.makeCommandBuffer()
        XCTAssertNotNil(commands)
        var frame: RBRenderFrame? = RBRenderFrame(device: owner!.rbDevice, commandBuffer: commands)
        weak let observedFrame = frame
        frame = nil
        owner = nil
        XCTAssertNil(wrapper)
        XCTAssertNil(observedFrame)
        XCTAssertNotNil(logical)
        commands = nil
        XCTAssertNil(logical)
    }

    func testTimedCollectionRemovesCacheBeforeFrameReleasesItsTexture() throws {
        let owner = RBDevice(device: device.device)
        let source = try texture()
        let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
        var frame: RBRenderFrame? = RBRenderFrame(device: owner.rbDevice, commandBuffer: commands)
        try XCTUnwrap(commands.makeCopyCommandEncoder()).endEncoding()
        weak var resource: RBTexture?
        owner.rbDevice.queue.sync {
            let cache = owner.rbDevice.textureCache(source, create: true)!
            resource = cache.prepare(source)
            XCTAssertEqual(frame!.textureID(resource), 1)
        }
        let done = expectation(description: "GPU completion schedules collection")
        commands.addCompletedHandler { _ in done.fulfill() }
        XCTAssertNoThrow(try commands.commit())
        wait(for: [done], timeout: 10)
        let retired = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            owner.rbDevice.queue.sync { owner.rbDevice.textureCaches.isEmpty }
        }, object: nil)
        // This is a test timeout, not a latency guarantee of the collection API.
        wait(for: [retired], timeout: 5)
        XCTAssertNotNil(resource, "The owning Frame entry survives cache retirement")
        let state = RBRenderQueue.EncoderState(device: owner.rbDevice, textures: frame!.textureSnapshot)
        XCTAssertTrue(state.texture(at: 1)?.texture === source)
        frame = nil
        XCTAssertNil(resource)
        withExtendedLifetime(owner) {}
    }

    func testOlderCompletionDoesNotMoveLogicalDeviceBackwards() throws {
        let owner = RBDevice(device: device.device)
        let source = try texture()
        for completion: UInt32 in [2, 1, 2] {
            owner.rbDevice.queue.sync {
                let cache = owner.rbDevice.textureCache(source, create: true)!
                cache.prepare(source).setFrameID(2, age: 0)
            }
            owner.rbDevice.completeFrame(completion)
            owner.rbDevice.queue.sync { XCTAssertTrue(owner.rbDevice.textureCaches.isEmpty) }
        }
    }
}

extension RBTextureTests {
    func testSameLevelImageConversionPreservesViewBackingAndFrameParentOwner() throws {
        let queue = try XCTUnwrap(device.renderQueue())
        let source = try XCTUnwrap(device.device.makeTexture(descriptor: .init(
            textureType: .type2D, pixelFormat: .bgra8Unorm, width: 16, height: 16,
            usage: [.sampled, .copySource, .copyDestination, .pixelFormatView])))
        let stride = 256
        var padded = [UInt8](repeating: 0, count: stride * 16)
        var packed: [UInt8] = []
        for y in 0..<16 {
            for x in 0..<16 {
                let pixel = [UInt8((x * 19 + y * 5 + 47) % 256),
                             UInt8((x * 3 + y * 17 + 29) % 256),
                             UInt8((x * 13 + y * 7 + 11) % 256), 255]
                let offset = y * stride + x * 4
                padded.replaceSubrange(offset..<(offset + 4), with: pixel)
                packed += pixel
            }
        }
        let buffer = try XCTUnwrap(device.device.makeBuffer(length: padded.count,
            storageMode: .shared, cpuCacheMode: .writeCombined))
        let mapped = try XCTUnwrap(buffer.contents())
        padded.withUnsafeBytes { mapped.copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
        buffer.flush()
        let upload = try XCTUnwrap(queue.makeCommandBuffer())
        let encoder = try XCTUnwrap(upload.makeCopyCommandEncoder())
        encoder.copy(from: buffer,
            sourceOffset: BufferImageOrigin(offset: 0, imageWidth: stride / 4, imageHeight: 16),
            to: source, destinationOffset: TextureOrigin(layer: 0, level: 0, x: 0, y: 0, z: 0),
            size: TextureSize(width: 16, height: 16, depth: 1))
        encoder.endEncoding()
        let done = expectation(description: "Image conversion source upload")
        upload.addCompletedHandler { _ in done.fulfill() }
        XCTAssertNoThrow(try upload.commit())
        wait(for: [done], timeout: 10)

        let commands = try XCTUnwrap(queue.makeCommandBuffer())
        let size = CGSize(width: 24, height: 24)
        let context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
            viewport: CGRect(origin: .zero, size: size), contentOffset: .zero, contentScaleFactor: 1,
            resolution: size, commandBuffer: commands))
        context.clear(with: .clear)
        defer { context.finish() }
        let frame = context.drawingBackend.renderFrame
        let params = RBRenderParams(frame: frame, commandBuffer: commands,
            deviceResources: context.deviceResources, uploadBufferArena: context.uploadBufferArena,
            format: .rgba8Unorm, size: SIMD2(24, 24), colorSpace: .sRGB,
            workingColorSpace: .linearSRGB)
        let cache = RBTextureCache(source: source, device: frame.device, colorSpace: .sRGB)
        let image = RBFill.Image(image: GraphicsImage(texture: source, scale: 1),
            transform: .identity, tint: SIMD4(repeating: 1), usesImageAlpha: false)
        weak var observedView: RBTexture?
        weak var observedParent: RBResource?
        try frame.device.withQueueContext {
            let request = cache.makeParams(image, workingColor: params.workingColorSpace,
                                           receiving: .identity, conversion: 3)
            XCTAssertEqual(request, RBTextureCache.Params(color: .linearSRGB, flags: 40))
            let view = try XCTUnwrap(cache.prepare(source, request: request, params: params),
                "A same-level conversion must prepare a matching view instead of failing or returning the encoded source")
            observedView = view
            observedParent = view.parent
            XCTAssertFalse(view.texture === source)
            XCTAssertEqual(view.texture.pixelFormat, .bgra8Unorm_srgb)
            XCTAssertEqual(view.colorSpace, .linearSRGB)
            XCTAssertTrue((view.parent as? RBTexture)?.texture === source)
            XCTAssertEqual(view.usage, (view.parent as? RBTexture)?.usage)
            XCTAssertEqual(view.sharedUsage, nil)
            XCTAssertEqual(frame.textureID(view), 1)
            XCTAssertEqual(view.parent?.frameID, frame.frameID)
            let parent = try XCTUnwrap(view.parent)
            parent.setVolatile(true)
            let replacement = try XCTUnwrap(cache.prepare(source, request: request, params: params))
            XCTAssertFalse(replacement === view, "An alias must be discarded without restoring its volatile parent")
            XCTAssertTrue(replacement.parent === parent)
            XCTAssertFalse(parent.isVolatile, "The base entry restores its own resource before creating a new view")
            var next = UInt32.max
            XCTAssertTrue(cache.prune(completed: frame.frameID, recent: frame.age,
                                     expired: frame.age, nextCollection: &next))
            XCTAssertNil(cache.resource)
            XCTAssertGreaterThan(view.parent?.ownerCount ?? 0, 0)
        }
        let view = try XCTUnwrap(observedView)
        XCTAssertNotNil(observedParent, "The Frame-owned view must retain its parent after cache removal")
        let readback = try XCTUnwrap(device.makeCPUAccessible(texture: view.texture))
        let output = try XCTUnwrap(readback.contents())
        XCTAssertEqual(Array(UnsafeRawBufferPointer(start: output, count: packed.count)), packed,
                       "A format view changes sampling semantics without rewriting stored bytes")
        XCTAssertFalse(frame.hasInvalidResults)
        withExtendedLifetime((context, buffer, source)) {}
    }

    func testCustomImageRenderedConversionsUseOriginalInputsAndCacheSnapshot() throws {
        try checkCustomImageRenderedConversions(immediate: false)
    }

    func testImmediateCustomImageConversionPrecedesItsEncoderAndRegistersPreparedOwners() throws {
        try checkCustomImageRenderedConversions(immediate: true)
    }

    func testConstructedTextureLossReusesOwnerAndPreservesCompleteContents() throws {
        for dimension in [16, 128] {
            for sourceColor in [RBColorSpace.sRGB, .linearSRGB] {
                for discard in [false, true] {
                    try checkConstructedTextureReuse(dimension: dimension,
                        sourceColor: sourceColor, discard: discard)
                }
            }
        }
    }

    func testFailedTextureRestorationDropsCacheOwnerAndRepreparesFromSource() throws {
        for mode in TextureRestoreFaultDevice.Mode.allCases {
            for color in [RBColorSpace.sRGB, .linearSRGB] {
                try checkConstructedTextureReuse(dimension: 128, sourceColor: color,
                    discard: true, restoreMode: mode)
            }
        }
    }

    func testCopyTextureAdmitsOnlyReusableUsageAndPublishesColorBeforeDrawing() throws {
        let dimension = 16
        let stride = 256
        var sourceBytes = Data()
        for y in 0..<dimension {
            for x in 0..<dimension {
                for value in [(13*x + 7*y + 11) % 256,
                              (3*x + 17*y + 29) % 256,
                              (19*x + 5*y + 47) % 256, 255] {
                    withUnsafeBytes(of: UInt16(value * 257)) { sourceBytes.append(contentsOf: $0) }
                }
            }
        }
        let queue = try XCTUnwrap(device.renderQueue())
        let sourceGPU = try XCTUnwrap(device.device.makeTexture(descriptor: .init(
            textureType: .type2D, pixelFormat: .rgba16Unorm,
            width: dimension, height: dimension,
            usage: [.sampled, .copySource, .copyDestination])))
        let upload = try XCTUnwrap(queue.makeCommandBuffer())
        let staging = try XCTUnwrap(device.device.makeBuffer(length: stride * dimension,
            storageMode: .shared, cpuCacheMode: .writeCombined))
        let mapping = try XCTUnwrap(staging.contents())
        mapping.initializeMemory(as: UInt8.self, repeating: 0, count: staging.length)
        sourceBytes.withUnsafeBytes { bytes in
            for y in 0..<dimension {
                mapping.advanced(by: y * stride).copyMemory(
                    from: bytes.baseAddress!.advanced(by: y * dimension * 8), byteCount: dimension * 8)
            }
        }
        staging.flush()
        let encoder = try XCTUnwrap(upload.makeCopyCommandEncoder())
        encoder.copy(from: staging, sourceOffset: .init(offset: 0, imageWidth: stride / 8, imageHeight: dimension),
            to: sourceGPU, destinationOffset: .init(layer: 0, level: 0, x: 0, y: 0, z: 0),
            size: .init(width: dimension, height: dimension, depth: 1))
        encoder.endEncoding()
        let uploaded = expectation(description: "Reusable input source upload")
        upload.addCompletedHandler { _ in uploaded.fulfill() }
        XCTAssertNoThrow(try upload.commit())
        wait(for: [uploaded], timeout: 10)

        let owner = RBDevice(device: device.device)
        let source = RBTexture(texture: sourceGPU, colorSpace: .sRGB)
        source.ownerContext = owner.rbDevice
        let sourceOwner = RBTexture.Owner(source)
        for usage: UInt8 in [0, 1] {
            for requested: RBColorSpace? in [nil, .linearSRGB] {
                let label = "usage-\(usage)-\(requested == nil ? "absent" : "linear")"
                let oldColor: RBColorSpace = requested == nil ? .linearSRGB : .sRGB
                let gpu = try XCTUnwrap(device.device.makeTexture(descriptor: .init(
                    textureType: .type2D, pixelFormat: .rgba16Unorm,
                    width: dimension, height: dimension, usage: [.renderTarget, .sampled, .copySource])))
                let candidate = RBTexture(texture: gpu, colorSpace: oldColor, usage: usage)
                candidate.ownerContext = owner.rbDevice
                let held = RBTexture.Owner(candidate)
                let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(queue.makeCommandBuffer()))
                let frame = RBRenderFrame(device: owner.rbDevice, commandBuffer: commands)
                let params = try imageParams(frame: frame, commands: commands)
                var result: RBTexture.Owner? = try owner.rbDevice.withQueueContext {
                    try XCTUnwrap(frame.copyTexture(source,
                        bounds: .init(origin: .zero, size: SIMD2(16, 16)), colorSpace: requested,
                        flags: 2, reusable: held, params: params), label)
                }
                weak var observed = result!.resource
                XCTAssertEqual(result!.resource === candidate, usage == 1, label)
                XCTAssertEqual(result!.resource.texture === gpu, usage == 1, label)
                XCTAssertEqual(result!.resource.colorSpace, requested ?? source.colorSpace, label)
                XCTAssertEqual(result!.resource.usage, 1, label)
                XCTAssertEqual(candidate.colorSpace, usage == 1 ? requested ?? source.colorSpace : oldColor, label)
                XCTAssertEqual(candidate.ownerCount, usage == 1 ? 2 : 1,
                    "The returned owner is independent of the caller's candidate owner: \(label)")
                XCTAssertEqual(commands.descriptors.count, 1, label)
                let readback = try XCTUnwrap(device.device.makeBuffer(length: stride * dimension,
                    storageMode: .shared, cpuCacheMode: .defaultCache))
                let memory = try XCTUnwrap(readback.contents())
                memory.initializeMemory(as: UInt8.self, repeating: 0, count: readback.length)
                readback.flush()
                let copy = try XCTUnwrap(commands.makeCopyCommandEncoder())
                copy.copy(from: result!.resource.texture, sourceOffset: .init(layer: 0, level: 0, x: 0, y: 0, z: 0),
                    to: readback, destinationOffset: .init(offset: 0, imageWidth: stride / 8, imageHeight: dimension),
                    size: .init(width: dimension, height: dimension, depth: 1))
                copy.endEncoding()
                let done = expectation(description: "Reusable receiver \(label)")
                commands.addCompletedHandler { _ in done.fulfill() }
                XCTAssertNoThrow(try commands.commit())
                wait(for: [done], timeout: 10)
                var expected = Data()
                var actual = Data()
                sourceBytes.withUnsafeBytes { bytes in
                    for i in 0..<(dimension * dimension * 4) {
                        let sample = Float16(Float(bytes.loadUnaligned(fromByteOffset: i * 2, as: UInt16.self)) / 65535)
                        let value = requested == nil || i % 4 == 3 ? sample
                            : RBColorTransferTables.shared.transfer(sample, linear: true)
                        withUnsafeBytes(of: UInt16((Double(value) * 65535).rounded(.toNearestOrEven))) {
                            expected.append(contentsOf: $0)
                        }
                    }
                }
                let bytes = UnsafeRawBufferPointer(start: memory, count: readback.length)
                for y in 0..<dimension {
                    actual.append(contentsOf: bytes[(y * stride)..<(y * stride + dimension * 8)])
                    XCTAssertTrue(bytes[(y * stride + dimension * 8)..<((y + 1) * stride)].allSatisfy { $0 == 0 }, label)
                }
                XCTAssertTrue(actual == expected, "Every prepared pixel uses the published output color: \(label)")
                XCTAssertFalse(frame.hasInvalidResults, label)
                result = nil
                XCTAssertEqual(candidate.ownerCount, 1, label)
                XCTAssertEqual(observed === candidate, usage == 1, label)
                if let path = ProcessInfo.processInfo.environment["VUI_TEXTURE_REUSABLE_EXPORT"] {
                    let root = URL(fileURLWithPath: path, isDirectory: true).appendingPathComponent(label)
                    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                    try sourceBytes.write(to: root.appendingPathComponent("source.bin"))
                    try expected.write(to: root.appendingPathComponent("expected.bin"))
                    try actual.write(to: root.appendingPathComponent("actual.bin"))
                }
                withExtendedLifetime((held, params, frame)) {}
            }
        }
        withExtendedLifetime((sourceOwner, staging, upload, owner)) {}
    }

    private func checkConstructedTextureReuse(dimension: Int, sourceColor: RBColorSpace,
                                              discard: Bool,
                                              restoreMode: TextureRestoreFaultDevice.Mode? = nil) throws {
        let real = self.device!
        let fault = restoreMode.map { TextureRestoreFaultDevice(real.device, mode: $0) }
        let graphics = fault.map { GraphicsDeviceContext(device: $0) } ?? real
        let failedRestoration = restoreMode.map { $0 != .control } ?? false
        let queue = try XCTUnwrap(graphics.renderQueue())
        let requestedColor: RBColorSpace = sourceColor == .sRGB ? .linearSRGB : .sRGB
        let action = restoreMode?.rawValue ?? (discard ? "discard" : "control")
        let label = "\(dimension)-\(sourceColor.rawValue)-\(action)"
        let stride = (dimension * 8 + 255) & ~255
        var sourceBytes = Data()
        var expected = Data()
        for y in 0..<dimension {
            for x in 0..<dimension {
                let components = [(13*x + 7*y + 11) % 256,
                                  (3*x + 17*y + 29) % 256,
                                  (19*x + 5*y + 47) % 256, 255]
                for (channel, value) in components.enumerated() {
                    withUnsafeBytes(of: UInt16(value * 257)) { sourceBytes.append(contentsOf: $0) }
                    let converted: Float16 = channel == 3 ? 1 : RBColorTransferTables.shared.transfer(
                        Float16(Float(value) / 255), linear: requestedColor == .linearSRGB)
                    let stored = UInt16((Double(converted) * 65535).rounded(.toNearestOrEven))
                    withUnsafeBytes(of: stored) { expected.append(contentsOf: $0) }
                }
            }
        }
        let source = try XCTUnwrap(graphics.device.makeTexture(descriptor: .init(
            textureType: .type2D, pixelFormat: .rgba16Unorm,
            width: dimension, height: dimension,
            usage: [.sampled, .copySource, .copyDestination])))
        let upload = try XCTUnwrap(queue.makeCommandBuffer())
        let staging = try XCTUnwrap(graphics.device.makeBuffer(length: stride * dimension,
            storageMode: .shared, cpuCacheMode: .writeCombined))
        let mapped = try XCTUnwrap(staging.contents())
        mapped.initializeMemory(as: UInt8.self, repeating: 0, count: staging.length)
        sourceBytes.withUnsafeBytes { bytes in
            for y in 0..<dimension {
                mapped.advanced(by: y * stride).copyMemory(
                    from: bytes.baseAddress!.advanced(by: y * dimension * 8), byteCount: dimension * 8)
            }
        }
        staging.flush()
        let encoder = try XCTUnwrap(upload.makeCopyCommandEncoder())
        encoder.copy(from: staging, sourceOffset: .init(offset: 0, imageWidth: stride / 8, imageHeight: dimension),
            to: source, destinationOffset: .init(layer: 0, level: 0, x: 0, y: 0, z: 0),
            size: .init(width: dimension, height: dimension, depth: 1))
        encoder.endEncoding()
        let uploaded = expectation(description: "Reuse source \(label)")
        upload.addCompletedHandler { _ in uploaded.fulfill() }
        XCTAssertNoThrow(try upload.commit())
        wait(for: [uploaded], timeout: 10)

        let owner = RBDevice(device: graphics.device)
        let cache = RBTextureCache(source: source, device: owner.rbDevice, colorSpace: sourceColor)
        let request = RBTextureCache.Params(color: requestedColor, flags: 8)
        weak var constructed: RBTexture?
        weak var backing: (any Texture)?
        weak var replacement: RBTexture?
        weak var replacementGPU: (any Texture)?
        var lostContents = false
        var copies: [Int] = []
        var frames: [RBRenderFrame] = []
        var outputs: [Data] = []

        func render(_ phase: Int) throws -> RBRenderFrame {
            let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(queue.makeCommandBuffer()))
            let frame = RBRenderFrame(device: owner.rbDevice, commandBuffer: commands)
            let params = try imageParams(frame: frame, commands: commands)
            let prepared = try owner.rbDevice.withQueueContext {
                let texture = try XCTUnwrap(cache.prepare(source, request: request, params: params), label)
                if phase == 0 {
                    constructed = texture
                    backing = texture.texture
                } else if phase >= 2 && failedRestoration {
                    if phase == 2 {
                        XCTAssertFalse(texture === constructed, label)
                        XCTAssertFalse(GraphicsDeviceFeatureMask.unwrappedTexture(texture.texture) ===
                            GraphicsDeviceFeatureMask.unwrappedTexture(try XCTUnwrap(backing)), label)
                        replacement = texture
                        replacementGPU = texture.texture
                    } else {
                        XCTAssertTrue(texture === replacement, label)
                        XCTAssertTrue(texture.texture === replacementGPU, label)
                    }
                } else {
                    XCTAssertTrue(texture === constructed, label)
                    XCTAssertTrue(texture.texture === backing, label)
                }
                XCTAssertEqual(texture.colorSpace, requestedColor, label)
                XCTAssertEqual(texture.usage, 1, label)
                XCTAssertEqual(texture.swizzle, 0, label)
                XCTAssertEqual(texture.texture.mipmapCount, 1, label)
                XCTAssertNil(texture.parent, label)
                XCTAssertNil(texture.sharedUsage, label)
                XCTAssertFalse(texture.isView, label)
                XCTAssertFalse(texture.isVolatile, label)
                XCTAssertNotEqual(frame.textureID(texture), 0, label)
                return texture
            }
            let count = phase == 0 || phase == 2 && lostContents ? 1 : 0
            XCTAssertEqual(commands.descriptors.count, count, label)
            copies.append(commands.descriptors.count)
            let readback = try XCTUnwrap(graphics.device.makeBuffer(length: stride * dimension,
                storageMode: .shared, cpuCacheMode: .defaultCache))
            let memory = try XCTUnwrap(readback.contents())
            memory.initializeMemory(as: UInt8.self, repeating: 0, count: readback.length)
            readback.flush()
            let copy = try XCTUnwrap(commands.makeCopyCommandEncoder())
            copy.copy(from: prepared.texture, sourceOffset: .init(layer: 0, level: 0, x: 0, y: 0, z: 0),
                to: readback, destinationOffset: .init(offset: 0, imageWidth: stride / 8, imageHeight: dimension),
                size: .init(width: dimension, height: dimension, depth: 1))
            copy.endEncoding()
            let done = expectation(description: "Reuse \(label) phase \(phase)")
            commands.addCompletedHandler { _ in done.fulfill() }
            XCTAssertNoThrow(try commands.commit())
            wait(for: [done], timeout: 10)
            let bytes = UnsafeRawBufferPointer(start: memory, count: readback.length)
            var packed = Data()
            for y in 0..<dimension {
                packed.append(contentsOf: bytes[(y * stride)..<(y * stride + dimension * 8)])
                XCTAssertTrue(bytes[(y * stride + dimension * 8)..<((y + 1) * stride)].allSatisfy { $0 == 0 }, label)
            }
            XCTAssertEqual(packed, expected, "Whole prepared allocation: \(label) phase \(phase)")
            outputs.append(packed)
            XCTAssertFalse(frame.hasInvalidResults, label)
            return frame
        }

        frames.append(try render(0))
        frames.append(try render(1))
        if discard {
            try owner.rbDevice.withQueueContext {
                let texture = try XCTUnwrap(constructed)
                XCTAssertEqual(texture.setVolatile(true), 1, label)
                _ = texture.texture.setPurgeableState(.empty)
                lostContents = texture.texture.setPurgeableState(.keepCurrent) == .empty
                XCTAssertTrue(texture.isVolatile, label)
                if let fault {
                    XCTAssertTrue(lostContents, "The controlled restore input requires actual empty storage: \(label)")
                    fault.arm(texture.texture)
                }
            }
        }
        frames.append(try render(2))
        frames.append(try render(3))
        if let fault { XCTAssertEqual(fault.requests, [.nonVolatile, .keepCurrent], label) }
        if failedRestoration {
            XCTAssertTrue(constructed?.isVolatile == true, label)
            XCTAssertEqual(constructed?.ownerCount, 2, "Only the two old Frames retain the rejected resource: \(label)")
            XCTAssertEqual(replacement?.ownerCount, 3, "A fresh cache owner and two new Frames retain the replacement: \(label)")
        } else {
            XCTAssertEqual(constructed?.ownerCount, 5, "One cache and four independent Frame owners: \(label)")
        }
        let completed = try XCTUnwrap(frames.last).frameID

        func prune() {
            owner.rbDevice.withQueueContext {
                var next = UInt32.max
                XCTAssertTrue(cache.prune(completed: completed,
                    recent: .max, expired: .max, nextCollection: &next), label)
                XCTAssertEqual(next, .max, label)
            }
        }
        if sourceColor == .sRGB {
            prune()
            XCTAssertEqual(constructed?.ownerCount, failedRestoration ? 2 : 4,
                "Frame owners survive cache pruning: \(label)")
            if failedRestoration { XCTAssertEqual(replacement?.ownerCount, 2, label) }
            frames.removeAll()
        } else {
            frames.removeAll()
            if failedRestoration {
                XCTAssertNil(constructed, label)
                XCTAssertEqual(replacement?.ownerCount, 1, label)
            } else {
                XCTAssertEqual(constructed?.ownerCount, 1, "Cache owner survives Frame retirement: \(label)")
            }
            prune()
        }
        XCTAssertNil(constructed, "The logical wrapper retires after its last independent owner: \(label)")
        XCTAssertNil(replacement, label)

        let export = restoreMode == nil ? "VUI_TEXTURE_REUSE_EXPORT" : "VUI_TEXTURE_RESTORE_EXPORT"
        if let path = ProcessInfo.processInfo.environment[export] {
            let root = URL(fileURLWithPath: path, isDirectory: true).appendingPathComponent(label)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try sourceBytes.write(to: root.appendingPathComponent("source.bin"))
            try expected.write(to: root.appendingPathComponent("expected.bin"))
            for (phase, bytes) in outputs.enumerated() {
                try bytes.write(to: root.appendingPathComponent("\(phase).bin"))
            }
            let report: [String: Any] = ["dimension": dimension, "sourceColor": sourceColor.rawValue,
                "discard": discard, "lostContents": lostContents, "copies": copies,
                "cacheFirst": sourceColor == .sRGB, "wrapperRetired": constructed == nil,
                "mode": restoreMode?.rawValue ?? "none", "failedRestoration": failedRestoration,
                "replacementRetired": replacement == nil,
                "restoreRequests": fault?.requests.map { $0 == .nonVolatile ? "restore" : "query" } ?? []]
            try JSONSerialization.data(withJSONObject: report, options: [.sortedKeys, .prettyPrinted])
                .write(to: root.appendingPathComponent("report.json"))
        }
        withExtendedLifetime((owner, source, staging, upload, cache, graphics)) {}
    }

    private func checkCustomImageRenderedConversions(immediate: Bool) throws {
        let queue = try XCTUnwrap(device.renderQueue())
        let formats: [PixelFormat] = [.rgba16Unorm, .rgba16Float, .rgba32Float]
        for format in formats {
            let profiles = format == .rgba16Unorm ? 2 : 3
            for profile in 0..<profiles {
                let label = "\(format) profile \(profile)"
                let bytesPerPixel = format == .rgba32Float ? 16 : 8
                var sourceBytes = Data()
                var expected = Data()
                func append<T>(_ value: T, to bytes: inout Data) {
                    withUnsafeBytes(of: value) { bytes.append(contentsOf: $0) }
                }
                let alpha8 = [0, 1, 2, 16, 64, 128, 192, 255]
                let alpha16: [UInt16] = [0, 1, 0x1418, 0x1419, 0x141a, 0x3800, 0x3c00, 0x4000]
                for i in 0..<256 {
                    let x = i % 16, y = i / 16
                    let raw = [(13 * x + 7 * y + 11) % 256,
                               (3 * x + 17 * y + 29) % 256,
                               (19 * x + 5 * y + 47) % 256]
                    let alpha: Float = profile == 0 ? 1 : profile == 1 ? Float(alpha8[i % 8]) / 255
                        : Float(Float16(bitPattern: alpha16[i % 8]))
                    var rgba = raw.map { Float($0) / 255 * alpha } + [alpha]
                    if profile == 2 {
                        rgba = raw.map { (Float($0) / 255 * 2 - 0.25) * alpha } + [alpha]
                        if alpha == 0 { rgba = [0.125, -0.25, 1, 0] }
                    }
                    var sampled: [Float16] = []
                    for value in rgba {
                        if format == .rgba16Unorm {
                            let stored = UInt16((value * 65535).rounded())
                            append(stored, to: &sourceBytes)
                            sampled.append(Float16(Float(stored) / 65535))
                        } else if format == .rgba16Float {
                            let stored = Float16(value)
                            append(stored.bitPattern, to: &sourceBytes)
                            sampled.append(stored)
                        } else {
                            append(value, to: &sourceBytes)
                            let nearest = Float16(value)
                            sampled.append(abs(Float(nearest)) > abs(value)
                                ? Float16(bitPattern: nearest.bitPattern - 1) : nearest)
                        }
                    }
                    let a = sampled[3] > Float16(bitPattern: 0x1419) ? sampled[3] : 0
                    let rgb = sampled.prefix(3).map { value -> Float in
                        let straight = a == 0 ? Float16(0) : Float16(Float(value) / Float(a))
                        let transferred = RBColorTransferTables.shared.transfer(straight, linear: format == .rgba16Unorm)
                        let product = Float(transferred) * Float(a)
                        return format == .rgba32Float ? product : Float(Float16(product))
                    }
                    for value in rgb + [Float(a)] {
                        if format == .rgba16Unorm {
                            append(UInt16((Double(min(max(value, 0), 1)) * 65535).rounded(.toNearestOrEven)), to: &expected)
                        } else if format == .rgba16Float {
                            append(Float16(value).bitPattern, to: &expected)
                        } else { append(value, to: &expected) }
                    }
                }
                let source = try XCTUnwrap(device.device.makeTexture(descriptor: .init(
                    textureType: .type2D, pixelFormat: format, width: 16, height: 16,
                    usage: [.sampled, .copySource, .copyDestination, .pixelFormatView])))
                func encodeUpload(_ bytes: Data, commands: CommandBuffer) throws {
                    let buffer = try XCTUnwrap(device.device.makeBuffer(length: 256 * 16,
                        storageMode: .shared, cpuCacheMode: .writeCombined))
                    let memory = try XCTUnwrap(buffer.contents())
                    memory.initializeMemory(as: UInt8.self, repeating: 0, count: buffer.length)
                    bytes.withUnsafeBytes { bytes in
                        for y in 0..<16 {
                            memory.advanced(by: y * 256).copyMemory(from: bytes.baseAddress!.advanced(by: y * 16 * bytesPerPixel),
                                                                 byteCount: 16 * bytesPerPixel)
                        }
                    }
                    buffer.flush()
                    let encoder = try XCTUnwrap(commands.makeCopyCommandEncoder())
                    encoder.copy(from: buffer, sourceOffset: .init(offset: 0, imageWidth: 256 / bytesPerPixel, imageHeight: 16),
                        to: source, destinationOffset: .init(layer: 0, level: 0, x: 0, y: 0, z: 0),
                        size: .init(width: 16, height: 16, depth: 1))
                    encoder.endEncoding()
                }
                let upload = try XCTUnwrap(queue.makeCommandBuffer())
                try encodeUpload(sourceBytes, commands: upload)
                let uploaded = expectation(description: "Upload \(label)")
                upload.addCompletedHandler { _ in uploaded.fulfill() }
                XCTAssertNoThrow(try upload.commit())
                wait(for: [uploaded], timeout: 10)
                let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(queue.makeCommandBuffer()))
                var activeEncoders = 0
                commands.onCreateRenderEncoder = {
                    XCTAssertEqual(activeEncoders, 0, "Preparation must precede its consuming encoder: \(label)")
                    activeEncoders += 1
                }
                commands.onEndRenderEncoding = { activeEncoders -= 1 }
                let workingColor: RBColorSpace = format == .rgba16Unorm ? .linearSRGB : .sRGB
                let targets = try XCTUnwrap(RenderTargetSet(device: device.device,
                    resolution: CGSize(width: 16, height: 16), colorFormat: .rgba8Unorm,
                    colorSpace: workingColor))
                let context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                    viewport: CGRect(x: 0, y: 0, width: 16, height: 16), contentOffset: .zero, contentScaleFactor: 1,
                    renderTargets: targets, commandBuffer: commands))
                context.clear(with: .clear)
                let frame = context.drawingBackend.renderFrame
                let params = RBRenderParams(frame: frame, commandBuffer: commands, deviceResources: context.deviceResources,
                    uploadBufferArena: context.uploadBufferArena, format: .rgba8Unorm, size: SIMD2(16, 16),
                    workingColorSpace: workingColor)
                let bundleName = Bundle.module.bundleURL.lastPathComponent
                    .replacingOccurrences(of: "VUITests", with: "VUI")
                let bundle = try XCTUnwrap(Bundle(url: Bundle.module.bundleURL.deletingLastPathComponent()
                    .appendingPathComponent(bundleName)))
                let url = try XCTUnwrap(bundle.url(forResource: "custom_image.frag", withExtension: "spv",
                                                  subdirectory: "SPIRV"))
                let shader = Shader(function: ShaderFunction(library: ShaderLibrary(url: url), name: "custom_image"),
                                    arguments: []).makeRBShader(in: nil)
                var argument = RBCustomShader.Value()
                argument.type = .image
                argument.count = 1
                argument.image = ImageTexture(source)
                let closure = RBCustomShader.Closure(function: shader.closure.function, arguments: [argument])
                func prepare() throws -> RBTexture.Owner {
                    if immediate {
                        return try XCTUnwrap(context.drawingBackend.prepareCustomImages(closure).first).get()
                    }
                    return try frame.device.withQueueContext { try XCTUnwrap(closure.prepare(params).first).get() }
                }
                let prepared = try prepare()
                XCTAssertEqual(prepared.resource.texture.pixelFormat, format, label)
                XCTAssertEqual(prepared.resource.colorSpace, params.workingColorSpace, label)
                XCTAssertEqual(prepared.resource.usage, 1, label)
                XCTAssertNil(prepared.resource.parent, label)
                XCTAssertNil(prepared.resource.sharedUsage, label)
                XCTAssertFalse(prepared.resource.isView, label)
                if immediate {
                    let pass = try XCTUnwrap(context.beginRenderPass(enableStencil: false, enableMSAA: false))
                    let vertices = [(-1 as Float, -1 as Float), (-1, 1), (1, -1), (1, -1), (-1, 1), (1, 1)]
                        .map { _Vertex(position: $0, texcoord: (($0.0 + 1) * 0.5, (1 - $0.1) * 0.5), color: (1, 1, 1, 1)) }
                    let result = context.drawingBackend.encodeCustomShaderCommand(renderPass: pass, closure: closure,
                        preparedImages: [.success(prepared)], options: [], usage: .shapeStyle,
                        boundingRect: context.viewport, sourceTexture: nil, stencil: .ignore,
                        vertices: vertices, blendState: .opaque)
                    XCTAssertEqual(result, .encoded, label)
                    pass.end()
                    let state = RBRenderQueue.EncoderState(device: frame.device, textures: frame.textureSnapshot)
                    XCTAssertNotEqual(prepared.resource.index, 0, label)
                    XCTAssertTrue(state.texture(at: prepared.resource.index) === prepared.resource, label)
                }
                XCTAssertEqual(activeEncoders, 0, label)
                // Observe GPU contents before completion can make unused cache
                // entries volatile. An explicit CPU owner does not pin pixels.
                func capture(_ texture: Texture) throws -> GPUBuffer {
                    let buffer = try XCTUnwrap(device.device.makeBuffer(length: 256 * 16,
                        storageMode: .shared, cpuCacheMode: .defaultCache))
                    try XCTUnwrap(buffer.contents()).initializeMemory(as: UInt8.self, repeating: 0, count: buffer.length)
                    buffer.flush()
                    let encoder = try XCTUnwrap(commands.makeCopyCommandEncoder())
                    encoder.copy(from: texture, sourceOffset: .init(layer: 0, level: 0, x: 0, y: 0, z: 0),
                        to: buffer, destinationOffset: .init(offset: 0, imageWidth: 256 / bytesPerPixel, imageHeight: 16),
                        size: .init(width: 16, height: 16, depth: 1))
                    encoder.endEncoding()
                    return buffer
                }
                let first = try capture(prepared.resource.texture)
                try encodeUpload(Data(repeating: 0, count: sourceBytes.count), commands: commands)
                let repeated = try prepare()
                XCTAssertTrue(repeated.resource === prepared.resource, label)
                let second = try capture(repeated.resource.texture)
                let sourceControl = try capture(source)
                context.finish()
                let completed = expectation(description: "Convert \(label)")
                commands.addCompletedHandler { _ in completed.fulfill() }
                XCTAssertNoThrow(try commands.commit())
                wait(for: [completed], timeout: 10)
                func pixels(_ buffer: GPUBuffer) throws -> Data {
                    let bytes = UnsafeRawBufferPointer(start: try XCTUnwrap(buffer.contents()), count: buffer.length)
                    var result = Data()
                    for y in 0..<16 {
                        result.append(contentsOf: bytes[(y * 256)..<(y * 256 + 16 * bytesPerPixel)])
                        XCTAssertTrue(bytes[(y * 256 + 16 * bytesPerPixel)..<((y + 1) * 256)].allSatisfy { $0 == 0 }, label)
                    }
                    return result
                }
                let actual = try pixels(first)
                if let path = ProcessInfo.processInfo.environment["VUI_TEXTURE_COPY_EXPORT"] {
                    let directory = URL(fileURLWithPath: path, isDirectory: true)
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    let prefix = immediate ? "immediate-" : ""
                    try actual.write(to: directory.appendingPathComponent("\(prefix)\(format)-\(profile)-actual.bin"))
                    try expected.write(to: directory.appendingPathComponent("\(prefix)\(format)-\(profile)-expected.bin"))
                    try sourceBytes.write(to: directory.appendingPathComponent("\(prefix)\(format)-\(profile)-source.bin"))
                }
                XCTAssertEqual(actual, expected, label)
                XCTAssertEqual(try pixels(second), expected, "A rendered conversion keeps its cached contents: \(label)")
                XCTAssertEqual(try pixels(sourceControl), Data(repeating: 0, count: sourceBytes.count), label)
                XCTAssertFalse(frame.hasInvalidResults, label)
                withExtendedLifetime((context, closure, source, prepared, repeated)) {}
            }
        }
    }

    private func prepareImage(_ image: ImageTexture, custom: Bool,
                              frame: RBRenderFrame) throws -> RBTexture.Owner {
        let commands = try XCTUnwrap(frame.commandBuffer)
        let params = try imageParams(frame: frame, commands: commands)
        return try frame.device.withQueueContext {
            if custom {
                let library = ShaderLibrary(data: Data([0]))
                let shader = Shader(function: library[dynamicMember: "uncompiled"],
                                    arguments: []).makeRBShader(in: nil)
                var argument = RBCustomShader.Value()
                argument.type = .image
                argument.count = 1
                argument.image = image
                let closure = RBCustomShader.Closure(function: shader.closure.function,
                                                      arguments: [argument])
                return try XCTUnwrap(closure.prepare(params).first).get()
            }
            let graphics = GraphicsImage(contents: .texture(image), scale: 1,
                                         unrotatedPixelSize: image.pixelSize)
            let paint = RBFill.Image(image: graphics, transform: .identity,
                                     tint: SIMD4(repeating: 1), usesImageAlpha: false)
            return try XCTUnwrap(paint.prepare(in: frame))
        }
    }

    private func imageParams(frame: RBRenderFrame, commands: CommandBuffer) throws -> RBRenderParams {
        let resources = try XCTUnwrap(RenderDeviceResources.sharedInstance(
            commandQueue: commands.commandQueue, renderDevice: frame.device))
        return RBRenderParams(frame: frame, commandBuffer: commands, deviceResources: resources,
            uploadBufferArena: RenderUploadBufferArena(frame: frame), format: .rgba8Unorm, size: SIMD2(1, 1))
    }

    func testBitmapHeadersHaveDistinctCachesFromTheirSharedBacking() throws {
        for custom in [false, true] {
            let owner = RBDevice(device: device.device)
            let source = try texture()
            let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
            let frame = RBRenderFrame(device: owner.rbDevice, commandBuffer: commands)
            let first = ImageTexture(source, sourceKind: .bitmap)
            let second = ImageTexture(source, sourceKind: .bitmap)
            let supplied = ImageTexture(source, sourceKind: .gpuTexture)
            let suppliedAgain = ImageTexture(source, sourceKind: .gpuTexture)
            let a = try prepareImage(first, custom: custom, frame: frame)
            let repeated = try prepareImage(first, custom: custom, frame: frame)
            let b = try prepareImage(second, custom: custom, frame: frame)
            let gpu = try prepareImage(supplied, custom: custom, frame: frame)
            let gpuAgain = try prepareImage(suppliedAgain, custom: custom, frame: frame)
            XCTAssertTrue(a.resource === repeated.resource)
            XCTAssertFalse(a.resource === b.resource,
                           "Distinct bitmap headers do not share a source cache")
            XCTAssertFalse(a.resource === gpu.resource,
                           "Bitmap source identity is separate from its prepared GPU backing")
            XCTAssertTrue(gpu.resource === gpuAgain.resource,
                          "Supplied GPU sources use the original GPU object's identity")
            owner.rbDevice.withQueueContext {
                XCTAssertEqual(owner.rbDevice.textureCaches.count, 3)
            }
            for prepared in [a, repeated, b, gpu, gpuAgain] {
                XCTAssertTrue(prepared.resource.texture === source)
            }
            withExtendedLifetime((owner, frame, first, second, supplied, suppliedAgain)) {}
        }
    }

    func testBitmapHeaderRetirementPrunesCacheWhilePreparedOwnerSurvives() throws {
        for custom in [false, true] {
            let owner = RBDevice(device: device.device)
            let source = try texture()
            let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
            let frame = RBRenderFrame(device: owner.rbDevice, commandBuffer: commands)
            var header: ImageTexture? = ImageTexture(source, sourceKind: .bitmap)
            weak var observedHeader = header
            let prepared = try prepareImage(try XCTUnwrap(header), custom: custom, frame: frame)
            try owner.rbDevice.withQueueContext {
                let cache = try XCTUnwrap(owner.rbDevice.textureCaches.values.first)
                XCTAssertTrue(cache.source === header)
                prepared.resource.setFrameID(7, age: 1000)
                header = nil
                XCTAssertNil(observedHeader, "The prepared entry does not own the source header")
                var next = UInt32.max
                XCTAssertTrue(cache.prune(completed: 7, recent: 500, expired: 100,
                                          nextCollection: &next))
                XCTAssertNil(cache.resource)
                XCTAssertEqual(prepared.resource.ownerCount, 1,
                               "Prepared storage keeps its independent owner after cache removal")
                XCTAssertTrue(prepared.resource.texture === source)
                XCTAssertEqual(next, .max)
            }
            withExtendedLifetime((owner, frame, source, prepared)) {}
        }
    }

    func testImageSourceAdmissionPreservesMissingCommandsAndForeignDeviceFailure() throws {
        let source = try texture()
        let foreign = GraphicsDeviceFeatureMask(device.device, features: device.device.features)
        let commands = foreign.wrapping(try XCTUnwrap(device.renderQueue()?.makeCommandBuffer()))
        for hasCommands in [false, true] {
            let owner = RBDevice(device: hasCommands ? foreign : nil)
            let frame = RBRenderFrame(device: owner.rbDevice,
                                      commandBuffer: hasCommands ? commands : nil)
            for kind in [ImageTexture.SourceKind.bitmap, .gpuTexture] {
                let image = ImageTexture(source, sourceKind: kind)
                let graphics = GraphicsImage(contents: .texture(image), scale: 1,
                                             unrotatedPixelSize: image.pixelSize)
                let paint = RBFill.Image(image: graphics, transform: .identity,
                                         tint: SIMD4(repeating: 1), usesImageAlpha: false)
                let library = ShaderLibrary(data: Data([0]))
                let shader = Shader(function: library[dynamicMember: "uncompiled"],
                                    arguments: []).makeRBShader(in: nil)
                var argument = RBCustomShader.Value()
                argument.type = .image
                argument.count = 1
                argument.image = image
                let closure = RBCustomShader.Closure(function: shader.closure.function,
                                                      arguments: [argument])
                try owner.rbDevice.withQueueContext {
                    XCTAssertNil(paint.prepare(in: frame))
                    // Custom preparation requires RenderParams with commands;
                    // only the legacy ordinary receiver accepts a missing one.
                    if hasCommands {
                        let params = try imageParams(frame: frame, commands: commands)
                        let result = closure.prepare(params)
                        XCTAssertEqual(result.count, 1)
                        XCTAssertThrowsError(try result[0].get())
                    }
                    XCTAssertFalse(frame.hasInvalidResults,
                                   "An image preparation failure does not invalidate the parent Frame")
                    if !hasCommands { XCTAssertTrue(owner.rbDevice.textureCaches.isEmpty) }
                }
            }
            withExtendedLifetime((owner, frame)) {}
        }
    }

    private final class AllocationDevice: GraphicsDeviceFeatureMask, @unchecked Sendable {
        var failHeap = false
        var textureFailures: [Int: Int] = [:]
        var attempts: [Int] = []
        var creations = 0
        var onStandalone: (() -> Void)?

        override func makeTexture(descriptor: TextureDescriptor) -> Texture? {
            onStandalone?()
            return super.makeTexture(descriptor: descriptor)
        }

        override func makeTextureHeap(size: Int, requirements: TextureHeapRequirements) -> TextureHeap? {
            if failHeap { return nil }
            guard let base = super.makeTextureHeap(size: size, requirements: requirements) else { return nil }
            defer { creations += 1 }
            return Heap(base: base, owner: self, identifier: creations)
        }

        private final class Heap: TextureHeap, @unchecked Sendable {
            let base: TextureHeap
            unowned let owner: AllocationDevice
            let identifier: Int
            var device: GraphicsDevice { owner }
            var size: Int { base.size }
            var usedSize: Int { base.usedSize }
            init(base: TextureHeap, owner: AllocationDevice, identifier: Int) {
                self.base = base
                self.owner = owner
                self.identifier = identifier
            }
            func setPurgeableState(_ state: TextureHeapPurgeableState) -> TextureHeapPurgeableState {
                base.setPurgeableState(state)
            }
            func makeTexture(requirements: TextureHeapRequirements) -> Texture? {
                owner.attempts.append(identifier)
                if let count = owner.textureFailures[identifier], count > 0 {
                    owner.textureFailures[identifier] = count - 1
                    return nil
                }
                return base.makeTexture(requirements: requirements)
            }
        }
    }

    func testHeapParentRetiresAfterFrameAndReusesTheSameHeap() throws {
        let owner = RBDevice(device: device.device)
        let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
        var frame: RBRenderFrame? = RBRenderFrame(device: owner.rbDevice)
        var texture = try XCTUnwrap(frame!.allocateTaskTexture(format: .rgba8Unorm,
            size: SIMD2(8, 4), mipLevels: 1, colorSpace: .linearSRGB, commandBuffer: commands)) as RBTexture.Owner?
        weak var heap = texture?.resource.parent as? RBResourceHeap
        XCTAssertNotNil(heap)
        XCTAssertEqual(heap?.ownerCount, 2)
        XCTAssertTrue(heap?.recyclingDevice === owner.rbDevice)
        owner.rbDevice.withQueueContext { _ = frame!.textureID(texture?.resource) }
        XCTAssertEqual(heap?.frameID, frame!.frameID)
        XCTAssertEqual(heap?.age, frame!.age)
        var task: RBRenderTaskTexture? = RBRenderTaskTexture(heap: .make(inlineCapacity: 256))
        task!.install(texture!)
        XCTAssertFalse(texture!.resource.texture.isAliasable)
        task = nil
        XCTAssertTrue(texture!.resource.texture.isAliasable)
        frame = nil
        XCTAssertEqual(heap?.ownerCount, 1, "The retained Texture parent outlives the Frame owner")
        XCTAssertEqual(owner.rbDevice.heapPool.count, 0)
        texture = nil
        XCTAssertNotNil(heap)
        XCTAssertEqual(heap?.ownerCount, 1)
        XCTAssertNil(heap?.recyclingDevice)
        XCTAssertEqual(owner.rbDevice.heapPool.count, 1)
        let next = RBRenderFrame(device: owner.rbDevice)
        let reused = try XCTUnwrap(next.allocateTaskTexture(format: .rgba8Unorm,
            size: SIMD2(8, 4), mipLevels: 1, colorSpace: .sRGB, commandBuffer: commands))
        XCTAssertTrue(reused.resource.parent === heap)
        XCTAssertEqual(reused.resource.colorSpace, .sRGB)
        XCTAssertEqual(owner.rbDevice.heapPool.count, 0)
        XCTAssertEqual(heap?.ownerCount, 2)
        withExtendedLifetime(owner) {}
    }

    func testFailedHeapTextureReturnsTemporaryOwnerBeforeFallback() throws {
        let proxy = AllocationDevice(device.device, features: device.device.features)
        let owner = RBDevice(device: proxy)
        let commands = try XCTUnwrap(proxy.makeCommandQueue(flags: .render)?.makeCommandBuffer())
        let frame = RBRenderFrame(device: owner.rbDevice)
        owner.rbDevice.withQueueContext {
            proxy.textureFailures[0] = 1
            proxy.onStandalone = {
                XCTAssertEqual(owner.rbDevice.heapPool.count, 1)
                XCTAssertEqual(owner.rbDevice.heapPool.first?.owner?.resource.ownerCount, 1)
                XCTAssertNil(owner.rbDevice.heapPool.first?.owner?.resource.recyclingDevice)
            }
        }
        defer { proxy.onStandalone = nil }
        let fallback = try XCTUnwrap(frame.allocateTaskTexture(format: .rgba8Unorm,
            size: SIMD2(8, 4), mipLevels: 1, colorSpace: .sRGB, commandBuffer: commands))
        XCTAssertNil(fallback.resource.parent)
        XCTAssertEqual(proxy.creations, 1)
        XCTAssertEqual(proxy.attempts, [0])
        proxy.onStandalone = nil
        let retry = try XCTUnwrap(frame.allocateTaskTexture(format: .rgba8Unorm,
            size: SIMD2(8, 4), mipLevels: 1, colorSpace: .sRGB, commandBuffer: commands))
        XCTAssertNotNil(retry.resource.parent)
        XCTAssertEqual(proxy.creations, 1, "Fallback must not strand the temporary Heap")
        XCTAssertEqual(proxy.attempts, [0, 0])
        withExtendedLifetime(owner) {}
    }

    func testNilHeapFallsThroughWithoutPublishingAnOwner() throws {
        let proxy = AllocationDevice(device.device, features: device.device.features)
        let owner = RBDevice(device: proxy)
        let commands = try XCTUnwrap(proxy.makeCommandQueue(flags: .render)?.makeCommandBuffer())
        let frame = RBRenderFrame(device: owner.rbDevice)
        owner.rbDevice.withQueueContext { proxy.failHeap = true }
        let result = try XCTUnwrap(frame.allocateTaskTexture(format: .rgba8Unorm,
            size: SIMD2(8, 4), mipLevels: 1, colorSpace: .linearSRGB, commandBuffer: commands))
        XCTAssertNil(result.resource.parent)
        XCTAssertEqual(result.resource.colorSpace, .linearSRGB)
        XCTAssertEqual(owner.rbDevice.heapPool.count, 0)
        XCTAssertEqual(proxy.creations, 0)
        XCTAssertTrue(proxy.attempts.isEmpty)
        withExtendedLifetime(owner) {}
    }

    func testFrameTriesTheNextCandidateAfterNullableAllocation() throws {
        let proxy = AllocationDevice(device.device, features: device.device.features)
        let owner = RBDevice(device: proxy)
        let commands = try XCTUnwrap(proxy.makeCommandQueue(flags: .render)?.makeCommandBuffer())
        let frame = RBRenderFrame(device: owner.rbDevice)
        func allocate() throws -> RBTexture.Owner {
            try XCTUnwrap(frame.allocateTaskTexture(format: .rgba8Unorm, size: SIMD2(8, 4),
                mipLevels: 1, colorSpace: .sRGB, commandBuffer: commands))
        }
        let first = try allocate()
        first.resource.makeAliasable()
        proxy.textureFailures[0] = 1
        let second = try allocate()
        second.resource.makeAliasable()
        XCTAssertFalse(first.resource.parent === second.resource.parent)
        XCTAssertEqual(proxy.creations, 2)
        proxy.attempts.removeAll()
        proxy.textureFailures[0] = 1
        let third = try allocate()
        XCTAssertTrue(third.resource.parent === second.resource.parent)
        XCTAssertEqual(proxy.attempts, [0, 1])
        XCTAssertEqual(proxy.creations, 2)
        withExtendedLifetime(owner) {}
    }

    func testHeapPoolSelectionAndCompletedPrefixCollection() throws {
        let owner = RBDevice(device: device.device)
        try owner.rbDevice.withQueueContext {
            let descriptor = try XCTUnwrap(RBTexture.makeTaskDescriptor(format: .rgba8Unorm,
                size: SIMD2(8, 4), mipLevels: 1))
            let requirements = try XCTUnwrap(device.device.textureHeapRequirements(descriptor: descriptor))
            let quantum = (requirements.size + 65_535) & ~65_535
            func append(_ size: Int, frame: UInt32, age: UInt32) throws -> RBResourceHeap {
                let gpu = try XCTUnwrap(device.device.makeTextureHeap(size: size, requirements: requirements))
                let heap = RBResourceHeap(heap: gpu)
                heap.setFrameID(frame, age: age)
                owner.rbDevice.heapPool.append(.init(heap))
                return heap
            }
            let older = try append(quantum * 2, frame: 1, age: 100)
            let newer = try append(quantum * 2, frame: 2, age: 101)
            _ = try append(quantum * 3, frame: 3, age: 102)
            var selected = try XCTUnwrap(owner.rbDevice.allocateSharedHeap(requirements: requirements)) as RBResourceHeap.Owner?
            XCTAssertTrue(selected?.resource === newer, "Equal sizes keep the newer candidate; twice the request is eligible")
            selected = nil
            let exact = try append(quantum, frame: 4, age: 103)
            selected = try XCTUnwrap(owner.rbDevice.allocateSharedHeap(requirements: requirements))
            XCTAssertTrue(selected?.resource === exact)
            selected = nil
            XCTAssertEqual(older.age, 100, "Returning to the pool does not refresh age")
            owner.rbDevice.heapPool.removeAll()

            _ = try append(quantum, frame: 10, age: 100)
            let incomplete = try append(quantum, frame: 12, age: 1999)
            let behind = try append(quantum, frame: 11, age: 100)
            var next = UInt32.max
            owner.rbDevice.pruneHeaps(completed: 10, now: 2000, nextCollection: &next)
            XCTAssertEqual(owner.rbDevice.heapPool.count, 2)
            XCTAssertTrue(owner.rbDevice.heapPool.first?.owner?.resource === incomplete)
            XCTAssertFalse(behind.isVolatile, "An incomplete prefix blocks both collection passes")
            owner.rbDevice.pruneHeaps(completed: 12, now: 2000, nextCollection: &next)
            XCTAssertEqual(next, 1)
            XCTAssertFalse(incomplete.isVolatile)
            XCTAssertTrue(behind.isVolatile)
            selected = try XCTUnwrap(owner.rbDevice.allocateSharedHeap(requirements: requirements))
            XCTAssertTrue(selected?.resource === behind)
            XCTAssertFalse(behind.isVolatile)
            XCTAssertEqual(behind.heap.setPurgeableState(.keepCurrent), .nonVolatile)
            selected = nil
            owner.rbDevice.heapPool.removeAll()
        }
    }

    func testInlineAndSpilledHeapOwnerVectorsRetireInOrder() {
        final class Token {
            let release: () -> Void
            init(_ release: @escaping () -> Void) { self.release = release }
            deinit { release() }
        }
        for count in [3, 9, 33] {
            var released: [Int] = []
            var owners = RBVector<8, Token>()
            for index in 0..<count { owners.append(Token { released.append(index) }) }
            XCTAssertTrue(released.isEmpty)
            owners.removeAll()
            XCTAssertEqual(released, Array(0..<count))
            XCTAssertEqual(owners.count, 0)
            owners.append(Token { released.append(count) })
            owners.removeAll()
            XCTAssertEqual(released, Array(0...count))
        }
    }

    func testHeapCandidatePartitionOrderKeepsOriginalPairIdentities() {
        var small = RBVector<32, RBHeapCandidate>()
        small.append(.init(index: 0, capacity: 131_072))
        small.append(.init(index: 1, capacity: 131_072))
        small.append(.init(index: 2, capacity: 47_104))
        RBHeapCandidate.sort(&small)
        XCTAssertEqual((0..<small.count).map { small[$0].index }, [2, 0, 1])
        var partitioned = RBVector<32, RBHeapCandidate>()
        for i in 0..<24 { partitioned.append(.init(index: UInt32(i), capacity: UInt32((17 * i) % 13))) }
        RBHeapCandidate.sort(&partitioned)
        let ordered = (0..<partitioned.count).map { partitioned[$0] }
        XCTAssertEqual(ordered.filter { $0.capacity == 1 }.map(\.index), [23, 10])
        XCTAssertEqual(ordered.map(\.capacity), ordered.map(\.capacity).sorted())
        XCTAssertEqual(ordered.map(\.index).sorted(), Array(0..<24))
    }
}
