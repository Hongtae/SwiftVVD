//
//  File: MetalComputeCommandEncoder.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#if ENABLE_METAL
import Foundation
import Metal

final class MetalComputeCommandEncoder: ComputeCommandEncoder {

    struct EncodingState {
        let encoder: Encoder
        var pipelineState: MetalComputePipelineState?
    }

    class Encoder: MetalCommandEncoder {
        typealias Command = (MTLComputeCommandEncoder, inout EncodingState)->Void
        var commands: [Command] = []
        var events: [GPUEvent] = []
        var semaphores: [GPUSemaphore] = []

        var waitEvents: Set<MetalHashable<MetalEvent>> = []
        var signalEvents: Set<MetalHashable<MetalEvent>> = []
        var waitSemaphores: [MetalHashable<MetalSemaphore>: UInt64] = [:]
        var signalSemaphores: [MetalHashable<MetalSemaphore>: UInt64] = [:]

        var pushConstants: [UInt8] = []

        override init() {
            super.init()
            self.commands.reserveCapacity(self.initialNumberOfCommands)
        }

        override func encode(_ buffer: MTLCommandBuffer) -> Bool {
            // Command-buffer waits must precede opening a native encoder.
            self.waitEvents.forEach {
                let event: MetalEvent = $0.object
                buffer.encodeWaitForEvent(event.event,
                                          value: event.nextWaitValue())
            }
            self.waitSemaphores.forEach { (key, value) in
                let event: MetalSemaphore = key.object
                buffer.encodeWaitForEvent(event.event, value: value)
            }

            if let encoder = buffer.makeComputeCommandEncoder() {
                var state = EncodingState(encoder: self)
                self.commands.forEach { $0(encoder, &state) }
                encoder.endEncoding()

                self.signalEvents.forEach {
                    let event: MetalEvent = $0.object
                    buffer.encodeSignalEvent(event.event,
                                             value: event.nextSignalValue())
                }
                self.signalSemaphores.forEach { (key, value) in
                    let event: MetalSemaphore = key.object
                    buffer.encodeSignalEvent(event.event, value: value)
                }

                return true
            }
            return false
        }
    }

    private var encoder: Encoder?
    let commandBuffer: CommandBuffer

    init(buffer: MetalCommandBuffer) {
        self.commandBuffer = buffer
        self.encoder = Encoder()
    }

    func setResource(_ bindingSet: ShaderBindingSet, index: Int) {
        assert(self.encoder != nil)
        assert(bindingSet is MetalShaderBindingSet)

        if let bindingSet = bindingSet as? MetalShaderBindingSet,
           let encoder = self.encoder {
            // copy resources
            let resources = bindingSet.resources.withLock { $0 }
            let buffers = resources.buffers
            let textures = resources.textures
            let samplers = resources.samplers

            encoder.commands.append {
                (encoder: MTLComputeCommandEncoder, state: inout EncodingState) in

                if let pipelineState = state.pipelineState {
                    for binding in pipelineState.bindings.resourceBindings {
                        if binding.set != index { continue }

                        if binding.type == .buffer {
                            if let bufferOffsets = buffers[binding.binding] {
                                if bufferOffsets.count > 0 {
                                    let buffers: [MTLBuffer?] = bufferOffsets.map { $0.buffer?.buffer }
                                    let offsets: [Int] = bufferOffsets.map { $0.offset }
                                    let index = binding.bufferIndex
                                    encoder.setBuffers(buffers,
                                                       offsets: offsets,
                                                       range: index..<(index + bufferOffsets.count))
                                }
                            }
                        }
                        if binding.type == .texture || binding.type == .textureSampler {
                            if let textures = textures[binding.binding] {
                                if textures.count > 0 {
                                    let textures: [MTLTexture?] = textures.map { $0?.texture }
                                    let index = binding.textureIndex
                                    encoder.setTextures(textures,
                                                        range: index..<(index + textures.count))
                                }
                            }
                        }
                        if binding.type == .sampler || binding.type == .textureSampler {
                            if let samplers = samplers[binding.binding] {
                                if samplers.count > 0 {
                                    let samplers: [MTLSamplerState] = samplers.map { $0.sampler }
                                    let index = binding.samplerIndex
                                    encoder.setSamplerStates(samplers,
                                                             range: index..<(index + samplers.count))
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    func setComputePipelineState(_ pipelineState: ComputePipelineState) {
        assert(self.encoder != nil)
        assert(pipelineState is MetalComputePipelineState)

        if let pipelineState = pipelineState as? MetalComputePipelineState,
           let encoder = self.encoder {

            if pipelineState.bindings.pushConstantBufferSize > 0 {
                encoder.pushConstants.reserveCapacity(pipelineState.bindings.pushConstantBufferSize)
            }

            encoder.commands.append {
                (encoder: MTLComputeCommandEncoder, state: inout EncodingState) in

                encoder.setComputePipelineState(pipelineState.pipelineState)
                state.pipelineState = pipelineState
            }
        }
    }

    func pushConstant<D>(stages: ShaderStageFlags, offset: Int, data: D) where D : DataProtocol {
        assert(self.encoder != nil)
        let size = data.count
        if stages.contains(.compute), size > 0 {
            let buffer = Array<UInt8>(data)
            self.encoder?.commands.append {
                (encoder: MTLComputeCommandEncoder, state: inout EncodingState) in

                if let pipelineState = state.pipelineState {
                    let s = offset + size
                    if state.encoder.pushConstants.count < s {
                        state.encoder.pushConstants.append(
                            contentsOf: [UInt8](repeating: 0,
                                                count: s - state.encoder.pushConstants.count))
                    }
                    // copy buffer
                    state.encoder.pushConstants.replaceSubrange(offset..<s, with: buffer)

                    if pipelineState.bindings.pushConstantBufferSize > state.encoder.pushConstants.count {
                        state.encoder.pushConstants.append(
                            contentsOf: [UInt8](repeating: 0,
                                                count: pipelineState.bindings.pushConstantBufferSize - state.encoder.pushConstants.count))
                    }

                    encoder.setBytes(state.encoder.pushConstants,
                                     length: pipelineState.bindings.pushConstantBufferSize,
                                     index: pipelineState.bindings.pushConstantIndex)
                }
            }
        }
    }

    func memoryBarrier() {
        assert(self.encoder != nil)
        self.encoder?.commands.append {
            (encoder: MTLComputeCommandEncoder, state: inout EncodingState) in

#if os(iOS)
            let scope: MTLBarrierScope = [.buffers, .textures]
#else
            let scope: MTLBarrierScope = [.buffers, .textures, .renderTargets]
#endif
            encoder.memoryBarrier(scope: scope)
        }
    }

    func dispatch(numGroupX: Int, numGroupY: Int, numGroupZ: Int) {
        assert(self.encoder != nil)
        self.encoder?.commands.append {
            (encoder: MTLComputeCommandEncoder, state: inout EncodingState) in

            if let pipelineState = state.pipelineState {
                encoder.dispatchThreadgroups(
                    MTLSize(width: numGroupX, height: numGroupY, depth: numGroupZ),
                    threadsPerThreadgroup: pipelineState.workgroupSize)
            } else {
                assertionFailure("ComputePipelineState must be bound first.")
            }
        }
    }

    func endEncoding() {
        assert(self.encoder != nil)
        if let commandBuffer = self.commandBuffer as? MetalCommandBuffer,
           let encoder = self.encoder {
            commandBuffer.endEncoder(encoder)
        }
        self.encoder = nil
    }

    var isCompleted: Bool {
        return self.encoder == nil
    }

    func waitEvent(_ event: GPUEvent) {
        assert(event is MetalEvent)
        assert(self.encoder != nil)
        if let event = event as? MetalEvent, let encoder = self.encoder {
            encoder.events.append(event)
            encoder.waitEvents.insert(MetalHashable(event))
        }
    }

    func signalEvent(_ event: GPUEvent) {
        assert(event is MetalEvent)
        assert(self.encoder != nil)
        if let event = event as? MetalEvent, let encoder = self.encoder {
            encoder.events.append(event)
            encoder.signalEvents.insert(MetalHashable(event))
        }
    }

    func waitSemaphoreValue(_ semaphore: GPUSemaphore, value: UInt64) {
        assert(semaphore is MetalSemaphore)
        assert(self.encoder != nil)
        if let semaphore = semaphore as? MetalSemaphore,
           let encoder = self.encoder {
            let key = MetalHashable(semaphore)
            if let waitValue = encoder.waitSemaphores[key] {
                if value > waitValue {
                    encoder.waitSemaphores[key] = value
                }
            } else {
                encoder.semaphores.append(semaphore)
                encoder.waitSemaphores[key] = value
            }
        }
    }

    func signalSemaphoreValue(_ semaphore: GPUSemaphore, value: UInt64) {
        assert(semaphore is MetalSemaphore)
        assert(self.encoder != nil)
        if let semaphore = semaphore as? MetalSemaphore,
           let encoder = self.encoder {
            let key = MetalHashable(semaphore)
            if let signalValue = encoder.signalSemaphores[key] {
                if value > signalValue {
                    encoder.waitSemaphores[key] = value
                }
            } else {
                encoder.semaphores.append(semaphore)
                encoder.signalSemaphores[key] = value
            }
        }
    }
}
#endif //if ENABLE_METAL
