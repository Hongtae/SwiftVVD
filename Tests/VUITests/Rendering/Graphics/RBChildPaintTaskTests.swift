import Foundation
import VVD
import XCTest
@testable import VUI

final class RBChildPaintTaskTests: XCTestCase {
    private var retainedResources: RenderDeviceResources?
    private let viewport = CGRect(x: 0, y: 0, width: 24, height: 24)
    private let scenes = (0..<96).filter { $0 / 2 % 8 < 4 }

    @MainActor
    private func withChildPaintDevice(_ body: (GraphicsDeviceContext) throws -> Void) async throws {
        try await withGraphicsTestDeviceContext { device in
            defer { retainedResources = nil }
            try body(device)
        }
    }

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


    private func childPaint(_ family: Int, _ index: Int, _ variant: Int,
                    context: inout GraphicsContext, image: VUI.Image, library: ShaderLibrary) {
        context.opacity = index == 0 ? 0.75 : 0.5
        let rectangle = CGRect(x: 3 + index * 5, y: 4 + index * 3, width: 12, height: 12)
        var path = Path(rectangle)
        if family % 2 == 0 {
            path = Path()
            path.move(to: CGPoint(x: rectangle.minX, y: rectangle.minY))
            path.addCurve(to: CGPoint(x: rectangle.maxX, y: rectangle.maxY),
                control1: CGPoint(x: rectangle.maxX, y: rectangle.minY - 2),
                control2: CGPoint(x: rectangle.minX, y: rectangle.maxY + 2))
            path.addLine(to: CGPoint(x: rectangle.minX, y: rectangle.maxY))
            path.closeSubpath()
        }
        if family == 1 { context.draw(image, in: rectangle); return }
        let shading: GraphicsContext.Shading
        switch family {
        case 0:
            shading = .tiledImage(image, origin: CGPoint(x: 1.25, y: 2.5),
                sourceRect: CGRect(x: 0.25, y: 0.125, width: 0.5, height: 0.75), scale: 2)
        case 2, 3:
            let gradient = Gradient(stops: [
                .init(color: Color(.sRGB, red: 0.25, green: 0.5, blue: 0.75, opacity: 0.75), location: 0.15),
                .init(color: Color(.sRGB, red: 0.75, green: 0.25, blue: 0.5, opacity: 0.5), location: 0.4),
                .init(color: Color(.sRGB, red: 0.5, green: 0.75, blue: 0.25), location: 0.85)])
            shading = index == 0 ? .linearGradient(gradient,
                startPoint: CGPoint(x: 2, y: 3), endPoint: CGPoint(x: 21, y: 20))
                : .conicGradient(gradient, center: CGPoint(x: 11, y: 12), angle: .radians(0.25))
        default:
            let shader = Shader(function: ShaderFunction(library: library, name: "custom_filter_dither"),
                arguments: [.float4(0.25, 0.5, 0.75, 0.75)])
            shading = .shader(shader)
        }
        context.fill(path, with: shading, style: .init(antialiased: true))
    }

    private func drawChildPaint(_ scene: Int, context: inout GraphicsContext, image: VUI.Image, library: ShaderLibrary) {
        if scene >= 96 {
            let family = (scene - 96) / 8
            context.opacity = 0.625
            context.drawLayer { child in
                child.addFilter(.blur(radius: 2))
                childPaint(family, 0, 0, context: &child, image: image, library: library)
                childPaint(family, 1, 0, context: &child, image: image, library: library)
            }
            return
        }
        let variant = scene / 2 % 8, family = scene / 16
        context.opacity = 0.625
        context.drawLayer { child in
            if variant & 4 != 0 {
                var matrix = ColorMatrix()
                matrix.a5 = 0.0625
                child.addFilter(.colorMatrix(matrix))
            }
            childPaint(family, 0, variant, context: &child, image: image, library: library)
            childPaint(family, 1, variant, context: &child, image: image, library: library)
        }
    }


    private func library() throws -> ShaderLibrary {
        let url = Bundle.module.bundleURL
        let bundle = try XCTUnwrap(Bundle(url: url.deletingLastPathComponent()
            .appendingPathComponent(url.lastPathComponent.replacingOccurrences(of: "VUITests", with: "VUI"))))
        return ShaderLibrary(url: try XCTUnwrap(bundle.url(forResource: "custom_filter_dither.frag",
            withExtension: "spv", subdirectory: "SPIRV")))
    }

    private func configure(_ context: inout GraphicsContext, scene: Int) {
        guard scene < 96 else { return }
        let variant = scene / 2 % 8
        if variant & 2 != 0 {
            context.clip(to: Path(CGRect(x: 5, y: 6, width: 13, height: 13)), style: .init(antialiased: false))
        }
        if variant & 1 != 0 {
            context.concatenate(.init(a: 0.875, b: 0.125, c: -0.125, d: 1, tx: 2.5, ty: -1.25))
        }
    }

    private func discardCommands(_ item: RBDisplayList.Item) {
        item.recording = nil
        if let layer = (item as? RBDisplayList.LayerItem)?.layer {
            for child in layer.items { discardCommands(child) }
        }
    }

    private func complete(_ commands: CommandBuffer) {
        let done = expectation(description: "Child paint GPU completion")
        commands.addCompletedHandler { _ in done.fulfill() }
        XCTAssertNoThrow(try commands.commit())
        wait(for: [done], timeout: 15)
    }

    @MainActor
    func testAdmittedLeafPaintsRenderWithoutCommandReplay() async throws {
        try await withChildPaintDevice { device in
            let image = try bitmap(device: device)
            let shader = Shader(function: ShaderFunction(library: try library(), name: "custom_filter_dither"),
                                arguments: [.float4(0.25, 0.5, 0.75, 0.75)])
            let color = GraphicsContext.Shading.color(.red)
            let gradient = GraphicsContext.Shading.linearGradient(
                Gradient(colors: [.red, .blue]), startPoint: .zero, endPoint: CGPoint(x: 20, y: 0))
            let tile = GraphicsContext.Shading.tiledImage(image)
            let custom = GraphicsContext.Shading.shader(shader)
            let rect = Path(CGRect(x: 3, y: 4, width: 16, height: 14))
            var path = Path()
            path.move(to: CGPoint(x: 3, y: 4))
            path.addLine(to: CGPoint(x: 20, y: 12))
            path.addLine(to: CGPoint(x: 5, y: 18))
            path.closeSubpath()

            func check<C, F>(_ type: RBDisplayList.GenericItem1<C, F>.Type,
                             draw: (inout GraphicsContext) throws -> Void) throws {
                let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
                let target = try XCTUnwrap(GraphicsContext(
                    sceneResources: SceneResources(), environment: .init(),
                    viewport: viewport, contentOffset: .zero, contentScaleFactor: 1,
                    resolution: viewport.size, commandBuffer: commands))
                retainedResources = target.deviceResources
                target.clear(with: .clear)
                var recording = target.recordingContext(size: viewport.size)
                try draw(&recording)
                let contents = try XCTUnwrap(recording.recording).moveContents()
                defer { withExtendedLifetime(contents) {} }
                let layer = try XCTUnwrap(contents.rootLayer)
                let item = try XCTUnwrap(layer.singleItem as? RBDisplayList.GenericItem1<C, F>, "\(type)")
                // No frontend command may hide an omitted specialization.
                item.recording = nil
                let options = RBDisplayList.RenderingOptions(
                    transform: .identity, pixels: .identity, opacity: 1, viewport: viewport)
                XCTAssertTrue(item.canRenderPrepared(options: options), "\(type)")
                XCTAssertEqual(target.drawPreparedRoot(layer, recordsContentBounds: false), .rendered, "\(type)")
                target.finish()
                complete(commands)
                let bytes = try readGraphicsRGBA8(target.backdrop, device: device, clampsRGBToAlpha: false)
                XCTAssertTrue(stride(from: 3, to: bytes.count, by: 4).contains { bytes[$0] > 0 }, "\(type)")
            }

            typealias Leaf<C: RBCoverageValue, F: RBFillTransform> = RBDisplayList.GenericItem1<C, F>
            typealias Stroke = RBCoverage.Stroke<RBCoverage.StrokeablePath>
            try check(Leaf<RBCoverage.Primitive, RBFill.Color>.self) { $0.fill(rect, with: color) }
            try check(Leaf<RBCoverage.Primitive, RBFill.Gradient>.self) { $0.fill(rect, with: gradient) }
            try check(Leaf<RBCoverage.Primitive, RBFill.Image>.self) { $0.fill(rect, with: tile) }
            try check(Leaf<RBCoverage.Primitive, RBFill.Custom>.self) { $0.fill(rect, with: custom) }
            try check(Leaf<RBCoverage.Path, RBFill.Color>.self) { $0.fill(path, with: color) }
            try check(Leaf<RBCoverage.Path, RBFill.Gradient>.self) { $0.fill(path, with: gradient) }
            try check(Leaf<RBCoverage.Path, RBFill.Image>.self) { $0.fill(path, with: tile) }
            try check(Leaf<RBCoverage.Path, RBFill.Custom>.self) { $0.fill(path, with: custom) }
            try check(Leaf<Stroke, RBFill.Color>.self) { $0.stroke(path, with: color, lineWidth: 2) }
            try check(Leaf<Stroke, RBFill.Gradient>.self) { $0.stroke(path, with: gradient, lineWidth: 2) }
            try check(Leaf<Stroke, RBFill.Custom>.self) { $0.stroke(path, with: custom, lineWidth: 2) }
            try check(Leaf<RBCoverage.Glyphs, RBFill.Color>.self) { context in
                var root = URL(fileURLWithPath: #filePath)
                for _ in 0..<5 { root.deleteLastPathComponent() }
                let url = root.appendingPathComponent("Sources/VUI/Resources/Fonts/NotoSans/NotoSans-VariableFont_wdth,wght.ttf")
                let font = try XCTUnwrap(VVD.Font(path: url.path))
                font.pointSize = 12
                let input = try XCTUnwrap(RBGlyphFont.snapshot(font: font, scale: 1))
                let source = RBGlyphSource(font: input.font, glyphs: [36], positions: [.zero],
                    transform: CGAffineTransform(a: 12, b: 0, c: 0, d: -12, tx: 4, ty: 18),
                    dilationVector: .zero, shouldDrawBitmapRuns: true)
                var drawing = GraphicsContext.TextDrawing(contents: .glyphs([]), origin: .zero,
                    scale: 1, frame: viewport, snapOrigin: false, snappingOrigin: nil, clipBounds: false)
                drawing.glyphSource = source
                drawing.glyphBasis = source.transform
                context.draw(drawing, shading: color)
            }
        }
    }

    @MainActor
    func testPublicChildrenAndReplay() async throws {
        try await withChildPaintDevice { device in
            try checkImages(device: device, transports: [0, 1, 2])
        }
    }

    @MainActor
    func testAlphaOffsetChildrenAndReplay() async throws {
        try await withChildPaintDevice { device in
            try checkImages(device: device, transports: [0, 1, 2], scenes: (0..<96).filter { $0 / 2 % 8 >= 4 })
        }
    }

    @MainActor
    func testBlurChildrenAndReplay() async throws {
        // Medium/high metadata still uses the command receiver. Its
        // sampling variants are outside the connected typed Image executor.
        try await withChildPaintDevice { device in
            try checkImages(device: device, transports: [0, 1, 2], scenes: (96..<112).filter { $0 / 2 % 4 < 2 })
            try checkImages(device: device, transports: [0, 1], scenes: (96..<112).filter { $0 / 2 % 4 >= 2 })
        }
    }

    private final class Retirement {
        let signal: DispatchSemaphore
        init(_ signal: DispatchSemaphore) { self.signal = signal }
        deinit { signal.signal() }
    }

    private final class ObservedPaint<C: RBCoverageValue, F: RBFillTransform>: RBDisplayList.GenericItem1<C, F> {
        var prepared: ((RBDisplayList.RenderState, RBDisplayList.Item) -> Void)?
        var rendered: ((RBDisplayList.RenderState, RBRenderPass, Bool) -> Void)?
        override func prepare(_ state: RBDisplayList.RenderState) -> Bool {
            let result = super.prepare(state)
            prepared?(state, self)
            return result
        }
        override func render(_ state: RBDisplayList.RenderState, in pass: RBRenderPass,
                             offset: SIMD2<Int32>, masked: Bool, blend: RBBlendFunction) -> Bool {
            rendered?(state, pass, false)
            let result = super.render(state, in: pass, offset: offset, masked: masked, blend: blend)
            rendered?(state, pass, true)
            return result
        }
    }

    @MainActor
    func testPreparedTransferBorrowsItemsAndRetiresSourceTask() async throws {
        try await withChildPaintDevice { device in
            try checkPreparedTransfer(device: device, alphaOffset: false)
        }
    }

    @MainActor
    func testAlphaOffsetRetainsMiddleTaskAndTwoInnerSpills() async throws {
        try await withChildPaintDevice { device in
            try checkPreparedTransfer(device: device, alphaOffset: true)
        }
    }

    @MainActor
    func testBlurTransfersChildDependenciesAndRetiresMiddleTask() async throws {
        try await withChildPaintDevice { device in
            try checkPreparedTransfer(device: device, alphaOffset: false, blur: true)
        }
    }

    @MainActor
    func testUnsupportedBlurImageSamplingRejectsBeforeEncoding() async throws {
        try await withChildPaintDevice { device in
            try checkUnsupportedBlurImageSampling(device: device)
        }
    }

    private func checkUnsupportedBlurImageSampling(device: GraphicsDeviceContext) throws {
        let library = try library()
        for interpolation: VUI.Image.Interpolation in [.medium, .high] {
            let image = try bitmap(device: device, interpolation: interpolation)
            for family in 0..<2 {
                let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(device.renderQueue()?.makeCommandBuffer()))
                let context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                    viewport: viewport, contentOffset: .zero, contentScaleFactor: 1,
                    resolution: viewport.size, commandBuffer: commands))
                retainedResources = context.deviceResources
                var recorder = context.recordingContext(size: viewport.size)
                drawChildPaint(96 + family * 8, context: &recorder, image: image, library: library)
                let contents = recorder.recording!.moveContents()
                let root = try XCTUnwrap(contents.rootLayer)
                for item in root.items { discardCommands(item) }
                context.finish()
                let encoderCount = commands.encoders.count
                XCTAssertEqual(context.drawPreparedRoot(root, recordsContentBounds: false), .rejected)
                XCTAssertEqual(commands.encoders.count, encoderCount)
                complete(commands)
                withExtendedLifetime(contents) {}
            }
        }
    }

    private func checkPreparedTransfer(device: GraphicsDeviceContext, alphaOffset: Bool, blur: Bool = false) throws {
        let filtered = alphaOffset || blur
        let image = try bitmap(device: device, interpolation: .low)
        let library = try library()
        for family in 0..<(blur ? 2 : 6) {
            let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(device.renderQueue()?.makeCommandBuffer()))
            let context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                viewport: viewport, contentOffset: .zero, contentScaleFactor: 1,
                resolution: viewport.size, commandBuffer: commands))
            retainedResources = context.deviceResources
            let receiver = RBDisplayList.Builder()
            receiver.setProfile(.init(rawValue: filtered ? 0 : 2))
            let retired = DispatchSemaphore(value: 0)
            var sourceTasks: [() -> RBDisplayList.LayerTask?] = []
            weak var parentTask: RBDisplayList.LayerTask?
            weak var middleTask: RBDisplayList.LayerTask?
            var events: [String] = []
            var paintStates: [SIMD2<UInt32>] = []
            var operationStart = 0
            func observe<C, F>(_ source: RBDisplayList.GenericItem1<C, F>, index: Int) -> RBDisplayList.Item {
                let item = ObservedPaint(coverage: source.coverage, fill: source.fill,
                    transform: source.transform, clip: source.clip)
                item.alpha = source.alpha
                item.style = source.style
                item.prepared = { state, item in
                    let task = state.context!.pointee.task
                    sourceTasks.append { [weak task] in task }
                    XCTAssertEqual(item.alpha, filtered ? 1 : index == 0 ? 0.75 : 0.5)
                    if blur {
                        let middle = state.context!.pointee.previous!.pointee.task
                        if index == 0 { middleTask = middle }
                        else { XCTAssertTrue(middle === middleTask) }
                        XCTAssertEqual(task.scale, 1)
                    }
                    events.append("prepare\(index)")
                    XCTAssertTrue(commands.encoders.isEmpty)
                    if family < 2 { XCTAssertEqual(state.preparedImage(for: item)?.texture.width, 4) }
                    if family >= 4 { XCTAssertTrue(state.preparedCustomImages(for: item).isEmpty) }
                }
                item.rendered = { state, pass, after in
                    if blur {
                        XCTAssertNil(middleTask, "The moved LayerItems must not retain their middle task")
                        XCTAssertTrue(state.context?.pointee.task === sourceTasks[index]())
                        XCTAssertTrue(sourceTasks[index]()?.parent === parentTask)
                    } else {
                        XCTAssertTrue(sourceTasks.allSatisfy { $0() == nil }, "Transferred Items must not keep source tasks alive")
                        XCTAssertTrue(state.context?.pointee.task === parentTask)
                    }
                    XCTAssertEqual(pass.outputAttachment, blur ? 0 : 2)
                    XCTAssertEqual(Array(events.prefix(2)), ["prepare0", "prepare1"])
                    if after {
                        for operation in Array(pass.queue!.operations.dropFirst(operationStart)) where operation.write & (blur ? 2 : 4) != 0 {
                            XCTAssertEqual(operation.state.y & 0x8000 != 0, !blur)
                            paintStates.append(operation.state)
                        }
                    } else {
                        operationStart = pass.queue?.operations.count ?? 0
                        events.append("render\(index)")
                    }
                }
                return item
            }
            func copySource() throws -> [RBDisplayList.Item] {
                var recorder = context.recordingContext(size: viewport.size)
                recorder.recording!.builder.heap.ownObject(Retirement(retired))
                drawChildPaint(blur ? 96 + family * 8 : family * 16 + (alphaOffset ? 8 : 0), context: &recorder, image: image, library: library)
                let contents = recorder.recording!.moveContents()
                let source = try XCTUnwrap(contents.rootLayer?.singleItem)
                let copy = try XCTUnwrap(source.copy(using: receiver) as? RBDisplayList.LayerItem)
                if filtered {
                    copy.applyTransform(.init(builder: receiver, transform: .identity), applyingOuterState: true)
                }
                discardCommands(copy)
                let children = try XCTUnwrap(copy.layer).items
                XCTAssertEqual(children.count, 2)
                return try children.enumerated().map { index, item in
                    if let value = item as? RBDisplayList.GenericItem1<RBCoverage.Path, RBFill.Image> { return observe(value, index: index) }
                    if let value = item as? RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Image> { return observe(value, index: index) }
                    if let value = item as? RBDisplayList.GenericItem1<RBCoverage.Path, RBFill.Gradient> { return observe(value, index: index) }
                    if let value = item as? RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Gradient> { return observe(value, index: index) }
                    if let value = item as? RBDisplayList.GenericItem1<RBCoverage.Path, RBFill.Custom> { return observe(value, index: index) }
                    return observe(try XCTUnwrap(item as? RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Custom>), index: index)
                }
            }
            let items = try copySource()
            XCTAssertEqual(retired.wait(timeout: .now() + 5), .success)
            let child: RBDisplayList.Layer
            if filtered {
                receiver.setProfile(.init(rawValue: 2))
                child = RBDisplayList.Layer()
                for item in items { receiver.draw(item, in: child) }
                XCTAssertEqual(child.items.count, 2)
                for (index, item) in child.items.enumerated() {
                    let wrapper = try XCTUnwrap(item as? RBDisplayList.LayerItem)
                    XCTAssertEqual(wrapper.alpha, index == 0 ? 0.75 : 0.5)
                    XCTAssertTrue(wrapper.layer?.singleItem === items[index])
                    if blur {
                        let filter = try XCTUnwrap(wrapper.layer?.firstFilter as? RBDisplayList.GenericFilter<RBFilter.GaussianBlur>)
                        XCTAssertEqual(filter.filter.radii, SIMD2(repeating: 2))
                        XCTAssertEqual(wrapper.layer?.scale, 0)
                        XCTAssertNil(filter.next)
                    } else {
                        let filter = try XCTUnwrap(wrapper.layer?.firstFilter as? RBDisplayList.GenericFilter<RBFilter.ColorMatrix>)
                        XCTAssertEqual(filter.filter.function.colorMatrix(options: []).a5, 0.0625)
                        XCTAssertNil(filter.next)
                    }
                }
            } else {
                child = RBDisplayList.Layer(taking: items)
            }
            let recordedNext = items.map { $0.next.map(ObjectIdentifier.init) }
            let group = RBDisplayList.LayerItem(layer: child, profile: .init(rawValue: 2))
            group.alpha = 0.625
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
            weak var rootTask = state.rootTasks.first
            if alphaOffset {
                let key = UInt(bitPattern: Unmanaged.passUnretained(group).toOpaque())
                parentTask = rootTask?.findTask(key: key, serial: 0)
                XCTAssertFalse(parentTask === rootTask)
                XCTAssertTrue(parentTask?.parent === rootTask)
                XCTAssertEqual(Array(try XCTUnwrap(rootTask).items).count, 1)
                XCTAssertTrue(rootTask?.items.first(where: { _ in true })?.recordedItem === group)
                XCTAssertNotEqual(try XCTUnwrap(parentTask).flags & 8, 0)
            } else {
                parentTask = rootTask
            }
            XCTAssertEqual(sourceTasks.count, 2)
            if blur {
                XCTAssertNil(middleTask)
                var dependencies: [ObjectIdentifier] = []
                var node = rootTask?.children
                while let current = node {
                    dependencies.append(ObjectIdentifier(try XCTUnwrap(current.task)))
                    node = current.next
                }
                XCTAssertEqual(Set(dependencies), Set(try sourceTasks.map { ObjectIdentifier(try XCTUnwrap($0())) }))
                for (index, wrapper) in child.items.enumerated() {
                    let key = UInt(bitPattern: Unmanaged.passUnretained(wrapper).toOpaque())
                    XCTAssertTrue(rootTask?.findTask(key: key, serial: 0) === sourceTasks[index]())
                    XCTAssertNil(rootTask?.findTask(key: key, serial: 1))
                    XCTAssertTrue(sourceTasks[index]()?.parent === rootTask)
                }
            } else {
                XCTAssertTrue(sourceTasks.allSatisfy { $0() == nil })
                XCTAssertNil(parentTask?.children)
            }
            let prepared = Array(try XCTUnwrap(parentTask).items)
            XCTAssertEqual(prepared.count, alphaOffset ? 6 : 4)
            if alphaOffset {
                for (index, reference) in prepared.enumerated() where index % 3 != 1 {
                    guard case let .spill(pointer) = reference else {
                        return XCTFail("Each filtered paint needs its own Spill scope")
                    }
                    let spill = pointer.pointee
                    XCTAssertEqual(spill.starts, index % 3 == 0)
                    XCTAssertEqual(spill.alpha, index % 3 == 0 ? 1 : index == 2 ? 0.75 : 0.5)
                    XCTAssertEqual(spill.filter != nil, index % 3 == 2)
                }
            }
            XCTAssertEqual(prepared.compactMap(\.recordedItem).map(ObjectIdentifier.init), (blur ? child.items : items).map(ObjectIdentifier.init))
            XCTAssertEqual(items.map { $0.next.map(ObjectIdentifier.init) }, recordedNext)
            XCTAssertEqual(events, ["prepare0", "prepare1"])
            XCTAssertTrue(state.finish())
            XCTAssertNil(parentTask)
            XCTAssertNil(rootTask)
            XCTAssertEqual(events, blur ? ["prepare0", "prepare1", "render1", "render0"] :
                ["prepare0", "prepare1", "render0", "render1"])
            XCTAssertGreaterThanOrEqual(paintStates.count, 2)
            if blur {
                XCTAssertTrue(sourceTasks.allSatisfy { $0() == nil })
                XCTAssertGreaterThan(commands.encoders.count, 2)
            } else {
                XCTAssertEqual(commands.encoders.count, alphaOffset ? 2 : 1)
            }
            XCTAssertTrue((commands.descriptors.last?.colorAttachments.first?.renderTarget as AnyObject?) ===
                          (context.backdrop as AnyObject))
            if family < 2 { XCTAssertGreaterThan(frame.textureSnapshot.count, 1) }
            if family >= 4 { XCTAssertEqual(frame.functionSnapshot.count, 2) }
            complete(commands)
            withExtendedLifetime((receiver, layer)) {}
        }
    }

    private func checkImages(device: GraphicsDeviceContext, transports: [Int], scenes: [Int]? = nil) throws {
        let image = try bitmap(device: device, interpolation: .low)
        let library = try library()
        let url = try XCTUnwrap(Bundle.module.url(forResource: "child_paint_tasks", withExtension: "zst"))
        let stream = OutputStream.toMemory()
        guard case .success = decompress(input: InputStream(url: url)!, output: stream, algorithm: .zstd) else {
            return XCTFail("Unable to decode complete child paint fixtures")
        }
        let reference = try XCTUnwrap(stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data)
        XCTAssertEqual(reference.count, 112 * 2304)
        func renderRootCustom(_ family: Int) throws -> [UInt8] {
            let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
            var context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                viewport: viewport, contentOffset: .zero, contentScaleFactor: 1,
                resolution: viewport.size, commandBuffer: commands))
            retainedResources = context.deviceResources
            context.clear(with: .clear)
            childPaint(family, 0, 0, context: &context, image: image, library: library)
            childPaint(family, 1, 0, context: &context, image: image, library: library)
            context.finish()
            complete(commands)
            return try readGraphicsRGBA8(context.backdrop, device: device, clampsRGBToAlpha: false)
        }
        // Reuse one Library across root and child rendering. Output-specific
        // fragment functions and pipelines must not replace the root variants.
        let rootCustom = try [4, 5].map(renderRootCustom)
        XCTAssertTrue(rootCustom.allSatisfy { $0.contains(where: { $0 != 0 }) })
        for scene in scenes ?? self.scenes {
            let input: VUI.Image
            if scene >= 96 {
                let interpolation: [VUI.Image.Interpolation] = [.none, .low, .medium, .high]
                input = try bitmap(device: device, interpolation: interpolation[(scene - 96) / 2 % 4])
            } else {
                input = image
            }
            var outputs: [[UInt8]] = []
            for transport in transports {
                let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
                var context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                    viewport: viewport, contentOffset: .zero, contentScaleFactor: 1,
                    resolution: viewport.size, commandBuffer: commands))
                retainedResources = context.deviceResources
                context.clear(with: .clear)
                configure(&context, scene: scene)
                if transport == 0 {
                    drawChildPaint(scene, context: &context, image: input, library: library)
                } else {
                    var recorder = context.recordingContext(size: viewport.size)
                    drawChildPaint(scene, context: &recorder, image: input, library: library)
                    let contents = recorder.recording!.moveContents()
                    let root = try XCTUnwrap(contents.rootLayer)
                    let group = try XCTUnwrap(root.singleItem as? RBDisplayList.LayerItem)
                    XCTAssertEqual(group.layer?.items.count, 2)
                    if transport == 2 {
                        for item in root.items { discardCommands(item) }
                        XCTAssertEqual(context.drawPreparedRoot(root, recordsContentBounds: false), .rendered, "typed scene \(scene)")
                    } else {
                        contents.draw(in: context)
                        XCTAssertNotNil(group.recording)
                    }
                    withExtendedLifetime(contents) {}
                }
                context.finish()
                complete(commands)
                let pixels = try readGraphicsRGBA8(context.backdrop, device: device, clampsRGBToAlpha: false)
                let expected = reference[scene * 2304..<(scene + 1) * 2304]
                let maximum = zip(pixels, expected).map { abs(Int($0) - Int($1)) }.max() ?? 0
                XCTAssertLessThanOrEqual(maximum, 2, "scene \(scene), transport \(transport)")
                print("CHILD_PAINT scene=\(scene) transport=\(transport) max=\(maximum)")
                outputs.append(pixels)
                if let folder = ProcessInfo.processInfo.environment["VUI_CHILD_PAINT_CAPTURE_DIRECTORY"] {
                    let directory = URL(fileURLWithPath: folder)
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    try Data(pixels).write(to: directory.appendingPathComponent("\(scene)-\(transport).rgba"))
                }
            }
            for output in outputs.dropFirst() { XCTAssertEqual(outputs[0], output, "transport scene \(scene)") }
        }
        for (family, expected) in zip([4, 5], rootCustom) {
            XCTAssertEqual(try renderRootCustom(family), expected, "root output after child cache reuse")
        }
    }
}
