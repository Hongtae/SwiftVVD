import Foundation
import Dispatch
import Synchronization
import XCTest
import VVD
@testable import VUI

final class NamedImageUploadTests: XCTestCase {
    private final class CountingQueue: CommandQueue {
        let base: CommandQueue
        var device: GraphicsDevice { base.device }
        var flags: CommandQueueFlags { base.flags }
        private let count = Mutex(0)
        var commandBuffers: Int { count.withLock { $0 } }
        init(_ base: CommandQueue) { self.base = base }
        func makeCommandBuffer() -> CommandBuffer? {
            count.withLock { $0 += 1 }
            return base.makeCommandBuffer()
        }
        @MainActor
        func makeSwapChain(target: any VVD.Window) -> SwapChain? { base.makeSwapChain(target: target) }
    }
    @MainActor
    func testDependencyOnlyBuffersSubmitWaitsAndSignals() async throws {
        try await withGraphicsTestDeviceContext { device in
            let waiting = try XCTUnwrap(device.renderQueue())
            guard let signaling = device.device.makeCommandQueue(flags: .render) else {
                throw XCTSkip("The device has no second render queue for an independent semaphore gate")
            }
            for tailAfterSignal in [false, true] {
                let gate = try XCTUnwrap(device.device.makeSemaphore())
                let intermediate = try XCTUnwrap(device.device.makeSemaphore())
                let commands = try XCTUnwrap(waiting.makeCommandBuffer())
                let unblock = try XCTUnwrap(signaling.makeCommandBuffer())
                unblock.encodeSignalSemaphore(gate, value: 1)
                var released = false
                defer { if !released { XCTAssertNoThrow(try unblock.commit()) } }
                if tailAfterSignal { commands.encodeSignalSemaphore(intermediate, value: 1) }
                commands.encodeWaitSemaphore(gate, value: 1)
                let completed = DispatchSemaphore(value: 0)
                commands.addCompletedHandler { @Sendable _ in completed.signal() }
                var submitted = false
                do {
                    try commands.commit()
                    submitted = true
                } catch {
                    XCTFail("Submission failed: \(error)")
                }
                XCTAssertTrue(submitted)
                guard submitted else { continue }
                XCTAssertEqual(completed.wait(timeout: .now() + 0.05), .timedOut)
                XCTAssertNoThrow(try unblock.commit())
                released = true
                XCTAssertEqual(completed.wait(timeout: .now() + 10), .success)
            }
        }
    }

    @MainActor
    func testCachedBitmapPreparationUsesConsumingQueueAcrossDrawingAndReplay() async throws {
        try await withGraphicsTestDeviceContext { device in
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("named-upload-\(UUID().uuidString).bundle")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: directory) }
            let bytes = Data(Array(repeating: [UInt8(255), 0, 0, 255], count: 4).flatMap { $0 })
            let bitmap = VVD.Image(width: 2, height: 2, pixelFormat: .rgba8, data: bytes)
            try XCTUnwrap(bitmap.encode(format: .png)).write(to: directory.appendingPathComponent("sample.png"))
            let bundle = try XCTUnwrap(Bundle(url: directory))
            let consumer = try XCTUnwrap(device.renderQueue())
            let producer = CountingQueue(consumer)
            let viewport = CGRect(x: 0, y: 0, width: 8, height: 8)
            for tiled in [false, true] {
                for recorded in [false, true] {
                    let resources = SceneResources()
                    let inputs = GraphicsContext.DrawingInputs(sceneResources: resources,
                        viewport: viewport, contentScaleFactor: 1, resourceCommandQueue: producer)
                    let source = GraphicsContext(recording: RBDisplayList(viewport: viewport),
                        environment: .init(), inputs: inputs)
                    let image = VUI.Image("sample.png", bundle: bundle)
                    let first = source.resolve(image)
                    let cached = source.resolve(image)
                    XCTAssertTrue(first.resolved.sourceResource === cached.resolved.sourceResource)
                    XCTAssertNil(first.texture)
                    XCTAssertEqual(cached.size, CGSize(width: 2, height: 2))
                    let commands = try XCTUnwrap(consumer.makeCommandBuffer())
                    let destination = try XCTUnwrap(GraphicsContext(sceneResources: resources,
                        environment: .init(), viewport: viewport, contentOffset: .zero,
                        contentScaleFactor: 1, resolution: viewport.size, commandBuffer: commands))
                    destination.clear(with: .clear)
                    let drawing = recorded ? GraphicsContext(recording: RBDisplayList(viewport: viewport),
                        environment: .init(), inputs: inputs) : destination
                    if tiled {
                        drawing.fill(Path(viewport), with: .tiledImage(image))
                    } else {
                        drawing.draw(cached, in: viewport)
                    }
                    drawing.recording?.moveContents().draw(in: destination)
                    let completed = DispatchSemaphore(value: 0)
                    commands.addCompletedHandler { @Sendable _ in completed.signal() }
                    XCTAssertNoThrow(try commands.commit())
                    XCTAssertEqual(completed.wait(timeout: .now() + 10), .success)
                    XCTAssertEqual(producer.commandBuffers,0)
                    let output = try readGraphicsRGBA8(destination.backdrop, device: device)
                    XCTAssertEqual(output, Array(repeating: [UInt8(255), 0, 0, 255], count: 64).flatMap { $0 })
                }
            }
        }
    }
}
