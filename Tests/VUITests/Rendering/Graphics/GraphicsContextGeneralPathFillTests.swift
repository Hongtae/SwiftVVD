import XCTest
import VVD
@testable import VUI

final class GraphicsContextGeneralPathFillTests: XCTestCase {
    private final class Calls: @unchecked Sendable { var count = 0 }
    private struct WatchedStyle: ShapeStyle {
        let calls: Calls
        func _apply(to shape: inout _ShapeStyle_Shape) {
            calls.count += 1
            shape.resolvedShading = .color(.red.opacity(0.37))
        }
    }
    private var path: Path {
        var path = Path(roundedRect: CGRect(x: 3.25, y: 4.5, width: 21.5, height: 19.25), cornerRadius: 3.5)
        path.addRoundedRect(in: CGRect(x: 4.25, y: 5.5, width: 19.5, height: 17.25),
                            cornerSize: CGSize(width: 2.5, height: 2.5))
        return path
    }
    private func context(_ buffer: any CommandBuffer, scale: CGFloat = 1, msaa: Bool = true,
                         size: CGSize = CGSize(width: 32, height: 32),
                         viewport: CGRect? = nil) throws -> GraphicsContext {
        var environment = EnvironmentValues()
        environment.disableMSAA = !msaa
        return try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: environment,
            viewport: viewport ?? CGRect(origin: .zero, size: size * scale), contentOffset: .zero,
            contentScaleFactor: scale, resolution: size * scale, commandBuffer: buffer))
    }
    private func components(_ rect: ScissorRect) -> [Int] { [rect.x, rect.y, rect.width, rect.height] }

    func testGeneralPathKeepsReceivingPassAndPaintEvaluation() throws {
        let device = try makeGraphicsTestDeviceContext()
        try checkReceivingPass(device)
        let features = device.device.features
        if features.isSuperset(of: [.float16Arithmetic, .float16InputOutput]) {
            let ordered = GraphicsDeviceFeatureMask(
                device.device,
                features: features.subtracting([.float16Arithmetic, .float16InputOutput]))
            try checkReceivingPass(GraphicsDeviceContext(device: ordered))
        }
    }

    private func checkReceivingPass(_ device: GraphicsDeviceContext) throws {
        let queue = try XCTUnwrap(device.renderQueue())
        let resources = try XCTUnwrap(RenderDeviceResources.sharedInstance(commandQueue: queue))
        defer { withExtendedLifetime(resources) {} }
        for msaa in [false, true] {
            for clipped in [false, true] {
                let buffer = RenderPassCountingCommandBuffer(try XCTUnwrap(queue.makeCommandBuffer()))
                buffer.captureVertices = true
                var context = try context(buffer, msaa: msaa)
                if clipped { context.clip(to: Path(CGRect(x: 10, y: 10, width: 8, height: 8))) }
                let calls = Calls()
                let shading = GraphicsContext.Shading.style(WatchedStyle(calls: calls))
                context.fill(path, with: shading, style: FillStyle(eoFill: true))
                // A hard rectangular clip restricts the admitted single-sample root.
                XCTAssertEqual(buffer.descriptors.count, 1)
                let source = try XCTUnwrap(buffer.descriptors.first)
                XCTAssertTrue(source.colorAttachments[0].renderTarget === context.backdrop)
                XCTAssertEqual(source.depthStencilAttachment.loadAction, .clear)
                XCTAssertEqual(source.colorAttachments[0].loadAction, .load)
                XCTAssertEqual(source.colorAttachments[0].renderTarget?.sampleCount, 1)
                XCTAssertEqual(source.depthStencilAttachment.renderTarget?.sampleCount, 1)
                XCTAssertNil(source.colorAttachments[0].resolveTarget)
                XCTAssertEqual(source.colorAttachments[0].storeAction, .store)
                let scissor = clipped ? [10, 10, 8, 8] : [0, 0, 32, 32]
                let geometry = try XCTUnwrap(RBPathAccumulator.buffer(
                    for: path, transform: .identity, clip: context.viewport))
                // Ordered accumulation submits one quad per edge. The instanced
                // path covers thirteen edges at a time in a single draw.
                let ordered = context.deviceResources.usesOrderedPathAccumulation
                let draws = ordered ? geometry.edges : 1
                let counts = ordered ? Array(repeating: 4, count: draws) : [64]
                let instances = ordered ? Array(repeating: 1, count: draws) : [(geometry.edges + 12) / 13]
                let bases = (0..<draws).map { $0 * 4 }
                func checkDraws(_ encoder: RenderPassCommandRecorder) {
                    XCTAssertEqual(encoder.indexDraws.map(\.count), counts + [4])
                    XCTAssertEqual(encoder.indexBindings.map(\.instances), instances + [1])
                    XCTAssertEqual(encoder.indexBaseVertices, bases + [0])
                    XCTAssertEqual(encoder.drawScissors.map(components),
                                   Array(repeating: scissor, count: draws + 1))
                }
                checkDraws(try XCTUnwrap(buffer.encoders.first))
                XCTAssertEqual(calls.count, 1)
                let recording = context.recordingContext(size: CGSize(width: 32, height: 32))
                recording.fill(path, with: shading, style: FillStyle(eoFill: true))
                XCTAssertEqual(recording.recording?.items.count, 1)
                XCTAssertEqual(calls.count, 2)
                recording.recording!.moveContents().draw(in: context)
                XCTAssertEqual(buffer.descriptors.count, 2)
                checkDraws(try XCTUnwrap(buffer.encoders.dropFirst().first))
                XCTAssertEqual(calls.count, 2)
            }
        }
    }

    func testEffectsBlendsPartialViewportsAndNonfiniteGeometryKeepOriginalScissor() throws {
        guard let device = makeGraphicsDeviceContext() else { throw XCTSkip("Graphics device unavailable") }
        let queue = try XCTUnwrap(device.renderQueue())
        let resources = try XCTUnwrap(RenderDeviceResources.sharedInstance(commandQueue: queue))
        defer { withExtendedLifetime(resources) {} }
        for scene in 0..<11 {
            let buffer = RenderPassCountingCommandBuffer(try XCTUnwrap(queue.makeCommandBuffer()))
            let viewport = scene == 3 ? CGRect(x: 4, y: 0, width: 28, height: 32) : nil
            var context = try context(buffer, viewport: viewport)
            var shading = GraphicsContext.Shading.color(.red.opacity(0.37))
            switch scene {
            case 0: context.addFilter(.blur(radius: 2))
            case 1: context.blendMode = .copy
            case 2: context.addFilter(.shadow(color: .red, radius: 2, x: 4, y: 0))
            case 4: context.opacity = .nan
            case 5: context.opacity = -1
            case 6: context.transform = CGAffineTransform(a: .nan, b: 0, c: 0, d: 1, tx: 0, ty: 0)
            case 7: context.transform = CGAffineTransform(a: .infinity, b: 0, c: 0, d: 1, tx: 0, ty: 0)
            case 8:
                shading = .linearGradient(Gradient(colors: [.red, .blue]),
                    startPoint: .zero, endPoint: CGPoint(x: 30, y: 25))
            case 9: shading = .color(.sRGBLinear, red: 2, green: 0, blue: 0, opacity: 1)
            case 10: shading = .color(.sRGBLinear, red: .nan, green: 0, blue: 0, opacity: 1)
            default: break
            }
            context.fill(path, with: shading)
            let full = scene == 3 ? [4, 0, 28, 32] : [0, 0, 32, 32]
            let receivingScissors = zip(buffer.descriptors, buffer.encoders)
                .filter { $0.0.colorAttachments.first?.renderTarget === context.backdrop }
                .flatMap { $0.1.drawScissors.map(components) }
            XCTAssertEqual(Set(receivingScissors), [full], "receiving scene \(scene)")

            if scene == 0 || scene == 2 {
                // Blur and Shadow paint into a padded input before composing
                // into the receiving viewport.
                let source = try XCTUnwrap(buffer.descriptors.indices.first {
                    buffer.descriptors[$0].depthStencilAttachment.renderTarget != nil
                })
                let target = try XCTUnwrap(
                    buffer.descriptors[source].colorAttachments[0].renderTarget)
                XCTAssertGreaterThan(target.width, context.backdrop.width)
                XCTAssertGreaterThan(target.height, context.backdrop.height)
                XCTAssertEqual(target.sampleCount, 1)
                XCTAssertEqual(Set(buffer.encoders[source].drawScissors.map(components)),
                               [[0, 0, target.width, target.height]], "filter input scene \(scene)")
            } else {
                // Ordered Path accumulation can submit each edge separately.
                let encoder = try XCTUnwrap(buffer.encoders.first)
                XCTAssertEqual(Set(encoder.drawScissors.map(components)), [full], "source scene \(scene)")
            }
        }
    }

    private func render(_ device: GraphicsDeviceContext, queue: any CommandQueue,
                        scene: Int, color: VUI.Color, scale: CGFloat, msaa: Bool,
                        recorded: Bool, reuse: Bool, captureReceiving: Bool = false,
                        colorReceivingKey: String? = nil, cullingBounds: CGRect? = nil)
        throws -> (pixels: [UInt8], bounds: CGRect) {
        let source = try XCTUnwrap(queue.makeCommandBuffer())
        let capture = colorReceivingKey != nil
            ? ProcessInfo.processInfo.environment["VUI_PATH_COLOR_RECEIVING_CAPTURE_DIRECTORY"]
            : captureReceiving ? ProcessInfo.processInfo.environment["VUI_GENERAL_PATH_RECEIVING_CAPTURE_DIRECTORY"] : nil
        let diagnostic = capture == nil ? nil : RenderPassCountingCommandBuffer(source)
        let buffer: any CommandBuffer = diagnostic.map { $0 as any CommandBuffer } ?? source
        var context = try context(buffer, scale: scale, msaa: msaa,
            size: scene.isMultiple(of: 2) ? CGSize(width: 32, height: 32) : CGSize(width: 31, height: 29))
        context.clear(with: BackendColor(r: 0.15, g: 0.4, b: 0.7, a: scene == 0 ? 0 : 0.65))
        if let cullingBounds { context.clipBoundingRect = cullingBounds }
        var path = self.path
        var shading = GraphicsContext.Shading.color(color)
        var style = FillStyle(eoFill: true)
        switch scene {
        case 1: context.opacity = 0.5
        case 2: context.clip(to: Path(CGRect(x: 8, y: 4, width: 12, height: 24)))
        case 3: context.clip(to: Path(ellipseIn: CGRect(x: 8, y: 4, width: 12, height: 24)))
        case 4:
            let mask = Path(ellipseIn: CGRect(x: 5, y: 3, width: 22, height: 25))
            context.clipToLayer { $0.fill(mask, with: .color(.white.opacity(0.37))) }
        case 5: context.concatenate(CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 32, ty: 0))
        case 6: context.concatenate(CGAffineTransform(a: -1, b: 0.125, c: 0.25, d: 0.8, tx: 30, ty: 1.5))
        case 7: style = FillStyle(eoFill: false)
        case 9:
            path = Path { p in
                p.move(to: CGPoint(x: -6.25, y: 8.75))
                p.addCurve(to: CGPoint(x: 36, y: 22), control1: CGPoint(x: 28, y: -15), control2: CGPoint(x: 10, y: 45))
                p.addLine(to: CGPoint(x: -6.25, y: 8.75))
                p.closeSubpath()
            }
        case 10:
            path = Path { p in
                p.move(to: CGPoint(x: 12.999, y: 9.001))
                p.addLine(to: CGPoint(x: 14.001, y: 9.999))
                p.addLine(to: CGPoint(x: 12.001, y: 10.999))
                p.closeSubpath()
            }
        case 11:
            context.viewTransform = context.viewTransform.concatenating(
                CGAffineTransform(a: 0.8, b: 0.125, c: -0.25, d: 0.75, tx: 0.1, ty: -0.2))
        case 12:
            shading = .linearGradient(Gradient(colors: [color, .blue.opacity(0.28)]),
                startPoint: .zero, endPoint: CGPoint(x: 30, y: 25))
        case 13:
            shading = .radialGradient(Gradient(colors: [color, .blue.opacity(0.28)]),
                center: CGPoint(x: 14, y: 15), startRadius: 2, endRadius: 15)
        case 14: context.addFilter(.blur(radius: 2))
        case 15: context.addFilter(.shadow(color: .red, radius: 2, x: 4, y: 1))
        case 16:
            var matrix = ColorMatrix.identity
            matrix.a5 = 0.25
            context.addFilter(.colorMatrix(matrix))
        case 17: context.blendMode = .copy
        case 18: context.blendMode = .destinationIn
        case 19: context.scaleBy(x: 0, y: 1)
        case 20:
            path = Path { p in
                p.move(to: CGPoint(x: 4.1, y: 4.9))
                p.addLine(to: CGPoint(x: 27.2, y: 24.7))
                p.addLine(to: CGPoint(x: 4.1, y: 24.7))
                p.addLine(to: CGPoint(x: 27.2, y: 4.9))
                p.closeSubpath()
            }
        case 21: context.clip(to: Path(ellipseIn: CGRect(x: 8, y: 4, width: 12, height: 24)), options: .inverse)
        case 22: style = FillStyle(eoFill: true, antialiased: false)
        case 23:
            shading = .conicGradient(Gradient(colors: [color, .blue.opacity(0.28)]),
                                    center: CGPoint(x: 14, y: 15))
        default: break
        }
        // The receiver moves after recording; neither recorded bounds nor the
        // original receiving transform may become a cached raster restriction.
        if recorded {
            let recording = context.recordingContext(size: CGSize(width: 32, height: 32))
            recording.fill(path, with: shading, style: style)
            context.translateBy(x: 0.375, y: -0.625)
            recording.recording!.moveContents().draw(in: context)
        } else {
            context.translateBy(x: 0.375, y: -0.625)
            context.fill(path, with: shading, style: style)
        }
        let bounds = context.contentBoundingRect
        if reuse {
            // Deliberately place the next source outside the preceding scissor.
            // Any stale source contents or encoder state must remain observable.
            let next = Path(ellipseIn: CGRect(x: 23.25, y: 1.5, width: 6.5, height: 7.75))
            context.fill(next, with: .color(.green.opacity(0.51)))
        }
        let done = expectation(description: "GPU completed")
        buffer.addCompletedHandler { _ in done.fulfill() }
        XCTAssertNoThrow(try buffer.commit())
        wait(for: [done], timeout: 10)
        let pixels = try readGraphicsRGBA8(context.backdrop, device: device)
        if let capture, let diagnostic {
            let folder = URL(fileURLWithPath: capture)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let mode = recorded ? 2 : 1
            let key = colorReceivingKey.map { "\($0)-\(mode)" }
                ?? "general-\(scene)-\(Int(scale))-\(msaa)-\(reuse)-\(mode)"
            try Data(pixels).write(to: folder.appendingPathComponent(key + ".rgba"))
            let passes: [[String: Any]] = diagnostic.descriptors.enumerated().map { index, pass in
                ["colors": pass.colorAttachments.map { String(describing: $0.renderTarget?.pixelFormat) },
                 "sizes": pass.colorAttachments.map { [$0.renderTarget?.width ?? 0,
                     $0.renderTarget?.height ?? 0, $0.renderTarget?.sampleCount ?? 0] },
                 "depth": String(describing: pass.depthStencilAttachment.renderTarget?.pixelFormat),
                 "draws": diagnostic.encoders[index].drawScissors.map(components)]
            }
            let state: [String: Any] = ["format": String(describing: context.colorFormat),
                "colorSpace": String(describing: context.renderTargets.colorSpace), "passes": passes]
            try JSONSerialization.data(withJSONObject: state, options: [.prettyPrinted, .sortedKeys])
                .write(to: folder.appendingPathComponent(key + ".json"))
        }
        return (pixels, bounds)
    }

    func testGeneralPathGradientReceivingPixelsAcrossReplayAndReuse() throws {
        let device = try makeGraphicsTestDeviceContext()
        let queue = try XCTUnwrap(device.renderQueue())
        let resources = try XCTUnwrap(RenderDeviceResources.sharedInstance(commandQueue: queue))
        defer { withExtendedLifetime(resources) {} }
        let url = try XCTUnwrap(Bundle.module.url(forResource: "general_path_gradient_receiving",
                                                withExtension: "zst"))
        let output = OutputStream.toMemory()
        guard case .success = decompress(input: InputStream(url: url)!, output: output, algorithm: .zstd) else {
            return XCTFail("Unable to decode complete image fixtures")
        }
        let reference = try XCTUnwrap(output.property(forKey: .dataWrittenToMemoryStreamKey) as? Data)
        var offset = 0
        for scene in [12, 13, 23] {
            for scale: CGFloat in [1, 2] { for msaa in [false, true] { for reuse in [false, true] {
                let count = reference.withUnsafeBytes {
                    Int($0.loadUnaligned(fromByteOffset: offset, as: UInt32.self).littleEndian)
                }
                offset += 4
                let expected = reference.subdata(in: offset..<(offset + count))
                offset += count
                let immediate = try render(device, queue: queue, scene: scene, color: .red.opacity(0.37),
                    scale: scale, msaa: msaa, recorded: false, reuse: reuse, captureReceiving: true)
                let replay = try render(device, queue: queue, scene: scene, color: .red.opacity(0.37),
                    scale: scale, msaa: msaa, recorded: true, reuse: reuse, captureReceiving: true)
                let key = "general-\(scene)-\(Int(scale))-\(msaa)-\(reuse)"
                assertReceiving(immediate.pixels, replay: replay.pixels, expected: expected, key: key)
                XCTAssertEqual(replay.bounds, immediate.bounds, key)
            } } }
        }
        XCTAssertEqual(offset, reference.count)
    }

    func testGeneralPathColorReceivingPixelsAcrossReplayAndReuse() throws {
        let device = try makeGraphicsTestDeviceContext()
        let queue = try XCTUnwrap(device.renderQueue())
        let resources = try XCTUnwrap(RenderDeviceResources.sharedInstance(commandQueue: queue))
        defer { withExtendedLifetime(resources) {} }
        let url = try XCTUnwrap(Bundle.module.url(forResource: "path_color_receiving", withExtension: "zst"))
        let output = OutputStream.toMemory()
        guard case .success = decompress(input: InputStream(url: url)!, output: output, algorithm: .zstd) else {
            return XCTFail("Unable to decode complete Color fixtures")
        }
        let reference = try XCTUnwrap(output.property(forKey: .dataWrittenToMemoryStreamKey) as? Data)
        var cases: [(key: String, scene: Int, color: VUI.Color, scale: CGFloat,
                     msaa: Bool, reuse: Bool, clearPaint: Bool)] = []
        for scene in 0..<24 where ![12, 13, 23].contains(scene) {
            for scale: CGFloat in [1, 2] { for msaa in [false, true] { for reuse in [false, true] {
                cases.append(("general-\(scene)-\(Int(scale))-\(msaa)-\(reuse)", scene,
                              .red.opacity(0.37), scale, msaa, reuse, false))
            } } }
        }
        for alpha in 0...255 { for msaa in [false, true] {
            let color = VUI.Color(.sRGB, red: Double((alpha * 73) % 256) / 255,
                green: Double((alpha * 151 + 31) % 256) / 255,
                blue: Double((alpha * 199 + 127) % 256) / 255, opacity: Double(alpha) / 255)
            cases.append(("alpha-\(alpha)-\(msaa)", alpha.isMultiple(of: 2) ? 0 : 7,
                          color, alpha.isMultiple(of: 3) ? 2 : 1, msaa, false, alpha == 0))
        } }
        XCTAssertEqual(cases.count, 680)
        var offset = 0
        for input in cases {
            let count = reference.withUnsafeBytes {
                Int($0.loadUnaligned(fromByteOffset: offset, as: UInt32.self).littleEndian)
            }
            offset += 4
            let expected = reference.subdata(in: offset..<(offset + count))
            offset += count
            let immediate = try render(device, queue: queue, scene: input.scene, color: input.color,
                scale: input.scale, msaa: input.msaa, recorded: false, reuse: input.reuse,
                colorReceivingKey: input.key)
            let replay = try render(device, queue: queue, scene: input.scene, color: input.color,
                scale: input.scale, msaa: input.msaa, recorded: true, reuse: input.reuse,
                colorReceivingKey: input.key)
            assertReceiving(immediate.pixels, replay: replay.pixels, expected: expected, key: input.key)
            if input.clearPaint {
                // Immediate drawing measures the source. Replay drops the empty paint.
                XCTAssertEqual(immediate.bounds, path.boundingBoxOfPath, input.key)
            } else {
                XCTAssertEqual(replay.bounds, immediate.bounds, input.key)
            }
            if input.scene == 8 {
                // The culling rectangle limits reported bounds. Only a clip
                // operation can mask pixels, including those of a reused receiver.
                for recorded in [false, true] {
                    let actual = try render(device, queue: queue, scene: input.scene, color: input.color,
                        scale: input.scale, msaa: input.msaa, recorded: recorded, reuse: input.reuse,
                        cullingBounds: CGRect(x: 24, y: 24, width: 4, height: 4))
                    XCTAssertTrue(actual.pixels == immediate.pixels, "\(input.key) private culling bounds")
                    XCTAssertTrue(actual.bounds.isNull, "\(input.key) private culling bounds")
                }
            }
        }
        XCTAssertEqual(offset, reference.count)
    }
    private func assertReceiving(_ immediate: [UInt8], replay: [UInt8],
                                 expected: Data, key: String) {
        for (mode, pixels) in [(1, immediate), (2, replay)] {
            XCTAssertEqual(pixels.count, expected.count, key)
            let maximum = zip(pixels, expected).map { abs(Int($0) - Int($1)) }.max() ?? 0
            print("GENERAL_PATH_RECEIVING key=\(key) mode=\(mode) max=\(maximum)")
            XCTAssertLessThanOrEqual(maximum, 2, key)
        }
        XCTAssertTrue(replay == immediate, key)
    }
}
