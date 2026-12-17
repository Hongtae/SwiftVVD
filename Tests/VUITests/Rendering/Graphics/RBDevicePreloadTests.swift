import Foundation
import Synchronization
import XCTest
import VVD
@testable import VUI

final class RBDevicePreloadTests: XCTestCase {
    private final class GatedDevice: GraphicsDeviceFeatureMask, @unchecked Sendable {
        enum Gate { case buffer, sampler, depth }
        let gate: Gate
        let entered = DispatchSemaphore(value: 0)
        let resume = DispatchSemaphore(value: 0)
        let bufferLengths = Mutex([Int]())

        init(_ base: GraphicsDevice, gate: Gate = .buffer) {
            self.gate = gate
            super.init(base, features: base.features)
        }

        private func wait(at point: Gate) {
            guard gate == point else { return }
            entered.signal()
            resume.wait()
            resume.signal() // Subsequent allocations may proceed after the first release.
        }

        override func makeBuffer(length: Int, storageMode: StorageMode,
                                 cpuCacheMode: CPUCacheMode) -> GPUBuffer? {
            bufferLengths.withLock { $0.append(length) }
            wait(at: .buffer)
            return super.makeBuffer(length: length, storageMode: storageMode, cpuCacheMode: cpuCacheMode)
        }

        override func makeSamplerState(descriptor: SamplerDescriptor) -> SamplerState? {
            wait(at: .sampler)
            return super.makeSamplerState(descriptor: descriptor)
        }

        override func makeDepthStencilState(descriptor: DepthStencilDescriptor) -> DepthStencilState? {
            wait(at: .depth)
            return super.makeDepthStencilState(descriptor: descriptor)
        }
    }

    @MainActor
    func testCreatingResourcesAndDepthStatesDoesNotBlockAnotherDevice() async throws {
        try await withGraphicsTestDeviceContext { context in
            let queue = try XCTUnwrap(context.renderQueue())
            let cached = try XCTUnwrap(RenderDeviceResources.sharedInstance(commandQueue: queue))
            defer { withExtendedLifetime(cached) {} }

            for gate: GatedDevice.Gate in [.sampler, .depth] {
                let gpu = GatedDevice(context.device, gate: gate)
                let coldQueue = gpu.wrapping(queue)
                let work = DispatchGroup()
                DispatchQueue.global().async(group: work) {
                    let cold = RenderDeviceResources.sharedInstance(commandQueue: coldQueue)
                    XCTAssertNotNil(cold)
                    if gate == .depth {
                        XCTAssertNotNil(cold?.depthStencilState(depth: .write))
                    }
                }
                let blocked = gpu.entered.wait(timeout: .now() + 20)
                let otherReady = DispatchSemaphore(value: 0)
                cached.renderDevice.queue.async(group: work) { [identity = ObjectIdentifier(cached)] in
                    let other = RenderDeviceResources.sharedInstance(commandQueue: queue)
                    XCTAssertEqual(other.map(ObjectIdentifier.init), identity)
                    XCTAssertNotNil(other?.depthStencilState(.ignore))
                    XCTAssertNotNil(other?.depthStencilState(depth: .read, stencil: .pathReset))
                    otherReady.signal()
                }
                let result = otherReady.wait(timeout: .now() + 5)
                gpu.resume.signal()
                XCTAssertEqual(work.wait(timeout: .now() + 20), .success)
                XCTAssertEqual(blocked, .success, "Did not reach \(gate)")
                XCTAssertEqual(result, .success, "Unrelated device blocked by \(gate)")
            }
        }
    }

    @MainActor
    func testWaitingForDevicePreloadAllowsCachedLookupOnDeviceQueue() async throws {
        try await withGraphicsTestDeviceContext { context in
            let queue = try XCTUnwrap(context.renderQueue())
            let cached = try XCTUnwrap(RenderDeviceResources.sharedInstance(commandQueue: queue))
            defer { withExtendedLifetime(cached) {} }
            let gpu = GatedDevice(context.device)
            let coldQueue = gpu.wrapping(queue)
            let coldFinished = expectation(description: "cold resources created")
            DispatchQueue.global().async {
                XCTAssertNotNil(RenderDeviceResources.sharedInstance(commandQueue: coldQueue))
                coldFinished.fulfill()
            }

            // The cold caller needs its new device's preload to finish before it can return.
            let preloadStarted = gpu.entered.wait(timeout: .now() + 10)
            let cachedFinished = DispatchSemaphore(value: 0)
            cached.renderDevice.queue.async { [cachedID = ObjectIdentifier(cached)] in
                let found = RenderDeviceResources.sharedInstance(commandQueue: queue)
                XCTAssertEqual(found.map(ObjectIdentifier.init), cachedID)
                cachedFinished.signal()
            }
            let lookupWhilePreloading = cachedFinished.wait(timeout: .now() + 5)
            gpu.resume.signal()
            wait(for: [coldFinished], timeout: 10)
            XCTAssertEqual(preloadStarted, .success)
            XCTAssertEqual(lookupWhilePreloading, .success,
                           "A device waiting for its library must release the shared cache lock")
        }
    }

    @MainActor
    func testConcurrentOffscreenAcquisitionCreatesOneIndexBuffer() async throws {
        try await withGraphicsTestDeviceContext { context in
            let gpu = GatedDevice(context.device)
            let queue = gpu.wrapping(try XCTUnwrap(context.renderQueue()))
            let started = DispatchSemaphore(value: 0)
            let acquired = DispatchSemaphore(value: 0)
            let release = DispatchSemaphore(value: 0)
            let identities = Mutex([ObjectIdentifier]())
            let callers = DispatchGroup()
            for index in 0..<2 {
                DispatchQueue.global().async(group: callers) {
                    started.signal()
                    let instance = RenderDeviceResources.sharedInstance(commandQueue: queue)
                    if let instance { identities.withLock { $0.append(ObjectIdentifier(instance)) } }
                    acquired.signal()
                    withExtendedLifetime(instance) { _ = release.wait(timeout: .now() + 15) }
                }
                XCTAssertEqual(started.wait(timeout: .now() + 5), .success)
                if index == 0 {
                    XCTAssertEqual(gpu.entered.wait(timeout: .now() + 5), .success)
                }
            }
            // The first owner's index allocation is still blocked. A second
            // owner would enter the same allocation before either library is ready.
            let duplicate = gpu.entered.wait(timeout: .now() + 0.25)
            gpu.resume.signal()
            for _ in 0..<2 { XCTAssertEqual(acquired.wait(timeout: .now() + 10), .success) }
            for _ in 0..<2 { release.signal() }
            XCTAssertEqual(callers.wait(timeout: .now() + 10), .success)
            XCTAssertEqual(duplicate, .timedOut)
            let ids = identities.withLock { $0 }
            XCTAssertEqual(ids.count, 2)
            XCTAssertEqual(Set(ids).count, 1)
            let lengths = gpu.bufferLengths.withLock { $0 }
            let indexLength = try XCTUnwrap(lengths.first)
            XCTAssertEqual(lengths.filter { $0 == indexLength }.count, 1)
        }
    }

    @MainActor
    func testWindowAcquisitionRetriesTheFailedPreloadOnTheSameDevice() async throws {
        final class FaultDevice: GraphicsDeviceFeatureMask, @unchecked Sendable {
            var rejectIndex = false
            var rejectShader = false

            override func makeBuffer(length: Int, storageMode: StorageMode,
                                     cpuCacheMode: CPUCacheMode) -> GPUBuffer? {
                if rejectIndex {
                    rejectIndex = false
                    return nil
                }
                return super.makeBuffer(length: length, storageMode: storageMode, cpuCacheMode: cpuCacheMode)
            }

            override func makeShaderModule(from shader: VVD.SPIRVModule) -> ShaderModule? {
                if rejectShader {
                    rejectShader = false
                    return nil
                }
                return super.makeShaderModule(from: shader)
            }
        }

        try await withGraphicsTestDeviceContext { context in
            let base = try XCTUnwrap(context.renderQueue())
            for failIndex in [true, false] {
                let gpu = FaultDevice(context.device, features: context.device.features)
                gpu.rejectIndex = failIndex
                gpu.rejectShader = !failIndex
                let owner = RBDevice(device: gpu)
                let queue = gpu.wrapping(base)
                func acquire() -> RenderDeviceResources? {
                    RenderDeviceResources.sharedInstance(commandQueue: queue, renderDevice: owner.rbDevice,
                                                         requiredForWindow: true)
                }
                XCTAssertNil(acquire())
                XCTAssertEqual(owner.rbDevice.consecutiveWindowResourceFailures, 1)
                let firstIndex = owner.rbDevice.withQueueContext { owner.rbDevice.indexBuffer }
                XCTAssertEqual(firstIndex == nil, failIndex)
                let resources = try XCTUnwrap(acquire())
                XCTAssertEqual(owner.rbDevice.consecutiveWindowResourceFailures, 0)
                XCTAssertTrue(resources === acquire())
                owner.rbDevice.withQueueContext {
                    XCTAssertEqual(owner.rbDevice.indexRegions.count, 5)
                    if let firstIndex { XCTAssertTrue(firstIndex === owner.rbDevice.indexBuffer) }
                }
            }
        }
    }

    @MainActor
    func testSingleSamplePassSurvivesRejectedMultisampleAllocation() async throws {
        final class FaultDevice: GraphicsDeviceFeatureMask, @unchecked Sendable {
            var rejected = 0
            override func makeTransientRenderTarget(type: TextureType, pixelFormat: PixelFormat,
                width: Int, height: Int, depth: Int, sampleCount: Int) -> Texture? {
                if sampleCount > 1 {
                    rejected += 1
                    return nil
                }
                return super.makeTransientRenderTarget(type: type, pixelFormat: pixelFormat, width: width,
                                                       height: height, depth: depth, sampleCount: sampleCount)
            }
        }

        try await withGraphicsTestDeviceContext { device in
            let gpu = FaultDevice(device.device, features: device.device.features)
            let queue = gpu.wrapping(try XCTUnwrap(device.renderQueue()))
            let commands = try XCTUnwrap(queue.makeCommandBuffer())
            let bounds = CGRect(x: 0, y: 0, width: 8, height: 8)
            var env = EnvironmentValues()
            env.disableMSAA = true
            let context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: env,
                viewport: bounds, contentOffset: .zero, contentScaleFactor: 1,
                resolution: bounds.size, commandBuffer: commands))
            let backend = context.drawingBackend
            func pass(_ load: RenderPassAttachmentLoadAction, useMSAA: Bool) -> RenderCommandPass? {
                backend.beginRenderPass(viewport: bounds, renderTarget: context.backdrop,
                    loadAction: load, clearColor: .green, useStencil: true, useMSAA: useMSAA)
            }
            XCTAssertEqual(gpu.rejected, 0)
            XCTAssertNil(pass(.clear, useMSAA: true))
            XCTAssertEqual(gpu.rejected, 1)
            try XCTUnwrap(pass(.clear, useMSAA: false)).end()
            try XCTUnwrap(pass(.load, useMSAA: true)).end()
            XCTAssertEqual(gpu.rejected, 1)
            let done = DispatchSemaphore(value: 0)
            commands.addCompletedHandler { _ in done.signal() }
            try commands.commit()
            XCTAssertEqual(done.wait(timeout: .now() + 10), .success)
            let result = try readGraphicsRGBA8(GraphicsDeviceFeatureMask.unwrappedTexture(context.backdrop),
                                               device: device)
            XCTAssertEqual(result, Array(repeating: [UInt8(0), 255, 0, 255], count: 64).flatMap { $0 })
        }
    }

    @MainActor
    func testApplicationCacheSurvivesFramesAndReleasesWithItsContext() async throws {
        try await withGraphicsTestDeviceContext { graphics in
            var application: GraphicsDeviceContext? = GraphicsDeviceContext(device: graphics.device)
            let previous = appContext
            appContext = StyleTestAppContext(graphicsDeviceContext: application)
            defer { appContext = previous }
            XCTAssertTrue(RenderDeviceResources.cache(in: application!))
            weak let cached = application!.cachedDeviceResources["VUI.RenderDeviceResources"]
                as? RenderDeviceResources
            XCTAssertNotNil(cached)

            var expected = [UInt8](repeating: 0, count: 16 * 16 * 4)
            for y in 4..<12 {
                for x in 4..<12 {
                    expected[(y * 16 + x) * 4] = 255
                    expected[(y * 16 + x) * 4 + 3] = 255
                }
            }
            var previousFrameID: UInt32?
            weak var previousFrame: RBRenderFrame?
            for _ in 0..<3 {
                XCTAssertNil(previousFrame)
                try drawApplicationFrame(application!, cached: cached, expected: expected,
                                         previousFrameID: &previousFrameID,
                                         previousFrame: &previousFrame)
                XCTAssertNotNil(cached, "The application cache must own resources between frames")
            }
            XCTAssertNil(previousFrame)
            appContext = previous
            application = nil
            XCTAssertNil(cached, "The cache must not become a process-lifetime resource owner")
        }
    }

    @inline(never)
    private func drawApplicationFrame(_ application: GraphicsDeviceContext,
                                      cached: RenderDeviceResources?, expected: [UInt8],
                                      previousFrameID: inout UInt32?,
                                      previousFrame: inout RBRenderFrame?) throws {
        let queue = try XCTUnwrap(application.renderQueue())
        let commands = try XCTUnwrap(queue.makeCommandBuffer())
        let size = CGSize(width: 16, height: 16)
        let drawing = try XCTUnwrap(GraphicsContext(
            sceneResources: SceneResources(), environment: .init(),
            viewport: CGRect(origin: .zero, size: size), contentOffset: .zero,
            contentScaleFactor: 1, resolution: size, commandBuffer: commands))
        XCTAssertTrue(drawing.deviceResources === cached)
        XCTAssertTrue(drawing.drawingBackend.device === RBDevice.sharedDevice(application.device).rbDevice)
        let frame = drawing.drawingBackend.renderFrame
        if let previousFrameID { XCTAssertNotEqual(frame.frameID, previousFrameID) }
        previousFrameID = frame.frameID
        previousFrame = frame
        drawing.clear(with: .clear)
        drawing.fill(Path(CGRect(x: 4, y: 4, width: 8, height: 8)),
                     with: .color(VUI.Color(.sRGB, red: 1, green: 0, blue: 0)))
        drawing.finish()
        let done = expectation(description: "application frame")
        commands.addCompletedHandler { _ in done.fulfill() }
        XCTAssertNoThrow(try commands.commit())
        wait(for: [done], timeout: 10)
        XCTAssertEqual(try readGraphicsRGBA8(drawing.renderTargets.backdrop, device: application), expected)
    }

    @MainActor
    func testInitializationPreparesIndicesBeforeAnyFrameIsCreated() async throws {
        try await withGraphicsTestDeviceContext { context in
            let owner = RBDevice(device: context.device)
            owner.rbDevice.queue.sync {
                XCTAssertNotNil(owner.rbDevice.indexBuffer)
                XCTAssertEqual(owner.rbDevice.indexRegions.count, 5)
                XCTAssertNotNil(owner.rbDevice.defaultLibrary)
            }
            // Preloading must leave the backend's finite submission queues
            // available to the GraphicsDeviceContext that owns them.
            XCTAssertNotNil(context.renderQueue())
            withExtendedLifetime(owner) {}
        }
    }

    @MainActor
    func testInitializationOwnsTheLogicalDeviceAfterTheWrapperRetires() async throws {
        try await withGraphicsTestDeviceContext { context in
            let gpu = GatedDevice(context.device)
            var owner: RBDevice? = RBDevice(device: gpu)
            weak let wrapper = owner
            weak let logical = owner?.rbDevice
            let queue = owner!.rbDevice.queue
            XCTAssertEqual(gpu.entered.wait(timeout: .now() + 10), .success)
            owner = nil
            XCTAssertNil(wrapper)
            XCTAssertNotNil(logical)
            gpu.resume.signal()
            queue.sync {}
            XCTAssertNil(logical)
        }
    }

    @MainActor
    func testDefaultModulesAreLoadedOncePerLibraryAndRetriedAfterFailure() async throws {
        final class RecordingDevice: GraphicsDeviceFeatureMask, @unchecked Sendable {
            let requests = Mutex([String]())

            override func makeShaderModule(from shader: VVD.SPIRVModule) -> ShaderModule? {
                let reject = requests.withLock { names in
                    names.append(shader.name)
                    // Fail after one successful module in the first construction.
                    return names.count == 2
                }
                if reject { return nil }
                return super.makeShaderModule(from: shader)
            }
        }

        try await withGraphicsTestDeviceContext { context in
            let device = RecordingDevice(context.device, features: context.device.features)
            XCTAssertThrowsError(try RBDefaultLibrary(device: device))
            let failed = device.requests.withLock { $0 }
            XCTAssertEqual(failed.count, 2)

            let first = try RBDefaultLibrary(device: device)
            let loaded = device.requests.withLock { Array($0.dropFirst(failed.count)) }
            XCTAssertTrue(loaded.starts(with: failed))
            XCTAssertEqual(Set(loaded).count, loaded.count)
            let image = try XCTUnwrap(first.shaderFunctions[.image])
            let sample = try XCTUnwrap(image.fragmentFunction)
            let normalized = try XCTUnwrap(image.unorm8FragmentFunction)
            let projective = try XCTUnwrap(first.shaderFunctions[.projectiveImage]?.fragmentFunction)
            XCTAssertFalse(sample as AnyObject === normalized as AnyObject)
            XCTAssertFalse(sample as AnyObject === projective as AnyObject)

            let second = try RBDefaultLibrary(device: device)
            let reloaded = device.requests.withLock {
                Array($0.dropFirst(failed.count + loaded.count))
            }
            XCTAssertEqual(reloaded, loaded)
            withExtendedLifetime((first, second)) {}
        }
    }

    @MainActor
    func testDefaultLibrariesHaveSeparateLogicalOwnersAndAnIndependentLifetime() async throws {
        try await withGraphicsTestDeviceContext { context in
            var first: RBDevice? = RBDevice(device: context.device)
            var second: RBDevice? = RBDevice(device: context.device)
            weak let firstDevice = first?.rbDevice
            weak let secondDevice = second?.rbDevice
            first!.rbDevice.queue.sync {}
            second!.rbDevice.queue.sync {}
            let library = try XCTUnwrap(first!.rbDevice.defaultLibrary)
            let other = try XCTUnwrap(second!.rbDevice.defaultLibrary)
            XCTAssertFalse(library === other)
            XCTAssertEqual(Set(library.shaderFunctions.keys), Set(other.shaderFunctions.keys))
            XCTAssertFalse(library.shaderFunctions.isEmpty)
            XCTAssertNotNil(context.renderQueue())
            let function = try XCTUnwrap(library.shaderFunctions[.image]?.vertexFunction)
            let otherFunction = try XCTUnwrap(other.shaderFunctions[.image]?.vertexFunction)
            XCTAssertFalse(function as AnyObject === otherFunction as AnyObject)
            first = nil
            XCTAssertNil(firstDevice)
            XCTAssertNotNil(secondDevice)
            XCTAssertFalse(function.functionName.isEmpty)
            second = nil
            XCTAssertNil(secondDevice)
            XCTAssertTrue(function.device as AnyObject === context.device as AnyObject)
            withExtendedLifetime((library, other, function)) {}
        }
    }

    @MainActor
    func testDrawingUsesItsLogicalLibraryAndPreservesTheWholeZeroBackground() async throws {
        try await withGraphicsTestDeviceContext { context in
            let queue = try XCTUnwrap(context.renderQueue())
            let owners = [RBDevice(device: context.device), RBDevice(device: context.device)]
            var retained: [RenderDeviceResources] = []
            for owner in owners {
                let resources = try XCTUnwrap(RenderDeviceResources.sharedInstance(
                    commandQueue: queue, renderDevice: owner.rbDevice))
                XCTAssertTrue(resources.renderDevice === owner.rbDevice)
                XCTAssertTrue(resources === RenderDeviceResources.sharedInstance(
                    commandQueue: queue, renderDevice: owner.rbDevice))
                XCTAssertFalse(retained.contains { $0 === resources })
                retained.append(resources)
                let commands = try XCTUnwrap(queue.makeCommandBuffer())
                let frame = RBRenderFrame(device: owner.rbDevice, commandBuffer: commands)
                let size = CGSize(width: 16, height: 16)
                var drawing = try XCTUnwrap(GraphicsContext(
                    sceneResources: SceneResources(), environment: .init(),
                    viewport: CGRect(origin: .zero, size: size), contentOffset: .zero,
                    contentScaleFactor: 1, resolution: size, commandBuffer: commands,
                    renderFrame: frame))
                XCTAssertTrue(drawing.deviceResources === resources)
                drawing.clear(with: .clear)
                drawing.fill(Path(CGRect(x: 4, y: 4, width: 8, height: 8)),
                             with: .color(VUI.Color(.sRGB, red: 1, green: 0, blue: 0)))
                drawing.finish()
                let done = expectation(description: "logical Device draw")
                commands.addCompletedHandler { _ in done.fulfill() }
                XCTAssertNoThrow(try commands.commit())
                wait(for: [done], timeout: 10)
                var expected = [UInt8](repeating: 0, count: 16 * 16 * 4)
                for y in 4..<12 {
                    for x in 4..<12 {
                        expected[(y * 16 + x) * 4] = 255
                        expected[(y * 16 + x) * 4 + 3] = 255
                    }
                }
                XCTAssertEqual(try readGraphicsRGBA8(drawing.renderTargets.backdrop, device: context), expected)
            }
            withExtendedLifetime((owners, retained)) {}
        }
    }
}
