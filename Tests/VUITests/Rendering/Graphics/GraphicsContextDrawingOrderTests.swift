import Foundation
import XCTest
@testable import VVD
@testable import VUI

final class DrawingOrderTarget {
    enum Route: CaseIterable {
        case direct, replay, surface
    }

    let device: GraphicsDeviceContext
    let queue: CommandQueue
    let resources: RenderDeviceResources

    private let name: String
    private var index = 0

    init(_ device: GraphicsDeviceContext, name: String = #function) throws {
        self.name = name
        self.device = device
        queue = try XCTUnwrap(device.renderQueue())
        resources = try XCTUnwrap(RenderDeviceResources.sharedInstance(commandQueue: queue))
    }

    func render(_ route: Route, format: PixelFormat = .rgba8Unorm,
                space: RBColorSpace = .sRGB,
                draw: (inout GraphicsContext) -> Void) throws -> [UInt8] {
        let commands = try XCTUnwrap(queue.makeCommandBuffer())
        let size = CGSize(width: 32, height: 32)
        let targets = try XCTUnwrap(RenderTargetSet(device: device.device, resolution: size,
                                                   colorFormat: format, colorSpace: space))
        var context = try XCTUnwrap(GraphicsContext(
            sceneResources: SceneResources(), environment: .init(),
            viewport: CGRect(origin: .zero, size: size), contentOffset: .zero,
            contentScaleFactor: 1, renderTargets: targets, commandBuffer: commands))
        RBDrawingStateSetDefaultColorSpace(context.storage.state, space)
        context.clear(with: .clear)
        switch route {
        case .direct:
            draw(&context)
        case .replay:
            var recorder = context.recordingContext(size: size)
            RBDrawingStateSetDefaultColorSpace(recorder.storage.state, space)
            draw(&recorder)
            recorder.recording!.moveContents().draw(in: context)
        case .surface:
            let surface = RenderBackend.Surface(inputs: context.storage.inputs,
                                                environment: context.environment) { output in
                var recorder = output
                RBDrawingStateSetDefaultColorSpace(recorder.storage.state, space)
                draw(&recorder)
            }
            surface.draw(in: context)
        }
        context.finish()
        let done = DispatchSemaphore(value: 0)
        commands.addCompletedHandler { _ in done.signal() }
        try commands.commit()
        guard done.wait(timeout: .now() + 15) == .success else {
            throw NSError(domain: "DrawingOrderTimeout", code: 1)
        }
        let pixels = try readGraphicsRGBA8(context.backdrop, device: device, clampsRGBToAlpha: false)
        if let directory = ProcessInfo.processInfo.environment["VUI_DRAWING_ORDER_CAPTURE_DIRECTORY"] {
            let url = URL(fileURLWithPath: directory, isDirectory: true)
            try Data(pixels).write(to: url.appendingPathComponent("\(name)-\(index).rgba"))
            index += 1
        }
        return pixels
    }
}

final class GraphicsContextDrawingOrderTests: XCTestCase {
    func testSolidColorFilterPreservesSubsequentClip() async throws {
        try await withGraphicsTestDeviceContext { device in
            let target = try DrawingOrderTarget(device)
            let rect = Path(CGRect(x: 4, y: 4, width: 16, height: 16))
            let clip = Path(CGRect(x: 7, y: 7, width: 8, height: 8))
            for route in DrawingOrderTarget.Route.allCases {
                for mode in 0...2 {
                    for brightness in [0.0, 0.1] {
                        let pixels = try target.render(route) { context in
                            context.addFilter(.brightness(brightness))
                            if mode == 2 {
                                context.clipToLayer(opacity: 0.5) { $0.fill(clip, with: .color(.white)) }
                            } else {
                                context.clip(to: clip, options: mode == 1 ? .inverse : [])
                            }
                            context.fill(rect, with: .color(.red))
                        }
                        XCTAssertEqual(pixels[(5 * 32 + 5) * 4 + 3], mode == 1 ? 255 : 0)
                        let center = Int(pixels[(10 * 32 + 10) * 4 + 3])
                        XCTAssertLessThanOrEqual(abs(center - [255, 0, 128][mode]), 2)
                        for y in [7, 14] {
                            for x in [7, 14] {
                                let corner = Int(pixels[(y * 32 + x) * 4 + 3])
                                XCTAssertLessThanOrEqual(abs(corner - [255, 40, 108][mode]), 2,
                                                         "\(route) mode=\(mode) brightness=\(brightness)")
                            }
                        }
                    }
                }
            }
        }
    }

    func testFilteredStrokeRetainsPrimitiveCoverage() async throws {
        try await withGraphicsTestDeviceContext { device in
            let target = try DrawingOrderTarget(device)
            let rect = Path(CGRect(x: 4, y: 4, width: 16, height: 16))
            for format in [PixelFormat.rgba8Unorm, .rgba16Float] {
                for route in DrawingOrderTarget.Route.allCases {
                    for red in [1.0, 0.5] {
                        let color = Color(.sRGB, red: red, green: 0.2, blue: 0.3, opacity: 0.75)
                        func stroke(_ filtered: Bool) throws -> [UInt8] {
                            try target.render(route, format: format) { context in
                                if filtered { context.addFilter(.brightness(0.1)) }
                                context.stroke(rect, with: .color(color), lineWidth: 3)
                            }
                        }
                        let plain = try stroke(false)
                        let filtered = try stroke(true)
                        let maximum = stride(from: 3, to: plain.count, by: 4).map {
                            abs(Int(plain[$0]) - Int(filtered[$0]))
                        }.max()!
                        XCTAssertLessThanOrEqual(maximum, 2, "\(route) \(format) red=\(red)")
                        XCTAssertGreaterThan(filtered[(10 * 32 + 3) * 4 + 1], plain[(10 * 32 + 3) * 4 + 1])
                        for y in [2, 21] {
                            for x in [2, 21] {
                                let corner = (y * 32 + x) * 4 + 3
                                XCTAssertLessThanOrEqual(plain[corner], 2)
                                XCTAssertLessThanOrEqual(filtered[corner], 2)
                            }
                        }
                    }
                }
            }
        }
    }

    func testThresholdReceivesClipOnTheCorrectSide() async throws {
        try await withGraphicsTestDeviceContext { device in
            let target = try DrawingOrderTarget(device)
            let ellipse = Path(ellipseIn: CGRect(x: 6, y: 6, width: 15, height: 14))
            let rect = Path(CGRect(x: 0, y: 0, width: 32, height: 32))
            for route in DrawingOrderTarget.Route.allCases {
                for layer in [false, true] {
                    for mode in 0...2 {
                        func render(_ beforeClip: Bool?) throws -> [UInt8] {
                            try target.render(route) { context in
                                let filter = GraphicsContext.Filter.alphaThreshold(min: 0.2, color: .green)
                                if beforeClip == true { context.addFilter(filter) }
                                if mode == 2 {
                                    context.clipToLayer(opacity: 0.5) {
                                        $0.fill(Path(CGRect(x: 0, y: 0, width: 31, height: 31)), with: .color(.white))
                                    }
                                } else {
                                    context.clip(to: ellipse, options: mode == 1 ? .inverse : [])
                                }
                                if beforeClip == false { context.addFilter(filter) }
                                let fill: (inout GraphicsContext) -> Void = { $0.fill(rect, with: .color(.blue)) }
                                if layer { context.drawLayer(content: fill) }
                                else { fill(&context) }
                            }
                        }
                        let plain = try render(nil)
                        let outer = try render(false)
                        let inner = try render(true)
                        let label = "\(route) layer=\(layer) mode=\(mode)"
                        let center = (10 * 32 + 10) * 4
                        let foreground = mode == 1 ? (5 * 32 + 5) * 4 : center
                        for filtered in [inner, outer] {
                            XCTAssertGreaterThan(filtered[foreground + 1], filtered[foreground + 2], label)
                        }
                        var expected = plain
                        if mode == 2 {
                            // At the lower-right corner both derivative neighbors
                            // are outside the layer, giving a threshold factor of 0.9.
                            let corner = (30 * 32 + 30) * 4 + 3
                            expected[corner] = UInt8((Float(plain[corner]) * 0.9).rounded())
                        }
                        let maximum = stride(from: 3, to: plain.count, by: 4).map {
                            abs(Int(outer[$0]) - Int(expected[$0]))
                        }.max()!
                        XCTAssertLessThanOrEqual(maximum, 2, label)
                        if layer {
                            let difference = zip(inner, outer).map { abs(Int($0) - Int($1)) }.max()!
                            XCTAssertLessThanOrEqual(difference, 2, label)
                        } else {
                            let inputEdge = Int(inner[(19 * 32 + 10) * 4 + 3])
                            XCTAssertLessThanOrEqual(abs(inputEdge - [182, 232, 255][mode]), 2, label)
                        }
                    }
                }
            }
        }
    }
}
