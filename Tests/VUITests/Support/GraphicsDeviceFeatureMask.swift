import Foundation
import VVD

/// Restricts a real device's advertised features while retaining GPU execution.
class GraphicsDeviceFeatureMask: GraphicsDevice, @unchecked Sendable {
    let base: GraphicsDevice
    private let maskedFeatures: GraphicsDeviceFeatures
    var features: GraphicsDeviceFeatures { maskedFeatures }
    var name: String { base.name }
    private let lock = NSLock()
    private var outputs: [String: [ShaderDataType]] = [:]
    private let enforceHalfStageIO: Bool
    private var rejectedStageIO: [String] = []

    var rejectedHalfStageIOShaders: [String] {
        lock.lock()
        defer { lock.unlock() }
        return rejectedStageIO
    }

    var loadedShaderOutputs: [String: [ShaderDataType]] {
        lock.lock()
        defer { lock.unlock() }
        return outputs
    }

    init(_ base: GraphicsDevice, features: GraphicsDeviceFeatures,
         enforceHalfStageIO: Bool = false) {
        self.base = base
        self.maskedFeatures = base.features.intersection(features)
        self.enforceHalfStageIO = enforceHalfStageIO
    }

    // Existing buffers can join an allocation-injection device without changing
    // the underlying submission or losing encoder/resource device identity.
    func wrapping(_ commands: CommandBuffer) -> CommandBuffer {
        Buffer(base: commands, queue: Queue(base: commands.commandQueue, owner: self))
    }

    func wrapping(_ queue: CommandQueue) -> CommandQueue {
        Queue(base: queue, owner: self)
    }

    func wrapping(_ texture: Texture) -> Texture {
        MaskedTexture(base: Self.unwrap(texture), owner: self)
    }

    // CPU verification can use the real device after fault-injection allocations
    // have been disabled, while rendering retains the proxy's identity.
    static func unwrappedTexture(_ texture: Texture) -> Texture { unwrap(texture) }
    static func unwrappedBuffer(_ buffer: GPUBuffer) -> GPUBuffer { unwrap(buffer) }

    func makeCommandQueue(flags: CommandQueueFlags) -> CommandQueue? {
        base.makeCommandQueue(flags: flags).map { Queue(base: $0, owner: self) }
    }

    func makeShaderModule(from shader: VVD.SPIRVModule) -> ShaderModule? {
        lock.lock()
        outputs[shader.name] = shader.outputAttributes.map(\.type)
        if enforceHalfStageIO && !features.contains(.float16InputOutput) {
            var offset = 5
            while offset < shader.spirvData.count {
                let instruction = shader.spirvData[offset]
                let count = Int(instruction >> 16)
                precondition(count > 0 && offset + count <= shader.spirvData.count)
                // OpCapability StorageInputOutput16 is separate from Float16
                // arithmetic and may not be forwarded to a restricted device.
                if instruction & 0xffff == 17 && count == 2 && shader.spirvData[offset + 1] == 4436 {
                    rejectedStageIO.append(shader.name)
                    lock.unlock()
                    return nil
                }
                offset += count
            }
        }
        lock.unlock()
        return base.makeShaderModule(from: shader).map { Module(base: $0, owner: self) }
    }

    func makeShaderBindingSet(layout: ShaderBindingSetLayout) -> ShaderBindingSet? {
        base.makeShaderBindingSet(layout: layout).map { Bindings(base: $0, owner: self) }
    }

    func didSetTextures(_ textures: [Texture?], binding: Int) {}
    func willMakeRenderCommandEncoder(_ descriptor: RenderPassDescriptor) {}
    func willMakeTextureAliasable(_ texture: Texture) {}

    func setTexturePurgeableState(_ state: TexturePurgeableState,
                                 texture: Texture) -> TexturePurgeableState {
        texture.setPurgeableState(state)
    }

    func setBufferPurgeableState(_ state: BufferPurgeableState,
                                buffer: GPUBuffer) -> BufferPurgeableState {
        buffer.setPurgeableState(state)
    }

    func makeRenderPipelineState(descriptor: RenderPipelineDescriptor,
                                 reflection: UnsafeMutablePointer<PipelineReflection>?) -> RenderPipelineState? {
        var descriptor = descriptor
        descriptor.vertexFunction = descriptor.vertexFunction.map(Self.unwrap)
        descriptor.fragmentFunction = descriptor.fragmentFunction.map(Self.unwrap)
        return base.makeRenderPipelineState(descriptor: descriptor, reflection: reflection)
    }
    func makeComputePipelineState(descriptor: ComputePipelineDescriptor,
                                  reflection: UnsafeMutablePointer<PipelineReflection>?) -> ComputePipelineState? {
        var descriptor = descriptor
        descriptor.computeFunction = descriptor.computeFunction.map(Self.unwrap)
        return base.makeComputePipelineState(descriptor: descriptor, reflection: reflection)
    }
    func makeDepthStencilState(descriptor: DepthStencilDescriptor) -> DepthStencilState? {
        base.makeDepthStencilState(descriptor: descriptor)
    }
    func makeBuffer(length: Int, storageMode: StorageMode, cpuCacheMode: CPUCacheMode) -> GPUBuffer? {
        base.makeBuffer(length: length, storageMode: storageMode, cpuCacheMode: cpuCacheMode).map { MaskedBuffer(base: $0, owner: self) }
    }
    func makeTexture(descriptor: TextureDescriptor) -> Texture? {
        base.makeTexture(descriptor: descriptor).map { MaskedTexture(base: $0, owner: self) }
    }
    func makeTextureBuffer(pixelFormat: PixelFormat, width: Int, height: Int) -> TextureBuffer? {
        base.makeTextureBuffer(pixelFormat: pixelFormat, width: width, height: height)
            .map { MaskedTextureBuffer(base: $0, owner: self) }
    }

    private final class MaskedTextureBuffer: TextureBuffer {
        let base: TextureBuffer
        let owner: GraphicsDeviceFeatureMask
        var device: GraphicsDevice { owner }
        var length: Int { base.length }
        var width: Int { base.width }
        var height: Int { base.height }
        var bytesPerRow: Int { base.bytesPerRow }
        var pixelFormat: PixelFormat { base.pixelFormat }
        init(base: TextureBuffer, owner: GraphicsDeviceFeatureMask) {
            self.base = base
            self.owner = owner
        }
        func contents() -> UnsafeMutableRawPointer? { base.contents() }
        func flush() { base.flush() }
        func setPurgeableState(_ state: BufferPurgeableState) -> BufferPurgeableState {
            owner.setBufferPurgeableState(state, buffer: base)
        }
        func makeTexture() -> Texture? {
            base.makeTexture().map { MaskedTexture(base: $0, owner: owner) }
        }
    }
    func textureHeapRequirements(descriptor: TextureDescriptor) -> TextureHeapRequirements? {
        base.textureHeapRequirements(descriptor: descriptor).map { HeapRequirements(base: $0, owner: self) }
    }
    func makeTextureHeap(size: Int, requirements: TextureHeapRequirements) -> TextureHeap? {
        guard let requirements = requirements as? HeapRequirements, requirements.owner === self else { return nil }
        return base.makeTextureHeap(size: size, requirements: requirements.base).map { Heap(base: $0, owner: self) }
    }

    private final class HeapRequirements: TextureHeapRequirements, @unchecked Sendable {
        let base: TextureHeapRequirements
        let owner: GraphicsDeviceFeatureMask
        var device: GraphicsDevice { owner }
        var descriptor: TextureDescriptor { base.descriptor }
        var size: Int { base.size }
        var alignment: Int { base.alignment }
        var supportsHeapAllocation: Bool { base.supportsHeapAllocation }
        init(base: TextureHeapRequirements, owner: GraphicsDeviceFeatureMask) {
            self.base = base
            self.owner = owner
        }
    }

    private final class Heap: TextureHeap, @unchecked Sendable {
        let base: TextureHeap
        let owner: GraphicsDeviceFeatureMask
        var device: GraphicsDevice { owner }
        var size: Int { base.size }
        var usedSize: Int { base.usedSize }
        init(base: TextureHeap, owner: GraphicsDeviceFeatureMask) {
            self.base = base
            self.owner = owner
        }
        func setPurgeableState(_ state: TextureHeapPurgeableState) -> TextureHeapPurgeableState {
            base.setPurgeableState(state)
        }
        func makeTexture(requirements: TextureHeapRequirements) -> Texture? {
            guard let requirements = requirements as? HeapRequirements, requirements.owner === owner else { return nil }
            return base.makeTexture(requirements: requirements.base).map { MaskedTexture(base: $0, owner: owner) }
        }
    }
    func makeTransientRenderTarget(type: TextureType, pixelFormat: PixelFormat,
                                   width: Int, height: Int, depth: Int, sampleCount: Int) -> Texture? {
        base.makeTransientRenderTarget(type: type, pixelFormat: pixelFormat, width: width,
            height: height, depth: depth, sampleCount: sampleCount).map { MaskedTexture(base: $0, owner: self) }
    }
    func makeSamplerState(descriptor: SamplerDescriptor) -> SamplerState? {
        base.makeSamplerState(descriptor: descriptor)
    }
    func makeEvent() -> GPUEvent? { base.makeEvent() }
    func makeSemaphore() -> GPUSemaphore? { base.makeSemaphore() }

    private final class Queue: CommandQueue, @unchecked Sendable {
        let base: CommandQueue
        let owner: GraphicsDeviceFeatureMask
        var device: GraphicsDevice { owner }
        var flags: CommandQueueFlags { base.flags }

        init(base: CommandQueue, owner: GraphicsDeviceFeatureMask) {
            self.base = base
            self.owner = owner
        }
        func makeCommandBuffer() -> CommandBuffer? {
            base.makeCommandBuffer().map { Buffer(base: $0, queue: self) }
        }
        @MainActor
        func makeSwapChain(target: any Window) -> SwapChain? { base.makeSwapChain(target: target) }
    }

    private final class Buffer: CommandBuffer, @unchecked Sendable {
        let base: CommandBuffer
        let queue: Queue
        var commandQueue: CommandQueue { queue }
        var device: GraphicsDevice { queue.device }
        var status: CommandBufferStatus { base.status }

        init(base: CommandBuffer, queue: Queue) {
            self.base = base
            self.queue = queue
        }
        func makeRenderCommandEncoder(descriptor: RenderPassDescriptor) -> RenderCommandEncoder? {
            queue.owner.willMakeRenderCommandEncoder(descriptor)
            var descriptor = descriptor
            for i in descriptor.colorAttachments.indices {
                descriptor.colorAttachments[i].renderTarget = descriptor.colorAttachments[i].renderTarget.map(unwrap)
                descriptor.colorAttachments[i].resolveTarget = descriptor.colorAttachments[i].resolveTarget.map(unwrap)
            }
            descriptor.depthStencilAttachment.renderTarget = descriptor.depthStencilAttachment.renderTarget.map(unwrap)
            descriptor.depthStencilAttachment.resolveTarget = descriptor.depthStencilAttachment.resolveTarget.map(unwrap)
            return base.makeRenderCommandEncoder(descriptor: descriptor).map {
                RenderEncoder(base: $0, commandBuffer: self)
            }
        }
        func makeComputeCommandEncoder() -> ComputeCommandEncoder? {
            base.makeComputeCommandEncoder().map { ComputeEncoder(base: $0, commandBuffer: self) }
        }
        func makeCopyCommandEncoder() -> CopyCommandEncoder? {
            base.makeCopyCommandEncoder().map { CopyEncoder(base: $0, commandBuffer: self) }
        }
        func encodeWaitEvent(_ event: GPUEvent) { base.encodeWaitEvent(event) }
        func encodeSignalEvent(_ event: GPUEvent) { base.encodeSignalEvent(event) }
        func encodeWaitSemaphore(_ semaphore: GPUSemaphore, value: UInt64) {
            base.encodeWaitSemaphore(semaphore, value: value)
        }
        func encodeSignalSemaphore(_ semaphore: GPUSemaphore, value: UInt64) {
            base.encodeSignalSemaphore(semaphore, value: value)
        }
        func addCompletedHandler(_ handler: @escaping @Sendable (CommandBuffer) -> Void) {
            // The base buffer retains completion handlers between submissions.
            // Retaining this wrapper here would form a buffer/handler cycle.
            base.addCompletedHandler { [weak self, queue] buffer in
                handler(self ?? Buffer(base: buffer, queue: queue))
            }
        }
        func addCompletedHandler(_ handler: @escaping @Sendable (CommandBuffer, CommandBufferError?) -> Void) {
            base.addCompletedHandler { [weak self, queue] buffer, error in
                handler(self ?? Buffer(base: buffer, queue: queue), error)
            }
        }
        func commit() throws(CommandBufferError) { try base.commit() }
    }

    // The advertised device also owns its textures. Keep that identity visible
    // to resource preparation, and unwrap only at the real backend boundary.
    private static func unwrap(_ texture: Texture) -> Texture {
        (texture as? MaskedTexture)?.base ?? texture
    }

    private static func unwrap(_ bindings: ShaderBindingSet) -> ShaderBindingSet {
        (bindings as? Bindings)?.base ?? bindings
    }

    private static func unwrap(_ buffer: GPUBuffer) -> GPUBuffer {
        if let buffer = buffer as? MaskedTextureBuffer { return buffer.base }
        return (buffer as? MaskedBuffer)?.base ?? buffer
    }

    private static func unwrap(_ function: ShaderFunction) -> ShaderFunction {
        (function as? Function)?.base ?? function
    }

    private final class MaskedBuffer: GPUBuffer {
        let base: GPUBuffer
        let owner: GraphicsDeviceFeatureMask
        var device: GraphicsDevice { owner }
        var length: Int { base.length }
        init(base: GPUBuffer, owner: GraphicsDeviceFeatureMask) {
            self.base = base
            self.owner = owner
        }
        func contents() -> UnsafeMutableRawPointer? { base.contents() }
        func flush() { base.flush() }
    }

    private struct Module: ShaderModule {
        let base: ShaderModule
        let owner: GraphicsDeviceFeatureMask
        var device: GraphicsDevice { owner }
        var functionNames: [(name: String, stage: ShaderStage)] { base.functionNames }
        func makeFunction(name: String, stage: ShaderStage) -> ShaderFunction? {
            base.makeFunction(name: name, stage: stage).map { Function(base: $0, owner: owner) }
        }
        func makeFunction(name: String, stage: ShaderStage,
                          constantValues: [ShaderFunctionConstantValue]) -> ShaderFunction? {
            base.makeFunction(name: name, stage: stage, constantValues: constantValues).map {
                Function(base: $0, owner: owner)
            }
        }
    }

    private struct Function: ShaderFunction {
        let base: ShaderFunction
        let owner: GraphicsDeviceFeatureMask
        var device: GraphicsDevice { owner }
        var stageInputAttributes: [ShaderAttribute] { base.stageInputAttributes }
        var colorAttachmentInputIndices: [Int] { base.colorAttachmentInputIndices }
        var functionConstants: [String: ShaderFunctionConstant] { base.functionConstants }
        var functionName: String { base.functionName }
        var stage: ShaderStage { base.stage }
    }

    private final class MaskedTexture: Texture {
        let base: Texture
        let owner: GraphicsDeviceFeatureMask
        var revision: Revision { base.revision }
        func markContentChanged() { base.markContentChanged() }
        var device: GraphicsDevice { owner }
        var width: Int { base.width }
        var height: Int { base.height }
        var depth: Int { base.depth }
        var mipmapCount: Int { base.mipmapCount }
        var arrayLength: Int { base.arrayLength }
        var sampleCount: Int { base.sampleCount }
        var type: TextureType { base.type }
        var pixelFormat: PixelFormat { base.pixelFormat }
        var isTransient: Bool { base.isTransient }
        var allocatedSize: Int { base.allocatedSize }
        var isAliasable: Bool { base.isAliasable }
        func makeAliasable() {
            owner.willMakeTextureAliasable(base)
            base.makeAliasable()
        }
        func setPurgeableState(_ state: TexturePurgeableState) -> TexturePurgeableState {
            owner.setTexturePurgeableState(state, texture: base)
        }

        init(base: Texture, owner: GraphicsDeviceFeatureMask) {
            self.base = base
            self.owner = owner
        }
        func makeTextureView(pixelFormat: PixelFormat) -> Texture? {
            base.makeTextureView(pixelFormat: pixelFormat).map { MaskedTexture(base: $0, owner: owner) }
        }
        func makeSampledTextureView(pixelFormat: PixelFormat) -> Texture? {
            base.makeSampledTextureView(pixelFormat: pixelFormat).map { MaskedTexture(base: $0, owner: owner) }
        }
        func makeSampledTextureView(pixelFormat: PixelFormat, swizzle: TextureSwizzle) -> Texture? {
            base.makeSampledTextureView(pixelFormat: pixelFormat, swizzle: swizzle)
                .map { MaskedTexture(base: $0, owner: owner) }
        }
    }

    private struct Bindings: ShaderBindingSet {
        let base: ShaderBindingSet
        let owner: GraphicsDeviceFeatureMask
        var device: GraphicsDevice { owner }
        func setBuffer(_ buffer: GPUBuffer?, offset: Int, length: Int, binding: Int) {
            base.setBuffer(buffer.map(unwrap), offset: offset, length: length, binding: binding)
        }
        func setBufferArray(_ buffers: [BufferBindingInfo?], binding: Int) {
            base.setBufferArray(buffers.map { $0.map {
                .init(buffer: unwrap($0.buffer), offset: $0.offset, length: $0.length)
            } }, binding: binding)
        }
        func setTexture(_ texture: Texture?, binding: Int) {
            base.setTexture(texture.map(unwrap), binding: binding)
            owner.didSetTextures([texture], binding: binding)
        }
        func setTextureArray(_ textures: [Texture?], binding: Int) {
            base.setTextureArray(textures.map { $0.map(unwrap) }, binding: binding)
            owner.didSetTextures(textures, binding: binding)
        }
        func setSamplerState(_ sampler: SamplerState, binding: Int) {
            base.setSamplerState(sampler, binding: binding)
        }
        func setSamplerStateArray(_ samplers: [SamplerState], binding: Int) {
            base.setSamplerStateArray(samplers, binding: binding)
        }
    }

    private struct CopyEncoder: CopyCommandEncoder {
        let base: CopyCommandEncoder
        let commandBuffer: CommandBuffer
        var isCompleted: Bool { base.isCompleted }
        func endEncoding() { base.endEncoding() }
        func waitEvent(_ event: GPUEvent) { base.waitEvent(event) }
        func signalEvent(_ event: GPUEvent) { base.signalEvent(event) }
        func waitSemaphoreValue(_ semaphore: GPUSemaphore, value: UInt64) {
            base.waitSemaphoreValue(semaphore, value: value)
        }
        func signalSemaphoreValue(_ semaphore: GPUSemaphore, value: UInt64) {
            base.signalSemaphoreValue(semaphore, value: value)
        }

        func copy(from: GPUBuffer, sourceOffset: Int, to: GPUBuffer, destinationOffset: Int, size: Int) {
            base.copy(from: unwrap(from), sourceOffset: sourceOffset, to: unwrap(to), destinationOffset: destinationOffset, size: size)
        }
        func copy(from: GPUBuffer, sourceOffset: BufferImageOrigin, to: Texture,
                  destinationOffset: TextureOrigin, size: TextureSize) {
            base.copy(from: unwrap(from), sourceOffset: sourceOffset, to: unwrap(to), destinationOffset: destinationOffset, size: size)
        }
        func copy(from: Texture, sourceOffset: TextureOrigin, to: GPUBuffer,
                  destinationOffset: BufferImageOrigin, size: TextureSize) {
            base.copy(from: unwrap(from), sourceOffset: sourceOffset, to: unwrap(to), destinationOffset: destinationOffset, size: size)
        }
        func copy(from: Texture, sourceOffset: TextureOrigin, to: Texture,
                  destinationOffset: TextureOrigin, size: TextureSize) {
            base.copy(from: unwrap(from), sourceOffset: sourceOffset, to: unwrap(to), destinationOffset: destinationOffset, size: size)
        }
        func fill(buffer: GPUBuffer, offset: Int, length: Int, value: UInt8) {
            base.fill(buffer: unwrap(buffer), offset: offset, length: length, value: value)
        }
    }

    private struct RenderEncoder: RenderCommandEncoder {
        let base: RenderCommandEncoder
        let commandBuffer: CommandBuffer
        var isCompleted: Bool { base.isCompleted }
        func endEncoding() { base.endEncoding() }
        func waitEvent(_ event: GPUEvent) { base.waitEvent(event) }
        func signalEvent(_ event: GPUEvent) { base.signalEvent(event) }
        func waitSemaphoreValue(_ semaphore: GPUSemaphore, value: UInt64) {
            base.waitSemaphoreValue(semaphore, value: value)
        }
        func signalSemaphoreValue(_ semaphore: GPUSemaphore, value: UInt64) {
            base.signalSemaphoreValue(semaphore, value: value)
        }

        func setResource(_ bindings: ShaderBindingSet, index: Int) { base.setResource(unwrap(bindings), index: index) }
        func setViewport(_ viewport: Viewport) { base.setViewport(viewport) }
        func setScissorRect(_ rect: ScissorRect) { base.setScissorRect(rect) }
        func setRenderPipelineState(_ state: RenderPipelineState) { base.setRenderPipelineState(state) }
        func setVertexBuffer(_ buffer: GPUBuffer, offset: Int, index: Int) {
            base.setVertexBuffer(unwrap(buffer), offset: offset, index: index)
        }
        func setVertexBuffers(_ buffers: [GPUBuffer], offsets: [Int], index: Int) {
            base.setVertexBuffers(buffers.map(unwrap), offsets: offsets, index: index)
        }
        func setDepthStencilState(_ state: DepthStencilState?) { base.setDepthStencilState(state) }
        func setDepthClipMode(_ mode: DepthClipMode) { base.setDepthClipMode(mode) }
        func setCullMode(_ mode: CullMode) { base.setCullMode(mode) }
        func setFrontFacing(_ winding: Winding) { base.setFrontFacing(winding) }
        func setBlendColor(red: Float, green: Float, blue: Float, alpha: Float) {
            base.setBlendColor(red: red, green: green, blue: blue, alpha: alpha)
        }
        func setStencilReferenceValue(_ value: UInt32) { base.setStencilReferenceValue(value) }
        func setStencilReferenceValues(front: UInt32, back: UInt32) {
            base.setStencilReferenceValues(front: front, back: back)
        }
        func setDepthBias(_ depthBias: Float, slopeScale: Float, clamp: Float) {
            base.setDepthBias(depthBias, slopeScale: slopeScale, clamp: clamp)
        }
        func pushConstant<D: DataProtocol>(stages: ShaderStageFlags, offset: Int, data: D) {
            base.pushConstant(stages: stages, offset: offset, data: data)
        }
        func memoryBarrier(after: RenderStages, before: RenderStages) { base.memoryBarrier(after: after, before: before) }
        func draw(vertexStart: Int, vertexCount: Int, instanceCount: Int, baseInstance: Int) {
            base.draw(vertexStart: vertexStart, vertexCount: vertexCount, instanceCount: instanceCount, baseInstance: baseInstance)
        }
        func drawIndexed(indexCount: Int, indexType: IndexType, indexBuffer: GPUBuffer, indexBufferOffset: Int,
                         instanceCount: Int, baseVertex: Int, baseInstance: Int) {
            base.drawIndexed(indexCount: indexCount, indexType: indexType, indexBuffer: unwrap(indexBuffer),
                indexBufferOffset: indexBufferOffset, instanceCount: instanceCount, baseVertex: baseVertex, baseInstance: baseInstance)
        }
    }

    private struct ComputeEncoder: ComputeCommandEncoder {
        let base: ComputeCommandEncoder
        let commandBuffer: CommandBuffer
        var isCompleted: Bool { base.isCompleted }
        func endEncoding() { base.endEncoding() }
        func waitEvent(_ event: GPUEvent) { base.waitEvent(event) }
        func signalEvent(_ event: GPUEvent) { base.signalEvent(event) }
        func waitSemaphoreValue(_ semaphore: GPUSemaphore, value: UInt64) {
            base.waitSemaphoreValue(semaphore, value: value)
        }
        func signalSemaphoreValue(_ semaphore: GPUSemaphore, value: UInt64) {
            base.signalSemaphoreValue(semaphore, value: value)
        }

        func setResource(_ bindings: ShaderBindingSet, index: Int) { base.setResource(unwrap(bindings), index: index) }
        func setComputePipelineState(_ state: ComputePipelineState) { base.setComputePipelineState(state) }
        func pushConstant<D: DataProtocol>(stages: ShaderStageFlags, offset: Int, data: D) {
            base.pushConstant(stages: stages, offset: offset, data: data)
        }
        func memoryBarrier() { base.memoryBarrier() }
        func dispatch(numGroupX: Int, numGroupY: Int, numGroupZ: Int) {
            base.dispatch(numGroupX: numGroupX, numGroupY: numGroupY, numGroupZ: numGroupZ)
        }
    }
}
