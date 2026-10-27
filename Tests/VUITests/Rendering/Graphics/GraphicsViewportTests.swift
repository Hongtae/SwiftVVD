import XCTest
import VVD
@testable import VUI

final class GraphicsViewportTests: XCTestCase {
    @MainActor
    func testIndexedStripRestartSeparatesPrimitivesForBothIndexWidths() async throws {
        try await withGraphicsTestDeviceContext { device in
            let resources = Bundle.module.bundleURL.deletingLastPathComponent()
                .appendingPathComponent(Bundle.module.bundleURL.lastPathComponent
                    .replacingOccurrences(of: "VUITests", with: "VUI"))
            let bundle = try XCTUnwrap(Bundle(url: resources))
            func function(_ name: String) throws -> VVD.ShaderFunction {
                let url = try XCTUnwrap(bundle.url(forResource: name, withExtension: "spv", subdirectory: "SPIRV"))
                let shader = try XCTUnwrap(VVD.SPIRVModule(data: Data(contentsOf: url), name: name))
                let module = try XCTUnwrap(device.device.makeShaderModule(from: shader))
                return try XCTUnwrap(module.makeFunction(name: module.functionNames.first!.name, stage: module.functionNames.first!.stage))
            }
            var descriptor = RenderPipelineDescriptor()
            descriptor.vertexFunction = try function("default_vertex.vert")
            descriptor.fragmentFunction = try function("vertex_color.frag")
            descriptor.primitiveTopology = .triangleStrip
            descriptor.colorAttachments = [.init(index: 0, pixelFormat: .rgba8Unorm, blendState: .opaque)]
            descriptor.vertexDescriptor.attributes = [
                .init(format: .float2, offset: 0, bufferIndex: 0, location: 0),
                .init(format: .float2, offset: 8, bufferIndex: 0, location: 1),
                .init(format: .float4, offset: 16, bufferIndex: 0, location: 2)
            ]
            descriptor.vertexDescriptor.layouts = [.init(stepRate: .vertex, stride: MemoryLayout<_Vertex>.stride)]
            let state = try XCTUnwrap(device.device.makeRenderPipelineState(descriptor: descriptor, reflection: nil))
            let positions: [Float2] = [(-0.8, 0.8), (-0.2, 0.8), (-0.8, 0.2), (-0.2, 0.2),
                                       (0.2, -0.2), (0.8, -0.2), (0.2, -0.8), (0.8, -0.8)]
            let vertices = positions.map { _Vertex(position: $0, texcoord: (0, 0), color: (0, 1, 0, 1)) }
            var reference: [UInt8]?
            for wide in [false, true] {
                for restarted in [false, true] {
                    let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
                    let context = try XCTUnwrap(GraphicsContext(sceneResources: SceneResources(),
                        environment: .init(), viewport: CGRect(x: 0, y: 0, width: 24, height: 24),
                        contentOffset: .zero, contentScaleFactor: 1,
                        resolution: CGSize(width: 24, height: 24), commandBuffer: commands))
                    let texture = try XCTUnwrap(device.device.makeTexture(descriptor: .init(
                        textureType: .type2D, pixelFormat: .rgba8Unorm, width: 24, height: 24,
                        usage: [.renderTarget, .sampled, .copySource])))
                    let pass = try XCTUnwrap(context.beginRenderPass(viewport: context.viewport,
                        renderTarget: texture, loadAction: .clear, clearColor: .clear,
                        useStencil: false, useMSAA: false))
                    let points = try XCTUnwrap(context.makeBuffer(vertices))
                    var indices: [UInt32] = [0, 1, 2, 3]
                    if restarted { indices.append(wide ? .max : UInt32(UInt16.max)) }
                    indices.append(contentsOf: [4, 5, 6, 7])
                    let buffer = try XCTUnwrap(wide ? context.makeBuffer(indices)
                        : context.makeBuffer(indices.map { UInt16($0) }))
                    pass.encoder.setRenderPipelineState(state)
                    pass.encoder.setCullMode(.none)
                    pass.encoder.setVertexBuffer(points.buffer, offset: points.offset, index: 0)
                    for draw in 0..<(restarted ? 1 : 2) {
                        pass.encoder.drawIndexed(indexCount: restarted ? 9 : 4,
                            indexType: wide ? .uint32 : .uint16, indexBuffer: buffer.buffer,
                            indexBufferOffset: buffer.offset + draw * 4 * (wide ? 4 : 2),
                            instanceCount: 1, baseVertex: 0, baseInstance: 0)
                    }
                    pass.end()
                    let completed = expectation(description: "strip restart readback")
                    commands.addCompletedHandler { _ in completed.fulfill() }
                    XCTAssertNoThrow(try commands.commit())
                    wait(for: [completed], timeout: 10)
                    let pixels = try readGraphicsRGBA8(texture, device: device)
                    if let reference { XCTAssertEqual(pixels, reference) }
                    else { reference = pixels }
                    for coordinate in [4, 19] {
                        let offset = (coordinate * 24 + coordinate) * 4
                        XCTAssertEqual(Array(pixels[offset..<offset + 4]), [0, 255, 0, 255])
                    }
                    let center = (12 * 24 + 12) * 4
                    XCTAssertEqual(Array(pixels[center..<center + 4]), [0, 0, 0, 0])
                }
            }
        }
    }

}
