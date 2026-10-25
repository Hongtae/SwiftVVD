//
//  File: RBGlyphColorRenderer.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

struct RBGlyphColorRenderer {
    unowned let pass: RBRenderPass
    let params: RBRenderParams
    let color: SIMD4<Float16>
    let masked: Bool

    func render(_ glyphs: RBCoverage.Glyphs, transform: CGAffineTransform,
                grouped: Bool) -> Bool {
        let marksStencil = grouped && pass.depthFormat.isStencilFormat
        return RBGlyphRenderer(pass: pass, params: params).render(glyphs, transform: transform,
            grouped: grouped, marksStencil: marksStencil,
            drawMasks: { instances, buffer, bounds, scissor in
                draw(instances: instances, bitmap: buffer, bounds: bounds,
                     scissor: scissor, resetsStencil: false)
            }, drawMask: { bounds, scissor in
                draw(instances: nil, bitmap: nil, bounds: bounds,
                     scissor: scissor, resetsStencil: marksStencil)
            })
    }

    private func draw(instances: [RBGlyphRenderer.Instance]?, bitmap: RBBuffer?,
                      bounds: CGRect, scissor: SIMD4<UInt32>, resetsStencil: Bool) -> Bool {
        let plane = instances == nil
        let sx = 2 / Float(pass.viewport.width), sy = -2 / Float(pass.viewport.height)
        let globals: [Float]
        if plane {
            let x = Float(bounds.origin.x) - Float(pass.viewport.minX)
            let y = Float(bounds.origin.y) - Float(pass.viewport.minY)
            globals = [Float(bounds.width) * sx, -0.0, 0, Float(bounds.height) * sy,
                       Float(-1).addingProduct(x, sx), Float(1).addingProduct(y, sy), pass.depth]
        } else {
            globals = [sx, 0, 0, sy,
                       -1 - 2 * Float(pass.viewport.minX / pass.viewport.width),
                       1 + 2 * Float(pass.viewport.minY / pass.viewport.height), pass.depth]
        }
        var bytes = globals.withUnsafeBytes { Data($0) }
        if plane { bytes.append(Data(count: 8)) }
        bytes.append(withUnsafeBytes(of: color) { Data($0) })
        // These flags are portable shader transport following the Color payload.
        let flags: UInt32 = (masked ? 1 : 0) | (pass.usesScalarColor ? 2 : 0)
        withUnsafeBytes(of: flags) { bytes.append(contentsOf: $0) }
        let shader: _Shader = plane ? .glyphColorPlaneTask : .glyphColorMaskTask
        let depthRole: RBDepthState = plane && pass.depthFormat.isDepthFormat ? .read : .none
        guard let globalsRegion = bytes.withUnsafeBytes({ params.uploadBufferArena.copy($0, alignment: 4) }),
              let pipeline = params.deviceResources.renderState(shader: shader,
                colorFormat: pass.colorFormat, depthFormat: pass.depthFormat, blendState: pass.colorBlend,
                sampleCount: 1, hasPassAttachments: true, layerFormat: pass.descriptor.layerFormat,
                colorOutput: pass.outputAttachment),
              let depth = params.deviceResources.depthStencilState(depth: depthRole,
                stencil: resetsStencil ? .pathReset : .none)
        else { return false }
        let globalsID = pass.frame.bufferID(globalsRegion.resource)
        let globalsOffset = globalsRegion.offset, globalsLength = globalsRegion.size
        pass.bufferBindings[0] = .init(identifier: globalsID, offset: globalsOffset, length: globalsLength)
        let cells: RBBufferRegion?
        if let instances {
            guard let region = params.uploadBufferArena.copy(instances) else { return false }
            cells = region
        } else {
            cells = nil
        }
        let cellsID = cells.map { pass.frame.bufferID($0.resource) }
        let bitmapID = bitmap.map { pass.frame.bufferID($0) }
        let cellsOffset = cells?.offset ?? 0, cellsLength = cells?.size ?? 0
        if let cellsID, let bitmapID {
            pass.bufferBindings[1] = .init(identifier: cellsID, offset: cellsOffset, length: cellsLength)
            pass.bufferBindings[2] = .init(identifier: bitmapID)
        }
        defer {
            pass.bufferBindings[1] = .init()
            pass.bufferBindings[2] = .init()
        }
        let index = pass.device.indexRegions[2]
        let indexID = pass.frame.bufferID(index.resource), indexOffset = index.offset
        let count = instances?.count ?? 1
        let resources = params.deviceResources
        let output: UInt8 = pass.outputAttachment == 2 ? 4 : 2
        if pass.queue == nil { pass.queue = pass.frame.acquireQueue() }
        pass.queue!.operations.append(.init(bounds: bounds,
            state: SIMD2(plane ? 18 : 11, pass.blendStateBits(opaque: false) | (masked ? 16384 : 0)),
            scissor: pass.commandScissor(scissor), indexBufferID: indexID, buffers: pass.commandBuffers,
            read: output | (plane ? 8 : 0) | (masked ? 0x10 : 0)
                | (depthRole == .read ? 0x20 : 0) | (resetsStencil ? 1 : 0),
            write: output | (plane ? 8 : 0) | (resetsStencil ? 1 : 0),
            flags: 0x40 | depthRole.rawValue, stencil: resetsStencil ? .pathReset : .none,
            encode: { state in
                guard let encoder = state.renderPass?.encoder else {
                    preconditionFailure("Glyph Color requires its active render pass.")
                }
                encoder.setRenderPipelineState(pipeline)
                if let cellsID, let bitmapID {
                    guard let bindings = resources.device.makeShaderBindingSet(layout: .init(bindings: [
                        .init(binding: 0, type: .storageBuffer, arrayLength: 1),
                        .init(binding: 1, type: .storageBuffer, arrayLength: 1)])) else {
                        throw RBRenderQueue.EncodingFailure.unavailablePipeline
                    }
                    let bitmap = state.buffer(at: bitmapID)!
                    bindings.setBuffer(state.buffer(at: cellsID)!.buffer, offset: cellsOffset,
                                       length: cellsLength, binding: 0)
                    bindings.setBuffer(bitmap.buffer, offset: 0, length: bitmap.length, binding: 1)
                    encoder.setResource(bindings, index: 0)
                }
                encoder.setDepthStencilState(depth)
                encoder.setStencilReferenceValue(0)
                encoder.setCullMode(.none)
                encoder.setScissorRect(.init(x: Int(scissor.x), y: Int(scissor.y),
                                            width: Int(scissor.z), height: Int(scissor.w)))
                encoder.pushConstant(stages: [.vertex, .fragment], offset: 0, data: UnsafeRawBufferPointer(
                    start: state.buffer(at: globalsID)!.contents.advanced(by: globalsOffset), count: globalsLength))
                encoder.drawIndexed(indexCount: 4, indexType: .uint16, indexBuffer: state.buffer(at: indexID)!.buffer,
                    indexBufferOffset: indexOffset, instanceCount: count, baseVertex: 0, baseInstance: 0)
            }))
        return true
    }
}

extension RBDisplayList.GenericItem1 where Coverage == RBCoverage.Glyphs, Fill == RBFill.Color {
    func canRenderGlyphs(options: RBDisplayList.RenderingOptions) -> Bool {
        let pixels = transform.concatenating(options.transform).concatenating(options.pixels)
        let linear = SIMD4(Double(pixels.a), -Double(pixels.b), Double(pixels.c), -Double(pixels.d))
        guard style == nil, blendMode == .normal, coverage.mode == 0, coverage.renderingStyle == 0x43d,
              alpha.isFinite, (0...1).contains(alpha), fill.value.colorSpace == .sRGB,
              fill.value.components.indices.allSatisfy({
                  let value = fill.value.components[$0]
                  return value.isFinite && (0...1).contains(value)
              }), RBDisplayList.Style.isFiniteInvertible(pixels),
              abs(pixels.a * pixels.d - pixels.b * pixels.c) <= 20000,
              coverage.positions.allSatisfy({ $0.x.isFinite && $0.y.isFinite }),
              coverage.font?.backend.supportsBitmap(linear: linear) == true
        else { return false }
        guard canRenderClips(options: options, allowsPath: true) else { return false }
        // Path intersections share the accumulator transaction. Mixed shape
        // and other mask families retain their existing admission boundary.
        var node = clip
        var paths = 0
        var masks = 0
        var partialPrimitive = false
        let bounds = bounds(flags: [])
        while let current = node {
            if current.clip is RBDisplayList.GenericClip<RBCoverage.Path> { paths += 1 }
            if current.clip.flags & 1 == 0 { masks += 1 }
            if let primitive = current.clip as? RBDisplayList.GenericClip<RBCoverage.Primitive>,
               !primitive.contains(bounds) { partialPrimitive = true }
            node = current.next
        }
        return paths == 0 ? (!partialPrimitive || masks <= 1) : masks == paths
    }

    func renderGlyphs(_ state: RBDisplayList.RenderState, in pass: RBRenderPass,
                      offset: SIMD2<Int32>, masked: Bool, blend: RBBlendFunction) -> Bool {
        precondition(blend == .normal)
        guard let context = state.context, let params = state.params else {
            preconditionFailure("A prepared Glyph Item requires its active task context.")
        }
        let options = context.pointee.task.options
        var pixels = transform.concatenating(options.transform).concatenating(options.pixels)
        pixels.tx += CGFloat(offset.x)
        pixels.ty += CGFloat(offset.y)
        var paint = fill
        let opacity = alpha * Float16(options.opacity)
        paint.value.components.w = Float(Float16(paint.value.components.w) * opacity)
        let grouped = coverage.glyphs.count >= 2 &&
            (Float16(paint.value.components.w) != 1 || coverage.flags & 1 != 0)
        return RBGlyphColorRenderer(pass: pass, params: params,
            color: paint.prepare(in: pass.colorSpace), masked: masked)
            .render(coverage, transform: pixels, grouped: grouped)
    }
}
