import Foundation
import VVD
import XCTest
@testable import VUI

final class RBCustomPathReceivingTests: XCTestCase {
    private var retainedResources: RenderDeviceResources?
    override func tearDownWithError() throws { retainedResources = nil }

    func testRejectedPathPaintLeavesCoverageForFollowingPath() throws {
        try render([1, 2, 5, 7, 14, 15])
    }

    func testUnavailablePathPipelineStopsFollowingItems() throws {
        try render([3, 4, 6, 19])
    }

    func testCustomPathScissorAndPartialReceiving() throws {
        try render([0, 8, 9, 10, 11, 16])
    }

    func testHardAndEvenOddCustomPathReceiving() throws {
        try render([12, 13, 17, 18], entryPoint: "custom_task_catalog_alias")
    }

    func testSingleEntryNamesInDataAndURLLibraries() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "custom_task", withExtension: "spv"))
        for (source, library) in [ShaderLibrary(url: url), ShaderLibrary(data: try Data(contentsOf: url))].enumerated() {
            try render([0, 3, 4, 6, 19], library: library, capturePrefix: "single-\(source)-")
        }
    }

    func testSingleEntryLookupDoesNotTreatOtherNamesAsAliases() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "custom_task", withExtension: "spv"))
        let data = try Data(contentsOf: url)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".bundle")
        defer { try? FileManager.default.removeItem(at: root) }
        let contents = root.appendingPathComponent("Contents")
        let resources = contents.appendingPathComponent("Resources")
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        try data.write(to: resources.appendingPathComponent("default.spv"))
        try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": "tests.single." + UUID().uuidString,
            "CFBundlePackageType": "BNDL"], format: .xml, options: 0)
            .write(to: contents.appendingPathComponent("Info.plist"))
        let bundle = try XCTUnwrap(Bundle(url: root))
        let libraries = [ShaderLibrary(data: data), ShaderLibrary(url: url), ShaderLibrary.bundle(bundle)]
        for (source, library) in libraries.enumerated() {
            for (index, name) in ["absent", "CUSTOM_TASK", "main", "custom_task "].enumerated() {
                try render([3], library: library, missingName: name, capturePrefix: "name-\(source)-\(index)-")
            }
        }
    }

    private func render(_ kinds: [Int], library suppliedLibrary: ShaderLibrary? = nil,
                        entryPoint: String = "custom_task",
                        missingName: String = "missing_path_function", capturePrefix: String = "") throws {
        let device = try makeGraphicsTestDeviceContext()
        // Keep the existing multi-entry catalog controls alongside the single-entry cases.
        let library = try suppliedLibrary ?? ShaderLibrary(url: XCTUnwrap(Bundle.module.url(forResource: "custom_path_receiving", withExtension: "spv")))
        let image = try XCTUnwrap(device.device.makeTexture(descriptor: .init(textureType: .type2D,
            pixelFormat: .rgba8Unorm, width: 1, height: 1, usage: [.sampled, .copyDestination])))
        let upload = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
        try write([32, 64, 128, 255], to: image, commands: upload, device: device)
        complete(upload)
        let arguments: [Shader.Argument] = [.floatArray([0.25, 0.5, 0.75]), .image(Image(decorative: image, scale: 1))]
        let shader = Shader(function: ShaderFunction(library: library, name: entryPoint), arguments: arguments)
        let rejected = Shader(function: shader.function, arguments: [.float2(0.25, 0.75), arguments[1]])
        let missing = Shader(function: ShaderFunction(library: library, name: missingName), arguments: arguments)
        let reference = try references()
        // Seed the same first parameter plan as the complete input sequence.
        for scale in [6, 32] {
            for kind in [0] + kinds.filter({ $0 != 0 }) {
                let scene = (scale == 6 ? 0 : 20) + kind
                let size = CGSize(width: 24 * scale, height: 24 * scale)
                let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(device.renderQueue()?.makeCommandBuffer()))
                commands.captureVertices = true
                var context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                    viewport: CGRect(origin: .zero, size: size), contentOffset: .zero,
                    contentScaleFactor: CGFloat(scale), resolution: size, commandBuffer: commands))
                retainedResources = context.deviceResources
                let partial = kind == 10 || kind == 11
                if partial {
                    let seed = try XCTUnwrap(context.beginRenderPassBackdropTarget(clear: true,
                        clearColor: .init(r: 29.0 / 255, g: 19.0 / 255, b: 9.0 / 255, a: 1)))
                    seed.end()
                } else { context.clear(with: .clear) }
                var recorder = context.recordingContext(size: CGSize(width: 24, height: 24))
                Self.draw(&recorder, kind: kind, shader: shader, rejected: rejected, missing: missing)
                let contents = recorder.recording!.moveContents()
                if partial {
                    let layer = try XCTUnwrap(contents.rootLayer)
                    let params = RBRenderParams(frame: context.drawingBackend.renderFrame, commandBuffer: commands,
                        deviceResources: context.deviceResources, uploadBufferArena: context.uploadBufferArena,
                        format: context.backdrop.pixelFormat, size: SIMD2(Int32(24 * scale), Int32(24 * scale)))
                    let s = Int32(scale)
                    let bounds = RBBounds(origin: kind == 10 ? SIMD2(4 * s, 5 * s) : SIMD2(s, 2 * s),
                                          size: SIMD2(16 * s, 14 * s))
                    XCTAssertEqual(RBDisplayList.render(.init(layer: layer,
                        options: .init(transform: .identity, pixels: .init(scaleX: CGFloat(scale), y: CGFloat(scale)),
                            opacity: 1, viewport: CGRect(origin: .zero, size: size)), bounds: bounds,
                        origin: kind == 10 ? SIMD2(s, 2 * s) : SIMD2(5 * s, 6 * s), initialState: .clear),
                        params: params, textureFactory: { context.backdrop }), .rendered)
                } else { contents.draw(in: context) }
                context.finish()
                complete(commands)
                let result = try readGraphicsRGBA8(context.backdrop, device: device, clampsRGBToAlpha: false)
                let expected = try XCTUnwrap(reference[scene])
                XCTAssertEqual(result.count, expected.count)
                let maximum = zip(result, expected).map { abs(Int($0) - Int($1)) }.max() ?? 0
                XCTAssertLessThanOrEqual(maximum, 2, "scene \(scene), scale \(scale)")
                if kind != 14 && kind != 15 {
                    let ordered = context.deviceResources.usesOrderedPathAccumulation
                    let all = try XCTUnwrap(commands.encoders.lazy.map {
                        $0.pathIndexDrawCounts(orderedAccumulation: ordered)
                    }.first { $0.contains(63) || $0.contains(64) })
                    let pathCounts = Array(all.drop(while: { $0 == 4 }))
                    let expectedCounts: [Int]
                    if [1, 3, 4, 6, 19].contains(kind) { expectedCounts = [64, 63, 64] }
                    else if [2, 5, 18].contains(kind) { expectedCounts = [64, 63, 64, 64, 63, 64, 4] }
                    else if kind == 12 { expectedCounts = [63, 4] }
                    else if scale == 6 && [8, 9, 10, 11].contains(kind) { expectedCounts = [64, 4] }
                    else { expectedCounts = [64, 63, 64, 4] }
                    XCTAssertEqual(pathCounts, expectedCounts, "scene \(scene)")
                }
                if let folder = ProcessInfo.processInfo.environment["VUI_CUSTOM_PATH_RECEIVING_CAPTURE_DIRECTORY"] {
                    let directory = URL(fileURLWithPath: folder)
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    try Data(result).write(to: directory.appendingPathComponent("\(capturePrefix)\(scene).rgba"))
                }
                withExtendedLifetime(contents) {}
            }
        }
        withExtendedLifetime((library, shader, rejected, missing)) {}
    }

    private static func path() -> Path {
        var path = Path()
        path.move(to: CGPoint(x: 2, y: 3))
        path.addCurve(to: CGPoint(x: 21, y: 20),
            control1: CGPoint(x: 22, y: 1), control2: CGPoint(x: 1, y: 23))
        path.addLine(to: CGPoint(x: 3, y: 21))
        path.closeSubpath()
        return path
    }

    private static func draw(_ context: inout GraphicsContext, kind: Int, shader: Shader,
                             rejected: Shader, missing: Shader) {
        if kind == 8 {
            context.clip(to: Path(CGRect(x: 7.25, y: 8.5, width: 9, height: 8)), style: .init(antialiased: false))
        }
        if kind == 9 { context.clip(to: Path(ellipseIn: CGRect(x: 6.25, y: 7.5, width: 11, height: 9))) }
        if kind == 16 { context.opacity = 0.3333 }
        if [1, 2, 5, 14, 18].contains(kind) { context.fill(path(), with: .shader(rejected)) }
        if [3, 4, 6, 19].contains(kind) { context.fill(path(), with: .shader(missing)) }
        if kind == 1 || kind == 3 { return }
        if [5, 6, 7, 18, 19].contains(kind) { context.translateBy(x: 0.5, y: 0.25) }
        if kind == 14 || kind == 15 {
            context.fill(Path(CGRect(x: 0, y: 0, width: 24, height: 24)),
                         with: .color(.init(.sRGB, red: 0.25, green: 0.5, blue: 0.75, opacity: 0.5)))
        } else {
            var shape = path()
            if kind >= 17 { shape.addPath(path()) }
            context.fill(shape, with: .shader(shader),
                         style: .init(eoFill: kind == 13 || kind >= 17, antialiased: kind != 12))
        }
    }

    private func references() throws -> [Int: [UInt8]] {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "custom_path_receiving", withExtension: "zst"))
        let output = OutputStream.toMemory()
        guard case .success = decompress(input: InputStream(url: url)!, output: output, algorithm: .zstd) else {
            throw NSError(domain: "PathReceivingFixture", code: 1)
        }
        let data = try XCTUnwrap(output.property(forKey: .dataWrittenToMemoryStreamKey) as? Data)
        var result: [Int: [UInt8]] = [:]
        var offset = 0
        for scene in 0..<40 {
            let length = data.withUnsafeBytes { Int($0.loadUnaligned(fromByteOffset: offset, as: UInt32.self).littleEndian) }
            offset += 4
            result[scene] = Array(data[offset..<(offset + length)])
            offset += length
        }
        XCTAssertEqual(offset, data.count)
        return result
    }

    private func write(_ bytes: [UInt8], to texture: Texture, commands: CommandBuffer,
                       device: GraphicsDeviceContext) throws {
        let buffer = try XCTUnwrap(device.device.makeBuffer(length: bytes.count, storageMode: .shared, cpuCacheMode: .writeCombined))
        bytes.withUnsafeBytes { try! XCTUnwrap(buffer.contents()).copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
        buffer.flush()
        let copy = try XCTUnwrap(commands.makeCopyCommandEncoder())
        copy.copy(from: buffer, sourceOffset: .init(offset: 0, imageWidth: texture.width, imageHeight: texture.height),
            to: texture, destinationOffset: .init(layer: 0, level: 0, x: 0, y: 0, z: 0),
            size: .init(width: texture.width, height: texture.height, depth: 1))
        copy.endEncoding()
    }

    private func complete(_ commands: CommandBuffer) {
        let done = expectation(description: "Path receiving GPU completion")
        commands.addCompletedHandler { _ in done.fulfill() }
        XCTAssertNoThrow(try commands.commit())
        wait(for: [done], timeout: 15)
    }
}
