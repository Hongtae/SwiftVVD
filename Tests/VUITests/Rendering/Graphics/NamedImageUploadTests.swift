import Foundation
import Dispatch
import XCTest
import VVD
@testable import VUI

final class NamedImageUploadTests: XCTestCase {
    @MainActor
    func testDependencyOnlyBuffersSubmitWaitsAndSignals() async throws {
        try await withGraphicsTestDeviceContext { device in
            let waiting = try XCTUnwrap(device.device.makeCommandQueue(flags: .render))
            let signaling = try XCTUnwrap(device.device.makeCommandQueue(flags: .render))
            for tailAfterSignal in [false, true] {
                let gate = try XCTUnwrap(device.device.makeSemaphore())
                let intermediate = try XCTUnwrap(device.device.makeSemaphore())
                let commands = try XCTUnwrap(waiting.makeCommandBuffer())
                let unblock = try XCTUnwrap(signaling.makeCommandBuffer())
                unblock.encodeSignalSemaphore(gate, value: 1)
                var released = false
                defer { if !released { unblock.commit() } }
                if tailAfterSignal { commands.encodeSignalSemaphore(intermediate, value: 1) }
                commands.encodeWaitSemaphore(gate, value: 1)
                let completed = DispatchSemaphore(value: 0)
                commands.addCompletedHandler { _ in completed.signal() }
                let submitted = commands.commit()
                XCTAssertTrue(submitted)
                guard submitted else { continue }
                XCTAssertEqual(completed.wait(timeout: .now() + 0.05), .timedOut)
                XCTAssertTrue(unblock.commit())
                released = true
                XCTAssertEqual(completed.wait(timeout: .now() + 10), .success)
            }
        }
    }

    @MainActor
    func testCachedBitmapUploadCompletesBeforeCrossQueueDrawingAndReplay() async throws {
        try await withGraphicsTestDeviceContext { device in
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("named-upload-\(UUID().uuidString).bundle")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: directory) }
            let bytes = Data(Array(repeating: [UInt8(255), 0, 0, 255], count: 4).flatMap { $0 })
            let bitmap = VVD.Image(width: 2, height: 2, pixelFormat: .rgba8, data: bytes)
            try XCTUnwrap(bitmap.encode(format: .png)).write(to: directory.appendingPathComponent("sample.png"))
            let bundle = try XCTUnwrap(Bundle(url: directory))
            let producer = try XCTUnwrap(device.device.makeCommandQueue(flags: .render))
            let consumer = try XCTUnwrap(device.device.makeCommandQueue(flags: .render))
            let release = try XCTUnwrap(device.device.makeCommandQueue(flags: .render))
            let viewport = CGRect(x: 0, y: 0, width: 8, height: 8)
            for tiled in [false, true] {
                for recorded in [false, true] {
                    let resources = SceneResources()
                    let inputs = GraphicsContext.DrawingInputs(sceneResources: resources,
                        viewport: viewport, contentScaleFactor: 1, resourceCommandQueue: producer)
                    let source = GraphicsContext(recording: RBDisplayList(viewport: viewport),
                        environment: .init(), inputs: inputs)
                    let gate = try XCTUnwrap(device.device.makeSemaphore())
                    let blocked = try XCTUnwrap(producer.makeCommandBuffer())
                    blocked.encodeWaitSemaphore(gate, value: 1)
                    XCTAssertTrue(blocked.commit())
                    let unblock = try XCTUnwrap(release.makeCommandBuffer())
                    unblock.encodeSignalSemaphore(gate, value: 1)
                    var released = false
                    defer { if !released { unblock.commit() } }
                    let image = VUI.Image("sample.png", bundle: bundle)
                    let first = source.resolve(image)
                    let cached = source.resolve(image)
                    XCTAssertTrue(first.texture as AnyObject? === cached.texture as AnyObject?)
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
                    commands.addCompletedHandler { _ in completed.signal() }
                    XCTAssertTrue(commands.commit())
                    let premature = completed.wait(timeout: .now() + 0.05)
                    XCTAssertEqual(premature, .timedOut, "tiled=\(tiled), recorded=\(recorded)")
                    XCTAssertTrue(unblock.commit())
                    released = true
                    if premature == .timedOut {
                        XCTAssertEqual(completed.wait(timeout: .now() + 10), .success)
                    }
                    let output = try readGraphicsRGBA8(destination.backdrop, device: device)
                    XCTAssertEqual(output, Array(repeating: [UInt8(255), 0, 0, 255], count: 64).flatMap { $0 })
                }
            }
        }
    }
}
