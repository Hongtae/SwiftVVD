import Foundation
import VVD
import XCTest
@testable import VUI

final class VectorImageLayerTests: XCTestCase {
    func testLayerIdentityIgnoresResourceLocationAndName() throws {
        let document = try makeDocument()
        let layer = VectorImageLayer(SVGImageContents(document))
        var copy = layer
        copy.location = .bundle(.main)
        copy.name = "renamed"
        XCTAssertEqual(layer, copy)
        XCTAssertEqual(Set([layer, copy]).count, 1)
        XCTAssertNotEqual(layer, VectorImageLayer(SVGImageContents(document)))
        XCTAssertTrue(layer.displayList === copy.displayList)
        XCTAssertFalse(layer.displayList.isEmpty)
    }

    @MainActor
    func testPendingNaturalRastersKeepTheirHeadersUntilTheProducerRuns() async throws {
        try await withGraphicsTestDeviceContext { device in
            let queue = try XCTUnwrap(device.renderQueue())
            let frame = CGRect(x: 0, y: 0, width: 8, height: 4)
            var environment = EnvironmentValues()
            environment.font = .system(size: 12)
            let context = GraphicsContext(recording: RBDisplayList(viewport: frame), environment: environment,
                inputs: .init(sceneResources: SceneResources(), viewport: frame,
                              contentScaleFactor: 1, resourceCommandQueue: queue))
            let layer = VectorImageLayer(SVGImageContents(try makeDocument()))
            let images = [nil, 0.5].map {
                context.resolve(Image(systemName: "heart.fill", variableValue: $0)).resolved
            }

            // Queue the gate ahead of every producer. Reusing the same header
            // must not require any of these jobs to submit their backing.
            let producer = RBDevice.sharedDevice(queue.device).rbDevice
            let release = DispatchSemaphore(value: 0)
            producer.queue.async {
                XCTAssertEqual(release.wait(timeout: .now() + 15), .success)
            }
            var headers: [ImageTexture] = []
            defer {
                release.signal()
                producer.withQueueContext {}
                // Catalog entries can outlive the device created by this test.
                for header in headers { header.purgeResources(reason: .appTermination) }
            }

            for mask in [false, true] {
                let first = try XCTUnwrap(layer.image(size: frame.size, imageScale: 1,
                                                     prefersMask: mask, in: context))
                XCTAssertTrue(first === layer.image(size: frame.size, imageScale: 2,
                                                    prefersMask: mask, in: context))
            }
            for image in images {
                let first = try XCTUnwrap(image.render(at: image.size, prefersMask: false, in: context))
                headers.append(first)
                let next = try XCTUnwrap(image.render(at: image.size, prefersMask: false, in: context))
                headers.append(next)
                XCTAssertTrue(first === next)
            }
        }
    }

    func testOnlyNaturalSizeRastersAreCachedSeparatelyForColorAndMask() throws {
        let device = try makeGraphicsTestDeviceContext()
        let queue = try XCTUnwrap(device.renderQueue())
        let frame = CGRect(x: 0, y: 0, width: 8, height: 4)
        let context = GraphicsContext(recording: RBDisplayList(viewport: frame), environment: EnvironmentValues(),
            inputs: .init(sceneResources: SceneResources(), viewport: frame,
                contentScaleFactor: 1, resourceCommandQueue: queue))
        let layer = VectorImageLayer(SVGImageContents(try makeDocument()))
        let color = try XCTUnwrap(layer.image(size: frame.size, imageScale: 1, prefersMask: false, in: context))
        XCTAssertTrue(color === layer.image(size: frame.size, imageScale: 2, prefersMask: false, in: context))
        XCTAssertEqual(color.pixelSize, frame.size)
        let mask = try XCTUnwrap(layer.image(size: frame.size, imageScale: 1, prefersMask: true, in: context))
        XCTAssertTrue(mask === layer.image(size: frame.size, imageScale: 2, prefersMask: true, in: context))
        XCTAssertFalse(mask === color)
        RBDevice.sharedDevice(queue.device).rbDevice.withQueueContext {}
        XCTAssertEqual(mask.texture?.pixelFormat, .r8Unorm)
        XCTAssertEqual(color.texture?.pixelFormat, .rgba8Unorm)

        let resized = CGSize(width: 10.1, height: 5.1)
        let first = try XCTUnwrap(layer.image(size: resized, imageScale: 1.25, prefersMask: false, in: context))
        let second = try XCTUnwrap(layer.image(size: resized, imageScale: 1.25, prefersMask: false, in: context))
        XCTAssertEqual(first.pixelSize, CGSize(width: 13, height: 7))
        XCTAssertFalse(first === second)
        XCTAssertTrue(color === layer.image(size: frame.size, imageScale: 1, prefersMask: false, in: context))

        // Queue the sampling pass after the producer, then wait for it before CPU readback.
        RBDevice.sharedDevice(queue.device).rbDevice.withQueueContext {}
        let complete = DispatchSemaphore(value: 0)
        let commands = try XCTUnwrap(queue.makeCommandBuffer())
        let receiver = try XCTUnwrap(GraphicsContext(
            sceneResources: SceneResources(),
            environment: EnvironmentValues(),
            viewport: frame,
            contentOffset: .zero,
            contentScaleFactor: 1,
            resolution: frame.size,
            commandBuffer: commands))
        let readable = try readableMask(try XCTUnwrap(mask.texture), in: receiver)
        commands.addCompletedHandler { _ in complete.signal() }
        XCTAssertNoThrow(try commands.commit())
        XCTAssertEqual(complete.wait(timeout: .now() + 5), .success)
        let staging = try XCTUnwrap(device.makeCPUAccessible(texture: readable))
        let pointer = try XCTUnwrap(staging.contents())
        let alpha = Array(UnsafeRawBufferPointer(start: pointer, count: 8 * 4))
        XCTAssertEqual(alpha, (0..<32).map { $0 % 8 < 4 ? UInt8(255) : UInt8(128) })

        color.purgeResources(reason: .appTermination)
        let regenerated = try XCTUnwrap(layer.image(size: frame.size, imageScale: 2, prefersMask: false, in: context))
        XCTAssertFalse(regenerated === color)
        XCTAssertEqual(regenerated.pixelSize, CGSize(width: 16, height: 8))
        XCTAssertTrue(mask === layer.image(size: frame.size, imageScale: 1, prefersMask: true, in: context))
    }

    func testRenderedSizeKeepsUnrotatedNaturalSizeForTileAndCapInsets() {
        for orientation in Image.Orientation.allCases {
            var image = GraphicsImage(contents: nil, scale: 2,
                unrotatedPixelSize: CGSize(width: 8, height: 4), orientation: orientation)
            XCTAssertNil(image.renderedSize(at: image.size))
            let resized = CGSize(width: 12, height: 6)
            let swaps = orientation.rawValue >= Image.Orientation.left.rawValue
            let expected = swaps ? CGSize(width: 6, height: 12) : resized
            XCTAssertEqual(image.renderedSize(at: resized), expected)
            image.resizingInfo = .init(capInsets: .init(), mode: .stretch)
            XCTAssertEqual(image.renderedSize(at: resized), expected)
            image.resizingInfo = .init(capInsets: .init(), mode: .tile)
            XCTAssertNil(image.renderedSize(at: resized))
            image.resizingInfo = .init(capInsets: .init(top: 1, leading: 0, bottom: 0, trailing: 0), mode: .stretch)
            XCTAssertNil(image.renderedSize(at: resized))
        }
    }

    private func makeDocument() throws -> SVG {
        try SVG(source: """
            <svg width="8" height="4" viewBox="0 0 8 4"><path fill="#ff0000" d="M0 0H4V4H0Z"/><path fill="#0000ff" fill-opacity="0.5" d="M4 0H8V4H4Z"/></svg>
            """)
    }
}
