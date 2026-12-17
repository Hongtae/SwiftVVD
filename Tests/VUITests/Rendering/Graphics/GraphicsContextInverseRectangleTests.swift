import Foundation
import VVD
import XCTest
@testable import VUI

final class GraphicsContextInverseRectangleTests: GraphicsDeviceTestCase {
    private var retainedDeviceResources: AnyObject?

    override func tearDown() async throws {
        retainedDeviceResources = nil
        try await super.tearDown()
    }

    func testFirstInverseRectangleAcrossScalesAndViewports() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "inverse_rectangle_coverage",
                                                 withExtension: "zst"))
        let input = try XCTUnwrap(InputStream(url: url))
        let output = OutputStream.toMemory()
        guard case .success = decompress(input: input, output: output, algorithm: .zstd) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let reference = try XCTUnwrap(output.property(forKey: .dataWrittenToMemoryStreamKey) as? Data)
        let folder = ProcessInfo.processInfo.environment["VUI_INVERSE_RECTANGLE_CAPTURE_DIRECTORY"].map {
            URL(fileURLWithPath: $0, isDirectory: true)
        }
        if let folder {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        var offset = 0

        func check(_ index: Int, _ size: CGSize, _ scale: CGFloat,
                   _ rect: CGRect, _ matrix: CGAffineTransform) throws {
            let bytes = try render(size: size, scale: scale, rect: rect, matrix: matrix)
            if let folder {
                try Data(bytes).write(to: folder.appendingPathComponent("\(index).rgba"))
            }
            let width = Int(size.width * scale)
            let count = width * Int(size.height * scale)
            let end = offset + (count + 7) / 8
            defer { offset = end }
            guard end <= reference.count, bytes.count == count * 4 else {
                return XCTFail("Invalid image size in scene \(index)")
            }
            // The whole image is binary. Each high-to-low reference
            // bit describes all four channels, including the exterior.
            let mismatch: Int? = reference.withUnsafeBytes { (packed: UnsafeRawBufferPointer) in
                bytes.withUnsafeBytes { (actual: UnsafeRawBufferPointer) in
                    for i in 0..<count {
                        let bits = packed[offset + i / 8]
                        let value: UInt32 = bits & (128 >> (i & 7)) != 0 ? .max : 0
                        if actual.loadUnaligned(fromByteOffset: i * 4, as: UInt32.self) != value {
                            return i
                        }
                    }
                    return nil
                }
            }
            if let mismatch {
                XCTFail("Scene \(index) differs at (\(mismatch % width), \(mismatch / width))")
            }
        }

        try Self.inputs { n, scale, rect in
            try check(n, CGSize(width: 24, height: 24), scale, rect, .identity)
        }
        try Self.forEachViewport { n, size, scale, rect, matrix in
            try check(1024 + n, size, scale, rect, matrix)
        }
        XCTAssertEqual(offset, reference.count)
    }

    private func render(size: CGSize, scale: CGFloat, rect: CGRect,
                        matrix: CGAffineTransform) throws -> [UInt8] {
        let pixels = CGSize(width: size.width * scale, height: size.height * scale)
        let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
        var context = try XCTUnwrap(GraphicsContext(
            sceneResources: SceneResources(),
            environment: .init(),
            viewport: CGRect(origin: .zero, size: pixels),
            contentOffset: .zero,
            contentScaleFactor: scale,
            resolution: pixels,
            commandBuffer: commands))
        retainedDeviceResources = context.deviceResources
        context.clear(with: .clear)
        context.clip(to: Path(CGRect(origin: .zero, size: size)), style: .init(antialiased: false))
        Self.paint(&context, size: size, rect: rect, matrix: matrix)
        context.finish()
        let completed = expectation(description: "inverse rectangle")
        commands.addCompletedHandler { _ in completed.fulfill() }
        try commands.commit()
        wait(for: [completed], timeout: 10)
        return try readGraphicsRGBA8(context.backdrop, device: device, clampsRGBToAlpha: false)
    }

    private static func inputs(_ body: (Int, CGFloat, CGRect) throws -> Void) rethrows {
        var i = 0
        for scale: CGFloat in [1, 2] {
            for w: CGFloat in [8, 10.25, 13, 15.5] {
                for h: CGFloat in [7.25, 8.5, 10.25, 13] {
                    for dx: CGFloat in [4, 5.5, 6.25, 7.75] {
                        for dy: CGFloat in [4.75, 5, 6.5, 7.25] {
                            try body(i, scale, CGRect(x: dx, y: dy, width: w, height: h))
                            i += 1
                        }
                    }
                }
            }
        }
        for scale: CGFloat in [1, 2] {
            for w: CGFloat in [6.25, 9.5, 11.25, 14.5] {
                for h: CGFloat in [5.25, 9, 13.25, 14.5] {
                    for cx: CGFloat in [8, 12, 14.25, 16] {
                        for cy: CGFloat in [8, 12, 13.25, 16] {
                            let rect = CGRect(x: cx - w * 0.5, y: cy - h * 0.5, width: w, height: h)
                            try body(i, scale, rect)
                            i += 1
                        }
                    }
                }
            }
        }
    }

    private static func forEachViewport(
        _ visit: (Int, CGSize, CGFloat, CGRect, CGAffineTransform) throws -> Void
    ) rethrows {
        let small = [(17, 19), (23, 24), (31, 32), (54, 37), (47, 13), (17, 63), (80, 72), (128, 96)]
        let large = [(511, 29), (1023, 77), (1537, 69), (2047, 31), (2048, 64), (2049, 65),
                     (63, 2049), (2527, 85), (3891, 79), (3840, 2160), (1919, 1081), (1080, 1920)]
        var n = 0
        for (index, (width, height)) in (small + large).enumerated() {
            let size = CGSize(width: CGFloat(width), height: CGFloat(height))
            let wide = index >= small.count
            let scales: [CGFloat] = wide ? [1] : [1, 2]
            let orientations = wide ? (width * height > 1_000_000 ? 2 : 6) : 8
            for scale in scales {
                for i in 0..<orientations {
                    let ux: CGFloat = i & 1 == 0 ? 1 : -1
                    let vy: CGFloat = i & 2 == 0 ? 1 : -1
                    let swap = i & 4 != 0
                    let matrix = CGAffineTransform(a: swap ? 0 : ux, b: swap ? ux : 0,
                                                   c: swap ? vy : 0, d: swap ? 0 : vy,
                                                   tx: size.width / 2, ty: size.height / 2)
                    let a = (swap ? size.height : size.width) * 0.25
                    let b = (swap ? size.width : size.height) * 0.25
                    let rects = [
                        CGRect(x: -a, y: -b, width: a * 2, height: b * 2),
                        CGRect(x: -a, y: -b * 0.5, width: a * 1.5, height: b * 1.25),
                        CGRect(x: -4.5, y: -5.25, width: 8.5, height: 10.25),
                        CGRect(x: -6, y: -4.5, width: 13, height: 7.25),
                        CGRect(x: -a * 1.25, y: 0.5, width: a + 2, height: b),
                        CGRect(x: -1.5, y: -b, width: 3, height: b * 2),
                        CGRect(x: -a * 1.75, y: -b * 1.75, width: a, height: b),
                        CGRect(x: 0.25, y: 0.5, width: a * 2, height: b * 2)
                    ]
                    // Check all small inputs. Limit the large readbacks
                    // to one representative rectangle per orientation.
                    for rect in wide ? [rects[i]] : rects {
                        try visit(n, size, scale, rect, matrix)
                        n += 1
                    }
                }
            }
        }
        precondition(n == 1084)
    }

    private static func paint(_ context: inout GraphicsContext, size: CGSize,
                              rect: CGRect, matrix: CGAffineTransform) {
        let hard = FillStyle(antialiased: false)
        let original = context.transform
        context.concatenate(matrix)
        context.clip(to: Path(rect), style: hard, options: .inverse)
        context.transform = original
        context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.white), style: hard)
    }
}
