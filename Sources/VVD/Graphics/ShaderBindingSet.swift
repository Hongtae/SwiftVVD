//
//  File: ShaderBindingSet.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

public struct ShaderBinding: Sendable {
    public var binding: Int
    public var type: ShaderDescriptorType
    public var arrayLength: Int
    public var immutableSamplers: SamplerState?

    public init(binding: Int,
                type: ShaderDescriptorType,
                arrayLength: Int,
                immutableSamplers: SamplerState? = nil) {
        self.binding = binding
        self.type = type
        self.arrayLength = arrayLength
        self.immutableSamplers = immutableSamplers
    }
}

public struct ShaderBindingSetLayout: Sendable {
    public typealias Binding = ShaderBinding
    public var bindings: [Binding]

    public init(bindings: [Binding]) {
        self.bindings = bindings
    }
}

public struct BufferBindingInfo: Sendable {
    public var buffer: GPUBuffer
    public var offset: Int
    public var length: Int

    public init(buffer: GPUBuffer,
                offset: Int,
                length: Int) {
        self.buffer = buffer
        self.offset = offset
        self.length = length
    }
}

public protocol ShaderBindingSet: Sendable {
    /// Binds a buffer, or explicitly clears its slot when nil. A nil buffer
    /// ignores offset and length and requires the nullResourceBindings feature.
    /// The executing shader must permit an empty slot; access is not defined here.
    func setBuffer(_: GPUBuffer?, offset: Int, length: Int, binding: Int)
    /// Nil elements clear their respective slots without shifting other elements.
    /// Empty arrays leave the binding unchanged. Supply every element used by
    /// the pipeline; elements beyond the layout's array length are ignored.
    func setBufferArray(_: [BufferBindingInfo?], binding: Int)

    /// Binds a texture, or explicitly clears its slot when nil. Nil requires
    /// the nullResourceBindings feature. A combined binding still requires
    /// a valid sampler. Clearing a binding does not define shader access to it.
    func setTexture(_: Texture?, binding: Int)
    /// Preserves nil slots. Array length and empty-array behavior match buffers.
    func setTextureArray(_: [Texture?], binding: Int)

    // bind samplers
    func setSamplerState(_: SamplerState, binding: Int)
    func setSamplerStateArray(_: [SamplerState], binding: Int)

    var device: GraphicsDevice { get }
}
