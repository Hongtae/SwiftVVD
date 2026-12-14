import Foundation
import VVD
import XCTest
@testable import VUI

final class SymbolImageCacheTests: XCTestCase {
    func testNaturalRasterRejectsPurgedResourcesAndSwitchesBetweenDevices() throws {
        guard let firstDevice = makeGraphicsDeviceContext(api: .metal),
              let secondDevice = makeGraphicsDeviceContext(api: .metal) else {
            throw XCTSkip("Metal graphics device unavailable")
        }
        XCTAssertFalse(firstDevice.device as AnyObject === secondDevice.device as AnyObject)
        let firstQueue = try XCTUnwrap(firstDevice.renderQueue())
        let secondQueue = try XCTUnwrap(secondDevice.renderQueue())
        let firstContext = makeContext(queue: firstQueue)
        let secondContext = makeContext(queue: secondQueue)
        let image = firstContext.resolve(Image(systemName: "heart.fill")).resolved
        let first = try XCTUnwrap(image.render(at: image.size, prefersMask: false, in: firstContext))
        XCTAssertTrue(first === image.render(at: image.size, prefersMask: false, in: firstContext))
        try waitForQueue(firstQueue)

        first.purgeResources(reason: .lowMemory)
        XCTAssertTrue(first === image.render(at: image.size, prefersMask: false, in: firstContext))
        first.purgeResources(reason: .appTermination)
        XCTAssertNil(first.texture)
        let regenerated = try XCTUnwrap(image.render(at: image.size, prefersMask: false, in: firstContext))
        XCTAssertFalse(first === regenerated)
        XCTAssertEqual(first.pixelSize, regenerated.pixelSize)

        let otherDevice = try XCTUnwrap(image.render(at: image.size, prefersMask: false, in: secondContext))
        XCTAssertFalse(otherDevice === regenerated)
        XCTAssertTrue(regenerated === image.render(at: image.size, prefersMask: false, in: firstContext))
        try waitForQueue(firstQueue)
        try waitForQueue(secondQueue)
        XCTAssertTrue(otherDevice.texture?.device as AnyObject? === secondDevice.device as AnyObject)

        for (graphics, raster) in [(firstDevice, regenerated), (secondDevice, otherDevice)] {
            let texture = try XCTUnwrap(raster.texture)
            let staging = try XCTUnwrap(graphics.makeCPUAccessible(texture: texture))
            let pointer = try XCTUnwrap(staging.contents())
            let offset = (texture.height / 2 * texture.width + texture.width / 2) * 4
            XCTAssertEqual(Array(UnsafeRawBufferPointer(start: pointer.advanced(by: offset), count: 4)),
                [0, 0, 0, 255])
        }
    }

    private func makeContext(queue: CommandQueue) -> GraphicsContext {
        let frame = CGRect(x: 0, y: 0, width: 16, height: 16)
        var environment = EnvironmentValues()
        environment.font = .system(size: 12)
        return GraphicsContext(recording: RBDisplayList(viewport: frame), environment: environment,
            inputs: .init(sceneResources: SceneResources(), viewport: frame,
                contentScaleFactor: 1, resourceCommandQueue: queue))
    }

    private func waitForQueue(_ queue: CommandQueue) throws {
        RBDevice.sharedDevice(queue.device).rbDevice.withQueueContext {}
        let complete = DispatchSemaphore(value: 0)
        let commands = try XCTUnwrap(queue.makeCommandBuffer())
        commands.addCompletedHandler { _ in complete.signal() }
        XCTAssertNoThrow(try commands.commit())
        XCTAssertEqual(complete.wait(timeout: .now() + 5), .success)
    }
}
