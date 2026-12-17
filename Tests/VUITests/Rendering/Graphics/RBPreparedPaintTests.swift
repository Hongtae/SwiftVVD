import Foundation
import VVD
import XCTest
@testable import VUI

final class RBPreparedPaintTests: XCTestCase {
    private var retainedResources: RenderDeviceResources?
    override func tearDownWithError() throws { retainedResources = nil }

    private func library() throws -> ShaderLibrary {
        let url = Bundle.module.bundleURL
        let bundle = try XCTUnwrap(Bundle(url: url.deletingLastPathComponent()
            .appendingPathComponent(url.lastPathComponent.replacingOccurrences(of: "VUITests", with: "VUI"))))
        return ShaderLibrary(url: try XCTUnwrap(bundle.url(forResource: "custom_filter_dither.frag",
            withExtension: "spv", subdirectory: "SPIRV")))
    }

    private func draw(_ context: inout GraphicsContext, scene: Int, library: ShaderLibrary) {
        var shader = Shader(function: ShaderFunction(library: library, name: "custom_filter_dither"),
            arguments: [.float4(0.375, 0.375, 0.375, 0.75)])
        shader.dithersColor = scene & 1 != 0
        context.opacity = 0.75
        if scene & 4 != 0 {
            context.clip(to: Path(CGRect(x: 6, y: 7, width: 10, height: 9)), style: .init(antialiased: false))
        }
        let path: Path
        if scene & 2 != 0 {
            var p = Path()
            p.move(to: CGPoint(x: 3, y: 4))
            p.addCurve(to: CGPoint(x: 21, y: 20),
                control1: CGPoint(x: 22, y: 1), control2: CGPoint(x: 1, y: 23))
            p.addLine(to: CGPoint(x: 3, y: 21))
            p.closeSubpath()
            path = p
        } else { path = Path(CGRect(x: 4, y: 5, width: 16, height: 14)) }
        context.fill(path, with: scene & 8 == 0 ? .shader(shader) : .style(shader),
            style: .init(antialiased: false))
    }

    private func paint(_ item: RBDisplayList.Item) throws -> RBFill.Custom {
        if let item = item as? RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Custom> { return item.fill }
        return try XCTUnwrap(item as? RBDisplayList.GenericItem1<RBCoverage.Path, RBFill.Custom>).fill
    }

    private func transform(_ item: RBDisplayList.Item) throws -> CGAffineTransform {
        if let item = item as? RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Custom> { return item.transform }
        return try XCTUnwrap(item as? RBDisplayList.GenericItem1<RBCoverage.Path, RBFill.Custom>).transform
    }

    func testCustomCopiesOwnFlagsAndClosureWithoutResolvedShader() throws {
        let library = try library()
        let viewport = CGRect(x: 0, y: 0, width: 24, height: 24)
        for scene in 0..<16 {
            let first = RBDisplayList.Builder()
            let second = RBDisplayList.Builder()
            let retired = DispatchSemaphore(value: 0)
            weak var resolvedShader: RBShader?
            weak var closure: RBCustomShader.Closure?
            func copySource() throws -> RBDisplayList.Item {
                let list = RBDisplayList(viewport: viewport)
                var context = GraphicsContext(recording: list, environment: .init(),
                    inputs: .init(sceneResources: SceneResources(), viewport: viewport,
                                  contentScaleFactor: 1, resourceCommandQueue: nil))
                draw(&context, scene: scene, library: library)
                let contents = list.moveContents()
                try XCTUnwrap(contents.contents?.heap).signalRetirement(retired)
                let source = try XCTUnwrap(contents.rootLayer?.items.first)
                if case let .resolved(.shader(shader, _)) = source.recording?.shading?.storage {
                    resolvedShader = shader.rbShader
                }
                XCTAssertNotNil(resolvedShader)
                closure = try paint(source).closure
                let copy = source.copy(using: first).copy(using: second)
                XCTAssertTrue(try paint(copy).closure === paint(source).closure)
                XCTAssertEqual(try paint(copy).flags, UInt32(scene & 1))
                XCTAssertEqual(try paint(copy).dithersColor, scene & 1 != 0)
                copy.recording = nil
                XCTAssertNotNil(source.recording, "Copy must leave replay source intact")
                withExtendedLifetime((list, context, contents)) {}
                return copy
            }
            var copy: RBDisplayList.Item? = try copySource()
            // The source recording can still own the resolved shader until
            // its contents finish retiring on the cleanup queue.
            XCTAssertEqual(retired.wait(timeout: .now() + 5), .success)
            XCTAssertNil(resolvedShader, "Typed paint must not keep the resolved command owner")
            XCTAssertNotNil(closure)
            XCTAssertEqual(copy?.alpha, 0.75)
            XCTAssertNil(copy?.recording)
            copy = nil
            XCTAssertNil(closure)
            withExtendedLifetime((first, second)) {}
        }
    }

    func testPreparedCustomPaintPreservesDitherWithoutCommands() throws {
        let device = try makeGraphicsTestDeviceContext()
        let library = try library()
        let url = try XCTUnwrap(Bundle.module.url(forResource: "custom_paint_flags", withExtension: "zst"))
        let output = OutputStream.toMemory()
        guard case .success = decompress(input: InputStream(url: url)!, output: output, algorithm: .zstd) else {
            return XCTFail("Invalid paint fixture")
        }
        let native = Array(try XCTUnwrap(output.property(forKey: .dataWrittenToMemoryStreamKey) as? Data))
        XCTAssertEqual(native.count, 16 * 2304)
        for scene in 0..<16 {
            var images: [[UInt8]] = []
            // Immediate, normal replay and explicitly command-free receiving.
            for transport in 0..<3 {
                let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
                let viewport = CGRect(x: 0, y: 0, width: 24, height: 24)
                var context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                    viewport: viewport, contentOffset: .zero, contentScaleFactor: 1,
                    resolution: viewport.size, commandBuffer: commands))
                retainedResources = context.deviceResources
                context.clear(with: .clear)
                if transport == 0 { draw(&context, scene: scene, library: library) }
                else {
                    var recorder = context.recordingContext(size: viewport.size)
                    draw(&recorder, scene: scene, library: library)
                    let contents = recorder.recording!.moveContents()
                    let layer = try XCTUnwrap(contents.rootLayer)
                    if transport == 1 { contents.draw(in: context) }
                    else {
                        for item in layer.items { item.recording = nil }
                        context.finish()
                        let params = RBRenderParams(frame: context.drawingBackend.renderFrame, commandBuffer: commands,
                            deviceResources: context.deviceResources, uploadBufferArena: context.uploadBufferArena,
                            format: context.backdrop.pixelFormat, size: SIMD2(24, 24))
                        XCTAssertEqual(RBDisplayList.render(.init(layer: layer,
                            options: .init(transform: .identity, pixels: .identity, opacity: 1, viewport: viewport),
                            bounds: RBBounds(RBRect(viewport)), origin: .zero, initialState: .clear),
                            params: params, textureFactory: { context.backdrop }), .rendered)
                    }
                    if transport == 1 { XCTAssertNotNil(layer.items.first?.recording) }
                }
                context.finish()
                let done = expectation(description: "prepared paint completion")
                commands.addCompletedHandler { _ in done.fulfill() }
                XCTAssertNoThrow(try commands.commit())
                wait(for: [done], timeout: 10)
                let actual = try readGraphicsRGBA8(context.backdrop, device: device, clampsRGBToAlpha: false)
                let expected = native[(scene * 2304)..<((scene + 1) * 2304)]
                XCTAssertLessThanOrEqual(zip(actual, expected).map { abs(Int($0) - Int($1)) }.max() ?? 0,
                    2, "scene \(scene), transport \(transport)")
                images.append(actual)
                if let folder = ProcessInfo.processInfo.environment["VUI_PREPARED_PAINT_CAPTURE_DIRECTORY"] {
                    let path = URL(fileURLWithPath: folder)
                    try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
                    try Data(actual).write(to: path.appendingPathComponent("\(scene)-\(transport).rgba"))
                }
            }
            XCTAssertEqual(images[0], images[1], "recorded scene \(scene)")
            XCTAssertEqual(images[0], images[2], "command-free scene \(scene)")
        }
    }

    func testCustomClipReductionCompensatesPaintWithoutChangingReplaySource() throws {
        let library = try library()
        let affine = CGAffineTransform(a: 0.875, b: 0.125, c: -0.125, d: 1, tx: 2.5, ty: -1.25)
        for scene in 0..<32 {
            let scale: CGFloat = scene < 16 ? 1 : 2
            let viewport = CGRect(x: 0, y: 0, width: 24 * scale, height: 24 * scale)
            let list = RBDisplayList(viewport: viewport)
            var recorder = GraphicsContext(recording: list, environment: .init(),
                inputs: .init(sceneResources: SceneResources(), viewport: viewport,
                              contentScaleFactor: 1, resourceCommandQueue: nil))
            recorder.scaleBy(x: scale, y: scale)
            if scene & 4 != 0 {
                recorder.clip(to: Path(CGRect(x: 6, y: 7, width: 10, height: 9)), style: .init(antialiased: false))
            }
            if scene & 8 != 0 { recorder.concatenate(affine) }
            draw(&recorder, scene: scene & 3, library: library)
            let contents = list.moveContents()
            let source = try XCTUnwrap(contents.rootLayer?.items.first)
            let sourceTransform = try transform(source)
            let sourceClip = source.clip
            let builder = RBDisplayList.Builder()
            builder.setProfile(.init(rawValue: 2))
            let copy = source.copy(using: builder)
            copy.recording = nil
            copy.applyTransform(.init(builder: builder), applyingOuterState: true)
            let layer = RBDisplayList.Layer(flags: 0x100)
            builder.draw(copy, in: layer)
            let prepared = try XCTUnwrap(layer.items.first)
            let paint = try paint(prepared)
            XCTAssertTrue(try paint.closure === self.paint(source).closure)
            XCTAssertEqual(paint.flags, UInt32(scene & 1))
            XCTAssertNil(prepared.recording)
            XCTAssertNotNil(source.recording)
            XCTAssertEqual(try transform(source), sourceTransform)
            XCTAssertTrue(source.clip === sourceClip)
            XCTAssertEqual(try self.paint(source).transform, .identity)
            let reduced = scene & 2 == 0 && scene & 4 != 0
            let expectedPaint = reduced && scene & 8 != 0 ? affine : .identity
            XCTAssertEqual(paint.transform, RBAffineTransform(expectedPaint))
            XCTAssertEqual(try transform(prepared), reduced ? CGAffineTransform(scaleX: scale, y: scale) : sourceTransform)
            if let primitive = prepared as? RBDisplayList.GenericItem<RBCoverage.Primitive, RBFill.Custom> {
                XCTAssertEqual(primitive.coverage.bounds(transform: .identity).cgRect,
                    reduced ? CGRect(x: 6, y: 7, width: 10, height: 9) : CGRect(x: 4, y: 5, width: 16, height: 14))
            }
            withExtendedLifetime((list, recorder, contents, builder)) {}
        }
    }

    func testCustomReceivingCopyPreservesAffineClipPaint() throws {
        let device = try makeGraphicsTestDeviceContext()
        let library = try library()
        let url = try XCTUnwrap(Bundle.module.url(forResource: "custom_copy_boundary", withExtension: "zst"))
        let output = OutputStream.toMemory()
        guard case .success = decompress(input: InputStream(url: url)!, output: output, algorithm: .zstd) else {
            return XCTFail("Invalid receiving fixture")
        }
        let native = Array(try XCTUnwrap(output.property(forKey: .dataWrittenToMemoryStreamKey) as? Data))
        XCTAssertEqual(native.count, 368640)
        var offset = 0
        for scene in 0..<64 {
            let scale: CGFloat = scene & 32 == 0 ? 1 : 2
            let viewport = CGRect(x: 0, y: 0, width: 24 * scale, height: 24 * scale)
            let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
            var context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                viewport: viewport, contentOffset: .zero, contentScaleFactor: scale,
                resolution: viewport.size, commandBuffer: commands))
            retainedResources = context.deviceResources
            context.clear(with: .clear)
            if scene & 4 != 0 {
                context.clip(to: Path(CGRect(x: 6, y: 7, width: 10, height: 9)), style: .init(antialiased: false))
            }
            if scene & 8 != 0 {
                context.concatenate(.init(a: 0.875, b: 0.125, c: -0.125, d: 1, tx: 2.5, ty: -1.25))
            }
            if scene & 16 == 0 { draw(&context, scene: scene & 3, library: library) }
            else {
                var recorder = context.recordingContext(size: CGSize(width: 24, height: 24))
                draw(&recorder, scene: scene & 3, library: library)
                let contents = recorder.recording!.moveContents()
                contents.draw(in: context)
                XCTAssertNotNil(contents.rootLayer?.items.first?.recording)
            }
            context.finish()
            let done = expectation(description: "custom receiving completion")
            commands.addCompletedHandler { _ in done.fulfill() }
            XCTAssertNoThrow(try commands.commit())
            wait(for: [done], timeout: 10)
            let actual = try readGraphicsRGBA8(context.backdrop, device: device, clampsRGBToAlpha: false)
            let expected = native[offset..<(offset + actual.count)]
            offset += actual.count
            XCTAssertLessThanOrEqual(zip(actual, expected).map { abs(Int($0) - Int($1)) }.max() ?? 0,
                2, "receiving scene \(scene)")
            if let folder = ProcessInfo.processInfo.environment["VUI_CUSTOM_COPY_CAPTURE_DIRECTORY"] {
                let path = URL(fileURLWithPath: folder)
                try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
                try Data(actual).write(to: path.appendingPathComponent("\(scene).rgba"))
            }
        }
    }
}
