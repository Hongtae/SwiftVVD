import Foundation
import VVD
import XCTest
@testable import VUI

final class GraphicsContextImageGaussianSharedItemsTests: XCTestCase {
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

    func testSharedClipListsPreserveImageItemReceiving() throws {
        try checkReducedImageClips(disableHalf: false)
    }

    private func checkReducedImageClips(disableHalf: Bool) throws {
        let device = disableHalf ? GraphicsDeviceContext(device: GraphicsDeviceFeatureMask(self.device.device,
            features: self.device.device.features.subtracting([.float16Arithmetic, .float16InputOutput]))) : self.device!
        let queue = try XCTUnwrap(device.renderQueue())
        let resources = try XCTUnwrap(RenderDeviceResources.sharedInstance(commandQueue: queue))
        defer { withExtendedLifetime(resources) {} }
        let bytes = (0..<8).flatMap { index -> [UInt8] in
            let channels = [32 + (index % 4) * 60, 24 + (index / 4) * 128,
                            224 - (index % 4) * 32 - (index / 4) * 64]
            let alpha = [0, 1, 17, 64, 127, 192, 254, 255][index]
            return channels.map { UInt8(($0 * alpha + 127) / 255) } + [UInt8(alpha)]
        }
        let texture = try XCTUnwrap(VVD.Image(width: 4, height: 2, pixelFormat: .rgba8,
            data: Data(bytes)).makeTexture(commandQueue: queue))
        let image = VUI.Image(decorative: texture, scale: 1, orientation: .up)
        let url = try XCTUnwrap(Bundle.module.url(forResource: "image_gaussian_shared_items", withExtension: "zst"))
        let output = OutputStream.toMemory()
        guard case .success = decompress(input: InputStream(data: try Data(contentsOf: url)),
                                        output: output, algorithm: .zstd) else {
            return XCTFail("Invalid complete clipped Image reference")
        }
        let reference = try XCTUnwrap(output.property(forKey: .dataWrittenToMemoryStreamKey) as? Data)
        let selected = ProcessInfo.processInfo.environment["VUI_IMAGE_SHARED_ITEMS_CASE_INDICES"].map {
            Set($0.split(separator: ",").compactMap { Int($0) })
        }
        if let selected { XCTAssertFalse(selected.isEmpty) }
        for recorded in [false, true] {
            var offset = 0
            for index in 0..<96 {
                let header = reference.withUnsafeBytes { data in
                    (0..<6).map { UInt32(littleEndian: data.loadUnaligned(
                        fromByteOffset: offset + $0 * 4, as: UInt32.self)) }
                }
                offset += 24
                let expected = reference.subdata(in: offset..<(offset + Int(header[2])))
                offset += expected.count
                if selected?.contains(index) == false { continue }
                let radius = [5.25, 7.0][index / 48]
                let density = [1.0, 1.25][index / 48]
                let antialiased = index / 8 % 2 != 0
                let form = index / 16 % 3
                let chain = index % 8
                let bits: UInt32 = 0
                let width = Int(header[0]), height = Int(header[1]), divisor = Int(header[3])
                XCTAssertEqual(width, Int(32 * density))
                XCTAssertEqual(height, width)
                let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(queue.makeCommandBuffer()))
                commands.captureVertices = true
                let size = CGSize(width: width, height: height)
                let context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
                    viewport: CGRect(origin: .zero, size: size), contentOffset: .zero,
                    contentScaleFactor: density, resolution: size, commandBuffer: commands))
                context.clear(with: .clear)
                var drawing = recorded ? context.recordingContext(size: CGSize(width: 32, height: 32)) : context
                drawing.fill(Path(CGRect(x: 0, y: 0, width: 32, height: 32)),
                    with: .color(Color(.sRGB, red: 0.15, green: 0.4, blue: 0.7, opacity: 0.8)),
                    style: .init(antialiased: false))
                drawing.translateBy(x: 0.5, y: 0.25)
                drawing.opacity = 0.73
                func drawImage(_ drawing: inout GraphicsContext) {
                    drawing.concatenate(CGAffineTransform(a: 0.9, b: 0.125, c: -0.15, d: 0.8, tx: 4, ty: 2))
                    func prepare(_ drawing: inout GraphicsContext) {
                        var first = Path()
                        first.move(to: CGPoint(x: 4, y: 3))
                        first.addLine(to: CGPoint(x: 21, y: 9))
                        first.addLine(to: CGPoint(x: 10, y: 20))
                        first.closeSubpath()
                        var second = Path()
                        second.move(to: CGPoint(x: 5, y: 8))
                        second.addLine(to: CGPoint(x: 23, y: 5))
                        second.addLine(to: CGPoint(x: 17, y: 23))
                        second.closeSubpath()
                        let clips: [(Path, Bool)]
                        switch chain % 4 {
                        case 0: clips = [(first, false), (second, false)]
                        case 1: clips = [(first, false), (second, true)]
                        case 2: clips = [(first, false), (first, false)]
                        default: clips = [(first, false), (first, true)]
                        }
                        for (clip, inverse) in clips {
                            drawing.clip(to: clip, style: .init(antialiased: antialiased),
                                         options: inverse ? .inverse : [])
                        }
                        drawing.opacity = 0.61
                        drawing.addFilter(.blur(radius: radius, options: .init(rawValue: bits)),
                                          options: [])
                    }
                    func paint(_ drawing: inout GraphicsContext, pass: Int) {
                        drawing.draw(drawing.resolve(image),
                            in: CGRect(x: 6.25, y: 5.75, width: 18.5, height: 15.25),
                            style: .init(antialiased: antialiased))
                    }
                    if chain < 4 {
                        prepare(&drawing)
                        paint(&drawing, pass: 0)
                        paint(&drawing, pass: 1)
                    } else {
                        for pass in 0..<2 {
                            var independent = drawing
                            prepare(&independent)
                            paint(&independent, pass: pass)
                        }
                    }
                }
                func receive(_ child: inout GraphicsContext) {
                    child.fill(Path(roundedRect: CGRect(x: 2.25, y: 3.5, width: 27.5, height: 24.25),
                                    cornerRadius: 4.5),
                        with: .color(Color(.sRGB, red: 0.2, green: 0.9, blue: 0.5, opacity: 0.8)),
                        style: .init(antialiased: false))
                }
                if form == 0 {
                    drawImage(&drawing)
                } else {
                    drawing.clipToLayer(opacity: 0.65, options: form == 2 ? .inverse : []) { drawImage(&$0) }
                    receive(&drawing)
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
                XCTAssertEqual(kernels.count, 4, "Clipped case \(index), recorded \(recorded)")
                XCTAssertFalse(updates.contains { $0.count == 100 }, "Clipped case \(index) must use prepared tasks")
                XCTAssertEqual(resamples.count, divisor == 1 ? 0 : 2, "Clipped case \(index), recorded \(recorded)")
                if resamples.count == 2 {
                    for (operation, scale) in zip(resamples, [Float(divisor), 1 / Float(divisor)]) {
                        XCTAssertEqual(updates[operation].withUnsafeBytes { $0.loadUnaligned(as: Float.self) }, scale)
                    }
                }
                for operation in kernels {
                    let bounds = updates[operation].withUnsafeBytes { data in
                        (0..<4).map { data.loadUnaligned(fromByteOffset: 72 + $0 * 4, as: Float.self) }
                    }
                    // Independent tasks can share a larger atlas texture.
                    // The sampler bounds retain each task's complete region.
                    XCTAssertEqual(bounds[2] - bounds[0] + 1, Float(header[4]))
                    XCTAssertEqual(bounds[3] - bounds[1] + 1, Float(header[5]))
                }
                for (axis, operation) in kernels.enumerated() {
                    let options = updates[operation].withUnsafeBytes {
                        $0.loadUnaligned(fromByteOffset: 100, as: UInt32.self)
                    }
                    XCTAssertEqual(options & 8, axis % 2 == 1 && bits & 1 != 0 ? 8 : 0)
                }
                let pixels = try readGraphicsRGBA8(context.backdrop, device: device, clampsRGBToAlpha: false)
                XCTAssertEqual(pixels.count, expected.count)
                XCTAssertLessThanOrEqual(zip(pixels, expected).map { abs(Int($0) - Int($1)) }.max() ?? 0, 2,
                    "Clipped case \(index), recorded \(recorded)")
                if let folder = ProcessInfo.processInfo.environment["VUI_IMAGE_SHARED_ITEMS_CAPTURE_DIRECTORY"] {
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
