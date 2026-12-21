import Foundation
import VVD
import XCTest
@testable import VUI

final class GraphicsContextGradientColorModeTests: GraphicsDeviceTestCase {
    private var retainedDeviceResources: AnyObject?
    override func tearDownWithError() throws { retainedDeviceResources = nil }

    func testLinearInterpolationUsesHalfStopsAndTheDeviceTransferTable() throws {
        let device = try XCTUnwrap(self.device)
        let queue = try XCTUnwrap(device.renderQueue())
        let size = CGSize(width: 32, height: 32)
        let rect = CGRect(origin: .zero, size: size)
        let tables = RBColorTransferTables.shared

        // Hold two channels constant while blue varies across the tile. These
        // inputs straddle rounding boundaries at stop storage or output. The
        // extended red also exercises the immediate gradient command.
        for (red, green) in [(1070, 884), (1920, 858)] {
            func input(_ bin: Int) -> Double {
                Double(Float16(bitPattern: UInt16(bin * 8 + 4)))
            }
            func output(_ bin: Int) -> Float16 {
                let stored = Float16(1.055 * pow(input(bin), 0.41667) - 0.055)
                let linear = tables.transfer(stored, linear: true)
                return tables.transfer(linear, linear: false)
            }
            let gradient = Gradient(colors: [0.0, 1.0].map {
                Color(.sRGBLinear, red: input(red), green: input(green), blue: $0)
            })
            let channels = [output(red), output(green)]
            let center = CGPoint(x: 16, y: 16)
            let shadings: [(String, GraphicsContext.Shading)] = [
                ("linear", .linearGradient(gradient, startPoint: .zero,
                                           endPoint: CGPoint(x: 32, y: 0), options: .linearColor)),
                ("radial", .radialGradient(gradient, center: center, startRadius: 0,
                                           endRadius: 24, options: .linearColor)),
                ("two centers", .radialGradient(gradient, startCenter: CGPoint(x: 12, y: 16),
                                                startRadius: 1, endCenter: center, endRadius: 24,
                                                options: .linearColor)),
                ("conic", .conicGradient(gradient, center: center,
                                         angle: .degrees(45), options: .linearColor))
            ]
            for (name, shading) in shadings {
                func paint(_ target: inout GraphicsContext) {
                    target.fill(Path(rect), with: shading, style: .init(antialiased: false))
                }
                var direct: [UInt8] = []
                for recorded in [false, true] {
                    let commands = try XCTUnwrap(queue.makeCommandBuffer())
                    var context = try XCTUnwrap(GraphicsContext(
                        sceneResources: SceneResources(), environment: .init(),
                        viewport: rect, contentOffset: .zero, contentScaleFactor: 1,
                        resolution: size, commandBuffer: commands))
                    retainedDeviceResources = context.deviceResources
                    context.clear(with: .clear)
                    if recorded {
                        var recorder = context.recordingContext(size: size)
                        paint(&recorder)
                        try XCTUnwrap(recorder.recording).moveContents().draw(in: context)
                    } else {
                        paint(&context)
                    }
                    context.finish()
                    let done = expectation(description: "gradient transfer")
                    commands.addCompletedHandler { _ in done.fulfill() }
                    try commands.commit()
                    wait(for: [done], timeout: 10)
                    let pixels = try readGraphicsRGBA8(context.backdrop, device: device)
                    XCTAssertEqual(pixels.count, 32 * 32 * 4)
                    if recorded {
                        XCTAssertEqual(pixels, direct)
                        continue
                    }
                    direct = pixels
                    let noise = try XCTUnwrap(context.deviceResources.gradientNoiseBuffer.contents())
                    for pixel in 0..<(32 * 32) {
                        let sample = noise.load(fromByteOffset: pixel * 4, as: UInt32.self)
                        for channel in channels.indices {
                            let byte = UInt8(truncatingIfNeeded: sample >> (16 - channel * 8))
                            let unit = Float16(Float(byte) / 255)
                            let offset = Float16(-1 / 255.0).addingProduct(unit, Float16(2 / 255.0))
                            let value = Float(channels[channel] + offset) * 255
                            let expected = UInt8(clamping: Int(value.rounded(.toNearestOrEven)))
                            let actual = pixels[pixel * 4 + channel]
                            guard actual == expected else {
                                return XCTFail("\(name) bins \(red), \(green), pixel \(pixel), channel \(channel), " +
                                               "expected \(expected), received \(actual)")
                            }
                        }
                    }
                }
            }
        }
    }

    func testPublicCanvasGradientColorsAndExplicitResolution() throws {
        let device = try XCTUnwrap(self.device)
        var firstMode: [[UInt8]] = []
        for scene in 0..<36 {
            let stream = OutputStream.toMemory()
            let compressed = try XCTUnwrap(Data(base64Encoded: references[scene]))
            guard case .success = decompress(input: InputStream(data: compressed), output: stream, algorithm: .zstd) else {
                return XCTFail("Invalid complete reference")
            }
            let native = Array(try XCTUnwrap(stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data))
            XCTAssertEqual(native.count, 4096)
            let pixels = try render(scene, device: device)
            if scene < 12 { firstMode.append(pixels) }
            else { XCTAssertEqual(pixels, firstMode[scene % 12], "Canvas mode scene \(scene)") }
            let maximum = zip(pixels, native).map { abs(Int($0) - Int($1)) }.max() ?? 0
            XCTAssertLessThanOrEqual(maximum, 2, "Scene \(scene), max \(maximum)")
        }
    }

    private func render(_ scene: Int, device: GraphicsDeviceContext) throws -> [UInt8] {
        let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
        let size = CGSize(width: 32, height: 32)
        let context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
            viewport: CGRect(origin: .zero, size: size), contentOffset: .zero, contentScaleFactor: 1,
            resolution: size, commandBuffer: commands))
        retainedDeviceResources = context.deviceResources
        context.clear(with: .clear)
        let mode: ColorRenderingMode = scene / 12 == 0 ? .nonLinear : scene / 12 == 1 ? .linear : .extendedLinear
        do {
            var callbacks = 0
            let canvas = Canvas(colorMode: mode) { recording, proposedSize in
                callbacks += 1
                XCTAssertEqual(proposedSize, size)
                XCTAssertEqual(recording.recording?.defaultColorSpace, mode == .nonLinear ? .sRGB : .linearSRGB)
                do { try self.draw(&recording, scene: scene) } catch { XCTFail("\(error)") }
            }
            let rendererHost = TestViewRendererHost()
            let host = ViewGraph(rootViewType: type(of: canvas), content: canvas,
                                 rendererHost: rendererHost, features: [GradientCanvasProfile()])
            host.setSize(size)
            host.instantiateIfNeeded()
            try host.data.withCurrent {
                host.data.rootSubgraph.update()
                let list = try XCTUnwrap(host.rootDisplayList).value
                XCTAssertEqual(callbacks, 1)
                let item = try XCTUnwrap(list.items.first)
                guard case let .content(content) = item.value,
                      case let .drawing(_, _, options) = content.value else {
                    return XCTFail("Expected recorded Canvas drawing")
                }
                XCTAssertEqual(options.colorMode, mode)
                DisplayList.GraphicsRenderer().render(list: list, at: .zero, in: context)
                host.data.rootSubgraph.update()
                _ = host.rootDisplayList?.value
                XCTAssertEqual(callbacks, 1)
            }
        }
        context.finish()
        let completed = expectation(description: "receiving-space readback")
        commands.addCompletedHandler { _ in completed.fulfill() }
        XCTAssertNoThrow(try commands.commit())
        wait(for: [completed], timeout: 10)
        let pixels = try readGraphicsRGBA8(context.backdrop, device: device, clampsRGBToAlpha: false)
        XCTAssertEqual(pixels.count, 4096)
        if let folder = ProcessInfo.processInfo.environment["VUI_GRADIENT_COLOR_MODE_CAPTURE_DIRECTORY"] {
            let directory = URL(fileURLWithPath: folder)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data(pixels).write(to: directory.appendingPathComponent("vui-\(scene).rgba"))
        }
        return pixels
    }


    private func draw(_ context: inout GraphicsContext, scene: Int) throws {
        let paint = scene / 4 % 3
        let linear = scene / 2 % 2 != 0
        drawGradient(&context, scene: 1 + paint * 6 + (linear ? 72 : 0),
                     resolved: scene % 2 != 0)
    }

    private func drawGradient(_ context: inout GraphicsContext, scene: Int, resolved: Bool) {
        context.fill(Path(CGRect(x: 0, y: 0, width: 32, height: 32)),
                     with: .color(VUI.Color(.sRGB, red: 0.15, green: 0.4, blue: 0.7)),
                     style: FillStyle(antialiased: false))
        let antialiased = scene % 2 != 0
        let geometry = scene / 2 % 3
        let paint = scene / 6 % 3
        let options = GraphicsContext.GradientOptions(rawValue: UInt32(scene / 18))
        context.blendMode = geometry == 0 ? .normal : .copy
        context.opacity = 0.5
        let path: Path
        switch geometry {
        case 0:
            path = Path(roundedRect: CGRect(x: 3.25, y: 4.5, width: 21.5, height: 19.25),
                        cornerRadii: RectangleCornerRadii(topLeading: 1.25, bottomLeading: 7.5,
                                                         bottomTrailing: 3, topTrailing: 8.75),
                        style: .continuous)
        case 1:
            path = Path(roundedRect: CGRect(x: -4, y: -8, width: 80, height: 64),
                        cornerRadius: 31, style: .continuous)
        default:
            path = Path { value in
                value.addRect(CGRect(x: 3.25, y: 4.5, width: 15.5, height: 18.25))
                value.addRect(CGRect(x: 12.5, y: 10.75, width: 15.25, height: 16.5))
            }
        }
        let gradient = Gradient(stops: [
            .init(color: VUI.Color(.sRGB, red: 1, green: 0, blue: 0, opacity: 0.37), location: 0.15),
            .init(color: VUI.Color(.sRGB, red: 0, green: 1, blue: 0, opacity: 0.75), location: 0.4),
            .init(color: VUI.Color(.sRGB, red: 0, green: 0, blue: 1, opacity: 0.28), location: 0.85)
        ])
        var shading: GraphicsContext.Shading
        switch paint {
        case 0:
            shading = .linearGradient(gradient, startPoint: CGPoint(x: 10, y: 8),
                                      endPoint: CGPoint(x: 19, y: 21), options: options)
        case 1:
            shading = .radialGradient(gradient, center: CGPoint(x: 14, y: 15),
                                      startRadius: 4, endRadius: 9, options: options)
        default:
            shading = .conicGradient(gradient, center: CGPoint(x: 14, y: 15),
                                     angle: .degrees(-43), options: options)
        }
        if resolved { shading = context.resolve(shading) }
        context.fill(path, with: shading,
                     style: FillStyle(eoFill: geometry == 2, antialiased: antialiased))
    }

    private let references: [String] = [
        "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"
    ]
}

private final class GradientCanvasProfile: ViewGraphFeature {
    func modifyViewInputs(inputs: inout _ViewInputs, graph: ViewGraph) {
        inputs[UsingGraphicsRenderer.self] = true
    }
}
