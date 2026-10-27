//
//  File: RBPathRenderer.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

// A renderer borrows committed records from its immediate owner. Queued work
// captures only Frame table IDs and value operands, never this temporary owner.
struct RBPathRenderer {
    struct Buffer {
        let region: RBBufferRegion
        let edges: Int
        let containsLines: Bool
    }

    struct Record {
        let buffers: UnsafeBufferPointer<Buffer>
        let bounds: RBRect
        let transform: CGAffineTransform
    }

    unowned let pass: RBRenderPass
    let records: [Record]
    let rule: UInt8
    let mode: UInt8

    func render(_ paint: RBFill.Custom, coordinates: [SIMD2<Float>],
                alpha: Float16, masked: Bool, blend: RBBlendFunction = .normal,
                images: [Result<RBTexture.Owner, any Error>], params: RBRenderParams) -> Bool {
        let paint = CustomPaint(custom: paint, coordinates: coordinates,
                          alpha: alpha, masked: masked, blend: blend,
                          images: images, coverage: rule == 1 ? .evenOdd : .nonZero)
        return resolve(paint, params: params)
    }

    func render(_ color: RBFill.Color, masked: Bool = false, blend: RBBlendFunction = .normal,
                params: RBRenderParams) -> Bool {
        withUnsafePointer(to: color) {
            resolve(ColorPaint(color: $0, coverage: rule == 1 ? .evenOdd : .nonZero,
                               masked: masked, blend: blend), params: params)
        }
    }

    func renderCoverage(alpha: Float, inverse: Bool, first: Bool, params: RBRenderParams) -> Bool {
        resolve(CoveragePaint(alpha: alpha, inverse: inverse, first: first,
                              coverage: rule == 1 ? .evenOdd : .nonZero),
                mayDiscardShape: inverse && !first, params: params)
    }

    func render(_ gradient: RBFill.Gradient, transform: RBAffineTransform,
                masked: Bool = false, alpha: Float, blend: RBBlendFunction = .normal,
                params: RBRenderParams) -> Bool {
        withUnsafePointer(to: gradient) { gradient in
            withUnsafePointer(to: transform) { transform in
                resolve(GradientPaint(gradient: gradient, transform: transform, alpha: alpha,
                    coverage: rule == 1 ? .evenOdd : .nonZero, masked: masked, blend: blend), params: params)
            }
        }
    }

    func render(_ image: RBFill.Image, transform: RBAffineTransform,
                masked: Bool = false, alpha: Float, blend: RBBlendFunction = .normal,
                texture: RBTexture, params: RBRenderParams) -> Bool {
        pass.device.withQueueContext {
            withUnsafePointer(to: image) { image in
                withUnsafePointer(to: transform) { transform in
                    resolve(ImagePaint(image: image, transform: transform, alpha: alpha,
                        texture: texture, coverage: rule == 1 ? .evenOdd : .nonZero,
                        masked: masked, blend: blend), params: params)
                }
            }
        }
    }

    private protocol Paint {
        func fill(in pass: RBRenderPass, bounds: CGRect, stencil: RBStencilState,
                  params: RBRenderParams) -> Bool
    }

    private func resolve(_ paint: any Paint, mayDiscardShape: Bool = true, params: RBRenderParams) -> Bool {
        precondition(records.count == 1 && records[0].buffers.count == 1)
        guard let scissor = pass.scissor else { return true }
        let record = records[0]
        let buffer = record.buffers[0]
        var integerBounds = mayDiscardShape ? RBBounds(record.bounds) : pass.bounds
        integerBounds.intersect(pass.bounds)
        integerBounds.intersect(.init(origin: SIMD2(Int32(scissor.x), Int32(scissor.y)),
                                     size: SIMD2(Int32(scissor.z), Int32(scissor.w))))
        guard !integerBounds.isEmpty else { return true }
        let bounds = CGRect(x: Int(integerBounds.origin.x), y: Int(integerBounds.origin.y),
                            width: Int(integerBounds.size.x), height: Int(integerBounds.size.y))
        let hasStencil = pass.depthFormat.isStencilFormat
        let marksStencil = hasStencil && mayDiscardShape
        let interior = mode == 0 && Int64(integerBounds.size.x) * Int64(integerBounds.size.y) >= 16384
            && hasStencil
        let stages: [(shader: _Shader, index: Int, count: Int, edges: Int, stencil: RBStencilState, reference: UInt32)]
        if mode == 1 {
            stages = [(.pathInteriorTask, 1, 63, 21, marksStencil ? .pathMark : .none, marksStencil ? 1 : 0)]
        } else if interior {
            stages = [(.pathEdgesTask, 0, 64, 32, .pathMark, 1),
                      (.pathInteriorTask, 1, 63, 21, .pathTest, 2),
                      (.pathExteriorTask, 2, 64, 13, .pathTest, 3)]
        } else {
            stages = [(.pathExteriorTask, 2, 64, 13, marksStencil ? .pathMark : .none, marksStencil ? 1 : 0)]
        }
        let center = record.bounds.origin + record.bounds.size * 0.5
        let transform = record.transform
        let semanticViewport = pass.viewport
        let rasterViewport = mode == 1 ? RBPrimitiveRaster.viewport(containing: record.bounds.cgRect, in: semanticViewport) : nil
        let globals: (Float, Float, Float, Float, Float, Float, Float, Float,
                      Float, Float, Float, Float, Float, UInt32) = (
            Float(transform.a), Float(transform.b), Float(transform.c), Float(transform.d),
            Float(transform.tx - pass.viewport.minX), Float(transform.ty - pass.viewport.minY),
            2 / Float(pass.viewport.width), 2 / Float(pass.viewport.height), center.x, center.y,
            pass.depth, record.bounds.origin.x + record.bounds.size.x, 0, buffer.containsLines ? 1 : 0)
        guard let globalsRegion = withUnsafeBytes(of: globals, { params.uploadBufferArena.copy($0, alignment: 16) }) else { return false }
        let segmentID = pass.frame.bufferID(buffer.region.resource)
        let globalsID = pass.frame.bufferID(globalsRegion.resource)
        let segmentOffset = buffer.region.offset, segmentSize = buffer.region.size
        let edgeCount = buffer.edges
        let globalsOffset = globalsRegion.offset, globalsSize = globalsRegion.size
        let resources = params.deviceResources
        let pipelines = stages.map {
            params.deviceResources.renderState(frame: pass.frame, shader: $0.shader, colorFormat: pass.colorFormat,
                depthFormat: pass.depthFormat, blendState: .opaque, sampleCount: 1,
                hasPassAttachments: true,
                coverageFormat: pass.coverageFormat,
                layerFormat: pass.layerFormat)
        }
        let depthRole: RBDepthState = pass.depthFormat.isDepthFormat ? .read : .none
        let depths = stages.map { params.deviceResources.depthStencilState(depth: depthRole, stencil: $0.stencil) }
        guard pipelines.allSatisfy({ $0 != nil }), depths.allSatisfy({ $0 != nil }) else { return false }
        // Keep the complete accumulator transaction in one pass. A pass flush
        // may discard transient coverage and stencil attachments.
        if let queue = pass.queue, queue.operations.count >= 1018 {
            pass.frame.flushPass(pass, final: false)
        }

        pass.bufferBindings[0] = .init(identifier: globalsID, offset: globalsOffset, length: globalsSize)
        pass.bufferBindings[1] = .init(identifier: segmentID, offset: segmentOffset, length: segmentSize)
        for (stageIndex, stage) in stages.enumerated() {
            let index = pass.device.indexRegions[stage.index]
            let indexID = pass.frame.bufferID(index.resource), indexOffset = index.offset
            let pipeline = pipelines[stageIndex]!, depth = depths[stageIndex]!
            let instanceCount = (edgeCount + stage.edges - 1) / stage.edges
            let marking = stage.shader == .pathEdgesTask
            let ordered = resources.usesOrderedPathAccumulation && !marking
            let read: UInt8 = (marking ? 0 : interior ? 9 : 8) | (depthRole == .read ? 0x20 : 0)
            let write: UInt8 = marking ? 1 : stage.stencil != .none ? 9 : 8
            pass.draw(.init(bounds: bounds,
                state: SIMD2(UInt32(23 + stage.index),
                             (marking ? 0 : 720896) | (pass.outputAttachment == 2 ? 0x8000 : 0)),
                scissor: pass.commandScissor(scissor),
                indexBufferID: indexID, buffers: pass.commandBuffers, read: read, write: write,
                flags: depthRole.rawValue | 0x40,
                stencil: stage.stencil, stencilReference: UInt8(stage.reference), encode: { state in
                    guard let encoder = state.renderPass?.encoder,
                          let bindings = resources.device.makeShaderBindingSet(layout:
                            ShaderBindingSetLayout(bindings: [ShaderBinding(binding: 0, type: .storageBuffer, arrayLength: 1)]))
                    else { preconditionFailure("A Path command requires its active pass and segment binding.") }
                    let segment = state.buffer(at: segmentID)!
                    bindings.setBuffer(segment.buffer, offset: segmentOffset, length: segmentSize, binding: 0)
                    let globals = state.buffer(at: globalsID)!
                    encoder.setRenderPipelineState(pipeline)
                    encoder.setDepthStencilState(depth)
                    encoder.setStencilReferenceValue(stage.reference)
                    encoder.setCullMode(.none)
                    encoder.setFrontFacing(.clockwise)
                    encoder.setScissorRect(ScissorRect(x: Int(scissor.x), y: Int(scissor.y),
                                                      width: Int(scissor.z), height: Int(scissor.w)))
                    encoder.setResource(bindings, index: 0)
                    encoder.pushConstant(stages: .vertex, offset: 0,
                        data: UnsafeRawBufferPointer(start: globals.contents.advanced(by: globalsOffset), count: globalsSize))
                    if stage.shader != .pathExteriorTask {
                        // Raster transport is draw-local; the prepared globals
                        // retain their original layout and semantic viewport.
                        let viewport: (Float, Float, Float, Float, Float, Float, Float, Float) = (
                            Float(semanticViewport.width), Float(semanticViewport.height),
                            Float(semanticViewport.minX), Float(semanticViewport.minY),
                            Float(rasterViewport?.width ?? 0), Float(rasterViewport?.height ?? 0),
                            Float(rasterViewport?.minX ?? 0), Float(rasterViewport?.minY ?? 0))
                        withUnsafeBytes(of: viewport) {
                            encoder.pushConstant(stages: .vertex, offset: 56, data: $0)
                        }
                    }
                    if let rasterViewport { RBPrimitiveRaster.setViewport(rasterViewport, on: encoder) }
                    defer {
                        if rasterViewport != nil { RBPrimitiveRaster.setViewport(semanticViewport, on: encoder) }
                    }
                    let index = state.buffer(at: indexID)!
                    if ordered {
                        for edge in 0..<edgeCount {
                            encoder.drawIndexed(indexCount: stage.shader == .pathInteriorTask ? 3 : 4,
                                indexType: .uint16, indexBuffer: index.buffer,
                                indexBufferOffset: indexOffset, instanceCount: 1,
                                baseVertex: edge * 4, baseInstance: 0)
                        }
                    } else {
                        encoder.drawIndexed(indexCount: stage.count, indexType: .uint16, indexBuffer: index.buffer,
                            indexBufferOffset: indexOffset, instanceCount: instanceCount, baseVertex: 0, baseInstance: 0)
                    }
                }))
        }
        pass.bufferBindings[1] = .init()
        return paint.fill(in: pass, bounds: bounds.insetBy(dx: -1, dy: -1),
                          stencil: marksStencil ? .pathReset : interior ? .pathClear : .none, params: params)
    }

    private struct CoveragePaint: Paint {
        let alpha: Float
        let inverse: Bool
        let first: Bool
        let coverage: RBShader.AccumulatorCoverageState

        func fill(in pass: RBRenderPass, bounds: CGRect, stencil: RBStencilState,
                  params: RBRenderParams) -> Bool {
            let sx = 2 / Float(pass.viewport.width), sy = -2 / Float(pass.viewport.height)
            let x = Float(bounds.origin.x) - Float(pass.viewport.minX)
            let y = Float(bounds.origin.y) - Float(pass.viewport.minY)
            let globals: [Float] = [Float(bounds.width) * sx, -0.0, 0, Float(bounds.height) * sy,
                Float(-1).addingProduct(x, sx), Float(1).addingProduct(y, sy), pass.depth, 0, 0]
            var bytes = globals.withUnsafeBytes { Data($0) }
            let flags: UInt32 = (inverse ? 1 : 0) | (first ? 0 : 2) | (coverage == .evenOdd ? 4 : 0)
            let tail: [UInt32] = [UInt32(Float16(alpha).bitPattern), flags]
            bytes.append(tail.withUnsafeBytes { Data($0) })
            let writesDepth = pass.clipDepthState == .write && pass.depthFormat.isDepthFormat
            guard let region = bytes.withUnsafeBytes({ params.uploadBufferArena.copy($0, alignment: 4) }),
                  let pipeline = params.deviceResources.renderState(frame: pass.frame,
                    shader: writesDepth ? .pathCoverageDepthTask : .pathCoverageTask,
                    colorFormat: pass.colorFormat, depthFormat: pass.depthFormat, blendState: .opaque,
                    sampleCount: 1, hasPassAttachments: true,
                    coverageFormat: pass.coverageFormat,
                    layerFormat: pass.layerFormat),
                  let depth = params.deviceResources.depthStencilState(depth: writesDepth ? .write : .none,
                                                                       stencil: stencil),
                  let scissor = pass.scissor else { return false }
            let identifier = pass.frame.bufferID(region.resource), offset = region.offset, length = region.size
            let index = pass.device.indexRegions[2]
            let indexID = pass.frame.bufferID(index.resource), indexOffset = index.offset
            pass.bufferBindings[0] = .init(identifier: identifier, offset: offset, length: length)

            pass.draw(.init(bounds: bounds,
                state: SIMD2(17 | (coverage.rawValue << 6),
                             UInt32(inverse ? (first ? 21 : 22) : (first ? 19 : 20)) << 16),
                scissor: pass.commandScissor(scissor), indexBufferID: indexID, buffers: pass.commandBuffers,
                read: 8 | (first ? 0 : 0x10) | (writesDepth ? 0x20 : 0) | (stencil == .pathReset ? 1 : 0),
                write: 0x18 | (writesDepth ? 0x20 : 0) | (stencil == .none ? 0 : 1),
                flags: writesDepth ? 0x42 : 0x40, stencil: stencil,
                encode: { state in
                    guard let encoder = state.renderPass?.encoder else {
                        preconditionFailure("Path coverage requires its active pass.")
                    }
                    encoder.setRenderPipelineState(pipeline)
                    encoder.setDepthStencilState(depth)
                    encoder.setStencilReferenceValue(0)
                    encoder.setCullMode(.none)
                    encoder.setScissorRect(.init(x: Int(scissor.x), y: Int(scissor.y),
                                                width: Int(scissor.z), height: Int(scissor.w)))
                    encoder.pushConstant(stages: [.vertex, .fragment], offset: 0, data: UnsafeRawBufferPointer(
                        start: state.buffer(at: identifier)!.contents.advanced(by: offset), count: length))
                    encoder.drawIndexed(indexCount: 4, indexType: .uint16, indexBuffer: state.buffer(at: indexID)!.buffer,
                        indexBufferOffset: indexOffset, instanceCount: 1, baseVertex: 0, baseInstance: 0)
                }))
            return true
        }
    }

    private struct ColorPaint: Paint {
        let color: UnsafePointer<RBFill.Color>
        let coverage: RBShader.AccumulatorCoverageState
        let masked: Bool
        let blend: RBBlendFunction

        func fill(in pass: RBRenderPass, bounds plane: CGRect, stencil: RBStencilState,
                  params: RBRenderParams) -> Bool {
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
                var flags: UInt32 = (masked ? 1 : 0) | (coverage == .evenOdd ? 2 : 0) | (factors == nil ? 4 : 0)
                withUnsafeBytes(of: &function) { bytes.append(contentsOf: $0) }
                withUnsafeBytes(of: &flags) { bytes.append(contentsOf: $0) }
            }
            guard let region = bytes.withUnsafeBytes({ params.uploadBufferArena.copy($0, alignment: 4) }),
                  let pipeline = params.deviceResources.renderState(frame: pass.frame,
                    shader: extended ? .pathBlendColorTask : coverage == .evenOdd ? .pathEvenOddColorTask : .pathColorTask,
                    colorFormat: pass.colorFormat, depthFormat: pass.depthFormat,
                    blendState: factors ?? .opaque, sampleCount: 1, hasPassAttachments: true,
                    coverageFormat: pass.coverageFormat,
                    layerFormat: pass.layerFormat, colorOutput: pass.outputAttachment),
                  let depth = params.deviceResources.depthStencilState(
                    depth: pass.depthFormat.isDepthFormat ? .read : .none, stencil: stencil),
                  let scissor = pass.scissor else { return false }
            let identifier = pass.frame.bufferID(region.resource)
            let offset = region.offset, length = region.size
            pass.bufferBindings[0] = .init(identifier: identifier, offset: offset, length: length)
            let index = pass.device.indexRegions[2]
            let indexID = pass.frame.bufferID(index.resource), indexOffset = index.offset
            let buffers = pass.commandBuffers, textures = pass.commandTextures
            let attachments: UInt8 = (pass.outputAttachment == 2 ? 4 : 2) | 8 | (stencil == .none ? 0 : 1)

            let blendBits = blend == .normal ? pass.blendStateBits(opaque: false) :
                (blend == .plusLighter ? 11 : blend.function) << 16
            pass.draw(.init(bounds: plane,
                state: SIMD2(18 | (coverage.rawValue << 6), blendBits | (masked ? 16384 : 0)),
                scissor: pass.commandScissor(scissor), indexBufferID: indexID,
                buffers: buffers, read: attachments | (masked ? 0x10 : 0), write: attachments,
                flags: 0x40, stencil: stencil, stencilReference: 0, textures: textures,
                encode: { state in
                    guard let encoder = state.renderPass?.encoder else {
                        preconditionFailure("A Path paint requires its active pass.")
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
                }))
            return true
        }
    }

    private struct GradientPaint: Paint {
        let gradient: UnsafePointer<RBFill.Gradient>
        let transform: UnsafePointer<RBAffineTransform>
        let alpha: Float
        let coverage: RBShader.AccumulatorCoverageState
        let masked: Bool
        let blend: RBBlendFunction

        func fill(in pass: RBRenderPass, bounds plane: CGRect, stencil: RBStencilState,
                  params: RBRenderParams) -> Bool {
            var prepared = RBShader.GradientGlobals()
            guard gradient.pointee.setGradient(&prepared, transform: transform.pointee,
                alpha: alpha, in: pass, params: params) else { return false }
            var logicalState = 19 | (coverage.rawValue << 6)
            gradient.pointee.setFillState(&logicalState, alpha: alpha)
            let sx = 2 / Float(pass.viewport.width), sy = -2 / Float(pass.viewport.height)
            let x = Float(plane.minX - pass.viewport.minX), y = Float(plane.minY - pass.viewport.minY)
            let globals: [Float] = [Float(plane.width) * sx, -0.0, 0, Float(plane.height) * sy,
                Float(-1).addingProduct(x, sx), Float(1).addingProduct(y, sy), pass.depth, 0, 0]
            var bytes = globals.withUnsafeBytes { Data($0) }
            bytes.append(prepared.data)
            let extended = masked || blend != .normal
            let factors = blend == .normal ? pass.colorBlend : blend.colorBlendState(partialCoverage: true)
            let blendBits = blend == .normal ? pass.blendStateBits(opaque: false) :
                (blend == .plusLighter ? 11 : blend.function) << 16
            let blendState = blendBits | (masked ? 16384 : 0)
            let blending = SIMD2<UInt32>(blend.function, (masked ? 1 : 0) | (factors == nil ? 4 : 0))
            guard let region = bytes.withUnsafeBytes({ params.uploadBufferArena.copy($0, alignment: 4) }),
                  let pipeline = params.deviceResources.renderState(frame: pass.frame, shader: extended ? .pathBlendGradientTask : .pathGradientTask,
                    colorFormat: pass.colorFormat, depthFormat: pass.depthFormat,
                    blendState: factors ?? .opaque, sampleCount: 1, hasPassAttachments: true,
                    coverageFormat: pass.coverageFormat,
                    layerFormat: pass.layerFormat, colorOutput: pass.outputAttachment),
                  let depth = params.deviceResources.depthStencilState(
                    depth: pass.depthFormat.isDepthFormat ? .read : .none, stencil: stencil),
                  let scissor = pass.scissor else { return false }
            let identifier = pass.frame.bufferID(region.resource)
            let offset = region.offset, length = region.size
            pass.bufferBindings[0] = .init(identifier: identifier, offset: offset, length: length)
            let stops = pass.bufferBindings[3]
            let index = pass.device.indexRegions[2]
            let indexID = pass.frame.bufferID(index.resource), indexOffset = index.offset
            let buffers = pass.commandBuffers, textures = pass.commandTextures
            let attachments: UInt8 = (pass.outputAttachment == 2 ? 4 : 2) | 8 | (stencil == .none ? 0 : 1)
            let resources = params.deviceResources

            pass.draw(.init(bounds: plane,
                state: SIMD2(logicalState, blendState),
                scissor: pass.commandScissor(scissor), indexBufferID: indexID,
                buffers: buffers, read: attachments | (masked ? 0x10 : 0), write: attachments, flags: 0x40,
                stencil: stencil, stencilReference: 0, textures: textures, encode: { state in
                    guard let encoder = state.renderPass?.encoder else {
                        preconditionFailure("A Path paint requires its active pass.")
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
                }))
            pass.bufferBindings[3] = .init()
            return true
        }
    }

    private struct ImagePaint: Paint {
        let image: UnsafePointer<RBFill.Image>
        let transform: UnsafePointer<RBAffineTransform>
        let alpha: Float
        unowned let texture: RBTexture
        let coverage: RBShader.AccumulatorCoverageState
        let masked: Bool
        let blend: RBBlendFunction

        func fill(in pass: RBRenderPass, bounds plane: CGRect, stencil: RBStencilState,
                  params: RBRenderParams) -> Bool {
            let sx = 2 / Float(pass.viewport.width), sy = -2 / Float(pass.viewport.height)
            let x = Float(plane.minX - pass.viewport.minX), y = Float(plane.minY - pass.viewport.minY)
            let planeGlobals: [Float] = [Float(plane.width) * sx, -0.0, 0, Float(plane.height) * sy,
                Float(-1).addingProduct(x, sx), Float(1).addingProduct(y, sy), pass.depth, 0, 0]
            var prepared = RBShader.ImageGlobals()
            guard image.pointee.setImage(&prepared, transform: transform.pointee,
                alpha: alpha, texture: texture, in: pass) else { return false }
            defer { image.pointee.resetImage(in: pass) }
            let logicalState = 21 | (coverage.rawValue << 6) | (prepared.flags << 16)
            var bytes = planeGlobals.withUnsafeBytes { Data($0) }
            bytes.append(prepared.data)
            let extended = masked || blend != .normal
            let factors = blend == .normal ? pass.colorBlend : blend.colorBlendState(partialCoverage: true)
            let blendBits = blend == .normal ? pass.blendStateBits(opaque: false) :
                (blend == .plusLighter ? 11 : blend.function) << 16
            let blendState = blendBits | (masked ? 16384 : 0)
            // One transport word keeps the complete push-constant range at 128 bytes.
            let blending = blend.function | (masked ? 256 : 0) | (factors == nil ? 1024 : 0)
            guard let region = RBFill.setImageGlobals(bytes, maximumSize: 196, in: pass, params: params),
                  let pipeline = params.deviceResources.renderState(frame: pass.frame, shader: extended ? .pathBlendImageTask : .pathImageTask,
                    colorFormat: pass.colorFormat, depthFormat: pass.depthFormat,
                    blendState: factors ?? .opaque, sampleCount: 1, hasPassAttachments: true,
                    coverageFormat: pass.coverageFormat,
                    layerFormat: pass.layerFormat, colorOutput: pass.outputAttachment),
                  let depth = params.deviceResources.depthStencilState(
                    depth: pass.depthFormat.isDepthFormat ? .read : .none, stencil: stencil),
                  let scissor = pass.scissor else { return false }
            let globals = pass.bufferBindings[0], sampled = pass.textureBindings[0]
            let index = pass.device.indexRegions[2]
            let indexID = pass.frame.bufferID(index.resource), indexOffset = index.offset
            let resources = params.deviceResources
            let attachments: UInt8 = (pass.outputAttachment == 2 ? 4 : 2) | 8 | (stencil == .none ? 0 : 1)

            pass.draw(.init(bounds: plane,
                state: SIMD2(logicalState, blendState),
                scissor: pass.commandScissor(scissor), indexBufferID: indexID,
                buffers: pass.commandBuffers, read: attachments | (masked ? 0x10 : 0), write: attachments, flags: 0x40,
                stencil: stencil, stencilReference: 0, textures: pass.commandTextures, encode: { state in
                    guard let encoder = state.renderPass?.encoder,
                          let texture = state.texture(at: sampled.identifier),
                          let bindings = resources.makeImageBindingSet(texture.gpuTexture,
                            interpolation: sampled.state == 1 ? .none : .low) else {
                        throw RBRenderQueue.EncodingFailure.unavailablePipeline
                    }
                    let buffer = state.buffer(at: globals.identifier)!
                    encoder.setRenderPipelineState(pipeline)
                    encoder.setDepthStencilState(depth)
                    encoder.setStencilReferenceValue(0)
                    encoder.setCullMode(.none)
                    encoder.setFrontFacing(.clockwise)
                    encoder.setScissorRect(ScissorRect(x: Int(scissor.x), y: Int(scissor.y),
                        width: Int(scissor.z), height: Int(scissor.w)))
                    encoder.setResource(bindings, index: 0)
                    encoder.pushConstant(stages: [.vertex, .fragment], offset: 0,
                        data: UnsafeRawBufferPointer(start: buffer.contents.advanced(by: globals.offset), count: globals.length))
                    withUnsafeBytes(of: logicalState) {
                        encoder.pushConstant(stages: [.vertex, .fragment], offset: 120, data: $0)
                    }
                    if extended {
                        withUnsafeBytes(of: blending) {
                            encoder.pushConstant(stages: .fragment, offset: 124, data: $0)
                        }
                    }
                    encoder.drawIndexed(indexCount: 4, indexType: .uint16,
                        indexBuffer: state.buffer(at: indexID)!.buffer, indexBufferOffset: indexOffset,
                        instanceCount: 1, baseVertex: 0, baseInstance: 0)
                }))
            withExtendedLifetime(region) {}
            return true
        }
    }

    private struct CustomPaint: Paint {
        let custom: RBFill.Custom
        let coordinates: [SIMD2<Float>]
        let alpha: Float16
        let masked: Bool
        let blend: RBBlendFunction
        // Portable prepared-resource transport remains separate from Custom.
        let images: [Result<RBTexture.Owner, any Error>]
        let coverage: RBShader.AccumulatorCoverageState

        func fill(in pass: RBRenderPass, bounds plane: CGRect, stencil: RBStencilState,
                  params: RBRenderParams) -> Bool {
            let draw = RBCustomPlaneDraw(bounds: plane, coordinates: coordinates, alpha: alpha, in: pass)
            return pass.frame.recordCustomShader(taskPass: pass, deviceResources: params.deviceResources,
                uploadBufferArena: params.uploadBufferArena, preparedImages: images, taskAlpha: alpha,
                taskMasked: masked, accumulatorCoverage: coverage, taskStencil: stencil,
                closure: custom.closure, dithersColor: custom.dithersColor, usage: .shapeStyle, boundingRect: plane,
                sourceTexture: nil, stencil: .ignore,
                vertices: draw.vertices, blendState: blend == .normal ? pass.colorBlend : .opaque,
                drawingContext: .init(vectors: coordinates + [.zero, .zero, .zero, .zero, SIMD2(repeating: 1)]),
                paintBlend: blend == .normal ? nil : blend.function,
                primitiveIndexDraws: pass.device.primitiveIndexDraws(hasInnerMesh: false),
                customFill: custom, pathGlobals: draw.globals).handled
        }
    }
}
