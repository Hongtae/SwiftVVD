import Foundation
import VVD
import XCTest
@testable import VUI

final class GraphicsContextImageCopyClipTests: GraphicsDeviceTestCase {
    private var retainedDeviceResources: AnyObject?

    override func tearDown() async throws {
        retainedDeviceResources = nil
        try await super.tearDown()
    }

    func testPreparedTilePreservesSourceWindowAndColorAcrossReceivers() throws {
        let queue = try XCTUnwrap(device.renderQueue())
        var bytes: [UInt8] = []
        for i in 0..<16 {
            let red = UInt8(16 + (i % 4) * 64)
            let green = UInt8(32 + (i / 4) * 48)
            bytes.append(contentsOf: [red, green, 96, 255])
        }
        let texture = try XCTUnwrap(VVD.Image(width: 4, height: 4, pixelFormat: .rgba8,
            data: Data(bytes)).makeTexture(commandQueue: queue))
        var image = GraphicsImage(texture: texture, scale: 1)
        image.interpolation = .low
        let window = CGRect(x: 0.25, y: 0, width: 0.5, height: 0.75)
        let tile = GraphicsContext.ResolvedShading.tiledImage(image, CGPoint(x: 1, y: 2), window, 2)
        let paint = try XCTUnwrap(RBFill.Image.recording(.init(storage: .resolved(tile))))
        let bounds = CGRect(x: 0, y: 0, width: 24, height: 16)

        func render(_ shading: GraphicsContext.ResolvedShading, primitive: Bool) throws -> [UInt8] {
            let commands = try XCTUnwrap(queue.makeCommandBuffer())
            let context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                viewport: bounds, contentOffset: .zero, contentScaleFactor: 1,
                resolution: bounds.size, commandBuffer: commands))
            retainedDeviceResources = context.deviceResources
            do {
                let pass = try XCTUnwrap(context.beginRenderPass(enableStencil: false, enableMSAA: false))
                defer { pass.end() }
                if primitive {
                    let paint = try XCTUnwrap(context.lineStrokeImage(.init(storage: .resolved(shading))))
                    let shape = try XCTUnwrap(FilledPrimitive(path: Path(bounds),
                        color: Color.white.resolve(in: context.environment)))
                    XCTAssertTrue(context.encodeRepeatedImage(renderPass: pass, image: paint.image,
                        origin: paint.origin, sourceRect: paint.sourceRect, scale: paint.scale,
                        stencil: .ignore, blendState: .opaque, primitive: shape, imagePaint: paint.paint).succeeded)
                } else {
                    XCTAssertTrue(context.encodeResolvedShadingBoxCommand(renderPass: pass, shading: shading,
                        stencil: .ignore, blendState: .opaque, bounds: bounds, solidColorBounds: nil))
                }
            }
            context.finish()
            let done = expectation(description: "prepared tile")
            commands.addCompletedHandler { _ in done.fulfill() }
            XCTAssertNoThrow(try commands.commit())
            wait(for: [done], timeout: 10)
            return try readGraphicsRGBA8(context.sourceTexture, device: device)
        }

        for primitive in [false, true] {
            let direct = try render(tile, primitive: primitive)
            let prepared = try render(.fillImage(paint), primitive: primitive)
            XCTAssertGreaterThan(Set(stride(from: 0, to: direct.count, by: 4).map { direct[$0] }).count, 1)
            let maximum = zip(direct, prepared).map { abs(Int($0) - Int($1)) }.max()
            XCTAssertLessThanOrEqual(try XCTUnwrap(maximum), 2, "primitive=\(primitive)")
        }
    }

    func testCopyChildCoverageBackdropAndSharedPaint() throws {
        let queue = try XCTUnwrap(device.renderQueue())
        let bytes = (0..<16).flatMap { index -> [UInt8] in
            let alpha = UInt8(64 + index % 4 * 48)
            return [alpha, alpha / 2, alpha / 4, alpha]
        }
        let texture = try XCTUnwrap(VVD.Image(width: 4, height: 4, pixelFormat: .rgba8,
            data: Data(bytes)).makeTexture(commandQueue: queue))
        let image = VUI.Image(decorative: texture, scale: 1, orientation: .up)
        let native = try referencePixels()
        let selected = ProcessInfo.processInfo.environment["VUI_IMAGE_COPY_CHILD_SCENE"].flatMap(Int.init)
        for scene in 0..<192 where selected == nil || selected == scene {
            let pixels = try render(scene, image: image, device: device)
            let reference = native[(scene * 3072)..<((scene + 1) * 3072)]
            let maximum = zip(pixels, reference).map { abs(Int($0) - Int($1)) }.max() ?? 0
            XCTAssertLessThanOrEqual(maximum, 2, "scene \(scene), native max \(maximum)")
        }
    }

    private func render(_ scene: Int, image: VUI.Image, device: GraphicsDeviceContext) throws -> [UInt8] {
        let size = CGSize(width: 32, height: 24)
        let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
        var context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
            viewport: CGRect(origin: .zero, size: size), contentOffset: .zero,
            contentScaleFactor: 1, resolution: size, commandBuffer: commands))
        retainedDeviceResources = context.deviceResources
        context.clear(with: .clear)
        let shapes = [0, 1, 4, 5, 8, 9, 12, 13, 32, 33, 36, 37, 40, 41, 44, 45]
        let scenario = shapes[scene % 16]
        if scene / 48 % 2 != 0 {
            context.fill(Path(CGRect(origin: .zero, size: size)),
                with: .color(.sRGB, red: 0.25, green: 0.5, blue: 0.75),
                style: .init(antialiased: false))
        }
        context.blendMode = .copy
        if scenario & 1 != 0 {
            context.concatenate(.init(a: 0.875, b: 0.125, c: -0.125, d: 1, tx: 2.5, ty: -1.25))
        }
        let saved = context
        let original = context.transform
        context.opacity = [0.0, 0.73, 1.0][scene / 16 % 3]
        if scenario / 8 >= 4 {
            context.concatenate(.init(a: 0.875, b: 0.125, c: -0.125, d: 1, tx: 2.5, ty: -1.25))
        }
        let bounds = CGRect(x: 5.25, y: 5.5, width: 7.5, height: 5.25)
        let path = scenario / 8 % 2 == 0 ? Path(bounds) : Path(ellipseIn: bounds)
        let style = FillStyle(antialiased: scenario & 4 != 0)
        context.clip(to: path, style: style)
        context.transform = original
        let clipBounds = context.clipBoundingRect
        let clip = context.storage.state.pointee.clip
        context.draw(image, in: CGRect(x: 3.25, y: 4.5, width: 10.5, height: 8.25), style: style)
        XCTAssertEqual(context.transform, original)
        XCTAssertEqual(context.clipBoundingRect, clipBounds)
        XCTAssertTrue(context.storage.state.pointee.clip === clip)
        guard case let .fillImage(paint)? = context.storage.shared.fill.contents else {
            throw NSError(domain: "ImageCopySharedPaint", code: 1)
        }
        XCTAssertEqual(paint.transform, .init(a: 10.5, b: 0, c: 0, d: 8.25, tx: 3.25, ty: 4.5))
        if scene / 96 != 0 {
            context = saved
            context.opacity = 0.5
            context.fill(Path(CGRect(x: 16.25, y: 3.5, width: 12.5, height: 13.25)),
                with: .linearGradient(Gradient(stops: []).colorSpace(.perceptual),
                    startPoint: .zero, endPoint: CGPoint(x: 32, y: 24)),
                style: .init(antialiased: false))
        }
        context.finish()
        let completed = expectation(description: "copy child clip readback")
        commands.addCompletedHandler { _ in completed.fulfill() }
        XCTAssertNoThrow(try commands.commit())
        wait(for: [completed], timeout: 10)
        let pixels = try readGraphicsRGBA8(context.backdrop, device: device, clampsRGBToAlpha: false)
        if let output = ProcessInfo.processInfo.environment["VUI_IMAGE_COPY_CHILD_CAPTURE_DIRECTORY"] {
            let folder = URL(fileURLWithPath: output)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data(pixels).write(to: folder.appendingPathComponent("scene-\(scene).rgba"))
        }
        return pixels
    }

    private func referencePixels() throws -> [UInt8] {
        let compressed = try XCTUnwrap(Data(base64Encoded: references))
        let stream = OutputStream.toMemory()
        guard case .success = decompress(input: InputStream(data: compressed), output: stream, algorithm: .zstd) else {
            throw NSError(domain: "ImageCopyReference", code: 1)
        }
        let data = try XCTUnwrap(stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data)
        XCTAssertEqual(data.count, 192 * 3072)
        return Array(data)
    }

    private let references = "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"
}
