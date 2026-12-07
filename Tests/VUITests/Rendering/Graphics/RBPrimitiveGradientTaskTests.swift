import Foundation
import VVD
import XCTest
@testable import VUI

final class RBPrimitiveGradientTaskTests: XCTestCase {
    private var retainedResources: RenderDeviceResources?

    @MainActor
    private func withPrimitiveGradientDevice(_ body: (GraphicsDeviceContext) throws -> Void) async throws {
        try await withGraphicsTestDeviceContext { device in
            defer { retainedResources = nil }
            try body(device)
        }
    }

    @MainActor
    func testPrimitiveGradientPreparedOperandsAndFrameLifetime() async throws {
        try await withPrimitiveGradientDevice(checkPreparedOperandsAndFrameLifetime)
    }

    private func checkPreparedOperandsAndFrameLifetime(_ device: GraphicsDeviceContext) throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "primitive_gradient_operands", withExtension: "json"))
        let references = try JSONDecoder().decode([Operand].self, from: Data(contentsOf: url))
        for scene in 0..<96 {
            let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
            let context = try makeContext(device, commands)
            let frame = context.drawingBackend.renderFrame
            let pass = try XCTUnwrap(RBRenderPass(frame: frame, commandBuffer: commands,
                backdrop: context.backdrop, viewport: context.viewport, deviceResources: context.deviceResources,
                uploadBufferArena: context.uploadBufferArena, initialState: .clear, extraAttachments: .coverage))
            let params = RBRenderParams(frame: frame, commandBuffer: commands, deviceResources: context.deviceResources,
                uploadBufferArena: context.uploadBufferArena, format: context.backdrop.pixelFormat, size: SIMD2(24, 24))
            func record() throws {
                var recorder = context.recordingContext(size: CGSize(width: 24, height: 24))
                drawPrimitiveGradient(scene, context: &recorder)
                let contents = recorder.recording!.moveContents()
                let builder = RBDisplayList.Builder()
                builder.setProfile(.init(rawValue: 2))
                let layer = RBDisplayList.Layer()
                let raw = try XCTUnwrap(contents.rootLayer?.singleItem).copy(using: builder)
                raw.recording = nil
                raw.applyTransform(.init(builder: builder), applyingOuterState: true)
                builder.draw(raw, in: layer)
                let item = try XCTUnwrap(layer.singleItem as? RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Gradient>)
                XCTAssertNil(item.clip, "scene \(scene)")
                XCTAssertTrue(pass.renderPrimitive(item.coverage, gradient: item.fill,
                    transform: item.transform, alpha: Float(item.alpha), params: params))
                withExtendedLifetime((contents, builder, layer)) {}
            }
            try record()
            // All recording/receiving Heaps have ended before reading the
            // operation. Its globals and palette belong to the Frame table.
            let op = try XCTUnwrap(pass.queue?.operations.last)
            let expected = references[scene]
            XCTAssertEqual(op.state, SIMD2(expected.state[0], expected.state[1]), "state \(scene)")
            let globals = try bytes(op.buffers[0], frame: frame)
            XCTAssertEqual(globals.count, 140)
            let coverage = Data(globals.prefix(84).enumerated().map { expected.coverageMask.contains($0.offset) ? $0.element : 0 })
            let gradient = Data(globals.suffix(56).enumerated().map { expected.gradientMask.contains($0.offset) ? $0.element : 0 })
            XCTAssertEqual(coverage, Data(hex: expected.coverage), "coverage \(scene)")
            XCTAssertEqual(gradient, Data(hex: expected.gradient), "gradient \(scene)")
            if !expected.stops.isEmpty {
                var stops = try bytes(op.buffers[3], frame: frame)
                if expected.state[0] >> 23 & 3 != 3 {
                    for i in stops.indices where i >= expected.count * 16 || i % 16 == 6 || i % 16 == 7 { stops[i] = 0 }
                }
                XCTAssertEqual(stops, Data(hex: expected.stops), "stops \(scene)")
            }
            XCTAssertEqual(pass.bufferBindings[1].identifier, 0)
            XCTAssertEqual(pass.bufferBindings[3].identifier, 0)
            pass.finish()
            complete(commands)
        }
    }

    @MainActor
    func testPrimitiveGradientPublicPixelsAndReplay() async throws {
        try await withPrimitiveGradientDevice(checkPublicPixelsAndReplay)
    }

    private func checkPublicPixelsAndReplay(_ device: GraphicsDeviceContext) throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "primitive_gradient_task", withExtension: "zst"))
        let stream = OutputStream.toMemory()
        guard case .success = decompress(input: InputStream(url: url)!, output: stream, algorithm: .zstd) else {
            return XCTFail("Unable to decode image fixtures")
        }
        let reference = try XCTUnwrap(stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data)
        for scene in 0..<96 {
            var pair: [[UInt8]] = []
            for replay in [false, true] {
                let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
                var context = try makeContext(device, commands)
                context.clear(with: .clear)
                if replay {
                    var recorder = context.recordingContext(size: CGSize(width: 24, height: 24))
                    drawPrimitiveGradient(scene, context: &recorder)
                    let contents = recorder.recording!.moveContents()
                    contents.draw(in: context)
                    withExtendedLifetime(contents) {}
                } else { drawPrimitiveGradient(scene, context: &context) }
                context.finish()
                complete(commands)
                let pixels = try readGraphicsRGBA8(context.backdrop, device: device, clampsRGBToAlpha: false)
                let expected = reference.subdata(in: scene*2304..<(scene+1)*2304)
                let maximum = zip(pixels, expected).map { abs(Int($0)-Int($1)) }.max() ?? 0
                XCTAssertEqual(pixels.count, expected.count)
                XCTAssertLessThanOrEqual(maximum, 2, "scene \(scene) replay \(replay)")
                print("PRIMITIVE_GRADIENT scene=\(scene) replay=\(replay) max=\(maximum)")
                pair.append(pixels)
                if let folder = ProcessInfo.processInfo.environment["VUI_PRIMITIVE_GRADIENT_CAPTURE_DIRECTORY"] {
                    let output = URL(fileURLWithPath: folder)
                    try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
                    try Data(pixels).write(to: output.appendingPathComponent("\(scene)-\(replay).rgba"))
                }
            }
            XCTAssertEqual(pair[0], pair[1], "replay \(scene)")
        }
    }

    private struct Operand: Decodable {
        let state: [UInt32]
        let coverage: String
        let coverageMask: [Int]
        let gradient: String
        let gradientMask: [Int]
        let stops: String
        let count: Int
    }
    private func bytes(_ operand: RBRenderQueue.Operation.BufferOperand, frame: RBRenderFrame) throws -> Data {
        let buffer = try XCTUnwrap(frame.bufferSnapshot[Int(operand.identifier)]?.takeUnretainedValue())
        return Data(bytes: buffer.contents.advanced(by: operand.offset), count: operand.length)
    }
    private func makeContext(_ device: GraphicsDeviceContext, _ commands: CommandBuffer) throws -> GraphicsContext {
        let size = CGSize(width: 24, height: 24)
        let context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
            viewport: CGRect(origin: .zero, size: size), contentOffset: .zero, contentScaleFactor: 1,
            resolution: size, commandBuffer: commands))
        retainedResources = context.deviceResources
        return context
    }
    private func complete(_ commands: CommandBuffer) {
        let done = expectation(description: "Primitive Gradient GPU completion")
        commands.addCompletedHandler { _ in done.fulfill() }
        XCTAssertNoThrow(try commands.commit())
        wait(for: [done], timeout: 15)
    }
}

private func drawPrimitiveGradient(_ scene: Int, context: inout GraphicsContext) {
    let family = scene / 16
    let shape = (scene / 2) % 8
    if scene & 1 != 0 {
        context.concatenate(.init(a: 0.875, b: 0.125, c: -0.125, d: 1, tx: 2.5, ty: -1.25))
    }
    context.opacity = family == 0 ? 1 : 0.75
    if shape == 7 {
        context.clip(to: Path(CGRect(x: 6, y: 7, width: 10, height: 9)), style: .init(antialiased: false))
    }
    let count = [2, 3, 7, 3, 7, 2][family]
    let stops = (0..<count).map { i -> Gradient.Stop in
        let t = Double(i) / Double(count - 1)
        let location = family == 1 || family == 2 ? 0.1 + 0.8 * t * t : t
        return .init(color: Color(.sRGB, red: 0.2 + 0.6 * t, green: 0.7 - 0.4 * t,
            blue: 0.3 + 0.4 * t, opacity: family == 0 ? 1 : 0.5 + 0.5 * t), location: location)
    }
    let shading: GraphicsContext.Shading
    switch family {
    case 0, 1, 2:
        shading = .linearGradient(Gradient(stops: stops), startPoint: CGPoint(x: 2, y: 3),
            endPoint: CGPoint(x: 21, y: 20), options: family == 2 ? .linearColor : [])
    case 3, 4:
        shading = .radialGradient(Gradient(stops: stops), center: CGPoint(x: 11, y: 12),
            startRadius: 1, endRadius: 6, options: family == 3 ? .repeat : .mirror)
    default:
        shading = .conicGradient(Gradient(stops: stops), center: CGPoint(x: 11, y: 12), angle: .radians(0.25))
    }
    let rect = CGRect(x: 4, y: 5, width: 16, height: 14)
    var path: Path
    switch shape {
    case 2: path = Path(roundedRect: rect, cornerRadius: 3)
    case 3: path = Path(ellipseIn: rect)
    case 4: path = Path(rect).strokedPath(StrokeStyle(lineWidth: 2))
    case 5:
        path = Path()
        path.move(to: CGPoint(x: 4, y: 6))
        path.addLine(to: CGPoint(x: 20, y: 19))
        path = path.strokedPath(StrokeStyle(lineWidth: 3))
    case 6: path = Path(CGRect(x: 10.25, y: 11.25, width: 0.375, height: 0.5))
    default: path = Path(rect)
    }
    context.fill(path, with: shading, style: .init(antialiased: shape != 0 && shape != 7))
}


private extension Data {
    init(hex: String) {
        self.init(stride(from: 0, to: hex.count, by: 2).map { offset in
            let first = hex.index(hex.startIndex, offsetBy: offset)
            return UInt8(hex[first..<hex.index(first, offsetBy: 2)], radix: 16)!
        })
    }
}
