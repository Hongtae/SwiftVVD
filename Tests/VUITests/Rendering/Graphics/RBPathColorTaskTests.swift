import Foundation
import VVD
import XCTest
@testable import VUI

final class RBPathColorTaskTests: XCTestCase {
    private var retainedResources: RenderDeviceResources?
    override func tearDownWithError() throws { retainedResources = nil }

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
