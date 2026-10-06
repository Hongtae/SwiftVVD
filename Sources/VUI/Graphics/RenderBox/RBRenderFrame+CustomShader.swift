//
//  File: RBRenderFrame+CustomShader.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

extension RBRenderFrame {
    private struct CustomBufferOperand {
        let identifier: UInt32
        let offset: Int
        let length: Int

        func region(in state: RBRenderQueue.EncoderState) -> RBBufferRegion {
            RBBufferRegion(resource: state.buffer(at: identifier)!, offset: offset, size: length)
        }
    }

    private struct PreparedCustomShader {
        let functionID: UInt32
        let pushConstants: Data
        let pushConstantLayouts: [ShaderPushConstantLayout]
        let argumentBuffers: [Int: CustomBufferOperand]
        let vertex: CustomBufferOperand
        let geometry: (binding: Int, buffer: CustomBufferOperand)?
        let outputOrigin: CustomBufferOperand?
        let opacity: CustomBufferOperand?
        let imageTextureIDs: [UInt32]
        let sourceTextureID: UInt32?
    }

    private struct CustomShaderEncoding {
        let pipeline: RenderPipelineState
        let depth: DepthStencilState
        let bindings: [(set: Int, bindingSet: ShaderBindingSet)]
    }

    func recordCustomShader(
        renderPass: RenderCommandPass? = nil,
        taskPass: RBRenderPass? = nil,
        deviceResources: RenderDeviceResources,
        uploadBufferArena: RenderUploadBufferArena,
        preparedImages: [Result<RBTexture, any Error>]? = nil,
        taskAlpha: Float16 = 1,
        taskMasked: Bool = false,
        effectBlend: RBBlendFunction? = nil,
        accumulatorCoverage: RBShader.AccumulatorCoverageState? = nil,
        taskStencil: RBStencilState = .none,
        closure: RBCustomShader.Closure,
        dithersColor: Bool,
        usage: Shader.UsageType,
        boundingRect: CGRect,
        sourceTexture: Texture?,
        sourceResource: RBTexture? = nil,
        stencil: _Stencil,
        vertices: [_Vertex],
        blendState: BlendState,
        drawingContext: RBShader.DrawingContext? = nil,
        fragmentOutputOffset: CGPoint? = nil,
        primitiveCoverage: [SIMD4<Float>]? = nil,
        primitiveIndexDraws: [(region: RBBufferRegion, count: Int)]? = nil,
        customFill: RBFill.Custom? = nil,
        pathGlobals: Data? = nil
    ) -> RenderBackend.CustomShaderResult {
        let draw = makeCustomShaderDraw(
            renderPass: renderPass, taskPass: taskPass, deviceResources: deviceResources,
            uploadBufferArena: uploadBufferArena, preparedImages: preparedImages, taskAlpha: taskAlpha,
            taskMasked: taskMasked, effectBlend: effectBlend, accumulatorCoverage: accumulatorCoverage, taskStencil: taskStencil,
            closure: closure, dithersColor: dithersColor, usage: usage,
            boundingRect: boundingRect, sourceTexture: sourceTexture, sourceResource: sourceResource, stencil: stencil,
            vertices: vertices, blendState: blendState, drawingContext: drawingContext,
            fragmentOutputOffset: fragmentOutputOffset, primitiveCoverage: primitiveCoverage, primitiveIndexDraws: primitiveIndexDraws,
            customFill: customFill, pathGlobals: pathGlobals)
        defer {
            if draw.resetsCustom, let taskPass { customFill!.resetCustom(in: taskPass) }
        }
        guard !draw.operations.isEmpty else { return draw.result }
        let queue: RBRenderQueue
        if let taskPass {
            precondition(taskPass.frame === self && !taskPass.isFinished)
            if let pending = taskPass.queue, pending.operations.count >= 1022 {
                flushPass(taskPass, final: false)
            }
            if taskPass.queue == nil { taskPass.queue = acquireQueue() }
            queue = taskPass.queue!
        } else {
            queue = acquireQueue()
        }
        queue.operations.append(contentsOf: draw.operations)
        if taskPass != nil { return .queued }
        // The Function table borrows its Library through the recording owner.
        withExtendedLifetime(customFill?.closure ?? closure) { encode(queue, depthEnabled: false) }
        return draw.result
    }

    // Portable command transport. Resource operands are Frame IDs; the scoped
    // paint renderer is never captured by the queued encoder operations.
    struct CustomShaderDraw {
        let state: SIMD2<UInt32>?
        let operations: [RBRenderQueue.Operation]
        let resetsCustom: Bool
        fileprivate let resultValue: () -> RenderBackend.CustomShaderResult
        var result: RenderBackend.CustomShaderResult { resultValue() }
    }

    func makeCustomShaderDraw(
        renderPass: RenderCommandPass? = nil,
        taskPass: RBRenderPass? = nil,
        deviceResources: RenderDeviceResources,
        uploadBufferArena: RenderUploadBufferArena,
        preparedImages: [Result<RBTexture, any Error>]? = nil,
        taskAlpha: Float16 = 1,
        taskMasked: Bool = false,
        effectBlend: RBBlendFunction? = nil,
        accumulatorCoverage: RBShader.AccumulatorCoverageState? = nil,
        taskStencil: RBStencilState = .none,
        closure: RBCustomShader.Closure,
        dithersColor: Bool,
        usage: Shader.UsageType,
        boundingRect: CGRect,
        sourceTexture: Texture?,
        sourceResource: RBTexture? = nil,
        stencil: _Stencil,
        vertices: [_Vertex],
        blendState: BlendState,
        drawingContext: RBShader.DrawingContext? = nil,
        fragmentOutputOffset: CGPoint? = nil,
        primitiveCoverage: [SIMD4<Float>]? = nil,
        primitiveIndexDraws: [(region: RBBufferRegion, count: Int)]? = nil,
        customFill: RBFill.Custom? = nil,
        pathGlobals: Data? = nil,
        preparedFunction: RBFunction? = nil,
        preparedState: SIMD2<UInt32>? = nil
    ) -> CustomShaderDraw {
        precondition((renderPass == nil) != (taskPass == nil))
        let hasTaskPass = taskPass != nil
        let colorOutput = effectBlend?.clipMode != nil ? 1 : taskPass?.outputAttachment ?? 0
        let effectFlags: UInt8 = effectBlend == nil ? 0 : 1 | (taskMasked ? 2 : 0) |
            (colorOutput == 1 || taskPass?.usesScalarColor == true ? 4 : 0) | (effectBlend?.clipMode == 1 ? 8 : 0)
        let colorAttachment: UInt8 = colorOutput == 1 ? 1 : colorOutput == 2 ? 4 : 2
        let outputState: UInt32 = colorOutput == 2 ? 0x8000 : 0
        let taskDepth = taskPass?.depth ?? 0
        let taskDepthState: RBDepthState? = taskPass.map { colorOutput == 1 ? $0.clipDepthState : $0.depthFormat.isDepthFormat ? .read : .none }
        let effectRead: UInt8? = effectBlend.map { blend in
            if colorOutput == 1 { return (blend.clipFirst == true ? 0 : 0x10) | (taskDepthState == RBDepthState.none ? 0 : 0x20) }
            return colorAttachment | (taskMasked ? 0x10 : 0) | (taskDepthState == RBDepthState.none ? 0 : 0x20)
        }
        let effectWrite: UInt8 = colorOutput == 1 ? 0x10 | (taskDepthState == .write ? 0x20 : 0) : colorAttachment
        let taskScissor = taskPass?.scissor
        let commandScissor = taskPass?.commandScissor(taskScissor)
        let taskViewport = taskPass?.viewport
        let functionName = (customFill?.closure ?? closure).function.name
        let closure = customFill?.closure ?? closure
        var result = RenderBackend.CustomShaderResult.failed
        var unavailableFunctionID: UInt32?
        var unavailableTextureIDs: [UInt32] = []
        var pathCommand: (state: SIMD2<UInt32>, buffers: [RBRenderQueue.Operation.BufferOperand],
                          textures: [RBRenderQueue.Operation.TextureOperand])?
        var operations: [RBRenderQueue.Operation] = []
        var resetsCustom = false
        func draw() -> CustomShaderDraw {
            .init(state: pathCommand?.state, operations: operations,
                  resetsCustom: resetsCustom, resultValue: { result })
        }
        let prepared: PreparedCustomShader? = device.withQueueContext {
            // Prepare every image before lookup, but report resource failures
            // when consuming the marshalled arguments. They must not change
            // first-Info admission or mask a function/argument rejection.
            let images = preparedImages ?? closure.prepare(in: self)
            let function: RBFunction
            do {
                function = try preparedFunction ?? closure.function.function(on: device, closure: closure, usage: usage)
            } catch {
                Log.error("Custom shader '\(closure.function.name)' is unavailable: \(error.localizedDescription)")
                result = .unavailable
                return nil
            }
            let globals: RBBufferRegion?
            if let pathGlobals {
                precondition(pathGlobals.count == 64 && accumulatorCoverage != nil && customFill != nil)
                guard let region = uploadBufferArena.allocate(length: 64 + Int(function.info.byteCount), alignment: 4) else {
                    return nil
                }
                globals = region
            } else {
                globals = nil
            }
            do {
                try function.info.prepareArguments(closure.arguments)
            } catch {
                Log.error("Custom shader '\(closure.function.name)' rejected arguments: \(error.localizedDescription)")
                result = .rejectedArguments
                return nil
            }
            var storage: RBCustomShader.Closure.ArgumentStorage?
            if let globals, let taskPass, let customFill, let accumulatorCoverage {
                resetsCustom = true
                do {
                    let destination = globals.resource.contents.advanced(by: globals.offset)
                    pathGlobals!.withUnsafeBytes { destination.copyMemory(from: $0.baseAddress!, byteCount: 64) }
                    storage = try customFill.setCustom(function: function,
                        arguments: RBBufferRegion(resource: globals.resource, offset: globals.offset + 64, size: globals.size - 64),
                        in: taskPass, images: images, arena: uploadBufferArena)
                    taskPass.bufferBindings[0] = .init(identifier: self.bufferID(globals.resource), offset: globals.offset, length: globals.size)
                    var state = preparedState ?? SIMD2<UInt32>(22 | (UInt32(accumulatorCoverage.rawValue) << 6), 0)
                    if preparedState == nil {
                        customFill.setFillState(&state, function: function, in: taskPass)
                        state.y |= (2 << 16) | (taskMasked ? 1 << 14 : 0) | outputState
                    }
                    pathCommand = (state, taskPass.commandBuffers, taskPass.commandTextures)
                } catch {
                    Log.error("Custom shader '\(closure.function.name)' failed: \(error.localizedDescription)")
                    return nil
                }
            }
            let interface: (shader: VVD.SPIRVModule, info: RBFunction.Info)
            do {
                interface = try function.argumentInterface(on: device)
            } catch {
                if case .functionNotFound = error as? ShaderLibrary.BackendError {
                    // This source has no portable argument interface for the
                    // requested name. Keep the Function and prepared images in
                    // Frame, then preserve the failed paint's queue position.
                    do {
                        unavailableTextureIDs = try images.map { self.textureID(try $0.get()) }
                        unavailableFunctionID = self.functionID(function)
                    } catch {
                        Log.error("Custom shader '\(closure.function.name)' failed: \(error.localizedDescription)")
                        return nil
                    }
                } else {
                    Log.error("Custom shader '\(closure.function.name)' failed to load: \(error.localizedDescription)")
                }
                result = .unavailable
                return nil
            }
            do {
                let arguments = try closure.marshalArguments(for: interface.shader,
                    boundingRect: customFill?.bounds.cgRect ?? boundingRect,
                    drawingContext: drawingContext, info: function.info, interface: interface.info, storage: storage)
                let imageTextures = try images.map { try $0.get() }
                // A producer can complete and collect the Device cache between
                // task preparation and recording. Keep the exact prepared
                // wrappers until the Frame has registered its own references.
                let imageTextureIDs = imageTextures.map { self.textureID($0) }
                let buffers = try arguments.buffers.mapValues { data in
                    try data.withUnsafeBytes { try customBuffer($0, arena: uploadBufferArena) }
                }
                let vertex: CustomBufferOperand
                if hasTaskPass, taskPass!.depthFormat.isDepthFormat {
                    let positioned = vertices.map { vertex in
                        _ProjectiveVertex(position: (vertex.position.0, vertex.position.1, taskDepth * 0x1p-32, 1),
                            texcoord: vertex.texcoord, color: vertex.color)
                    }
                    vertex = try positioned.withUnsafeBytes { try customBuffer($0, arena: uploadBufferArena, alignment: 16) }
                } else {
                    vertex = try vertices.withUnsafeBytes { try customBuffer($0, arena: uploadBufferArena, alignment: 16) }
                }
                let opacity: CustomBufferOperand?
                if hasTaskPass {
                    let value = Float(taskAlpha)
                    opacity = try withUnsafeBytes(of: value) { try customBuffer($0, arena: uploadBufferArena) }
                } else {
                    opacity = nil
                }
                let geometry: (binding: Int, buffer: CustomBufferOperand)?
                let entry = try ShaderLibrary.Storage.entryPoint(named: function.info.name, in: interface.shader)
                if let primitiveCoverage {
                    geometry = (1, try primitiveCoverage.withUnsafeBytes { try customBuffer($0, arena: uploadBufferArena) })
                } else if entry.inputAttributes.contains(where: {
                    let attribute = interface.shader.inputAttributes[$0]
                    return attribute.location == 2 && attribute.type == .float2
                }) {
                    guard let drawingContext, drawingContext.vectors.count == 8 else {
                        throw ShaderLibrary.BackendError.invalidDrawingContext
                    }
                    let position = Array(drawingContext.vectors.prefix(3))
                    geometry = (0, try position.withUnsafeBytes { try customBuffer($0, arena: uploadBufferArena) })
                } else {
                    geometry = nil
                }
                let outputOrigin: CustomBufferOperand?
                if dithersColor {
                    let origin = fragmentOutputOffset ?? .zero
                    let coordinates = SIMD4<Float>(Float(origin.x), Float(origin.y), 0, 0)
                    outputOrigin = try withUnsafeBytes(of: coordinates) { try customBuffer($0, arena: uploadBufferArena) }
                } else {
                    outputOrigin = nil
                }
                // Main and interior commands share the same prepared operands.
                // Stroke may already have registered this Function before geometry.
                return PreparedCustomShader(functionID: self.functionID(function),
                    pushConstants: arguments.pushConstants, pushConstantLayouts: arguments.pushConstantLayouts,
                    argumentBuffers: buffers, vertex: vertex, geometry: geometry,
                    outputOrigin: outputOrigin, opacity: opacity, imageTextureIDs: imageTextureIDs,
                    sourceTextureID: sourceResource.map { self.textureID($0) })
            } catch {
                Log.error("Custom shader '\(closure.function.name)' failed: \(error.localizedDescription)")
                return nil
            }
        }
        guard prepared != nil || unavailableFunctionID != nil else { return draw() }
        let indexDraws = primitiveIndexDraws ?? []
        let indexIDs = indexDraws.map { self.bufferID($0.region.resource) }
        if let unavailableFunctionID {
            // No GPU argument layout exists for this entry. The deferred
            // pipeline lookup still owns this command's failure boundary.
            operations.append(.init(bounds: boundingRect, state: pathCommand?.state ?? SIMD2(0, unavailableFunctionID | outputState),
                scissor: commandScissor, indexBufferID: indexIDs.first ?? 0, buffers: pathCommand?.buffers ?? [],
                read: effectRead ?? (accumulatorCoverage != nil ? ((taskMasked ? 0x39 : 0x29) | colorAttachment)
                    : hasTaskPass ? ((taskMasked ? 0x30 : 0x20) | colorAttachment) : sourceTexture == nil ? 0 : 1),
                write: effectBlend != nil ? effectWrite : accumulatorCoverage != nil ? 9 | colorAttachment : colorAttachment,
                flags: (taskDepthState?.rawValue ?? 0) | (accumulatorCoverage != nil ? 0x40 : 0),
                stencil: taskStencil,
                textures: pathCommand?.textures ?? unavailableTextureIDs.map { .init(identifier: $0, state: 0) }, encode: { state in
                    guard let receivingPass = hasTaskPass ? state.renderPass : renderPass else {
                        preconditionFailure("A Custom draw requires its active render encoder.")
                    }
                    let function = state.function(at: unavailableFunctionID)!
                    do {
                        _ = try state.device.renderPipelineState(function: function,
                            deviceResources: deviceResources, renderPass: receivingPass, blendState: blendState,
                            dithersColor: dithersColor,
                            primitiveKind: primitiveCoverage.map { UInt32($0[1].x) },
                            taskMasked: hasTaskPass ? taskMasked : nil, accumulatorCoverage: accumulatorCoverage, colorOutput: colorOutput, effectFlags: effectFlags)
                    } catch {
                        Log.error("Custom shader '\(functionName)' failed to load: \(error.localizedDescription)")
                        throw RBRenderQueue.EncodingFailure.unavailablePipeline
                    }
                    preconditionFailure("An unavailable Custom entry unexpectedly acquired a GPU interface.")
                }))
            return draw()
        }
        guard let prepared else { preconditionFailure("A Custom command requires its prepared operands.") }
        let buffers = [prepared.vertex.identifier] + prepared.argumentBuffers.keys.sorted().map {
            prepared.argumentBuffers[$0]!.identifier
        } + [prepared.geometry?.buffer.identifier, prepared.outputOrigin?.identifier, prepared.opacity?.identifier].compactMap { $0 }
        let sourceTexture = sourceResource == nil ? sourceTexture : nil
        // Encoder-only state belongs to this fill and is discarded after all
        // its commands. It never becomes a Device-wide binding cache.
        var encoding: CustomShaderEncoding?
        var attempted = false
        for draw in 0..<max(indexDraws.count, 1) {
            operations.append(.init(bounds: boundingRect, state: pathCommand?.state ?? SIMD2(0, prepared.functionID | outputState), scissor: commandScissor,
                indexBufferID: indexDraws.isEmpty ? 0 : indexIDs[draw], bufferIDs: buffers, buffers: pathCommand?.buffers,
                read: effectRead ?? (accumulatorCoverage != nil ? ((taskMasked ? 0x39 : 0x29) | colorAttachment)
                    : hasTaskPass ? ((taskMasked ? 0x30 : 0x20) | colorAttachment) : sourceTexture == nil ? 0 : 1),
                write: effectBlend != nil ? effectWrite : accumulatorCoverage != nil ? 9 | colorAttachment : colorAttachment,
                flags: (taskDepthState?.rawValue ?? 0) | (accumulatorCoverage != nil ? 0x40 : 0),
                stencil: taskStencil,
                textures: pathCommand?.textures ?? ((prepared.sourceTextureID.map { [$0] } ?? []) + prepared.imageTextureIDs).map { .init(identifier: $0, state: 0) }, encode: { state in
                    guard let receivingPass = hasTaskPass ? state.renderPass : renderPass else {
                        preconditionFailure("A Custom draw requires its active render encoder.")
                    }
                    if !attempted {
                        attempted = true
                        let function = state.function(at: prepared.functionID)!
                        do {
                            let pipeline: (function: RBFunction.Backend, state: RenderPipelineState)
                            do {
                                pipeline = try state.device.renderPipelineState(function: function,
                                    deviceResources: deviceResources, renderPass: receivingPass, blendState: blendState,
                                    dithersColor: dithersColor,
                                    primitiveKind: primitiveCoverage.map { UInt32($0[1].x) },
                                    taskMasked: hasTaskPass ? taskMasked : nil, accumulatorCoverage: accumulatorCoverage, colorOutput: colorOutput, effectFlags: effectFlags)
                            } catch {
                                Log.error("Custom shader '\(functionName)' failed to load: \(error.localizedDescription)")
                                result = .unavailable
                                throw RBRenderQueue.EncodingFailure.unavailablePipeline
                            }
                            encoding = try Self.customShaderEncoding(pipeline: pipeline, prepared: prepared,
                                state: state, sourceTexture: prepared.sourceTextureID.map { state.texture(at: $0)!.texture } ?? sourceTexture, usage: usage, stencil: stencil,
                                deviceResources: deviceResources, taskDepth: taskDepthState, taskStencil: taskStencil)
                        } catch let error as RBRenderQueue.EncodingFailure {
                            throw error
                        } catch {
                            Log.error("Custom shader '\(functionName)' failed: \(error.localizedDescription)")
                            result = .failed
                            return
                        }
                    }
                    guard let encoding else { return }
                    let encoder = receivingPass.encoder
                    if let viewport = taskViewport {
                        let scissor = taskScissor.map {
                            ScissorRect(x: Int($0.x), y: Int($0.y), width: Int($0.z), height: Int($0.w))
                        } ?? ScissorRect(x: Int(viewport.minX), y: Int(viewport.minY),
                                         width: Int(viewport.width), height: Int(viewport.height))
                        encoder.setScissorRect(scissor)
                    }
                    encoder.setRenderPipelineState(encoding.pipeline)
                    encoder.setDepthStencilState(encoding.depth)
                    for binding in encoding.bindings {
                        encoder.setResource(binding.bindingSet, index: binding.set)
                    }
                    for layout in prepared.pushConstantLayouts where layout.size > 0 {
                        let range = layout.offset..<(layout.offset + layout.size)
                        encoder.pushConstant(stages: layout.stages, offset: layout.offset,
                                             data: prepared.pushConstants[range])
                    }
                    encoder.setStencilReferenceValue(0)
                    encoder.setCullMode(.none)
                    let vertex = prepared.vertex.region(in: state)
                    encoder.setVertexBuffer(vertex.buffer, offset: vertex.offset, index: 0)
                    if indexDraws.isEmpty {
                        encoder.draw(vertexStart: 0, vertexCount: vertices.count, instanceCount: 1, baseInstance: 0)
                    } else {
                        let index = state.buffer(at: indexIDs[draw])!
                        encoder.drawIndexed(indexCount: indexDraws[draw].count, indexType: .uint16,
                            indexBuffer: index.buffer, indexBufferOffset: indexDraws[draw].region.offset,
                            instanceCount: 1, baseVertex: 0, baseInstance: 0)
                    }
                    result = .encoded
                }))
        }
        return draw()
    }

    private func customBuffer(_ data: UnsafeRawBufferPointer, arena: RenderUploadBufferArena, alignment: Int = 256) throws -> CustomBufferOperand {
        guard let slice = arena.copy(data, alignment: alignment) else {
            throw ShaderLibrary.BackendError.bindingSetCreationFailed(2)
        }
        return CustomBufferOperand(identifier: self.bufferID(slice.resource),
                                   offset: slice.offset, length: data.count)
    }

    private static func customShaderEncoding(
        pipeline: (function: RBFunction.Backend, state: RenderPipelineState),
        prepared: PreparedCustomShader,
        state: RBRenderQueue.EncoderState,
        sourceTexture: Texture?,
        usage: Shader.UsageType,
        stencil: _Stencil,
        deviceResources: RenderDeviceResources,
        taskDepth: RBDepthState?,
        taskStencil: RBStencilState
    ) throws -> CustomShaderEncoding? {
        let device = pipeline.function.function.device
        var bindings = try pipeline.function.makeBindingSets(sourceTexture: sourceTexture,
            imageTextures: prepared.imageTextureIDs.map { state.texture(at: $0)!.texture },
            argumentBuffers: prepared.argumentBuffers.mapValues { ($0.region(in: state), $0.length) },
            usage: usage, device: device, sampler: deviceResources.defaultSampler)
        if prepared.geometry != nil || prepared.opacity != nil {
            let operands = [prepared.geometry.map { ($0.binding, $0.buffer) },
                            prepared.opacity.map { (3, $0) }].compactMap { $0 }
            let layout = ShaderBindingSetLayout(bindings: operands.map {
                ShaderBinding(binding: $0.0, type: .storageBuffer, arrayLength: 1)
            })
            guard let binding = device.makeShaderBindingSet(layout: layout) else {
                throw ShaderLibrary.BackendError.bindingSetCreationFailed(3)
            }
            for (index, operand) in operands {
                let buffer = operand.region(in: state)
                binding.setBuffer(buffer.buffer, offset: buffer.offset, length: operand.length, binding: index)
            }
            bindings.append((3, binding))
        }
        if let origin = prepared.outputOrigin {
            let layout = ShaderBindingSetLayout(bindings: [
                ShaderBinding(binding: 0, type: .storageBuffer, arrayLength: 1),
                ShaderBinding(binding: 1, type: .storageBuffer, arrayLength: 1)
            ])
            guard let binding = device.makeShaderBindingSet(layout: layout) else {
                throw ShaderLibrary.BackendError.bindingSetCreationFailed(1)
            }
            let buffer = origin.region(in: state)
            binding.setBuffer(deviceResources.gradientNoiseBuffer, offset: 0, length: 32 * 32 * 4, binding: 0)
            binding.setBuffer(buffer.buffer, offset: buffer.offset, length: origin.length, binding: 1)
            bindings.append((1, binding))
        }
        for layout in prepared.pushConstantLayouts where layout.size > 0 {
            guard layout.offset >= 0, layout.size <= prepared.pushConstants.count - layout.offset else {
                throw ShaderLibrary.BackendError.argumentDataTooLarge(
                    index: -1, size: layout.size, capacity: prepared.pushConstants.count)
            }
        }
        guard let depth = taskDepth.map({ deviceResources.depthStencilState(depth: $0, stencil: taskStencil) }) ?? deviceResources.depthStencilState(stencil) else { return nil }
        return CustomShaderEncoding(pipeline: pipeline.state, depth: depth, bindings: bindings)
    }
}
