import Foundation
import VVD
import XCTest
@testable import VUI

final class RBCustomStrokeTests: XCTestCase {
    private var retainedResources: RenderDeviceResources?
    private let viewport = CGRect(x: 0, y: 0, width: 24, height: 24)
    private let affine = CGAffineTransform(a: 0.875, b: 0.125, c: -0.125, d: 1, tx: 2.5, ty: -1.25)

    private func library() throws -> ShaderLibrary {
        let url = Bundle.module.bundleURL
        let bundle = try XCTUnwrap(Bundle(url: url.deletingLastPathComponent()
            .appendingPathComponent(url.lastPathComponent.replacingOccurrences(of: "VUITests", with: "VUI"))))
        return ShaderLibrary(url: try XCTUnwrap(bundle.url(forResource: "custom_filter_dither.frag",
            withExtension: "spv", subdirectory: "SPIRV")))
    }

    private func shader(_ library: ShaderLibrary, kind: Int = 0, dither: Bool = false) -> Shader {
        var shader = Shader(function: ShaderFunction(library: library,
            name: kind == 2 ? "missing_stroke_function" : "custom_filter_dither"),
            arguments: kind == 1 ? [.float2(0.375, 0.75)] : [.float4(0.375, 0.375, 0.375, 0.75)])
        shader.dithersColor = dither
        return shader
    }

    private func path(_ scene: Int) -> Path {
        let rect = CGRect(x: 4, y: 5, width: 16, height: 14)
        var curve = Path()
        curve.move(to: CGPoint(x: 3, y: 4))
        curve.addCurve(to: CGPoint(x: 21, y: 20),
            control1: CGPoint(x: 22, y: 1), control2: CGPoint(x: 1, y: 23))
        var line = Path()
        line.move(to: CGPoint(x: 4, y: 12))
        line.addLine(to: CGPoint(x: 20, y: 12))
        switch scene % 8 {
        case 0: return Path(rect).strokedPath(.init(lineWidth: 2))
        case 1: return Path(ellipseIn: CGRect(x: 5, y: 5, width: 14, height: 14)).strokedPath(.init(lineWidth: 3))
        case 2: return Path(roundedRect: rect, cornerRadius: 3).strokedPath(.init(lineWidth: 3))
        case 3: return line.strokedPath(.init(lineWidth: 4, lineCap: .butt))
        case 4: return line.strokedPath(.init(lineWidth: 4, lineCap: .round))
        case 5: return curve.strokedPath(.init(lineWidth: 3))
        case 6: return curve.strokedPath(.init(lineWidth: 3, dash: [2, 3], dashPhase: 1))
        default: return Path(rect).strokedPath(.init(lineWidth: 0))
        }
    }

    private func draw(_ context: inout GraphicsContext, scene: Int, library: ShaderLibrary) {
        context.opacity = 0.75
        context.fill(path(scene), with: .shader(shader(library, dither: scene & 8 != 0)),
            style: .init(antialiased: scene & 8 != 0))
    }

    @MainActor
    func testActualPublicStrokeCompleteImages() async throws {
        let device = try await makeScopedGraphicsDevice()
        defer { retainedResources = nil }
        let library = try library()
        let reference = try references("public_custom_stroke", count: 32)
        func stroke(_ context: inout GraphicsContext, scene: Int) {
            context.opacity = 0.75
            var path = Path()
            let style: StrokeStyle
            if scene % 4 < 2 {
                path.move(to: CGPoint(x: 4, y: 12))
                path.addLine(to: CGPoint(x: 20, y: 12))
                style = .init(lineWidth: 4, lineCap: scene % 4 == 0 ? .butt : .round)
            } else {
                path.move(to: CGPoint(x: 3, y: 4))
                path.addCurve(to: CGPoint(x: 21, y: 20), control1: CGPoint(x: 22, y: 1),
                              control2: CGPoint(x: 1, y: 23))
                style = .init(lineWidth: 3, dash: scene % 4 == 3 ? [2, 3] : [],
                              dashPhase: scene % 4 == 3 ? 1 : 0)
            }
            context.stroke(path, with: .shader(shader(library, dither: scene & 4 != 0)), style: style)
        }
        for scene in 0..<32 {
            let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
            var context = try makeContext(device, commands: commands)
            context.clip(to: Path(viewport), style: .init(antialiased: false))
            if scene & 16 != 0 { context.concatenate(affine) }
            if scene & 8 != 0 {
                // A fresh public recorder has its own initial shape mode.
                // It does not inherit the destination's hard viewport clip.
                let list = RBDisplayList(viewport: viewport)
                var recorded = GraphicsContext(recording: list, environment: .init(), inputs: .init(
                    sceneResources: SceneResources(), viewport: viewport,
                    contentScaleFactor: 1, resourceCommandQueue: nil))
                stroke(&recorded, scene: scene)
                let contents = list.moveContents()
                contents.draw(in: context)
                XCTAssertNotNil(contents.singleItem?.recording)
            } else {
                stroke(&context, scene: scene)
            }
            context.finish()
            complete(commands)
            let pixels = try readGraphicsRGBA8(context.backdrop, device: device, clampsRGBToAlpha: false)
            try compare(pixels, reference: reference, scene: scene, name: "public")
        }
    }

    func testReceivingVisitorOwnsCustomPrimitiveAndStroke() throws {
        let library = try library()
        for scene in 0..<64 {
            let list = RBDisplayList(viewport: viewport)
            var context = GraphicsContext(recording: list, environment: .init(),
                inputs: .init(sceneResources: SceneResources(), viewport: viewport,
                              contentScaleFactor: 1, resourceCommandQueue: nil))
            if scene & 32 != 0 { context.concatenate(affine) }
            draw(&context, scene: scene, library: library)
            let contents = list.moveContents()
            let source = try XCTUnwrap(contents.rootLayer?.items.first
                as? RBDisplayList.GenericItem<RBCoverage.Path, RBFill.Custom>)
            let logical = RBDisplayList.Builder()
            let replay = scene & 16 == 0 ? source : try XCTUnwrap(source.copy(using: logical)
                as? RBDisplayList.GenericItem<RBCoverage.Path, RBFill.Custom>)
            XCTAssertEqual(replay.headerFlags & 0x80, 0)
            let receiver = RBDisplayList.Builder()
            receiver.setProfile(.init(rawValue: 2))
            let copy = replay.copy(using: receiver)
            XCTAssertEqual(copy.headerFlags & 0x80, 0x80)
            XCTAssertEqual(copy.alpha, 0.75)
            copy.recording = nil
            XCTAssertNotNil(source.recording)
            XCTAssertEqual(source.headerFlags & 0x80, 0)
            let paint: RBFill.Custom
            let transform: CGAffineTransform
            if [2, 5, 6].contains(scene % 8) {
                let stroke = try XCTUnwrap(copy as? RBDisplayList.GenericItem<RBCoverage.Stroke<RBCoverage.StrokeablePath>, RBFill.Custom>)
                paint = stroke.fill
                transform = stroke.transform
                XCTAssertEqual(stroke.coverage.path.width, 3)
                XCTAssertEqual(Array(stroke.coverage.path.dash), scene % 8 == 6 ? [2, 3] : [])
                XCTAssertEqual(stroke.coverage.path.phase, scene % 8 == 6 ? 1 : 0)
                let secondReceiver = RBDisplayList.Builder()
                secondReceiver.setProfile(.init(rawValue: 2))
                _ = stroke.bounds(flags: [])
                let second = try XCTUnwrap(stroke.copy(using: secondReceiver)
                    as? RBDisplayList.GenericItem<RBCoverage.Stroke<RBCoverage.StrokeablePath>, RBFill.Custom>)
                XCTAssertTrue(second.coverage.path.path.context === stroke.coverage.path.path.context)
                XCTAssertNotEqual(second.coverage.path.transform, stroke.coverage.path.transform)
                if scene % 8 == 6 { XCTAssertNotEqual(second.coverage.path.dash.baseAddress, stroke.coverage.path.dash.baseAddress) }
                XCTAssertEqual(second.coverage.cachedBounds, stroke.coverage.cachedBounds)
                XCTAssertTrue(second.fill.closure === source.fill.closure)
                withExtendedLifetime(secondReceiver) {}
            } else {
                let primitive = try XCTUnwrap(copy as? RBDisplayList.GenericItem<RBCoverage.Primitive, RBFill.Custom>)
                paint = primitive.fill
                transform = primitive.transform
                XCTAssertEqual(primitive.coverage.kind, [0: 2, 1: 5, 3: 6, 4: 7, 7: 0][scene % 8])
            }
            XCTAssertTrue(paint.closure === source.fill.closure)
            XCTAssertEqual(paint.transform, source.fill.transform)
            XCTAssertEqual(paint.bounds, source.fill.bounds)
            XCTAssertEqual(paint.flags, scene & 8 == 0 ? 0 : 1)
            XCTAssertEqual(transform, source.transform)
            withExtendedLifetime((contents, logical, receiver)) {}
        }
    }

    @MainActor
    func testCustomVisitorCompleteImagesAndReplay() async throws {
        let device = try await makeScopedGraphicsDevice()
        defer { retainedResources = nil }
        let library = try library()
        let reference = try references("custom_copy_visitor", count: 64)
        var images: [[UInt8]] = []
        for scene in 0..<64 {
            let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
            var context = try makeContext(device, commands: commands)
            if scene & 32 != 0 { context.concatenate(affine) }
            if scene & 16 == 0 { draw(&context, scene: scene, library: library) }
            else {
                var recorder = context.recordingContext(size: viewport.size)
                draw(&recorder, scene: scene, library: library)
                let contents = recorder.recording!.moveContents()
                contents.draw(in: context)
                XCTAssertNotNil(contents.rootLayer?.items.first?.recording)
            }
            context.finish()
            complete(commands)
            let pixels = try readGraphicsRGBA8(context.backdrop, device: device, clampsRGBToAlpha: false)
            images.append(pixels)
            try compare(pixels, reference: reference, scene: scene, name: "visitor")
            if scene & 16 != 0 { XCTAssertEqual(pixels, images[scene - 16], "replay scene \(scene)") }
        }
    }

    @MainActor
    func testCustomStrokeFailureOrderAndCompleteImages() async throws {
        let device = try await makeScopedGraphicsDevice()
        defer { retainedResources = nil }
        let library = try library()
        let good = shader(library), rejected = shader(library, kind: 1), missing = shader(library, kind: 2)
        let reference = try references("custom_stroke_preparation", count: 14)
        // Populate the valid Info before testing warm argument rejection.
        let warmCommands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
        let warm = try makeContext(device, commands: warmCommands)
        warm.fill(path(5), with: .shader(good))
        warm.finish()
        complete(warmCommands)
        for scene in 0..<14 {
            let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
            let context = try makeContext(device, commands: commands)
            var recorder = context.recordingContext(size: viewport.size)
            recorder.opacity = 0.75
            let kind = scene % 7, style = FillStyle(antialiased: scene >= 7)
            if kind != 5 {
                recorder.fill(path(5), with: .shader([1, 2].contains(kind) ? rejected : [3, 4].contains(kind) ? missing : good), style: style)
            }
            if [2, 4, 5, 6].contains(kind) {
                recorder.translateBy(x: 0.5, y: 0.25)
                recorder.fill(path(5), with: .shader(good), style: style)
            }
            let contents = recorder.recording!.moveContents()
            contents.draw(in: context)
            context.finish()
            complete(commands)
            let pixels = try readGraphicsRGBA8(context.backdrop, device: device, clampsRGBToAlpha: false)
            try compare(pixels, reference: reference, scene: scene, name: "failure")
        }
    }

    @MainActor
    func testCustomStrokeQueuesCoverageBeforeArgumentRejection() async throws {
        let device = try await makeScopedGraphicsDevice()
        defer { retainedResources = nil }
        let library = try library()
        for kind in 0..<3 {
            let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
            let context = try makeContext(device, commands: commands)
            let frame = context.drawingBackend.renderFrame
            let pass = try XCTUnwrap(RBRenderPass(frame: frame, commandBuffer: commands,
                backdrop: context.backdrop, viewport: viewport, deviceResources: context.deviceResources,
                uploadBufferArena: context.uploadBufferArena, initialState: .clear,
                extraAttachments: [.coverage, .stencil]))
            let good = shader(library).makeRBShader(in: .init())
            _ = try good.closure.function.function(in: frame, closure: good.closure, usage: .shapeStyle)
            let custom = shader(library, kind: kind).makeRBShader(in: .init())
            let paint = RBFill.Custom(closure: custom.closure, bounds: RBRect(path(5).boundingRect))
            weak var pathContext: Path.PathBox?
            func record() throws {
                let builder = RBDisplayList.Builder()
                builder.setProfile(.init(rawValue: 2))
                let source = RBDisplayList.GenericItem(coverage: RBCoverage.Path(path: path(5), style: .init()),
                    fill: paint, transform: .identity, clip: nil)
                let stroke = try XCTUnwrap(source.copy(using: builder)
                    as? RBDisplayList.GenericItem<RBCoverage.Stroke<RBCoverage.StrokeablePath>, RBFill.Custom>)
                let params = RBRenderParams(frame: frame, commandBuffer: commands,
                    deviceResources: context.deviceResources, uploadBufferArena: context.uploadBufferArena,
                    format: context.backdrop.pixelFormat, size: SIMD2(24, 24))
                pathContext = stroke.coverage.path.path.context as? Path.PathBox
                XCTAssertTrue(RBStroke.render(coverage: stroke.coverage, transform: .identity, custom: paint,
                    alpha: 0.75, masked: false, images: [], in: pass, params: params))
            }
            try record()
            XCTAssertNil(pathContext, "Queued draws must not retain the scoped geometry owner")
            let operations = try XCTUnwrap(pass.queue).operations
            XCTAssertEqual(operations.map { $0.state.x & 63 }, kind == 1 ? [14, 15] : [14, 15, 22])
            XCTAssertEqual(frame.functionSnapshot.count, 2, "Function is registered even when arguments fail")
            let binding = pass.bufferBindings[0]
            if kind == 1 {
                let coverage = try XCTUnwrap(operations.last)
                let globals = try XCTUnwrap(coverage.buffers.first)
                XCTAssertEqual(globals.identifier, frame.commandBufferID(binding.identifier))
                XCTAssertEqual(globals.offset, binding.offset)
                XCTAssertEqual(globals.length, binding.length)
                // The rejected paint leaves the stroke globals in place,
                // including the framebuffer extent and sample table offset.
                XCTAssertEqual(binding.length, 68)
                if binding.length == 68 {
                    let buffer = try XCTUnwrap(frame.bufferSnapshot[Int(binding.identifier)]?.takeUnretainedValue())
                    let data = UnsafeRawBufferPointer(start: buffer.contents.advanced(by: binding.offset),
                                                      count: binding.length)
                    XCTAssertEqual(data.loadUnaligned(fromByteOffset: 48, as: SIMD4<Float>.self), SIMD4(24, 24, 0, 0))
                    let table = Int(data.loadUnaligned(fromByteOffset: 64, as: UInt32.self))
                    let points = try XCTUnwrap(coverage.buffers.dropFirst().first)
                    XCTAssertEqual(table % MemoryLayout<RBStroke.LinePoint>.stride, 0)
                    XCTAssertLessThan(table, points.length)
                }
            } else {
                XCTAssertEqual(binding.length, 80)
            }
            XCTAssertEqual(pass.bufferBindings[1].identifier, 0)
            XCTAssertEqual(pass.bufferBindings[3].identifier, 0)
            XCTAssertTrue(pass.commandTextures.isEmpty)
            if kind != 1 {
                let paintCommand = try XCTUnwrap(operations.last)
                XCTAssertEqual(paintCommand.state.x & 0x3fc0, 0, "Stroke coverage selector")
                XCTAssertEqual(paintCommand.state.y & 0x3fff, 1)
                XCTAssertNotEqual(paintCommand.buffers[3].identifier, 0, "Queued operands survive outer reset")
                XCTAssertEqual(paintCommand.buffers[0].length, 80)
            }
            pass.finish()
            context.finish()
            complete(commands)
            withExtendedLifetime((custom, good)) {}
        }
    }

    @MainActor
    func testCustomFillStateUsesInfoBeforeImageBinding() async throws {
        let device = try await makeScopedGraphicsDevice()
        defer { retainedResources = nil }
        let library = try library()
        let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
        let context = try makeContext(device, commands: commands)
        let frame = context.drawingBackend.renderFrame
        let pass = try XCTUnwrap(RBRenderPass(frame: frame, commandBuffer: commands,
            backdrop: context.backdrop, viewport: viewport, deviceResources: context.deviceResources,
            uploadBufferArena: context.uploadBufferArena, initialState: .clear))
        let image = try XCTUnwrap(device.device.makeTexture(descriptor: .init(textureType: .type2D,
            pixelFormat: .rgba8Unorm, width: 1, height: 1, usage: .sampled)))
        var owners: [RBShader] = []
        for count in 0...3 {
            let shader = Shader(function: ShaderFunction(library: library, name: "texture_plan_\(count)"),
                arguments: (0..<count).map { _ in .image(Image(decorative: image, scale: 1)) }).makeRBShader(in: .init())
            owners.append(shader)
            let paint = RBFill.Custom(closure: shader.closure, bounds: RBRect(viewport))
            var state = SIMD2<UInt32>(22, 0)
            try frame.device.withQueueContext {
                let function = try paint.function(in: pass)
                paint.setFillState(&state, function: function, in: pass)
            }
            XCTAssertTrue(pass.commandTextures.isEmpty)
            XCTAssertEqual((state.x >> 16) & 3, UInt32(count))
            XCTAssertEqual(state.x & 0xffff, 22)
            XCTAssertEqual(state.y & 0x3fff, UInt32(count + 1))
        }
        pass.finish()
        context.finish()
        complete(commands)
        withExtendedLifetime(owners) {}
    }

    private func makeContext(_ device: GraphicsDeviceContext, commands: CommandBuffer) throws -> GraphicsContext {
        let context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
            viewport: viewport, contentOffset: .zero, contentScaleFactor: 1,
            resolution: viewport.size, commandBuffer: commands))
        retainedResources = context.deviceResources
        context.clear(with: .clear)
        return context
    }

    private func references(_ name: String, count: Int) throws -> Data {
        let url = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: "zst"))
        let stream = OutputStream.toMemory()
        guard case .success = decompress(input: InputStream(url: url)!, output: stream, algorithm: .zstd) else {
            throw NSError(domain: "CustomStrokeFixture", code: 1)
        }
        let data = try XCTUnwrap(stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data)
        XCTAssertEqual(data.count, count * 2304)
        return data
    }

    private func compare(_ pixels: [UInt8], reference: Data, scene: Int, name: String) throws {
        let expected = reference[scene * 2304..<(scene + 1) * 2304]
        XCTAssertEqual(pixels.count, 2304)
        let maximum = zip(pixels, expected).map { abs(Int($0) - Int($1)) }.max() ?? 0
        XCTAssertLessThanOrEqual(maximum, 2, "\(name) scene \(scene)")
        print("CUSTOM_STROKE \(name) scene=\(scene) max=\(maximum)")
        if let folder = ProcessInfo.processInfo.environment["VUI_CUSTOM_STROKE_CAPTURE_DIRECTORY"] {
            let directory = URL(fileURLWithPath: folder)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data(pixels).write(to: directory.appendingPathComponent("\(name)-\(scene).rgba"))
        }
    }

    private func complete(_ commands: CommandBuffer) {
        let done = expectation(description: "Custom Stroke completion")
        commands.addCompletedHandler { _ in done.fulfill() }
        XCTAssertNoThrow(try commands.commit())
        wait(for: [done], timeout: 15)
    }
}
