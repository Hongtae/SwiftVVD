import Foundation
import VVD
import XCTest
@testable import VUI

final class RBLayerTransferTests: XCTestCase {
    private let viewport = CGRect(x: 0, y: 0, width: 32, height: 32)
    private let bounds = RBBounds(origin: .zero, size: SIMD2(32, 32))

    private final class Visits {
        var values: [Int] = []
    }

    private final class Item: RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Color> {
        var visit: (() -> Void)?
        var renderPass: ((RBRenderPass) -> Bool)?
        var preparing: ((RBDisplayList.LayerTask) -> Void)?
        override func prepare(_ state: RBDisplayList.RenderState) -> Bool {
            preparing?(state.context!.pointee.task)
            return super.prepare(state)
        }
        override func render(_ state: RBDisplayList.RenderState, in pass: RBRenderPass,
                             offset: SIMD2<Int32>, masked: Bool, blend: RBBlendFunction) -> Bool {
            visit?()
            if let renderPass { return renderPass(pass) }
            return super.render(state, in: pass, offset: offset, masked: masked, blend: blend)
        }
    }

    private func item(_ rectangle: CGRect, color: SIMD4<Float>, clip: RBDisplayList.ClipNode? = nil) throws -> Item {
        let result = Item(coverage: try XCTUnwrap(RBCoverage.Primitive(path: Path(rectangle))),
            fill: RBFill.Color(value: RecordedColor(.init(red: color.x, green: color.y, blue: color.z, opacity: color.w))),
            transform: .identity, clip: clip)
        result.coverage.mode = 1
        return result
    }

    func testClippedCustomChildRequiresOneSupportedMatrixAndUnclippedPaint() throws {
        let rect = CGRect(x: 2, y: 4, width: 16, height: 14)
        let options = RBDisplayList.RenderingOptions(
            transform: .identity, pixels: .identity, opacity: 1, viewport: viewport)
        let coverage = try XCTUnwrap(RBCoverage.Primitive(path: Path(rect)))
        let fill = RBFill.Custom(closure: .init(library: ShaderLibrary.default.rbLibrary.library, name: "shape"),
                                 bounds: RBRect(rect))
        let mask = clip(rect)
        XCTAssertFalse(mask.isRectangular)

        func accepts(_ function: RBColorMatrixFn,
                     options filterOptions: GraphicsContext.FilterOptions = [],
                     premultiplied: Bool = false,
                     clippedPaint: Bool = false) -> Bool {
            let paint = RBDisplayList.GenericItem1(coverage: coverage, fill: fill,
                                                   transform: .identity, clip: clippedPaint ? mask : nil)
            let layer = RBDisplayList.Layer(taking: [paint])
            let matrix = RBFilter.ColorMatrix(options: filterOptions, function: function,
                                              isPremultiplied: premultiplied)
            layer.appendFilter(RBDisplayList.GenericFilter(matrix))
            let group = RBDisplayList.LayerItem(layer: layer, profile: .init(rawValue: 0))
            group.clip = mask
            return group.canPrepareChild(options: options)
        }

        let color = RecordedColor(.init(red: 1, green: 0.75, blue: 0.5, opacity: 0.25))
        let matrix = RBColorStyle.MatrixFn(RBColorStyle.Matrix(matrix: .identity))
        let brightness = RBColorStyle.MatrixFn(RBColorStyle.Brightness(amount: 0.2))
        let contrast = RBColorStyle.MatrixFn(RBColorStyle.Contrast(amount: 0.7))
        let functions: [RBColorMatrixFn] = [
            matrix, brightness, contrast,
            RBColorStyle.MatrixFn(RBColorStyle.Saturation(amount: 0.6)),
            RBColorStyle.MatrixFn(RBColorStyle.HueRotation(radians: 0.4)),
            RBColorStyle.MatrixFn(RBColorStyle.AlphaMultiply(color: color)),
            RBColorStyle.MatrixFn(RBColorStyle.ColorMultiply(color: color))
        ]
        for function in functions {
            XCTAssertTrue(accepts(function), "\(type(of: function))")
            XCTAssertTrue(accepts(function, options: .linearColor))
        }
        XCTAssertTrue(accepts(matrix, premultiplied: true))
        XCTAssertFalse(accepts(brightness, premultiplied: true))
        XCTAssertFalse(accepts(matrix, options: .init(rawValue: 2)))
        XCTAssertFalse(accepts(matrix, clippedPaint: true))
        brightness.next = contrast
        XCTAssertFalse(accepts(brightness))
    }

    func testCopyChildKeepsItsOwnClipAndThresholdRestrictions() throws {
        let rect = CGRect(x: 2, y: 4, width: 16, height: 14)
        let options = RBDisplayList.RenderingOptions(
            transform: .identity, pixels: .identity, opacity: 1, viewport: viewport)
        let first = try item(rect, color: SIMD4(1, 0, 0, 1))
        let second = try item(rect, color: SIMD4(0, 0, 1, 1))
        let child = RBDisplayList.Layer(taking: [first, second])
        let group = RBDisplayList.LayerItem(layer: child, profile: .init(rawValue: 0))
        group.blendMode = .copy
        XCTAssertTrue(group.canPrepareChild(options: options))
        group.clip = clip(rect)
        XCTAssertFalse(group.canPrepareChild(options: options))
        group.blendMode = .normal
        XCTAssertTrue(group.canPrepareChild(options: options))

        child.appendFilter(RBDisplayList.GenericFilter(RBAlphaThresholdEffect(
            minimum: 0.25, maximum: 0.75, color: RecordedColor(.init(red: 1, green: 0, blue: 0)))))
        XCTAssertTrue(group.canPrepareChild(options: options))
        group.blendMode = .copy
        XCTAssertFalse(group.canPrepareChild(options: options))
        group.clip = nil
        XCTAssertTrue(group.canPrepareChild(options: options))
        first.clip = clip(rect)
        XCTAssertFalse(group.canPrepareChild(options: options))
        first.clip = nil
        child.scale = 1
        XCTAssertFalse(group.canPrepareChild(options: options))
    }

    private func clip(_ rectangle: CGRect) -> RBDisplayList.ClipNode {
        RBDisplayList.ClipNode(clip: RBDisplayList.Clip.make(.init(transform: .identity,
            contents: .path(Path(ellipseIn: rectangle), .init(), []))), next: nil)
    }

    private func resources(_ device: GraphicsDevice, halfOutput: Bool = false) throws -> RenderDeviceResources {
        // Load this consumer's bounded catalog. Path coverage and Half color
        // variants retain their explicit feature requirements.
        let root = URL(fileURLWithPath: #filePath).resolvingSymlinksInPath().deletingLastPathComponent()
            .appendingPathComponent("../../../../Sources/VUI/Resources/Shaders/SPIRV").standardized
        func function(_ name: String) throws -> VVD.ShaderFunction {
            let halfNames = ["primitive_color", "primitive_color_hard", "primitive_masked_color", "task_image"]
            var components = name.split(separator: ".").map(String.init)
            let base = components[0].hasSuffix("_layer")
                ? String(components[0].dropLast(6)) : components[0]
            if halfOutput && halfNames.contains(base) { components.insert("16", at: 1) }
            let name = components.joined(separator: ".")
            let module = try XCTUnwrap(SPIRVModule(data: Data(contentsOf: root.appendingPathComponent(name + ".spv"))))
            let entry = try XCTUnwrap(module.functions.first)
            return try XCTUnwrap(device.makeShaderModule(from: module)?.makeFunction(name: entry.name, stage: entry.stage))
        }
        let vertex = try function("default_vertex.vert")
        let color = try function("vertex_color.frag")
        let plane = try function("pass_plane.frag")
        var functions: [_Shader: RenderDeviceResources.ShaderFunctions] = [:]
        functions[.passPlane] = .init(vertexFunction: vertex, fragmentFunction: plane)
        functions[.projectiveImage] = .init(vertexFunction: try function("projective.vert"), fragmentFunction: color)
        for (key, name): (_Shader, String) in [
            (.primitiveColor, "primitive_color.rte16.p16c.frag"),
            (.primitiveMaskedColor, "primitive_masked_color.rte16.p16c.frag"),
            (.primitiveCoverage, "primitive_coverage.rte16.p16c.frag"),
            (.primitiveCoverageDepth, "primitive_coverage_depth.rte16.p16c.frag"),
            (.layerImage, "layer_image.rte16.p16c.frag"),
            (.layerPlane, "layer_plane.frag"),
            (.layerSpill, "layer_spill.frag")
        ] {
            functions[key] = .init(vertexFunction: vertex, fragmentFunction: try function(name))
        }
        for (key, name): (_Shader, String) in [
            (.primitiveColorHard, "primitive_color_hard.rte16.p16c"), (.taskImage, "task_image.rte16.p16c"),
            (.taskImageCoverage, "task_image_coverage.rte16.p16c"),
            (.taskImageCoverageDepth, "task_image_coverage_depth.rte16.p16c"),
            (.taskColorMatrix, "task_color_matrix.rte16"), (.taskThreshold, "task_threshold.p16c")
        ] {
            functions[key] = .init(vertexFunction: vertex, fragmentFunction: try function(name + ".frag"))
        }
        for (key, vertexName, fragmentName): (_Shader, String, String?) in [
            (.pathEdgesTask, "path_edges_task", "path_edges_task"),
            (.pathInteriorTask, "path_interior_task", "path_interior_task.16"),
            (.pathExteriorTask, "path_exterior", "path_exterior_task.16"),
            (.pathColorTask, "path_paint_task", "path_color_task"),
            (.pathEvenOddColorTask, "path_paint_task", "path_even_odd_color_task"),
            (.pathGradientTask, "path_gradient_task", "path_gradient_task")
        ] where device.features.contains(.float16InputOutput) {
            // Existing Path accumulation writes half2 coverage. Keep that
            // independent capability requirement explicit in this fixture.
            functions[key] = .init(vertexFunction: try function(vertexName + ".vert"),
                fragmentFunction: try fragmentName.map { try function($0 + ".frag") })
        }
        for (key, name): (_Shader, String) in [
            (.primitiveColor, "primitive_color_layer.rte16.p16c.frag"),
            (.primitiveColorHard, "primitive_color_hard_layer.rte16.p16c.frag"),
            (.primitiveMaskedColor, "primitive_masked_color_layer.rte16.p16c.frag"),
            (.taskImage, "task_image_layer.rte16.frag"),
            (.pathColorTask, "path_color_task_layer.frag"),
            (.pathEvenOddColorTask, "path_even_odd_color_task_layer.frag"),
            (.pathGradientTask, "path_gradient_task_layer.frag"),
            (.taskColorMatrix, "task_color_matrix_layer.rte16.frag"),
            (.layerImage, "layer_image_layer.rte16.p16c.frag")
        ] {
            if functions[key] != nil {
                functions[key]?.layerFragmentFunction = try function(name)
            }
        }
        functions[.taskThreshold]?.layerFragmentFunction = try function("layer_threshold.p16c.frag")
        // Keep the primitive and both matrix stores in this bounded catalog.
        // The wide output path also receives a layer through a texture or a spill.
        if device.features.contains(.colorAttachmentInput) {
            functions[.primitiveColor]?.normalizedSourceOverFragmentFunction =
                try function("primitive_color_source_over.rte16.p16c.frag")
            functions[.taskColorMatrix]?.unorm8FragmentFunction =
                try function("task_color_matrix_unorm8.rte16.frag")
            functions[.taskColorMatrix]?.layerUnorm8FragmentFunction =
                try function("task_color_matrix_layer_unorm8.rte16.frag")
            if !halfOutput {
                functions[.primitiveEllipseLayer] = .init(
                    vertexFunction: vertex, fragmentFunction: nil,
                    layerFragmentFunction: try function("primitive_ellipse_layer.frag"))
                functions[.passPlane]?.normalizedSourceOverFragmentFunction =
                    try function("pass_plane_source_over.frag")
                functions[.layerImage]?.normalizedSourceOverFragmentFunction =
                    try function("layer_image_source_over.rte16.p16c.frag")
                functions[.layerSpill]?.normalizedSourceOverFragmentFunction =
                    try function("layer_spill_source_over.frag")
            }
        }
        let sampler = try XCTUnwrap(device.makeSamplerState(descriptor: SamplerDescriptor(
            minFilter: .linear, magFilter: .linear)))
        let nearest = try XCTUnwrap(device.makeSamplerState(descriptor: SamplerDescriptor()))
        let pixel = try XCTUnwrap(device.makeSamplerState(descriptor: SamplerDescriptor(
            minFilter: .linear, magFilter: .linear, normalizedCoordinates: false)))
        let mask = try XCTUnwrap(device.makeTexture(descriptor: TextureDescriptor(
            textureType: .type2D, pixelFormat: .r8Unorm, width: 1, height: 1, usage: .sampled)))
        let noiseData = try Data(contentsOf: root.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Data/gradient_noise.bin"))
        let noise = try XCTUnwrap(device.makeBuffer(length: noiseData.count, storageMode: .shared, cpuCacheMode: .defaultCache))
        noiseData.withUnsafeBytes { noise.contents()!.copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
        noise.flush()
        let tables = RBColorTransferTables.shared.values
        let transfer = try XCTUnwrap(device.makeBuffer(length: tables.count * 2, storageMode: .shared, cpuCacheMode: .defaultCache))
        tables.withUnsafeBytes { transfer.contents()!.copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
        transfer.flush()
        return RenderDeviceResources(device: device, shaderFunctions: functions,
            bindingLayout1: .init(bindings: [.init(binding: 0, type: .textureSampler, arrayLength: 1)]),
            bindingLayout2: .init(bindings: []), defaultSampler: sampler, pixelSampler: pixel,
            nearestSampler: nearest, defaultMaskTexture: mask, gradientNoiseBuffer: noise, colorTransferBuffer: transfer, primitiveOutputUsesFloat16: halfOutput)
    }

    private func withState(_ body: (RBDisplayList.RenderState) throws -> Void) throws {
        let state = RBDisplayList.RenderState(frame: RBRenderFrame(device: RBDevice.sharedDevice(nil).rbDevice))
        defer { XCTAssertTrue(state.finish()) }
        try body(state)
    }

    private func task(_ state: RBDisplayList.RenderState, layer: RBDisplayList.Layer = .init()) throws -> RBDisplayList.LayerTask {
        try XCTUnwrap(RBDisplayList.LayerTask(heap: state.heap, layer: layer,
            options: .init(transform: .identity, pixels: .identity, opacity: 1, viewport: viewport), bounds: bounds))
    }

    func testTransferPreservesMapsDependencyParentsAndSourceFinalization() throws {
        try withState { state in
            let destination = try task(state)
            var source: RBDisplayList.LayerTask? = try task(state)
            weak var observedSource = source
            let owned = try task(state)
            let shared = try task(state)
            let other = try task(state)
            destination.flags = 3
            source!.flags = 0x14
            source!.addTask(state, key: 42, serial: 0, task: owned)
            other.addTask(state, key: 42, serial: 7, task: shared)
            source!.addTask(state, key: 42, serial: 7, task: shared, flags: [.tagged, .preserveParent])
            var tail: RBListNode<RBDisplayList.ItemReference>?
            var count: Int32 = 0
            destination.appendTask(state, source: source!, tail: &tail, count: &count)
            XCTAssertNil(source!.children)
            XCTAssertTrue(destination.children?.task === owned)
            XCTAssertTrue(destination.children?.next?.task === shared)
            XCTAssertEqual(destination.children?.next?.flags, .tagged)
            XCTAssertTrue(owned.parent === destination)
            XCTAssertTrue(shared.parent === other)
            XCTAssertEqual([owned.level, shared.level], [1, 2])
            XCTAssertEqual(destination.flags, 0x13)
            XCTAssertEqual(source!.flags, 0x14)
            XCTAssertEqual(count, 0)
            XCTAssertNil(tail)
            destination.sortTasks()
            XCTAssertTrue(destination.findTask(key: 42, serial: 0) === owned)
            XCTAssertTrue(destination.findTask(key: 42, serial: 7) === shared)
            XCTAssertNil(destination.findTask(key: 42, serial: 1))
            source = nil
            XCTAssertNil(observedSource)
            XCTAssertTrue(destination.findTask(key: 42, serial: 0) === owned)
        }
    }

    func testEmptyMapSkipsUnmappedChildrenAndPreservesTheTail() throws {
        try withState { state in
            let owner = RBDisplayList.Layer(taking: [try item(viewport, color: SIMD4(1, 0, 0, 1))])
            let destination = try task(state, layer: owner)
            let source = try task(state)
            let orphan = try task(state)
            source.addChild(.init(task: orphan))
            var tail: RBListNode<RBDisplayList.ItemReference>?
            destination.appendItem(try XCTUnwrap(owner.firstItem), tail: &tail)
            let originalTail = tail
            var count: Int32 = 1
            destination.appendTask(state, source: source, tail: &tail, count: &count)
            XCTAssertTrue(tail === originalTail)
            XCTAssertNil(tail?.next)
            XCTAssertEqual(count, 1)
            XCTAssertNil(destination.children)
            XCTAssertTrue(source.children?.task === orphan)
            XCTAssertTrue(orphan.parent === source)
            XCTAssertEqual(orphan.level, 1)
        }
    }

    func testAttachmentRequestsUnionTheSelectedTaskRange() throws {
        try withState { state in
            let top = try task(state)
            let middle = try task(state)
            let bottom = try task(state)
            bottom.addChild(.init(task: middle))
            middle.addChild(.init(task: top))
            XCTAssertEqual([top.level, middle.level, bottom.level], [1, 1, 0])
            // Give the selected head a second incoming edge, so the request
            // control also distinguishes the level-two prefix from level one.
            bottom.addChild(.init(task: top), flags: .preserveParent)
            XCTAssertEqual(top.level, 2)
            top.flags = 0x37
            middle.flags = 8
            let source = try item(viewport, color: SIMD4(1, 0, 0, 1), clip: clip(viewport))
            bottom.prepareClip(for: source, bounds: bounds, index: 0)
            XCTAssertEqual(bottom.clipInfos.count, 1)
            top.nextTextureTask = middle
            middle.nextTextureTask = bottom
            let texture = RBRenderTaskTexture(heap: state.heap)
            texture.tasks = top
            XCTAssertEqual(texture.extraAttachments().rawValue, 13)
            // Clip inventory does not replace the task's requirement flags.
            top.prepareClip(for: source, bounds: bounds, index: 0)
            XCTAssertEqual(texture.extraAttachments().rawValue, 13)
            texture.tasks = middle
            XCTAssertEqual(texture.extraAttachments().rawValue, 7)
            middle.flags = 0
            XCTAssertEqual(texture.extraAttachments().rawValue, 5)
        }
    }

    @MainActor
    func testRootAndPackedPassesInitializeLayerInputBeforeItsFirstDraw() async throws {
        // This is an attachment consumer, independent of the unconnected
        // Layer.makeTask inline selector and prepared SpillItem production.
        try await withGraphicsTestDeviceContext { device in
            let resources = try resources(device.device)
            for format in [PixelFormat.rgba8Unorm, .bgra8Unorm] {
                for packed in [false, true] {
                    for spill in [false, true] {
                        let commands = RenderPassCountingCommandBuffer(
                            try XCTUnwrap(try XCTUnwrap(device.renderQueue()).makeCommandBuffer()))
                        let frame = RBRenderFrame(device: resources.renderDevice, commandBuffer: commands)
                        let state = RBDisplayList.RenderState(frame: frame)
                        let params = RBRenderParams(frame: frame, commandBuffer: commands,
                            deviceResources: resources, uploadBufferArena: RenderUploadBufferArena(frame: frame),
                            format: format, size: SIMD2(32, 32))
                        state.params = params
                        let source = try item(viewport, color: SIMD4(1, 0, 0, 1))
                        let layer = RBDisplayList.Layer(taking: [source])
                        let task = try task(state, layer: layer)
                        task.flags = spill ? 8 : 0
                        var tail: RBListNode<RBDisplayList.ItemReference>?
                        task.appendItem(source, tail: &tail)
                        let texture: RBRenderTaskTexture
                        if packed {
                            texture = RBDisplayList.RenderState.PackedTexture(heap: state.heap,
                                format: format, colorSpace: .sRGB, size: SIMD2(32, 32), mipLevels: 1)
                        } else {
                            let target = try XCTUnwrap(device.device.makeTexture(descriptor: TextureDescriptor(
                                textureType: .type2D, pixelFormat: format, width: 32, height: 32,
                                usage: [.renderTarget, .copySource])))
                            texture = RBDisplayList.RenderState.RootTexture(heap: state.heap, params: params,
                                factory: { target }, initialState: .clear)
                        }
                        var commandCount = 0
                        source.renderPass = { pass in
                            let hasLayer = spill || device.device.features.contains(.transientAttachmentMemory)
                            XCTAssertEqual(pass.descriptor.layerFormat, hasLayer ? format : .invalid)
                            XCTAssertEqual(pass.descriptor.value.colorAttachments[1].loadAction, .clear)
                            XCTAssertEqual(pass.descriptor.value.colorAttachments[2].loadAction,
                                           hasLayer ? .clear : .dontCare)
                            let background = SIMD4<Float>(0, 0, 1, 1)
                            guard pass.fill(background, bounds: self.bounds) else { return false }
                            func composite() -> Bool {
                                pass.append(shader: .layerSpill,
                                    vertices: pass.planeVertices(self.viewport, transform: pass.pixelToClip,
                                                                color: SIMD4(repeating: 1)),
                                    blend: .premultipliedAlphaBlend,
                                    state: SIMD2(35, pass.blendStateBits(opaque: false)),
                                    bounds: self.viewport, scissor: nil, read: 6, write: 2)
                            }
                            if spill {
                                // The very first layer input read precedes every
                                // output-two draw. Only encoder initialization
                                // can make it transparent across the whole pass.
                                guard composite() else { return false }
                                pass.pushLayer()
                                guard pass.fill(SIMD4(1, 0, 0, 1), bounds: RBBounds(
                                    origin: SIMD2(5, 7), size: SIMD2(13, 11))) else { return false }
                                pass.popLayer()
                                guard composite(), composite() else { return false }
                            } else {
                                guard pass.fill(SIMD4(1, 0, 0, 1), bounds: RBBounds(
                                    origin: SIMD2(5, 7), size: SIMD2(13, 11))) else { return false }
                            }
                            XCTAssertEqual(pass.outputAttachment, 0)
                            commandCount = pass.queue?.operations.count ?? 0
                            return true
                        }
                        task.assign(to: texture, origin: .zero)
                        RBRenderTask.schedule([task], maximum: SIMD2(1024, 1024), state: state)
                        XCTAssertTrue(texture.render(in: state))
                        XCTAssertEqual(commandCount, spill ? 5 : 2)
                        XCTAssertEqual(commands.descriptors.count, 1)
                        let attachment = try XCTUnwrap(commands.descriptors.first?.colorAttachments[2])
                        XCTAssertEqual(attachment.loadAction, spill ? .clear : .dontCare)
                        XCTAssertEqual(attachment.storeAction, .dontCare)
                        XCTAssertEqual(attachment.clearColor, .clear)
                        XCTAssertTrue(state.finish())
                        complete(commands)
                        let target = try XCTUnwrap(texture.texture)
                        let staging = try XCTUnwrap(device.makeCPUAccessible(texture: target))
                        var bytes = Array(UnsafeRawBufferPointer(
                            start: try XCTUnwrap(staging.contents()), count: 32 * 32 * 4))
                        if format == .bgra8Unorm {
                            for index in stride(from: 0, to: bytes.count, by: 4) { bytes.swapAt(index, index + 2) }
                        }
                        var expected: [UInt8] = []
                        for y in 0..<32 {
                            for x in 0..<32 {
                                expected += (5..<18).contains(x) && (7..<18).contains(y)
                                    ? [255, 0, 0, 255] : [0, 0, 255, 255]
                            }
                        }
                        XCTAssertEqual(bytes, expected)
                        if let directory = ProcessInfo.processInfo.environment["VUI_LAYER_ATTACHMENT_CAPTURE_DIRECTORY"] {
                            let folder = URL(fileURLWithPath: directory)
                            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                            try Data(bytes).write(to: folder.appendingPathComponent(
                                "\(format)-\(packed ? "packed" : "root")-\(spill ? "spill" : "ordinary").rgba"))
                        }
                    }
                }
            }
        }
    }

    @MainActor
    func testAuxiliaryLayerFormatsPreserveChannelsAndPrecision() async throws {
        // Original format inputs, actual attachment descriptors and complete
        // GPU bytes independently guard the auxiliary layer selection.
        // kind: 0 = UInt8 normalized, 1 = UInt16 normalized, 2 = Half, 3 = Float.
        let formats: [(format: PixelFormat, layer: PixelFormat, channels: Int, kind: Int)] = [
            (.r8Unorm, .bgra8Unorm, 1, 0),
            (.rg8Unorm, .bgra8Unorm, 2, 0),
            (.r16Unorm, .rgba16Unorm, 1, 1),
            (.rg16Unorm, .rgba16Unorm, 2, 1),
            (.r16Float, .rgba16Float, 1, 2),
            (.rg16Float, .rgba16Float, 2, 2),
            (.r32Float, .rgba32Float, 1, 3),
            (.rg32Float, .rgba32Float, 2, 3),
            (.rgba8Unorm, .rgba8Unorm, 4, 0),
            (.rgba8Unorm_srgb, .rgba8Unorm_srgb, 4, 0),
            (.bgra8Unorm, .bgra8Unorm, 4, 0),
            (.bgra8Unorm_srgb, .bgra8Unorm_srgb, 4, 0),
            (.rgba16Unorm, .rgba16Unorm, 4, 1),
            (.rgba16Float, .rgba16Float, 4, 2),
            (.rgba32Float, .rgba32Float, 4, 3)
        ]
        try await withGraphicsTestDeviceContext { device in
            let resources = try resources(device.device)
            let queue = try XCTUnwrap(device.renderQueue())
            for input in formats {
                // Binary fractions are exact in both Float and Half. An
                // intervening normalized-eight-bit layer cannot retain them.
                let foreground: SIMD4<Float> = input.kind >= 2
                    ? SIMD4(0.5, 0.25, 0.125, 1) : SIMD4(1, 0, 0, 1)
                func pixel(_ color: SIMD4<Float>) -> Data {
                    var color = color
                    if input.format == .bgra8Unorm || input.format == .bgra8Unorm_srgb {
                        let red = color.x
                        color.x = color.z
                        color.z = red
                    }
                    var data = Data()
                    for component in 0..<input.channels {
                        switch input.kind {
                        case 0:
                            data.append(UInt8((color[component] * 255).rounded()))
                        case 1:
                            var value = UInt16((color[component] * 65535).rounded()).littleEndian
                            withUnsafeBytes(of: &value) { data.append(contentsOf: $0) }
                        case 2:
                            var value = Float16(color[component]).bitPattern.littleEndian
                            withUnsafeBytes(of: &value) { data.append(contentsOf: $0) }
                        default:
                            var value = color[component].bitPattern.littleEndian
                            withUnsafeBytes(of: &value) { data.append(contentsOf: $0) }
                        }
                    }
                    return data
                }
                let outside = pixel(SIMD4(repeating: 1)), inside = pixel(foreground)
                var expected = Data()
                for y in 0..<32 {
                    for x in 0..<32 {
                        expected.append((5..<18).contains(x) && (7..<18).contains(y) ? inside : outside)
                    }
                }
                XCTAssertEqual(expected.count, 32 * 32 * input.format.bytesPerPixel)
                for requiresDepth in [false, true] {
                    for splitQueue in [false, true] {
                        let label = "\(input.format)-depth-\(requiresDepth)-split-\(splitQueue)"
                        let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(queue.makeCommandBuffer()))
                        let frame = RBRenderFrame(device: resources.renderDevice, commandBuffer: commands)
                        let target = try XCTUnwrap(device.device.makeTexture(descriptor: .init(
                            textureType: .type2D, pixelFormat: input.format, width: 32, height: 32,
                            usage: [.renderTarget, .copySource])))
                        try resources.renderDevice.withQueueContext {
                            let pass = try XCTUnwrap(RBRenderPass(frame: frame, commandBuffer: commands,
                                backdrop: target, viewport: self.viewport, deviceResources: resources,
                                uploadBufferArena: RenderUploadBufferArena(frame: frame), initialState: .clear,
                                extraAttachments: requiresDepth ? [.layer, .depth] : [.layer], colorSpace: .linearSRGB))
                            XCTAssertEqual(pass.attachments[2].pixelFormat, input.layer, label)
                            XCTAssertEqual(pass.descriptor.layerFormat, input.layer, label)
                            let layer = try XCTUnwrap(pass.attachments[2].owner?.resource)
                            XCTAssertEqual(layer.texture.pixelFormat, input.layer, label)
                            XCTAssertEqual(layer.colorSpace, .linearSRGB, label)
                            XCTAssertEqual(layer.texture.width, 32, label)
                            XCTAssertEqual(layer.texture.height, 32, label)
                            XCTAssertEqual(layer.texture.mipmapCount, 1, label)
                            XCTAssertTrue(pass.fill(SIMD4(repeating: 1), bounds: self.bounds), label)
                            func composite() -> Bool {
                                pass.append(shader: .layerSpill,
                                    vertices: pass.planeVertices(self.viewport, transform: pass.pixelToClip,
                                                                color: SIMD4(repeating: 1)),
                                    blend: .premultipliedAlphaBlend,
                                    state: SIMD2(35, pass.blendStateBits(opaque: false)),
                                    bounds: self.viewport, scissor: nil, read: 6, write: 2)
                            }
                            // All channels of an unread layer must start at
                            // zero, including alpha outside the later fill.
                            XCTAssertTrue(composite(), label)
                            pass.pushLayer()
                            XCTAssertTrue(pass.fill(foreground, bounds: RBBounds(
                                origin: SIMD2(5, 7), size: SIMD2(13, 11))), label)
                            pass.popLayer()
                            if splitQueue { frame.flushPass(pass, final: false) }
                            XCTAssertTrue(composite(), label)
                            pass.finish()
                            XCTAssertEqual(commands.descriptors.count, 1, label)
                            XCTAssertEqual(commands.encoders.count, 1, label)
                            XCTAssertEqual(commands.descriptors.first?.colorAttachments[2].renderTarget?.pixelFormat,
                                           input.layer, label)
                        }
                        complete(commands)
                        let staging = try XCTUnwrap(device.makeCPUAccessible(texture: target))
                        let actual = Data(bytes: try XCTUnwrap(staging.contents()), count: expected.count)
                        XCTAssertEqual(actual, expected, label)
                        if let directory = ProcessInfo.processInfo.environment["VUI_LAYER_FORMAT_CAPTURE_DIRECTORY"] {
                            let folder = URL(fileURLWithPath: directory)
                            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                            try actual.write(to: folder.appendingPathComponent(label + ".bin"))
                        }
                        withExtendedLifetime((frame, resources)) {}
                    }
                }
            }
        }
    }

    // Exercise optional first-read initialization independently of physical
    // specialized-memory availability. Actual device policy has a separate guard.
    private final class OptionalAttachmentDevice: GraphicsDeviceFeatureMask, @unchecked Sendable {
        override var features: GraphicsDeviceFeatures { super.features.union(.transientAttachmentMemory) }

        override func makeTransientRenderTarget(type: TextureType, pixelFormat: PixelFormat,
                                               width: Int, height: Int, depth: Int,
                                               sampleCount: Int) -> Texture? {
            super.makeTransientRenderTarget(type: type, pixelFormat: pixelFormat,
                width: width, height: height, depth: depth, sampleCount: sampleCount)
                ?? super.makeTexture(descriptor: .init(textureType: type, pixelFormat: pixelFormat,
                    width: width, height: height, depth: depth, sampleCount: sampleCount,
                    usage: .renderTarget))
        }
    }

    @MainActor
    func testFinalAttachmentLoadsFollowReadsAcrossQueueChunks() async throws {
        try await withGraphicsTestDeviceContext { base in
            let device = GraphicsDeviceContext(device: OptionalAttachmentDevice(
                base.device, features: base.device.features))
            let resources = try resources(device.device)
            let queue = try XCTUnwrap(device.renderQueue())
            let configurations: [(name: String, required: RBRenderPass.ExtraAttachments)] = [
                ("required-false", []),
                ("required-true", [.coverage, .layer]),
                ("required-stencil", .stencil),
                ("required-depth", .depth),
                ("required-depth-stencil", .depthStencil)
            ]
            for configuration in configurations {
                for scenario in 0..<4 {
                    let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(queue.makeCommandBuffer()))
                    let frame = RBRenderFrame(device: resources.renderDevice, commandBuffer: commands)
                    let target = try XCTUnwrap(device.device.makeTexture(descriptor: .init(
                        textureType: .type2D, pixelFormat: .rgba8Unorm, width: 32, height: 32,
                        usage: [.renderTarget, .copySource])))
                    let pass = try resources.renderDevice.withQueueContext {
                        let pass = try XCTUnwrap(RBRenderPass(frame: frame, commandBuffer: commands,
                            backdrop: target, viewport: self.viewport, deviceResources: resources,
                            uploadBufferArena: RenderUploadBufferArena(frame: frame), initialState: .clear,
                            extraAttachments: configuration.required))
                        // Optional allocation and the first read are independent.
                        // No layer/coverage write precedes either actual input read.
                        XCTAssertTrue(pass.fill(SIMD4(0, 1, 0, 1), bounds: self.bounds))
                        if scenario == 1 {
                            XCTAssertTrue(pass.append(shader: .layerSpill,
                                vertices: pass.planeVertices(self.viewport, transform: pass.pixelToClip,
                                                            color: SIMD4(repeating: 1)),
                                blend: .premultipliedAlphaBlend,
                                state: SIMD2(35, pass.blendStateBits(opaque: false)),
                                bounds: self.viewport, scissor: nil, read: 6, write: 2))
                        } else if scenario == 2 {
                            var words = [UInt32](repeating: 0, count: 10)
                            words[7] = 1 // Hard plane coverage; the shader still reads the clip input.
                            XCTAssertTrue(pass.append(shader: .primitiveMaskedColor,
                                vertices: pass.planeVertices(self.viewport, transform: pass.pixelToClip,
                                                            color: SIMD4(1, 0, 0, 1)),
                                blend: .premultipliedAlphaBlend,
                                constants: words.withUnsafeBytes { Data($0) },
                                state: SIMD2(66, 16384 | pass.blendStateBits(opaque: false)),
                                bounds: self.viewport, scissor: nil, read: 3, write: 2))
                        } else if scenario == 3 {
                            // Crossing the real command capacity preserves one
                            // encoder and the initialization from its first chunk.
                            for _ in 0..<1024 {
                                XCTAssertTrue(pass.fill(SIMD4(0, 1, 0, 1), bounds: self.bounds))
                            }
                            XCTAssertEqual(pass.queue?.operations.count, 1)
                        }
                        pass.finish()
                        return pass
                    }
                    // The capacity flush publishes CPU encoding asynchronously.
                    // Join it before inspecting descriptors or allowing an assertion to unwind.
                    frame.endEncoding()
                    XCTAssertEqual(commands.descriptors.count, 1)
                    XCTAssertEqual(commands.encoders.count, 1)
                    let descriptor = try XCTUnwrap(commands.descriptors.first)
                    XCTAssertEqual(descriptor.colorAttachments[1].loadAction,
                                   scenario == 2 || scenario == 3 ? .clear : .dontCare)
                    XCTAssertEqual(descriptor.colorAttachments[2].loadAction,
                                   scenario == 1 || scenario == 3 ? .clear : .dontCare)
                    let depthStencil = descriptor.depthStencilAttachment
                    XCTAssertEqual(depthStencil.depthLoadAction ?? depthStencil.loadAction, .clear)
                    // The append adapter translates its legacy clip-input
                    // bit into coverage, not stencil. Only the nonfinal
                    // chunk conservatively retains stencil in this matrix.
                    XCTAssertEqual(depthStencil.stencilLoadAction ?? depthStencil.loadAction,
                                   scenario == 3 ? .clear : .dontCare)
                    XCTAssertEqual(pass.descriptor.value.colorAttachments[1].loadAction,
                                   descriptor.colorAttachments[1].loadAction)
                    XCTAssertEqual(pass.descriptor.value.colorAttachments[2].loadAction,
                                   descriptor.colorAttachments[2].loadAction)
                    complete(commands)
                    let staging = try XCTUnwrap(device.makeCPUAccessible(texture: target))
                    let bytes = Data(bytes: try XCTUnwrap(staging.contents()), count: 32 * 32 * 4)
                    let expected: [UInt8] = Array(repeating: [0, 255, 0, 255], count: 32 * 32).flatMap { $0 }
                    XCTAssertEqual(Array(bytes), expected)
                    if let directory = ProcessInfo.processInfo.environment["VUI_ATTACHMENT_INITIALIZATION_CAPTURE_DIRECTORY"] {
                        let folder = URL(fileURLWithPath: directory)
                        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                        try bytes.write(to: folder.appendingPathComponent("\(configuration.name)-scenario-\(scenario).rgba"))
                    }
                    withExtendedLifetime((frame, resources)) {}
                }
            }
        }
    }

    private func complete(_ commands: CommandBuffer) {
        let done = expectation(description: "transferred prepared task GPU completion")
        commands.addCompletedHandler { _ in done.fulfill() }
        XCTAssertNoThrow(try commands.commit())
        wait(for: [done], timeout: 10)
    }

    @MainActor
    func testCopySpillPreservesTheReceivingWindowAndBorrowedPaintOwner() async throws {
        try await withGraphicsTestDeviceContext { device in
            let resources = try resources(device.device)
            for format in [PixelFormat.rgba8Unorm, .bgra8Unorm] {
                for (packed, outside) in [(false, false), (true, false), (false, true), (true, true)] {
                    let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(
                        try XCTUnwrap(device.renderQueue()).makeCommandBuffer()))
                    let frame = RBRenderFrame(device: resources.renderDevice, commandBuffer: commands)
                    let state = RBDisplayList.RenderState(frame: frame)
                    var finished = false
                    defer { if !finished { XCTAssertTrue(state.finish()) } }
                    state.params = RBRenderParams(frame: frame, commandBuffer: commands,
                        deviceResources: resources, uploadBufferArena: RenderUploadBufferArena(frame: frame),
                        format: format, size: SIMD2(32, 32))
                    let options = RBDisplayList.RenderingOptions(transform: .identity, pixels: .identity,
                        opacity: 1, viewport: viewport)
                    let paint = try item(CGRect(x: outside ? 80 : 6, y: 5, width: 10, height: 9),
                                         color: SIMD4(1, 0, 0, 1))
                    let child = RBDisplayList.Layer(taking: [paint])
                    let wrapper = RBDisplayList.LayerItem(layer: child, profile: .init(rawValue: 0))
                    wrapper.blendMode = .copy
                    let background = try item(viewport, color: SIMD4(0, 0, 1, 1))
                    let root = RBDisplayList.Layer(taking: [background, wrapper])
                    weak var temporaryChild: RBDisplayList.LayerTask?
                    paint.preparing = { temporaryChild = $0 }
                    let task = try XCTUnwrap(root.makeTask(state, input: bounds, output: bounds,
                        flags: [], scale: 1, options: options))
                    XCTAssertNil(temporaryChild)
                    XCTAssertNil(task.children)
                    XCTAssertNil(state.context)
                    let prepared = Array(task.items)
                    XCTAssertEqual(prepared.compactMap(\.recordedItem).map(ObjectIdentifier.init),
                                   (outside ? [background, wrapper] : [background, paint]).map(ObjectIdentifier.init))
                    let spills = prepared.compactMap { value -> RBDisplayList.SpillItem? in
                        if case let .spill(pointer) = value { return pointer.pointee }
                        return nil
                    }
                    if outside {
                        XCTAssertTrue(spills.isEmpty)
                    } else {
                        XCTAssertEqual(spills.map(\.starts), [true, false])
                        XCTAssertEqual(spills.map { $0.blend.rawValue }, [6, 2])
                        XCTAssertEqual(spills.last?.bounds.origin, bounds.origin)
                        XCTAssertEqual(spills.last?.bounds.size, bounds.size)
                    }
                    XCTAssertTrue(background.next === wrapper && paint.next == nil)
                    XCTAssertTrue(wrapper.layer === child && child.firstItem === paint)
                    let texture: RBRenderTaskTexture
                    if packed {
                        texture = RBDisplayList.RenderState.PackedTexture(heap: state.heap,
                            format: format, colorSpace: .sRGB, size: SIMD2(32, 32), mipLevels: 1)
                    } else {
                        texture = RBDisplayList.RenderState.RootTexture(heap: state.heap,
                            params: state.params!, factory: {
                                device.device.makeTexture(descriptor: .init(textureType: .type2D,
                                    pixelFormat: format, width: 32, height: 32, usage: [.renderTarget, .copySource]))
                            }, initialState: .clear)
                    }
                    task.assign(to: texture, origin: .zero)
                    RBRenderTask.schedule([task], maximum: SIMD2(1024, 1024), state: state)
                    XCTAssertTrue(texture.render(in: state))
                    XCTAssertTrue(state.finish())
                    finished = true
                    complete(commands)
                    let target = try XCTUnwrap(texture.texture)
                    let staging = try XCTUnwrap(device.makeCPUAccessible(texture: target))
                    var pixels = Array(UnsafeRawBufferPointer(start: try XCTUnwrap(staging.contents()),
                                                              count: 32 * 32 * 4))
                    if format == .bgra8Unorm {
                        for index in stride(from: 0, to: pixels.count, by: 4) { pixels.swapAt(index, index + 2) }
                    }
                    var expected: [UInt8] = []
                    for y in 0..<32 {
                        for x in 0..<32 {
                            expected += !outside && (6..<16).contains(x) && (5..<14).contains(y)
                                ? [255, 0, 0, 255] : [0, 0, 0, 0]
                        }
                    }
                    XCTAssertEqual(pixels, expected)
                    if let directory = ProcessInfo.processInfo.environment["VUI_COPY_LAYER_EXPORT"] {
                        let folder = URL(fileURLWithPath: directory)
                        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                        try Data(pixels).write(to: folder.appendingPathComponent("\(format)-\(packed)-\(outside).rgba"))
                    }
                }
            }
            // A padded child crossing the parent cannot use the connected
            // inline consumer. Preparation must decline before an encoder exists.
            let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(
                try XCTUnwrap(device.renderQueue()).makeCommandBuffer()))
            let frame = RBRenderFrame(device: resources.renderDevice, commandBuffer: commands)
            let state = RBDisplayList.RenderState(frame: frame)
            defer { XCTAssertTrue(state.finish()) }
            state.params = RBRenderParams(frame: frame, commandBuffer: commands,
                deviceResources: resources, uploadBufferArena: RenderUploadBufferArena(frame: frame),
                format: .rgba8Unorm, size: SIMD2(32, 32))
            let paint = try item(viewport, color: SIMD4(1, 0, 0, 1))
            let wrapper = RBDisplayList.LayerItem(layer: RBDisplayList.Layer(taking: [paint]),
                                                 profile: .init(rawValue: 0))
            wrapper.blendMode = .copy
            let root = RBDisplayList.Layer(taking: [wrapper])
            let options = RBDisplayList.RenderingOptions(transform: .identity, pixels: .identity,
                opacity: 1, viewport: viewport)
            XCTAssertNil(root.makeTask(state, input: bounds, output: bounds,
                flags: [], scale: 1, options: options))
            XCTAssertTrue(commands.descriptors.isEmpty)
        }
    }

    @MainActor
    func testInlineProducerBorrowsHeapSpillsAndRetiresSourceBeforeRendering() async throws {
        XCTAssertTrue(_isPOD(RBDisplayList.SpillItem.self))
        XCTAssertTrue(_isPOD(RBDisplayList.ItemReference.self))
        try await withGraphicsTestDeviceContext { device in
            let resources = try resources(device.device)
            for format in [PixelFormat.rgba8Unorm, .bgra8Unorm] {
                for packed in [false, true] {
                    let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(
                        try XCTUnwrap(device.renderQueue()).makeCommandBuffer()))
                    let frame = RBRenderFrame(device: resources.renderDevice, commandBuffer: commands)
                    let state = RBDisplayList.RenderState(frame: frame)
                    let params = RBRenderParams(frame: frame, commandBuffer: commands, deviceResources: resources,
                        uploadBufferArena: RenderUploadBufferArena(frame: frame), format: format, size: SIMD2(32, 32))
                    state.params = params
                    let options = RBDisplayList.RenderingOptions(transform: .identity, pixels: .identity,
                        opacity: 1, viewport: viewport)
                    let blue = try item(viewport, color: SIMD4(0, 0, 1, 1))
                    let red = try item(CGRect(x: 4, y: 5, width: 10, height: 11), color: SIMD4(1, 0, 0, 0.5))
                    let green = try item(CGRect(x: 9, y: 8, width: 10, height: 13), color: SIMD4(0, 1, 0, 1))
                    let yellow = try item(CGRect(x: 3, y: 3, width: 2, height: 2), color: SIMD4(1, 1, 0, 1))
                    let white = try item(CGRect(x: 19, y: 21, width: 2, height: 2), color: SIMD4(repeating: 1))
                    let cyan = try item(CGRect(x: 2, y: 25, width: 20, height: 3), color: SIMD4(0, 1, 1, 1))
                    let childA = RBDisplayList.Layer(taking: [red, green])
                    let childB = RBDisplayList.Layer(taking: [yellow, white])
                    let sourceA = RBDisplayList.LayerItem(layer: childA, profile: .init(rawValue: 0))
                    let sourceB = RBDisplayList.LayerItem(layer: childB, profile: .init(rawValue: 0))
                    sourceA.clip = RBDisplayList.ClipNode(clip: RBDisplayList.Clip.make(.init(
                        transform: .identity, contents: .path(Path(CGRect(x: 6, y: 6, width: 11, height: 12)),
                                                             .init(), []))), next: nil)
                    let layer = RBDisplayList.Layer(taking: [blue, sourceA, sourceB, cyan])
                    weak var observedA: RBDisplayList.LayerTask?
                    weak var observedB: RBDisplayList.LayerTask?
                    var preparedSources = 0
                    red.preparing = {
                        observedA = $0
                        preparedSources += 1
                    }
                    yellow.preparing = {
                        observedB = $0
                        preparedSources += 1
                    }
                    var visited: [Int] = []
                    for (tag, value) in [blue, red, green, yellow, white, cyan].enumerated() {
                        value.visit = {
                            XCTAssertNil(observedA)
                            XCTAssertNil(observedB)
                            visited.append(tag)
                        }
                    }
                    var task: RBDisplayList.LayerTask? = try XCTUnwrap(layer.makeTask(state, input: bounds,
                        output: bounds, flags: [], scale: 1, options: options))
                    XCTAssertEqual(preparedSources, 2)
                    XCTAssertNil(observedA)
                    XCTAssertNil(observedB)
                    let prepared = Array(task!.items)
                    XCTAssertEqual(prepared.count, 10)
                    XCTAssertEqual(prepared.compactMap(\.recordedItem).map(ObjectIdentifier.init),
                                   [blue, red, green, yellow, white, cyan].map(ObjectIdentifier.init))
                    let spills = prepared.compactMap { item -> UnsafeMutablePointer<RBDisplayList.SpillItem>? in
                        if case let .spill(pointer) = item { return pointer }
                        return nil
                    }
                    XCTAssertEqual(spills.map { $0.pointee.starts }, [true, false, true, false])
                    XCTAssertEqual(spills.map { $0.pointee.blend.rawValue }, [6, 10, 6, 10])
                    XCTAssertEqual(spills[0].pointee.bounds.origin, SIMD2(6, 6))
                    XCTAssertEqual(spills[0].pointee.bounds.size, SIMD2(11, 12))
                    XCTAssertNil(spills[0].pointee.clip)
                    XCTAssertTrue(spills[1].pointee.clip?.takeUnretainedValue() === sourceA.clip)
                    XCTAssertTrue(blue.next === sourceA && sourceA.next === sourceB && sourceB.next === cyan)
                    XCTAssertTrue(red.next === green && yellow.next === white)
                    XCTAssertEqual(task!.flags & 8, 8)
                    XCTAssertNil(task!.children)
                    state.heap.withUnsafeMutablePointerToHeader { header in
                        var entry = header.pointee.head
                        while let current = entry {
                            XCTAssertFalse(spills.contains { UnsafeMutableRawPointer($0) == current.pointee.value })
                            entry = current.pointee.next
                        }
                    }
                    let texture: RBRenderTaskTexture
                    if packed {
                        texture = RBDisplayList.RenderState.PackedTexture(heap: state.heap, format: format,
                            colorSpace: .sRGB, size: SIMD2(32, 32), mipLevels: 1)
                    } else {
                        texture = RBDisplayList.RenderState.RootTexture(heap: state.heap, params: params, factory: {
                            device.device.makeTexture(descriptor: TextureDescriptor(textureType: .type2D,
                                pixelFormat: format, width: 32, height: 32, usage: [.renderTarget, .copySource]))
                        }, initialState: .clear)
                    }
                    task!.assign(to: texture, origin: .zero)
                    RBRenderTask.schedule([task!], maximum: SIMD2(1024, 1024), state: state)
                    XCTAssertEqual(texture.extraAttachments().rawValue, 7)
                    XCTAssertTrue(texture.render(in: state))
                    XCTAssertEqual(visited, [0, 1, 2, 3, 4, 5])
                    XCTAssertEqual(commands.descriptors.count, 1)
                    XCTAssertEqual(commands.descriptors[0].colorAttachments[2].loadAction, .clear)
                    weak var observedDestination = task
                    task = nil
                    XCTAssertNil(observedDestination)
                    XCTAssertEqual(spills.map { $0.pointee.blend.rawValue }, [6, 10, 6, 10])
                    XCTAssertTrue(state.finish())
                    complete(commands)
                    let staging = try XCTUnwrap(device.makeCPUAccessible(texture: XCTUnwrap(texture.texture)))
                    var bytes = Array(UnsafeRawBufferPointer(start: try XCTUnwrap(staging.contents()), count: 4096))
                    if format == .bgra8Unorm {
                        for index in stride(from: 0, to: bytes.count, by: 4) { bytes.swapAt(index, index + 2) }
                    }
                    var expected: [UInt8] = []
                    for y in 0..<32 {
                        for x in 0..<32 {
                            var color: [UInt8] = [0, 0, 255, 255]
                            if (6..<14).contains(x) && (6..<16).contains(y) { color = [128, 0, 127, 255] }
                            if (9..<17).contains(x) && (8..<18).contains(y) { color = [0, 255, 0, 255] }
                            if (3..<5).contains(x) && (3..<5).contains(y) { color = [255, 255, 0, 255] }
                            if (19..<21).contains(x) && (21..<23).contains(y) { color = [255, 255, 255, 255] }
                            if (2..<22).contains(x) && (25..<28).contains(y) { color = [0, 255, 255, 255] }
                            expected += color
                        }
                    }
                    XCTAssertLessThanOrEqual(zip(bytes, expected).map { abs(Int($0) - Int($1)) }.max()!, 1)
                    if let directory = ProcessInfo.processInfo.environment["VUI_INLINE_LAYER_CAPTURE_DIRECTORY"] {
                        let folder = URL(fileURLWithPath: directory)
                        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                        try Data(bytes).write(to: folder.appendingPathComponent("\(format)-\(packed ? "packed" : "root").rgba"))
                    }
                }
            }
        }
    }

    @MainActor
    func testZeroScaleAdmissionKeepsSeparateDecisionsAndRejectsUnconnectedPaint() async throws {
        try await withGraphicsTestDeviceContext { device in
            let resources = try resources(device.device)
            let commands = try XCTUnwrap(try XCTUnwrap(device.renderQueue()).makeCommandBuffer())
            let frame = RBRenderFrame(device: resources.renderDevice, commandBuffer: commands)
            let state = RBDisplayList.RenderState(frame: frame)
            defer { XCTAssertTrue(state.finish()) }
            state.params = RBRenderParams(frame: frame, commandBuffer: commands, deviceResources: resources,
                uploadBufferArena: RenderUploadBufferArena(frame: frame), format: .rgba8Unorm, size: SIMD2(32, 32))
            let options = RBDisplayList.RenderingOptions(transform: .identity, pixels: .identity,
                opacity: 1, viewport: viewport)
            for (scale, flags): (Float, UInt32) in [(0, 0), (1, 0), (0, 0x800), (0, 0x2000)] {
                let paint = try item(CGRect(x: 3, y: 4, width: 11, height: 12), color: SIMD4(1, 0, 0, 1))
                let child = RBDisplayList.Layer(taking: [paint], flags: flags, scale: scale)
                let source = RBDisplayList.LayerItem(layer: child, profile: .init(rawValue: 0))
                let root = RBDisplayList.Layer(taking: [source])
                source.alpha = Float16(0.7)
                XCTAssertTrue(source.canPrepareChild(options: options))
                child.scale = 0.5
                XCTAssertFalse(source.canPrepareChild(options: options))
                child.scale = scale
                source.alpha = 1
                let task = try XCTUnwrap(root.makeTask(state, input: bounds, output: bounds,
                    flags: [], scale: 1, options: options))
                let key = UInt(bitPattern: Unmanaged.passUnretained(source).toOpaque())
                if scale == 0 && flags == 0 {
                    XCTAssertEqual(Array(task.items).count, 3)
                    XCTAssertNil(task.findTask(key: key, serial: 0))
                    XCTAssertNil(task.children)
                    XCTAssertEqual(task.flags & 8, 8)
                } else {
                    XCTAssertEqual(Array(task.items).count, 1)
                    XCTAssertTrue(Array(task.items).first?.recordedItem === source)
                    XCTAssertTrue(task.findTask(key: key, serial: 0)?.parent === task)
                    XCTAssertEqual(task.flags & 8, 0)
                }
                if scale == 0 && flags == 0 {
                    paint.coverage.blurDistance = 1
                    XCTAssertNil(root.makeTask(state, input: bounds, output: bounds,
                        flags: [], scale: 1, options: options))
                    paint.coverage.blurDistance = 0
                    XCTAssertNil(RBDisplayList.LayerTask(heap: state.heap, layer: root, options: options,
                        bounds: bounds, format: .rgba16Float))
                }
            }
        }
    }

    @MainActor
    func testInlinePaintFamiliesPreserveColorCoverageAndFilterReceiving() async throws {
        try await withGraphicsTestDeviceContext { device in
            let variants = device.device.features.isSuperset(of: [.float16Arithmetic, .float16InputOutput])
                ? [false, true] : [false]
            for halfOutput in variants {
                let resources = try resources(device.device, halfOutput: halfOutput)
                let scenes = (0..<12).filter {
                    device.device.features.contains(.float16InputOutput) || (!(2...4).contains($0) && $0 != 11)
                }
                for scene in scenes {
                    for format in [PixelFormat.rgba8Unorm, .bgra8Unorm] {
                        let ordinary = try renderConsumer(scene: scene, inline: false, packed: false,
                            format: format, device: device, resources: resources)
                        if scene == 10 { checkFilteredEllipse(ordinary) }
                        for packed in [false, true] {
                            let inline = try renderConsumer(scene: scene, inline: true, packed: packed,
                                format: format, device: device, resources: resources)
                            if scene == 10 { checkFilteredEllipse(inline) }
                            let delta = zip(inline, ordinary).map { abs(Int($0) - Int($1)) }.max()!
                            XCTAssertLessThanOrEqual(delta, 1, "scene \(scene), \(format), packed \(packed), half \(halfOutput)")
                            XCTAssertGreaterThan(Set(inline).count, 4)
                            if let directory = ProcessInfo.processInfo.environment["VUI_INLINE_CONSUMER_CAPTURE_DIRECTORY"] {
                                let folder = URL(fileURLWithPath: directory)
                                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                                try Data(inline).write(to: folder.appendingPathComponent("\(scene)-\(format)-\(packed)-half\(halfOutput).rgba"))
                            }
                        }
                    }
                }
            }
        }
    }

    private func checkFilteredEllipse(_ pixels: [UInt8],
                                      file: StaticString = #filePath, line: UInt = #line) {
        // Both routes can lose the same small edge contribution before
        // the alpha offset. Check the final color independently of the route.
        let samples: [(Int, Int, [UInt8])] = [
            (7, 7, [61, 58, 111, 255]),
            (24, 19, [61, 58, 111, 255]),
            (11, 6, [144, 67, 144, 255]),
            (6, 21, [116, 65, 139, 255]),
            (13, 25, [145, 65, 58, 255])
        ]
        for (x, y, expected) in samples {
            let start = (y * 32 + x) * 4
            let actual = pixels[start..<(start + 4)]
            let delta = zip(actual, expected).map { abs(Int($0) - Int($1)) }.max()!
            XCTAssertLessThanOrEqual(delta, 1, "(\(x), \(y)) \(Array(actual))",
                                     file: file, line: line)
        }
    }

    private final class FilterTrace {
        var events: [String] = []
        weak var sourceTask: RBDisplayList.LayerTask?
        weak var group: RBFilter.RenderGroup?
        var depth: Float?
    }

    private final class ObservedFilter: RBDisplayList.LayerFilter {
        let value: RBDisplayList.LayerFilter
        let trace: FilterTrace
        let index: Int
        init(_ value: RBDisplayList.LayerFilter, trace: FilterTrace, index: Int) {
            self.value = value
            self.trace = trace
            self.index = index
        }
        override var canRenderPrepared: Bool { value.canRenderPrepared }
        override var canRenderInline: Bool { value.canRenderInline }
        override var commutesWithClip: Bool { value.commutesWithClip }
        override var commutesWithScale: Bool { value.commutesWithScale }
        override func dod(_ bounds: inout RBRect) { value.dod(&bounds) }
        override func roi(_ bounds: inout RBRect) { value.roi(&bounds) }
        override func adjustROI(_ bounds: inout RBRect) { value.adjustROI(&bounds) }
        override func prepare(_ state: RBDisplayList.RenderState) -> Bool {
            if trace.events.isEmpty { trace.sourceTask = state.context!.pointee.task }
            trace.events.append("prepare\(index)")
            return value.prepare(state)
        }
        override func render(_ state: RBDisplayList.RenderState, in pass: RBRenderPass,
                             group: RBFilter.RenderGroup, offset: SIMD2<Int32>) -> Bool {
            XCTAssertNil(trace.sourceTask)
            XCTAssertEqual(pass.outputAttachment, 2)
            XCTAssertTrue(group.entries.isEmpty)
            XCTAssertNil(group.currentFilter)
            if index == 0 {
                trace.group = group
                trace.depth = pass.depth
            } else {
                XCTAssertTrue(trace.group === group)
                XCTAssertEqual(trace.depth, pass.depth)
            }
            trace.events.append("render\(index)")
            return value.render(state, in: pass, group: group, offset: offset)
        }
    }

    private func renderConsumer(scene: Int, inline: Bool, packed: Bool, format: PixelFormat,
                                device: GraphicsDeviceContext, resources: RenderDeviceResources) throws -> [UInt8] {
        let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(try XCTUnwrap(device.renderQueue()).makeCommandBuffer()))
        let frame = RBRenderFrame(device: resources.renderDevice, commandBuffer: commands)
        let state = RBDisplayList.RenderState(frame: frame)
        let params = RBRenderParams(frame: frame, commandBuffer: commands, deviceResources: resources,
            uploadBufferArena: RenderUploadBufferArena(frame: frame), format: format, size: SIMD2(32, 32))
        state.params = params
        let list = RBDisplayList(viewport: viewport)
        var context = GraphicsContext(recording: list, environment: .init(), inputs: .init(
            sceneResources: SceneResources(), viewport: viewport, contentScaleFactor: 1, resourceCommandQueue: nil))
        var path = Path()
        path.move(to: CGPoint(x: 3.25, y: 4.75))
        path.addLine(to: CGPoint(x: 25.25, y: 7.5))
        path.addQuadCurve(to: CGPoint(x: 17.5, y: 26.25), control: CGPoint(x: 30.25, y: 24.75))
        path.closeSubpath()
        path.addRect(CGRect(x: 11.5, y: 11.25, width: 5, height: 6))
        if scene == 0 || (scene >= 6 && scene != 11) {
            context.fill(Path(ellipseIn: CGRect(x: 4.25, y: 5.75, width: 20.5, height: 19.5)),
                with: .color(.sRGB, red: 0.8, green: 0.2, blue: 0.6, opacity: 0.625))
        } else if scene == 1 {
            context.clip(to: Path(ellipseIn: CGRect(x: 7.25, y: 2.75, width: 20.5, height: 24.5)))
            context.fill(Path(roundedRect: CGRect(x: 3.25, y: 4.75, width: 22.5, height: 20.5), cornerRadius: 4),
                with: .color(.sRGB, red: 0.8, green: 0.2, blue: 0.6, opacity: 0.625))
        } else if scene == 2 || scene == 3 || scene == 11 {
            context.fill(path, with: .color(.sRGB, red: 0.8, green: 0.2, blue: 0.6, opacity: 0.625),
                style: FillStyle(eoFill: scene == 3))
        } else if scene == 4 {
            context.fill(path, with: .linearGradient(Gradient(colors: [
                .init(.sRGB, red: 0.2, green: 0.7, blue: 0.3, opacity: 0.75),
                .init(.sRGB, red: 0.8, green: 0.3, blue: 0.6, opacity: 0.625)]),
                startPoint: CGPoint(x: 2, y: 3), endPoint: CGPoint(x: 27, y: 25)))
        } else {
            var bytes: [UInt8] = []
            for i in 0..<16 {
                bytes.append(UInt8(24 + i * 5))
                bytes.append(UInt8(30 + i * 4))
                bytes.append(UInt8(90 - i * 3))
                bytes.append(UInt8(96 + i * 8))
            }
            let image = try XCTUnwrap(VVD.Image(width: 4, height: 4, pixelFormat: .rgba8, data: Data(bytes)))
            let texture = try XCTUnwrap(image.makeTexture(commandQueue: XCTUnwrap(device.renderQueue())))
            var resolved = context.resolve(VUI.Image(decorative: texture, scale: 1))
            resolved.resolved.interpolation = .low
            context.clip(to: Path(ellipseIn: CGRect(x: 4.5, y: 3.25, width: 22.25, height: 24.5)))
            context.draw(resolved, in: CGRect(x: 2.5, y: 4.5, width: 25.5, height: 22.5))
        }
        let contents = list.moveContents()
        defer { withExtendedLifetime(contents) {} }
        let paints = Array(try XCTUnwrap(contents.rootLayer).items)
        let background = try item(viewport, color: SIMD4(0.125, 0.25, 0.5, 1))
        let detail = try item(CGRect(x: 13, y: 0, width: 7, height: 32), color: SIMD4(0.5, 0.25, 0.125, 1))
        let suffix = try item(CGRect(x: 1, y: 28, width: 29, height: 2), color: SIMD4(0, 1, 1, 1))
        // Derivative-based filters require the same pixel-quad origin in
        // this execution-route comparison. Keep the separate target's full
        // extent equal to the receiving attachment, including transparent pixels.
        let trace = inline && scene == 8 ? FilterTrace() : nil
        var sourceItems: [RBDisplayList.Item] = scene >= 6
            ? [try item(viewport, color: .zero)] + paints : paints
        if inline || scene >= 6 {
            if scene == 9 {
                // The explicit child remains a sampled dependency inside the
                // inline parent's attachment-two paint scope.
                let inner = RBDisplayList.Layer(taking: paints, scale: 1)
                sourceItems = [RBDisplayList.LayerItem(layer: inner, profile: .init(rawValue: 0))]
            }
            let child = RBDisplayList.Layer(taking: sourceItems, scale: inline ? 0 : 1)
            if scene == 6 || scene == 8 || scene == 9 {
                var matrix = ColorMatrix.identity
                matrix.r1 = 0
                matrix.g2 = 0
                matrix.b3 = 0
                matrix.r5 = 0.25
                matrix.g5 = 0.75
                matrix.b5 = 0.5
                let filter = RBDisplayList.GenericFilter(RBFilter.ColorMatrix(options: [],
                    function: RBColorStyle.MatrixFn(RBColorStyle.Matrix(matrix: matrix))))
                child.appendFilter(trace.map { ObservedFilter(filter, trace: $0, index: 0) } ?? filter)
            }
            if scene == 10 || scene == 11 {
                // Retain two distinct function nodes through the output-two
                // consumer; the input coverage and paint remain unchanged.
                var innerMatrix = ColorMatrix.identity
                innerMatrix.a5 = 0.125
                var outerMatrix = ColorMatrix.identity
                outerMatrix.g5 = 0.0625
                let function = RBColorStyle.MatrixFn(RBColorStyle.Matrix(matrix: innerMatrix))
                function.next = RBColorStyle.MatrixFn(RBColorStyle.Matrix(matrix: outerMatrix))
                child.appendFilter(RBDisplayList.GenericFilter(RBFilter.ColorMatrix(options: [], function: function)))
            }
            if scene == 7 || scene == 8 {
                let filter = RBDisplayList.GenericFilter(RBAlphaThresholdEffect(minimum: 0.25, maximum: .infinity,
                    color: RecordedColor(.init(red: 0.75, green: 0.5, blue: 0.25))))
                child.appendFilter(trace.map { ObservedFilter(filter, trace: $0, index: 1) } ?? filter)
            }
            sourceItems = [RBDisplayList.LayerItem(layer: child, profile: .init(rawValue: 0))]
        }
        if let trace {
            suffix.visit = {
                XCTAssertNil(trace.group)
                trace.events.append("suffix")
            }
        }
        let layer = RBDisplayList.Layer(taking: [background, detail] + sourceItems + [suffix])
        let options = RBDisplayList.RenderingOptions(transform: .identity, pixels: .identity, opacity: 1, viewport: viewport)
        let task = try XCTUnwrap(layer.makeTask(state, input: bounds, output: bounds, flags: [], scale: 1, options: options))
        XCTAssertEqual(task.flags & 8, inline ? 8 : 0)
        if let trace {
            XCTAssertNil(trace.sourceTask)
            XCTAssertEqual(trace.events, ["prepare0", "prepare1"])
        }
        let target: RBRenderTaskTexture = packed
            ? RBDisplayList.RenderState.PackedTexture(heap: state.heap, format: format, colorSpace: .sRGB, size: SIMD2(32, 32), mipLevels: 1)
            : RBDisplayList.RenderState.RootTexture(heap: state.heap, params: params, factory: {
                device.device.makeTexture(descriptor: TextureDescriptor(textureType: .type2D, pixelFormat: format,
                    width: 32, height: 32, usage: [.renderTarget, .copySource]))
            }, initialState: .clear)
        task.assign(to: target, origin: .zero)
        RBRenderTask.schedule([task], maximum: SIMD2(1024, 1024), state: state)
        XCTAssertTrue(target.render(in: state))
        if inline && scene != 9 { XCTAssertEqual(commands.descriptors.count, 1) }
        if let trace {
            XCTAssertEqual(trace.events, ["prepare0", "prepare1", "prepare0", "render0", "prepare1", "render1", "suffix"])
            XCTAssertNil(trace.group)
        }
        XCTAssertTrue(state.finish())
        complete(commands)
        let staging = try XCTUnwrap(device.makeCPUAccessible(texture: XCTUnwrap(target.texture)))
        var pixels = Array(UnsafeRawBufferPointer(start: try XCTUnwrap(staging.contents()), count: 4096))
        if format == .bgra8Unorm {
            for index in stride(from: 0, to: pixels.count, by: 4) { pixels.swapAt(index, index + 2) }
        }
        return pixels
    }

    private func render(transferring: Bool, device: GraphicsDeviceContext,
                        resources: RenderDeviceResources, format: PixelFormat) throws -> ([UInt8], Int) {
        let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(try XCTUnwrap(device.renderQueue()).makeCommandBuffer()))
        let frame = RBRenderFrame(device: resources.renderDevice, commandBuffer: commands)
        let state = RBDisplayList.RenderState(frame: frame)
        let params = RBRenderParams(frame: frame, commandBuffer: commands,
            deviceResources: resources, uploadBufferArena: RenderUploadBufferArena(frame: frame),
            format: format, size: SIMD2(32, 32))
        state.params = params
        let options = RBDisplayList.RenderingOptions(transform: .identity, pixels: .identity, opacity: 1, viewport: viewport)
        let target = try XCTUnwrap(device.device.makeTexture(descriptor: TextureDescriptor(
            textureType: .type2D, pixelFormat: format, width: 32, height: 32, usage: [.renderTarget, .copySource])))
        let visits = Visits()
        let a = clip(CGRect(x: 1, y: 1, width: 27, height: 28))
        let b = clip(CGRect(x: 5, y: 3, width: 23, height: 24))
        let first = try item(viewport, color: SIMD4(0, 0, 1, 0.375), clip: a)
        let second = try item(viewport, color: SIMD4(1, 0, 0, 0.5), clip: b)
        let third = try item(CGRect(x: 8, y: 6, width: 18, height: 16), color: SIMD4(1, 1, 0, 0.25), clip: b)
        let childSource = try item(CGRect(x: 14, y: 12, width: 9, height: 11), color: SIMD4(0, 1, 0, 1))
        let child = RBDisplayList.Layer(taking: [childSource], scale: 1)
        let childItem = RBDisplayList.LayerItem(layer: child, profile: .init(rawValue: 0))
        let last = try item(CGRect(x: 3, y: 7, width: 19, height: 18), color: SIMD4(0, 1, 1, 0.25), clip: a)
        for (tag, value) in [first, second, third, childSource, last].enumerated() {
            value.visit = { visits.values.append(tag) }
        }
        let root = RBDisplayList.RenderState.RootTexture(heap: state.heap, params: params,
            factory: { target }, initialState: .clear)
        let destination: RBDisplayList.LayerTask
        if transferring {
            let sourceLayer = RBDisplayList.Layer(taking: [second, third, childItem], scale: 1)
            // The recording graph owns source Items/Layer after its temporary
            // task disappears. The prepared chain does not take that ownership.
            let sourceOwner = RBDisplayList.LayerItem(layer: sourceLayer, profile: .init(rawValue: 0))
            let layer = RBDisplayList.Layer(taking: [first, sourceOwner, last])
            destination = try task(state, layer: layer)
            destination.clearsRegion = true
            var tail: RBListNode<RBDisplayList.ItemReference>?
            var count: Int32 = 0
            destination.prepareClip(for: first,
                bounds: RBBounds(origin: SIMD2(1, 1), size: SIMD2(27, 28)), index: count)
            destination.appendItem(first, tail: &tail)
            count += 1
            var source: RBDisplayList.LayerTask? = try XCTUnwrap(sourceLayer.makeTask(state, input: bounds, output: bounds,
                flags: [], scale: 1, options: options))
            weak var observedSource = source
            let imported = try XCTUnwrap(source?.clipInfos.first)
            let sourceHead = source?.firstItem
            destination.appendTask(state, source: source!, tail: &tail, count: &count)
            XCTAssertEqual(destination.firstItem?.next?.value.identity, sourceHead?.value.identity)
            XCTAssertEqual(count, 4)
            XCTAssertEqual(destination.clipInfos[1].serial, imported.serial)
            XCTAssertEqual(destination.clipInfos[1].first, imported.first + 1)
            XCTAssertEqual(destination.clipInfos[1].last, imported.last + 1)
            source = nil
            XCTAssertNil(observedSource)
            destination.prepareClip(for: last,
                bounds: RBBounds(origin: SIMD2(3, 7), size: SIMD2(19, 18)), index: count)
            destination.appendItem(last, tail: &tail)
            // Arena cursor wrappers are transient. The shared source chain
            // must see the new tail, proving that its nodes were not copied.
            XCTAssertEqual(Array(try XCTUnwrap(sourceHead).values).last?.identity,
                           UInt(bitPattern: Unmanaged.passUnretained(last).toOpaque()))
            var prepared: [UInt32] = []
            XCTAssertTrue(destination.prepareClips(frame: frame) { prepared.append($0.serial); return true })
            XCTAssertEqual(prepared.count, 2)
            XCTAssertEqual(destination.clipInfos[1].serial, imported.serial)
            destination.sortTasks()
            XCTAssertEqual(destination.findClipIndex(first), 0)
            XCTAssertEqual(destination.findClipIndex(second), 1)
            XCTAssertEqual(destination.findClipIndex(third), 1)
            XCTAssertEqual(destination.findClipIndex(last), 2)
            XCTAssertTrue(destination.findTask(key: UInt(bitPattern: Unmanaged.passUnretained(childItem).toOpaque()), serial: 0)?.parent === destination)
            XCTAssertTrue(first.next === sourceOwner && second.next === third && third.next === childItem)
        } else {
            let layer = RBDisplayList.Layer(taking: [first, second, third, childItem, last])
            destination = try XCTUnwrap(layer.makeTask(state, input: bounds, output: bounds,
                flags: [], scale: 1, options: options))
        }
        destination.assign(to: root, origin: .zero)
        RBRenderTask.schedule([destination], maximum: SIMD2(1024, 1024), state: state)
        XCTAssertTrue(root.render(in: state))
        XCTAssertTrue(state.finish())
        XCTAssertEqual(visits.values, [3, 0, 1, 2, 4])
        complete(commands)
        let staging = try XCTUnwrap(device.makeCPUAccessible(texture: target))
        var bytes = Array(UnsafeRawBufferPointer(start: try XCTUnwrap(staging.contents()), count: 32 * 32 * 4))
        if format == .bgra8Unorm {
            for index in stride(from: 0, to: bytes.count, by: 4) { bytes.swapAt(index, index + 2) }
        }
        return (bytes, commands.descriptors.count)
    }

    @MainActor
    func testTransferredClipsAndDependenciesRenderAfterSourceFinalization() async throws {
        try await withGraphicsTestDeviceContext { device in
            let resources = try resources(device.device)
            for format in [PixelFormat.rgba8Unorm, .bgra8Unorm] {
                let ordinary = try render(transferring: false, device: device, resources: resources, format: format)
                let moved = try render(transferring: true, device: device, resources: resources, format: format)
                XCTAssertEqual(moved.0, ordinary.0)
                XCTAssertGreaterThan(Set(moved.0).count, 8)
                XCTAssertEqual(moved.1, ordinary.1)
                XCTAssertEqual(moved.1, 2)
                if let directory = ProcessInfo.processInfo.environment["VUI_LAYER_TRANSFER_CAPTURE_DIRECTORY"] {
                    let folder = URL(fileURLWithPath: directory)
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    try Data(ordinary.0).write(to: folder.appendingPathComponent("\(format)-ordinary.rgba"))
                    try Data(moved.0).write(to: folder.appendingPathComponent("\(format)-transferred.rgba"))
                }
            }
        }
    }
}
