import Foundation
import VVD
import XCTest
@testable import VUI

final class RBPathColorTaskTests: XCTestCase {
    private var retainedResources: RenderDeviceResources?
    override func tearDownWithError() throws { retainedResources = nil }

    func testPlaneHeadersKeepOperandOffsetsAndSeparateOriginRounding() {
        let origin: CGFloat = 0x1p24
        let viewport = CGRect(x: origin, y: origin, width: 8, height: 4)
        let bounds = CGRect(x: origin + 1, y: origin + 1, width: 3, height: 2)
        let paint = RBRenderPass.PlaneGlobals(paint: bounds, viewport: viewport, depth: 0.125)
        let coverage = RBRenderPass.PlaneGlobals(coverage: bounds, viewport: viewport, depth: 0.125)

        func words(_ data: Data) -> [UInt32] {
            XCTAssertEqual(data.count, 36)
            return data.withUnsafeBytes { bytes in
                stride(from: 0, to: bytes.count, by: 4).map {
                    bytes.loadUnaligned(fromByteOffset: $0, as: UInt32.self)
                }
            }
        }

        let axes: [Float] = [0.75, -0.0, 0, -1]
        let paintWords = (axes + [-0.75, 0.5, 0.125]).map(\.bitPattern)
        let coverageWords = (axes + [-1, 1, 0.125]).map(\.bitPattern)
        XCTAssertEqual(words(paint.data()), paintWords + [0, 0])
        XCTAssertEqual(words(coverage.data()), coverageWords + [0, 0])
        XCTAssertEqual(words(coverage.data(coverage: SIMD2(0x7fff_ffff, 4))),
                       coverageWords + [0x7fff_ffff, 4])
    }

    @MainActor
    func testMaskedPathAndStrokeKeepTheirCoverageAndLayerStoreFlags() async throws {
        try await withGraphicsTestDeviceContext { device in
            let queue = try XCTUnwrap(device.renderQueue())
            let resources = try XCTUnwrap(RenderDeviceResources.sharedInstance(commandQueue: queue))
            defer { withExtendedLifetime(resources) {} }
            for format: PixelFormat in [.rgba8Unorm, .rgba16Float] {
                let commands = try XCTUnwrap(queue.makeCommandBuffer())
                let size = CGSize(width: 64, height: 64)
                let context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                    viewport: CGRect(origin: .zero, size: size), contentOffset: .zero, contentScaleFactor: 1,
                    resolution: size, commandBuffer: commands, colorFormat: format))
                let frame = context.drawingBackend.renderFrame
                let pass = try XCTUnwrap(RBRenderPass(frame: frame, commandBuffer: commands,
                    backdrop: context.backdrop, viewport: context.viewport, deviceResources: resources,
                    uploadBufferArena: context.uploadBufferArena, initialState: .clear,
                    extraAttachments: [.coverage, .stencil, .layer]))
                let params = RBRenderParams(frame: frame, commandBuffer: commands,
                    deviceResources: resources, uploadBufferArena: context.uploadBufferArena,
                    format: format, size: SIMD2(64, 64))
                let paint = RBFill.Color(value: RecordedColor(SIMD4(1, 0.25, 0.5, 0.5), colorSpace: .sRGB))
                let transform = CGAffineTransform(scaleX: 4, y: 4)
                let path = try XCTUnwrap(RBPathImmediateRenderer(
                    coverage: RBCoverage.Path(path: Self.path(), style: FillStyle(eoFill: true)),
                    transform: transform, pass: pass, arena: context.uploadBufferArena))
                let heap = RBHeap.Storage.make(inlineCapacity: 1024)
                let stroke = try XCTUnwrap(RBCoverage.Stroke<RBCoverage.StrokeablePath>(
                    path: Self.path(), style: StrokeStyle(lineWidth: 1), mode: 1, heap: heap))
                defer { withExtendedLifetime(heap) {} }

                func check(_ state: UInt32, _ blend: RBBlendFunction, flags: UInt32) throws {
                    let op = try XCTUnwrap(pass.queue?.operations.last)
                    XCTAssertEqual(op.state.x, state)
                    XCTAssertNotEqual(op.state.y & 0x4000, 0)
                    XCTAssertEqual(op.read, op.write | 0x10)
                    XCTAssertEqual(op.write & 0x0e, pass.outputAttachment == 2 ? 0x0c : 0x0a)
                    let operand = try XCTUnwrap(op.buffers.first)
                    guard operand.length == 52 else { return XCTFail("Expected extended paint globals") }
                    let buffer = try XCTUnwrap(frame.bufferSnapshot[Int(operand.identifier)]?.takeUnretainedValue())
                    let data = UnsafeRawBufferPointer(start: buffer.contents.advanced(by: operand.offset),
                                                      count: operand.length)
                    XCTAssertEqual(data.loadUnaligned(fromByteOffset: 44, as: UInt32.self), blend.function)
                    XCTAssertEqual(data.loadUnaligned(fromByteOffset: 48, as: UInt32.self), flags)
                }

                for layer in [false, true] {
                    if layer { pass.pushLayer() }
                    let store: UInt32 = layer && format == .rgba8Unorm ? 16 : 0
                    XCTAssertTrue(path.render(paint, masked: true, params: params))
                    try check(1106, .normal, flags: 3 | store)
                    XCTAssertTrue(path.render(paint, masked: true, blend: .multiply, params: params))
                    try check(1106, .multiply, flags: 7)
                    XCTAssertTrue(RBStroke.render(coverage: stroke, transform: transform, color: paint,
                                                  masked: true, in: pass, params: params))
                    try check(18, .normal, flags: 9)
                    if layer { pass.popLayer() }
                }
                pass.finish()
                complete(commands)
            }
        }
    }

    @MainActor
    func testPathColorOpacityAndFillRulesReachTheGPU() async throws {
        try await withGraphicsTestDeviceContext { device in
            defer { retainedResources = nil }
            try checkPathColorOpacityAndFillRules(device)
        }
    }

    private func checkPathColorOpacityAndFillRules(_ device: GraphicsDeviceContext) throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "path_color_task", withExtension: "zst"))
        let output = OutputStream.toMemory()
        guard case .success = decompress(input: InputStream(url: url)!, output: output, algorithm: .zstd) else {
            return XCTFail("Unable to decode complete image fixtures")
        }
        let reference = try XCTUnwrap(output.property(forKey: .dataWrittenToMemoryStreamKey) as? Data)
        var offset = 0
        for scale in [6, 32] {
            for evenOdd in [false, true] {
                let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(device.renderQueue()?.makeCommandBuffer()))
                commands.captureVertices = true
                let size = CGSize(width: 24 * scale, height: 24 * scale)
                let context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                    viewport: CGRect(origin: .zero, size: size), contentOffset: .zero,
                    contentScaleFactor: CGFloat(scale), resolution: size, commandBuffer: commands))
                retainedResources = context.deviceResources
                context.clear(with: .clear)
                var recorder = context.recordingContext(size: CGSize(width: 24, height: 24))
                recorder.opacity = 0.3333
                recorder.fill(Self.path(), with: .color(.init(.sRGB, red: 0.25, green: 0.5, blue: 0.75, opacity: 0.5)),
                    style: FillStyle(eoFill: evenOdd))
                let contents = recorder.recording!.moveContents()
                XCTAssertTrue(contents.rootLayer?.items.first is RBDisplayList.GenericItem<RBCoverage.Path, RBFill.Color>)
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
                XCTAssertLessThanOrEqual(maximum, 2, "scale \(scale), evenOdd \(evenOdd)")
                let ordered = context.deviceResources.usesOrderedPathAccumulation
                let pathPassIndex = try XCTUnwrap(commands.encoders.firstIndex {
                    $0.pathIndexDrawCounts(orderedAccumulation: ordered).contains(64)
                })
                let pathPass = commands.encoders[pathPassIndex]
                let depthStencil = commands.descriptors[pathPassIndex].depthStencilAttachment
                XCTAssertEqual(depthStencil.depthLoadAction ?? depthStencil.loadAction, .clear)
                XCTAssertEqual(depthStencil.stencilLoadAction ?? depthStencil.loadAction, .clear)
                XCTAssertEqual(Array(pathPass.pathIndexDrawCounts(orderedAccumulation: ordered).suffix(scale == 6 ? 2 : 4)),
                    scale == 6 ? [64, 4] : [64, 63, 64, 4])
                if let folder = ProcessInfo.processInfo.environment["VUI_PATH_COLOR_TASK_CAPTURE_DIRECTORY"] {
                    let directory = URL(fileURLWithPath: folder)
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    try Data(pixels).write(to: directory.appendingPathComponent("\(scale)-\(evenOdd).rgba"))
                }
                withExtendedLifetime(contents) {}
            }
        }
        XCTAssertEqual(offset, reference.count)
    }

    @MainActor
    func testPathCoverageBlendsBeforeNormalizedStorage() async throws {
        try await withGraphicsTestDeviceContext { device in
            defer { retainedResources = nil }
            let queue = try XCTUnwrap(device.renderQueue())
            let extent = CGRect(x: 0, y: 0, width: 16, height: 12)
            var path = Path()
            path.move(to: CGPoint(x: 2, y: 3.875))
            path.addLine(to: CGPoint(x: 14, y: 3.875))
            path.addLine(to: CGPoint(x: 14, y: 9))
            path.addLine(to: CGPoint(x: 2, y: 9))
            path.closeSubpath()
            let color = RecordedColor(SIMD4(1, 0.21875, 0.5, 0.375), colorSpace: .sRGB)
            for evenOdd in [false, true] {
                let coverage = RBCoverage.Path(path: path, style: FillStyle(eoFill: evenOdd))
                for layer in [false, true] {
                    let commands = try XCTUnwrap(queue.makeCommandBuffer())
                    let context = try XCTUnwrap(GraphicsContext(
                        sceneResources: SceneResources(), environment: .init(),
                        viewport: extent, contentOffset: .zero, contentScaleFactor: 1,
                        resolution: extent.size, commandBuffer: commands))
                    retainedResources = context.deviceResources
                    let output = context.backdrop
                    let clear = try XCTUnwrap(context.beginRenderPass(
                        viewport: extent, renderTarget: output, loadAction: .clear,
                        clearColor: .init(r: 17.0 / 255, g: 4.0 / 255, b: 4.0 / 255, a: 17.0 / 255),
                        useStencil: false, useMSAA: false))
                    clear.end()
                    let geometry = try XCTUnwrap(RBPathImmediateRenderer.Geometry(
                        coverage: coverage, transform: .identity, viewport: extent))
                    let backend = context.drawingBackend
                    if layer {
                        XCTAssertTrue(backend.renderPathLayerPaint(geometry, color: color,
                            viewport: extent, target: output))
                    } else {
                        let frame = backend.renderFrame
                        let pass = try XCTUnwrap(RBRenderPass(
                            frame: frame, commandBuffer: commands, backdrop: output, viewport: extent,
                            deviceResources: context.deviceResources, uploadBufferArena: context.uploadBufferArena,
                            initialState: .preserve, extraAttachments: [.coverage, .stencil]))
                        let params = RBRenderParams(frame: frame, commandBuffer: commands,
                            deviceResources: context.deviceResources, uploadBufferArena: context.uploadBufferArena,
                            format: output.pixelFormat, size: SIMD2(16, 12))
                        let renderer = try XCTUnwrap(RBPathImmediateRenderer(
                            geometry: geometry, pass: pass, arena: context.uploadBufferArena))
                        XCTAssertTrue(renderer.render(RBFill.Color(value: color), params: params))
                        pass.finish()
                    }
                    backend.finish()
                    complete(commands)
                    let pixels = try readGraphicsRGBA8(output, device: device, clampsRGBToAlpha: false)
                    let key = "layer=\(layer), evenOdd=\(evenOdd)"
                    // The first covered row has exactly 1/8 coverage. Neither
                    // term in the premultiplied sum is already a stored byte.
                    for (row, fraction) in [(2, 0.0), (3, 0.125), (4, 1.0)] {
                        let alpha = Double(color.components.w) * fraction
                        let expected = [17, 4, 4, 17].enumerated().map { channel, byte in
                            let source = channel == 3 ? alpha : Double(color.components[channel]) * alpha
                            let destination = Double(Float16(Double(byte) / 255))
                            let composite = Float16(source + destination * (1 - alpha))
                            return UInt8((Double(composite) * 255).rounded(.toNearestOrEven))
                        }
                        let start = (row * 16 + 8) * 4
                        XCTAssertEqual(Array(pixels[start..<(start + 4)]), expected, "\(key) row=\(row)")
                    }
                }
            }
        }
    }

    @MainActor
    func testPathColorCopiesItsPaintToFrameOwnedOperands() async throws {
        try await withGraphicsTestDeviceContext { device in
            defer { retainedResources = nil }
            try checkPathColorFrameOperands(device)
        }
    }

    private func checkPathColorFrameOperands(_ device: GraphicsDeviceContext) throws {
        let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
        let size = CGSize(width: 144, height: 144)
        let context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
            viewport: CGRect(origin: .zero, size: size), contentOffset: .zero,
            contentScaleFactor: 6, resolution: size, commandBuffer: commands))
        retainedResources = context.deviceResources
        let frame = context.drawingBackend.renderFrame
        let pass = try XCTUnwrap(RBRenderPass(frame: frame, commandBuffer: commands,
            backdrop: context.backdrop, viewport: context.viewport, deviceResources: context.deviceResources,
            uploadBufferArena: context.uploadBufferArena, initialState: .clear, extraAttachments: [.coverage, .stencil]))
        let params = RBRenderParams(frame: frame, commandBuffer: commands,
            deviceResources: context.deviceResources, uploadBufferArena: context.uploadBufferArena,
            format: context.backdrop.pixelFormat, size: SIMD2(144, 144))
        func record(masked: Bool = false) throws {
            let immediate = try XCTUnwrap(RBPathImmediateRenderer(
                coverage: RBCoverage.Path(path: Self.path(), style: FillStyle(eoFill: true)),
                transform: .init(scaleX: 6, y: 6), pass: pass, arena: context.uploadBufferArena))
            let paint = RBFill.Color(value: RecordedColor(SIMD4(0.25, 0.5, 0.75, 0.1666259765625), colorSpace: .sRGB))
            XCTAssertTrue(immediate.render(paint, masked: masked, params: params))
        }
        try record()
        let operation = try XCTUnwrap(pass.queue?.operations.last)
        XCTAssertEqual(operation.state, SIMD2(1106, 131072))
        XCTAssertEqual(operation.read, 0x0b)
        XCTAssertEqual(operation.write, 0x0b)
        XCTAssertEqual(operation.stencil, .pathReset)
        XCTAssertEqual(operation.flags, 0x40)
        XCTAssertEqual(operation.buffers.count, 1)
        XCTAssertEqual(operation.buffers[0].length, 44)
        XCTAssertTrue(operation.textures.isEmpty)
        XCTAssertNil(operation.scissor)
        XCTAssertEqual(pass.bufferBindings[1].identifier, 0)
        XCTAssertEqual(pass.bufferBindings[3].identifier, 0)
        let operand = operation.buffers[0]
        let resource = try XCTUnwrap(frame.bufferSnapshot[Int(operand.identifier)]?.takeUnretainedValue())
        let data = Data(bytes: resource.contents.advanced(by: Int(operand.offset)), count: Int(operand.length))
        let expected: [Float16] = [0.041656494140625, 0.08331298828125, 0.125, 0.1666259765625]
        XCTAssertEqual(data.suffix(8), expected.withUnsafeBytes { Data($0) })
        XCTAssertEqual(operation.bounds, CGRect(x: 7, y: 7, width: 53, height: 56))
        // A clip is a read dependency even when there is no depth attachment
        // to order the coverage producer and the masked paint indirectly.
        try record(masked: true)
        let masked = try XCTUnwrap(pass.queue?.operations.last)
        XCTAssertEqual(masked.read, 0x1b)
        XCTAssertEqual(masked.write, 0x0b)
        pass.finish()
        complete(commands)
    }

    @MainActor
    func testResolvedPathColorPreservesTypedCoverageAndPixels() async throws {
        try await withGraphicsTestDeviceContext { device in
            defer { retainedResources = nil }
            try checkResolvedPathColorCoverageAndPixels(device)
        }
    }

    private func checkResolvedPathColorCoverageAndPixels(_ device: GraphicsDeviceContext) throws {
        for scale in [6, 32] {
            for evenOdd in [false, true] {
                var images: [[UInt8]] = []
                for (resolved, replay) in [(false, false), (true, false), (true, true)] {
                    let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(device.renderQueue()?.makeCommandBuffer()))
                    commands.captureVertices = true
                    let size = CGSize(width: 24 * scale, height: 24 * scale)
                    let context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                        viewport: CGRect(origin: .zero, size: size), contentOffset: .zero,
                        contentScaleFactor: CGFloat(scale), resolution: size, commandBuffer: commands))
                    retainedResources = context.deviceResources
                    context.clear(with: .clear)
                    var receiver = context
                    receiver.opacity = 0.3333
                    let shading: GraphicsContext.Shading
                    if resolved {
                        shading = .init(storage: .resolved(.fillColor(RBFill.Color(value: RecordedColor(
                            SIMD4(0.25, 0.5, 0.75, 0.5), colorSpace: .sRGB)))))
                    } else {
                        shading = .color(.init(.sRGB, red: 0.25, green: 0.5, blue: 0.75, opacity: 0.5))
                    }
                    if replay {
                        var recorder = context.recordingContext(size: CGSize(width: 24, height: 24))
                        recorder.opacity = receiver.opacity
                        recorder.drawPreparedFill(Self.path(), shading: shading, style: .init(eoFill: evenOdd))
                        let contents = recorder.recording!.moveContents()
                        let source = try XCTUnwrap(contents.rootLayer?.singleItem
                            as? RBDisplayList.GenericItem1<RBCoverage.Path, RBFill.Color>)
                        let color = source.fill.value
                        contents.draw(in: context)
                        XCTAssertEqual(source.fill.value.components, color.components)
                    } else {
                        receiver.drawPreparedFill(Self.path(), shading: shading, style: .init(eoFill: evenOdd))
                    }
                    context.finish()
                    complete(commands)
                    images.append(try readGraphicsRGBA8(context.backdrop, device: device, clampsRGBToAlpha: false))
                    let ordered = context.deviceResources.usesOrderedPathAccumulation
                    let pathPass = try XCTUnwrap(commands.encoders.first {
                        $0.pathIndexDrawCounts(orderedAccumulation: ordered).contains(64)
                    },
                        "resolved \(resolved), replay \(replay), scale \(scale), evenOdd \(evenOdd)")
                    XCTAssertEqual(Array(pathPass.pathIndexDrawCounts(orderedAccumulation: ordered).suffix(scale == 6 ? 2 : 4)),
                        scale == 6 ? [64, 4] : [64, 63, 64, 4])
                }
                XCTAssertEqual(images[0], images[1], "scale \(scale), evenOdd \(evenOdd)")
                XCTAssertEqual(images[0], images[2], "replay, scale \(scale), evenOdd \(evenOdd)")
            }
        }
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
        let done = expectation(description: "Path paint GPU completion")
        commands.addCompletedHandler { _ in done.fulfill() }
        XCTAssertNoThrow(try commands.commit())
        wait(for: [done], timeout: 15)
    }
}
