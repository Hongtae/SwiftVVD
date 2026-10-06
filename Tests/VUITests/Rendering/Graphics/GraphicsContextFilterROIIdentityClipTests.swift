import Foundation
import VVD
import XCTest
@testable import VUI

final class GraphicsContextFilterROIIdentityClipTests: XCTestCase {
    func testIdentityColorFiltersPreserveCopyCoverage() throws {
        try checkScenes(Array(0..<9) + Array(21..<27) + Array(31..<35))
    }

    func testFractionalImageClipRetainsBothBoundaryAxes() throws {
        try checkScenes(Array(9..<15))
    }

    func testFilterChainUsesBoundedInput() throws {
        try checkScenes([15, 16, 19])
    }

    func testStrokeAndProjectionFilterAllocationIsBounded() throws {
        // Stroke precision and projection/blur edges remain separate open
        // boundaries. Check allocation safety and exact replay only here.
        try checkScenes([17, 20, 27], comparePixels: false)
    }

    func testMixedFilterChainUsesBoundedInput() throws {
        try checkScenes(Array(28..<31))
    }

    func testOutsideFilterChainDoesNotAllocateInput() throws {
        try checkScenes([18])
    }

    private func checkScenes(_ scenes: [Int], comparePixels: Bool = true) throws {
        let device = try makeGraphicsTestDeviceContext()
        let limited = TextureLimitDevice(device.device)
        let size = CGSize(width: 32, height: 32)
        var retainedDeviceResources: AnyObject?
        for scene in scenes {
            let compressed = try XCTUnwrap(Data(base64Encoded: filterROIIdentityClipReferences[scene]!))
            let output = OutputStream.toMemory()
            guard case .success = decompress(input: InputStream(data: compressed),
                                             output: output, algorithm: .zstd) else {
                XCTFail("Invalid reference")
                return
            }
            let reference = Array(try XCTUnwrap(
                output.property(forKey: .dataWrittenToMemoryStreamKey) as? Data))
            XCTAssertEqual(reference.count, 4096)
            var immediate: [UInt8] = []
            for recorded in [false, true] {
                let commands = RenderPassCountingCommandBuffer(
                    try XCTUnwrap(device.renderQueue()?.makeCommandBuffer()))
                commands.deviceOverride = limited
                limited.requests.removeAll()
                var context = try XCTUnwrap(GraphicsContext(
                    sceneResources: SceneResources(), environment: .init(),
                    viewport: CGRect(origin: .zero, size: size),
                    contentOffset: .zero, contentScaleFactor: 1,
                    resolution: size, commandBuffer: commands))
                retainedDeviceResources = context.deviceResources
                context.clear(with: .clear)
                if recorded {
                    var recorder = context.recordingContext(size: size)
                    filterROIIdentityClipScene(&recorder, scene: scene)
                    recorder.recording!.moveContents().draw(in: context)
                } else {
                    filterROIIdentityClipScene(&context, scene: scene)
                }
                context.finish()
                let done = expectation(description: "filter ROI readback")
                commands.addCompletedHandler { _ in done.fulfill() }
                XCTAssertTrue(commands.commit())
                wait(for: [done], timeout: 10)
                XCTAssertTrue(limited.requests.allSatisfy { $0.width <= 96 && $0.height <= 96 },
                    "scene \(scene), recorded \(recorded), requests \(limited.requests)")
                if scene == 18 {
                    XCTAssertTrue(limited.requests.allSatisfy { $0 == size })
                }
                let actual = try readGraphicsRGBA8(context.backdrop, device: device)
                if let directory = ProcessInfo.processInfo.environment["VUI_FILTER_ROI_CAPTURE_DIRECTORY"] {
                    let folder = URL(fileURLWithPath: directory)
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    try Data(actual).write(to: folder.appendingPathComponent("vui-\(scene)-\(recorded).rgba"))
                }
                let maximum = zip(actual, reference).map { abs(Int($0) - Int($1)) }.max()!
                if comparePixels {
                    XCTAssertLessThanOrEqual(maximum, 2,
                        "scene \(scene), recorded \(recorded), maximum \(maximum)")
                }
                if recorded { XCTAssertEqual(actual, immediate) }
                else { immediate = actual }
            }
        }
        withExtendedLifetime(retainedDeviceResources) {}
    }

    // Reject excessive requests before the real backend can assert. Successful
    // requests still execute on the real GPU and are checked against full images.
    private final class TextureLimitDevice: GraphicsDevice, @unchecked Sendable {
        let base: GraphicsDevice
        var requests: [CGSize] = []
        var name: String { base.name }
        var features: GraphicsDeviceFeatures { base.features }

        init(_ base: GraphicsDevice) { self.base = base }

        func makeTexture(descriptor: TextureDescriptor) -> Texture? {
            requests.append(CGSize(width: descriptor.width, height: descriptor.height))
            guard descriptor.width <= 256, descriptor.height <= 256 else { return nil }
            return base.makeTexture(descriptor: descriptor)
        }
        func makeTransientRenderTarget(type: TextureType, pixelFormat: PixelFormat,
                                       width: Int, height: Int, depth: Int, sampleCount: Int) -> Texture? {
            requests.append(CGSize(width: width, height: height))
            guard width <= 256, height <= 256 else { return nil }
            return base.makeTransientRenderTarget(type: type, pixelFormat: pixelFormat,
                width: width, height: height, depth: depth, sampleCount: sampleCount)
        }
        func makeCommandQueue(flags: CommandQueueFlags) -> CommandQueue? { base.makeCommandQueue(flags: flags) }
        func makeShaderModule(from shader: VVD.SPIRVModule) -> ShaderModule? { base.makeShaderModule(from: shader) }
        func makeShaderBindingSet(layout: ShaderBindingSetLayout) -> ShaderBindingSet? {
            base.makeShaderBindingSet(layout: layout)
        }
        func makeRenderPipelineState(descriptor: RenderPipelineDescriptor,
                                     reflection: UnsafeMutablePointer<PipelineReflection>?) -> RenderPipelineState? {
            base.makeRenderPipelineState(descriptor: descriptor, reflection: reflection)
        }
        func makeComputePipelineState(descriptor: ComputePipelineDescriptor,
                                      reflection: UnsafeMutablePointer<PipelineReflection>?) -> ComputePipelineState? {
            base.makeComputePipelineState(descriptor: descriptor, reflection: reflection)
        }
        func makeDepthStencilState(descriptor: DepthStencilDescriptor) -> DepthStencilState? {
            base.makeDepthStencilState(descriptor: descriptor)
        }
        func makeBuffer(length: Int, storageMode: StorageMode, cpuCacheMode: CPUCacheMode) -> GPUBuffer? {
            base.makeBuffer(length: length, storageMode: storageMode, cpuCacheMode: cpuCacheMode)
        }
        func makeSamplerState(descriptor: SamplerDescriptor) -> SamplerState? {
            base.makeSamplerState(descriptor: descriptor)
        }
        func makeEvent() -> GPUEvent? { base.makeEvent() }
        func makeSemaphore() -> GPUSemaphore? { base.makeSemaphore() }
    }
}

private func filterROIIdentityClipScene(_ context: inout GraphicsContext, scene: Int) {
    let full = CGRect(x: 0, y: 0, width: 32, height: 32)
    let plain = FillStyle(antialiased: false)
    if scene >= 31 {
        context.fill(Path(full), with: .color(.blue), style: plain)
        context.blendMode = .copy
        var matrix = ColorMatrix()
        if scene == 31 { matrix.r1 += 0.00001 }
        if scene == 32 { matrix.r1 += 0.001 }
        if scene == 33 { matrix.r5 = 1e-9 }
        if scene == 34 { context.addFilter(.brightness(1e-9)) }
        else { context.addFilter(.colorMatrix(matrix)) }
        context.fill(Path(CGRect(x: 12, y: 12, width: 8, height: 8)),
                     with: .color(.red), style: plain)
    } else if scene >= 27 {
        context.addFilter(.blur(radius: 2))
        switch scene {
        case 27:
            context.addFilter(.projectionTransform(ProjectionTransform(
                CGAffineTransform(translationX: 4, y: -3))))
        case 28:
            context.addFilter(.brightness(0.1))
        case 29:
            context.clip(to: Path(CGRect(x: 8, y: 8, width: 16, height: 16)), style: plain)
            context.addFilter(.blur(radius: 2))
        default:
            var matrix = ColorMatrix()
            matrix.a4 = 0.5
            context.addFilter(.colorMatrix(matrix))
        }
        context.fill(Path(CGRect(x: -50000, y: 0, width: 100000, height: 32)),
                     with: .color(.white))
    } else if scene >= 21 {
        context.fill(Path(full), with: .color(.blue), style: plain)
        context.blendMode = .copy
        context.clip(to: Path(CGRect(x: 8, y: 8, width: 16, height: 16)), style: plain)
        print("IDENTITY_CLIP_BEFORE", scene, context.clipBoundingRect)
        switch scene {
        case 21: context.addFilter(.colorMatrix(ColorMatrix()))
        case 22: context.addFilter(.brightness(0))
        case 23: context.addFilter(.saturation(1))
        case 24: context.addFilter(.contrast(1))
        case 25: context.addFilter(.colorMatrix(ColorMatrix()), options: .linearColor)
        default: context.addFilter(.brightness(0), options: .linearColor)
        }
        print("IDENTITY_CLIP_AFTER", scene, context.clipBoundingRect)
        context.fill(Path(CGRect(x: 4, y: 4, width: 24, height: 24)),
                     with: .color(.red), style: plain)
    } else if scene < 9 {
        context.fill(Path(full), with: .color(.blue), style: plain)
        context.blendMode = .copy
        switch scene {
        case 1: context.addFilter(.brightness(0))
        case 2: context.addFilter(.colorMatrix(ColorMatrix()))
        case 3: context.addFilter(.saturation(1))
        case 4: context.addFilter(.contrast(1))
        case 5: context.addFilter(.colorMultiply(.white))
        case 6: context.addFilter(.brightness(0.1))
        case 7: context.addFilter(.saturation(0.5))
        case 8: context.addFilter(.contrast(0.5))
        default: break
        }
        context.fill(Path(CGRect(x: 12, y: 12, width: 8, height: 8)),
                     with: .color(.red), style: plain)
    } else if scene < 15 {
        let variant = (scene - 9) % 3
        if variant != 0 {
            context.clip(to: Path(variant == 1
                ? CGRect(x: 7.25, y: 7.25, width: 17.5, height: 17.5)
                : CGRect(x: 7, y: 7, width: 18, height: 18)), style: plain)
        }
        let image = Image(size: CGSize(width: 8, height: 8)) { mask in
            mask.fill(Path(CGRect(x: 0, y: 0, width: 8, height: 8)),
                      with: .color(.white), style: plain)
        }
        context.clipToLayer(options: scene >= 12 ? .inverse : []) { mask in
            mask.draw(image, in: CGRect(x: 7.5, y: 7.5, width: 17, height: 17),
                      style: FillStyle(antialiased: true))
        }
        context.fill(Path(full), with: .color(.white), style: plain)
    } else {
        if scene >= 19 {
            context.clip(to: Path(CGRect(x: 8, y: 8, width: 16, height: 16)),
                         style: plain)
        }
        context.addFilter(.blur(radius: 7))
        if scene != 15 { context.addFilter(.blur(radius: 2)) }
        let rect = CGRect(x: scene == 18 ? 50000 : -50000, y: 0,
                          width: 100000, height: 32)
        if scene == 17 || scene == 20 {
            context.stroke(Path(rect), with: .color(.white), lineWidth: 2)
        } else {
            context.fill(Path(rect), with: .color(.white))
        }
    }
}

private let filterROIIdentityClipReferences: [Int: String] = [
    31: "KLUv/WAAD9UAADgAiP///zg8BQDNwQ+xB1aBUzABYEaK/ksE",
    32: "KLUv/WAAD8UAADAA/zg8/wAFAM3BD7QHpoJueV2GWPzBFQ==",
    33: "KLUv/WAAD9UAADgAiP///zg8BQDNwQ+xB1aBUzABYEaK/ksE",
    34: "KLUv/WAAD8UAADAA/zg8/wAFAM3BD7QHpoJueV2GWPzBFQ==",
    0: "KLUv/WAAD9UAADgAiP///zg8BQDNwQ+xB1aBUzABYEaK/ksE",
    1: "KLUv/WAAD9UAADgAiP///zg8BQDNwQ+xB1aBUzABYEaK/ksE",
    2: "KLUv/WAAD9UAADgAiP///zg8BQDNwQ+xB1aBUzABYEaK/ksE",
    3: "KLUv/WAAD9UAADgAiP///zg8BQDNwQ+xB1aBUzABYEaK/ksE",
    4: "KLUv/WAAD9UAADgAiP///zg8BQDNwQ+xB1aBUzABYEaK/ksE",
    5: "KLUv/WAAD8UAADAA/zg8/wAFAM3BD7QHpoJueV2GWPzBFQ==",
    6: "KLUv/WAAD8UAADAA/1FW/wAFAM3BD7QHpoJueV2GWPzBFQ==",
    7: "KLUv/WAAD8UAADAAsU1P/wAFAM3BD7QHpoJueV2GWPzBFQ==",
    8: "KLUv/WAAD8UAADAAv1xe/wAFAM3BD7QHpoJueV2GWPzBFQ==",
    9: "KLUv/WAAD/UAACgAgACA/wiAoD6ZzwgrASi9D8yfQAIAgpMACnMFSA==",
    10: "KLUv/WAAD/UAACgAgACA/wiAoD6ZzwgrASi9D8yfQAIAgpMACnMFSA==",
    11: "KLUv/WAAD/UAACgAgACA/wiAoD6ZzwgrASi9D8yfQAIAgpMACnMFSA==",
    12: "KLUv/WAAD/UAACj/gP+AAAiAoD6ZzwgrASi9D8yfQAIAgpMACnMFSA==",
    13: "KLUv/WAAD/UAACgAgACAAAiAoD6ZzwgrASi9D8yfQAIAgpMACnMFSA==",
    14: "KLUv/WAAD/UAACgAgACAAAiAoD6ZzwgrASi9D8yfQAIAgpMACnMFSA==",
    15: "KLUv/WAADwUCAPiHl6a0wMvW3ubs8fb5/P7//vz59vHs5t7Wy8C0ppeHH1gBABD+///XH5xzzjnnnHPOOad8zjnnnHPOec45HwE=",
    16: "KLUv/WAADwUCAPiRm6Ostr/HztXb4OXo6+3u7evo5eDb1c7Hv7ato5uRH1gBABD+///XH5xzzjnnnHPOOad8zjnnnHPOec45HwE=",
    17: "KLUv/WAAD/UBAOglJCIgHRsZFxUTERAODQwNDhARExUXGRsdICIkJR1YAQAQ/v//1zucc8455zjnnAM//OVzzjnOOeec81wE",
    18: "KLUv/WAAD0UAAAgAAQD894EQ",
    19: "KLUv/WAADzUCALgA2QDeAOIA5gDpAOwA7QDu7QDpAOIA2RmoIH5gLacgDxD+///d0TUdjC+08QYVAbxBRtG8QaVh1xsgJCJmIjESk8BBWiE=",
    20: "KLUv/WAADw0CAIAAFQATABEAEAAOAA0MDhEVFqiAPiAvt7AOEP7//7VpbDEdjC9S1xuUVK03CLm+ngHJnnStN5AZU5RIJjSBg8Rl",
    21: "KLUv/WAAD9UAADgAiP///zg8BQDtToXEDd6HuflAgmkkUF0i",
    22: "KLUv/WAAD9UAADgAiP///zg8BQDtToXEDd6HuflAgmkkUF0i",
    23: "KLUv/WAAD9UAADgAiP///zg8BQDtToXEDd6HuflAgmkkUF0i",
    24: "KLUv/WAAD9UAADgAiP///zg8BQDtToXEDd6HuflAgmkkUF0i",
    25: "KLUv/WAAD9UAADgAiP///zg8BQDtToXEDd6HuflAgmkkUF0i",
    26: "KLUv/WAAD9UAADgAiP///zg8BQDtToXEDd6HuflAgmkkUF0i",
    27: "KLUv/WAAD/UAAFD//vz15caZZjkaClABADzlKU95ylOe8pSnPOWbHw==",
    28: "KLUv/WAADyUBAGiZxuX1/P7//vz15caZDVgBABD+///Xaw6cc8758IdzznFOAg==",
    29: "KLUv/WAAD8UKAPJMLyWg1QH87iUdbH+X8L6t3vt38WDgXjKTfoPZ9oZ4Ox9SKJkyMpNatAtJ80ycJhl2zYRx4FgiTkQ5ghw2NQcjXdsnHkqzPIjfdknMsf8SWZpnEEdyFA2eZkXL31Z7RVBlBe8DQ/DzClklULy2uScPRci0jeu4TcsI1JP0XNCKOeJAVGVdA2xwWRUFOQind/uA80CRNEkR9DgBvy+t2PBIoixMwyxKgngDU4s374B/fEDnG9uLs94641ttpQUtAoDpqFA8kIcIAQBCDhKJLfFMzEQCkQQQALMgxyHf1rIIBx9BD1LT4IPTG39Q+vAHozX+ILTjD741/qDb8QfbGn+Q7fiDuRY0yA7FO4OlS711k5brTLxXQBtrNq+8iz38vuCdu61v+b6/fduT4P/JHGQj7RvU4rd5zJdAv0+biKac6O/9XtTGJbGps90vzaMggS/hqFgI0ho6",
    30: "KLUv/WAADwUBAFhNY3N7f4B/e3NjTQtYAQAQ/v//12sOnHPOza+cc85d",
]
