import Foundation
import VVD
import XCTest
@testable import VUI

final class GraphicsContextClippedPrimitiveGaussianTests: XCTestCase {
    private var device: GraphicsDeviceContext!
    private var deviceServices: GraphicsTestDeviceServiceScope!

    override func setUp() async throws {
        deviceServices = await GraphicsTestDeviceServiceScope()
        device = try makeGraphicsTestDeviceContext()
        try await deviceServices.register(device)
    }

    override func tearDown() async throws {
        device = nil
        try await deviceServices.finish()
        deviceServices = nil
    }

    func testReducedPrimitiveClipsPreservePreparedTasksAndReceiving() throws {
        try checkReducedPrimitiveClips(disableHalf: false)
    }

    func testReducedPrimitiveClipsPreservePreparedTasksAndReceivingWithoutHalfFeatures() throws {
        try checkReducedPrimitiveClips(disableHalf: true)
    }

    private func checkReducedPrimitiveClips(disableHalf: Bool) throws {
        let device = disableHalf ? GraphicsDeviceContext(device: GraphicsDeviceFeatureMask(self.device.device,
            features: self.device.device.features.subtracting([.float16Arithmetic, .float16InputOutput]))) : self.device!
        let queue = try XCTUnwrap(device.renderQueue())
        let resources = try XCTUnwrap(RenderDeviceResources.sharedInstance(commandQueue: queue))
        defer { withExtendedLifetime(resources) {} }
        let url = try XCTUnwrap(Bundle.module.url(forResource: "primitive_clipped_gaussian", withExtension: "zst"))
        let output = OutputStream.toMemory()
        guard case .success = decompress(input: InputStream(data: try Data(contentsOf: url)),
                                        output: output, algorithm: .zstd) else {
            return XCTFail("Invalid complete clipped Primitive Color reference")
        }
        let reference = try XCTUnwrap(output.property(forKey: .dataWrittenToMemoryStreamKey) as? Data)
        let triangleURL = try XCTUnwrap(Bundle.module.url(forResource: "affine_clip_triangles", withExtension: "zst"))
        let triangleOutput = OutputStream.toMemory()
        guard case .success = decompress(input: InputStream(data: try Data(contentsOf: triangleURL)),
                                        output: triangleOutput, algorithm: .zstd) else {
            return XCTFail("Invalid original affine clip triangle reference")
        }
        let triangleData = try XCTUnwrap(triangleOutput.property(forKey: .dataWrittenToMemoryStreamKey) as? Data)
        let triangleWords = triangleData.withUnsafeBytes { data in
            (0..<(data.count / 4)).map { UInt32(littleEndian: data.loadUnaligned(
                fromByteOffset: $0 * 4, as: UInt32.self)) }
        }
        XCTAssertEqual(triangleWords.count, 1 + Int(triangleWords[0]) * 19)
        var triangles: [Int: (edges: [UInt32], vertices: [UInt32])] = [:]
        for row in 0..<Int(triangleWords[0]) {
            let start = 1 + row * 19
            triangles[Int(triangleWords[start])] = (Array(triangleWords[(start + 1)..<(start + 3)]),
                Array(triangleWords[(start + 3)..<(start + 19)]))
        }
        let selected = ProcessInfo.processInfo.environment["VUI_PRIMITIVE_CLIPPED_CASE_INDICES"].map {
            Set($0.split(separator: ",").compactMap { Int($0) })
        }
        if let selected { XCTAssertFalse(selected.isEmpty) }
        for recorded in [false, true] {
            var offset = 0
            for index in 0..<1024 {
                let header = reference.withUnsafeBytes { data in
                    (0..<6).map { UInt32(littleEndian: data.loadUnaligned(
                        fromByteOffset: offset + $0 * 4, as: UInt32.self)) }
                }
                offset += 24
                let expected = reference.subdata(in: offset..<(offset + Int(header[2])))
                offset += expected.count
                if selected?.contains(index) == false { continue }
                let local = index % 512
                let radius = [5.25, 7.0][local / 256]
                let density = [1.0, 1.25, 2.0, 4.0][local / 64 % 4]
                let affine = local / 32 % 2 != 0
                let source = index < 512 ? local / 16 % 2 : 0
                let form = index < 512 ? local / 8 % 2 : 2 + local / 8 % 4
                let clipped = [0, 1, 3, 5].contains(form)
                let linear = local / 4 % 2 != 0
                let bits = UInt32(local % 4)
                let width = Int(header[0]), height = Int(header[1]), divisor = Int(header[3])
                XCTAssertEqual(width, Int(64 * density))
                XCTAssertEqual(height, Int(48 * density))
                let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(queue.makeCommandBuffer()))
                commands.captureVertices = true
                commands.captureIndexedVertices = triangles[index] != nil
                let size = CGSize(width: width, height: height)
                let context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                    viewport: CGRect(origin: .zero, size: size), contentOffset: .zero,
                    contentScaleFactor: density, resolution: size, commandBuffer: commands))
                context.clear(with: .clear)
                var drawing = recorded ? context.recordingContext(size: CGSize(width: 64, height: 48)) : context
                func drawColor(_ child: inout GraphicsContext) {
                    if affine {
                        child.concatenate(CGAffineTransform(a: 1, b: 0.25, c: -0.125, d: 1, tx: -8, ty: 3))
                    }
                    if clipped {
                        child.clip(to: Path(CGRect(x: 8, y: 6, width: 48, height: 32)),
                                   style: .init(antialiased: false))
                    }
                    child.addFilter(.blur(radius: radius, options: .init(rawValue: bits)),
                                    options: linear ? .linearColor : [])
                    if source == 0 {
                        child.fill(Path(CGRect(x: 16, y: 12, width: 32, height: 24)),
                            with: .color(Color(.sRGB, red: 1, green: 0, blue: 0, opacity: 0.5)),
                            style: .init(antialiased: false))
                    } else {
                        child.drawLayer { paints in
                            paints.fill(Path(CGRect(x: 0, y: 0, width: 32, height: 48)),
                                with: .color(Color(.sRGB, red: 1, green: 0, blue: 0, opacity: 0.25)),
                                style: .init(antialiased: false))
                            paints.fill(Path(CGRect(x: 32, y: 0, width: 32, height: 48)),
                                with: .color(Color(.sRGB, red: 0, green: 0, blue: 1)),
                                style: .init(antialiased: false))
                        }
                    }
                }
                func receive(_ child: inout GraphicsContext) {
                    child.fill(Path(CGRect(x: 0, y: 0, width: 64, height: 48)),
                        with: .color(Color(.sRGB, red: 0.2, green: 0.9, blue: 0.5, opacity: 0.8)),
                        style: .init(antialiased: false))
                }
                switch form {
                case 0: drawColor(&drawing)
                case 1: drawing.drawLayer { drawColor(&$0) }
                case 2, 3:
                    drawing.clipToLayer(opacity: 0.65) { drawColor(&$0) }
                    receive(&drawing)
                default:
                    drawing.drawLayer { layer in
                        layer.clipToLayer(opacity: 0.65, options: .inverse) { drawColor(&$0) }
                        receive(&layer)
                    }
                }
                if recorded { drawing.recording!.moveContents().draw(in: context) }
                context.finish()
                let done = expectation(description: "clipped Image submission")
                commands.addCompletedHandler { _ in done.fulfill() }
                XCTAssertNoThrow(try commands.commit())
                wait(for: [done], timeout: 10)
                let updates = commands.encoders.flatMap(\.drawFragmentConstantUpdates).compactMap { $0 }
                let kernels = updates.indices.filter { updates[$0].count == 104 }
                let resamples = updates.indices.filter { updates[$0].count == 32 }
                XCTAssertEqual(kernels.count, 2, "Clipped Color case \(index), recorded \(recorded)")
                XCTAssertFalse(updates.contains { $0.count == 100 }, "Clipped Color case \(index) must use prepared tasks")
                XCTAssertEqual(resamples.count, divisor == 1 ? 0 : 2, "Clipped Color case \(index), recorded \(recorded)")
                if resamples.count == 2 {
                    for (operation, scale) in zip(resamples, [Float(divisor), 1 / Float(divisor)]) {
                        XCTAssertEqual(updates[operation].withUnsafeBytes { $0.loadUnaligned(as: Float.self) }, scale)
                    }
                }
                if let first = (resamples + kernels).sorted().first {
                    let encoder = try XCTUnwrap(commands.encoders.firstIndex {
                        $0.drawFragmentConstantUpdates.contains(updates[first])
                    })
                    let temporary = try XCTUnwrap(commands.descriptors[encoder].colorAttachments[0].renderTarget)
                    XCTAssertEqual(temporary.width, Int(header[4]))
                    XCTAssertEqual(temporary.height, Int(header[5]))
                }
                for (axis, operation) in kernels.enumerated() {
                    let options = updates[operation].withUnsafeBytes {
                        $0.loadUnaligned(fromByteOffset: 100, as: UInt32.self)
                    }
                    XCTAssertEqual(options & 8, axis == 1 && bits & 1 != 0 ? 8 : 0)
                }
                if let triangle = triangles[index] {
                    var received: [[UInt32]] = []
                    for encoder in commands.encoders {
                        for (draw, constants) in encoder.drawFragmentConstantUpdates.enumerated() {
                            guard let constants, [40, 44].contains(constants.count),
                                  encoder.indexedVertexDraws.indices.contains(draw) else { continue }
                            let matches = constants.withUnsafeBytes { bytes in
                                [bytes.loadUnaligned(as: UInt32.self),
                                 bytes.loadUnaligned(fromByteOffset: 4, as: UInt32.self)] == triangle.edges &&
                                bytes.loadUnaligned(fromByteOffset: 28, as: UInt32.self) == 2 &&
                                bytes.loadUnaligned(fromByteOffset: 32, as: UInt32.self) == 1
                            }
                            guard matches else { continue }
                            let vertices = encoder.indexedVertexDraws[draw]
                            let stride = vertices.count / 4
                            XCTAssertTrue(stride == 8 || stride == 10)
                            guard stride == 8 || stride == 10 else { continue }
                            let coordinate = stride == 10 ? 4 : 2
                            received.append((0..<4).flatMap { vertex in
                                let start = vertex * stride
                                return [vertices[start], vertices[start + 1],
                                        vertices[start + coordinate], vertices[start + coordinate + 1]]
                            })
                        }
                    }
                    XCTAssertEqual(received.count, 1, "Affine clip case \(index)")
                    if let received = received.first {
                        XCTAssertEqual(received, triangle.vertices, "Original affine clip vertices case \(index)")
                    }
                }
                let pixels = try readGraphicsRGBA8(context.backdrop, device: device, clampsRGBToAlpha: false)
                XCTAssertEqual(pixels.count, expected.count)
                XCTAssertLessThanOrEqual(zip(pixels, expected).map { abs(Int($0) - Int($1)) }.max() ?? 0, 2,
                    "Clipped Color case \(index), recorded \(recorded)")
                if let folder = ProcessInfo.processInfo.environment["VUI_PRIMITIVE_CLIPPED_CAPTURE_DIRECTORY"] {
                    let directory = URL(fileURLWithPath: folder)
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    let name = "\(disableHalf ? "float" : "half")-\(recorded ? "recorded" : "direct")-\(index)"
                    try Data(pixels).write(to: directory.appendingPathComponent(name + ".rgba"))
                    let report: [String: Any] = ["width": width, "height": height,
                        "payloadLengths": updates.map(\.count), "kernels": kernels,
                        "samplingConstants": (kernels + resamples).sorted().map { updates[$0].base64EncodedString() },
                        "targets": commands.descriptors.map { descriptor in
                            descriptor.colorAttachments.map { attachment in
                                [attachment.renderTarget?.width ?? 0, attachment.renderTarget?.height ?? 0]
                            }
                        }]
                    try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
                        .write(to: directory.appendingPathComponent(name + ".json"))
                }
            }
            XCTAssertEqual(offset, reference.count)
        }
    }
}
