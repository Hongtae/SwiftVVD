//
//  File: RenderBackend+CustomShader.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

extension RenderBackend {
    func prepareCustomImages(_ closure: RBCustomShader.Closure) -> [Result<RBTexture.Owner, any Error>] {
        finish()
        let params = RBRenderParams(frame: renderFrame, commandBuffer: commandBuffer,
            deviceResources: deviceResources, uploadBufferArena: uploadBufferArena,
            format: renderTargets.colorFormat,
            size: SIMD2(Int32(renderTargets.width), Int32(renderTargets.height)),
            colorSpace: renderTargets.colorSpace, workingColorSpace: renderTargets.colorSpace)
        return renderFrame.withQueueContext { closure.prepare(params) }
    }

    enum CustomShaderResult {
        case queued, encoded, rejectedArguments, unavailable, failed

        // Rejected arguments and unavailable functions consume the draw.
        // Retrying another geometry path cannot repair either condition.
        var handled: Bool { self != .failed }
    }

    func encodeCustomShaderCommand(
        renderPass: RenderCommandPass,
        closure: RBCustomShader.Closure,
        preparedImages: [Result<RBTexture.Owner, any Error>],
        options: Shader.Options,
        usage: Shader.UsageType,
        boundingRect: CGRect,
        sourceTexture: Texture?,
        stencil: _Stencil,
        vertices: [_Vertex],
        blendState: BlendState,
        drawingContext: RBShader.DrawingContext? = nil,
        fragmentOutputOffset: CGPoint? = nil,
        primitiveCoverage: [SIMD4<Float>]? = nil,
        primitiveIndexDraws: [(region: RBBufferRegion, count: Int)]? = nil,
        customFill: RBFill.Custom? = nil
    ) -> CustomShaderResult {
        renderFrame.recordCustomShader(renderPass: renderPass,
            deviceResources: deviceResources, uploadBufferArena: uploadBufferArena,
            preparedImages: preparedImages,
            closure: closure, dithersColor: customFill?.dithersColor ?? options.contains(.dithersColor),
            usage: usage, boundingRect: boundingRect,
            sourceTexture: sourceTexture, stencil: stencil, vertices: vertices, blendState: blendState,
            drawingContext: drawingContext, fragmentOutputOffset: fragmentOutputOffset ?? self.fragmentOutputOffset,
            primitiveCoverage: primitiveCoverage, primitiveIndexDraws: primitiveIndexDraws, customFill: customFill)
    }
}
