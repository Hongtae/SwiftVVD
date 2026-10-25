import Foundation
import VVD
@testable import VUI

/// Counts actual render encoder requests while forwarding work to a real device.
final class RenderPassCountingCommandBuffer: CommandBuffer {
    let base: any CommandBuffer
    private(set) var descriptors: [RenderPassDescriptor] = []
    private(set) var encoders: [RenderPassCommandRecorder] = []
    var captureVertices = false
    var deviceOverride: GraphicsDevice?
    var onCreateRenderEncoder: (() -> Void)?
    var onEndRenderEncoding: (() -> Void)?

    init(_ base: any CommandBuffer) { self.base = base }
    var commandQueue: any CommandQueue { base.commandQueue }
    var device: any GraphicsDevice { deviceOverride ?? base.device }
    var status: CommandBufferStatus { base.status }
    func makeRenderCommandEncoder(descriptor: RenderPassDescriptor) -> (any RenderCommandEncoder)? {
        onCreateRenderEncoder?()
        descriptors.append(descriptor)
        guard let base = base.makeRenderCommandEncoder(descriptor: descriptor) else { return nil }
        let encoder = RenderPassCommandRecorder(base)
        encoder.captureVertices = captureVertices
        encoder.onEndEncoding = onEndRenderEncoding
        encoders.append(encoder)
        return encoder
    }
    func makeComputeCommandEncoder() -> (any ComputeCommandEncoder)? { base.makeComputeCommandEncoder() }
    func makeCopyCommandEncoder() -> (any CopyCommandEncoder)? { base.makeCopyCommandEncoder() }
    func encodeWaitEvent(_ event: any GPUEvent) { base.encodeWaitEvent(event) }
    func encodeSignalEvent(_ event: any GPUEvent) { base.encodeSignalEvent(event) }
    func encodeWaitSemaphore(_ semaphore: any GPUSemaphore, value: UInt64) {
        base.encodeWaitSemaphore(semaphore, value: value)
    }
    func encodeSignalSemaphore(_ semaphore: any GPUSemaphore, value: UInt64) {
        base.encodeSignalSemaphore(semaphore, value: value)
    }
    func addCompletedHandler(_ handler: @escaping CommandBufferHandler) { base.addCompletedHandler(handler) }
    @discardableResult func commit() -> Bool { base.commit() }
}

/// Records draw-time scissors and optional vertex snapshots while forwarding real execution.
final class RenderPassCommandRecorder: RenderCommandEncoder {
    let base: any RenderCommandEncoder
    private(set) var scissors: [ScissorRect] = []
    private(set) var drawScissors: [ScissorRect] = []
    var captureVertices = false
    var onEndEncoding: (() -> Void)?
    private var vertexBuffer: (buffer: GPUBuffer, offset: Int)?
    private(set) var vertexDraws: [[_Vertex]] = []
    private(set) var indexDraws: [[UInt16]] = []
    private var resourceBindings: [Int: ObjectIdentifier] = [:]
    private(set) var drawBindings: [[Int: ObjectIdentifier]] = []
    private var fragmentConstants: Data?
    private(set) var drawFragmentConstantUpdates: [Data?] = []
    private(set) var indexBindings: [(buffer: ObjectIdentifier, offset: Int, instances: Int)] = []
    private var stencilReference: UInt32 = 0
    private(set) var drawStencilReferences: [UInt32] = []
    init(_ base: any RenderCommandEncoder) { self.base = base }
    var commandBuffer: any CommandBuffer { base.commandBuffer }
    var isCompleted: Bool { base.isCompleted }
    func endEncoding() {
        onEndEncoding?()
        base.endEncoding()
    }
    func waitEvent(_ event: any GPUEvent) { base.waitEvent(event) }
    func signalEvent(_ event: any GPUEvent) { base.signalEvent(event) }
    func waitSemaphoreValue(_ semaphore: any GPUSemaphore, value: UInt64) {
        base.waitSemaphoreValue(semaphore, value: value)
    }
    func signalSemaphoreValue(_ semaphore: any GPUSemaphore, value: UInt64) {
        base.signalSemaphoreValue(semaphore, value: value)
    }
    func setResource(_ resource: any ShaderBindingSet, index: Int) {
        if captureVertices { resourceBindings[index] = ObjectIdentifier(resource as AnyObject) }
        base.setResource(resource, index: index)
    }
    func setViewport(_ viewport: Viewport) { base.setViewport(viewport) }
    func setScissorRect(_ rect: ScissorRect) { scissors.append(rect); base.setScissorRect(rect) }
    func setRenderPipelineState(_ state: any RenderPipelineState) { base.setRenderPipelineState(state) }
    func setVertexBuffer(_ buffer: any GPUBuffer, offset: Int, index: Int) {
        if captureVertices, index == 0 { vertexBuffer = (buffer, offset) }
        base.setVertexBuffer(buffer, offset: offset, index: index)
    }
    func setVertexBuffers(_ buffers: [any GPUBuffer], offsets: [Int], index: Int) {
        base.setVertexBuffers(buffers, offsets: offsets, index: index)
    }
    func setDepthStencilState(_ state: (any DepthStencilState)?) { base.setDepthStencilState(state) }
    func setDepthClipMode(_ mode: DepthClipMode) { base.setDepthClipMode(mode) }
    func setCullMode(_ mode: CullMode) { base.setCullMode(mode) }
    func setFrontFacing(_ winding: Winding) { base.setFrontFacing(winding) }
    func setBlendColor(red: Float, green: Float, blue: Float, alpha: Float) {
        base.setBlendColor(red: red, green: green, blue: blue, alpha: alpha)
    }
    func setStencilReferenceValue(_ value: UInt32) {
        stencilReference = value
        base.setStencilReferenceValue(value)
    }
    func setStencilReferenceValues(front: UInt32, back: UInt32) {
        base.setStencilReferenceValues(front: front, back: back)
    }
    func setDepthBias(_ depthBias: Float, slopeScale: Float, clamp: Float) {
        base.setDepthBias(depthBias, slopeScale: slopeScale, clamp: clamp)
    }
    func pushConstant<D: DataProtocol>(stages: ShaderStageFlags, offset: Int, data: D) {
        if captureVertices, stages.contains(.fragment) {
            if offset == 0 { fragmentConstants = Data(data) }
            else {
                var constants = fragmentConstants ?? Data()
                if constants.count < offset + data.count {
                    constants.append(Data(count: offset + data.count - constants.count))
                }
                constants.replaceSubrange(offset..<(offset + data.count), with: data)
                fragmentConstants = constants
            }
        }
        base.pushConstant(stages: stages, offset: offset, data: data)
    }
    func memoryBarrier(after: RenderStages, before: RenderStages) { base.memoryBarrier(after: after, before: before) }
    func draw(vertexStart: Int, vertexCount: Int, instanceCount: Int, baseInstance: Int) {
        if let scissor = scissors.last { drawScissors.append(scissor) }
        if captureVertices {
            drawBindings.append(resourceBindings)
            drawStencilReferences.append(stencilReference)
            drawFragmentConstantUpdates.append(fragmentConstants)
            fragmentConstants = nil
        }
        if captureVertices, let vertexBuffer, let pointer = vertexBuffer.buffer.contents() {
            let offset = vertexBuffer.offset + vertexStart * MemoryLayout<_Vertex>.stride
            if offset >= 0, offset + vertexCount * MemoryLayout<_Vertex>.stride <= vertexBuffer.buffer.length {
                vertexDraws.append(Array(UnsafeBufferPointer(
                    start: pointer.advanced(by: offset).assumingMemoryBound(to: _Vertex.self), count: vertexCount)))
            }
        }
        base.draw(vertexStart: vertexStart, vertexCount: vertexCount,
                  instanceCount: instanceCount, baseInstance: baseInstance)
    }
    func drawIndexed(indexCount: Int, indexType: IndexType, indexBuffer: any GPUBuffer,
                     indexBufferOffset: Int, instanceCount: Int, baseVertex: Int, baseInstance: Int) {
        if let scissor = scissors.last { drawScissors.append(scissor) }
        if captureVertices {
            drawBindings.append(resourceBindings)
            drawStencilReferences.append(stencilReference)
            drawFragmentConstantUpdates.append(fragmentConstants)
            fragmentConstants = nil
        }
        if captureVertices, indexType == .uint16, let pointer = indexBuffer.contents(),
           indexBufferOffset >= 0,
           indexBufferOffset + indexCount * MemoryLayout<UInt16>.stride <= indexBuffer.length {
            indexBindings.append((ObjectIdentifier(indexBuffer), indexBufferOffset, instanceCount))
            indexDraws.append(Array(UnsafeBufferPointer(
                start: pointer.advanced(by: indexBufferOffset).assumingMemoryBound(to: UInt16.self),
                count: indexCount)))
        }
        base.drawIndexed(indexCount: indexCount, indexType: indexType, indexBuffer: indexBuffer,
            indexBufferOffset: indexBufferOffset, instanceCount: instanceCount,
            baseVertex: baseVertex, baseInstance: baseInstance)
    }
}
