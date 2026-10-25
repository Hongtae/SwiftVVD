//
//  File: RBGlyphMaskRenderer.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

struct RBGlyphMaskRenderer {
    typealias Instance = RBGlyphRenderer.Instance

    unowned let pass: RBRenderPass
    let params: RBRenderParams

    func render(_ glyphs: RBCoverage.Glyphs, transform: CGAffineTransform,
                alpha: Float, inverse: Bool, first: Bool) -> Bool {
        let restricted = inverse && !first
        let marksStencil = restricted && pass.depthFormat.isStencilFormat
        return RBGlyphRenderer(pass: pass, params: params).render(glyphs, transform: transform,
            grouped: true, marksStencil: marksStencil) { bounds, scissor in
                // Inverse intersections preserve prior coverage outside cells.
                // Initial clips publish across the receiving pass bounds.
                let plane = restricted ? bounds : CGRect(x: Int(pass.bounds.origin.x), y: Int(pass.bounds.origin.y),
                    width: Int(pass.bounds.size.x), height: Int(pass.bounds.size.y))
                return publish(bounds: plane, alpha: alpha, inverse: inverse, first: first,
                               scissor: scissor, resetsStencil: marksStencil)
            }
    }

    private func publish(bounds: CGRect, alpha: Float, inverse: Bool, first: Bool,
                         scissor: SIMD4<UInt32>, resetsStencil: Bool) -> Bool {
        let sx = 2 / Float(pass.viewport.width), sy = -2 / Float(pass.viewport.height)
        let x = Float(bounds.origin.x) - Float(pass.viewport.minX)
        let y = Float(bounds.origin.y) - Float(pass.viewport.minY)
        let globals: [Float] = [Float(bounds.width) * sx, -0.0, 0, Float(bounds.height) * sy,
            Float(-1).addingProduct(x, sx), Float(1).addingProduct(y, sy), pass.depth]
        var bytes = globals.withUnsafeBytes { Data($0) }
        let tail: [UInt32] = [0x7fff_ffff, 4, UInt32(Float16(alpha).bitPattern),
                             (inverse ? 1 : 0) | (first ? 0 : 2)]
        bytes.append(tail.withUnsafeBytes { Data($0) })
        let writesDepth = pass.clipDepthState == .write && pass.depthFormat.isDepthFormat
        guard let region = bytes.withUnsafeBytes({ params.uploadBufferArena.copy($0, alignment: 4) }),
              let pipeline = params.deviceResources.renderState(
                shader: writesDepth ? .glyphCoverageDepthTask : .glyphCoverageTask,
                colorFormat: pass.colorFormat, depthFormat: pass.depthFormat, blendState: .opaque,
                sampleCount: 1, hasPassAttachments: true, layerFormat: pass.descriptor.layerFormat),
              let depth = params.deviceResources.depthStencilState(depth: writesDepth ? .write : .none,
                stencil: resetsStencil ? .pathReset : .none)
        else { return false }
        let identifier = pass.frame.bufferID(region.resource), offset = region.offset, length = region.size
        let index = pass.device.indexRegions[2]
        let indexID = pass.frame.bufferID(index.resource), indexOffset = index.offset
        pass.bufferBindings[0] = .init(identifier: identifier, offset: offset, length: length)
        if pass.queue == nil { pass.queue = pass.frame.acquireQueue() }
        pass.queue!.operations.append(.init(bounds: bounds,
            state: SIMD2(17, UInt32(inverse ? (first ? 21 : 22) : (first ? 19 : 20)) << 16),
            scissor: pass.commandScissor(scissor), indexBufferID: indexID, buffers: pass.commandBuffers,
            read: 8 | (first ? 0 : 0x10) | (writesDepth ? 0x20 : 0) | (resetsStencil ? 1 : 0),
            write: 0x18 | (writesDepth ? 0x20 : 0) | (resetsStencil ? 1 : 0), flags: writesDepth ? 0x42 : 0x40,
            stencil: resetsStencil ? .pathReset : .none,
            encode: { state in
                guard let encoder = state.renderPass?.encoder else {
                    preconditionFailure("Glyph coverage requires its active pass.")
                }
                encoder.setRenderPipelineState(pipeline)
                encoder.setDepthStencilState(depth)
                encoder.setStencilReferenceValue(0)
                encoder.setCullMode(.none)
                encoder.setScissorRect(.init(x: Int(scissor.x), y: Int(scissor.y), width: Int(scissor.z), height: Int(scissor.w)))
                encoder.pushConstant(stages: [.vertex, .fragment], offset: 0, data: UnsafeRawBufferPointer(
                    start: state.buffer(at: identifier)!.contents.advanced(by: offset), count: length))
                encoder.drawIndexed(indexCount: 4, indexType: .uint16, indexBuffer: state.buffer(at: indexID)!.buffer,
                    indexBufferOffset: indexOffset, instanceCount: 1, baseVertex: 0, baseInstance: 0)
            }))
        return true
    }
}

extension RBDisplayList.GenericClip where Coverage == RBCoverage.Glyphs {
    func canRenderCoverage() -> Bool {
        let linear = SIMD4(Double(transform.a), -Double(transform.b), Double(transform.c), -Double(transform.d))
        return mode <= 1 && alpha.isFinite && (0...1).contains(alpha) &&
            coverage.mode == 0 && coverage.renderingStyle == 0x43d &&
            RBDisplayList.Style.isFiniteInvertible(transform) &&
            abs(transform.a * transform.d - transform.b * transform.c) <= 20000 &&
            coverage.positions.allSatisfy { $0.x.isFinite && $0.y.isFinite } &&
            coverage.font?.backend.supportsBitmap(linear: linear) == true
    }

    func renderCoverage(in pass: RBRenderPass, offset: SIMD2<Int32>, first: Bool,
                        params: RBRenderParams) -> Bool {
        var pixels = transform
        pixels.tx += CGFloat(offset.x)
        pixels.ty += CGFloat(offset.y)
        return RBGlyphMaskRenderer(pass: pass, params: params).render(coverage, transform: pixels,
            alpha: alpha, inverse: mode == 1, first: first)
    }
}
