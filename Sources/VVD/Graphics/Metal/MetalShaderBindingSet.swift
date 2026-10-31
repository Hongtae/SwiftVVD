//
//  File: MetalShaderBindingSet.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#if ENABLE_METAL
import Foundation
import Synchronization
import Metal

final class MetalShaderBindingSet: ShaderBindingSet {

    let device: GraphicsDevice
    let layout: [ShaderBinding]

    struct Resources {
        var buffers: [Int: [(buffer: MetalBuffer?, offset: Int)]] = [:]
        var textures: [Int: [MetalTexture?]] = [:]
        var samplers: [Int: [MetalSamplerState]] = [:]
    }
    let resources = Mutex(Resources())

    init(device: MetalGraphicsDevice, layout: [ShaderBinding]) {
        self.device = device
        self.layout = layout
    }

    func setBuffer(_ buffer: GPUBuffer?, offset: Int, length: Int, binding: Int) {
        self.setBufferArray([buffer.map { BufferBindingInfo(buffer: $0, offset: offset, length: length) }],
                            binding: binding)
    }

    func setBufferArray(_ buffers: [BufferBindingInfo?], binding: Int) {
        guard !buffers.isEmpty else { return }
        if let descriptor = self.layout.first(where: { $0.binding == binding }) {

            let startingIndex = 0
            let availableItems = min(buffers.count, descriptor.arrayLength - startingIndex)
            assert(buffers.count >= availableItems)

            var bufferArray: [(buffer: MetalBuffer?, offset: Int)] = []
            bufferArray.reserveCapacity(availableItems)

            for i in 0..<availableItems {
                if let info = buffers[i] {
                    let buffer = info.buffer as! MetalBuffer
                    bufferArray.append((buffer: buffer, offset: info.offset))
                } else {
                    bufferArray.append((buffer: nil, offset: 0))
                }
            }
            self.resources.withLock {
                $0.buffers[binding] = bufferArray
            }
        }
    }

    func setTexture(_ texture: Texture?, binding: Int) {
        self.setTextureArray([texture], binding: binding)
    }

    func setTextureArray(_ textures: [Texture?], binding: Int) {
        guard !textures.isEmpty else { return }
        if let descriptor = self.layout.first(where: { $0.binding == binding }) {

            let startingIndex = 0
            let availableItems = min(textures.count, descriptor.arrayLength - startingIndex)
            assert(textures.count >= availableItems)

            var textureArray: [MetalTexture?] = []
            textureArray.reserveCapacity(availableItems)

            for i in 0..<availableItems {
                textureArray.append(textures[i].map { $0 as! MetalTexture })
            }
            self.resources.withLock {
                $0.textures[binding] = textureArray
            }
        }
    }

    func setSamplerState(_ sampler: SamplerState, binding: Int) {
        self.setSamplerStateArray([sampler], binding: binding)
    }

    func setSamplerStateArray(_ samplers: [SamplerState], binding: Int) {
        if let descriptor = self.layout.first(where: { $0.binding == binding }) {

            let startingIndex = 0
            let availableItems = min(samplers.count, descriptor.arrayLength - startingIndex)
            assert(samplers.count >= availableItems)

            var samplerArray: [MetalSamplerState] = []
            samplerArray.reserveCapacity(availableItems)

            for i in 0..<availableItems {
                assert(samplers[i] is MetalSamplerState)
                let sampler = samplers[i] as! MetalSamplerState

                samplerArray.append(sampler)
            }
            self.resources.withLock {
                $0.samplers[binding] = samplerArray
            }
        }
    }
}
#endif //if ENABLE_METAL
