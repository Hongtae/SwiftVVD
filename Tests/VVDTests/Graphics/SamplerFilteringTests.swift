import Foundation
import XCTest
@testable import VVD

final class SamplerFilteringTests: XCTestCase {
    @MainActor
    func testDefaultNearestAndLinearSamplingAtTexelBoundary() async throws {
        let existingTasks = Set(detachedServiceTasks.keys)
        var tasks: Set<UUID> = []
        weak var releasedDevice: AnyObject?
        do {
            let context = try XCTUnwrap(makeGraphicsDeviceContext(api: .auto))
            releasedDevice = context.device as AnyObject
            #if DEBUG || ENABLE_VULKAN
                try await waitUntil { !Set(detachedServiceTasks.keys).subtracting(existingTasks).isEmpty }
                tasks = Set(detachedServiceTasks.keys).subtracting(existingTasks)
            #endif
            let device = context.device
            let queue = try XCTUnwrap(device.makeCommandQueue(flags: [.render, .copy]))
            let image = try XCTUnwrap(Image(width: 2, height: 1, pixelFormat: .rgba8,
                data: Data([255, 0, 0, 255, 0, 0, 255, 255])))
            let texture = try XCTUnwrap(image.makeTexture(commandQueue: queue))
            let vertex = try XCTUnwrap(device.makeShaderModule(
                from: AttachmentShaderFixtures.shader("contract_vertex")))
            let fragment = try XCTUnwrap(device.makeShaderModule(
                from: AttachmentShaderFixtures.shader("ordinary_fragment")))
            let pipeline = try XCTUnwrap(device.makeRenderPipelineState(descriptor: .init(
                vertexFunction: vertex.makeFunction(name: "contract_vertex", stage: .vertex),
                fragmentFunction: fragment.makeFunction(name: "ordinary_fragment", stage: .fragment),
                colorAttachments: [.init(index: 0, pixelFormat: .rgba8Unorm, blendState: .opaque)],
                primitiveTopology: .triangle)))
            let bindings = try XCTUnwrap(device.makeShaderBindingSet(layout: .init(bindings: [
                .init(binding: 3, type: .texture, arrayLength: 1),
                .init(binding: 5, type: .sampler, arrayLength: 1)
            ])))
            bindings.setTexture(texture, binding: 3)
            let samplers = try [SamplerDescriptor(),
                SamplerDescriptor(minFilter: .linear, magFilter: .linear)].map {
                try XCTUnwrap(device.makeSamplerState(descriptor: $0))
            }
            let output = try XCTUnwrap(device.makeTexture(descriptor: .init(
                textureType: .type2D, pixelFormat: .rgba8Unorm, width: 2, height: 1,
                usage: [.renderTarget, .copySource])))
            let command = try XCTUnwrap(queue.makeCommandBuffer())
            let encoder = try XCTUnwrap(command.makeRenderCommandEncoder(descriptor: .init(
                colorAttachments: [.init(renderTarget: output, loadAction: .clear, storeAction: .store)])))
            encoder.setViewport(.init(x: 0, y: 0, width: 2, height: 1, nearZ: 0, farZ: 1))
            encoder.setCullMode(.none)
            encoder.setRenderPipelineState(pipeline)
            for (index, sampler) in samplers.enumerated() {
                bindings.setSamplerState(sampler, binding: 5)
                encoder.setResource(bindings, index: 0)
                encoder.setScissorRect(.init(x: index, y: 0, width: 1, height: 1))
                encoder.draw(vertexStart: 0, vertexCount: 3, instanceCount: 1, baseInstance: 0)
            }
            encoder.endEncoding()
            let readback = try XCTUnwrap(device.makeBuffer(length: 256,
                storageMode: .shared, cpuCacheMode: .defaultCache))
            let copy = try XCTUnwrap(command.makeCopyCommandEncoder())
            copy.copy(from: output, sourceOffset: .init(layer: 0, level: 0, x: 0, y: 0, z: 0),
                to: readback, destinationOffset: .init(offset: 0, imageWidth: 16, imageHeight: 1),
                size: .init(width: 2, height: 1, depth: 1))
            copy.endEncoding()
            let done = expectation(description: "sampler output readback")
            command.addCompletedHandler { _ in done.fulfill() }
            XCTAssertNoThrow(try command.commit())
            await fulfillment(of: [done], timeout: 10)
            let bytes = try XCTUnwrap(readback.contents()).assumingMemoryBound(to: UInt8.self)
            let actual = Array(UnsafeBufferPointer(start: bytes, count: 8))
            // At normalized u = 0.5, nearest selects texel 1; linear averages
            // the two texels. This checks output rather than sampler metadata.
            XCTAssertEqual(Array(actual[0..<4]), [0, 0, 255, 255])
            for (value, expected) in zip(actual[4..<8], [128, 0, 128, 255]) {
                XCTAssertLessThanOrEqual(abs(Int(value) - expected), 1)
            }
            withExtendedLifetime((context, queue, texture, output, command, samplers)) {}
        }
        try await waitUntil { releasedDevice == nil }
        try await waitUntil { Set(detachedServiceTasks.keys).isDisjoint(with: tasks) }
    }

    @MainActor
    func testNonMipmappedSamplerAlwaysReadsBaseLevel() async throws {
        let existingTasks = Set(detachedServiceTasks.keys)
        var tasks: Set<UUID> = []
        weak var releasedDevice: AnyObject?
        do {
            let context = try XCTUnwrap(makeGraphicsDeviceContext(api: .auto))
            releasedDevice = context.device as AnyObject
            #if DEBUG || ENABLE_VULKAN
                try await waitUntil { !Set(detachedServiceTasks.keys).subtracting(existingTasks).isEmpty }
                tasks = Set(detachedServiceTasks.keys).subtracting(existingTasks)
            #endif
            let device = context.device
            let queue = try XCTUnwrap(device.makeCommandQueue(flags: [.render, .copy]))
            let command = try XCTUnwrap(queue.makeCommandBuffer())
            let texture = try XCTUnwrap(device.makeTexture(descriptor: .init(
                textureType: .type2D, pixelFormat: .rgba8Unorm, width: 4, height: 4,
                mipmapLevels: 3, usage: [.sampled, .copyDestination])))
            let colors: [[UInt8]] = [[255, 0, 0, 255], [0, 255, 0, 255], [0, 0, 255, 255]]
            var uploads: [GPUBuffer] = []
            for level in 0..<3 {
                let side = 4 >> level
                var bytes = [UInt8](repeating: 0, count: 256 * side)
                for y in 0..<side {
                    for x in 0..<side {
                        let offset = y * 256 + x * 4
                        bytes.replaceSubrange(offset..<(offset + 4), with: colors[level])
                    }
                }
                let upload = try XCTUnwrap(device.makeBuffer(length: bytes.count,
                    storageMode: .shared, cpuCacheMode: .writeCombined))
                let pointer = try XCTUnwrap(upload.contents())
                bytes.withUnsafeBytes { pointer.copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
                upload.flush()
                uploads.append(upload)
                let copy = try XCTUnwrap(command.makeCopyCommandEncoder())
                copy.copy(from: upload, sourceOffset: .init(offset: 0, imageWidth: 64, imageHeight: side),
                    to: texture, destinationOffset: .init(layer: 0, level: level, x: 0, y: 0, z: 0),
                    size: .init(width: side, height: side, depth: 1))
                copy.endEncoding()
            }
            let vertex = try XCTUnwrap(device.makeShaderModule(from: AttachmentShaderFixtures.shader("contract_vertex")))
            let fragment = try XCTUnwrap(device.makeShaderModule(from: AttachmentShaderFixtures.shader("mip_fragment")))
            let pipeline = try XCTUnwrap(device.makeRenderPipelineState(descriptor: .init(
                vertexFunction: vertex.makeFunction(name: "contract_vertex", stage: .vertex),
                fragmentFunction: fragment.makeFunction(name: "mip_fragment", stage: .fragment),
                colorAttachments: [.init(index: 0, pixelFormat: .rgba8Unorm, blendState: .opaque)],
                primitiveTopology: .triangle)))
            let bindings = try XCTUnwrap(device.makeShaderBindingSet(layout: .init(bindings: [
                .init(binding: 3, type: .texture, arrayLength: 1),
                .init(binding: 5, type: .sampler, arrayLength: 1)])))
            bindings.setTexture(texture, binding: 3)
            var descriptors: [SamplerDescriptor] = []
            for linear in [false, true] {
                for clamped in [false, true] {
                    descriptors.append(SamplerDescriptor(
                        minFilter: linear ? .linear : .nearest, magFilter: linear ? .linear : .nearest,
                        mipFilter: .notMipmapped, lodMinClamp: clamped ? 1 : 0,
                        lodMaxClamp: clamped ? 2 : .greatestFiniteMagnitude))
                }
            }
            descriptors += [SamplerDescriptor(mipFilter: .nearest), SamplerDescriptor(mipFilter: .linear)]
            let samplers = try descriptors.map { try XCTUnwrap(device.makeSamplerState(descriptor: $0)) }
            let output = try XCTUnwrap(device.makeTexture(descriptor: .init(
                textureType: .type2D, pixelFormat: .rgba8Unorm, width: 6, height: samplers.count,
                usage: [.renderTarget, .copySource])))
            let encoder = try XCTUnwrap(command.makeRenderCommandEncoder(descriptor: .init(
                colorAttachments: [.init(renderTarget: output, loadAction: .clear, storeAction: .store,
                                         clearColor: .clear)])))
            encoder.setRenderPipelineState(pipeline)
            encoder.setCullMode(.none)
            encoder.setViewport(.init(x: 0, y: 0, width: 6, height: Double(samplers.count), nearZ: 0, farZ: 1))
            for (row, sampler) in samplers.enumerated() {
                bindings.setSamplerState(sampler, binding: 5)
                encoder.setResource(bindings, index: 0)
                encoder.setScissorRect(.init(x: 0, y: row, width: 6, height: 1))
                encoder.draw(vertexStart: 0, vertexCount: 3, instanceCount: 1, baseInstance: 0)
            }
            encoder.endEncoding()
            let readback = try XCTUnwrap(device.makeBuffer(length: 256 * samplers.count,
                storageMode: .shared, cpuCacheMode: .defaultCache))
            let pointer = try XCTUnwrap(readback.contents())
            pointer.initializeMemory(as: UInt8.self, repeating: 0, count: readback.length)
            readback.flush()
            let copy = try XCTUnwrap(command.makeCopyCommandEncoder())
            copy.copy(from: output, sourceOffset: .init(layer: 0, level: 0, x: 0, y: 0, z: 0),
                to: readback, destinationOffset: .init(offset: 0, imageWidth: 64, imageHeight: samplers.count),
                size: .init(width: 6, height: samplers.count, depth: 1))
            copy.endEncoding()
            let done = expectation(description: "nonmipmapped sampler output")
            command.addCompletedHandler { _ in done.fulfill() }
            XCTAssertNoThrow(try command.commit())
            await fulfillment(of: [done], timeout: 10)
            let bytes = Array(UnsafeRawBufferPointer(start: pointer, count: readback.length))
            for row in 0..<samplers.count {
                for column in 0..<6 {
                    let offset = row * 256 + column * 4
                    let pixel = Array(bytes[offset..<(offset + 4)])
                    if row < 4 {
                        XCTAssertEqual(pixel, colors[0], "Sampler \(row), LOD column \(column)")
                    } else if column != 3 {
                        XCTAssertEqual(pixel, colors[[0, 0, 1, 1, 2, 2][column]])
                    } else if row == 5 {
                        for (actual, expected) in zip(pixel, [0, 128, 128, 255]) {
                            XCTAssertLessThanOrEqual(abs(Int(actual) - expected), 1)
                        }
                    } else {
                        // The exact nearest-mip tie is a separate backend contract.
                        XCTAssertTrue(pixel == colors[1] || pixel == colors[2])
                    }
                }
                XCTAssertEqual(Array(bytes[(row * 256 + 24)..<((row + 1) * 256)]),
                               [UInt8](repeating: 0, count: 232))
            }
            withExtendedLifetime((context, queue, command, texture, output, uploads, samplers)) {}
        }
        try await waitUntil { releasedDevice == nil }
        try await waitUntil { Set(detachedServiceTasks.keys).isDisjoint(with: tasks) }
    }

    @MainActor
    func testRecordedViewsObserveOrderedWritesAndRetainBacking() async throws {
        try await checkViewWrites(orders: [.oneBuffer, .oneQueue, .synchronizedQueue])
    }

    @MainActor
    func testRecordedViewsObserveOrderedWritesAcrossIndependentQueues() async throws {
        try await checkViewWrites(orders: [.independentQueues])
    }

    @MainActor
    func testSampledScalarViewsObserveOrderedWritesAndRetainBacking() async throws {
        for format in [PixelFormat.r8Unorm, .rg8Unorm] {
            try await checkViewWrites(orders: [.oneBuffer, .oneQueue, .synchronizedQueue],
                                      sourceFormat: format)
        }
    }

    @MainActor
    func testSampledScalarViewsObserveOrderedWritesAcrossIndependentQueues() async throws {
        for format in [PixelFormat.r8Unorm, .rg8Unorm] {
            try await checkViewWrites(orders: [.independentQueues], sourceFormat: format)
        }
    }

    @MainActor
    func testSampledScalarViewsObserveOrderedWritesInComputePasses() async throws {
        for format in [PixelFormat.r8Unorm, .rg8Unorm] {
            try await checkViewWrites(orders: [.oneBuffer, .oneQueue, .synchronizedQueue],
                                      sourceFormat: format, computeConsumer: true)
        }
    }

    @MainActor
    func testSampledScalarViewsRespectEncoderSemaphoreBoundaries() async throws {
        for format in [PixelFormat.r8Unorm, .rg8Unorm] {
            try await checkViewWrites(orders: [.synchronizedQueue],
                                      sourceFormat: format, encoderWaits: true)
        }
    }

    @MainActor
    private func checkViewWrites(orders: [ViewWriteOrder],
                                 sourceFormat: PixelFormat = .rgba8Unorm,
                                 computeConsumer: Bool = false,
                                 encoderWaits: Bool = false) async throws {
        let existingTasks = Set(detachedServiceTasks.keys)
        var tasks: Set<UUID> = []
        weak var releasedDevice: AnyObject?
        var failure: Error?
        do {
            let context = try XCTUnwrap(makeGraphicsDeviceContext(api: .auto))
            releasedDevice = context.device as AnyObject
            #if DEBUG || ENABLE_VULKAN
                try await waitUntil { !Set(detachedServiceTasks.keys).subtracting(existingTasks).isEmpty }
                tasks = Set(detachedServiceTasks.keys).subtracting(existingTasks)
            #endif
            // Completion handlers can still retain the only available queue
            // after signaling the expectation. Reuse it across repetitions.
            let producerQueue = try XCTUnwrap(context.device.makeCommandQueue(flags: [.render, .compute]))
            let consumerQueue: CommandQueue
            if orders.contains(.independentQueues) {
                guard let queue = context.device.makeCommandQueue(flags: [.render, .copy]) else {
                    throw XCTSkip("The device has no second render queue for independent producer/consumer validation")
                }
                consumerQueue = queue
            } else {
                consumerQueue = producerQueue
            }
            for order in orders {
                for repetition in 0..<2 {
                    // Only commands and the readback leave the recording scope.
                    // Caller-held source, view and binding references leave scope
                    // before submission; recorded commands must retain their backing.
                    let (commands, readback) = try recordViewWrites(
                        device: context.device, order: order,
                        producerQueue: producerQueue, consumerQueue: consumerQueue,
                        sourceFormat: sourceFormat, computeConsumer: computeConsumer,
                        encoderWaits: encoderWaits)
                    let done = expectation(description: "ordered view readback")
                    done.expectedFulfillmentCount = commands.count
                    for command in commands {
                        command.addCompletedHandler { _ in done.fulfill() }
                        XCTAssertNoThrow(try command.commit())
                    }
                    await fulfillment(of: [done], timeout: 10)
                    let bytes = Array(UnsafeRawBufferPointer(
                        start: try XCTUnwrap(readback.contents()), count: readback.length))
                    var expected = [UInt8](repeating: 0, count: 256 * 6)
                    var colors: [[UInt8]] = [
                        [255, 0, 0, 255], [0, 255, 0, 255],
                        [0, 0, 255, 255], [255, 0, 0, 255]
                    ]
                    for index in colors.indices {
                        if sourceFormat == .r8Unorm { colors[index][1] = 0 }
                        if sourceFormat == .r8Unorm || sourceFormat == .rg8Unorm { colors[index][2] = 0 }
                    }
                    for (row, color) in colors.enumerated() {
                        for (column, selected) in [color, colors[0]].enumerated() {
                            let pixel = computeConsumer
                                ? selected.map { Float($0) / 255 }.withUnsafeBytes { Array($0) } : selected
                            let offset = (row + 1) * 256 + (column + 1) * pixel.count
                            expected.replaceSubrange(offset..<(offset + pixel.count), with: pixel)
                        }
                    }
                    // Includes the untouched image border, all channels and row padding.
                    XCTAssertEqual(bytes, expected, "\(sourceFormat), \(order), repetition \(repetition)")
                }
            }
        } catch {
            failure = error
        }
        try await waitUntil { releasedDevice == nil }
        try await waitUntil { Set(detachedServiceTasks.keys).isDisjoint(with: tasks) }
        if let failure { throw failure }
    }

    private enum ViewWriteOrder {
        case oneBuffer
        case oneQueue
        case synchronizedQueue
        case independentQueues
    }

    private func recordViewWrites(device: GraphicsDevice, order: ViewWriteOrder,
                                  producerQueue: CommandQueue, consumerQueue: CommandQueue,
                                  sourceFormat: PixelFormat, computeConsumer: Bool,
                                  encoderWaits: Bool) throws
        -> (commands: [CommandBuffer], readback: GPUBuffer) {
        let boundary = order == .synchronizedQueue || order == .independentQueues
            ? try XCTUnwrap(device.makeSemaphore()) : nil
        let source = try XCTUnwrap(device.makeTexture(descriptor: .init(
            textureType: .type2D, pixelFormat: sourceFormat, width: 4, height: 4,
            usage: [.renderTarget, .sampled, .copySource, .pixelFormatView])))
        let snapshot = try XCTUnwrap(device.makeTexture(descriptor: .init(
            textureType: .type2D, pixelFormat: sourceFormat, width: 4, height: 4,
            usage: [.sampled, .copyDestination, .pixelFormatView])))
        let sampler = try XCTUnwrap(device.makeSamplerState(descriptor: .init(
            minFilter: .linear, magFilter: .linear)))
        let readback = try XCTUnwrap(device.makeBuffer(length: 256 * 6,
            storageMode: .shared, cpuCacheMode: .defaultCache))
        try XCTUnwrap(readback.contents()).initializeMemory(
            as: UInt8.self, repeating: 0, count: readback.length)
        readback.flush()
        let viewFormat: PixelFormat = switch sourceFormat {
        case .r8Unorm: .r8Unorm_srgb
        case .rg8Unorm: .rg8Unorm_srgb
        default: .rgba8Unorm_srgb
        }
        let bindings = try [source, snapshot].map { texture in
            let view = try XCTUnwrap(texture.makeSampledTextureView(pixelFormat: viewFormat))
            XCTAssertEqual(view.pixelFormat, viewFormat)
            XCTAssertEqual(view.width, texture.width)
            XCTAssertEqual(view.height, texture.height)
            var layout: [ShaderBinding] = [
                .init(binding: 3, type: .texture, arrayLength: 1),
                .init(binding: 5, type: .sampler, arrayLength: 1)
            ]
            if computeConsumer { layout.append(.init(binding: 7, type: .storageBuffer, arrayLength: 1)) }
            let binding = try XCTUnwrap(device.makeShaderBindingSet(layout: .init(bindings: layout)))
            binding.setTexture(view, binding: 3)
            binding.setSamplerState(sampler, binding: 5)
            #if ENABLE_VULKAN
                if let sampled = view as? VulkanSampledTextureView,
                   let captured = binding as? VulkanShaderBindingSet {
                    let first = try XCTUnwrap(captured.makeDescriptorSet())
                    let second = try XCTUnwrap(captured.makeDescriptorSet())
                    let firstView = try XCTUnwrap(first.bindings.flatMap(\.imageViews).first)
                    let secondView = try XCTUnwrap(second.bindings.flatMap(\.imageViews).first)
                    XCTAssertFalse(firstView.image === secondView.image,
                                   "Recorded consumers must not share a writable expansion")
                    let firstPreparation = try XCTUnwrap(firstView.samplingPreparation as? VulkanSampledTextureView.Preparation)
                    let secondPreparation = try XCTUnwrap(secondView.samplingPreparation as? VulkanSampledTextureView.Preparation)
                    XCTAssertTrue(firstPreparation.source === sampled.parent.captureBacking())
                    XCTAssertTrue(secondPreparation.source === firstPreparation.source)
                }
            #endif
            return binding
        }
        let vertex = try XCTUnwrap(device.makeShaderModule(
            from: AttachmentShaderFixtures.shader("contract_vertex")))
        let fragment = try XCTUnwrap(device.makeShaderModule(
            from: AttachmentShaderFixtures.shader("ordinary_fragment")))
        let pipeline = try XCTUnwrap(device.makeRenderPipelineState(descriptor: .init(
            vertexFunction: vertex.makeFunction(name: "contract_vertex", stage: .vertex),
            fragmentFunction: fragment.makeFunction(name: "ordinary_fragment", stage: .fragment),
            colorAttachments: [.init(index: 0, pixelFormat: .rgba8Unorm, blendState: .opaque)],
            primitiveTopology: .triangle)))
        var computePipeline: ComputePipelineState?
        if computeConsumer {
            let module = try XCTUnwrap(device.makeShaderModule(
                from: AttachmentShaderFixtures.shader("sampled_compute")))
            let function = try XCTUnwrap(module.makeFunction(name: "sampled_compute", stage: .compute))
            computePipeline = try XCTUnwrap(device.makeComputePipelineState(descriptor: .init(
                computeFunction: function)))
        }
        let output = try XCTUnwrap(device.makeTexture(descriptor: .init(
            textureType: .type2D, pixelFormat: .rgba8Unorm, width: 4, height: 6,
            usage: [.renderTarget, .copySource])))
        let single = order == .oneBuffer ? try XCTUnwrap(producerQueue.makeCommandBuffer()) : nil
        var commands: [CommandBuffer] = []
        let colors: [LinearSRGBColor] = [.red, .green, .blue, .red]
        for (row, color) in colors.enumerated() {
            let producer = try XCTUnwrap(single ?? producerQueue.makeCommandBuffer())
            if let boundary, row > 0 {
                // The next write must wait for the previous view read as well.
                producer.encodeWaitSemaphore(boundary, value: UInt64(row * 2))
            }
            let clear = try XCTUnwrap(producer.makeRenderCommandEncoder(descriptor: .init(
                colorAttachments: [.init(renderTarget: source, loadAction: .clear,
                                         storeAction: .store, clearColor: AnyColor(color))])))
            clear.endEncoding()
            if row == 0 {
                let copy = try XCTUnwrap(producer.makeCopyCommandEncoder())
                copy.copy(from: source, sourceOffset: .init(layer: 0, level: 0, x: 0, y: 0, z: 0),
                          to: snapshot, destinationOffset: .init(layer: 0, level: 0, x: 0, y: 0, z: 0),
                          size: .init(width: 4, height: 4, depth: 1))
                copy.endEncoding()
            }
            if let boundary {
                producer.encodeSignalSemaphore(boundary, value: UInt64(row * 2 + 1))
            }
            let consumer = try XCTUnwrap(single ?? consumerQueue.makeCommandBuffer())
            if let boundary, !encoderWaits {
                consumer.encodeWaitSemaphore(boundary, value: UInt64(row * 2 + 1))
            }
            if let computePipeline {
                let compute = try XCTUnwrap(consumer.makeComputeCommandEncoder())
                compute.setComputePipelineState(computePipeline)
                var outputs: [GPUBuffer] = []
                for binding in bindings {
                    let output = try XCTUnwrap(device.makeBuffer(length: 16,
                        storageMode: .shared, cpuCacheMode: .defaultCache))
                    try XCTUnwrap(output.contents()).initializeMemory(as: UInt8.self, repeating: 0, count: 16)
                    output.flush()
                    outputs.append(output)
                    binding.setBuffer(output, offset: 0, length: 16, binding: 7)
                    compute.setResource(binding, index: 0)
                    var outputIndex = UInt32(0)
                    withUnsafeBytes(of: &outputIndex) {
                        compute.pushConstant(stages: .compute, offset: 0, data: Data($0))
                    }
                    compute.dispatch(numGroupX: 1, numGroupY: 1, numGroupZ: 1)
                }
                compute.endEncoding()
                let copy = try XCTUnwrap(consumer.makeCopyCommandEncoder())
                for (column, output) in outputs.enumerated() {
                    copy.copy(from: output, sourceOffset: 0, to: readback,
                              destinationOffset: (row + 1) * 256 + (column + 1) * 16, size: 16)
                }
                copy.endEncoding()
            } else {
                let draw = try XCTUnwrap(consumer.makeRenderCommandEncoder(descriptor: .init(
                    colorAttachments: [.init(renderTarget: output,
                                             loadAction: row == 0 ? .clear : .load,
                                             storeAction: .store, clearColor: .clear)])))
                if let boundary, encoderWaits, row % 2 == 0 {
                    draw.waitSemaphoreValue(boundary, value: UInt64(row * 2 + 1))
                    draw.signalSemaphoreValue(boundary, value: UInt64(row * 2 + 2))
                }
                draw.setViewport(.init(x: 0, y: 0, width: 4, height: 6, nearZ: 0, farZ: 1))
                draw.setCullMode(.none)
                draw.setRenderPipelineState(pipeline)
                for (column, binding) in bindings.enumerated() {
                    draw.setResource(binding, index: 0)
                    draw.setScissorRect(.init(x: column + 1, y: row + 1, width: 1, height: 1))
                    draw.draw(vertexStart: 0, vertexCount: 3, instanceCount: 1, baseInstance: 0)
                }
                if let boundary, encoderWaits, row % 2 != 0 {
                    draw.waitSemaphoreValue(boundary, value: UInt64(row * 2 + 1))
                    draw.signalSemaphoreValue(boundary, value: UInt64(row * 2 + 2))
                }
                draw.endEncoding()
            }
            if !computeConsumer && row == colors.count - 1 {
                let copy = try XCTUnwrap(consumer.makeCopyCommandEncoder())
                copy.copy(from: output, sourceOffset: .init(layer: 0, level: 0, x: 0, y: 0, z: 0),
                          to: readback, destinationOffset: .init(offset: 0, imageWidth: 64, imageHeight: 6),
                          size: .init(width: 4, height: 6, depth: 1))
                copy.endEncoding()
            }
            if let boundary, !encoderWaits {
                consumer.encodeSignalSemaphore(boundary, value: UInt64(row * 2 + 2))
            }
            if single == nil {
                commands += [producer, consumer]
            }
        }
        if let single { commands.append(single) }
        return (commands, readback)
    }

    @MainActor
    private func waitUntil(_ predicate: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while !predicate() && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(predicate(), "The graphics device service must follow device lifetime")
    }
}
