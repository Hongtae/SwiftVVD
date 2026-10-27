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

    func testOnlyNaturalSizeRastersAreCachedSeparatelyForColorAndMask() throws {
        guard let device = makeGraphicsDeviceContext(api: .metal) else {
            throw XCTSkip("Metal graphics device unavailable")
        }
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
        XCTAssertEqual(mask.texture?.pixelFormat, .r8Unorm)
        XCTAssertEqual(color.texture?.pixelFormat, .rgba8Unorm)

        let resized = CGSize(width: 10.1, height: 5.1)
        let first = try XCTUnwrap(layer.image(size: resized, imageScale: 1.25, prefersMask: false, in: context))
        let second = try XCTUnwrap(layer.image(size: resized, imageScale: 1.25, prefersMask: false, in: context))
        XCTAssertEqual(first.pixelSize, CGSize(width: 13, height: 7))
        XCTAssertFalse(first === second)
        XCTAssertTrue(color === layer.image(size: frame.size, imageScale: 1, prefersMask: false, in: context))

        // Finish the producer queue before CPU readback on a separate queue.
        let complete = DispatchSemaphore(value: 0)
        let commands = try XCTUnwrap(queue.makeCommandBuffer())
        commands.addCompletedHandler { _ in complete.signal() }
        XCTAssertNoThrow(try commands.commit())
        XCTAssertEqual(complete.wait(timeout: .now() + 5), .success)
        let staging = try XCTUnwrap(device.makeCPUAccessible(texture: try XCTUnwrap(mask.texture)))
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
