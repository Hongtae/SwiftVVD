import Foundation
import VVD
import XCTest
@testable import VUI

final class GraphicsContextDirectColorMatrixTests: XCTestCase {
    struct Input: Decodable {
        let scene: Int
        let color: [Double]
        let alpha: Double
        let linear: Bool
        let empty: Bool
        let columns: [Float]
        let scale: Int
        let pixels: Data
        let premultiplied: Bool?
    }

    private func matrix(_ c: [Float]) -> ColorMatrix {
        var value = ColorMatrix()
        value.r1 = c[0]
        value.g1 = c[1]
        value.b1 = c[2]
        value.a1 = c[3]
        value.r2 = c[4]
        value.g2 = c[5]
        value.b2 = c[6]
        value.a2 = c[7]
        value.r3 = c[8]
        value.g3 = c[9]
        value.b3 = c[10]
        value.a3 = c[11]
        value.r4 = c[12]
        value.g4 = c[13]
        value.b4 = c[14]
        value.a4 = c[15]
        value.r5 = c[16]
        value.g5 = c[17]
        value.b5 = c[18]
        value.a5 = c[19]
        return value
    }

    @MainActor func testDirectColorMatrixAcrossReceivingPaths() async throws {
        // Retain complete images for alpha association, color spaces and both densities.
        let environment = ProcessInfo.processInfo.environment
        let output = environment["VUI_DIRECT_MATRIX_CAPTURE_DIRECTORY"].map { URL(fileURLWithPath: $0) }
        if let output {
            try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        }
        let compressed = try XCTUnwrap(Data(base64Encoded: directMatrixReferences))
        let stream = OutputStream.toMemory()
        guard case .success = decompress(input: InputStream(data: compressed), output: stream,
                                        algorithm: .zstd) else {
            return XCTFail("Invalid direct matrix controls")
        }
        let decoded = try XCTUnwrap(stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data)
        let inputs = try JSONDecoder().decode([Input].self, from: decoded)
        XCTAssertEqual(inputs.count, 312)
        try await withGraphicsTestDeviceContext { device in
            var retainedResources: AnyObject?
            defer { withExtendedLifetime(retainedResources) {} }
            let queue = try XCTUnwrap(device.renderQueue())
            for input in inputs {
                let size = CGSize(width: 8 * input.scale, height: 8 * input.scale)
                let reference = input.pixels
                let count = Int(size.width * size.height) * 4
                XCTAssertEqual(reference.count, count + 256)
                XCTAssertEqual(reference.suffix(256), Data(repeating: 0, count: 256))
                for route in ["immediate", "recording", "canvas", "surface"] {
                    var first: Data?
                    for repetition in [0, 1] {
                        let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(queue.makeCommandBuffer()))
                        var context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(),
                            environment: .init(), viewport: CGRect(origin: .zero, size: size),
                            contentOffset: .zero, contentScaleFactor: route == "canvas" ? CGFloat(input.scale) : 1, resolution: size,
                            commandBuffer: commands))
                        retainedResources = context.deviceResources
                        context.clear(with: .clear)
                        func paint(_ original: inout GraphicsContext) {
                            original.addFilter(.colorMatrix(matrix(input.columns),
                                isPremultiplied: input.premultiplied ?? false),
                                options: input.linear ? .linearColor : [])
                            if !input.empty {
                                original.fill(Path(CGRect(x: 2, y: 2, width: 4, height: 4)),
                                    with: .color(Color(.sRGB, red: input.color[0],
                                        green: input.color[1], blue: input.color[2], opacity: input.alpha)),
                                    style: FillStyle(antialiased: false))
                            }
                        }
                        var retained: [Any] = []
                        if route == "recording" {
                            var source = context.recordingContext(size: size)
                            source.scaleBy(x: CGFloat(input.scale), y: CGFloat(input.scale))
                            paint(&source)
                            let contents = source.recording!.moveContents()
                            let sourceRoot = contents.rootLayer
                            let items = sourceRoot?.items ?? []
                            let styles = items.map(\.style)
                            contents.draw(in: context)
                            XCTAssertEqual(sourceRoot?.items.map(ObjectIdentifier.init) ?? [], items.map(ObjectIdentifier.init))
                            for (item, style) in zip(items, styles) { XCTAssertTrue(item.style === style) }
                        } else if route == "canvas" || route == "surface" {
                            var callbacks = 0
                            var sourceRoot: RBDisplayList.Layer?
                            let canvas = Canvas { recording, proposedSize in
                                callbacks += 1
                                XCTAssertEqual(proposedSize, CGSize(width: 8, height: 8))
                                XCTAssertEqual(recording.transform, .identity)
                                XCTAssertNil(recording.storage.backend)
                                XCTAssertEqual(recording.recording?.builder.profile.rawValue, 1)
                                paint(&recording)
                                sourceRoot = recording.recording?.builder.contents?.rootLayer
                            }
                            let rendererHost = DirectMatrixHost()
                            let host = ViewGraph(rootViewType: type(of: canvas), content: canvas,
                                rendererHost: rendererHost, features: [DirectMatrixCanvasProfile()])
                            host.setSize(CGSize(width: 8, height: 8))
                            host.instantiateIfNeeded()
                            try host.data.withCurrent {
                                host.data.rootSubgraph.update()
                                let list = try XCTUnwrap(host.rootDisplayList).value
                                let items = sourceRoot?.items ?? []
                                let styles = items.map(\.style)
                                if route == "surface" {
                                    let inputs = GraphicsContext.DrawingInputs(sceneResources: context.sceneResources,
                                        viewport: context.viewport, contentScaleFactor: CGFloat(input.scale),
                                        resourceCommandQueue: context.commandQueue)
                                    let surface = RenderBackend.Surface(inputs: inputs, environment: .init()) { receiving in
                                        XCTAssertNil(receiving.storage.backend)
                                        XCTAssertEqual(receiving.recording?.builder.profile.rawValue, 2)
                                        var receiving = receiving
                                        receiving.scaleBy(x: CGFloat(input.scale), y: CGFloat(input.scale))
                                        DisplayList.GraphicsRenderer().render(list: list, at: .zero, in: receiving)
                                    }
                                    surface.draw(in: context)
                                    retained.append(surface)
                                } else {
                                    DisplayList.GraphicsRenderer().render(list: list, at: .zero, in: context)
                                }
                                XCTAssertEqual(sourceRoot?.items.map(ObjectIdentifier.init) ?? [],
                                    items.map(ObjectIdentifier.init))
                                for (item, style) in zip(items, styles) { XCTAssertTrue(item.style === style) }
                                host.data.rootSubgraph.update()
                                _ = host.rootDisplayList?.value
                                XCTAssertEqual(callbacks, 1)
                            }
                            retained.append(contentsOf: [host, rendererHost])
                        } else {
                            context.scaleBy(x: CGFloat(input.scale), y: CGFloat(input.scale))
                            paint(&context)
                        }
                        context.finish()
                        let done = expectation(description: "direct color matrix")
                        commands.addCompletedHandler { _ in done.fulfill() }
                        XCTAssertNoThrow(try commands.commit())
                        wait(for: [done], timeout: 20)
                        XCTAssertEqual(context.backdrop.width, Int(size.width))
                        XCTAssertEqual(context.backdrop.height, Int(size.height))
                        let actual = Data(try readGraphicsRGBA8(context.backdrop, device: device,
                                                               clampsRGBToAlpha: false))
                        let maximum = zip(actual, reference.prefix(count)).map { abs(Int($0) - Int($1)) }.max()!
                        XCTAssertLessThanOrEqual(maximum, 2,
                            "scene \(input.scene), scale \(input.scale), route \(route), repetition \(repetition)")
                        if let first { XCTAssertEqual(actual, first, "Repeated \(route) render changed") } else { first = actual }
                        if let output {
                            try actual.write(to: output.appendingPathComponent(
                                "\(input.scene)-\(input.scale)-\(route)-\(repetition).rgba"))
                        }
                        withExtendedLifetime(retained) {}
                    }
                }
            }
        }
    }
}

private final class DirectMatrixCanvasProfile: ViewGraphFeature {
    func modifyViewInputs(inputs: inout _ViewInputs, graph: ViewGraph) {
        inputs[UsingGraphicsRenderer.self] = true
    }
}

private final class DirectMatrixHost: ViewRendererHost {
    var storage: ViewGraph!
    let sceneResources = SceneResources()
    var currentTimestamp = Time(seconds: 0)
    var valuesNeedingUpdate: ViewGraphRootValues = []
    var renderingPhase = ViewRenderingPhase()
    var externalUpdateCount = 0
    var viewGraph: ViewGraph { storage }
    var responderNode: ResponderNode? { nil }
    var gestureGraph: GestureGraph? { nil }
    func requestUpdate(after: Double) {}
    func `as`<T>(_ type: T.Type) -> T? { self as? T }
    func updateRootView() {}
    func updateEnvironment() {}
    func updateSize() {}
    func updateSafeArea() {}
    func updateContainerSize() {}
}

private let directMatrixReferences = [
    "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",
].joined()
