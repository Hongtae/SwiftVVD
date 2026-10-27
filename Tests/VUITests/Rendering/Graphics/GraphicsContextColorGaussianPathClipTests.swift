import Foundation
import VVD
import XCTest
@testable import VUI

final class GraphicsContextColorGaussianPathClipTests: XCTestCase {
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

    func testCapturedPathsPreservePrimitiveColorGaussianReceiving() throws {
        try checkReducedPrimitiveClips(disableHalf: false)
    }

    private func checkReducedPrimitiveClips(disableHalf: Bool) throws {
        let device = disableHalf ? GraphicsDeviceContext(device: GraphicsDeviceFeatureMask(self.device.device,
            features: self.device.device.features.subtracting([.float16Arithmetic, .float16InputOutput]))) : self.device!
        let queue = try XCTUnwrap(device.renderQueue())
        let resources = try XCTUnwrap(RenderDeviceResources.sharedInstance(commandQueue: queue))
        defer { withExtendedLifetime(resources) {} }
        let url = try XCTUnwrap(Bundle.module.url(forResource: "color_gaussian_path_clip", withExtension: "zst"))
        let output = OutputStream.toMemory()
        guard case .success = decompress(input: InputStream(data: try Data(contentsOf: url)),
                                        output: output, algorithm: .zstd) else {
            return XCTFail("Invalid complete clipped Primitive Color reference")
        }
        let reference = try XCTUnwrap(output.property(forKey: .dataWrittenToMemoryStreamKey) as? Data)
        let selected = ProcessInfo.processInfo.environment["VUI_COLOR_GAUSSIAN_PATH_CASE_INDICES"].map {
            Set($0.split(separator: ",").compactMap { Int($0) })
        }
        if let selected { XCTAssertFalse(selected.isEmpty) }
        for recorded in [false, true] {
            var offset = 0
            for index in 0..<192 {
                let header = reference.withUnsafeBytes { data in
                    (0..<6).map { UInt32(littleEndian: data.loadUnaligned(
                        fromByteOffset: offset + $0 * 4, as: UInt32.self)) }
                }
                offset += 24
                let expected = reference.subdata(in: offset..<(offset + Int(header[2])))
                offset += expected.count
                if selected?.contains(index) == false { continue }
                let setting = index / 96
                let radius = [5.25, 7.0][setting]
                let density = [1.0, 1.25][setting]
                let affine = index / 48 % 2 != 0
                let route = index / 16 % 3
                let form = [0, 3, 5][route]
                let antialiased = index / 8 % 2 != 0
                let chain = index % 8
                let linear = false
                let bits: UInt32 = 0
                let width = Int(header[0]), height = Int(header[1]), divisor = Int(header[3])
                XCTAssertEqual(width, Int(64 * density))
                XCTAssertEqual(height, Int(48 * density))
                let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(queue.makeCommandBuffer()))
                commands.captureVertices = true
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
                    var path = Path()
                    path.move(to: CGPoint(x: 4, y: 3))
                    path.addLine(to: CGPoint(x: 21, y: 9))
                    path.addLine(to: CGPoint(x: 10, y: 20))
                    path.closeSubpath()
                    let rectangle = Path(CGRect(x: 8, y: 6, width: 48, height: 32))
                    let clips: [(Path, Bool)]
                    switch chain {
                    case 0: clips = []
                    case 1: clips = [(rectangle, false)]
                    case 2: clips = [(path, false)]
                    case 3: clips = [(path, true)]
                    case 4: clips = [(path, false), (rectangle, false)]
                    case 5: clips = [(rectangle, false), (path, false)]
                    case 6: clips = [(path, true), (rectangle, false)]
                    default: clips = [(rectangle, false), (path, true)]
                    }
                    for (clip, inverse) in clips {
                        child.clip(to: clip, style: .init(antialiased: antialiased),
                                   options: inverse ? .inverse : [])
                    }
                    child.addFilter(.blur(radius: radius, options: .init(rawValue: bits)),
                                    options: linear ? .linearColor : [])
                    child.fill(Path(CGRect(x: 16, y: 12, width: 32, height: 24)),
                        with: .color(Color(.sRGB, red: 1, green: 0, blue: 0, opacity: 0.5)),
                        style: .init(antialiased: false))
                }
                func receive(_ child: inout GraphicsContext) {
                    child.fill(Path(CGRect(x: 0, y: 0, width: 64, height: 48)),
                        with: .color(Color(.sRGB, red: 0.2, green: 0.9, blue: 0.5, opacity: 0.8)),
                        style: .init(antialiased: false))
                }
                switch form {
                case 0: drawColor(&drawing)
                case 3:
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
                for operation in kernels {
                    let bounds = updates[operation].withUnsafeBytes { data in
                        (0..<4).map { data.loadUnaligned(fromByteOffset: 72 + $0 * 4, as: Float.self) }
                    }
                    XCTAssertEqual(bounds[2] - bounds[0] + 1, Float(header[4]))
                    XCTAssertEqual(bounds[3] - bounds[1] + 1, Float(header[5]))
                }
                for (axis, operation) in kernels.enumerated() {
                    let options = updates[operation].withUnsafeBytes {
                        $0.loadUnaligned(fromByteOffset: 100, as: UInt32.self)
                    }
                    XCTAssertEqual(options & 8, axis == 1 && bits & 1 != 0 ? 8 : 0)
                }
                let pixels = try readGraphicsRGBA8(context.backdrop, device: device, clampsRGBToAlpha: false)
                XCTAssertEqual(pixels.count, expected.count)
                XCTAssertLessThanOrEqual(zip(pixels, expected).map { abs(Int($0) - Int($1)) }.max() ?? 0, 2,
                    "Clipped Color case \(index), recorded \(recorded)")
                if let folder = ProcessInfo.processInfo.environment["VUI_COLOR_GAUSSIAN_PATH_CAPTURE_DIRECTORY"] {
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
