import Foundation
import XCTest
import VVD
@testable import VUI

final class RBPrimitiveClipRootTests: XCTestCase {
    private struct Info: Decodable {
        let mask: UInt64
        let bounds: [Int32]
        let serial: UInt32
        let first: Int
        let last: Int
        let flags: [UInt8]
    }
    private struct Reference: Decodable {
        let scene: Int
        let rgba: [UInt8]
        let infos: [Info]
        let scissors: [[Int]]
    }
    private func references() throws -> [Reference] {
        let output = OutputStream.toMemory()
        let input = InputStream(data: try XCTUnwrap(Data(base64Encoded: records)))
        guard case .success = decompress(input: input, output: output, algorithm: .zstd) else {
            throw NSError(domain: "Fixture", code: 1)
        }
        return try JSONDecoder().decode([Reference].self,
            from: XCTUnwrap(output.property(forKey: .dataWrittenToMemoryStreamKey) as? Data))
    }

    private func source(_ scene: Int) throws -> RBMovedDisplayListContents {
        let viewport = CGRect(x: 0, y: 0, width: 32, height: 32)
        let list = RBDisplayList(viewport: viewport)
        var context = GraphicsContext(recording: list, environment: .init(),
            inputs: .init(sceneResources: SceneResources(), viewport: viewport,
                          contentScaleFactor: 1, resourceCommandQueue: nil))
        context.clip(to: Path(viewport), style: FillStyle(antialiased: false))
        drawScene(&context, scene: scene)
        return list.moveContents()
    }

    private func drawScene(_ context: inout GraphicsContext, scene: Int) {
        let oval = Path(ellipseIn: CGRect(x: 3.75, y: 2.25, width: 18.5, height: 20.25))
        var clipped = context
        switch scene % 8 {
        case 1:
            clipped.clip(to: Path(CGRect(x: 5.75, y: 3.25, width: 14.5, height: 17.25)))
        case 2:
            clipped.clip(to: oval, options: .inverse)
        case 3:
            clipped.clip(to: oval)
            clipped.clip(to: Path(ellipseIn: CGRect(x: 7.25, y: 5.75, width: 15.5, height: 14.5)))
        case 4:
            clipped.clipToLayer(opacity: 0.37) { mask in
                mask.fill(oval, with: .color(.white))
            }
        default:
            clipped.clip(to: oval)
        }
        let paint = GraphicsContext.Shading.color(.sRGB, red: 0, green: 0, blue: 1, opacity: 0.625)
        let small = Path(ellipseIn: CGRect(x: 9.25, y: 7.75, width: 4.5, height: 5.25))
        clipped.fill(scene % 8 == 5 ? small : Path(ellipseIn: CGRect(x: 1.25, y: 2.5, width: 23.5, height: 22.25)), with: paint)
        if scene % 8 >= 6 {
            if scene % 8 == 7 {
                context.fill(Path(CGRect(x: 26, y: 1, width: 3, height: 3)), with: .color(.red))
            }
            clipped.fill(small, with: .color(.sRGB, red: 0, green: 1, blue: 0, opacity: 0.75))
        }
    }

    private func complete(_ commands: CommandBuffer) {
        let done = expectation(description: "clipped root completion after CPU scope")
        commands.addCompletedHandler { _ in done.fulfill() }
        XCTAssertNoThrow(try commands.commit())
        wait(for: [done], timeout: 10)
    }

    private func rgba(_ texture: Texture, device: GraphicsDeviceContext) throws -> [UInt8] {
        if texture.pixelFormat == .rgba16Float {
            return try readGraphicsRGBA8(texture, device: device, clampsRGBToAlpha: false)
        }
        let staging = try XCTUnwrap(device.makeCPUAccessible(texture: texture))
        let data = try XCTUnwrap(staging.contents())
        var bytes = Array(UnsafeRawBufferPointer(start: data, count: 32 * 32 * 4))
        if texture.pixelFormat != .rgba8Unorm {
            for index in stride(from: 0, to: bytes.count, by: 4) { bytes.swapAt(index, index + 2) }
        }
        return bytes
    }


    func testPreparedClipInfoRangesMasksAndSerials() throws {
        for reference in try references() {
            let input = reference.scene >= 32 ? CGRect(x: 4, y: 5, width: 24, height: 20)
                                             : CGRect(x: 0, y: 0, width: 32, height: 32)
            let owner = try source(reference.scene)
            defer { withExtendedLifetime(owner) {} }
            let source = try XCTUnwrap(owner.rootLayer)
            let logicalBuilder = RBDisplayList.Builder()
            let builder = RBDisplayList.Builder()
            defer { withExtendedLifetime((logicalBuilder, builder)) {} }
            builder.setProfile(.init(rawValue: 2))
            let logical = RBDisplayList.CachedTransform(builder: logicalBuilder, transform: .identity)
            let pixels = RBDisplayList.CachedTransform(builder: builder, transform: .identity)
            let layer = RBDisplayList.Layer()
            for original in source.items {
                let item = original.copy(using: logicalBuilder)
                item.applyTransform(logical, applyingOuterState: true)
                item.applyTransform(pixels, applyingOuterState: true)
                var receiving = RBBounds(RBRect(input))
                receiving.intersect(RBBounds(item.bounds(flags: [])))
                if let clip = item.clip { receiving.intersect(RBBounds(clip.bounds)) }
                if receiving.isEmpty { continue }
                builder.draw(item, in: layer)
            }
            let heap = RBHeap.Storage.make(inlineCapacity: 1024)
            let task = try XCTUnwrap(RBDisplayList.LayerTask(heap: heap, layer: layer,
                options: .init(transform: .identity, pixels: .identity, opacity: 1, viewport: input),
                bounds: RBBounds(RBRect(input))))
            let frame = RBRenderFrame(device: RBDevice.sharedDevice(nil).rbDevice)
            var itemIndex: Int32 = 0
            var tail: RBListNode<RBDisplayList.ItemReference>?
            for item in layer.items {
                var bounds = RBBounds(RBRect(input))
                if let clip = item.clip {
                    bounds.intersect(RBBounds(clip.bounds))
                    if !clip.isRectangular { bounds.intersect(RBBounds(item.bounds(flags: []))) }
                }
                task.prepareClip(for: item, bounds: bounds, index: itemIndex)
                task.appendItem(item, tail: &tail)
                itemIndex += 1
            }
            XCTAssertTrue(task.prepareClips(frame: frame) { _ in true })
            task.sortTasks()
            XCTAssertEqual(task.clipInfos.count, reference.infos.count)
            XCTAssertEqual(frame.clipSerial, 1)
            for (actual, expected) in zip(task.clipInfos, reference.infos) {
                XCTAssertEqual(actual.mask, expected.mask)
                XCTAssertEqual([actual.bounds.origin.x, actual.bounds.origin.y,
                                actual.bounds.size.x, actual.bounds.size.y], expected.bounds)
                XCTAssertEqual(actual.serial, expected.serial)
                XCTAssertEqual(Int(actual.first), expected.first)
                XCTAssertEqual(Int(actual.last), expected.last)
                XCTAssertEqual([actual.cost, actual.barrier ? 1 : 0,
                                actual.prepared ? 1 : 0, actual.continuous ? 1 : 0], expected.flags)
                for index in actual.first...actual.last {
                    let item = Array(layer.items)[Int(index)]
                    if item.clip === actual.head {
                        XCTAssertTrue(task.findClipIndex(item).map {
                            task.clipInfos[$0].head === actual.head && task.clipInfos[$0].first == actual.first
                        } ?? false)
                    }
                }
            }
            if var copy = task.clipInfos.first {
                copy.prepared = true
                copy.first += 1
                XCTAssertFalse(task.clipInfos[0].prepared)
                XCTAssertNotEqual(copy.first, task.clipInfos[0].first)
            }
            XCTAssertNil(task.findClipIndex(try XCTUnwrap(source.firstItem)))
        }
    }

    @MainActor
    func testPrimitiveClipRootPixelsAndSinglePassExecution() async throws {
        let refs = try references()
        XCTAssertEqual(refs.count, 64)
        try await withGraphicsTestDeviceContext { originalDevice in
            let device: GraphicsDeviceContext
            if ProcessInfo.processInfo.environment["VUI_PRIMITIVE_CLIP_ROOT_DISABLE_FLOAT16"] == "1" {
                device = GraphicsDeviceContext(device: GraphicsDeviceFeatureMask(originalDevice.device,
                    features: originalDevice.device.features.subtracting([.float16Arithmetic, .float16InputOutput])))
            } else {
                device = originalDevice
            }
            let queue = try XCTUnwrap(device.renderQueue())
            let resources = SceneResources()
            for reference in refs {
                let scene = reference.scene
                let partial = scene >= 32
                let input = partial ? CGRect(x: 4, y: 5, width: 24, height: 20)
                                    : CGRect(x: 0, y: 0, width: 32, height: 32)
                let destination: SIMD2<Int32> = partial ? SIMD2(1, 2) : .zero
                let formats: [PixelFormat] = [.bgra8Unorm, .rgba8Unorm, .rgba16Float, .bgra8Unorm_srgb]
                let format = formats[(scene / 8) % 4]
                let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(queue.makeCommandBuffer()))
                let targets = try XCTUnwrap(RenderTargetSet(device: queue.device, width: 32, height: 32,
                                                          colorFormat: format))
                let context = try XCTUnwrap(GraphicsContext(sceneResources: resources, environment: .init(),
                    viewport: CGRect(x: 0, y: 0, width: 32, height: 32), contentOffset: .zero,
                    contentScaleFactor: 1, renderTargets: targets, commandBuffer: commands))
                context.clear(with: .red)
                context.finish()
                let count = commands.descriptors.count
                let owner = try source(scene)
                defer { withExtendedLifetime(owner) {} }
                let layer = try XCTUnwrap(owner.rootLayer)
                let sourceItems = Array(layer.items)
                let sourceClips = sourceItems.map { $0.clip }
                let params = RBRenderParams(frame: context.drawingBackend.renderFrame, commandBuffer: commands,
                    deviceResources: context.deviceResources, uploadBufferArena: context.uploadBufferArena,
                    format: format, size: SIMD2(32, 32))
                let result = RBDisplayList.render(.init(layer: layer,
                    options: .init(transform: .identity, pixels: .identity, opacity: 1, viewport: input),
                    bounds: RBBounds(RBRect(input)), origin: destination, initialState: .clear),
                    params: params, textureFactory: { targets.backdrop })
                XCTAssertEqual(result, .rendered, "scene=\(scene)")
                XCTAssertEqual(commands.descriptors.count - count, 1)
                let encoder = try XCTUnwrap(commands.encoders.last)
                let coverageDraws = reference.infos.count + (scene % 8 == 3 ? 1 : 0)
                XCTAssertEqual(encoder.drawScissors.count, reference.scissors.count + coverageDraws + (partial ? 1 : 0))
                for (index, item) in sourceItems.enumerated() {
                    XCTAssertTrue(item.clip === sourceClips[index])
                }
                complete(commands)
                let bytes = try rgba(targets.backdrop, device: device)
                var expected = reference.rgba
                var outsidePreserved = true
                for y in 0..<32 {
                    for x in 0..<32 where !(Int(destination.x)..<(Int(destination.x) + Int(input.width))).contains(x)
                        || !(Int(destination.y)..<(Int(destination.y) + Int(input.height))).contains(y) {
                        let offset = (y * 32 + x) * 4
                        outsidePreserved = outsidePreserved && Array(bytes[offset..<(offset + 4)]) == [255, 0, 0, 255]
                        expected.replaceSubrange(offset..<(offset + 4), with: [255, 0, 0, 255])
                    }
                }
                XCTAssertTrue(outsidePreserved)
                let maximum = zip(bytes, expected).map { abs(Int($0) - Int($1)) }.max() ?? 0
                // sRGB encoding amplifies the smallest analytic fringe into
                // two stored channel codes. Other targets retain bound one.
                let tolerance = format == .bgra8Unorm_srgb ? 2 : 1
                XCTAssertLessThanOrEqual(maximum, tolerance, "scene=\(scene), format=\(format)")
                if let output = ProcessInfo.processInfo.environment["VUI_PRIMITIVE_CLIP_ROOT_CAPTURE"] {
                    try FileManager.default.createDirectory(atPath: output, withIntermediateDirectories: true)
                    try Data(bytes).write(to: URL(fileURLWithPath: output).appendingPathComponent("root-\(scene).rgba"))
                }
            }
        }
    }

    @MainActor
    func testPublicImmediateAndRecordedPrimitiveClipsUseTheSameReceiving() async throws {
        let refs = try references().filter { $0.scene < 32 }
        try await withGraphicsTestDeviceContext { device in
            let queue = try XCTUnwrap(device.renderQueue())
            let resources = SceneResources()
            for reference in refs {
                let formats: [PixelFormat] = [.bgra8Unorm, .rgba8Unorm, .rgba16Float, .bgra8Unorm_srgb]
                let format = formats[(reference.scene / 8) % 4]
                var paired: [UInt8]?
                for recorded in [false, true] {
                    let commands = try XCTUnwrap(queue.makeCommandBuffer())
                    let targets = try XCTUnwrap(RenderTargetSet(device: queue.device, width: 32, height: 32,
                                                              colorFormat: format))
                    var context = try XCTUnwrap(GraphicsContext(sceneResources: resources, environment: .init(),
                        viewport: CGRect(x: 0, y: 0, width: 32, height: 32), contentOffset: .zero,
                        contentScaleFactor: 1, renderTargets: targets, commandBuffer: commands))
                    context.clear(with: .clear)
                    let receiverClip = context.storage.state.pointee.clip
                    if recorded {
                        var input = context.recordingContext(size: CGSize(width: 32, height: 32))
                        input.clip(to: Path(CGRect(x: 0, y: 0, width: 32, height: 32)),
                                   style: FillStyle(antialiased: false))
                        drawScene(&input, scene: reference.scene)
                        try XCTUnwrap(input.recording).moveContents().draw(in: context)
                        XCTAssertTrue(context.storage.state.pointee.clip === receiverClip)
                    } else {
                        context.clip(to: Path(CGRect(x: 0, y: 0, width: 32, height: 32)),
                                     style: FillStyle(antialiased: false))
                        drawScene(&context, scene: reference.scene)
                    }
                    context.finish()
                    complete(commands)
                    let bytes = try rgba(targets.backdrop, device: device)
                    let maximum = zip(bytes, reference.rgba).map { abs(Int($0) - Int($1)) }.max() ?? 0
                    XCTAssertLessThanOrEqual(maximum, format == .bgra8Unorm_srgb ? 2 : 1,
                                            "scene=\(reference.scene), recorded=\(recorded)")
                    if let paired { XCTAssertEqual(bytes, paired, "scene=\(reference.scene)") }
                    paired = bytes
                    if let output = ProcessInfo.processInfo.environment["VUI_PRIMITIVE_CLIP_ROOT_CAPTURE"] {
                        try FileManager.default.createDirectory(atPath: output, withIntermediateDirectories: true)
                        try Data(bytes).write(to: URL(fileURLWithPath: output)
                            .appendingPathComponent("public-\(reference.scene)-\(recorded).rgba"))
                    }
                }
            }
        }
    }

    private let records = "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"
}
