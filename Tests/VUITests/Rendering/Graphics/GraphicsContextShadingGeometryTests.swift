import XCTest
import VVD
@testable import VUI

private typealias Color = VUI.Color

final class GraphicsContextShadingGeometryTests: XCTestCase {
    private final class CaptureEncoder: RenderCommandEncoder {
        var isCompleted = false
        var commandBuffer: CommandBuffer { fatalError("Only vertex uploads are captured") }
        private var buffer: GPUBuffer?
        private var offset = 0
        var vertices: [_Vertex] = []

        func endEncoding() { isCompleted = true }
        func waitEvent(_ event: GPUEvent) {}
        func signalEvent(_ event: GPUEvent) {}
        func waitSemaphoreValue(_ semaphore: GPUSemaphore, value: UInt64) {}
        func signalSemaphoreValue(_ semaphore: GPUSemaphore, value: UInt64) {}
        func setResource(_ resource: ShaderBindingSet, index: Int) {}
        func setViewport(_ viewport: Viewport) {}
        func setScissorRect(_ rect: ScissorRect) {}
        func setRenderPipelineState(_ state: RenderPipelineState) {}
        func setVertexBuffer(_ buffer: GPUBuffer, offset: Int, index: Int) {
            XCTAssertEqual(index, 0)
            self.buffer = buffer
            self.offset = offset
        }
        func setVertexBuffers(_ buffers: [GPUBuffer], offsets: [Int], index: Int) {}
        func setDepthStencilState(_ state: DepthStencilState?) {}
        func setDepthClipMode(_ mode: DepthClipMode) {}
        func setCullMode(_ mode: CullMode) {}
        func setFrontFacing(_ winding: Winding) {}
        func setBlendColor(red: Float, green: Float, blue: Float, alpha: Float) {}
        func setStencilReferenceValue(_ value: UInt32) {}
        func setStencilReferenceValues(front: UInt32, back: UInt32) {}
        func setDepthBias(_ depthBias: Float, slopeScale: Float, clamp: Float) {}
        func pushConstant<D: DataProtocol>(stages: ShaderStageFlags, offset: Int, data: D) {}
        func memoryBarrier(after: RenderStages, before: RenderStages) {}
        func draw(vertexStart: Int, vertexCount: Int, instanceCount: Int, baseInstance: Int) {
            guard let buffer, let contents = buffer.contents() else {
                XCTFail("Missing uploaded vertices")
                return
            }
            XCTAssertEqual(vertexStart, 0)
            XCTAssertEqual(instanceCount, 1)
            XCTAssertEqual(baseInstance, 0)
            XCTAssertLessThanOrEqual(offset + vertexCount * MemoryLayout<_Vertex>.stride,
                                     buffer.length)
            vertices = Array(UnsafeBufferPointer(
                start: contents.advanced(by: offset).assumingMemoryBound(to: _Vertex.self),
                count: vertexCount
            ))
        }
        func drawIndexed(indexCount: Int, indexType: IndexType, indexBuffer: GPUBuffer,
                         indexBufferOffset: Int, instanceCount: Int, baseVertex: Int,
                         baseInstance: Int) {
            XCTFail("Shading must preserve the non-indexed vertex draw")
        }
    }

    private final class ResolutionCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        var value: Int {
            lock.lock()
            defer { lock.unlock() }
            return count
        }
        func increment() {
            lock.lock()
            defer { lock.unlock() }
            count += 1
        }
    }

    private struct CounterKey: EnvironmentKey {
        static let defaultValue: ResolutionCounter? = nil
    }

    private enum CountingColorDefinition: SystemColorDefinition {
        static func value(for type: SystemColorType,
                          environment: EnvironmentValues) -> Color.ResolvedHDR {
            environment[CounterKey.self]?.increment()
            return Color.ResolvedHDR(Color(
                .displayP3,
                red: environment.colorScheme == .dark ? 0.75 : 0.25,
                green: environment.colorSchemeContrast == .increased ? 0.6 : 0.4,
                blue: type == .primary ? 0.2 : 0.8,
                opacity: 0.65
            ).resolve(in: environment))
        }
    }

    private func makeContext() throws -> GraphicsContext {
        guard let deviceContext = makeGraphicsDeviceContext() else {
            throw XCTSkip("Graphics device unavailable")
        }
        let queue = try XCTUnwrap(deviceContext.renderQueue())
        let commandBuffer = try XCTUnwrap(queue.makeCommandBuffer())
        return try XCTUnwrap(GraphicsContext(
            sceneResources: SceneResources(), environment: EnvironmentValues(),
            viewport: CGRect(x: 0, y: 0, width: 32, height: 32),
            contentOffset: .zero, contentScaleFactor: 1,
            resolution: CGSize(width: 32, height: 32), commandBuffer: commandBuffer
        ))
    }

    private func capture(_ shading: GraphicsContext.Shading,
                         in context: GraphicsContext,
                         solidColorBounds: CGRect? = nil) -> [_Vertex] {
        let encoder = CaptureEncoder()
        let pass = RenderCommandPass(
            encoder: encoder,
            descriptor: RenderPassDescriptor(colorAttachments: [
                .init(renderTarget: context.renderTargets.source)
            ]),
            viewport: context.viewport, sampleCount: 1
        )
        context.encodeShadingBoxCommand(
            renderPass: pass, shading: shading, stencil: .ignore, blendState: .opaque,
            solidColorBounds: solidColorBounds
        )
        pass.end()
        return encoder.vertices
    }

    private func assertBitsEqual(_ actual: [_Vertex], _ expected: [_Vertex],
                                 _ label: String,
                                 file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(MemoryLayout<_Vertex>.stride, 8 * MemoryLayout<Float>.stride,
                       file: file, line: line)
        XCTAssertEqual(actual.count, expected.count, label, file: file, line: line)
        let actualWords = actual.withUnsafeBytes { Array($0.bindMemory(to: UInt32.self)) }
        let expectedWords = expected.withUnsafeBytes { Array($0.bindMemory(to: UInt32.self)) }
        XCTAssertEqual(actualWords, expectedWords, label, file: file, line: line)
    }

    func testSolidShadingResolvesOnceAndReevaluatesEnvironment() throws {
        var context = try makeContext()
        let counter = ResolutionCounter()
        context.environment[CounterKey.self] = counter
        context.environment.systemColorDefinition = .init(base: CountingColorDefinition.self)
        let color = Color.primary.opacity(0.37)
        var previous: [UInt32]?
        for (index, scheme) in [ColorScheme.light, .dark, .light].enumerated() {
            context.environment.colorScheme = scheme
            let actual = capture(.color(color), in: context)
            XCTAssertEqual(counter.value, index * 2 + 1)
            let expected = _premultipliedVertexColor(color.backendColor(in: context.environment))
            XCTAssertEqual(actual.count, 6)
            for vertex in actual {
                XCTAssertEqual([vertex.color.0.bitPattern, vertex.color.1.bitPattern,
                                vertex.color.2.bitPattern, vertex.color.3.bitPattern],
                               [expected.0.bitPattern, expected.1.bitPattern,
                                expected.2.bitPattern, expected.3.bitPattern])
            }
            let words = actual.withUnsafeBytes { Array($0.bindMemory(to: UInt32.self)) }
            if let previous { XCTAssertNotEqual(words, previous) }
            previous = words
        }
    }

    func testLinearShadingResolvesEachInputColorOncePerDraw() throws {
        var context = try makeContext()
        let counter = ResolutionCounter()
        context.environment[CounterKey.self] = counter
        context.environment.systemColorDefinition = .init(base: CountingColorDefinition.self)
        let gradient = Gradient(stops: [
            .init(color: .primary.opacity(0.35), location: 0.2),
            .init(color: .secondary, location: 0.8)
        ])
        for (index, scheme) in [ColorScheme.light, .dark, .light].enumerated() {
            context.environment.colorScheme = scheme
            _ = capture(.linearGradient(gradient, startPoint: .zero,
                endPoint: CGPoint(x: 20, y: 10)), in: context)
            XCTAssertEqual(counter.value, (index + 1) * 2)
        }
    }

    func testRadialShadingResolvesEachInputColorOnce() throws {
        var context = try makeContext()
        context.viewTransform = .identity
        let counter = ResolutionCounter()
        context.environment[CounterKey.self] = counter
        context.environment.systemColorDefinition = .init(base: CountingColorDefinition.self)
        let gradient = Gradient(stops: [
            .init(color: .primary, location: 0.25),
            .init(color: .secondary, location: 0.75)
        ])
        _ = capture(.radialGradient(
            gradient, center: .zero, startRadius: 0, endRadius: 0.4
        ), in: context)
        XCTAssertEqual(counter.value, 2)
    }

    func testSolidShadingPreservesEveryUploadedComponent() throws {
        var context = try makeContext()
        let boundsCases: [CGRect?] = [
            nil,
            CGRect(x: -1, y: -1, width: 2, height: 2),
            CGRect(x: -0.875, y: -0.625, width: 1.125, height: 0.75),
            CGRect(x: 0.75, y: 0.5, width: -1.25, height: -0.875),
            CGRect(x: -0.0, y: 0.0, width: 0, height: 0),
            CGRect(x: CGFloat(Float(0.5).nextUp), y: CGFloat(Float(-0.5).nextDown),
                   width: 0.25, height: 0.125)
        ]
        let colors: [Color] = [
            .primary, .secondary.opacity(0.37), .red, .clear,
            Color(.sRGB, red: -0.25, green: 1.25, blue: 0.6, opacity: 0.35),
            Color(.sRGBLinear, red: 0.125, green: 0.5, blue: 0.875, opacity: 0.6),
            Color(.displayP3, red: 0.9, green: 0.3, blue: 0.1, opacity: 0.4)
                .opacity(0.75)
        ]
        for scheme in [ColorScheme.light, .dark] {
            for contrast in [ColorSchemeContrast.standard, .increased] {
                context.environment.colorScheme = scheme
                context.environment._colorSchemeContrast = contrast
                let reference = ReferenceShadingGeometry(
                    environment: context.environment, viewTransform: context.viewTransform
                )
                for color in colors {
                    for bounds in boundsCases {
                        assertBitsEqual(capture(.color(color), in: context, solidColorBounds: bounds),
                                        reference.solid(color, bounds: bounds),
                                        "\(scheme)/\(contrast)/\(color)/\(String(describing: bounds))")
                    }
                }
            }
        }
    }

    func testSolidShadingPublicPixels() throws {
        let device = try XCTUnwrap(makeGraphicsTestDeviceContext())
        var retainedDeviceResources: AnyObject?
        let output = ProcessInfo.processInfo.environment["VUI_P3_ELLIPSE_CAPTURE_DIRECTORY"]
        let selected = ProcessInfo.processInfo.environment["VUI_P3_ELLIPSE_SCENE"].flatMap(Int.init)
        for scene in selected.map({ [$0] }) ?? Array(0..<12) {
            let native = try decode(references[scene])
            let size = CGSize(width: 32, height: 32)
            var first: [UInt8]?
            for msaa in [false, true] {
                for recorded in [false, true] {
                    let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
                    var environment = EnvironmentValues()
                    environment.disableMSAA = !msaa
                    var context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(),
                        environment: environment, viewport: CGRect(origin: .zero, size: size),
                        contentOffset: .zero, contentScaleFactor: 1, resolution: size,
                        commandBuffer: commands))
                    retainedDeviceResources = context.deviceResources
                    context.clear(with: .clear)
                    if recorded {
                        var recorder = context.recordingContext(size: size)
                        draw(&recorder, scene: scene)
                        recorder.recording!.moveContents().draw(in: context)
                    } else { draw(&context, scene: scene) }
                    let done = expectation(description: "P3 ellipse readback")
                    commands.addCompletedHandler { _ in done.fulfill() }
                    XCTAssertNoThrow(try commands.commit())
                    wait(for: [done], timeout: 10)
                    let pixels = try readGraphicsRGBA8(context.backdrop, device: device)
                    if let output {
                        try Data(pixels).write(to: URL(fileURLWithPath: output)
                            .appendingPathComponent("vui-\(scene)-\(msaa)-\(recorded).rgba"))
                    }
                    XCTAssertEqual(pixels.count, native.count)
                    let maximum = zip(pixels, native).map { abs(Int($0) - Int($1)) }.max() ?? 0
                    XCTAssertLessThanOrEqual(maximum, 2,
                        "scene \(scene), MSAA \(msaa), recorded \(recorded)")
                    if let first { XCTAssertTrue(first == pixels, "scene \(scene), replay/backend row") }
                    else { first = pixels }
                    withExtendedLifetime(retainedDeviceResources) {}
                }
            }
        }
    }
    private func draw(_ context: inout GraphicsContext, scene: Int) {
        let background = scene >= 8 || scene % 2 != 0
        let antialiased = scene >= 8 ? scene >= 10 : scene / 2 % 2 != 0
        let resolved = scene >= 8 ? scene == 11 : scene / 4 != 0
        if background {
            context.fill(Path(CGRect(x: 0, y: 0, width: 32, height: 32)),
                         with: .color(scene >= 8
                        ? VUI.Color(.sRGB, red: 77.0 / 128, green: 51.0 / 128,
                                blue: 26.0 / 128, opacity: 128.0 / 255)
                        : VUI.Color(.sRGB, red: 0.3, green: 0.2, blue: 0.1, opacity: 0.5)),
                         style: FillStyle(antialiased: false))
        }
        if scene == 8 { return }
        let path = Path(ellipseIn: CGRect(x: 3.25, y: 4.5, width: 24.5, height: 21.25))
        let color = VUI.Color(.displayP3, red: 0.85, green: 0.2, blue: 0.4, opacity: 0.37)
        let shading = GraphicsContext.Shading.color(color)
        context.fill(path, with: resolved ? context.resolve(shading) : shading,
                     style: FillStyle(antialiased: antialiased))
    }

    private func decode(_ value: String) throws -> [UInt8] {
        let compressed = try XCTUnwrap(Data(base64Encoded: value))
        let stream = OutputStream.toMemory()
        guard case .success = decompress(input: InputStream(data: compressed), output: stream, algorithm: .zstd) else {
            throw NSError(domain: "P3EllipseReference", code: 1)
        }
        let data = try XCTUnwrap(stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data)
        XCTAssertEqual(data.count, 4096)
        return Array(data)
    }

    private let references = [
        "KLUv/WAADz0CADAAVwYlXgAZoNBdA8BSDFHiAf0BqBTXTFUXlDQfZKqIQg1eSg868QeKyowKuJfTH0hx3rTjT+P8fxovpAjfuXtAJfCgqMoO",
        "KLUv/WAAD0UCAEAmGQ2AbxYtrxmo4OUB0C6GKvEQ/v/vBCU+UcY4/cGa4ppMXRDPB9EfJoO/P+juA3WZZe7BPyh+Q///v1WZqL2zpuksJci1Aw==",
        "KLUv/WAAD5ULAKJNLyFw2nUDYUzqU4OWb4GYvQZ/bdbx3EvaD+7/3WctE9kVKQMY+raICtRwLqeogKjAzoD2RnebXTnatXl7AyJcZWBuYUmYsqPtQSPtO7TZ2V5iX5dQ/c98lithgQ8rnWNmetyEBW48GwHYZbKxD+05GChPwTc0ML/4Xl9Q5h1K4mmrCE84nQLHmEhMfe+DcB/SWNBBevtLn6eo/ieEe5FHfU9nwYbpme50llfsAQTqZRaql3BAPQwWmyA6A/Aub1KgISII2KQCsaQDoBBFUtMGARw1xTS/6Ng104j1jQ1+2kCWg+9afVtWP+IrRSK5D3eOP2eNbInCwzIs1GKjF4nrvXFw8xjPT0i6xfoY2ATex4VtMHj8TYt8gGQyMzBPwBgg2WQ2QDgDCWMFFk7gfCI+gfrBFmcjAQXGwCbnjG6usgQZfDxWDhif7SDg+qTrPtFvBQs4+iDgyD8DUT0LtGetPgjm6QoNulpzAvnQ06Ko3BI=",
        "KLUv/WAAD20LABQKJhkNgCcZDYAvGRGGPhgXj0cYHJVLFx2YPTEZEocyGBKIURcgm2gWKqtvFi2vaRYrq1AyKxkPg5xuFi2urjQYE4liFiinYzUYFIkzqogqYRYnpk0XHplrFiusPxgYkFQXIZ6mWBcjoEUYG5QwGRGGVxcjn65BGBmRbBYsrZI3GBSLYRcnpTYYFIonGQ6BQxgakkIoRBgak1UXIp5gXxcmpDBiqIGqSJVISwBwzAQwuMkAMnkFjxCsECgUQSgoQiVQAkIYU650AYCmmKZLY3k/zecSBeMoP1F7M7OFnYLPkfeHNLUZD9uHxW9qLmAIYWh5M5xOovaai2zINp5CJbH0tnzMA41tGt7M2IhbM6DviYBOcrpYQiaV7tloZZUwzuUbUfoMcASs62niQRVZDBB0Dje4EJdKH1ttBqiQbgL+1yQuI3Ye7i2fivcPDKc6wCS0/4ezW03GQmefYnpgxiU4NdH1jMM8qcCWcAho",
        "KLUv/WAADz0CADAAVwYlXgAZoNBdA8BSDFHiAf0BqBTXTFUXlDQfZKqIQg1eSg868QeKyowKuJfTH0hx3rTjT+P8fxovpAjfuXtAJfCgqMoO",
        "KLUv/WAAD0UCAEAmGQ2AbxYtrxmo4OUB0C6GKvEQ/v/vBCU+UcY4/cGa4ppMXRDPB9EfJoO/P+juA3WZZe7BPyh+Q///v1WZqL2zpuksJci1Aw==",
        "KLUv/WAAD5ULAKJNLyFw2nUDYUzqU4OWb4GYvQZ/bdbx3EvaD+7/3WctE9kVKQMY+raICtRwLqeogKjAzoD2RnebXTnatXl7AyJcZWBuYUmYsqPtQSPtO7TZ2V5iX5dQ/c98lithgQ8rnWNmetyEBW48GwHYZbKxD+05GChPwTc0ML/4Xl9Q5h1K4mmrCE84nQLHmEhMfe+DcB/SWNBBevtLn6eo/ieEe5FHfU9nwYbpme50llfsAQTqZRaql3BAPQwWmyA6A/Aub1KgISII2KQCsaQDoBBFUtMGARw1xTS/6Ng104j1jQ1+2kCWg+9afVtWP+IrRSK5D3eOP2eNbInCwzIs1GKjF4nrvXFw8xjPT0i6xfoY2ATex4VtMHj8TYt8gGQyMzBPwBgg2WQ2QDgDCWMFFk7gfCI+gfrBFmcjAQXGwCbnjG6usgQZfDxWDhif7SDg+qTrPtFvBQs4+iDgyD8DUT0LtGetPgjm6QoNulpzAvnQ06Ko3BI=",
        "KLUv/WAAD20LABQKJhkNgCcZDYAvGRGGPhgXj0cYHJVLFx2YPTEZEocyGBKIURcgm2gWKqtvFi2vaRYrq1AyKxkPg5xuFi2urjQYE4liFiinYzUYFIkzqogqYRYnpk0XHplrFiusPxgYkFQXIZ6mWBcjoEUYG5QwGRGGVxcjn65BGBmRbBYsrZI3GBSLYRcnpTYYFIonGQ6BQxgakkIoRBgak1UXIp5gXxcmpDBiqIGqSJVISwBwzAQwuMkAMnkFjxCsECgUQSgoQiVQAkIYU650AYCmmKZLY3k/zecSBeMoP1F7M7OFnYLPkfeHNLUZD9uHxW9qLmAIYWh5M5xOovaai2zINp5CJbH0tnzMA41tGt7M2IhbM6DviYBOcrpYQiaV7tloZZUwzuUbUfoMcASs62niQRVZDBB0Dje4EJdKH1ttBqiQbgL+1yQuI3Ye7i2fivcPDKc6wCS0/4ezW03GQmefYnpgxiU4NdH1jMM8qcCWcAho",
        "KLUv/WAAD10AACBNMxqAAQD5518i",
        "KLUv/WAAD0UCAEBNMxqAiCY2rxmo4OUB0C6GKvEQ/v/vBCU+UcY4/cGa4ppMXRDPB9EfJoO/P+juA3WZZe7BPyh+Q///v1WZqL2zpuksJci1Aw==",
        "KLUv/WAAD8ULAEQLTTMagE4zGoBVMR6GYC8jj2ctJpVqLSiYaC0nlV9WMR6HVzEfiG8sKpuCJzOriCY2r4MnM6tRMhyDcCsqnIcmNa5wLCqcWDAfiX0oMad+WTAgiTEfiYIoM6pQfSkwpmwsKZmEJzSsYS8kkHIrK559KTGmdSotoGYuJpSHJzWudCssnyOQYy4kkYUnNK2FJzWtklswIIt8KTClWjAgik4zG4FkLiWST2UuJZNyKyyeeykvpHNVW6hxFggaApokCWDOBDK3yQCisAX/CoFEIBMUgUIChQQIIvZKBwGAppjmK4/8Ll9muQQ71v8p3Nundj7znzP5h6Whe1AfzpzZdirGA6mDYQLLhK0W4SIRX96mTsqWJj8zHIhsaCF2Oo2IkH4j30KkZ8I/P8kOns7ZdbrIJDVLSIMwDmumoD9gw8ZAq+fU5t48L3zEqdC7wxRuMP512C9XpBKU+nMxOOq900d/ZBin4yfvPKoeYVaMo2H1jBg1MyrhMKM=",
        "KLUv/WAAD8ULAEQLTTMagE4zGoBVMR6GYC8jj2ctJpVqLSiYaC0nlV9WMR6HVzEfiG8sKpuCJzOriCY2r4MnM6tRMhyDcCsqnIcmNa5wLCqcWDAfiX0oMad+WTAgiTEfiYIoM6pQfSkwpmwsKZmEJzSsYS8kkHIrK559KTGmdSotoGYuJpSHJzWudCssnyOQYy4kkYUnNK2FJzWtklswIIt8KTClWjAgik4zG4FkLiWST2UuJZNyKyyeeykvpHNVW6hxFggaApokCWDOBDK3yQCisAX/CoFEIBMUgUIChQQIIvZKBwGAppjmK4/8Ll9muQQ71v8p3Nundj7znzP5h6Whe1AfzpzZdirGA6mDYQLLhK0W4SIRX96mTsqWJj8zHIhsaCF2Oo2IkH4j30KkZ8I/P8kOns7ZdbrIJDVLSIMwDmumoD9gw8ZAq+fU5t48L3zEqdC7wxRuMP512C9XpBKU+nMxOOq900d/ZBin4yfvPKoeYVaMo2H1jBg1MyrhMKM=",
    ]

}

// Keep color resolution inside the former per-vertex loops as an independent oracle.
@inline(__always)
private func _premultipliedVertexColor(_ color: BackendColor) -> Float4 {
    let alpha = Float32(color.a)
    return (Float32(color.r) * alpha, Float32(color.g) * alpha,
            Float32(color.b) * alpha, alpha)
}
private struct ReferenceShadingGeometry {
    let environment: EnvironmentValues
    let viewTransform: CGAffineTransform

    func solid(_ c: Color, bounds: CGRect? = nil) -> [_Vertex] {
        var vertices: [_Vertex] = []

        let makeVertex = { (x: Scalar, y: Scalar) in
            _Vertex(position: Vector2(x, y).float2,
                    texcoord: Vector2.zero.float2,
                    color: _premultipliedVertexColor(c.backendColor(in: self.environment)))
        }
        if let box = bounds {
            vertices = [
                makeVertex(box.minX, box.minY), makeVertex(box.minX, box.maxY), makeVertex(box.maxX, box.minY),
                makeVertex(box.maxX, box.minY), makeVertex(box.minX, box.maxY), makeVertex(box.maxX, box.maxY)
            ]
        } else {
            vertices = [
                makeVertex(-1, -1), makeVertex(-1, 1), makeVertex(1, -1),
                makeVertex(1, -1), makeVertex(-1, 1), makeVertex(1, 1)
            ]
        }

        return vertices
    }

}
