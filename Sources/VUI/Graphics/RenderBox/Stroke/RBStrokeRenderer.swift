//
//  File: RBStrokeRenderer.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

// The scoped paint receiver prepares bindings and state after geometry has
// finished. Queued draws retain Frame IDs and pipeline objects, not this owner.
private protocol RBStrokeRenderer {
    func prepare(in pass: RBRenderPass, bounds: CGRect,
                 params: RBRenderParams) -> RBStroke.PreparedPaint?
}

extension RBStroke {
    // Backend command transport produced within the scoped paint callback.
    // The common driver publishes it only after preparation returns.
    fileprivate struct PreparedPaint {
        let state: SIMD2<UInt32>
        let operations: [RBRenderQueue.Operation]
    }

    static func render(coverage: RBCoverage.Stroke<RBCoverage.StrokeablePath>,
                       transform: CGAffineTransform, color: RBFill.Color,
                       masked: Bool = false, blend: RBBlendFunction = .normal,
                       in pass: RBRenderPass, params: RBRenderParams) -> Bool {
        withUnsafePointer(to: color) {
            draw(generator: coverage, info: coverage.info, transform: transform,
                 renderer: ColorRenderer(color: $0, masked: masked, blend: blend), in: pass, params: params)
        }
    }

    static func render(coverage: RBCoverage.Stroke<RBCoverage.StrokeablePath>,
                       transform: CGAffineTransform, custom: RBFill.Custom,
                       alpha: Float16, masked: Bool,
                       images: [Result<RBTexture.Owner, any Error>]?,
                       in pass: RBRenderPass, params: RBRenderParams) -> Bool {
        let preparedImages = images ?? pass.device.withQueueContext { custom.closure.prepare(params) }
        let function: RBFunction
        var state = SIMD2<UInt32>(22, 0)
        do {
            function = try pass.device.withQueueContext {
                let function = try custom.function(in: pass)
                custom.setFillState(&state, function: function, in: pass)
                return function
            }
        } catch {
            Log.error("Custom shader '\(custom.closure.function.name)' is unavailable: \(error.localizedDescription)")
            return true
        }
        state.y |= pass.blendStateBits(opaque: false) | (masked ? 1 << 14 : 0)
        defer { custom.resetCustom(in: pass) }
        return withUnsafePointer(to: custom) { paint in
            withUnsafePointer(to: transform) { matrix in
                draw(generator: coverage, info: coverage.info, transform: transform,
                     renderer: CustomRenderer(state: state, transform: matrix, custom: paint,
                         function: function, alpha: alpha, masked: masked, images: preparedImages),
                     in: pass, params: params)
            }
        }
    }

    static func render(coverage: RBCoverage.Stroke<RBCoverage.StrokeablePath>,
                       transform: CGAffineTransform, gradient: RBFill.Gradient,
                       alpha: Float, masked: Bool = false, blend: RBBlendFunction = .normal,
                       in pass: RBRenderPass, params: RBRenderParams) -> Bool {
        var state = UInt32(19)
        gradient.setFillState(&state, alpha: alpha)
        let blendBits = blend == .normal ? pass.blendStateBits(opaque: false) :
            (blend == .plusLighter ? 11 : blend.function) << 16
        let paintState = SIMD2(state, blendBits | (masked ? 16384 : 0))
        let receiving = RBAffineTransform(transform)
        defer { pass.bufferBindings[3] = .init() }
        return withUnsafePointer(to: gradient) { paint in
            withUnsafePointer(to: receiving) { matrix in
                draw(generator: coverage, info: coverage.info, transform: transform,
                     renderer: GradientRenderer(state: paintState, gradient: paint,
                         transform: matrix, alpha: alpha, masked: masked, blend: blend),
                     in: pass, params: params)
            }
        }
    }

    private static func draw(generator: any RBStrokeGenerator, info: RBCoverage.StrokeInfo,
                             transform: CGAffineTransform, renderer: any RBStrokeRenderer,
                             in pass: RBRenderPass, params: RBRenderParams) -> Bool {
        guard let scissor = pass.scissor else { return true }
        let clip = CGRect(x: Int(scissor.x), y: Int(scissor.y),
                          width: Int(scissor.z), height: Int(scissor.w))
        let basis = RBAffineTransform(x: SIMD2(Double(transform.a), Double(transform.b)),
                                     y: SIMD2(Double(transform.c), Double(transform.d)), origin: .zero)
        let lines = RBStrokeLines(lineCap: info.cap, pixelScale: basis.scale(),
                                  transform: basis, miterLimit: info.miterLimit)
        guard generator.generate(to: lines, transform: transform, clip: RBRect(clip)) else { return false }
        let drawBounds = lines.drawBounds
        lines.finishSubpath()
        guard lines.points.count >= 4, !drawBounds.isEmpty else { return true }
        let integerBounds = RBBounds(drawBounds)
        let bounds = CGRect(x: Int(integerBounds.origin.x), y: Int(integerBounds.origin.y),
                            width: Int(integerBounds.size.x), height: Int(integerBounds.size.y))
        let plane = bounds.intersectionBounds(clip)
        guard !plane.isEmpty, !plane.isNull else { return true }
        let cap: UInt32 = info.cap == .butt ? 2 : info.cap == .square ? 1 : 0
        let join: UInt32 = info.join == .miter ? 0 : info.join == .round ? 1 : 2
        let low = 14 | ((cap | (join << 3) | (info.mode == 1 ? 32 : 0)) << 6)
        let high = (UInt32(info.flags) << 16) | (pass.outputAttachment == 2 ? 0x8000 : 0)
        let sx = 2 / Float(pass.viewport.width), sy = -2 / Float(pass.viewport.height)
        let reciprocal = Float(1 / max(abs(Double(transform.a)), abs(Double(transform.b)),
                                      abs(Double(transform.c)), abs(Double(transform.d))))
        let globals: [Float] = [Float(transform.a) * sx, Float(transform.b) * sy,
            Float(transform.c) * sx, Float(transform.d) * sy,
            -1 - Float(pass.viewport.minX) * sx, 1 - Float(pass.viewport.minY) * sy,
            0, 0, pass.depth, 0, reciprocal]
        var constants = globals.withUnsafeBytes { Data($0) }
        // The portable shader receives the selected cap as an explicit operand.
        constants.append(withUnsafeBytes(of: cap) { Data($0) })
        guard let region = lines.points.withUnsafeBytes({ params.uploadBufferArena.copy($0, alignment: 16) }),
              let globalsRegion = constants.withUnsafeBytes({ params.uploadBufferArena.copy($0, alignment: 4) })
        else { return false }
        var stages: [(_Shader, Int, UInt32)] = [
            (info.mode == 1 ? .strokeLinesTask : .strokeLinesTaskSmooth, lines.points.count - 3, low)]
        if lines.hasJoins {
            stages.append((info.mode == 1 ? .strokeJoinsTask : .strokeJoinsTaskSmooth,
                           lines.points.count - 2, (low & ~63) | 15))
        }
        let stencil: RBStencilState = pass.depthFormat.isStencilFormat ? .pathMark : .none
        let depthRole: RBDepthState = pass.depthFormat.isDepthFormat ? .read : .none
        let resources = params.deviceResources
        let pipelines = stages.map {
            resources.renderState(frame: pass.frame, shader: $0.0, colorFormat: pass.colorFormat,
                depthFormat: pass.depthFormat, blendState: .opaque, sampleCount: 1,
                hasPassAttachments: true,
                coverageFormat: pass.coverageFormat,
                layerFormat: pass.layerFormat)
        }
        guard pipelines.allSatisfy({ $0 != nil }),
              let depth = resources.depthStencilState(depth: depthRole, stencil: stencil) else { return false }
        // Coverage and its paint form one transaction in the transient pass.
        if let queue = pass.queue, queue.operations.count >= 1018 { pass.frame.flushPass(pass, final: false) }

        let pointsID = pass.frame.bufferID(region.resource), globalsID = pass.frame.bufferID(globalsRegion.resource)
        let pointOffset = region.offset, pointSize = region.size
        let globalsOffset = globalsRegion.offset, globalsSize = globalsRegion.size
        pass.bufferBindings[0] = .init(identifier: globalsID, offset: globalsOffset, length: globalsSize)
        pass.bufferBindings[1] = .init(identifier: pointsID, offset: pointOffset, length: pointSize)
        let index = pass.device.indexRegions[2]
        let indexID = pass.frame.bufferID(index.resource), indexOffset = index.offset
        for (position, stage) in stages.enumerated() {
            let pipeline = pipelines[position]!
            pass.draw(.init(bounds: bounds, state: SIMD2(stage.2, high),
                scissor: pass.commandScissor(scissor), indexBufferID: indexID,
                buffers: pass.commandBuffers, read: depthRole == .read ? 0x28 : 8, write: stencil == .none ? 8 : 9,
                flags: depthRole.rawValue | 0x40, stencil: stencil,
                stencilReference: stencil == .none ? 0 : 1, encode: { state in
                    guard let encoder = state.renderPass?.encoder,
                          let binding = resources.device.makeShaderBindingSet(layout: ShaderBindingSetLayout(
                            bindings: [ShaderBinding(binding: 0, type: .storageBuffer, arrayLength: 1)]))
                    else { preconditionFailure("A Stroke command requires its pass and point binding.") }
                    let points = state.buffer(at: pointsID)!, globals = state.buffer(at: globalsID)!
                    binding.setBuffer(points.buffer, offset: pointOffset, length: pointSize, binding: 0)
                    encoder.setRenderPipelineState(pipeline)
                    encoder.setDepthStencilState(depth)
                    encoder.setStencilReferenceValue(stencil == .none ? 0 : 1)
                    encoder.setCullMode(.none)
                    encoder.setFrontFacing(.clockwise)
                    encoder.setScissorRect(ScissorRect(x: Int(scissor.x), y: Int(scissor.y),
                        width: Int(scissor.z), height: Int(scissor.w)))
                    encoder.setResource(binding, index: 0)
                    encoder.pushConstant(stages: [.vertex, .fragment], offset: 0,
                        data: UnsafeRawBufferPointer(start: globals.contents.advanced(by: globalsOffset), count: globalsSize))
                    encoder.drawIndexed(indexCount: 4, indexType: .uint16,
                        indexBuffer: state.buffer(at: indexID)!.buffer, indexBufferOffset: indexOffset,
                        instanceCount: stage.1, baseVertex: 0, baseInstance: 0)
                }))
        }
        pass.bufferBindings[1] = .init()
        guard let paint = renderer.prepare(in: pass, bounds: plane, params: params) else { return false }
        if paint.state.x & 63 != 38, !paint.operations.isEmpty {

            for operation in paint.operations { pass.draw(operation) }
        }
        return true
    }

    private struct ColorRenderer: RBStrokeRenderer {
        let color: UnsafePointer<RBFill.Color>
        let masked: Bool
        let blend: RBBlendFunction

        func prepare(in pass: RBRenderPass, bounds plane: CGRect,
                     params: RBRenderParams) -> RBStroke.PreparedPaint? {
            let sx = 2 / Float(pass.viewport.width), sy = -2 / Float(pass.viewport.height)
            let x = Float(plane.minX - pass.viewport.minX), y = Float(plane.minY - pass.viewport.minY)
            let globals: [Float] = [Float(plane.width) * sx, -0.0, 0, Float(plane.height) * sy,
                Float(-1).addingProduct(x, sx), Float(1).addingProduct(y, sy), pass.depth, 0, 0]
            var bytes = globals.withUnsafeBytes { Data($0) }
            let prepared = color.pointee.prepare(in: pass.colorSpace)
            bytes.append(withUnsafeBytes(of: prepared) { Data($0) })
            let extended = masked || blend != .normal
            let factors = blend == .normal ? pass.colorBlend : blend.colorBlendState(partialCoverage: true)
            if extended {
                var function = blend.function
                // Stroke consumes the accumulated coverage directly; it does
                // not interpret the channel as a Path winding count.
                var flags: UInt32 = 8 | (masked ? 1 : 0) | (factors == nil ? 4 : 0)
                withUnsafeBytes(of: &function) { bytes.append(contentsOf: $0) }
                withUnsafeBytes(of: &flags) { bytes.append(contentsOf: $0) }
            }
            guard let region = bytes.withUnsafeBytes({ params.uploadBufferArena.copy($0, alignment: 4) })
            else { return nil }
            let identifier = pass.frame.bufferID(region.resource)
            pass.bufferBindings[0] = .init(identifier: identifier, offset: region.offset, length: region.size)
            let blendBits = blend == .normal ? pass.blendStateBits(opaque: false) :
                (blend == .plusLighter ? 11 : blend.function) << 16
            let paintState = SIMD2<UInt32>(18, blendBits | (masked ? 16384 : 0))
            guard let scissor = pass.scissor else { return nil }
            let paintStencil: RBStencilState = pass.depthFormat.isStencilFormat ? .pathReset : .none
            let resources = params.deviceResources
            let index = pass.device.indexRegions[2]
            let indexID = pass.frame.bufferID(index.resource), indexOffset = index.offset
            guard let pipeline = resources.renderState(frame: pass.frame, shader: extended ? .pathBlendColorTask : .pathColorTask,
                    colorFormat: pass.colorFormat, depthFormat: pass.depthFormat,
                    blendState: factors ?? .opaque, sampleCount: 1, hasPassAttachments: true,
                    coverageFormat: pass.coverageFormat,
                    layerFormat: pass.layerFormat, colorOutput: pass.outputAttachment),
                  let depth = resources.depthStencilState(
                    depth: pass.depthFormat.isDepthFormat ? .read : .none, stencil: paintStencil) else { return nil }
            let binding = pass.bufferBindings[0]
            let offset = binding.offset, length = binding.length
            let buffers = pass.commandBuffers, textures = pass.commandTextures
            let attachments: UInt8 = (pass.outputAttachment == 2 ? 4 : 2) | 8 | (paintStencil == .none ? 0 : 1)
            let operation = RBRenderQueue.Operation(bounds: plane,
                state: paintState,
                scissor: pass.commandScissor(scissor), indexBufferID: indexID,
                buffers: buffers, read: attachments | (masked ? 0x10 : 0), write: attachments,
                flags: 0x40, stencil: paintStencil, stencilReference: 0, textures: textures,
                encode: { state in
                    guard let encoder = state.renderPass?.encoder else {
                        preconditionFailure("A Stroke paint requires its active pass.")
                    }
                    let globals = state.buffer(at: identifier)!
                    encoder.setRenderPipelineState(pipeline)
                    encoder.setDepthStencilState(depth)
                    encoder.setStencilReferenceValue(0)
                    encoder.setCullMode(.none)
                    encoder.setFrontFacing(.clockwise)
                    encoder.setScissorRect(ScissorRect(x: Int(scissor.x), y: Int(scissor.y),
                        width: Int(scissor.z), height: Int(scissor.w)))
                    encoder.pushConstant(stages: [.vertex, .fragment], offset: 0,
                        data: UnsafeRawBufferPointer(start: globals.contents.advanced(by: offset), count: length))
                    encoder.drawIndexed(indexCount: 4, indexType: .uint16,
                        indexBuffer: state.buffer(at: indexID)!.buffer, indexBufferOffset: indexOffset,
                        instanceCount: 1, baseVertex: 0, baseInstance: 0)
                })
            return PreparedPaint(state: paintState, operations: [operation])
        }
    }

    private struct GradientRenderer: RBStrokeRenderer {
        let state: SIMD2<UInt32>
        let gradient: UnsafePointer<RBFill.Gradient>
        let transform: UnsafePointer<RBAffineTransform>
        let alpha: Float
        let masked: Bool
        let blend: RBBlendFunction

        func prepare(in pass: RBRenderPass, bounds plane: CGRect,
                     params: RBRenderParams) -> PreparedPaint? {
            let stencil: RBStencilState = pass.depthFormat.isStencilFormat ? .pathReset : .none
            let logicalState = state.x
            let sx = 2 / Float(pass.viewport.width), sy = -2 / Float(pass.viewport.height)
            let x = Float(plane.minX - pass.viewport.minX), y = Float(plane.minY - pass.viewport.minY)
            let globals: [Float] = [Float(plane.width) * sx, -0.0, 0, Float(plane.height) * sy,
                Float(-1).addingProduct(x, sx), Float(1).addingProduct(y, sy), pass.depth, 0, 0]
            var bytes = globals.withUnsafeBytes { Data($0) }
            var prepared = RBShader.GradientGlobals()
            guard gradient.pointee.setGradient(&prepared, transform: transform.pointee,
                alpha: alpha, in: pass, params: params) else { return nil }
            bytes.append(prepared.data)
            let extended = masked || blend != .normal
            let factors = blend == .normal ? pass.colorBlend : blend.colorBlendState(partialCoverage: true)
            let blending = SIMD2<UInt32>(blend.function, (masked ? 1 : 0) | (factors == nil ? 4 : 0))
            guard let region = bytes.withUnsafeBytes({ params.uploadBufferArena.copy($0, alignment: 4) }),
                  let pipeline = params.deviceResources.renderState(frame: pass.frame, shader: extended ? .pathBlendGradientTask : .pathGradientTask,
                    colorFormat: pass.colorFormat, depthFormat: pass.depthFormat,
                    blendState: factors ?? .opaque, sampleCount: 1, hasPassAttachments: true,
                    coverageFormat: pass.coverageFormat,
                    layerFormat: pass.layerFormat, colorOutput: pass.outputAttachment),
                  let depth = params.deviceResources.depthStencilState(
                    depth: pass.depthFormat.isDepthFormat ? .read : .none, stencil: stencil),
                  let scissor = pass.scissor else { return nil }
            let identifier = pass.frame.bufferID(region.resource)
            let offset = region.offset, length = region.size
            pass.bufferBindings[0] = .init(identifier: identifier, offset: offset, length: length)
            let stops = pass.bufferBindings[3]
            let index = pass.device.indexRegions[2]
            let indexID = pass.frame.bufferID(index.resource), indexOffset = index.offset
            let buffers = pass.commandBuffers, textures = pass.commandTextures
            let attachments: UInt8 = (pass.outputAttachment == 2 ? 4 : 2) | 8 | (stencil == .none ? 0 : 1)
            let resources = params.deviceResources
            let operation = RBRenderQueue.Operation(bounds: plane,
                state: state,
                scissor: pass.commandScissor(scissor), indexBufferID: indexID,
                buffers: buffers, read: attachments | (masked ? 0x10 : 0), write: attachments, flags: 0x40,
                stencil: stencil, stencilReference: 0, textures: textures, encode: { state in
                    guard let encoder = state.renderPass?.encoder else {
                        preconditionFailure("A Stroke paint requires its active pass.")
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
            return PreparedPaint(state: state, operations: [operation])
        }
    }

    private struct CustomRenderer: RBStrokeRenderer {
        let state: SIMD2<UInt32>
        let transform: UnsafePointer<CGAffineTransform>
        let custom: UnsafePointer<RBFill.Custom>
        let function: RBFunction
        let alpha: Float16
        let masked: Bool
        let images: [Result<RBTexture.Owner, any Error>]

        func prepare(in pass: RBRenderPass, bounds plane: CGRect,
                     params: RBRenderParams) -> PreparedPaint? {
            guard let width = Int32(exactly: pass.viewport.width),
                  let height = Int32(exactly: pass.viewport.height) else { return nil }
            let receiving = RBAffineTransform(transform.pointee) * RBAffineTransform(
                CGAffineTransform(translationX: -pass.viewport.minX, y: -pass.viewport.minY))
            let fill = custom.pointee
            let coordinates = fill.setCustom(passSize: SIMD2(width, height), transform: receiving)
            let planeDraw = RBCustomPlaneDraw(bounds: plane, coordinates: coordinates, alpha: alpha, in: pass)
            let draw = pass.frame.makeCustomShaderDraw(taskPass: pass,
                deviceResources: params.deviceResources, uploadBufferArena: params.uploadBufferArena,
                preparedImages: images, taskAlpha: alpha, taskMasked: masked,
                accumulatorCoverage: .stroke,
                taskStencil: pass.depthFormat.isStencilFormat ? .pathReset : .none,
                closure: fill.closure, dithersColor: fill.dithersColor, usage: .shapeStyle,
                boundingRect: plane, sourceTexture: nil, stencil: .ignore,
                vertices: planeDraw.vertices, blendState: pass.colorBlend,
                drawingContext: .init(vectors: coordinates + [.zero, .zero, .zero, .zero, SIMD2(repeating: 1)]),
                primitiveIndexDraws: pass.device.primitiveIndexDraws(hasInnerMesh: false),
                customFill: fill, pathGlobals: planeDraw.globals,
                preparedFunction: function, preparedState: state)
            return PreparedPaint(state: draw.state ?? SIMD2(38, pass.outputAttachment == 2 ? 0x8000 : 0),
                                 operations: draw.operations)
        }
    }

}
