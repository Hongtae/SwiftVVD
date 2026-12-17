import Foundation
import VVD
import XCTest
@testable import VUI

final class GraphicsContextSolidColorTransportTests: XCTestCase {
    private var retainedDeviceResources: AnyObject?

    private func render(format: PixelFormat, recorded: Bool,
                        device: GraphicsDeviceContext,
                        draw: (inout GraphicsContext) -> Void) throws -> [Float] {
        let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
        let size = CGSize(width: 32, height: 32)
        let targets = try XCTUnwrap(RenderTargetSet(device: device.device, resolution: size, colorFormat: format))
        var context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(), environment: .init(),
            viewport: CGRect(origin: .zero, size: size), contentOffset: .zero,
            contentScaleFactor: 1, renderTargets: targets, commandBuffer: commands))
        retainedDeviceResources = context.deviceResources
        context.clear(with: .clear)
        if recorded {
            var recorder = context.recordingContext(size: size)
            draw(&recorder)
            recorder.recording!.moveContents().draw(in: context)
        } else {
            draw(&context)
        }
        context.finish()
        let result: Texture
        if context.backdrop.pixelFormat == format {
            result = context.backdrop
        } else {
            result = try XCTUnwrap(device.device.makeTexture(descriptor: TextureDescriptor(
                textureType: .type2D, pixelFormat: format, width: 32, height: 32,
                usage: [.renderTarget, .sampled, .copySource])))
            let rect = CGRect(origin: .zero, size: size)
            let pass = try XCTUnwrap(context.beginRenderPass(viewport: rect, renderTarget: result,
                loadAction: .clear, clearColor: .clear, useStencil: false, useMSAA: false))
            XCTAssertTrue(context.encodeDrawTextureCommand(renderPass: pass, texture: context.backdrop,
                frame: rect, textureFrame: rect, blendState: .opaque, color: .white))
            pass.end()
        }
        let done = expectation(description: "solid color transport")
        commands.addCompletedHandler { _ in done.fulfill() }
        XCTAssertNoThrow(try commands.commit())
        wait(for: [done], timeout: 10)
        let staging = try XCTUnwrap(device.makeCPUAccessible(texture: result))
        let contents = try XCTUnwrap(staging.contents())
        let count = 32 * 32 * 4
        if format == .rgba16Float {
            return UnsafeBufferPointer(start: contents.assumingMemoryBound(to: Float16.self),
                                       count: count).map(Float.init)
        }
        return UnsafeBufferPointer(start: contents.assumingMemoryBound(to: UInt8.self),
                                   count: count).map { Float($0) / 255 }
    }

    func testRoundedPaintPreservesNonfiniteComponentsAndLinearTransfer() throws {
        let device = try makeGraphicsTestDeviceContext()
        let url = try XCTUnwrap(Bundle.module.url(forResource: "rounded_color_transport", withExtension: "zst"))
        let output = OutputStream.toMemory()
        let input = try XCTUnwrap(InputStream(url: url))
        guard case .success = decompress(input: input, output: output, algorithm: .zstd) else {
            return XCTFail("Unable to decode color transport fixtures")
        }
        let bank = try XCTUnwrap(output.property(forKey: .dataWrittenToMemoryStreamKey) as? Data)
        let path = Path(roundedRect: CGRect(x: 3.25, y: 4.5, width: 21.5, height: 19.25), cornerRadius: 3.5)
        let reds: [Double] = [2, .nan, .infinity, -.infinity, -.nan, 0.75]
        let count = 32 * 32 * 4
        guard bank.count == reds.count * count * 3 else { return XCTFail("Invalid color fixture size") }
        var offset = 0
        for (index, red) in reds.enumerated() {
            for format in [PixelFormat.rgba8Unorm, .rgba16Float] {
                let floating = format == .rgba16Float
                let bytes = floating ? count * 2 : count
                let expected = bank[offset..<(offset + bytes)].withUnsafeBytes { raw -> [Float] in
                    if floating {
                        return (0..<count).map { index in
                            let bits = raw.loadUnaligned(fromByteOffset: index * 2, as: UInt16.self)
                            return Float(Float16(bitPattern: UInt16(littleEndian: bits)))
                        }
                    }
                    return raw.map { Float($0) / 255 }
                }
                offset += bytes
                for recorded in [false, true] {
                    let pixels = try render(format: format, recorded: recorded, device: device) { context in
                        context.fill(path, with: .color(.sRGBLinear, red: red, green: 0, blue: 0, opacity: 1))
                    }
                    let key = "\(index)-\(format)-\(recorded)"
                    if let path = ProcessInfo.processInfo.environment["VUI_ROUNDED_COLOR_CAPTURE_DIRECTORY"] {
                        let file = URL(fileURLWithPath: path).appendingPathComponent("\(key).raw")
                        try pixels.withUnsafeBytes { try Data($0).write(to: file) }
                    }
                    XCTAssertEqual(pixels.count, count, key)
                    let first = expected.indices.first { i in
                        expected[i].isNaN ? !pixels[i].isNaN : expected[i] != pixels[i]
                    }
                    if let first {
                        XCTFail("\(key) component \(first) got \(pixels[first]), expected \(expected[first])")
                    }
                }
            }
        }
    }

    func testPreparedConstantsRetainNonfiniteAndHalfValues() {
        let viewport = CGRect(x: 0, y: 0, width: 32, height: 32)
        let context = GraphicsContext(recording: RBDisplayList(viewport: viewport),
            environment: .init(),
            inputs: .init(sceneResources: SceneResources(), viewport: viewport,
                          contentScaleFactor: 1, resourceCommandQueue: nil))
        // Only replacement into an sRGB byte attachment stores alpha up front.
        for target: PixelFormat? in [nil, .rgba16Float, .rgba8Unorm,
                                    .rgba8Unorm_srgb, .bgra8Unorm_srgb] {
            let storesAlpha = target == .rgba8Unorm_srgb || target == .bgra8Unorm_srgb
            let values: [(Float, Float)] = [
                (-0.0, -0.0), (0.25, 64 / 255), (0.5, 128 / 255), (0.75, 191 / 255),
                (1, 1), (.infinity, .infinity), (.nan, .nan)
            ]
            for (alpha, stored) in values {
                let vertices = context.solidColorVertices((0.125, 0.25, 0.5, alpha),
                    bounds: nil, opaqueTarget: target)
                let expected = storesAlpha ? stored : alpha
                XCTAssertEqual(vertices.count, 6)
                for vertex in vertices {
                    XCTAssertEqual(vertex.color.0, 0.125)
                    XCTAssertEqual(vertex.color.1, 0.25)
                    XCTAssertEqual(vertex.color.2, 0.5)
                    XCTAssertEqual(vertex.color.3.bitPattern, expected.bitPattern)
                }
            }
        }

        let cases: [(SIMD4<Float>, RBColorSpace, SIMD4<Float>)] = [
            (SIMD4(.nan, .nan, .nan, 1), .sRGB, SIMD4(.nan, .nan, .nan, 1)),
            (SIMD4(.infinity, .infinity, .infinity, 1), .sRGB,
             SIMD4(.infinity, .infinity, .infinity, 1)),
            (SIMD4(-1, -1, -1, 1), .sRGB, SIMD4(1, 0, 1, 1)),
            (SIMD4(-2, -2, -2, 1), .sRGB, SIMD4(-2, -2, -2, 1)),
            (SIMD4(.nan, .nan, .nan, .nan), .sRGB, SIMD4(.nan, .nan, .nan, .nan)),
            (SIMD4(0.25, 0.25, 0.25, 1),
             .linearSRGB, SIMD4(0.5380859375, 0.5380859375, 0.5380859375, 1)),
            (SIMD4(0.5, 0.5, 0.5, 0.5), .linearSRGB,
             SIMD4(0.368408203125, 0.368408203125, 0.368408203125, 0.5))
        ]
        for (input, space, expected) in cases {
            let paint = RBFill.Color(value: RecordedColor(input, colorSpace: space))
            let actual = paint.prepare(in: .sRGB)
            for channel in 0..<4 {
                let value = Float(actual[channel])
                XCTAssertTrue(expected[channel].isNaN ? value.isNaN : value == expected[channel],
                              "input \(input), channel \(channel), prepared \(actual)")
            }
        }
    }

    @MainActor
    func testNonfiniteScalarPaintUsesTheReceivingAttachment() async throws {
        let green = SIMD4<Float>(0, 1, 0, 1)
        let white = SIMD4<Float>(repeating: 1)
        let invalid = SIMD4<Float>(repeating: .nan)
        let opaqueInvalid = SIMD4<Float>(.nan, .nan, .nan, 1)
        let zeroAlphaInvalid = SIMD4<Float>(.nan, .nan, .nan, 0)
        let halfAlphaInvalid = SIMD4<Float>(.nan, .nan, .nan, 0.5)
        let cases: [(GraphicsContext.Filter, Double, GraphicsContext.BlendMode,
                     directHalf: SIMD4<Float>, layerHalf: SIMD4<Float>, normalized: SIMD4<Float>)] = [
            (.brightness(.infinity), 0, .normal, green, opaqueInvalid, green),
            (.grayscale(.nan), 0, .normal, green, invalid, green),
            (.brightness(.infinity), 0.5, .normal, opaqueInvalid, opaqueInvalid, white),
            (.grayscale(.nan), 0.5, .normal, invalid, invalid, green),
            (.brightness(.infinity), 0, .copy, zeroAlphaInvalid, zeroAlphaInvalid, .zero),
            (.grayscale(.nan), 0, .copy, invalid, invalid, .zero),
            (.brightness(.infinity), 0.5, .copy, halfAlphaInvalid, halfAlphaInvalid,
             SIMD4(1, 1, 1, 128.0 / 255.0)),
            (.grayscale(.nan), 0.5, .copy, invalid, invalid, .zero)
        ]
        try await withGraphicsTestDeviceContext { device in
            defer { retainedDeviceResources = nil }
            let path = Path(CGRect(x: 0, y: 0, width: 32, height: 32))
            let hard = FillStyle(antialiased: false)
            for (index, row) in cases.enumerated() {
                let (filter, alpha, blend, directHalf, layerHalf, normalized) = row
                for format: PixelFormat in [.rgba8Unorm, .rgba16Float] {
                    for layer in [false, true] {
                        let expected = format == .rgba8Unorm ? normalized : (layer ? layerHalf : directHalf)
                        for recorded in [false, true] {
                            let pixels = try render(format: format, recorded: recorded, device: device) { context in
                                context.fill(path, with: .color(Color(.sRGB, red: 0, green: 1, blue: 0)), style: hard)
                                context.blendMode = blend
                                context.addFilter(filter)
                                let paint = { (child: inout GraphicsContext) in
                                    child.fill(path, with: .color(Color(.sRGB, white: 0.5, opacity: alpha)), style: hard)
                                }
                                if layer { context.drawLayer(content: paint) } else { paint(&context) }
                            }
                            let mismatch = pixels.indices.first { index in
                                let value = expected[index % 4]
                                return value.isNaN ? !pixels[index].isNaN : pixels[index] != value
                            }
                            XCTAssertNil(mismatch, "case \(index), \(format), layer \(layer), recorded \(recorded), pixel \(pixels.prefix(4))")
                        }
                    }
                }
            }
        }
    }
}
