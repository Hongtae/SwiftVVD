import Foundation
import XCTest
@testable import VVD

final class RasterOrderAttachmentInputTests: XCTestCase {
#if ENABLE_METAL
    func testMetalOverlappingPrimitivesWithinOneDraw() throws {
        let device = try XCTUnwrap(MetalGraphicsDevice())
        guard device.features.contains(.rasterOrderColorAttachmentAccess) else {
            throw XCTSkip("Raster-order color attachment access is unavailable")
        }
        try validate(device: device, backend: "metal", singleDraw: true)
    }

    func testMetalAttachmentOrderingBetweenDraws() throws {
        try validate(device: XCTUnwrap(MetalGraphicsDevice()), backend: "metal", singleDraw: false)
    }
#endif

#if ENABLE_VULKAN
    private func makeVulkanDevice() throws -> VulkanGraphicsDevice {
#if os(macOS)
        let extensions = ["VK_KHR_portability_enumeration"]
#else
        let extensions: [String] = []
#endif
        let instance = try XCTUnwrap(VulkanInstance(
            requiredExtensions: extensions, enableValidation: true, enableDebugUtils: true))
        let device = try XCTUnwrap(VulkanGraphicsDevice(
            instance: instance, physicalDevice: XCTUnwrap(instance.physicalDevices.first),
            requiredExtensions: [], optionalExtensions: []))
        XCTAssertEqual(device.features.contains(.rasterOrderColorAttachmentAccess),
                       device.rasterizationOrderColorAttachmentAccessSupported)
        guard device.dynamicRenderingLocalReadSupported else {
            throw XCTSkip("Dynamic rendering attachment inputs are unavailable")
        }
        return device
    }

    func testVulkanOverlappingPrimitivesWithinOneDraw() throws {
        let device = try makeVulkanDevice()
        guard device.features.contains(.rasterOrderColorAttachmentAccess) else {
            throw XCTSkip("Raster-order color attachment access is unavailable")
        }
        try validate(device: device, backend: "vulkan", singleDraw: true)
    }

    func testVulkanAttachmentOrderingBetweenDraws() throws {
        try validate(device: makeVulkanDevice(), backend: "vulkan", singleDraw: false)
    }
#endif

    private func validate(device: GraphicsDevice, backend: String, singleDraw: Bool) throws {
        if singleDraw {
            XCTAssertTrue(device.features.contains(.rasterOrderColorAttachmentAccess))
        }
        let vertex = try XCTUnwrap(device.makeShaderModule(from: SPIRVModule(
            data: Data(base64Encoded: Self.vertexSPIRV)!, name: "overlap_vertex")!))
        let fragment = try XCTUnwrap(device.makeShaderModule(from: SPIRVModule(
            data: Data(base64Encoded: Self.fragmentSPIRV)!, name: "overlap_fragment")!))
        let pipeline = try XCTUnwrap(device.makeRenderPipelineState(descriptor: .init(
            vertexFunction: vertex.makeFunction(name: "overlap_vertex", stage: .vertex),
            fragmentFunction: fragment.makeFunction(name: "overlap_fragment", stage: .fragment),
            colorAttachments: [.init(index: 0, pixelFormat: .rgba32Float, blendState: .opaque)],
            primitiveTopology: .triangle), reflection: nil))
        let queue = try XCTUnwrap(device.makeCommandQueue(flags: .render))
        let width = 7, height = 5, rowBytes = 256
        for count in [1, 2, 7, 31, 127] {
            let output = try XCTUnwrap(device.makeTexture(descriptor: .init(
                textureType: .type2D, pixelFormat: .rgba32Float, width: width, height: height,
                usage: [.renderTarget, .copySource])))
            let readback = try XCTUnwrap(device.makeBuffer(
                length: rowBytes * height, storageMode: .shared, cpuCacheMode: .defaultCache))
            let command = try XCTUnwrap(queue.makeCommandBuffer())
            let encoder = try XCTUnwrap(command.makeRenderCommandEncoder(descriptor: .init(
                colorAttachments: [.init(renderTarget: output, loadAction: .clear,
                    storeAction: .store, clearColor: AnyColor(0, 0, 0, 0, colorSpace: SRGB.descriptor))])))
            encoder.setRenderPipelineState(pipeline)
            if singleDraw {
                encoder.draw(vertexStart: 0, vertexCount: count * 3, instanceCount: 1, baseInstance: 0)
            } else {
                for primitive in 0..<count {
                    encoder.draw(vertexStart: primitive * 3, vertexCount: 3,
                                 instanceCount: 1, baseInstance: 0)
                }
            }
            encoder.endEncoding()
            let copy = try XCTUnwrap(command.makeCopyCommandEncoder())
            copy.copy(from: output, sourceOffset: .init(layer: 0, level: 0, x: 0, y: 0, z: 0),
                      to: readback, destinationOffset: .init(offset: 0, imageWidth: 16, imageHeight: height),
                      size: .init(width: width, height: height, depth: 1))
            copy.endEncoding()
            var values = [UInt32](repeating: 0, count: 4)
            let factors: [UInt32] = [5, 9, 13, 17], salts: [UInt32] = [1, 3, 5, 7]
            for primitive in 0..<count {
                for channel in 0..<4 {
                    values[channel] = (values[channel] * factors[channel] +
                                       UInt32(primitive + 1) * salts[channel]) & 65535
                }
            }
            var expected = Data(repeating: 0, count: rowBytes * height)
            expected.withUnsafeMutableBytes { bytes in
                for y in 0..<height {
                    for x in 0..<width {
                        for channel in 0..<4 {
                            bytes.storeBytes(of: Float(values[channel]),
                                toByteOffset: y * rowBytes + x * 16 + channel * 4, as: Float.self)
                        }
                    }
                }
            }
            let memory = try XCTUnwrap(readback.contents())
            let completed = DispatchSemaphore(value: 0)
            command.addCompletedHandler { _ in completed.signal() }
            for repetition in 0..<3 {
                memory.initializeMemory(as: UInt8.self, repeating: 0, count: rowBytes * height)
                XCTAssertNoThrow(try command.commit())
                guard completed.wait(timeout: .now() + 30) == .success else {
                    XCTFail("Raster-order command did not complete")
                    return
                }
                let actual = Data(bytes: memory, count: rowBytes * height)
                XCTAssertEqual(actual, expected,
                    "\(backend)/single=\(singleDraw)/count=\(count)/repeat=\(repetition)")
                if let path = ProcessInfo.processInfo.environment["VVD_RASTER_ORDER_CAPTURE_DIRECTORY"] {
                    let directory = URL(fileURLWithPath: path)
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    try actual.write(to: directory.appendingPathComponent(
                        "\(backend)-single-\(singleDraw)-count-\(count)-repeat-\(repetition).bin"))
                }
            }
        }
    }

    // Regenerate with dxc -spirv -O3 -fspv-target-env=vulkan1.3, entry points
    // overlap_vertex/vs_6_0 and overlap_fragment/ps_6_0. Validate with spirv-val.
    private static let shaderSource = """
    struct VertexOutput {
        float4 position : SV_Position;
        nointerpolation uint primitive : TEXCOORD0;
    };
    VertexOutput overlap_vertex(uint index : SV_VertexID) {
        const float2 positions[3] = {float2(-1, -1), float2(3, -1), float2(-1, 3)};
        VertexOutput output;
        output.position = float4(positions[index % 3], 0, 1);
        output.primitive = index / 3;
        return output;
    }
    [[vk::input_attachment_index(0)]] [[vk::binding(7, 0)]]
    SubpassInput<float4> history;
    float4 overlap_fragment(nointerpolation uint primitive : TEXCOORD0) : SV_Target0 {
        uint4 value = uint4(history.SubpassLoad());
        value = (value * uint4(5, 9, 13, 17) +
                 (primitive + 1) * uint4(1, 3, 5, 7)) & 65535u;
        return float4(value);
    }
    """
    private static let vertexSPIRV = "AwIjBwAGAQAAAA4AJAAAAAAAAAARAAIAAQAAAA4AAwAAAAAAAQAAAA8ACgAAAAAAAQAAAG92ZXJsYXBfdmVydGV4AAACAAAAAwAAAAQAAAADAAMABQAAAFgCAAAFAAcABAAAAG91dC52YXIuVEVYQ09PUkQwAAAABQAGAAEAAABvdmVybGFwX3ZlcnRleAAARwAEAAIAAAALAAAAKgAAAEcABAADAAAACwAAAAAAAABHAAMABAAAAA4AAABHAAQABAAAAB4AAAAAAAAAFgADAAUAAAAgAAAAKwAEAAUAAAAGAAAAAACAvxcABAAHAAAABQAAAAIAAAAsAAUABwAAAAgAAAAGAAAABgAAACsABAAFAAAACQAAAAAAQEAsAAUABwAAAAoAAAAJAAAABgAAACwABQAHAAAACwAAAAYAAAAJAAAAFQAEAAwAAAAgAAAAAAAAACsABAAMAAAADQAAAAMAAAArAAQABQAAAA4AAAAAAAAAKwAEAAUAAAAPAAAAAACAPyAABAAQAAAAAQAAAAwAAAAXAAQAEQAAAAUAAAAEAAAAIAAEABIAAAADAAAAEQAAACAABAATAAAAAwAAAAwAAAATAAIAFAAAACEAAwAVAAAAFAAAABwABAAWAAAABwAAAA0AAAAgAAQAFwAAAAcAAAAWAAAAIAAEABgAAAAHAAAABwAAADsABAAQAAAAAgAAAAEAAAA7AAQAEgAAAAMAAAADAAAAOwAEABMAAAAEAAAAAwAAACwABgAWAAAAGQAAAAgAAAAKAAAACwAAADYABQAUAAAAAQAAAAAAAAAVAAAA+AACABoAAAA7AAQAFwAAABsAAAAHAAAAPQAEAAwAAAAcAAAAAgAAAD4AAwAbAAAAGQAAAIkABQAMAAAAHQAAABwAAAANAAAAQQAFABgAAAAeAAAAGwAAAB0AAAA9AAQABwAAAB8AAAAeAAAAUQAFAAUAAAAgAAAAHwAAAAAAAABRAAUABQAAACEAAAAfAAAAAQAAAFAABwARAAAAIgAAACAAAAAhAAAADgAAAA8AAACGAAUADAAAACMAAAAcAAAADQAAAD4AAwADAAAAIgAAAD4AAwAEAAAAIwAAAP0AAQA4AAEA"
    private static let fragmentSPIRV = "AwIjBwAGAQAAAA4AKgAAAAAAAAARAAIAAQAAABEAAgAoAAAADgADAAAAAAABAAAADwALAAQAAAABAAAAb3ZlcmxhcF9mcmFnbWVudAAAAAACAAAAAwAAAAQAAAAQAAMAAQAAAAcAAAADAAMABQAAAFgCAAAFAAcABQAAAHR5cGUuc3VicGFzcy5pbWFnZQAABQAEAAQAAABoaXN0b3J5AAUABwACAAAAaW4udmFyLlRFWENPT1JEMAAAAAAFAAcAAwAAAG91dC52YXIuU1ZfVGFyZ2V0MAAABQAHAAEAAABvdmVybGFwX2ZyYWdtZW50AAAAAEcABAAEAAAAKwAAAAAAAABHAAMAAgAAAA4AAABHAAQAAgAAAB4AAAAAAAAARwAEAAMAAAAeAAAAAAAAAEcABAAEAAAAIgAAAAAAAABHAAQABAAAACEAAAAHAAAAFQAEAAYAAAAgAAAAAQAAACsABAAGAAAABwAAAAAAAAAXAAQACAAAAAYAAAACAAAALAAFAAgAAAAJAAAABwAAAAcAAAAVAAQACgAAACAAAAAAAAAAKwAEAAoAAAALAAAABQAAACsABAAKAAAADAAAAAkAAAArAAQACgAAAA0AAAANAAAAKwAEAAoAAAAOAAAAEQAAABcABAAPAAAACgAAAAQAAAAsAAcADwAAABAAAAALAAAADAAAAA0AAAAOAAAAKwAEAAoAAAARAAAAAQAAACsABAAKAAAAEgAAAAMAAAArAAQACgAAABMAAAAHAAAALAAHAA8AAAAUAAAAEQAAABIAAAALAAAAEwAAACsABAAKAAAAFQAAAP//AAAsAAcADwAAABYAAAAVAAAAFQAAABUAAAAVAAAAFgADABcAAAAgAAAAGQAJAAUAAAAXAAAABgAAAAIAAAAAAAAAAAAAAAIAAAAAAAAAIAAEABgAAAAAAAAABQAAACAABAAZAAAAAQAAAAoAAAAXAAQAGgAAABcAAAAEAAAAIAAEABsAAAADAAAAGgAAABMAAgAcAAAAIQADAB0AAAAcAAAAOwAEABgAAAAEAAAAAAAAADsABAAZAAAAAgAAAAEAAAA7AAQAGwAAAAMAAAADAAAANgAFABwAAAABAAAAAAAAAB0AAAD4AAIAHgAAAD0ABAAKAAAAHwAAAAIAAAA9AAQABQAAACAAAAAEAAAAYgAGABoAAAAhAAAAIAAAAAkAAAAAAAAAbQAEAA8AAAAiAAAAIQAAAIQABQAPAAAAIwAAACIAAAAQAAAAgAAFAAoAAAAkAAAAHwAAABEAAABQAAcADwAAACUAAAAkAAAAJAAAACQAAAAkAAAAhAAFAA8AAAAmAAAAJQAAABQAAACAAAUADwAAACcAAAAjAAAAJgAAAMcABQAPAAAAKAAAACcAAAAWAAAAcAAEABoAAAApAAAAKAAAAD4AAwADAAAAKQAAAP0AAQA4AAEA"
}
