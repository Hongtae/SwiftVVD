import Foundation
import Synchronization
import XCTest
@testable import VVD
@testable import VUI

final class RBRenderFrameRetirementTests: XCTestCase {
    private final class ResourceObservation {
        weak var resource: RBResource?
        weak var interface: AnyObject?
        weak var backing: AnyObject?
        let kind: String
        let isSharedBuffer: Bool

        init(_ resource: RBResource) {
            self.resource = resource
            interface = resource.object
#if os(Windows) || os(Linux) || os(Android)
            // Vulkan recordings own a storage generation independently of the
            // public Texture wrapper. Observe that existing lease weakly.
            if let view = resource.object as? VulkanImageView { backing = view.captureBacking() }
            else { backing = resource.object }
#else
            backing = resource.object
#endif
            kind = String(reflecting: type(of: resource))
            isSharedBuffer = (resource as? RBBuffer)?.isShared == true
        }
    }

    private final class Observation {
        weak var wrapper: RBDevice?
        weak var device: RBDevice.Device?
        weak var frame: RBRenderFrame?
        weak var contents: RBMovedDisplayListContents?
        weak var commands: AnyObject?
        var resources: [ResourceObservation] = []
        var sharedBuffers = 0
        var heapTextures = 0
        var heaps = 0

        func observe(_ frame: RBRenderFrame) {
            var seen: Set<ObjectIdentifier> = []
            func append(_ resource: RBResource) {
                guard seen.insert(ObjectIdentifier(resource)).inserted else { return }
                resources.append(ResourceObservation(resource))
                if (resource as? RBBuffer)?.isShared == true { sharedBuffers += 1 }
                if resource is RBTexture && resource.parent is RBResourceHeap { heapTextures += 1 }
                if resource is RBResourceHeap { heaps += 1 }
                if let parent = resource.parent { append(parent) }
            }
            let buffers = frame.bufferSnapshot
            for index in 1..<buffers.count {
                if let buffer = buffers[index]?.takeUnretainedValue() { append(buffer) }
            }
            let textures = frame.textureSnapshot
            for index in 1..<textures.count {
                let address = textures[index] & ~UInt(1)
                append(Unmanaged<RBTexture>.fromOpaque(UnsafeRawPointer(bitPattern: address)!)
                    .takeUnretainedValue())
            }
        }
    }

    // The returned recording is the only surviving execution owner. The
    // lifetime run returns no target, readback, Frame or Resource lease.
    private func prepare(_ queue: CommandQueue, gate: GPUSemaphore?, observation: Observation,
                         capturesTarget: Bool) throws -> (CommandBuffer, Texture?) {
        let owner = RBDevice(device: queue.device)
        observation.wrapper = owner
        observation.device = owner.rbDevice
        let commands = try XCTUnwrap(queue.makeCommandBuffer())
        observation.commands = commands as AnyObject
        if let gate { commands.encodeWaitSemaphore(gate, value: 1) }
        let frame = RBRenderFrame(device: owner.rbDevice, commandBuffer: commands)
        observation.frame = frame
        let extent = CGSize(width: 24, height: 32)
        let context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
            viewport: CGRect(origin: .zero, size: extent), contentOffset: .zero,
            contentScaleFactor: 1, resolution: extent, commandBuffer: commands, renderFrame: frame))
        context.clear(with: .clear)
        let recording = context.recordingContext(size: extent)
        let shaderURL = try XCTUnwrap(Bundle.module.url(forResource: "frame_owner_color.frag", withExtension: "spv"))
        recording.drawLayer { child in
            child.addFilter(.blur(radius: 2))
            let library = ShaderLibrary(url: shaderURL)
            for column in 0..<8 {
                let shader = Shader(function: ShaderFunction(library: library, name: "frame_owner_color"),
                                    arguments: [.float(Float(column & 1))])
                child.fill(Path(CGRect(x: column + 8, y: 10, width: 1, height: 12)),
                           with: .shader(shader), style: .init(antialiased: false))
            }
        }
        recording.fill(Path(CGRect(x: 2, y: 2, width: 2, height: 2)),
                       with: .color(Color(.sRGB, red: 0, green: 1, blue: 0)),
                       style: .init(antialiased: false))
        let contents = recording.recording!.moveContents()
        observation.contents = contents as? RBMovedDisplayListContents
        contents.draw(in: context)
        context.finish()
        frame.withQueueContext { observation.observe(frame) }
        return (commands, capturesTarget ? context.backdrop : nil)
    }

    @MainActor
    func testNaturalCompletionAndFinalRecordingReleaseRetireFrameResources() async throws {
        try await withGraphicsTestDeviceContext { graphics in
            let queue = try XCTUnwrap(graphics.renderQueue())
            let referenceURL = try XCTUnwrap(Bundle.module.url(forResource: "frame_group_async", withExtension: "zst"))
            let output = OutputStream.toMemory()
            guard case .success = decompress(input: InputStream(data: try Data(contentsOf: referenceURL)),
                                            output: output, algorithm: .zstd) else {
                return XCTFail("Invalid child/filter reference")
            }
            let reference = try XCTUnwrap(output.property(forKey: .dataWrittenToMemoryStreamKey) as? Data)
            let length = 24 * 32 * 4
            let offset = [8, 1025].reduce(0) { $0 + 2 * ($1 + 16) * 32 * 4 }

            var report: [[String: Any]] = []
            for order in 0..<3 {
                let gate: GPUSemaphore?
                let releaseGate: (() -> Void)?
                if order == 0 {
                    gate = nil
                    releaseGate = nil
                } else {
                    // Reuse the backend host-signal controls from the existing
                    // pending-heap guards. They own no Frame or drawing data.
#if os(macOS)
                    let metal = try XCTUnwrap(graphics.device as? MetalGraphicsDevice)
                    let event = try XCTUnwrap(metal.device.makeSharedEvent())
                    gate = MetalSemaphore(device: metal, event: event)
                    releaseGate = { event.signaledValue = 1 }
#else
                    let timeline = try XCTUnwrap(graphics.device.makeSemaphore() as? VulkanTimelineSemaphore)
                    gate = timeline
                    releaseGate = { timeline.signal(1) }
#endif
                }
                var gateReleased = false
                defer { if !gateReleased { releaseGate?() } }
                let observation = Observation()
                var (commands, target): (CommandBuffer?, Texture?) = try prepare(
                    queue, gate: gate, observation: observation, capturesTarget: order == 0)
                XCTAssertNil(observation.frame)
                XCTAssertNil(observation.wrapper)
                XCTAssertNil(observation.contents)
                XCTAssertGreaterThan(observation.sharedBuffers, 0)
                XCTAssertGreaterThan(observation.heapTextures, 0)
                XCTAssertGreaterThan(observation.heaps, 0)
                XCTAssertNotNil(observation.device)
                let completed = DispatchSemaphore(value: 0)
                let result = Mutex((count: 0, error: Optional<CommandBufferError>.none))
                commands!.addCompletedHandler { _, error in
                    result.withLock { $0 = ($0.count + 1, error) }
                    completed.signal()
                }
                XCTAssertNoThrow(try commands!.commit())
                if order == 2 { commands = nil }
                var pending: [[String: Any]] = []
                if releaseGate != nil {
                    XCTAssertEqual(completed.wait(timeout: .now() + 0.05), .timedOut)
                    XCTAssertEqual(result.withLock { $0.count }, 0)
                    XCTAssertNotNil(observation.commands)
                    XCTAssertNotNil(observation.device)
                    for resource in observation.resources {
                        XCTAssertNotNil(resource.backing, resource.kind)
                        if resource.isSharedBuffer { XCTAssertNotNil(resource.resource) }
                        pending.append(["kind": resource.kind, "resourceAlive": resource.resource != nil,
                            "interfaceAlive": resource.interface != nil, "backingAlive": resource.backing != nil])
                    }
                    releaseGate?()
                    gateReleased = true
                }
                XCTAssertEqual(completed.wait(timeout: .now() + 10), .success)
                XCTAssertEqual(result.withLock { $0.count }, 1)
                XCTAssertNil(result.withLock { $0.error })
                if let target {
                    let pixels = try readGraphicsRGBA8(target, device: graphics, clampsRGBToAlpha: false)
                    XCTAssertEqual(pixels.count, length)
                    for build in 0..<2 {
                        let original = reference[(offset + build * length)..<(offset + (build + 1) * length)]
                        XCTAssertLessThanOrEqual(zip(pixels, original).map { abs(Int($0) - Int($1)) }.max() ?? 0, 2)
                    }
                    for row in [0, 1, 30, 31] {
                        XCTAssertTrue(pixels[(row * 24 * 4)..<((row + 1) * 24 * 4)].allSatisfy { $0 == 0 })
                    }
                    if let path = ProcessInfo.processInfo.environment["VUI_FRAME_RETIREMENT_CAPTURE_DIRECTORY"] {
                        let directory = URL(fileURLWithPath: path)
                        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                        try Data(pixels).write(to: directory.appendingPathComponent("control.rgba"))
                    }
                }
                if order != 2 { XCTAssertNotNil(observation.device) }
                target = nil
                commands = nil
                let deadline = Date(timeIntervalSinceNow: 5)
                // Weak command/device references can clear before the last
                // completion captures and backend recording members retire.
                while (observation.commands != nil || observation.device != nil ||
                       observation.resources.contains {
                           $0.resource != nil || $0.interface != nil || $0.backing != nil
                       }),
                      Date() < deadline {
                    Thread.sleep(forTimeInterval: 0.001)
                }
                XCTAssertNil(observation.commands)
                XCTAssertNil(observation.device)
                for resource in observation.resources {
                    XCTAssertNil(resource.resource, "order \(order): \(resource.kind)")
                    XCTAssertNil(resource.interface, "order \(order): \(resource.kind)")
                    XCTAssertNil(resource.backing, "order \(order): \(resource.kind)")
                }
                report.append(["order": order, "capturesTarget": order == 0, "gpuGate": order != 0,
                    "sharedBuffers": observation.sharedBuffers, "heapTextures": observation.heapTextures,
                    "heaps": observation.heaps, "commandsRetired": observation.commands == nil,
                    "deviceRetired": observation.device == nil, "pending": pending,
                    "resources": observation.resources.map {
                        ["kind": $0.kind, "retired": $0.resource == nil,
                         "interfaceRetired": $0.interface == nil, "backingRetired": $0.backing == nil]
                    }])
            }
            if let path = ProcessInfo.processInfo.environment["VUI_FRAME_RETIREMENT_CAPTURE_DIRECTORY"] {
                try JSONSerialization.data(withJSONObject: report, options: [.sortedKeys])
                    .write(to: URL(fileURLWithPath: path).appendingPathComponent("retirement.json"))
            }
        }
    }
}
