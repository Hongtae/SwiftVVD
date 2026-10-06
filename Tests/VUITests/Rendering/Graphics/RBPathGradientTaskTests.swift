import Foundation
import VVD
import XCTest
@testable import VUI

final class RBPathGradientTaskTests: XCTestCase {
    private var retainedResources: RenderDeviceResources?
    override func tearDownWithError() throws { retainedResources = nil }

    func testGradientPathSourceOpacityPrecedesHalfRounding() throws {
        let device = try makeGraphicsTestDeviceContext()
        let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
        let context = try makeContext(device: device, commands: commands, scale: 6)
        let frame = context.drawingBackend.renderFrame
        let pass = try XCTUnwrap(RBRenderPass(frame: frame, commandBuffer: commands,
            backdrop: context.backdrop, viewport: context.viewport, deviceResources: context.deviceResources,
            uploadBufferArena: context.uploadBufferArena, initialState: .clear, usesDepth: true, extraAttachments: .coverage))
        let params = RBRenderParams(frame: frame, commandBuffer: commands,
            deviceResources: context.deviceResources, uploadBufferArena: context.uploadBufferArena,
            format: context.backdrop.pixelFormat, size: SIMD2(144, 144))
        for alpha in [1.0, 0.9999] {
            var recorder = context.recordingContext(size: CGSize(width: 24, height: 24))
            let color = Color(.sRGB, red: 0.25, green: 0.5, blue: 0.75, opacity: alpha)
            let end = Color(.sRGB, red: 0.75, green: 0.25, blue: 0.5, opacity: alpha)
            recorder.fill(Self.path(), with: .linearGradient(Gradient(colors: [color, end]),
                startPoint: .zero, endPoint: CGPoint(x: 10, y: 10), options: .linearColor))
            let contents = recorder.recording!.moveContents()
            let item = try XCTUnwrap(contents.rootLayer?.items.first as? RBDisplayList.GenericItem<RBCoverage.Path, RBFill.Gradient>)
            // Both inputs narrow to Half alpha one. Their original Float
            // opacities must still select different converted-color state.
            XCTAssertEqual(item.fill.stopStorage[0].color.w, 1)
            let pixels = item.transform.concatenating(CGAffineTransform(scaleX: 6, y: 6))
            let immediate = try XCTUnwrap(RBPathImmediateRenderer(coverage: item.coverage, transform: pixels,
                pass: pass, arena: context.uploadBufferArena))
            XCTAssertTrue(immediate.render(item.fill, transform: RBAffineTransform(pixels), alpha: 1, params: params))
            XCTAssertEqual(pass.queue?.operations.last?.state.x, alpha == 1 ? 196691 : 65619)
            withExtendedLifetime(contents) {}
        }
        pass.finish()
        complete(commands)
    }

    func testGradientPathPreparedRegionsSurviveTheirPaint() throws {
        let device = try makeGraphicsTestDeviceContext()
        let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
        let context = try makeContext(device: device, commands: commands, scale: 6)
        let frame = context.drawingBackend.renderFrame
        let pass = try XCTUnwrap(RBRenderPass(frame: frame, commandBuffer: commands,
            backdrop: context.backdrop, viewport: context.viewport, deviceResources: context.deviceResources,
            uploadBufferArena: context.uploadBufferArena, initialState: .clear, usesDepth: true, extraAttachments: .coverage))
        let params = RBRenderParams(frame: frame, commandBuffer: commands,
            deviceResources: context.deviceResources, uploadBufferArena: context.uploadBufferArena,
            format: context.backdrop.pixelFormat, size: SIMD2(144, 144))
        let url = try XCTUnwrap(Bundle.module.url(forResource: "path_gradient_operands", withExtension: "json"))
        let references = try JSONDecoder().decode([Operand].self, from: Data(contentsOf: url))
        var ordinal = 0
        for input in 0..<120 {
            func record() throws {
                var recorder = context.recordingContext(size: CGSize(width: 24, height: 24))
                Self.draw(&recorder, input: input)
                let contents = recorder.recording!.moveContents()
                for raw in try XCTUnwrap(contents.rootLayer).items {
                    let item = try XCTUnwrap(raw as? RBDisplayList.GenericItem<RBCoverage.Path, RBFill.Gradient>)
                    let pixels = item.transform.concatenating(CGAffineTransform(scaleX: 6, y: 6))
                    let immediate = try XCTUnwrap(RBPathImmediateRenderer(coverage: item.coverage, transform: pixels,
                        pass: pass, arena: context.uploadBufferArena))
                    XCTAssertTrue(immediate.render(item.fill, transform: RBAffineTransform(pixels),
                        alpha: Float(item.alpha), params: params))
                    let op = try XCTUnwrap(pass.queue?.operations.last)
                    let expected = references[ordinal]
                    ordinal += 1
                    XCTAssertEqual(op.state.x, expected.state, "input \(input)")
                    XCTAssertEqual(op.buffers[0].length, 92)
                    let globals = try bytes(op.buffers[0], frame: frame)
                    var gradient = Data(globals.suffix(56))
                    let mode = expected.state >> 23 & 3
                    let geometryEnd = expected.kind == 0 ? 24 : 32
                    for i in 0..<56 where !(i < geometryEnd || (mode == 0 ? i >= 36 : i >= (mode == 3 ? 52 : 54))) {
                        gradient[i] = 0
                    }
                    XCTAssertEqual(gradient, Data(hex: expected.gradient), "gradient input \(input)")
                    if mode != 0 {
                        XCTAssertEqual(op.buffers.count, 4)
                        var stops = try bytes(op.buffers[3], frame: frame)
                        if mode != 3 {
                            for i in stops.indices where i >= expected.count * 16 || i % 16 == 6 || i % 16 == 7 { stops[i] = 0 }
                        }
                        XCTAssertEqual(stops, Data(hex: expected.stops), "stop input \(input)")
                    } else { XCTAssertEqual(op.buffers.count, 1) }
                    XCTAssertEqual(pass.bufferBindings[3].identifier, 0)
                }
                withExtendedLifetime(contents) {}
            }
            try record()
            // The source arena and scoped Paint have ended. Deferred operands
            // must still resolve through the Frame's actual resource table.
            let op = try XCTUnwrap(pass.queue?.operations.last)
            XCTAssertEqual(try bytes(op.buffers[0], frame: frame).count, 92)
        }
        XCTAssertEqual(ordinal, 240)
        pass.finish()
        complete(commands)
    }

    func testGradientPathGeometryPalettesOptionsAndAffinePixels() throws {
        let device = try makeGraphicsTestDeviceContext()
        let url = try XCTUnwrap(Bundle.module.url(forResource: "path_gradient_task", withExtension: "zst"))
        let output = OutputStream.toMemory()
        guard case .success = decompress(input: InputStream(url: url)!, output: output, algorithm: .zstd) else {
            return XCTFail("Unable to decode complete image fixtures")
        }
        let reference = try XCTUnwrap(output.property(forKey: .dataWrittenToMemoryStreamKey) as? Data)
        var offset = 0
        for scene in [83, 85, 87, 89] + Array(90..<210) {
            let scale = scene == 87 || scene == 89 ? 32 : 6
            let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
            let context = try makeContext(device: device, commands: commands, scale: scale)
            context.clear(with: .clear)
            var recorder = context.recordingContext(size: CGSize(width: 24, height: 24))
            if scene < 90 {
                recorder.opacity = 0.3333
                recorder.fill(Self.path(), with: .linearGradient(Gradient(colors: [
                    .init(.sRGB, red: 0.25, green: 0.5, blue: 0.75, opacity: 0.5),
                    .init(.sRGB, red: 0.75, green: 0.25, blue: 0.5, opacity: 0.5)]),
                    startPoint: CGPoint(x: 1, y: 1), endPoint: CGPoint(x: 10, y: 10)),
                    style: FillStyle(eoFill: scene == 85 || scene == 89))
            } else { Self.draw(&recorder, input: scene - 90) }
            let contents = recorder.recording!.moveContents()
            XCTAssertTrue(contents.rootLayer!.items.allSatisfy { $0 is RBDisplayList.GenericItem<RBCoverage.Path, RBFill.Gradient> })
            contents.draw(in: context)
            context.finish()
            complete(commands)
            let pixels = try readGraphicsRGBA8(context.backdrop, device: device, clampsRGBToAlpha: false)
            let count = reference.withUnsafeBytes { Int($0.loadUnaligned(fromByteOffset: offset, as: UInt32.self).littleEndian) }
            offset += 4
            let expected = reference.subdata(in: offset..<(offset + count))
            offset += count
            XCTAssertEqual(pixels.count, expected.count)
            let maximum = zip(pixels, expected).map { abs(Int($0) - Int($1)) }.max() ?? 0
            XCTAssertLessThanOrEqual(maximum, 2, "scene \(scene)")
            print("GRADIENT_TASK scene=\(scene) max=\(maximum)")
            if let folder = ProcessInfo.processInfo.environment["VUI_PATH_GRADIENT_TASK_CAPTURE_DIRECTORY"] {
                let directory = URL(fileURLWithPath: folder)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try Data(pixels).write(to: directory.appendingPathComponent("\(scene).rgba"))
            }
            withExtendedLifetime(contents) {}
        }
        XCTAssertEqual(offset, reference.count)
    }

    private struct Operand: Decodable {
        let scene: Int
        let state: UInt32
        let gradient: String
        let stops: String
        let kind: Int
        let count: Int
    }

    private func bytes(_ operand: RBRenderQueue.Operation.BufferOperand, frame: RBRenderFrame) throws -> Data {
        let buffer = try XCTUnwrap(frame.bufferSnapshot[Int(operand.identifier)]?.takeUnretainedValue())
        return Data(bytes: buffer.contents.advanced(by: operand.offset), count: operand.length)
    }

    private func makeContext(device: GraphicsDeviceContext, commands: CommandBuffer, scale: Int) throws -> GraphicsContext {
        let size = CGSize(width: 24 * scale, height: 24 * scale)
        let context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
            viewport: CGRect(origin: .zero, size: size), contentOffset: .zero,
            contentScaleFactor: CGFloat(scale), resolution: size, commandBuffer: commands))
        retainedResources = context.deviceResources
        return context
    }

    private static func palette(_ index: Int) -> Gradient {
        let count = [2, 3, 3, 7, 7][index]
        return Gradient(stops: (0..<count).map { i in
            let t = Double(i) / Double(count - 1)
            let position = index == 2 ? [0.15, 0.4, 0.85][i]
                : index == 4 ? [0.05, 0.1, 0.3, 0.4, 0.6, 0.85, 0.95][i] : t
            return .init(color: Color(.sRGB, red: 0.25 + 0.5 * t,
                green: 0.5 - 0.25 * t, blue: 0.75 - 0.25 * t,
                opacity: 0.5 - 0.25 * t), location: position)
        })
    }

    private static func paint(_ geometry: Int, palette index: Int,
                              options: GraphicsContext.GradientOptions) -> GraphicsContext.Shading {
        switch geometry {
        case 0: return .linearGradient(palette(index), startPoint: CGPoint(x: 1, y: 1),
            endPoint: CGPoint(x: 10, y: 10), options: options)
        case 1: return .radialGradient(palette(index), center: CGPoint(x: 5, y: 5),
            startRadius: 1, endRadius: 7, options: options)
        default: return .conicGradient(palette(index), center: CGPoint(x: 5, y: 5),
            angle: .degrees(-43), options: options)
        }
    }

    private static func draw(_ context: inout GraphicsContext, input: Int) {
        let geometry = input % 3, palette = input / 3 % 5
        let flags: [GraphicsContext.GradientOptions] = [[], .linearColor, .repeat, .mirror]
        context.opacity = 0.3333
        if input >= 60 { context.concatenate(CGAffineTransform(a: 0.8, b: 0.125, c: -0.25, d: 0.75, tx: 2, ty: 1)) }
        context.fill(path(), with: paint(geometry, palette: palette, options: flags[input / 15 % 4]),
            style: FillStyle(eoFill: input % 2 == 1))
        context.translateBy(x: 12, y: 0)
        context.opacity = 0.625
        context.fill(path(), with: paint(geometry, palette: [2, 0, 4, 1, 3][palette], options: flags[input / 15 % 4]),
            style: FillStyle(eoFill: input % 2 == 0))
    }

    private static func path() -> Path {
        var path = Path()
        path.move(to: CGPoint(x: 2, y: 3))
        path.addCurve(to: CGPoint(x: 21, y: 20), control1: CGPoint(x: 22, y: 1), control2: CGPoint(x: 1, y: 23))
        path.addLine(to: CGPoint(x: 3, y: 21))
        path.closeSubpath()
        return path.applying(CGAffineTransform(a: 0.4, b: 0, c: 0, d: 0.4, tx: 1, ty: 1))
    }

    private func complete(_ commands: CommandBuffer) {
        let done = expectation(description: "Gradient Path GPU completion")
        commands.addCompletedHandler { _ in done.fulfill() }
        XCTAssertTrue(commands.commit())
        wait(for: [done], timeout: 15)
    }
}

private extension Data {
    init(hex: String) {
        self.init(stride(from: 0, to: hex.count, by: 2).map { offset in
            let first = hex.index(hex.startIndex, offsetBy: offset)
            let end = hex.index(first, offsetBy: 2)
            return UInt8(hex[first..<end], radix: 16)!
        })
    }
}
