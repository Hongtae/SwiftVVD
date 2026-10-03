//
//  File: MetalGraphicsDevice.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#if ENABLE_METAL
import Foundation
import Metal

final class MetalGraphicsDevice: GraphicsDevice, @unchecked Sendable {

    var name: String { device.name }
    // Half arithmetic and stage I/O are core MSL features on every GPU family.
    var features: GraphicsDeviceFeatures { [.float16Arithmetic, .float16InputOutput] }
    let device: MTLDevice

#if DEBUG
    private let shutdownBlockingDebugTask: Task<Void, Never>
#endif

    init(device: MTLDevice) {
        self.device = device

#if DEBUG
        // This dummy task blocks application shutdown while graphics resources retain
        // the device, without retaining the device itself or polling.
        let task = Task.detached(name: "MetalGraphicsDevice Debug Shutdown Blocker", priority: .background) {
            do {
                while true {
                    try await Task.sleep(for: .seconds(3600))
                }
            } catch {
                // Device destruction cancels the sleep.
            }
        }
        self.shutdownBlockingDebugTask = task
        Task { @MainActor in
            let uuid = UUID()
            detachedServiceTasks[uuid] = task
            await task.value
            detachedServiceTasks.removeValue(forKey: uuid)
        }
#endif
    }

    convenience init?() {
        if let device = MTLCreateSystemDefaultDevice() {
            self.init(device: device)
        } else {
            return nil
        }
    }

    convenience init?(_ selector: (String) -> Bool) {
        var device: MTLDevice? = nil

#if os(macOS) || targetEnvironment(macCatalyst)
        let devices = MTLCopyAllDevices()
        for dev in devices {
            if selector(dev.name) {
                device = dev
                break
            }
        }
#endif
        if let device {
            self.init(device: device)
        } else {
            return nil
        }
    }

    convenience init?(name: String) {
        var device: MTLDevice? = nil

        if name.isEmpty {
            device = MTLCreateSystemDefaultDevice()
        } else {
#if os(macOS) || targetEnvironment(macCatalyst)
            let devices = MTLCopyAllDevices()
            for dev in devices {
                if name.caseInsensitiveCompare(dev.name) == .orderedSame {
                    device = dev
                    break
                }
            }
#endif
            if device == nil {
                device = MTLCreateSystemDefaultDevice()
            }
        }

        if let device {
            self.init(device: device)
        } else {
            return nil
        }
    }

    deinit {
#if DEBUG
        shutdownBlockingDebugTask.cancel()
#endif
    }

    func makeCommandQueue(flags: CommandQueueFlags) -> CommandQueue? {
        if let queue = self.device.makeCommandQueue() {
            return MetalCommandQueue(device: self, queue: queue)
        }
        return nil
    }

    func makeShaderModule(from shader: SPIRVModule) -> ShaderModule? {
        guard shader.validate() else { return nil }
        var entries: [MetalShaderModule.Entry] = []
        for function in shader.functions {
            guard let entry = makeShaderEntry(from: shader, entry: function) else { return nil }
            entries.append(entry)
        }
        return MetalShaderModule(device: self, source: shader, entries: entries)
    }

    func makeShaderEntry(from shader: SPIRVModule, entry: SPIRVModule.Function) -> MetalShaderModule.Entry? {
        let resources = entry.declaredResources.map { shader.resources[$0] }
        let pushConstantLayouts = entry.pushConstantUsages.map { usage in
            var layout = shader.pushConstantLayouts[usage.layoutIndex]
            layout.offset = usage.offset
            layout.size = usage.size
            layout.stages = ShaderStageFlags(stage: entry.stage)
            return layout
        }
        let attachmentInputs = entry.attachmentInputs.map { shader.attachmentInputs[$0] }
        if !attachmentInputs.isEmpty {
            guard entry.stage == .fragment, device.supportsFamily(.apple2),
                  attachmentInputs.allSatisfy({
                      $0.attachmentIndex >= 0 && $0.attachmentIndex < 8
                          && $0.count == 1 && !$0.multisampled
                          && $0.dataType == .float
                  }) else {
                Log.err("Unsupported color attachment input declaration.")
                return nil
            }
        }
        switch entry.stage {
        case .vertex, .fragment, .compute:
            break
        default:
            Log.err("Unsupported shader stage!")
            return nil
        }

        var numBuffers = 0
        var numTextures = 0
        var numSamplers = 0
        var bindings: [MetalResourceBinding] = []
        bindings.reserveCapacity(resources.count + 1)
        for resource in resources {
            bindings.append(MetalResourceBinding(set: resource.set,
                                                 binding: resource.binding,
                                                 bufferIndex: numBuffers,
                                                 textureIndex: numTextures,
                                                 samplerIndex: numSamplers,
                                                 type: resource.type,
                                                 count: resource.count))
            switch resource.type {
            case .buffer:
                numBuffers += resource.count
            case .texture:
                numTextures += resource.count
            case .sampler:
                numSamplers += resource.count
            case .textureSampler:
                numSamplers += resource.count
                numTextures += resource.count
            }
        }
        let pushConstantDescriptorSet = SPIRVMSLSource.pushConstantDescriptorSet
        let pushConstantBinding = SPIRVMSLSource.pushConstantBinding
        if !pushConstantLayouts.isEmpty {
            assert(pushConstantLayouts.count == 1, "There can be only one push constant block!")
            bindings.append(MetalResourceBinding(set: pushConstantDescriptorSet,
                                                 binding: pushConstantBinding,
                                                 bufferIndex: numBuffers,
                                                 textureIndex: numTextures,
                                                 samplerIndex: numSamplers,
                                                 type: .buffer,
                                                 count: 1))
            numBuffers += 1
        }

        guard let translation = SPIRVMSLSource(words: shader.spirvData, entry: entry, bindings: bindings,
                                             framebufferFetch: !attachmentInputs.isEmpty) else { return nil }
        let compileOptions = MTLCompileOptions()
        compileOptions.languageVersion = .version3_2
        // Fast math may promote Half exports and remove their rounding.
        // Honor the entry point's explicit round-to-nearest-even contract.
        compileOptions.mathMode = translation.roundingModeRTE ? .safe : .fast
        let library: MTLLibrary
        do {
            library = try self.device.makeLibrary(source: translation.source, options: compileOptions)
        } catch {
            Log.err("MTLLibrary compile error: \(error)")
            return nil
        }
        Log.info("MTLLibrary: \(library)")
        let cleansedName = translation.entryPoint
        guard library.functionNames.contains(cleansedName) else {
            Log.err("MTLLibrary function not found: \(cleansedName)")
            return nil
        }

        var bindingMap = MetalStageResourceBindingMap(resourceBindings: [],
                                                     inputAttributeIndexOffset: numBuffers,
                                                     pushConstantIndex: pushConstantDescriptorSet,
                                                     pushConstantOffset: 0,
                                                     pushConstantSize: 0,
                                                     pushConstantBufferSize: 0)
        bindingMap.resourceBindings.reserveCapacity(bindings.count)
        for binding in translation.resourceBindings {
            if binding.set == pushConstantDescriptorSet && binding.binding == pushConstantBinding {
                // Only one push-constant binding is allowed.
                assert(bindingMap.pushConstantIndex == pushConstantDescriptorSet)
                assert(bindingMap.pushConstantOffset == 0)
                let layout = pushConstantLayouts[0]
                bindingMap.pushConstantIndex = binding.bufferIndex
                // MTLArgument has no offset; retain it for pipeline reflection.
                bindingMap.pushConstantOffset = layout.offset
                bindingMap.pushConstantSize = layout.size
                var bufferSize = layout.size
                var alignment = 1
                for member in layout.members {
                    alignment = max(alignment, member.mtlAlignment)
                    bufferSize = max(bufferSize, member.offset + member.size)
                }
                assert(alignment.isPowerOfTwo)
                bindingMap.pushConstantBufferSize = bufferSize.alignedUp(toMultipleOf: alignment)
            } else {
                bindingMap.resourceBindings.append(binding)
            }
        }
        bindingMap.resourceBindings.sort { ($0.set, $0.binding) < ($1.set, $1.binding) }
        return MetalShaderModule.Entry(function: entry, library: library,
                                       cleansedName: cleansedName, bindings: bindingMap,
                                       colorAttachmentInputs: attachmentInputs.map(\.attachmentIndex))
    }

    func makeShaderBindingSet(layout: ShaderBindingSetLayout) -> ShaderBindingSet? {
        return MetalShaderBindingSet(device: self, layout: layout.bindings)
    }

    func makeRenderPipelineState(descriptor: RenderPipelineDescriptor, reflection: UnsafeMutablePointer<PipelineReflection>?) -> RenderPipelineState? {
        var vertexFunction: MetalShaderFunction? = nil
        var fragmentFunction: MetalShaderFunction? = nil

        if let fn = descriptor.vertexFunction {
            assert(fn is MetalShaderFunction)
            vertexFunction = fn as? MetalShaderFunction
            assert(vertexFunction!.function.functionType == .vertex)
        }
        if let fn = descriptor.fragmentFunction {
            assert(fn is MetalShaderFunction)
            fragmentFunction = fn as? MetalShaderFunction
            assert(fragmentFunction!.function.functionType == .fragment)
        }

        let colorAttachmentInputs = fragmentFunction?.colorAttachmentInputIndices ?? []
        if !colorAttachmentInputs.isEmpty {
            guard descriptor.rasterSampleCount == 1,
                  colorAttachmentInputs.allSatisfy({ index in
                      descriptor.colorAttachments.contains {
                          $0.index == index
                      }
                  }) else {
                Log.err("Color attachment inputs require matching single-sample color targets.")
                return nil
            }
        }

        guard descriptor.colorAttachments.allSatisfy({ $0.pixelFormat.isColorFormat }) else {
            Log.err("A color attachment requires a color-renderable pixel format.")
            return nil
        }

        // Create MTLRenderPipelineState object.
        let desc = MTLRenderPipelineDescriptor()

        var vertexAttributeOffset = 0

        if let vertexFunction = vertexFunction {
            desc.vertexFunction = vertexFunction.function
            vertexAttributeOffset = vertexFunction.bindings.inputAttributeIndexOffset
        }
        if let fragmentFunction = fragmentFunction {
            desc.fragmentFunction = fragmentFunction.function
        }

        let vertexFormat = { (f: VertexFormat) -> MTLVertexFormat in
            switch f {
            case .uchar:                    .uchar
            case .uchar2:                   .uchar2
            case .uchar3:                   .uchar3
            case .uchar4:                   .uchar4
            case .char:                     .char
            case .char2:                    .char2
            case .char3:                    .char3
            case .char4:                    .char4
            case .ucharNormalized:          .ucharNormalized
            case .uchar2Normalized:         .uchar2Normalized
            case .uchar3Normalized:         .uchar3Normalized
            case .uchar4Normalized:         .uchar4Normalized
            case .charNormalized:           .charNormalized
            case .char2Normalized:          .char2Normalized
            case .char3Normalized:          .char3Normalized
            case .char4Normalized:          .char4Normalized
            case .ushort:                   .ushort
            case .ushort2:                  .ushort2
            case .ushort3:                  .ushort3
            case .ushort4:                  .ushort4
            case .short:                    .short
            case .short2:                   .short2
            case .short3:                   .short3
            case .short4:                   .short4
            case .ushortNormalized:         .ushortNormalized
            case .ushort2Normalized:        .ushort2Normalized
            case .ushort3Normalized:        .ushort3Normalized
            case .ushort4Normalized:        .ushort4Normalized
            case .shortNormalized:          .shortNormalized
            case .short2Normalized:         .short2Normalized
            case .short3Normalized:         .short3Normalized
            case .short4Normalized:         .short4Normalized
            case .half:                     .half
            case .half2:                    .half2
            case .half3:                    .half3
            case .half4:                    .half4
            case .float:                    .float
            case .float2:                   .float2
            case .float3:                   .float3
            case .float4:                   .float4
            case .int:                      .int
            case .int2:                     .int2
            case .int3:                     .int3
            case .int4:                     .int4
            case .uint:                     .uint
            case .uint2:                    .uint2
            case .uint3:                    .uint3
            case .uint4:                    .uint4
            case .int1010102Normalized:     .int1010102Normalized
            case .uint1010102Normalized:    .uint1010102Normalized
            case .invalid:
                    .invalid
            }
        }

        let vertexStepFunction = { (step: VertexStepRate) -> MTLVertexStepFunction in
            switch step {
            case .vertex:                   .perVertex
            case .instance:                 .perInstance
            }
        }

        let blendFactor = { (f: BlendFactor) -> MTLBlendFactor in
            switch f {
            case .zero:                         .zero
            case .one:                          .one
            case .sourceColor:                  .sourceColor
            case .oneMinusSourceColor:          .oneMinusSourceColor
            case .sourceAlpha:                  .sourceAlpha
            case .oneMinusSourceAlpha:          .oneMinusSourceAlpha
            case .destinationColor:             .destinationColor
            case .oneMinusDestinationColor:     .oneMinusDestinationColor
            case .destinationAlpha:             .destinationAlpha
            case .oneMinusDestinationAlpha:     .oneMinusDestinationAlpha
            case .sourceAlphaSaturated:         .sourceAlphaSaturated
            case .blendColor:                   .blendColor
            case .oneMinusBlendColor:           .oneMinusBlendColor
            case .blendAlpha:                   .blendAlpha
            case .oneMinusBlendAlpha:           .oneMinusBlendAlpha
            case .source1Color:                 .source1Color
            case .oneMinusSource1Color:         .oneMinusSource1Color
            case .source1Alpha:                 .source1Alpha
            case .oneMinusSource1Alpha:         .oneMinusSource1Alpha
            }
        }

        let blendOperation = { (op: BlendOperation) -> MTLBlendOperation in
            switch op {
            case .add:                      .add
            case .subtract:                 .subtract
            case .reverseSubtract:          .reverseSubtract
            case .min:                      .min
            case .max:                      .max
            }
        }

        let colorWriteMask = { (mask: ColorWriteMask) -> MTLColorWriteMask in
            var value: MTLColorWriteMask = []
            if mask.contains(.red)      { value.insert(.red) }
            if mask.contains(.green)    { value.insert(.green) }
            if mask.contains(.blue)     { value.insert(.blue) }
            if mask.contains(.alpha)    { value.insert(.alpha) }
            return value
        }

        // setup color-attachments
        for attachment in descriptor.colorAttachments {
            let colorAttachmentDesc: MTLRenderPipelineColorAttachmentDescriptor = desc.colorAttachments[attachment.index]
            colorAttachmentDesc.pixelFormat = attachment.pixelFormat.mtlPixelFormat()
            colorAttachmentDesc.writeMask = colorWriteMask(attachment.blendState.writeMask)
            colorAttachmentDesc.isBlendingEnabled = attachment.blendState.enabled
            colorAttachmentDesc.alphaBlendOperation = blendOperation(attachment.blendState.alphaBlendOperation)
            colorAttachmentDesc.rgbBlendOperation = blendOperation(attachment.blendState.rgbBlendOperation)
            colorAttachmentDesc.sourceRGBBlendFactor = blendFactor(attachment.blendState.sourceRGBBlendFactor)
            colorAttachmentDesc.sourceAlphaBlendFactor = blendFactor(attachment.blendState.sourceAlphaBlendFactor)
            colorAttachmentDesc.destinationRGBBlendFactor = blendFactor(attachment.blendState.destinationRGBBlendFactor)
            colorAttachmentDesc.destinationAlphaBlendFactor = blendFactor(attachment.blendState.destinationAlphaBlendFactor)
        }

        // setup depth attachment.
        desc.depthAttachmentPixelFormat = .invalid
        desc.stencilAttachmentPixelFormat = .invalid
        if descriptor.depthStencilAttachmentPixelFormat.isDepthFormat {
            desc.depthAttachmentPixelFormat = descriptor.depthStencilAttachmentPixelFormat.mtlPixelFormat()
        }
        if descriptor.depthStencilAttachmentPixelFormat.isStencilFormat {
            desc.stencilAttachmentPixelFormat = descriptor.depthStencilAttachmentPixelFormat.mtlPixelFormat()
        }

        // setup vertex buffer and attributes.
        if descriptor.vertexDescriptor.attributes.count > 0 || descriptor.vertexDescriptor.layouts.count > 0 {
            let vertexDescriptor = MTLVertexDescriptor()
            for attrDesc in descriptor.vertexDescriptor.attributes {
                let attr: MTLVertexAttributeDescriptor = vertexDescriptor.attributes[attrDesc.location]
                attr.format = vertexFormat(attrDesc.format)
                attr.offset = attrDesc.offset
                attr.bufferIndex = vertexAttributeOffset + attrDesc.bufferIndex
            }
            descriptor.vertexDescriptor.layouts.indices.forEach { index in
                let bufferIndex = vertexAttributeOffset + index
                let layoutDesc = descriptor.vertexDescriptor.layouts[index]
                let layout: MTLVertexBufferLayoutDescriptor = vertexDescriptor.layouts[bufferIndex]
                layout.stepFunction = vertexStepFunction(layoutDesc.stepRate)
                layout.stepRate = 1
                layout.stride = layoutDesc.stride
            }
            desc.vertexDescriptor = vertexDescriptor
        }
        // multisampling
        desc.rasterSampleCount = descriptor.rasterSampleCount

        var pipelineReflection: MTLRenderPipelineReflection? = nil
        let pipelineState: MTLRenderPipelineState
        do {
            if reflection != nil {
                let options: MTLPipelineOption = [.bindingInfo, .bufferTypeInfo]
                pipelineState = try self.device.makeRenderPipelineState(descriptor: desc,
                                                                        options: options,
                                                                        reflection: &pipelineReflection)
            } else {
                pipelineState = try self.device.makeRenderPipelineState(descriptor: desc)
            }
        } catch {
            Log.err("MTLDevice.makeRenderPipelineState error: \(error)")
            return nil
        }

        if let reflection = reflection, let pipelineReflection = pipelineReflection {
            Log.debug("RenderPipelineReflection: \(pipelineReflection)")

            var resources: [ShaderResource] = []
            var inputAttrs: [ShaderAttribute] = []
            var pushConstants: [ShaderPushConstantLayout] = []

            if let vertexFunction = vertexFunction {
                inputAttrs = vertexFunction.stageInputAttributes // copy all inputAttributes
            }

            let numVertexBindings = pipelineReflection.vertexBindings.count
            let numFragmentBindings = pipelineReflection.fragmentBindings.count

            inputAttrs.reserveCapacity(numVertexBindings)
            resources.reserveCapacity(numVertexBindings + numFragmentBindings)

            var shaderBindings: [(shader: MetalShaderFunction, bindings: [any MTLBinding])] = []
            if let vertexFunction {
                shaderBindings.append((vertexFunction, pipelineReflection.vertexBindings))
            }
            if let fragmentFunction {
                shaderBindings.append((fragmentFunction, pipelineReflection.fragmentBindings))
            }
            shaderBindings.forEach { (shader, bindings) in
                let bindingMap = shader.bindings
                let stage = shader.stage

                bindings.forEach { binding in
                    if binding.isUsed {
                        if binding.type == .buffer && binding.index >= bindingMap.inputAttributeIndexOffset {
                            // This can be skipped.
                            // We copied all inputAttrs from above.

                            // The Metal pipeline-reflection provides single vertex-buffer information,
                            // rather than separated vertex-stream component informations.
                        } else if binding.type == .buffer && binding.index == bindingMap.pushConstantIndex {
                            if let buffer = binding as? MTLBufferBinding {
                                let layout = ShaderPushConstantLayout.from(mtlBufferBinding: buffer,
                                                                           offset: bindingMap.pushConstantOffset,
                                                                           size: bindingMap.pushConstantSize,
                                                                           stage: stage)

                                assert(bindingMap.pushConstantBufferSize == buffer.bufferDataSize,
                                       "Buffer size mismatch! \(bindingMap.pushConstantBufferSize) != \(buffer.bufferDataSize)")

                                // Equal byte ranges can have different stage-specific layouts.
                                pushConstants.append(layout)
                            } else {
                                assertionFailure("Unable to cast buffer binding to MTLBufferBinding")
                            }
                        } else {
                            let res = ShaderResource.from(
                                mtlBinding: binding,
                                bindingMap: bindingMap.resourceBindings,
                                stage: stage)
                            combineShaderResources(&resources, resource: res)
                        }
                    }
                }
            }

            reflection.pointee.resources = resources
            reflection.pointee.inputAttributes = inputAttrs
            reflection.pointee.pushConstantLayouts = pushConstants
        }
        
        let primitiveType: MTLPrimitiveType = switch descriptor.primitiveTopology {
        case .point:            .point
        case .line:             .line
        case .lineStrip:        .lineStrip
        case .triangle:         .triangle
        case .triangleStrip:    .triangleStrip
        }
        let triangleFillMode: MTLTriangleFillMode = switch descriptor.triangleFillMode {
        case .fill:             .fill
        case .lines:            .lines
        }
        return MetalRenderPipelineState(
            device: self,
            pipelineState: pipelineState,
            primitiveType: primitiveType,
            triangleFillMode: triangleFillMode,
            vertexBindings: vertexFunction?.bindings,
            fragmentBindings: fragmentFunction?.bindings,
            colorAttachmentInputs: colorAttachmentInputs)
    }

    func makeComputePipelineState(descriptor: ComputePipelineDescriptor, reflection: UnsafeMutablePointer<PipelineReflection>?) -> ComputePipelineState? {
        if descriptor.computeFunction == nil {
            return nil
        }

        assert(descriptor.computeFunction is MetalShaderFunction)
        let computeFunction = descriptor.computeFunction as! MetalShaderFunction
        assert(computeFunction.function.functionType == .kernel)

        let desc = MTLComputePipelineDescriptor()
        desc.computeFunction = computeFunction.function
        var options: MTLPipelineOption = []
        if reflection != nil {
            options = [.bindingInfo, .bufferTypeInfo]
        }

        var pipelineReflection: MTLComputePipelineReflection? = nil
        let pipelineState: MTLComputePipelineState
        do {
            pipelineState = try self.device.makeComputePipelineState(descriptor: desc,
                                                                     options: options,
                                                                     reflection: &pipelineReflection)
        } catch {
            Log.err("MTLDevice.makeComputePipelineState error: \(error)")
            return nil
        }

        if let reflection = reflection, let pipelineReflection = pipelineReflection {
            Log.debug("ComputePipelineReflection: \(pipelineReflection)")

            var resources: [ShaderResource] = []
            var pushConstants: [ShaderPushConstantLayout] = []

            resources.reserveCapacity(pipelineReflection.bindings.count)
            pushConstants.reserveCapacity(pipelineReflection.bindings.count)

            let bindingMap = computeFunction.bindings
            let stage = computeFunction.stage
            pipelineReflection.bindings.forEach { binding in
                if binding.isUsed {
                    if binding.type == .buffer && binding.index >= bindingMap.inputAttributeIndexOffset {
                    }
                    else if binding.type == .buffer && binding.index == bindingMap.pushConstantIndex {
                        if let buffer = binding as? MTLBufferBinding {
                            let layout = ShaderPushConstantLayout.from(mtlBufferBinding: buffer,
                                                                       offset: bindingMap.pushConstantOffset,
                                                                       size: bindingMap.pushConstantSize,
                                                                       stage: stage)

                            assert(bindingMap.pushConstantBufferSize == buffer.bufferDataSize,
                                   "Buffer size mismatch! \(bindingMap.pushConstantBufferSize) != \(buffer.bufferDataSize)")

                            pushConstants.append(layout)
                        } else {
                            assertionFailure("Unable to cast buffer binding to MTLBufferBinding")
                        }
                    } else {
                        let res = ShaderResource.from(mtlBinding: binding,
                                                      bindingMap: bindingMap.resourceBindings,
                                                      stage: stage)
                        combineShaderResources(&resources, resource: res)
                    }
                }
            }

            reflection.pointee.resources = resources
            reflection.pointee.pushConstantLayouts = pushConstants
        }

        return MetalComputePipelineState(device: self,
                                         pipelineState: pipelineState,
                                         workgroupSize: computeFunction.workgroupSize,
                                         bindings: computeFunction.bindings)
    }

    func makeDepthStencilState(descriptor: DepthStencilDescriptor) -> DepthStencilState? {
        let compareFunction = { (fn: CompareFunction) -> MTLCompareFunction in
            switch fn {
            case .never:            .never
            case .less:             .less
            case .equal:            .equal
            case .lessEqual:        .lessEqual
            case .greater:          .greater
            case .notEqual:         .notEqual
            case .greaterEqual:     .greaterEqual
            case .always:           .always
            }
        }
        let stencilOperation = { (op: StencilOperation) -> MTLStencilOperation in
            switch op {
            case .keep:             .keep
            case .zero:             .zero
            case .replace:          .replace
            case .incrementClamp:   .incrementClamp
            case .decrementClamp:   .decrementClamp
            case .invert:           .invert
            case .incrementWrap:    .incrementWrap
            case .decrementWrap:    .decrementWrap
            }
        }
        let setStencilDescriptor = { (stencil: inout MTLStencilDescriptor, desc: StencilDescriptor) in
            stencil.stencilFailureOperation = stencilOperation(desc.stencilFailureOperation)
            stencil.depthFailureOperation = stencilOperation(desc.depthFailOperation)
            stencil.depthStencilPassOperation = stencilOperation(desc.depthStencilPassOperation)
            stencil.stencilCompareFunction = compareFunction(desc.stencilCompareFunction)
            stencil.readMask = desc.readMask
            stencil.writeMask = desc.writeMask
        }

        // Create MTLDepthStencilState object.
        let depthStencilDescriptor = MTLDepthStencilDescriptor()
        depthStencilDescriptor.depthCompareFunction = compareFunction(descriptor.depthCompareFunction)
        depthStencilDescriptor.isDepthWriteEnabled = descriptor.isDepthWriteEnabled
        setStencilDescriptor(&depthStencilDescriptor.frontFaceStencil, descriptor.frontFaceStencil)
        setStencilDescriptor(&depthStencilDescriptor.backFaceStencil, descriptor.backFaceStencil)

        if let depthStencilState = self.device.makeDepthStencilState(descriptor: depthStencilDescriptor) {
            return MetalDepthStencilState(device: self,
                                          depthStencilState: depthStencilState)
        }
        Log.err("MTLDevice.makeDepthStencilState(descriptor:) failed.")
        return nil
    }

    func makeBuffer(length: Int, storageMode: StorageMode, cpuCacheMode: CPUCacheMode) -> GPUBuffer? {
        if length > 0 {
            var options: MTLResourceOptions = []
            switch storageMode {
            case .shared:
                options.insert(.storageModeShared)
            case .private:
                options.insert(.storageModePrivate)
            }
            switch cpuCacheMode {
            case .defaultCache:
                break
            case .writeCombined:
                options.insert(.cpuCacheModeWriteCombined)
            }

            if let buffer = device.makeBuffer(length: length, options: options) {
                return MetalBuffer(device: self, buffer: buffer)
            } else
            {
                Log.err("MTLDevice.makeBuffer failed.")
            }
        }
        return nil
    }

    func makeTexture(descriptor: TextureDescriptor) -> Texture? {
        let pixelFormat = descriptor.pixelFormat.mtlPixelFormat()
        let arrayLength = descriptor.arrayLength

        if arrayLength == 0 {
            Log.err("MetalGraphicsDevice.makeTexture error: Invalid array length!")
            return nil
        }
        if pixelFormat == .invalid {
            Log.err("MetalGraphicsDevice.makeTexture error: Invalid pixel format!")
            return nil
        }
        if descriptor.width < 1 || descriptor.height < 1 || descriptor.depth < 1 {
            Log.error("Texture dimensions (width, height, depth) value must be greater than or equal to 1.")
            return nil
        }

        let desc = MTLTextureDescriptor()
        switch descriptor.textureType {
        case .type1D:
            desc.textureType = (arrayLength > 1) ? .type1DArray : .type1D
        case .type2D:
            if descriptor.sampleCount > 1 {
                desc.textureType = (arrayLength > 1) ? .type2DMultisampleArray : .type2DMultisample
            } else {
                desc.textureType = (arrayLength > 1) ? .type2DArray : .type2D
            }
        case .typeCube:
            desc.textureType = (arrayLength > 1) ? .typeCubeArray : .typeCube
        case .type3D:
            desc.textureType = .type3D
        case .unknown:
            Log.err("MetalGraphicsDevice.makeTexture error: Unknown texture type!")
            return nil
        }
        desc.pixelFormat = pixelFormat
        desc.width = descriptor.width
        desc.height = descriptor.height
        desc.depth = descriptor.depth
        desc.mipmapLevelCount = descriptor.mipmapLevels
        desc.sampleCount = descriptor.sampleCount
        desc.arrayLength = arrayLength
        //desc.resourceOptions = .storageModePrivate
        desc.cpuCacheMode = .defaultCache
        desc.storageMode = .private
        desc.allowGPUOptimizedContents = true

        desc.usage = [] // MTLTextureUsageUnknown
        if descriptor.usage.intersection([.sampled, .shaderRead]).isEmpty == false {
            desc.usage.insert(.shaderRead)
        }
        if descriptor.usage.intersection([.storage, .shaderWrite]).isEmpty == false {
            desc.usage.insert(.shaderWrite)
        }
        if descriptor.usage.contains(.renderTarget) {
            desc.usage.insert(.renderTarget)
        }
        if descriptor.usage.contains(.pixelFormatView) {
            desc.usage.insert(.pixelFormatView) // view with a different pixel format.
        }

        if let texture = device.makeTexture(descriptor: desc) {
            return MetalTexture(device: self, texture: texture)
        } else {
            Log.err("MTLDevice.makeTexture failed!")
        }

        return nil
    }

    func makeTransientRenderTarget(type textureType: TextureType,
                                   pixelFormat: PixelFormat,
                                   width: Int,
                                   height: Int,
                                   depth: Int,
                                   sampleCount: Int) -> Texture? {
        let pixelFormat = pixelFormat.mtlPixelFormat()
        if pixelFormat == .invalid {
            Log.err("MetalGraphicsDevice.makeTexture error: Invalid pixel format!")
            return nil
        }
        if width < 1 || height < 1 || depth < 1 {
            Log.error("Texture dimensions (width, height, depth) value must be greater than or equal to 1.")
            return nil
        }
        if sampleCount.isPowerOfTwo == false {
            Log.error("MetalGraphicsDevice.makeTexture error: Sample count must be a power of two!")
            return nil
        }
        if sampleCount > 64 {
            Log.error("MetalGraphicsDevice.makeTexture error: Sample count must be less than or equal to 64!")
            return nil
        }

        let desc = MTLTextureDescriptor()
        switch textureType {
        case .type1D:       desc.textureType = .type1D
        case .type2D:
            desc.textureType = sampleCount > 1 ? .type2DMultisample : .type2D
        case .typeCube:     desc.textureType = .typeCube
        case .type3D:       desc.textureType = .type3D
        case .unknown:
            Log.err("MetalGraphicsDevice.makeTexture error: Unknown texture type!")
            return nil
        }
        desc.pixelFormat = pixelFormat
        desc.width = width
        desc.height = height
        desc.depth = depth
        desc.mipmapLevelCount = 1
        desc.sampleCount = sampleCount
        desc.arrayLength = 1
        desc.resourceOptions = .storageModeMemoryless
        desc.cpuCacheMode = .defaultCache
        desc.storageMode = .memoryless
        desc.allowGPUOptimizedContents = true
        desc.usage = .renderTarget

        if let texture = device.makeTexture(descriptor: desc) {
            return MetalTexture(device: self, texture: texture)
        } else {
            Log.err("MTLDevice.makeTexture failed!")
        }
        return nil
    }

    func makeSamplerState(descriptor: SamplerDescriptor) -> SamplerState? {
        let addressMode = { (m: SamplerAddressMode) -> MTLSamplerAddressMode in
            switch m {
            case .clampToEdge:      .clampToEdge
            case .repeat:           .repeat
            case .mirrorRepeat:     .mirrorRepeat
            case .clampToZero:      .clampToZero
            }
        }
        let minMagFilter = { (f: SamplerMinMagFilter) -> MTLSamplerMinMagFilter in
            switch f {
            case .nearest:          .nearest
            case .linear:           .linear
            }
        }
        let mipFilter = { (f: SamplerMipFilter) -> MTLSamplerMipFilter in
            switch f {
            case .notMipmapped:     .notMipmapped
            case .nearest:          .nearest
            case .linear:           .linear
            }
        }
        let compareFunction = { (fn: CompareFunction) -> MTLCompareFunction in
            switch fn {
            case .never:            .never
            case .less:             .less
            case .equal:            .equal
            case .lessEqual:        .lessEqual
            case .greater:          .greater
            case .notEqual:         .notEqual
            case .greaterEqual:     .greaterEqual
            case .always:           .always
            }
        }

        let desc = MTLSamplerDescriptor()
        desc.sAddressMode = addressMode(descriptor.addressModeU)
        desc.tAddressMode = addressMode(descriptor.addressModeV)
        desc.rAddressMode = addressMode(descriptor.addressModeW)
        desc.minFilter = minMagFilter(descriptor.minFilter)
        desc.magFilter = minMagFilter(descriptor.magFilter)
        desc.mipFilter = mipFilter(descriptor.mipFilter)
        desc.lodMinClamp = descriptor.lodMinClamp
        desc.lodMaxClamp = descriptor.lodMaxClamp
        desc.maxAnisotropy = descriptor.maxAnisotropy
        desc.normalizedCoordinates = descriptor.normalizedCoordinates
        if descriptor.normalizedCoordinates == false {
            desc.magFilter = desc.minFilter
            desc.sAddressMode = .clampToEdge
            desc.tAddressMode = .clampToEdge
            desc.rAddressMode = .clampToEdge
            desc.mipFilter = .notMipmapped
            desc.maxAnisotropy = 1
        }
        desc.compareFunction = compareFunction(descriptor.compareFunction)

        if let samplerState = device.makeSamplerState(descriptor: desc) {
            return MetalSamplerState(device: self, sampler: samplerState)
        } else {
            Log.err("MTLDevice.makeSamplerState failed.")
        }
        return nil
    }

    func makeEvent() -> GPUEvent? {
        if let event = device.makeEvent() {
            return MetalEvent(device: self, event: event)
        }
        return nil
    }

    func makeSemaphore() -> GPUSemaphore? {
        if let event = device.makeEvent() {
            return MetalSemaphore(device: self, event: event)
        }
        return nil
    }
}
#endif //if ENABLE_METAL
