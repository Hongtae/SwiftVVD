import Foundation
import VVD
import XCTest
@testable import VUI

final class GraphicsContextAlphaCanvasTests: XCTestCase {
    private struct Scene: Decodable {
        let extended: Bool
        let layer: Bool
        let linear: Bool
        let bits: UInt16
        let amplified: Bool
        let constant: Bool
    }

    private func paint(_ context: inout GraphicsContext, scene: Scene) {
        if scene.extended {
            var tag = context
            tag.addFilter(.brightness(0.5))
            tag.fill(Path(CGRect(x: 0, y: 0, width: 1, height: 1)), with: .color(.white))
        }
        var context = context
        var matrix = ColorMatrix()
        if scene.amplified {
            context.blendMode = .copy
            matrix.a4 = 128
            if scene.constant {
                matrix.r1 = 0
                matrix.g2 = 0
                matrix.b3 = 0
                matrix.b5 = 1
            }
        } else {
            matrix.a4 = 0
            matrix.a5 = 1
        }
        context.addFilter(.colorMatrix(matrix), options: scene.linear ? .linearColor : [])
        func fill(_ child: inout GraphicsContext) {
            child.fill(Path(CGRect(x: 2, y: 2, width: 4, height: 4)),
                       with: .color(Color(.sRGB, red: 0, green: 0, blue: 1,
                                          opacity: Double(Float16(bitPattern: scene.bits)))),
                       style: FillStyle(antialiased: false))
        }
        if scene.layer { context.drawLayer(content: fill) }
        else { fill(&context) }
    }

    func testCompleteCanvasPreservesAlphaPrecisionAndAmplification() throws {
        let rows = try JSONDecoder().decode([Scene].self, from: Data(AlphaCanvasReferences.metadata.utf8))
        XCTAssertEqual(rows.count, 104)
        let size = CGSize(width: 8, height: 8)
        let output = ProcessInfo.processInfo.environment["VUI_ALPHA_CANVAS_CAPTURE_DIRECTORY"]
            .map { URL(fileURLWithPath: $0) }
        let selected = ProcessInfo.processInfo.environment["VUI_ALPHA_CANVAS_SCENES"]
            .map { $0.split(separator: ",").compactMap { Int($0) } } ?? Array(rows.indices)
        precondition(!selected.isEmpty && selected.allSatisfy { rows.indices.contains($0) })
        let native = try AlphaCanvasReferences.images.map { value -> [UInt8] in
            let stream = OutputStream.toMemory()
            let data = try XCTUnwrap(Data(base64Encoded: value))
            guard case .success = decompress(input: InputStream(data: data), output: stream, algorithm: .zstd)
            else { throw CocoaError(.fileReadCorruptFile) }
            return Array(try XCTUnwrap(stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data))
        }
        for disabledHalf in [false, true] {
            var device = try makeGraphicsTestDeviceContext()
            if disabledHalf {
                device = GraphicsDeviceContext(device: GraphicsDeviceFeatureMask(device.device,
                    features: device.device.features.subtracting([.float16Arithmetic, .float16InputOutput])))
            }
            var retained: RenderDeviceResources?
            for index in selected {
                let scene = rows[index]
                for msaa in [false, true] {
                    var first: [UInt8]?
                    for surface in [false, true] {
                        let key = "alpha-\(index)-surface-\(surface)-float-\(disabledHalf)-msaa-\(msaa)"
                        let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(device.renderQueue()?.makeCommandBuffer()))
                        var environment = EnvironmentValues()
                        environment[EnvironmentValues.PlatformColorSchemeKey.self] = .light
                        environment.disableMSAA = !msaa
                        let receiver = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: environment,
                            viewport: CGRect(origin: .zero, size: size), contentOffset: .zero,
                            contentScaleFactor: 1, resolution: size, commandBuffer: commands))
                        retained = receiver.deviceResources
                        receiver.clear(with: .clear)
                        let initial = commands.encoders.count
                        var callbacks = 0
                        let canvas = Canvas { context, proposed in
                            callbacks += 1
                            XCTAssertEqual(proposed, size, key)
                            XCTAssertNil(context.storage.backend, key)
                            var context = context
                            self.paint(&context, scene: scene)
                            XCTAssertEqual(commands.encoders.count, initial, key)
                        }
                        let rendererHost = TestViewRendererHost()
                        let host = ViewGraph(rootViewType: type(of: canvas), content: canvas,
                            rendererHost: rendererHost, features: [AlphaCanvasProfile()])
                        host.setSize(size)
                        host.instantiateIfNeeded()
                        var receiving: RenderBackend.Surface?
                        try host.data.withCurrent {
                            host.data.rootSubgraph.update()
                            let list = try XCTUnwrap(host.rootDisplayList).value
                            XCTAssertEqual(callbacks, 1, key)
                            if surface {
                                receiving = RenderBackend.Surface(inputs: receiver.storage.inputs,
                                    environment: receiver.environment) { context in
                                    DisplayList.GraphicsRenderer().render(list: list, at: .zero, in: context)
                                    XCTAssertEqual(commands.encoders.count, initial, key)
                                }
                                receiving!.draw(in: receiver)
                            } else {
                                DisplayList.GraphicsRenderer().render(list: list, at: .zero, in: receiver)
                            }
                            host.data.rootSubgraph.update()
                            _ = host.rootDisplayList?.value
                            XCTAssertEqual(callbacks, 1, key)
                        }
                        let texture = receiver.backdrop
                        let done = expectation(description: key)
                        commands.addCompletedHandler { _ in done.fulfill() }
                        XCTAssertNoThrow(try commands.commit(), key)
                        wait(for: [done], timeout: 10)
                        let pixels = try readGraphicsRGBA8(texture, device: device)
                        XCTAssertEqual(pixels.count, 256, key)
                        XCTAssertEqual(zip(pixels, native[index]).map { abs(Int($0)-Int($1)) }.max() ?? 0, 0, key)
                        if let first {
                            XCTAssertEqual(zip(pixels, first).map { abs(Int($0)-Int($1)) }.max() ?? 0, 0, key)
                        } else { first = pixels }
                        if let output {
                            try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
                            try Data(pixels).write(to: output.appendingPathComponent(key + ".rgba"))
                        }
                        withExtendedLifetime((host, receiving)) {}
                    }
                }
            }
            withExtendedLifetime(retained) {}
        }
    }
}

private final class AlphaCanvasProfile: ViewGraphFeature {
    func modifyViewInputs(inputs: inout _ViewInputs, graph: ViewGraph) {
        inputs[UsingGraphicsRenderer.self] = true
    }
}
