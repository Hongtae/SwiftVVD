import XCTest
import VVD
@testable import VUI

final class GraphicsContextTransparentFillTests: XCTestCase {
    private final class PaintCalls: @unchecked Sendable {
        var count = 0
        var color = VUI.Color.clear
    }
    private struct WatchedStyle: ShapeStyle {
        let calls: PaintCalls
        func _apply(to shape: inout _ShapeStyle_Shape) {
            calls.count += 1
            shape.resolvedShading = .color(calls.color)
        }
    }
    private func context(_ buffer: any CommandBuffer, scale: CGFloat = 1,
                         msaa: Bool = true, size: CGSize = CGSize(width: 32, height: 32)) throws -> GraphicsContext {
        var environment = EnvironmentValues()
        environment.disableMSAA = !msaa
        return try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: environment,
            viewport: CGRect(origin: .zero, size: size * scale),
            contentOffset: .zero, contentScaleFactor: scale,
            resolution: size * scale, commandBuffer: buffer))
    }
    private var path: Path {
        Path(roundedRect: CGRect(x: 3.25, y: 4.5, width: 21.5, height: 19.25),
             cornerRadius: 3.5)
    }

    func testRecordedTransparentFillRetainsResolvedPaint() throws {
        let device = try makeGraphicsTestDeviceContext()
        let queue = try XCTUnwrap(device.renderQueue())
        let buffer = try XCTUnwrap(queue.makeCommandBuffer())
        let context = try context(buffer)
        let calls = PaintCalls()
        let shading = GraphicsContext.Shading.style(WatchedStyle(calls: calls))
        context.fill(path, with: shading)
        XCTAssertEqual(calls.count, 1)
        XCTAssertEqual(context.contentBoundingRect, path.boundingBoxOfPath)

        let recording = context.recordingContext(size: CGSize(width: 32, height: 32))
        recording.fill(path, with: shading)
        let recorded = try XCTUnwrap(recording.recording)
        XCTAssertEqual(recorded.items.count, 1)
        XCTAssertEqual(calls.count, 2)
        recorded.draw(in: context)
        XCTAssertEqual(calls.count, 2)

        calls.color = .red
        let moved = recorded.moveContents()
        moved.draw(in: context)
        XCTAssertEqual(calls.count, 2)
        context.fill(path, with: shading)
        XCTAssertEqual(calls.count, 3)
        XCTAssertEqual(context.contentBoundingRect, path.boundingBoxOfPath)
    }

    func testEmptyAndRejectedFillsResolveStyleBeforeGeometryRejection() throws {
        let device = try makeGraphicsTestDeviceContext()
        let queue = try XCTUnwrap(device.renderQueue())
        let context = try context(try XCTUnwrap(queue.makeCommandBuffer()))
        let calls = PaintCalls()
        let shading = GraphicsContext.Shading.style(WatchedStyle(calls: calls))
        context.fill(Path(), with: shading)
        context.fill(Path(ellipseIn: CGRect(x: 80, y: 0, width: 10, height: 10)), with: shading)
        XCTAssertEqual(calls.count, 2)
    }

    @MainActor
    func testTransparentPathPreservesZeroAlphaBackdrop() async throws {
        try await withGraphicsTestDeviceContext { device in
            XCTAssertTrue(RenderDeviceResources.cache(in: device))
            let queue = try XCTUnwrap(device.renderQueue())
            let size = CGSize(width: 31, height: 29)
            let color = BackendColor(r: 38.0 / 255, g: 102.0 / 255, b: 178.0 / 255, a: 0)
            let pixel: [UInt8] = [38, 102, 178, 0]
            for scale: CGFloat in [1, 2] {
                let count = Int(size.width * scale) * Int(size.height * scale)
                let expected = Array(repeating: pixel, count: count).flatMap { $0 }
                for (msaa, replay) in [(false, false), (false, true), (true, false), (true, true)] {
                    for expandsAlpha in [false, true] {
                        let buffer = try XCTUnwrap(queue.makeCommandBuffer())
                        var target = try context(buffer, scale: scale, msaa: msaa, size: size)
                        target.clear(with: color)
                        func fill(in context: inout GraphicsContext) {
                            if expandsAlpha {
                                var matrix = ColorMatrix.identity
                                matrix.a5 = 0.25
                                context.addFilter(.colorMatrix(matrix))
                            }
                            context.fill(path, with: .color(.clear))
                        }
                        if replay {
                            var recording = target.recordingContext(size: size)
                            fill(in: &recording)
                            try XCTUnwrap(recording.recording).moveContents().draw(in: target)
                        } else {
                            fill(in: &target)
                        }
                        target.finish()
                        let done = expectation(description: "Transparent Path readback")
                        buffer.addCompletedHandler { _, error in
                            XCTAssertNil(error)
                            done.fulfill()
                        }
                        try buffer.commit()
                        wait(for: [done], timeout: 10)
                        let rgba = try readGraphicsRGBA8(target.backdrop, device: device, clampsRGBToAlpha: false)
                        XCTAssertTrue(rgba == expected,
                            "scale=\(scale) msaa=\(msaa) replay=\(replay) expandsAlpha=\(expandsAlpha)")
                    }
                }
            }
        }
    }
}
