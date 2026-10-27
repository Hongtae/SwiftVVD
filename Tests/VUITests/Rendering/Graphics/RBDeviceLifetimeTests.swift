import Dispatch
import XCTest
import VVD
@testable import VUI

final class RBDeviceLifetimeTests: XCTestCase {
    // All weak observations are installed during preparation. The final
    // release reads them synchronously after earlier Encoder work has joined.
    private final class MemberRetirement: @unchecked Sendable {
        weak var cache: RBTextureCache?
        weak var view: RBTexture?
        weak var texture: RBTexture?
        weak var heap: RBResourceHeap?
        weak var busy: RBBuffer?
        weak var free: RBBuffer?
        weak var indices: RBBuffer?
        weak var library: RBDefaultLibrary?
        var snapshots: [[String: Bool]] = []

        func pipelineRetired() {
            snapshots.append([
                "cache retired": cache == nil,
                "view retained": view != nil,
                "texture retained": texture != nil,
                "heap retained": heap != nil,
                "busy buffer retained": busy != nil,
                "free buffer retained": free != nil,
                "indices retained": indices != nil,
                "default library retained": library != nil
            ])
        }
    }

    private final class ObservedPipeline: RenderPipelineState {
        let base: RenderPipelineState
        let retirement: MemberRetirement
        var device: GraphicsDevice { base.device }

        init(_ base: RenderPipelineState, retirement: MemberRetirement) {
            self.base = base
            self.retirement = retirement
        }

        deinit { retirement.pipelineRetired() }
    }

    private final class MemberDevice: GraphicsDeviceFeatureMask, @unchecked Sendable {
        let retirement: MemberRetirement

        init(_ base: GraphicsDevice, retirement: MemberRetirement) {
            self.retirement = retirement
            super.init(base, features: base.features)
        }

        override func makeRenderPipelineState(descriptor: RenderPipelineDescriptor,
                                             reflection: UnsafeMutablePointer<PipelineReflection>?) -> RenderPipelineState? {
            super.makeRenderPipelineState(descriptor: descriptor, reflection: reflection)
                .map { ObservedPipeline($0, retirement: retirement) }
        }
    }

    @inline(never)
    private func prepareMemberRetirement(graphics: GraphicsDeviceContext,
                                         retirement: MemberRetirement,
                                         owner: inout RBDevice?) throws -> DispatchQueue {
        let local = RBDevice(device: graphics.device)
        local.rbDevice.queue.sync {}
        let resources = try XCTUnwrap(RenderDeviceResources.sharedInstance(
            commandQueue: XCTUnwrap(graphics.renderQueue()), renderDevice: local.rbDevice))
        _ = try XCTUnwrap(resources.renderState(shader: .vertexColor, colorFormat: .rgba8Unorm,
            depthFormat: .invalid, blendState: .opaque, sampleCount: 1))
        let queue = local.rbDevice.queue
        try local.rbDevice.withQueueContext {
            let device = local.rbDevice
            retirement.indices = device.indexBuffer
            retirement.library = device.defaultLibrary
            let descriptor = try XCTUnwrap(RBTexture.makeTaskDescriptor(format: .rgba8Unorm,
                size: SIMD2(8, 8), mipLevels: 1))
            do {
                let source = try XCTUnwrap(graphics.device.makeTexture(descriptor: descriptor))
                let cache = try XCTUnwrap(device.textureCache(source, create: true))
                _ = cache.prepare(source)
                retirement.cache = cache
                let logical = RBTexture(texture: source, colorSpace: .sRGB, usage: 1)
                let view = try XCTUnwrap(device.allocateSharedTextureView(logical,
                    format: .rgba8Unorm_srgb, colorSpace: .linearSRGB))
                retirement.view = view.resource
                let texture = try XCTUnwrap(device.allocateSharedTexture(format: .rgba8Unorm,
                    size: SIMD2(8, 8), mipLevels: 1, colorSpace: .sRGB, usage: 1))
                retirement.texture = texture.resource
                let requirements = try XCTUnwrap(graphics.device.textureHeapRequirements(descriptor: descriptor))
                let heap = try XCTUnwrap(device.allocateSharedHeap(requirements: requirements))
                retirement.heap = heap.resource
                let free = try XCTUnwrap(device.allocateSharedBuffer())
                let busy = try XCTUnwrap(device.allocateSharedBuffer())
                busy.resource.setFrameID(1, age: RBDevice.Device.currentAge)
                retirement.free = free.resource
                retirement.busy = busy.resource
            }
            XCTAssertTrue(device.recycleBuffers(now: RBDevice.Device.currentAge))
            XCTAssertEqual(device.freeBuffers.count, 1)
            XCTAssertEqual(device.busyBuffers.count, 1)
            XCTAssertEqual(device.texturePool.count, 1)
            XCTAssertEqual(device.heapPool.count, 1)
            XCTAssertEqual(device.sharedTextureViews.count, 1)
            XCTAssertNil(retirement.texture?.recyclingDevice)
            // Pending age collections hold only weak wrapper references. Keep
            // this final-release observation separate from normal eviction.
            queue.suspend()
        }
        owner = local
        return queue
    }

    @MainActor
    func testFinalDeviceRetiresPipelineBeforePooledResourcesAndDefaultStorage() async throws {
        try await withGraphicsTestDeviceContext { base in
            let retirement = MemberRetirement()
            let device = MemberDevice(base.device, retirement: retirement)
            let graphics = GraphicsDeviceContext(device: device)
            var owner: RBDevice?
            let queue = try prepareMemberRetirement(graphics: graphics, retirement: retirement, owner: &owner)
            weak var logical = owner?.rbDevice
            XCTAssertTrue(retirement.snapshots.isEmpty)
            owner = nil
            XCTAssertNil(logical)
            XCTAssertEqual(retirement.snapshots.count, 1)
            for (boundary, preserved) in retirement.snapshots.first ?? [:] {
                XCTAssertTrue(preserved, boundary)
            }
            XCTAssertNil(retirement.cache)
            XCTAssertNil(retirement.view)
            XCTAssertNil(retirement.texture)
            XCTAssertNil(retirement.heap)
            XCTAssertNil(retirement.busy)
            XCTAssertNil(retirement.free)
            XCTAssertNil(retirement.indices)
            XCTAssertNil(retirement.library)
            queue.resume()
            queue.sync {}
        }
    }

    func testLastDeviceReleaseWaitsForEarlierEncoderWork() {
        let encoderEntered = DispatchSemaphore(value: 0)
        let releaseEncoder = DispatchSemaphore(value: 0)
        let encoderReturned = DispatchSemaphore(value: 0)
        let releaseStarted = DispatchSemaphore(value: 0)
        let releaseReturned = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            do {
                let owner = RBDevice(device: nil)
                owner.rbDevice.queue.sync {}
                owner.rbDevice.encoderQueue.async {
                    encoderEntered.signal()
                    releaseEncoder.wait()
                    encoderReturned.signal()
                }
                guard encoderEntered.wait(timeout: .now() + 5) == .success else {
                    XCTFail("Encoder work did not start")
                    releaseReturned.signal()
                    return
                }
                withExtendedLifetime(owner) { releaseStarted.signal() }
            }
            releaseReturned.signal()
        }
        defer { releaseEncoder.signal() }
        XCTAssertEqual(releaseStarted.wait(timeout: .now() + 5), .success)
        let early = releaseReturned.wait(timeout: .now() + 0.1)
        XCTAssertEqual(early, .timedOut,
                       "Device storage must survive until earlier Encoder work returns")
        releaseEncoder.signal()
        if early == .timedOut {
            XCTAssertEqual(releaseReturned.wait(timeout: .now() + 5), .success)
        }
        XCTAssertEqual(encoderReturned.wait(timeout: .now() + 5), .success)
    }

    func testQueuedCollectionDoesNotRetainADeadWrapperOrLogicalDevice() {
        weak var wrapper: RBDevice?
        weak var logical: RBDevice.Device?
        func prepare() -> DispatchQueue {
            let owner = RBDevice(device: nil)
            wrapper = owner
            logical = owner.rbDevice
            let queue = owner.rbDevice.queue
            // Separate any initialization worker from collection ownership.
            queue.sync {}
            queue.suspend()
            owner.rbDevice.completeFrame(1)
            return queue
        }

        let queue = prepare()
        // The queue has pending work and an independent owner. Its collection
        // must not extend either Device lifetime until that work executes.
        XCTAssertNil(wrapper)
        XCTAssertNil(logical)
        queue.resume()
        queue.sync {}
        XCTAssertNil(wrapper)
        XCTAssertNil(logical)
    }

    func testQueuedCollectionCanDrainWhileItsWrapperRemainsAlive() {
        let owner = RBDevice(device: nil)
        weak let wrapper = owner
        weak let logical = owner.rbDevice
        let queue = owner.rbDevice.queue
        queue.sync {}
        queue.suspend()
        owner.rbDevice.completeFrame(1)
        XCTAssertNotNil(wrapper)
        XCTAssertNotNil(logical)
        queue.resume()
        queue.sync {}
        XCTAssertTrue(wrapper === owner)
        XCTAssertTrue(logical === owner.rbDevice)
        withExtendedLifetime(owner) {}
    }
}
