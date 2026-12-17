import Foundation
import XCTest
import VVD
@testable import VUI

final class RBLayerMaskTaskTests: XCTestCase {
    private struct Child: Decodable { let task: Int }
    private struct Clip: Decodable {
        let flags: UInt8
        let layer: Int?
    }
    private struct Info: Decodable {
        let mask: UInt64
        let bounds: [Int32]
        let serial: UInt32
        let first: Int32
        let last: Int32
        let flags: [UInt8]
        let clips: [Clip]
    }
    private struct Node: Decodable {
        let task: Int
        let format: Int
        let size: [Int32]
        let inputOrigin: [Int32]
        let output: [Int32]
        let layerFlags: UInt32
        let flags: UInt8
        let dependencies: UInt32
        let children: [Child]
        let scalar: UInt32
        let infos: [Info]
    }
    private struct Reference: Decodable {
        let scene: Int
        let root: Int
        let nodes: [Node]
    }
    private struct Image: Decodable {
        let projection: [Float]
        let window: [Float]
        let alpha: UInt32
        let size: [Int32]
        let viewport: [Int32]
        let matrix: [Float]
        let tint: [UInt16]
        let clamp: [Float]
    }
    private func decode<T: Decodable>(_ type: T.Type, _ source: String) throws -> T {
        let output = OutputStream.toMemory()
        let input = InputStream(data: try XCTUnwrap(Data(base64Encoded: source, options: .ignoreUnknownCharacters)))
        guard case .success = decompress(input: input, output: output, algorithm: .zstd) else {
            throw NSError(domain: "Fixture", code: 1)
        }
        return try JSONDecoder().decode(type, from: XCTUnwrap(output.property(forKey: .dataWrittenToMemoryStreamKey) as? Data))
    }
    private func format(_ scene: Int) -> PixelFormat {
        [.bgra8Unorm, .rgba8Unorm, .rgba16Float, .bgra8Unorm_srgb][scene / 8 % 4]
    }
    private func bounds(_ scene: Int) -> RBBounds {
        RBBounds(origin: (32..<64).contains(scene) ? SIMD2(4, 5) : .zero,
                 size: (32..<64).contains(scene) ? SIMD2(24, 20) : SIMD2(32, 32))
    }
    private func basis(_ scene: Int) -> CGAffineTransform {
        scene >= 96 ? .init(a: 0.875, b: 0.125, c: -0.125, d: 1, tx: 2.5, ty: -1.25) : .identity
    }
    private func source(_ scene: Int) throws -> RBMovedDisplayListContents {
        let viewport = CGRect(x: 0, y: 0, width: 32, height: 32)
        let list = RBDisplayList(viewport: viewport)
        var context = GraphicsContext(recording: list, environment: .init(),
            inputs: .init(sceneResources: SceneResources(), viewport: viewport,
                          contentScaleFactor: 1, resourceCommandQueue: nil))
        context.clip(to: Path(viewport), style: .init(antialiased: false))
        appendMask(&context, scene: scene)
        context.fill(Path(ellipseIn: CGRect(x: 1.25, y: 2.5, width: 23.5, height: 22.25)),
                     with: .color(.sRGB, red: 0, green: 0, blue: 1, opacity: 0.625))
        if scene % 8 == 6 {
            context.fill(Path(ellipseIn: CGRect(x: 9.25, y: 7.75, width: 4.5, height: 5.25)), with: .color(.green))
        }
        return list.moveContents()
    }
    private func prepared(_ source: RBDisplayList.Layer, scene: Int) -> (
        layer: RBDisplayList.Layer, logical: RBDisplayList.Builder, pixels: RBDisplayList.Builder
    ) {
        let logicalBuilder = RBDisplayList.Builder()
        let pixelBuilder = RBDisplayList.Builder()
        pixelBuilder.setProfile(.init(rawValue: 2))
        let logical = RBDisplayList.CachedTransform(builder: logicalBuilder, transform: basis(scene))
        let pixels = RBDisplayList.CachedTransform(builder: pixelBuilder, transform: .identity)
        let layer = RBDisplayList.Layer(flags: source.flags & 0xfffc07ff)
        for source in source.items {
            let item = source.copy(using: logicalBuilder)
            item.applyTransform(logical, applyingOuterState: true)
            item.applyTransform(pixels, applyingOuterState: true)
            var receiving = bounds(scene)
            receiving.intersect(RBBounds(item.bounds(flags: [])))
            if let clip = item.clip { receiving.intersect(RBBounds(clip.bounds)) }
            if !receiving.isEmpty { pixelBuilder.draw(item, in: layer) }
        }
        return (layer, logicalBuilder, pixelBuilder)
    }

    @MainActor
    func testInitializedMaskPreparationAndSeparateChildLookup() async throws {
        let references = try decode([Reference].self, records)
        XCTAssertEqual(references.count, 128)
        try await withGraphicsTestDeviceContext { device in
            let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(try XCTUnwrap(device.renderQueue()).makeCommandBuffer()))
            let context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                viewport: CGRect(x: 0, y: 0, width: 32, height: 32), contentOffset: .zero,
                contentScaleFactor: 1, resolution: CGSize(width: 32, height: 32), commandBuffer: commands))
            context.finish()
            let count = commands.descriptors.count
            for reference in references {
                let scene = reference.scene
                let frame = RBRenderFrame(device: context.drawingBackend.device, commandBuffer: commands)
                let state = RBDisplayList.RenderState(frame: frame)
                state.params = RBRenderParams(frame: frame, commandBuffer: commands, deviceResources: context.deviceResources,
                    uploadBufferArena: context.uploadBufferArena, format: format(scene), size: SIMD2(32, 32))
                let owner = try source(scene)
                defer { withExtendedLifetime(owner) {} }
                let receiving = prepared(try XCTUnwrap(owner.rootLayer), scene: scene)
                defer { withExtendedLifetime(receiving) {} }
                let layer = receiving.layer
                let options = RBDisplayList.RenderingOptions(transform: .identity, pixels: .identity,
                    opacity: 1, viewport: CGRect(x: 0, y: 0, width: 32, height: 32))
                let task = layer.makeTask(state, input: bounds(scene), output: bounds(scene),
                    flags: (32..<64).contains(scene) ? .root : [.root, .preserveInput], scale: 1, options: options)
                if let task {
                    let nodes = Dictionary(uniqueKeysWithValues: reference.nodes.map { ($0.task, $0) })
                    try validate(task, expected: reference.root, nodes: nodes, scene: scene)
                    XCTAssertEqual(commands.descriptors.count, count, "Preparation does not encode GPU work")
                } else {
                    XCTFail("Mask preparation rejected scene \(scene)")
                }
                state.params = nil
                XCTAssertTrue(state.finish())
            }
        }
    }

    private func validate(_ task: RBDisplayList.LayerTask, expected: Int, nodes: [Int: Node], scene: Int) throws {
        let node = try XCTUnwrap(nodes[expected])
        XCTAssertEqual([task.inputOrigin.x, task.inputOrigin.y], node.inputOrigin, "scene \(scene)")
        XCTAssertEqual([task.size.x, task.size.y], node.size, "scene \(scene)")
        XCTAssertEqual([task.outputBounds.origin.x, task.outputBounds.origin.y, task.outputBounds.size.x, task.outputBounds.size.y], node.output)
        XCTAssertEqual(task.scale.bitPattern, node.scalar)
        XCTAssertEqual(task.layer.flags, node.layerFlags)
        XCTAssertEqual(task.format == .r16Float, node.format == 25)
        XCTAssertEqual(task.clearsRegion, node.flags & 2 != 0)
        XCTAssertEqual(task.level, node.dependencies)
        XCTAssertEqual(task.clipInfos.count, node.infos.count, "scene \(scene)")
        for (info, reference) in zip(task.clipInfos, node.infos) {
            XCTAssertEqual(info.mask, reference.mask)
            XCTAssertEqual([info.bounds.origin.x, info.bounds.origin.y, info.bounds.size.x, info.bounds.size.y], reference.bounds)
            XCTAssertEqual(info.serial, reference.serial)
            XCTAssertEqual(info.first, reference.first)
            XCTAssertEqual(info.last, reference.last)
            XCTAssertEqual([info.cost, info.barrier ? 1 : 0, info.prepared ? 1 : 0, info.continuous ? 1 : 0], reference.flags)
            var current: RBDisplayList.ClipNode? = info.head
            var bit: UInt64 = 1
            for clip in reference.clips {
                let actual = try XCTUnwrap(current)
                XCTAssertEqual(actual.clip.flags, clip.flags)
                if info.mask & bit == 0, let mask = actual.clip as? RBDisplayList.LayerClip {
                    let layer = try XCTUnwrap(mask.contents.rootLayer)
                    let child = try XCTUnwrap(task.findTask(key: RBDisplayList.Layer.taskKey(layer), serial: UInt64(info.serial)))
                    XCTAssertTrue(child.layer === layer)
                    XCTAssertNil(task.findTask(key: RBDisplayList.Layer.taskKey(layer), serial: UInt64(info.serial) + 100))
                }
                bit &<<= 1
                current = actual.next
            }
            XCTAssertNil(current)
        }
        var child = task.children
        for reference in node.children {
            let current = try XCTUnwrap(child)
            let typed = try XCTUnwrap(current.task as? RBDisplayList.LayerTask)
            XCTAssertTrue(typed.parent === task)
            try validate(typed, expected: reference.task, nodes: nodes, scene: scene)
            child = current.next
        }
        XCTAssertNil(child)
    }

    func testInitializedImageMatrixTintAndSamplingWindow() throws {
        let references = try decode([Image].self, imageRecords)
        XCTAssertEqual(references.count, 164)
        for reference in references {
            let p = reference.projection
            let alpha = Float(Float16(Float(bitPattern: reference.alpha)))
            let draw = try XCTUnwrap(RBImageMaskDraw(
                transform: .init(a: CGFloat(p[0]), b: CGFloat(p[1]), c: CGFloat(p[3]),
                                 d: CGFloat(p[4]), tx: CGFloat(p[6]), ty: CGFloat(p[7])),
                window: .init(origin: SIMD2(reference.window[0], reference.window[1]),
                              size: SIMD2(reference.window[2], reference.window[3])),
                tint: SIMD4(repeating: alpha), textureSize: SIMD2(reference.size[0], reference.size[1]),
                viewport: CGRect(x: 0, y: 0, width: Int(reference.viewport[0]), height: Int(reference.viewport[1])),
                rectangle: CGRect(x: 0, y: 0, width: Int(reference.viewport[0]), height: Int(reference.viewport[1]))))
            XCTAssertEqual([draw.matrixX.x, draw.matrixX.y, draw.matrixY.x, draw.matrixY.y,
                            draw.matrixOrigin.x, draw.matrixOrigin.y].map(\.bitPattern), reference.matrix.map(\.bitPattern))
            XCTAssertEqual([draw.clamp.x, draw.clamp.y, draw.clamp.z, draw.clamp.w].map(\.bitPattern), reference.clamp.map(\.bitPattern))
            XCTAssertEqual(reference.tint, Array(repeating: Float16(alpha).bitPattern, count: 4))
        }
    }

    @MainActor
    func testCompleteNativeMaskOutputsAndPackedPassCounts() async throws {
        let references = try decode([String].self, pixelRecords)
        XCTAssertEqual(references.count, 128)
        try await withGraphicsTestDeviceContext { originalDevice in
            let featureMask: GraphicsDeviceFeatureMask?
            let device: GraphicsDeviceContext
            if ProcessInfo.processInfo.environment["VUI_LAYER_MASK_TASK_DISABLE_FLOAT16"] == "1" {
                let masked = GraphicsDeviceFeatureMask(originalDevice.device,
                    features: originalDevice.device.features.subtracting([.float16Arithmetic, .float16InputOutput]))
                featureMask = masked
                device = GraphicsDeviceContext(device: masked)
            } else {
                featureMask = nil
                device = originalDevice
            }
            let queue = try XCTUnwrap(device.renderQueue())
            var passes = 0
            for scene in 0..<128 {
                let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(queue.makeCommandBuffer()))
                let targets = try XCTUnwrap(RenderTargetSet(device: device.device, width: 32, height: 32, colorFormat: format(scene)))
                let texture = try XCTUnwrap(device.device.makeTexture(descriptor: TextureDescriptor(
                    textureType: .type2D, pixelFormat: format(scene), width: 32, height: 32,
                    usage: [.renderTarget, .sampled, .copySource, .copyDestination])))
                targets.backdrop = texture
                let pattern: [UInt8] = format(scene) == .rgba16Float
                    ? [Float16(0.125), 0.25, 0.375, 1].withUnsafeBytes { Array($0) } : [32, 64, 96, 255]
                let bytes = (0..<1024).flatMap { _ in pattern }
                let buffer = try XCTUnwrap(device.device.makeBuffer(length: bytes.count, storageMode: .shared, cpuCacheMode: .writeCombined))
                bytes.withUnsafeBytes { try! XCTUnwrap(buffer.contents()).copyMemory(from: $0.baseAddress!, byteCount: bytes.count) }
                buffer.flush()
                let copy = try XCTUnwrap(commands.makeCopyCommandEncoder())
                copy.copy(from: buffer, sourceOffset: BufferImageOrigin(offset: 0, imageWidth: 32, imageHeight: 32),
                    to: texture, destinationOffset: TextureOrigin(layer: 0, level: 0, x: 0, y: 0, z: 0),
                    size: TextureSize(width: 32, height: 32, depth: 1))
                copy.endEncoding()
                let context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                    viewport: CGRect(x: 0, y: 0, width: 32, height: 32), contentOffset: .zero,
                    contentScaleFactor: 1, renderTargets: targets, commandBuffer: commands))
                if featureMask != nil { XCTAssertFalse(context.deviceResources.primitiveOutputUsesFloat16) }
                context.finish()
                let before = commands.descriptors.count
                let params = RBRenderParams(frame: context.drawingBackend.renderFrame, commandBuffer: commands,
                    deviceResources: context.deviceResources, uploadBufferArena: context.uploadBufferArena,
                    format: format(scene), size: SIMD2(32, 32))
                let options = RBDisplayList.RenderingOptions(transform: basis(scene), pixels: .identity,
                    opacity: 1, viewport: CGRect(x: 0, y: 0, width: 32, height: 32))
                let owner = try source(scene)
                defer { withExtendedLifetime(owner) {} }
                let rendered = RBDisplayList.render(.init(layer: try XCTUnwrap(owner.rootLayer), options: options,
                    bounds: bounds(scene), origin: (32..<64).contains(scene) ? SIMD2(1, 2) : .zero,
                    initialState: .clear), params: params, textureFactory: { texture })
                XCTAssertEqual(rendered, .rendered, "scene \(scene) must reach task execution")
                for descriptor in commands.descriptors.dropFirst(before) {
                    let target = try XCTUnwrap(descriptor.colorAttachments[0].renderTarget)
                    let depth = descriptor.depthStencilAttachment
                    XCTAssertEqual(depth.renderTarget?.pixelFormat, .depth32Float_stencil8)
                    XCTAssertEqual(depth.renderTarget?.width, target.width)
                    XCTAssertEqual(depth.renderTarget?.height, target.height)
                    XCTAssertEqual(depth.loadAction, .clear)
                    XCTAssertEqual(depth.storeAction, .dontCare)
                    XCTAssertEqual(depth.clearDepth, 0)
                    XCTAssertEqual(descriptor.colorAttachments[1].renderTarget?.pixelFormat, .rg16Float)
                    // These mask tasks need coverage and stencil, without a layer spill.
                    // A transient device supplies the optional layer attachment too.
                    let layer = descriptor.colorAttachments[2].renderTarget
                    if device.device.features.contains(.transientAttachmentMemory) {
                        XCTAssertEqual(layer?.pixelFormat,
                                       target.pixelFormat == .r16Float ? .rgba16Float : target.pixelFormat)
                    } else {
                        XCTAssertNil(layer)
                    }
                    XCTAssertEqual(descriptor.colorAttachments[2].loadAction, .dontCare)
                }
                let count = commands.descriptors.count - before
                XCTAssertEqual(count, scene % 8 == 4 ? 3 : 2, "scene \(scene)")
                passes += count
                complete(commands)
                let actual = try read(texture, device: device)
                if let path = ProcessInfo.processInfo.environment["VUI_LAYER_MASK_TASK_CAPTURE"] {
                    let directory = URL(fileURLWithPath: path)
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    try Data(actual).write(to: directory.appendingPathComponent("actual-\(scene).rgba"))
                }
                let expected = Array(try XCTUnwrap(Data(base64Encoded: references[scene])))
                let maximum = zip(actual, expected).map { abs(Int($0) - Int($1)) }.max() ?? 0
                let bound = ProcessInfo.processInfo.environment["VUI_GRAPHICS_TEST_API"] == "vulkan" ? 2 : 1
                XCTAssertLessThanOrEqual(maximum, bound, "scene \(scene), maximum \(maximum)")
            }
            XCTAssertEqual(passes, 272)
            if let featureMask {
                let outputs = featureMask.loadedShaderOutputs
                for name in ["plane_scalar_color.frag", "primitive_scalar_color.rte16.p16c.frag",
                             "primitive_scalar_color_hard.rte16.p16c.frag", "primitive_masked_scalar_color.rte16.p16c.frag"] {
                    XCTAssertEqual(outputs[name], [.float4], name)
                }
                XCTAssertEqual(outputs["image_mask_coverage_depth.frag"], [.float2])
                XCTAssertEqual(outputs["primitive_coverage_depth.frag"], [.float2])
                XCTAssertEqual(outputs["primitive_coverage_inverse_depth.frag"], [.float2])
            }
        }
    }
    private func read(_ texture: Texture, device: GraphicsDeviceContext) throws -> [UInt8] {
        if texture.pixelFormat == .rgba16Float { return try readGraphicsRGBA8(texture, device: device, clampsRGBToAlpha: false) }
        let staging = try XCTUnwrap(device.makeCPUAccessible(texture: texture))
        let pointer = try XCTUnwrap(staging.contents())
        var data = Array(UnsafeRawBufferPointer(start: pointer, count: 4096))
        if texture.pixelFormat == .bgra8Unorm || texture.pixelFormat == .bgra8Unorm_srgb {
            for index in stride(from: 0, to: data.count, by: 4) { data.swapAt(index, index + 2) }
        }
        return data
    }
    private func complete(_ commands: CommandBuffer) {
        let done = expectation(description: "mask task GPU completion after CPU scope")
        commands.addCompletedHandler { _ in done.fulfill() }
        XCTAssertNoThrow(try commands.commit())
        wait(for: [done], timeout: 10)
    }
    private func appendMask(_ context: inout GraphicsContext, scene: Int) {
        let kind = scene % 8
        let colored = scene >= 64
        let oval = Path(ellipseIn: CGRect(x: 3.75, y: 2.25, width: 18.5, height: 20.25))
        let small = Path(ellipseIn: CGRect(x: 9.25, y: 7.75, width: 4.5, height: 5.25))
        if kind == 3 { context.translateBy(x: 1.25, y: -0.5) }
        if kind == 5 { context.clip(to: oval) }
        context.clipToLayer(opacity: kind == 2 ? 0.73 : 0.37,
                            options: kind == 1 ? .inverse : []) { mask in
            if kind == 3 { mask.transform = .identity }
            if kind == 4 {
                mask.clipToLayer(opacity: 0.61) { nested in
                    nested.fill(oval, with: .color(.white))
                    nested.fill(small, with: .color(.white))
                }
            }
            mask.fill(oval, with: .color((colored ? Color.black : .white).opacity(kind == 2 ? 0.5 : 1)))
            mask.fill(small, with: .color((colored ? Color.red : .white).opacity(kind == 2 ? 0.25 : 1)))
        }
        if kind == 3 { context.transform = .identity }
        if kind == 7 {
            context.clipToLayer(opacity: 0.83, options: colored ? .inverse : []) { mask in
                mask.fill(Path(CGRect(x: 4, y: 3, width: 17, height: 18)), with: .color(.white))
                mask.fill(Path(ellipseIn: CGRect(x: 15, y: 12, width: 10, height: 12)), with: .color(.white))
            }
        }
    }

    private let records = """
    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
    """
    private let imageRecords = """
    KLUv/WAp4zUdAEZrYhxgazCAqk9UDnrdJLzs917VslNSZu/867K770IFcQBSAFIApSlHflq1yA6ExYFAqZ4mgfFAiiKLikmYtPius5npkhZDK/4+
    trO8RDmqwcqX0YGh8FggmIrpodBwNBAwGJCiIBeCB8YCUkzmnq0DgCwKHAeLAACkoTGQwGhAimJKE3JLEzsAAEloMB4CBAYNBQcCERBYl7HNyJJa
    mXTOjppk1/2xo5JnmulnceZN1g1Wc8aKp2bDIr5OapxXf7JlT658p+ZDPMwpZn0SVeasmLnT+a1gXz8iv1ciFOTC93zMpAWvrJj0ViP9lZOojttr
    nsnuNq25manSLu/jUtZIVIaDN2k7+mYsKc1l3cq31wkX/ecc29ltHbPCGb9qcmpmEuNE+9TJhD1WUtNmJCNbSWedM30VXfbwAgqf0srVOZEPjWal
    um/mu1vkRBEVVX+XLbTJw97Xs9X7w5JzStrxyDj/sbJ0uvpd/qpcLpoX5fmXk0/sqezQU/vtTaz7nFbzq8vKwqSFbOjwMIDaoLGtIzACRBACMACA
    RmREAAUiAGbv4+OQQUVITfIzO/STCEUbySAymitSbrrnN9D/MWs+0oEMpsQkNedDTiLQx1U+TPuYqAYMosg/DuxVZKKcqb+1gVRcWMxXX6m0k01Q
    x8pzKQHA7+WsCplLxwep7Ta2tulW91Absi2hkLJjNgPGyjlAdBKxLYmvRXm0JcoHLUvEhQMJjy4fWBPHoON1BdnDGSEBszIaiHY4eJBnSjYcOIcw
    HMCArc7IMkFwgCSnnAgrLI5T+2s6klKjIxlyj+EYOglrvqVP6AEv+41VM9fZzLu5SGFoEINosUHnH9p1zkHaXWdz9nubXHI85mFc959RNrjNezGM
    oD9YpJJE1xWHw8tajweBuKE2LNbEeKEentqryc5pix4w1G0sRmrbCDO+YnE9GJz5IoN7WXVkG5gq9VsPOwarqpQF4Mxmtww7gVjm13U6RpjGWhbG
    nBkFhk/xX4OxxJ0xIbYY0GgQa8e25d+1omrElbjLwyAE+JCj7bg7Lc85OTkJHNzgJkaJElWG+hC4UQdHD9Og4rUcKWMyn8+Z4IcaEVhaiIJGqkic
    +RBbZUiZCEu+ymwUAqqEO5UNnUdkeTeTikM9zeFiDNCGMHyYVUOYITF1cMdULXNBE0HZ+r2i7SYg4Y80/QOSgS10TBmY0rVPycWLBUgBcUJi5saJ
    1gxQ2oI9CHdfe1hJeHg8iTQY+A4=
    """
    private let pixelRecords = """
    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
    """
}
