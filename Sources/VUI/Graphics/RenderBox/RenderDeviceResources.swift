//
//  File: RenderDeviceResources.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import Synchronization
import VVD

final class RenderDeviceResources: Sendable {

    typealias ShaderFunctions = RBDefaultLibrary.ShaderFunctions

    let device: GraphicsDevice
    let renderDevice: RBDevice.Device
    private let scopedDevice: RBDevice?
    let primitiveOutputUsesFloat16: Bool
    var usesOrderedPathAccumulation: Bool {
        !device.features.isSuperset(of: [.float16Arithmetic, .float16InputOutput])
    }
    var hasSourceOverPlane: Bool { shaderFunctions[.passPlaneSourceOver] != nil }
    var hasPrimitiveEllipseLayer: Bool { shaderFunctions[.primitiveEllipseLayer] != nil }
    private let shaderFunctions: [_Shader: ShaderFunctions]

    let bindingLayout1: ShaderBindingSetLayout  // 1 texture layout
    let bindingLayout2: ShaderBindingSetLayout  // 2 textures layout
    let defaultSampler: SamplerState
    let pixelSampler: SamplerState
    let nearestSampler: SamplerState
    let defaultMaskTexture: Texture // 2x2 r8
    private let defaultMaskUpload: RBTexture.Upload?
    let gradientNoiseBuffer: GPUBuffer
    let colorTransferBuffer: GPUBuffer?
    let srgbTransportBuffer: GPUBuffer?
    let imageTransferBindings: ShaderBindingSet?
    let colorTransportBindings: ShaderBindingSet?

    private struct TaskDepthKey: Hashable {
        let depth: RBDepthState
        let stencil: RBStencilState
    }
    private struct DepthStates {
        var tasks: [TaskDepthKey: DepthStencilState] = [:]
        var stencil: [DepthStencilState?] = Array(repeating: nil, count: _Stencil.allCases.count)
    }

    private let depthStates = Mutex(DepthStates())

    func renderState(frame: RBRenderFrame? = nil, shader: _Shader,
                     colorFormat: PixelFormat,
                     depthFormat: PixelFormat,
                     blendState: BlendState,
                     sampleCount: Int, hasPassAttachments: Bool = false,
                     coverageFormat: PixelFormat = .rg16Float,
                     layerFormat: PixelFormat = .rgba8Unorm, colorOutput: Int = 0) -> RenderPipelineState? {
        renderState(RenderStateDescriptor(shader: shader,
                                          colorFormat: colorFormat,
                                          depthFormat: depthFormat,
                                          blendState: blendState,
                                          sampleCount: sampleCount,
                                          hasPassAttachments: hasPassAttachments,
                                          coverageFormat: coverageFormat,
                                          layerFormat: layerFormat,
                                          colorOutput: colorOutput), frame: frame)
    }

    func renderState(_ rs: RenderStateDescriptor, frame: RBRenderFrame? = nil) -> RenderPipelineState? {

        assert(rs.sampleCount.isPowerOfTwo,
               "sampleCount must be a power of two and greater than zero.")

        precondition(frame == nil || frame!.device === renderDevice)
        return renderDevice.withEncoderContext {
            renderDevice.renderPipelineState(key: .builtin(rs), frameID: frame?.frameID ?? 0,
                age: frame?.age ?? 0, make: { makeRenderState(rs) })
        }
    }

    private func makeRenderState(_ rs: RenderStateDescriptor) -> RenderPipelineState? {
        guard let pipelineDescriptor = rs.pipelineDescriptor(
            functions: shaderFunctions, orderedPathAccumulation: usesOrderedPathAccumulation)
        else { return nil }
        var reflection = PipelineReflection()
        if let state = device.makeRenderPipelineState(descriptor: pipelineDescriptor,
                                                      reflection: &reflection) {
            Log.debug("RenderPipelineState (_Shader.\(rs.shader)) Reflection: \(reflection)")
            return state
        }
        return nil
    }

    func makeCustomRenderState(
        fragmentFunction: any VVD.ShaderFunction,
        colorFormat: PixelFormat,
        depthFormat: PixelFormat,
        blendState: BlendState,
        sampleCount: Int,
        vertexPosition: Bool = false,
        primitiveCoverage: Bool = false,
        accumulatorCoverage: Bool = false,
        hasPassAttachments: Bool = false,
        coverageFormat: PixelFormat = .rg16Float,
        layerFormat: PixelFormat = .invalid,
        colorOutput: Int = 0,
        effect: Bool = false
    ) -> RenderPipelineState? {
        precondition(colorOutput == 0 || (colorOutput == 1 || colorOutput == 2) && hasPassAttachments)
        let positionedDepth = hasPassAttachments && depthFormat.isDepthFormat
        let vertexShader: _Shader = positionedDepth ? .taskCustom : primitiveCoverage ? .customLine
            : vertexPosition ? .customPosition : .vertexColor
        guard sampleCount.isPowerOfTwo,
              let vertexFunction = shaderFunctions[vertexShader]?.vertexFunction else {
            return nil
        }

        let slots = RenderAttachmentBlends.custom(blend: blendState, output: colorOutput,
                                                  accumulator: accumulatorCoverage)
        let strip = primitiveCoverage || accumulatorCoverage || effect
        let descriptor = RenderPipelineDescriptor(
            vertexFunction: vertexFunction,
            fragmentFunction: fragmentFunction,
            vertexDescriptor: vertexShader.vertexDescriptor(positionedDepth: positionedDepth),
            colorAttachments: slots.descriptors(color: colorFormat,
                                                coverage: hasPassAttachments ? coverageFormat : .invalid,
                                                layer: hasPassAttachments ? layerFormat : .invalid),
            depthStencilAttachmentPixelFormat: depthFormat,
            primitiveTopology: strip ? .triangleStrip : .triangle,
            rasterSampleCount: sampleCount)
        var reflection = PipelineReflection()
        let state = device.makeRenderPipelineState(
            descriptor: descriptor,
            reflection: &reflection
        )
        if state != nil {
            Log.debug("Custom shader pipeline reflection: \(reflection)")
        }
        return state
    }

    func depthStencilState(depth: RBDepthState, stencil: RBStencilState = .none) -> DepthStencilState? {
        depthStates.withLock { states in
            let key = TaskDepthKey(depth: depth, stencil: stencil)
            if let state = states.tasks[key] { return state }
            var descriptor = DepthStencilDescriptor(
                depthCompareFunction: depth == .none ? .always : .greaterEqual,
                isDepthWriteEnabled: depth == .write)
            switch stencil {
            case .none: break
            case .pathMark:
                descriptor.frontFaceStencil = StencilDescriptor(depthStencilPassOperation: .replace)
            case .pathClear:
                descriptor.frontFaceStencil = StencilDescriptor(depthStencilPassOperation: .zero)
            case .pathTest:
                descriptor.frontFaceStencil = StencilDescriptor(stencilCompareFunction: .equal,
                    depthStencilPassOperation: .replace, readMask: 1, writeMask: 2)
            case .pathReset:
                descriptor.frontFaceStencil = StencilDescriptor(stencilCompareFunction: .notEqual,
                    depthStencilPassOperation: .zero)
            }
            descriptor.backFaceStencil = descriptor.frontFaceStencil
            guard let state = device.makeDepthStencilState(descriptor: descriptor) else { return nil }
            states.tasks[key] = state
            return state
        }
    }

    func depthStencilState(_ ds: _Stencil) -> DepthStencilState? {
        return depthStates.withLock { states in
            let index = ds.rawValue
            if let state = states.stencil[index] { return state }

            var descriptor = DepthStencilDescriptor()
            descriptor.depthCompareFunction = .always
            descriptor.isDepthWriteEnabled = false

            switch ds {
            case .makeFill:
                descriptor.frontFaceStencil.depthStencilPassOperation = .incrementWrap
                descriptor.backFaceStencil.depthStencilPassOperation = .decrementWrap
            case .makeStroke:
                descriptor.frontFaceStencil.depthStencilPassOperation = .incrementClamp
                descriptor.backFaceStencil.depthStencilPassOperation = .incrementClamp
            case .testNonZero:
                // filled using the non-zero rule. (reference stencil value: 0)
                descriptor.frontFaceStencil.stencilCompareFunction = .notEqual
                descriptor.backFaceStencil.stencilCompareFunction = .notEqual
            case .testEven:
                // even-odd winding rule. (reference stencil value: 0)
                descriptor.frontFaceStencil.stencilCompareFunction = .notEqual
                descriptor.backFaceStencil.stencilCompareFunction = .notEqual
                descriptor.frontFaceStencil.readMask = 1
                descriptor.backFaceStencil.readMask = 1
            case .testZero:
                // inverse of non-zero rule
                descriptor.frontFaceStencil.stencilCompareFunction = .equal
                descriptor.backFaceStencil.stencilCompareFunction = .equal
            case .testOdd:
                // inverse of even-odd rule
                descriptor.frontFaceStencil.stencilCompareFunction = .equal
                descriptor.backFaceStencil.stencilCompareFunction = .equal
                descriptor.frontFaceStencil.readMask = 1
                descriptor.backFaceStencil.readMask = 1
            case .ignore:
                break
            }

            if let depthStencilState = device.makeDepthStencilState(descriptor: descriptor) {
                states.stencil[index] = depthStencilState
                return depthStencilState
            }
            return nil
        }
    }

    func makeBindingSet1() -> ShaderBindingSet? {
        let bindings = device.makeShaderBindingSet(layout: bindingLayout1)
        // Draw commands replace textures but keep the fixed shaders' sampler.
        bindings?.setSamplerState(defaultSampler, binding: 0)
        return bindings
    }

    func makeBindingSet2() -> ShaderBindingSet? {
        let bindings = device.makeShaderBindingSet(layout: bindingLayout2)
        bindings?.setSamplerState(defaultSampler, binding: 0)
        bindings?.setSamplerState(defaultSampler, binding: 1)
        return bindings
    }

    func makeColorMatrixBindings() -> ShaderBindingSet? {
        let bindings = device.makeShaderBindingSet(layout: ShaderBindingSetLayout(bindings: [
            ShaderBinding(binding: 0, type: .textureSampler, arrayLength: 1),
            ShaderBinding(binding: 1, type: .uniformBuffer, arrayLength: 1)
        ]))
        bindings?.setSamplerState(defaultSampler, binding: 0)
        return bindings
    }

    init(device: GraphicsDevice,
         renderDevice: RBDevice.Device? = nil,
         scopedDevice: RBDevice? = nil,
         shaderFunctions: [_Shader: ShaderFunctions],
         bindingLayout1: ShaderBindingSetLayout,
         bindingLayout2: ShaderBindingSetLayout,
         defaultSampler: SamplerState,
         pixelSampler: SamplerState,
         nearestSampler: SamplerState,
         defaultMaskTexture: Texture,
         defaultMaskUpload: RBTexture.Upload? = nil,
         gradientNoiseBuffer: GPUBuffer,
         colorTransferBuffer: GPUBuffer? = nil,
         srgbTransportBuffer: GPUBuffer? = nil,
         primitiveOutputUsesFloat16: Bool = false) {
        self.device = device
        // Standalone destinations keep a scoped owner. Application rendering
        // supplies its shared logical owner at the drawing entry instead.
        let scopedDevice = scopedDevice ?? (renderDevice == nil ? RBDevice(device: device) : nil)
        self.scopedDevice = scopedDevice
        self.renderDevice = renderDevice ?? scopedDevice!.rbDevice
        self.primitiveOutputUsesFloat16 = primitiveOutputUsesFloat16
        self.shaderFunctions = shaderFunctions
        self.bindingLayout1 = bindingLayout1
        self.bindingLayout2 = bindingLayout2
        self.defaultSampler = defaultSampler
        self.pixelSampler = pixelSampler
        self.nearestSampler = nearestSampler
        self.defaultMaskTexture = defaultMaskTexture
        self.defaultMaskUpload = defaultMaskUpload
        self.gradientNoiseBuffer = gradientNoiseBuffer
        self.colorTransferBuffer = colorTransferBuffer
        self.srgbTransportBuffer = srgbTransportBuffer
        if let colorTransferBuffer,
           let bindings = device.makeShaderBindingSet(layout: .init(bindings: [
               .init(binding: 0, type: .storageBuffer, arrayLength: 1)])) {
            bindings.setBuffer(colorTransferBuffer, offset: 0,
                               length: colorTransferBuffer.length, binding: 0)
            self.imageTransferBindings = bindings
        } else {
            self.imageTransferBindings = nil
        }
        if let colorTransferBuffer, let srgbTransportBuffer,
           let bindings = device.makeShaderBindingSet(layout: .init(bindings: [
               .init(binding: 0, type: .storageBuffer, arrayLength: 1),
               .init(binding: 1, type: .storageBuffer, arrayLength: 1)])) {
            bindings.setBuffer(colorTransferBuffer, offset: 0, length: colorTransferBuffer.length, binding: 0)
            bindings.setBuffer(srgbTransportBuffer, offset: 0, length: srgbTransportBuffer.length, binding: 1)
            self.colorTransportBindings = bindings
        } else {
            self.colorTransportBindings = nil
        }
    }

    func prepareDefaultMask(on commands: CommandBuffer) -> Bool {
        defaultMaskUpload?.prepare(defaultMaskTexture, on: commands, beforeNextPass: true) ?? true
    }

    struct LoadError: Error {
        let message: String
    }

    private static let scopedDevices = Mutex([ObjectIdentifier: WeakObject<RBDevice>]())

    private static func scopedDevice(for device: GraphicsDevice) -> RBDevice {
        let key = ObjectIdentifier(device as AnyObject)
        return scopedDevices.withLock { devices in
            if let owner = devices[key]?.value { return owner }
            // Publish the owner before its asynchronous preload finishes.
            // Only live callers and their resources retain this offscreen owner.
            devices = devices.filter { $0.value.value != nil }
            let owner = RBDevice(device: device)
            devices[key] = WeakObject(owner)
            return owner
        }
    }

    static func sharedInstance(commandQueue: CommandQueue,
                               renderDevice: RBDevice.Device? = nil,
                               requiredForWindow: Bool = false) -> RenderDeviceResources? {
        let device = commandQueue.device
        let logicalDevice: RBDevice.Device
        let owner: RBDevice?
        if let renderDevice {
            guard let selectedGPU = renderDevice.graphicsDevice,
                  selectedGPU as AnyObject === device as AnyObject else { return nil }
            logicalDevice = renderDevice
            owner = nil
        } else {
            let scoped = scopedDevice(for: device)
            logicalDevice = scoped.rbDevice
            owner = scoped
        }

        func cachedInstance() -> RenderDeviceResources? {
            guard let instance = logicalDevice.drawingResources.withLock({ $0.value }),
                  instance.defaultMaskUpload?.failed != true else { return nil }
            return instance
        }
        if let instance = cachedInstance() { return instance }

        // Join preload without holding a registry or cache lock. Callers
        // already on this device queue can initialize the same slot directly.
        return logicalDevice.withQueueContext {
            if let instance = cachedInstance() { return instance }
            do {
                let library = try logicalDevice.acquireDrawingLibrary(on: device)
                let instance = try makeResources(on: commandQueue, library: library,
                                                 logicalDevice: logicalDevice, owner: owner)
                logicalDevice.drawingResources.withLock { $0.value = instance }
                logicalDevice.consecutiveWindowResourceFailures = 0
                Log.info("\(Self.self).\(#function): instance created.")
                return instance
            } catch {
                guard requiredForWindow else {
                    Log.error("Unable to initialize RenderDeviceResources: \(error)")
                    return nil
                }
                let retryLimit = 3
                logicalDevice.consecutiveWindowResourceFailures += 1
                let failures = logicalDevice.consecutiveWindowResourceFailures
                let message = "Unable to initialize RenderDeviceResources (\(failures)/\(retryLimit)): \(error)"
                if failures < retryLimit {
                    Log.error(message)
                    return nil
                }
                fatalError(message)
            }
        }
    }

    private static func makeResources(on commandQueue: CommandQueue, library: RBDefaultLibrary,
                                      logicalDevice: RBDevice.Device, owner: RBDevice?) throws -> RenderDeviceResources {
        let device = commandQueue.device
        let shaderFunctions = library.shaderFunctions
        let primitiveOutputUsesFloat16 = library.primitiveOutputUsesFloat16

        guard let noiseURL = Bundle.module.url(
            forResource: "gradient_noise", withExtension: "bin",
            subdirectory: "Data")
        else {
            throw LoadError(message: "Missing Data/gradient_noise.bin")
        }
        let noiseData = try Data(contentsOf: noiseURL)
        // Row-major 32 x 32 samples. Each little-endian UInt32 stores
        // B, G, R, then an unused byte, preserving the shader's packing.
        let noiseSampleCount = 32 * 32
        let noiseStride = MemoryLayout<UInt32>.stride
        let noiseLength = noiseSampleCount * noiseStride
        guard noiseData.count == noiseLength else {
            throw LoadError(message:
                "Invalid gradient_noise.bin size: \(noiseData.count), " +
                "expected \(noiseLength) bytes")
        }
        guard let gradientNoiseBuffer = device.makeBuffer(
            length: noiseLength, storageMode: .shared,
            cpuCacheMode: .writeCombined),
            let noiseContents = gradientNoiseBuffer.contents()
        else {
            throw LoadError(message: "Unable to create gradient noise buffer")
        }
        noiseData.withUnsafeBytes { bytes in
            for index in 0..<noiseSampleCount {
                let offset = index * noiseStride
                let value = UInt32(littleEndian: bytes.loadUnaligned(
                    fromByteOffset: offset, as: UInt32.self))
                noiseContents.storeBytes(
                    of: value, toByteOffset: offset, as: UInt32.self)
            }
        }
        gradientNoiseBuffer.flush()

        let tableValues = RBColorTransferTables.shared.values
        guard let colorTransferBuffer = device.makeBuffer(
            length: tableValues.count * 2, storageMode: .shared, cpuCacheMode: .writeCombined),
            let tableContents = colorTransferBuffer.contents() else {
            throw LoadError(message: "Unable to create color transfer buffer")
        }
        tableValues.withUnsafeBytes { tableContents.copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
        colorTransferBuffer.flush()
        let transport = RBColorTransferTables.shared.srgb8Transport
        guard let srgbTransportBuffer = device.makeBuffer(length: transport.count,
            storageMode: .shared, cpuCacheMode: .writeCombined),
              let transportContents = srgbTransportBuffer.contents() else {
            throw LoadError(message: "Unable to create sRGB storage transport buffer")
        }
        transport.withUnsafeBytes {
            transportContents.copyMemory(from: $0.baseAddress!, byteCount: $0.count)
        }
        srgbTransportBuffer.flush()

        let bindingLayout1 = ShaderBindingSetLayout(
            bindings: [
                ShaderBinding(binding: 0, type: .textureSampler, arrayLength: 1),
            ])

        let bindingLayout2 = ShaderBindingSetLayout(
            bindings: [
                ShaderBinding(binding: 0, type: .textureSampler, arrayLength: 1),
                ShaderBinding(binding: 1, type: .textureSampler, arrayLength: 1),
            ])

        let samplerDesc = SamplerDescriptor(minFilter: .linear,
                                            magFilter: .linear)
        guard let defaultSampler = device.makeSamplerState(descriptor: samplerDesc),
              let pixelSampler = device.makeSamplerState(descriptor: SamplerDescriptor(
                  minFilter: .linear, magFilter: .linear, normalizedCoordinates: false)),
              let nearestSampler = device.makeSamplerState(descriptor: SamplerDescriptor())
        else {
            throw LoadError(message: "makeSampler failed.")
        }

        guard let defaultMaskTexture = device.makeTexture(
            descriptor: TextureDescriptor(textureType: .type2D,
                                          pixelFormat: .r8Unorm,
                                          width: 2,
                                          height: 2,
                                          usage: [.copyDestination, .sampled]))
        else {
            throw LoadError(message: "makeTexture failed.")
        }

        let texWidth = defaultMaskTexture.width
        let texHeight = defaultMaskTexture.height
        let bufferLength = texWidth * texHeight
        guard let stgBuffer = device.makeBuffer(length: bufferLength,
                                                storageMode: .shared,
                                                cpuCacheMode: .writeCombined)
        else {
            throw LoadError(message: "makeBuffer failed.")
        }
        if let ptr = stgBuffer.contents() {
            let pixelData = [UInt8](repeating: 255, count: bufferLength)
            pixelData.withUnsafeBytes {
                assert($0.count == bufferLength)
                ptr.copyMemory(from: $0.baseAddress!, byteCount: $0.count)
            }
            stgBuffer.flush()
        } else {
            throw LoadError(message: "buffer.contents() failed.")
        }

        guard let ready = device.makeSemaphore() else {
            throw LoadError(message: "Unable to create the default mask semaphore")
        }
        guard let commandBuffer = commandQueue.makeCommandBuffer() else {
            throw LoadError(message: "makeCommandBuffer failed.")
        }
        guard let encoder = commandBuffer.makeCopyCommandEncoder() else {
            throw LoadError(message: "makeCopyCommandEncoder failed.")
        }
        encoder.copy(from: stgBuffer,
                     sourceOffset: BufferImageOrigin(
                        offset: 0,
                        imageWidth: texWidth,
                        imageHeight: texHeight),
                     to: defaultMaskTexture,
                     destinationOffset: TextureOrigin(layer: 0, level: 0,
                                                      x: 0, y: 0, z: 0),
                     size: TextureSize(width: texWidth,
                                       height: texHeight,
                                       depth: 1))

        encoder.endEncoding()
        let upload = RBTexture.Upload(ready: ready, producer: commandBuffer.commandQueue)
        commandBuffer.encodeSignalSemaphore(ready, value: 1)
        commandBuffer.addCompletedHandler { _, error in upload.complete(error: error) }
        try commandBuffer.commit()
        return RenderDeviceResources(
            device: device,
            renderDevice: logicalDevice,
            scopedDevice: owner,
            shaderFunctions: shaderFunctions,
            bindingLayout1: bindingLayout1,
            bindingLayout2: bindingLayout2,
            defaultSampler: defaultSampler,
            pixelSampler: pixelSampler,
            nearestSampler: nearestSampler,
            defaultMaskTexture: defaultMaskTexture,
            defaultMaskUpload: upload,
            gradientNoiseBuffer: gradientNoiseBuffer,
            colorTransferBuffer: colorTransferBuffer,
            srgbTransportBuffer: srgbTransportBuffer,
            primitiveOutputUsesFloat16: primitiveOutputUsesFloat16)
    }

    @discardableResult
    static func cache(in deviceContext: GraphicsDeviceContext, requiredForWindow: Bool = false) -> Bool {
        if let queue = deviceContext.renderQueue() {
            // Application frames and shader compilation select this logical
            // owner. Retain its resources across frames in the device context.
            let device = RBDevice.sharedDevice(deviceContext.device).rbDevice
            if let state = sharedInstance(commandQueue: queue, renderDevice: device,
                                          requiredForWindow: requiredForWindow) {
                deviceContext.cachedDeviceResources["VUI.RenderDeviceResources"] = state
                return true
            }
        }
        return false
    }
}


extension RenderDeviceResources {
    func makeImageBindingSet(_ texture: Texture?, interpolation: Image.Interpolation) -> ShaderBindingSet? {
        guard texture != nil || device.features.contains(.nullResourceBindings),
              let tables = colorTransferBuffer,
              let bindings = device.makeShaderBindingSet(layout: .init(bindings: [
                .init(binding: 0, type: .textureSampler, arrayLength: 1),
                .init(binding: 1, type: .storageBuffer, arrayLength: 1)])) else { return nil }
        bindings.setTexture(texture, binding: 0)
        bindings.setSamplerState(interpolation == .none ? nearestSampler : defaultSampler,
                         binding: 0)
        bindings.setBuffer(tables, offset: 0, length: tables.length, binding: 1)
        return bindings
    }
}
