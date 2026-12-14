import Foundation
@testable import VVD
import XCTest
@testable import VUI

final class RenderedImageCacheTests: XCTestCase {
    override func tearDown() async throws {
        RBDevice.purgeSharedDevices()
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while await MainActor.run(body: { !detachedServiceTasks.isEmpty }), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        let finished = await MainActor.run { detachedServiceTasks.isEmpty }
        XCTAssertTrue(finished)
    }

    private let frame = CGRect(x: 0, y: 0, width: 16, height: 8)
    private let states: [(ColorScheme, CGFloat, LayoutDirection)] = [
        (.light, 1, .leftToRight), (.light, 1, .leftToRight), (.light, 1, .rightToLeft),
        (.dark, 1, .rightToLeft), (.dark, 2, .rightToLeft), (.dark, 2, .leftToRight),
        (.light, 2, .leftToRight), (.light, 2, .leftToRight), (.light, 1, .leftToRight)
    ]

    func testCachedGeneratedImagesWaitForTheirProducerAcrossDrawingRoutes() throws {
        let device = try device()
#if os(Linux) || os(Windows) || os(Android)
        if let gpu = device.device as? VulkanGraphicsDevice {
            // Vulkan graphics queue capability is bit zero.
            let counts = gpu.physicalDevice.queueFamilies
                .filter { $0.queueFlags & 1 != 0 }.map { Int($0.queueCount) }
            if counts.reduce(0, +) < 3 {
                throw XCTSkip("Three independent render queues required; available graphics family counts: \(counts)")
            }
        }
#endif
        let previous = appContext
        appContext = StyleTestAppContext(graphicsDeviceContext: device)
        defer { appContext = previous }
        let producer = try XCTUnwrap(device.device.makeCommandQueue(flags: .render))
        let consumer = try XCTUnwrap(device.device.makeCommandQueue(flags: .render))
        let release = try XCTUnwrap(device.device.makeCommandQueue(flags: .render))
        let resources = SceneResources()
        for route in 0..<4 {
            for recorded in [false, true] {
                let gate = try XCTUnwrap(device.device.makeSemaphore())
                let blocked = try XCTUnwrap(producer.makeCommandBuffer())
                let unblock = try XCTUnwrap(release.makeCommandBuffer())
                unblock.encodeSignalSemaphore(gate, value: 1)
                var released = false
                defer { if !released { XCTAssertNoThrow(try unblock.commit()) } }
                let commands = try XCTUnwrap(consumer.makeCommandBuffer())
                let destination = try destination(commands, resources: resources, state: states[0])
                let drawing = recorded ? recording(consumer, resources: resources, state: states[0]) : destination
                _ = destination.deviceResources
                blocked.encodeWaitSemaphore(gate, value: 1)
                XCTAssertNoThrow(try blocked.commit())
                var calls = 0
                let image = VUI.Image(size: CGSize(width: 4, height: 2)) { context in
                    calls += 1
                    self.fill(&context)
                }
                let source = recording(producer, resources: resources, state: states[0])
                let first = source.resolve(image)
                XCTAssertTrue(try resource(first) === resource(source.resolve(image)))
                switch route {
                case 0: drawing.draw(first, in: frame)
                case 1: drawing.fill(Path(frame), with: .tiledImage(image))
                case 2:
                    var url = URL(fileURLWithPath: #filePath)
                    for _ in 0..<5 { url.deleteLastPathComponent() }
                    url.appendPathComponent("Sources/VUI/Resources/Shaders/SPIRV/custom_image.frag.spv")
                    let shader = Shader(function: ShaderFunction(library: ShaderLibrary(url: url), name: "custom_image"),
                        arguments: [.image(image)])
                    drawing.fill(Path(frame), with: .shader(shader))
                default:
                    drawing.draw(source.resolve(VUI.Text(image).font(.system(size: 4))), in: frame)
                }
                XCTAssertEqual(calls, 1)
                drawing.recording?.moveContents().draw(in: destination)
                let complete = DispatchSemaphore(value: 0)
                commands.addCompletedHandler { _ in complete.signal() }
                XCTAssertNoThrow(try commands.commit())
                let beforeRelease = complete.wait(timeout: .now() + 0.05)
                XCTAssertEqual(beforeRelease, .timedOut,
                    "route=\(route), recorded=\(recorded)")
                XCTAssertNoThrow(try unblock.commit())
                released = true
                if beforeRelease == .timedOut {
                    XCTAssertEqual(complete.wait(timeout: .now() + 5), .success)
                }
                let output = try pixels(destination.backdrop, device: device)
                if route == 3 {
                    XCTAssertTrue(stride(from: 0, to: output.count, by: 4).contains { output[$0] > 0 })
                } else {
                    XCTAssertEqual(output, expectedPixels(dark: false))
                }
            }
        }
    }

    func testRepeatedResolutionUsesReadDependenciesAndOneCachedImage() throws {
        let device = try device()
        let queue = try XCTUnwrap(device.renderQueue())
        // Standalone recordings select a different logical device from the
        // destination. Finish its library preload before testing consumption.
        RBDevice.sharedDevice(queue.device).rbDevice.withQueueContext {}
        let resources = SceneResources()
        for recorded in [false, true] {
            var calls = 0
            let image = VUI.Image(size: CGSize(width: 4, height: 2)) { drawing in
                calls += 1
                self.fill(&drawing)
            }
            var retained: [ImageTexture] = []
            let expectedCalls = [1, 1, 1, 2, 3, 3, 4, 4, 5]
            for (index, state) in states.enumerated() {
                let commands = try XCTUnwrap(queue.makeCommandBuffer())
                let destination = try destination(commands, resources: resources, state: state)
                let drawing = recorded ? recording(queue, resources: resources, state: state) : destination
                let resolved = drawing.resolve(image)
                let texture = try resource(resolved)
                XCTAssertEqual(calls, expectedCalls[index], "state=\(index), recorded=\(recorded)")
                XCTAssertEqual(resolved.size, CGSize(width: 4, height: 2))
                XCTAssertEqual(texture.pixelSize, CGSize(width: 4 * state.1, height: 2 * state.1))
                if index > 0 {
                    XCTAssertEqual(texture === retained.last!, expectedCalls[index] == expectedCalls[index - 1])
                }
                if index == 8 { XCTAssertFalse(texture === retained[0]) }
                retained.append(texture)
                drawing.draw(resolved, in: frame)
                drawing.recording?.moveContents().draw(in: destination)
                try wait(commands)
                XCTAssertEqual(try pixels(destination.backdrop, device: device), expectedPixels(dark: state.0 == .dark))
            }
            withExtendedLifetime(retained) {}
        }
    }

    func testNestedImagesPropagateDependenciesOnMissAndCacheHit() throws {
        let device = try device()
        let queue = try XCTUnwrap(device.renderQueue())
        // Standalone recordings select a different logical device from the
        // destination. Finish its library preload before testing consumption.
        RBDevice.sharedDevice(queue.device).rbDevice.withQueueContext {}
        let resources = SceneResources()
        for prewarm in [false, true] {
            for recorded in [false, true] {
                var innerCalls = 0, outerCalls = 0
                let inner = VUI.Image(size: CGSize(width: 4, height: 2)) { drawing in
                    innerCalls += 1
                    self.fill(&drawing)
                }
                let outer = VUI.Image(size: CGSize(width: 4, height: 2)) { drawing in
                    outerCalls += 1
                    drawing.draw(inner, in: CGRect(x: 0, y: 0, width: 4, height: 2))
                }
                for (index, state) in states.enumerated() {
                    let commands = try XCTUnwrap(queue.makeCommandBuffer())
                    let destination = try destination(commands, resources: resources, state: state)
                    let drawing = recorded ? recording(queue, resources: resources, state: state) : destination
                    if prewarm && index == 0 { _ = drawing.resolve(inner) }
                    drawing.draw(outer, in: frame)
                    XCTAssertEqual(innerCalls, [1, 1, 1, 2, 3, 3, 4, 4, 5][index], "inner state=\(index)")
                    XCTAssertEqual(outerCalls, [1, 1, 1, 2, 3, 3, 4, 4, 5][index], "outer state=\(index)")
                    drawing.recording?.moveContents().draw(in: destination)
                    try wait(commands)
                    XCTAssertEqual(try pixels(destination.backdrop, device: device), expectedPixels(dark: state.0 == .dark))
                }
            }
        }
    }

    func testCacheReplacementDiscardsDependenciesNotReadByTheNewRenderer() throws {
        let device = try device()
        let queue = try XCTUnwrap(device.renderQueue())
        var calls = 0
        let image = VUI.Image(size: CGSize(width: 4, height: 2)) { drawing in
            calls += 1
            let color: VUI.Color = drawing.environment.colorScheme == .dark ? .blue :
                (drawing.environment.layoutDirection == .leftToRight ? .red : .green)
            drawing.fill(Path(CGRect(x: 0, y: 0, width: 4, height: 2)), with: .color(color))
        }
        let resources = SceneResources()
        for (index, state) in [states[0], states[2], states[3], (.dark, 1, .leftToRight), states[0]].enumerated() {
            _ = recording(queue, resources: resources, state: state).resolve(image)
            XCTAssertEqual(calls, [1, 2, 3, 3, 4][index])
        }
        try wait(XCTUnwrap(queue.makeCommandBuffer()))
    }

    func testNestedCachedReadsFromAnotherPropertyListKeepTheParentDirty() throws {
        let device = try device()
        let queue = try XCTUnwrap(device.renderQueue())
        let resources = SceneResources()
        var childCalls = 0, parentCalls = 0
        let child = VUI.Image(size: CGSize(width: 4, height: 2)) { drawing in
            childCalls += 1
            _ = drawing.environment.colorScheme
        }
        let parent = VUI.Image(size: CGSize(width: 4, height: 2)) { drawing in
            parentCalls += 1
            _ = drawing.resolve(child)
        }
        _ = recording(queue, resources: resources, state: states[0]).resolve(child)
        let changed = recording(queue, resources: resources, state: states[2])
        for index in 0..<3 {
            _ = changed.resolve(parent)
            XCTAssertEqual(childCalls, 1)
            XCTAssertEqual(parentCalls, index + 1)
        }
        try wait(XCTUnwrap(queue.makeCommandBuffer()))
    }

    func testCachedResolutionNeedsNoQueueAndPurgedResourcesAreRegenerated() throws {
        let device = try device()
        let queue = try XCTUnwrap(device.renderQueue())
        let resources = SceneResources()
        var calls = 0
        let image = VUI.Image(size: CGSize(width: 4, height: 2)) { drawing in
            calls += 1
            self.fill(&drawing)
        }
        let source = recording(queue, resources: resources, state: states[0])
        let first = try resource(source.resolve(image))
        let withoutQueue = GraphicsContext(recording: RBDisplayList(viewport: frame), environment: environment(states[0]),
            inputs: .init(sceneResources: resources, viewport: frame, contentScaleFactor: 1, resourceCommandQueue: nil))
        XCTAssertTrue(first === (try resource(withoutQueue.resolve(image))))
        XCTAssertEqual(calls, 1)
        first.purgeResources(reason: .appTermination)
        XCTAssertFalse(first === (try resource(source.resolve(image))))
        XCTAssertEqual(calls, 2)
        try wait(XCTUnwrap(queue.makeCommandBuffer()))
    }

    private func fill(_ drawing: inout GraphicsContext) {
        let dark = drawing.environment.colorScheme == .dark
        drawing.fill(Path(CGRect(x: 0, y: 0, width: 4, height: 2)),
            with: .color(.sRGB, red: dark ? 0 : 1, green: 0, blue: dark ? 1 : 0))
    }

    private func device() throws -> GraphicsDeviceContext {
        try makeGraphicsTestDeviceContext()
    }

    private func environment(_ state: (ColorScheme, CGFloat, LayoutDirection)) -> EnvironmentValues {
        var environment = EnvironmentValues()
        environment.colorScheme = state.0
        environment.displayScale = state.1
        environment.layoutDirection = state.2
        return environment
    }

    private func recording(_ queue: CommandQueue, resources: SceneResources,
                           state: (ColorScheme, CGFloat, LayoutDirection)) -> GraphicsContext {
        GraphicsContext(recording: RBDisplayList(viewport: frame), environment: environment(state),
            inputs: .init(sceneResources: resources, viewport: frame,
                contentScaleFactor: 1, resourceCommandQueue: queue))
    }

    private func destination(_ commands: CommandBuffer, resources: SceneResources,
                             state: (ColorScheme, CGFloat, LayoutDirection)) throws -> GraphicsContext {
        let drawing = try XCTUnwrap(GraphicsContext(sceneResources: resources, environment: environment(state),
            viewport: frame, contentOffset: .zero, contentScaleFactor: 1,
            resolution: frame.size, commandBuffer: commands))
        drawing.clear(with: .clear)
        return drawing
    }

    private func resource(_ image: GraphicsContext.ResolvedImage) throws -> ImageTexture {
        guard case let .texture(resource) = image.resolved.contents else {
            throw NSError(domain: "RenderedImageCacheTests", code: 1)
        }
        return resource
    }

    private func wait(_ commands: CommandBuffer) throws {
        let complete = DispatchSemaphore(value: 0)
        commands.addCompletedHandler { _ in complete.signal() }
        XCTAssertNoThrow(try commands.commit())
        XCTAssertEqual(complete.wait(timeout: .now() + 5), .success)
    }

    private func pixels(_ texture: Texture, device: GraphicsDeviceContext) throws -> [UInt8] {
        let staging = try XCTUnwrap(device.makeCPUAccessible(texture: texture))
        let pointer = try XCTUnwrap(staging.contents())
        return Array(UnsafeRawBufferPointer(start: pointer, count: texture.width * texture.height * 4))
    }

    private func expectedPixels(dark: Bool) -> [UInt8] {
        (0..<128).flatMap { _ in dark ? [0, 0, 255, 255] as [UInt8] : [255, 0, 0, 255] }
    }
}
