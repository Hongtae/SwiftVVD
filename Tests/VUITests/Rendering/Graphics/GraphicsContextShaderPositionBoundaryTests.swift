import Foundation
import VVD
import XCTest
@testable import VUI

final class GraphicsContextShaderPositionBoundaryTests: XCTestCase {
    private var retainedDeviceResources: AnyObject?
    override func tearDownWithError() throws { retainedDeviceResources = nil }


    func testSeparablePaintAndCoverageSharePixelCenters() throws {
        let viewport = CGRect(x: 1, y: 3, width: 8, height: 4)
        func vertex(_ u: Float, _ v: Float) -> _Vertex {
            _Vertex(position: (2 * u - 1, 1 - 2 * v), texcoord: (0, 0),
                    color: (2 * u - 1, 2 * v - 1, 8 * u, 4 * v))
        }
        let strip = [vertex(0, 0), vertex(1, 0), vertex(1, 1), vertex(0, 1)]
        let triangles = [3, 0, 2, 2, 0, 1].map { strip[$0] }
        let both: RBCustomPlaneDraw.Inputs = [.position, .coverage]
        func sample(_ vertices: [_Vertex], _ inputs: RBCustomPlaneDraw.Inputs,
                    transform: [SIMD2<Float>]? = nil) -> RBCustomPlaneDraw.Centers? {
            RBCustomPlaneDraw.centers(vertices: vertices, viewport: viewport,
                                      transform: transform ?? [], usesVertexPaint: transform == nil,
                                      inputs: inputs)
        }

        // The bounding quad starts on odd pixels. Keep both sides of the
        // first and last derivative pair, including their uncovered lanes.
        let header: [UInt32] = [0, 2, 10, 6]
        let x = (0..<10).map { Float($0) - 0.5 }
        let y = (0..<6).map { Float($0) - 0.5 }
        let paint = (x + y).map(\.bitPattern)
        let local = (x.map { $0 / 4 - 1 } + y.map { $0 / 2 - 1 }).map(\.bitPattern)
        for vertices in [strip, triangles] {
            let result = try XCTUnwrap(sample(vertices, both))
            XCTAssertEqual(result.inputs, both)
            XCTAssertEqual(result.words, header + paint + local)
            XCTAssertEqual(sample(vertices, .coverage)?.words, header + local)
            XCTAssertEqual(sample(vertices, .position, transform: [[4, 0], [0, -2], [4, 2]])?.words,
                           header + paint)
            XCTAssertEqual(sample(vertices, both, transform: [[4, 1], [0, -2], [4, 2]])?.inputs, .coverage)
            XCTAssertNil(sample(vertices, .position, transform: []))
            XCTAssertNil(sample(vertices, []))
        }
        var mixed = triangles
        mixed[3] = strip[0]
        XCTAssertNil(sample(mixed, both))
        var skewed = strip
        skewed[0] = vertex(0.1, 0)
        XCTAssertNil(sample(skewed, both))
    }

    // A position can be loaded as a vector and through individual
    // components in the same entry point, after function-local variables.
    private func fragment(version: UInt32, alias: Bool = false, scalar: Bool = false) -> [UInt32] {
        var words: [UInt32] = [0x07230203, version, 0, 26, 0]
        func emit(_ opcode: UInt32, _ operands: [UInt32]) {
            words.append(UInt32(operands.count + 1) << 16 | opcode)
            words += operands
        }
        emit(17, [1])
        emit(14, [0, 1])
        emit(15, [4, 9, 0x6e69616d, 0, 8, 11])
        emit(16, [9, 7])
        emit(71, [8, 30, 0])
        emit(71, [11, 30, 2])
        emit(19, [1])
        emit(22, [2, 32])
        emit(23, [3, 2, 2])
        emit(23, [4, 2, 4])
        emit(32, [5, 3, scalar ? 2 : 4])
        emit(32, [6, 1, 3])
        emit(33, [7, 1])
        emit(21, [12, 32, 0])
        emit(43, [12, 13, 1])
        emit(32, [14, 1, 2])
        emit(32, [15, 7, 3])
        emit(59, [5, 8, 3])
        emit(59, [6, 11, 1])
        emit(54, [1, 9, 0, 7])
        emit(248, [10])
        emit(59, [15, 16, 7])
        emit(61, [3, 17, 11])
        emit(62, [16, 17])
        if alias { emit(83, [6, 25, 11]) }
        emit(61, [3, 18, alias ? 25 : 11])
        emit(65, [14, 19, 11, 13])
        emit(66, [14, 20, 11, 13])
        emit(61, [2, 21, 19])
        emit(61, [2, 22, 20])
        emit(81, [2, 23, 18, 0])
        emit(80, [4, 24, 23, 21, 22, 23])
        emit(62, [8, scalar ? 23 : 24])
        emit(253, [])
        emit(56, [])
        return words
    }

    func testPositionReadsReuseOnePlaneAcrossVectorAndScalarLoads() throws {
        for version: UInt32 in [0x00010000, 0x00010600] {
            let words = fragment(version: version)
            XCTAssertTrue(ShaderFragmentOutput.readsPosition(words, entryPoint: "main"))
            XCTAssertFalse(ShaderFragmentOutput.readsPosition(fragment(version: version, alias: true),
                                                              entryPoint: "main"))
            XCTAssertEqual(try ShaderFragmentOutput.raster(words, entryPoint: "main",
                                                           inputs: [], store: .none), words)
            let scalar = fragment(version: version, scalar: true)
            XCTAssertEqual(try ShaderFragmentOutput.raster(scalar, entryPoint: "main",
                                                           inputs: [], store: .replace), scalar)
            let updated = try ShaderFragmentOutput.raster(words, entryPoint: "main",
                                                          inputs: .position, store: .opaqueSource)
            let module = try XCTUnwrap(VVD.SPIRVModule(words: updated))
            XCTAssertTrue(module.validate())
            XCTAssertEqual(module.descriptors.map(\.set), [3])
            XCTAssertEqual(module.descriptors.map(\.binding), [5])
            XCTAssertEqual(module.descriptors.first?.type, .storageBuffer)

            var counts: [UInt32: Int] = [:]
            var index = 5
            while index < updated.count {
                let length = Int(updated[index] >> 16)
                guard length > 0 else { return XCTFail("Empty instruction") }
                counts[updated[index] & 0xffff, default: 0] += 1
                index += length
            }
            XCTAssertEqual(index, updated.count)
            XCTAssertEqual(counts[61], 8) // Four header words, two centers, position and output.
            XCTAssertEqual(counts[83], 2) // Two vector reads.
            XCTAssertEqual(counts[77], 2) // Two component reads.
            if let path = ProcessInfo.processInfo.environment["VUI_RASTER_MODULE_CAPTURE_DIRECTORY"] {
                let url = URL(fileURLWithPath: path).appendingPathComponent("position-\(version).frag.spv")
                try updated.map(\.littleEndian).withUnsafeBytes { try Data($0).write(to: url) }
            }
        }
    }

    func testTaskByteStoreReadsOnlyItsReceivingAttachment() throws {
        for version: UInt32 in [0x00010000, 0x00010600] {
            for attachment: UInt32 in [0, 2] {
                let words = fragment(version: version)
                let store = ShaderFragmentOutput.ByteStore.sourceOver(attachment: attachment)
                var updated = try ShaderFragmentOutput.raster(words, entryPoint: "main",
                                                               inputs: .position, store: store)
                if attachment != 0 {
                    updated = try ShaderFragmentOutput.attachment(updated, entryPoint: "main",
                                                                  location: attachment)
                }
                let module = try XCTUnwrap(VVD.SPIRVModule(words: updated))
                XCTAssertTrue(module.validate())
                XCTAssertEqual(module.descriptors.map(\.binding), [5])
                XCTAssertEqual(module.attachmentInputs.count, 1)
                let destination = try XCTUnwrap(module.attachmentInputs.first)
                XCTAssertEqual(destination.attachmentIndex, Int(attachment))
                XCTAssertEqual(destination.set, 3)
                XCTAssertEqual(destination.binding, 4)
                if let path = ProcessInfo.processInfo.environment["VUI_TASK_STORE_CAPTURE_DIRECTORY"] {
                    let url = URL(fileURLWithPath: path)
                        .appendingPathComponent("store-\(version)-\(attachment).frag.spv")
                    try updated.map(\.littleEndian).withUnsafeBytes { try Data($0).write(to: url) }
                }
            }
        }
    }

    func testCompletePublicShaderDiscontinuousPositions() throws {
        let device = try makeGraphicsTestDeviceContext()
        let selected = ProcessInfo.processInfo.environment["VUI_SHADER_POSITION_BOUNDARY_SCENE"].flatMap(Int.init)
        for scene in selected.map({ [$0] }) ?? Array(0..<144) {
            let output = OutputStream.toMemory()
            let data = try XCTUnwrap(Data(base64Encoded: shaderPositionBoundaryReferences[scene]))
            guard case .success = decompress(input: InputStream(data: data), output: output, algorithm: .zstd) else {
                return XCTFail("Invalid complete reference")
            }
            let native = Array(try XCTUnwrap(output.property(forKey: .dataWrittenToMemoryStreamKey) as? Data))
            let density = scene < 128 ? (scene / 2) % 2 : scene % 2
            let count = density == 0 ? 2304 : 9216
            XCTAssertEqual(native.count, count * 2)
            let immediate = try render(scene, recorded: false, device: device)
            let recorded = try render(scene, recorded: true, device: device)
            XCTAssertEqual(recorded, immediate, "Replay scene \(scene)")
            for build in 0..<2 {
                let expected = native[(build * count)..<((build + 1) * count)]
                let maximum = zip(immediate, expected).map { abs(Int($0) - Int($1)) }.max() ?? 0
                XCTAssertLessThanOrEqual(maximum, 2, "Scene \(scene), native build \(build), max \(maximum)")
            }
        }
    }

    private func render(_ scene: Int, recorded: Bool, device: GraphicsDeviceContext) throws -> [UInt8] {
        let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
        let density = scene < 128 ? (scene / 2) % 2 : scene % 2
        let scale: CGFloat = density == 0 ? 1 : 2
        let size = CGSize(width: 24, height: 24)
        let pixels = CGSize(width: 24 * scale, height: 24 * scale)
        var context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
            viewport: CGRect(origin: .zero, size: pixels), contentOffset: .zero, contentScaleFactor: scale,
            resolution: pixels, commandBuffer: commands))
        retainedDeviceResources = context.deviceResources
        context.clear(with: .clear)
        if recorded {
            var recorder = context.recordingContext(size: size)
            try draw(&recorder, scene: scene)
            recorder.recording!.moveContents().draw(in: context)
        } else { try draw(&context, scene: scene) }
        context.finish()
        let completed = expectation(description: "shader position boundary readback")
        commands.addCompletedHandler { _ in completed.fulfill() }
        XCTAssertNoThrow(try commands.commit())
        wait(for: [completed], timeout: 10)
        let result = try readGraphicsRGBA8(context.backdrop, device: device, clampsRGBToAlpha: false)
        XCTAssertEqual(result.count, Int(pixels.width * pixels.height * 4))
        if let folder = ProcessInfo.processInfo.environment["VUI_SHADER_POSITION_BOUNDARY_CAPTURE_DIRECTORY"] {
            let directory = URL(fileURLWithPath: folder)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data(result).write(to: directory.appendingPathComponent("vui-\(scene)-\(recorded).rgba"))
        }
        return result
    }

    private func draw(_ context: inout GraphicsContext, scene: Int) throws {
        context.clip(to: Path(CGRect(x: 0, y: 0, width: 24, height: 24)),
            style: .init(antialiased: false))
        if scene >= 128 {
            let profile = (scene - 128) / 2
            if profile >= 4 {
                context.translateBy(x: 3, y: -2)
                context.scaleBy(x: 0.75, y: 1.25)
            }
            let fraction = Double(profile % 4) / 4
            context.clip(to: Path(CGRect(x: 6 + fraction, y: 7 + fraction,
                width: 10.25, height: 8.5)), style: .init(antialiased: false))
            context.fill(Path(CGRect(x: 0, y: 0, width: 24, height: 24)),
                with: .color(.white), style: .init(antialiased: false))
            return
        }
        let mode = scene / 32
        let profile = (scene / 4) % 8
        let dither = scene % 2
        if profile == 1 || [3, 5, 6, 7].contains(profile) {
            context.translateBy(x: 3, y: -2)
        }
        if [2, 3, 5, 6, 7].contains(profile) {
            context.scaleBy(x: 0.75, y: 1.25)
        }
        let name = "custom_position_" + ["shading", "color", "layer", "distortion"][mode]
        let bundleURL = Bundle.module.bundleURL.deletingLastPathComponent()
            .appendingPathComponent(Bundle.module.bundleURL.lastPathComponent.replacingOccurrences(of: "VUITests", with: "VUI"))
        let bundle = try XCTUnwrap(Bundle(url: bundleURL))
        let url = try XCTUnwrap(bundle.url(forResource: name + ".frag", withExtension: "spv", subdirectory: "SPIRV"))
        var shader = VUI.Shader(function: ShaderFunction(library: ShaderLibrary(url: url), name: name), arguments: [])
        shader.dithersColor = dither == 1
        if mode == 1 { context.addFilter(.colorShader(shader)) }
        if mode == 2 { context.addFilter(.layerShader(shader, maxSampleOffset: CGSize(width: 1, height: 1))) }
        if mode == 3 { context.addFilter(.distortionShader(shader, maxSampleOffset: CGSize(width: 1, height: 1))) }
        if profile == 4 {
            context.translateBy(x: 3, y: -2)
            context.scaleBy(x: 0.75, y: 1.25)
        }
        if profile == 6 {
            context.clip(to: Path(CGRect(x: 6, y: 7, width: 10, height: 8)),
                style: .init(antialiased: false))
        }
        let clipBeforeDraw = context.clipBoundingRect
        let draw: (inout GraphicsContext) -> Void = { target in
            for index in 0..<2 {
                let color = index == 0 ? VUI.Color(.sRGB, red: 0.8, green: 0.25, blue: 0.5, opacity: 0.75) :
                    VUI.Color(.sRGB, red: 0.25, green: 0.75, blue: 0.125, opacity: 0.5)
                target.fill(Path(CGRect(x: 4 + index * 8, y: 4, width: 8, height: 16)),
                    with: mode == 0 ? .shader(shader) : .color(color),
                    style: .init(antialiased: false))
            }
        }
        if profile == 5 { context.drawLayer(content: draw) }
        else if profile == 7 { context.drawLayer { $0.drawLayer(content: draw) } }
        else { draw(&context) }
        XCTAssertEqual(context.clipBoundingRect, clipBeforeDraw, "Public clip state, scene \(scene)")
    }
}

// Complete independent Debug and optimized RGBA8 captures.
private let shaderPositionBoundaryReferences: [String] = [
    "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",
    "KLUv/WAARzUCAMgATRgwYBAwCEAAAAAAmTBgvyBgEIAAAAAAEaAwJz2Acm7NBqE+QPZ9Ir6+AVTFF51eceYNp/buDaPy4HccvuOYV7D6gQ8=",
    "KLUv/WAAR2UMAMJHFBTQFQBAaW8aSu1d1Lag9Qw4xjDsAW6Ne7N1q7ymofbnW0ws52nMKfEndo17s8pzorqJhfT8mB+o37ZCgAxqIPxAWIQQYtsIAAaGGGLbCAVjAYCJoODckARwiohAcFMEoT5AeK9P+/v6BrCqDulTDIIVzU+GoRQ4luxHpOEkcgaX1Bdxaz4zJj8MnFL8IQvSUIkycDd+0wRfTACDYwgpTpK/GQlrsvcynMr1c7w7AxFltlfXkBh2qaVC+HCeq6cdYgcoV4Y3kGXGsNRnZAYc9fnOC+XBuyIkQxDFA92rQYUkwy3lSr6eloG4oeiXUZAficPD6esYl1dGhpD2sNndGeN18scsKUPT3L99ONU4O//0cAw31c9DfHK8F4YQauZJ3Cqt4CcgviQnDE8VBudzGqNkMFQTm7cyeAsQZFCUtz8r0A7DQb8bXF+OMBlefTCmvFtTAqcAw2an6uAOW0YN2eSH+52f971nB8FPYIa0iXjY5K1M6//aNR1uFJ3Ad3we3zbPvTEKhNXvSA==",
    "KLUv/WAAEYUDAPQDABMGDBgmDBgwFhINJwgYBCAEDAIQADkSJEhzJEiPOjMjahhIDGAMJAYwAE0YMGCZMGC/SkIsiCBgEIAQMAhAF6BwSvQBQFNR6QGFGEjyoYJV+picWKNJtHrGn0WxU7GksFJ24qwVdsKWYEXTgAM=",
    "KLUv/WAAEQUHABQGABMGDBgmDBgwFhINJwgYBCAEDAIQADkSJEhyJEiPczozI2o7GEgMYAwkBjAATRgwYEyZMGC/mklCLIggYBCAEDAIQJkvMTBKTF+YMWFKmJoxTJpfmZpMX2FJmkovTXNzOkOgsBpwA+ASSAMRhRjI9lHhV/+Y0YugAwajhY5BKT2caTcaygm5D6TgHwV66Imf9gdNBXoaAWkUtTSfAYz7AvRzeRDOuuOlABLx3dg9AQgowhWIc6QCgtJjvlYUxQ7aaz3iBEETM7dwZOBVLNOBAV5eZra0xpaWBbJYNAUw",
    "KLUv/WAARzUCAMgATRgwYBAwCEAAAAAAmTBgvyBgEIAAAAAAEaAwJz2Acm7NBolhgOT7RHx9A6iKLzq94swbTu3dG0blwe84fMcxr8CpgA8=",
    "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",
    "KLUv/WAAEc0AABgA/wAGgNA+RQ4E/vqDn6kxVAZmoKRVAR0=",
    "KLUv/WAAR90AABgA/wAGgNA+TTlAaq/noNe/ofExkGaAssoHOg==",
    "KLUv/WAAEc0AABgA/wAGgNA+RQ4E/jqDn8ExVAZmoKRVAR0=",
    "KLUv/WAAR+UAACAA/wAABoBwPk05QGpPz0FvwKHxO5gATKzyQQ0=",
    "KLUv/WAAEc0AABgA/wAGgNA+RQ4E/jqDn8ExVAIowKRVAR0=",
    "KLUv/WAAR90AABgA/wAGgNA+iThAaq/noNe/ofExkGaAws0HOg==",
    "KLUv/WAAEc0AABgA/wAGgNA+4Q0E/vqDH7AxVAAdKDFWQAc=",
    "KLUv/WAAR+UAACAA/wAABoBwPok4QGpPz0FvwKHxO5gATHDzQQ0=",
    "KLUv/WAAEc0AABgA/wAGgNA+QQ4E/nqCn9kxVAbOoMFVAR0=",
    "KLUv/WAAR+UAACAA/wAABoBwPgE6QGpP30Dv+6Hxe5ACSPjxQQ0=",
    "KLUv/WAAEc0AABgA/wAGgNA+PQ4E/rqBn/ExVA7OIORVAR0=",
    "KLUv/WAAR90AABgA/wAGgNA+QTlAaq+HoNfvofFxkCaQcOUDHQ==",
    "KLUv/WAAEc0AABgA/wAGgNA+PQ4E/rqBn/ExVAbOoOFVAR0=",
    "KLUv/WAAR+UAACAA/wAABoBwPn04QGpPD0Hv76Hxe5ACSHzzQQ0=",
    "KLUv/WAAEc0AABgA/wAGgNA+3Q0E/nqCH+ExVAAYNBwroAM=",
    "KLUv/WAAR+UAACAA/wAABoBwPn04QGpP30Dv+6Hxe5ACSHzzQQ0=",
]
