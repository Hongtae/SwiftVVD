import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif
import VVD
import XCTest
@testable import VUI

final class GraphicsContextScalarFilterOutputTests: XCTestCase {
    private enum Output {
        case pixels([UInt8])
        case deferred
    }

    private var retainedDeviceResources: AnyObject?
    private let amounts: [Double] = [
        -.infinity, -.greatestFiniteMagnitude, -Double(Float.greatestFiniteMagnitude),
        -65520, -65504, -2, -1, -0.0, 0, .leastNonzeroMagnitude, 0.25, 0.5,
        Double(1).nextDown, 1, Double(1).nextUp, Double(Float(1).nextUp), 2,
        65504, 65520, Double(Float.greatestFiniteMagnitude), .greatestFiniteMagnitude,
        .infinity, .nan, Double(Float.leastNonzeroMagnitude)
    ]

    private func filter(_ kind: Int, amount: Double) -> GraphicsContext.Filter {
        switch kind {
        case 0: return .brightness(amount)
        case 1: return .contrast(amount)
        case 2: return .colorInvert(amount)
        case 3: return .grayscale(amount)
        case 4: return .saturation(amount)
        default: preconditionFailure("Unknown scalar filter")
        }
    }

    private func draw(_ context: inout GraphicsContext, scene: Int) {
        let kind = scene / (amounts.count * 8)
        let amount = amounts[(scene / 8) % amounts.count]
        let layer = scene & 1 != 0
        let linearFilter = scene & 2 != 0
        let linearPaint = scene & 4 != 0
        context.addFilter(filter(kind, amount: amount),
                          options: linearFilter ? .linearColor : [])
        let paint = { (context: inout GraphicsContext) in
            let colors: [(Double, Double, Double, Double)] = [
                (0, 0, 0, 1), (1, 1, 1, 1), (0.25, 0.5, 0.75, 1), (0.5, 0.5, 0.5, 1),
                (1, 0, 0, 1), (0, 1, 0, 1), (0, 0, 1, 1), (0.25, 0.5, 0.75, 0.5),
                (1, 0, 0, 0.25), (0, 1, 0, 0.25), (0, 0, 1, 0.25), (0.5, 0.5, 0.5, 0)]
            for (cell, color) in colors.enumerated() {
                let rectangle = CGRect(x: (cell % 4) * 8, y: (cell / 4) * 8, width: 8, height: 8)
                context.fill(Path(rectangle), with: .color(Color(linearPaint ? .sRGBLinear : .sRGB,
                    red: color.0, green: color.1, blue: color.2, opacity: color.3)),
                    style: FillStyle(antialiased: false))
            }
        }
        if layer { context.drawLayer(content: paint) } else { paint(&context) }
    }

    private func render(_ scene: Int, scale: CGFloat, recorded: Bool,
                        device: GraphicsDeviceContext) throws -> Output {
        let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
        let size = CGSize(width: 32, height: 24)
        let resolution = CGSize(width: size.width * scale, height: size.height * scale)
        var context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
            viewport: CGRect(origin: .zero, size: resolution), contentOffset: .zero,
            contentScaleFactor: scale, resolution: resolution, commandBuffer: commands))
        retainedDeviceResources = context.deviceResources
        context.clear(with: .clear)
        if recorded {
            var recorder = context.recordingContext(size: size)
            draw(&recorder, scene: scene)
            recorder.recording!.moveContents().draw(in: context)
        } else {
            draw(&context, scene: scene)
        }
        context.finish()
        let done = expectation(description: "scalar filter output readback")
        commands.addCompletedHandler { _ in done.fulfill() }
        XCTAssertNoThrow(try commands.commit())
        wait(for: [done], timeout: 10)
        let isFloat = context.backdrop.pixelFormat == .rgba16Float
        XCTAssertTrue(isFloat || context.backdrop.pixelFormat == .rgba8Unorm)
        let staging = try XCTUnwrap(device.makeCPUAccessible(texture: context.backdrop))
        let contents = try XCTUnwrap(staging.contents())
        let width = context.backdrop.width
        let height = context.backdrop.height
        let bytesPerPixel = isFloat ? 8 : 4
        let data = Data(bytes: contents, count: width * height * bytesPerPixel)
        if let directory = ProcessInfo.processInfo.environment["VUI_SCALAR_RAW_CAPTURE_DIRECTORY"] {
            let key = "scene-\(scene)-scale-\(scale)-recorded-\(recorded)-\(isFloat ? 16 : 8)"
            try data.write(to: URL(fileURLWithPath: directory).appendingPathComponent(key + ".bin"))
            if ProcessInfo.processInfo.environment["VUI_SCALAR_EXPORT_RAW_ONLY"] == "1" {
                let metadata: [String: Any] = ["width": width, "height": height,
                    "bitsPerComponent": isFloat ? 16 : 8, "bytesPerRow": width * bytesPerPixel]
                try JSONSerialization.data(withJSONObject: metadata, options: [.sortedKeys])
                    .write(to: URL(fileURLWithPath: directory).appendingPathComponent(key + ".json"))
                return .deferred
            }
        }
        XCTAssertNotEqual(ProcessInfo.processInfo.environment["VUI_SCALAR_EXPORT_RAW_ONLY"], "1",
                          "Deferred comparison requires complete raw captures")
        var pixels: [UInt8]
        #if canImport(CoreGraphics)
        // Reproduce the reference's CGImage-to-bitmap conversion. Extended
        // floating colors cannot use an rgba8Unorm store as this conversion.
        let provider = try XCTUnwrap(CGDataProvider(data: data as CFData))
        var info = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
        if isFloat { info.formUnion([.floatComponents, .byteOrder16Little]) }
        let image = try XCTUnwrap(CGImage(width: width, height: height,
            bitsPerComponent: isFloat ? 16 : 8, bitsPerPixel: bytesPerPixel * 8,
            bytesPerRow: width * bytesPerPixel,
            space: try XCTUnwrap(CGColorSpace(name: isFloat
                ? CGColorSpace.extendedSRGB : CGColorSpace.sRGB)),
            bitmapInfo: info, provider: provider,
            decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        pixels = [UInt8](repeating: 0, count: width * height * 4)
        try pixels.withUnsafeMutableBytes { bytes in
            let bitmap = try XCTUnwrap(CGContext(data: bytes.baseAddress,
                width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue |
                    CGBitmapInfo.byteOrder32Big.rawValue))
            bitmap.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        #else
        throw XCTSkip("Original scalar bitmap controls require CoreGraphics conversion.")
        #endif
        if let directory = ProcessInfo.processInfo.environment["VUI_SCALAR_FILTER_CAPTURE_DIRECTORY"] {
            try Data(pixels).write(to: URL(fileURLWithPath: directory).appendingPathComponent(
                "scene-\(scene)-scale-\(scale)-recorded-\(recorded).rgba"))
        }
        return .pixels(pixels)
    }

    func testSaturationCompleteMaterializedMatrices() throws {
        let references = [
            "zjLOMs4yAAC5Obk5uTkAAJ8snyyfLAAAAAAAAAAAADwAAAAAAAAAAA==",
            "zjLOMs4yAAC5Obk5uTkAAJ8snyyfLAAAAAAAAAAAADwAAAAAAAAAAA==",
            "zjLOMs4yAAC5Obk5uTkAAJ8snyyfLAAAAAAAAAAAADwAAAAAAAAAAA==",
            "zjLOMs4yAAC5Obk5uTkAAJ8snyyfLAAAAAAAAAAAADwAAAAAAAAAAA==",
            "zjLOMs4yAAC5Obk5uTkAAJ8snyyfLAAAAAAAAAAAADwAAAAAAAAAAA==",
            "zjLOMs4yAAC5Obk5uTkAAJ8snyyfLAAAAAAAAAAAADwAAAAAAAAAAA==",
            "zjLOMs4yAAC5Obk5uTkAAJ8snyyfLAAAAAAAAAAAADwAAAAAAAAAAA==",
            "zjLOMs4yAAC5Obk5uTkAAJ8snyyfLAAAAAAAAAAAADwAAAAAAAAAAA==",
            "zjLOMs4yAAC5Obk5uTkAAJ8snyyfLAAAAAAAAAAAADwAAAAAAAAAAA==",
            "zjLOMs4yAAC5Obk5uTkAAJ8snyyfLAAAAAAAAAAAADwAAAAAAAAAAA==",
            "jTYaMRoxAABLOEs6SzgAAO4q7ireNAAAAAAAAAAAADwAAAAAAAAAAA==",
            "2jjOLs4uAAC5Ndw6uTUAAJ8onyhKOAAAAAAAAAAAADwAAAAAAAAAAA==",
            "ADwAAAAAAAAAAAA8AAAAAAAAAAAAPAAAAAAAAAAAADwAAAAAAAAAAA==",
            "ADwAAAAAAAAAAAA8AAAAAAAAAAAAPAAAAAAAAAAAADwAAAAAAAAAAA==",
            "ADwAAAAAAAAAAAA8AAAAAAAAAAAAPAAAAAAAAAAAADwAAAAAAAAAAA==",
            "ADwAgACAAAABgAA8AYAAAACAAIAAPAAAAAAAAAAAADwAAAAAAAAAAA==",
            "Jj/Oss6yAAC5uSQ9ubkAAJ+sn6y2PwAAAAAAAAAAADwAAAAAAAAAAA==",
            "THrN8s3yAAC4+Y50uPkAAJ7snuxrewAAAAAAAAAAADwAAAAAAAAAAA==",
            "THrN8s3yAAC4+Y50uPkAAJ/sn+xsewAAAAAAAAAAADwAAAAAAAAAAA==",
            "AHwA/AD8AAAA/AB8APwAAAD8APwAfAAAAAAAAAAAADwAAAAAAAAAAA==",
            "AHwA/AD8AAAA/AB8APwAAAD8APwAfAAAAAAAAAAAADwAAAAAAAAAAA==",
            "AHwA/AD8AAAA/AB8APwAAAD8APwAfAAAAAAAAAAAADwAAAAAAAAAAA==",
            "AH4AfgB+AAAAfgB+AH4AAAD+AP4AfgAAAAAAAAAAADwAAAAAAAAAAA==",
            "zjLOMs4yAAC5Obk5uTkAAJ8snyyfLAAAAAAAAAAAADwAAAAAAAAAAA==",
        ]
        for (index, amount) in amounts.enumerated() {
            let matrix = RBColorStyle.Saturation(amount: Float(amount)).colorMatrix(options: [])
            let values = [matrix.r1, matrix.g1, matrix.b1, matrix.a1,
                          matrix.r2, matrix.g2, matrix.b2, matrix.a2,
                          matrix.r3, matrix.g3, matrix.b3, matrix.a3,
                          matrix.r4, matrix.g4, matrix.b4, matrix.a4,
                          matrix.r5, matrix.g5, matrix.b5, matrix.a5]
            var bytes = Data()
            for value in values {
                var half = Float16(value)
                withUnsafeBytes(of: &half) { bytes.append(contentsOf: $0) }
            }
            XCTAssertEqual(bytes, try XCTUnwrap(Data(base64Encoded: references[index])),
                           "saturation matrix input=\(index)")
        }
    }

    func testGrayscaleCompleteMaterializedMatrices() throws {
        let references = [
            "AH4A/AD8AAAA/AB+APwAAAD8APwAfgAAAAAAAAAAAH4AfgB+AH4AAA==",
            "AH4A/AD8AAAA/AB+APwAAAD8APwAfgAAAAAAAAAAAH4AfgB+AH4AAA==",
            "AHwA/AD8AAAA/AB8APwAAAD8APwAfAAAAAAAAAAAAAAAgACAAIAAAA==",
            "THrN8s3yAAC4+Y50uPkAAJ/sn+xsewAAAAAAAAAAADwAgACAAIAAAA==",
            "THrN8s3yAAC4+Y50uPkAAJ7snuxrewAAAAAAAAAAADwAgACAAIAAAA==",
            "JkHOts62AAC5vUc+ub0AAJ+wn7C2QQAAAAAAAAAAADwAgACAAIAAAA==",
            "Jj/Oss6yAAC5uSQ9ubkAAJ+sn6y2PwAAAAAAAAAAADwAgACAAIAAAA==",
            "ADwAgACAAAAAgAA8AIAAAACAAIAAPAAAAAAAAAAAADwAgACAAIAAAA==",
            "ADwAAAAAAAAAAAA8AAAAAAAAAAAAPAAAAAAAAAAAADwAAAAAAAAAAA==",
            "ADwAAAAAAAAAAAA8AAAAAAAAAAAAPAAAAAAAAAAAADwAAAAAAAAAAA==",
            "bTrOKs4qAAC5MW47uTEAAJ8knyQlOgAAAAAAAAAAADwAAAAAAAAAAA==",
            "2jjOLs4uAAC5Ndw6uTUAAJ8onyhKOAAAAAAAAAAAADwAAAAAAAAAAA==",
            "zjLOMs4yAAC5Obk5uTkAAJ8snyyfLAAAAAAAAAAAADwAAAAAAAAAAA==",
            "zjLOMs4yAAC5Obk5uTkAAJ8snyyfLAAAAAAAAAAAADwAAAAAAAAAAA==",
            "zjLOMs4yAAC5Obk5uTkAAJ8snyyfLAAAAAAAAAAAADwAAAAAAAAAAA==",
            "zjLOMs4yAAC5Obk5uTkAAJ8snyyfLAAAAAAAAAAAADwAAAAAAAAAAA==",
            "mbjONs42AAC5PeM2uT0AAJ8wnzDYugAAAAAAAAAAADwAAAAAAAAAAA==",
            "TPrNcs1yAAC4eY70uHkAAJ5snmxr+wAAAAAAAAAAADwAAAAAAAAAAA==",
            "TPrNcs1yAAC4eY70uHkAAJ9sn2xs+wAAAAAAAAAAADwAAAAAAAAAAA==",
            "APwAfAB8AAAAfAD8AHwAAAB8AHwA/AAAAAAAAAAAAAAAAAAAAAAAAA==",
            "AH4AfAB8AAAAfAB+AHwAAAB8AHwAfgAAAAAAAAAAAH4AfgB+AH4AAA==",
            "AH4AfAB8AAAAfAB+AHwAAAB8AHwAfgAAAAAAAAAAAH4AfgB+AH4AAA==",
            "AH4AfgB+AAAAfgB+AH4AAAB+AH4AfgAAAAAAAAAAAH4AfgB+AH4AAA==",
            "ADwAAAAAAAAAAAA8AAAAAAAAAAAAPAAAAAAAAAAAADwAAAAAAAAAAA==",
        ]
        for (index, amount) in amounts.enumerated() {
            guard case let .colorMatrix(matrix) = GraphicsContext.Filter.grayscale(amount).style else {
                XCTFail("Missing grayscale matrix")
                continue
            }
            let values = [matrix.r1, matrix.g1, matrix.b1, matrix.a1,
                          matrix.r2, matrix.g2, matrix.b2, matrix.a2,
                          matrix.r3, matrix.g3, matrix.b3, matrix.a3,
                          matrix.r4, matrix.g4, matrix.b4, matrix.a4,
                          matrix.r5, matrix.g5, matrix.b5, matrix.a5]
            var bytes = Data()
            for value in values {
                var half = Float16(value)
                withUnsafeBytes(of: &half) { bytes.append(contentsOf: $0) }
            }
            XCTAssertEqual(bytes, try XCTUnwrap(Data(base64Encoded: references[index])),
                           "grayscale matrix input=\(index)")
        }
    }

    @MainActor
    func testOriginalScalarFilterOutputs() async throws {
        // This complete output guard also covers unresolved paint and layer
        // consumers. Keep its original references and two-unit bound while
        // correcting those consumers independently of matrix construction.
        try await withGraphicsTestDeviceContext { device in
            defer { retainedDeviceResources = nil }
            var deferredRows = 0
            for scene in 0..<960 {
                for scale: CGFloat in [1, 2] {
                    let ordinal = scene * 2 + (scale == 1 ? 0 : 1)
                    let compressed = try XCTUnwrap(Data(base64Encoded:
                        Self.references[Self.referenceIndices[ordinal]]))
                    let stream = OutputStream.toMemory()
                    guard case .success = decompress(input: InputStream(data: compressed),
                                                     output: stream, algorithm: .zstd) else {
                        XCTFail("Invalid scalar filter reference")
                        return
                    }
                    let native = Array(try XCTUnwrap(stream.property(
                        forKey: .dataWrittenToMemoryStreamKey) as? Data))
                    XCTAssertEqual(native.count, Int(32 * scale) * Int(24 * scale) * 4)
                    let immediate = try render(scene, scale: scale, recorded: false, device: device)
                    let replayed = try render(scene, scale: scale, recorded: true, device: device)
                    switch (immediate, replayed) {
                    case let (.pixels(immediate), .pixels(replayed)):
                        XCTAssertEqual(immediate.count, native.count)
                        XCTAssertEqual(replayed.count, native.count)
                        let maximum = zip(immediate, native).map { abs(Int($0) - Int($1)) }.max() ?? 0
                        XCTAssertLessThanOrEqual(maximum, 2,
                            "scalar filter scene=\(scene) scale=\(scale)")
                        XCTAssertEqual(immediate, replayed,
                            "scalar filter replay scene=\(scene) scale=\(scale)")
                    case (.deferred, .deferred):
                        deferredRows += 2
                    default:
                        XCTFail("Scalar replay must use the same comparison path")
                    }
                }
            }
            if deferredRows != 0 {
                XCTAssertEqual(deferredRows, 3840)
                print("SCALAR_NORMALIZATION_DEFERRED rows=\(deferredRows)")
            }
        }
    }
    private static let referenceIndices = [
        0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1,
        0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1,
        0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1,
        0, 1, 0, 1, 0, 1, 0, 1, 2, 3, 2, 3, 2, 3, 2, 3, 2, 3, 2, 3, 2, 3, 2, 3,
        4, 5, 4, 5, 4, 5, 4, 5, 4, 5, 4, 5, 4, 5, 4, 5, 6, 7, 6, 7, 6, 7, 6, 7,
        8, 9, 8, 9, 8, 9, 8, 9, 6, 7, 6, 7, 6, 7, 6, 7, 8, 9, 8, 9, 8, 9, 8, 9,
        6, 7, 6, 7, 6, 7, 6, 7, 8, 9, 8, 9, 8, 9, 8, 9, 10, 11, 10, 11, 12, 13, 12, 13,
        14, 15, 14, 15, 16, 17, 16, 17, 18, 19, 18, 19, 20, 21, 20, 21, 22, 23, 22, 23, 24, 25, 24, 25,
        26, 27, 26, 27, 26, 27, 26, 27, 26, 27, 26, 27, 26, 27, 26, 27, 26, 27, 26, 27, 26, 27, 26, 27,
        26, 27, 26, 27, 26, 27, 26, 27, 26, 27, 26, 27, 26, 27, 26, 27, 26, 27, 26, 27, 26, 27, 26, 27,
        26, 27, 26, 27, 26, 27, 26, 27, 26, 27, 26, 27, 26, 27, 26, 27, 26, 27, 26, 27, 26, 27, 26, 27,
        26, 27, 26, 27, 26, 27, 26, 27, 28, 29, 28, 29, 28, 29, 28, 29, 28, 29, 28, 29, 28, 29, 28, 29,
        28, 29, 28, 29, 0, 1, 0, 1, 28, 29, 28, 29, 0, 1, 0, 1, 28, 29, 28, 29, 0, 1, 0, 1,
        28, 29, 28, 29, 0, 1, 0, 1, 28, 29, 28, 29, 0, 1, 0, 1, 28, 29, 28, 29, 0, 1, 0, 1,
        28, 29, 28, 29, 0, 1, 0, 1, 28, 29, 28, 29, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1,
        0, 1, 0, 1, 0, 1, 0, 1, 6, 7, 6, 7, 6, 7, 6, 7, 8, 9, 8, 9, 30, 31, 30, 31,
        0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1,
        0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1,
        0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 32, 33, 32, 33, 34, 35, 34, 35,
        36, 37, 36, 37, 32, 33, 32, 33, 38, 39, 38, 39, 40, 41, 40, 41, 42, 43, 42, 43, 44, 45, 44, 45,
        46, 47, 46, 47, 48, 49, 48, 49, 50, 51, 50, 51, 52, 53, 52, 53, 54, 55, 54, 55, 56, 57, 56, 57,
        54, 55, 54, 55, 56, 57, 56, 57, 54, 55, 54, 55, 56, 57, 56, 57, 54, 55, 54, 55, 56, 57, 56, 57,
        54, 55, 54, 55, 56, 57, 56, 57, 54, 55, 54, 55, 56, 57, 56, 57, 58, 59, 58, 59, 60, 61, 60, 61,
        62, 63, 62, 63, 64, 65, 64, 65, 66, 67, 66, 67, 68, 69, 68, 69, 70, 71, 70, 71, 72, 73, 72, 73,
        6, 7, 6, 7, 6, 7, 6, 7, 8, 9, 8, 9, 8, 9, 8, 9, 6, 7, 6, 7, 6, 7, 6, 7,
        8, 9, 8, 9, 8, 9, 8, 9, 6, 7, 6, 7, 6, 7, 6, 7, 8, 9, 8, 9, 8, 9, 8, 9,
        6, 7, 6, 7, 6, 7, 6, 7, 8, 9, 8, 9, 30, 31, 30, 31, 74, 75, 74, 75, 76, 77, 76, 77,
        78, 79, 78, 79, 80, 81, 80, 81, 82, 83, 82, 83, 82, 83, 82, 83, 84, 85, 84, 85, 82, 83, 82, 83,
        84, 85, 84, 85, 0, 1, 0, 1, 84, 85, 84, 85, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1,
        0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1,
        0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1,
        0, 1, 0, 1, 0, 1, 0, 1, 54, 55, 54, 55, 56, 57, 56, 57, 54, 55, 54, 55, 56, 57, 56, 57,
        0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1,
        0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1,
        0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 84, 85, 84, 85, 0, 1, 0, 1,
        84, 85, 84, 85, 0, 1, 0, 1, 74, 75, 74, 75, 86, 87, 86, 87, 88, 89, 88, 89, 80, 81, 80, 81,
        90, 91, 90, 91, 92, 93, 92, 93, 94, 95, 94, 95, 96, 97, 96, 97, 6, 7, 6, 7, 6, 7, 6, 7,
        8, 9, 8, 9, 8, 9, 8, 9, 6, 7, 6, 7, 6, 7, 6, 7, 8, 9, 8, 9, 8, 9, 8, 9,
        6, 7, 6, 7, 6, 7, 6, 7, 8, 9, 8, 9, 8, 9, 8, 9, 66, 67, 66, 67, 68, 69, 68, 69,
        70, 71, 70, 71, 72, 73, 72, 73, 54, 55, 54, 55, 56, 57, 56, 57, 54, 55, 54, 55, 56, 57, 56, 57,
        46, 47, 46, 47, 48, 49, 48, 49, 50, 51, 50, 51, 52, 53, 52, 53, 46, 47, 46, 47, 48, 49, 48, 49,
        50, 51, 50, 51, 52, 53, 52, 53, 46, 47, 46, 47, 48, 49, 48, 49, 50, 51, 50, 51, 52, 53, 52, 53,
        46, 47, 46, 47, 48, 49, 48, 49, 50, 51, 50, 51, 52, 53, 52, 53, 98, 99, 98, 99, 100, 101, 100, 101,
        102, 103, 102, 103, 104, 105, 104, 105, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1,
        0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1,
        0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1,
        0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1,
        0, 1, 0, 1, 0, 1, 0, 1, 6, 7, 6, 7, 6, 7, 6, 7, 8, 9, 8, 9, 30, 31, 30, 31,
        106, 107, 106, 107, 106, 107, 106, 107, 106, 107, 106, 107, 106, 107, 106, 107, 106, 107, 106, 107, 106, 107, 106, 107,
        106, 107, 106, 107, 106, 107, 106, 107, 106, 107, 106, 107, 106, 107, 106, 107, 106, 107, 106, 107, 106, 107, 106, 107,
        108, 109, 108, 109, 108, 109, 108, 109, 110, 111, 110, 111, 108, 109, 108, 109, 112, 113, 112, 113, 114, 115, 114, 115,
        116, 117, 116, 117, 112, 113, 112, 113, 118, 119, 118, 119, 120, 121, 120, 121, 122, 123, 122, 123, 124, 125, 124, 125,
        126, 127, 126, 127, 128, 129, 128, 129, 130, 131, 130, 131, 132, 133, 132, 133, 6, 7, 6, 7, 6, 7, 6, 7,
        8, 9, 8, 9, 8, 9, 8, 9, 6, 7, 6, 7, 6, 7, 6, 7, 8, 9, 8, 9, 8, 9, 8, 9,
        6, 7, 6, 7, 6, 7, 6, 7, 8, 9, 8, 9, 8, 9, 8, 9, 134, 135, 134, 135, 136, 137, 136, 137,
        138, 139, 138, 139, 140, 141, 140, 141, 142, 143, 142, 143, 144, 145, 144, 145, 146, 147, 146, 147, 148, 149, 148, 149,
        150, 151, 150, 151, 152, 153, 152, 153, 154, 155, 154, 155, 156, 157, 156, 157, 150, 151, 150, 151, 152, 153, 152, 153,
        154, 155, 154, 155, 156, 157, 156, 157, 150, 151, 150, 151, 152, 153, 152, 153, 154, 155, 154, 155, 156, 157, 156, 157,
        150, 151, 150, 151, 152, 153, 152, 153, 154, 155, 154, 155, 156, 157, 156, 157, 158, 159, 158, 159, 160, 161, 160, 161,
        162, 163, 162, 163, 164, 165, 164, 165, 166, 167, 166, 167, 168, 169, 168, 169, 170, 171, 170, 171, 166, 167, 166, 167,
        172, 173, 172, 173, 174, 175, 174, 175, 176, 177, 176, 177, 172, 173, 172, 173, 106, 107, 106, 107, 106, 107, 106, 107,
        106, 107, 106, 107, 106, 107, 106, 107, 106, 107, 106, 107, 106, 107, 106, 107, 106, 107, 106, 107, 106, 107, 106, 107,
        106, 107, 106, 107, 106, 107, 106, 107, 106, 107, 106, 107, 106, 107, 106, 107, 106, 107, 106, 107, 106, 107, 106, 107,
        106, 107, 106, 107, 106, 107, 106, 107, 6, 7, 6, 7, 6, 7, 6, 7, 8, 9, 8, 9, 30, 31, 30, 31,
        150, 151, 150, 151, 152, 153, 152, 153, 154, 155, 154, 155, 156, 157, 156, 157, 150, 151, 150, 151, 152, 153, 152, 153,
        154, 155, 154, 155, 156, 157, 156, 157, 150, 151, 150, 151, 152, 153, 152, 153, 154, 155, 154, 155, 156, 157, 156, 157,
        150, 151, 150, 151, 152, 153, 152, 153, 154, 155, 154, 155, 156, 157, 156, 157, 150, 151, 150, 151, 152, 153, 152, 153,
        154, 155, 154, 155, 156, 157, 156, 157, 150, 151, 150, 151, 152, 153, 152, 153, 154, 155, 154, 155, 156, 157, 156, 157,
        150, 151, 150, 151, 152, 153, 152, 153, 154, 155, 154, 155, 156, 157, 156, 157, 150, 151, 150, 151, 152, 153, 152, 153,
        154, 155, 154, 155, 156, 157, 156, 157, 150, 151, 150, 151, 152, 153, 152, 153, 154, 155, 154, 155, 156, 157, 156, 157,
        150, 151, 150, 151, 152, 153, 152, 153, 154, 155, 154, 155, 156, 157, 156, 157, 178, 179, 178, 179, 180, 181, 180, 181,
        182, 183, 182, 183, 184, 185, 184, 185, 142, 143, 142, 143, 144, 145, 144, 145, 146, 147, 146, 147, 148, 149, 148, 149,
        6, 7, 6, 7, 6, 7, 6, 7, 8, 9, 8, 9, 8, 9, 8, 9, 6, 7, 6, 7, 6, 7, 6, 7,
        8, 9, 8, 9, 8, 9, 8, 9, 6, 7, 6, 7, 6, 7, 6, 7, 8, 9, 8, 9, 8, 9, 8, 9,
        6, 7, 6, 7, 6, 7, 6, 7, 8, 9, 8, 9, 30, 31, 30, 31, 126, 127, 126, 127, 128, 129, 128, 129,
        130, 131, 130, 131, 132, 133, 132, 133, 112, 113, 112, 113, 114, 115, 114, 115, 116, 117, 116, 117, 112, 113, 112, 113,
        108, 109, 108, 109, 108, 109, 108, 109, 110, 111, 110, 111, 108, 109, 108, 109, 0, 1, 0, 1, 0, 1, 0, 1,
        0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1,
        0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1,
        0, 1, 0, 1, 0, 1, 0, 1, 150, 151, 150, 151, 152, 153, 152, 153, 154, 155, 154, 155, 156, 157, 156, 157,
    ]

    private static let references = [
        "KLUv/WAAC/UAADgAAAD/gP9AByCwdO59qYAGlNOlHFgFnE7DuPDbLA==",
        "KLUv/WAALw0BAEAAAAD/gP9AAAcgIDd7/fYhSMdTigs90Dc6ZSwJXtBbIg==",
        "KLUv/WAAC0UBAGAAAAD//wD/AAAAgEAKIDC3O32tgDew0wFWReYAaHQeqICkwT0wkQg=",
        "KLUv/WAAL2UBAGgAAAD//wD/AAAAAIBACqDgqvYwtz391kdK1kkBOF8p+Ujv+QAfnSKkhBRl",
        "KLUv/WAACz0BAEj/AP//AAAAgEAKgCAx9H1BhWuAEXGlgN2KlwmGS6rvwFRQMAFzUw==",
        "KLUv/WAAL10BAEj/AP//AAAAgEAKgCAx9P0GPnESAwnZTQPc9ckrBQ4eKP0eoD50gEJINwU=",
        "KLUv/WAAC+0BAMgAAAD/QIC/gICA/wAAAP8gQGCAQAAAQABAD6DgAsMHoPaaAX2pEKXJMZl9qcYM3TsibvsOrHLDOxyMTQE=",
        "KLUv/WAAL/0BAMgAAAD/QIC/gICA/wAAAP8gQGCAQAAAQABAD6jgAsMHoPa6ARD+///leQ79xkiyiu03jwl1kYj9HjCBWAlnUw==",
        "KLUv/WAAC+0BAMgAAAD/ibzhvLy8/wAAAP9EXnCAQAAAQABAD6DgAsMHoPaaAX2pEKXJMZl9qcYM3TsibvsOrHLDOxyMTQE=",
        "KLUv/WAAL/0BAMgAAAD/ibzhvLy8/wAAAP9EXnCAQAAAQABAD6jgAsMHoPa6ARD+///leQ79xkiyiu03jwl1kYj9HjCBWAlnUw==",
        "KLUv/WAAC+UBAMBAQED/gL+/v7//QEBA/2CAgEAQEEAQQAAPoMAG9YCwmwF9B6kADW4ZBaOvqzNCUcbFbd9BVW4gBg+Ddg==",
        "KLUv/WAAL/0BAMBAQED/gL+/v7//QEBA/2CAgEAQEEAQQAAPqMAG9YCwuwEQ/v//5XkO/R4IEIiGQvrtp4acJWK/B0owVIVDOw==",
        "KLUv/WAAC/0BANCJiYn/lbXjtbW1/4mJif9LW3KAQCIiQCJAAA+gwMbwAYCwmwF9B6kADd0Zh7mvKzPCe8bFbd9Ble5wCxeDWg==",
        "KLUv/WAALxUCANCJiYn/lbXjtbW1/4mJif9LW3KAQCIiQCJAAA+owMbwAYCwuwEQ/v//5XkO/R4IEJTGofvtpoSdJWK/B1IkWIZDLQ==",
        "KLUv/WAAC/UBAMhAQED/yfv7+/v/QEBA/2V+gIBAEBBAEEAAD6DABu0BgLCbAX0HqQANbhmFsa+rMuFNxsRd30FV7iAGF4Na",
        "KLUv/WAALw0CAMhAQED/yfv7+/v/QEBA/2V+gIBAEBBAEEAAD6jABu0BgLC7ARD+///leQ79HggQiIYh++1lQpwkUr8HSjRUhkMt",
        "KLUv/WAAC/UBAMiJiYn/vOHh4eH/iYmJ/15xgIBAIiJAIkAAD6DABu0BgLCbAX0HqQANbhmFsa+rMuFNxsRd30FV7iAGF4Na",
        "KLUv/WAALw0CAMiJiYn/vOHh4eH/iYmJ/15xgIBAIiJAIkAAD6jABu0BgLC7ARD+///leQ79HggQiIYh++1lQpwkUr8HSjRUhkMt",
        "KLUv/WAAC80BAKiAgID/v/+AgID/YICAgEAgIEAgQAAPoODM9oCwmwF9B6lAAzfGYe7rqkzxnlHHre+gKrxowsGgHw==",
        "KLUv/WAAL+UBAKiAgID/v/+AgID/YICAgEAgIEAgQAAPqODM9oCwuwEQ/v//5XkO/R4IBIRx6H57WWFHNaLfAz0VFuHQDw==",
        "KLUv/WAAC/UBAMi8vLz/xNzc3Nz/vLy8/2JugIBALy9AL0AAD6DABu0BgLCbAX0HqQANbhmFsa+rMuFNxsRd30FV7iAGF4Na",
        "KLUv/WAALw0CAMi8vLz/xNzc3Nz/vLy8/2JugIBALy9AL0AAD6jABu0BgLC7ARD+///leQ79HggQiIYh++1lQpwkUr8HSjRUhkMt",
        "KLUv/WAAC5UBAICAgID//4CAgP9AICBAIEAADaAQyXhgrjUHfQepQANvjpvR15Vi3mykfes7SKWnMHUH",
        "KLUv/WAAL70BAICAgID//4CAgP9AICBAIEAADaAQyXhgrnUH/R6IDyJBSqy0LOm3fStFlzqJtCX9HoivRxVS3QE=",
        "KLUv/WAAC80BAKi8vLz/4f+8vLz/cYCAgEAvL0AvQAAPoODM9oCwmwF9B6lAAzfGYe7rqkzxnlHHre+gKrxowsGgHw==",
        "KLUv/WAAL+UBAKi8vLz/4f+8vLz/cYCAgEAvL0AvQAAPqODM9oCwuwEQ/v//5XkO/R4IBIRx6H57WWFHNaLfAz0VFuHQDw==",
        "KLUv/WAAC90AACj/gP9AAAegYD5wLXd9KzcM000OqjE1XPwVBw==",
        "KLUv/WAAL+0AACj/gP9AAAegYD5wLXv99mmJB9QJPeBXKSVe6CsO",
        "KLUv/WAACw0BAFD/AAAAgP8AAABAByBgdO59VWAD9BOZHKhgTBcY4uJ3Vw==",
        "KLUv/WAALx0BAFD/AAAAgP8AAABAByBgdPb95gOVgO4UEXqAD1V6AxLxQu+u",
        "KLUv/WAAC+0BAMgAAAD/ibzhvLy8/wAAAP9FXnCAQAAAQABAD6DgAsMHoPaaAX2pEKXJMZl9qcYM3TsibvsOrHLDOxyMTQE=",
        "KLUv/WAAL/0BAMgAAAD/ibzhvLy8/wAAAP9FXnCAQAAAQABAD6jgAsMHoPa6ARD+///leQ79xkiyiu03jwl1kYj9HjCBWAlnUw==",
        "KLUv/WAAC40BAID/AAAA/wAA//8AAACAAABADCCQLBPjfakCNkCdxq8V0AyVkIDf03dgBTanYb5do4Q=",
        "KLUv/WAAL7UBAID/AAAA/wAA//8AAACAAABADCCQLCPj/SYfSAnopMbf+iBaok5IgVyafg/oA5WOJCZLjpISAg==",
        "KLUv/WAAC30BAHD/AAAA//8AAAAAgAAAQAyg8I7ukCwT432pwiZ16tfqNBMI1GfsO7BqUw2+36gT",
        "KLUv/WAAL50BAHD/AAAA//8AAAAAgAAAQAyg8I7ukCwj4/0mHymlk+pv/YuWAgiUecl+D+ivUkdClk5JnQ==",
        "KLUv/WAAC2UBAHD/AAAAAP//AAAAgAAAQAoAfd0KcA1Qdxq/bgVchkqUBNw9fQevAupO04Ar",
        "KLUv/WAAL4UBAHD/AAAAAP//AAAAgAAAQAoA/XZ9IE4COpcaf7s+iJOoEzgFctL0e4D6QOdSQwlcAQ==",
        "KLUv/WAAC9UBAKj/AAAA/4CAgIAA//+AQACAQEBAQAANgJAS8QF9B6YC18hX4jL6datxmUqU1N32HbxqcBOIuncNoAE=",
        "KLUv/WAAL/UBAKj/AAAA/4CAgIAA//+AQACAQEBAQAANgJAS8QH9Hlg+xEnyNxVX0t+uP3FSncBpOcl+D1B/AYkDknKlKAEa",
        "KLUv/WAAC60BAIj/AAAA//+0AICAWoBAQEBAAA2AwFbgA30HpoJr4ivhMvl1K7iMQBT6MfUdvCrAB3fuXQNW",
        "KLUv/WAAL9UBAIj/AAAA//+0AICAWoBAQEBAAA2AwFbgA/0eWD7ipPibElfK366POEkAgal5Uv0eoP4CaQEpuVKUwAo=",
        "KLUv/WAAC9UBAKj/AAAAbQcHBwcA//83BACAQEBAQAANgJAS8QF9B6YC18hX4jL6datxmUqU1N32HbxqcBOIuncNoAE=",
        "KLUv/WAAL/UBAKj/AAAAbQcHBwcA//83BACAQEBAQAANgJAS8QH9Hlg+xEnyNxVX0t+uP3FSncBpOcl+D1B/AYkDknKlKAEa",
        "KLUv/WAAC9UBAKj/AAAA/7y8vLwA//+AXgCAQEBAQAANgJAS8QF9B6YC18hX4jL6datxmUqU1N32HbxqcBOIuncNoAE=",
        "KLUv/WAAL/UBAKj/AAAA/7y8vLwA//+AXgCAQEBAQAANgJAS8QH9Hlg+xEnyNxVX0t+uP3FSncBpOcl+D1B/AYkDknKlKAEa",
        "KLUv/WAAC9UBALD/AAAAv4BAgICAAP//YEAggEBAQEAADYCQUuAOfQemAtfIV+Iy+HUrucwlStrd9x28CriBu3vbgB4=",
        "KLUv/WAAL/0BALD/AAAAv4BAgICAAP//YEAggEBAQEAADYCQUuAO/R5YPsRJ8jcVV8Lfrq846U7gdDnpfg9Qn4BEQCpXkhLoAQ==",
        "KLUv/WAAC9UBALD/AAAA+eW45eXlAP//fXNcgEBAQEAADYCQUuAOfQemAtfIV+Iy+HUrucwlStrd9x28CriBu3vbgB4=",
        "KLUv/WAAL/0BALD/AAAA+eW45eXlAP//fXNcgEBAQEAADYCQUuAO/R5YPsRJ8jcVV8Lfrq846U7gdDnpfg9Qn4BEQCpXkhLoAQ==",
        "KLUv/WAAC9UBALD/AAAAdkMeQ0NDAP//OyIPgEBAQEAADYCQUuAOfQemAtfIV+Iy+HUrucwlStrd9x28CriBu3vbgB4=",
        "KLUv/WAAL/0BALD/AAAAdkMeQ0NDAP//OyIPgEBAQEAADYCQUuAO/R5YPsRJ8jcVV8Lfrq846U7gdDnpfg9Qn4BEQCpXkhLoAQ==",
        "KLUv/WAAC9UBALD/AAAA4byJvLy8AP//cF5FgEBAQEAADYCQUuAOfQemAtfIV+Iy+HUrucwlStrd9x28CriBu3vbgB4=",
        "KLUv/WAAL/0BALD/AAAA4byJvLy8AP//cF5FgEBAQEAADYCQUuAO/R5YPsRJ8jcVV8Lfrq846U7gdDnpfg9Qn4BEQCpXkhLoAQ==",
        "KLUv/WAACy0BAGiAgID/QEBAgCAgIEAABwB93Qpwzc03UcrBVxBDMwHAkCz8lwg=",
        "KLUv/WAALz0BAGiAgID/QEBAgCAgIEAABwD9dn0gTrq5R1GgB8iHPExTECCRXNBfIg==",
        "KLUv/WAACy0BAGi8vLz/Xl5egC8vL0AABwB93Qpwzc03UcrBVxBDMwHAkCz8lwg=",
        "KLUv/WAAL10BAIi8vLz/Xl5egLy8vP8vLy9AAAcgsHT2/cYHJt0cKQr0gD6oUxISyQW9JQI=",
        "KLUv/WAACyUCABQCYGBg/5+fn3CAj4CAgJ9gYGCfYJ84QEiAKBgYQBgoGCgAD6BghtIHYLsbfa3gxjdNZei7IoP7TeZO30GV+1t3mP8D",
        "KLUv/WAALzUCABQCYGBg/5+fn3CAj4CAgJ9gYGCfYJ84QEiAKBgYQBgoGCgAD6hghtIHYLsdEP7//+V5Dv0WuIo0Rr9nkDyZpN8DiaoU7v8=",
        "KLUv/WAACyUCABQCpaWl/8/Pz6evva+vr8+lpaXPpc9UWF6ANCkpQCk0KTQAD6BghtIHYLsbfa3gxjdNZei7IoP7TeZO30GV+1t3mP8D",
        "KLUv/WAALzUCABQCpaWl/8/Pz6evva+vr8+lpaXPpc9UWF6ANCkpQCk0KTQAD6hghtIHYLsdEP7//+V5Dv0WuIo0Rr9nkDyZpN8DiaoU7v8=",
        "KLUv/WAACyUCABQCYGBg/5+fn4KOmI6Ojp9gYGCfYJ9BR0yAKBgYQBgoGCgAD6BghtIHYLsbfa3gxjdNZei7IoP7TeZO30GV+1t3mP8D",
        "KLUv/WAALzUCABQCYGBg/5+fn4KOmI6Ojp9gYGCfYJ9BR0yAKBgYQBgoGCgAD6hghtIHYLsdEP7//+V5Dv0WuIo0Rr9nkDyZpN8DiaoU7v8=",
        "KLUv/WAACyUCABQCpaWl/8/Pz7G8xry8vM+lpaXPpc9YXmOANCkpQCk0KTQAD6BghtIHYLsbfa3gxjdNZei7IoP7TeZO30GV+1t3mP8D",
        "KLUv/WAALzUCABQCpaWl/8/Pz7G8xry8vM+lpaXPpc9YXmOANCkpQCk0KTQAD6hghtIHYLsdEP7//+V5Dv0WuIo0Rr9nkDyZpN8DiaoU7v8=",
        "KLUv/WAACyUCABQCQEBA/7+/v2CAn4CAgL9AQEC/QL8wQFCAMBAQQBAwEDAAD6BghtIHYLsbfa3gxjdNZei7IoP7TeZO30GV+1t3mP8D",
        "KLUv/WAALzUCABQCQEBA/7+/v2CAn4CAgL9AQEC/QL8wQFCAMBAQQBAwEDAAD6hghtIHYLsdEP7//+V5Dv0WuIo0Rr9nkDyZpN8DiaoU7v8=",
        "KLUv/WAACyUCABQCiYmJ/+Hh4Y+hvaGhoeGJiYnhieFIUF+AOCIiQCI4IjgAD6BghtIHYLsbfa3gxjdNZei7IoP7TeZO30GV+1t3mP8D",
        "KLUv/WAALzUCABQCiYmJ/+Hh4Y+hvaGhoeGJiYnhieFIUF+AOCIiQCI4IjgAD6hghtIHYLsdEP7//+V5Dv0WuIo0Rr9nkDyZpN8DiaoU7v8=",
        "KLUv/WAACyUCABQCQEBA/7+/v4SesJ6enr9AQEC/QL9CT1iAMBAQQBAwEDAAD6BghtIHYLsbfa3gxjdNZei7IoP7TeZO30GV+1t3mP8D",
        "KLUv/WAALzUCABQCQEBA/7+/v4SesJ6enr9AQEC/QL9CT1iAMBAQQBAwEDAAD6hghtIHYLsdEP7//+V5Dv0WuIo0Rr9nkDyZpN8DiaoU7v8=",
        "KLUv/WAACyUCABQCiYmJ/+Hh4aW8z7y8vOGJiYnhieFSXmiAOCIiQCI4IjgAD6BghtIHYLsbfa3gxjdNZei7IoP7TeZO30GV+1t3mP8D",
        "KLUv/WAALzUCABQCiYmJ/+Hh4aW8z7y8vOGJiYnhieFSXmiAOCIiQCI4IjgAD6hghtIHYLsdEP7//+V5Dv0WuIo0Rr9nkDyZpN8DiaoU7v8=",
        "KLUv/WAAC90BALgAAAD/AICAgID/AAAA/0CAgEAAAEAAQA+g4ALUA6D2mgF9qRCl6UiZfanGCIk6Ku59B1Z0TzF+jCUB",
        "KLUv/WAAL+0BALgAAAD/AICAgID/AAAA/0CAgEAAAEAAQA+o4ALUA6D2ugEQ/v//5XkO/cZIWoztNw8NcZXIfg9I8bgPZ0k=",
        "KLUv/WAAC7UBAIgAAAD/AADDAP9igEAAAEAAQA+gAM12gJzFHX1VKebNjjNm34FKn2nYEVxs9h1U0V3SDAdzZA==",
        "KLUv/WAAL80BAJgAAAD/AADDAP8A/2KAQAAAQABAD6jgDHeg9roBEP7//+V5Dv3GSFiP7TcPEXVFEf0eUEJISzgrAw==",
        "KLUv/WAAC+UBAMAAAAD/kvj4+Pj/AAAA/0l8gIBAAABAAEAPoOACtAeg9poBfakQpemIzH2pwoTuOiLufQdWdEMxHIxNAQ==",
        "KLUv/WAAL/UBAMAAAAD/kvj4+Pj/AAAA/0l8gIBAAABAAEAPqOACtAeg9roBEP7//+V5Dv3GSFrE7jeLhHKRyH4PSMFYCWdT",
        "KLUv/WAAC90BALgAAAD/ALy8vLz/AAAA/16AgEAAAEAAQA+g4ALUA6D2mgF9qRCl6UiZfanGCIk6Ku59B1Z0TzF+jCUB",
        "KLUv/WAAL+0BALgAAAD/ALy8vLz/AAAA/16AgEAAAEAAQA+o4ALUA6D2ugEQ/v//5XkO/cZIWoztNw8NcZXIfg9I8bgPZ0k=",
        "KLUv/WAAC20BAGgAAAD/AAAA/4AAAABADaAQk+GQMpsDfVW4YU36rp4JycEVjb6Dqt9AHC5G7w==",
        "KLUv/WAAL5UBAGgAAAD/AAAA/4AAAABADaAQk+GQMrsD/eYbEjtR+t0/S49SR5JC0u+B/FWCUlLJkPQO",
        "KLUv/WAAC3UBAHgAAAD//wAAAP8AgAAAAEALIHAymwN9VeANmIn6sgIYzA12DHdP34Eq6AlgKBE=",
        "KLUv/WAAL5UBAHgAAAD//wAAAP8AgAAAAEALIHAyuwP95sOUwA6K+k0fhITJErpS0EnT7wH50KNASJQI",
        "KLUv/WAAC7UBAIgAAAD/AADNAP9ngEAAAEAAQA+gAM12gJzFHX1VKebNjjNm34FKn2nYEVxs9h1U0V3SDAdzZA==",
        "KLUv/WAAL80BAJgAAAD/AADNAP8A/2eAQAAAQABAD6jgDHeg9roBEP7//+V5Dv3GSFiP7TcPEXVFEf0eUEJISzgrAw==",
        "KLUv/WAAC70BAKAAAAD/r/8AAAD/WICAgEAAAEAAQA+gEMf2oPaaAX2pEKHhGBl9qcQE3TvGuPUdWIEXm3gY2wI=",
        "KLUv/WAAL80BAKAAAAD/r/8AAAD/WICAgEAAAEAAQA+oEMf2oPa6ARD+///leQ79xkBYiek3jQh1QyP6PaBT4hbOtg==",
        "KLUv/WAAC70BAJD/AP//AICAgIAAAECAgEAAAEAPoEBn9mAcZh59qdDEKHHJ7DtYFeZwYxvn/e9A1b7RRCOFhwQ=",
        "KLUv/WAAL+UBAKj/AP//AICAgIAA/wD/AECAgEAAAEAPqBBn7AGAsLsBEP7//+V5Dv0GyagI7beblbYhlP8eMKUDLzhIAg==",
        "KLUv/WAAC60BAID/AP//AADHAAAAZIBAAABAD6BgJ+wBoJhlHn1ViMwpDjB9B1efOfQ4mkR/B1X3HjTGCj0J",
        "KLUv/WAAL80BAJj/AP//AADHAP8A/wAAZIBAAABAD6gwJ9gDwPa6ARD+///leQ79Nq7CkH7jkbj2LP49kIRJLrjRAg==",
        "KLUv/WAAC50BAHj/AP//nABOgICAQAAAQAAPoDAxPWAcZh59qUADeOIko+9gRZjDjW3Y++9A1SMmMi48Pw==",
        "KLUv/WAAL8UBAJD/AP//nAD/AP9OgICAQAAAQAAPqBAx7AGAsLsBEP7//+V5Dv0GclkZ2m83W9KqFP8e8FPgg4M2",
        "KLUv/WAAC70BAJD/AP//ALy8vLwAAF6AgEAAAEAPoEBn9mAcZh59qdDEKHHJ7DtYFeZwYxvn/e9A1b7RRCOFhwQ=",
        "KLUv/WAAL+UBAKj/AP//ALy8vLwA/wD/AF6AgEAAAEAPqBBn7AGAsLsBEP7//+V5Dv0GyagI7beblbYhlP8eMKUDLzhIAg==",
        "KLUv/WAAC7UBAID/AIAAgICAgEAAgEBAQEAADYDAFtkBfQemgmviK9Ex/A5eNTtmiUqIges7MNXBDXDrNuBgBQ==",
        "KLUv/WAAL90BAID/AIAAgICAgEAAgEBAQEAADYDAFtkB/R5YPuKk+JsyTuLvAepPdmknIqVCk/R7YPkXkCAgSVeiElgB",
        "KLUv/WAAC40BAHD/AP+wAICAWIBAQEBAAA2AsBx5fQemgmvylcBl+HUrdJmAKNRj9h28CoAf3LsNHMA=",
        "KLUv/WAAL8UBAHj/AP+wAP+AgFiAQEBAQAANAP0eWD4QJx1/UxZXcn+7vo2T9BM4jTzp+j1A/SiQgICEdCVWCQgB",
        "KLUv/WAAC60BAID/AGMAAAAAMgAAgEBAQEAADYCQbrADfQemgmvwlXaMfgevmh1TiUrNaOw7MFXQCG6uCAc5",
        "KLUv/WAAL90BAJD/AGMAAAAA//8yAACAQEBAQAANgJBc4AP9Hlg+4qT8TYsr6W/XnzipTuA0OYl+D1A/gbSAZK5EJSAC",
        "KLUv/WAAC7UBAID/ALwAvLy8gF4AgEBAQEAADYDAFtkBfQemgmviK9Ex/A5eNTtmiUqIges7MNXBDXDrNuBgBQ==",
        "KLUv/WAAL90BAID/ALwAvLy8gF4AgEBAQEAADYDAFtkB/R5YPuKk+JsyTuLvAepPdmknIqVCk/R7YPkXkCAgSVeiElgB",
        "KLUv/WAAC0UAAAgAAQD884EQ",
        "KLUv/WAAL0UAAAgAAQD8jwdC",
        "KLUv/WAAC70BAJAAAAD//wD//wAAAP8AgAAAAEANoCADswNgniWLA32tuMlO+0KlzNTsEde97yAVwlgcF3MMbQE=",
        "KLUv/WAAL/UBANAAAAD//wD/AP//AP8AAAD/AP8AgAAAAEAAAA2gYIJqB2C5Pf32gVSeVPvth5QlRKJMSr8H+CdZKS0pJNQC",
        "KLUv/WAAC50BAHgAAAD//wD/AP8AgAAAAEANgBCNeH3dynvDbtJ38KrtGOOFMzciius7MJWAeNAEuIG5JA==",
        "KLUv/WAAL90BAKgAAAD//wD/AP8A/wAAAP8AgAAAAEANoMAo7bAyuwP9xjcl76T0W/+UoJRwpMSS/R7Q90oQqSIlJJgC",
        "KLUv/WAAC40BAHAAAAD//wD//wCAAAAAQA2gMIl4YB5FO32tusE27TtQuZgiRh0r3nfQyoARYLAxxrc=",
        "KLUv/WAAL8UBAJgAAAD//wD///8AAAD/AIAAAABADaDwyOzgHLsD/cY3pXai7jc+IZVK6khrab8H9qlSRAqWDEnL",
        "KLUv/WAAC6UBAJgAAAD//wD///+LAAD/AIAAAABADaDwyOzgXIYHfal8x5ruSwWmNKk51tl3cMV33LERo2U=",
        "KLUv/WAAL90BAKgAAAD//wD///+LAP8AAP8AgAAAAEANoMAo7bAyuwP9xjcl76T0W/+UoJRwpMaSfg/oXyUICSQ1JNgC",
        "KLUv/WAAC5UBAHAAAAD//wD//wCAAAAAQA2AMIl4fd0K10DdtO/gVd6ZRhi55ohO38Gr5BoAIkBjzG0B",
        "KLUv/WAAL80BAJgAAAD//wD//wD/AAD/AIAAAABADaDALHmwMrsD/cY3Je+k9Fv/lKKUcqTG0n4P6F8lEckkLSRIAg==",
        "KLUv/WAAC90BALgAAAD/AJF/gID/AAAA/0mAgEAAAEAAQA+g4ALUA6D2mgF9qRCl6UiZfanGCIk6Ku59B1Z0TzF+jCUB",
        "KLUv/WAAL+0BALgAAAD/AJF/gID/AAAA/0mAgEAAAEAAQA+o4ALUA6D2ugEQ/v//5XkO/cZIWoztNw8NcZXIfg9I8bgPZ0k=",
        "KLUv/WAAC90BALgAAAD/AIZ/gID/AAAA/0OAgEAAAEAAQA+g4ALUA6D2mgF9qRCl6UiZfanGCIk6Ku59B1Z0TzF+jCUB",
        "KLUv/WAAL+0BALgAAAD/AIZ/gID/AAAA/0OAgEAAAEAAQA+o4ALUA6D2ugEQ/v//5XkO/cZIWoztNw8NcZXIfg9I8bgPZ0k=",
        "KLUv/WAAC+UBAMAAAAD/NMy7vLv/AAAA/xpmgIBAAABAAEAPoOACtAeg9poBfakQpemIzH2pwoTuOiLufQdWdEMxHIxNAQ==",
        "KLUv/WAAL/UBAMAAAAD/NMy7vLv/AAAA/xpmgIBAAABAAEAPqOACtAeg9roBEP7//+V5Dv3GSFrE7jeLhHKRyH4PSMFYCWdT",
        "KLUv/WAAC90BALgAAAD/AMe7vLz/AAAA/2SAgEAAAEAAQA+g4ALUA6D2mgF9qRCl6UiZfanGCIk6Ku59B1Z0TzF+jCUB",
        "KLUv/WAAL+0BALgAAAD/AMe7vLz/AAAA/2SAgEAAAEAAQA+o4ALUA6D2ugEQ/v//5XkO/cZIWoztNw8NcZXIfg9I8bgPZ0k=",
        "KLUv/WAAC+UBAMAAAAD/CYiAgID/AAAA/wVEgIBAAABAAEAPoOACtAeg9poBfakQpemIzH2pwoTuOiLufQdWdEMxHIxNAQ==",
        "KLUv/WAAL/UBAMAAAAD/CYiAgID/AAAA/wVEgIBAAABAAEAPqOACtAeg9roBEP7//+V5Dv3GSFrE7jeLhHKRyH4PSMFYCWdT",
        "KLUv/WAAC90BAMAAAAD/AIPsf4CA/wAAAP9CdoBAAABAAEAPoOAC0wOg9poBfakQpckxGX2pwgiJOyLu+g6suOUtHsbK",
        "KLUv/WAAL/UBAMAAAAD/AIPsf4CA/wAAAP9CdoBAAABAAEAPqOAC0wOg9roBEP7//+V5Dv3GSLKK6TcLDXWRSP0ekFC0hbMy",
        "KLUv/WAAC+UBAMAAAAD/XsS8vLv/AAAA/y9igIBAAABAAEAPoOACtAeg9poBfakQpemIzH2pwoTuOiLufQdWdEMxHIxNAQ==",
        "KLUv/WAAL/UBAMAAAAD/XsS8vLv/AAAA/y9igIBAAABAAEAPqOACtAeg9roBEP7//+V5Dv3GSFrE7jeLhHKRyH4PSMFYCWdT",
        "KLUv/WAAC+UBAMAAAAD/NcK8vLz/AAAA/xthgIBAAABAAEAPoOACtAeg9poBfakQpemIzH2pwoTuOiLufQdWdEMxHIxNAQ==",
        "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",
        "KLUv/WAALz0CACQCAAAA/7Ozs7y8vDY2Nra2thISElpaWoAODg5ALi4uBQUFAA+ogCbAD0C7HRD+///leQ79FngljtXvDa3JhH4PpMo24XQK",
        "KLUv/WAACyUCACQCAAAA/7a2try8vH9/f9zc3ExMTFtbW4AgICBANzc3ExMTAA+ggCbAD0C7G32t4Oabe5n6rmS8fzM3fQcr796Ng9Ep",
        "KLUv/WAALz0CACQCAAAA/7a2try8vH9/f9zc3ExMTFtbW4AgICBANzc3ExMTAA+ogCbAD0C7HRD+///leQ79FngljtXvDa3JhH4PpMo24XQK",
        "KLUv/WAACxUCAAQCAAAA/61uLoCAgGxs/27/JSUAVzcXgBsbQEAcQAkJAAAPoIBm9AFAuxt9reDmm7vMflcx37/d3PsdrL57GydGtw==",
        "KLUv/WAALy0CAAQCAAAA/61uLoCAgGxs/27/JSUAVzcXgBsbQEAcQAkJAAAPqIBm9AFAux0Q/v//5XkO/RZ4Jcb296XWLpP9PbAqbYbTLQ==",
        "KLUv/WAACxUCAAQCAAAA/6B4AICAgK6u/6//amoAUDwAgCwsQEAsQBsbAAAPoIBm9AFAuxt9reDmm7vMflcx37/d3PsdrL57GydGtw==",
        "KLUv/WAALy0CAAQCAAAA/6B4AICAgK6u/6//amoAUDwAgCwsQEAsQBsbAAAPqIBm9AFAux0Q/v//5XkO/RZ4Jcb296XWLpP9PbAqbYbTLQ==",
        "KLUv/WAACxUCAAQCAAAA/96rhry8vGxs/27/JSUAb1ZDgBsbQEAcQAkJAAAPoIBm9AFAuxt9reDmm7vMflcx37/d3PsdrL57GydGtw==",
        "KLUv/WAALy0CAAQCAAAA/96rhry8vGxs/27/JSUAb1ZDgBsbQEAcQAkJAAAPqIBm9AFAux0Q/v//5XkO/RZ4Jcb296XWLpP9PbAqbYbTLQ==",
        "KLUv/WAACxUCAAQCAAAA/9evdry8vK6u/6//amoAbFg7gCwsQEAsQBsbAAAPoIBm9AFAuxt9reDmm7vMflcx37/d3PsdrL57GydGtw==",
        "KLUv/WAALy0CAAQCAAAA/9evdry8vK6u/6//amoAbFg7gCwsQEAsQBsbAAAPqIBm9AFAux0Q/v//5XkO/RZ4Jcb296XWLpP9PbAqbYbTLQ==",
        "KLUv/WAAC30BAHgAAAD//wD//wAAAIAAAEALoPCOeHAsE+N9pcKmytQv1Z1RUhLd+h2sogYbQ3ot",
        "KLUv/WAAL50BAHgAAAD//wD//wAAAIAAAEALoPCOeHAsI+P9Fh8pVQfV3/iPSzoxlUjS3wPzYRJYMktfCw==",
        "KLUv/WAAC20BAGgAAAD///8AAACAAABAC4AgL/B93QrXsLoTv26VyzBR0u/md/CqRuEEzSHdFg==",
        "KLUv/WAAL6UBAIAAAAD//wAA//8AAACAAABACyBwLCPj/RYfSAnooMbf+CAukSemIJLO3wPzg5KGpZuljwg=",
        "KLUv/WAAC3UBAHAAAAD/////AAAAgAAAQAug8DTwcCwT432lwqbK1C/VnWFSku5+B6vsdnRILwU=",
        "KLUv/WAAL5UBAHAAAAD/////AAAAgAAAQAug8DTwcCwj4/0WHylVB9Xf+I9LPDFVJPX3wHyVxCVn6UsB",
        "KLUv/WAAC40BAHgAAAD//wD//wAAAIAAAEAMgCCD4wF93QrXsLoTv26VyyhR0u/md/CqAKcrzuFgbgs=",
        "KLUv/WAAL60BAHgAAAD//wD//wAAAIAAAEAMgCCD4wH9dn3iJNa5FH+7fnGSTuB0PYm/B6i/QOJcaXMSId0W",
        "KLUv/WAAC50BAIgAAAD//wAAy///AAAAgAAAQAyAAIPkAX3dCq6JulO/bjWXUaKk3N3v4FUCcVecw8VcGQ==",
        "KLUv/WAAL70BAIgAAAD//wAAy///AAAAgAAAQAyAAIPkAf12fcRJ0blUf7v+4iSdwGlyUn8PUN8B6bnS5iRDujI=",
        "KLUv/WAAC4UBAHAAAAD//wD/AAAAgAAAQAyAIIl4fd0K17C6id/Bq9ox+kqLNv0OTGUgltvM4WBuCw==",
        "KLUv/WAAL7UBAIAAAAD//wD///8AAACAAABADIDw6Hj9dn3ESdW5VH+7/uMkncCpcpL+HqA+BiTQlTYnGdKVAQ==",
        "KLUv/WAACyUCACQCAAAA/2l5iYCAgGgpKYnJiQ4OTjQ8RIAaCgpAIjIiAwMTAA+ggCbAD0C7G32t4Oabe5n6rmS8fzM3fQcr796Ng9Ep",
        "KLUv/WAALz0CACQCAAAA/2l5iYCAgGgpKYnJiQ4OTjQ8RIAaCgpAIjIiAwMTAA+ogCbAD0C7HRD+///leQ79FngljtXvDa3JhH4PpMo24XQK",
        "KLUv/WAACyUCACQCAAAA/3B9kYCAgKtvb8LlwkJCljg+SIArHBxAMDkwEBAlAA+ggCbAD0C7G32t4Oabe5n6rmS8fzM3fQcr796Ng9Ep",
        "KLUv/WAALz0CACQCAAAA/3B9kYCAgKtvb8LlwkJCljg+SIArHBxAMDkwEBAlAA+ogCbAD0C7HRD+///leQ79FngljtXvDa3JhH4PpMo24XQK",
        "KLUv/WAACyUCACQCAAAA/6m2v7y8vGgpKYnJiQ4OTlRbX4AaCgpAIjIiAwMTAA+ggCbAD0C7G32t4Oabe5n6rmS8fzM3fQcr796Ng9Ep",
        "KLUv/WAALz0CACQCAAAA/6m2v7y8vGgpKYnJiQ4OTlRbX4AaCgpAIjIiAwMTAA+ogCbAD0C7HRD+///leQ79FngljtXvDa3JhH4PpMo24XQK",
        "KLUv/WAACyUCACQCAAAA/6y3wry8vKtvb8LlwkJCllZcYYArHBxAMDkwEBAlAA+ggCbAD0C7G32t4Oabe5n6rmS8fzM3fQcr796Ng9Ep",
        "KLUv/WAALz0CACQCAAAA/6y3wry8vKtvb8LlwkJCllZcYYArHBxAMDkwEBAlAA+ogCbAD0C7HRD+///leQ79FngljtXvDa3JhH4PpMo24XQK",
    ]
}
