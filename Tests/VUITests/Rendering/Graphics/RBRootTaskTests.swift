import Foundation
import XCTest
import VVD
@testable import VUI

final class RBRootTaskTests: XCTestCase {
    private let size = CGSize(width: 32, height: 32)

    private final class ObservedPrimitive: RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Color> {
        var observe: ((RBDisplayList.RenderState, RBRenderPass, SIMD2<Int32>, Bool, RBBlendFunction) -> Void)?
        var rejects = false

        override func render(_ state: RBDisplayList.RenderState, in pass: RBRenderPass,
                             offset: SIMD2<Int32>, masked: Bool, blend: RBBlendFunction) -> Bool {
            observe?(state, pass, offset, masked, blend)
            return rejects ? false : super.render(state, in: pass, offset: offset, masked: masked, blend: blend)
        }
    }

    private func recording(size: CGSize? = nil, _ draw: (GraphicsContext) -> Void) throws -> RBMovedDisplayListContents {
        let viewport = CGRect(origin: .zero, size: size ?? self.size)
        let context = GraphicsContext(recording: RBDisplayList(viewport: viewport), environment: .init(),
            inputs: .init(sceneResources: SceneResources(), viewport: viewport,
                          contentScaleFactor: 1, resourceCommandQueue: nil))
        draw(context)
        return try XCTUnwrap(context.recording).moveContents()
    }

    private func complete(_ commands: CommandBuffer) {
        let done = expectation(description: "root task completion after CPU scope")
        commands.addCompletedHandler { _ in done.fulfill() }
        XCTAssertNoThrow(try commands.commit())
        wait(for: [done], timeout: 10)
    }

    private func observedPrimitive() throws -> ObservedPrimitive {
        let contents = try recording { context in
            context.fill(Path(CGRect(x: 6, y: 7, width: 8, height: 9)),
                         with: .color(.sRGB, red: 0, green: 0, blue: 1))
        }
        let item = try XCTUnwrap(contents.contents?.rootLayer.firstItem as?
            RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Color>)
        return ObservedPrimitive(coverage: item.coverage, fill: item.fill,
                                 transform: item.transform, clip: nil)
    }

    @MainActor
    func testExplicitColorSpacePreservesHalfFloatTargetEncoding() async throws {
        let contents = try recording { context in
            context.fill(Path(CGRect(origin: .zero, size: size)),
                         with: .color(Color(.sRGB, white: 0.5, opacity: 0.5)))
        }
        let layer = try XCTUnwrap(contents.contents?.rootLayer)
        try await withGraphicsTestDeviceContext { device in
            let cases: [(RBColorSpace, Float)] = [(.sRGB, 0.25), (.linearSRGB, 0.10791)]
            for (space, expected) in cases {
                let queue = try XCTUnwrap(device.renderQueue())
                let commands = try XCTUnwrap(queue.makeCommandBuffer())
                let targets = try XCTUnwrap(RenderTargetSet(device: device.device, width: 32, height: 32,
                                                           colorFormat: .rgba16Float))
                let context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                    viewport: CGRect(origin: .zero, size: size), contentOffset: .zero,
                    contentScaleFactor: 1, renderTargets: targets, commandBuffer: commands))
                let params = RBRenderParams(frame: context.drawingBackend.renderFrame, commandBuffer: commands,
                    deviceResources: context.deviceResources, uploadBufferArena: context.uploadBufferArena,
                    format: .rgba16Float, size: SIMD2(32, 32),
                    colorSpace: space == .sRGB ? .linearSRGB : .sRGB, workingColorSpace: space)
                let state = RBDisplayList.RenderState(frame: params.frame)
                let bounds = RBBounds(origin: .zero, size: SIMD2(32, 32))
                let options = RBDisplayList.RenderingOptions(transform: .identity, pixels: .identity,
                    opacity: 1, viewport: CGRect(origin: .zero, size: size))
                XCTAssertTrue(state.addTexture(params: params, factory: { targets.backdrop },
                    renderable: .init(layer: layer, options: options, bounds: bounds,
                                      origin: .zero, initialState: .clear)))
                XCTAssertEqual(state.rootTasks.first?.colorSpace, space)
                XCTAssertTrue(state.finish())
                complete(commands)
                let staging = try XCTUnwrap(device.makeCPUAccessible(texture: targets.backdrop))
                let values = try XCTUnwrap(staging.contents()).assumingMemoryBound(to: Float16.self)
                for pixel in 0..<1024 {
                    for channel in 0..<3 {
                        XCTAssertEqual(Float(values[pixel * 4 + channel]), expected, accuracy: 0.0001)
                    }
                    XCTAssertEqual(Float(values[pixel * 4 + 3]), 0.5)
                }
                withExtendedLifetime(context.deviceResources) {}
            }
        }
    }

    @MainActor
    func testContinuousClipRangeSharesDepthAndRestoresPassState() async throws {
        let contents = try recording { original in
            var context = original
            context.clip(to: Path(ellipseIn: CGRect(x: 3.75, y: 2.25, width: 18.5, height: 20.25)))
            context.fill(Path(ellipseIn: CGRect(x: 1.25, y: 2.5, width: 23.5, height: 22.25)),
                         with: .color(.sRGB, red: 0, green: 0, blue: 1, opacity: 0.625))
            context.fill(Path(ellipseIn: CGRect(x: 9.25, y: 7.75, width: 4.5, height: 5.25)),
                         with: .color(.sRGB, red: 0, green: 1, blue: 0, opacity: 0.75))
        }
        let source = Array(try XCTUnwrap(contents.contents?.rootLayer).items)
        XCTAssertEqual(source.count, 2)
        XCTAssertTrue(source[0].clip === source[1].clip)
        try await withGraphicsTestDeviceContext { device in
            for partial in [false, true] {
                let commands = RenderPassCountingCommandBuffer(
                    try XCTUnwrap(try XCTUnwrap(device.renderQueue()).makeCommandBuffer()))
                let context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                    viewport: CGRect(origin: .zero, size: size), contentOffset: .zero,
                    contentScaleFactor: 1, resolution: size, commandBuffer: commands))
                context.finish()
                let frame = context.drawingBackend.renderFrame
                let state = RBDisplayList.RenderState(frame: frame)
                let params = RBRenderParams(frame: frame, commandBuffer: commands, deviceResources: context.deviceResources,
                    uploadBufferArena: context.uploadBufferArena, format: context.backdrop.pixelFormat,
                    size: SIMD2(32, 32))
                var depths: [Float] = []
                var receiving: RBRenderPass?
                let observed = try source.map { source -> ObservedPrimitive in
                    let item = try XCTUnwrap(source as? RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Color>)
                    let copy = ObservedPrimitive(coverage: item.coverage, fill: item.fill,
                                                 transform: item.transform, clip: item.clip)
                    copy.alpha = item.alpha
                    copy.observe = { _, pass, _, masked, _ in
                        XCTAssertTrue(masked)
                        XCTAssertTrue(pass.depthFormat.isDepthFormat)
                        XCTAssertEqual(pass.clipDepthState, .none)
                        depths.append(pass.depth)
                        receiving = pass
                    }
                    return copy
                }
                let layer = RBDisplayList.Layer(taking: observed, flags: 0x100)
                let bounds = RBBounds(origin: partial ? SIMD2(4, 5) : .zero,
                                      size: partial ? SIMD2(24, 20) : SIMD2(32, 32))
                let options = RBDisplayList.RenderingOptions(transform: .identity, pixels: .identity,
                    opacity: 1, viewport: CGRect(origin: .zero, size: size))
                XCTAssertTrue(state.addTexture(params: params, factory: { context.backdrop },
                    renderable: .init(layer: layer, options: options, bounds: bounds,
                        origin: partial ? SIMD2(1, 2) : .zero, initialState: .clear)))
                let task = try XCTUnwrap(state.rootTasks.first)
                XCTAssertEqual(task.clipInfos.count, 1)
                XCTAssertEqual(task.clipInfos.first?.first, 0)
                XCTAssertEqual(task.clipInfos.first?.last, 1)
                XCTAssertEqual(task.clipInfos.first?.continuous, true)
                XCTAssertTrue(state.finish())
                XCTAssertEqual(depths, partial ? [3, 3] : [1, 1])
                XCTAssertEqual(receiving?.depth, partial ? 4 : 2)
                XCTAssertEqual(receiving?.scale, 0)
                XCTAssertNil(state.context)
                XCTAssertNil(state.params)
                complete(commands)
            }
        }
    }

    @MainActor
    func testRootCallsItemVirtualWithScopedStateAndIntegerPlacement() async throws {
        try await withGraphicsTestDeviceContext { device in
            for partial in [false, true] {
                let commands = RenderPassCountingCommandBuffer(
                    try XCTUnwrap(try XCTUnwrap(device.renderQueue()).makeCommandBuffer()))
                let viewport = CGRect(origin: .zero, size: size)
                let context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                    viewport: viewport, contentOffset: .zero, contentScaleFactor: 1, resolution: size,
                    commandBuffer: commands))
                context.clear(with: .red)
                context.finish()
                let input = partial ? CGRect(x: 2, y: 3, width: 24, height: 20) : viewport
                let bounds = RBBounds(RBRect(input))
                let origin: SIMD2<Int32> = partial ? SIMD2(3, 4) : .zero
                let options = RBDisplayList.RenderingOptions(transform: .identity, pixels: .identity,
                                                             opacity: 1, viewport: input)
                let first = try observedPrimitive(), second = try observedPrimitive()
                let layer = RBDisplayList.Layer(taking: [first, second], flags: 0x100)
                let state = RBDisplayList.RenderState(frame: context.drawingBackend.renderFrame)
                let params = RBRenderParams(frame: state.frame, commandBuffer: commands, deviceResources: context.deviceResources,
                    uploadBufferArena: context.uploadBufferArena, format: context.backdrop.pixelFormat,
                    size: SIMD2(32, 32))
                var depths: [Float] = []
                var retainedPass: RBRenderPass?
                for item in [first, second] {
                    item.observe = { receivedState, pass, offset, masked, blend in
                        XCTAssertTrue(receivedState === state)
                        XCTAssertTrue(pass.frame === state.frame)
                        XCTAssertNotNil(state.params)
                        guard let active = state.context else { return XCTFail("Missing active task context") }
                        XCTAssertTrue(active.pointee.task === state.rootTasks.first)
                        XCTAssertNil(active.pointee.previous)
                        XCTAssertNil(active.pointee.opaque)
                        XCTAssertEqual(active.pointee.rootBounds.origin, bounds.origin)
                        XCTAssertEqual(active.pointee.rootBounds.size, bounds.size)
                        XCTAssertEqual(active.pointee.bounds.origin, bounds.origin)
                        XCTAssertEqual(active.pointee.bounds.size, bounds.size)
                        XCTAssertEqual(pass.bounds.origin, origin)
                        XCTAssertEqual(pass.bounds.size, bounds.size)
                        XCTAssertEqual(offset, partial ? SIMD2(1, 1) : .zero)
                        XCTAssertFalse(masked)
                        XCTAssertEqual(blend.rawValue, 10)
                        XCTAssertEqual(pass.scale, 1)
                        depths.append(pass.depth)
                        retainedPass = pass
                    }
                }
                XCTAssertTrue(state.addTexture(params: params, factory: { context.backdrop },
                    renderable: .init(layer: layer, options: options, bounds: bounds,
                                      origin: origin, initialState: .clear)))
                XCTAssertTrue(state.finish())
                XCTAssertEqual(depths, partial ? [3, 4] : [1, 2], "Actual virtuals run in task order")
                XCTAssertNil(state.context)
                XCTAssertNil(state.params)
                XCTAssertEqual(retainedPass?.scale, 0)
                XCTAssertEqual(retainedPass?.depth, partial ? 5 : 3)
                XCTAssertEqual(retainedPass?.bounds.origin, origin, "Final pass bounds remain installed")
                complete(commands)
                let bytes = try readGraphicsRGBA8(context.backdrop, device: device)
                let delta = partial ? 1 : 0
                let expected = (0..<32).flatMap { y in
                    (0..<32).flatMap { x -> [UInt8] in
                        if partial && !((3..<27).contains(x) && (4..<24).contains(y)) { return [255, 0, 0, 255] }
                        return ((6 + delta)..<(14 + delta)).contains(x) &&
                            ((7 + delta)..<(16 + delta)).contains(y) ? [0, 0, 255, 255] : [0, 0, 0, 0]
                    }
                }
                XCTAssertEqual(bytes, expected)
            }
        }
    }

    private final class CleanupObserver {
        let identifier = 31
        let onCleanup: () -> Void
        init(_ onCleanup: @escaping () -> Void) { self.onCleanup = onCleanup }
        deinit { onCleanup() }
    }

    @MainActor
    func testScopedArenaRetiresAfterPayloadsOnSuccessAndPreparationOrFactoryFailure() async throws {
        try await withGraphicsTestDeviceContext { device in
            for scenario in 0..<3 {
                let commands = try XCTUnwrap(try XCTUnwrap(device.renderQueue()).makeCommandBuffer())
                let viewport = CGRect(x: 0, y: 0, width: 32, height: 32)
                let context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                    viewport: viewport, contentOffset: .zero, contentScaleFactor: 1,
                    resolution: viewport.size, commandBuffer: commands))
                // Keep one actual encoded pass when the scoped root rejects
                // preparation or its factory. An empty buffer has no GPU
                // completion to join on every backend.
                context.clear(with: .clear)
                context.finish()
                let state = RBDisplayList.RenderState(frame: context.drawingBackend.renderFrame)
                let params = RBRenderParams(frame: state.frame, commandBuffer: commands,
                    deviceResources: context.deviceResources, uploadBufferArena: context.uploadBufferArena,
                    format: context.backdrop.pixelFormat, size: SIMD2(32, 32))
                let coverage = try XCTUnwrap(RBCoverage.Primitive(path: Path(viewport)))
                let item = RBDisplayList.GenericItem(coverage: coverage,
                    fill: RBFill.Color(value: RecordedColor(SIMD4(0, 0, 1, 1), colorSpace: .sRGB)),
                    transform: .identity, clip: nil)
                let renderable = RBDisplayList.Renderable(layer: .init(taking: [item]),
                    options: .init(transform: .identity, pixels: .identity,
                                   opacity: scenario == 2 ? 2 : 1, viewport: viewport),
                    bounds: RBBounds(origin: .zero, size: SIMD2(32, 32)), origin: .zero)
                weak var arena: RBHeap.Storage?
                arena = state.heap
                weak var captured: CleanupObserver?
                var events: [String] = []
                var acquisitions = 0
                func addRoot() -> Bool {
                    let observer = CleanupObserver {
                        XCTAssertNotNil(arena, "The arena must remain live while payload fields finish.")
                        events.append("payload")
                    }
                    captured = observer
                    return state.addTexture(params: params, factory: {
                        XCTAssertEqual(observer.identifier, 31)
                        acquisitions += 1
                        return scenario == 1 ? nil : context.backdrop
                    }, renderable: renderable)
                }
                XCTAssertEqual(addRoot(), scenario != 2)
                if scenario == 2 { XCTAssertNil(captured) }
                else { XCTAssertNotNil(captured) }
                XCTAssertEqual(state.finish(), scenario != 1)
                XCTAssertNil(captured)
                XCTAssertNil(arena, "The completed scope must drain its final storage lease.")
                XCTAssertEqual(events, ["payload"])
                XCTAssertEqual(acquisitions, scenario == 2 ? 0 : 1)
                complete(commands)
            }
        }
    }

    @MainActor
    func testTaskRestoresPredecessorAndScaleAfterSuccessOrEncodingFailure() async throws {
        try await withGraphicsTestDeviceContext { device in
            for rejects in [false, true] {
                let queue = try XCTUnwrap(device.renderQueue())
                let commands = try XCTUnwrap(queue.makeCommandBuffer())
                let viewport = CGRect(origin: .zero, size: size)
                let context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                    viewport: viewport, contentOffset: .zero, contentScaleFactor: 1, resolution: size,
                    commandBuffer: commands))
                context.clear(with: .clear)
                context.finish()
                let options = RBDisplayList.RenderingOptions(transform: .identity, pixels: .identity,
                                                             opacity: 1, viewport: viewport)
                let bounds = RBBounds(origin: SIMD2(2, 3), size: SIMD2(24, 20))
                let item = try observedPrimitive()
                item.rejects = rejects
                let state = RBDisplayList.RenderState(frame: context.drawingBackend.renderFrame)
                let task = try XCTUnwrap(RBDisplayList.LayerTask(heap: state.heap,
                    layer: .init(taking: [item], flags: 0x100), options: options, bounds: bounds))
                var tail: RBListNode<RBDisplayList.ItemReference>?
                task.appendItem(item, tail: &tail)
                let late = try observedPrimitive()
                late.observe = { _, _, _, _, _ in
                    XCTFail("A recorded append after preparation entered the prepared execution list.")
                }
                task.layer.appendItem(late)
                task.assign(to: RBRenderTaskTexture(heap: state.heap), origin: SIMD2(6, 7))
                let pass = try XCTUnwrap(RBRenderPass(frame: state.frame, commandBuffer: commands,
                    backdrop: context.backdrop, viewport: viewport, deviceResources: context.deviceResources,
                    uploadBufferArena: context.uploadBufferArena))
                pass.scale = 7.5
                var previous = RBDisplayList.RenderState.TaskContext(previous: nil, task: task,
                    rootBounds: RBBounds(origin: SIMD2(9, 11), size: SIMD2(8, 7)),
                    bounds: RBBounds(origin: SIMD2(10, 12), size: SIMD2(4, 3)))
                var calls = 0
                withUnsafeMutablePointer(to: &previous) { predecessor in
                    state.context = predecessor
                    defer {
                        item.observe = nil
                        state.context = nil
                    }
                    item.observe = { _, pass, offset, _, _ in
                        calls += 1
                        XCTAssertEqual(state.context?.pointee.previous, predecessor)
                        XCTAssertEqual(offset, SIMD2(4, 4))
                        XCTAssertEqual(pass.scale, 1)
                    }
                    XCTAssertEqual(task.render(in: pass, state: state), !rejects)
                    XCTAssertEqual(state.context, predecessor)
                    XCTAssertEqual(predecessor.pointee.bounds.origin, SIMD2(10, 12))
                    XCTAssertEqual(predecessor.pointee.rootBounds.origin, SIMD2(9, 11))
                    XCTAssertEqual(pass.scale, 7.5)
                    XCTAssertEqual(pass.bounds.origin, SIMD2(6, 7))
                    XCTAssertEqual(pass.depth, rejects ? 1 : 2)
                }
                XCTAssertEqual(calls, 1)
                XCTAssertNil(state.context)
                XCTAssertTrue(state.finish())
                pass.finish()
                complete(commands)
            }
        }
    }

    @MainActor
    func testPreparedRootBatchesPlanesAndKeepsFrontendPaint() async throws {
        try await withGraphicsTestDeviceContext { device in
            let queue = try XCTUnwrap(device.renderQueue())
            let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(queue.makeCommandBuffer()))
            let viewport = CGRect(origin: .zero, size: size)
            let context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                viewport: viewport, contentOffset: .zero, contentScaleFactor: 1, resolution: size,
                commandBuffer: commands))
            context.clear(with: .clear)
            let contents = try recording { context in
                context.fill(Path(viewport), with: .color(.sRGB, red: 0.25, green: 0.5, blue: 1, opacity: 0.5))
                context.fill(Path(CGRect(x: 8, y: 8, width: 16, height: 16)),
                             with: .color(.sRGB, red: 0, green: 1, blue: 0, opacity: 0.625))
            }
            let count = commands.descriptors.count
            let target = context.backdrop
            let originalState = context.storage.state
            XCTAssertNil(context.storage.shared.fill.contents)
            contents.draw(in: context)
            XCTAssertEqual(commands.descriptors.count - count, 1,
                           "A prepared Layer is encoded by one fixed root pass")
            XCTAssertEqual(commands.encoders.last?.drawScissors.count, 2)
            XCTAssertTrue((context.backdrop as AnyObject) === (target as AnyObject))
            XCTAssertEqual(context.storage.state, originalState)
            XCTAssertNil(context.storage.shared.fill.contents, "Replay must not install another frontend paint")
            XCTAssertEqual(context.contentBoundingRect, viewport)
            complete(commands)
            let bytes = try readGraphicsRGBA8(target, device: device)
            let expected = (0..<32).flatMap { y in
                (0..<32).flatMap { x -> [UInt8] in
                    (8..<24).contains(x) && (8..<24).contains(y)
                        ? [12, 183, 48, 207] : [32, 64, 128, 128]
                }
            }
            XCTAssertEqual(bytes, expected)
        }
    }

    @MainActor
    func testAnalyticPrimitiveRootBatchesCoverageWithoutMaterializingSource() async throws {
        try await withGraphicsTestDeviceContext { device in
            let queue = try XCTUnwrap(device.renderQueue())
            let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(queue.makeCommandBuffer()))
            let viewport = CGRect(origin: .zero, size: size)
            let context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                viewport: viewport, contentOffset: .zero, contentScaleFactor: 1, resolution: size,
                commandBuffer: commands))
            context.clear(with: .clear)
            let source = context.sourceTexture
            let initialize = try XCTUnwrap(context.beginRenderPass(viewport: viewport, renderTarget: source,
                loadAction: .clear, clearColor: BackendColor(r: 1, g: 0, b: 1, a: 1),
                useStencil: false, useMSAA: false))
            initialize.end()
            let contents = try recording { context in
                context.fill(Path(viewport), with: .color(.sRGB, red: 0.25, green: 0.5, blue: 1, opacity: 0.5))
                context.fill(Path(ellipseIn: CGRect(x: 3.25, y: 4.5, width: 14.5, height: 12.25)),
                             with: .color(.sRGB, red: 0, green: 1, blue: 0, opacity: 0.625))
                context.fill(Path(roundedRect: CGRect(x: 17, y: 15, width: 12, height: 14),
                                  cornerRadius: 3, style: .continuous),
                             with: .color(.sRGB, red: 1, green: 0, blue: 0, opacity: 0.6))
            }
            let count = commands.descriptors.count
            let output = context.backdrop
            contents.draw(in: context)
            XCTAssertEqual(commands.descriptors.count - count, 1)
            XCTAssertEqual(commands.encoders.last?.drawScissors.count, 3)
            XCTAssertTrue((context.backdrop as AnyObject) === (output as AnyObject))
            XCTAssertNil(context.storage.shared.fill.contents)
            complete(commands)
            let staging = try XCTUnwrap(device.makeCPUAccessible(texture: source))
            let bytes = UnsafeRawBufferPointer(start: try XCTUnwrap(staging.contents()), count: 32 * 32 * 4)
            XCTAssertTrue(stride(from: 0, to: bytes.count, by: 4).allSatisfy {
                Array(bytes[$0..<$0 + 4]) == [255, 0, 255, 255]
            }, "Direct primitive paint must preserve the scratch source")
        }
    }

    @MainActor
    func testRootPrimitiveInnerMeshUsesBothIndexedRegions() async throws {
        try await withGraphicsTestDeviceContext { device in
            let queue = try XCTUnwrap(device.renderQueue())
            let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(queue.makeCommandBuffer()))
            commands.captureVertices = true
            let size = CGSize(width: 196, height: 128)
            let viewport = CGRect(origin: .zero, size: size)
            let context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                viewport: viewport, contentOffset: .zero, contentScaleFactor: 1, resolution: size,
                commandBuffer: commands))
            context.clear(with: .clear)
            let contents = try recording(size: size) { context in
                context.fill(Path(viewport), with: .color(.sRGB, red: 0.25, green: 0.5, blue: 1, opacity: 0.5))
                let path = UnevenRoundedRectangle(topLeadingRadius: 2, bottomLeadingRadius: 4,
                    bottomTrailingRadius: 6, topTrailingRadius: 8, style: .continuous)
                    .path(in: CGRect(x: 24, y: 24, width: 144, height: 80))
                context.fill(path, with: .color(.sRGB, red: 0, green: 1, blue: 0, opacity: 0.625))
            }
            let count = commands.descriptors.count
            let target = context.backdrop
            contents.draw(in: context)
            XCTAssertEqual(commands.descriptors.count - count, 1)
            XCTAssertEqual(commands.encoders.last?.drawScissors.count, 3,
                           "Background plus outer ring and inner quad")
            XCTAssertEqual(commands.encoders.last?.indexDraws,
                           [[1, 0, 2, 3], [4, 0, 5, 1, 6, 2, 7, 3, 4, 0], [5, 4, 6, 7]])
            let indexBuffer = try XCTUnwrap(context.drawingBackend.renderFrame.device.indexBuffer)
            let bindings = try XCTUnwrap(commands.encoders.last).indexBindings
            XCTAssertEqual(bindings.map(\.buffer), Array(repeating: ObjectIdentifier(indexBuffer.buffer), count: 3))
            XCTAssertEqual(bindings.map(\.offset), [256, 384, 404])
            XCTAssertEqual(bindings.map(\.instances), [1, 1, 1])
            complete(commands)
            let bytes = try readGraphicsRGBA8(target, device: device)
            XCTAssertEqual(Array(bytes[(64 * 196 + 96) * 4..<(64 * 196 + 96) * 4 + 4]), [12, 183, 48, 207])
            XCTAssertEqual(Array(bytes[0..<4]), [32, 64, 128, 128])
        }
    }

    @MainActor
    func testRootFactoryPlacementClearingAndScopedLifetime() async throws {
        try await withGraphicsTestDeviceContext { device in
            let contents = try recording { context in
                context.fill(Path(CGRect(x: 6, y: 7, width: 8, height: 9)),
                             with: .color(.sRGB, red: 0, green: 0, blue: 1))
            }
            let queue = try XCTUnwrap(device.renderQueue())
            let paintedLayer = try XCTUnwrap(contents.contents?.rootLayer)
            for (painted, layer) in [(true, paintedLayer), (false, RBDisplayList.Layer(flags: 0x100))] {
                for format: PixelFormat in [.rgba8Unorm, .bgra8Unorm, .rgba16Float, .bgra8Unorm_srgb] {
                    for partial in [false, true] {
                        let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(queue.makeCommandBuffer()))
                        let targets = try XCTUnwrap(RenderTargetSet(device: queue.device, width: 32, height: 32,
                                                                  colorFormat: format))
                        let context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                            viewport: CGRect(origin: .zero, size: size), contentOffset: .zero,
                            contentScaleFactor: 1, renderTargets: targets, commandBuffer: commands))
                        context.clear(with: .red)
                        let count = commands.descriptors.count
                        let input = partial ? CGRect(x: 2, y: 3, width: 24, height: 20)
                                            : CGRect(origin: .zero, size: size)
                        let bounds = RBBounds(RBRect(input))
                        let options = RBDisplayList.RenderingOptions(transform: .identity, pixels: .identity,
                                                                     opacity: 1, viewport: input)
                        var task: RBDisplayList.LayerTask?
                        var state: RBDisplayList.RenderState? = .init(frame: context.drawingBackend.renderFrame)
                        let params = RBRenderParams(frame: context.drawingBackend.renderFrame, commandBuffer: commands,
                            deviceResources: context.deviceResources, uploadBufferArena: context.uploadBufferArena,
                            format: format, size: SIMD2(32, 32))
                        var acquisitions = 0
                        XCTAssertTrue(state!.addTexture(params: params, factory: {
                            acquisitions += 1
                            XCTAssertNotNil(task?.texture, "Assignment precedes acquisition")
                            XCTAssertNil(task?.texture?.texture)
                            return targets.backdrop
                        }, renderable: .init(layer: layer, options: options, bounds: bounds,
                                            origin: partial ? SIMD2(3, 4) : .zero, initialState: .clear)))
                        task = try XCTUnwrap(state?.rootTasks.first)
                        XCTAssertEqual(task?.inputOrigin, bounds.origin)
                        XCTAssertEqual(task?.origin, partial ? SIMD2(3, 4) : .zero)
                        XCTAssertEqual(task?.size, bounds.size)
                        XCTAssertEqual(task?.format, format)
                        XCTAssertEqual(task?.colorSpace,
                            [.rgba16Float, .bgra8Unorm_srgb].contains(format) ? .linearSRGB : .sRGB)
                        weak let root = task?.texture
                        XCTAssertEqual(acquisitions, 0)
                        XCTAssertNil(root?.tasks, "Preassignment precedes scheduler list construction")
                        XCTAssertNil(state?.params)
                        XCTAssertTrue(state!.finish())
                        XCTAssertEqual(acquisitions, 1)
                        XCTAssertNil(state?.params)
                        XCTAssertTrue(state!.rootTasks.isEmpty && state!.rootTextures.isEmpty)
                        XCTAssertNil(root?.tasks)
                        XCTAssertEqual(commands.descriptors.count - count, 1)
                        XCTAssertEqual(commands.descriptors.last?.colorAttachments.first?.loadAction,
                                       partial ? .load : .clear)
                        XCTAssertEqual(commands.encoders.last?.drawScissors.count,
                                       (partial ? 1 : 0) + (painted ? 1 : 0))
                        state = nil
                        task = nil
                        XCTAssertNil(root, "Scoped task/texture references must not form a cycle")
                        // Commit after all scoped owners have gone away.
                        complete(commands)
                        let staging = try XCTUnwrap(device.makeCPUAccessible(texture: targets.backdrop))
                        let data = try XCTUnwrap(staging.contents())
                        let stride = format == .rgba16Float ? 8 : 4
                        let bytes = Array(UnsafeRawBufferPointer(start: data, count: 32 * 32 * stride))
                        let blue: [UInt8] = format == .rgba16Float ? [0, 0, 0, 0, 0, 60, 0, 60]
                            : format == .rgba8Unorm ? [0, 0, 255, 255] : [255, 0, 0, 255]
                        let red: [UInt8] = format == .rgba16Float ? [0, 60, 0, 0, 0, 0, 0, 60]
                            : format == .rgba8Unorm ? [255, 0, 0, 255] : [0, 0, 255, 255]
                        let expected = (0..<32).flatMap { y in
                            (0..<32).flatMap { x in
                                if partial && !((3..<27).contains(x) && (4..<24).contains(y)) { return red }
                                let delta = partial ? 1 : 0
                                return painted && ((6 + delta)..<(14 + delta)).contains(x) &&
                                    ((7 + delta)..<(16 + delta)).contains(y)
                                    ? blue : Array(repeating: 0, count: stride)
                            }
                        }
                        XCTAssertTrue(bytes == expected, "format=\(format), partial=\(partial)")
                    }
                }
            }
        }
    }
}
