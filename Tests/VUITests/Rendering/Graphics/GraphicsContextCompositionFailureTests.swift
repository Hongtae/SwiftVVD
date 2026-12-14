import XCTest
import VVD
@testable import VUI

final class GraphicsContextCompositionFailureTests: XCTestCase {
    private final class RejectingUploadDevice: GraphicsDeviceFeatureMask, @unchecked Sendable {
        override var name: String { "Rejecting upload device" }
        private var allowedAllocations: Int
        var rejectNextScalarMask = false
        var rejectNextBlurTexture = false
        var rejectNextExtendedTarget = false
        var rejectNextLayerTarget = false
        var rejectNextLayerAttachment = false
        var rejectNextPipeline = false
        var rejectNextDepth = false
        var rejectNextBinding = false
        var rejectNextGeometryBinding = false
        var rejectNextShaderBinding = false
        var rejectsUploads = false
        private(set) var rejectedUploads = 0

        init(base: GraphicsDevice, allowedAllocations: Int = 0, transientAttachments: Bool = true) {
            self.allowedAllocations = allowedAllocations
            let features = transientAttachments ? base.features : base.features.subtracting(.transientAttachmentMemory)
            super.init(base, features: features)
        }

        override func makeRenderPipelineState(
            descriptor: RenderPipelineDescriptor,
            reflection: UnsafeMutablePointer<PipelineReflection>?) -> RenderPipelineState? {
            if rejectNextPipeline {
                rejectNextPipeline = false
                return nil
            }
            return super.makeRenderPipelineState(descriptor: descriptor, reflection: reflection)
        }

        override func makeShaderBindingSet(layout: ShaderBindingSetLayout) -> ShaderBindingSet? {
            if rejectNextShaderBinding, layout.bindings.count == 2,
               layout.bindings.allSatisfy({ $0.type == .storageBuffer }) {
                rejectNextShaderBinding = false
                return nil
            }
            if rejectNextGeometryBinding, layout.bindings.count == 1,
               layout.bindings[0].type == .storageBuffer {
                rejectNextGeometryBinding = false
                return nil
            }
            if rejectNextBinding {
                rejectNextBinding = false
                return nil
            }
            return super.makeShaderBindingSet(layout: layout)
        }

        override func makeDepthStencilState(descriptor: DepthStencilDescriptor) -> DepthStencilState? {
            if rejectNextDepth {
                rejectNextDepth = false
                return nil
            }
            return super.makeDepthStencilState(descriptor: descriptor)
        }

        override func makeTexture(descriptor: TextureDescriptor) -> Texture? {
            if rejectNextLayerAttachment, descriptor.usage == .renderTarget,
               descriptor.pixelFormat == .rgba8Unorm {
                rejectNextLayerAttachment = false
                return nil
            }
            if rejectNextScalarMask && descriptor.pixelFormat == .r16Float {
                rejectNextScalarMask = false
                return nil
            }
            if rejectNextLayerTarget && descriptor.usage.contains([.renderTarget, .copySource]) {
                rejectNextLayerTarget = false
                return nil
            }
            if rejectNextExtendedTarget && descriptor.pixelFormat == .rgba16Float {
                rejectNextExtendedTarget = false
                return nil
            }
            if rejectNextBlurTexture && descriptor.usage == [.renderTarget, .sampled] {
                rejectNextBlurTexture = false
                return nil
            }
            return super.makeTexture(descriptor: descriptor)
        }

        override func makeBuffer(length: Int, storageMode: StorageMode, cpuCacheMode: CPUCacheMode) -> GPUBuffer? {
            if !rejectsUploads {
                return super.makeBuffer(length: length, storageMode: storageMode, cpuCacheMode: cpuCacheMode)
            }
            guard allowedAllocations > 0 else {
                rejectedUploads += 1
                return nil
            }
            allowedAllocations -= 1
            // A small real chunk lets a later upload fail after earlier draws encoded.
            return super.makeBuffer(length: min(length, 256), storageMode: storageMode, cpuCacheMode: cpuCacheMode)
        }
    }

    @MainActor
    func testFailedPlaneAndShadowPassesDoNotPublishBounds() async throws {
        try await withGraphicsTestDeviceContext { device in
            let queue = try XCTUnwrap(device.renderQueue())
            let resources = try XCTUnwrap(RenderDeviceResources.sharedInstance(commandQueue: queue))
            defer { withExtendedLifetime(resources) {} }
            let path = Path(CGRect(x: 6, y: 6, width: 12, height: 10))
            enum Stage: CaseIterable {
                case plane, shadow, groupInput, groupOutput, success
            }
            for stage in Stage.allCases {
                let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(queue.makeCommandBuffer()))
                let parent = try context(commands)
                var drawing = stage == .plane ? try XCTUnwrap(parent.makeLayerContext()) : parent
                try clearWithoutUpload(drawing, color: .blue)
                if stage != .plane {
                    drawing.opacity = stage == .shadow ? 1 : 0.5
                    drawing.addFilter(.shadow(color: .black, radius: 2, x: 2, y: 1))
                    let primitive = try XCTUnwrap(drawing.analyticShadowPrimitive(
                        path, shading: .color(.white), style: FillStyle()))
                    XCTAssertNotNil(GraphicsContext.PrimitiveShadowGroup(source: primitive, context: drawing))
                }
                var rejected = false
                if stage == .groupOutput {
                    let source = drawing.sourceTexture
                    commands.onDidEndRenderEncoding = { [weak commands] _, descriptor in
                        if !rejected, descriptor.colorAttachments.first?.renderTarget === source {
                            rejected = true
                            commands?.rejectNextRenderEncoder = true
                        }
                    }
                } else {
                    commands.rejectNextRenderEncoder = stage != .success
                }
                drawing.fill(path, with: .color(.white))
                drawing.finish()
                commands.onDidEndRenderEncoding = nil
                XCTAssertEqual(rejected, stage == .groupOutput)
                XCTAssertFalse(commands.rejectNextRenderEncoder)
                XCTAssertEqual(drawing.contentBoundsState.hasCompositableContent, stage == .success, "\(stage)")
                XCTAssertEqual(drawing.contentBoundsState.compositableBounds.isNull, stage != .success, "\(stage)")
                XCTAssertTrue(commands.encoders.allSatisfy { $0.isCompleted })
                finish(commands)
                let pixels = try readGraphicsRGBA8(drawing.backdrop, device: device)
                let untouched = stride(from: 0, to: pixels.count, by: 4).allSatisfy {
                    pixels[$0] == 0 && pixels[$0 + 1] == 0 && pixels[$0 + 2] == 255 && pixels[$0 + 3] == 255
                }
                XCTAssertEqual(untouched, stage != .success, "\(stage)")
            }
        }
    }

    @MainActor
    func testPrimitiveShadowPublishesOnlyDirectWritesAfterForegroundFailure() async throws {
        try await withGraphicsTestDeviceContext { device in
            let queue = try XCTUnwrap(device.renderQueue())
            let rect = CGRect(x: 4, y: 8, width: 10, height: 6)
            for opacity in [1.0, 0.5] {
                let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(queue.makeCommandBuffer()))
                var drawing = try failingUploadContext(commands, size: size, allowedAllocations: 1)
                let gpu = try XCTUnwrap(drawing.deviceResources.device as? RejectingUploadDevice)
                try clearWithoutUpload(drawing, color: .clear)
                // Leave room for one quad in the first upload chunk.
                _ = try XCTUnwrap(drawing.makeBuffer([UInt64(0)]))
                drawing.opacity = opacity
                drawing.addFilter(.shadow(color: .black, radius: 2, x: 14))
                drawing.fill(Path(rect), with: .color(.white))
                drawing.finish()
                XCTAssertGreaterThan(gpu.rejectedUploads, 0)
                let bounds = drawing.contentBoundsState.compositableBounds
                XCTAssertFalse(bounds.contains(CGPoint(x: 9, y: 11)))
                XCTAssertEqual(bounds.contains(CGPoint(x: 23, y: 11)), opacity == 1)
                XCTAssertEqual(drawing.contentBoundsState.hasCompositableContent, opacity == 1)
                XCTAssertTrue(commands.encoders.allSatisfy { $0.isCompleted })
                finish(commands)
                let target = GraphicsDeviceFeatureMask.unwrappedTexture(drawing.backdrop)
                let pixels = try readGraphicsRGBA8(target, device: device)
                XCTAssertEqual(pixels[(11 * Int(size.width) + 9) * 4 + 3], 0)
                XCTAssertEqual(pixels[(11 * Int(size.width) + 23) * 4 + 3] > 0, opacity == 1)
                if opacity != 1 {
                    let source = GraphicsDeviceFeatureMask.unwrappedTexture(drawing.sourceTexture)
                    let scratch = try readGraphicsRGBA8(source, device: device)
                    XCTAssertTrue(scratch.allSatisfy { $0 == 0 })
                }
            }
        }
    }

    @MainActor
    func testFailedPaintUploadStopsBeforeMaskAndShadowComposition() async throws {
        try await withGraphicsTestDeviceContext { device in
            let queue = try XCTUnwrap(device.renderQueue())
            enum Stage: CaseIterable {
                case shadow, constantGradient, gradient
            }
            for stage in Stage.allCases {
                let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(queue.makeCommandBuffer()))
                let drawing = try failingUploadContext(commands, size: size)
                let rejecting = try XCTUnwrap(drawing.commandBuffer.device as? RejectingUploadDevice)
                let backend = drawing.drawingBackend
                try clearWithoutUpload(drawing, color: .blue)
                let start = commands.descriptors.count
                if stage == .shadow {
                    let scissor = ScissorRect(x: 0, y: 0, width: Int(size.width), height: Int(size.height))
                    XCTAssertFalse(backend.drawShadowGroup(viewport: drawing.viewport, scissor: scissor, opacity: 1))
                } else {
                    let mask = try XCTUnwrap(drawing.commandBuffer.device.makeTexture(descriptor: TextureDescriptor(
                        textureType: .type2D, pixelFormat: .r16Float, width: Int(size.width), height: Int(size.height),
                        usage: [.renderTarget, .sampled])))
                    let paint: RenderBackend.SmoothStrokePaint
                    if stage == .constantGradient {
                        paint = .constantGradient(drawing.solidColorVertices((1, 0, 0, 1), bounds: nil))
                    } else {
                        var gradient = Gradient(colors: [.red, .blue]).resolve(in: drawing.environment)
                        gradient.colorSpace = .device
                        guard case let .gradient(value) = drawing.resolvedGradientPaint(gradient, options: [])
                        else { return XCTFail("Expected nonconstant gradient") }
                        paint = .gradient(value, .axial(.zero, CGPoint(x: 16, y: 0)))
                    }
                    // Only the paint upload fails. A later mask pass could otherwise succeed.
                    commands.onDidEndRenderEncoding = { _, _ in rejecting.rejectsUploads = false }
                    XCTAssertFalse(backend.paintSmoothStroke(mask: mask, paint: paint,
                        coordinates: drawing.drawingCoordinates, scissor: nil))
                    commands.onDidEndRenderEncoding = nil
                }
                XCTAssertGreaterThan(rejecting.rejectedUploads, 0)
                XCTAssertEqual(commands.descriptors.count - start, 1)
                XCTAssertTrue(commands.encoders.allSatisfy { $0.isCompleted })
                finish(commands)
            }
        }
    }

    @MainActor
    func testTransparentThresholdDoesNotPublishInk() async throws {
        try await withGraphicsTestDeviceContext { device in
            let queue = try XCTUnwrap(device.renderQueue())
            let commands = try XCTUnwrap(queue.makeCommandBuffer())
            var drawing = try context(commands)
            try clearWithoutUpload(drawing, color: .blue)
            drawing.addFilter(.alphaThreshold(min: 0.5, color: .green))
            drawing.fill(Path(CGRect(x: 6, y: 4, width: 12, height: 10)),
                         with: .color(.clear), style: .init(antialiased: false))
            drawing.finish()
            XCTAssertFalse(drawing.contentBoundsState.hasCompositableContent)
            XCTAssertTrue(drawing.contentBoundsState.compositableBounds.isNull)
            finish(commands)
            let pixels = try readGraphicsRGBA8(drawing.backdrop, device: device)
            let index = (8 * Int(size.width) + 10) * 4
            XCTAssertEqual(Array(pixels[index..<(index + 4)]), [0, 0, 255, 255])
        }
    }

    @MainActor
    func testSmoothStrokeUploadFailureEndsPassesWithoutPublishingDestination() async throws {
        let device = try await makeScopedGraphicsDevice()
        let queue = try XCTUnwrap(device.renderQueue())
        for profile in 0..<3 {
            let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(queue.makeCommandBuffer()))
            let context = try failingUploadContext(commands, size: size)
            let backend = context.drawingBackend
            let destination = backend.renderTargets.backdrop
            if profile == 0 {
                var path = Path()
                path.move(to: CGPoint(x: 2, y: 12))
                path.addLine(to: CGPoint(x: 8, y: 4))
                path.addLine(to: CGPoint(x: 14, y: 12))
                let style = StrokeStyle(lineWidth: 4)
                let points = try XCTUnwrap(context.analyticStrokePoints(path, style: style, smooth: true))
                XCTAssertNil(backend.makeSmoothStrokeCoverage(points: points,
                    lineCap: .butt, coordinates: context.drawingCoordinates))
            } else {
                let mask = try XCTUnwrap(commands.device.makeTexture(descriptor: TextureDescriptor(
                    textureType: .type2D, pixelFormat: .r16Float, width: 16, height: 16,
                    usage: [.renderTarget, .sampled])))
                let paint: RenderBackend.SmoothStrokePaint
                if profile == 1 { paint = .color((1, 1, 1, 1)) }
                else {
                    var gradient = Gradient(colors: [.red, .blue]).resolve(in: context.environment)
                    gradient.colorSpace = .device
                    guard case let .gradient(value) = context.resolvedGradientPaint(gradient, options: [])
                    else { return XCTFail("Expected nonconstant gradient") }
                    paint = .gradient(value, .axial(.zero, CGPoint(x: 16, y: 0)))
                }
                XCTAssertFalse(backend.paintSmoothStroke(mask: mask, paint: paint,
                    coordinates: context.drawingCoordinates, scissor: nil))
            }
            XCTAssertTrue(backend.renderTargets.backdrop === destination)
            XCTAssertFalse(commands.encoders.isEmpty)
            XCTAssertTrue(commands.encoders.allSatisfy { $0.isCompleted })
            for encoder in commands.encoders where !encoder.isCompleted { encoder.endEncoding() }
            finish(commands)
        }
    }

    @MainActor
    func testFailedFiltersEndEncoderAndPermitFollowingWork() async throws {
        let device = try await makeScopedGraphicsDevice()
        let queue = try XCTUnwrap(device.renderQueue())
        let filters: [GraphicsContext.Filter] = [.colorMatrix(.identity), .colorMultiply(.red),
            .blur(radius: 1), .projectionTransform(ProjectionTransform(CGAffineTransform(translationX: 1, y: 0))),
            .shadow(color: .blue, radius: 0),
            .shadow(color: .blue, radius: 0, options: .invertsAlpha)]
        for filter in filters {
            let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(queue.makeCommandBuffer()))
            let size = CGSize(width: 16, height: 16)
            let context = try failingUploadContext(commands, size: size)
            let source = context.sourceTexture
            let output = context.renderTargets.composited
            context.applyFilter(filter: filter, options: [], sourceDiscarded: false)
            let failed = try XCTUnwrap(commands.encoders.last)
            XCTAssertTrue(failed.isCompleted)
            XCTAssertTrue(commands.status == .ready)
            XCTAssertTrue(context.sourceTexture === source)
            XCTAssertTrue(context.renderTargets.composited === output)
            // Release the real encoder even when exercising the failing implementation.
            if !failed.isCompleted { failed.endEncoding(); continue }
            context.clear(with: .green)
            XCTAssertTrue(try XCTUnwrap(commands.encoders.last).isCompleted)
            let done = expectation(description: "Following clear completes")
            commands.addCompletedHandler { _ in done.fulfill() }
            XCTAssertNoThrow(try commands.commit())
            await fulfillment(of: [done], timeout: 10)
        }
    }

    @MainActor
    func testFailedCompositionEndsEncoderWithoutPublishingOutput() async throws {
        let device = try await makeScopedGraphicsDevice()
        let queue = try XCTUnwrap(device.renderQueue())
        let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(queue.makeCommandBuffer()))
        let size = CGSize(width: 16, height: 16)
        let context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(),
            environment: EnvironmentValues(), viewport: CGRect(origin: .zero, size: size),
            contentOffset: .zero, contentScaleFactor: 1, resolution: size, commandBuffer: commands))
        context.clear(with: .blue)
        let source = context.sourceTexture
        let backdrop = context.backdrop
        let output = context.renderTargets.composited
        context.renderTargets.source = try XCTUnwrap(device.device.makeTexture(descriptor: .init(
            textureType: .type2D, pixelFormat: .rgba8Unorm, width: 1, height: 1,
            usage: [.renderTarget, .sampled])))

        XCTAssertFalse(context.applyBlendMode(applyMask: false))
        let failed = try XCTUnwrap(commands.encoders.last)
        XCTAssertTrue(failed.isCompleted, "A failed composition must end its encoder")
        XCTAssertTrue(commands.status == .ready, "Following work must be able to encode")
        XCTAssertTrue(context.backdrop === backdrop)
        XCTAssertTrue(context.renderTargets.composited === output)
        context.renderTargets.source = source
        // Clean up the real encoder when running against the failing implementation.
        guard failed.isCompleted else { failed.endEncoding(); return }

        context.clear(with: .green)
        XCTAssertTrue(try XCTUnwrap(commands.encoders.last).isCompleted)
        let done = expectation(description: "Following work completes")
        commands.addCompletedHandler { _ in done.fulfill() }
        XCTAssertNoThrow(try commands.commit())
        await fulfillment(of: [done], timeout: 10)
    }

    @MainActor
    func testExtendedColorPromotionPublishesOnlyAfterBothCopies() async throws {
        let device = try await makeScopedGraphicsDevice()
        let queue = try XCTUnwrap(device.renderQueue())
        for allowed in [0, 1] {
            let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(queue.makeCommandBuffer()))
            let context = try context(commands, rejectUploads: true, allowedAllocations: allowed)
            try clearWithoutUpload(context, color: .blue)
            let source = context.sourceTexture
            let backdrop = context.backdrop
            let composition = context.renderTargets.composited
            let temporary = context.renderTargets.temporary
            let msaa = try XCTUnwrap(context.renderTargets.multisampleColorTarget(for: source))
            let stencil = context.renderTargets.stencilBuffer
            let sourcePass = try XCTUnwrap(context.beginRenderPass(viewport: context.viewport,
                renderTarget: source, loadAction: .clear, clearColor: .red,
                useStencil: false, useMSAA: false))
            sourcePass.end()
            XCTAssertFalse(context.preserveExtendedColor())
            XCTAssertTrue(context.sourceTexture === source)
            XCTAssertTrue(context.backdrop === backdrop)
            XCTAssertTrue(context.renderTargets.composited === composition)
            XCTAssertTrue(context.renderTargets.temporary === temporary)
            XCTAssertTrue(context.renderTargets.renderTargetMSAA === msaa)
            XCTAssertTrue(context.renderTargets.stencilBuffer === stencil)
            XCTAssertEqual(context.colorFormat, .rgba8Unorm)
            XCTAssertTrue(commands.encoders.allSatisfy(\.isCompleted))
            XCTAssertTrue(commands.status == .ready)
            try clearWithoutUpload(context, color: .green)
            finish(commands)
            XCTAssertEqual(Array(try readGraphicsRGBA8(GraphicsDeviceFeatureMask.unwrappedTexture(context.backdrop), device: device).prefix(4)), [0,255,0,255])
            XCTAssertEqual(Array(try readGraphicsRGBA8(GraphicsDeviceFeatureMask.unwrappedTexture(source), device: device).prefix(4)), [255,0,0,255])
        }
    }

    @MainActor
    func testNormalizedColorFilterFailurePreservesExtendedInputs() async throws {
        let device = try await makeScopedGraphicsDevice()
        let queue = try XCTUnwrap(device.renderQueue())
        let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(queue.makeCommandBuffer()))
        let context = try failingUploadContext(commands, size: size, colorFormat: .rgba16Float)
        try clearWithoutUpload(context, color: .blue)
        let source = context.sourceTexture
        let backdrop = context.backdrop
        let initial = try XCTUnwrap(context.beginRenderPass(viewport: context.viewport,
            renderTarget: source, loadAction: .clear, clearColor: .red, useStencil: false, useMSAA: false))
        initial.end()
        var matrix = ColorMatrix(); matrix.a5 = 0.5
        XCTAssertFalse(context.applyColorMatrixFilter(matrix, options: [], normalized: true))
        XCTAssertTrue(context.sourceTexture === source)
        XCTAssertTrue(context.backdrop === backdrop)
        XCTAssertTrue(commands.encoders.allSatisfy(\.isCompleted))
        XCTAssertTrue(commands.status == .ready)
        finish(commands)
        XCTAssertEqual(Array(try readGraphicsRGBA8(GraphicsDeviceFeatureMask.unwrappedTexture(source), device: device).prefix(4)), [255,0,0,255])
        XCTAssertEqual(Array(try readGraphicsRGBA8(GraphicsDeviceFeatureMask.unwrappedTexture(backdrop), device: device).prefix(4)), [0,0,255,255])
    }

    @MainActor
    func testLinearBlurFailurePreservesSourceAcrossIntermediatePasses() async throws {
        try await withGraphicsTestDeviceContext { device in
            let queue = try XCTUnwrap(device.renderQueue())
            // Opaque input uses an sRGB view. Translucent input also encodes an input conversion.
            let cases: [(GraphicsContext.BlurOptions, Int)] = (0..<3).map { (.opaque, $0) }
                + (0..<4).map { ([], $0) }
            for (options, allowed) in cases {
                let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(queue.makeCommandBuffer()))
                let context = try context(commands, rejectUploads: true, allowedAllocations: allowed)
                let source = context.sourceTexture
                let backdrop = context.backdrop
                let output = context.renderTargets.composited
                let initial = try XCTUnwrap(context.beginRenderPass(viewport: context.viewport,
                    renderTarget: source, loadAction: .clear, clearColor: .red, useStencil: false, useMSAA: false))
                initial.end()
                context.applyFilter(filter: .blur(radius: 2, options: options),
                                    options: .linearColor, sourceDiscarded: false)
                let gpu = try XCTUnwrap(context.deviceResources.device as? RejectingUploadDevice)
                XCTAssertGreaterThan(gpu.rejectedUploads, 0)
                XCTAssertTrue(context.sourceTexture === source)
                XCTAssertTrue(context.backdrop === backdrop)
                XCTAssertTrue(context.renderTargets.composited === output)
                XCTAssertTrue(commands.encoders.allSatisfy(\.isCompleted))
                XCTAssertTrue(commands.status == .ready)
                finish(commands)
                let staging = try XCTUnwrap(device.makeCPUAccessible(texture: GraphicsDeviceFeatureMask.unwrappedTexture(source)))
                let pointer = try XCTUnwrap(staging.contents())
                XCTAssertEqual(Array(UnsafeRawBufferPointer(start: pointer, count: 4)), [255, 0, 0, 255])
            }
        }
    }

    @MainActor
    func testFailedBlurLeavesDestinationIntact() async throws {
        try await withGraphicsTestDeviceContext { device in
            let queue = try XCTUnwrap(device.renderQueue())
            let commands = try XCTUnwrap(queue.makeCommandBuffer())
            var drawing = try failingUploadContext(commands, size: size)
            let gpu = try XCTUnwrap(drawing.deviceResources.device as? RejectingUploadDevice)
            gpu.rejectsUploads = false
            drawing.clear(with: .green)
            let source = try XCTUnwrap(drawing.beginRenderPass(viewport: drawing.viewport,
                renderTarget: drawing.sourceTexture, loadAction: .clear, clearColor: .red,
                useStencil: false, useMSAA: false))
            source.end()
            drawing.addFilter(.blur(radius: 2))
            gpu.rejectNextBlurTexture = true
            drawing.drawSource(sourceBounds: drawing.viewport)
            drawing.finish()
            XCTAssertFalse(gpu.rejectNextBlurTexture)
            XCTAssertTrue(drawing.drawingBackend.renderFrame.hasInvalidResults)
            finish(commands)
            let target = GraphicsDeviceFeatureMask.unwrappedTexture(drawing.backdrop)
            let bytes = try readGraphicsRGBA8(target, device: device)
            XCTAssertEqual(bytes, Array(repeating: [UInt8(0), 255, 0, 255],
                                        count: target.width * target.height).flatMap { $0 })
        }
    }

    private let size = CGSize(width: 32, height: 24)

    private final class RejectingCompositionCommands: CommandBuffer {
        let base: any CommandBuffer
        private(set) var rejected = 0
        init(_ base: any CommandBuffer) { self.base = base }
        var commandQueue: any CommandQueue { base.commandQueue }
        var device: any GraphicsDevice { base.device }
        var status: CommandBufferStatus { base.status }
        func makeRenderCommandEncoder(descriptor: RenderPassDescriptor) -> (any RenderCommandEncoder)? {
            if descriptor.colorAttachments.first?.loadAction == .dontCare {
                rejected += 1
                return nil
            }
            return base.makeRenderCommandEncoder(descriptor: descriptor)
        }
        func makeComputeCommandEncoder() -> (any ComputeCommandEncoder)? { base.makeComputeCommandEncoder() }
        func makeCopyCommandEncoder() -> (any CopyCommandEncoder)? { base.makeCopyCommandEncoder() }
        func encodeWaitEvent(_ event: any GPUEvent) { base.encodeWaitEvent(event) }
        func encodeSignalEvent(_ event: any GPUEvent) { base.encodeSignalEvent(event) }
        func encodeWaitSemaphore(_ semaphore: any GPUSemaphore, value: UInt64) {
            base.encodeWaitSemaphore(semaphore, value: value)
        }
        func encodeSignalSemaphore(_ semaphore: any GPUSemaphore, value: UInt64) {
            base.encodeSignalSemaphore(semaphore, value: value)
        }
        func addCompletedHandler(_ handler: @escaping @Sendable (CommandBuffer) -> Void) { base.addCompletedHandler(handler) }
        func addCompletedHandler(_ handler: @escaping @Sendable (CommandBuffer, CommandBufferError?) -> Void) {
            base.addCompletedHandler(handler)
        }
        func commit() throws(CommandBufferError) { try base.commit() }
    }

    // Setup and recovery must not consume the allocations reserved for the
    // operation under test. An ordinary clear now uploads a queued fill too.
    private func clearWithoutUpload(_ context: GraphicsContext, color: BackendColor) throws {
        let pass = try XCTUnwrap(context.beginRenderPass(
            viewport: context.viewport, renderTarget: context.renderTargets.backdrop,
            loadAction: .clear, clearColor: color, useStencil: false, useMSAA: false))
        pass.end()
    }

    private func finish(_ commands: any CommandBuffer) {
        let done = expectation(description: "GPU completion after failure")
        commands.addCompletedHandler { _ in done.fulfill() }
        XCTAssertNoThrow(try commands.commit())
        wait(for: [done], timeout: 10)
    }

    private func context(_ commands: any CommandBuffer, rejectUploads: Bool = false, allowedAllocations: Int = 0) throws -> GraphicsContext {
        if rejectUploads {
            return try failingUploadContext(commands, size: size, allowedAllocations: allowedAllocations)
        }
        return try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
            viewport: CGRect(origin: .zero, size: size), contentOffset: .zero,
            contentScaleFactor: 1, resolution: size, commandBuffer: commands))
    }

    private func failingUploadContext(_ commands: any CommandBuffer, size: CGSize,
                                      allowedAllocations: Int = 0,
                                      colorFormat: PixelFormat = .rgba8Unorm) throws -> GraphicsContext {
        let rejecting = RejectingUploadDevice(base: commands.device, allowedAllocations: allowedAllocations)
        let receiver = RenderPassCountingCommandBuffer(rejecting.wrapping(commands))
        receiver.deviceOverride = rejecting
        // Inject draw-upload failures after the Device's immutable index storage
        // is ready; this fixture does not simulate fatal Device initialization.
        let immutableResources = try XCTUnwrap(RenderDeviceResources.sharedInstance(commandQueue: receiver.commandQueue))
        defer { withExtendedLifetime(immutableResources) {} }
        let frame = RBRenderFrame(device: immutableResources.renderDevice,
                                  commandBuffer: receiver)
        rejecting.rejectsUploads = true
        return try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
            viewport: CGRect(origin: .zero, size: size), contentOffset: .zero,
            contentScaleFactor: 1, resolution: size, commandBuffer: receiver,
            renderFrame: frame, colorFormat: colorFormat))
    }

    @MainActor
    func testCoverageFailureStopsDestructiveCompositionAndEndsEncoder() async throws {
        let device = try await makeScopedGraphicsDevice()
        let queue = try XCTUnwrap(device.renderQueue())
        let path = Path(CGRect(x: 4, y: 4, width: 8, height: 8))
        let coverage: [GraphicsContext.SourceCoverage] = [.viewport, .fill(path, FillStyle()),
            .stroke(path, StrokeStyle(lineWidth: 2), antialiased: true)]
        for mode in [GraphicsContext.BlendMode.copy, .clear, .sourceIn, .sourceOut, .destinationIn, .destinationAtop] {
            for coverage in coverage {
                let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(queue.makeCommandBuffer()))
                var context = try context(commands, rejectUploads: true)
                context.blendMode = mode
                let backdrop = context.backdrop
                let source = context.sourceTexture
                context.drawSource(coverage: coverage)
                XCTAssertTrue(context.backdrop === backdrop)
                XCTAssertTrue(context.sourceTexture === source)
                XCTAssertEqual(commands.encoders.count, 1)
                XCTAssertTrue(commands.encoders.allSatisfy(\.isCompleted))
                XCTAssertTrue(commands.status == .ready)
                context.clear(with: .green)
                finish(commands)
            }
        }
    }

    @MainActor
    func testFailedSampledShadowDoesNotPublishContentBounds() async throws {
        let device = try await makeScopedGraphicsDevice()
        let queue = try XCTUnwrap(device.renderQueue())
        let ellipse = Path(ellipseIn: CGRect(x: 6, y: 6, width: 18, height: 10))
        for opacity in [1.0, 0.5] {
            let commands = try XCTUnwrap(queue.makeCommandBuffer())
            var drawing = try failingUploadContext(commands, size: size)
            let gpu = try XCTUnwrap(drawing.deviceResources.device as? RejectingUploadDevice)
            drawing.opacity = opacity
            drawing.addFilter(.shadow(color: .black, radius: 2, x: 1))
            drawing.fill(ellipse, with: .color(.red))
            XCTAssertGreaterThan(gpu.rejectedUploads, 0)
            XCTAssertTrue(drawing.contentBoundsState.bounds.isNull)
            XCTAssertTrue(drawing.contentBoundsState.compositableBounds.isNull)
            XCTAssertFalse(drawing.contentBoundsState.hasCompositableContent)
            finish(commands)
        }
    }

    @MainActor
    func testSampledShadowRetainsOnlyWrittenInkWhenForegroundFails() async throws {
        let device = try await makeScopedGraphicsDevice()
        let queue = try XCTUnwrap(device.renderQueue())
        let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(queue.makeCommandBuffer()))
        var drawing = try context(commands)
        try clearWithoutUpload(drawing, color: .clear)
        let backdrop = drawing.renderTargets.backdrop
        var writes = 0
        commands.onDidEndRenderEncoding = { _, descriptor in
            if descriptor.colorAttachments.first?.renderTarget === backdrop {
                writes += 1
                commands.rejectNextRenderEncoder = true
            }
        }
        let ellipse = CGRect(x: 4, y: 8, width: 10, height: 6)
        drawing.addFilter(.shadow(color: .black, radius: 2, x: 14))
        drawing.fill(Path(ellipseIn: ellipse), with: .color(.red))
        commands.onDidEndRenderEncoding = nil
        XCTAssertEqual(writes, 1)
        XCTAssertFalse(commands.rejectNextRenderEncoder)
        XCTAssertTrue(commands.encoders.allSatisfy(\.isCompleted))
        let bounds = drawing.contentBoundsState.bounds
        XCTAssertTrue(drawing.contentBoundsState.hasCompositableContent)
        XCTAssertEqual(drawing.contentBoundsState.compositableBounds, bounds)
        XCTAssertFalse(bounds.contains(CGPoint(x: 9, y: 11)))
        XCTAssertTrue(bounds.contains(CGPoint(x: 23, y: 11)))
        finish(commands)
        let pixels = try readGraphicsRGBA8(backdrop, device: device)
        XCTAssertEqual(pixels[(11 * Int(size.width) + 9) * 4 + 3], 0)
        XCTAssertGreaterThan(pixels[(11 * Int(size.width) + 23) * 4 + 3], 0)
    }

    @MainActor
    func testFailedPreparedFillDoesNotPublishContentBounds() async throws {
        let device = try await makeScopedGraphicsDevice()
        let queue = try XCTUnwrap(device.renderQueue())
        for extended in [false, true] {
            let rejecting = RejectingUploadDevice(base: device.device)
            let commands = try XCTUnwrap(rejecting.wrapping(queue).makeCommandBuffer())
            let context = try context(commands)
            try clearWithoutUpload(context, color: .blue)
            let target = context.backdrop
            let color: VUI.Color = extended ? .init(.sRGBLinear, red: 2, green: 0, blue: 0) : .red
            rejecting.rejectsUploads = !extended
            // Reject the HDR target only once. A replay would succeed and paint red.
            rejecting.rejectNextExtendedTarget = extended
            context.fill(Path(CGRect(x: 4, y: 4, width: 16, height: 16)), with: .color(color))
            if extended { XCTAssertFalse(rejecting.rejectNextExtendedTarget) }
            else { XCTAssertGreaterThan(rejecting.rejectedUploads, 0) }
            XCTAssertTrue(context.backdrop === target)
            XCTAssertTrue(context.contentBoundsState.bounds.isNull)
            XCTAssertTrue(context.contentBoundsState.compositableBounds.isNull)
            XCTAssertFalse(context.contentBoundsState.hasCompositableContent)
            finish(commands)
            let pixels = try readGraphicsRGBA8(GraphicsDeviceFeatureMask.unwrappedTexture(target), device: device)
            XCTAssertEqual(pixels, Array(repeating: [UInt8(0), 0, 255, 255],
                                         count: target.width * target.height).flatMap { $0 })
        }
    }

    @MainActor
    func testLayerCompositionAndPreparedFillPublishOnlyEncodedBounds() async throws {
        let device = try await makeScopedGraphicsDevice()
        let queue = try XCTUnwrap(device.renderQueue())
        let rect = CGRect(x: 4, y: 4, width: 16, height: 16)
        let red = GraphicsContext.Shading.color(.sRGB, red: 1, green: 0, blue: 0)
        for layered in [false, true] {
            for reject in [true, false] {
                let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(queue.makeCommandBuffer()))
                let root = try context(commands)
                try clearWithoutUpload(root, color: .blue)
                if layered {
                    let source = root.renderTargets.source
                    var copied = false
                    commands.onDidEndRenderEncoding = { _, descriptor in
                        if descriptor.colorAttachments.first?.renderTarget === source {
                            copied = true
                            commands.rejectNextRenderEncoder = reject
                        }
                    }
                    root.drawLayer(in: rect) { child, size in
                        child.fill(Path(CGRect(origin: .zero, size: size)), with: red)
                    }
                    commands.onDidEndRenderEncoding = nil
                    XCTAssertTrue(copied)
                } else {
                    commands.rejectNextRenderEncoder = reject
                    root.fill(Path(rect), with: red)
                }
                root.finish()
                XCTAssertFalse(commands.rejectNextRenderEncoder)
                XCTAssertFalse(root.drawingBackend.renderFrame.hasInvalidResults)
                XCTAssertEqual(root.contentBoundsState.bounds, reject ? .null : rect)
                XCTAssertEqual(root.contentBoundsState.compositableBounds, reject ? .null : rect)
                XCTAssertEqual(root.contentBoundsState.hasCompositableContent, !reject)
                finish(commands)
                let pixels = try readGraphicsRGBA8(root.backdrop, device: device)
                var expected: [UInt8] = []
                for y in 0..<Int(size.height) {
                    for x in 0..<Int(size.width) {
                        let inside = rect.contains(CGPoint(x: CGFloat(x) + 0.5, y: CGFloat(y) + 0.5))
                        expected += inside && !reject ? [255, 0, 0, 255] : [0, 0, 255, 255]
                    }
                }
                XCTAssertEqual(pixels, expected)
            }
        }
    }

    @MainActor
    func testFailedLayerUploadAndFilterKeepParentPixels() async throws {
        try await withGraphicsTestDeviceContext { device in
            let queue = try XCTUnwrap(device.renderQueue())
            enum Failure: CaseIterable {
                case solid, path, gradient, stroke, image, blur, promotion, child, expanded
                case primitiveShadow, fadedShadow, imageShadow, pipeline, depth
            }
            for failure in Failure.allCases {
                let gpu = RejectingUploadDevice(base: device.device)
                let commands = try XCTUnwrap(gpu.wrapping(queue).makeCommandBuffer())
                var root = try context(commands)
                try clearWithoutUpload(root, color: .blue)
                let backdrop = root.backdrop
                root.blendMode = .copy
                try root.rasterizeLayer(in: root.viewport) { layer, _ in
                    layer.drawingBackend.copiesLayerContents = true
                    switch failure {
                    case .pipeline: gpu.rejectNextPipeline = true
                    case .depth: gpu.rejectNextDepth = true
                    case .child, .expanded:
                        gpu.rejectNextLayerTarget = true
                    case .promotion:
                        gpu.rejectNextExtendedTarget = true
                    case .primitiveShadow, .fadedShadow, .imageShadow:
                        gpu.rejectNextBlurTexture = true
                        if failure == .fadedShadow { layer.opacity = 0.5 }
                        layer.addFilter(.shadow(color: .black, radius: 2, x: 1))
                    case .blur:
                        gpu.rejectNextBlurTexture = true
                        layer.addFilter(.blur(radius: 2))
                    default:
                        let frame = layer.drawingBackend.renderFrame
                        let length = frame.device.sharedBufferCapacity
                        _ = try XCTUnwrap(frame.allocateBufferRegion(length: length, alignment: 4))
                        _ = try XCTUnwrap(frame.allocateTransportBufferRegion(length: length, alignment: 4))
                        gpu.rejectsUploads = true
                    }
                    let rect = layer.viewport.insetBy(dx: 8, dy: 8)
                    switch failure {
                    case .child:
                        layer.rasterizeLayer(in: layer.viewport) { _, _ in XCTFail("Unavailable child") }
                    case .expanded:
                        layer.addFilter(.shadow(color: .red, radius: 0, x: -40, options: .shadowOnly))
                        XCTAssertTrue(layer.drawWithExtendedFilterInput(
                            bounds: CGRect(x: 48, y: 4, width: 8, height: 8)) { _ in
                            XCTFail("Unavailable expanded input")
                        })
                    case .promotion:
                        layer.addFilter(.brightness(0.125))
                        layer.fill(Path(rect), with: .color(.white))
                    case .solid, .blur:
                        layer.fill(Path(rect), with: .color(.white))
                    case .path:
                        var path = Path()
                        path.move(to: rect.origin)
                        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
                        path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
                        path.closeSubpath()
                        layer.fill(path, with: .color(.white))
                    case .gradient, .pipeline, .depth:
                        layer.fill(Path(rect), with: .linearGradient(
                            Gradient(colors: [.red, .blue]), startPoint: rect.origin,
                            endPoint: CGPoint(x: rect.maxX, y: rect.minY)))
                    case .stroke:
                        layer.stroke(Path(rect), with: .color(.white), lineWidth: 3)
                    case .primitiveShadow, .fadedShadow:
                        layer.fill(Path(ellipseIn: rect), with: .color(.red))
                    case .image, .imageShadow:
                        let image = VUI.Image(decorative: backdrop, scale: 1, orientation: .up)
                        layer.draw(image.interpolation(.low), in: rect)
                    }
                    layer.finish()
                    switch failure {
                    case .pipeline: XCTAssertFalse(gpu.rejectNextPipeline)
                    case .depth: XCTAssertFalse(gpu.rejectNextDepth)
                    case .child, .expanded: XCTAssertFalse(gpu.rejectNextLayerTarget)
                    case .promotion: XCTAssertFalse(gpu.rejectNextExtendedTarget)
                    case .blur, .primitiveShadow, .fadedShadow, .imageShadow:
                        XCTAssertFalse(gpu.rejectNextBlurTexture, "\(failure)")
                    default: XCTAssertGreaterThan(gpu.rejectedUploads, 0, "\(failure)")
                    }
                    gpu.rejectsUploads = false
                }
                XCTAssertTrue(root.backdrop === backdrop, "\(failure)")
                XCTAssertFalse(root.contentBoundsState.hasFilterInput, "\(failure)")
                // Invalid frame diagnostics remain sticky. The next target
                // has its own paint outcome and must still be writable.
                root.blendMode = .normal
                root.rasterizeLayer(in: root.viewport) { next, _ in
                    next.fill(Path(next.viewport.insetBy(dx: 8, dy: 8)), with: .color(.white))
                }
                XCTAssertTrue(root.contentBoundsState.hasCompositableContent, "\(failure)")
                finish(commands)
                let texture = GraphicsDeviceFeatureMask.unwrappedTexture(root.backdrop)
                let bytes = try readGraphicsRGBA8(texture, device: device)
                XCTAssertEqual(Array(bytes.prefix(4)), [0, 0, 255, 255], "\(failure)")
                let center = (texture.height / 2 * texture.width + texture.width / 2) * 4
                XCTAssertEqual(Array(bytes[center..<(center + 4)]), [255, 255, 255, 255], "\(failure)")
            }
        }
    }

    @MainActor
    func testRejectedPrimitivePaintDoesNotRetryWithStencilCoverage() async throws {
        try await withGraphicsTestDeviceContext { device in
            let queue = try XCTUnwrap(device.renderQueue())
            enum Paint: CaseIterable {
                case ellipse, image, tiled, gradientBinding, threshold, thresholdAttachment
            }
            for paint in Paint.allCases {
                // Keep the initial clear from preallocating an optional layer
                // when this case needs to reject the required allocation.
                let gpu = RejectingUploadDevice(base: device.device,
                    transientAttachments: paint != .thresholdAttachment)
                let commands = try XCTUnwrap(gpu.wrapping(queue).makeCommandBuffer())
                var root = try context(commands)
                try clearWithoutUpload(root, color: .blue)
                let backdrop = root.backdrop
                let source = VUI.Image(decorative: backdrop, scale: 1, orientation: .up).interpolation(.low)
                root.blendMode = .copy
                root.rasterizeLayer(in: root.viewport) { layer, _ in
                    layer.drawingBackend.copiesLayerContents = true
                    let rect = layer.viewport.insetBy(dx: 4, dy: 4)
                    gpu.rejectNextPipeline = paint != .gradientBinding && paint != .thresholdAttachment
                    gpu.rejectNextLayerAttachment = paint == .thresholdAttachment
                    gpu.rejectNextBinding = paint == .gradientBinding
                    switch paint {
                    case .ellipse:
                        layer.fill(Path(ellipseIn: rect), with: .color(.white))
                    case .image:
                        layer.draw(source, in: rect)
                    case .tiled:
                        layer.fill(Path(rect), with: .tiledImage(source))
                    case .threshold, .thresholdAttachment:
                        layer.addFilter(.alphaThreshold(min: 0.5, color: .green))
                        layer.fill(Path(rect), with: .color(.white), style: .init(antialiased: false))
                    case .gradientBinding:
                        layer.fill(Path(rect), with: .linearGradient(
                            Gradient(colors: [.red, .blue]), startPoint: rect.origin,
                            endPoint: CGPoint(x: rect.maxX, y: rect.minY)))
                    }
                    layer.finish()
                    XCTAssertFalse(gpu.rejectNextLayerAttachment, "\(paint)")
                    XCTAssertFalse(gpu.rejectNextPipeline, "\(paint)")
                    XCTAssertFalse(gpu.rejectNextBinding, "\(paint)")
                }
                XCTAssertFalse(root.contentBoundsState.hasFilterInput, "\(paint)")
                finish(commands)
                let texture = GraphicsDeviceFeatureMask.unwrappedTexture(root.backdrop)
                let pixels = try readGraphicsRGBA8(texture, device: device)
                XCTAssertEqual(Array(pixels.prefix(4)), [0, 0, 255, 255], "\(paint)")
                let center = (texture.height / 2 * texture.width + texture.width / 2) * 4
                XCTAssertEqual(Array(pixels[center..<(center + 4)]), [0, 0, 255, 255], "\(paint)")
            }
        }
    }

    private func constantShader() throws -> VUI.Shader {
        let url = Bundle.module.bundleURL
        let bundle = try XCTUnwrap(Bundle(url: url.deletingLastPathComponent()
            .appendingPathComponent(url.lastPathComponent.replacingOccurrences(of: "VUITests", with: "VUI"))))
        let library = ShaderLibrary(url: try XCTUnwrap(bundle.url(forResource: "custom_filter_dither.frag",
            withExtension: "spv", subdirectory: "SPIRV")))
        return Shader(function: ShaderFunction(library: library, name: "custom_filter_dither"),
                            arguments: [.float4(0.375, 0.375, 0.375, 0.75)])
    }

    @MainActor
    func testShaderLayerRetainsItsInputAndDisabledEffectDrawsOnce() async throws {
        let shader = try constantShader()
        try await withGraphicsTestDeviceContext { device in
            let queue = try XCTUnwrap(device.renderQueue())
            var reference: [UInt8]?
            for mode in ["direct", "recorded", "disabled"] {
                let commands = try XCTUnwrap(queue.makeCommandBuffer())
                let root = try context(commands)
                try clearWithoutUpload(root, color: .blue)
                let bounds = root.viewport
                var effect = shader.resolvePaint(in: root.environment)
                if mode == "disabled" { effect.rbShader = nil }
                var draws = 0
                func content(_ layer: GraphicsContext) {
                    draws += 1
                    layer.fill(Path(bounds.insetBy(dx: 4, dy: 4)), with: .color(.white))
                }
                if mode == "recorded" {
                    let source = root.recordingContext(size: bounds.size)
                    content(source)
                    let list = root.recordingContext(size: bounds.size)
                    let command = source.recording!.moveContents()
                    list.record(bounds: bounds, .shaderLayer(command, effect, bounds))
                    list.recording!.moveContents().draw(in: root)
                } else {
                    root.drawCustomShaderLayer(effect, frame: bounds, content: content)
                }
                root.finish()
                XCTAssertEqual(draws, 1)
                XCTAssertTrue(root.contentBoundsState.hasFilterInput)
                finish(commands)
                let bytes = try readGraphicsRGBA8(root.backdrop, device: device)
                let center = (root.backdrop.height / 2 * root.backdrop.width + root.backdrop.width / 2) * 4
                if mode == "disabled" {
                    XCTAssertEqual(Array(bytes.prefix(4)), [0, 0, 255, 255])
                    XCTAssertEqual(Array(bytes[center..<(center + 4)]), [255, 255, 255, 255])
                } else if let reference {
                    XCTAssertTrue(bytes == reference)
                } else {
                    XCTAssertNotEqual(Array(bytes.prefix(4)), [0, 0, 255, 255])
                    XCTAssertEqual(Array(bytes.prefix(4)), Array(bytes[center..<(center + 4)]))
                    reference = bytes
                }
            }
        }
    }

    @MainActor
    func testRejectedClipRebuildDoesNotRetryFillOrStroke() async throws {
        let shader = try constantShader()
        try await withGraphicsTestDeviceContext { device in
            let queue = try XCTUnwrap(device.renderQueue())
            enum Paint: CaseIterable {
                case imageLine, shaderLine, imageFill, colorFill
            }
            for paint in Paint.allCases {
                let gpu = RejectingUploadDevice(base: device.device)
                let commands = try XCTUnwrap(gpu.wrapping(queue).makeCommandBuffer())
                var root = try context(commands)
                try clearWithoutUpload(root, color: .blue)
                let image = VUI.Image(decorative: root.backdrop, scale: 1, orientation: .up).interpolation(.low)
                root.blendMode = .copy
                root.rasterizeLayer(in: root.viewport) { layer, _ in
                    layer.drawingBackend.copiesLayerContents = true
                    layer.clip(to: Path(ellipseIn: CGRect(x: 1, y: 1, width: 16, height: 16)))
                    if paint == .imageFill || paint == .colorFill {
                        layer.blendMode = .copy
                        layer.clip(to: Path(CGRect(x: 6, y: 5, width: 14, height: 12)))
                        gpu.rejectNextScalarMask = true
                        let shading: GraphicsContext.Shading = paint == .imageFill
                            ? .tiledImage(image) : .color(.white)
                        layer.fill(Path(layer.viewport), with: shading)
                    } else {
                        var line = Path()
                        line.move(to: CGPoint(x: 4, y: 12))
                        line.addLine(to: CGPoint(x: 28, y: 12))
                        gpu.rejectNextBlurTexture = true
                        layer.stroke(line, with: paint == .imageLine ? .tiledImage(image) : .shader(shader),
                                     style: StrokeStyle(lineWidth: 4), isAntialiased: false)
                    }
                    layer.finish()
                    XCTAssertFalse(gpu.rejectNextBlurTexture || gpu.rejectNextScalarMask, "\(paint)")
                    XCTAssertFalse(layer.contentBoundsState.hasFilterInput, "\(paint)")
                }
                XCTAssertFalse(root.contentBoundsState.hasFilterInput, "\(paint)")
                finish(commands)
                let texture = GraphicsDeviceFeatureMask.unwrappedTexture(root.backdrop)
                let pixels = try readGraphicsRGBA8(texture, device: device)
                let changed = stride(from: 0, to: pixels.count, by: 4).filter {
                    Array(pixels[$0..<($0 + 4)]) != [0, 0, 255, 255]
                }
                XCTAssertEqual(changed.count, 0, "\(paint)")
            }
        }
    }

    @MainActor
    func testRejectedCustomDrawStopsBeforeStencilRetryAndLayerCopy() async throws {
        let shader = try constantShader()
        try await withGraphicsTestDeviceContext { device in
            let queue = try XCTUnwrap(device.renderQueue())
            enum Failure: CaseIterable {
                case fillBinding, strokeBinding, taskBinding, pipeline, depth, clipMask
                case layerTarget, layerInput, layerBinding
            }
            for failure in Failure.allCases {
                let gpu = RejectingUploadDevice(base: device.device)
                let commands = try XCTUnwrap(gpu.wrapping(queue).makeCommandBuffer())
                var root = try context(commands)
                try clearWithoutUpload(root, color: .blue)
                root.blendMode = .copy
                root.rasterizeLayer(in: root.viewport) { layer, _ in
                    layer.drawingBackend.copiesLayerContents = failure != .taskBinding
                    switch failure {
                    case .layerTarget, .layerInput, .layerBinding:
                        let bounds = layer.viewport
                        let source = layer.recordingContext(size: bounds.size)
                        var path = Path()
                        path.move(to: CGPoint(x: 4, y: 4))
                        path.addQuadCurve(to: CGPoint(x: 21, y: 22),
                                          control: CGPoint(x: 26, y: 4))
                        path.addLine(to: CGPoint(x: 4, y: 22))
                        path.closeSubpath()
                        source.fill(path, with: .color(.white))
                        let command = layer.recordingContext(size: bounds.size)
                        let contents = source.recording!.moveContents()
                        var filter = shader
                        filter.dithersColor = failure == .layerBinding
                        let effect = filter.resolvePaint(in: layer.environment)
                        command.record(bounds: bounds, .shaderLayer(contents, effect, bounds))
                        gpu.rejectNextLayerTarget = failure == .layerTarget
                        gpu.rejectNextGeometryBinding = failure == .layerInput
                        gpu.rejectNextShaderBinding = failure == .layerBinding
                        command.recording!.moveContents().draw(in: layer)
                        layer.finish()
                        XCTAssertFalse(gpu.rejectNextLayerTarget || gpu.rejectNextGeometryBinding ||
                                       gpu.rejectNextShaderBinding, "\(failure)")
                        XCTAssertFalse(layer.contentBoundsState.hasFilterInput, "\(failure)")
                        return
                    case .clipMask:
                        layer.clip(to: Path(ellipseIn: CGRect(x: 1, y: 1, width: 16, height: 16)))
                        gpu.rejectNextScalarMask = true
                    case .pipeline: gpu.rejectNextPipeline = true
                    case .depth: gpu.rejectNextDepth = true
                    default: gpu.rejectNextBinding = true
                    }
                    if failure == .strokeBinding {
                        var path = Path()
                        path.move(to: CGPoint(x: 4, y: 12))
                        path.addLine(to: CGPoint(x: 28, y: 12))
                        layer.stroke(path, with: .shader(shader), style: StrokeStyle(lineWidth: 4),
                                     isAntialiased: false)
                    } else {
                        layer.fill(Path(layer.viewport.insetBy(dx: 4, dy: 4)), with: .shader(shader))
                    }
                    layer.finish()
                    XCTAssertFalse(gpu.rejectNextScalarMask || gpu.rejectNextBinding ||
                                   gpu.rejectNextPipeline || gpu.rejectNextDepth,
                                   "\(failure)")
                    XCTAssertFalse(layer.contentBoundsState.hasFilterInput)
                }
                XCTAssertFalse(root.contentBoundsState.hasFilterInput)
                finish(commands)
                let texture = GraphicsDeviceFeatureMask.unwrappedTexture(root.backdrop)
                let pixels = try readGraphicsRGBA8(texture, device: device)
                let changed = stride(from: 0, to: pixels.count, by: 4).filter {
                    Array(pixels[$0..<($0 + 4)]) != [0, 0, 255, 255]
                }
                XCTAssertEqual(changed.count, 0, "\(failure)")
            }
        }
    }

    @MainActor
    func testRejectedCoverageDoesNotRetryOrCompositeTheClearedSource() async throws {
        let url = Bundle.module.bundleURL
        let bundle = try XCTUnwrap(Bundle(url: url.deletingLastPathComponent()
            .appendingPathComponent(url.lastPathComponent.replacingOccurrences(of: "VUITests", with: "VUI"))))
        let library = ShaderLibrary(url: try XCTUnwrap(bundle.url(forResource: "custom_position_color.frag",
            withExtension: "spv", subdirectory: "SPIRV")))
        let shader = Shader(function: ShaderFunction(library: library, name: "custom_position_color"),
                            arguments: [])
        try await withGraphicsTestDeviceContext { device in
            let queue = try XCTUnwrap(device.renderQueue())
            enum Failure: CaseIterable {
                case pathMask, maskDepth, shadowPath, rounded, zero, ellipse, inverseLayer, backdropMask
            }
            for failure in Failure.allCases {
                let gpu = RejectingUploadDevice(base: device.device)
                let commands = try XCTUnwrap(gpu.wrapping(queue).makeCommandBuffer())
                var root = try context(commands)
                try clearWithoutUpload(root, color: .blue)
                root.blendMode = .copy
                root.rasterizeLayer(in: root.viewport) { layer, _ in
                    layer.drawingBackend.copiesLayerContents = true
                    switch failure {
                    case .pathMask, .maskDepth, .shadowPath, .inverseLayer:
                        var path = Path()
                        path.move(to: CGPoint(x: 4, y: 4))
                        path.addQuadCurve(to: CGPoint(x: 21, y: 22), control: CGPoint(x: 26, y: 4))
                        path.addLine(to: CGPoint(x: 4, y: 22))
                        path.closeSubpath()
                        if failure == .shadowPath {
                            layer.addFilter(.shadow(radius: 1))
                        }
                        gpu.rejectNextGeometryBinding = failure != .maskDepth
                        gpu.rejectNextDepth = failure == .maskDepth
                        if failure == .inverseLayer {
                            layer.clipToLayer(options: .inverse) { mask in
                                mask.fill(path, with: .color(.white))
                            }
                            layer.fill(Path(layer.viewport), with: .color(.white))
                        } else {
                            layer.fill(path, with: .color(.white))
                        }
                    case .backdropMask:
                        gpu.rejectNextBlurTexture = true
                        layer.fill(Path(ellipseIn: layer.viewport.insetBy(dx: 4, dy: 4)),
                                   with: .backdrop)
                        XCTAssertFalse(gpu.rejectNextBlurTexture)
                    case .ellipse:
                        layer.addFilter(.colorShader(shader))
                        gpu.rejectNextLayerTarget = true
                        layer.fill(Path(ellipseIn: layer.viewport.insetBy(dx: 4, dy: 4)),
                                   with: .color(.white), style: .init(antialiased: false))
                    case .rounded, .zero:
                        // A reset mask keeps the immediate stencil receiver active.
                        layer.maskTexture = layer.deviceResources.defaultMaskTexture
                        let rect = layer.viewport.insetBy(dx: 4, dy: 4)
                        gpu.rejectNextPipeline = true
                        layer.fill(Path(roundedRect: rect, cornerRadius: 3, style: .circular),
                                   with: .color(failure == .zero ? .clear : .white))
                    }
                    layer.finish()
                    XCTAssertFalse(gpu.rejectNextGeometryBinding || gpu.rejectNextPipeline ||
                                   gpu.rejectNextLayerTarget || gpu.rejectNextDepth,
                                   "\(failure)")
                    XCTAssertFalse(layer.contentBoundsState.hasFilterInput)
                }
                XCTAssertFalse(root.contentBoundsState.hasFilterInput)
                finish(commands)
                let texture = GraphicsDeviceFeatureMask.unwrappedTexture(root.backdrop)
                let pixels = try readGraphicsRGBA8(texture, device: device)
                let changed = stride(from: 0, to: pixels.count, by: 4).filter {
                    Array(pixels[$0..<($0 + 4)]) != [0, 0, 255, 255]
                }
                XCTAssertEqual(changed.count, 0, "\(failure)")
            }
        }
    }

    @MainActor
    func testRejectedShadowPathPassRestoresForegroundInsteadOfPublishingTheGroup() async throws {
        try await withGraphicsTestDeviceContext { device in
            let queue = try XCTUnwrap(device.renderQueue())
            let gpu = RejectingUploadDevice(base: device.device)
            let commands = try XCTUnwrap(gpu.wrapping(queue).makeCommandBuffer())
            let context = try context(commands)
            let backend = context.drawingBackend
            let coordinates = context.drawingCoordinates
            let viewport = context.viewport
            let foreground = context.sourceTexture
            let background = context.backdrop
            let pass = try XCTUnwrap(context.beginRenderPass(
                viewport: viewport, renderTarget: foreground, loadAction: .clear, clearColor: .blue,
                useStencil: false, useMSAA: false))
            pass.end()
            var path = Path()
            path.move(to: CGPoint(x: 4, y: 4))
            path.addQuadCurve(to: CGPoint(x: 21, y: 22), control: CGPoint(x: 26, y: 4))
            path.addLine(to: CGPoint(x: 4, y: 22))
            path.closeSubpath()
            let source = RenderBackend.PathSource(coverage: .init(path: path, style: .init()),
                color: RecordedColor(Color.white.resolve(in: context.environment)))
            let receiver = RenderBackend.StyleRasterReceiver(coordinates: coordinates,
                size: SIMD2(foreground.width, foreground.height))
            XCTAssertTrue(backend.makeShadowSource(
                .image(frame: viewport, textureFrame: viewport, inverted: false),
                coordinates: coordinates))
            gpu.rejectNextGeometryBinding = true
            let encoded = backend.composeShadowGroup(blendMode: .normal, shadowAbove: false,
                coordinates: coordinates, pathSource: source, rasterReceiver: receiver)
            backend.finish()
            XCTAssertFalse(gpu.rejectNextGeometryBinding)
            XCTAssertFalse(encoded)
            XCTAssertTrue(context.sourceTexture === foreground)
            XCTAssertTrue(context.backdrop === background)
            finish(commands)
            let texture = GraphicsDeviceFeatureMask.unwrappedTexture(context.sourceTexture)
            let pixels = try readGraphicsRGBA8(texture, device: device)
            XCTAssertEqual(Array(pixels.prefix(4)), [0, 0, 255, 255])
        }
    }

    @MainActor
    func testRejectedSmoothStrokeDoesNotRetryOrCopyItsLayerClear() async throws {
        try await withGraphicsTestDeviceContext { device in
            let queue = try XCTUnwrap(device.renderQueue())
            let gpu = RejectingUploadDevice(base: device.device)
            let commands = try XCTUnwrap(gpu.wrapping(queue).makeCommandBuffer())
            var root = try context(commands)
            try clearWithoutUpload(root, color: .blue)
            root.blendMode = .copy
            var path = Path()
            path.move(to: CGPoint(x: 4, y: 16))
            path.addLine(to: CGPoint(x: 16, y: 4))
            path.addLine(to: CGPoint(x: 28, y: 16))
            let style = StrokeStyle(lineWidth: 4, lineCap: .round)

            root.rasterizeLayer(in: root.viewport) { layer, _ in
                layer.drawingBackend.copiesLayerContents = true
                gpu.rejectNextScalarMask = true
                layer.stroke(path, with: .color(.white), style: style, isAntialiased: true)
                layer.finish()
                XCTAssertFalse(gpu.rejectNextScalarMask)
                XCTAssertFalse(layer.contentBoundsState.hasFilterInput)
            }
            XCTAssertFalse(root.contentBoundsState.hasFilterInput)
            finish(commands)
            let texture = GraphicsDeviceFeatureMask.unwrappedTexture(root.backdrop)
            let pixels = try readGraphicsRGBA8(texture, device: device)
            let changed = stride(from: 0, to: pixels.count, by: 4).filter {
                Array(pixels[$0..<($0 + 4)]) != [0, 0, 255, 255]
            }
            XCTAssertEqual(changed.count, 0)
        }
    }

    @MainActor
    func testRejectedPathAndStrokeBindingsLeaveTheBackdropIntact() async throws {
        try await withGraphicsTestDeviceContext { device in
            let queue = try XCTUnwrap(device.renderQueue())
            let gpu = RejectingUploadDevice(base: device.device)
            let commands = try XCTUnwrap(gpu.wrapping(queue).makeCommandBuffer())
            let context = try context(commands)
            try clearWithoutUpload(context, color: .blue)
            var path = Path()
            path.move(to: CGPoint(x: 4, y: 4))
            path.addQuadCurve(to: CGPoint(x: 21, y: 22), control: CGPoint(x: 26, y: 4))
            path.addLine(to: CGPoint(x: 4, y: 22))
            path.closeSubpath()

            for stroke in [false, true] {
                gpu.rejectNextGeometryBinding = true
                if stroke {
                    context.stroke(path, with: .color(.white), lineWidth: 3)
                } else {
                    context.fill(path, with: .color(.white))
                }
                context.finish()
                XCTAssertFalse(gpu.rejectNextGeometryBinding, "stroke \(stroke)")
                XCTAssertTrue(context.contentBoundsState.bounds.isNull)
                XCTAssertFalse(context.contentBoundsState.hasFilterInput)
            }

            finish(commands)
            let texture = GraphicsDeviceFeatureMask.unwrappedTexture(context.backdrop)
            let pixels = try readGraphicsRGBA8(texture, device: device)
            XCTAssertEqual(pixels, Array(repeating: [UInt8(0), 0, 255, 255],
                                         count: texture.width * texture.height).flatMap { $0 })
        }
    }

    @MainActor
    func testFailedLayerCopyDoesNotPublishContentBounds() async throws {
        let device = try await makeScopedGraphicsDevice()
        let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(device.renderQueue()?.makeCommandBuffer()))
        let root = try context(commands, rejectUploads: true)
        try clearWithoutUpload(root, color: .blue)
        let backdrop = root.backdrop
        let bounds = root.contentBoundsState.bounds
        try root.rasterizeLayer(in: root.viewport) { child, _ in
            try clearWithoutUpload(child, color: .red)
        }
        XCTAssertTrue(root.backdrop === backdrop)
        XCTAssertEqual(root.contentBoundsState.bounds, bounds)
        XCTAssertTrue(commands.encoders.allSatisfy(\.isCompleted))
        XCTAssertTrue(commands.status == .ready)
        finish(commands)
        XCTAssertEqual(Array(try readGraphicsRGBA8(GraphicsDeviceFeatureMask.unwrappedTexture(root.backdrop), device: device).prefix(4)), [0,0,255,255])
    }

    @MainActor
    func testExtendedFilterInputFailurePreservesParentDestination() async throws {
        let device = try await makeScopedGraphicsDevice()
        let queue = try XCTUnwrap(device.renderQueue())
        for rejectUploads in [false, true] {
            let rejecting = RejectingCompositionCommands(try XCTUnwrap(queue.makeCommandBuffer()))
            let commands = RenderPassCountingCommandBuffer(rejecting)
            var context = try context(commands, rejectUploads: rejectUploads)
            try clearWithoutUpload(context, color: .green)
            context.addFilter(.shadow(color: .red, radius: 0, x: -40, options: .shadowOnly))
            let backdrop = context.backdrop
            let bounds = context.contentBoundsState.bounds
            var invoked = false
            XCTAssertTrue(context.drawWithExtendedFilterInput(bounds: CGRect(x: 48, y: 4, width: 8, height: 8)) {
                invoked = true
                $0.clear(with: .red)
            })
            XCTAssertEqual(invoked, !rejectUploads)
            XCTAssertEqual(rejecting.rejected, rejectUploads ? 0 : 1)
            XCTAssertTrue(context.backdrop === backdrop)
            XCTAssertEqual(context.contentBoundsState.bounds, bounds)
            XCTAssertTrue(commands.encoders.allSatisfy(\.isCompleted))
            XCTAssertTrue(commands.status == .ready)
            finish(commands)
            let staging = try XCTUnwrap(device.makeCPUAccessible(texture: GraphicsDeviceFeatureMask.unwrappedTexture(context.backdrop)))
            let pixels = UnsafeRawBufferPointer(start: try XCTUnwrap(staging.contents()), count: 32 * 24 * 4)
            XCTAssertEqual(Array(pixels[(6 * 32 + 10) * 4..<(6 * 32 + 10) * 4 + 4]), [0, 255, 0, 255])
        }
    }

    @MainActor
    func testMaskResolveReportsRejectedUpload() async throws {
        let device = try await makeScopedGraphicsDevice()
        let queue = try XCTUnwrap(device.renderQueue())
        for allowed in [0, 1] {
            let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(queue.makeCommandBuffer()))
            let context = try context(commands, rejectUploads: true, allowedAllocations: allowed)
            let mask = context.maskTexture
            XCTAssertNil(context._resolveR8MaskTexture(mask, mask))
            XCTAssertTrue(context.maskTexture === mask)
            XCTAssertTrue(commands.encoders.allSatisfy(\.isCompleted))
            XCTAssertTrue(commands.status == .ready)
            context.clear(with: .green)
            finish(commands)
        }
    }

    @MainActor
    func testMaskApplicationFailureStopsComposition() async throws {
        let device = try await makeScopedGraphicsDevice()
        let queue = try XCTUnwrap(device.renderQueue())
        for filteredRectangle in [false, true] {
            let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(queue.makeCommandBuffer()))
            var context = try context(commands, rejectUploads: true)
            if filteredRectangle {
                context.clip(to: Path(CGRect(x: 8, y: 8, width: 8, height: 8)))
                context.addFilter(.blur(radius: 1))
            } else {
                context.maskTexture = try XCTUnwrap(device.device.makeTexture(descriptor: .init(
                    textureType: .type2D, pixelFormat: .r8Unorm, width: 32, height: 24,
                    usage: [.renderTarget, .sampled])))
            }
            let backdrop = context.backdrop
            XCTAssertFalse(context.applyBlendMode(applyMask: true))
            XCTAssertTrue(context.backdrop === backdrop)
            XCTAssertEqual(commands.descriptors.count, 1, "Failed clipping must not create a composition pass")
            XCTAssertTrue(commands.encoders.allSatisfy(\.isCompleted))
            XCTAssertTrue(commands.status == .ready)
            context.clear(with: .green)
            finish(commands)
        }
    }

    @MainActor
    func testPathMaskFillFailureRetainsPriorTextureAndClosesCoverage() async throws {
        let device = try await makeScopedGraphicsDevice()
        let queue = try XCTUnwrap(device.renderQueue())
        let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(queue.makeCommandBuffer()))
        var context = try context(commands, rejectUploads: true, allowedAllocations: 1)
        let mask = context.maskTexture
        let original = context
        let path = Path {
            $0.move(to: CGPoint(x: 2, y: 2))
            $0.addLine(to: CGPoint(x: 12, y: 2))
            $0.addLine(to: CGPoint(x: 7, y: 12))
            $0.closeSubpath()
        }
        context.clip(to: path)
        XCTAssertEqual(commands.encoders.count, 1)
        XCTAssertTrue(context.maskTexture === mask)
        XCTAssertTrue(context.clipBoundingRect.isNull)
        XCTAssertFalse(original.clipBoundingRect.isNull)
        XCTAssertTrue(context.drawingBackend.renderFrame.hasInvalidResults)
        XCTAssertTrue(commands.encoders.allSatisfy(\.isCompleted))
        context.clear(with: .green)
        finish(commands)
    }

    @MainActor
    func testInverseImageClipUploadFailureRetainsPriorTextureAndClosesCoverage() async throws {
        let device = try await makeScopedGraphicsDevice()
        let queue = try XCTUnwrap(device.renderQueue())
        // Prepare the image before injecting failures into the mask draw.
        let texture = try XCTUnwrap(VVD.Image(width: 2, height: 2, pixelFormat: .rgba8,
            data: Data(repeating: 255, count: 16)).makeTexture(commandQueue: queue))
        for allowed in [0, 1] {
            let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(queue.makeCommandBuffer()))
            var context = try context(commands, rejectUploads: true, allowedAllocations: allowed)
            let gpu = try XCTUnwrap(context.deviceResources.device as? RejectingUploadDevice)
            let image = context.resolve(Image(decorative: gpu.wrapping(texture), scale: 1, orientation: .up))
            // A nondefault mask requires a second upload to combine both textures.
            let mask = try XCTUnwrap(gpu.makeTexture(descriptor: TextureDescriptor(
                textureType: .type2D, pixelFormat: .r16Float,
                width: Int(size.width), height: Int(size.height), usage: [.renderTarget, .sampled])))
            let initial = try XCTUnwrap(context.beginRenderPass(viewport: context.viewport,
                renderTarget: mask, loadAction: .clear, clearColor: .white,
                useStencil: false, useMSAA: false))
            initial.end()
            context.maskTexture = mask
            let start = commands.encoders.count
            let sibling = context
            let count = context.recordedClips.count
            context.clipToLayer(options: .inverse) {
                $0.draw(image, in: CGRect(x: 2, y: 2, width: 8, height: 4),
                    style: FillStyle(antialiased: false))
            }
            XCTAssertTrue(context.maskTexture === mask)
            XCTAssertTrue(context.clipBoundingRect.isNull)
            XCTAssertEqual(context.recordedClips.count, count + 1)
            XCTAssertTrue(context.drawingBackend.renderFrame.hasInvalidResults)
            XCTAssertFalse(sibling.clipBoundingRect.isNull)
            XCTAssertEqual(sibling.recordedClips.count, count)
            XCTAssertGreaterThan(gpu.rejectedUploads, 0)
            XCTAssertEqual(commands.encoders.count - start, allowed + 1)
            XCTAssertTrue(commands.encoders.allSatisfy(\.isCompleted))
            XCTAssertTrue(commands.status == .ready)
            context.clear(with: .green)
            finish(commands)
        }
    }

    @MainActor
    func testGroupedShadowPreservesOriginalSourceWhenCompositionFails() async throws {
        try await withGraphicsTestDeviceContext { device in
            let queue = try XCTUnwrap(device.renderQueue())
            for (radius, mode): (CGFloat, GraphicsContext.BlendMode) in [(0, .normal), (1, .normal), (0, .sourceIn), (0, .destinationOut)] {
                for options: GraphicsContext.ShadowOptions in [[], .shadowAbove] {
                    let commands = RejectingCompositionCommands(try XCTUnwrap(queue.makeCommandBuffer()))
                    let context = try context(commands)
                    context.clear(with: .blue)
                    let source = context.sourceTexture
                    let backdrop = context.backdrop
                    let pass = try XCTUnwrap(context.beginRenderPass(viewport: context.viewport,
                        renderTarget: source, loadAction: .clear, clearColor: .red, useStencil: false, useMSAA: false))
                    pass.end()
                    context.applyFilter(filter: .shadow(color: .black, radius: radius, x: 1, blendMode: mode, options: options), options: [], sourceDiscarded: false)
                    XCTAssertGreaterThan(commands.rejected, 0)
                    XCTAssertTrue(context.sourceTexture === source, "Failed shadow grouping must preserve the original source")
                    XCTAssertTrue(context.backdrop === backdrop)
                    XCTAssertTrue(commands.status == .ready)
                    finish(commands)
                    let pixels = try XCTUnwrap(device.makeCPUAccessible(texture: GraphicsDeviceFeatureMask.unwrappedTexture(context.sourceTexture)))
                    let pointer = try XCTUnwrap(pixels.contents())
                    let center = Array(UnsafeRawBufferPointer(start: pointer.advanced(by: (12 * 32 + 16) * 4), count: 4))
                    XCTAssertEqual(center, [255, 0, 0, 255])
                }
            }
        }
    }

}
