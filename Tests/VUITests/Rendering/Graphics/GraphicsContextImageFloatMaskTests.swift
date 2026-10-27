import Foundation
import VVD
import XCTest
@testable import VUI

private final class ImageFloatMaskProfile: ViewGraphFeature {
    func modifyViewInputs(inputs: inout _ViewInputs, graph: ViewGraph) {
        inputs[UsingGraphicsRenderer.self] = true
    }
}

final class GraphicsContextImageFloatMaskTests: XCTestCase {
    func testFloatImageMasksPreserveCompleteCallbacks() throws {
        try checkFloatImageMasks(disableHalf: false)
    }

    func testFloatImageMasksPreserveCompleteCallbacksWithoutHalfFeatures() throws {
        try checkFloatImageMasks(disableHalf: true)
    }

    private func checkFloatImageMasks(disableHalf: Bool) throws {
        var device = try makeGraphicsTestDeviceContext()
        if disableHalf {
            device = GraphicsDeviceContext(device: GraphicsDeviceFeatureMask(device.device,
                features: device.device.features.subtracting([.float16Arithmetic, .float16InputOutput])))
        }
        let queue = try XCTUnwrap(device.renderQueue())
        let resources = try XCTUnwrap(RenderDeviceResources.sharedInstance(commandQueue: queue))
        defer { withExtendedLifetime(resources) {} }
        let values: [Float16] = [1.208984375, 0.333740234375, 0.45947265625, 0.75,
            0.4404296875, 0.5, 0.36767578125, 0.5, 0.75, 0.333740234375, 0.75, 0.75,
            0.4404296875, 0.36767578125, 0.5, 0.5]
        let bytes = values.withUnsafeBytes { Data($0) }
        let texture = try XCTUnwrap(device.device.makeTexture(descriptor: .init(textureType: .type2D,
            pixelFormat: .rgba16Float, width: 2, height: 2, usage: [.sampled, .copyDestination, .copySource])))
        let upload = try XCTUnwrap(queue.makeCommandBuffer())
        let buffer = try XCTUnwrap(device.device.makeBuffer(length: bytes.count,
            storageMode: .shared, cpuCacheMode: .writeCombined))
        bytes.withUnsafeBytes { buffer.contents()!.copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
        buffer.flush()
        let copy = try XCTUnwrap(upload.makeCopyCommandEncoder())
        copy.copy(from: buffer, sourceOffset: .init(offset: 0, imageWidth: 2, imageHeight: 2),
            to: texture, destinationOffset: .init(layer: 0, level: 0, x: 0, y: 0, z: 0),
            size: .init(width: 2, height: 2, depth: 1))
        copy.endEncoding()
        let uploaded = expectation(description: "Half source upload")
        upload.addCompletedHandler { _ in uploaded.fulfill() }
        XCTAssertNoThrow(try upload.commit())
        wait(for: [uploaded], timeout: 10)
        let image = VUI.Image(decorative: texture, scale: 1, orientation: .up)
        let size = CGSize(width: 32, height: 32)
        let output = ProcessInfo.processInfo.environment["VUI_IMAGE_FLOAT_MASK_CAPTURE_DIRECTORY"]
        if let output { try FileManager.default.createDirectory(atPath: output, withIntermediateDirectories: true) }
        for inverse in [false, true] {
            for clipped in [false, true] {
                let index = (inverse ? 27 : 26) + (clipped ? 10000 : 0)
                let stream = OutputStream.toMemory()
                let packed = try XCTUnwrap(Data(base64Encoded: Self.references[index]!))
                guard case .success = decompress(input: InputStream(data: packed), output: stream, algorithm: .zstd)
                else { return XCTFail("Invalid reference") }
                let native = Array(try XCTUnwrap(stream.property(forKey: .dataWrittenToMemoryStreamKey) as? Data))
                for surfaceRoute in [false, true] {
                    var first: [UInt8]?
                    for msaa in [false, true] {
                        let key = "case-\(index)-surface-\(surfaceRoute)-msaa-\(msaa)-float-\(disableHalf)"
                        let commands = RenderPassCountingCommandBuffer(try XCTUnwrap(queue.makeCommandBuffer()))
                        var environment = EnvironmentValues()
                        environment.disableMSAA = !msaa
                        let receiver = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(),
                            environment: environment, viewport: CGRect(origin: .zero, size: size),
                            contentOffset: .zero, contentScaleFactor: 1, resolution: size, commandBuffer: commands))
                        receiver.clear(with: .clear)
                        let canvas = Canvas { context, proposedSize in
                            var context = context
                            XCTAssertEqual(proposedSize, size)
                            XCTAssertNil(context.storage.backend)
                            if clipped {
                                context.clip(to: Path(CGRect(origin: .zero, size: size)), style: .init(antialiased: false))
                            }
                            context.clipToLayer(opacity: 0.6, options: inverse ? .inverse : []) { mask in
                                let resolved = mask.resolve(image)
                                mask.draw(resolved, in: CGRect(x: 6.25, y: 7.5, width: 19.5, height: 15.75))
                            }
                            context.fill(Path(CGRect(x: 2, y: 3, width: 28, height: 26)), with: .color(.red.opacity(0.8)))
                        }
                        let rendererHost = TestViewRendererHost()
                        let host = ViewGraph(rootViewType: type(of: canvas), content: canvas,
                            rendererHost: rendererHost, features: [ImageFloatMaskProfile()])
                        host.setSize(size)
                        host.instantiateIfNeeded()
                        var surface: RenderBackend.Surface?
                        try host.data.withCurrent {
                            host.data.rootSubgraph.update()
                            let list = try XCTUnwrap(host.rootDisplayList).value
                            if surfaceRoute {
                                surface = RenderBackend.Surface(inputs: receiver.storage.inputs,
                                    environment: environment) { context in
                                    DisplayList.GraphicsRenderer().render(list: list, at: .zero, in: context)
                                }
                                surface!.draw(in: receiver)
                            } else { DisplayList.GraphicsRenderer().render(list: list, at: .zero, in: receiver) }
                        }
                        let target = receiver.backdrop
                        let done = expectation(description: key)
                        commands.addCompletedHandler { _ in done.fulfill() }
                        XCTAssertNoThrow(try commands.commit())
                        wait(for: [done], timeout: 10)
                        let pixels = try readGraphicsRGBA8(target, device: device)
                        XCTAssertEqual(pixels.count, native.count)
                        let maximum = zip(pixels, native).map { abs(Int($0) - Int($1)) }.max() ?? 0
                        XCTAssertLessThanOrEqual(maximum, 2, key)
                        if let first { XCTAssertEqual(pixels, first, key) } else { first = pixels }
                        if let output {
                            try Data(pixels).write(to: URL(fileURLWithPath: output).appendingPathComponent(key + ".rgba"))
                        }
                        print("IMAGE_FLOAT_MASK \(key) max=\(maximum)")
                        withExtendedLifetime((host, rendererHost, surface)) {}
                    }
                }
            }
        }
    }

    private static let references: [Int: String] = [
        26: "KLUv/WAAD/UEAHLIHBcgYT0JFQWQHMOAY3AEypMbvkIYWyYpKQ/hT4eTutPqXq277e6O6IyyS2QtVSpNtk6UYKlKsJU1CNZFDBd2B0y7hLbhu3EZc16Bva/IXwCQA13GXRtBYBwxOJAYkSTGRJFRWaRcmJdM87Jx/p1n/gPNhzoQIDC3Ww4BoKDy+VaACCaWuJJo3qr8pAZQApHmXBEXIRJAF5CkXE02",
        27: "KLUv/WAAD8UFAGQIAMwtMMwAniMlnp8jJZ+gIyagoiQmoqMkJqOlJCelpiUnpqglKKiqJSiqqyYoq60mKa13Ghx3cBkacHEZG3F1Ght1eBoceHsbHXt+HB5+gRwegYQdH4SHHiCHih4hio4fIY6PHyKPkyAjk38cHn+YISSYviotvr8qLb/AKi3AwSotwcIrLsIUoIAo0nH9d1C3Ww6Fe06li6liB1RFcGuVxGr1V6EjMucErqLBdIacc7A6kZJQfTg=",
        10026: "KLUv/WAAD/UEAHLIHBcgYT0JFQWQHMOAY3AEypMbvkIYWyYpKQ/hT4eTutPqXq277e6O6IyyS2QtVSpNtk6UYKlKsJU1CNZFDBd2B0y7hLbhu3EZc16Bva/IXwCQA13GXRtBYBwxOJAYkSTGRJFRWaRcmJdM87Jx/p1n/gPNhzoQIDC3Ww4BoKDy+VaACCaWuJJo3qr8pAZQApHmXBEXIRJAF5CkXE02",
        10027: "KLUv/WAAD8UFAGQIAMwtMMwAniMlnp8jJZ+gIyagoiQmoqMkJqOlJCelpiUnpqglKKiqJSiqqyYoq60mKa13Ghx3cBkacHEZG3F1Ght1eBoceHsbHXt+HB5+gRwegYQdH4SHHiCHih4hio4fIY6PHyKPkyAjk38cHn+YISSYviotvr8qLb/AKi3AwSotwcIrLsIUoIAo0nH9d1C3Ww6Fe06li6liB1RFcGuVxGr1V6EjMucErqLBdIacc7A6kZJQfTg=",
    ]
}
