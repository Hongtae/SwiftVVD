import Foundation
import VVD
import XCTest
@testable import VUI

final class GraphicsContextSolidColorTransportTests: XCTestCase {
    private var retainedDeviceResources: AnyObject?

    private func render(format: PixelFormat, recorded: Bool,
                        device: GraphicsDeviceContext,
                        draw: (inout GraphicsContext) -> Void) throws -> [Float] {
        let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
        let size = CGSize(width: 32, height: 24)
        var context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
            viewport: CGRect(origin: .zero, size: size), contentOffset: .zero,
            contentScaleFactor: 1, resolution: size, commandBuffer: commands, colorFormat: format))
        retainedDeviceResources = context.deviceResources
        context.clear(with: .clear)
        if recorded {
            var recorder = context.recordingContext(size: size)
            draw(&recorder)
            recorder.recording!.moveContents().draw(in: context)
        } else {
            draw(&context)
        }
        context.finish()
        let done = expectation(description: "solid color transport")
        commands.addCompletedHandler { _ in done.fulfill() }
        XCTAssertNoThrow(try commands.commit())
        wait(for: [done], timeout: 10)
        let staging = try XCTUnwrap(device.makeCPUAccessible(texture: context.backdrop))
        let contents = try XCTUnwrap(staging.contents())
        let count = 32 * 24 * 4
        if format == .rgba16Float {
            return UnsafeBufferPointer(start: contents.assumingMemoryBound(to: Float16.self),
                                       count: count).map(Float.init)
        }
        return Array(UnsafeBufferPointer(start: contents.assumingMemoryBound(to: Float.self), count: count))
    }

    @MainActor
    func testPreparedConstantsRetainNonfiniteAndHalfValues() async throws {
        let cases: [(SIMD4<Float>, RBColorSpace, SIMD4<Float>)] = [
            (SIMD4(.nan, .nan, .nan, 1), .sRGB, SIMD4(.nan, .nan, .nan, 1)),
            (SIMD4(.infinity, .infinity, .infinity, 1), .sRGB,
             SIMD4(.infinity, .infinity, .infinity, 1)),
            (SIMD4(-1, -1, -1, 1), .sRGB, SIMD4(1, 0, 1, 1)),
            (SIMD4(-2, -2, -2, 1), .sRGB, SIMD4(-2, -2, -2, 1)),
            (SIMD4(.nan, .nan, .nan, .nan), .sRGB, SIMD4(.nan, .nan, .nan, .nan)),
            (SIMD4(0.25, 0.25, 0.25, 1),
             .linearSRGB, SIMD4(0.5380859375, 0.5380859375, 0.5380859375, 1)),
            (SIMD4(0.5, 0.5, 0.5, 0.5), .linearSRGB,
             SIMD4(0.368408203125, 0.368408203125, 0.368408203125, 0.5))
        ]
        try await withGraphicsTestDeviceContext { device in
            defer { retainedDeviceResources = nil }
            for format: PixelFormat in [.rgba16Float, .rgba32Float] {
                for (index, entry) in cases.enumerated() {
                    var previous: [Float]?
                    for recorded in [false, true] {
                        let pixels = try render(format: format, recorded: recorded, device: device) { context in
                            let paint = RBFill.Color(value: RecordedColor(entry.0, colorSpace: entry.1))
                            context.fill(Path(CGRect(x: 0, y: 0, width: 32, height: 24)),
                                with: .init(storage: .resolved(.fillColor(paint))),
                                style: FillStyle(antialiased: false))
                        }
                        for component in pixels.indices {
                            let expected = entry.2[component % 4]
                            XCTAssertTrue(expected.isNaN ? pixels[component].isNaN : pixels[component] == expected,
                                "constant=\(index) format=\(format) component=\(component)")
                            if let previous {
                                XCTAssertTrue(previous[component].isNaN ? pixels[component].isNaN
                                    : pixels[component] == previous[component])
                            }
                        }
                        previous = pixels
                    }
                }
            }
        }
    }

    @MainActor
    func testTransparentScalarPaintPreservesOpaqueBackdrop() async throws {
        try await withGraphicsTestDeviceContext { device in
            defer { retainedDeviceResources = nil }
            for recorded in [false, true] {
                for layer in [false, true] {
                    for filter: GraphicsContext.Filter in [.brightness(.infinity), .grayscale(.nan)] {
                        let pixels = try render(format: .rgba16Float, recorded: recorded, device: device) { context in
                            let path = Path(CGRect(x: 0, y: 0, width: 32, height: 24))
                            context.fill(path, with: .color(Color(.sRGB, red: 0, green: 1, blue: 0)),
                                         style: FillStyle(antialiased: false))
                            context.addFilter(filter)
                            let paint = { (context: inout GraphicsContext) in
                                context.fill(path, with: .color(Color(.sRGB, white: 0.5, opacity: 0)),
                                             style: FillStyle(antialiased: false))
                            }
                            if layer { context.drawLayer(content: paint) } else { paint(&context) }
                        }
                        for component in pixels.indices {
                            XCTAssertEqual(pixels[component], component % 4 == 1 || component % 4 == 3 ? 1 : 0)
                        }
                    }
                }
            }
        }
    }
}
