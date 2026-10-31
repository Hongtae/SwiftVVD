//
//  File: GraphicsDevice.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

public protocol GraphicsDevice: Sendable {
    var name: String { get }
    /// Optional features available for this device's lifetime.
    var features: GraphicsDeviceFeatures { get }

    func makeCommandQueue(flags: CommandQueueFlags) -> CommandQueue?
    func makeShaderModule(from: SPIRVModule) -> ShaderModule?
    func makeShaderBindingSet(layout: ShaderBindingSetLayout) -> ShaderBindingSet?

    func makeRenderPipelineState(descriptor: RenderPipelineDescriptor, reflection: UnsafeMutablePointer<PipelineReflection>?) -> RenderPipelineState?
    func makeRenderPipelineState(descriptor: RenderPipelineDescriptor) -> RenderPipelineState?

    func makeComputePipelineState(descriptor: ComputePipelineDescriptor, reflection: UnsafeMutablePointer<PipelineReflection>?) -> ComputePipelineState?
    func makeComputePipelineState(descriptor: ComputePipelineDescriptor) -> ComputePipelineState?

    func makeDepthStencilState(descriptor: DepthStencilDescriptor) -> DepthStencilState?

    func makeBuffer(length: Int, storageMode: StorageMode, cpuCacheMode: CPUCacheMode) -> GPUBuffer?
    /// Allocates CPU-writable image storage for sampled shader bindings.
    /// Supported formats are BGRA8Unorm, RGBA8Unorm and RGBA16Float. The
    /// returned buffer reports the backend's row stride and is uninitialized.
    func makeTextureBuffer(pixelFormat: PixelFormat, width: Int, height: Int) -> TextureBuffer?
    func makeTexture(descriptor: TextureDescriptor) -> Texture?
    func textureHeapRequirements(descriptor: TextureDescriptor) -> TextureHeapRequirements?
    func makeTextureHeap(size: Int, requirements: TextureHeapRequirements) -> TextureHeap?
    func makeTransientRenderTarget(type: TextureType, pixelFormat: PixelFormat, width: Int, height: Int, depth: Int, sampleCount: Int) -> Texture?
    func makeSamplerState(descriptor: SamplerDescriptor) -> SamplerState?

    func makeEvent() -> GPUEvent?
    func makeSemaphore() -> GPUSemaphore?
}

public extension GraphicsDevice {
    func makeTextureBuffer(pixelFormat: PixelFormat, width: Int, height: Int) -> TextureBuffer? { nil }

    /// Returns nil when this device cannot report heap requirements for the descriptor.
    func textureHeapRequirements(descriptor: TextureDescriptor) -> TextureHeapRequirements? { nil }

    /// Creates a heap compatible with the requirements, or nil if unsupported.
    /// The requirements must belong to this device and the size must fit them.
    func makeTextureHeap(size: Int, requirements: TextureHeapRequirements) -> TextureHeap? { nil }

    func makeRenderPipelineState(descriptor: RenderPipelineDescriptor) -> RenderPipelineState? {
        return self.makeRenderPipelineState(descriptor: descriptor, reflection: nil)
    }

    func makeComputePipelineState(descriptor: ComputePipelineDescriptor) -> ComputePipelineState? {
        return self.makeComputePipelineState(descriptor: descriptor, reflection: nil)
    }

    func makeTransientRenderTarget(type: TextureType, pixelFormat: PixelFormat, width: Int, height: Int, depth: Int) -> Texture? {
        return self.makeTransientRenderTarget(type: type, pixelFormat: pixelFormat, width: width, height: height, depth: depth, sampleCount: 1)
    }
}
