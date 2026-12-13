#if ENABLE_METAL
import Foundation
import Metal
import Synchronization
import XCTest
@testable import VVD

private final class MetalSnapshotStore: PipelineCacheStorage {
    struct State {
        var data: Data?
        var loads: [String] = []
        var saves: [String] = []
    }

    let state: Mutex<State>
    let fail: Bool

    init(data: Data? = nil, fail: Bool = false) {
        state = Mutex(State(data: data))
        self.fail = fail
    }

    func load(api: GraphicsAPI, deviceID: String) throws -> Data? {
        XCTAssertEqual(api, .metal)
        return try state.withLock {
            $0.loads.append(deviceID)
            if fail { throw CocoaError(.fileReadUnknown) }
            return $0.data
        }
    }

    func save(_ data: Data, api: GraphicsAPI, deviceID: String) throws {
        XCTAssertEqual(api, .metal)
        try state.withLock {
            $0.saves.append(deviceID)
            if fail { throw CocoaError(.fileWriteUnknown) }
            $0.data = data
        }
    }
}

final class MetalPipelineCacheTests: XCTestCase {
    private func withDevice(_ store: MetalSnapshotStore, expectSave: Bool = true,
                            _ body: (MetalGraphicsDevice) throws -> Void) throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Metal is unavailable") }
        var context = makeGraphicsDeviceContext(api: .metal, pipelineCache: store)
        weak let device = context?.device as? MetalGraphicsDevice
        let key = try XCTUnwrap(device?.device.architecture.name)
        try autoreleasepool { try body(try XCTUnwrap(device)) }
        XCTAssertEqual(store.state.withLock { $0.loads }, [key])
        XCTAssertTrue(store.state.withLock { $0.saves.isEmpty })
        context = nil
        XCTAssertNil(device)
        XCTAssertEqual(store.state.withLock { $0.saves }, expectSave ? [key] : [])
    }

    private func function(_ name: String, stage: ShaderStage,
                          device: MetalGraphicsDevice) throws -> MetalShaderFunction {
        let module = try XCTUnwrap(device.makeShaderModule(from: BufferPurgeabilityShaderFixtures.shader(name)))
        return try XCTUnwrap(module.makeFunction(name: "main", stage: stage) as? MetalShaderFunction)
    }

    func testRetainedSnapshotSurvivesTeardownAndExtendsBothPipelineKinds() throws {
        let cold = MetalSnapshotStore()
        let compute = MTLComputePipelineDescriptor()
        let render = MTLRenderPipelineDescriptor()
        try withDevice(cold) { device in
            let shader = try function("compute", stage: .compute, device: device)
            let descriptor = ComputePipelineDescriptor(computeFunction: shader)
            var reflection = PipelineReflection()
            _ = try XCTUnwrap(device.makeComputePipelineState(descriptor: descriptor, reflection: &reflection))
            XCTAssertFalse(reflection.resources.isEmpty)
            _ = try XCTUnwrap(device.makeComputePipelineState(descriptor: descriptor))
            compute.computeFunction = shader.function
        }

        let saved = try XCTUnwrap(cold.state.withLock { $0.data })
        XCTAssertFalse(saved.isEmpty)
        let warm = MetalSnapshotStore(data: saved)
        try withDevice(warm) { device in
            let vertex = try function("vertex", stage: .vertex, device: device)
            let fragment = try function("fragment", stage: .fragment, device: device)
            let descriptor = RenderPipelineDescriptor(
                vertexFunction: vertex, fragmentFunction: fragment,
                vertexDescriptor: .init(attributes: [.init(format: .float2, offset: 0, bufferIndex: 0, location: 0)],
                                        layouts: [.init(stepRate: .vertex, stride: 8)]),
                colorAttachments: [.init(index: 0, pixelFormat: .rgba8Unorm, blendState: .opaque)],
                primitiveTopology: .triangle)
            var reflection = PipelineReflection()
            _ = try XCTUnwrap(device.makeRenderPipelineState(descriptor: descriptor, reflection: &reflection))
            XCTAssertFalse(reflection.resources.isEmpty)
            _ = try XCTUnwrap(device.makeRenderPipelineState(descriptor: descriptor))
            render.vertexFunction = vertex.function
            render.fragmentFunction = fragment.function
            render.colorAttachments[0].pixelFormat = .rgba8Unorm
            let layout = MTLVertexDescriptor()
            let index = vertex.bindings.inputAttributeIndexOffset
            layout.attributes[0].format = .float2
            layout.attributes[0].bufferIndex = index
            layout.layouts[index].stride = 8
            render.vertexDescriptor = layout
        }

        // Only the first device registered compute. The second must preserve it.
        let data = try XCTUnwrap(warm.state.withLock { $0.data })
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try data.write(to: url)
        let descriptor = MTLBinaryArchiveDescriptor()
        descriptor.url = url
        let native = try XCTUnwrap(compute.computeFunction?.device)
        let archive = try native.makeBinaryArchive(descriptor: descriptor)
        compute.binaryArchives = [archive]
        render.binaryArchives = [archive]
        _ = try native.makeComputePipelineState(descriptor: compute, options: .failOnBinaryArchiveMiss, reflection: nil)
        _ = try native.makeRenderPipelineState(descriptor: render, options: .failOnBinaryArchiveMiss, reflection: nil)
    }

    func testUnusedDeviceSkipsStorageWrite() throws {
        try withDevice(MetalSnapshotStore(), expectSave: false) { _ in }
    }

    func testConcurrentCreationPublishesOneSnapshotAtTeardown() throws {
        let store = MetalSnapshotStore()
        try withDevice(store) { device in
            let shader = try function("compute", stage: .compute, device: device)
            let descriptor = ComputePipelineDescriptor(computeFunction: shader)
            DispatchQueue.concurrentPerform(iterations: 8) { _ in
                autoreleasepool {
                    XCTAssertNotNil(device.makeComputePipelineState(descriptor: descriptor))
                }
            }
        }
        XCTAssertFalse(try XCTUnwrap(store.state.withLock { $0.data }).isEmpty)
    }

    func testInvalidSnapshotAndThrowingStoreAllowPipelineCreation() throws {
        let invalid = Data(repeating: 0xff, count: 32)
        for store in [MetalSnapshotStore(data: invalid), MetalSnapshotStore(fail: true)] {
            try withDevice(store) { device in
                let shader = try function("compute", stage: .compute, device: device)
                _ = try XCTUnwrap(device.makeComputePipelineState(descriptor: .init(computeFunction: shader)))
            }
            if !store.fail {
                XCTAssertNotEqual(try XCTUnwrap(store.state.withLock { $0.data }), invalid)
            }
        }
    }
}
#endif
