#if ENABLE_VULKAN
import Foundation
import Synchronization
import XCTest
@testable import VVD

private final class SnapshotStore: PipelineCacheStorage {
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
        XCTAssertEqual(api, .vulkan)
        return try state.withLock {
            $0.loads.append(deviceID)
            if fail { throw CocoaError(.fileReadUnknown) }
            return $0.data
        }
    }

    func save(_ data: Data, api: GraphicsAPI, deviceID: String) throws {
        XCTAssertEqual(api, .vulkan)
        try state.withLock {
            $0.saves.append(deviceID)
            if fail { throw CocoaError(.fileWriteUnknown) }
            $0.data = data
        }
    }
}

final class VulkanPipelineCacheTests: XCTestCase {
    @MainActor
    private func withDevice(_ store: SnapshotStore, expectSave: Bool = true,
                            _ body: (VulkanGraphicsDevice) throws -> Void) async throws {
        let previousTasks = Set(detachedServiceTasks.keys)
#if os(macOS)
        let instance = try XCTUnwrap(VulkanInstance(requiredExtensions: ["VK_KHR_portability_enumeration"],
                                                    enableValidation: true, enableDebugUtils: true))
        var device: VulkanGraphicsDevice? = instance.makeDevice(pipelineCache: store)
#else
        var device = makeGraphicsDeviceContext(api: .vulkan, pipelineCache: store)?.device as? VulkanGraphicsDevice
#endif
        let deviceID = try XCTUnwrap(device?.physicalDevice.registryID)
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while Set(detachedServiceTasks.keys).subtracting(previousTasks).isEmpty,
              ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        let tasks = Set(detachedServiceTasks.keys).subtracting(previousTasks)
        XCTAssertFalse(tasks.isEmpty)
        let result = Result { try body(try XCTUnwrap(device)) }
        XCTAssertEqual(store.state.withLock { $0.loads }, [deviceID])
        XCTAssertTrue(store.state.withLock { $0.saves.isEmpty })
        device = nil
        let finish = ContinuousClock.now.advanced(by: .seconds(5))
        while !Set(detachedServiceTasks.keys).isDisjoint(with: tasks),
              ContinuousClock.now < finish {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(Set(detachedServiceTasks.keys).isDisjoint(with: tasks))
        XCTAssertEqual(store.state.withLock { $0.saves }, expectSave ? [deviceID] : [])
        try result.get()
    }

    private func compute(_ device: VulkanGraphicsDevice) throws {
        let shader = try XCTUnwrap(device.makeShaderModule(from: BufferPurgeabilityShaderFixtures.shader("compute")))
        _ = try XCTUnwrap(device.makeComputePipelineState(descriptor: .init(
            computeFunction: shader.makeFunction(name: "main", stage: .compute))))
    }

    private func render(_ device: VulkanGraphicsDevice) throws {
        let vertex = try XCTUnwrap(device.makeShaderModule(from: BufferPurgeabilityShaderFixtures.shader("vertex")))
        let fragment = try XCTUnwrap(device.makeShaderModule(from: BufferPurgeabilityShaderFixtures.shader("fragment")))
        _ = try XCTUnwrap(device.makeRenderPipelineState(descriptor: .init(
            vertexFunction: vertex.makeFunction(name: "main", stage: .vertex),
            fragmentFunction: fragment.makeFunction(name: "main", stage: .fragment),
            vertexDescriptor: .init(attributes: [.init(format: .float2, offset: 0, bufferIndex: 0, location: 0)],
                                    layouts: [.init(stepRate: .vertex, stride: 8)]),
            colorAttachments: [.init(index: 0, pixelFormat: .rgba8Unorm, blendState: .opaque)],
            primitiveTopology: .triangle)))
    }

    @MainActor
    func testColdComputeAndWarmRenderSaveOncePerDevice() async throws {
        let cold = SnapshotStore()
        try await withDevice(cold) { device in
            try compute(device)
            try compute(device)
        }
        let snapshot = try XCTUnwrap(cold.state.withLock { $0.data })
        let warm = SnapshotStore(data: snapshot)
        try await withDevice(warm) { device in
            XCTAssertTrue(device.acceptsPipelineCache(snapshot))
            XCTAssertFalse(device.acceptsPipelineCache(snapshot.prefix(31)))
            for index in [0, 4, 8, 12, 16, 31] {
                var invalid = snapshot
                invalid[index] ^= 1
                XCTAssertFalse(device.acceptsPipelineCache(invalid))
            }
            try render(device)
            try render(device)
        }
        XCTAssertNotNil(warm.state.withLock { $0.data })
    }

    @MainActor
    func testUnusedDeviceSkipsStorageWrite() async throws {
        try await withDevice(SnapshotStore(), expectSave: false) { _ in }
    }

    @MainActor
    func testInvalidInputAndThrowingStoreAllowPipelineCreation() async throws {
        let invalid = SnapshotStore(data: Data(repeating: 0xff, count: 32))
        try await withDevice(invalid) { try compute($0) }
        XCTAssertNotEqual(invalid.state.withLock { $0.data }, Data(repeating: 0xff, count: 32))
        try await withDevice(SnapshotStore(fail: true)) { try compute($0) }
    }
}
#endif
