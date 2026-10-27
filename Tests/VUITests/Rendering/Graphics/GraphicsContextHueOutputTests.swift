import Foundation
import VVD
import XCTest
@testable import VUI

final class GraphicsContextHueOutputTests: XCTestCase {
    private var retainedDeviceResources: AnyObject?
    private let angles: [Double] = [0, .pi / 6, .pi / 2, .pi, .pi * 2,
        1e6, 1e8, 1e12, 1e20, .greatestFiniteMagnitude, .infinity, .nan]

    private func draw(_ context: inout GraphicsContext, scene: Int) {
        let angle = angles[scene / 8]
        let layer = scene & 1 != 0
        let linearFilter = scene & 2 != 0
        let linearPaint = scene & 4 != 0
        context.addFilter(.hueRotation(Angle(radians: angle)),
                          options: linearFilter ? .linearColor : [])
        let paint = { (context: inout GraphicsContext) in
            let colors: [(Double, Double, Double, Double)] = [
                (1, 0, 0, 1), (0, 1, 0, 1), (0, 0, 1, 1), (0.25, 0.5, 0.75, 1),
                (1, 0, 0, 0.25), (0, 1, 0, 0.25), (0, 0, 1, 0.25), (0.25, 0.5, 0.75, 0.5)]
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
                        device: GraphicsDeviceContext) throws -> [UInt8] {
        let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
        let size = CGSize(width: 32, height: 16)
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
        let presentation = try XCTUnwrap(device.device.makeTexture(descriptor:
            TextureDescriptor(textureType: .type2D, pixelFormat: .rgba8Unorm,
                              width: Int(resolution.width), height: Int(resolution.height),
                              usage: [.renderTarget, .sampled, .copySource])))
        let pass = try XCTUnwrap(context.beginRenderPass(descriptor:
            RenderPassDescriptor(colorAttachments: [.init(renderTarget: presentation, loadAction: .clear, storeAction: .store)]),
            viewport: CGRect(origin: .zero, size: resolution)))
        XCTAssertTrue(context.encodeDrawTextureCommand(renderPass: pass,
            texture: context.backdrop, frame: CGRect(origin: .zero, size: size),
            textureFrame: CGRect(origin: .zero, size: resolution),
            blendState: .opaque, color: .white))
        pass.end()
        let done = expectation(description: "hue output readback")
        commands.addCompletedHandler { _ in done.fulfill() }
        XCTAssertNoThrow(try commands.commit())
        wait(for: [done], timeout: 10)
        var pixels = try readGraphicsRGBA8(presentation, device: device)
        // Normalize the final premultiplied bitmap while retaining extended
        // colors in the working texture used for later composition.
        for index in stride(from: 0, to: pixels.count, by: 4) {
            for channel in 0..<3 {
                pixels[index + channel] = min(pixels[index + channel], pixels[index + 3])
            }
        }
        if let directory = ProcessInfo.processInfo.environment["VUI_HUE_CAPTURE_DIRECTORY"] {
            try Data(pixels).write(to: URL(fileURLWithPath: directory).appendingPathComponent(
                "scene-\(scene)-scale-\(scale)-recorded-\(recorded).rgba"))
        }
        return pixels
    }

    @MainActor
    func testOriginalHueOutput() async throws {
        try await withGraphicsTestDeviceContext { device in
            defer { retainedDeviceResources = nil }
            for scene in 0..<96 {
                for scale: CGFloat in [1, 2] {
                    let ordinal = scene * 2 + (scale == 1 ? 0 : 1)
                    let compressed = try XCTUnwrap(Data(base64Encoded:
                        Self.references[Self.referenceIndices[ordinal]]))
                    let stream = OutputStream.toMemory()
                    guard case .success = decompress(input: InputStream(data: compressed),
                                                     output: stream, algorithm: .zstd) else {
                        XCTFail("Invalid hue reference")
                        return
                    }
                    let native = Array(try XCTUnwrap(stream.property(
                        forKey: .dataWrittenToMemoryStreamKey) as? Data))
                    XCTAssertEqual(native.count, Int(32 * scale) * Int(16 * scale) * 4)
                    let immediate = try render(scene, scale: scale, recorded: false, device: device)
                    let replayed = try render(scene, scale: scale, recorded: true, device: device)
                    XCTAssertEqual(immediate.count, native.count)
                    XCTAssertEqual(replayed.count, native.count)
                    let maximum = zip(immediate, native).map { abs(Int($0) - Int($1)) }.max() ?? 0
                    XCTAssertLessThanOrEqual(maximum, 2, "hue output scene=\(scene) scale=\(scale)")
                    XCTAssertEqual(immediate, replayed, "hue replay scene=\(scene) scale=\(scale)")
                }
            }
        }
    }
    private static let referenceIndices: [Int] = [
        0, 1, 0, 1, 0, 1, 0, 1, 2, 3, 2, 3, 2, 3, 2, 3, 4, 5, 4, 5, 6, 7, 6, 7,
        8, 9, 8, 9, 10, 11, 10, 11, 12, 13, 12, 13, 14, 15, 14, 15, 16, 17, 16, 17, 18, 19, 18, 19,
        20, 21, 20, 21, 22, 23, 22, 23, 24, 25, 24, 25, 26, 27, 26, 27, 0, 1, 0, 1, 0, 1, 0, 1,
        2, 3, 2, 3, 28, 29, 28, 29, 30, 31, 30, 31, 32, 33, 32, 33, 34, 35, 34, 35, 36, 37, 36, 37,
        38, 39, 38, 39, 40, 41, 40, 41, 42, 43, 42, 43, 44, 45, 44, 45, 46, 47, 46, 47, 48, 49, 48, 49,
        50, 51, 50, 51, 52, 53, 52, 53, 54, 55, 54, 55, 56, 57, 56, 57, 58, 59, 58, 59, 60, 61, 60, 61,
        62, 63, 62, 63, 62, 63, 62, 63, 62, 63, 62, 63, 62, 63, 62, 63, 62, 63, 62, 63, 62, 63, 62, 63,
        62, 63, 62, 63, 62, 63, 62, 63, 62, 63, 62, 63, 62, 63, 62, 63, 62, 63, 62, 63, 62, 63, 62, 63,
    ]
    private static let references = [
        "KLUv/WAAB30BAJj/AAD/AP9AgL9AAABAAEAgQGCACiCAbpsDfVWBDOFGY2CG+g5WgXvojR0DRhMB",
        "KLUv/WAAH5UBAJj/AAD/AP9AgL9AAABAAEAgQGCACiCAbrsD/ZYPUiJCQpNCWKJ+D8wHkoZUQlcKIWki",
        "KLUv/WAAB30BAJj/AAD/AP+JvOFAAABAAEBEXnCACiCAbpsDfVWBDOFGY2CG+g5WgXvojR0DRhMB",
        "KLUv/WAAH5UBAJj/AAD/AP+JvOFAAABAAEBEXnCACiCAbrsD/ZYPUiJCQpNCWKJ+D8wHkoZUQlcKIWki",
        "KLUv/WAAB6UBANjJGgD/AP90eQDoa3HRMgYAQABAHR4AOjY5aYAKoFCi+mC3O30rGDfcG8O+g+rdnRsMQgE=",
        "KLUv/WAAH70BANjJGgD/AP90eQDoa3HRMgYAQABAHR4AOjY5aYAKoFCi+mC3Pf32hUQSQTomsd8DvkpFKiRCQig=",
        "KLUv/WAAB6UBANjlWQD/AP+0twD1hG7FOhYAQABALS4APUI3Y4AKoFCi+mC3O30rGDfcG8O+g+rdnRsMQgE=",
        "KLUv/WAAH70BANjlWQD/AP+0twD1hG7FOhYAQABALS4APUI3Y4AKoFCi+mC3Pf32hUQSQTomsd8DvkpFKiRCQig=",
        "KLUv/WAAB6UBANjJGgD/AP90eQDopbLwMgYAQABAHR4AOlNZeIAKoFCi+mC3O30rGDfcG8O+g+rdnRsMQgE=",
        "KLUv/WAAH70BANjJGgD/AP90eQDopbLwMgYAQABAHR4AOlNZeIAKoFCi+mC3Pf32hUQSQTomsd8DvkpFKiRCQig=",
        "KLUv/WAAB6UBANjlWQD/AP+0twD1rrLpOhYAQABALS4APVdZdYAKoFCi+mC3O30rGDfcG8O+g+rdnRsMQgE=",
        "KLUv/WAAH70BANjlWQD/AP+0twD1rrLpOhYAQABALS4APVdZdYAKoFCi+mC3Pf32hUQSQTomsd8DvkpFKiRCQig=",
        "KLUv/WAAB5UBAMAAWwD/2v//ACW/W60XAEA3QEAACWAuV4AKIGC3O30rgCH3wI3tHr+DCryHe3BjNyIC",
        "KLUv/WAAH60BAMAAWwD/2v//ACW/W60XAEA3QEAACWAuV4AKIGC3Pf32QUhE0hAkLJPG3wM+UGmINISERUJE",
        "KLUv/WAAB5UBAMAAoQD/7v//AGq/VaAoAEA8QEAAG2ArUIAKIGC3O30rgCH3wI3tHr+DCryHe3BjNyIC",
        "KLUv/WAAH60BAMAAoQD/7v//AGq/VaAoAEA8QEAAG2ArUIAKIGC3Pf32QUhE0hAkLJPG3wM+UGmINISERUJE",
        "KLUv/WAAB5UBAMAAWwD/2v//ACXhot4XAEA3QEAACXFRb4AKIGC3O30rgCH3wI3tHr+DCryHe3BjNyIC",
        "KLUv/WAAH60BAMAAWwD/2v//ACXhot4XAEA3QEAACXFRb4AKIGC3Pf32QUhE0hAkLJPG3wM+UGmINISERUJE",
        "KLUv/WAAB5UBAMAAoQD/7v//AGrhodcoAEA8QEAAG3FRbIAKIGC3O30rgCH3wI3tHr+DCryHe3BjNyIC",
        "KLUv/WAAH60BAMAAoQD/7v//AGrhodcoAEA8QEAAG3FRbIAKIGC3Pf32QUhE0hAkLJPG3wM+UGmINISERUJE",
        "KLUv/WAAB5UBANAAbGz//27/JSUArW4uGxtAQBxACQkAVzcXgAqgUCL8YLc7fSswN9yMsd9B9e7mFgaR",
        "KLUv/WAAH7UBANAAbGz//27/JSUArW4uGxtAQBxACQkAVzcXgAqgUCL8YLc9/fYJSRJBEpPs7wFfpSIJSSEhEg==",
        "KLUv/WAAB50BAMgArq7//6//amoAoHgsLEBALEAbGwBQPACACiBgtzt9K4Ah98A9jBm/gwoUsXtwDwwiAg==",
        "KLUv/WAAH7UBAMgArq7//6//amoAoHgsLEBALEAbGwBQPACACiBgtz399kFIRNIQpBGTxt8DPlgJizSENEJCRA==",
        "KLUv/WAAB5UBANAAbGz//27/JSUA3quGGxtAQBxACQkAb1ZDgAqgUCL8YLc7fSswN9yMsd9B9e7mFgaR",
        "KLUv/WAAH7UBANAAbGz//27/JSUA3quGGxtAQBxACQkAb1ZDgAqgUCL8YLc9/fYJSRJBEpPs7wFfpSIJSSEhEg==",
        "KLUv/WAAB5UBANAArq7//6//amoA1692LCxAQCxAGxsAbFg7gAqgUCL8YLc7fSswN9yMsd9B9e7mFgaR",
        "KLUv/WAAH7UBANAArq7//6//amoA1692LCxAQCxAGxsAbFg7gAqgUCL8YLc9/fYJSRJBEpPs7wFfpSIJSSEhEg==",
        "KLUv/WAAB30BAJj/AAD/AP+JvOFAAABAAEBFXnCACiCAbpsDfVWBDOFGY2CG+g5WgXvojR0DRhMB",
        "KLUv/WAAH5UBAJj/AAD/AP+JvOFAAABAAEBFXnCACiCAbrsD/ZYPUiJCQpNCWKJ+D8wHkoZUQlcKIWki",
        "KLUv/WAAB6UBANj/AEr/S+4AABrqKoinQAATQBM8AAAHOxVEVIAKoFCi+mC3O30rGDfcG8O+g+rdnRsMQgE=",
        "KLUv/WAAH70BANj/AEr/S+4AABrqKoinQAATQBM8AAAHOxVEVIAKoFCi+mC3Pf32hUQSQTomsd8DvkpFKiRCQig=",
        "KLUv/WAAB50BAMj/AJP/lPcAAFv1irNAACVAJT4AABc9RVqACiBgtzt9K4AZ4sA9jKG+gwq8MXFwDwwiAg==",
        "KLUv/WAAH7UBAMj/AJP/lPcAAFv1irNAACVAJT4AABc9RVqACiBgtz399kFIY9IQpBGTqN8DPlAJjzSENEJCRA==",
        "KLUv/WAAB6UBANj/AEr/S+4AABrqfMHPQAATQBM8AAAHOz5haIAKoFCi+mC3O30rGDfcG8O+g+rdnRsMQgE=",
        "KLUv/WAAH70BANj/AEr/S+4AABrqfMHPQAATQBM8AAAHOz5haIAKoFCi+mC3Pf32hUQSQTomsd8DvkpFKiRCQig=",
        "KLUv/WAAB6UBANj/AJP/lPcAAFv1cMLUQAAlQCU+AAAXPTlhaoAKoFCi+mC3O30rGDfcG8O+g+rdnRsMQgE=",
        "KLUv/WAAH70BANj/AJP/lPcAAFv1cMLUQAAlQCU+AAAXPTlhaoAKoFCi+mC3Pf32hUQSQTomsd8DvkpFKiRCQig=",
        "KLUv/WAAB5UBANAAbAD/T73/9gAAzlqPGwBAFC9APgAAZy1IgAqgUCL8YLc7fSswN9yMsd9B9e7mFgaR",
        "KLUv/WAAH7UBANAAbAD/T73/9gAAzlqPGwBAFC9APgAAZy1IgAqgUCL8YLc9/fYJSRJBEpPs7wFfpSIJSSEhEg==",
        "KLUv/WAAB5UBANAArgD/l+D/+wAAxVaCLABAJjhAPwAAYytBgAqgUCL8YLc7fSswN9yMsd9B9e7mFgaR",
        "KLUv/WAAH7UBANAArgD/l+D/+wAAxVaCLABAJjhAPwAAYytBgAqgUCL8YLc9/fYJSRJBEpPs7wFfpSIJSSEhEg==",
        "KLUv/WAAB5UBANAAbAD/T73/9gAA7aDLGwBAFC9APgAAd1BmgAqgUCL8YLc7fSswN9yMsd9B9e7mFgaR",
        "KLUv/WAAH7UBANAAbAD/T73/9gAA7aDLGwBAFC9APgAAd1BmgAqgUCL8YLc9/fYJSRJBEpPs7wFfpSIJSSEhEg==",
        "KLUv/WAAB5UBANAArgD/l+D/+wAA6KDFLABAJjhAPwAAdFBjgAqgUCL8YLc7fSswN9yMsd9B9e7mFgaR",
        "KLUv/WAAH7UBANAArgD/l+D/+wAA6KDFLABAJjhAPwAAdFBjgAqgUCL8YLc9/fYJSRJBEpPs7wFfpSIJSSEhEg==",
        "KLUv/WAAB6UBANj/AAT/BP4AAAL/PoC+QAABQAFAAAAAQB9AX4AKoFCi+mC3O30rGDfcG8O+g+rdnRsMQgE=",
        "KLUv/WAAH70BANj/AAT/BP4AAAL/PoC+QAABQAFAAAAAQB9AX4AKoFCi+mC3Pf32hUQSQTomsd8DvkpFKiRCQig=",
        "KLUv/WAAB6UBANj/ACL/If8AABL/O4C/QAAJQAhAAAAFQB5AYIAKoFCi+mC3O30rGDfcG8O+g+rdnRsMQgE=",
        "KLUv/WAAH70BANj/ACL/If8AABL/O4C/QAAJQAhAAAAFQB5AYIAKoFCi+mC3Pf32hUQSQTomsd8DvkpFKiRCQig=",
        "KLUv/WAAB6UBANj/AAT/BP4AAAL/iLzgQAABQAFAAAAAQERecIAKoFCi+mC3O30rGDfcG8O+g+rdnRsMQgE=",
        "KLUv/WAAH70BANj/AAT/BP4AAAL/iLzgQAABQAFAAAAAQERecIAKoFCi+mC3Pf32hUQSQTomsd8DvkpFKiRCQig=",
        "KLUv/WAAB6UBANj/ACL/If8AABL/iLzgQAAJQAhAAAAFQERecIAKoFCi+mC3O30rGDfcG8O+g+rdnRsMQgE=",
        "KLUv/WAAH70BANj/ACL/If8AABL/iLzgQAAJQAhAAAAFQERecIAKoFCi+mC3Pf32hUQSQTomsd8DvkpFKiRCQig=",
        "KLUv/WAAB6UBANCqJQD/AP+loADRfWsrCQBAAEApKAA0PzZpgAogYLc7fSuAIffAPYyhvoMKFLF7cA8MIgI=",
        "KLUv/WAAH70BANCqJQD/AP+loADRfWsrCQBAAEApKAA0PzZpgAogYLc9/fZBSETSEKQRk6jfAz5YCYs0hDRCQkQ=",
        "KLUv/WAAB6UBANjVawD/AP/SzwDplGjCNRsAQABANTQAO0o0YYAKoFCi+mC3O30rGDfcG8O+g+rdnRsMQgE=",
        "KLUv/WAAH70BANjVawD/AP/SzwDplGjCNRsAQABANTQAO0o0YYAKoFCi+mC3Pf32hUQSQTomsd8DvkpFKiRCQig=",
        "KLUv/WAAB6UBANiqJQD/AP+loADRsa7xKwkAQABAKSgANFlXeYAKoFCi+mC3O30rGDfcG8O+g+rdnRsMQgE=",
        "KLUv/WAAH70BANiqJQD/AP+loADRsa7xKwkAQABAKSgANFlXeYAKoFCi+mC3Pf32hUQSQTomsd8DvkpFKiRCQig=",
        "KLUv/WAAB6UBANjVawD/AP/SzwDpuq7qNRsAQABANTQAO11XdYAKoFCi+mC3O30rGDfcG8O+g+rdnRsMQgE=",
        "KLUv/WAAH70BANjVawD/AP/SzwDpuq7qNRsAQABANTQAO11XdYAKoFCi+mC3Pf32hUQSQTomsd8DvkpFKiRCQig=",
        "KLUv/WAAB60AADAAAAD/QIAEAH0HpgLAHIOJ8VfdLA==",
        "KLUv/WAAH70AADAAAAD/QIAEAP0eWD4ESMcDFOM//2YB",
    ]
}
