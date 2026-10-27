//
//  File: RBGlyphRenderer.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

// Shared bitmap preparation and grouped mask execution. The scoped receiving
// callbacks consume each group after CPU unlock, while temporary Buffers live.
struct RBGlyphRenderer {
    struct Instance {
        var rectangle: SIMD4<Int16>
        var offset: UInt32
        var size: UInt32
    }

    private struct Cell {
        let buffer: RBBuffer
        let instance: Instance
        var processed = false
    }

    unowned let pass: RBRenderPass
    let params: RBRenderParams

    func render(_ glyphs: RBCoverage.Glyphs, transform: CGAffineTransform,
                grouped: Bool, marksStencil: Bool,
                drawMasks: (([Instance], RBBuffer, CGRect, SIMD4<UInt32>) -> Bool)? = nil,
                drawMask: (CGRect, SIMD4<UInt32>) -> Bool) -> Bool {
        guard let font = glyphs.font, let scissor = pass.scissor else { return true }
        let linear = SIMD4(Double(transform.a), -Double(transform.b),
                           Double(transform.c), -Double(transform.d))
        let translation = SIMD2(Double(transform.tx), -Double(transform.ty))
        let prepared = pass.device.withGlyphAccess(font: font, linear: linear,
            translation: translation, style: glyphs.renderingStyle,
            dilation: SIMD2(Double(glyphs.dilationVector.x), Double(glyphs.dilationVector.y))) { lock -> [Cell]? in
                var identifiers: [UInt32] = []
                var positions: [SIMD2<Int32>] = []
                let quantization = lock.quantization
                for (glyph, point) in zip(glyphs.glyphs, glyphs.positions) {
                    let x = (linear.z * Double(point.y)).addingProduct(linear.x, Double(point.x)) + translation.x + 0.001
                    let y = (linear.w * Double(point.y)).addingProduct(linear.y, Double(point.x)) + translation.y + 0.001
                    guard x.isFinite, y.isFinite else { return nil }
                    let ix = floor(x), iy = floor(y)
                    let phaseX = UInt32((x - ix) * Double(quantization.x))
                    let phaseY = UInt32((y - iy) * Double(quantization.y))
                    identifiers.append(UInt32(glyph) | phaseX << 16 | phaseY << 24)
                    positions.append(SIMD2(Int32(clamping: Int64(max(-2147483648, min(2147483647, ix)))),
                                           Int32(clamping: Int64(max(-2147483648, min(2147483647, iy))))))
                }
                guard let bitmaps = lock.lockBitmaps(identifiers) else { return nil }
                var result: [Cell] = []
                for (bitmap, position) in zip(bitmaps, positions) {
                    guard bitmap.info.width != 0, bitmap.info.rows != 0 else { continue }
                    guard let region = pass.frame.glyphBitmapRegion(bitmap, using: params.uploadBufferArena),
                          let offset = UInt32(exactly: region.offset), let size = UInt32(exactly: region.size)
                    else { return nil }
                    let rectangle = SIMD4(Int16(truncatingIfNeeded: Int64(position.x) + Int64(bitmap.info.left)),
                        Int16(truncatingIfNeeded: -(Int64(position.y) + Int64(bitmap.info.top))),
                        Int16(truncatingIfNeeded: bitmap.info.width), Int16(truncatingIfNeeded: bitmap.info.rows))
                    result.append(Cell(buffer: region.resource,
                                       instance: Instance(rectangle: rectangle, offset: offset, size: size)))
                }
                return result
            }
        // The temporary cells retain Buffers across CPU unlock. Commands below
        // receive only Frame IDs and value operands; no font/bitmap owner escapes.
        guard var cells = prepared ?? nil else { return false }
        guard !cells.isEmpty else { return true }
        var lower = SIMD2<Int32>(repeating: .max), upper = SIMD2<Int32>(repeating: .min)
        for cell in cells {
            let r = cell.instance.rectangle
            lower = SIMD2(min(lower.x, Int32(r.x)), min(lower.y, Int32(r.y)))
            upper = SIMD2(max(upper.x, Int32(r.x) + Int32(r.z)), max(upper.y, Int32(r.y) + Int32(r.w)))
        }
        let bounds = CGRect(x: Int(lower.x), y: Int(lower.y),
                            width: Int(upper.x - lower.x), height: Int(upper.y - lower.y))
        let groups = Set(cells.map { ObjectIdentifier($0.buffer) }).count
        // Accumulation and its receiving plane share one queue/pass lifetime.
        if let queue = pass.queue, queue.operations.count + groups + (grouped ? 1 : 0) >= 1024 {
            pass.frame.flushPass(pass, final: false)
        }
        while let first = cells.firstIndex(where: { !$0.processed }) {
            let buffer = cells[first].buffer
            var instances: [Instance] = []
            for i in cells.indices where !cells[i].processed && cells[i].buffer === buffer {
                instances.append(cells[i].instance)
                cells[i].processed = true
            }
            if grouped {
                guard accumulate(instances, buffer: buffer, bounds: bounds, scissor: scissor,
                                 marksStencil: marksStencil) else { return false }
            } else {
                precondition(drawMasks != nil, "Direct glyphs require their receiving renderer.")
                guard drawMasks!(instances, buffer, bounds, scissor) else { return false }
            }
        }
        return !grouped || drawMask(bounds, scissor)
    }

    private func accumulate(_ instances: [Instance], buffer: RBBuffer,
                            bounds: CGRect, scissor: SIMD4<UInt32>, marksStencil: Bool) -> Bool {
        let depthRole: RBDepthState = pass.depthFormat.isDepthFormat ? .read : .none
        let globals: [Float] = [2 / Float(pass.viewport.width), 0, 0, -2 / Float(pass.viewport.height),
            -1 - 2 * Float(pass.viewport.minX / pass.viewport.width),
            1 + 2 * Float(pass.viewport.minY / pass.viewport.height), pass.depth]
        guard let cells = params.uploadBufferArena.copy(instances),
              let constants = globals.withUnsafeBytes({ params.uploadBufferArena.copy($0, alignment: 4) }),
              let pipeline = params.deviceResources.renderState(frame: pass.frame, shader: .glyphMaskTask,
                colorFormat: pass.colorFormat, depthFormat: pass.depthFormat, blendState: .opaque,
                sampleCount: 1, hasPassAttachments: true,
                coverageFormat: pass.coverageFormat,
                layerFormat: pass.layerFormat),
              let depth = params.deviceResources.depthStencilState(depth: depthRole,
                stencil: marksStencil ? .pathMark : .none)
        else { return false }
        let cellID = pass.frame.bufferID(cells.resource), maskID = pass.frame.bufferID(buffer)
        let globalsID = pass.frame.bufferID(constants.resource)
        let cellOffset = cells.offset, cellSize = cells.size, globalsOffset = constants.offset
        let index = pass.device.indexRegions[2]
        let indexID = pass.frame.bufferID(index.resource), indexOffset = index.offset
        let count = instances.count, resources = params.deviceResources
        pass.bufferBindings[0] = .init(identifier: globalsID, offset: globalsOffset, length: 28)
        pass.bufferBindings[1] = .init(identifier: cellID, offset: cellOffset, length: cellSize)
        pass.bufferBindings[2] = .init(identifier: maskID)
        defer {
            pass.bufferBindings[1] = .init()
            pass.bufferBindings[2] = .init()
        }

        pass.draw(.init(bounds: bounds, state: SIMD2(9, 15 << 16),
            scissor: pass.commandScissor(scissor), indexBufferID: indexID, buffers: pass.commandBuffers,
            read: depthRole == .read ? 0x28 : 8, write: marksStencil ? 9 : 8, flags: 0x40 | depthRole.rawValue,
            stencil: marksStencil ? .pathMark : .none, stencilReference: marksStencil ? 1 : 0, encode: { state in
                guard let encoder = state.renderPass?.encoder,
                      let bindings = resources.device.makeShaderBindingSet(layout: .init(bindings: [
                        .init(binding: 0, type: .storageBuffer, arrayLength: 1),
                        .init(binding: 1, type: .storageBuffer, arrayLength: 1)]))
                else { throw RBRenderQueue.EncodingFailure.unavailablePipeline }
                let mask = state.buffer(at: maskID)!
                bindings.setBuffer(state.buffer(at: cellID)!.buffer, offset: cellOffset, length: cellSize, binding: 0)
                bindings.setBuffer(mask.buffer, offset: 0, length: mask.length, binding: 1)
                encoder.setRenderPipelineState(pipeline)
                encoder.setDepthStencilState(depth)
                encoder.setStencilReferenceValue(marksStencil ? 1 : 0)
                encoder.setCullMode(.none)
                encoder.setScissorRect(.init(x: Int(scissor.x), y: Int(scissor.y), width: Int(scissor.z), height: Int(scissor.w)))
                encoder.setResource(bindings, index: 0)
                encoder.pushConstant(stages: .vertex, offset: 0, data: UnsafeRawBufferPointer(
                    start: state.buffer(at: globalsID)!.contents.advanced(by: globalsOffset), count: 28))
                encoder.drawIndexed(indexCount: 4, indexType: .uint16, indexBuffer: state.buffer(at: indexID)!.buffer,
                    indexBufferOffset: indexOffset, instanceCount: count, baseVertex: 0, baseInstance: 0)
            }))
        return true
    }

}
