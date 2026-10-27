import Foundation
import VVD
import XCTest
@testable import VUI

final class GraphicsContextStrokeScaleTests: XCTestCase {
    private var device: GraphicsDeviceContext!
    private var retainedDeviceResources: AnyObject?

    @MainActor
    private func withDevice(_ body: () throws -> Void) async throws {
        try await withGraphicsTestDeviceContext { input in
            device = input
            defer {
                retainedDeviceResources = nil
                device = nil
            }
            try body()
        }
    }

    private func render(factor: CGFloat, scale: CGFloat = 1, recorded: Bool,
                        cap: CGLineCap = .butt, dash: [CGFloat] = [],
                        corner: Bool = false, phase: CGFloat = 0) throws -> [UInt8] {
        let size = CGSize(width: 64, height: 48)
        let resolution = CGSize(width: size.width * scale, height: size.height * scale)
        let queue = try XCTUnwrap(device.renderQueue())
        let commands = try XCTUnwrap(queue.makeCommandBuffer())
        var context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
            viewport: CGRect(origin: .zero, size: resolution), contentOffset: .zero,
            contentScaleFactor: scale, resolution: resolution, commandBuffer: commands))
        retainedDeviceResources = context.deviceResources
        context.clear(with: .clear)
        func paint(_ context: inout GraphicsContext) {
            context.scaleBy(x: factor, y: factor)
            var path = Path()
            path.move(to: CGPoint(x: 16 / factor, y: 24 / factor))
            path.addLine(to: CGPoint(x: 48 / factor, y: 24 / factor))
            if corner { path.addLine(to: CGPoint(x: 48 / factor, y: 40 / factor)) }
            context.stroke(path, with: .color(.white), style: StrokeStyle(
                lineWidth: 8 / factor, lineCap: cap, lineJoin: .round,
                dash: dash.map { $0 / factor }, dashPhase: phase / factor))
        }
        if recorded {
            var recorder = context.recordingContext(size: size)
            paint(&recorder)
            recorder.recording!.moveContents().draw(in: context)
        } else { paint(&context) }
        let done = expectation(description: "stroke scale readback")
        commands.addCompletedHandler { _ in done.fulfill() }
        XCTAssertNoThrow(try commands.commit())
        wait(for: [done], timeout: 10)
        let staging = try XCTUnwrap(device.makeCPUAccessible(texture: context.backdrop))
        return Array(UnsafeRawBufferPointer(start: try XCTUnwrap(staging.contents()),
            count: Int(resolution.width * resolution.height) * 4))
    }

    private func assertSamePixels(_ actual: [UInt8], _ expected: [UInt8], _ label: String,
                                  file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(actual.count, expected.count, file: file, line: line)
        let maximum = zip(actual, expected).map { abs(Int($0) - Int($1)) }.max() ?? 0
        XCTAssertEqual(maximum, 0, label, file: file, line: line)
    }

    @MainActor
    func testUniformScalePreservesDashAndPhaseAtBothPixelDensities() async throws {
        try await withDevice {
            for scale: CGFloat in [1, 2] {
                for (dash, phase): ([CGFloat], CGFloat) in [([8, 8], 0), ([8, 4, 2], -3)] {
                    let reference = try render(factor: 1, scale: scale, recorded: false, dash: dash, phase: phase)
                    for recorded in [false, true] {
                        for factor: CGFloat in [0.25, 2, 16] {
                            let pixels = try render(factor: factor, scale: scale, recorded: recorded, dash: dash, phase: phase)
                            assertSamePixels(pixels, reference, "dash scale=\(scale) factor=\(factor) recorded=\(recorded)")
                        }
                    }
                }
            }
        }
    }

    @MainActor
    func testUniformScalePreservesRoundCapsAndJoins() async throws {
        try await withDevice {
            for scale: CGFloat in [1, 2] {
                for corner in [false, true] {
                    let reference = try render(factor: 1, scale: scale, recorded: false, cap: .round, corner: corner)
                    for recorded in [false, true] {
                        for factor: CGFloat in [0.25, 2, 16] {
                            let pixels = try render(factor: factor, scale: scale, recorded: recorded, cap: .round, corner: corner)
                            assertSamePixels(pixels, reference, "round scale=\(scale) factor=\(factor) recorded=\(recorded)")
                            let index = (Int(24 * scale) * Int(64 * scale) + Int(14 * scale)) * 4 + 3
                            XCTAssertEqual(pixels[index], 255, "round cap interior")
                        }
                    }
                }
            }
        }
    }

    @MainActor
    func testButtAndSquareCapsRemainScaleInvariant() async throws {
        try await withDevice {
            for cap: CGLineCap in [.butt, .square] {
                let reference = try render(factor: 1, recorded: false, cap: cap)
                for recorded in [false, true] {
                    let pixels = try render(factor: 16, recorded: recorded, cap: cap)
                    assertSamePixels(pixels, reference, "cap=\(cap) recorded=\(recorded)")
                }
            }
        }
    }
}
