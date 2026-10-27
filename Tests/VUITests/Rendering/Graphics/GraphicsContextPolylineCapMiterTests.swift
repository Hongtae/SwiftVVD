import Foundation
import VVD
import XCTest
@testable import VUI

final class GraphicsContextPolylineCapMiterTests: XCTestCase {
    private var retainedDeviceResources: AnyObject?

    private func geometry(_ scene: Int, factor: CGFloat) -> (Path, StrokeStyle) {
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: x / factor, y: y / factor)
        }
        let variant = scene - 2
        var path = Path()
        path.move(to: p(8, 24))
        path.addLine(to: p(32, 24))
        if variant % 2 == 0 {
            path.addLine(to: p(32, 48))
        } else {
            path.addLine(to: p(16, 44))
        }
        let style = StrokeStyle(
            lineWidth: 6 / factor,
            lineCap: [CGLineCap.butt, .round, .square][variant / 8],
            lineJoin: .miter,
            miterLimit: [CGFloat(10), 2, 1.4, 0.5][variant / 2 % 4])
        return (path, style)
    }

    private func draw(_ context: inout GraphicsContext, scene: Int, factor: CGFloat,
                      profile: Int? = nil) {
        context.scaleBy(x: factor, y: factor)
        let (path, style) = geometry(scene, factor: factor)
        let shading: GraphicsContext.Shading
        switch profile {
        case 0:
            context.opacity = 0.5
            shading = .color(.white)
        case 1:
            shading = .color(Color(.sRGB, red: 0.2, green: 0.7, blue: 0.9, opacity: 0.375))
        case 2:
            shading = .linearGradient(Gradient(colors: [.red, .blue]),
                startPoint: CGPoint(x: 8 / factor, y: 0), endPoint: CGPoint(x: 56 / factor, y: 0))
        case 3:
            shading = .linearGradient(Gradient(colors: [.white.opacity(0.25), .blue.opacity(0.75)]),
                startPoint: CGPoint(x: 8 / factor, y: 0), endPoint: CGPoint(x: 56 / factor, y: 0))
        default:
            shading = .color(.white)
        }
        context.stroke(path, with: shading, style: style)
    }

    private func render(_ scene: Int, factor: CGFloat, scale: CGFloat,
                        recorded: Bool, profile: Int? = nil,
                        device: GraphicsDeviceContext) throws -> [UInt8] {
        let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
        let resolution = CGSize(width: 64 * scale, height: 64 * scale)
        var context = try XCTUnwrap(GraphicsContext(
            sceneResources: SceneResources(), environment: .init(),
            viewport: CGRect(origin: .zero, size: resolution), contentOffset: .zero,
            contentScaleFactor: scale, resolution: resolution, commandBuffer: commands))
        retainedDeviceResources = context.deviceResources
        context.clear(with: .clear)
        if recorded {
            var recorder = context.recordingContext(size: CGSize(width: 64, height: 64))
            draw(&recorder, scene: scene, factor: factor, profile: profile)
            recorder.recording!.moveContents().draw(in: context)
        } else {
            draw(&context, scene: scene, factor: factor, profile: profile)
        }
        let done = expectation(description: "polyline cap and miter readback")
        commands.addCompletedHandler { _ in done.fulfill() }
        XCTAssertNoThrow(try commands.commit())
        wait(for: [done], timeout: 10)
        let pixels = try readGraphicsRGBA8(context.backdrop, device: device)
        let captureKey = profile == nil ? "VUI_POLYLINE_CAP_MITER_CAPTURE_DIRECTORY" :
            "VUI_POLYLINE_PAINT_CAPTURE_DIRECTORY"
        if let directory = ProcessInfo.processInfo.environment[captureKey] {
            let prefix = profile.map { "profile-\($0)-" } ?? ""
            try Data(pixels).write(to: URL(fileURLWithPath: directory).appendingPathComponent(
                "\(prefix)scene-\(scene)-factor-\(factor)-scale-\(scale)-recorded-\(recorded).rgba"))
        }
        return pixels
    }

    private func nativeReference(scene: Int, scale: Int, profile: Int? = nil) throws -> [UInt8] {
        let index = (scene - 2) * 2 + scale - 1
        let encoded = profile.map { GraphicsContextPolylinePaintReferences.rgba[$0 * 48 + index] } ??
            GraphicsContextPolylineCapMiterReferences.rgba[index]
        let compressed = try XCTUnwrap(Data(base64Encoded:
            encoded))
        let stream = OutputStream.toMemory()
        guard case .success = decompress(input: InputStream(data: compressed),
                                         output: stream, algorithm: .zstd) else {
            XCTFail("Invalid polyline cap and miter stroke reference")
            return []
        }
        let data = try XCTUnwrap(stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data)
        XCTAssertEqual(data.count, 64 * 64 * scale * scale * 4)
        return Array(data)
    }

    private func compareCompletePointRecords(smooth: Bool) throws {
        for scene in 2..<26 {
            for scale in 1...2 {
                let native = try XCTUnwrap(Data(base64Encoded:
                    GraphicsContextPolylineCapMiterReferences.points[(scene - 2) * 2 + scale - 1]))
                for factor: CGFloat in [1, 2, 16, 128] {
                    let (path, style) = geometry(scene, factor: factor)
                    let points = try XCTUnwrap(RBStroke.polyline(
                        path, style: style, nonlinear: smooth, pixelScale: Float(factor) * Float(scale)))
                    var actual = Data()
                    for point in points {
                        for value in [point.position.x * Float(factor),
                                      point.position.y * Float(factor), point.radius * Float(factor)] {
                            withUnsafeBytes(of: value) { actual.append(contentsOf: $0) }
                        }
                        withUnsafeBytes(of: point.alpha) { actual.append(contentsOf: $0) }
                        withUnsafeBytes(of: point.join) { actual.append(contentsOf: $0) }
                    }
                    XCTAssertEqual(actual, native,
                        "point bytes scene=\(scene) factor=\(factor) scale=\(scale)")
                }
            }
        }
    }

    func testCompletePolylinePointRecords() throws {
        try compareCompletePointRecords(smooth: false)
    }

    func testCompleteSmoothPolylinePointRecords() throws {
        try compareCompletePointRecords(smooth: true)
    }

    func testPolylineInputsRespectSupportedContourBoundary() {
        let (path, style) = geometry(2, factor: 1)
        var closed = path
        closed.closeSubpath()
        XCTAssertNotNil(RBStroke.polyline(closed, style: style))
        XCTAssertNotNil(RBStroke.polyline(closed, style: style, nonlinear: true))
        var larger = path
        larger.addLine(to: CGPoint(x: 56, y: 48))
        larger.addLine(to: CGPoint(x: 56, y: 56))
        var round = style
        round.lineCap = .round
        XCTAssertNotNil(RBStroke.polyline(larger, style: round))
        XCTAssertNotNil(RBStroke.polyline(larger, style: round, nonlinear: true))
        for join in [CGLineJoin.round, .bevel] {
            round.lineJoin = join
            XCTAssertNotNil(RBStroke.polyline(larger, style: round))
            XCTAssertNotNil(RBStroke.polyline(larger, style: round, nonlinear: true))
        }
        XCTAssertNotNil(RBStroke.polyline(larger, style: style, pixelScale: 0.5))
        XCTAssertNotNil(RBStroke.polyline(larger, style: style, nonlinear: true, pixelScale: 0.5))
        var thinner = style
        thinner.lineWidth = 0.5
        XCTAssertNil(RBStroke.polyline(path, style: thinner))
    }

    @MainActor
    func testPreviousFillAndClipRenderingModesReachFollowingStroke() async throws {
        func draw(_ context: inout GraphicsContext, scene: Int) {
            let variant = scene - 2
            let full = Path(CGRect(x: 0, y: 0, width: 32, height: 32))
            let plain = FillStyle(antialiased: false)
            if variant / 3 % 2 == 1 { context.clip(to: full, style: plain) }
            switch variant / 6 {
            case 0: context.fill(full, with: .color(.blue), style: plain)
            case 2: context.fill(full, with: .color(.blue))
            case 3: context.fill(full, with: .color(.clear), style: plain)
            default: break
            }
            var path = Path()
            path.move(to: CGPoint(x: 4, y: 12))
            path.addLine(to: CGPoint(x: 16, y: 12))
            switch variant % 3 {
            case 0: path.addLine(to: CGPoint(x: 16, y: 27))
            case 1: path.addQuadCurve(to: CGPoint(x: 16, y: 27), control: CGPoint(x: 16, y: 19.5))
            default:
                path.addCurve(to: CGPoint(x: 16, y: 27),
                              control1: CGPoint(x: 16, y: 17), control2: CGPoint(x: 16, y: 22))
            }
            context.stroke(path, with: .color(.white), style: StrokeStyle(lineWidth: 6))
        }
        try await withGraphicsTestDeviceContext { device in
            defer { retainedDeviceResources = nil }
            for scene in 2..<26 {
                let compressed = try XCTUnwrap(Data(base64Encoded:
                    GraphicsContextPolylineCapMiterReferences.renderingModeRGBA[scene - 2]))
                let stream = OutputStream.toMemory()
                guard case .success = decompress(input: InputStream(data: compressed),
                                                 output: stream, algorithm: .zstd) else {
                    XCTFail("Invalid stroke rendering-mode reference")
                    return
                }
                let native = Array(try XCTUnwrap(stream.property(
                    forKey: .dataWrittenToMemoryStreamKey) as? Data))
                XCTAssertEqual(native.count, 4096)
                var immediate: [UInt8] = []
                for recorded in [false, true] {
                    let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
                    let size = CGSize(width: 32, height: 32)
                    var context = try XCTUnwrap(GraphicsContext(
                        sceneResources: SceneResources(), environment: .init(),
                        viewport: CGRect(origin: .zero, size: size), contentOffset: .zero,
                        contentScaleFactor: 1, resolution: size, commandBuffer: commands))
                    retainedDeviceResources = context.deviceResources
                    context.clear(with: .clear)
                    if recorded {
                        var recorder = context.recordingContext(size: size)
                        draw(&recorder, scene: scene)
                        recorder.recording!.moveContents().draw(in: context)
                    } else {
                        draw(&context, scene: scene)
                    }
                    let done = expectation(description: "stroke rendering mode readback")
                    commands.addCompletedHandler { _ in done.fulfill() }
                    XCTAssertNoThrow(try commands.commit())
                    wait(for: [done], timeout: 10)
                    let pixels = try readGraphicsRGBA8(context.backdrop, device: device)
                    if let directory = ProcessInfo.processInfo.environment["VUI_POLYLINE_CAP_MITER_CAPTURE_DIRECTORY"] {
                        try Data(pixels).write(to: URL(fileURLWithPath: directory).appendingPathComponent(
                            "mode-scene-\(scene)-recorded-\(recorded).rgba"))
                    }
                    let maximum = zip(pixels, native).map { abs(Int($0) - Int($1)) }.max() ?? 0
                    XCTAssertLessThanOrEqual(maximum, 2,
                        "stroke rendering mode scene=\(scene) recorded=\(recorded)")
                    if recorded { XCTAssertTrue(pixels == immediate, "mode scene=\(scene) replay differs") }
                    else { immediate = pixels }
                }
            }
        }
    }

    @MainActor
    func testCompletePolylinePaintOutput() async throws {
        try await withGraphicsTestDeviceContext { device in
            defer { retainedDeviceResources = nil }
            for profile in 0...3 {
                for scale: CGFloat in [1, 2] {
                    for scene in 2..<26 {
                        let native = try nativeReference(scene: scene, scale: Int(scale), profile: profile)
                        for factor: CGFloat in [1, 2, 16, 128] {
                            let immediate = try render(scene, factor: factor, scale: scale,
                                recorded: false, profile: profile, device: device)
                            let replayed = try render(scene, factor: factor, scale: scale,
                                recorded: true, profile: profile, device: device)
                            let maximum = zip(immediate, native).map { abs(Int($0) - Int($1)) }.max() ?? 0
                            XCTAssertLessThanOrEqual(maximum, 2,
                                "paint profile=\(profile) scene=\(scene) factor=\(factor) scale=\(scale)")
                            XCTAssertTrue(immediate == replayed,
                                "paint profile=\(profile) scene=\(scene) replay differs")
                        }
                    }
                }
            }
        }
    }

    @MainActor
    func testCompletePolylineCapMiterOutput() async throws {
        try await withGraphicsTestDeviceContext { device in
            defer { retainedDeviceResources = nil }
            for scene in 2..<26 {
                for scale: CGFloat in [1, 2] {
                    let native = try nativeReference(scene: scene, scale: Int(scale))
                    for factor: CGFloat in [1, 2, 16, 128] {
                        let immediate = try render(scene, factor: factor, scale: scale,
                                                   recorded: false, device: device)
                        let replayed = try render(scene, factor: factor, scale: scale,
                                                  recorded: true, device: device)
                        XCTAssertEqual(immediate, replayed)
                        let maximum = zip(immediate, native).map { abs(Int($0) - Int($1)) }.max() ?? 0
                        XCTAssertLessThanOrEqual(maximum, 2,
                            "complete polyline cap and miter stroke scene=\(scene) factor=\(factor) scale=\(scale)")
                    }
                }
            }
        }
    }
}
