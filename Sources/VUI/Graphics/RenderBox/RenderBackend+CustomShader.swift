//
//  File: RenderBackend+CustomShader.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

extension RenderBackend {
    enum CustomShaderResult {
        case queued, encoded, rejectedArguments, unavailable, failed

        // Rejected arguments and unavailable functions consume the draw.
        // Retrying another geometry path cannot repair either condition.
        var handled: Bool { self != .failed }
    }

    func encodeCustomShaderCommand(
        renderPass: RenderCommandPass,
        closure: RBCustomShader.Closure,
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
            closure: closure, dithersColor: customFill?.dithersColor ?? options.contains(.dithersColor),
            usage: usage, boundingRect: boundingRect,
            sourceTexture: sourceTexture, stencil: stencil, vertices: vertices, blendState: blendState,
            drawingContext: drawingContext, fragmentOutputOffset: fragmentOutputOffset ?? self.fragmentOutputOffset,
            primitiveCoverage: primitiveCoverage, primitiveIndexDraws: primitiveIndexDraws, customFill: customFill)
    }
}
