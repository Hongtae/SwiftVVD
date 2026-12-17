import Foundation
import VVD
import XCTest
@testable import VUI

final class RBRenderGroupTests: GraphicsDeviceTestCase {
    private final class Renderer: RBFilter.MultipassRenderer {
        let blur: RBFilter.BlurRenderer
        var visit: (RBDisplayList.RenderState, RBRenderPass, Int, SIMD2<Int32>, Texture, SIMD2<Int32>) -> Void = { _, _, _, _, _, _ in }
        var rejects = false
        init(size: SIMD2<Int32>) {
            blur = .init(radii: SIMD2(repeating: 2), size: SIMD2(Int(size.x), Int(size.y)))
        }
        func render(_ state: RBDisplayList.RenderState, in pass: RBRenderPass,
                    index: Int, origin: SIMD2<Int32>, source: RBTexture,
                    sourceOrigin: SIMD2<Int32>, flags: UInt32) -> Bool? {
            visit(state, pass, index, origin, source.texture, sourceOrigin)
            return rejects ? nil : blur.render(state, in: pass, index: index, origin: origin,
                                               source: source, sourceOrigin: sourceOrigin, flags: flags)
        }
    }

    private func resources(_ device: GraphicsDevice) throws -> RenderDeviceResources {
        // Keep both store formats for each tested pipeline. Unrelated Path and
        // custom shaders would make optional capabilities a test requirement.
        let root = URL(fileURLWithPath: #filePath).resolvingSymlinksInPath().deletingLastPathComponent()
            .appendingPathComponent("../../../../Sources/VUI/Resources/Shaders/SPIRV").standardized
        func function(_ name: String) throws -> VVD.ShaderFunction {
            let source = try XCTUnwrap(SPIRVModule(data: Data(contentsOf: root.appendingPathComponent(name + ".spv"))))
            let entry = try XCTUnwrap(source.functions.first)
            return try XCTUnwrap(device.makeShaderModule(from: source)?.makeFunction(name: entry.name, stage: entry.stage))
        }
        let vertex = try function("default_vertex.vert")
        let projective = try function("projective.vert")
        let color = try function("vertex_color.frag")
        let plane = try function("pass_plane.frag")
        let planeUnorm8 = try function("pass_plane_unorm8.frag")
        let blur = try function("task_blur.rte16.p16c.frag")
        let matrix = try function("task_color_matrix.rte16.frag")
        let matrixUnorm8 = try function("task_color_matrix_unorm8.rte16.frag")
        let sampler = try XCTUnwrap(device.makeSamplerState(descriptor: SamplerDescriptor(minFilter: .linear, magFilter: .linear)))
        let pixel = try XCTUnwrap(device.makeSamplerState(descriptor: SamplerDescriptor(
            minFilter: .linear, magFilter: .linear, normalizedCoordinates: false)))
        let texture = try XCTUnwrap(device.makeTexture(descriptor: TextureDescriptor(
            textureType: .type2D, pixelFormat: .r8Unorm, width: 1, height: 1, usage: .sampled)))
        let buffer = try XCTUnwrap(device.makeBuffer(length: 16, storageMode: .shared, cpuCacheMode: .defaultCache))
        let tableBytes = RBColorTransferTables.shared.values.withUnsafeBytes { Data($0) }
        let tables = try XCTUnwrap(device.makeBuffer(length: tableBytes.count,
            storageMode: .shared, cpuCacheMode: .defaultCache))
        let tableContents = try XCTUnwrap(tables.contents())
        tableBytes.withUnsafeBytes {
            tableContents.copyMemory(from: $0.baseAddress!, byteCount: $0.count)
        }
        tables.flush()
        return RenderDeviceResources(device: device, shaderFunctions: [
            .passPlane: .init(vertexFunction: vertex,
                          fragmentFunction: plane,
                          unorm8FragmentFunction: planeUnorm8),
            .projectiveImage: .init(vertexFunction: projective, fragmentFunction: color),
            .taskBlur: .init(vertexFunction: vertex, fragmentFunction: blur),
            .taskColorMatrix: .init(vertexFunction: vertex,
                                fragmentFunction: matrix,
                                unorm8FragmentFunction: matrixUnorm8)
        ], bindingLayout1: .init(bindings: [.init(binding: 0, type: .textureSampler, arrayLength: 1)]),
            bindingLayout2: .init(bindings: []), defaultSampler: sampler, pixelSampler: pixel,
            nearestSampler: sampler, defaultMaskTexture: texture, gradientNoiseBuffer: buffer, colorTransferBuffer: tables)
    }

    private func withPass(format: PixelFormat = .rgba8Unorm, deviceOverride: GraphicsDeviceContext? = nil,
                         _ body: (RBDisplayList.RenderState, RBRenderParams, RBRenderPass,
                                  Texture, RenderPassCountingCommandBuffer) throws -> Void) throws -> [UInt8] {
        let device = try XCTUnwrap(deviceOverride ?? device)
        let resources = try resources(device.device)
        defer { withExtendedLifetime(resources) {} }
        let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(device.renderQueue()?.makeCommandBuffer()))
        let frame = RBRenderFrame(device: resources.renderDevice, commandBuffer: commands)
        let params = RBRenderParams(frame: frame, commandBuffer: commands, deviceResources: resources,
            uploadBufferArena: RenderUploadBufferArena(frame: frame), format: format, size: SIMD2(80, 48))
        let state = RBDisplayList.RenderState(frame: frame)
        state.params = params
        let resource = try XCTUnwrap(frame.allocateTaskTexture(format: params.format,
            size: params.size, mipLevels: 1, colorSpace: .sRGB, commandBuffer: commands))
        let texture = resource.resource.texture
        let pass = try XCTUnwrap(RBRenderPass(frame: frame, commandBuffer: commands, backdrop: texture,
            viewport: CGRect(x: 0, y: 0, width: 80, height: 48), deviceResources: resources,
            uploadBufferArena: params.uploadBufferArena, initialState: .clear, extraAttachments: [.coverage, .layer, .depthStencil], colorSpace: .sRGB))
        defer {
            pass.finish()
            state.params = nil
            XCTAssertTrue(state.finish())
        }
        try body(state, params, pass, texture, commands)
        pass.finish()
        frame.endEncoding()
        let complete = expectation(description: "encoded group completion")
        commands.addCompletedHandler { _ in complete.fulfill() }
        XCTAssertNoThrow(try commands.commit())
        wait(for: [complete], timeout: 20)
        let staging = try XCTUnwrap(device.makeCPUAccessible(texture: texture))
        let contents = try XCTUnwrap(staging.contents())
        return Array(UnsafeRawBufferPointer(start: contents, count: 80 * 48 * (format == .rgba16Float ? 8 : 4)))
    }

    private final class AliasObservingDevice: GraphicsDeviceFeatureMask, @unchecked Sendable {
        // Installed and consumed only inside this test's CPU encoding scope.
        var onAlias: ((Texture) -> Void)?
        override func willMakeTextureAliasable(_ texture: Texture) { onAlias?(texture) }
    }

    func testTemporaryPassRetiresBeforeScratchAlias() throws {
        for format: PixelFormat in [.rgba8Unorm, .rgba16Float] {
            let gpu = AliasObservingDevice(device.device, features: device.device.features)
            let context = GraphicsDeviceContext(device: gpu)
            var observations: [Int] = []
            let bytes = try withPass(format: format, deviceOverride: context) { state, params, pass, _, _ in
                let group = RBFilter.RenderGroup(params: params)
                defer { group.destroy() }
                weak var scratch: RBTexture?
                gpu.onAlias = { texture in
                    guard let resource = scratch,
                          GraphicsDeviceFeatureMask.unwrappedTexture(resource.texture) === texture else { return }
                    observations.append(resource.ownerCount)
                }
                defer { gpu.onAlias = nil }
                XCTAssertTrue(pass.fill(SIMD4(0, 1, 0, 1), bounds: pass.bounds))
                let task = try task(state, size: SIMD2(15, 20), origin: SIMD2(40, 7))
                let renderer = Renderer(size: task.size)
                renderer.visit = { _, _, index, _, _, _ in
                    if index == 0 { scratch = group.temporaryResource }
                }
                XCTAssertTrue(task.withTaskContext(state) {
                    group.addMultipassRenderer(state, in: pass, renderer: renderer,
                        origin: SIMD2(40, 7), size: task.size, colorSpace: pass.colorSpace)
                    return true
                })
                XCTAssertTrue(group.resolve(in: pass, state: state))
                XCTAssertEqual(observations, [2], "Only Group and Frame retain scratch at early alias")
                XCTAssertEqual(scratch?.ownerCount, 1, "Frame alone keeps the later sampled source alive")
            }
            let pixel: [UInt8] = format == .rgba16Float
                ? [Float16(0), 1, 0, 1].withUnsafeBytes { Array($0) }
                : [0, 255, 0, 255]
            XCTAssertEqual(bytes, Array(repeating: pixel, count: 80 * 48).flatMap { $0 })
        }
    }

    private func task(_ state: RBDisplayList.RenderState, size: SIMD2<Int32>,
                      origin: SIMD2<Int32>) throws -> RBDisplayList.LayerTask {
        let layer = RBDisplayList.Layer(flags: 0x100)
        layer.appendFilter(RBDisplayList.GenericFilter(RBFilter.GaussianBlur(radius: 2, options: [])))
        return try XCTUnwrap(RBDisplayList.LayerTask(heap: state.heap, layer: layer,
            options: .init(transform: .identity, pixels: .identity, opacity: 1,
                           viewport: CGRect(x: 0, y: 0, width: 80, height: 48)),
            bounds: RBBounds(origin: origin, size: size)))
    }

    func testPackedBlurUsesRegionBoundsAndReopensTheOriginalPass() throws {
        let sizes = [SIMD2<Int32>(33, 33), SIMD2(15, 20)]
        let origins = [SIMD2<Int32>(3, 4), SIMD2(40, 7)]
        var visits: [Int] = []
        weak var firstRenderer: Renderer?
        weak var secondRenderer: Renderer?
        weak var temporaryResource: RBTexture?
        let bytes = try withPass { state, params, pass, texture, commands in
            let group = RBFilter.RenderGroup(params: params)
            defer { group.destroy() }
            XCTAssertTrue(pass.fill(SIMD4(0, 0, 1, 1), bounds: pass.bounds))
            for i in sizes.indices {
                let region = RBBounds(origin: origins[i], size: sizes[i])
                pass.bounds = region
                XCTAssertTrue(pass.fill(i == 0 ? SIMD4(1, 0, 0, 1) : SIMD4(0, 1, 0, 1), bounds: region))
                let task = try task(state, size: sizes[i], origin: origins[i])
                let renderer = Renderer(size: sizes[i])
                if i == 0 { firstRenderer = renderer } else { secondRenderer = renderer }
                renderer.visit = { active, destination, index, origin, source, sourceOrigin in
                    XCTAssertNotNil(group.temporaryResource)
                    XCTAssertEqual(group.temporaryResource?.colorSpace, pass.colorSpace)
                    XCTAssertEqual(group.temporaryResource?.frameID, state.frame.frameID)
                    XCTAssertEqual(group.temporaryResource?.age, state.frame.age)
                    XCTAssertEqual(group.temporaryResource?.parent?.frameID, state.frame.frameID)
                    XCTAssertEqual(group.temporaryResource?.parent?.age, state.frame.age)
                    if index == 0 {
                        XCTAssertTrue(destination.backdropResource === group.temporaryResource)
                    }
                    if temporaryResource == nil { temporaryResource = group.temporaryResource }
                    XCTAssertTrue(temporaryResource === group.temporaryResource)
                    if index == 1 { XCTAssertTrue(source === temporaryResource?.texture) }
                    XCTAssertTrue(active === state)
                    XCTAssertTrue(active.context!.pointee.task === task)
                    XCTAssertEqual(active.context!.pointee.rootBounds.origin, origins[i])
                    XCTAssertEqual(active.context!.pointee.bounds.size, sizes[i])
                    XCTAssertNil(active.context!.pointee.previous)
                    XCTAssertNil(active.context!.pointee.opaque)
                    XCTAssertEqual(origin, index == 0 ? (i == 0 ? .zero : SIMD2(33, 0)) : origins[i])
                    XCTAssertEqual(sourceOrigin, index == 0 ? origins[i] : (i == 0 ? .zero : SIMD2(33, 0)))
                    XCTAssertEqual((destination === pass), index == 1)
                    XCTAssertEqual((source as AnyObject) === (texture as AnyObject), index == 0)
                    visits.append(index * 10 + i)
                }
                // No renderer/context closure is recorded into the GPU queue.
                XCTAssertTrue(task.withTaskContext(state) {
                    pass.bounds = region
                    group.currentFilter = .passUnretained(task.layer.firstFilter!)
                    group.addMultipassRenderer(state, in: pass, renderer: renderer, origin: origins[i],
                        size: sizes[i], colorSpace: pass.colorSpace)
                    group.currentFilter = nil
                    state.context!.pointee.bounds = .init(origin: .zero, size: .zero)
                    return true
                })
            }
            let original = RBBounds(origin: SIMD2(7, 8), size: SIMD2(9, 10))
            pass.bounds = original
            pass.depth = 5
            pass.scale = 1
            XCTAssertTrue(group.resolve(in: pass, state: state))
            XCTAssertNil(group.temporaryResource)
            XCTAssertEqual(temporaryResource?.ownerCount, 1,
                           "The sampled source belongs to Frame after Group ownership ends")
            XCTAssertNil(state.context)
            XCTAssertFalse(pass.isFinished)
            XCTAssertEqual(pass.bounds.origin, original.origin)
            XCTAssertEqual(pass.bounds.size, original.size)
            XCTAssertEqual(pass.depth, 7)
            XCTAssertEqual(pass.scale, 1)
            XCTAssertEqual(visits, [1, 0, 11, 10])
            XCTAssertTrue(group.entries.allSatisfy(\.processed))
            group.destroy()
            XCTAssertNil(firstRenderer)
            XCTAssertNil(secondRenderer)
            pass.finish()
            XCTAssertEqual(commands.descriptors.count, 3)
            XCTAssertEqual(commands.descriptors.map { $0.colorAttachments[0].renderTarget!.width }, [80, 48, 80])
            XCTAssertEqual(commands.descriptors.map { $0.colorAttachments[0].renderTarget!.height }, [48, 33, 48])
            XCTAssertTrue((commands.descriptors[0].colorAttachments[0].renderTarget as AnyObject?) ===
                          (commands.descriptors[2].colorAttachments[0].renderTarget as AnyObject?))
        }
        var expected = Array(repeating: UInt8(0), count: 80 * 48 * 4)
        for y in 0..<48 {
            for x in 0..<80 {
                let first = (3..<36).contains(x) && (4..<37).contains(y)
                let second = (40..<55).contains(x) && (7..<27).contains(y)
                expected.replaceSubrange((y * 80 + x) * 4..<(y * 80 + x + 1) * 4,
                    with: first ? [255, 0, 0, 255] : second ? [0, 255, 0, 255] : [0, 0, 255, 255])
            }
        }
        XCTAssertEqual(bytes, expected, "Packed neighbors and padding must never enter another region's taps.")
        XCTAssertNil(temporaryResource, "The wrapper retires after its receiving Frame")
    }

    func testFailedRendererRestoresContextBoundsAndReleasesAtEncodingScope() throws {
        weak var borrowed: Renderer?
        weak var temporaryResource: RBTexture?
        _ = try withPass { state, params, pass, _, _ in
            let group = RBFilter.RenderGroup(params: params)
            defer { group.destroy() }
            let task = try task(state, size: SIMD2(15, 20), origin: SIMD2(40, 7))
            let entryBounds = pass.bounds
            XCTAssertTrue(pass.fill(SIMD4(0, 0, 1, 1), bounds: pass.bounds))
            var renderer: Renderer? = Renderer(size: task.size)
            borrowed = renderer
            renderer!.rejects = true
            var calls = 0
            renderer!.visit = { active, _, _, _, _, _ in
                temporaryResource = group.temporaryResource
                XCTAssertNotNil(temporaryResource)
                calls += 1
                XCTAssertNotNil(active.context!.pointee.previous)
                XCTAssertTrue(active.context!.pointee.previous!.pointee.task === task)
            }
            XCTAssertTrue(task.withTaskContext(state) {
                group.addMultipassRenderer(state, in: pass, renderer: renderer!, origin: task.inputOrigin,
                    size: task.size, colorSpace: pass.colorSpace)
                return true
            })
            renderer = nil
            XCTAssertNotNil(borrowed)
            XCTAssertTrue(task.withTaskContext(state) {
                let incoming = state.context
                XCTAssertFalse(group.resolve(in: pass, state: state))
                XCTAssertNil(group.temporaryResource)
                XCTAssertNil(temporaryResource)
                XCTAssertEqual(state.context, incoming)
                return true
            })
            XCTAssertEqual(calls, 1)
            XCTAssertEqual(pass.bounds.origin, entryBounds.origin)
            XCTAssertEqual(pass.bounds.size, entryBounds.size)
            group.destroy()
            XCTAssertNil(borrowed)
        }
    }

    func testEmptyGroupDoesNotStartAnEncoderOrChangePassState() throws {
        _ = try withPass { state, params, pass, _, commands in
            let group = RBFilter.RenderGroup(params: params)
            pass.depth = 9
            pass.scale = 7.5
            XCTAssertTrue(group.resolve(in: pass, state: state))
            XCTAssertTrue(commands.descriptors.isEmpty)
            XCTAssertEqual(pass.depth, 9)
            XCTAssertEqual(pass.scale, 7.5)
            group.destroy()
        }
    }

    func testTaskTextureRunsGaussianThenInlineMatrixAndRetiresTaggedChildren() throws {
        let bytes = try withPass { state, params, pass, texture, commands in
            let task = try task(state, size: SIMD2(80, 48), origin: .zero)
            let color = RecordedColor(.init(red: 0.25, green: 0.5, blue: 0.75, opacity: 0.5))
            let matrix = RBDisplayList.GenericFilter(RBFilter.ColorMatrix(options: [],
                function: RBColorStyle.MatrixFn(RBColorStyle.AlphaMultiply(color: color))))
            task.layer.appendFilter(matrix)
            XCTAssertTrue(task.prepareFilters(state))
            XCTAssertTrue(task.pendingFilter === task.layer.firstFilter)
            XCTAssertFalse(task.needsPostprocess)
            var child: RBDisplayList.LayerTask? = try self.task(state, size: SIMD2(1, 1), origin: .zero)
            weak var borrowedChild = child
            let node = RBRenderTask.ChildNode(task: child!)
            task.addChild(node, flags: .tagged)
            child = nil
            XCTAssertNotNil(borrowedChild)
            let owner = RBDisplayList.RenderState.PackedTexture(heap: state.heap, format: params.format,
                colorSpace: pass.colorSpace, size: params.size, mipLevels: 1)
            owner.install(RBTexture.Owner(RBTexture(texture: texture)))
            task.assign(to: owner, origin: .zero)
            owner.tasks = task
            XCTAssertTrue(pass.fill(SIMD4(0, 0, 1, 1), bounds: pass.bounds))
            XCTAssertTrue(owner.renderTasks(in: pass, state: state, minimumLevel: 0))
            XCTAssertNil(owner.tasks)
            XCTAssertNil(task.pendingFilter)
            XCTAssertFalse(task.needsPostprocess)
            XCTAssertNil(state.context)
            XCTAssertNil(node.task)
            XCTAssertNil(borrowedChild)
            XCTAssertEqual(pass.depth, 5)
            XCTAssertEqual(pass.scale, 1)
            XCTAssertTrue(task.layer.firstFilter?.next === matrix)
            pass.finish()
            XCTAssertEqual(commands.descriptors.count, 3)
            XCTAssertEqual(commands.encoders.map { $0.drawScissors.count }, [1, 1, 2])
        }
        XCTAssertEqual(bytes, (0..<80 * 48).flatMap { _ in [UInt8(32), 64, 96, 128] })
    }

    func testUnsupportedMatrixRejectsRootPreparationBeforeEncoding() throws {
        _ = try withPass { state, params, _, texture, commands in
            let task = try task(state, size: params.size, origin: .zero)
            task.layer.appendFilter(RBDisplayList.GenericFilter(RBFilter.ColorMatrix(options: .linearColor,
                function: RBColorStyle.MatrixFn(RBColorStyle.Brightness(amount: .infinity)))))
            XCTAssertFalse(state.addTexture(params: params, factory: { texture }, renderable: .init(
                layer: task.layer, options: task.options, bounds: task.outputBounds, origin: .zero)))
            XCTAssertTrue(commands.descriptors.isEmpty)
        }
    }

    func testPlaneStoresRoundAtEveryByteBoundary() throws {
        // Check the nearest Half on each side of a byte transition. The
        // floating attachment must preserve the exact submitted components.
        let inputs = (0..<255).map { index -> SIMD4<Float16> in
            let midpoint = Float16((Float(index) + 0.5) / 255)
            return SIMD4(midpoint.nextDown, midpoint, midpoint.nextUp, 1)
        }
        for format in [PixelFormat.rgba8Unorm, .bgra8Unorm, .rgba16Float] {
            let result = try withPass(format: format) { _, _, pass, _, _ in
                for (index, value) in inputs.enumerated() {
                    let bounds = RBBounds(origin: SIMD2(Int32(index % 80), Int32(index / 80)),
                                          size: SIMD2(1, 1))
                    XCTAssertTrue(pass.fill(SIMD4<Float>(value), bounds: bounds))
                }
            }
            let expected: [UInt8]
            if format == .rgba16Float {
                expected = inputs.withUnsafeBytes { Array($0) }
            } else {
                let order = format == .bgra8Unorm ? [2, 1, 0, 3] : [0, 1, 2, 3]
                expected = inputs.flatMap { value in
                    order.map { UInt8((Float(value[$0]) * 255).rounded(.toNearestOrEven)) }
                }
            }
            XCTAssertEqual(Array(result.prefix(expected.count)), expected, "\(format)")
        }
    }

    func testInlineMatrixUsesEveryAlphaByteAndIgnoresHiddenSourceRGB() throws {
        let color = RecordedColor(.init(red: 0.172, green: 0.581, blue: 0.913, opacity: 0.347))
        let value = RBFilter.ColorMatrix(options: [],
            function: RBColorStyle.MatrixFn(RBColorStyle.AlphaMultiply(color: color)))
        let bytes = try withPass { state, params, pass, _, commands in
            for i in 0..<256 {
                let bounds = RBBounds(origin: SIMD2(Int32(i % 80), Int32(i / 80)), size: SIMD2(1, 1))
                XCTAssertTrue(pass.fill(SIMD4(0.25, 0.75, 0.5, Float(i) / 255), bounds: bounds))
            }
            let group = RBFilter.RenderGroup(params: params)
            defer { group.destroy() }
            XCTAssertTrue(value.render(state, in: pass, group: group, offset: .zero))
            XCTAssertTrue(group.entries.isEmpty)
            pass.finish()
            XCTAssertEqual(commands.descriptors.count, 1, "The Matrix consumes its current attachment inline.")
        }
        // The reached shader operation is componentwise Half multiplication.
        // Pin every normalized input byte and the complete target, including
        // alpha-zero pixels whose input RGB was deliberately nonzero.
        let matrix = value.function.colorMatrix(options: [])
        let a = Float16(matrix.a4)
        let payload = [Float16(matrix.r5) * a, Float16(matrix.g5) * a, Float16(matrix.b5) * a, a]
        let expected = (0..<80 * 48).flatMap { i -> [UInt8] in
            let alpha = i < 256 ? Float16(Float(i) / 255) : 0
            return payload.map { UInt8((Float($0 * alpha) * 255).rounded(.toNearestOrEven)) }
        }
        if let directory = ProcessInfo.processInfo.environment["VUI_RENDER_GROUP_CAPTURE_DIRECTORY"] {
            let root = URL(fileURLWithPath: directory)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try Data(bytes).write(to: root.appendingPathComponent("matrix_alpha_bytes.rgba"))
            try Data(expected).write(to: root.appendingPathComponent("matrix_alpha_expected.rgba"))
        }
        XCTAssertTrue(bytes == expected, "The complete inline result must preserve the Half operation for every alpha byte.")
    }
    func testInlineGeneralMatricesPreserveHalfOperationsAndSamePass() throws {
        var diagonal = ColorMatrix.identity
        diagonal.r1 = 0.913
        diagonal.g2 = 0.581
        diagonal.b3 = 0.172
        diagonal.a4 = 0.347
        var rgb = ColorMatrix.identity
        rgb.r1 = 0.31
        rgb.r2 = 0.47
        rgb.r3 = 0.11
        rgb.g1 = -0.25
        rgb.g2 = 0.87
        rgb.g3 = 0.23
        rgb.b1 = 0.15
        rgb.b2 = 0.41
        rgb.b3 = 0.37
        var offset = rgb
        offset.r5 = 0.13
        offset.g5 = -0.07
        offset.b5 = 0.19
        var rgba = offset
        rgba.r4 = 0.17
        rgba.g4 = -0.13
        rgba.a1 = 0.21
        rgba.a4 = 0.71
        rgba.a5 = 0.125
        var retained = ColorMatrix.identity
        retained.a5 = 0.125
        var outer = ColorMatrix.identity
        outer.g5 = 0.0625
        let cases = [(diagonal, 0, false), (rgb, 2, false), (offset, 3, false),
                     (rgba, 4, false), (rgba, 4, true), (offset, 4, true),
                     (retained.concatenating(outer), 4, false)]
        for (index, entry) in cases.enumerated() {
            let (matrix, kind, premultiplied) = entry
            var function = RBColorStyle.MatrixFn(RBColorStyle.Matrix(matrix: matrix))
            if index == 6 {
                let inner = RBColorStyle.MatrixFn(RBColorStyle.Matrix(matrix: retained))
                inner.next = RBColorStyle.MatrixFn(RBColorStyle.Matrix(matrix: outer))
                function = inner
                let materialized = inner.materialize(options: [])
                XCTAssertEqual(materialized.bias, SIMD4(0, 0.0625, 0, 0.125))
            }
            let filter = RBFilter.ColorMatrix(options: [], function: function, isPremultiplied: premultiplied)
            var expected = [UInt8]()
            let bytes = try withPass { state, params, pass, _, commands in
                for i in 0..<256 {
                    let bounds = RBBounds(origin: SIMD2(Int32(i % 80), Int32(i / 80)), size: SIMD2(1, 1))
                    XCTAssertTrue(pass.fill(SIMD4(Float(i) / 255, Float(255 - i) / 255,
                                                 Float((i * 73) % 256) / 255, Float(i) / 255), bounds: bounds))
                }
                let group = RBFilter.RenderGroup(params: params)
                defer { group.destroy() }
                XCTAssertTrue(filter.canRenderPrepared)
                XCTAssertTrue(filter.render(state, in: pass, group: group, offset: .zero))
                XCTAssertTrue(group.entries.isEmpty)
                pass.finish()
                XCTAssertEqual(commands.descriptors.count, 1)
            }
            let rows: [[Float]] = [
                [matrix.r1, matrix.r2, matrix.r3, matrix.r4, matrix.r5],
                [matrix.g1, matrix.g2, matrix.g3, matrix.g4, matrix.g5],
                [matrix.b1, matrix.b2, matrix.b3, matrix.b4, matrix.b5],
                [matrix.a1, matrix.a2, matrix.a3, matrix.a4, matrix.a5]]
            let m = rows.map { $0.map(Float16.init) }
            for i in 0..<80 * 48 {
                var src: [Float16] = i < 256
                    ? [i, 255 - i, (i * 73) % 256, i].map { Float16(Float($0) / 255) } : [0, 0, 0, 0]
                if kind == 4 && !premultiplied {
                    if src[3] > Float16(bitPattern: 0x1419) {
                        for j in 0..<3 { src[j] /= src[3] }
                    } else { src = [0, 0, 0, 0] }
                }
                var result = [Float16](repeating: 0, count: 4)
                for j in 0..<4 {
                    if kind == 0 {
                        let scale = j == 3 ? m[j][j] : m[j][j] * m[3][3]
                        result[j] = src[j] * scale
                    } else {
                        var v = src[1] * m[j][1]
                        v = v.addingProduct(src[0], m[j][0])
                        v = v.addingProduct(src[2], m[j][2])
                        if kind == 4 { v = v.addingProduct(src[3], m[j][3]) + m[j][4] }
                        if kind == 3 { v = v.addingProduct(src[3], m[j][4]) }
                        result[j] = j == 3 && kind != 4 ? src[3] : v
                    }
                }
                if kind == 4 && !premultiplied {
                    for j in 0..<3 { result[j] *= result[3] }
                }
                expected += result.map { UInt8((min(1, max(0, Float($0))) * 255).rounded(.toNearestOrEven)) }
            }
            XCTAssertTrue(bytes == expected, "Matrix case \(index), maximum byte difference: \(zip(bytes, expected).map { abs(Int($0) - Int($1)) }.max() ?? 0)")
            if let directory = ProcessInfo.processInfo.environment["VUI_RENDER_GROUP_CAPTURE_DIRECTORY"] {
                let root = URL(fileURLWithPath: directory)
                try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                try Data(bytes).write(to: root.appendingPathComponent("matrix_general_\(index).rgba"))
                try Data(expected).write(to: root.appendingPathComponent("matrix_general_\(index)_expected.rgba"))
            }
        }
    }

    func testInlineMatrixRoundsSignedProductsOnceAtHalfMidpoints() throws {
        // The red products lie exactly halfway between adjacent Half values.
        // The green contribution breaks the tie but disappears in a Float sum.
        let reds = [Float16(bitPattern: 0x3702), Float16(bitPattern: 0x3706)]
        let green = Float16.leastNormalMagnitude
        var matrix = ColorMatrix.identity
        matrix.r1 = 3072
        matrix.r2 = 1
        matrix.g1 = -3072
        matrix.g2 = -1
        matrix.b1 = 3072
        matrix.b2 = -1
        matrix.b3 = 0
        let filter = RBFilter.ColorMatrix(options: [],
            function: RBColorStyle.MatrixFn(RBColorStyle.Matrix(matrix: matrix)))
        let bytes = try withPass(format: .rgba16Float) { state, params, pass, _, commands in
            for (x, red) in reds.enumerated() {
                let bounds = RBBounds(origin: SIMD2(Int32(x), 0), size: SIMD2(1, 1))
                XCTAssertTrue(pass.fill(SIMD4(Float(red), Float(green), 0, 1), bounds: bounds))
            }
            let group = RBFilter.RenderGroup(params: params)
            defer { group.destroy() }
            XCTAssertTrue(filter.render(state, in: pass, group: group, offset: .zero))
            pass.finish()
            XCTAssertEqual(commands.descriptors.count, 1)
        }
        for (x, red) in reds.enumerated() {
            let product = Double(red) * 3072
            let expected = [product + Double(green), -product - Double(green),
                            product - Double(green), 1]
            for (channel, value) in expected.enumerated() {
                let i = x * 8 + channel * 2
                let word = UInt16(bytes[i]) | UInt16(bytes[i + 1]) << 8
                XCTAssertEqual(Float16(bitPattern: word), Float16(value), "x \(x) channel \(channel)")
            }
        }
    }

    func testGeneralMatrixAlphaCutoffAndOffsetInHalfAttachment() throws {
        var matrix = ColorMatrix.identity
        matrix.a5 = 0.125
        let filter = RBFilter.ColorMatrix(options: [],
            function: RBColorStyle.MatrixFn(RBColorStyle.Matrix(matrix: matrix)))
        let alphas: [Float16] = [0, Float16.leastNonzeroMagnitude,
            Float16(bitPattern: 0x1418), Float16(bitPattern: 0x1419),
            Float16(bitPattern: 0x141a), 0.25, 0.5, 1]
        let bytes = try withPass(format: .rgba16Float) { state, params, pass, _, commands in
            for (i, alpha) in alphas.enumerated() {
                XCTAssertTrue(pass.fill(SIMD4(Float(alpha) * 0.5, Float(alpha) * 0.25,
                                             Float(alpha) * 0.75, Float(alpha)),
                    bounds: .init(origin: SIMD2(Int32(i), 0), size: SIMD2(1, 1))))
            }
            let group = RBFilter.RenderGroup(params: params)
            defer { group.destroy() }
            XCTAssertTrue(filter.render(state, in: pass, group: group, offset: .zero))
            pass.finish()
            XCTAssertEqual(commands.descriptors.count, 1)
        }
        var expected: [UInt16] = []
        for i in 0..<80 * 48 {
            let alpha: Float16 = i < alphas.count ? alphas[i] : 0
            let visible = alpha > Float16(bitPattern: 0x1419)
            let outputAlpha: Float16 = (visible ? alpha : 0) + 0.125
            for c: Float16 in [0.5, 0.25, 0.75] {
                let rgb: Float16 = visible ? ((alpha * c) / alpha) * outputAlpha : 0
                expected.append(rgb.bitPattern)
            }
            expected.append(outputAlpha.bitPattern)
        }
        let actual = stride(from: 0, to: bytes.count, by: 2).map { UInt16(bytes[$0]) | UInt16(bytes[$0 + 1]) << 8 }
        XCTAssertTrue(actual == expected, "The cutoff must precede the alpha offset and output association.")
    }

}
