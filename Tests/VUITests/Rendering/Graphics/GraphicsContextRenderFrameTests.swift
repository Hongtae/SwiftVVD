import Foundation
import VVD
import XCTest
@testable import VUI

final class GraphicsContextRenderFrameTests: XCTestCase {
    private var device: GraphicsDeviceContext!
    private let size = CGSize(width: 24, height: 20)

    override func setUpWithError() throws {
        device = try makeGraphicsTestDeviceContext()
    }

    override func tearDownWithError() throws { device = nil }

    private func context(frame: RBRenderFrame? = nil) throws -> GraphicsContext {
        let queue = try XCTUnwrap(device.renderQueue())
        let commands = try XCTUnwrap(frame?.commandBuffer ?? queue.makeCommandBuffer())
        let context = try XCTUnwrap(GraphicsContext(
            sceneResources: SceneResources(), environment: .init(),
            viewport: CGRect(origin: .zero, size: size), contentOffset: .zero,
            contentScaleFactor: 1, resolution: size, commandBuffer: commands,
            renderFrame: frame))
        context.clear(with: .clear)
        return context
    }

    private func frame(_ owner: RBDevice.Device) throws -> RBRenderFrame {
        let queue = try XCTUnwrap(device.renderQueue())
        return RBRenderFrame(device: owner, commandBuffer: try XCTUnwrap(queue.makeCommandBuffer()))
    }

    private func complete(_ commands: CommandBuffer) {
        let done = expectation(description: "frame submission completes")
        commands.addCompletedHandler { _ in done.fulfill() }
        XCTAssertTrue(commands.commit())
        wait(for: [done], timeout: 10)
    }

    func testQueuedPassDefersEncoderCreationReusesChunksAndClosesOnEncoderQueue() throws {
        let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(device.renderQueue()?.makeCommandBuffer()))
        let context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
            viewport: CGRect(origin: .zero, size: size), contentOffset: .zero,
            contentScaleFactor: 1, resolution: size, commandBuffer: commands))
        let frame = context.drawingBackend.renderFrame
        let key = DispatchSpecificKey<Int>()
        frame.device.encoderQueue.setSpecific(key: key, value: 1)
        var phases: [String] = []
        commands.onCreateRenderEncoder = {
            XCTAssertEqual(DispatchQueue.getSpecific(key: key), 1)
            phases.append("create")
        }
        commands.onEndRenderEncoding = {
            XCTAssertEqual(DispatchQueue.getSpecific(key: key), 1)
            phases.append("end")
        }
        var pass: RBRenderPass? = try XCTUnwrap(RBRenderPass(frame: frame, commandBuffer: commands,
            backdrop: context.renderTargets.backdrop, viewport: context.viewport,
            deviceResources: context.deviceResources, uploadBufferArena: context.uploadBufferArena,
            initialState: .clear))
        weak let descriptor = pass?.descriptor
        XCTAssertTrue(commands.encoders.isEmpty)
        for _ in 0..<1024 {
            XCTAssertTrue(pass!.fill(SIMD4(1, 1, 1, 1), bounds: RBBounds(RBRect(context.viewport))))
        }
        XCTAssertTrue(commands.encoders.isEmpty)
        XCTAssertTrue(pass!.fill(SIMD4(1, 1, 1, 1), bounds: RBBounds(RBRect(context.viewport))))
        XCTAssertEqual(phases, ["create"])
        XCTAssertEqual(commands.encoders.count, 1)
        XCTAssertFalse(commands.encoders[0].isCompleted)
        XCTAssertEqual(commands.descriptors[0].colorAttachments[0].loadAction, .clear)
        XCTAssertEqual(descriptor?.value.colorAttachments[0].loadAction, .load)
        pass!.finish()
        XCTAssertEqual(phases, ["create", "end"])
        XCTAssertEqual(commands.encoders.count, 1)
        XCTAssertTrue(commands.encoders[0].isCompleted)
        pass!.finish()
        XCTAssertEqual(phases, ["create", "end"])
        pass = nil
        XCTAssertNil(descriptor)
        let recycled = frame.acquireQueue()
        XCTAssertTrue(recycled.operations.isEmpty)
        XCTAssertNil(recycled.encoderData)
        frame.encode(recycled)
        complete(commands)
        XCTAssertEqual(try readGraphicsRGBA8(context.renderTargets.backdrop, device: device),
                       [UInt8](repeating: 255, count: Int(size.width * size.height) * 4))
    }

    func testEmptyQueuedPassStillClearsItsAttachment() throws {
        let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(device.renderQueue()?.makeCommandBuffer()))
        let context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
            viewport: CGRect(origin: .zero, size: size), contentOffset: .zero,
            contentScaleFactor: 1, resolution: size, commandBuffer: commands))
        context.clear(with: .red)
        XCTAssertEqual(commands.encoders.count, 1)
        let pass = try XCTUnwrap(RBRenderPass(frame: context.drawingBackend.renderFrame,
            commandBuffer: commands, backdrop: context.renderTargets.backdrop, viewport: context.viewport,
            deviceResources: context.deviceResources, uploadBufferArena: context.uploadBufferArena,
            initialState: .clear))
        XCTAssertEqual(commands.encoders.count, 1)
        pass.finish()
        XCTAssertEqual(commands.encoders.count, 2)
        XCTAssertTrue(commands.encoders.allSatisfy(\.isCompleted))
        complete(commands)
        XCTAssertEqual(try readGraphicsRGBA8(context.renderTargets.backdrop, device: device),
                       [UInt8](repeating: 0, count: Int(size.width * size.height) * 4))
    }

    func testRecordedScissorOmitsOnlyTheFullAttachmentAndPreservesGPUClipping() throws {
        let regions = [CGRect(origin: .zero, size: size),
                       CGRect(x: 3, y: 4, width: 12, height: 10),
                       CGRect(x: 0, y: 0, width: 12, height: 10)]
        for (index, region) in regions.enumerated() {
            let context = try context()
            let commands = try XCTUnwrap(context.drawingBackend.renderFrame.commandBuffer)
            let pass = try XCTUnwrap(RBRenderPass(frame: context.drawingBackend.renderFrame,
                commandBuffer: commands, backdrop: context.backdrop, viewport: context.viewport,
                deviceResources: context.deviceResources, uploadBufferArena: context.uploadBufferArena,
                initialState: .clear))
            pass.bounds = RBBounds(RBRect(region))
            let vertices = [SIMD2<Float>(-1, 1), SIMD2(1, 1), SIMD2(1, -1), SIMD2(-1, -1)].map {
                _Vertex(position: ($0.x, $0.y), texcoord: (0, 0), color: (1, 1, 1, 1))
            }
            XCTAssertTrue(pass.append(shader: .passPlane, vertices: vertices, blend: .opaque,
                state: SIMD2(2, 0), bounds: context.viewport, scissor: pass.scissor, read: 0, write: 2))
            let operation = try XCTUnwrap(pass.queue?.operations.first)
            if index == 0 {
                XCTAssertNil(operation.scissor)
            } else {
                XCTAssertEqual(operation.scissor, SIMD4(UInt32(region.minX), UInt32(region.minY),
                                                        UInt32(region.width), UInt32(region.height)))
            }
            pass.finish()
            complete(commands)
            let pixels = try readGraphicsRGBA8(context.backdrop, device: device)
            let expected = (0..<Int(size.height)).flatMap { y in
                (0..<Int(size.width)).flatMap { x in
                    [UInt8](repeating: region.contains(CGPoint(x: Double(x) + 0.5, y: Double(y) + 0.5)) ? 255 : 0,
                            count: 4)
                }
            }
            XCTAssertEqual(pixels, expected, "region \(region)")
        }
    }

    func testOrdinaryDrawUsesCapturedBufferTableAcrossLaterGrowth() throws {
        let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(device.renderQueue()?.makeCommandBuffer()))
        commands.captureVertices = true
        let context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
            viewport: CGRect(origin: .zero, size: size), contentOffset: .zero,
            contentScaleFactor: 1, resolution: size, commandBuffer: commands))
        let frame = context.drawingBackend.renderFrame
        let unrelated = try XCTUnwrap(device.device.makeBuffer(length: 64, storageMode: .shared,
                                                                cpuCacheMode: .defaultCache))
        _ = frame.bufferID(try XCTUnwrap(RBBuffer(buffer: unrelated)))
        let pass = try XCTUnwrap(RBRenderPass(frame: frame, commandBuffer: commands,
            backdrop: context.backdrop, viewport: context.viewport,
            deviceResources: context.deviceResources, uploadBufferArena: context.uploadBufferArena,
            initialState: .clear))
        XCTAssertTrue(pass.fill(SIMD4(0, 1, 0, 1), bounds: RBBounds(RBRect(context.viewport))))
        let queue = try XCTUnwrap(pass.queue)
        let vertexID = try XCTUnwrap(queue.operations.first?.bufferIDs.first)
        let indexID = try XCTUnwrap(queue.operations.first?.indexBufferID)
        XCTAssertEqual(indexID, 3, "The index buffer uses its actual table position")
        let snapshot = frame.bufferSnapshot
        let vertex = try XCTUnwrap(snapshot[Int(vertexID)]).takeUnretainedValue()
        XCTAssertTrue(snapshot[Int(indexID)]!.takeUnretainedValue() === frame.device.indexBuffer)
        let stored = vertex.contents.assumingMemoryBound(to: _Vertex.self)
        XCTAssertEqual((0..<4).map { stored[$0].position.0 }, [-1, 1, 1, -1])
        XCTAssertEqual((0..<4).map { stored[$0].position.1 }, [1, 1, -1, -1])
        var received = false
        queue.operations.append(.init(bounds: .zero, state: .zero, scissor: nil,
            indexBufferID: 0, bufferIDs: [], read: 0, write: 0, encode: { state in
                received = true
                XCTAssertEqual(state.buffers?.count, snapshot.count)
                XCTAssertTrue(state.buffer(at: vertexID) === vertex)
                XCTAssertTrue(state.buffer(at: indexID) === frame.device.indexBuffer)
                XCTAssertNil(state.buffer(at: 0))
                XCTAssertGreaterThan(frame.bufferSnapshot.count, snapshot.count)
            }))
        // Encoder creation follows snapshot capture. Grow the table here so the
        // actual draw must still receive its earlier allocation/count pair.
        commands.onCreateRenderEncoder = { [unowned frame] in
            for _ in 0..<32 {
                guard let gpu = commands.device.makeBuffer(length: 64, storageMode: .shared,
                                                           cpuCacheMode: .defaultCache),
                      let buffer = RBBuffer(buffer: gpu) else {
                    XCTFail("Expected a mapped test buffer")
                    return
                }
                _ = frame.bufferID(buffer)
            }
        }
        pass.finish()
        commands.onCreateRenderEncoder = nil
        XCTAssertTrue(received)
        XCTAssertEqual(commands.encoders.last?.indexDraws, [[1, 0, 2, 3]])
        XCTAssertEqual(commands.encoders.last?.indexBindings.first?.buffer,
                       ObjectIdentifier(frame.device.indexBuffer!.buffer))
        XCTAssertEqual(commands.encoders.last?.indexBindings.first?.offset, 256)
        complete(commands)
        let pixels = try readGraphicsRGBA8(context.backdrop, device: device)
        XCTAssertEqual(pixels, (0..<Int(size.width * size.height)).flatMap { _ in [0, 255, 0, 255] })
    }

    func testRingAndInteriorRecordSeparateDrawsWithSharedOperands() throws {
        let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(device.renderQueue()?.makeCommandBuffer()))
        commands.captureVertices = true
        let context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
            viewport: CGRect(origin: .zero, size: size), contentOffset: .zero,
            contentScaleFactor: 1, resolution: size, commandBuffer: commands))
        let frame = context.drawingBackend.renderFrame
        let pass = try XCTUnwrap(RBRenderPass(frame: frame, commandBuffer: commands,
            backdrop: context.backdrop, viewport: context.viewport,
            deviceResources: context.deviceResources, uploadBufferArena: context.uploadBufferArena,
            initialState: .clear))
        let positions: [Float2] = [
            (-1, 1), (1, 1), (1, -1), (-1, -1),
            (-0.5, 0.5), (0.5, 0.5), (0.5, -0.5), (-0.5, -0.5)
        ]
        let vertices = positions.map { _Vertex(position: $0, texcoord: (0, 0), color: (0, 1, 0, 1)) }
        XCTAssertTrue(pass.append(shader: .passPlane, vertices: vertices, blend: .opaque,
            state: SIMD2(2, pass.blendStateBits(opaque: true)), bounds: context.viewport,
            scissor: nil, read: 0, write: 2,
            indexDraws: frame.device.primitiveIndexDraws(hasInnerMesh: true)))
        let operations = try XCTUnwrap(pass.queue).operations
        XCTAssertEqual(operations.count, 2)
        XCTAssertEqual(operations.first?.bufferIDs, operations.last?.bufferIDs)
        XCTAssertEqual(operations.first?.indexBufferID, operations.last?.indexBufferID)
        XCTAssertTrue(commands.encoders.isEmpty)
        pass.finish()
        XCTAssertEqual(commands.encoders.last?.indexBindings.map(\.offset), [384, 404])
        XCTAssertEqual(commands.encoders.last?.indexDraws,
                       [[4, 0, 5, 1, 6, 2, 7, 3, 4, 0], [5, 4, 6, 7]])
        complete(commands)
        XCTAssertEqual(try readGraphicsRGBA8(context.backdrop, device: device),
                       (0..<Int(size.width * size.height)).flatMap { _ in [0, 255, 0, 255] })
    }

    func testCustomFillRegistersOnlySuccessfulArgumentsAndSharesPreparedDrawOperands() throws {
        let name = "custom_shading_variable_float"
        let bundleName = Bundle.module.bundleURL.lastPathComponent.replacingOccurrences(of: "VUITests", with: "VUI")
        let bundle = try XCTUnwrap(Bundle(url: Bundle.module.bundleURL.deletingLastPathComponent()
            .appendingPathComponent(bundleName)))
        let url = try XCTUnwrap(bundle.url(forResource: name + ".frag", withExtension: "spv", subdirectory: "SPIRV"))
        let source = ShaderLibrary(url: url)
        let function = ShaderFunction(library: source, name: name)
        let owner = RBDevice(device: device.device)
        weak var preparedFunction: RBFunction?
        var validPixels: [[UInt8]] = []
        let extent = CGSize(width: 128, height: 96)
        for valid in [true, false, true] {
            let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(device.renderQueue()?.makeCommandBuffer()))
            commands.captureVertices = true
            let frame = RBRenderFrame(device: owner.rbDevice, commandBuffer: commands)
            let context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                viewport: CGRect(origin: .zero, size: extent), contentOffset: .zero,
                contentScaleFactor: 1, resolution: extent, commandBuffer: commands, renderFrame: frame))
            context.clear(with: .clear)
            let path = UnevenRoundedRectangle(topLeadingRadius: 2, bottomLeadingRadius: 3,
                bottomTrailingRadius: 4, topTrailingRadius: 1, style: .circular)
                .path(in: CGRect(x: 1, y: 1, width: 126, height: 94))
            let shader = Shader(function: function, arguments: valid ? [.floatArray([0.25, 0.5, 0.75])] : [.float2(1, 2)])
            context.fill(path, with: .shader(shader))
            context.finish()
            let customEncoders = commands.encoders.filter { $0.drawBindings.contains { $0[2] != nil } }
            let draws = customEncoders.flatMap(\.indexBindings)
            if valid {
                XCTAssertEqual(frame.functionSnapshot.count, 2)
                let received = try XCTUnwrap(frame.functionSnapshot[1]).takeUnretainedValue()
                if let preparedFunction { XCTAssertTrue(received === preparedFunction) }
                else { preparedFunction = received }
                XCTAssertEqual(received.index, 1)
                XCTAssertEqual(received.frameID, frame.frameID)
                XCTAssertEqual(draws.map(\.offset), [384, 404])
                XCTAssertEqual(draws.map(\.instances), [1, 1])
                XCTAssertTrue(draws.allSatisfy { $0.buffer == ObjectIdentifier(frame.device.indexBuffer!.buffer) })
                let bindings = try XCTUnwrap(customEncoders.first).drawBindings
                XCTAssertEqual(bindings.count, 2)
                XCTAssertNotNil(bindings[0][2], "Pointer arguments must reach the storage-buffer descriptor set")
                XCTAssertEqual(bindings[0], bindings[1], "Both draws consume one fill's prepared bindings")
            } else {
                XCTAssertEqual(frame.functionSnapshot.count, 1)
                XCTAssertTrue(draws.isEmpty)
            }
            complete(commands)
            let pixels = try readGraphicsRGBA8(context.backdrop, device: device)
            if valid {
                XCTAssertTrue(pixels.contains { $0 != 0 })
                validPixels.append(pixels)
            } else { XCTAssertEqual(pixels, [UInt8](repeating: 0, count: Int(extent.width * extent.height) * 4)) }
        }
        XCTAssertEqual(validPixels.count, 2)
        XCTAssertEqual(validPixels.first, validPixels.last)
        withExtendedLifetime((source, function, owner)) {}
    }

    func testImagePreparationFailureKeepsFirstInfoAndSkipsFrameRegistration() throws {
        // Preserve portable resource-failure precedence while moving preparation.
        let context = try context()
        let name = "custom_image"
        let bundleName = Bundle.module.bundleURL.lastPathComponent.replacingOccurrences(of: "VUITests", with: "VUI")
        let bundle = try XCTUnwrap(Bundle(url: Bundle.module.bundleURL.deletingLastPathComponent()
            .appendingPathComponent(bundleName)))
        let url = try XCTUnwrap(bundle.url(forResource: name + ".frag", withExtension: "spv", subdirectory: "SPIRV"))
        let shader = RBShader(function: ShaderFunction(library: ShaderLibrary(url: url), name: name), options: [])
        let image = ImageTexture(context.backdrop)
        var value = RBCustomShader.Value()
        value.type = .image
        value.image = image
        value.count = 1
        shader.setArgument(value, at: 0)
        image.purgeResources(reason: .appTermination)
        let frame = context.drawingBackend.renderFrame
        let pass = try XCTUnwrap(context.beginRenderPass(enableStencil: false, enableMSAA: false))
        let vertices = [(-1 as Float, -1 as Float), (-1, 1), (1, -1), (1, -1), (-1, 1), (1, 1)]
            .map { _Vertex(position: $0, texcoord: (0, 0), color: (1, 1, 1, 1)) }
        func encode() -> RenderBackend.CustomShaderResult {
            context.drawingBackend.encodeCustomShaderCommand(renderPass: pass, closure: shader.closure,
                options: [], usage: .shapeStyle, boundingRect: context.viewport, sourceTexture: nil,
                stencil: .ignore, vertices: vertices, blendState: .opaque)
        }
        XCTAssertEqual(encode(), .failed)
        let library = try XCTUnwrap(frame.device.queue.sync {
            frame.device.functionLibraries[shader.library.library.identifier]?.library
        })
        let function = try XCTUnwrap(library.functions.values.first)
        XCTAssertEqual(function.info.params.first?.type, .texture)
        XCTAssertNil(function.backend)
        XCTAssertEqual(frame.functionSnapshot.count, 1)
        XCTAssertEqual(frame.textureSnapshot.count, 1)
        shader.setArgument(.init(type: .float, floats: [0.25]), at: 0)
        XCTAssertEqual(encode(), .rejectedArguments, "A failed image cannot replace the first argument signature")
        XCTAssertEqual(frame.functionSnapshot.count, 1)
        XCTAssertEqual(frame.textureSnapshot.count, 1)
        value.image = ImageTexture(context.backdrop)
        shader.setArgument(value, at: 0)
        XCTAssertEqual(encode(), .encoded)
        XCTAssertEqual(frame.functionSnapshot.count, 2)
        XCTAssertTrue(frame.functionSnapshot[1]?.takeUnretainedValue() === function)
        XCTAssertEqual(frame.textureSnapshot.count, 2)
        let state = RBRenderQueue.EncoderState(device: frame.device, textures: frame.textureSnapshot)
        XCTAssertTrue(state.texture(at: 1)?.texture === context.backdrop)
        pass.end()
        complete(context.commandBuffer)
        withExtendedLifetime(shader) {}
    }

    func testPathAndStrokeInstancesUseTheSameDeviceIndexBuffer() throws {
        let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(device.renderQueue()?.makeCommandBuffer()))
        commands.captureVertices = true
        let context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
            viewport: CGRect(origin: .zero, size: size), contentOffset: .zero,
            contentScaleFactor: 1, resolution: size, commandBuffer: commands))
        let frame = context.drawingBackend.renderFrame
        let shared = try XCTUnwrap(frame.device.indexBuffer)
        var path = Path()
        path.move(to: CGPoint(x: 2, y: 2))
        path.addLine(to: CGPoint(x: 20, y: 8))
        path.addLine(to: CGPoint(x: 3, y: 17))
        let points = try XCTUnwrap(RBStroke.polyline(path, style: .init(lineWidth: 2)))
        XCTAssertEqual(points.count, 5)
        path.closeSubpath()
        let buffer = try XCTUnwrap(RBPathAccumulator.buffer(
            for: path, transform: .identity, clip: context.viewport))
        let mask = try XCTUnwrap(RBPathMaskRenderer(context: context).renderCoverage(
            buffer, style: .init(), inverse: false, opacity: 1))
        let pass = try XCTUnwrap(context.beginRenderPass(viewport: context.viewport,
            renderTarget: mask, loadAction: .clear, clearColor: .clear,
            useStencil: false, useMSAA: false))
        XCTAssertTrue(context.encodeAnalyticStroke(renderPass: pass, points: points,
                                                   lineCap: .butt, smooth: true))
        pass.end()
        let bindings = commands.encoders.flatMap(\.indexBindings)
        XCTAssertEqual(bindings.map(\.buffer), Array(repeating: ObjectIdentifier(shared.buffer), count: 3))
        XCTAssertEqual(bindings.map(\.offset), [256, 256, 256])
        XCTAssertEqual(bindings.map(\.instances), [(buffer.edges + 12) / 13, 2, 3])
        XCTAssertEqual(commands.encoders.flatMap(\.indexDraws).map(\.count), [64, 4, 4])
        let registered = (0..<frame.bufferSnapshot.count).compactMap { frame.bufferSnapshot[$0] }
        XCTAssertEqual(registered.filter { $0.takeUnretainedValue() === shared }.count, 1)
        complete(commands)
    }

    func testBackendCommandsKeepBufferAliveAfterFrameRetiresAndOnResubmission() throws {
        let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
        var context: GraphicsContext? = try XCTUnwrap(GraphicsContext(
            sceneResources: SceneResources(), environment: .init(),
            viewport: CGRect(origin: .zero, size: size), contentOffset: .zero,
            contentScaleFactor: 1, resolution: size, commandBuffer: commands))
        context!.clear(with: .green)
        context!.finish()
        let target = context!.backdrop
        weak var frame = context!.drawingBackend.renderFrame
        weak var wrapper = frame!.bufferSnapshot[1]!.takeUnretainedValue()
        weak var buffer = wrapper!.buffer
        context = nil
        XCTAssertNil(frame)
        XCTAssertNil(wrapper)
        XCTAssertNotNil(buffer)
        let completed = DispatchSemaphore(value: 0)
        commands.addCompletedHandler { _ in completed.signal() }
        let expected: [UInt8] = (0..<Int(size.width * size.height)).flatMap { _ in [0, 255, 0, 255] }
        for _ in 0..<2 {
            XCTAssertTrue(commands.commit())
            XCTAssertEqual(completed.wait(timeout: .now() + 10), .success)
            XCTAssertEqual(try readGraphicsRGBA8(target, device: device), expected)
            XCTAssertNotNil(buffer)
        }
    }

    func testReusedTargetsCreateIndependentRootExecutionOwners() throws {
        let queue = try XCTUnwrap(device.renderQueue())
        let firstCommands = try XCTUnwrap(queue.makeCommandBuffer())
        let first = try XCTUnwrap(RenderBackend.makeRoot(resolution: size, commandBuffer: firstCommands))
        first.clear(color: .blue)
        complete(firstCommands)

        let secondCommands = try XCTUnwrap(queue.makeCommandBuffer())
        let second = try XCTUnwrap(RenderBackend.makeRoot(renderTargets: first.renderTargets,
                                                         commandBuffer: secondCommands))
        XCTAssertTrue(first.renderTargets === second.renderTargets)
        XCTAssertTrue(first.device === second.device)
        XCTAssertFalse(first.renderFrame === second.renderFrame)
        XCTAssertFalse(first.uploadBufferArena === second.uploadBufferArena)
        XCTAssertTrue(second.uploadBufferArena.frame === second.renderFrame)
        XCTAssertFalse(first.pathGeometryScratch === second.pathGeometryScratch)
        XCTAssertFalse(first.colorInfo === second.colorInfo)
        XCTAssertFalse((first.bindingSet1 as AnyObject) === (second.bindingSet1 as AnyObject))
        XCTAssertFalse((first.bindingSet2 as AnyObject) === (second.bindingSet2 as AnyObject))
        XCTAssertNil(second.renderPass)
        XCTAssertTrue((second.commandBuffer as AnyObject) === (secondCommands as AnyObject))

        // Reusing the destination neither clears it nor carries pending work
        // into the next submission. The new root explicitly selects its clear.
        let previous = try readGraphicsRGBA8(second.renderTargets.backdrop, device: device)
        XCTAssertEqual(previous, Array(repeating: [UInt8(0), 0, 255, 255],
                                       count: Int(size.width * size.height)).flatMap { $0 })
        second.clear(color: .green)
        complete(secondCommands)
        let following = try readGraphicsRGBA8(second.renderTargets.backdrop, device: device)
        XCTAssertEqual(following, Array(repeating: [UInt8(0), 255, 0, 255],
                                        count: Int(size.width * size.height)).flatMap { $0 })
    }

    func testColorPromotionCopiesLiveInputsAndKeepsDestinationOwners() throws {
        let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(device.renderQueue()?.makeCommandBuffer()))
        let backend = try XCTUnwrap(RenderBackend.makeRoot(resolution: size, commandBuffer: commands))
        var context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
            viewport: CGRect(origin: .zero, size: size), contentOffset: .zero,
            contentScaleFactor: 1, backend: backend))
        context.opacity = 0.5
        context.translateBy(x: 3, y: 4)
        let alias = context
        let state = context.storage.state
        let contents = context.storage.destinationList
        let targets = backend.renderTargets
        let stencil = targets.stencilBuffer
        let stencilMSAA = targets.stencilBufferMSAA
        let source = targets.source
        let backdrop = targets.backdrop
        let frame = backend.renderFrame
        let arena = backend.uploadBufferArena
        let colorInfo = backend.colorInfo
        let sourcePass = try XCTUnwrap(backend.beginRenderPass(viewport: context.viewport,
            renderTarget: source, loadAction: .clear, clearColor: .red,
            useStencil: false, useMSAA: false))
        sourcePass.end()
        let pending = try XCTUnwrap(backend.queuedRenderPass(viewport: context.viewport))
        XCTAssertTrue(pending.fill(SIMD4(0, 0, 1, 1), bounds: RBBounds(RBRect(context.viewport))))
        XCTAssertTrue(backend.renderPass === pending)

        XCTAssertTrue(context.preserveExtendedColor())
        XCTAssertNil(backend.renderPass)
        XCTAssertTrue(backend.renderTargets === targets)
        XCTAssertFalse(targets.source === source)
        XCTAssertFalse(targets.backdrop === backdrop)
        XCTAssertTrue(targets.stencilBuffer === stencil)
        XCTAssertTrue(targets.stencilBufferMSAA === stencilMSAA)
        XCTAssertEqual(targets.colorFormat, .rgba16Float)
        XCTAssertEqual(targets.renderTargetMSAA.pixelFormat, .rgba16Float)
        XCTAssertEqual(targets.colorSpace, .sRGB)
        XCTAssertEqual(backend.initialColorFormat, .rgba8Unorm)
        XCTAssertTrue(backend.renderFrame === frame)
        XCTAssertTrue(backend.uploadBufferArena === arena)
        XCTAssertTrue(backend.colorInfo === colorInfo)
        XCTAssertEqual(context.storage.state, state)
        XCTAssertTrue(context.storage.destinationList === contents)
        XCTAssertEqual(context.opacity, 0.5)
        XCTAssertEqual(context.transform, CGAffineTransform(translationX: 3, y: 4))
        XCTAssertTrue(alias.renderTargets === targets)
        XCTAssertEqual(alias.colorFormat, .rgba16Float)
        XCTAssertTrue(commands.encoders.allSatisfy(\.isCompleted))
        let encoderCount = commands.encoders.count
        XCTAssertTrue(backend.preserveExtendedColor())
        XCTAssertEqual(commands.encoders.count, encoderCount)
        complete(commands)

        let pixels = Int(size.width * size.height)
        XCTAssertEqual(try readGraphicsRGBA8(targets.source, device: device),
                       Array(repeating: [UInt8(255), 0, 0, 255], count: pixels).flatMap { $0 })
        XCTAssertEqual(try readGraphicsRGBA8(targets.backdrop, device: device),
                       Array(repeating: [UInt8(0), 0, 255, 255], count: pixels).flatMap { $0 })
    }

    func testBackendRejectsAFrameFromAnotherCommandBufferOnTheSameGPU() throws {
        let root = try context()
        let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
        XCTAssertNil(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
            viewport: root.viewport, contentOffset: .zero, contentScaleFactor: 1,
            resolution: size, commandBuffer: commands, renderFrame: root.drawingBackend.renderFrame))
        root.finish()
        complete(root.commandBuffer)
    }

    func testQueuesReceiveDistinctLogicalDevicesOnTheSameGPU() throws {
        let owners = [RBDevice(device: device.device), RBDevice(device: device.device)]
        let queueKey = DispatchSpecificKey<Int>()
        for (index, owner) in owners.enumerated() {
            owner.rbDevice.queue.setSpecific(key: queueKey, value: index + 100)
            owner.rbDevice.encoderQueue.setSpecific(key: queueKey, value: index)
        }
        let frames = owners.map { RBRenderFrame(device: $0.rbDevice) }
        var received: [ObjectIdentifier] = []
        for (index, frame) in frames.enumerated() {
            let queue = frame.acquireQueue()
            queue.operations.append(.init(
                bounds: CGRect(x: 0, y: 0, width: 1, height: 1), state: .zero,
                scissor: nil, indexBufferID: 2, bufferIDs: [], read: 0, write: 0,
                encode: { state in
                    XCTAssertEqual(DispatchQueue.getSpecific(key: queueKey), index)
                    received.append(ObjectIdentifier(state.device))
                }))
            frame.encode(queue)
            XCTAssertNil(DispatchQueue.getSpecific(key: queueKey))
            XCTAssertTrue(frame.acquireQueue() === queue)
            XCTAssertTrue(queue.operations.isEmpty)
        }
        XCTAssertEqual(received, owners.map { ObjectIdentifier($0.rbDevice) })
        XCTAssertNotEqual(received[0], received[1])
        withExtendedLifetime(owners) {}
    }

    func testEncodingReleasesCommandCapturesBeforeReturningQueueToPool() {
        final class Payload {
            let released: () -> Void
            init(released: @escaping () -> Void) { self.released = released }
            deinit { released() }
        }
        let owner = RBDevice(device: device.device)
        let queueKey = DispatchSpecificKey<Int>()
        owner.rbDevice.encoderQueue.setSpecific(key: queueKey, value: 1)
        let frame = RBRenderFrame(device: owner.rbDevice)
        var events: [String] = []
        var payload: Payload? = Payload {
            XCTAssertEqual(DispatchQueue.getSpecific(key: queueKey), 1)
            events.append("released")
        }
        weak let retained = payload
        let queue = frame.acquireQueue()
        queue.operations.append(.init(
            bounds: .zero, state: .zero, scissor: nil, indexBufferID: 2,
            bufferIDs: [], read: 0, write: 0, encode: { [payload] state in
                XCTAssertTrue(state.device === owner.rbDevice)
                XCTAssertEqual(DispatchQueue.getSpecific(key: queueKey), 1)
                XCTAssertNotNil(payload)
                events.append("encoded")
            }))
        payload = nil
        XCTAssertNotNil(retained)
        frame.encode(queue)
        events.append("returned")
        XCTAssertNil(retained)
        XCTAssertEqual(events, ["encoded", "released", "returned"])
        let reused = frame.acquireQueue()
        XCTAssertTrue(reused === queue)
        XCTAssertTrue(reused.operations.isEmpty)
        frame.encode(reused)
        XCTAssertEqual(events, ["encoded", "released", "returned"])
        withExtendedLifetime(owner) {}
    }

    func testFrameAndEncoderStateBorrowTheLogicalDevice() {
        var owner: RBDevice? = RBDevice(device: device.device)
        weak let logical = owner?.rbDevice
        let frame = RBRenderFrame(device: owner!.rbDevice)
        let state = RBRenderQueue.EncoderState(device: owner!.rbDevice)
        XCTAssertTrue(frame.device === logical)
        XCTAssertTrue(state.device === logical)
        owner = nil
        XCTAssertNil(logical)
        withExtendedLifetime((frame, state)) {}
    }

    func testBackendRetainsAnExplicitLogicalDeviceWithoutItsWrapper() throws {
        var owner: RBDevice? = RBDevice(device: device.device)
        weak let wrapper = owner
        weak let logical = owner?.rbDevice
        let frame = try frame(owner!.rbDevice)
        var root: GraphicsContext? = try context(frame: frame)
        owner = nil
        XCTAssertNil(wrapper)
        XCTAssertNotNil(logical)
        XCTAssertTrue(root!.drawingBackend.device === logical)
        let child = try XCTUnwrap(root!.makeLayerContext())
        XCTAssertTrue(child.drawingBackend.device === logical)
        XCTAssertTrue(child.drawingBackend.renderFrame === frame)
        root = nil
        XCTAssertNotNil(logical)
        child.finish()
        complete(child.commandBuffer)
        withExtendedLifetime(child) {}
    }

    @MainActor
    func testApplicationDrawingSharesTheCompileOwnerAndPreservesExplicitOwners() throws {
        // A preexisting standalone resource adapter must not select the
        // application's logical owner by the physical GPU alone.
        let standalone = try context()
        let previous = appContext
        appContext = StyleTestAppContext(graphicsDeviceContext: device)
        defer { appContext = previous }
        let application = try context()
        let shared = RBDevice.sharedDevice(device.device)
        XCTAssertTrue(application.drawingBackend.device === shared.rbDevice)
        XCTAssertFalse(standalone.drawingBackend.device === shared.rbDevice)
        let explicit = RBDevice(device: device.device)
        let selected = try context(frame: frame(explicit.rbDevice))
        XCTAssertTrue(selected.drawingBackend.device === explicit.rbDevice)
        XCTAssertFalse(selected.drawingBackend.device === shared.rbDevice)
        for drawing in [standalone, application, selected] {
            drawing.finish()
            complete(drawing.commandBuffer)
        }
    }

    func testDetachedPassRetainsTheExplicitDeviceUntilEncodingFinishes() throws {
        weak var logical: RBDevice.Device?
        weak var wrapper: RBDevice?
        weak var storage: GraphicsContext.Storage?
        func prepare() throws -> (RBRenderPass, CommandBuffer, Texture) {
            let owner = RBDevice(device: device.device)
            wrapper = owner
            logical = owner.rbDevice
            var root = try context(frame: frame(owner.rbDevice))
            storage = root.storage
            root.addFilter(.alphaThreshold(min: 0.25, max: 0.75, color: .red))
            root.fill(Path(CGRect(x: 2, y: 2, width: 6, height: 5)),
                      with: .color(.white.opacity(0.5)), style: .init(antialiased: false))
            return (try XCTUnwrap(root.drawingBackend.renderPass), root.commandBuffer,
                    root.renderTargets.backdrop)
        }
        var (pass, commands, target): (RBRenderPass?, CommandBuffer?, Texture) = try prepare()
        XCTAssertNil(wrapper)
        XCTAssertNil(storage)
        XCTAssertNotNil(logical)
        XCTAssertTrue(pass!.device === logical)
        XCTAssertTrue(pass!.frame.device === logical)
        pass!.finish()
        complete(commands!)
        let pixels = try readGraphicsRGBA8(target, device: device)
        XCTAssertTrue(pixels.contains { $0 != 0 })
        pass = nil
        // The retained portable command buffer keeps its completion callback
        // for recommit. Its logical Device capture is distinct from the pass.
        XCTAssertNotNil(logical)
        commands = nil
        XCTAssertNil(logical)
    }

    func testNestedChildTargetsShareResourceIDsAndQueuePool() throws {
        let root = try context()
        let layer = try XCTUnwrap(root.makeLayerContext())
        let sized = try XCTUnwrap(root.makeLayerContext(CGSize(width: 12, height: 10)))
        let nested = try XCTUnwrap(layer.makeLayerContext(pixelExtent: CGRect(x: 1, y: 2, width: 9, height: 7)))
        let independent = try context()
        let frame = root.drawingBackend.renderFrame
        XCTAssertTrue(frame.device === root.drawingBackend.device)
        XCTAssertTrue(frame.device === root.deviceResources.renderDevice.rbDevice)
        let first = try XCTUnwrap(root.makeBuffer([UInt32(1)]))
        let separate = try XCTUnwrap(RBBuffer(buffer: try XCTUnwrap(device.device.makeBuffer(
            length: 32, storageMode: .shared, cpuCacheMode: .defaultCache))))
        let firstID = frame.bufferID(first.resource)
        for child in [layer, sized, nested] {
            let childFrame = child.drawingBackend.renderFrame
            XCTAssertTrue(frame === childFrame)
            XCTAssertFalse(root.drawingBackend === child.drawingBackend)
            XCTAssertFalse(root.renderTargets === child.renderTargets)
            XCTAssertTrue(root.uploadBufferArena === child.uploadBufferArena)
            XCTAssertTrue(root.pathGeometryScratch === child.pathGeometryScratch)
            XCTAssertTrue(root.drawingBackend.colorInfo === child.drawingBackend.colorInfo)
            XCTAssertFalse((root.bindingSet1 as AnyObject) === (child.bindingSet1 as AnyObject))
            XCTAssertFalse((root.bindingSet2 as AnyObject) === (child.bindingSet2 as AnyObject))
            XCTAssertNotEqual(root.storage.state, child.storage.state)
            XCTAssertFalse(root.storage.destinationList === child.storage.destinationList)
            XCTAssertEqual(childFrame.bufferID(first.resource), firstID)
            let otherID = childFrame.bufferID(separate)
            XCTAssertNotEqual(otherID, firstID)
            XCTAssertEqual(frame.bufferID(separate), otherID)
            let queued = frame.acquireQueue()
            frame.encode(queued)
            let reused = childFrame.acquireQueue()
            XCTAssertTrue(queued === reused)
            XCTAssertTrue(reused.operations.isEmpty)
            childFrame.encode(reused)
        }
        XCTAssertFalse(frame === independent.drawingBackend.renderFrame)
        let independentFrame = independent.drawingBackend.renderFrame
        // This context has already uploaded its clear. A new resource gets the
        // next table index, independently of the root's registered resources.
        let nextIndex = UInt32(independentFrame.bufferSnapshot.count)
        XCTAssertEqual(independentFrame.bufferID(separate), nextIndex)
        XCTAssertTrue(independentFrame.bufferSnapshot[Int(nextIndex)]!.takeUnretainedValue() === separate)
        root.finish()
        independent.finish()
        complete(root.commandBuffer)
        complete(independent.commandBuffer)
    }

    func testFilterInputCopiesPreserveQueuedSourceWork() throws {
        for blur in [false, true] {
            var expected: [UInt8]?
            for explicitlyFinished in [true, false] {
                let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(device.renderQueue()?.makeCommandBuffer()))
                var root = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                    viewport: CGRect(origin: .zero, size: size), contentOffset: .zero,
                    contentScaleFactor: 1, resolution: size, commandBuffer: commands))
                root.clear(with: .blue)
                if blur { root.addFilter(.blur(radius: 1)) }
                else { root.addFilter(.shadow(color: .red, radius: 1, x: -3, y: 1)) }
                let parent = try XCTUnwrap(root.drawingBackend.queuedRenderPass(viewport: root.viewport))
                XCTAssertTrue(parent.fill(SIMD4(1, 0, 0, 1), bounds: RBBounds(RBRect(root.viewport))))
                if explicitlyFinished { root.finish() }
                var states: [CommandBufferStatus] = []
                commands.onCreateRenderEncoder = { states.append(commands.status) }
                XCTAssertTrue(root.drawWithExtendedFilterInput(
                    bounds: CGRect(x: -4, y: 2, width: 12, height: 8),
                    minimumScale: blur ? 1 : nil, requiresInputLayer: true
                ) { input in
                    if blur {
                        guard let pass = input.drawingBackend.queuedRenderPass(viewport: input.viewport)
                        else { return XCTFail("Missing input pass") }
                        XCTAssertTrue(pass.fill(SIMD4(0, 1, 0, 1), bounds: RBBounds(RBRect(input.viewport))))
                        if explicitlyFinished { input.finish() }
                    }
                })
                root.finish()
                commands.onCreateRenderEncoder = nil
                XCTAssertTrue(states.allSatisfy { $0 == .ready },
                              "blur: \(blur), explicit: \(explicitlyFinished)")
                XCTAssertTrue(commands.encoders.allSatisfy(\.isCompleted))
                complete(commands)
                let pixels = try readGraphicsRGBA8(root.backdrop, device: device)
                if let expected {
                    XCTAssertEqual(pixels, expected, "Deferred source work, blur: \(blur)")
                } else {
                    expected = pixels
                }
            }
        }
    }

    func testLayerCopiesFinishOpenSourceEncodersBeforePromotion() throws {
        for projective in [false, true] {
            var expected: [UInt8]?
            for explicitlyFinished in [true, false] {
                let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(device.renderQueue()?.makeCommandBuffer()))
                let root = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                    viewport: CGRect(origin: .zero, size: size), contentOffset: .zero,
                    contentScaleFactor: 1, resolution: size, commandBuffer: commands))
                root.clear(with: .blue)
                var states: [CommandBufferStatus] = []
                commands.onCreateRenderEncoder = { states.append(commands.status) }
                var sourceBackend: RenderBackend?
                let content: (GraphicsContext) -> Void = { input in
                    sourceBackend = input.drawingBackend
                    XCTAssertTrue(input.preserveExtendedColor())
                    guard let pass = input.drawingBackend.queuedRenderPass(viewport: input.viewport)
                    else { return XCTFail("Missing layer pass") }
                    for _ in 0..<1025 {
                        XCTAssertTrue(pass.fill(SIMD4(0, 1, 0, 1), bounds: RBBounds(RBRect(input.viewport))))
                    }
                    XCTAssertEqual(commands.encoders.last?.isCompleted, false)
                    if explicitlyFinished { input.finish() }
                }
                if projective {
                    root.drawProjectiveLayer(transform: .init(), contentBounds: root.viewport, content: content)
                } else {
                    root.drawLayer(in: root.viewport) { input, _ in content(input) }
                }
                // Preserve the failure observation, then drain retained source
                // work so a regression cannot trap during Frame retirement.
                XCTAssertTrue(commands.encoders.allSatisfy(\.isCompleted))
                sourceBackend?.finish()
                root.finish()
                commands.onCreateRenderEncoder = nil
                XCTAssertTrue(states.allSatisfy { $0 == .ready },
                              "projective: \(projective), explicit: \(explicitlyFinished)")
                XCTAssertTrue(commands.encoders.allSatisfy(\.isCompleted))
                complete(commands)
                let pixels = try readGraphicsRGBA8(root.backdrop, device: device)
                if let expected {
                    XCTAssertEqual(pixels, expected, "Deferred source encoder, projective: \(projective)")
                } else {
                    expected = pixels
                    XCTAssertEqual(pixels, Array(repeating: [UInt8(0), 255, 0, 255],
                                                 count: Int(size.width * size.height)).flatMap { $0 })
                }
            }
        }
    }

    func testPaddedBlurAndFilterInputsUseTheReceivingFrame() throws {
        for blur in [true, false] {
            var root = try context()
            if blur { root.addFilter(.blur(radius: 1)) }
            else { root.addFilter(.shadow(color: .red, radius: 1, x: -3, y: 1)) }
            let frame = root.drawingBackend.renderFrame
            var calls = 0
            XCTAssertTrue(root.drawWithExtendedFilterInput(
                bounds: CGRect(x: -4, y: 2, width: 12, height: 8),
                minimumScale: blur ? 1 : nil, requiresInputLayer: true
            ) { input in
                calls += 1
                XCTAssertTrue(input.drawingBackend.hasExtendedFilterInput)
                XCTAssertTrue(input.drawingBackend.renderFrame === frame)
                XCTAssertFalse(input.drawingBackend === root.drawingBackend)
                XCTAssertFalse(input.renderTargets === root.renderTargets)
                XCTAssertTrue(input.uploadBufferArena === root.uploadBufferArena)
                XCTAssertTrue(input.pathGeometryScratch === root.pathGeometryScratch)
                XCTAssertTrue(input.drawingBackend.colorInfo === root.drawingBackend.colorInfo)
                XCTAssertFalse((input.bindingSet1 as AnyObject) === (root.bindingSet1 as AnyObject))
                XCTAssertFalse((input.bindingSet2 as AnyObject) === (root.bindingSet2 as AnyObject))
                XCTAssertNotEqual(input.storage.state, root.storage.state)
                let nested = input.makeLayerContext()
                XCTAssertNotNil(nested)
                XCTAssertTrue(nested?.drawingBackend.renderFrame === frame)
                input.fill(Path(CGRect(x: 0, y: 3, width: 4, height: 4)), with: .color(.white))
            })
            XCTAssertEqual(calls, 1)
            root.finish()
            complete(root.commandBuffer)
        }
    }

    func testChildDestinationsKeepSeparateStateAndExecutionFlags() throws {
        var root = try context()
        root.opacity = 0.4
        root.translateBy(x: 2, y: 3)
        root.addFilter(.brightness(0.2))
        root.clip(to: Path(ellipseIn: CGRect(x: 1, y: 1, width: 12, height: 10)))
        root.drawingBackend.hasExtendedFilterInput = true
        root.drawingBackend.fragmentOutputOffset = CGPoint(x: 7, y: 9)
        let originalState = root.storage.state
        let originalOpacity = root.opacity
        let originalClip = root.storage.state.pointee.clip
        let originalStyle = root.storage.state.pointee.style
        XCTAssertNotNil(originalClip)
        XCTAssertNotNil(originalStyle)

        var mask = try XCTUnwrap(root.makeLayerContext(copiesLayerContents: false,
            discardsColor: true, sharingResourcesFrom: root.storage))
        let layer = try XCTUnwrap(root.makeLayerContext())
        XCTAssertTrue(mask.storage.shared === root.storage.shared)
        XCTAssertFalse(layer.storage.shared === root.storage.shared)
        XCTAssertFalse(mask.storage.destinationList === root.storage.destinationList)
        XCTAssertNotEqual(mask.storage.state, originalState)
        XCTAssertNil(mask.storage.state.pointee.clip)
        XCTAssertNil(mask.storage.state.pointee.style)
        XCTAssertEqual(mask.deviceClipBoundingRect, root.deviceClipBoundingRect)
        XCTAssertEqual(mask.transform, .identity)
        XCTAssertEqual(mask.opacity, 1)
        XCTAssertEqual(mask.colorFormat, .rgba16Float)
        XCTAssertEqual(layer.colorFormat, .rgba8Unorm)
        XCTAssertTrue(mask.drawingBackend.discardsColor)
        XCTAssertFalse(layer.drawingBackend.discardsColor)
        XCTAssertFalse(mask.drawingBackend.copiesLayerContents)
        XCTAssertTrue(layer.drawingBackend.copiesLayerContents)
        for child in [mask, layer] {
            XCTAssertFalse(child.drawingBackend.hasExtendedFilterInput)
            XCTAssertEqual(child.drawingBackend.fragmentOutputOffset, .zero)
            XCTAssertNil(child.drawingBackend.customFilterReceiver)
            XCTAssertTrue(child.drawingBackend.renderFrame === root.drawingBackend.renderFrame)
        }
        mask.clip(to: Path(CGRect(x: 2, y: 2, width: 4, height: 4)))
        mask.addFilter(.contrast(0.5))
        mask.opacity = 0.2
        XCTAssertEqual(root.storage.state, originalState)
        XCTAssertTrue(root.storage.state.pointee.clip === originalClip)
        XCTAssertTrue(root.storage.state.pointee.style === originalStyle)
        XCTAssertEqual(root.opacity, originalOpacity)
        XCTAssertNil(layer.storage.state.pointee.clip)
        XCTAssertNil(layer.storage.state.pointee.style)
        XCTAssertEqual(layer.opacity, 1)
        complete(root.commandBuffer)
    }

    func testRejectedChildExtentLeavesParentPassPending() throws {
        var root = try context()
        root.addFilter(.alphaThreshold(min: 0.25, max: 0.75, color: .red))
        root.fill(Path(CGRect(x: 1, y: 1, width: 4, height: 4)),
                  with: .color(.white.opacity(0.5)), style: .init(antialiased: false))
        let pending = try XCTUnwrap(root.drawingBackend.renderPass)
        let targets = root.renderTargets
        let state = root.storage.state
        XCTAssertNil(root.makeLayerContext(CGSize(width: 0.4, height: 4)))
        XCTAssertNil(root.makeLayerContext(pixelExtent: CGRect(x: 0, y: 0, width: 0.75, height: 4)))
        XCTAssertTrue(root.drawingBackend.renderPass === pending)
        XCTAssertFalse(pending.isFinished)
        XCTAssertTrue(root.renderTargets === targets)
        XCTAssertEqual(root.storage.state, state)
        let child = try XCTUnwrap(root.makeLayerContext())
        XCTAssertTrue(pending.isFinished)
        XCTAssertNil(root.drawingBackend.renderPass)
        XCTAssertTrue(child.drawingBackend.renderFrame === pending.frame)
        complete(root.commandBuffer)
        let pixels = try readGraphicsRGBA8(targets.backdrop, device: device)
        XCTAssertTrue(pixels.contains { $0 != 0 })
    }

    func testChildPendingPassRetainsSharedFrameAfterBothContextsRelease() throws {
        let reference = try retainedChild(releaseContexts: false)
        let released = try retainedChild(releaseContexts: true)
        XCTAssertEqual(reference, released)
        XCTAssertTrue(released.contains { $0 != 0 })
    }

    private func retainedChild(releaseContexts: Bool) throws -> [UInt8] {
        weak var parentStorage: GraphicsContext.Storage?
        weak var childStorage: GraphicsContext.Storage?
        weak var weakFrame: RBRenderFrame?
        func prepare() throws -> (CommandBuffer, RBRenderPass, Texture, [GraphicsContext]) {
            var parent = try context()
            parentStorage = parent.storage
            parent.addFilter(.alphaThreshold(min: 0.25, max: 0.75, color: .red))
            parent.fill(Path(CGRect(x: 1, y: 1, width: 4, height: 4)),
                        with: .color(.white.opacity(0.5)), style: .init(antialiased: false))
            let parentPass = try XCTUnwrap(parent.drawingBackend.renderPass)
            XCTAssertFalse(parentPass.isFinished)
            var child = try XCTUnwrap(parent.makeLayerContext())
            XCTAssertTrue(parentPass.isFinished)
            XCTAssertNil(parent.drawingBackend.renderPass)
            childStorage = child.storage
            weakFrame = parent.drawingBackend.renderFrame
            XCTAssertTrue(child.drawingBackend.renderFrame === weakFrame)
            child.addFilter(.alphaThreshold(min: 0.25, max: 0.75, color: .red))
            child.fill(Path(CGRect(x: 2, y: 2, width: 6, height: 5)),
                       with: .color(.white.opacity(0.5)), style: .init(antialiased: false))
            return (parent.commandBuffer, try XCTUnwrap(child.drawingBackend.renderPass),
                    child.renderTargets.backdrop, releaseContexts ? [] : [parent, child])
        }
        let (commands, retainedPass, target, contexts) = try prepare()
        XCTAssertFalse(retainedPass.isFinished)
        if releaseContexts {
            XCTAssertNil(parentStorage)
            XCTAssertNil(childStorage)
        }
        XCTAssertNotNil(weakFrame)
        XCTAssertTrue(retainedPass.frame === weakFrame)
        retainedPass.finish()
        XCTAssertTrue(retainedPass.isFinished)
        complete(commands)
        let pixels = try readGraphicsRGBA8(target, device: device)
        withExtendedLifetime(contexts) {}
        return pixels
    }

    func testNativeLayerAndFilterOutputsAcrossReplayAndMSAA() throws {
        for scene in 0..<6 {
            let compressed = try XCTUnwrap(Data(base64Encoded: frameReferences[scene]))
            let stream = OutputStream.toMemory()
            guard case .success = decompress(input: InputStream(data: compressed), output: stream, algorithm: .zstd)
            else { return XCTFail("Invalid frame reference") }
            let reference = Array(try XCTUnwrap(stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data))
            var variants: [[UInt8]] = []
            for msaa in [false, true] {
                for recorded in [false, true] {
                    var root = try context()
                    root.environment.disableMSAA = !msaa
                    if recorded {
                        var recording = root.recordingContext(size: size)
                        framePaint(&recording, scene: scene)
                        recording.recording!.moveContents().draw(in: root)
                    } else { framePaint(&root, scene: scene) }
                    let target = root.backdrop
                    complete(root.commandBuffer)
                    let pixels = try readGraphicsRGBA8(target, device: device)
                    variants.append(pixels)
                    XCTAssertEqual(pixels.count, reference.count)
                    let maximum = zip(pixels, reference).map { abs(Int($0) - Int($1)) }.max()!
                    XCTAssertLessThanOrEqual(maximum, 2, "scene \(scene), recorded \(recorded), msaa \(msaa)")
                    if let folder = ProcessInfo.processInfo.environment["VUI_RENDER_FRAME_CAPTURE_DIRECTORY"] {
                        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
                        try Data(pixels).write(to: URL(fileURLWithPath: folder).appendingPathComponent(
                            "scene-\(scene)-recorded-\(recorded)-msaa-\(msaa).rgba"))
                    }
                }
            }
            for pixels in variants.dropFirst() { XCTAssertEqual(pixels, variants[0], "scene \(scene)") }
        }
    }
}

private func frameThreshold(_ context: inout GraphicsContext, x: CGFloat = 3) {
    context.addFilter(.alphaThreshold(min: 0.25, max: 0.75, color: .red))
    context.fill(Path(CGRect(x: x, y: 3, width: 11, height: 10)),
                 with: .color(.white.opacity(0.5)), style: .init(antialiased: false))
}

private func framePaint(_ context: inout GraphicsContext, scene: Int) {
    context.fill(Path(CGRect(x: 0, y: 0, width: 24, height: 20)),
                 with: .color(.blue.opacity(0.3)), style: .init(antialiased: false))
    switch scene {
    case 0:
        frameThreshold(&context)
    case 1:
        context.drawLayer { layer in frameThreshold(&layer) }
    case 2:
        context.drawLayer { layer in
            layer.opacity = 0.7
            layer.addFilter(.blur(radius: 1))
            frameThreshold(&layer)
        }
    case 3:
        context.clipToLayer { layer in frameThreshold(&layer) }
        context.fill(Path(CGRect(x: 1, y: 1, width: 22, height: 18)), with: .color(.green))
    case 4:
        context.drawLayer { outer in
            outer.opacity = 0.6
            outer.addFilter(.blur(radius: 1))
            outer.drawLayer { inner in
                inner.addFilter(.blur(radius: 1))
                frameThreshold(&inner)
            }
            frameThreshold(&outer, x: 9)
        }
    case 5:
        context.drawLayer { layer in
            layer.addFilter(.blur(radius: 1))
            frameThreshold(&layer)
        }
        context.drawLayer { layer in
            layer.addFilter(.blur(radius: 1))
            frameThreshold(&layer, x: 9)
        }
    default: fatalError()
    }
}


private let frameReferences = [
    "KLUv/WCABn0BAIAAKU1NjzFEsf44PP7/ODz/CQCZrgopu2QVGismRBtDBb5EW1fI1TpBQPIS6iUC",
    "KLUv/WCABn0BAIAAKU1NjzFEsf44PP7/ODz/CQCZrgopu2QVGismRBtDBb5EW1fI1TpBQPIS6iUC",
    "KLUv/WCABnUIALQJAClNTQEDKU1PAilNTwYpTVEIKk1TCipMVAspTQcpTFIBCypMVR4qS2IuK0ptNCxKcTUsSnIyLEpwJStLZxAqTFgBKU1NHStLYUstSIFuMEaaezBFon0wRaR8MEWjdjBGn1guR4oIKU1SBAkqTFMuLEptbi9GmpkyQ7imM0LBqDNCwqeeM0O8CipNVDQtSnHBsTRBybKzNEHKqKUwoGGiaEk5ZuQYMA7BTHIOlZtaoyW6j5MpHiFNPXZPfdROOt6nmlAaBy1ZWPw8VgkiTIPjlC37hevZnrW3V22Tx2G7CFsFPgJdsp71B3CGVMZJzq3eR+4cFAqxyJBPtkbLTdd3XetnBv//ibtGUuBVZg==",
    "KLUv/WCABk0BAGAAKU1NHYJUsTTHWf8IgHCjxQOZrpqyS1Y1Vsx8Y6hbrVyt8wFJCfX+",
    "KLUv/WCABv0TAHQbAClNTQECKU1OAylNTwQqTVAFKVEGAylNTgIAAilNT08GKUxRCypNVREqTFkUKkxbFSpLXBYXKktdGSpLXxwrS2FgGypMYBcqTF1YDClNVQopTVMJCClMU04QHytLYywsSmwzLEpxNixJczgsSnQ/LUp4Sy1JgVYuSIhYLkiLVEouSIE+LUl4NC1JcS8sSm4uLEptKyxKayAOKkxXOixJdVAuSIVcL0eOYS9HkGUvRpNyMEWciTFDrZwzQrqgMkK9nDJCuo8yRLF/MEWmnW0vRplrL0aXZS9Hk0stSIEHKU1SAwQpTFAsLEtsUC1HhW4vRpp9MESlgzFEqIcxRKyWMkO2sTNBycM1QdXGNEDYwTRB1LU0QcukM0LAmDJDt5IyRLOQiAgpTVN9MEWljjFEsKczQsHANEDTzzU/3tE1QN/LNUDbvjVB0q4zQcagM0O9mjJDuWsvRpgJURQrTFs2LEpzgjFFqJecMkO6qjNCxMM0QNXSNj/g1DY/4c01P92vM0LHoTJCvpuZsjdiL0aRqZQyQ7SdMkO7qzNCxcQ0QNbODClMFxgaHR0qSmFUCgFRBylMUggETFuowT2Aq4QhKCBQGMZwiIAQrjpCeqFAUREJyCSUGErKq6w5BjH0TJ/nOvKL660yWtYA9+ObE6dtvMlZPDKX5mfhfSLv99nlDFYzjr3zPBLzR9jlxxLkR3EX49D8SJXPtIx5WbYBhfuCKRrHX9fYidmS8ZG7KD8WvESuOuM6A5z31m5doHPttfZYLRWn6MHSs/XCQ6OZT7EOLz9ut7kgjOiXoQYB1b3O5Wu7sq76OB/KIflqaElR5Yc/MF3/TsafX3RjFxOfAQ==",
    "KLUv/WCABpULADQNAClNTQEpTU4CKU1PBClNUAopTFQOKkxXDypNWBAqTVkSKk1aFytNXRorTGAbK0tgXxIrTVkQFypLXTUsSnJILUh/TC5Igk4uSINXL0iKai9Gl3owRaJ/MEamejFFolcuR4oLKU1VfTBEpKgzQsKxNEHJsjNBybQzQcu/NUDS0jU/4OE3PurmNj3t4TY+6r80QNK0NEHLyg4qTVfiNz/r7zg+9PA3PvXxNz729Dg++Pk3Pfv9OD3+/jg8/vk4Pfv0OD338Tc99f45Pf7/ODz//rM9/kyowV5kCEBEXBAEACDAGIOYMGJ4BshYI2RCFFo4+d/pGom7jtFS+XGS/wjp9th+P6ofdlwuZ+zhbv4N+Lyn0OVXT6T9NsecLDFgn78HIMBy950nHr7RWR7SHzu1ZJitqbsMj/UxHIgxm0wuNbD3eTnX6zGKr/ubiZdDbOrhj5AYre2cWWXB8C3rbtf/0QRZbcu29eR6NAd8Ah2BLwU=",
]
