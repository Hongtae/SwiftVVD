import Foundation
import VVD
import XCTest
@testable import VUI

final class GraphicsContextShadingSendableTests: XCTestCase {
    private var retainedDeviceResources: AnyObject?

    override func tearDown() { retainedDeviceResources = nil }

    private actor ShadingOwner {
        let value: GraphicsContext.Shading

        init(_ value: GraphicsContext.Shading) { self.value = value }
        func read() -> GraphicsContext.Shading { value }
    }

    func testPublicShadingConformanceAndTaskHandoff() async {
        func requireSendable<Value: Sendable>(_ value: Value) -> Value { value }
        let gradient = Gradient(colors: [.red, .blue])
        let shader = Shader(function: ShaderFunction(library: .default, name: "retained"),
                            arguments: [.float(0.75), .color(.primary)])
        let values: [GraphicsContext.Shading] = [
            .foreground, .backdrop, .color(.primary), .color(.sRGB, white: 0.5),
            .style(.red), .linearGradient(gradient, startPoint: .zero, endPoint: .init(x: 8, y: 8)),
            .radialGradient(gradient, center: .zero, startRadius: 0, endRadius: 8),
            .conicGradient(gradient, center: .zero), .shader(shader),
            .tiledImage(Image(systemName: "star")),
            .palette([.color(.red), .color(.blue)])
        ]
        let original = requireSendable(values)
        for value in original {
            let owner = ShadingOwner(value)
            let received = await owner.read()
            let copied = await Task.detached { received }.value
            XCTAssertEqual(String(describing: copied.storage), String(describing: value.storage))
        }
    }

    func testResolvedPaletteAndShaderCopiesKeepPublishedArguments() async throws {
        var environment = EnvironmentValues()
        environment.colorScheme = .light
        let frame = CGRect(x: 0, y: 0, width: 8, height: 8)
        let context = GraphicsContext(recording: RBDisplayList(viewport: frame),
            environment: environment, inputs: .init(sceneResources: SceneResources(),
                viewport: frame, contentScaleFactor: 1, resourceCommandQueue: nil))
        var shader = Shader(function: ShaderFunction(library: .default, name: "retained"),
                            arguments: [.float(0.75), .color(.primary)])
        let source = context.resolve(.palette([.shader(shader), .color(.primary)]))
        shader.arguments[0] = .float(100)
        let owner = ShadingOwner(source)
        for _ in 0..<32 {
            let received = await owner.read()
            let snapshot = await Task.detached { received }.value
            guard case let .resolved(.levels(levels)) = snapshot.storage,
                  levels.count == 2, case var .shader(resolved, _) = levels[0],
                  case let .color(color) = levels[1] else {
                return XCTFail("Expected retained shader and resolved color")
            }
            XCTAssertEqual(resolved.rbShader?.arguments[0].floats, [0.75])
            XCTAssertEqual(color, VUI.Color.primary.resolveHDR(in: environment))
            let original = try XCTUnwrap(resolved.rbShader)
            var data = resolved.animatableData
            data.scale(by: 2)
            resolved.animatableData = data
            XCTAssertFalse(resolved.rbShader === original)
            XCTAssertEqual(original.arguments[0].floats, [0.75])
            XCTAssertEqual(resolved.rbShader?.arguments[0].floats, [1.5])
        }
        let received = await owner.read()
        let outputs = await withTaskGroup(of: [Float].self, returning: [[Float]].self) { group in
            for index in 1...32 {
                group.addTask {
                    guard case let .resolved(.levels(levels)) = received.storage,
                          case var .shader(resolved, _) = levels[0] else { return [] }
                    let original = resolved.rbShader!
                    var data = resolved.animatableData
                    data.scale(by: Double(index))
                    resolved.animatableData = data
                    return [original.arguments[0].floats[0],
                            resolved.rbShader!.arguments[0].floats[0] / Float(index)]
                }
            }
            var outputs: [[Float]] = []
            for await output in group { outputs.append(output) }
            return outputs
        }
        XCTAssertEqual(outputs, Array(repeating: [0.75, 0.75], count: 32))
    }

    func testResolvedImageAndShaderResourcesDrawAfterTaskHandoff() async throws {
        let device = try makeGraphicsTestDeviceContext()
        let queue = try XCTUnwrap(device.renderQueue())
        let size = CGSize(width: 8, height: 8)
        let frame = CGRect(origin: .zero, size: size)
        func resolve(_ shaderPaint: Bool) throws -> GraphicsContext.Shading {
            let commands = try XCTUnwrap(queue.makeCommandBuffer())
            let drawing = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(),
                environment: .init(), viewport: frame, contentOffset: .zero,
                contentScaleFactor: 1, resolution: size, commandBuffer: commands))
            retainedDeviceResources = drawing.deviceResources
            if shaderPaint {
                let bundleName = Bundle.module.bundleURL.lastPathComponent
                    .replacingOccurrences(of: "VUITests", with: "VUI")
                let bundleURL = Bundle.module.bundleURL.deletingLastPathComponent()
                    .appendingPathComponent(bundleName, isDirectory: true)
                let bundle = try XCTUnwrap(Bundle(url: bundleURL))
                let url = try XCTUnwrap(bundle.url(forResource: "custom_shape.frag",
                    withExtension: "spv", subdirectory: "SPIRV"))
                let shader = Shader(function: ShaderFunction(library: ShaderLibrary(url: url),
                    name: "custom_shape"), arguments: [.float4(0.25, 0.5, 0.75, 1), .boundingRect])
                return drawing.resolve(.shader(shader, bounds: frame))
            } else {
                let image = Image(size: CGSize(width: 4, height: 4)) { context in
                    context.fill(Path(CGRect(x: 0, y: 0, width: 4, height: 4)),
                        with: .color(.init(.sRGB, red: 0.25, green: 0.5, blue: 0.75)),
                        style: .init(antialiased: false))
                }
                return drawing.resolve(.tiledImage(image))
            }
        }
        for shaderPaint in [false, true] {
            // The resolving context and original image/shader have returned
            // before the saved value crosses a task or reaches a new encoder.
            let saved = try resolve(shaderPaint)
            let received = await ShadingOwner(saved).read()
            let moved = await Task.detached { received }.value
            var immediate: [UInt8]?
            for recorded in [false, true] {
                let commands = try XCTUnwrap(queue.makeCommandBuffer())
                let drawing = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(),
                    environment: .init(), viewport: frame, contentOffset: .zero,
                    contentScaleFactor: 1, resolution: size, commandBuffer: commands))
                retainedDeviceResources = drawing.deviceResources
                drawing.clear(with: .clear)
                if recorded {
                    let recorder = drawing.recordingContext(size: size)
                    recorder.fill(Path(frame), with: moved, style: .init(antialiased: false))
                    recorder.recording!.moveContents().draw(in: drawing)
                } else {
                    drawing.fill(Path(frame), with: moved, style: .init(antialiased: false))
                }
                drawing.finish()
                let completed = expectation(description: "shading handoff readback")
                commands.addCompletedHandler { _ in completed.fulfill() }
                XCTAssertNoThrow(try commands.commit())
                await fulfillment(of: [completed], timeout: 10)
                let pixels = try readGraphicsRGBA8(drawing.backdrop, device: device)
                XCTAssertEqual(pixels.count, 256)
                if let immediate { XCTAssertEqual(pixels, immediate) } else { immediate = pixels }
                if let folder = ProcessInfo.processInfo.environment["VUI_SHADING_HANDOFF_CAPTURE_DIRECTORY"] {
                    let directory = URL(fileURLWithPath: folder)
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    try Data(pixels).write(to: directory.appendingPathComponent(
                        "handoff-\(shaderPaint)-\(recorded).rgba"))
                }
                for index in 0..<64 {
                    for (channel, expected) in [64, 128, 191, 255].enumerated() {
                        XCTAssertEqual(Int(pixels[index * 4 + channel]), expected, accuracy: 1,
                            "shader \(shaderPaint), replay \(recorded), pixel \(index), channel \(channel)")
                    }
                }
            }
        }
    }
}
