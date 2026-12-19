import VVD

final class LifetimeTestDevice: GraphicsDevice {
    let name = "Text resource lifetime test"
    let features: GraphicsDeviceFeatures

    init(features: GraphicsDeviceFeatures = []) {
        self.features = features
    }

    func makeCommandQueue(flags: CommandQueueFlags) -> CommandQueue? { nil }
    func makeShaderModule(from: VVD.SPIRVModule) -> ShaderModule? { nil }
    func makeShaderBindingSet(layout: ShaderBindingSetLayout) -> ShaderBindingSet? { nil }
    func makeRenderPipelineState(descriptor: RenderPipelineDescriptor,
        reflection: UnsafeMutablePointer<PipelineReflection>?) -> RenderPipelineState? { nil }
    func makeComputePipelineState(descriptor: ComputePipelineDescriptor,
        reflection: UnsafeMutablePointer<PipelineReflection>?) -> ComputePipelineState? { nil }
    func makeDepthStencilState(descriptor: DepthStencilDescriptor) -> DepthStencilState? { nil }
    func makeBuffer(length: Int, storageMode: StorageMode, cpuCacheMode: CPUCacheMode) -> GPUBuffer? { nil }
    func makeTexture(descriptor: TextureDescriptor) -> Texture? { nil }
    func makeTransientRenderTarget(type: TextureType, pixelFormat: PixelFormat,
        width: Int, height: Int, depth: Int, sampleCount: Int) -> Texture? { nil }
    func makeSamplerState(descriptor: SamplerDescriptor) -> SamplerState? { nil }
    func makeEvent() -> GPUEvent? { nil }
    func makeSemaphore() -> GPUSemaphore? { nil }
}

final class RenderDeviceLifetimeApplication: Application {
    var activationPolicy: ActivationPolicy = .accessory
    var isActive: Bool { false }
    var screens: [any Screen] { [] }
    var mainScreen: (any Screen)? { nil }
    private(set) var exitCodes: [Int] = []

    func terminate(exitCode: Int) {
        exitCodes.append(exitCode)
    }

    @MainActor static func run(delegate: ApplicationDelegate?) -> Int {
        preconditionFailure("The lifetime fixture does not run a platform application.")
    }
}
