import XCTest
@testable import VVD
@testable import VUI

final class GraphicsContextUploadBufferTests: XCTestCase {
    private final class BufferMetrics {
        var lengthReads = 0
        var contentsReads = 0
        var flushes = 0
        var released = false
        var restorationFails = false
        var states: [BufferPurgeableState] = []
    }

    private final class TestBuffer: GPUBuffer, @unchecked Sendable {
        let device: GraphicsDevice
        let metrics: BufferMetrics
        private let capacity: Int
        private var storage: UnsafeMutableRawPointer?
        private var state: BufferPurgeableState = .nonVolatile
        private var retiredStorage: [UnsafeMutableRawPointer] = []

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
            retiredStorage.forEach { $0.deallocate() }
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

        func setPurgeableState(_ requested: BufferPurgeableState) -> BufferPurgeableState {
            metrics.states.append(requested)
            let old = state
            switch requested {
            case .keepCurrent: break
            case .volatile, .empty:
                if let storage { retiredStorage.append(storage) }
                storage = nil
                state = .empty
            case .nonVolatile:
                if state == .empty && !metrics.restorationFails {
                    storage = .allocate(byteCount: capacity, alignment: 4096)
                    state = .nonVolatile
                }
            }
            return old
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
        private let allocationLock = NSLock()

        func makeBuffer(length: Int, storageMode: StorageMode,
                        cpuCacheMode: CPUCacheMode) -> GPUBuffer? {
            allocationLock.lock()
            defer { allocationLock.unlock() }
            // Keep the arena failure schedule independent of Device-owned
            // immutable index storage prepared by independent Device workers.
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

        XCTAssertEqual(device.requests.map(\.length), [65536])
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
        let counts = [65536, 64, 1, 65537, 64]
        let offsets = [0, 65536, 0, 0, 16]
        var uploads: [(RBBufferRegion, [UInt8])] = []
        for (index, count) in counts.enumerated() {
            let bytes = [UInt8](repeating: UInt8(index + 1), count: count)
            let slice = try XCTUnwrap(bytes.withUnsafeBytes { arena.copy($0, alignment: 16) })
            XCTAssertEqual(slice.offset, offsets[index])
            uploads.append((slice, bytes))
        }
        XCTAssertEqual(device.requests.map(\.length), [65536, 65536, 65537])
        XCTAssertEqual(device.metrics.map(\.lengthReads), [1, 1, 1])
        XCTAssertEqual(device.metrics.map(\.contentsReads), [1, 1, 1])
        XCTAssertEqual(device.metrics.map(\.flushes), [2, 2, 1])
        XCTAssertTrue(uploads[0].0.buffer === uploads[1].0.buffer)
        XCTAssertFalse(uploads[1].0.buffer === uploads[2].0.buffer)
        XCTAssertFalse(uploads[2].0.buffer === uploads[3].0.buffer)
        XCTAssertTrue(uploads[2].0.buffer === uploads[4].0.buffer)
        for (slice, bytes) in uploads { try assertUploaded(slice, equals: bytes) }
    }

    func testFrameOwnsSharedCursorSideRegionsAndReservationCommit() throws {
        let gpu = TestDevice()
        let owner = RBDevice(device: gpu)
        let frame = RBRenderFrame(device: owner.rbDevice)
        let a = RenderUploadBufferArena(frame: frame)
        let b = RenderUploadBufferArena(frame: frame)
        let first = try XCTUnwrap(a.allocate(length: 30000, alignment: 4))
        let side = try XCTUnwrap(b.allocate(length: 50000, alignment: 4))
        XCTAssertFalse(first.resource === side.resource)
        let continued = try XCTUnwrap(b.allocate(length: 100, alignment: 4))
        XCTAssertTrue(first.resource === continued.resource)
        XCTAssertEqual(continued.offset, 30000)
        let reservation = try XCTUnwrap(frame.allocateBufferRegion(length: 40000, alignment: 4, reserve: true))
        XCTAssertFalse(reservation.resource === first.resource)
        XCTAssertEqual(reservation.size, 65536)
        let committed = frame.commitBufferRegion(reservation, size: 168)
        XCTAssertEqual(committed.size, 168)
        let dedicated = try XCTUnwrap(a.allocate(length: 100000, alignment: 4))
        XCTAssertEqual(dedicated.size, 100000)
        let next = try XCTUnwrap(b.allocate(length: 8, alignment: 4))
        XCTAssertTrue(next.resource === reservation.resource)
        XCTAssertEqual(next.offset, 168)
        XCTAssertEqual(gpu.requests.map(\.length), [65536, 65536, 65536, 100000])
        XCTAssertEqual(frame.bufferSnapshot.count, 5)
        XCTAssertFalse(frame.hasInvalidResults)
        withExtendedLifetime((owner, frame)) {}
    }

    func testSharedBufferFactoryFailureStaysInvalidAfterSuccessfulRegions() throws {
        let gpu = TestDevice()
        gpu.allocations = [.failure, .mapped()]
        let owner = RBDevice(device: gpu)
        let frame = RBRenderFrame(device: owner.rbDevice)
        XCTAssertNil(frame.allocateBufferRegion(length: 36, alignment: 4))
        XCTAssertTrue(frame.hasInvalidResults)
        XCTAssertEqual(frame.bufferSnapshot.count, 1)
        XCTAssertNotNil(frame.allocateBufferRegion(length: 36, alignment: 4))
        XCTAssertTrue(frame.hasInvalidResults)
        XCTAssertEqual(frame.bufferSnapshot.count, 2)
        XCTAssertEqual(gpu.requests.map(\.length), [65536, 65536])
        withExtendedLifetime((owner, frame)) {}
    }

    func testPoolRequiresCompletionAndOwnerRetirementWithoutBlockingLaterCompletedBuffers() throws {
        let gpu = TestDevice()
        let owner = RBDevice(device: gpu)
        try owner.rbDevice.withQueueContext {
            let device = owner.rbDevice
            var first = try XCTUnwrap(device.allocateSharedBuffer()) as RBBuffer.Owner?
            var second = try XCTUnwrap(device.allocateSharedBuffer()) as RBBuffer.Owner?
            weak var firstBuffer = first!.resource
            weak var secondBuffer = second!.resource
            first!.resource.setFrameID(1, age: 100)
            second!.resource.setFrameID(2, age: 100)
            second = nil
            XCTAssertFalse(device.recycleBuffers(now: 101))
            device.completeFrame(2)
            XCTAssertTrue(device.recycleBuffers(now: 102))
            XCTAssertEqual(device.busyBuffers.count, 1)
            XCTAssertEqual(device.freeBuffers.count, 1)
            XCTAssertEqual(firstBuffer?.frameID, 1)
            XCTAssertEqual(secondBuffer?.frameID, 0)
            first = nil
            XCTAssertTrue(device.recycleBuffers(now: 103))
            XCTAssertEqual(device.freeBuffers.count, 2)
            let reused = try XCTUnwrap(device.allocateSharedBuffer())
            XCTAssertTrue(reused.resource === firstBuffer, "Reuse selects the free-list tail")
            XCTAssertEqual(reused.resource.ownerCount, 2)
            XCTAssertEqual(device.allocatedBufferBytes, 131072)
            XCTAssertEqual(gpu.requests.count, 2)
        }
        withExtendedLifetime(owner) {}
    }

    func testDiscardRestoresMappingAndRejectedCandidateRetiresBeforeReplacement() throws {
        let gpu = TestDevice()
        let owner = RBDevice(device: gpu)
        try owner.rbDevice.withQueueContext {
            let device = owner.rbDevice
            var temporary = try XCTUnwrap(device.allocateSharedBuffer()) as RBBuffer.Owner?
            weak var first = temporary!.resource
            let address = UInt(bitPattern: temporary!.resource.contents)
            temporary!.resource.setFrameID(1, age: 1000)
            temporary = nil
            device.completeFrame(1)
            XCTAssertTrue(device.recycleBuffers(now: 1000))
            var next = UInt32.max
            device.pruneBuffers(now: 1002, nextCollection: &next)
            XCTAssertTrue(first!.isVolatile)
            temporary = try XCTUnwrap(device.allocateSharedBuffer())
            XCTAssertTrue(temporary!.resource === first)
            XCTAssertNotEqual(UInt(bitPattern: temporary!.resource.contents), address)
            XCTAssertEqual(gpu.metrics[0].contentsReads, 2)
            XCTAssertEqual(gpu.requests.count, 1, "Discarded contents are accepted after restoration")
            temporary!.resource.setFrameID(2, age: 1010)
            temporary = nil
            device.completeFrame(2)
            device.recycleBuffers(now: 1010)
            device.pruneBuffers(now: 1012, nextCollection: &next)
            gpu.metrics[0].restorationFails = true
            let replacement = try XCTUnwrap(device.allocateSharedBuffer())
            XCTAssertNil(first)
            XCTAssertTrue(gpu.metrics[0].released)
            XCTAssertEqual(replacement.resource.ownerCount, 2)
            XCTAssertEqual(device.freeBuffers.count, 0)
            XCTAssertEqual(device.busyBuffers.count, 1)
            XCTAssertEqual(device.allocatedBufferBytes, 131072)
            XCTAssertEqual(device.busyBuffers.bytes, 65536)
            XCTAssertEqual(gpu.metrics[0].states, [.volatile, .nonVolatile, .keepCurrent,
                                                 .volatile, .nonVolatile, .keepCurrent])
        }
        withExtendedLifetime(owner) {}
    }

    func testRejectedCandidateAndFailedReplacementReachStickyFrameFailure() throws {
        let gpu = TestDevice()
        gpu.allocations = [.mapped(), .failure, .mapped()]
        let owner = RBDevice(device: gpu)
        try owner.rbDevice.withQueueContext {
            let device = owner.rbDevice
            var frame: RBRenderFrame? = RBRenderFrame(device: device)
            _ = try XCTUnwrap(frame!.allocateBufferRegion(length: 36, alignment: 4))
            let id = frame!.frameID
            frame = nil
            device.completeFrame(id)
            device.recycleBuffers(now: 1000)
            XCTAssertEqual(device.freeBuffers.first?.owner?.resource.age, 1000)
            var next = UInt32.max
            device.pruneBuffers(now: 1002, nextCollection: &next)
            gpu.metrics[0].restorationFails = true
            let failed = RBRenderFrame(device: device)
            XCTAssertNil(failed.allocateBufferRegion(length: 36, alignment: 4))
            XCTAssertTrue(gpu.metrics[0].released)
            XCTAssertTrue(failed.hasInvalidResults)
            XCTAssertEqual(device.allocatedBufferBytes, 65536)
            XCTAssertEqual(device.busyBuffers.count + device.freeBuffers.count, 0)
            XCTAssertNotNil(failed.allocateBufferRegion(length: 36, alignment: 4))
            XCTAssertTrue(failed.hasInvalidResults)
            XCTAssertEqual(device.allocatedBufferBytes, 131072)
        }
        withExtendedLifetime(owner) {}
    }

    func testPoolAgePruningUsesSeparateAllocationAccounting() throws {
        let gpu = TestDevice()
        let owner = RBDevice(device: gpu)
        try owner.rbDevice.withQueueContext {
            let device = owner.rbDevice
            var temporary = try XCTUnwrap(device.allocateSharedBuffer()) as RBBuffer.Owner?
            temporary!.resource.setFrameID(1, age: 1000)
            temporary = nil
            device.completeFrame(1)
            device.recycleBuffers(now: 1000)
            var next = UInt32.max
            device.pruneBuffers(now: 1001, nextCollection: &next)
            XCTAssertEqual(next, 1)
            XCTAssertTrue(gpu.metrics[0].states.isEmpty)
            next = .max
            device.pruneBuffers(now: 1002, nextCollection: &next)
            XCTAssertEqual(next, 598)
            XCTAssertEqual(gpu.metrics[0].states, [.volatile])
            next = .max
            device.pruneBuffers(now: 1600, nextCollection: &next)
            XCTAssertEqual(device.freeBuffers.count, 0)
            XCTAssertEqual(device.allocatedBufferBytes, 0)
            XCTAssertTrue(gpu.metrics[0].released)
            XCTAssertEqual(next, .max)
        }
        withExtendedLifetime(owner) {}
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
        XCTAssertTrue(frame.hasInvalidResults)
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
        XCTAssertTrue(frame.hasInvalidResults)
        let fresh = RBRenderFrame(device: owner.rbDevice)
        XCTAssertFalse(fresh.hasInvalidResults)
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
        // The pool outlives Frame; the borrowed region owns neither resource.
        XCTAssertEqual(buffer?.ownerCount, 1)
        owner.rbDevice.withQueueContext {
            // The collector may already have moved this CPU-only frame's
            // storage. Drain it explicitly before checking the borrowed view.
            owner.rbDevice.recycleBuffers()
            XCTAssertEqual(owner.rbDevice.busyBuffers.count, 0)
            XCTAssertEqual(owner.rbDevice.freeBuffers.count, 1)
            owner.rbDevice.freeBuffers.removeAll()
        }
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


extension GraphicsContextUploadBufferTests {
    private struct GlyphFixture: Decodable {
        struct Sample: Decodable {
            struct Bitmap: Decodable {
                let alias: Int
                let header: [UInt32]
                let bytes: [UInt8]
            }
            let index: Int
            let emSize: Double
            let variant: Double
            let resetBefore: Bool
            let maximum: UInt64
            let bitmaps: [Bitmap]
        }
        let version: Int
        let fontPath: String
        let fontSHA256: String
        let cases: [Sample]
    }

    private func glyphFixture() throws -> GlyphFixture {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "glyph_font_service", withExtension: "json"))
        let fixture = try JSONDecoder().decode(GlyphFixture.self, from: Data(contentsOf: url))
        XCTAssertEqual(fixture.version, 1)
        XCTAssertEqual(fixture.cases.count, 23)
        return fixture
    }

    private func glyphFont(_ fixture: GlyphFixture) throws -> RBGlyphFont {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { root.deleteLastPathComponent() }
        let data = try Data(contentsOf: root.appendingPathComponent("Sources/VUI/Resources/Fonts/" + fixture.fontPath))
        XCTAssertEqual(SHA256.hash(data: data).string, fixture.fontSHA256)
        let font = try XCTUnwrap(VVD.Font(data: data))
        font.setPointSize(12, dpi: (72, 72))
        return try XCTUnwrap(RBGlyphFont.snapshot(font: font, scale: 1)).font
    }

    private func glyphBitmaps(_ font: RBGlyphFont, device: RBDevice.Device,
                              size: Double = 12, variant: Double = 0) throws -> [GlyphBitmap] {
        try XCTUnwrap(device.withGlyphAccess(font: font, linear: SIMD4(size, 0, 0, size),
            dilation: SIMD2(repeating: 0.027666665613651276 + variant * 0.0001)) { lock in
                try XCTUnwrap(lock.lockBitmaps([36, 36, 37, 3, 0x10024]))
            })
    }

    private func glyphPixels(_ bitmap: GlyphBitmap) -> [UInt8] {
        (0..<Int(bitmap.info.rows)).flatMap { row in
            bitmap.bytes[row * bitmap.pitch..<row * bitmap.pitch + Int(bitmap.info.width)]
        }
    }

    func testGlyphRegionsPreserveCompleteServiceBytesAndGenerationReuse() throws {
        GlyphFontCache.shared.reset()
        defer {
            GlyphFontCache.shared.reset()
            GlyphFontCache.shared.maximum.store(16_000_000, ordering: .relaxed)
        }
        let fixture = try glyphFixture()
        let font = try glyphFont(fixture)
        let gpu = TestDevice()
        let owner = RBDevice(device: gpu)
        let frame = RBRenderFrame(device: owner.rbDevice)
        let arena = RenderUploadBufferArena(frame: frame)
        var aliases: [UInt32: Int] = [:]
        var regions: [UInt32: RBBufferRegion] = [:]
        var exports: [[String: Any]] = []
        try owner.rbDevice.withQueueContext {
            // A preceding non-glyph upload must not enter the glyph cache.
            let prefix = try XCTUnwrap(arena.copy([UInt8](repeating: 0xa5, count: 3)))
            var end = prefix.offset + prefix.size
            for sample in fixture.cases {
                if sample.resetBefore { GlyphFontCache.shared.reset() }
                GlyphFontCache.shared.maximum.store(sample.maximum, ordering: .relaxed)
                let bitmaps = try glyphBitmaps(font, device: owner.rbDevice,
                                              size: sample.emSize, variant: sample.variant)
                var values: [[String: Any]] = []
                for (bitmap, reference) in zip(bitmaps, sample.bitmaps) {
                    if aliases[bitmap.generation] == nil { aliases[bitmap.generation] = aliases.count + 1 }
                    XCTAssertEqual(aliases[bitmap.generation], reference.alias)
                    let uploaded = frame.glyphBitmapRegion(bitmap, using: arena)
                    let bytes = glyphPixels(bitmap)
                    if bytes.isEmpty {
                        XCTAssertNil(uploaded)
                        XCTAssertNil(frame.cachedRegion(type: .glyphBitmap, identifier: bitmap.generation))
                    } else {
                        let region = try XCTUnwrap(uploaded)
                        XCTAssertEqual(region.size, bytes.count)
                        if let prior = regions[bitmap.generation] {
                            XCTAssertTrue(prior.resource === region.resource)
                            XCTAssertEqual(prior.offset, region.offset)
                            XCTAssertEqual(prior.size, region.size)
                        } else {
                            XCTAssertEqual(region.offset, end)
                            end += region.size
                            regions[bitmap.generation] = region
                        }
                        try assertUploaded(region, equals: bytes)
                        XCTAssertLessThanOrEqual(zip(bytes, reference.bytes).map { abs(Int($0) - Int($1)) }.max()!, 1)
                    }
                    values.append(["alias": reference.alias, "bytes": bytes,
                                   "offset": uploaded?.offset as Any? ?? NSNull(), "size": uploaded?.size ?? 0])
                }
                exports.append(["case": sample.index, "bitmaps": values])
            }
            try assertUploaded(prefix, equals: [0xa5, 0xa5, 0xa5])
            XCTAssertEqual(frame.bufferSnapshot.count, 2)
            XCTAssertEqual(gpu.requests.count, 1)
            XCTAssertEqual(gpu.metrics[0].flushes, regions.count + 1)
        }
        XCTAssertEqual(aliases.count, 64)
        XCTAssertEqual(regions.count, 48)
        if let path = ProcessInfo.processInfo.environment["VVD_GLYPH_REGION_EXPORT"] {
            try JSONSerialization.data(withJSONObject: exports, options: [.sortedKeys]).write(to: URL(fileURLWithPath: path))
        }
        withExtendedLifetime((owner, frame, font)) {}
    }

    func testGlyphRegionMissAfterFailureRetriesWithoutPublishingAnOwner() throws {
        let font = try glyphFont(glyphFixture())
        let gpu = TestDevice()
        gpu.allocations = [.failure, .unmapped, .mapped()]
        let owner = RBDevice(device: gpu)
        let frame = RBRenderFrame(device: owner.rbDevice)
        let arena = RenderUploadBufferArena(frame: frame)
        let bitmaps = try glyphBitmaps(font, device: owner.rbDevice)
        try owner.rbDevice.withQueueContext {
            XCTAssertNil(frame.glyphBitmapRegion(bitmaps[3], using: arena))
            XCTAssertTrue(gpu.requests.isEmpty)
            for _ in 0..<2 {
                XCTAssertNil(frame.glyphBitmapRegion(bitmaps[0], using: arena))
                XCTAssertNil(frame.cachedRegion(type: .glyphBitmap, identifier: bitmaps[0].generation))
                XCTAssertEqual(frame.bufferSnapshot.count, 1)
            }
            XCTAssertTrue(gpu.metrics[0].released)
            let region = try XCTUnwrap(frame.glyphBitmapRegion(bitmaps[0], using: arena))
            try assertUploaded(region, equals: glyphPixels(bitmaps[0]))
            XCTAssertEqual(frame.bufferSnapshot.count, 2)
            XCTAssertEqual(gpu.requests.count, 3)
            XCTAssertNotNil(frame.glyphBitmapRegion(bitmaps[1], using: arena))
            XCTAssertEqual(gpu.requests.count, 3)
            XCTAssertEqual(gpu.metrics.last?.flushes, 1)
        }
        withExtendedLifetime((owner, frame, font)) {}
    }

    func testGlyphRegionCacheSurvivesArenaRolloverAndTableGrowth() throws {
        let font = try glyphFont(glyphFixture())
        let gpu = TestDevice()
        let owner = RBDevice(device: gpu)
        let frame = RBRenderFrame(device: owner.rbDevice)
        let arena = RenderUploadBufferArena(frame: frame)
        let bitmap = try glyphBitmaps(font, device: owner.rbDevice)[0]
        try owner.rbDevice.withQueueContext {
            let first = try XCTUnwrap(frame.glyphBitmapRegion(bitmap, using: arena))
            let snapshot = frame.bufferSnapshot
            for _ in 0..<24 {
                let remainder = try XCTUnwrap(frame.allocateBufferRegion(
                    length: 1, alignment: 1, reserve: true))
                _ = frame.commitBufferRegion(remainder, size: remainder.size)
                XCTAssertNotNil(arena.allocate(length: 1, alignment: 1))
            }
            XCTAssertEqual(snapshot.count, 2)
            XCTAssertEqual(frame.bufferSnapshot.count, 26)
            XCTAssertTrue(snapshot[1]?.takeUnretainedValue() === first.resource)
            let again = try XCTUnwrap(frame.glyphBitmapRegion(bitmap, using: arena))
            XCTAssertTrue(again.resource === first.resource)
            XCTAssertEqual(again.offset, first.offset)
            XCTAssertEqual(gpu.requests.count, 25)
            XCTAssertEqual(gpu.metrics[0].flushes, 1)
            try assertUploaded(again, equals: glyphPixels(bitmap))
        }
        withExtendedLifetime((owner, frame, font)) {}
    }

    func testGlyphRegionsBelongToEachFrameWhileCPUGenerationIsShared() throws {
        let font = try glyphFont(glyphFixture())
        let gpu = TestDevice()
        let owners = [RBDevice(device: gpu), RBDevice(device: gpu)]
        let frames = [RBRenderFrame(device: owners[0].rbDevice), RBRenderFrame(device: owners[0].rbDevice),
                      RBRenderFrame(device: owners[1].rbDevice)]
        var regions: [RBBufferRegion] = []
        var generation: UInt32?
        for frame in frames {
            try frame.device.withQueueContext {
                let bitmaps = try glyphBitmaps(font, device: frame.device)
                if let generation { XCTAssertEqual(generation, bitmaps[0].generation) }
                else { generation = bitmaps[0].generation }
                XCTAssertNil(frame.cachedRegion(type: .glyphBitmap, identifier: bitmaps[0].generation))
                let region = try XCTUnwrap(frame.glyphBitmapRegion(bitmaps[0], using: RenderUploadBufferArena(frame: frame)))
                XCTAssertFalse(regions.contains { $0.resource === region.resource })
                regions.append(region)
                try assertUploaded(region, equals: glyphPixels(bitmaps[0]))
                XCTAssertEqual(frame.bufferSnapshot.count, 2)
            }
        }
        XCTAssertEqual(gpu.requests.count, 3)
        XCTAssertEqual(gpu.metrics.map(\.flushes), [1, 1, 1])
        withExtendedLifetime((owners, frames, font)) {}
    }

    func testGlyphRegionRetainsNeitherCPUInputNorItsFrameBuffer() throws {
        let gpu = TestDevice()
        let owner = RBDevice(device: gpu)
        var frame: RBRenderFrame? = RBRenderFrame(device: owner.rbDevice)
        let arena = RenderUploadBufferArena(frame: frame!)
        weak var weakFont: RBGlyphFont?
        weak var weakBitmap: GlyphBitmap?
        weak var weakBuffer: RBBuffer?
        let region = try owner.rbDevice.withQueueContext { () throws -> RBBufferRegion in
            let font = try glyphFont(glyphFixture())
            let bitmap = try glyphBitmaps(font, device: owner.rbDevice)[0]
            weakFont = font
            weakBitmap = bitmap
            let region = try XCTUnwrap(frame!.glyphBitmapRegion(bitmap, using: arena))
            weakBuffer = region.resource
            return region
        }
        XCTAssertNil(weakFont)
        XCTAssertNil(weakBitmap)
        XCTAssertNotNil(weakBuffer)
        frame = nil
        XCTAssertEqual(weakBuffer?.ownerCount, 1)
        owner.rbDevice.withQueueContext {
            // The collector may already have moved this CPU-only frame's
            // storage. Drain it explicitly before checking the borrowed view.
            owner.rbDevice.recycleBuffers()
            XCTAssertEqual(owner.rbDevice.busyBuffers.count, 0)
            XCTAssertEqual(owner.rbDevice.freeBuffers.count, 1)
            owner.rbDevice.freeBuffers.removeAll()
        }
        XCTAssertNil(weakBuffer)
        XCTAssertTrue(gpu.metrics[0].released)
        // Keep borrowed values alive without dereferencing their retired owner.
        withExtendedLifetime((arena, region, owner)) {}
    }

    func testActualPoolRestoresDiscardedMappingBeforeNextFrameUpload() throws {
        let gpu = try XCTUnwrap(makeGraphicsDeviceContext())
        let owner = RBDevice(device: gpu.device)
        func submit(_ step: Int) throws -> RBBuffer {
            let commands = try XCTUnwrap(gpu.renderQueue()?.makeCommandBuffer())
            let frame = RBRenderFrame(device: owner.rbDevice, commandBuffer: commands)
            let expected = (0..<65536).map { UInt8(truncatingIfNeeded: $0 * 37 + step * 83) }
            let region = try XCTUnwrap(RenderUploadBufferArena(frame: frame).copy(expected))
            XCTAssertEqual(region.offset, 0)
            let readback = try XCTUnwrap(gpu.device.makeBuffer(length: 65536, storageMode: .shared,
                                                              cpuCacheMode: .defaultCache))
            let copy = try XCTUnwrap(commands.makeCopyCommandEncoder())
            copy.copy(from: region.buffer, sourceOffset: 0, to: readback, destinationOffset: 0, size: 65536)
            copy.endEncoding()
            let completed = DispatchSemaphore(value: 0)
            commands.addCompletedHandler { _ in completed.signal() }
            XCTAssertNoThrow(try commands.commit())
            XCTAssertEqual(completed.wait(timeout: .now() + 10), .success)
            let data = Data(bytes: try XCTUnwrap(readback.contents()), count: 65536)
            XCTAssertEqual(data, Data(expected))
            if let path = ProcessInfo.processInfo.environment["VUI_BUFFER_POOL_CAPTURE_DIRECTORY"] {
                let directory = URL(fileURLWithPath: path, isDirectory: true)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try data.write(to: directory.appendingPathComponent("restored-\(step).bin"))
            }
            return region.resource
        }
        let first = try submit(0)
        let deadline = Date().addingTimeInterval(10)
        while owner.rbDevice.withQueueContext({ first.ownerCount != 1 }), Date() < deadline {
            Thread.sleep(forTimeInterval: 0.001)
        }
        owner.rbDevice.withQueueContext {
            XCTAssertEqual(first.ownerCount, 1)
            let age = RBDevice.Device.currentAge
            owner.rbDevice.recycleBuffers(now: age)
            var next = UInt32.max
            owner.rbDevice.pruneBuffers(now: age &+ 2, nextCollection: &next)
            XCTAssertTrue(first.isVolatile)
            _ = first.buffer.setPurgeableState(.empty)
            XCTAssertEqual(first.buffer.setPurgeableState(.keepCurrent), .empty)
        }
        let second = try submit(1)
        XCTAssertTrue(first === second)
        XCTAssertFalse(second.isVolatile)
        XCTAssertEqual(owner.rbDevice.withQueueContext { owner.rbDevice.allocatedBufferBytes }, 65536)
        withExtendedLifetime(owner) {}
    }

    func testGlyphRegionsReachMetalAfterCPUOwnersRetireAndOnResubmission() throws {
        let device = try XCTUnwrap(makeGraphicsDeviceContext())
        let owner = RBDevice(device: device.device)
        let commands = try XCTUnwrap(device.renderQueue()?.makeCommandBuffer())
        weak var weakFrame: RBRenderFrame?
        weak var weakWrapper: RBBuffer?
        weak var weakGPUBuffer: GPUBuffer?
        weak var weakFont: RBGlyphFont?
        weak var weakBitmap: GlyphBitmap?
        GlyphFontCache.shared.reset()
        defer {
            GlyphFontCache.shared.reset()
            GlyphFontCache.shared.maximum.store(16_000_000, ordering: .relaxed)
        }
        var expected: [(sample: Int, alias: Int, offset: Int?, pixels: [UInt8])] = []
        var frameOwner: RBRenderFrame? = RBRenderFrame(device: owner.rbDevice, commandBuffer: commands)
        let readback = try owner.rbDevice.withQueueContext { () throws -> GPUBuffer in
            let frame = frameOwner!
            let arena = RenderUploadBufferArena(frame: frame)
            let fixture = try glyphFixture()
            let font = try glyphFont(fixture)
            weakFrame = frame
            weakFont = font
            var source: GPUBuffer?
            _ = try XCTUnwrap(arena.copy([UInt8](repeating: 0xa5, count: 3)))
            for sample in fixture.cases {
                if sample.resetBefore { GlyphFontCache.shared.reset() }
                GlyphFontCache.shared.maximum.store(sample.maximum, ordering: .relaxed)
                let bitmaps = try glyphBitmaps(font, device: owner.rbDevice,
                                              size: sample.emSize, variant: sample.variant)
                weakBitmap = bitmaps[0]
                for (bitmap, reference) in zip(bitmaps, sample.bitmaps) {
                    let region = frame.glyphBitmapRegion(bitmap, using: arena)
                    if let region {
                        weakWrapper = region.resource
                        if let source { XCTAssertTrue(source === region.buffer) }
                        else { source = region.buffer }
                    } else {
                        XCTAssertEqual(bitmap.info.width * bitmap.info.rows, 0)
                    }
                    expected.append((sample.index, reference.alias, region?.offset, glyphPixels(bitmap)))
                }
            }
            let buffer = try XCTUnwrap(source)
            weakGPUBuffer = buffer
            let readback = try XCTUnwrap(device.device.makeBuffer(length: buffer.length, storageMode: .shared,
                                                                cpuCacheMode: .defaultCache))
            let copy = try XCTUnwrap(commands.makeCopyCommandEncoder())
            // Blit the complete allocation; glyph offsets and sizes can be odd.
            copy.copy(from: buffer, sourceOffset: 0, to: readback, destinationOffset: 0, size: buffer.length)
            copy.endEncoding()
            return readback
        }
        frameOwner = nil
        XCTAssertNil(weakFrame)
        XCTAssertNotNil(weakWrapper, "Pool and recording outlive Frame")
        XCTAssertNil(weakFont)
        XCTAssertNil(weakBitmap)
        XCTAssertNotNil(weakGPUBuffer)
        let completed = DispatchSemaphore(value: 0)
        commands.addCompletedHandler { _ in completed.signal() }
        var captures: [[[String: Any]]] = []
        for _ in 0..<2 {
            XCTAssertNoThrow(try commands.commit())
            XCTAssertEqual(completed.wait(timeout: .now() + 10), .success)
            let bytes = try XCTUnwrap(readback.contents())
            var capture: [[String: Any]] = []
            for value in expected {
                let pixels = value.offset.map {
                    Array(UnsafeRawBufferPointer(start: bytes.advanced(by: $0), count: value.pixels.count))
                } ?? []
                XCTAssertEqual(pixels, value.pixels)
                capture.append(["case": value.sample, "alias": value.alias, "bytes": pixels,
                                "offset": value.offset as Any? ?? NSNull(), "size": pixels.count])
            }
            XCTAssertEqual(capture.count, 115)
            captures.append(capture)
            XCTAssertNotNil(weakGPUBuffer)
            // A later completed Frame cannot overwrite a retained recording.
            var later: RBRenderFrame? = RBRenderFrame(device: owner.rbDevice)
            let laterID = later!.frameID
            let replacement = try XCTUnwrap(RenderUploadBufferArena(frame: later!).copy(
                [UInt8](repeating: 0xcc, count: 65536)))
            XCTAssertFalse(replacement.buffer === weakGPUBuffer)
            later = nil
            owner.rbDevice.completeFrame(laterID)
            owner.rbDevice.withQueueContext {
                owner.rbDevice.recycleBuffers()
                XCTAssertNotNil(weakWrapper)
                XCTAssertEqual(weakWrapper?.ownerCount, 2)
            }
        }
        if let path = ProcessInfo.processInfo.environment["VVD_GLYPH_REGION_GPU_EXPORT"] {
            try JSONSerialization.data(withJSONObject: captures, options: [.sortedKeys]).write(to: URL(fileURLWithPath: path))
        }
        withExtendedLifetime(owner) {}
    }
}
