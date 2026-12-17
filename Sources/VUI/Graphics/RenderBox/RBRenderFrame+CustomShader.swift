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
        let centers: CustomBufferOperand?
        let rasterInputs: RBCustomPlaneDraw.Inputs
        let outputOrigin: CustomBufferOperand?
        let opacity: CustomBufferOperand?
        let imageTextureIDs: [UInt32]
        let sourceTextureID: UInt32?

        // Task draws already carry the exact binding ranges. Only synthesize
        // whole-resource operands when there is no recorded binding table.
        var commandBuffers: [RBRenderQueue.Operation.BufferOperand] {
            var buffers: [RBRenderQueue.Operation.BufferOperand] = []
            buffers.reserveCapacity(1 + argumentBuffers.count + 4)
            buffers.append(.init(identifier: vertex.identifier))
            for key in argumentBuffers.keys.sorted() {
                buffers.append(.init(identifier: argumentBuffers[key]!.identifier))
            }
            if let geometry { buffers.append(.init(identifier: geometry.buffer.identifier)) }
            if let centers { buffers.append(.init(identifier: centers.identifier)) }
            if let outputOrigin { buffers.append(.init(identifier: outputOrigin.identifier)) }
            if let opacity { buffers.append(.init(identifier: opacity.identifier)) }
            return buffers
        }

        var commandTextures: [RBRenderQueue.Operation.TextureOperand] {
            var textures: [RBRenderQueue.Operation.TextureOperand] = []
            textures.reserveCapacity(imageTextureIDs.count + (sourceTextureID == nil ? 0 : 1))
            if let sourceTextureID { textures.append(.init(identifier: sourceTextureID, state: 0)) }
            for id in imageTextureIDs { textures.append(.init(identifier: id, state: 0)) }
            return textures
        }
    }

    private struct CustomShaderEncoding {
        let pipeline: RenderPipelineState
        let depth: DepthStencilState
        let bindings: [(set: Int, bindingSet: ShaderBindingSet)]

        func draw(
            _ prepared: PreparedCustomShader, in receivingPass: RenderCommandPass,
            state: RBRenderQueue.EncoderState, settings: CustomShaderPass,
            rasterViewport: CGRect?, vertexCount: Int,
            indexDraw: (identifier: UInt32, offset: Int, count: Int)?
        ) {
            let encoder = receivingPass.encoder
            if let rasterViewport { RBPrimitiveRaster.setViewport(rasterViewport, on: encoder) }
            defer { if rasterViewport != nil { RBPrimitiveRaster.setViewport(receivingPass.viewport, on: encoder) } }
            if let viewport = settings.viewport {
                let scissor = settings.scissor.map {
                    ScissorRect(x: Int($0.x), y: Int($0.y), width: Int($0.z), height: Int($0.w))
                } ?? ScissorRect(x: Int(viewport.minX), y: Int(viewport.minY),
                                 width: Int(viewport.width), height: Int(viewport.height))
                encoder.setScissorRect(scissor)
            }
            encoder.setRenderPipelineState(pipeline)
            encoder.setDepthStencilState(depth)
            for binding in bindings {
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
            if let indexDraw {
                let index = state.buffer(at: indexDraw.identifier)!
                encoder.drawIndexed(indexCount: indexDraw.count, indexType: .uint16,
                    indexBuffer: index.buffer, indexBufferOffset: indexDraw.offset,
                    instanceCount: 1, baseVertex: 0, baseInstance: 0)
            } else {
                encoder.draw(vertexStart: 0, vertexCount: vertexCount, instanceCount: 1, baseInstance: 0)
            }
        }
    }

    // Recording inputs are valid only while preparing a draw. Queued operations
    // use Frame resource IDs and copied encoder settings.
    struct CustomShaderRequest {
        enum Target {
            case immediate(RenderCommandPass)
            case task(RBRenderPass)

            var taskPass: RBRenderPass? {
                guard case let .task(pass) = self else { return nil }
                return pass
            }
        }

        struct Paint {
            let closure: RBCustomShader.Closure
            let dithersColor: Bool
            let usage: Shader.UsageType
            let preparedImages: [Result<RBTexture.Owner, any Error>]
            var customFill: RBFill.Custom? = nil
            var preparedFunction: RBFunction? = nil

            var resolvedClosure: RBCustomShader.Closure { customFill?.closure ?? closure }
        }

        struct Geometry {
            let boundingRect: CGRect
            let vertices: [_Vertex]
            var drawingContext: RBShader.DrawingContext? = nil
            var primitiveCoverage: [SIMD4<Float>]? = nil
            var rasterViewport: CGRect? = nil
            var primitiveIndexDraws: [(region: RBBufferRegion, count: Int)]? = nil
            var pathGlobals: Data? = nil
            var primitiveSource: (coverage: RBCoverage.Primitive, transform: CGAffineTransform)? = nil
        }

        let target: Target
        let deviceResources: RenderDeviceResources
        let uploadBufferArena: RenderUploadBufferArena
        let paint: Paint
        let geometry: Geometry
        var taskAlpha: Float16 = 1
        var taskMasked: Bool = false
        var effectBlend: RBBlendFunction? = nil
        var accumulatorCoverage: RBShader.AccumulatorCoverageState? = nil
        var taskStencil: RBStencilState = .none
        let sourceTexture: Texture?
        var sourceResource: RBTexture? = nil
        let stencil: _Stencil
        let blendState: BlendState
        var fragmentOutputOffset: CGPoint? = nil
        var paintBlend: UInt32? = nil
        var preparedState: SIMD2<UInt32>? = nil
    }

    func recordCustomShader(_ request: CustomShaderRequest) -> RenderBackend.CustomShaderResult {
        let taskPass = request.target.taskPass
        return device.withQueueContext {
            // Collection must not retire borrowed Functions between argument
            // preparation/registration and their consuming command dispatch.
            let draw = makeCustomShaderDraw(request)
            defer {
                if draw.resetsCustom, let taskPass {
                    if request.geometry.primitiveSource != nil { taskPass.bufferBindings[1] = .init() }
                    request.paint.customFill!.resetCustom(in: taskPass)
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
            withExtendedLifetime(request.paint.resolvedClosure) { encode(queue, depthEnabled: false) }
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

    // Copy the receiving values before preparation changes any bindings.
    // Neither the task pass nor the recording request can escape to the queue.
    private struct CustomShaderPass {
        let colorOutput: Int
        let effectFlags: UInt8
        let outputState: UInt32
        let depth: Float
        let depthState: RBDepthState?
        let scissor: SIMD4<UInt32>?
        let commandScissor: SIMD4<UInt32>?
        let viewport: CGRect?
        let read: UInt8?
        let write: UInt8
        let flags: UInt8

        init(_ request: CustomShaderRequest) {
            let taskPass = request.target.taskPass
            let taskMasked = request.taskMasked
            let effectBlend = request.effectBlend
            let colorOutput = effectBlend?.clipMode != nil ? 1 : taskPass?.outputAttachment ?? 0
            effectFlags = effectBlend == nil ? 0 : 1 | (taskMasked ? 2 : 0) |
                (colorOutput == 1 || taskPass?.usesScalarColor == true ? 4 : 0) | (effectBlend?.clipMode == 1 ? 8 : 0)
            let colorAttachment: UInt8 = colorOutput == 1 ? 1 : colorOutput == 2 ? 4 : 2
            outputState = colorOutput == 2 ? 0x8000 : 0
            depth = taskPass?.depth ?? 0
            let taskDepthState: RBDepthState? = taskPass.map {
                if colorOutput == 1 { return $0.clipDepthState }
                return $0.depthFormat.isDepthFormat ? .read : .none
            }
            let effectRead: UInt8? = effectBlend.map { blend in
                if colorOutput == 1 { return (blend.clipFirst == true ? 0 : 0x10) | (taskDepthState == RBDepthState.none ? 0 : 0x20) }
                return colorAttachment | (taskMasked ? 0x10 : 0) | (taskDepthState == RBDepthState.none ? 0 : 0x20)
            }
            let effectWrite: UInt8 = colorOutput == 1 ? 0x10 | (taskDepthState == .write ? 0x20 : 0) : colorAttachment
            let taskScissor = taskPass?.scissor
            commandScissor = taskPass?.commandScissor(taskScissor)
            viewport = taskPass?.viewport
            self.colorOutput = colorOutput
            depthState = taskDepthState
            scissor = taskScissor
            if let effectRead {
                read = effectRead
                write = effectWrite
            } else if request.accumulatorCoverage != nil {
                read = (taskMasked ? 0x39 : 0x29) | colorAttachment
                write = 9 | colorAttachment
            } else {
                // Immediate draws depend on the source selected during preparation.
                read = taskPass != nil ? (taskMasked ? 0x30 : 0x20) | colorAttachment : nil
                write = colorAttachment
            }
            flags = (taskDepthState?.rawValue ?? 0) |
                (request.accumulatorCoverage != nil || request.geometry.primitiveSource != nil ? 0x40 : 0)
        }
    }

    private struct CustomShaderPreparation {
        var result = RenderBackend.CustomShaderResult.failed
        var resetsCustom = false
        var unavailable: (functionID: UInt32, textureIDs: [UInt32])?
        var command: (state: SIMD2<UInt32>,
                      buffers: [RBRenderQueue.Operation.BufferOperand],
                      textures: [RBRenderQueue.Operation.TextureOperand])?
    }

    func makeCustomShaderDraw(_ request: CustomShaderRequest) -> CustomShaderDraw {
        let renderPass: RenderCommandPass?
        switch request.target {
        case .immediate(let pass): renderPass = pass
        case .task: renderPass = nil
        }
        let settings = CustomShaderPass(request)
        var preparation = CustomShaderPreparation()
        let prepared = device.withQueueContext {
            prepareCustomShader(request, settings: settings, renderPass: renderPass,
                                preparation: &preparation)
        }
        let preparedCommand = preparation.command
        var result = preparation.result
        var operations: [RBRenderQueue.Operation] = []
        func draw() -> CustomShaderDraw {
            .init(state: preparedCommand?.state, operations: operations,
                  resetsCustom: preparation.resetsCustom, resultValue: { result })
        }
        guard prepared != nil || preparation.unavailable != nil else { return draw() }

        let functionName = request.paint.resolvedClosure.function.name
        let deviceResources = request.deviceResources
        let taskMasked = request.taskMasked
        let taskStencil = request.taskStencil
        let accumulatorCoverage = request.accumulatorCoverage
        let paintBlend = request.paintBlend
        let blendState = request.blendState
        let stencil = request.stencil
        let usage = request.paint.usage
        let dithersColor = request.paint.dithersColor
        let primitiveSource = request.geometry.primitiveSource
        let primitiveCoverage = request.geometry.primitiveCoverage
        let boundingRect = request.geometry.boundingRect
        let rasterViewport = request.geometry.rasterViewport
        let hasTaskPass = renderPass == nil
        let vertexCount = request.geometry.vertices.count
        let indexDraws = (request.geometry.primitiveIndexDraws ?? []).map {
            (identifier: self.bufferID($0.region.resource), offset: $0.region.offset, count: $0.count)
        }
        let sourceTexture = request.sourceResource == nil ? request.sourceTexture : nil
        let readsTexture = (preparation.unavailable == nil ? sourceTexture : request.sourceTexture) != nil
        let read = settings.read ?? (readsTexture ? 1 : 0)

        // Both paths perform lookup on the encoder queue, at the original draw
        // position. Capture the frame stamps without retaining the recording frame.
        let frameID = self.frameID
        let age = self.age
        let kind = primitiveCoverage.map { $0[1].x }
        let rasterInputs = prepared?.rasterInputs ?? []
        func pipeline(for id: UInt32, in state: RBRenderQueue.EncoderState, pass: RenderCommandPass)
            throws -> (function: RBFunction.Backend, state: RenderPipelineState) {
            let function = state.function(at: id)!
            do {
                return try state.device.renderPipelineState(
                    function: function, frameID: frameID, age: age,
                    deviceResources: deviceResources, renderPass: pass, blendState: blendState,
                    dithersColor: dithersColor, primitiveKind: kind.map { UInt32($0) },
                    paintBlend: paintBlend, taskMasked: hasTaskPass ? taskMasked : nil,
                    accumulatorCoverage: accumulatorCoverage, colorOutput: settings.colorOutput,
                    effectFlags: settings.effectFlags, rasterInputs: rasterInputs)
            } catch {
                switch error as? ShaderLibrary.BackendError {
                case .functionNotFound?, .argumentTypeMismatch?, .argumentCountMismatch?:
                    break // Deferred loading owns source diagnostic delivery.
                default:
                    Log.error("Custom shader '\(functionName)' failed to load: \(error.localizedDescription)")
                }
                // A missing function produces a transparent paint. A device
                // allocation failure cannot supply even that input.
                if case .pipelineCreationFailed? = error as? ShaderLibrary.BackendError {
                    result = .failed
                } else {
                    result = .unavailable
                }
                throw RBRenderQueue.EncodingFailure.unavailablePipeline
            }
        }

        if let unavailable = preparation.unavailable {
            let unavailableFunctionID = unavailable.functionID
            // No compatible GPU argument layout exists for this plan. The deferred
            // pipeline lookup still owns this command's failure boundary.
            operations.append(.init(bounds: boundingRect, state: preparedCommand?.state ?? SIMD2(0, unavailableFunctionID | settings.outputState),
                scissor: settings.commandScissor, indexBufferID: indexDraws.first?.identifier ?? 0, buffers: preparedCommand?.buffers ?? [],
                read: read, write: settings.write, flags: settings.flags, stencil: taskStencil,
                textures: preparedCommand?.textures ?? unavailable.textureIDs.map { .init(identifier: $0, state: 0) },
                encode: { state in
                    guard let receivingPass = hasTaskPass ? state.renderPass : renderPass else {
                        preconditionFailure("A Custom draw requires its active render encoder.")
                    }
                    _ = try pipeline(for: unavailableFunctionID, in: state, pass: receivingPass)
                    preconditionFailure("An unavailable Custom entry unexpectedly acquired a GPU interface.")
                }))
            return draw()
        }
        guard let prepared else { preconditionFailure("A Custom command requires its prepared operands.") }
        let buffers = preparedCommand?.buffers ?? prepared.commandBuffers
        let textures = preparedCommand?.textures ?? prepared.commandTextures
        operations.reserveCapacity(max(indexDraws.count, 1))
        // Encoder-only state belongs to this fill and is discarded after all
        // its commands. It never becomes a Device-wide binding cache.
        var encoding: CustomShaderEncoding?
        var attempted = false
        for draw in 0..<max(indexDraws.count, 1) {
            let indexDraw = indexDraws.isEmpty ? nil : indexDraws[draw]
            var commandState = preparedCommand?.state ?? SIMD2(0, prepared.functionID | settings.outputState)
            if primitiveSource != nil && draw != 0 {
                commandState.x = (commandState.x & ~UInt32(15 << 6)) | (1 << 6)
            }
            operations.append(.init(bounds: boundingRect, state: commandState, scissor: settings.commandScissor,
                indexBufferID: indexDraw?.identifier ?? 0, buffers: buffers,
                read: read, write: settings.write, flags: settings.flags, stencil: taskStencil,
                textures: textures, encode: { state in
                    guard let receivingPass = hasTaskPass ? state.renderPass : renderPass else {
                        preconditionFailure("A Custom draw requires its active render encoder.")
                    }
                    if !attempted {
                        attempted = true
                        do {
                            let pipeline = try pipeline(for: prepared.functionID, in: state, pass: receivingPass)
                            encoding = try Self.customShaderEncoding(pipeline: pipeline, prepared: prepared,
                                state: state, sourceTexture: prepared.sourceTextureID.map { state.texture(at: $0)!.gpuTexture } ?? sourceTexture, usage: usage, stencil: stencil,
                                deviceResources: deviceResources, taskDepth: settings.depthState, taskStencil: taskStencil)
                        } catch let error as RBRenderQueue.EncodingFailure {
                            throw error
                        } catch {
                            Log.error("Custom shader '\(functionName)' failed: \(error.localizedDescription)")
                            result = .failed
                            throw RBRenderQueue.EncodingFailure.unavailablePipeline
                        }
                    }
                    guard let encoding else { return }
                    encoding.draw(prepared, in: receivingPass, state: state, settings: settings,
                                  rasterViewport: rasterViewport, vertexCount: vertexCount,
                                  indexDraw: indexDraw)
                    result = .encoded
                }))
        }
        return draw()
    }

    private func prepareCustomShader(
        _ request: CustomShaderRequest, settings: CustomShaderPass,
        renderPass: RenderCommandPass?, preparation: inout CustomShaderPreparation
    ) -> PreparedCustomShader? {
        let closure = request.paint.resolvedClosure
        let customFill = request.paint.customFill
        let taskPass = request.target.taskPass
        let uploadBufferArena = request.uploadBufferArena
        let primitiveSource = request.geometry.primitiveSource
        let primitiveCoverage = request.geometry.primitiveCoverage
        let accumulatorCoverage = request.accumulatorCoverage

        // Prepare every image before lookup, but report resource failures
        // when consuming the marshalled arguments. They must not change
        // first-Info admission or mask a function/argument rejection.
        let images = request.paint.preparedImages
        let sources = closure.arguments.compactMap(\.image)
        precondition(images.count == sources.count,
                     "Custom images must be prepared before their consuming pass.")
        let function: RBFunction
        do {
            function = try request.paint.preparedFunction ?? closure.function.function(in: self, closure: closure, usage: request.paint.usage)
        } catch {
            Log.error("Custom shader '\(closure.function.name)' is unavailable: \(error.localizedDescription)")
            preparation.result = .unavailable
            return nil
        }
        let pathGlobals = request.geometry.pathGlobals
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
            bytes.append(withUnsafeBytes(of: request.taskAlpha) { Data($0) })
            bytes.append(Data(count: 2))
            header = bytes
        }
        guard validateCustomArguments(closure, function: function) else {
            preparation.result = .rejectedArguments
            return nil
        }
        var resolvedImages: [RBTexture]?
        func consumeImages() throws -> [RBTexture] {
            if let resolvedImages { return resolvedImages }
            let textures = try zip(images, sources).map {
                try textureForCustomImage($0.0, source: $0.1)
            }
            resolvedImages = textures
            return textures
        }
        var storage: RBCustomShader.Closure.ArgumentStorage?
        if let globals, let taskPass, let customFill, let header {
            preparation.resetsCustom = true
            do {
                let destination = globals.resource.contents.advanced(by: globals.offset)
                header.withUnsafeBytes { destination.copyMemory(from: $0.baseAddress!, byteCount: header.count) }
                storage = try customFill.setCustom(function: function,
                    arguments: RBBufferRegion(resource: globals.resource, offset: globals.offset + header.count, size: globals.size - header.count),
                    in: taskPass, images: { try consumeImages() }, arena: uploadBufferArena)
                taskPass.bufferBindings[0] = .init(identifier: self.bufferID(globals.resource), offset: globals.offset, length: globals.size)
                var state = request.preparedState ?? SIMD2<UInt32>(22 | (UInt32(accumulatorCoverage!.rawValue) << 6), 0)
                if let source = primitiveSource, var kind = primitiveKind {
                    source.coverage.setCoverageState(&kind)
                    state.x = 8 | (kind << 6)
                }
                if request.preparedState == nil || primitiveSource != nil {
                    customFill.setFillState(&state, function: function, in: taskPass)
                }
                if request.preparedState == nil {
                    state.y |= ((request.paintBlend ?? 2) << 16) | (request.taskMasked ? 1 << 14 : 0) | settings.outputState
                }
                preparation.command = (state, taskPass.commandBuffers, taskPass.commandTextures)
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
                    let textureIDs = try consumeImages().map { self.textureID($0) }
                    preparation.unavailable = (functionID(function), textureIDs)
                } catch {
                    Log.error("Custom shader '\(closure.function.name)' failed: \(error.localizedDescription)")
                    return nil
                }
            default:
                Log.error("Custom shader '\(closure.function.name)' failed to load: \(error.localizedDescription)")
            }
            preparation.result = .unavailable
            return nil
        }
        do {
            return try uploadCustomShader(request, settings: settings, renderPass: renderPass,
                function: function, interface: interface, storage: storage,
                consumeImages: consumeImages)
        } catch {
            Log.error("Custom shader '\(closure.function.name)' failed: \(error.localizedDescription)")
            return nil
        }
    }

    private func validateCustomArguments(
        _ closure: RBCustomShader.Closure, function: RBFunction
    ) -> Bool {
        do {
            try function.info.prepareArguments(closure.arguments)
            return true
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
            return false
        }
    }

    private func uploadCustomShader(
        _ request: CustomShaderRequest, settings: CustomShaderPass,
        renderPass: RenderCommandPass?, function: RBFunction,
        interface: (shader: VVD.SPIRVModule, info: RBFunction.Info),
        storage: RBCustomShader.Closure.ArgumentStorage?,
        consumeImages: () throws -> [RBTexture]
    ) throws -> PreparedCustomShader {
        let closure = request.paint.resolvedClosure
        let uploadBufferArena = request.uploadBufferArena
        let taskPass = request.target.taskPass
        let vertices = request.geometry.vertices
        let drawingContext = request.geometry.drawingContext
        let primitiveCoverage = request.geometry.primitiveCoverage
        let arguments = try closure.marshalArguments(for: interface.shader,
            boundingRect: request.paint.customFill?.bounds.cgRect ?? request.geometry.boundingRect,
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
        if taskPass?.depthFormat.isDepthFormat == true {
            let positioned = vertices.map { vertex in
                _ProjectiveVertex(position: (vertex.position.0, vertex.position.1, settings.depth * 0x1p-32, 1),
                    texcoord: vertex.texcoord, color: vertex.color)
            }
            vertex = try positioned.withUnsafeBytes { try customBuffer($0, arena: uploadBufferArena, alignment: 16) }
        } else {
            vertex = try vertices.withUnsafeBytes { try customBuffer($0, arena: uploadBufferArena, alignment: 16) }
        }
        let opacity: CustomBufferOperand?
        if taskPass != nil {
            let value = Float(request.taskAlpha)
            opacity = try withUnsafeBytes(of: value) { try customBuffer($0, arena: uploadBufferArena) }
        } else {
            opacity = nil
        }
        let geometry: (binding: Int, buffer: CustomBufferOperand)?
        let entry = try ShaderLibrary.Storage.entryPoint(named: function.info.name, in: interface.shader)
        let usesPosition = entry.inputAttributes.contains {
            let attribute = interface.shader.inputAttributes[$0]
            return attribute.location == 2 && attribute.type == .float2
        }
        if var primitiveCoverage {
            if !request.taskMasked, primitiveCoverage.count == 3, primitiveCoverage[1].x == 3 {
                // An unprepared capsule uses its varying. Supply a valid
                // row zero for the shader's unconditional buffer read.
                primitiveCoverage.append(.zero)
                primitiveCoverage.append(.zero)
            }
            geometry = (1, try primitiveCoverage.withUnsafeBytes { try customBuffer($0, arena: uploadBufferArena) })
        } else if usesPosition {
            guard let drawingContext, drawingContext.vectors.count == 8 else {
                throw ShaderLibrary.BackendError.invalidDrawingContext
            }
            let position = drawingContext.vectors.prefix(3)
            geometry = (0, try position.withUnsafeBytes { try customBuffer($0, arena: uploadBufferArena) })
        } else {
            geometry = nil
        }
        // The fragment may consume the paint position, a hard
        // stroke distance, or both. Keep their coordinates separate.
        var inputs: RBCustomPlaneDraw.Inputs = []
        if usesPosition, function.supportsPositionCenters(shader: interface.shader) {
            inputs.insert(.position)
        }
        if let coverage = primitiveCoverage, coverage[1].x == 2,
           coverage[1].y == 1, coverage[1].z > 0 {
            inputs.insert(.coverage)
        }
        var centers: CustomBufferOperand?
        var rasterInputs: RBCustomPlaneDraw.Inputs = []
        if let viewport = request.geometry.rasterViewport ?? settings.viewport ?? renderPass?.viewport,
           let sampled = RBCustomPlaneDraw.centers(
               vertices: vertices, viewport: viewport,
               transform: drawingContext?.vectors ?? [],
               usesVertexPaint: primitiveCoverage != nil || taskPass?.depthFormat.isDepthFormat == true,
               inputs: inputs) {
            rasterInputs = sampled.inputs
            centers = try sampled.words.withUnsafeBytes { try customBuffer($0, arena: uploadBufferArena) }
        }
        let outputOrigin: CustomBufferOperand?
        if request.paint.dithersColor {
            let origin = request.fragmentOutputOffset ?? .zero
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
            centers: centers, rasterInputs: rasterInputs,
            outputOrigin: outputOrigin, opacity: opacity, imageTextureIDs: imageTextureIDs,
            sourceTextureID: request.sourceResource.map { self.textureID($0) })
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
    ) throws -> CustomShaderEncoding {
        let device = pipeline.function.function.device
        var bindings = try pipeline.function.makeBindingSets(sourceTexture: sourceTexture,
            imageTextures: prepared.imageTextureIDs.map { state.texture(at: $0)!.gpuTexture },
            argumentBuffers: prepared.argumentBuffers.mapValues { ($0.region(in: state), $0.length) },
            usage: usage, device: device, sampler: deviceResources.defaultSampler)
        if prepared.geometry != nil || prepared.opacity != nil {
            let operands = [prepared.geometry.map { ($0.binding, $0.buffer) },
                            prepared.opacity.map { (3, $0) },
                            prepared.centers.map { (5, $0) }].compactMap { $0 }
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
        let depth = taskDepth.map {
            deviceResources.depthStencilState(depth: $0, stencil: taskStencil)
        } ?? deviceResources.depthStencilState(stencil)
        guard let depth else { throw RBRenderQueue.EncodingFailure.unavailablePipeline }
        return CustomShaderEncoding(pipeline: pipeline.state, depth: depth, bindings: bindings)
    }
}
