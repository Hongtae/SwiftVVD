import Foundation
import Dispatch
@testable import VVD
import XCTest
@testable import VUI

private final class BitmapRestoreDevice: GraphicsDeviceFeatureMask, @unchecked Sendable {
    enum Mode: String, CaseIterable { case control, refuse, query }
    let mode: Mode
    private var target: ObjectIdentifier?
    private var armed = false
    private var pending = false
    private(set) var requests: [BufferPurgeableState] = []

    init(_ base: GraphicsDevice, mode: Mode) {
        self.mode = mode
        super.init(base, features: base.features)
    }

    func arm(_ buffer: GPUBuffer) {
        target = ObjectIdentifier(Self.unwrappedBuffer(buffer))
        armed = true
    }

    override func setBufferPurgeableState(_ state: BufferPurgeableState,
                                         buffer: GPUBuffer) -> BufferPurgeableState {
        if ObjectIdentifier(buffer) == target {
            requests.append(state)
            if state == .nonVolatile && armed {
                armed = false
                pending = true
                if mode == .refuse { return buffer.setPurgeableState(.keepCurrent) }
            } else if state == .keepCurrent && pending {
                pending = false
                if mode != .control { return .empty }
            }
        }
        return super.setBufferPurgeableState(state, buffer: buffer)
    }
}

private final class ParentlessBitmapDevice: GraphicsDeviceFeatureMask, @unchecked Sendable {
    let mode: BitmapRestoreDevice.Mode
    let persistent: Bool
    private(set) var bufferRequests = 0
    private(set) var requests: [TexturePurgeableState] = []
    private var target: ObjectIdentifier?
    private var armed = false
    private var pending = false

    init(_ base: GraphicsDevice, mode: BitmapRestoreDevice.Mode, persistent: Bool) {
        self.mode = mode
        self.persistent = persistent
        super.init(base, features: base.features)
    }

    override func makeTextureBuffer(pixelFormat: PixelFormat, width: Int, height: Int) -> TextureBuffer? {
        if width == 128 && height == 128 {
            bufferRequests += 1
            if persistent || bufferRequests == 1 { return nil }
        }
        return super.makeTextureBuffer(pixelFormat: pixelFormat, width: width, height: height)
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
                pending = true
                if mode == .refuse { return texture.setPurgeableState(.keepCurrent) }
            } else if state == .keepCurrent && pending {
                pending = false
                if mode != .control { return .empty }
            }
        }
        return super.setTexturePurgeableState(state, texture: texture)
    }
}

private final class BitmapCollectionDevice: GraphicsDeviceFeatureMask, @unchecked Sendable {
    var frame: RBRenderFrame?
    private var armed = true
    let collected = DispatchSemaphore(value: 0)
    private(set) var observedFrameOwner = false

    override func didSetTextures(_ textures: [Texture?], binding: Int) {
        guard armed, textures.contains(where: { $0?.width == 128 && $0?.height == 128 }),
              let frame else { return }
        armed = false
        frame.device.queue.async {
            let frame = self.frame!
            // Observe the table that a queued collector sees. Do not actually
            // purge an unregistered source and turn the old failure into a trap.
            let state = RBRenderQueue.EncoderState(device: frame.device, textures: frame.textureSnapshot)
            self.observedFrameOwner = (1..<frame.textureSnapshot.count).contains { index in
                guard let texture = state.texture(at: UInt32(index)) else { return false }
                return texture.usage == 0 && texture.parent is RBBuffer &&
                    texture.frameID == frame.frameID && texture.parent?.frameID == frame.frameID
            }
            self.collected.signal()
        }
        // An encoder running in the Device scope delays queued collection until
        // registration. Outside that scope the collector exposes the old gap.
        _ = collected.wait(timeout: .now() + .milliseconds(100))
    }
}

final class RBBitmapRestoreTests: XCTestCase {
    private var existingServices: Set<UUID> = []

    override func setUp() async throws {
        existingServices = await MainActor.run { Set(detachedServiceTasks.keys) }
    }

    override func tearDown() async throws {
        let existingServices = self.existingServices
        RBDevice.purgeSharedDevices()
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while await MainActor.run(body: { !Set(detachedServiceTasks.keys).subtracting(existingServices).isEmpty }),
              ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        let finished = await MainActor.run { Set(detachedServiceTasks.keys).subtracting(existingServices).isEmpty }
        XCTAssertTrue(finished)
    }

    func testBitmapParentRestorationReloadsSourceAndTransfersReusableOwners() throws {
        let real = try makeGraphicsTestDeviceContext()
        for mode in BitmapRestoreDevice.Mode.allCases {
            for color in [RBColorSpace.sRGB, .linearSRGB] {
                for size in [SIMD2(128, 128)] {
                    try check(real: real, mode: mode, color: color, size: size)
                }
            }
        }
    }

    func testQueuedCollectionObservesPreparedBitmapFrameOwners() throws {
        let real = try makeGraphicsTestDeviceContext()
        for recorded in [false, true] {
            let fault = BitmapCollectionDevice(real.device, features: real.device.features)
            let graphics = GraphicsDeviceContext(device: fault)
            let commands = try XCTUnwrap(graphics.renderQueue()?.makeCommandBuffer())
            let context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                viewport: CGRect(x: 0, y: 0, width: 128, height: 128), contentOffset: .zero,
                contentScaleFactor: 1, resolution: CGSize(width: 128, height: 128), commandBuffer: commands))
            fault.frame = context.drawingBackend.renderFrame
            defer { fault.frame = nil }
            let bitmap = VVD.Image(width: 128, height: 128, pixelFormat: .rgb8,
                                   data: Data(repeating: 31, count: 128*128*3))
            let header = ImageTexture(bitmap: bitmap, colorSpace: .sRGB)
            let image = GraphicsContext.ResolvedImage(resolved: GraphicsImage(contents: .texture(header),
                scale: 1, unrotatedPixelSize: CGSize(width: 128, height: 128)), baseline: 0)
            context.clear(with: .clear)
            if recorded {
                var recording = context.recordingContext(size: CGSize(width: 128, height: 128))
                recording.draw(image, in: CGRect(x: 0, y: 0, width: 128, height: 128))
                recording.recording!.moveContents().draw(in: context)
            } else {
                context.draw(image, in: CGRect(x: 0, y: 0, width: 128, height: 128))
            }
            context.finish()
            // The first wait may already consume the signal on the old path.
            fault.frame!.device.queue.sync {}
            XCTAssertTrue(fault.observedFrameOwner,
                "Collection must observe registration after bitmap preparation/binding: recorded=\(recorded)")
            let done = expectation(description: "Queued bitmap collection")
            commands.addCompletedHandler { _ in done.fulfill() }
            XCTAssertNoThrow(try commands.commit())
            wait(for: [done], timeout: 10)
            XCTAssertFalse(fault.frame!.hasInvalidResults)
            withExtendedLifetime((context, header, bitmap, graphics)) {}
        }
    }

    func testParentlessBitmapLossReloadsOriginalSourceWithoutReusingFallbackStorage() throws {
        let real = try makeGraphicsTestDeviceContext()
        for persistent in [false, true] {
            for mode in BitmapRestoreDevice.Mode.allCases {
                for color in [RBColorSpace.sRGB, .linearSRGB] {
                    try checkParentless(real: real, mode: mode, color: color, persistent: persistent)
                }
            }
        }
    }

    private func checkParentless(real: GraphicsDeviceContext, mode: BitmapRestoreDevice.Mode,
                                 color: RBColorSpace, persistent: Bool) throws {
        let fault = ParentlessBitmapDevice(real.device, mode: mode, persistent: persistent)
        let graphics = GraphicsDeviceContext(device: fault)
        let queue = try XCTUnwrap(graphics.renderQueue())
        let owner = RBDevice(device: fault)
        let label = "\(persistent ? "persistent" : "once")-\(color.rawValue)-\(mode.rawValue)"
        var source = Data()
        var expected = Data()
        for y in 0..<128 {
            for x in 0..<128 {
                let pixel = [UInt8((13*x+7*y+11)%256), UInt8((3*x+17*y+29)%256),
                             UInt8((19*x+5*y+47)%256)]
                source.append(contentsOf: pixel)
                expected.append(contentsOf: [pixel[2], pixel[1], pixel[0], 255])
            }
        }
        let bitmap = VVD.Image(width: 128, height: 128, pixelFormat: .rgb8, data: source)
        let header = ImageTexture(bitmap: bitmap, colorSpace: .sRGB)
        let cache = RBTextureCache(source: header, device: owner.rbDevice)
        let request = RBTextureCache.Params(color: color, flags: 8)
        weak var old: RBTexture?
        weak var replacement: RBTexture?
        var frames: [RBRenderFrame] = []
        var outputs: [Data] = []
        for phase in 0..<4 {
            let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(queue.makeCommandBuffer()))
            let frame = RBRenderFrame(device: owner.rbDevice, commandBuffer: commands)
            let resources = try XCTUnwrap(RenderDeviceResources.sharedInstance(
                commandQueue: queue, renderDevice: owner.rbDevice))
            let params = RBRenderParams(frame: frame, commandBuffer: commands,
                deviceResources: resources, uploadBufferArena: RenderUploadBufferArena(frame: frame),
                format: .rgba8Unorm, size: SIMD2(128, 128))
            let sampled = try owner.rbDevice.withQueueContext {
                let texture = try XCTUnwrap(cache.prepare(request, params: params), label)
                if phase == 0 { old = texture }
                else if phase == 1 { XCTAssertTrue(texture === old, label) }
                else {
                    XCTAssertFalse(texture === old, "A parentless deferred owner cannot satisfy Buffer-backed reuse: \(label)")
                    XCTAssertFalse(texture.texture === old?.texture, label)
                    if phase == 2 { replacement = texture }
                    else { XCTAssertTrue(texture === replacement, label) }
                }
                XCTAssertEqual(fault.bufferRequests, phase < 2 ? 1 : 2, label)
                if phase < 2 || persistent { XCTAssertNil(texture.parent, label) }
                else { XCTAssertTrue(texture.parent is RBBuffer, label) }
                XCTAssertEqual(texture.colorSpace, color, label)
                XCTAssertEqual(texture.usage, 0, label)
                XCTAssertEqual(texture.texture.pixelFormat,
                               color == .sRGB ? .bgra8Unorm : .bgra8Unorm_srgb, label)
                XCTAssertNotEqual(frame.textureID(texture), 0, label)
                return try XCTUnwrap(frame.copyTexture(texture,
                    bounds: RBBounds(origin: .zero, size: SIMD2(128, 128)),
                    colorSpace: color, flags: 2, reusable: nil, params: params), label)
            }
            let readback = try XCTUnwrap(fault.makeBuffer(length: 128*128*4,
                storageMode: .shared, cpuCacheMode: .defaultCache))
            let memory = try XCTUnwrap(readback.contents())
            memory.initializeMemory(as: UInt8.self, repeating: 0, count: readback.length)
            readback.flush()
            let copy = try XCTUnwrap(commands.makeCopyCommandEncoder())
            copy.copy(from: sampled.resource.texture,
                sourceOffset: .init(layer: 0, level: 0, x: 0, y: 0, z: 0),
                to: readback, destinationOffset: .init(offset: 0, imageWidth: 128, imageHeight: 128),
                size: .init(width: 128, height: 128, depth: 1))
            copy.endEncoding()
            let done = expectation(description: "Parentless bitmap \(label) phase \(phase)")
            commands.addCompletedHandler { _ in done.fulfill() }
            XCTAssertNoThrow(try commands.commit())
            wait(for: [done], timeout: 10)
            let data = Data(bytes: memory, count: 128*128*4)
            XCTAssertEqual(data, expected, "Whole shader-sampled bitmap: \(label) phase \(phase)")
            outputs.append(data)
            frames.append(frame)
            if phase == 1 {
                try owner.rbDevice.withQueueContext {
                    let texture = try XCTUnwrap(old)
                    XCTAssertEqual(texture.setVolatile(true), 1, label)
                    _ = texture.texture.setPurgeableState(.empty)
                    XCTAssertEqual(texture.texture.setPurgeableState(.keepCurrent), .empty, label)
                    fault.arm(texture.texture)
                }
            }
        }
        XCTAssertEqual(fault.requests, [.nonVolatile, .keepCurrent], label)
        XCTAssertEqual(old?.isVolatile, mode != .control, label)
        XCTAssertEqual(old?.ownerCount, mode == .control ? 3 : 2,
            "Successful lost contents keep a deferred lease; failure leaves only old Frames: \(label)")
        XCTAssertEqual(replacement?.ownerCount, 3, label)
        let completed = try XCTUnwrap(frames.last).frameID
        func prune() {
            owner.rbDevice.withQueueContext {
                var next = UInt32.max
                XCTAssertTrue(cache.prune(completed: completed, recent: .max, expired: .max,
                                         nextCollection: &next), label)
            }
        }
        if color == .sRGB {
            prune()
            XCTAssertEqual(old?.ownerCount, 2, label)
            frames.removeAll()
        } else {
            frames.removeAll()
            XCTAssertEqual(old?.ownerCount, mode == .control ? 1 : nil, label)
            prune()
        }
        XCTAssertNil(old, label)
        XCTAssertNil(replacement, label)
        if let path = ProcessInfo.processInfo.environment["VUI_BITMAP_FALLBACK_EXPORT"] {
            let root = URL(fileURLWithPath: path).appendingPathComponent(label)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try source.write(to: root.appendingPathComponent("source.bin"))
            for (phase, data) in outputs.enumerated() { try data.write(to: root.appendingPathComponent("\(phase).bin")) }
        }
        withExtendedLifetime((graphics, owner, header, bitmap, cache)) {}
    }

    private func check(real: GraphicsDeviceContext, mode: BitmapRestoreDevice.Mode,
                       color: RBColorSpace, size: SIMD2<Int>) throws {
        let fault = BitmapRestoreDevice(real.device, mode: mode)
        let graphics = GraphicsDeviceContext(device: fault)
        let queue = try XCTUnwrap(graphics.renderQueue())
        let owner = RBDevice(device: fault)
        let label = "\(size.x)x\(size.y)-\(color.rawValue)-\(mode.rawValue)"
        var source = Data()
        var expected = Data()
        for y in 0..<size.y {
            for x in 0..<size.x {
                let pixel = [UInt8((13*x+7*y+11)%256), UInt8((3*x+17*y+29)%256),
                             UInt8((19*x+5*y+47)%256)]
                source.append(contentsOf: pixel)
                expected.append(contentsOf: [pixel[2], pixel[1], pixel[0], 255])
            }
        }
        let bitmap = VVD.Image(width: size.x, height: size.y, pixelFormat: .rgb8, data: source)
        let header = ImageTexture(bitmap: bitmap, colorSpace: .sRGB)
        let cache = RBTextureCache(source: header, device: owner.rbDevice)
        let request = RBTextureCache.Params(color: color, flags: 8)
        weak var old: RBTexture?
        weak var oldParent: RBBuffer?
        weak var replacement: RBTexture?
        var frames: [RBRenderFrame] = []
        var outputs: [Data] = []

        for phase in 0..<4 {
            let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(queue.makeCommandBuffer()))
            let frame = RBRenderFrame(device: owner.rbDevice, commandBuffer: commands)
            let resources = try XCTUnwrap(RenderDeviceResources.sharedInstance(
                commandQueue: queue, renderDevice: owner.rbDevice))
            let params = RBRenderParams(frame: frame, commandBuffer: commands,
                deviceResources: resources, uploadBufferArena: RenderUploadBufferArena(frame: frame),
                format: .rgba8Unorm, size: SIMD2(Int32(size.x), Int32(size.y)))
            let prepared = try owner.rbDevice.withQueueContext {
                let texture = try XCTUnwrap(cache.prepare(request, params: params), label)
                let parent = try XCTUnwrap(texture.parent as? RBBuffer, label)
                let buffer = try XCTUnwrap(parent.buffer as? TextureBuffer, label)
                if phase == 0 {
                    old = texture
                    oldParent = parent
                }
                else if phase >= 2 && mode != .control {
                    XCTAssertFalse(texture === old, label)
                    XCTAssertFalse(parent === oldParent, label)
                    if phase == 2 { replacement = texture }
                    else { XCTAssertTrue(texture === replacement, label) }
                } else {
                    XCTAssertTrue(texture === old, label)
                    XCTAssertTrue(parent === oldParent, label)
                }
                XCTAssertEqual(texture.usage, 0, label)
                XCTAssertEqual(texture.colorSpace, color, label)
                XCTAssertFalse(parent.isVolatile, label)
                XCTAssertEqual(texture.texture.pixelFormat,
                               color == .sRGB ? .bgra8Unorm : .bgra8Unorm_srgb, label)
                let memory = try XCTUnwrap(buffer.contents())
                for y in 0..<size.y {
                    let row = UnsafeRawBufferPointer(start: memory.advanced(by: y*buffer.bytesPerRow),
                                                     count: buffer.bytesPerRow)
                    XCTAssertEqual(Data(row.prefix(size.x*4)), expected.subdata(in: y*size.x*4..<(y+1)*size.x*4), label)
                    XCTAssertTrue(row.dropFirst(size.x*4).allSatisfy { $0 == 0 }, label)
                }
                XCTAssertNotEqual(frame.textureID(texture), 0, label)
                return texture
            }
            XCTAssertEqual(commands.descriptors.count, 0, "CPU bitmap reload requires no conversion pass: \(label)")
            // TextureBuffer views are sampled-only. Render into a regular
            // target before readback instead of using the view as a copy source.
            let sampled = try owner.rbDevice.withQueueContext {
                try XCTUnwrap(frame.copyTexture(prepared,
                    bounds: RBBounds(origin: .zero, size: SIMD2(Int32(size.x), Int32(size.y))),
                    colorSpace: color, flags: 2, reusable: nil, params: params), label)
            }
            let stride = (size.x*4+255) & ~255
            let readback = try XCTUnwrap(fault.makeBuffer(length: stride*size.y,
                storageMode: .shared, cpuCacheMode: .defaultCache))
            let memory = try XCTUnwrap(readback.contents())
            memory.initializeMemory(as: UInt8.self, repeating: 0, count: readback.length)
            readback.flush()
            let copy = try XCTUnwrap(commands.makeCopyCommandEncoder())
            copy.copy(from: sampled.resource.texture, sourceOffset: .init(layer: 0, level: 0, x: 0, y: 0, z: 0),
                to: readback, destinationOffset: .init(offset: 0, imageWidth: stride/4, imageHeight: size.y),
                size: .init(width: size.x, height: size.y, depth: 1))
            copy.endEncoding()
            let done = expectation(description: "Bitmap restore \(label) phase \(phase)")
            commands.addCompletedHandler { _ in done.fulfill() }
            XCTAssertNoThrow(try commands.commit())
            wait(for: [done], timeout: 10)
            var packed = Data()
            for y in 0..<size.y {
                let row = UnsafeRawBufferPointer(start: memory.advanced(by: y*stride), count: stride)
                packed.append(contentsOf: row.prefix(size.x*4))
                XCTAssertTrue(row.dropFirst(size.x*4).allSatisfy { $0 == 0 }, label)
            }
            XCTAssertEqual(packed, expected, "Complete GPU storage: \(label) phase \(phase)")
            outputs.append(packed)
            frames.append(frame)
            if phase == 1 {
                try owner.rbDevice.withQueueContext {
                    let parent = try XCTUnwrap(oldParent)
                    XCTAssertEqual(parent.setVolatile(true), 1, label)
                    _ = parent.buffer.setPurgeableState(.empty)
                    XCTAssertEqual(parent.buffer.setPurgeableState(.keepCurrent), .empty, label)
                    fault.arm(parent.buffer)
                }
            }
        }
        XCTAssertEqual(fault.requests, [.nonVolatile, .keepCurrent], label)
        XCTAssertEqual(old?.ownerCount, mode == .control ? 5 : 2, label)
        XCTAssertEqual(oldParent?.ownerCount, 1, label)
        if mode != .control {
            XCTAssertTrue(oldParent?.isVolatile == true, label)
            XCTAssertEqual(replacement?.ownerCount, 3, label)
        }
        let completed = try XCTUnwrap(frames.last).frameID
        func prune() {
            owner.rbDevice.withQueueContext {
                var next = UInt32.max
                XCTAssertTrue(cache.prune(completed: completed, recent: .max, expired: .max,
                                         nextCollection: &next), label)
            }
        }
        if color == .sRGB {
            prune()
            frames.removeAll()
        } else {
            frames.removeAll()
            prune()
        }
        XCTAssertNil(old, label)
        XCTAssertNil(oldParent, label)
        XCTAssertNil(replacement, label)
        if let path = ProcessInfo.processInfo.environment["VUI_BITMAP_RESTORE_EXPORT"] {
            let root = URL(fileURLWithPath: path).appendingPathComponent(label)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try source.write(to: root.appendingPathComponent("source.bin"))
            for (phase, data) in outputs.enumerated() { try data.write(to: root.appendingPathComponent("\(phase).bin")) }
        }
        withExtendedLifetime((graphics, owner, header, bitmap, cache)) {}
    }
}
