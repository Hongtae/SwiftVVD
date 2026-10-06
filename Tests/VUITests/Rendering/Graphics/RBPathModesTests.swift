import XCTest
import VVD
@testable import VUI

final class RBPathModesTests: XCTestCase {
    private var retainedResources: RenderDeviceResources?

    private static var path: Path {
        var path = Path(roundedRect: CGRect(x: 3.25, y: 4.5, width: 21.5, height: 19.25), cornerRadius: 3.5)
        path.addRoundedRect(in: CGRect(x: 4.25, y: 5.5, width: 19.5, height: 17.25),
                            cornerSize: CGSize(width: 2.5, height: 2.5))
        return path
    }

    private static func shading(_ paint: Int) -> GraphicsContext.Shading {
        paint == 0 ? .color(.red.opacity(0.37))
            : .linearGradient(Gradient(colors: [.red.opacity(0.37), .blue.opacity(0.28)]),
                              startPoint: .zero, endPoint: CGPoint(x: 30, y: 25))
    }

    private func references(_ name: String) throws -> [Data] {
        let url = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: "zst"))
        let output = OutputStream.toMemory()
        guard case .success = decompress(input: InputStream(url: url)!, output: output, algorithm: .zstd) else {
            throw NSError(domain: "PathFixtures", code: 1)
        }
        let bytes = try XCTUnwrap(output.property(forKey: .dataWrittenToMemoryStreamKey) as? Data)
        var result: [Data] = [], offset = 0
        while offset < bytes.count {
            let count = bytes.withUnsafeBytes {
                Int($0.loadUnaligned(fromByteOffset: offset, as: UInt32.self).littleEndian)
            }
            offset += 4
            result.append(bytes.subdata(in: offset..<(offset + count)))
            offset += count
        }
        XCTAssertEqual(result.count, 32)
        return result
    }

    private func complete(_ commands: CommandBuffer) {
        let done = expectation(description: "GPU completed")
        commands.addCompletedHandler { _ in done.fulfill() }
        XCTAssertTrue(commands.commit())
        wait(for: [done], timeout: 10)
    }

    private func context(_ commands: CommandBuffer, scale: Int) throws -> GraphicsContext {
        var environment = EnvironmentValues()
        environment.disableMSAA = true
        let size = CGSize(width: 32 * scale, height: 32 * scale)
        let context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: environment,
            viewport: CGRect(origin: .zero, size: size), contentOffset: .zero,
            contentScaleFactor: CGFloat(scale), resolution: size, commandBuffer: commands))
        retainedResources = context.deviceResources
        context.clear(with: BackendColor(r: 0.15, g: 0.4, b: 0.7, a: 0.65))
        return context
    }

    private func check(_ pixels: [UInt8], against expected: Data, key: String, category: String) throws {
        XCTAssertEqual(pixels.count, expected.count)
        let maximum = zip(pixels, expected).map { abs(Int($0) - Int($1)) }.max() ?? 0
        XCTAssertLessThanOrEqual(maximum, 2, key)
        print("PATH_MODES category=\(category) key=\(key) max=\(maximum)")
        if let folder = ProcessInfo.processInfo.environment["VUI_PATH_MODES_CAPTURE_DIRECTORY"] {
            let directory = URL(fileURLWithPath: folder).appendingPathComponent(category)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data(pixels).write(to: directory.appendingPathComponent(key + ".rgba"))
        }
    }

    func testPublicHardAndAntialiasedPathReceiving() throws {
        let expected = try references("path_modes")
        let device = try makeGraphicsTestDeviceContext()
        let queue = try XCTUnwrap(device.renderQueue())
        var ordinal = 0
        for profile in 0..<4 { for scale in [1, 8] { for paint in [0, 1] { for clipped in [false, true] {
            let style = FillStyle(eoFill: profile % 2 == 1, antialiased: profile < 2)
            var immediate: [UInt8]?
            for recorded in [false, true] {
                let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(queue.makeCommandBuffer()))
                commands.captureVertices = true
                let receiver = try context(commands, scale: scale)
                var drawing = recorded ? receiver.recordingContext(size: CGSize(width: 32, height: 32)) : receiver
                if clipped {
                    drawing.clip(to: Path(CGRect(x: 0, y: 0, width: 32, height: 32)),
                                 style: FillStyle(antialiased: false))
                }
                drawing.translateBy(x: 0.375, y: -0.625)
                drawing.fill(Self.path, with: Self.shading(paint), style: style)
                let contents = recorded ? drawing.recording!.moveContents() : nil
                contents?.draw(in: receiver)
                receiver.finish()
                complete(commands)
                let key = "\(profile)-\(scale)-\(paint)-\(clipped)-\(recorded)"
                let pixels = try readGraphicsRGBA8(receiver.backdrop, device: device)
                try check(pixels, against: expected[ordinal], key: key, category: "public")
                if recorded {
                    XCTAssertEqual(zip(pixels, try XCTUnwrap(immediate)).filter { $0 != $1 }.count, 0, key)
                } else { immediate = pixels }
                let pattern = (profile >= 2 ? [63] : scale == 1 ? [64] : [64, 63, 64]) + [4]
                XCTAssertTrue(commands.encoders.contains { $0.indexDraws.map(\.count) == pattern }, key)
                withExtendedLifetime((contents, drawing)) {}
            }
            ordinal += 1
        } } } }
        XCTAssertEqual(ordinal, expected.count)
    }

    func testDepthOnlyPathReceiverUsesNoStencilResources() throws {
        let expected = try references("path_no_stencil")
        let device = try makeGraphicsTestDeviceContext()
        let queue = try XCTUnwrap(device.renderQueue())
        var ordinal = 0
        for profile in 0..<4 { for scale in [1, 8] { for paint in [0, 1] { for clipped in [false, true] {
            let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(queue.makeCommandBuffer()))
            commands.captureVertices = true
            let context = try context(commands, scale: scale)
            context.finish()
            let frame = context.drawingBackend.renderFrame
            // Substitute only this receiver's attachment factory. Logical
            // Device, Frame, queue and actual GPU resources retain their owners.
            commands.deviceOverride = DepthOnlyDevice(commands.device)
            let pass = RBRenderPass(frame: frame, commandBuffer: commands, backdrop: context.backdrop,
                viewport: context.viewport, deviceResources: context.deviceResources,
                uploadBufferArena: context.uploadBufferArena, usesDepth: true, extraAttachments: .coverage)
            commands.deviceOverride = nil
            let receiving = try XCTUnwrap(pass)
            XCTAssertEqual(receiving.depthFormat, .depth32Float)
            let size = Int32(32 * scale)
            let params = RBRenderParams(frame: frame, commandBuffer: commands,
                deviceResources: context.deviceResources, uploadBufferArena: context.uploadBufferArena,
                format: context.backdrop.pixelFormat, size: SIMD2(size, size))
            let style = FillStyle(eoFill: profile % 2 == 1, antialiased: profile < 2)
            let transform = CGAffineTransform(translationX: 0.375, y: -0.625)
                .concatenating(CGAffineTransform(scaleX: CGFloat(scale), y: CGFloat(scale)))
            let immediate = try XCTUnwrap(RBPathImmediateRenderer(
                coverage: RBCoverage.Path(path: Self.path, style: style), transform: transform,
                pass: receiving, arena: context.uploadBufferArena))
            if paint == 0 {
                let color = RBFill.Color(value: RecordedColor(Color.red.opacity(0.37).resolve(in: .init())))
                XCTAssertTrue(immediate.render(color, params: params))
            } else {
                let shading = context.storage.shared.setShading(Self.shading(paint), in: context)
                let gradient = try XCTUnwrap(RBFill.Gradient.recording(shading,
                    in: context.storage.destinationList.builder.heap))
                XCTAssertTrue(immediate.render(gradient, transform: RBAffineTransform(transform), alpha: 1, params: params))
            }
            let operation = try XCTUnwrap(receiving.queue?.operations.last)
            XCTAssertEqual(operation.read, 0x0a)
            XCTAssertEqual(operation.write, 0x0a)
            XCTAssertEqual(operation.stencil, .none)
            receiving.finish()
            complete(commands)
            let key = "\(profile)-\(scale)-\(paint)-\(clipped)"
            try check(readGraphicsRGBA8(context.backdrop, device: device),
                      against: expected[ordinal], key: key, category: "depth-only")
            XCTAssertTrue(commands.encoders.contains { $0.indexDraws.map(\.count) == [profile >= 2 ? 63 : 64, 4] })
            ordinal += 1
        } } } }
        XCTAssertEqual(ordinal, expected.count)
    }

    private final class DepthOnlyDevice: GraphicsDevice, @unchecked Sendable {
        let base: GraphicsDevice
        init(_ base: GraphicsDevice) { self.base = base }
        var name: String { base.name }
        var features: GraphicsDeviceFeatures { base.features }
        func makeCommandQueue(flags: CommandQueueFlags) -> CommandQueue? { base.makeCommandQueue(flags: flags) }
        func makeShaderModule(from module: SPIRVModule) -> ShaderModule? { base.makeShaderModule(from: module) }
        func makeShaderBindingSet(layout: ShaderBindingSetLayout) -> ShaderBindingSet? { base.makeShaderBindingSet(layout: layout) }
        func makeRenderPipelineState(descriptor: RenderPipelineDescriptor, reflection: UnsafeMutablePointer<PipelineReflection>?) -> RenderPipelineState? {
            base.makeRenderPipelineState(descriptor: descriptor, reflection: reflection)
        }
        func makeComputePipelineState(descriptor: ComputePipelineDescriptor, reflection: UnsafeMutablePointer<PipelineReflection>?) -> ComputePipelineState? {
            base.makeComputePipelineState(descriptor: descriptor, reflection: reflection)
        }
        func makeDepthStencilState(descriptor: DepthStencilDescriptor) -> DepthStencilState? { base.makeDepthStencilState(descriptor: descriptor) }
        func makeBuffer(length: Int, storageMode: StorageMode, cpuCacheMode: CPUCacheMode) -> GPUBuffer? {
            base.makeBuffer(length: length, storageMode: storageMode, cpuCacheMode: cpuCacheMode)
        }
        func makeTexture(descriptor: TextureDescriptor) -> Texture? { base.makeTexture(descriptor: descriptor) }
        func makeTransientRenderTarget(type: TextureType, pixelFormat: PixelFormat, width: Int, height: Int, depth: Int, sampleCount: Int) -> Texture? {
            base.makeTransientRenderTarget(type: type, pixelFormat: pixelFormat == .depth32Float_stencil8 ? .depth32Float : pixelFormat,
                width: width, height: height, depth: depth, sampleCount: sampleCount)
        }
        func makeSamplerState(descriptor: SamplerDescriptor) -> SamplerState? { base.makeSamplerState(descriptor: descriptor) }
        func makeEvent() -> GPUEvent? { base.makeEvent() }
        func makeSemaphore() -> GPUSemaphore? { base.makeSemaphore() }
    }
}
