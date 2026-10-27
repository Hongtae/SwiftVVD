import Foundation
import VVD
import XCTest
@testable import VUI

final class GraphicsContextShaderReceivingSpacesTests: XCTestCase {
    private var retainedDeviceResources: AnyObject?
    override func tearDownWithError() throws { retainedDeviceResources = nil }

    func testPublicCanvasShaderColorsOnNormalizedReceivingTarget() throws {
        let device = try makeGraphicsTestDeviceContext()
        let selected = ProcessInfo.processInfo.environment["VUI_SHADER_RECEIVING_SCENE"].flatMap(Int.init)
        for scene in selected.map({ [$0] }) ?? Array(0..<288) {
            let stream = OutputStream.toMemory()
            let compressed = try XCTUnwrap(Data(base64Encoded: receivingSpaceReferences[scene]))
            guard case .success = decompress(input: InputStream(data: compressed), output: stream, algorithm: .zstd) else {
                return XCTFail("Invalid complete reference")
            }
            let native = Array(try XCTUnwrap(stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data))
            XCTAssertEqual(native.count, 4608)
            let immediate = try render(scene, recorded: false, device: device)
            let recorded = try render(scene, recorded: true, device: device)
            XCTAssertEqual(recorded, immediate, "Replay scene \(scene)")
            for build in 0..<2 {
                let expected = native[(build * 2304)..<((build + 1) * 2304)]
                let maximum = zip(immediate, expected).map { abs(Int($0) - Int($1)) }.max() ?? 0
                XCTAssertLessThanOrEqual(maximum, 2, "Scene \(scene), native build \(build), max \(maximum)")
            }
        }
    }

    private func render(_ scene: Int, recorded: Bool, device: GraphicsDeviceContext) throws -> [UInt8] {
        let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
        let size = CGSize(width: 24, height: 24)
        var context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
            viewport: CGRect(origin: .zero, size: size), contentOffset: .zero, contentScaleFactor: 1,
            resolution: size, commandBuffer: commands))
        retainedDeviceResources = context.deviceResources
        context.clear(with: .clear)
        let mode: ColorRenderingMode = scene / 96 == 0 ? .nonLinear : scene / 96 == 1 ? .linear : .extendedLinear
        if recorded {
            var callbacks = 0
            let canvas = Canvas(colorMode: mode) { recording, proposedSize in
                callbacks += 1
                XCTAssertEqual(proposedSize, size)
                XCTAssertEqual(recording.recording?.defaultColorSpace, mode == .nonLinear ? .sRGB : .linearSRGB)
                do { try self.draw(&recording, scene: scene) } catch { XCTFail("\(error)") }
            }
            let rendererHost = TestViewRendererHost()
            let host = ViewGraph(rootViewType: type(of: canvas), content: canvas,
                                 rendererHost: rendererHost, features: [ReceivingCanvasProfile()])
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
        } else {
            context.storage.shared.list.defaultColorSpace = mode == .nonLinear ? .sRGB : .linearSRGB
            try draw(&context, scene: scene)
        }
        context.finish()
        let completed = expectation(description: "receiving-space readback")
        commands.addCompletedHandler { _ in completed.fulfill() }
        XCTAssertNoThrow(try commands.commit())
        wait(for: [completed], timeout: 10)
        let pixels = try readGraphicsRGBA8(context.backdrop, device: device, clampsRGBToAlpha: false)
        XCTAssertEqual(pixels.count, 2304)
        if let folder = ProcessInfo.processInfo.environment["VUI_SHADER_RECEIVING_CAPTURE_DIRECTORY"] {
            let directory = URL(fileURLWithPath: folder)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data(pixels).write(to: directory.appendingPathComponent("vui-\(scene)-\(recorded).rgba"))
        }
        return pixels
    }

    private func draw(_ context: inout GraphicsContext, scene: Int) throws {
        let use = scene % 4
        let saved = (scene / 4) % 2
        let array = (scene / 8) % 2
        let color: VUI.Color = switch (scene / 16) % 6 {
        case 0: .init(.sRGB, red: 0.8, green: 0.25, blue: 0.5, opacity: 0.75)
        case 1: .init(.sRGBLinear, red: -0.25, green: 1.25, blue: 0.5, opacity: 0.75)
        case 2: .init(.sRGBLinear, red: -0.5, green: 4, blue: 16, opacity: 0.5)
        case 3: .init(.displayP3, red: 0.8, green: 0.25, blue: 0.5, opacity: 0.75)
        case 4: .primary
        default: .clear
        }
        let argument: VUI.Shader.Argument = array == 0 ? .color(color) :
            .colorArray([color, .init(.sRGBLinear, red: 2, green: -0.5, blue: 0.125, opacity: 0.5)])
        let name = array == 0 ? "custom_shading_color_arguments" : "custom_shading_color_array"
        let bundleURL = Bundle.module.bundleURL.deletingLastPathComponent()
            .appendingPathComponent(Bundle.module.bundleURL.lastPathComponent.replacingOccurrences(of: "VUITests", with: "VUI"))
        let bundle = try XCTUnwrap(Bundle(url: bundleURL))
        let url = try XCTUnwrap(bundle.url(forResource: name + ".frag", withExtension: "spv", subdirectory: "SPIRV"))
        var shader = Shader(function: ShaderFunction(library: ShaderLibrary(url: url), name: name), arguments: [argument])
        shader.dithersColor = false
        var shading: GraphicsContext.Shading = use == 1 ? .style(shader) : .shader(shader)
        let addFilter: (inout GraphicsContext) -> Void = { target in
            target.addFilter(use == 2 ? .colorShader(shader) : .layerShader(shader, maxSampleOffset: .zero))
        }
        if saved == 1 {
            if use < 2 { shading = context.resolve(shading) } else { addFilter(&context) }
        }
        var environment = context.environment
        environment.colorScheme = .dark
        context.environment = environment
        if use >= 2, saved == 0 { addFilter(&context) }
        for x in [4.0, 14.0] {
            context.fill(Path(CGRect(x: x, y: 5, width: 6, height: 9)),
                         with: use < 2 ? shading : .color(.white), style: .init(antialiased: false))
        }
    }
}

private final class ReceivingCanvasProfile: ViewGraphFeature {
    func modifyViewInputs(inputs: inout _ViewInputs, graph: ViewGraph) {
        inputs[UsingGraphicsRenderer.self] = true
    }
}

private let receivingSpaceReferences: [String] = [
    "KLUv/WAAES0BAGAAbDhQnwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAbDhQnwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAbDhQnwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAbDhQnwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAbDhQnwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAbDhQnwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAbDhQnwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAbDhQnwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAFgAbDhQnwB2ADmAAAgADQ8E/tAZ/GBwDBW4ynVpcrvr0sSugis=",
    "KLUv/WAAES0BAFgAbDhQnwB2ADmAAAgADQ8E/tAZ/GBwDBW4ynVpcrvr0sSugis=",
    "KLUv/WAAES0BAFgAbDhQnwB2ADmAAAgADQ8E/tAZ/GBwDBW4ynVpcrvr0sSugis=",
    "KLUv/WAAES0BAFgAbDhQnwB2ADmAAAgADQ8E/tAZ/GBwDBW4ynVpcrvr0sSugis=",
    "KLUv/WAAES0BAFgAbDhQnwB2ADmAAAgADQ8E/tAZ/GBwDBW4ynVpcrvr0sSugis=",
    "KLUv/WAAES0BAFgAbDhQnwB2ADmAAAgADQ8E/tAZ/GBwDBW4ynVpcrvr0sSugis=",
    "KLUv/WAAES0BAFgAbDhQnwB2ADmAAAgADQ8E/tAZ/GBwDBW4ynVpcrvr0sSugis=",
    "KLUv/WAAES0BAFgAbDhQnwB2ADmAAAgADQ8E/tAZ/GBwDBW4ynVpcrvr0sSugis=",
    "KLUv/WAAEU0BAJAAiWafAAAAAAAAAAAAAAAAAAAGAAwPBP7QmfuBwRFXxqUi437TroIr",
    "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",
    "KLUv/WAAES0BAGAAczFQnwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAczFQnwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAczFQnwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAczFQnwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAczFQnwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAFgAczFQnwB2ADmAAAgADQ8E/tAZ/GBwDBW4ynVpcrvr0sSugis=",
    "KLUv/WAAES0BAFgAczFQnwB2ADmAAAgADQ8E/tAZ/GBwDBW4ynVpcrvr0sSugis=",
    "KLUv/WAAES0BAFgAczFQnwB2ADmAAAgADQ8E/tAZ/GBwDBW4ynVpcrvr0sSugis=",
    "KLUv/WAAES0BAFgAczFQnwB2ADmAAAgADQ8E/tAZ/GBwDBW4ynVpcrvr0sSugis=",
    "KLUv/WAAES0BAFgAczFQnwB2ADmAAAgADQ8E/tAZ/GBwDBW4ynVpcrvr0sSugis=",
    "KLUv/WAAES0BAFgAczFQnwB2ADmAAAgADQ8E/tAZ/GBwDBW4ynVpcrvr0sSugis=",
    "KLUv/WAAES0BAFgAczFQnwB2ADmAAAgADQ8E/tAZ/GBwDBW4ynVpcrvr0sSugis=",
    "KLUv/WAAES0BAFgAczFQnwB2ADmAAAgADQ8E/tAZ/GBwDBW4ynVpcrvr0sSugis=",
    "KLUv/WAAES0BAGAAjIyMrAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAjIyMrAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAjIyMrAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAjIyMrAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAICAgrAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAICAgrAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAICAgrAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAICAgrAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAFgAjIyMrAB2ADmAAAgADQ8E/tAZ/GBwDBW4ynVpcrvr0sSugis=",
    "KLUv/WAAES0BAFgAjIyMrAB2ADmAAAgADQ8E/tAZ/GBwDBW4ynVpcrvr0sSugis=",
    "KLUv/WAAES0BAFgAjIyMrAB2ADmAAAgADQ8E/tAZ/GBwDBW4ynVpcrvr0sSugis=",
    "KLUv/WAAES0BAFgAjIyMrAB2ADmAAAgADQ8E/tAZ/GBwDBW4ynVpcrvr0sSugis=",
    "KLUv/WAAES0BAFgAICAgrAB2ADmAAAgADQ8E/tAZ/GBwDBW4ynVpcrvr0sSugis=",
    "KLUv/WAAES0BAFgAICAgrAB2ADmAAAgADQ8E/tAZ/GBwDBW4ynVpcrvr0sSugis=",
    "KLUv/WAAES0BAFgAICAgrAB2ADmAAAgADQ8E/tAZ/GBwDBW4ynVpcrvr0sSugis=",
    "KLUv/WAAES0BAFgAICAgrAB2ADmAAAgADQ8E/tAZ/GBwDBW4ynVpcrvr0sSugis=",
    "KLUv/WAAES0BAGAAICAgQAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAICAgQAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAICAgQAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAICAgQAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAICAgQAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAICAgQAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAICAgQAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAICAgQAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAFgAICAgQAB2ADmAAAgADQ8E/tAZ/GBwDBW4ynVpcrvr0sSugis=",
    "KLUv/WAAES0BAFgAICAgQAB2ADmAAAgADQ8E/tAZ/GBwDBW4ynVpcrvr0sSugis=",
    "KLUv/WAAES0BAFgAICAgQAB2ADmAAAgADQ8E/tAZ/GBwDBW4ynVpcrvr0sSugis=",
    "KLUv/WAAES0BAFgAICAgQAB2ADmAAAgADQ8E/tAZ/GBwDBW4ynVpcrvr0sSugis=",
    "KLUv/WAAES0BAFgAICAgQAB2ADmAAAgADQ8E/tAZ/GBwDBW4ynVpcrvr0sSugis=",
    "KLUv/WAAES0BAFgAICAgQAB2ADmAAAgADQ8E/tAZ/GBwDBW4ynVpcrvr0sSugis=",
    "KLUv/WAAES0BAFgAICAgQAB2ADmAAAgADQ8E/tAZ/GBwDBW4ynVpcrvr0sSugis=",
    "KLUv/WAAES0BAFgAICAgQAB2ADmAAAgADQ8E/tAZ/GBwDBW4ynVpcrvr0sSugis=",
    "KLUv/WAAES0BAGAAbDhQnwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAbDhQnwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAbDhQnwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAbDhQnwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAbDhQnwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAbDhQnwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAbDhQnwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAbDhQnwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAFgAbDhQnwB2ADmAAAgADQ8E/tAZ/GBwDBW4ynVpcrvr0sSugis=",
    "KLUv/WAAES0BAFgAbDhQnwB2ADmAAAgADQ8E/tAZ/GBwDBW4ynVpcrvr0sSugis=",
    "KLUv/WAAES0BAFgAbDhQnwB2ADmAAAgADQ8E/tAZ/GBwDBW4ynVpcrvr0sSugis=",
    "KLUv/WAAES0BAFgAbDhQnwB2ADmAAAgADQ8E/tAZ/GBwDBW4ynVpcrvr0sSugis=",
    "KLUv/WAAES0BAFgAbDhQnwB2ADmAAAgADQ8E/tAZ/GBwDBW4ynVpcrvr0sSugis=",
    "KLUv/WAAES0BAFgAbDhQnwB2ADmAAAgADQ8E/tAZ/GBwDBW4ynVpcrvr0sSugis=",
    "KLUv/WAAES0BAFgAbDhQnwB2ADmAAAgADQ8E/tAZ/GBwDBW4ynVpcrvr0sSugis=",
    "KLUv/WAAES0BAFgAbDhQnwB2ADmAAAgADQ8E/tAZ/GBwDBW4ynVpcrvr0sSugis=",
    "KLUv/WAAEU0BAJAAiWafAAAAAAAAAAAAAAAAAAAGAAwPBP7QmfuBwRFXxqUi437TroIr",
    "KLUv/WAAEU0BAJAAiWafAAAAAAAAAAAAAAAAAAAGAAwPBP7QmfuBwRFXxqUi437TroIr",
    "KLUv/WAAEU0BAJAAiWafAAAAAAAAAAAAAAAAAAAGAAwPBP7QmfuBwRFXxqUi437TroIr",
    "KLUv/WAAEU0BAJAAiWafAAAAAAAAAAAAAAAAAAAGAAwPBP7QmfuBwRFXxqUi437TroIr",
    "KLUv/WAAEU0BAJAAiWafAAAAAAAAAAAAAAAAAAAGAAwPBP7QmfuBwRFXxqUi437TroIr",
    "KLUv/WAAEU0BAJAAiWafAAAAAAAAAAAAAAAAAAAGAAwPBP7QmfuBwRFXxqUi437TroIr",
    "KLUv/WAAEU0BAJAAiWafAAAAAAAAAAAAAAAAAAAGAAwPBP7QmfuBwRFXxqUi437TroIr",
    "KLUv/WAAEU0BAJAAiWafAAAAAAAAAAAAAAAAAAAGAAwPBP7QmfuBwRFXxqUi437TroIr",
    "KLUv/WAAER0BAEgAiWafdgA5gAAIAAwPBP7QGfxgcAwVuPV1aQIdcL9pV8EV",
    "KLUv/WAAER0BAEgAiWafdgA5gAAIAAwPBP7QGfxgcAwVuPV1aQIdcL9pV8EV",
    "KLUv/WAAER0BAEgAiWafdgA5gAAIAAwPBP7QGfxgcAwVuPV1aQIdcL9pV8EV",
    "KLUv/WAAER0BAEgAiWafdgA5gAAIAAwPBP7QGfxgcAwVuPV1aQIdcL9pV8EV",
    "KLUv/WAAER0BAEgAiWafdgA5gAAIAAwPBP7QGfxgcAwVuPV1aQIdcL9pV8EV",
    "KLUv/WAAER0BAEgAiWafdgA5gAAIAAwPBP7QGfxgcAwVuPV1aQIdcL9pV8EV",
    "KLUv/WAAER0BAEgAiWafdgA5gAAIAAwPBP7QGfxgcAwVuPV1aQIdcL9pV8EV",
    "KLUv/WAAER0BAEgAiWafdgA5gAAIAAwPBP7QGfxgcAwVuPV1aQIdcL9pV8EV",
    "KLUv/WAAEU0BAJAAlPKAAAAAAAAAAAAAAAAAAAAGAAwPBP7QmfuBwRFXxqUi437TroIr",
    "KLUv/WAAEU0BAJAAlPKAAAAAAAAAAAAAAAAAAAAGAAwPBP7QmfuBwRFXxqUi437TroIr",
    "KLUv/WAAEU0BAJAAlPKAAAAAAAAAAAAAAAAAAAAGAAwPBP7QmfuBwRFXxqUi437TroIr",
    "KLUv/WAAEU0BAJAAlPKAAAAAAAAAAAAAAAAAAAAGAAwPBP7QmfuBwRFXxqUi437TroIr",
    "KLUv/WAAEU0BAJAAlPKAAAAAAAAAAAAAAAAAAAAGAAwPBP7QmfuBwRFXxqUi437TroIr",
    "KLUv/WAAEU0BAJAAlPKAAAAAAAAAAAAAAAAAAAAGAAwPBP7QmfuBwRFXxqUi437TroIr",
    "KLUv/WAAEU0BAJAAlPKAAAAAAAAAAAAAAAAAAAAGAAwPBP7QmfuBwRFXxqUi437TroIr",
    "KLUv/WAAEU0BAJAAlPKAAAAAAAAAAAAAAAAAAAAGAAwPBP7QmfuBwRFXxqUi437TroIr",
    "KLUv/WAAER0BAEgAlPKAdgA5gAAIAAwPBP7QGfxgcAwVuPV1aQIdcL9pV8EV",
    "KLUv/WAAER0BAEgAlPKAdgA5gAAIAAwPBP7QGfxgcAwVuPV1aQIdcL9pV8EV",
    "KLUv/WAAER0BAEgAlPKAdgA5gAAIAAwPBP7QGfxgcAwVuPV1aQIdcL9pV8EV",
    "KLUv/WAAER0BAEgAlPKAdgA5gAAIAAwPBP7QGfxgcAwVuPV1aQIdcL9pV8EV",
    "KLUv/WAAER0BAEgAlPKAdgA5gAAIAAwPBP7QGfxgcAwVuPV1aQIdcL9pV8EV",
    "KLUv/WAAER0BAEgAlPKAdgA5gAAIAAwPBP7QGfxgcAwVuPV1aQIdcL9pV8EV",
    "KLUv/WAAER0BAEgAlPKAdgA5gAAIAAwPBP7QGfxgcAwVuPV1aQIdcL9pV8EV",
    "KLUv/WAAER0BAEgAlPKAdgA5gAAIAAwPBP7QGfxgcAwVuPV1aQIdcL9pV8EV",
    "KLUv/WAAES0BAGAAczFQnwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAczFQnwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAczFQnwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAczFQnwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAczFQnwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAczFQnwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAczFQnwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAczFQnwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAFgAczFQnwB2ADmAAAgADQ8E/tAZ/GBwDBW4ynVpcrvr0sSugis=",
    "KLUv/WAAES0BAFgAczFQnwB2ADmAAAgADQ8E/tAZ/GBwDBW4ynVpcrvr0sSugis=",
    "KLUv/WAAES0BAFgAczFQnwB2ADmAAAgADQ8E/tAZ/GBwDBW4ynVpcrvr0sSugis=",
    "KLUv/WAAES0BAFgAczFQnwB2ADmAAAgADQ8E/tAZ/GBwDBW4ynVpcrvr0sSugis=",
    "KLUv/WAAES0BAFgAczFQnwB2ADmAAAgADQ8E/tAZ/GBwDBW4ynVpcrvr0sSugis=",
    "KLUv/WAAES0BAFgAczFQnwB2ADmAAAgADQ8E/tAZ/GBwDBW4ynVpcrvr0sSugis=",
    "KLUv/WAAES0BAFgAczFQnwB2ADmAAAgADQ8E/tAZ/GBwDBW4ynVpcrvr0sSugis=",
    "KLUv/WAAES0BAFgAczFQnwB2ADmAAAgADQ8E/tAZ/GBwDBW4ynVpcrvr0sSugis=",
    "KLUv/WAAES0BAGAAjIyMrAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAjIyMrAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAjIyMrAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAjIyMrAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAICAgrAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAICAgrAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAICAgrAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAICAgrAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAFgAjIyMrAB2ADmAAAgADQ8E/tAZ/GBwDBW4ynVpcrvr0sSugis=",
    "KLUv/WAAES0BAFgAjIyMrAB2ADmAAAgADQ8E/tAZ/GBwDBW4ynVpcrvr0sSugis=",
    "KLUv/WAAES0BAFgAjIyMrAB2ADmAAAgADQ8E/tAZ/GBwDBW4ynVpcrvr0sSugis=",
    "KLUv/WAAES0BAFgAjIyMrAB2ADmAAAgADQ8E/tAZ/GBwDBW4ynVpcrvr0sSugis=",
    "KLUv/WAAES0BAFgAICAgrAB2ADmAAAgADQ8E/tAZ/GBwDBW4ynVpcrvr0sSugis=",
    "KLUv/WAAES0BAFgAICAgrAB2ADmAAAgADQ8E/tAZ/GBwDBW4ynVpcrvr0sSugis=",
    "KLUv/WAAES0BAFgAICAgrAB2ADmAAAgADQ8E/tAZ/GBwDBW4ynVpcrvr0sSugis=",
    "KLUv/WAAES0BAFgAICAgrAB2ADmAAAgADQ8E/tAZ/GBwDBW4ynVpcrvr0sSugis=",
    "KLUv/WAAES0BAGAAICAgQAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAICAgQAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAICAgQAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAICAgQAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAICAgQAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAICAgQAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAICAgQAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAICAgQAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAFgAICAgQAB2ADmAAAgADQ8E/tAZ/GBwDBW4ynVpcrvr0sSugis=",
    "KLUv/WAAES0BAFgAICAgQAB2ADmAAAgADQ8E/tAZ/GBwDBW4ynVpcrvr0sSugis=",
    "KLUv/WAAES0BAFgAICAgQAB2ADmAAAgADQ8E/tAZ/GBwDBW4ynVpcrvr0sSugis=",
    "KLUv/WAAES0BAFgAICAgQAB2ADmAAAgADQ8E/tAZ/GBwDBW4ynVpcrvr0sSugis=",
    "KLUv/WAAES0BAFgAICAgQAB2ADmAAAgADQ8E/tAZ/GBwDBW4ynVpcrvr0sSugis=",
    "KLUv/WAAES0BAFgAICAgQAB2ADmAAAgADQ8E/tAZ/GBwDBW4ynVpcrvr0sSugis=",
    "KLUv/WAAES0BAFgAICAgQAB2ADmAAAgADQ8E/tAZ/GBwDBW4ynVpcrvr0sSugis=",
    "KLUv/WAAES0BAFgAICAgQAB2ADmAAAgADQ8E/tAZ/GBwDBW4ynVpcrvr0sSugis=",
    "KLUv/WAAES0BAGAAbDhQnwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAbDhQnwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAbDhQnwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAbDhQnwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAbDhQnwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAbDhQnwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAbDhQnwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAbDhQnwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAFgAbDhQnwB2ADmAAAgADQ8E/tAZ/GBwDBW4ynVpcrvr0sSugis=",
    "KLUv/WAAES0BAFgAbDhQnwB2ADmAAAgADQ8E/tAZ/GBwDBW4ynVpcrvr0sSugis=",
    "KLUv/WAAES0BAFgAbDhQnwB2ADmAAAgADQ8E/tAZ/GBwDBW4ynVpcrvr0sSugis=",
    "KLUv/WAAES0BAFgAbDhQnwB2ADmAAAgADQ8E/tAZ/GBwDBW4ynVpcrvr0sSugis=",
    "KLUv/WAAES0BAFgAbDhQnwB2ADmAAAgADQ8E/tAZ/GBwDBW4ynVpcrvr0sSugis=",
    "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",
    "KLUv/WAAER0BAEgAlPKAdgA5gAAIAAwPBP7QGfxgcAwVuPV1aQIdcL9pV8EV",
    "KLUv/WAAES0BAGAAczFQnwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAczFQnwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAczFQnwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAczFQnwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAczFQnwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAczFQnwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAczFQnwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAczFQnwAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAFgAczFQnwB2ADmAAAgADQ8E/tAZ/GBwDBW4ynVpcrvr0sSugis=",
    "KLUv/WAAES0BAFgAczFQnwB2ADmAAAgADQ8E/tAZ/GBwDBW4ynVpcrvr0sSugis=",
    "KLUv/WAAES0BAFgAczFQnwB2ADmAAAgADQ8E/tAZ/GBwDBW4ynVpcrvr0sSugis=",
    "KLUv/WAAES0BAFgAczFQnwB2ADmAAAgADQ8E/tAZ/GBwDBW4ynVpcrvr0sSugis=",
    "KLUv/WAAES0BAFgAczFQnwB2ADmAAAgADQ8E/tAZ/GBwDBW4ynVpcrvr0sSugis=",
    "KLUv/WAAES0BAFgAczFQnwB2ADmAAAgADQ8E/tAZ/GBwDBW4ynVpcrvr0sSugis=",
    "KLUv/WAAES0BAFgAczFQnwB2ADmAAAgADQ8E/tAZ/GBwDBW4ynVpcrvr0sSugis=",
    "KLUv/WAAES0BAFgAczFQnwB2ADmAAAgADQ8E/tAZ/GBwDBW4ynVpcrvr0sSugis=",
    "KLUv/WAAES0BAGAAjIyMrAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAjIyMrAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAjIyMrAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAjIyMrAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAICAgrAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAICAgrAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAICAgrAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAICAgrAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAFgAjIyMrAB2ADmAAAgADQ8E/tAZ/GBwDBW4ynVpcrvr0sSugis=",
    "KLUv/WAAES0BAFgAjIyMrAB2ADmAAAgADQ8E/tAZ/GBwDBW4ynVpcrvr0sSugis=",
    "KLUv/WAAES0BAFgAjIyMrAB2ADmAAAgADQ8E/tAZ/GBwDBW4ynVpcrvr0sSugis=",
    "KLUv/WAAES0BAFgAjIyMrAB2ADmAAAgADQ8E/tAZ/GBwDBW4ynVpcrvr0sSugis=",
    "KLUv/WAAES0BAFgAICAgrAB2ADmAAAgADQ8E/tAZ/GBwDBW4ynVpcrvr0sSugis=",
    "KLUv/WAAES0BAFgAICAgrAB2ADmAAAgADQ8E/tAZ/GBwDBW4ynVpcrvr0sSugis=",
    "KLUv/WAAES0BAFgAICAgrAB2ADmAAAgADQ8E/tAZ/GBwDBW4ynVpcrvr0sSugis=",
    "KLUv/WAAES0BAFgAICAgrAB2ADmAAAgADQ8E/tAZ/GBwDBW4ynVpcrvr0sSugis=",
    "KLUv/WAAES0BAGAAICAgQAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAICAgQAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAICAgQAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAICAgQAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAICAgQAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAICAgQAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAICAgQAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAGAAICAgQAAAAAAAAAAHAA0PBP7QGfxgcAwVuApYyjEuTewquAI=",
    "KLUv/WAAES0BAFgAICAgQAB2ADmAAAgADQ8E/tAZ/GBwDBW4ynVpcrvr0sSugis=",
    "KLUv/WAAES0BAFgAICAgQAB2ADmAAAgADQ8E/tAZ/GBwDBW4ynVpcrvr0sSugis=",
    "KLUv/WAAES0BAFgAICAgQAB2ADmAAAgADQ8E/tAZ/GBwDBW4ynVpcrvr0sSugis=",
    "KLUv/WAAES0BAFgAICAgQAB2ADmAAAgADQ8E/tAZ/GBwDBW4ynVpcrvr0sSugis=",
    "KLUv/WAAES0BAFgAICAgQAB2ADmAAAgADQ8E/tAZ/GBwDBW4ynVpcrvr0sSugis=",
    "KLUv/WAAES0BAFgAICAgQAB2ADmAAAgADQ8E/tAZ/GBwDBW4ynVpcrvr0sSugis=",
    "KLUv/WAAES0BAFgAICAgQAB2ADmAAAgADQ8E/tAZ/GBwDBW4ynVpcrvr0sSugis=",
    "KLUv/WAAES0BAFgAICAgQAB2ADmAAAgADQ8E/tAZ/GBwDBW4ynVpcrvr0sSugis=",
]
