//
//  File: RBRenderPass+Gradient.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

extension RBRenderPass {
    func makePathGradientOperation(bounds plane: CGRect, globals: RBShader.GradientGlobals, state: SIMD2<UInt32>,
                                   stencil: RBStencilState, masked: Bool, blend: RBBlendFunction,
                                   params: RBRenderParams) -> RBRenderQueue.Operation? {
        let sx = 2 / Float(viewport.width), sy = -2 / Float(viewport.height)
        let x = Float(plane.minX - viewport.minX), y = Float(plane.minY - viewport.minY)
        let planeGlobals: [Float] = [Float(plane.width) * sx, -0.0, 0, Float(plane.height) * sy,
            Float(-1).addingProduct(x, sx), Float(1).addingProduct(y, sy), self.depth, 0, 0]
        var bytes = planeGlobals.withUnsafeBytes { Data($0) }
        bytes.append(globals.data)
        let extended = masked || blend != .normal
        let factors = blend == .normal ? colorBlend : blend.colorBlendState(partialCoverage: true)
        let blending = SIMD2<UInt32>(blend.function, (masked ? 1 : 0) | (factors == nil ? 4 : 0))
        guard let region = bytes.withUnsafeBytes({ params.uploadBufferArena.copy($0, alignment: 4) }),
              let pipeline = params.deviceResources.renderState(frame: frame, shader: extended ? .pathBlendGradientTask : .pathGradientTask,
                colorFormat: colorFormat, depthFormat: depthFormat,
                blendState: factors ?? .opaque, sampleCount: 1, hasPassAttachments: true,
                coverageFormat: coverageFormat,
                layerFormat: layerFormat, colorOutput: outputAttachment),
              let depth = params.deviceResources.depthStencilState(
                depth: depthFormat.isDepthFormat ? .read : .none, stencil: stencil),
              let scissor else { return nil }
        let identifier = frame.bufferID(region.resource)
        let offset = region.offset, length = region.size
        bufferBindings[0] = .init(identifier: identifier, offset: offset, length: length)
        let stops = bufferBindings[3]
        let index = device.indexRegions[2]
        let indexID = frame.bufferID(index.resource), indexOffset = index.offset
        let buffers = commandBuffers, textures = commandTextures
        let attachments: UInt8 = (outputAttachment == 2 ? 4 : 2) | 8 | (stencil == .none ? 0 : 1)
        let resources = params.deviceResources
        let logicalState = state.x
        return RBRenderQueue.Operation(bounds: plane,
            state: state,
            scissor: commandScissor(scissor), indexBufferID: indexID,
            buffers: buffers, read: attachments | (masked ? 0x10 : 0), write: attachments, flags: 0x40,
            stencil: stencil, stencilReference: 0, textures: textures, encode: { state in
                guard let encoder = state.renderPass?.encoder else {
                    preconditionFailure("A gradient paint requires its active pass.")
                }
                let globals = state.buffer(at: identifier)!
                // Inline palettes do not have a logical stop operand. The
                // dynamic portable shader still requires a valid descriptor;
                // its inline branch never reads that binding.
                let stopBuffer = state.buffer(at: stops.identifier == 0 ? identifier : stops.identifier)!
                let layout = ShaderBindingSetLayout(bindings: [
                    ShaderBinding(binding: 0, type: .storageBuffer, arrayLength: 1),
                    ShaderBinding(binding: 1, type: .storageBuffer, arrayLength: 1)
                ])
                guard let bindings = globals.buffer.device.makeShaderBindingSet(layout: layout) else {
                    throw RBRenderQueue.EncodingFailure.unavailablePipeline
                }
                bindings.setBuffer(stopBuffer.buffer, offset: stops.identifier == 0 ? offset : Int(stops.offset),
                    length: stops.identifier == 0 ? length : Int(stops.length), binding: 0)
                bindings.setBuffer(resources.gradientNoiseBuffer, offset: 0, length: 4096, binding: 1)
                encoder.setRenderPipelineState(pipeline)
                encoder.setDepthStencilState(depth)
                encoder.setStencilReferenceValue(0)
                encoder.setCullMode(.none)
                encoder.setFrontFacing(.clockwise)
                encoder.setScissorRect(ScissorRect(x: Int(scissor.x), y: Int(scissor.y),
                    width: Int(scissor.z), height: Int(scissor.w)))
                encoder.setResource(bindings, index: 0)
                encoder.pushConstant(stages: [.vertex, .fragment], offset: 0,
                    data: UnsafeRawBufferPointer(start: globals.contents.advanced(by: offset), count: length))
                withUnsafeBytes(of: logicalState) {
                    encoder.pushConstant(stages: [.vertex, .fragment], offset: 92, data: $0)
                }
                if extended {
                    withUnsafeBytes(of: blending) {
                        encoder.pushConstant(stages: .fragment, offset: 96, data: $0)
                    }
                }
                encoder.drawIndexed(indexCount: 4, indexType: .uint16,
                    indexBuffer: state.buffer(at: indexID)!.buffer, indexBufferOffset: indexOffset,
                    instanceCount: 1, baseVertex: 0, baseInstance: 0)
            })
    }

    func renderPrimitive(_ coverage: RBCoverage.Primitive, gradient: RBFill.Gradient,
                         transform: CGAffineTransform, alpha: Float, masked: Bool = false,
                         blend: RBBlendFunction = .normal, params: RBRenderParams) -> Bool {
        var primitive = RBShader.PrimitiveGlobals()
        guard let lowered = coverage.setGlobals(&primitive, transform: transform, in: self) else { return false }
        if lowered.drawBounds.isEmpty { return true }
        defer {
            bufferBindings[1] = .init()
            bufferBindings[3] = .init()
        }
        let opaque = alpha == 1 && gradient.isOpaque
        var prepared = RBShader.GradientGlobals()
        guard gradient.setGradient(&prepared, transform: RBAffineTransform(transform),
                                   alpha: alpha, in: self, params: params) else { return false }
        let coordinateWords: [UInt32]?
#if os(Windows) || os(Linux) || os(Android)
        if case .conic = gradient.geometry, lowered.mode == 1, lowered.strokeRadius == 0,
           lowered.extraIndices.isEmpty {
            coordinateWords = RBGradientRaster.conicCoordinates(primitive: primitive,
                                                                gradient: prepared, in: viewport)
        } else {
            coordinateWords = nil
        }
#else
        coordinateWords = nil
#endif
        // The conic-only transport flag occupies the spare parameter word.
        if coordinateWords != nil { prepared.geometry[8] = 1 }
        var bytes = primitive.data
        bytes.append(prepared.data)
        guard let region = bytes.withUnsafeBytes({ params.uploadBufferArena.copy($0, alignment: 4) }),
              let scissor else { return false }
        let identifier = frame.bufferID(region.resource), offset = region.offset, length = region.size
        // Register the command operands before allocating the coordinate transport.
        let meshes = device.primitiveIndexDraws(hasInnerMesh: !lowered.extraIndices.isEmpty).map {
            (indexID: frame.bufferID($0.region.resource), indexOffset: $0.region.offset, count: $0.count)
        }
        let rasterCoordinates: RBBufferRegion?
        if let coordinateWords {
            guard let raster = coordinateWords.withUnsafeBytes({
                params.uploadBufferArena.copyTransport($0, alignment: 256)
            }) else { return false }
            rasterCoordinates = raster
        } else {
            rasterCoordinates = nil
        }
        bufferBindings[0] = .init(identifier: identifier, offset: offset, length: length)
        var coverageState = lowered.kind
        coverage.setCoverageState(&coverageState)
        var logicalState = 6 | coverageState << 6
        gradient.setFillState(&logicalState, alpha: alpha)
        let bounds = CGRect(x: Int(lowered.drawBounds.origin.x), y: Int(lowered.drawBounds.origin.y),
                            width: Int(lowered.drawBounds.size.x), height: Int(lowered.drawBounds.size.y))
        let stops = bufferBindings[3]
        let buffers = commandBuffers, textures = commandTextures
        let resources = params.deviceResources
        let semanticViewport = self.viewport
        let rasterViewport: CGRect?
        // Use the same framebuffer grid across both strips of a repeating
        // axial gradient. Keep their paint and coverage varyings unsnapped.
        if !lowered.extraIndices.isEmpty, case .axial = gradient.geometry,
           gradient.options.intersection([.repeat, .mirror]) == .repeat {
            rasterViewport = RBPrimitiveRaster.viewport(in: semanticViewport)
        } else {
            rasterViewport = RBPrimitiveRaster.viewport(for: lowered, in: semanticViewport)
        }
        let rasterSize = rasterViewport.map { SIMD2(Float($0.width), Float($0.height)) } ?? .zero
        let viewport = SIMD4(Float(self.viewport.minX), Float(self.viewport.minY),
                             Float(self.viewport.width), Float(self.viewport.height))
        let read: UInt8 = outputAttachment == 2 ? 4 : 2
        let depthRole: RBDepthState = depthFormat.isDepthFormat ? .read : .none
        for (index, mesh) in meshes.enumerated() {
            let isOpaque = opaque && (index != 0 || lowered.kind == 1)
            if index != 0 { logicalState = (logicalState & ~UInt32(15 << 6)) | 1 << 6 }
            let partialCoverage = masked || index == 0 && lowered.mode != 1 && lowered.kind != 1
            let factors = blend == .normal ? (isOpaque && !masked ? BlendState.opaque : colorBlend) :
                blend.colorBlendState(partialCoverage: partialCoverage)
            let shader: _Shader = factors == nil ? .primitiveBlendGradientTask : .primitiveGradientTask
            guard let pipeline = resources.renderState(frame: frame, shader: shader,
                colorFormat: colorFormat, depthFormat: depthFormat, blendState: factors ?? .opaque,
                sampleCount: 1, hasPassAttachments: true,
                coverageFormat: coverageFormat,
                layerFormat: layerFormat,
                colorOutput: outputAttachment),
                let depth = resources.depthStencilState(depth: depthRole, stencil: .none) else { return false }
            let (indexID, indexOffset, _) = mesh
            let count = mesh.count, stateWord = logicalState
            let functionBits = blend == .normal ? blendStateBits(opaque: isOpaque) :
                (blend == .plusLighter ? 11 : blend.function) << 16
            let blendWord = functionBits | (masked ? 16384 : 0)
            let commandRead = read | (depthRole == .read ? 0x20 : 0) | (masked ? 0x10 : 0)
            draw(.init(bounds: bounds,
                state: SIMD2(stateWord, blendWord),
                scissor: commandScissor(scissor), indexBufferID: indexID, buffers: buffers,
                read: commandRead, write: read,
                flags: 0x40 | depthRole.rawValue, textures: textures, encode: { state in
                    guard let encoder = state.renderPass?.encoder else {
                        preconditionFailure("A Primitive paint requires its active pass.")
                    }
                    let globals = state.buffer(at: identifier)!
                    let stopBuffer = state.buffer(at: stops.identifier == 0 ? identifier : stops.identifier)!
                    let layout = ShaderBindingSetLayout(bindings: [
                        ShaderBinding(binding: 0, type: .storageBuffer, arrayLength: 1),
                        ShaderBinding(binding: 1, type: .storageBuffer, arrayLength: 1),
                        ShaderBinding(binding: 2, type: .storageBuffer, arrayLength: 1)])
                    guard let bindings = globals.buffer.device.makeShaderBindingSet(layout: layout) else {
                        throw RBRenderQueue.EncodingFailure.unavailablePipeline
                    }
                    // Inline palettes do not read their placeholder descriptor.
                    bindings.setBuffer(stopBuffer.buffer, offset: stops.identifier == 0 ? offset : Int(stops.offset),
                        length: stops.identifier == 0 ? length : Int(stops.length), binding: 0)
                    bindings.setBuffer(resources.gradientNoiseBuffer, offset: 0, length: 4096, binding: 1)
                    if let rasterCoordinates {
                        bindings.setBuffer(rasterCoordinates.buffer, offset: rasterCoordinates.offset,
                                           length: rasterCoordinates.size, binding: 2)
                    } else {
                        // Supply a valid descriptor while the raster input is inactive.
                        bindings.setBuffer(resources.gradientNoiseBuffer, offset: 0, length: 4096, binding: 2)
                    }
                    if let rasterViewport { RBPrimitiveRaster.setViewport(rasterViewport, on: encoder) }
                    defer { if rasterViewport != nil { RBPrimitiveRaster.setViewport(semanticViewport, on: encoder) } }
                    encoder.setRenderPipelineState(pipeline)
                    encoder.setDepthStencilState(depth)
                    encoder.setCullMode(.none)
                    encoder.setFrontFacing(.clockwise)
                    encoder.setScissorRect(ScissorRect(x: Int(scissor.x), y: Int(scissor.y),
                        width: Int(scissor.z), height: Int(scissor.w)))
                    encoder.setResource(bindings, index: 0)
                    encoder.pushConstant(stages: [.vertex, .fragment], offset: 0,
                        data: UnsafeRawBufferPointer(start: globals.contents.advanced(by: offset), count: length))
                    withUnsafeBytes(of: SIMD2(stateWord, blendWord)) {
                        encoder.pushConstant(stages: [.vertex, .fragment], offset: 140, data: $0)
                    }
                    withUnsafeBytes(of: viewport) {
                        encoder.pushConstant(stages: [.vertex, .fragment], offset: 148, data: $0)
                    }
                    withUnsafeBytes(of: rasterSize) {
                        encoder.pushConstant(stages: [.vertex, .fragment], offset: 164, data: $0)
                    }
                    encoder.drawIndexed(indexCount: count, indexType: .uint16,
                        indexBuffer: state.buffer(at: indexID)!.buffer, indexBufferOffset: indexOffset,
                        instanceCount: 1, baseVertex: 0, baseInstance: 0)
                }))
        }
        return true
    }
}

extension RBDisplayList.GenericItem1 where Coverage == RBCoverage.Primitive, Fill == RBFill.Gradient {
    func canRenderGradient(options: RBDisplayList.RenderingOptions) -> Bool {
        guard style == nil,
              blendMode == .normal || RBBlendFunction(blendMode: blendMode) != nil &&
                (options.receiverClip == nil || options.receiverClip!.isRectangular),
              (1...8).contains(coverage.kind), coverage.flags == 0, coverage.mode <= 1,
              coverage.blurDistance == 0, coverage.strokeWidth.isFinite, coverage.strokeWidth >= 0,
              alpha.isFinite, (0...1).contains(alpha), fill.colorSpace == .sRGB,
              fill.canPrepareGeometry, options.viewport.origin == .zero else { return false }
        let pixels = transform.concatenating(options.transform).concatenating(options.pixels)
        guard RBDisplayList.Style.isFiniteInvertible(pixels),
              fill.transform.map({ RBDisplayList.Style.isFiniteInvertible($0.pointee.cgAffineTransform) }) ?? true
        else { return false }
        if coverage.kind == 1 {
            return coverage.strokeWidth == 0 && canRenderClips(options: options, allowsPath: true)
        }
        guard canRenderClips(options: options) else { return false }
        return coverage.lowering(pixelTransform: CGAffineTransform(scaleX: CGFloat(coverage.aspect), y: 1)
            .concatenating(pixels), clipBounds: options.viewport) != nil
    }

    func renderGradient(_ state: RBDisplayList.RenderState, in pass: RBRenderPass,
                        offset: SIMD2<Int32>, masked: Bool, blend: RBBlendFunction) -> Bool {
        precondition(blend == .normal || blend.isPublicColorBlend && pass.outputAttachment == 0 &&
                     [.rgba8Unorm, .bgra8Unorm].contains(pass.colorFormat))
        guard let context = state.context, let params = state.params else {
            preconditionFailure("A Primitive item requires its active task and rendering parameters.")
        }
        let options = context.pointee.task.options
        var pixels = transform.concatenating(options.transform).concatenating(options.pixels)
        pixels.tx += CGFloat(offset.x)
        pixels.ty += CGFloat(offset.y)
        return pass.renderPrimitive(coverage, gradient: fill, transform: pixels,
            alpha: Float(alpha * Float16(options.opacity)), masked: masked, blend: blend, params: params)
    }
}
