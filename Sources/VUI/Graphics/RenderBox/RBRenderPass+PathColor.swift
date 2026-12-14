//
//  File: RBRenderPass+PathColor.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

extension RBRenderPass {
    // Path and Stroke share the color plane. The renderer still chooses the
    // winding rule or stroke coverage, stencil action and time of submission.
    struct PathColor {
        let coverage: RBShader.AccumulatorCoverageState
        let masked: Bool
        let blend: RBBlendFunction

        private var extended: Bool { masked || blend != .normal }

        var shader: _Shader {
            if extended { return .pathBlendColorTask }
            return coverage == .evenOdd ? .pathEvenOddColorTask : .pathColorTask
        }

        func state(in pass: RBRenderPass) -> SIMD2<UInt32> {
            let blendBits = blend == .normal ? pass.blendStateBits(opaque: false) :
                (blend == .plusLighter ? 11 : blend.function) << 16
            return SIMD2(18 | (coverage.rawValue << 6), blendBits | (masked ? 16384 : 0))
        }

        func globals(_ color: RBFill.Color, bounds: CGRect, in pass: RBRenderPass,
                     shaderBlend: Bool) -> Data {
            let plane = PlaneGlobals(paint: bounds, viewport: pass.viewport, depth: pass.depth)
            var bytes = plane.data()
            let prepared = color.prepare(in: pass.colorSpace)
            withUnsafeBytes(of: prepared) { bytes.append(contentsOf: $0) }
            if extended {
                // The stroke accumulator already contains coverage. Only Path
                // applies winding or rounds a masked clear-layer store.
                var flags: UInt32 = masked ? 1 : 0
                if coverage == .evenOdd { flags |= 2 }
                if shaderBlend { flags |= 4 }
                if coverage == .stroke {
                    flags |= 8
                } else if masked, blend == .normal, pass.outputAttachment == 2, pass.layerFormat == .rgba8Unorm {
                    flags |= 16
                }
                let tail = SIMD2(blend.function, flags)
                withUnsafeBytes(of: tail) { bytes.append(contentsOf: $0) }
            }
            return bytes
        }
    }

    func makePathColorOperation(bounds plane: CGRect, color: RBFill.Color, paint: PathColor,
                                stencil: RBStencilState, params: RBRenderParams) -> RBRenderQueue.Operation? {
        let factors = paint.blend == .normal ? colorBlend : paint.blend.colorBlendState(partialCoverage: true)
        let bytes = paint.globals(color, bounds: plane, in: self, shaderBlend: factors == nil)
        guard let region = bytes.withUnsafeBytes({ params.uploadBufferArena.copy($0, alignment: 4) })
        else { return nil }
        let offset = region.offset, length = region.size
        let index = device.indexRegions[2]
        let indexOffset = index.offset
        func bindGlobals() -> UInt32 {
            let identifier = frame.bufferID(region.resource)
            bufferBindings[0] = .init(identifier: identifier, offset: offset, length: length)
            return identifier
        }

        // Stroke publishes its globals during preparation, even if creating
        // the paint pipeline fails. Path binds only after admission.
        let stroke = paint.coverage == .stroke
        let strokeGlobals = stroke ? bindGlobals() : nil
        let clip = scissor
        if stroke && clip == nil { return nil }
        let strokeIndex = stroke ? frame.bufferID(index.resource) : nil
        let resources = params.deviceResources
        guard let pipeline = resources.renderState(frame: frame, shader: paint.shader,
                colorFormat: colorFormat, depthFormat: depthFormat,
                blendState: factors ?? .opaque, sampleCount: 1, hasPassAttachments: true,
                coverageFormat: coverageFormat, layerFormat: layerFormat, colorOutput: outputAttachment),
              let depthState = resources.depthStencilState(
                depth: depthFormat.isDepthFormat ? .read : .none, stencil: stencil),
              let clip else { return nil }

        let identifier = strokeGlobals ?? bindGlobals()
        let indexID = strokeIndex ?? frame.bufferID(index.resource)
        let attachments: UInt8 = (outputAttachment == 2 ? 4 : 2) | 8 | (stencil == .none ? 0 : 1)
        return RBRenderQueue.Operation(
            bounds: plane, state: paint.state(in: self),
            scissor: commandScissor(clip), indexBufferID: indexID, buffers: commandBuffers,
            read: attachments | (paint.masked ? 0x10 : 0), write: attachments,
            flags: 0x40, stencil: stencil, stencilReference: 0, textures: commandTextures,
            encode: { state in
                guard let encoder = state.renderPass?.encoder else {
                    preconditionFailure("A color paint requires its active pass.")
                }
                let globals = state.buffer(at: identifier)!
                encoder.setRenderPipelineState(pipeline)
                encoder.setDepthStencilState(depthState)
                encoder.setStencilReferenceValue(0)
                encoder.setCullMode(.none)
                encoder.setFrontFacing(.clockwise)
                encoder.setScissorRect(ScissorRect(x: Int(clip.x), y: Int(clip.y),
                    width: Int(clip.z), height: Int(clip.w)))
                encoder.pushConstant(stages: [.vertex, .fragment], offset: 0,
                    data: UnsafeRawBufferPointer(start: globals.contents.advanced(by: offset), count: length))
                encoder.drawIndexed(indexCount: 4, indexType: .uint16,
                    indexBuffer: state.buffer(at: indexID)!.buffer, indexBufferOffset: indexOffset,
                    instanceCount: 1, baseVertex: 0, baseInstance: 0)
            })
    }
}
