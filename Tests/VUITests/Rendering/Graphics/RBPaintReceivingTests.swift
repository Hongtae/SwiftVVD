import Foundation
import VVD
import XCTest
@testable import VUI

final class RBPaintReceivingTests: XCTestCase {
    private let viewport = CGRect(x: 0, y: 0, width: 24, height: 24)
    private let affine = CGAffineTransform(a: 0.875, b: 0.125, c: -0.125, d: 1, tx: 2.5, ty: -1.25)

    private final class BitmapProvider: AnyImageProviderBox, @unchecked Sendable {
        let image: GraphicsImage
        init(_ image: GraphicsImage) { self.image = image }
        override func resolveImage(in context: GraphicsContext) -> VUI.Image.Resolved {
            VUI.Image.Resolved(image: image, decorative: true)
        }
    }

    private func draw(_ context: inout GraphicsContext, scene: Int, image: VUI.Image? = nil) {
        let rect = CGRect(x: 4, y: 5, width: 16, height: 14)
        var path = Path(rect)
        if scene & 1 != 0 {
            path = Path()
            path.move(to: CGPoint(x: 3, y: 4))
            path.addCurve(to: CGPoint(x: 21, y: 20),
                control1: CGPoint(x: 22, y: 1), control2: CGPoint(x: 1, y: 23))
            path.addLine(to: CGPoint(x: 3, y: 21))
            path.closeSubpath()
        }
        context.opacity = 0.75
        if scene / 32 == 0 {
            context.draw(image!, in: rect)
            return
        }
        let gradient = Gradient(stops: [
            .init(color: Color(.sRGB, red: 0.25, green: 0.5, blue: 0.75, opacity: 0.75), location: 0.15),
            .init(color: Color(.sRGB, red: 0.75, green: 0.25, blue: 0.5, opacity: 0.5), location: 0.4),
            .init(color: Color(.sRGB, red: 0.5, green: 0.75, blue: 0.25, opacity: 1), location: 0.85)])
        let shading: GraphicsContext.Shading
        switch scene / 32 {
        case 1: shading = .tiledImage(image!, origin: CGPoint(x: 1.25, y: 2.5), scale: 2)
        case 2: shading = .linearGradient(gradient, startPoint: CGPoint(x: 2, y: 3), endPoint: CGPoint(x: 21, y: 20))
        case 3: shading = .radialGradient(gradient, center: CGPoint(x: 11, y: 12), startRadius: 1, endRadius: 14)
        default: shading = .conicGradient(gradient, center: CGPoint(x: 11, y: 12), angle: .radians(0.25))
        }
        context.fill(path, with: shading, style: .init(antialiased: false))
    }

    private func configure(_ context: inout GraphicsContext, scene: Int) {
        if scene & 16 != 0 {
            context.clip(to: Path(CGRect(x: 6, y: 7, width: 10, height: 9)), style: .init(antialiased: false))
        }
        if scene & 4 != 0 { context.concatenate(affine) }
    }

    private func drawLayer(_ context: inout GraphicsContext, scene: Int, image: VUI.Image? = nil) {
        if scene & 8 != 0 {
            context.drawLayer { child in draw(&child, scene: scene, image: image) }
        } else { draw(&context, scene: scene, image: image) }
    }

    private func leaf(_ item: RBDisplayList.Item) throws -> RBDisplayList.Item {
        if let group = item as? RBDisplayList.LayerItem {
            return try leaf(XCTUnwrap(group.layer?.singleItem))
        }
        return item
    }

    private func gradient(_ item: RBDisplayList.Item) throws -> RBFill.Gradient {
        let item = try leaf(item)
        if let path = item as? RBDisplayList.GenericItem1<RBCoverage.Path, RBFill.Gradient> { return path.fill }
        return try XCTUnwrap(item as? RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Gradient>).fill
    }

    private func discardCommands(_ item: RBDisplayList.Item) {
        item.recording = nil
        if let group = item as? RBDisplayList.LayerItem {
            for child in group.layer?.items ?? [] { discardCommands(child) }
        }
    }

    private func owns<T>(_ pointer: UnsafeMutablePointer<T>, count: Int = 1,
                         heap: RBHeap.Storage, file: StaticString = #filePath, line: UInt = #line) {
        let address = UInt(bitPattern: pointer)
        let end = address + UInt(count * MemoryLayout<T>.stride)
        let resident = heap.withUnsafeMutablePointers { header, inline in
            let start = UInt(bitPattern: inline)
            if address >= start && end <= start + UInt(heap.capacity) { return true }
            var entry = header.pointee.head
            while let current = entry {
                let value = current.pointee
                let start = UInt(bitPattern: value.value)
                if value.kind == .allocation, address >= start, end <= start + 4096 { return true }
                entry = value.next
            }
            return false
        }
        XCTAssertTrue(resident, file: file, line: line)
    }

    func testGradientRecordingAndReceivingOwnIndependentPaint() throws {
        for scene in 64..<160 {
            let list = RBDisplayList(viewport: viewport)
            var context = GraphicsContext(recording: list, environment: .init(),
                inputs: .init(sceneResources: SceneResources(), viewport: viewport,
                              contentScaleFactor: 1, resourceCommandQueue: nil))
            configure(&context, scene: scene)
            drawLayer(&context, scene: scene)
            let contents = list.moveContents()
            let source = try XCTUnwrap(contents.rootLayer?.singleItem)
            let sourceLeaf = try leaf(source)
            let sourcePaint = try gradient(source)
            let savedStops = Array(sourcePaint.stopStorage)
            let logical = RBDisplayList.Builder()
            let replay = source.copy(using: logical)
            let replayPaint = try gradient(replay)
            XCTAssertNotEqual(replayPaint.stopStorage.baseAddress, sourcePaint.stopStorage.baseAddress)
            XCTAssertEqual(try leaf(replay).headerFlags & 0x80, 0)
            discardCommands(replay)
            let receiver = RBDisplayList.Builder()
            receiver.setProfile(.init(rawValue: 2))
            let copied = replay.copy(using: receiver)
            copied.applyTransform(.init(builder: receiver), applyingOuterState: true)
            let layer = RBDisplayList.Layer()
            receiver.draw(copied, in: layer)
            let item = try leaf(XCTUnwrap(layer.singleItem))
            let paint = try gradient(item)
            owns(try XCTUnwrap(paint.stopStorage.baseAddress), count: paint.stopStorage.count, heap: receiver.heap)
            if let transform = paint.transform { owns(transform, heap: receiver.heap) }
            XCTAssertNotEqual(paint.stopStorage.baseAddress, replayPaint.stopStorage.baseAddress)
            XCTAssertEqual(paint.stopStorage.map(\.location), savedStops.map(\.location))
            XCTAssertEqual(paint.stopStorage.map(\.color), savedStops.map(\.color))
            XCTAssertEqual(item.alpha, 0.75)
            XCTAssertNil(item.recording)
            XCTAssertNotNil(sourceLeaf.recording)
            XCTAssertEqual(sourceLeaf.headerFlags & 0x80, 0)
            XCTAssertNil(sourcePaint.transform)
            if scene & 1 != 0 {
                XCTAssertTrue(item is RBDisplayList.GenericItem1<RBCoverage.Path, RBFill.Gradient>)
                XCTAssertEqual(item.headerFlags & 0x80, 0x80)
            } else {
                let primitive = try XCTUnwrap(item as? RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Gradient>)
                if scene & 24 == 16 {
                    XCTAssertEqual(primitive.coverage.rect.cgRect, CGRect(x: 6, y: 7, width: 10, height: 9))
                    XCTAssertEqual(primitive.transform, .identity)
                    if scene & 4 != 0 { XCTAssertEqual(paint.transform?.pointee.cgAffineTransform, affine) }
                } else {
                    XCTAssertEqual(primitive.coverage.rect.cgRect, CGRect(x: 4, y: 5, width: 16, height: 14))
                    XCTAssertNil(paint.transform)
                }
            }
            // A second receiving Heap must also own an already-compensated
            // transform independently. Mutation must not alter either source.
            let another = RBDisplayList.Builder()
            another.setProfile(.init(rawValue: 2))
            let second = item.copy(using: another)
            let secondPaint = try gradient(second)
            XCTAssertNotEqual(secondPaint.stopStorage.baseAddress, paint.stopStorage.baseAddress)
            if let transform = paint.transform {
                XCTAssertNotEqual(secondPaint.transform, transform)
                XCTAssertEqual(secondPaint.transform?.pointee.cgAffineTransform, transform.pointee.cgAffineTransform)
                secondPaint.transform?.pointee.origin.x += 100
                XCTAssertEqual(transform.pointee.cgAffineTransform, affine)
            }
            secondPaint.stopStorage[0].location = -100
            XCTAssertEqual(sourcePaint.stopStorage[0].location, savedStops[0].location)
            XCTAssertEqual(paint.stopStorage[0].location, savedStops[0].location)
            withExtendedLifetime((contents, logical, receiver, another, layer)) {}
        }
    }

    @MainActor
    func testImageCopiesRegisterTheSameResourceInEachReceivingHeap() async throws {
        let device = try await makeScopedGraphicsDevice()
        var retainedResources: RenderDeviceResources?
        defer { withExtendedLifetime(retainedResources) {} }
        let image = try bitmap(device: device)
        for scene in 0..<64 {
            let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
            let context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                viewport: viewport, contentOffset: .zero, contentScaleFactor: 1,
                resolution: viewport.size, commandBuffer: commands))
            retainedResources = context.deviceResources
            var recorder = context.recordingContext(size: viewport.size)
            configure(&recorder, scene: scene)
            drawLayer(&recorder, scene: scene, image: image)
            let contents = recorder.recording!.moveContents()
            let source = try leaf(XCTUnwrap(contents.rootLayer?.singleItem))
            func paint(_ item: RBDisplayList.Item) throws -> RBFill.Image {
                if let path = item as? RBDisplayList.GenericItem1<RBCoverage.Path, RBFill.Image> { return path.fill }
                return try XCTUnwrap(item as? RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Image>, "scene \(scene)").fill
            }
            let original = try paint(source)
            let texture = try XCTUnwrap(original.image.texture)
            let resource = Unmanaged.passUnretained(texture as AnyObject).toOpaque()
            let replayBuilder = RBDisplayList.Builder()
            let replay = source.copy(using: replayBuilder)
            let pixelBuilder = RBDisplayList.Builder()
            pixelBuilder.setProfile(.init(rawValue: 2))
            let received = replay.copy(using: pixelBuilder)
            let copy = try paint(received)
            XCTAssertTrue(copy.image.texture === texture)
            XCTAssertEqual(copy.transform, original.transform)
            XCTAssertEqual(copy.tint, original.tint)
            XCTAssertEqual(copy.window, original.window)
            XCTAssertEqual(copy.destinationRect, original.destinationRect)
            XCTAssertEqual(copy.usesImageAlpha, original.usesImageAlpha)
            XCTAssertEqual(source.headerFlags & 0x80, 0)
            XCTAssertEqual(replay.headerFlags & 0x80, 0)
            XCTAssertEqual(received.headerFlags & 0x80, scene >= 32 && scene & 1 != 0 ? 0x80 : 0)
            for builder in [replayBuilder, pixelBuilder] {
                let count = builder.heap.withUnsafeMutablePointerToHeader { header in
                    var count = 0
                    var entry = header.pointee.head
                    while let current = entry {
                        let value = current.pointee
                        if value.kind == .resource && value.value == resource { count += 1 }
                        entry = value.next
                    }
                    return count
                }
                XCTAssertEqual(count, 1)
            }
            received.recording = nil
            XCTAssertNotNil(source.recording)
            // The same resolved paint can be used by a subsequent Path fill.
            // Keep this factory/visitor control separate from tiled-image
            // command admission and from successful Stroke replacement.
            var path = Path()
            path.move(to: CGPoint(x: 3, y: 4))
            path.addCurve(to: CGPoint(x: 21, y: 20),
                control1: CGPoint(x: 22, y: 1), control2: CGPoint(x: 1, y: 23))
            path.closeSubpath()
            let pathSource = RBDisplayList.Item.make(recording: .init(state: source.state,
                contents: .fill(path, .init(storage: .resolved(.fillImage(original))), .init(antialiased: false)),
                geometryBounds: path.boundingBoxOfPath), using: replayBuilder.heap)
            XCTAssertTrue(pathSource is RBDisplayList.GenericItem1<RBCoverage.Path, RBFill.Image>)
            let pathCopy = pathSource.copy(using: pixelBuilder)
            XCTAssertTrue(pathCopy is RBDisplayList.GenericItem1<RBCoverage.Path, RBFill.Image>)
            XCTAssertEqual(pathCopy.headerFlags & 0x80, 0x80)
            XCTAssertEqual(pathSource.headerFlags & 0x80, 0)
            XCTAssertTrue(try paint(pathCopy).image.texture === texture)
            context.finish()
            complete(commands)
            withExtendedLifetime((contents, replayBuilder, pixelBuilder)) {}
        }
    }

    @MainActor
    func testPreparedImageVerticesPreserveSamplingBoundaries() async throws {
        struct Operand: Decodable {
            let scene: Int
            let kind: Int
            let view: [Float]
            let image: [Float]
            let window: [Float]
        }
        let fixture = try XCTUnwrap(Bundle.module.url(forResource: "image_boundary_operands", withExtension: "json"))
        let operands = try JSONDecoder().decode([Operand].self, from: Data(contentsOf: fixture))
        XCTAssertEqual(operands.count, 64)
        let device = try await makeScopedGraphicsDevice()
        var retainedResources: RenderDeviceResources?
        defer { withExtendedLifetime(retainedResources) {} }
        let image = try bitmap(device: device)
        for operand in operands where operand.kind != 21 {
            let scene = operand.scene
            let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
            let context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                viewport: viewport, contentOffset: .zero, contentScaleFactor: 1,
                resolution: viewport.size, commandBuffer: commands))
            retainedResources = context.deviceResources
            var recorder = context.recordingContext(size: viewport.size)
            configure(&recorder, scene: scene)
            drawLayer(&recorder, scene: scene, image: image)
            let contents = recorder.recording!.moveContents()
            let builder = RBDisplayList.Builder()
            builder.setProfile(.init(rawValue: 2))
            let copy = try XCTUnwrap(contents.rootLayer?.singleItem).copy(using: builder)
            copy.applyTransform(.init(builder: builder), applyingOuterState: true)
            let layer = RBDisplayList.Layer()
            builder.draw(copy, in: layer)
            let item = try XCTUnwrap(try leaf(XCTUnwrap(layer.singleItem)) as?
                RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Image>)
            let draw = try XCTUnwrap(RBImageDraw(coverage: item.coverage, image: item.fill,
                itemTransform: item.transform, tint: item.fill.prepareTint(in: .sRGB, alpha: item.alpha),
                viewport: viewport, scissor: viewport, flags: 0, depth: 1, coverageOnly: false))
            XCTAssertEqual(draw.vertices.count, 4)
            for (index, corner) in [SIMD2<Float>(0, 0), SIMD2(1, 0), SIMD2(1, 1), SIMD2(0, 1)].enumerated() {
                let v = operand.view, m = operand.image
                let p = SIMD2(v[4].addingProduct(corner.y, v[2]).addingProduct(corner.x, v[0]),
                              v[5].addingProduct(corner.y, v[3]).addingProduct(corner.x, v[1]))
                var uv = SIMD2(m[4].addingProduct(p.y, m[2]).addingProduct(p.x, m[0]),
                               m[5].addingProduct(p.y, m[3]).addingProduct(p.x, m[1]))
                if scene >= 32 {
                    uv = (uv - SIMD2(operand.window[0], operand.window[1])) /
                        SIMD2(operand.window[2], operand.window[3])
                }
                let vertex = draw.vertices[index]
                XCTAssertEqual(SIMD2(vertex.position.0, vertex.position.1), p, "scene \(scene) vertex \(index)")
                XCTAssertEqual(SIMD2(vertex.color.0, vertex.color.1), uv, "scene \(scene) vertex \(index)")
            }
            context.finish()
            complete(commands)
            withExtendedLifetime((contents, builder, layer)) {}
        }
    }

    private func bitmap(device: GraphicsDeviceContext) throws -> VUI.Image {
        var bytes: [UInt8] = []
        for i in 0..<16 {
            let alpha = 64 + (i % 4) * 48
            let rgb = [32 + (i % 4) * 60, 24 + (i / 4) * 64, 224 - (i % 4) * 32 - (i / 4) * 16]
            bytes += rgb.map { UInt8($0 * alpha / 255) } + [UInt8(alpha)]
        }
        let bitmap = try XCTUnwrap(VVD.Image(width: 4, height: 4, pixelFormat: .rgba8, data: Data(bytes)))
        let texture = try XCTUnwrap(bitmap.makeTexture(commandQueue: XCTUnwrap(device.renderQueue())))
        var graphicsImage = GraphicsImage(texture: texture, scale: 1)
        graphicsImage.interpolation = .none
        return VUI.Image(provider: BitmapProvider(graphicsImage))
    }

    private func complete(_ commands: CommandBuffer) {
        let done = expectation(description: "Paint receiving completion")
        commands.addCompletedHandler { _ in done.fulfill() }
        XCTAssertNoThrow(try commands.commit())
        wait(for: [done], timeout: 15)
    }

    @MainActor
    func testCompleteImagesAndReplay() async throws {
        let device = try await makeScopedGraphicsDevice()
        var retainedResources: RenderDeviceResources?
        defer { withExtendedLifetime(retainedResources) {} }
        let image = try bitmap(device: device)
        let url = try XCTUnwrap(Bundle.module.url(forResource: "paint_copy_boundary", withExtension: "zst"))
        let stream = OutputStream.toMemory()
        guard case .success = decompress(input: InputStream(url: url)!, output: stream, algorithm: .zstd) else {
            return XCTFail("Unable to decode image fixtures")
        }
        let reference = try XCTUnwrap(stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data)
        XCTAssertEqual(reference.count, 160 * 2304)
        var images: [[UInt8]] = []
        for scene in 0..<160 {
            let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
            var context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                viewport: viewport, contentOffset: .zero, contentScaleFactor: 1,
                resolution: viewport.size, commandBuffer: commands))
            retainedResources = context.deviceResources
            context.clear(with: .clear)
            configure(&context, scene: scene)
            if scene & 2 != 0 {
                var recorder = context.recordingContext(size: viewport.size)
                drawLayer(&recorder, scene: scene, image: image)
                let contents = recorder.recording!.moveContents()
                contents.draw(in: context)
                XCTAssertNotNil(contents.rootLayer?.singleItem?.recording)
            } else { drawLayer(&context, scene: scene, image: image) }
            context.finish()
            complete(commands)
            let pixels = try readGraphicsRGBA8(context.backdrop, device: device, clampsRGBToAlpha: false)
            images.append(pixels)
            let expected = reference[scene * 2304..<(scene + 1) * 2304]
            let maximum = zip(pixels, expected).map { abs(Int($0) - Int($1)) }.max() ?? 0
            XCTAssertLessThanOrEqual(maximum, 2, "scene \(scene)")
            if scene & 2 != 0 { XCTAssertEqual(pixels, images[scene - 2], "replay scene \(scene)") }
            print("PAINT_RECEIVING scene=\(scene) max=\(maximum)")
            if let folder = ProcessInfo.processInfo.environment["VUI_PAINT_RECEIVING_CAPTURE_DIRECTORY"] {
                let directory = URL(fileURLWithPath: folder)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try Data(pixels).write(to: directory.appendingPathComponent("\(scene).rgba"))
            }
        }
    }
}
