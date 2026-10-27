import Foundation
import VVD
import XCTest
@testable import VUI

final class GraphicsContextOpenStrokeDegenerateTests: XCTestCase {
    private var retainedDeviceResources: AnyObject?

    private let scenes = Array(2..<65)

    private func logicalSize(_ scene: Int) -> CGSize {
        CGSize(width: 64, height: 64)
    }

    private func geometry(_ scene: Int, factor: CGFloat) -> (Path, StrokeStyle) {
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: x / factor, y: y / factor)
        }
        let variant = scene - 2
        let shape = variant / 9
        let mode = variant % 3
        let start = shape >= 5 ? p(8, 32) : p(32, 32)
        var path = Path()
        path.move(to: start)
        switch shape {
        case 0:
            break
        case 1:
            path.addLine(to: start)
        case 2:
            path.addLine(to: start)
            path.addLine(to: start)
        case 3:
            path.addQuadCurve(to: start, control: start)
        case 4:
            path.addCurve(to: start, control1: start, control2: start)
        case 5:
            path.addLine(to: start)
            path.addLine(to: p(56, 32))
        case 6:
            path.addLine(to: p(56, 32))
            path.addLine(to: p(56, 32))
        default:
            preconditionFailure("Unknown open degenerate input")
        }
        let style = StrokeStyle(
            lineWidth: 6 / factor,
            lineCap: [CGLineCap.butt, .round, .square][variant / 3 % 3],
            lineJoin: .miter,
            dash: mode == 0 ? [] : [4 / factor, 4 / factor],
            dashPhase: mode == 2 ? 5 / factor : (mode == 1 ? 2 / factor : 0))
        return (path, style)
    }

    private func draw(_ context: inout GraphicsContext, scene: Int, factor: CGFloat, profile: Int) {
        context.scaleBy(x: factor, y: factor)
        let full = Path(CGRect(x: 0, y: 0, width: 64 / factor, height: 64 / factor))
        if profile == 1 {
            context.fill(full, with: .color(.clear), style: FillStyle(antialiased: false))
        } else if profile == 2 || profile == 3 {
            context.clip(to: full, style: FillStyle(antialiased: false))
            if profile == 3 { context.fill(full, with: .color(.clear)) }
        }
        let (path, style) = geometry(scene, factor: factor)
        context.stroke(path, with: .color(.white), style: style)
    }

    private func render(_ scene: Int, factor: CGFloat, scale: CGFloat,
                        recorded: Bool, device: GraphicsDeviceContext, profile: Int = 0) throws -> [UInt8] {
        let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
        let size = logicalSize(scene)
        let resolution = CGSize(width: size.width * scale, height: size.height * scale)
        var context = try XCTUnwrap(GraphicsContext(
            sceneResources: SceneResources(), environment: .init(),
            viewport: CGRect(origin: .zero, size: resolution), contentOffset: .zero,
            contentScaleFactor: scale, resolution: resolution, commandBuffer: commands))
        retainedDeviceResources = context.deviceResources
        context.clear(with: .clear)
        if recorded {
            var recorder = context.recordingContext(size: size)
            draw(&recorder, scene: scene, factor: factor, profile: profile)
            recorder.recording!.moveContents().draw(in: context)
        } else {
            draw(&context, scene: scene, factor: factor, profile: profile)
        }
        let done = expectation(description: "open degenerate readback")
        commands.addCompletedHandler { _ in done.fulfill() }
        XCTAssertNoThrow(try commands.commit())
        wait(for: [done], timeout: 10)
        let pixels = try readGraphicsRGBA8(context.backdrop, device: device)
        let captureKey = profile == 0 ? "VUI_OPEN_STROKE_DEGENERATE_CAPTURE_DIRECTORY"
            : "VUI_ZERO_LINE_SHARED_MODE_CAPTURE_DIRECTORY"
        if let directory = ProcessInfo.processInfo.environment[captureKey] {
            let prefix = profile == 0 ? "" : "profile-\(profile)-"
            try Data(pixels).write(to: URL(fileURLWithPath: directory).appendingPathComponent(
                "\(prefix)scene-\(scene)-factor-\(factor)-scale-\(scale)-recorded-\(recorded).rgba"))
        }
        return pixels
    }

    private func nativeReference(scene: Int, scale: Int, hard: Bool = false) throws -> [UInt8] {
        let index = GraphicsContextOpenStrokeDegenerateReferences.rgbaIndices[(scene - 2) * 2 + scale - 1]
        let reference = hard ? GraphicsContextOpenStrokeDegenerateReferences.hardPrimitiveRGBA[scale - 1]
            : GraphicsContextOpenStrokeDegenerateReferences.rgba[index]
        let compressed = try XCTUnwrap(Data(base64Encoded: reference))
        let stream = OutputStream.toMemory()
        guard case .success = decompress(input: InputStream(data: compressed),
                                         output: stream, algorithm: .zstd) else {
            XCTFail("Invalid open degenerate reference")
            return []
        }
        let data = try XCTUnwrap(stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data)
        XCTAssertEqual(data.count, Int(logicalSize(scene).width * logicalSize(scene).height) * scale * scale * 4)
        return Array(data)
    }

    private func compareCompletePointRecords(smooth: Bool) throws {
        var comparisons = 0
        for scene in scenes {
            for scale in 1...2 {
                for (factorIndex, factor) in ([0.25, 1, 2, 16, 128] as [CGFloat]).enumerated() {
                    let inputIndex = ((scene - 2) * 2 + scale - 1) * 5 + factorIndex
                    let pointIndex = GraphicsContextOpenStrokeDegenerateReferences.pointIndices[inputIndex]
                    // No-upload inputs still participate in every whole-image
                    // comparison. They have no point buffer to compare here.
                    if pointIndex < 0 { continue }
                    comparisons += 1
                    let reference = GraphicsContextOpenStrokeDegenerateReferences.points[pointIndex]
                    let native = try XCTUnwrap(Data(base64Encoded: reference))
                    let (path, style) = geometry(scene, factor: factor)
                    guard let points = RBStroke.polyline(
                        path, style: style, nonlinear: smooth, pixelScale: Float(factor) * Float(scale),
                        dashBounds: CGRect(x: 0, y: 0, width: 64 / factor, height: 64 / factor)) else {
                        XCTFail("Missing points scene=\(scene) factor=\(factor) scale=\(scale) smooth=\(smooth)")
                        continue
                    }
                    // Ghost tangents use logical units. Preserve raw positions
                    // and radii instead of scaling these records by the factor.
                    var actual = Data()
                    for point in points {
                        for value in [point.position.x, point.position.y, point.radius] {
                            withUnsafeBytes(of: value) { actual.append(contentsOf: $0) }
                        }
                        withUnsafeBytes(of: point.alpha) { actual.append(contentsOf: $0) }
                        withUnsafeBytes(of: point.join) { actual.append(contentsOf: $0) }
                    }
                    XCTAssertEqual(actual, native,
                        "point bytes scene=\(scene) factor=\(factor) scale=\(scale) smooth=\(smooth)")
                }
            }
        }
        XCTAssertEqual(comparisons, 250)
    }

    func testCompleteOpenStrokeDegeneratePointRecords() throws {
        try compareCompletePointRecords(smooth: false)
    }

    func testCompleteSmoothOpenStrokeDegeneratePointRecords() throws {
        try compareCompletePointRecords(smooth: true)
    }

    func testCoincidentRoundLineRetainsSmoothPrimitiveCoverage() throws {
        let (path, style) = geometry(14, factor: 1)
        let color = Color.Resolved(red: 1, green: 1, blue: 1, opacity: 1)
        let primitive = try XCTUnwrap(FilledPrimitive(stroke: path, style: style, color: color))
        XCTAssertEqual(primitive.kind, 7)
        XCTAssertTrue(primitive.isAntialiased)
        for scale: CGFloat in [1, 2] {
            let lowered = try XCTUnwrap(primitive.lowering(
                pixelTransform: .init(scaleX: scale, y: scale)))
            XCTAssertEqual(lowered.kind, 3)
            XCTAssertEqual(lowered.mode, 0)
            XCTAssertEqual(lowered.alpha, 1)
            XCTAssertEqual(lowered.edges, .zero)
            XCTAssertEqual(lowered.strokeRadius, 0)
            XCTAssertEqual(lowered.mainIndices, [1, 0, 2, 3])
            XCTAssertTrue(lowered.extraIndices.isEmpty)
        }
        var ordinary = Path()
        ordinary.move(to: CGPoint(x: 8, y: 32))
        ordinary.addLine(to: CGPoint(x: 56, y: 32))
        let line = try XCTUnwrap(FilledPrimitive(stroke: ordinary, style: style, color: color))
        XCTAssertFalse(line.isAntialiased)
        XCTAssertEqual(try XCTUnwrap(line.lowering(pixelTransform: .identity)).mode, 1)
    }

    func testOpenStrokeDegenerateInputsRespectSupportedContourBoundary() throws {
        let (path, style) = geometry(48, factor: 1)
        let bounds = CGRect(x: 0, y: 0, width: 64, height: 64)
        var multiple = path
        multiple.move(to: CGPoint(x: 12, y: 12))
        multiple.addLine(to: CGPoint(x: 24, y: 12))
        var thinner = style
        thinner.lineWidth = 0.5
        var nonlinear = Path()
        nonlinear.move(to: CGPoint(x: 8, y: 32))
        nonlinear.addQuadCurve(to: CGPoint(x: 20, y: 16), control: CGPoint(x: 12, y: 16))
        nonlinear.addQuadCurve(to: CGPoint(x: 36, y: 48), control: CGPoint(x: 28, y: 48))
        nonlinear.addQuadCurve(to: CGPoint(x: 56, y: 32), control: CGPoint(x: 48, y: 32))
        nonlinear.closeSubpath()
        var open = Path()
        open.move(to: CGPoint(x: 8, y: 32))
        open.addLine(to: CGPoint(x: 56, y: 32))
        for smooth in [false, true] {
            XCTAssertNil(RBStroke.polyline(open, style: StrokeStyle(lineWidth: 6, lineCap: .round),
                nonlinear: smooth))
            XCTAssertNil(RBStroke.polyline(path, style: style, nonlinear: smooth))
            let companionPoints = try XCTUnwrap(RBStroke.polyline(
                multiple, style: style, nonlinear: smooth, dashBounds: bounds))
            let native = try XCTUnwrap(Data(base64Encoded:
                GraphicsContextSingleEdgeReferences.boundaryPoints[1]))
            var actual = Data()
            for point in companionPoints {
                for value in [point.position.x, point.position.y, point.radius] {
                    withUnsafeBytes(of: value) { actual.append(contentsOf: $0) }
                }
                withUnsafeBytes(of: point.alpha) { actual.append(contentsOf: $0) }
                withUnsafeBytes(of: point.join) { actual.append(contentsOf: $0) }
            }
            XCTAssertEqual(actual, native, "single-edge companion smooth=\(smooth)")
            for pixelScale: Float in [0, -1, .infinity, .nan] {
                XCTAssertNil(RBStroke.polyline(path, style: style, nonlinear: smooth,
                    pixelScale: pixelScale, dashBounds: bounds))
            }
            XCTAssertNil(RBStroke.polyline(nonlinear, style: style, nonlinear: smooth, dashBounds: bounds))
            XCTAssertNil(RBStroke.polyline(nonlinear, style: style, nonlinear: smooth,
                pixelScale: 0.5, dashBounds: bounds))
            XCTAssertNil(RBStroke.polyline(path, style: thinner, nonlinear: smooth, dashBounds: bounds))
            for rejected in [CGRect.null, .infinite, .zero, CGRect(x: 16, y: 16, width: 16, height: 16)] {
                XCTAssertNil(RBStroke.polyline(path, style: style, nonlinear: smooth, dashBounds: rejected))
            }
            for pattern: [CGFloat] in [[6], [6, 0], [6, -4], [6, .nan], [6, .infinity]] {
                var invalid = style
                invalid.dash = pattern
                XCTAssertNil(RBStroke.polyline(path, style: invalid, nonlinear: smooth, dashBounds: bounds))
            }
            for phase: CGFloat in [.nan, .infinity] {
                var invalid = style
                invalid.dashPhase = phase
                XCTAssertNil(RBStroke.polyline(path, style: invalid, nonlinear: smooth, dashBounds: bounds))
            }
        }
    }

    @MainActor
    func testCoincidentPrimitiveRetainsPrecedingShapeMode() async throws {
        try await withGraphicsTestDeviceContext { device in
            defer { retainedDeviceResources = nil }
            for profile in 1...3 {
                for scale: CGFloat in [1, 2] {
                    let native = try nativeReference(scene: 14, scale: Int(scale), hard: profile < 3)
                    for factor: CGFloat in [0.25, 1, 2, 16, 128] {
                        let immediate = try render(14, factor: factor, scale: scale,
                            recorded: false, device: device, profile: profile)
                        let replayed = try render(14, factor: factor, scale: scale,
                            recorded: true, device: device, profile: profile)
                        XCTAssertEqual(immediate.count, native.count)
                        let maximum = zip(immediate, native).map { abs(Int($0) - Int($1)) }.max() ?? 0
                        XCTAssertLessThanOrEqual(maximum, 2,
                            "zero-line profile=\(profile) factor=\(factor) scale=\(scale)")
                        XCTAssertTrue(immediate == replayed,
                            "zero-line replay profile=\(profile) factor=\(factor) scale=\(scale)")
                    }
                }
            }
        }
    }

    @MainActor
    func testCompleteOpenStrokeDegenerateOutput() async throws {
        try await withGraphicsTestDeviceContext { device in
            defer { retainedDeviceResources = nil }
            for scale: CGFloat in [1, 2] {
                for scene in scenes {
                    let native = try nativeReference(scene: scene, scale: Int(scale))
                    for factor: CGFloat in [0.25, 1, 2, 16, 128] {
                        let immediate = try render(scene, factor: factor, scale: scale,
                            recorded: false, device: device)
                        let replayed = try render(scene, factor: factor, scale: scale,
                            recorded: true, device: device)
                        XCTAssertEqual(immediate.count, native.count)
                        XCTAssertEqual(replayed.count, native.count)
                        let maximum = zip(immediate, native).map { abs(Int($0) - Int($1)) }.max() ?? 0
                        XCTAssertLessThanOrEqual(maximum, 2,
                            "open degenerate scene=\(scene) factor=\(factor) scale=\(scale)")
                        XCTAssertTrue(immediate == replayed, "open degenerate scene=\(scene) replay differs")
                    }
                }
            }
        }
    }
}
