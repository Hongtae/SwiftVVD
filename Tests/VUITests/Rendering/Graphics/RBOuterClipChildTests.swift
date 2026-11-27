import Foundation
import VVD
import XCTest
@testable import VUI

final class RBOuterClipChildTests: XCTestCase {
    private var retainedResources: RenderDeviceResources?
    override func tearDownWithError() throws { retainedResources = nil }
    private let viewport = CGRect(x: 0, y: 0, width: 24, height: 24)

    private final class BitmapProvider: AnyImageProviderBox, @unchecked Sendable {
        let image: GraphicsImage
        init(_ image: GraphicsImage) { self.image = image }
        override func resolveImage(in context: GraphicsContext) -> VUI.Image.Resolved {
            VUI.Image.Resolved(image: image, decorative: true)
        }
    }

    private func bitmap(device: GraphicsDeviceContext, interpolation: VUI.Image.Interpolation = .none) throws -> VUI.Image {
        var bytes: [UInt8] = []
        for i in 0..<16 {
            let alpha = 64 + (i % 4) * 48
            let rgb = [32 + (i % 4) * 60, 24 + (i / 4) * 64, 224 - (i % 4) * 32 - (i / 4) * 16]
            bytes += rgb.map { UInt8($0 * alpha / 255) } + [UInt8(alpha)]
        }
        let bitmap = try XCTUnwrap(VVD.Image(width: 4, height: 4, pixelFormat: .rgba8, data: Data(bytes)))
        let texture = try XCTUnwrap(bitmap.makeTexture(commandQueue: XCTUnwrap(device.renderQueue())))
        var graphics = GraphicsImage(texture: texture, scale: 1)
        graphics.interpolation = interpolation
        return VUI.Image(provider: BitmapProvider(graphics))
    }


    func drawOuterClipChild(_ scene: Int, context: inout GraphicsContext, image: VUI.Image) {
        context.opacity = 0.625
        context.drawLayer { child in
            for index in 0..<2 {
                let rectangle = CGRect(x: 3 + index * 5, y: 4 + index * 3, width: 12, height: 12)
                child.opacity = index == 0 ? 0.75 : 0.5
                if scene / 6 == 1 { child.draw(image, in: rectangle) }
                else { child.fill(Path(rectangle), with: .color(index == 0 ? .red : .blue),
                                  style: .init(antialiased: false)) }
            }
        }
    }

    private func drawNestedOuterClipChild(_ scene: Int, context: inout GraphicsContext, image: VUI.Image) {
        context.opacity = 0.625
        context.drawLayer { middle in
            drawOuterClipChild(scene, context: &middle, image: image)
            middle.opacity = 0.375
            let rectangle = CGRect(x: 9, y: 8, width: 9, height: 11)
            if scene / 6 == 1 { middle.draw(image, in: rectangle) }
            else { middle.fill(Path(rectangle), with: .color(.green), style: .init(antialiased: false)) }
        }
    }

    func configureOuterClip(_ context: inout GraphicsContext, scene: Int) {
        switch scene / 2 % 3 {
        case 1:
            context.clip(to: Path(ellipseIn: CGRect(x: 5, y: 6, width: 13, height: 13)))
        case 2:
            let basis = CGAffineTransform(a: 0.875, b: 0.125, c: -0.125, d: 1, tx: 2.5, ty: -1.25)
            context.concatenate(basis)
            context.clip(to: Path(CGRect(x: 5, y: 6, width: 13, height: 13)), style: .init(antialiased: false))
            context.concatenate(basis.inverted())
        default: break
        }
    }

    private func discardCommands(_ item: RBDisplayList.Item) {
        item.recording = nil
        if let layer = (item as? RBDisplayList.LayerItem)?.layer {
            for child in layer.items { discardCommands(child) }
        }
    }

    private final class ObservedColor: RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Color> {
        var onPrepare: (RBDisplayList.RenderState) -> Void = { _ in }
        var onRender: (RBDisplayList.RenderState) -> Void = { _ in }
        override func render(_ state: RBDisplayList.RenderState, in pass: RBRenderPass,
                             offset: SIMD2<Int32>, masked: Bool, blend: RBBlendFunction) -> Bool {
            onRender(state)
            return super.render(state, in: pass, offset: offset, masked: masked, blend: blend)
        }
        override func prepare(_ state: RBDisplayList.RenderState) -> Bool {
            onPrepare(state)
            return super.prepare(state)
        }
    }

    func testOuterClipBelongsToEndingSpillAfterChildTaskRetires() throws {
        let device = try makeGraphicsTestDeviceContext()
        let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(device.renderQueue()?.makeCommandBuffer()))
        let context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
            viewport: viewport, contentOffset: .zero, contentScaleFactor: 1,
            resolution: viewport.size, commandBuffer: commands))
        retainedResources = context.deviceResources
        weak var sourceTask: RBDisplayList.LayerTask?
        var preparations = 0
        let children = try (0..<2).map { index in
            var shape = try XCTUnwrap(RBCoverage.Primitive(path:
                Path(CGRect(x: 3 + index * 5, y: 4 + index * 3, width: 12, height: 12))))
            shape.mode = 1
            let item = ObservedColor(coverage: shape,
                fill: RBFill.Color(value: RecordedColor(.init(red: 1, green: 0, blue: 0))),
                transform: .identity, clip: nil)
            item.alpha = index == 0 ? 0.75 : 0.5
            item.onPrepare = { state in
                if preparations == 0 { sourceTask = state.context!.pointee.task }
                else { XCTAssertTrue(sourceTask === state.context!.pointee.task) }
                preparations += 1
                XCTAssertTrue(commands.encoders.isEmpty)
            }
            return item
        }
        let clip = RBDisplayList.ClipNode(clip: RBDisplayList.Clip.make(.init(transform: .identity,
            contents: .path(Path(ellipseIn: CGRect(x: 5, y: 6, width: 13, height: 13)),
                             .init(), []))), next: nil)
        let group = RBDisplayList.LayerItem(layer: .init(taking: children), profile: .init(rawValue: 2))
        group.alpha = 0.625
        group.clip = clip
        let layer = RBDisplayList.Layer(taking: [group], flags: 0x100)
        let frame = context.drawingBackend.renderFrame
        let state = RBDisplayList.RenderState(frame: frame)
        let params = RBRenderParams(frame: frame, commandBuffer: commands,
            deviceResources: context.deviceResources, uploadBufferArena: context.uploadBufferArena,
            format: context.backdrop.pixelFormat, size: SIMD2(24, 24))
        XCTAssertTrue(state.addTexture(params: params, factory: { context.backdrop },
            renderable: .init(layer: layer, options: .init(transform: .identity, pixels: .identity,
                opacity: 1, viewport: viewport), bounds: .init(origin: .zero, size: SIMD2(24, 24)),
                origin: .zero, initialState: .clear)))
        XCTAssertEqual(preparations, 2)
        XCTAssertNil(sourceTask)
        weak var task = state.rootTasks.first
        let items = Array(try XCTUnwrap(task).items)
        XCTAssertEqual(items.count, 4)
        guard items.count == 4, case let .spill(begin) = items[0], case let .spill(end) = items[3] else {
            return XCTFail("The child must transfer into a pair of Spills")
        }
        XCTAssertTrue(begin.pointee.starts)
        XCTAssertNil(begin.pointee.clip)
        XCTAssertFalse(end.pointee.starts)
        XCTAssertTrue(end.pointee.clip?.takeUnretainedValue() === clip)
        XCTAssertEqual(end.pointee.alpha, 0.625)
        XCTAssertTrue(children.allSatisfy { $0.clip == nil })
        XCTAssertEqual(task?.findClipIndex(items[3]), 0)
        XCTAssertEqual(task?.clipInfos.count, 1)
        let info = try XCTUnwrap(task?.clipInfos.first)
        XCTAssertTrue(info.head === clip)
        XCTAssertEqual(info.first, 3)
        XCTAssertEqual(info.last, 3)
        XCTAssertFalse(info.continuous)
        XCTAssertFalse(info.prepared)
        XCTAssertNotEqual(info.serial, 0)
        XCTAssertTrue(state.finish())
        XCTAssertNil(task)
        XCTAssertEqual(commands.encoders.count, 1)
        let done = expectation(description: "Outer clip task completion")
        commands.addCompletedHandler { _ in done.fulfill() }
        XCTAssertNoThrow(try commands.commit())
        wait(for: [done], timeout: 15)
        withExtendedLifetime((layer, clip, state)) {}
    }

    func testSeparateChildTaskRetainsItsTextureThroughMaskedReceiving() throws {
        let device = try makeGraphicsTestDeviceContext()
        let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(device.renderQueue()?.makeCommandBuffer()))
        let context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
            viewport: viewport, contentOffset: .zero, contentScaleFactor: 1,
            resolution: viewport.size, commandBuffer: commands))
        retainedResources = context.deviceResources
        weak var innerTask: RBDisplayList.LayerTask?
        weak var middleTask: RBDisplayList.LayerTask?
        weak var sampledResource: RBTexture?
        var preparations = 0
        var renders = 0
        let paints = try (0..<3).map { index in
            let rectangle = index == 2 ? CGRect(x: 9, y: 8, width: 9, height: 11) :
                CGRect(x: 3 + index * 5, y: 4 + index * 3, width: 12, height: 12)
            var shape = try XCTUnwrap(RBCoverage.Primitive(path: Path(rectangle)))
            shape.mode = 1
            let item = ObservedColor(coverage: shape,
                fill: RBFill.Color(value: RecordedColor(.init(red: 1, green: 0, blue: 0))),
                transform: .identity, clip: nil)
            item.alpha = [0.75, 0.5, 0.375][index]
            item.onPrepare = { state in
                if index == 0 { innerTask = state.context!.pointee.task }
                if index == 1 { XCTAssertTrue(innerTask === state.context!.pointee.task) }
                if index == 2 { middleTask = state.context!.pointee.task }
                preparations += 1
                XCTAssertTrue(commands.encoders.isEmpty)
            }
            item.onRender = { state in
                XCTAssertNil(innerTask)
                XCTAssertTrue(middleTask === state.context!.pointee.task)
                sampledResource = middleTask?.texture?.resource
                XCTAssertNotNil(sampledResource)
                XCTAssertEqual(sampledResource?.index, 0)
                renders += 1
            }
            return item
        }
        let inner = RBDisplayList.LayerItem(layer: .init(taking: Array(paints.prefix(2))), profile: .init(rawValue: 2))
        inner.alpha = 0.625
        let outer = RBDisplayList.LayerItem(layer: .init(taking: [inner, paints[2]]), profile: .init(rawValue: 2))
        outer.alpha = 0.625
        let clip = RBDisplayList.ClipNode(clip: RBDisplayList.Clip.make(.init(transform: .identity,
            contents: .path(Path(ellipseIn: CGRect(x: 5, y: 6, width: 13, height: 13)), .init(), []))), next: nil)
        outer.clip = clip
        let layer = RBDisplayList.Layer(taking: [outer], flags: 0x100)
        let frame = context.drawingBackend.renderFrame
        let state = RBDisplayList.RenderState(frame: frame)
        let params = RBRenderParams(frame: frame, commandBuffer: commands,
            deviceResources: context.deviceResources, uploadBufferArena: context.uploadBufferArena,
            format: context.backdrop.pixelFormat, size: SIMD2(24, 24))
        XCTAssertTrue(state.addTexture(params: params, factory: { context.backdrop },
            renderable: .init(layer: layer, options: .init(transform: .identity, pixels: .identity,
                opacity: 1, viewport: viewport), bounds: .init(origin: .zero, size: SIMD2(24, 24)),
                origin: .zero, initialState: .clear)))
        XCTAssertEqual(preparations, 3)
        XCTAssertNil(innerTask)
        XCTAssertNotNil(middleTask)
        weak var root = state.rootTasks.first
        let key = UInt(bitPattern: Unmanaged.passUnretained(outer).toOpaque())
        XCTAssertTrue(root?.findTask(key: key, serial: 0) === middleTask)
        XCTAssertNil(root?.findTask(key: key, serial: 1))
        XCTAssertTrue(middleTask?.parent === root)
        XCTAssertNotEqual(middleTask!.flags & 8, 0)
        XCTAssertEqual(Array(middleTask!.items).count, 5)
        XCTAssertTrue(Array(root!.items).first?.recordedItem === outer)
        XCTAssertTrue(root?.clipInfos.first?.head === clip)
        XCTAssertEqual(root?.clipInfos.count, 1)
        XCTAssertTrue(state.finish())
        XCTAssertEqual(renders, 3)
        XCTAssertNil(middleTask)
        XCTAssertNil(root)
        let resource = try XCTUnwrap(sampledResource)
        XCTAssertGreaterThan(resource.index, 0)
        XCTAssertEqual(resource.frameID, frame.frameID)
        let entry = frame.textureSnapshot[Int(resource.index)]
        XCTAssertEqual(entry & 1, 1)
        XCTAssertEqual(entry & ~1, UInt(bitPattern: Unmanaged.passUnretained(resource).toOpaque()))
        XCTAssertEqual(commands.encoders.count, 2)
        let done = expectation(description: "Masked child texture completion")
        commands.addCompletedHandler { _ in done.fulfill() }
        XCTAssertNoThrow(try commands.commit())
        wait(for: [done], timeout: 15)
        withExtendedLifetime((layer, clip, state, resource)) {}
    }

    func testOuterClipAndReplay() throws {
        try checkOuterClipAndReplay(nested: false)
    }

    func testSeparateChildTextureAndReplay() throws {
        try checkOuterClipAndReplay(nested: true)
    }

    private func checkOuterClipAndReplay(nested: Bool) throws {
        let device = try makeGraphicsTestDeviceContext()
        let image = try bitmap(device: device, interpolation: .low)
        let url = try XCTUnwrap(Bundle.module.url(forResource: nested ? "masked_child_texture" : "outer_clip_child", withExtension: "zst"))
        let stream = OutputStream.toMemory()
        guard case .success = decompress(input: InputStream(url: url)!, output: stream, algorithm: .zstd) else {
            return XCTFail("Invalid reference")
        }
        let reference = try XCTUnwrap(stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data)
        XCTAssertEqual(reference.count, 12 * 2304)
        for scene in 0..<12 {
            var outputs: [[UInt8]] = []
            for transport in 0..<3 {
                let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
                var context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                    viewport: viewport, contentOffset: .zero, contentScaleFactor: 1,
                    resolution: viewport.size, commandBuffer: commands))
                retainedResources = context.deviceResources
                context.clear(with: .clear)
                configureOuterClip(&context, scene: scene)
                if transport == 0 {
                    if nested { drawNestedOuterClipChild(scene, context: &context, image: image) }
                    else { drawOuterClipChild(scene, context: &context, image: image) }
                } else {
                    var recorder = context.recordingContext(size: viewport.size)
                    if nested { drawNestedOuterClipChild(scene, context: &recorder, image: image) }
                    else { drawOuterClipChild(scene, context: &recorder, image: image) }
                    let contents = recorder.recording!.moveContents()
                    let root = try XCTUnwrap(contents.rootLayer)
                    if transport == 2 {
                        for item in root.items { discardCommands(item) }
                        XCTAssertEqual(context.drawPreparedRoot(root, recordsContentBounds: false), .rendered, "typed scene \(scene)")
                    } else { contents.draw(in: context) }
                    withExtendedLifetime(contents) {}
                }
                context.finish()
                let done = expectation(description: "Outer clip child GPU completion")
                commands.addCompletedHandler { _ in done.fulfill() }
                XCTAssertNoThrow(try commands.commit())
                wait(for: [done], timeout: 15)
                let pixels = try readGraphicsRGBA8(context.backdrop, device: device, clampsRGBToAlpha: false)
                let expected = reference[scene * 2304..<(scene + 1) * 2304]
                let maximum = zip(pixels, expected).map { abs(Int($0) - Int($1)) }.max() ?? 0
                XCTAssertLessThanOrEqual(maximum, 2, "scene \(scene), transport \(transport)")
                print("OUTER_CLIP nested=\(nested) scene=\(scene) transport=\(transport) max=\(maximum)")
                outputs.append(pixels)
                if let folder = ProcessInfo.processInfo.environment[nested ? "VUI_MASKED_CHILD_CAPTURE_DIRECTORY" : "VUI_OUTER_CLIP_CAPTURE_DIRECTORY"] {
                    let directory = URL(fileURLWithPath: folder)
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    try Data(pixels).write(to: directory.appendingPathComponent("\(scene)-\(transport).rgba"))
                }
            }
            for output in outputs.dropFirst() { XCTAssertEqual(outputs[0], output, "transport scene \(scene)") }
        }
    }
}
