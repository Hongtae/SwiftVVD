import Synchronization
import VVD
import XCTest
@testable import VUI

final class WindowFramePresentationTests: XCTestCase {
    private final class Trace: Sendable {
        let draws = Mutex<[Bool]>([])
        let acquisitions = Mutex(0)
        let presentations = Mutex(0)
    }

    // Use a real render target and command queue, but control whether the
    // window system accepts each frame without opening a desktop window.
    private final class Surface: SwapChain, @unchecked Sendable {
        let commandQueue: CommandQueue
        let target: Texture
        let trace: Trace
        let failures: Int
        let maximumBufferCount = 1
        var pixelFormat = PixelFormat.bgra8Unorm
        var displaySyncEnabled = true

        init(device: GraphicsDeviceContext, trace: Trace, failures: Int) throws {
            commandQueue = try XCTUnwrap(device.renderQueue())
            target = try XCTUnwrap(device.device.makeTexture(descriptor: .init(
                textureType: .type2D, pixelFormat: .bgra8Unorm,
                width: 32, height: 32, usage: .renderTarget)))
            self.trace = trace
            self.failures = failures
        }

        func currentRenderPassDescriptor() -> RenderPassDescriptor {
            trace.acquisitions.withLock { $0 += 1 }
            return RenderPassDescriptor(colorAttachments: [.init(
                renderTarget: target, loadAction: .clear, storeAction: .store)])
        }

        func present(waitEvents: [GPUEvent]) -> Bool {
            trace.presentations.withLock { count in
                count += 1
                return count > failures
            }
        }
    }

    @MainActor
    private func runFrames(
        on device: GraphicsDeviceContext,
        failures: Int = 0,
        closeOnTick: Int? = nil
    ) async throws -> Trace {
        let trace = Trace()
        var configuration = WindowConfiguration()
        configuration.drawEveryFrames = false
        let context = WindowContext(sceneResources: SceneResources(),
                                    baseConfiguration: configuration)
        context.updateFrame = { @Sendable _, _, _, _, draw, withContext in
            let tick = trace.draws.withLock { draws in
                draws.append(draw)
                return draws.count
            }
            if draw || tick == closeOnTick {
                withContext(.drawing(clearColor: nil)) { _ in }
            }
            if tick == closeOnTick || tick == 4 {
                // The close event can cancel a task while its frame is encoded.
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }

        var surface: Surface? = try Surface(device: device, trace: trace, failures: failures)
        weak let released = surface
        let task = context.runUpdateTask(swapChain: try XCTUnwrap(surface),
                                         pendingResourceCache: device)
        surface = nil
        await task.value
        withExtendedLifetime(context) {}
        XCTAssertNil(released)
        return trace
    }

    @MainActor
    func testCancelledUpdateSkipsPresentationAndLateAcquisition() async throws {
        let device = try await makeScopedGraphicsDevice()
        for tick in [1, 2] {
            let trace = try await runFrames(on: device, closeOnTick: tick)
            XCTAssertEqual(trace.draws.withLock { $0.count }, tick)
            XCTAssertEqual(trace.acquisitions.withLock { $0 }, 1)
            XCTAssertEqual(trace.presentations.withLock { $0 }, tick - 1)
        }
    }

    @MainActor
    func testRejectedOnDemandFrameGetsOneRetryBeforeIdling() async throws {
        let device = try await makeScopedGraphicsDevice()
        for failures in [0, 1, 4] {
            let trace = try await runFrames(on: device, failures: failures)
            XCTAssertEqual(trace.draws.withLock { $0 }, [true, failures > 0, false, false])
            let expected = failures > 0 ? 2 : 1
            XCTAssertEqual(trace.acquisitions.withLock { $0 }, expected)
            XCTAssertEqual(trace.presentations.withLock { $0 }, expected)
        }
    }
}
