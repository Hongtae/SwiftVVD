import Foundation
import VVD
import XCTest
@testable import VUI

final class GraphicsContextMultiContourLengthTests: XCTestCase {
    private var retainedDeviceResources: AnyObject?

    private final class LineConsumer: RBStrokeLineConsumer {
        var records = Data()

        private func append(_ code: UInt32, _ values: [Float]) {
            withUnsafeBytes(of: code) { records.append(contentsOf: $0) }
            for value in values {
                withUnsafeBytes(of: value) { records.append(contentsOf: $0) }
            }
        }

        func closepath(_ join: Int16) {
            append(4, [Float(join), 0, 0, 0, 0])
        }

        func moveto(_ position: SIMD2<Float>, _ attribute: RBStroke.Point) {
            append(1, [position.x, position.y, attribute.radius, attribute.alpha, 0])
        }

        func lineto(_ position: SIMD2<Float>, _ attribute: RBStroke.Point, _ join: Int16) {
            append(2, [position.x, position.y, attribute.radius, attribute.alpha, Float(join)])
        }

        func skipto(_ position: SIMD2<Float>, _ attribute: RBStroke.Point) {
            XCTFail("Unexpected skipped segment in interior contour guard")
        }

        func tangent(_ direction: SIMD2<Float>, _ kind: Int) {
            append(3, [direction.x, direction.y, Float(kind), 0, 0])
        }
    }

    private let scenes = Array(2..<326)

    private func logicalSize(_ scene: Int) -> CGSize {
        CGSize(width: 64, height: 64)
    }

    private func geometry(_ scene: Int, factor: CGFloat) -> (Path, StrokeStyle) {
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: x / factor, y: y / factor)
        }
        let longer = scene < 110
        let variant = scene - (longer ? 2 : 110)
        let family = variant / 27
        let dash = variant % 3
        var contours: [Path] = []
        let positions: [[(CGFloat, CGFloat)]] = longer ? [
            [(8, 16), (24, 8), (40, 16), (52, 28)],
            [(12, 44), (28, 36), (44, 44), (56, 56)]
        ] : [
            [(8, 10), (24, 2), (40, 10)],
            [(12, 30), (28, 22), (44, 30)],
            [(8, 50), (24, 42), (40, 50)]
        ]
        for (index, vertices) in positions.enumerated() {
            var path = Path()
            path.move(to: p(vertices[0].0, vertices[0].1))
            for vertex in vertices.dropFirst() {
                path.addLine(to: p(vertex.0, vertex.1))
            }
            if family & (1 << index) != 0 { path.closeSubpath() }
            contours.append(path)
        }
        let style = StrokeStyle(
            lineWidth: 6 / factor,
            lineCap: [CGLineCap.butt, .round, .square][variant / 3 % 3],
            lineJoin: [CGLineJoin.miter, .round, .bevel][variant / 9 % 3],
            dash: dash == 0 ? [] : [7 / factor, 5 / factor],
            dashPhase: dash == 0 ? 0 : (dash == 1 ? 1 : 8) / factor)
        var path = Path()
        for contour in contours { path.addPath(contour) }
        return (path, style)
    }

    private func draw(_ context: inout GraphicsContext, scene: Int, factor: CGFloat) {
        context.scaleBy(x: factor, y: factor)
        let (path, style) = geometry(scene, factor: factor)
        context.stroke(path, with: .color(.white), style: style)
    }

    private func render(_ scene: Int, factor: CGFloat, scale: CGFloat,
                        recorded: Bool, device: GraphicsDeviceContext) throws -> [UInt8] {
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
            draw(&recorder, scene: scene, factor: factor)
            recorder.recording!.moveContents().draw(in: context)
        } else {
            draw(&context, scene: scene, factor: factor)
        }
        let done = expectation(description: "multi-contour stroke readback")
        commands.addCompletedHandler { _ in done.fulfill() }
        XCTAssertNoThrow(try commands.commit())
        wait(for: [done], timeout: 10)
        let pixels = try readGraphicsRGBA8(context.backdrop, device: device)
        if let directory = ProcessInfo.processInfo.environment["VUI_MULTI_CONTOUR_LENGTH_CAPTURE_DIRECTORY"] {
            try Data(pixels).write(to: URL(fileURLWithPath: directory).appendingPathComponent(
                "scene-\(scene)-factor-\(factor)-scale-\(scale)-recorded-\(recorded).rgba"))
        }
        return pixels
    }

    private func nativeReference(scene: Int, scale: Int) throws -> [UInt8] {
        let index = GraphicsContextMultiContourLengthReferences.rgbaIndices[(scene - 2) * 2 + scale - 1]
        let reference = GraphicsContextMultiContourLengthReferences.rgba[index]
        let compressed = try XCTUnwrap(Data(base64Encoded: reference))
        let stream = OutputStream.toMemory()
        guard case .success = decompress(input: InputStream(data: compressed),
                                         output: stream, algorithm: .zstd) else {
            XCTFail("Invalid multi-contour stroke reference")
            return []
        }
        let data = try XCTUnwrap(stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data)
        XCTAssertEqual(data.count, Int(logicalSize(scene).width * logicalSize(scene).height) * scale * scale * 4)
        return Array(data)
    }

    func testClosedToOpenDashRetainsCompleteConsumerCalls() throws {
        for (index, scene) in [30, 39, 48].enumerated() {
            let (path, style) = geometry(scene, factor: 1)
            let consumer = LineConsumer()
            try style.dash.map({ Float($0) }).withUnsafeBufferPointer { pattern in
                let dasher = try XCTUnwrap(RBStrokeDasher(
                    consumer: consumer, pattern: pattern,
                    phase: Float(style.dashPhase)))
                var flattener = RBStrokeFlattener(
                    consumer: dasher, lineCap: style.lineCap, lineJoin: style.lineJoin,
                    miterLimit: Float(style.miterLimit), countScale: sqrt(Float(3)))
                let attribute = RBStroke.Point(radius: Float(style.lineWidth * 0.5), alpha: 1)
                path.forEach { element in
                    switch element {
                    case let .move(point):
                        flattener.moveto(SIMD2(Float(point.x), Float(point.y)), attribute)
                    case let .line(point):
                        flattener.lineto(SIMD2(Float(point.x), Float(point.y)), attribute)
                    case .closeSubpath:
                        flattener.closepath()
                    default:
                        XCTFail("Unexpected nonlinear command in line-contour guard")
                    }
                }
                flattener.endpath()
            }
            let native = try XCTUnwrap(Data(base64Encoded:
                GraphicsContextMultiContourLengthReferences.closedToOpenConsumerCalls[index]))
            XCTAssertEqual(consumer.records.count, 67 * 24)
            XCTAssertEqual(consumer.records, native, "Complete consumer calls scene=\(scene)")
        }
    }

    @MainActor
    func testCompleteMultiContourLengthOutput() async throws {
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
                            "multi-contour stroke scene=\(scene) factor=\(factor) scale=\(scale)")
                        XCTAssertTrue(immediate == replayed, "multi-contour stroke scene=\(scene) replay differs")
                    }
                }
            }
        }
    }

}
