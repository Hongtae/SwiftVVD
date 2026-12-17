import Foundation
import Synchronization
import VVD
import XCTest
@testable import VUI

final class GraphicsContextLayerAdmissionTests: XCTestCase {
    private final class ReadableMaskDevice: GraphicsDeviceFeatureMask, @unchecked Sendable {
        override func makeTexture(descriptor: TextureDescriptor) -> Texture? {
            var descriptor = descriptor
            // This fixture reads the intermediate scalar mask on CPU. Its
            // producer only samples/renders it, so add readback usage here.
            if descriptor.pixelFormat == .r16Float,
               descriptor.usage.contains([.renderTarget, .sampled]) {
                descriptor.usage.insert(.copySource)
            }
            return super.makeTexture(descriptor: descriptor)
        }
    }

    private let size = CGSize(width: 31, height: 29)

    private func reference(_ variant: Int, _ scale: Int, _ msaa: Bool) throws -> [UInt8] {
        let stream = OutputStream.toMemory()
        let data = try XCTUnwrap(Data(base64Encoded: layerAdmissionReferences[variant * 4 + (scale - 1) * 2 + (msaa ? 1 : 0)]))
        guard case .success = decompress(input: InputStream(data: data), output: stream, algorithm: .zstd)
        else { throw CocoaError(.fileReadCorruptFile) }
        return Array(try XCTUnwrap(stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data))
    }

    @MainActor
    func testOriginalLayerImagesAcrossReplayAndMSAA() async throws {
        try await withGraphicsTestDeviceContext { device in
            try checkOriginalLayerInputs(Array(0..<29), device: device)
        }
    }

    @MainActor
    func testClippedPathMatrixWithoutTransientAttachments() async throws {
        try await withGraphicsTestDeviceContext { device in
            try checkOriginalLayerInputs([16], disableTransientAttachments: true, device: device)
        }
    }

    @MainActor
    func testColorMultiplyPathUsesPreparedPaintAndPreservesItsSource() async throws {
        try await withGraphicsTestDeviceContext { device in
            try checkOriginalLayerInputs([9], verifiesColorMultiply: true, device: device)
        }
    }

    @MainActor
    func testColorMultiplyPathUsesPreparedPaintWithoutHalfFeatures() async throws {
        try await withGraphicsTestDeviceContext { device in
            try checkOriginalLayerInputs([9], verifiesColorMultiply: true, disableHalf: true, device: device)
        }
    }

    @MainActor
    func testClippedPathMatrixUsesPreparedLayerTask() async throws {
        try await withGraphicsTestDeviceContext { device in
            try checkOriginalLayerInputs([12], verifiesPreparedTasks: true, device: device)
        }
    }

    @MainActor
    func testClippedPathMatrixUsesPreparedLayerTaskWithoutHalfFeatures() async throws {
        try await withGraphicsTestDeviceContext { device in
            try checkOriginalLayerInputs([12], verifiesPreparedTasks: true, disableHalf: true, device: device)
        }
    }

    @MainActor
    func testNestedPathMatrixUsesPreparedLayerTasks() async throws {
        try await withGraphicsTestDeviceContext { device in
            try checkOriginalLayerInputs([28], verifiesPreparedTasks: true, device: device)
        }
    }

    @MainActor
    func testNestedColorFunctionUsesPreparedPathAndRetainedMatrix() async throws {
        try await withGraphicsTestDeviceContext { device in
            try checkOriginalLayerInputs([14], verifiesPreparedTasks: true, device: device)
        }
    }

    @MainActor
    func testNestedColorFunctionUsesPreparedPathWithoutHalfFeatures() async throws {
        try await withGraphicsTestDeviceContext { device in
            try checkOriginalLayerInputs([14], verifiesPreparedTasks: true, disableHalf: true, device: device)
        }
    }

    @MainActor
    func testUnstyledPathMatrixUsesPreparedLayerTask() async throws {
        try await withGraphicsTestDeviceContext { device in
            try checkOriginalLayerInputs([10], verifiesPreparedTasks: true, device: device)
        }
    }

    @MainActor
    func testInlineThresholdUsesPreparedLayerTask() async throws {
        try await withGraphicsTestDeviceContext { device in
            try checkOriginalLayerInputs([19], verifiesPreparedTasks: true, device: device)
        }
    }

    @MainActor
    func testLinearColorThresholdUsesTheOriginalPreparedLayer() async throws {
        try await withGraphicsTestDeviceContext { device in
            try checkOriginalLayerInputs([19, 20], verifiesPreparedTasks: true, device: device)
        }
    }

    @MainActor
    func testLinearColorThresholdUsesTheOriginalPreparedLayerWithoutHalfFeatures() async throws {
        try await withGraphicsTestDeviceContext { device in
            try checkOriginalLayerInputs([19, 20], verifiesPreparedTasks: true, disableHalf: true, device: device)
        }
    }

    @MainActor
    func testColorMultiplyThresholdUsesPreparedPaintAndExtractedOpacity() async throws {
        try await withGraphicsTestDeviceContext { device in
            try checkOriginalLayerInputs([21], verifiesPreparedTasks: true, device: device)
        }
    }

    @MainActor
    func testColorMultiplyThresholdUsesPreparedPaintWithoutHalfFeatures() async throws {
        try await withGraphicsTestDeviceContext { device in
            try checkOriginalLayerInputs([21], verifiesPreparedTasks: true, disableHalf: true, device: device)
        }
    }

    @MainActor
    func testBlurThresholdUsesPreparedLayerAndSeparateOutput() async throws {
        try await withGraphicsTestDeviceContext { device in
            try checkOriginalLayerInputs([22], verifiesBlurThreshold: true, device: device)
        }
    }

    @MainActor
    func testBlurThresholdUsesPreparedLayerWithoutHalfFeatures() async throws {
        try await withGraphicsTestDeviceContext { device in
            try checkOriginalLayerInputs([22], verifiesBlurThreshold: true,
                                         disableHalf: true, device: device)
        }
    }

    @MainActor
    func testBlurThresholdPreservesOverlappingPlaneAlpha() async throws {
        try await withGraphicsTestDeviceContext { device in
            let queue = try XCTUnwrap(device.renderQueue())
            let commands = try XCTUnwrap(queue.makeCommandBuffer())
            let viewport = CGRect(x: 0, y: 0, width: 39, height: 23)
            var environment = EnvironmentValues()
            environment.disableMSAA = true
            var context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: environment,
                viewport: viewport, contentOffset: .zero, contentScaleFactor: 1,
                resolution: viewport.size, commandBuffer: commands))
            let clear = try XCTUnwrap(context.beginRenderPass(viewport: viewport, renderTarget: context.backdrop,
                loadAction: .clear, clearColor: .init(r: 0.15, g: 0.4, b: 0.7, a: 0.65),
                useStencil: false, useMSAA: false))
            clear.end()
            let hard = FillStyle(antialiased: false)
            context.clip(to: Path(viewport), style: hard)
            context.fill(Path(viewport), with: .color(.blue.opacity(0.3)), style: hard)
            context.opacity = 0.7
            context.addFilter(.alphaThreshold(min: 0.25, max: 0.75, color: .red))
            context.addFilter(.blur(radius: 0.5))
            context.drawLayer { child in
                func mark(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ alpha: Double) {
                    child.fill(Path(CGRect(x: x, y: y, width: w, height: h)),
                               with: .color(.white.opacity(alpha)), style: hard)
                }
                mark(3, 1, 11, 10, 0.5)
                mark(7, 5, 6, 7, 0.3)
                mark(25, 12, 11, 10, 0.5)
                mark(21, 10, 9, 9, 0.3)
                mark(19.5, 11.5, 6, 7, 0.5)
                mark(4, 4, 9, 9, 0.5)
            }
            context.finish()
            let done = expectation(description: "Filtered overlap")
            commands.addCompletedHandler { _, error in
                XCTAssertNil(error)
                done.fulfill()
            }
            try commands.commit()
            wait(for: [done], timeout: 30)
            let rgba = try readGraphicsRGBA8(context.backdrop, device: device, clampsRGBToAlpha: false)
            // These sites distinguish source-over rounding at stored alphas 128 and 166.
            for (x, y, red) in [(5, 6, 127), (12, 5, 63)] {
                XCTAssertLessThanOrEqual(abs(Int(rgba[4 * (39 * y + x)]) - red), 2, "pixel (\(x), \(y))")
            }
        }
    }

    @MainActor
    func testThresholdDistinguishesTwoHalfOpacityDrawsFromAlpha192() async throws {
        try await withGraphicsTestDeviceContext { device in
            let queue = try XCTUnwrap(device.renderQueue())
            let commands = try XCTUnwrap(queue.makeCommandBuffer())
            let viewport = CGRect(x: 0, y: 0, width: 32, height: 8)
            var environment = EnvironmentValues()
            environment.disableMSAA = true
            var context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: environment,
                viewport: viewport, contentOffset: .zero, contentScaleFactor: 1,
                resolution: viewport.size, commandBuffer: commands))
            let clear = try XCTUnwrap(context.beginRenderPass(viewport: viewport, renderTarget: context.backdrop,
                loadAction: .clear, clearColor: .clear, useStencil: false, useMSAA: false))
            clear.end()
            // The overlap must land in the same band as a single stored alpha of 191.
            context.addFilter(.alphaThreshold(min: 190.5 / 255, max: 191.5 / 255, color: .white))
            context.addFilter(.blur(radius: 0.5))
            context.drawLayer { child in
                let draws: [(Int, Double)] = [
                    (0, 0.5), (0, 0.5), (8, 190.0 / 255), (16, 191.0 / 255), (24, 192.0 / 255)
                ]
                for (x, alpha) in draws {
                    child.fill(Path(CGRect(x: x, y: 0, width: 8, height: 8)),
                               with: .color(.white.opacity(alpha)), style: .init(antialiased: false))
                }
            }
            context.finish()
            let done = expectation(description: "Threshold overlap")
            commands.addCompletedHandler { _, error in
                XCTAssertNil(error)
                done.fulfill()
            }
            try commands.commit()
            wait(for: [done], timeout: 30)
            let pixels = try readGraphicsRGBA8(context.backdrop, device: device, clampsRGBToAlpha: false)
            let row = 4 * 32
            let alphas = [4, 12, 20, 28].map { (x: Int) in pixels[(row + x) * 4 + 3] }
            XCTAssertEqual(alphas, [255, 0, 255, 0])
        }
    }

    @MainActor
    func testNestedThresholdUsesPreparedLayerTasks() async throws {
        try await withGraphicsTestDeviceContext { device in
            try checkOriginalLayerInputs([27], verifiesPreparedTasks: true, device: device)
        }
    }

    @MainActor
    func testSeparateThresholdEffectUsesPreparedLayerTasks() async throws {
        try await withGraphicsTestDeviceContext { device in
            try checkOriginalLayerInputs([24], device: device)
        }
    }

    @MainActor
    func testSeparateThresholdEffectUsesPreparedLayerWithoutHalfFeatures() async throws {
        try await withGraphicsTestDeviceContext { device in
            try checkOriginalLayerInputs([24], disableHalf: true, device: device)
        }
    }

    @MainActor
    func testClippedThresholdUsesPreparedLayerAndCoverage() async throws {
        try await withGraphicsTestDeviceContext { device in
            try checkOriginalLayerInputs([25], verifiesPreparedTasks: true, device: device)
        }
    }

    @MainActor
    func testClippedThresholdUsesPreparedLayerWithoutHalfFeatures() async throws {
        try await withGraphicsTestDeviceContext { device in
            try checkOriginalLayerInputs([25], verifiesPreparedTasks: true, disableHalf: true, device: device)
        }
    }

    @MainActor
    func testCopyBlendThresholdPreservesTheOriginalLayerOutput() async throws {
        try await withGraphicsTestDeviceContext { device in
            try checkOriginalLayerInputs([26], verifiesPreparedTasks: true, device: device)
        }
    }

    @MainActor
    func testCopyBlendThresholdPreservesTheOriginalLayerOutputWithoutHalfFeatures() async throws {
        try await withGraphicsTestDeviceContext { device in
            try checkOriginalLayerInputs([26], verifiesPreparedTasks: true, disableHalf: true, device: device)
        }
    }

    @MainActor
    func testClippedShadowPreservesReceivingCoverage() async throws {
        try await withGraphicsTestDeviceContext { device in
            try checkOriginalLayerInputs([3], verifiesReceivingClip: true, device: device)
        }
    }

    private func checkOriginalLayerInputs(_ variants: [Int], verifiesPreparedTasks: Bool = false,
                                         verifiesReceivingClip: Bool = false,
                                         verifiesColorMultiply: Bool = false,
                                         verifiesBlurThreshold: Bool = false,
                                         disableHalf: Bool = false,
                                         disableTransientAttachments: Bool = false,
                                         device originalDevice: GraphicsDeviceContext) throws {
        let device: GraphicsDeviceContext
        if verifiesReceivingClip {
            let mask = ReadableMaskDevice(originalDevice.device, features: originalDevice.device.features)
            device = GraphicsDeviceContext(device: mask)
            device.cachedQueues = originalDevice.cachedQueues.map(mask.wrapping)
        } else if disableHalf || disableTransientAttachments {
            var features = originalDevice.device.features
            if disableHalf { features.subtract([.float16Arithmetic, .float16InputOutput]) }
            if disableTransientAttachments { features.remove(.transientAttachmentMemory) }
            device = GraphicsDeviceContext(device: GraphicsDeviceFeatureMask(originalDevice.device,
                features: features))
        } else {
            device = originalDevice
        }
        let queue = try XCTUnwrap(device.renderQueue())
        let resources = try XCTUnwrap(RenderDeviceResources.sharedInstance(commandQueue: queue))
        defer { withExtendedLifetime(resources) {} }
        let optionalAttachments = device.device.features.contains(.transientAttachmentMemory)
        for variant in variants {
            for scale in [1, 2] {
                for msaa in [false, true] {
                    let expected = try reference(variant, scale, msaa)
                    var first: [UInt8]?
                    for replay in [false, true] {
                        let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(queue.makeCommandBuffer()))
                        commands.captureVertices = verifiesPreparedTasks || verifiesColorMultiply ||
                            verifiesBlurThreshold || [24, 25, 26].contains(variant)
                        var stages: [(index: Int, texture: Texture, buffer: GPUBuffer, pitch: Int)] = []
                        if verifiesBlurThreshold,
                           ProcessInfo.processInfo.environment["VUI_LAYER_ADMISSION_STAGE_CAPTURE"] == "1" {
                            commands.onDidEndRenderEncoding = { [unowned commands] index, descriptor in
                                guard let texture = descriptor.colorAttachments.first?.renderTarget else { return }
                                do {
                                    let (buffer, pitch) = try self.enqueuePaddedOutput(texture, commands: commands.base)
                                    stages.append((index, texture, buffer, pitch))
                                } catch {
                                    XCTFail("Unable to capture complete render attachment: \(error)")
                                }
                            }
                        }
                        var environment = EnvironmentValues()
                        environment.disableMSAA = !msaa
                        let extent = size * CGFloat(scale)
                        var context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(),
                            environment: environment, viewport: CGRect(origin: .zero, size: extent),
                            contentOffset: .zero, contentScaleFactor: 1, resolution: extent, commandBuffer: commands))
                        // Seed the attachment without narrowing the fixture color
                        // through the queued Half-precision regional fill.
                        let background = try XCTUnwrap(context.beginRenderPass(
                            viewport: context.viewport, renderTarget: context.backdrop,
                            loadAction: .clear, clearColor: .init(r: 0.15, g: 0.4, b: 0.7, a: 0.65),
                            useStencil: false, useMSAA: false))
                        background.end()
                        if replay {
                            var source = context.recordingContext(size: extent)
                            source.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
                            source.clip(to: Path(CGRect(origin: .zero, size: size)), style: .init(antialiased: false))
                            drawLayerInput(&source, variant)
                            let contents = source.recording!.moveContents()
                            let originalItems = contents.items
                            let wrapper = originalItems.last as? RBDisplayList.LayerItem
                            let childLayer = wrapper?.layer
                            let child = childLayer?.firstItem
                            let retained = snapshot(contents.rootLayer!)
                            contents.draw(in: context)
                            XCTAssertEqual(snapshot(contents.rootLayer!), retained)
                            XCTAssertEqual(contents.items.count, originalItems.count)
                            for (original, retained) in zip(originalItems, contents.items) {
                                XCTAssertTrue(original === retained)
                            }
                            XCTAssertTrue(wrapper?.layer === childLayer)
                            XCTAssertTrue(childLayer?.firstItem === child)
                        } else {
                            context.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
                            context.clip(to: Path(CGRect(origin: .zero, size: size)), style: .init(antialiased: false))
                            drawLayerInput(&context, variant)
                        }
                        context.finish()
                        let done = expectation(description: "layer input completes")
                        commands.addCompletedHandler { _ in done.fulfill() }
                        XCTAssertNoThrow(try commands.commit())
                        wait(for: [done], timeout: 10)
                        // Reference attachments retain each color channel independently,
                        // including RGB values above alpha in the seeded background.
                        let padded = verifiesBlurThreshold
                            ? try readPaddedOutput(context.backdrop, queue: queue) : nil
                        let pixels = try padded?.pixels ?? readGraphicsRGBA8(
                            context.backdrop, device: device, clampsRGBToAlpha: false)
                        let key = "input-\(variant)-scale-\(scale)-msaa-\(msaa)-replay-\(replay)" +
                            (disableHalf ? "-float" : "")
                        if verifiesColorMultiply {
                            // The copied Path owns the multiplied paint. Its
                            // group requires no intermediate color target.
                            XCTAssertEqual(commands.descriptors.count, replay ? 2 : 3, key)
                            XCTAssertEqual(context.backdrop.pixelFormat, .rgba8Unorm, key)
                            let expected: [Float16] = [0.18505859375, 0.0089263916015625,
                                                      0.01025390625, 0.18505859375]
                            let color = expected.withUnsafeBytes { Data($0) }
                            let constants = commands.encoders.flatMap(\.drawFragmentConstantUpdates)
                                .compactMap { $0 }
                            XCTAssertEqual(constants.filter { $0.count == 44 && $0.suffix(8) == color }.count,
                                           1, key)
                        }
                        if verifiesReceivingClip {
                            let masks = commands.descriptors.compactMap { $0.colorAttachments.first?.renderTarget }
                                .filter { $0.pixelFormat == .r16Float &&
                                    $0.width == Int(extent.width) && $0.height == Int(extent.height) }
                            XCTAssertEqual(masks.count, 1, key)
                            if scale == 1, let mask = masks.first {
                                let buffer = try XCTUnwrap(device.makeCPUAccessible(texture: mask))
                                let bytes = try XCTUnwrap(buffer.contents())
                                let word = bytes.loadUnaligned(fromByteOffset: (4 * 31 + 6) * 2, as: UInt16.self)
                                XCTAssertEqual(Float(Float16(bitPattern: word)), 0.9326171875,
                                               accuracy: 1 / 1024, key)
                            }
                        }
                        if variant == 7 || variant == 8 {
                            // One clear plus one prepared output pass. Immediate
                            // variant 8 submits its preceding draw separately.
                            XCTAssertEqual(commands.descriptors.count,
                                variant == 8 && !replay ? 3 : 2, key)
                        }
                        if variant == 27 {
                            XCTAssertEqual(commands.descriptors.count, replay ? 3 : 4, key)
                        }
                        if variant == 24 {
                            // Three color passes feed one scalar Effect input;
                            // the final pass samples that input exactly once.
                            XCTAssertEqual(commands.descriptors.count, replay ? 6 : 7, key)
                            let passes = Array(commands.descriptors.suffix(5))
                            XCTAssertEqual(passes[3].colorAttachments.compactMap { $0.renderTarget?.pixelFormat },
                                           optionalAttachments ? [.r16Float, .rg16Float, .rgba16Float]
                                               : [.r16Float, .rg16Float], key)
                            for index in [0, 1, 2, 4] {
                                // The unary filter's temporary pass requests no
                                // auxiliary storage. Other tasks require coverage.
                                let expected: [PixelFormat] = optionalAttachments
                                    ? [.rgba8Unorm, .rg16Float, .rgba8Unorm]
                                    : index == 1 ? [.rgba8Unorm] : [.rgba8Unorm, .rg16Float]
                                XCTAssertEqual(passes[index].colorAttachments.compactMap { $0.renderTarget?.pixelFormat },
                                               expected, key)
                            }
                            // Matrix and Effect packets both occupy 48 bytes. The
                            // matrix runs in the color passes before the scalar
                            // input. Only the final pass consumes that input.
                            XCTAssertEqual(commands.encoders.count, commands.descriptors.count, key)
                            let draws = commands.encoders.suffix(5)
                            let matrices = draws.prefix(3).flatMap(\.drawFragmentConstantUpdates)
                                .compactMap { $0 }.filter { data in
                                    data.count == 48 && data.withUnsafeBytes {
                                        $0.loadUnaligned(fromByteOffset: 40, as: UInt32.self) & 0xffff == 28
                                    }
                                }
                            XCTAssertEqual(matrices.count, 1, key)
                            XCTAssertEqual(matrices.first?.withUnsafeBytes {
                                $0.loadUnaligned(fromByteOffset: 44, as: UInt32.self)
                            }, 0, key)
                            let final = try XCTUnwrap(draws.last)
                            let effects = final.drawFragmentConstantUpdates.compactMap { $0 }
                                .filter { $0.count == 48 }
                            XCTAssertEqual(effects.count, 1, key)
                            XCTAssertEqual(effects.first?.withUnsafeBytes {
                                $0.loadUnaligned(fromByteOffset: 44, as: UInt32.self)
                            }, 0, key)
                        }
                        if verifiesBlurThreshold {
                            // A child target receives two blur axes and Threshold;
                            // the final root draw samples that filtered texture.
                            XCTAssertEqual(commands.descriptors.count, replay ? 5 : 6, key)
                            let passes = Array(commands.descriptors.suffix(4))
                            let childSize = scale == 1 ? SIMD2(19, 18) : SIMD2(32, 31)
                            for (index, pass) in passes.enumerated() {
                                let expectedFormats: [PixelFormat] = optionalAttachments
                                    ? [.rgba8Unorm, .rg16Float, .rgba8Unorm]
                                    : index == 1 ? [.rgba8Unorm] : [.rgba8Unorm, .rg16Float]
                                XCTAssertEqual(pass.colorAttachments.compactMap { $0.renderTarget?.pixelFormat },
                                               expectedFormats, key)
                                let target = try XCTUnwrap(pass.colorAttachments.first?.renderTarget)
                                let expected = index < 3 ? childSize : SIMD2(31 * scale, 29 * scale)
                                XCTAssertEqual(SIMD2(target.width, target.height), expected, key)
                            }
                            let constants = commands.encoders.flatMap(\.drawFragmentConstantUpdates).compactMap { $0 }
                            // Both axes sample plain UNORM8 (bit 0) and store to plain UNORM8 (bit 5).
                            let blur = constants.filter { $0.count == 104 }
                            XCTAssertEqual(blur.count, 2, key)
                            for (axis, data) in blur.enumerated() {
                                let direction = data.withUnsafeBytes {
                                    $0.loadUnaligned(fromByteOffset: 88, as: SIMD2<Float>.self)
                                }
                                XCTAssertEqual(direction, axis == 0 ? SIMD2(1, 0) : SIMD2(0, 1), key)
                                XCTAssertEqual(data.withUnsafeBytes {
                                    $0.loadUnaligned(fromByteOffset: 100, as: UInt32.self)
                                }, 1 | 32, key)
                            }
                            let thresholds = constants.filter { data in
                                data.count == 32 && data.withUnsafeBytes {
                                    $0.loadUnaligned(fromByteOffset: 16, as: Float.self) == 2 &&
                                    $0.loadUnaligned(fromByteOffset: 20, as: Float.self) == -0.5
                                }
                            }
                            XCTAssertEqual(thresholds.count, 1, key)
                        }
                        if verifiesPreparedTasks {
                            // Clear and an immediate background submission are
                            // separate from the prepared layer passes.
                            let singleTask = [10, 12, 14, 19, 20, 21, 25, 26].contains(variant)
                            // Immediate clip() still materializes its command
                            // mask before the prepared Layer receives the clip.
                            let clipPass = variant == 25 && !replay ? 1 : 0
                            XCTAssertEqual(commands.descriptors.count,
                                           (singleTask ? 2 : 3) + (replay ? 0 : 1) + clipPass, key)
                            let constants = commands.encoders.flatMap(\.drawFragmentConstantUpdates).compactMap { $0 }
                            let matrices = constants.filter { data in
                                data.count == 48 && data.withUnsafeBytes {
                                    $0.loadUnaligned(fromByteOffset: 40, as: UInt32.self) == 0x88001c
                                }
                            }
                            XCTAssertEqual(matrices.count, [19, 20, 21, 25, 26].contains(variant) ? 0 : 1, key)
                            if variant == 14 {
                                // The inner RGB offset belongs to the copied
                                // paint; only the outer alpha offset remains
                                // in the full attachment filter.
                                let color: [Float16] = [0.3701171875, 0.10443115234375,
                                                        0.08709716796875, 0.3701171875]
                                let packet = color.withUnsafeBytes { Data($0) }
                                XCTAssertEqual(constants.filter {
                                    ($0.count == 44 || $0.count == 48) && $0[36..<44] == packet
                                }.count, 1, key)
                            }
                            if let matrix = matrices.first {
                                XCTAssertEqual(matrix.withUnsafeBytes {
                                    $0.loadUnaligned(fromByteOffset: 44, as: UInt32.self)
                                }, 0, key)
                                let words = matrix.withUnsafeBytes { bytes in
                                    (0..<20).map { bytes.loadUnaligned(fromByteOffset: $0 * 2, as: UInt16.self) }
                                }
                                var expectedMatrix = [UInt16](repeating: 0, count: 20)
                                for index in [0, 5, 10, 15] { expectedMatrix[index] = Float16(1).bitPattern }
                                expectedMatrix[17] = variant == 28 ? Float16(0.0625).bitPattern : 0
                                expectedMatrix[19] = Float16(0.125).bitPattern
                                XCTAssertEqual(words, expectedMatrix, key)
                            }
                            let thresholds = constants.filter { data in
                                data.count == 64 && data.withUnsafeBytes {
                                    $0.loadUnaligned(fromByteOffset: 16, as: Float.self) == 2 &&
                                    $0.loadUnaligned(fromByteOffset: 20, as: Float.self) == -0.5
                                }
                            }
                            XCTAssertEqual(thresholds.count, [19, 20, 21, 25, 26, 27].contains(variant) ? 1 : 0, key)
                            if [19, 20, 21, 25, 26].contains(variant) {
                                let tint: [Float] = [1, 0.2196044921875, 0.2353515625, 1]
                                let expected = tint.withUnsafeBytes { Data($0) }
                                XCTAssertEqual(thresholds.first?.prefix(16), expected, key)
                            }
                            let opacity = Array(repeating: Float16(0.7).bitPattern, count: 4)
                                .withUnsafeBytes { Data($0) }
                            // The layer image packet stores the Half tint after the 16-byte clamp.
                            XCTAssertEqual(constants.filter { $0.count == 36 && $0[16..<24] == opacity }.count,
                                           (variant == 27 || variant == 28) ? 1 : 0, key)
                            let passes = commands.descriptors.suffix(singleTask ? 1 : 2)
                            for (index, pass) in passes.enumerated() {
                                // The separate outer task in these two inputs
                                // samples a child texture without an inline spill.
                                let requiresLayer = ![27, 28].contains(variant) || index == 0
                                let expectedFormats: [PixelFormat] = optionalAttachments || requiresLayer
                                    ? [.rgba8Unorm, .rg16Float, .rgba8Unorm] : [.rgba8Unorm, .rg16Float]
                                XCTAssertEqual(pass.colorAttachments.compactMap { $0.renderTarget?.pixelFormat },
                                               expectedFormats, key)
                            }
                        }
                        XCTAssertEqual(pixels.count, expected.count, key)
                        let maximum = zip(pixels, expected).map { abs(Int($0) - Int($1)) }.max()!
                        XCTAssertLessThanOrEqual(maximum, 2, key)
                        if let first {
                            XCTAssertEqual(pixels, first, key)
                        } else { first = pixels }
                        if let folder = ProcessInfo.processInfo.environment["VUI_LAYER_ADMISSION_CAPTURE_DIRECTORY"] {
                            let url = URL(fileURLWithPath: folder)
                            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
                            try Data(pixels).write(to: url.appendingPathComponent(key + ".rgba"))
                            if let padded {
                                try padded.raw.write(to: url.appendingPathComponent(key + ".raw"))
                                try JSONSerialization.data(withJSONObject: [
                                    "width": context.backdrop.width, "height": context.backdrop.height,
                                    "pitch": padded.pitch, "tail": 4096,
                                    "format": String(describing: context.backdrop.pixelFormat),
                                    "maximum": maximum, "variant": variant, "scale": scale,
                                    "msaa": msaa, "replay": replay, "disableHalf": disableHalf
                                ], options: [.sortedKeys]).write(to: url.appendingPathComponent(key + ".raw.json"))
                            }
                            let passes = commands.descriptors.map { descriptor in
                                descriptor.colorAttachments.map { attachment in
                                    [attachment.renderTarget?.width ?? 0, attachment.renderTarget?.height ?? 0,
                                     attachment.renderTarget?.sampleCount ?? 0]
                                }
                            }
                            try JSONSerialization.data(withJSONObject: passes).write(to: url.appendingPathComponent(key + ".passes.json"))
                            if verifiesBlurThreshold {
                                let constants = commands.encoders.map { encoder in
                                    encoder.drawFragmentConstantUpdates.map { $0?.base64EncodedString() ?? "" }
                                }
                                try JSONSerialization.data(withJSONObject: constants)
                                    .write(to: url.appendingPathComponent(key + ".constants.json"))
                                for stage in stages {
                                    let raw = try self.paddedOutput(stage.texture, buffer: stage.buffer,
                                                                    pitch: stage.pitch)
                                    let stem = key + ".stage-\(stage.index)"
                                    try raw.raw.write(to: url.appendingPathComponent(stem + ".raw"))
                                    try Data(raw.pixels).write(to: url.appendingPathComponent(stem + ".rgba"))
                                    try JSONSerialization.data(withJSONObject: [
                                        "width": stage.texture.width, "height": stage.texture.height,
                                        "pitch": stage.pitch, "tail": 4096,
                                        "format": String(describing: stage.texture.pixelFormat)
                                    ], options: [.sortedKeys])
                                        .write(to: url.appendingPathComponent(stem + ".raw.json"))
                                }
                            }
                        }
                    }
                }
            }
        }
    }
    private func readPaddedOutput(_ texture: Texture, queue: CommandQueue) throws
        -> (pixels: [UInt8], raw: Data, pitch: Int) {
        let commands = try XCTUnwrap(queue.makeCommandBuffer())
        let (output, pitch) = try enqueuePaddedOutput(texture, commands: commands)
        let done = DispatchSemaphore(value: 0)
        let failure = Mutex<CommandBufferError?>(nil)
        commands.addCompletedHandler { _, error in
            failure.withLock { $0 = error }
            done.signal()
        }
        try commands.commit()
        XCTAssertEqual(done.wait(timeout: .now() + 15), .success)
        XCTAssertNil(failure.withLock { $0 })
        return try paddedOutput(texture, buffer: output, pitch: pitch)
    }

    private func enqueuePaddedOutput(_ texture: Texture, commands: CommandBuffer) throws
        -> (GPUBuffer, Int) {
        let half = texture.pixelFormat == .rgba16Float
        guard half || texture.pixelFormat == .rgba8Unorm else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let stride = texture.pixelFormat.bytesPerPixel
        let pitch = (texture.width * stride + 255) / 256 * 256
        let length = pitch * texture.height + 4096
        let output = try XCTUnwrap(commands.device.makeBuffer(length: length,
            storageMode: .shared, cpuCacheMode: .defaultCache))
        let pointer = try XCTUnwrap(output.contents())
        pointer.initializeMemory(as: UInt8.self, repeating: 0, count: length)
        output.flush()
        let copy = try XCTUnwrap(commands.makeCopyCommandEncoder())
        copy.copy(from: texture, sourceOffset: .init(layer: 0, level: 0, x: 0, y: 0, z: 0),
            to: output, destinationOffset: .init(offset: 0, imageWidth: pitch / stride,
                                               imageHeight: texture.height),
            size: .init(width: texture.width, height: texture.height, depth: 1))
        copy.endEncoding()
        return (output, pitch)
    }

    private func paddedOutput(_ texture: Texture, buffer: GPUBuffer, pitch: Int) throws
        -> (pixels: [UInt8], raw: Data, pitch: Int) {
        let half = texture.pixelFormat == .rgba16Float
        let stride = texture.pixelFormat.bytesPerPixel
        let length = pitch * texture.height + 4096
        let raw = Data(bytes: try XCTUnwrap(buffer.contents()), count: length)
        var pixels: [UInt8] = []
        pixels.reserveCapacity(texture.width * texture.height * 4)
        for y in 0..<texture.height {
            for x in 0..<texture.width {
                for channel in 0..<4 {
                    let offset = y * pitch + x * stride + channel * (half ? 2 : 1)
                    if half {
                        let value = Float(Float16(bitPattern: UInt16(raw[offset]) | UInt16(raw[offset + 1]) << 8))
                        pixels.append(UInt8((min(max(value, 0), 1) * 255).rounded()))
                    } else {
                        pixels.append(raw[offset])
                    }
                }
            }
            let padding = (y * pitch + texture.width * stride)..<((y + 1) * pitch)
            XCTAssertEqual(raw.subdata(in: padding), Data(count: padding.count))
        }
        XCTAssertEqual(raw.subdata(in: (pitch * texture.height)..<length), Data(count: 4096))
        return (pixels, raw, pitch)
    }

    private struct Snapshot: Equatable {
        let item: ObjectIdentifier
        let style: ObjectIdentifier?
        let clip: ObjectIdentifier?
        let layer: ObjectIdentifier?
        let filter: ObjectIdentifier?
        let alpha: Float16
        let color: SIMD4<Float>?
        let hasRecording: Bool
    }

    private func snapshot(_ layer: RBDisplayList.Layer) -> [Snapshot] {
        layer.items.flatMap { item -> [Snapshot] in
            let child = (item as? RBDisplayList.LayerItem)?.layer
            let color = (item as? RBDisplayList.GenericItem1<RBCoverage.Path, RBFill.Color>)?.fill.value.components
                ?? (item as? RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Color>)?.fill.value.components
            return [Snapshot(item: ObjectIdentifier(item), style: item.style.map(ObjectIdentifier.init),
                clip: item.clip.map(ObjectIdentifier.init), layer: child.map(ObjectIdentifier.init),
                filter: child?.firstFilter.map(ObjectIdentifier.init), alpha: item.alpha,
                color: color, hasRecording: item.recording != nil)] + (child.map(snapshot) ?? [])
        }
    }

}

private func marks(_ context: inout GraphicsContext) {
    context.translateBy(x: 0.375, y: -0.625)
    var path = Path(roundedRect: CGRect(x: 3.25, y: 4.5, width: 21.5, height: 19.25), cornerRadius: 3.5)
    path.addRoundedRect(in: CGRect(x: 4.25, y: 5.5, width: 19.5, height: 17.25), cornerSize: CGSize(width: 2.5, height: 2.5))
    context.fill(path, with: .color(.red.opacity(0.37)), style: FillStyle(eoFill: true))
}

private func drawLayerInput(_ context: inout GraphicsContext, _ variant: Int) {
    if variant == 27 || variant == 28 {
        context.fill(Path(CGRect(x: 0, y: 0, width: 31, height: 29)),
                     with: .color(.blue.opacity(0.21)))
        context.opacity = 0.7
        if variant == 27 {
            context.addFilter(.alphaThreshold(min: 0.25, max: 0.75, color: .red))
        } else {
            var matrix = ColorMatrix()
            matrix.g5 = 0.0625
            context.addFilter(.colorMatrix(matrix))
        }
        context.drawLayer { child in
            child.drawLayer { nested in
                var matrix = ColorMatrix()
                matrix.a5 = 0.125
                nested.addFilter(.colorMatrix(matrix))
                marks(&nested)
            }
            child.fill(Path(CGRect(x: 12, y: 10, width: 10, height: 9)),
                       with: .color(.green.opacity(0.31)))
        }
        return
    }
    if variant >= 19 {
        let layout = variant - 19
        context.fill(Path(CGRect(x: 0, y: 0, width: 31, height: 29)),
                     with: .color(.blue.opacity(0.3)), style: .init(antialiased: false))
        context.opacity = 0.7
        if layout == 7 { context.blendMode = .copy }
        if layout == 6 { context.clip(to: Path(ellipseIn: CGRect(x: 1, y: 1, width: 26, height: 24))) }
        context.addFilter(.alphaThreshold(min: 0.25, max: 0.75, color: .red),
                          options: layout == 1 ? .linearColor : [])
        switch layout {
        case 2: context.addFilter(.colorMultiply(Color(red: 0.5, green: 1, blue: 0.7, opacity: 0.8)))
        case 3: context.addFilter(.blur(radius: 0.5))
        case 4: context.addFilter(.projectionTransform(ProjectionTransform(
            CGAffineTransform(a: 1, b: 0.1, c: 0.2, d: 1, tx: 0, ty: 0))))
        case 5: context.addFilter(.shadow(color: .green.opacity(0.5), radius: 0.5,
                                        x: 1, y: 1, options: .shadowOnly))
        default: break
        }
        context.drawLayer { child in
            child.fill(Path(CGRect(x: 3, y: 1, width: 11, height: 10)),
                       with: .color(.white.opacity(0.5)), style: .init(antialiased: false))
            child.fill(Path(CGRect(x: 7, y: 5, width: 6, height: 7)),
                       with: .color(.white.opacity(0.3)), style: .init(antialiased: false))
        }
        return
    }
    if variant == 15 || variant == 16 {
        var backdrop = context
        backdrop.clip(to: Path(ellipseIn: CGRect(x: 1, y: 1, width: 29, height: 27)))
        let rectangle = variant == 16 ? CGRect(x: 0, y: 4, width: 20, height: 20)
            : CGRect(x: -5, y: -5, width: 45, height: 40)
        backdrop.fill(Path(rectangle), with: .color(.blue.opacity(0.21)))
    } else if variant != 0 && variant != 7 {
        context.fill(Path(CGRect(x: -5, y: -5, width: 45, height: 40)), with: .color(.blue.opacity(0.21)))
    }
    if variant < 7 {
        if variant == 2 { context.clip(to: Path(CGRect(x: 1, y: 1, width: 29, height: 27))) }
        if variant == 3 { context.clip(to: Path(ellipseIn: CGRect(x: 1, y: 1, width: 29, height: 27))) }
        if variant == 4 { context.blendMode = .multiply }
        context.addFilter(.shadow(color: .red, radius: variant == 6 ? 0 : 2,
            x: variant == 5 ? 4 : 0, y: variant == 5 ? 1 : 0))
        marks(&context)
    } else {
        if variant == 18 { context.opacity = 0.7 }
        context.drawLayer { child in
            if variant == 7 || variant == 8 { child.opacity = 0.5 }
            if variant == 9 { child.addFilter(.colorMultiply(.red.opacity(0.5))) }
            if variant == 10 {
                var matrix = ColorMatrix()
                matrix.a5 = 0.125
                child.addFilter(.colorMatrix(matrix))
            }
            if variant == 11 { child.addFilter(.blur(radius: 1)) }
            if variant >= 12 {
                var matrix = ColorMatrix()
                matrix.a5 = 0.125
                child.addFilter(.colorMatrix(matrix))
            }
            if variant == 12 || variant == 15 {
                child.clip(to: Path(ellipseIn: CGRect(x: 2, y: 2, width: 26, height: 24)))
            }
            if variant == 13 {
                child.clipToLayer { mask in
                    mask.fill(Path(ellipseIn: CGRect(x: 2, y: 2, width: 26, height: 24)), with: .color(.white))
                }
            }
            if variant == 16 {
                child.clipToLayer { mask in
                    mask.fill(Path(ellipseIn: CGRect(x: 2, y: 2, width: 26, height: 24)), with: .color(.white.opacity(0.5)))
                    mask.fill(Path(CGRect(x: 8, y: 3, width: 17, height: 18)), with: .color(.white.opacity(0.7)))
                }
            }
            if variant == 14 || variant == 17 {
                child.drawLayer { nested in
                    var matrix = ColorMatrix()
                    matrix.g5 = 0.0625
                    nested.addFilter(.colorMatrix(matrix))
                    marks(&nested)
                }
                if variant == 17 {
                    child.fill(Path(CGRect(x: 12, y: 10, width: 10, height: 9)), with: .color(.green.opacity(0.31)))
                }
            } else {
                marks(&child)
            }
        }
    }
}


private let layerAdmissionReferences: [String] = [
    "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",
    "KLUv/WAMDV0DAPQCG3DJwXRaktm6SWfsu0lmdVqR2qBQd+WYUnzjilWE35hRe+M5abbJeFmQ2oJWid0XgGDTVFweedj5Uezn3lxxx+U5efy0Ny3tOF9krthVZzd9EwGCQLbtDWWALO5UH1247h+jF5AMoC4K",
    "KLUv/WAMDV0DAPQCG3DJwXRaktm6SWfsu0lmdVqR2qBQd+WYUnzjilWE35hRe+M5abbJeFmQ2oJWid0XgGDTVFweedj5Uezn3lxxx+U5efy0Ny3tOF9krthVZzd9EwGCQLbtDWWALO5UH1247h+jF5AMoC4K",
    "KLUv/WAwN70BAGAbcMnBu0lm7HVakdoQoLDjARAvVwe1AF9LeUPkA15I/XRqcunW/ctv4LzVy15pZzvlcCqACto=",
    "KLUv/WAwN70BAGAbcMnBu0lm7HVakdoQoLDjARAvVwe1AF9LeUPkA15I/XRqcunW/ctv4LzVy15pZzvlcCqACto=",
    "KLUv/WAMDV0DAPQCG3DJwXRaktm6SWfsu0lmdVqR2qBQd+WYUnzjilWE35hRe+M5abbJeFmQ2oJWid0XgGDTVFweedj5Uezn3lxxx+U5efy0Ny3tOF9krthVZzd9EwGCQLbtDWWALO5UH1247h+jF5AMoC4K",
    "KLUv/WAMDV0DAPQCG3DJwXRaktm6SWfsu0lmdVqR2qBQd+WYUnzjilWE35hRe+M5abbJeFmQ2oJWid0XgGDTVFweedj5Uezn3lxxx+U5efy0Ny3tOF9krthVZzd9EwGCQLbtDWWALO5UH1247h+jF5AMoC4K",
    "KLUv/WAwN70BAGAbcMnBu0lm7HVakdoQoLDjARAvVwe1AF9LeUPkA15I/XRqcunW/ctv4LzVy15pZzvlcCqACto=",
    "KLUv/WAwN70BAGAbcMnBu0lm7HVakdoQoLDjARAvVwe1AF9LeUPkA15I/XRqcunW/ctv4LzVy15pZzvlcCqACto=",
    "KLUv/WAMDU0DAOQCG3DJwWNendSaUXrkm2NfnNWFVofem39Yi9x0WpLZf1eL3DNqusdlXpvVblyW1xaAUCfR0vJ52PlR7Oe6uWbHyXPy/DQ3rdlxv8hcsavKbqo3E4GM2xsqYEzuZB9duOofox6QDKBuDA==",
    "KLUv/WAMDU0DAOQCG3DJwWNendSaUXrkm2NfnNWFVofem39Yi9x0WpLZf1eL3DNqusdlXpvVblyW1xaAUCfR0vJ52PlR7Oe6uWbHyXPy/DQ3rdlxv8hcsavKbqo3E4GM2xsqYEzuZB9duOofox6QDKBuDA==",
    "KLUv/WAwN70BAGAbcMnBm1F65GNfnNUQoLDjARAvVwe1AF9LeUPkA15I/XRqcunW/ctv4LzVy15pZzvlcCqACto=",
    "KLUv/WAwN70BAGAbcMnBm1F65GNfnNUQoLDjARAvVwe1AF9LeUPkA15I/XRqcunW/ctv4LzVy15pZzvlcCqACto=",
    "KLUv/WAMDXUEAAQFG3DJwR1wyMEcG3DJp05z57NLa+q7SWbsjVSD4BxwyLhJaB5vx8K4Smi0SmrrrE1v6LBLbeoecMggb8bCKG3BxXpYjtuFVofeiFWG3ydtwcQXgNAivGXbDXnYOU+xm8vLmt36quS2H6Nf5HVzf1nsVkDwRSbK4Sr0/qW4X0qHG5Fb/xgdYHKAEmiOuyg=",
    "KLUv/WAMDXUEAAQFG3DJwR1wyMEcG3DJp05z57NLa+q7SWbsjVSD4BxwyLhJaB5vx8K4Smi0SmrrrE1v6LBLbeoecMggb8bCKG3BxXpYjtuFVofeiFWG3ydtwcQXgNAivGXbDXnYOU+xm8vLmt36quS2H6Nf5HVzf1nsVkDwRSbK4Sr0/qW4X0qHG5Fb/xgdYHKAEmiOuyg=",
    "KLUv/WAwN0UFACQFG3DJwWldmda7SWbsH2/GwptReuQccMjBuklnHnDIwiFvxZ9PeOUkbsPDcVuU2FVipdGXUn3jllJ94lBjqM81arnITmSqz1lhotJYYaPRNWm5yByAIKO5eD0DdQ96CszaKUeZn5bx0gVv6lDrlms7Elh7Tc6EBqDUHpwprPD668tmyjig2D5eqNX3Vr5gxT5cGUvF0Q+bs9r7R2e2l1zBMgHqAKo7Ag==",
    "KLUv/WAwN0UFACQFG3DJwWldmda7SWbsH2/GwptReuQccMjBuklnHnDIwiFvxZ9PeOUkbsPDcVuU2FVipdGXUn3jllJ94lBjqM81arnITmSqz1lhotJYYaPRNWm5yByAIKO5eD0DdQ96CszaKUeZn5bx0gVv6lDrlms7Elh7Tc6EBqDUHpwprPD668tmyjig2D5eqNX3Vr5gxT5cGUvF0Q+bs9r7R2e2l1zBMgHqAKo7Ag==",
    "KLUv/WAMDdUCAEQCG3DJwXRaktm7SWbsukln7JhSfONDZrDMoFB35XhZj9qGVofeF6BwI+cBoNaECdwG+fOSnWuGkzdaM5piXSWuY72zFmLThxv8ejDqkKdi0EQm1b/UtQBK6A==",
    "KLUv/WAMDdUCAEQCG3DJwXRaktm7SWbsukln7JhSfONDZrDMoFB35XhZj9qGVofeF6BwI+cBoNaECdwG+fOSnWuGkzdaM5piXSWuY72zFmLThxv8ejDqkKdi0EQm1b/UtQBK6A==",
    "KLUv/WAwNx0FADQDG3DJwXRaktm6SWfsu0lmQ2awzKBQd+WYUXvjd1mQ2nhZj9qCVondgleK3XtYjds5abbJL6CgE5oD0G6CBJA2AX0L+oCv6fWhrekhkJU2nZOUPjs64nM+ifbPwvHTUmMWOfXpcl5+EUvWbrJOYCaIurYR+SO7Qyt1FPF1U0Opl0boobYqgerAtJdQK6CANXuP6HjL6ZJjZFVHLX3LpdVPlW0=",
    "KLUv/WAwNx0FADQDG3DJwXRaktm6SWfsu0lmQ2awzKBQd+WYUXvjd1mQ2nhZj9qCVondgleK3XtYjds5abbJL6CgE5oD0G6CBJA2AX0L+oCv6fWhrekhkJU2nZOUPjs64nM+ifbPwvHTUmMWOfXpcl5+EUvWbrJOYCaIurYR+SO7Qyt1FPF1U0Opl0boobYqgerAtJdQK6CANXuP6HjL6ZJjZFVHLX3LpdVPlW0=",
    "KLUv/WAMDTUDACQDG3DJwUJmscxuXJbXcFuU2Fhho9G7SWbsf1iL3FVipVxgodNvW5XYk1N/4V5goEpkrM4UoAAj4jzA0kTaNknDr2WyagTnDdXegbNWilcF+womUzPTv6mI4l+rwFSSGTNOplBzCw==",
    "KLUv/WAMDTUDACQDG3DJwUJmscxuXJbXcFuU2Fhho9G7SWbsf1iL3FVipVxgodNvW5XYk1N/4V5goEpkrM4UoAAj4jzA0kTaNknDr2WyagTnDdXegbNWilcF+womUzPTv6mI4l+rwFSSGTNOplBzCw==",
    "KLUv/WAwN/0GAMQFG3DJwUdlrs1GZq/NUWOn0FBjqM8va73Gk1N/4rtJZuytTG/pnVB55HVaktlaYKLSc1qT2W1cltd9WI3ccVuU2V1goNN/WIvcZ12a1lxgodOQU4Dht0pp61sccMgxoOFKIBuZzgFQCAVAdWs4eQx6wJ5dy6+/huPggel9Yi2TGe1B8EVxyqIFj1JkvrVJ0e1rvz+4t7nmQN+RRXweFNPzOaM636d664w8W/bxrtjavfWTaxzecVe1Lu1NTyz/kd7rvGYt7Uce2SHzyYLcmfFamgZ5ZsfMryXIna3Hr6A=",
    "KLUv/WAwN/0GAMQFG3DJwUdlrs1GZq/NUWOn0FBjqM8va73Gk1N/4rtJZuytTG/pnVB55HVaktlaYKLSc1qT2W1cltd9WI3ccVuU2V1goNN/WIvcZ12a1lxgodOQU4Dht0pp61sccMgxoOFKIBuZzgFQCAVAdWs4eQx6wJ5dy6+/huPggel9Yi2TGe1B8EVxyqIFj1JkvrVJ0e1rvz+4t7nmQN+RRXweFNPzOaM636d664w8W/bxrtjavfWTaxzecVe1Lu1NTyz/kd7rvGYt7Uce2SHzyYLcmfFamgZ5ZsfMryXIna3Hr6A=",
    "KLUv/WAMDW0FAIQGG3DJwRxwyMFCZrHMdlqR2p1QeeS1SmrruUln7B1aYKLSpU505rtJZuw4abfJlVJ+4kZmr82tTG/pQGeyy7BMbaBQd+WiT3bmukln7HRaktmYUnzjilWE35hRe+M5abbJeFmQ2oJWid0coCAluqRF9wyA1gSnWgN5+Pg5e9bVyj0nv2h+7W05k62BVtpWh52OHCtg3K3tdafgTqWOn2a69j/F3R5wyNupCmrp",
    "KLUv/WAMDW0FAIQGG3DJwRxwyMFCZrHMdlqR2p1QeeS1SmrruUln7B1aYKLSpU505rtJZuw4abfJlVJ+4kZmr82tTG/pQGeyy7BMbaBQd+WiT3bmukln7HRaktmYUnzjilWE35hRe+M5abbJeFmQ2oJWid0coCAluqRF9wyA1gSnWgN5+Pg5e9bVyj0nv2h+7W05k62BVtpWh52OHCtg3K3tdafgTqWOn2a69j/F3R5wyNupCmrp",
    "KLUv/WAwN70GAJQHG3DJwR5vx8I8aLXKYl+d1IZWh96jT3XmsUts6rlJZ+y6SWbsIW/Fw09jqc+KVYTftEpq67tJZuwrbL/Fb1uV2K1Mb+kkbsPDbVyX10pkrM4dcMjBcVuU2bpJZydtwcSLKpVSfuImbcLElVJ9woZWht5qXZjXt0po6yKgYY5IVZilrVsOgBwyBQ61QL6WUXc1/fTx3PmxjkvlotQXKwX9pmeljjJ3v1Spt8/9EhCTUnXGLQJqU0OjUCj83N4aJMo3yAzbigmKrPEl7lMY/FEkR6WaQzWc",
    "KLUv/WAwN70GAJQHG3DJwR5vx8I8aLXKYl+d1IZWh96jT3XmsUts6rlJZ+y6SWbsIW/Fw09jqc+KVYTftEpq67tJZuwrbL/Fb1uV2K1Mb+kkbsPDbVyX10pkrM4dcMjBcVuU2bpJZydtwcSLKpVSfuImbcLElVJ9woZWht5qXZjXt0po6yKgYY5IVZilrVsOgBwyBQ61QL6WUXc1/fTx3PmxjkvlotQXKwX9pmeljjJ3v1Spt8/9EhCTUnXGLQJqU0OjUCj83N4aJMo3yAzbigmKrPEl7lMY/FEkR6WaQzWc",
    "KLUv/WAMDZUDAFQDAGQWGGSyJyqyAC0KCy2zJyqzAGUWGGWUISOUix8hi30bHX2MHyGMACIICCJoFhhodBkbdAAXgAAvXVwefMD5n+zm6h0nxM2f5qblHecXmdQEasDdUhWY3NyA7Yd0bzDrH9L5RfHRF16DLnpdEgIFag==",
    "KLUv/WAMDZUDAFQDAGQWGGSyJyqyAC0KCy2zJyqzAGUWGGWUISOUix8hi30bHX2MHyGMACIICCJoFhhodBkbdAAXgAAvXVwefMD5n+zm6h0nxM2f5qblHecXmdQEasDdUhWY3NyA7Yd0bzDrH9L5RfHRF16DLnpdEgIFag==",
    "KLUv/WAwN0UBAHAAsycqswAAAAAAAAAAAAggMDV3tYAHtVROFMKBXvb0IHLDiQhU9wo=",
    "KLUv/WAwN0UBAHAAsycqswAAAAAAAAAAAAggMDV3tYAHtVROFMKBXvb0IHLDiQhU9wo=",
    "KLUv/WAMDd0IANQKHm3CuV9enM25SWbpvEhk6rdJZ+iPUn/cuUhm6X9XiNc+Za/DNGi0wDFpt78yaLa/VGCiyrVKaOiGVYXZImy/urtIZeowabe/OWaywWpbldGoTHDkQWWtxHdYjdW1SWjoQGWue1eL1kJlrUFkdliO1LJKaedpW5XQtklnJGu+uz9mrsMoa7y8SGOpxjxmsMKxSmrnnU924Z9PdeGGVITZL2m4vpVRe95BZB9twbkqoKEFCHnRbGQuBqBsIAAaogMFoPQPLnrN9jiu7BDuzcC0Bm3Lboh2NvNZ211EaiqNnaj3bulxVoPEYU+2cZ3jIB3vo7QPpjo511U2GTWcQKMNJeL+ETWlGB0EK2sQ6HQvScWiNm1CKDmfupg=",
    "KLUv/WAMDb0IAJQKHm3CuV9enM25SWbpvEhk6rdJZ+iPUn/cuUhm6X9XiNc+Za/DNGi0wDFpt78yaLa/VGCiyrVKaOiGVYXZImy/urtIZeowabe/OWaywWpbldGoTHDkQWWtxHdYjdW1SWjoQGWue1eL1kJlrUFkdliO1LJKaedpW5XQtklnJGu+uz9mrsMoa7y8SGOpxjxmsMKxSmrnnU924Z9PdeGGVITZL2m4vpVRe95BZCqgoQUIedFsZC4GoGwgABqiAwmg9A8ues32OK7sEO7NwLQGbctuiHY281nbXURqKo2dqPdu6XFWg8RhT7ZxneMgHe+jtA+mOjnXVTYZNZxAow0l4v4RNaUYHQQraxDodC9JxaI2bUIoOZ+6mA==",
    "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",
]
