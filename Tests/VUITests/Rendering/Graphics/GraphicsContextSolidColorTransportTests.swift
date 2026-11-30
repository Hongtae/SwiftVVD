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

    func testPreparedConstantsRetainNonfiniteAndHalfValues() {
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
