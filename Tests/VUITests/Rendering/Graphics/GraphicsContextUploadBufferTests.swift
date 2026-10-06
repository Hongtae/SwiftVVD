import XCTest
import VVD
@testable import VUI

final class GraphicsContextUploadBufferTests: XCTestCase {
    private final class BufferMetrics {
        var lengthReads = 0
        var contentsReads = 0
        var flushes = 0
        var released = false
    }

    private final class TestBuffer: GPUBuffer, @unchecked Sendable {
        let device: GraphicsDevice
        let metrics: BufferMetrics
        private let capacity: Int
        private let storage: UnsafeMutableRawPointer?

        init(device: GraphicsDevice, length: Int, mapped: Bool, metrics: BufferMetrics) {
            self.device = device
            self.capacity = length
            self.metrics = metrics
            self.storage = mapped
                ? UnsafeMutableRawPointer.allocate(byteCount: length, alignment: 4096)
                : nil
        }

        deinit {
            storage?.deallocate()
            metrics.released = true
        }

        var length: Int {
            metrics.lengthReads += 1
            return capacity
        }

        func contents() -> UnsafeMutableRawPointer? {
            metrics.contentsReads += 1
            return storage
        }

        func flush() { metrics.flushes += 1 }
    }

    private final class TestDevice: GraphicsDevice, @unchecked Sendable {
        enum Allocation {
            case mapped(extraCapacity: Int = 0)
            case unmapped
            case failure
        }

        let name = "Upload buffer test device"
        let features: GraphicsDeviceFeatures = []
        var allocations: [Allocation] = []
        var requests: [(length: Int, storageMode: StorageMode, cpuCacheMode: CPUCacheMode)] = []
        var metrics: [BufferMetrics] = []
        var indexRequests = 0
        var indexMetrics: [BufferMetrics] = []

        func makeBuffer(length: Int, storageMode: StorageMode,
                        cpuCacheMode: CPUCacheMode) -> GPUBuffer? {
            // Keep the arena failure schedule independent of Device-owned
            // immutable index storage, which is allocated when a Frame starts.
            if length == 412 {
                indexRequests += 1
                let metric = BufferMetrics()
                indexMetrics.append(metric)
                return TestBuffer(device: self, length: length, mapped: true, metrics: metric)
            }
            let index = requests.count
            requests.append((length, storageMode, cpuCacheMode))
            let allocation = index < allocations.count ? allocations[index] : .mapped()
            let mapped: Bool
            let extraCapacity: Int
            switch allocation {
            case .failure: return nil
            case .unmapped:
                mapped = false
                extraCapacity = 0
            case .mapped(let extra):
                mapped = true
                extraCapacity = extra
            }
            let metric = BufferMetrics()
            metrics.append(metric)
            return TestBuffer(device: self, length: length + extraCapacity,
                              mapped: mapped, metrics: metric)
        }

        func makeCommandQueue(flags: CommandQueueFlags) -> CommandQueue? { nil }
        func makeShaderModule(from: VVD.SPIRVModule) -> ShaderModule? { nil }
        func makeShaderBindingSet(layout: ShaderBindingSetLayout) -> ShaderBindingSet? { nil }
        func makeRenderPipelineState(descriptor: RenderPipelineDescriptor,
                                     reflection: UnsafeMutablePointer<PipelineReflection>?) -> RenderPipelineState? { nil }
        func makeComputePipelineState(descriptor: ComputePipelineDescriptor,
                                      reflection: UnsafeMutablePointer<PipelineReflection>?) -> ComputePipelineState? { nil }
        func makeDepthStencilState(descriptor: DepthStencilDescriptor) -> DepthStencilState? { nil }
        func makeTexture(descriptor: TextureDescriptor) -> Texture? { nil }
        func makeTransientRenderTarget(type: TextureType, pixelFormat: PixelFormat,
                                       width: Int, height: Int, depth: Int,
                                       sampleCount: Int) -> Texture? { nil }
        func makeSamplerState(descriptor: SamplerDescriptor) -> SamplerState? { nil }
        func makeEvent() -> GPUEvent? { nil }
        func makeSemaphore() -> GPUSemaphore? { nil }
    }

    private func assertUploaded(_ slice: RBBufferRegion, equals bytes: [UInt8],
                                file: StaticString = #filePath, line: UInt = #line) throws {
        let copied = try withExtendedLifetime(slice.buffer) {
            let contents = try XCTUnwrap(slice.buffer.contents(), file: file, line: line)
            return Array(UnsafeRawBufferPointer(
                start: contents.advanced(by: slice.offset), count: bytes.count
            ))
        }
        XCTAssertEqual(copied, bytes, file: file, line: line)
    }

    func testArenaReusesMappingAndLengthWhileFlushingEveryCopy() throws {
        let device = TestDevice()
        let owner = RBDevice(device: device)
        let frame = RBRenderFrame(device: owner.rbDevice)
        let arena = RenderUploadBufferArena(frame: frame)
        defer { withExtendedLifetime((owner, frame)) {} }
        let empty: [UInt8] = []
        XCTAssertNil(empty.withUnsafeBytes { arena.copy($0, alignment: 1) })
        XCTAssertTrue(device.requests.isEmpty)

        var uploads: [(RBBufferRegion, [UInt8])] = []
        var previousEnd = 0
        for index in 0..<32 {
            let bytes = (0..<(19 + index)).map { UInt8($0 + index) }
            let alignment = 1 << (index % 7)
            let expectedAlignment = max(16, alignment)
            let expectedOffset = (previousEnd + expectedAlignment - 1) & ~(expectedAlignment - 1)
            let slice = try XCTUnwrap(bytes.withUnsafeBytes {
                arena.copy($0, alignment: alignment)
            })
            XCTAssertEqual(slice.offset, expectedOffset)
            previousEnd = slice.offset + bytes.count
            uploads.append((slice, bytes))
        }

        XCTAssertEqual(device.requests.map(\.length), [256 * 1024])
        XCTAssertTrue(device.requests.allSatisfy {
            $0.storageMode == .shared && $0.cpuCacheMode == .writeCombined
        })
        XCTAssertEqual(device.metrics[0].lengthReads, 1)
        XCTAssertEqual(device.metrics[0].contentsReads, 1)
        XCTAssertEqual(device.metrics[0].flushes, uploads.count)
        // Explicit readback below is separate from the arena's mapping queries.
        for (slice, bytes) in uploads {
            XCTAssertTrue(slice.buffer === uploads[0].0.buffer)
            try assertUploaded(slice, equals: bytes)
        }
    }

    func testArenaRolloverUsesActualCapacityAndPreservesOversizedSlices() throws {
        let device = TestDevice()
        device.allocations = [.mapped(extraCapacity: 64)]
        let owner = RBDevice(device: device)
        let frame = RBRenderFrame(device: owner.rbDevice)
        let arena = RenderUploadBufferArena(frame: frame)
        defer { withExtendedLifetime((owner, frame)) {} }
        let counts = [262144, 64, 1, 262145, 64]
        let offsets = [0, 262144, 0, 0, 262160]
        var uploads: [(RBBufferRegion, [UInt8])] = []
        for (index, count) in counts.enumerated() {
            let bytes = [UInt8](repeating: UInt8(index + 1), count: count)
            let slice = try XCTUnwrap(bytes.withUnsafeBytes { arena.copy($0, alignment: 16) })
            XCTAssertEqual(slice.offset, offsets[index])
            uploads.append((slice, bytes))
        }
        XCTAssertEqual(device.requests.map(\.length), [262144, 262144, 266240])
        XCTAssertEqual(device.metrics.map(\.lengthReads), [1, 1, 1])
        XCTAssertEqual(device.metrics.map(\.contentsReads), [1, 1, 1])
        XCTAssertEqual(device.metrics.map(\.flushes), [2, 1, 2])
        XCTAssertTrue(uploads[0].0.buffer === uploads[1].0.buffer)
        XCTAssertFalse(uploads[1].0.buffer === uploads[2].0.buffer)
        XCTAssertFalse(uploads[2].0.buffer === uploads[3].0.buffer)
        XCTAssertTrue(uploads[3].0.buffer === uploads[4].0.buffer)
        for (slice, bytes) in uploads { try assertUploaded(slice, equals: bytes) }
    }

    func testArenaAllocationAndMappingFailuresKeepExistingStorageUsable() throws {
        let device = TestDevice()
        device.allocations = [.mapped(), .failure, .unmapped, .mapped()]
        let owner = RBDevice(device: device)
        let frame = RBRenderFrame(device: owner.rbDevice)
        let arena = RenderUploadBufferArena(frame: frame)
        defer { withExtendedLifetime((owner, frame)) {} }
        let firstBytes = [UInt8](repeating: 7, count: 16)
        let first = try XCTUnwrap(firstBytes.withUnsafeBytes { arena.copy($0, alignment: 16) })
        let largeBytes = [UInt8](repeating: 9, count: 262145)
        XCTAssertNil(largeBytes.withUnsafeBytes { arena.copy($0, alignment: 16) })
        XCTAssertNil(largeBytes.withUnsafeBytes { arena.copy($0, alignment: 16) })
        XCTAssertTrue(device.metrics[1].released)
        XCTAssertEqual(device.metrics[1].contentsReads, 1)
        XCTAssertEqual(device.metrics[1].lengthReads, 0)
        XCTAssertEqual(device.metrics[1].flushes, 0)

        let smallBytes = [UInt8](repeating: 8, count: 32)
        let small = try XCTUnwrap(smallBytes.withUnsafeBytes { arena.copy($0, alignment: 16) })
        XCTAssertTrue(first.buffer === small.buffer)
        XCTAssertEqual(small.offset, 16)
        let large = try XCTUnwrap(largeBytes.withUnsafeBytes { arena.copy($0, alignment: 16) })
        XCTAssertFalse(first.buffer === large.buffer)
        XCTAssertEqual(large.offset, 0)
        XCTAssertEqual(device.requests.count, 4)
        XCTAssertEqual(device.metrics.map(\.flushes), [2, 0, 1])
        try assertUploaded(first, equals: firstBytes)
        try assertUploaded(small, equals: smallBytes)
        try assertUploaded(large, equals: largeBytes)
    }

    func testFrameOwnsUploadedBufferWhileArenaAndRegionBorrowIt() throws {
        let device = TestDevice()
        let owner = RBDevice(device: device)
        defer { withExtendedLifetime(owner) {} }
        var frame: RBRenderFrame? = .init(device: owner.rbDevice)
        var arena: RenderUploadBufferArena? = .init(frame: frame!)
        let bytes: [UInt8] = [2, 3, 5, 7]
        let region = try XCTUnwrap(arena!.copy(bytes))
        weak var buffer = region.resource
        XCTAssertEqual(region.size, bytes.count)
        XCTAssertEqual(frame!.bufferSnapshot.count, 2)
        XCTAssertNil(frame!.bufferSnapshot[0])
        XCTAssertEqual(frame!.bufferID(region.resource), 1)
        XCTAssertEqual(frame!.bufferSnapshot.count, 2)
        arena = nil
        XCTAssertNotNil(buffer)
        try assertUploaded(region, equals: bytes)
        frame = nil
        // A surviving region must not extend the wrapper or GPU object's lifetime.
        XCTAssertNil(buffer)
        XCTAssertTrue(device.metrics[0].released)
        withExtendedLifetime(region) {}
    }

    func testFrameTableGrowthPreservesCapturedPrefixesWithoutRetainingCopies() throws {
        let device = TestDevice()
        let owner = RBDevice(device: device)
        defer { withExtendedLifetime(owner) {} }
        var frame: RBRenderFrame? = .init(device: owner.rbDevice)
        var snapshots: [RBSharedVector<Unmanaged<RBBuffer>?>.Snapshot] = []
        var weakBuffers: [WeakObject<RBBuffer>] = []
        for index in 1...96 {
            let gpu = try XCTUnwrap(device.makeBuffer(length: 64, storageMode: .shared,
                                                      cpuCacheMode: .defaultCache))
            let buffer = try XCTUnwrap(RBBuffer(buffer: gpu))
            weakBuffers.append(WeakObject(buffer))
            XCTAssertEqual(frame!.bufferID(buffer), UInt32(index))
            XCTAssertEqual(frame!.bufferID(buffer), UInt32(index))
            snapshots.append(frame!.bufferSnapshot)
        }
        for (index, snapshot) in snapshots.enumerated() {
            XCTAssertEqual(snapshot.count, index + 2)
            XCTAssertNil(snapshot[0])
            for entry in 1..<snapshot.count {
                XCTAssertTrue(snapshot[entry]!.takeUnretainedValue() === weakBuffers[entry - 1].value)
            }
        }
        XCTAssertTrue(weakBuffers.allSatisfy { $0.value != nil })
        frame = nil
        XCTAssertTrue(weakBuffers.allSatisfy { $0.value == nil })
        XCTAssertTrue(device.metrics.allSatisfy(\.released))
        withExtendedLifetime(snapshots) {}
    }

    private final class WeakObject<T: AnyObject> {
        weak var value: T?
        init(_ value: T) { self.value = value }
    }

    func testLogicalDevicesKeepIndependentFrameCountersOnTheSameGPU() {
        let gpu = TestDevice()
        let first = RBDevice(device: gpu)
        let second = RBDevice(device: gpu)
        let a = RBRenderFrame(device: first.rbDevice)
        let b = RBRenderFrame(device: first.rbDevice)
        let c = RBRenderFrame(device: second.rbDevice)
        XCTAssertEqual(a.frameID, 1)
        XCTAssertEqual(b.frameID, 2)
        XCTAssertEqual(c.frameID, 1)
        XCTAssertEqual(gpu.indexRequests, 2)
        XCTAssertFalse(first.rbDevice.indexBuffer === second.rbDevice.indexBuffer)
        XCTAssertEqual(first.rbDevice.indexBuffer?.frameID, 0)
        XCTAssertEqual(first.rbDevice.indexBuffer?.index, 0)
        withExtendedLifetime((first, second, a, b, c)) {}
    }

    func testSharedIndexBufferHasDeviceStorageAndFrameRegistrationLifetime() throws {
        let gpu = TestDevice()
        var owner: RBDevice? = RBDevice(device: gpu)
        var frame: RBRenderFrame? = RBRenderFrame(device: owner!.rbDevice)
        XCTAssertEqual(gpu.indexRequests, 1)
        XCTAssertEqual(frame!.bufferSnapshot.count, 1, "Creation does not register an unused resource")
        let regions = owner!.rbDevice.indexRegions
        XCTAssertEqual(regions.map(\.offset), [0, 128, 256, 384, 404])
        XCTAssertEqual(regions.map(\.size), [128, 126, 128, 20, 8])
        let values = regions.map {
            Array(UnsafeBufferPointer(start: $0.resource.contents.advanced(by: $0.offset)
                .assumingMemoryBound(to: UInt16.self), count: $0.size / 2))
        }
        XCTAssertEqual(values[0], Array(0..<64))
        let triangles: [UInt16] = (0..<63).map { index in
            UInt16((index / 3) * 4 + [1, 0, 2][index % 3])
        }
        XCTAssertEqual(values[1], triangles)
        XCTAssertEqual(Array(values[2].prefix(9)), [1, 0, 2, 3, .max, 5, 4, 6, 7])
        XCTAssertEqual(Array(values[2].suffix(4)), [49, 48, 50, 51])
        XCTAssertEqual(values[3], [4, 0, 5, 1, 6, 2, 7, 3, 4, 0])
        XCTAssertEqual(values[4], [5, 4, 6, 7])
        XCTAssertEqual(gpu.indexMetrics[0].flushes, 1)
        weak var buffer = regions[2].resource
        XCTAssertEqual(frame!.bufferID(regions[2].resource), 1)
        XCTAssertEqual(frame!.bufferID(regions[4].resource), 1)
        XCTAssertEqual(frame!.bufferSnapshot.count, 2)
        frame = nil
        XCTAssertNotNil(buffer, "The Device retains the immutable storage across frames")
        frame = RBRenderFrame(device: owner!.rbDevice)
        XCTAssertEqual(frame!.bufferID(regions[2].resource), 1)
        XCTAssertEqual(buffer?.frameID, frame!.frameID)
        XCTAssertEqual(gpu.indexRequests, 1)
        frame = nil
        owner = nil
        XCTAssertNil(buffer)
        XCTAssertTrue(gpu.indexMetrics[0].released)
        withExtendedLifetime(regions) {}
    }

    func testResourceStampPropagatesToParentWithoutRegisteringParent() throws {
        let device = TestDevice()
        let gpu = try XCTUnwrap(device.makeBuffer(length: 64, storageMode: .shared,
                                                  cpuCacheMode: .defaultCache))
        var parent: RBResource? = RBResource(object: gpu)
        weak var weakParent = parent
        let child = RBResource(object: gpu, parent: parent)
        parent = nil
        XCTAssertNotNil(weakParent)
        child.setFrameID(1, age: 12)
        XCTAssertEqual(child.frameID, 1)
        XCTAssertEqual(child.age, 12)
        XCTAssertEqual(weakParent?.frameID, 1)
        XCTAssertEqual(weakParent?.age, 12)
        XCTAssertEqual(weakParent?.index, 0)
        weakParent?.index = 7
        child.index = 3
        child.setFrameID(1, age: 14)
        XCTAssertEqual(child.age, 12)
        XCTAssertEqual(child.index, 3)
        XCTAssertEqual(weakParent?.index, 7)
        child.setFrameID(2, age: 15)
        XCTAssertEqual(child.index, 0)
        XCTAssertEqual(weakParent?.index, 0)
        XCTAssertEqual(weakParent?.age, 15)
    }

    private func makeContext(commandBuffer: CommandBuffer) throws -> GraphicsContext {
        let bounds = CGRect(x: 0, y: 0, width: 32, height: 32)
        return try XCTUnwrap(GraphicsContext(
            sceneResources: SceneResources(), environment: EnvironmentValues(),
            viewport: bounds, contentOffset: .zero, contentScaleFactor: 1,
            resolution: bounds.size, commandBuffer: commandBuffer
        ))
    }

    func testArenaCopiesAlignedSlicesIntoOneBuffer() throws {
        guard let deviceContext = makeGraphicsDeviceContext() else {
            throw XCTSkip("Graphics device unavailable")
        }

        let owner = RBDevice(device: deviceContext.device)
        let frame = RBRenderFrame(device: owner.rbDevice)
        let arena = RenderUploadBufferArena(frame: frame)
        defer { withExtendedLifetime((owner, frame)) {} }
        let firstBytes: [UInt8] = [1, 2, 3]
        let secondValues: [UInt64] = [0x0807_0605_0403_0201]

        let firstSlice = try XCTUnwrap(firstBytes.withUnsafeBytes {
            arena.copy($0, alignment: MemoryLayout<UInt8>.alignment)
        })
        let secondSlice = try XCTUnwrap(secondValues.withUnsafeBytes {
            arena.copy($0, alignment: MemoryLayout<UInt64>.alignment)
        })

        XCTAssertTrue(firstSlice.buffer === secondSlice.buffer)
        XCTAssertEqual(firstSlice.offset, 0)
        XCTAssertEqual(
            secondSlice.offset % RenderUploadBufferArena.allocationAlignment,
            0
        )
        XCTAssertGreaterThanOrEqual(
            secondSlice.offset,
            firstSlice.offset + firstBytes.count
        )

        let contents = try XCTUnwrap(firstSlice.buffer.contents())
        let copiedFirstBytes = Array(
            UnsafeRawBufferPointer(
                start: contents.advanced(by: firstSlice.offset),
                count: firstBytes.count
            )
        )
        let copiedSecondBytes = Array(
            UnsafeRawBufferPointer(
                start: contents.advanced(by: secondSlice.offset),
                count: MemoryLayout<UInt64>.stride * secondValues.count
            )
        )

        XCTAssertEqual(copiedFirstBytes, firstBytes)
        XCTAssertEqual(
            copiedSecondBytes,
            secondValues.withUnsafeBytes { Array($0) }
        )
    }

    private func objectIdentity(_ value: Any,
                                file: StaticString = #filePath,
                                line: UInt = #line) -> ObjectIdentifier {
        XCTAssertEqual(Mirror(reflecting: value).displayStyle, .class,
                       "GPU identity check requires a reference-backed implementation",
                       file: file, line: line)
        return ObjectIdentifier(value as AnyObject)
    }

    func testCopiesAndLayersPreserveExecutionResourceBoundaries() throws {
        guard let device = makeGraphicsDeviceContext() else {
            throw XCTSkip("Graphics device unavailable")
        }
        let queue = try XCTUnwrap(device.renderQueue())
        let context = try makeContext(commandBuffer: XCTUnwrap(queue.makeCommandBuffer()))
        var copy = context
        copy.opacity = 0.5
        let layer = try XCTUnwrap(context.makeLayerContext())
        let sizedLayer = try XCTUnwrap(context.makeLayerContext(CGSize(width: 8, height: 8)))
        let independent = try makeContext(commandBuffer: XCTUnwrap(queue.makeCommandBuffer()))
        XCTAssertFalse(context.storage === copy.storage)
        XCTAssertTrue(context.drawingBackend === copy.drawingBackend)
        for child in [layer, sizedLayer] {
            XCTAssertFalse(context.drawingBackend === child.drawingBackend)
            XCTAssertFalse(context.renderTargets === child.renderTargets)
            XCTAssertTrue(context.drawingBackend.renderFrame === child.drawingBackend.renderFrame)
            XCTAssertFalse(objectIdentity(context.bindingSet1) == objectIdentity(child.bindingSet1))
            XCTAssertFalse(objectIdentity(context.bindingSet2) == objectIdentity(child.bindingSet2))
            XCTAssertTrue(objectIdentity(context.commandBuffer) == objectIdentity(child.commandBuffer))
            XCTAssertTrue(context.deviceResources === child.deviceResources)
            XCTAssertTrue(context.uploadBufferArena === child.uploadBufferArena)
            XCTAssertTrue(context.drawingBackend.colorInfo === child.drawingBackend.colorInfo)
        }
        XCTAssertFalse(context.uploadBufferArena === independent.uploadBufferArena)
        XCTAssertFalse(context.drawingBackend.colorInfo === independent.drawingBackend.colorInfo)
        XCTAssertTrue(context.pathGeometryScratch === copy.pathGeometryScratch)
        XCTAssertTrue(context.pathGeometryScratch === layer.pathGeometryScratch)
        XCTAssertTrue(context.pathGeometryScratch === sizedLayer.pathGeometryScratch)
        XCTAssertFalse(context.pathGeometryScratch === independent.pathGeometryScratch)

        // A window may reuse targets in a later submission without reusing
        // the preceding submission's bindings, queued pass or color decision.
        let nextFrame = try XCTUnwrap(GraphicsContext(
            sceneResources: SceneResources(), environment: .init(),
            viewport: context.viewport, contentOffset: .zero, contentScaleFactor: 1,
            renderTargets: context.renderTargets,
            commandBuffer: XCTUnwrap(queue.makeCommandBuffer())))
        XCTAssertTrue(context.renderTargets === nextFrame.renderTargets)
        XCTAssertFalse(context.drawingBackend === nextFrame.drawingBackend)
        XCTAssertFalse(context.drawingBackend.renderFrame === nextFrame.drawingBackend.renderFrame)
        XCTAssertFalse(objectIdentity(context.commandBuffer) == objectIdentity(nextFrame.commandBuffer))
        XCTAssertFalse(objectIdentity(context.bindingSet1) == objectIdentity(nextFrame.bindingSet1))
        XCTAssertFalse(objectIdentity(context.bindingSet2) == objectIdentity(nextFrame.bindingSet2))
        XCTAssertFalse(context.uploadBufferArena === nextFrame.uploadBufferArena)
        XCTAssertFalse(context.drawingBackend.colorInfo === nextFrame.drawingBackend.colorInfo)
    }

    func testScratchReuseDoesNotOverwriteEarlierUploads() throws {
        guard let device = makeGraphicsDeviceContext() else {
            throw XCTSkip("Graphics device unavailable")
        }
        let queue = try XCTUnwrap(device.renderQueue())
        let context = try makeContext(commandBuffer: XCTUnwrap(queue.makeCommandBuffer()))
        func upload(_ path: Path) throws -> (
            vertices: RBBufferRegion, indices: RBBufferRegion,
            vertexBytes: [UInt8], indexBytes: [UInt8]
        ) {
            let geometry = context.pathGeometryScratch.makeGeometry(path: path, transform: .identity)
            return (
                try XCTUnwrap(context.makeBuffer(geometry.vertices)),
                try XCTUnwrap(context.makeBuffer(geometry.triangleIndices)),
                geometry.vertices.withUnsafeBytes { Array($0) },
                geometry.triangleIndices.withUnsafeBytes { Array($0) }
            )
        }
        let first = try upload(Path(ellipseIn: CGRect(x: 1, y: 2, width: 31, height: 17)))
        let second = try upload(Path(CGRect(x: -10, y: -20, width: 3, height: 4)))
        XCTAssertTrue(first.vertices.buffer === second.vertices.buffer)
        for uploaded in [first, second] {
            for (slice, bytes) in [(uploaded.vertices, uploaded.vertexBytes),
                                   (uploaded.indices, uploaded.indexBytes)] {
                let contents = try XCTUnwrap(slice.buffer.contents())
                let copied = Array(UnsafeRawBufferPointer(
                    start: contents.advanced(by: slice.offset), count: bytes.count
                ))
                XCTAssertEqual(copied, bytes)
            }
        }
    }
}
