//
//  File: RBRenderFrame+CustomShader.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

extension RBRenderFrame {
    private func textureForCustomImage(_ prepared: Result<RBTexture.Owner, any Error>,
                                       source: ImageTexture) throws -> RBTexture {
        do { return try prepared.get().resource }
        catch {
            guard source.bitmapSource != nil, let commandBuffer,
                  let texture = device.invalidTexture(on: commandBuffer) else { throw error }
            return texture
        }
    }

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
        preparedImages: [Result<RBTexture.Owner, any Error>],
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
        rasterViewport: CGRect? = nil,
        paintBlend: UInt32? = nil,
        primitiveIndexDraws: [(region: RBBufferRegion, count: Int)]? = nil,
        customFill: RBFill.Custom? = nil,
        pathGlobals: Data? = nil,
        primitiveSource: (coverage: RBCoverage.Primitive, transform: CGAffineTransform)? = nil,
        preparedState: SIMD2<UInt32>? = nil
    ) -> RenderBackend.CustomShaderResult {
        return device.withQueueContext {
            // Collection must not retire borrowed Functions between argument
            // preparation/registration and their consuming command dispatch.
            let draw = makeCustomShaderDraw(
                renderPass: renderPass, taskPass: taskPass, deviceResources: deviceResources,
                uploadBufferArena: uploadBufferArena, preparedImages: preparedImages, taskAlpha: taskAlpha,
                taskMasked: taskMasked, effectBlend: effectBlend, accumulatorCoverage: accumulatorCoverage, taskStencil: taskStencil,
                closure: closure, dithersColor: dithersColor, usage: usage,
                boundingRect: boundingRect, sourceTexture: sourceTexture, sourceResource: sourceResource, stencil: stencil,
                vertices: vertices, blendState: blendState, drawingContext: drawingContext,
                fragmentOutputOffset: fragmentOutputOffset, primitiveCoverage: primitiveCoverage, rasterViewport: rasterViewport, paintBlend: paintBlend, primitiveIndexDraws: primitiveIndexDraws,
                customFill: customFill, pathGlobals: pathGlobals, primitiveSource: primitiveSource,
                preparedState: preparedState)
            defer {
                if draw.resetsCustom, let taskPass {
                    if primitiveSource != nil { taskPass.bufferBindings[1] = .init() }
                    customFill!.resetCustom(in: taskPass)
                }
            }
            guard !draw.operations.isEmpty else { return draw.result }
            if let taskPass {
                precondition(taskPass.frame === self && !taskPass.isFinished)
                for operation in draw.operations { taskPass.drawIndexed(operation) }
                return .queued
            }
            let queue = acquireQueue()
            queue.operations.append(contentsOf: draw.operations)
            // The Function table borrows its Library through the recording owner.
            withExtendedLifetime(customFill?.closure ?? closure) { encode(queue, depthEnabled: false) }
            return draw.result
        }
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
        preparedImages: [Result<RBTexture.Owner, any Error>],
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
        rasterViewport: CGRect? = nil,
        paintBlend: UInt32? = nil,
        primitiveIndexDraws: [(region: RBBufferRegion, count: Int)]? = nil,
        customFill: RBFill.Custom? = nil,
        pathGlobals: Data? = nil,
        primitiveSource: (coverage: RBCoverage.Primitive, transform: CGAffineTransform)? = nil,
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
        var preparedCommand: (state: SIMD2<UInt32>, buffers: [RBRenderQueue.Operation.BufferOperand],
                          textures: [RBRenderQueue.Operation.TextureOperand])?
        var operations: [RBRenderQueue.Operation] = []
        var resetsCustom = false
        func draw() -> CustomShaderDraw {
            .init(state: preparedCommand?.state, operations: operations,
                  resetsCustom: resetsCustom, resultValue: { result })
        }
        let prepared: PreparedCustomShader? = device.withQueueContext {
            // Prepare every image before lookup, but report resource failures
            // when consuming the marshalled arguments. They must not change
            // first-Info admission or mask a function/argument rejection.
            let images = preparedImages
            precondition(images.count == closure.arguments.compactMap(\.image).count,
                         "Custom images must be prepared before their consuming pass.")
            let function: RBFunction
            do {
                function = try preparedFunction ?? closure.function.function(in: self, closure: closure, usage: usage)
            } catch {
                Log.error("Custom shader '\(closure.function.name)' is unavailable: \(error.localizedDescription)")
                result = .unavailable
                return nil
            }
            precondition(pathGlobals == nil || primitiveSource == nil)
            var header = pathGlobals
            var primitiveKind: UInt32?
            let headerSize = primitiveSource != nil ? 112 : pathGlobals?.count
            let globals: RBBufferRegion?
            if let headerSize {
                precondition(customFill != nil && (headerSize == 64 && accumulatorCoverage != nil ||
                    headerSize == 112 && primitiveCoverage != nil))
                guard let region = uploadBufferArena.allocate(length: headerSize + Int(function.info.byteCount), alignment: 4) else {
                    return nil
                }
                globals = region
            } else {
                globals = nil
            }
            if let source = primitiveSource, let taskPass {
                var primitive = RBShader.PrimitiveGlobals()
                guard let lowering = source.coverage.setGlobals(&primitive,
                    transform: source.transform, in: taskPass) else { return nil }
                primitiveKind = lowering.kind
                let receiving = RBAffineTransform(source.transform) * RBAffineTransform(
                    CGAffineTransform(translationX: -taskPass.viewport.minX, y: -taskPass.viewport.minY))
                let size = SIMD2(Int32(taskPass.viewport.width), Int32(taskPass.viewport.height))
                let coordinates = customFill!.setCustom(passSize: size, transform: receiving)
                var bytes = primitive.data
                bytes.append(coordinates.withUnsafeBytes { Data($0) })
                bytes.append(withUnsafeBytes(of: taskAlpha) { Data($0) })
                bytes.append(Data(count: 2))
                header = bytes
            }
            do {
                try function.info.prepareArguments(closure.arguments)
            } catch {
                switch error as? ShaderLibrary.BackendError {
                case let .argumentTypeMismatch(index, expected, actual)?:
                    closure.function.library.logError(RBShaderError.invalidArgument(
                        closure.function.name, index: index, expected: expected, actual: actual))
                case let .argumentCountMismatch(expected, actual)?:
                    closure.function.library.logError(RBShaderError.invalidArgumentCount(
                        closure.function.name, expected: expected, actual: actual))
                default:
                    Log.error("Custom shader '\(closure.function.name)' rejected arguments: \(error.localizedDescription)")
                }
                result = .rejectedArguments
                return nil
            }
            var resolvedImages: [RBTexture]?
            func consumeImages() throws -> [RBTexture] {
                if let resolvedImages { return resolvedImages }
                let sources = closure.arguments.compactMap(\.image)
                let textures = try zip(images, sources).map {
                    try textureForCustomImage($0.0, source: $0.1)
                }
                resolvedImages = textures
                return textures
            }
            var storage: RBCustomShader.Closure.ArgumentStorage?
            if let globals, let taskPass, let customFill, let header {
                resetsCustom = true
                do {
                    let destination = globals.resource.contents.advanced(by: globals.offset)
                    header.withUnsafeBytes { destination.copyMemory(from: $0.baseAddress!, byteCount: header.count) }
                    storage = try customFill.setCustom(function: function,
                        arguments: RBBufferRegion(resource: globals.resource, offset: globals.offset + header.count, size: globals.size - header.count),
                        in: taskPass, images: { try consumeImages() }, arena: uploadBufferArena)
                    taskPass.bufferBindings[0] = .init(identifier: self.bufferID(globals.resource), offset: globals.offset, length: globals.size)
                    var state = preparedState ?? SIMD2<UInt32>(22 | (UInt32(accumulatorCoverage!.rawValue) << 6), 0)
                    if let source = primitiveSource, var kind = primitiveKind {
                        source.coverage.setCoverageState(&kind)
                        state.x = 8 | (kind << 6)
                    }
                    if preparedState == nil || primitiveSource != nil {
                        customFill.setFillState(&state, function: function, in: taskPass)
                    }
                    if preparedState == nil {
                        state.y |= ((paintBlend ?? 2) << 16) | (taskMasked ? 1 << 14 : 0) | outputState
                    }
                    preparedCommand = (state, taskPass.commandBuffers, taskPass.commandTextures)
                } catch {
                    Log.error("Custom shader '\(closure.function.name)' failed: \(error.localizedDescription)")
                    return nil
                }
            }
            let interface: (shader: VVD.SPIRVModule, info: RBFunction.Info)
            do {
                interface = try function.argumentInterface(on: device)
            } catch {
                switch error as? ShaderLibrary.BackendError {
                case .functionNotFound?, .argumentTypeMismatch?, .argumentCountMismatch?:
                    // This first-use plan has no compatible portable argument
                    // interface. Keep the Function and prepared images in
                    // Frame, then preserve the failed paint's queue position.
                    do {
                        unavailableTextureIDs = try consumeImages().map { self.textureID($0) }
                        unavailableFunctionID = self.functionID(function)
                    } catch {
                        Log.error("Custom shader '\(closure.function.name)' failed: \(error.localizedDescription)")
                        return nil
                    }
                default:
                    Log.error("Custom shader '\(closure.function.name)' failed to load: \(error.localizedDescription)")
                }
                result = .unavailable
                return nil
            }
            do {
                let arguments = try closure.marshalArguments(for: interface.shader,
                    boundingRect: customFill?.bounds.cgRect ?? boundingRect,
                    drawingContext: drawingContext, info: function.info, interface: interface.info, storage: storage)
                let imageTextures = try consumeImages()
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
                if var primitiveCoverage {
                    if !taskMasked, primitiveCoverage.count == 3, primitiveCoverage[1].x == 3 {
                        // An unprepared capsule uses its varying. Supply a valid
                        // row zero for the shader's unconditional buffer read.
                        primitiveCoverage.append(.zero)
                        primitiveCoverage.append(.zero)
                    }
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
            // No compatible GPU argument layout exists for this plan. The deferred
            // pipeline lookup still owns this command's failure boundary.
            operations.append(.init(bounds: boundingRect, state: preparedCommand?.state ?? SIMD2(0, unavailableFunctionID | outputState),
                scissor: commandScissor, indexBufferID: indexIDs.first ?? 0, buffers: preparedCommand?.buffers ?? [],
                read: effectRead ?? (accumulatorCoverage != nil ? ((taskMasked ? 0x39 : 0x29) | colorAttachment)
                    : hasTaskPass ? ((taskMasked ? 0x30 : 0x20) | colorAttachment) : sourceTexture == nil ? 0 : 1),
                write: effectBlend != nil ? effectWrite : accumulatorCoverage != nil ? 9 | colorAttachment : colorAttachment,
                flags: (taskDepthState?.rawValue ?? 0) | (accumulatorCoverage != nil || primitiveSource != nil ? 0x40 : 0),
                stencil: taskStencil,
                textures: preparedCommand?.textures ?? unavailableTextureIDs.map { .init(identifier: $0, state: 0) }, encode: { [frameID = self.frameID, age = self.age] state in
                    guard let receivingPass = hasTaskPass ? state.renderPass : renderPass else {
                        preconditionFailure("A Custom draw requires its active render encoder.")
                    }
                    let function = state.function(at: unavailableFunctionID)!
                    do {
                        _ = try state.device.renderPipelineState(function: function, frameID: frameID, age: age,
                            deviceResources: deviceResources, renderPass: receivingPass, blendState: blendState,
                            dithersColor: dithersColor,
                            primitiveKind: primitiveCoverage.map { UInt32($0[1].x) }, paintBlend: paintBlend,
                            taskMasked: hasTaskPass ? taskMasked : nil, accumulatorCoverage: accumulatorCoverage, colorOutput: colorOutput, effectFlags: effectFlags)
                    } catch {
                        switch error as? ShaderLibrary.BackendError {
                        case .functionNotFound?, .argumentTypeMismatch?, .argumentCountMismatch?:
                            break // Deferred loading owns source diagnostic delivery.
                        default:
                            Log.error("Custom shader '\(functionName)' failed to load: \(error.localizedDescription)")
                        }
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
            var commandState = preparedCommand?.state ?? SIMD2(0, prepared.functionID | outputState)
            if primitiveSource != nil && draw != 0 {
                commandState.x = (commandState.x & ~UInt32(15 << 6)) | (1 << 6)
            }
            operations.append(.init(bounds: boundingRect, state: commandState, scissor: commandScissor,
                indexBufferID: indexDraws.isEmpty ? 0 : indexIDs[draw], bufferIDs: buffers, buffers: preparedCommand?.buffers,
                read: effectRead ?? (accumulatorCoverage != nil ? ((taskMasked ? 0x39 : 0x29) | colorAttachment)
                    : hasTaskPass ? ((taskMasked ? 0x30 : 0x20) | colorAttachment) : sourceTexture == nil ? 0 : 1),
                write: effectBlend != nil ? effectWrite : accumulatorCoverage != nil ? 9 | colorAttachment : colorAttachment,
                flags: (taskDepthState?.rawValue ?? 0) | (accumulatorCoverage != nil || primitiveSource != nil ? 0x40 : 0),
                stencil: taskStencil,
                textures: preparedCommand?.textures ?? ((prepared.sourceTextureID.map { [$0] } ?? []) + prepared.imageTextureIDs).map { .init(identifier: $0, state: 0) }, encode: { [frameID = self.frameID, age = self.age] state in
                    guard let receivingPass = hasTaskPass ? state.renderPass : renderPass else {
                        preconditionFailure("A Custom draw requires its active render encoder.")
                    }
                    if !attempted {
                        attempted = true
                        let function = state.function(at: prepared.functionID)!
                        do {
                            let pipeline: (function: RBFunction.Backend, state: RenderPipelineState)
                            do {
                                pipeline = try state.device.renderPipelineState(function: function, frameID: frameID, age: age,
                                    deviceResources: deviceResources, renderPass: receivingPass, blendState: blendState,
                                    dithersColor: dithersColor,
                                    primitiveKind: primitiveCoverage.map { UInt32($0[1].x) }, paintBlend: paintBlend,
                                    taskMasked: hasTaskPass ? taskMasked : nil, accumulatorCoverage: accumulatorCoverage, colorOutput: colorOutput, effectFlags: effectFlags)
                            } catch {
                                switch error as? ShaderLibrary.BackendError {
                                case .functionNotFound?, .argumentTypeMismatch?, .argumentCountMismatch?:
                                    break // Deferred loading owns source diagnostic delivery.
                                default:
                                    Log.error("Custom shader '\(functionName)' failed to load: \(error.localizedDescription)")
                                }
                                result = .unavailable
                                throw RBRenderQueue.EncodingFailure.unavailablePipeline
                            }
                            encoding = try Self.customShaderEncoding(pipeline: pipeline, prepared: prepared,
                                state: state, sourceTexture: prepared.sourceTextureID.map { state.texture(at: $0)!.gpuTexture } ?? sourceTexture, usage: usage, stencil: stencil,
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
                    if let rasterViewport { RBPrimitiveRaster.setViewport(rasterViewport, on: encoder) }
                    defer { if rasterViewport != nil { RBPrimitiveRaster.setViewport(receivingPass.viewport, on: encoder) } }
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
        precondition(arena.frame === self)
        guard let slice = arena.copyTransport(data, alignment: alignment) else {
            throw ShaderLibrary.BackendError.bindingSetCreationFailed(2)
        }
        return CustomBufferOperand(identifier: transportBufferID(slice.resource),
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
            imageTextures: prepared.imageTextureIDs.map { state.texture(at: $0)!.gpuTexture },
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
