//
//  File: RenderBackend+Path.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

extension RenderBackend {
    func encodeStencilPathFillCommand(
        renderPass: RenderCommandPass,
        path: Path,
        pathTransform: CGAffineTransform? = nil,
        coordinates: DrawingCoordinates
    ) -> Bool {
        if path.isEmpty { return false }

        let transform = coordinates.transform.concatenating(coordinates.viewTransform)
        let geometry = pathGeometryScratch.makeGeometry(
            path: path,
            transform: transform,
            pathTransform: pathTransform,
            viewport: coordinates.viewport
        )
        return encodeStencilPathFillCommand(renderPass: renderPass, geometry: geometry)
    }

    func encodeStencilPathFillCommand(
        renderPass: RenderCommandPass,
        geometry: StencilPathFillGeometry
    ) -> Bool {
        if geometry.vertices.count < 3 { return false }
        if geometry.triangleIndices.isEmpty { return false }

        guard let vertexBuffer = self.uploadBufferArena.copy(geometry.vertices) else {
            Log.err("GraphicsContext error: _makeBuffer failed.")
            return false
        }
        guard let indexBuffer = self.uploadBufferArena.copy(geometry.triangleIndices) else {
            Log.err("GraphicsContext error: _makeBuffer failed.")
            return false
        }

        // pipeline states for generate polygon winding numbers
        guard let pipelineState = deviceResources.renderState(
            shader: .stencil,
            colorFormat: renderPass.colorFormat,
            depthFormat: renderPass.depthFormat,
            blendState: BlendState(writeMask: []),
            sampleCount: renderPass.sampleCount) else {
            Log.err("GraphicsContext error: deviceResources.renderState failed.")
            return false
        }
        guard let depthState = deviceResources.depthStencilState(.makeFill) else {
            Log.err("GraphicsContext error: deviceResources.depthStencilState failed.")
            return false
        }

        let encoder = renderPass.encoder

        // pass1: Generate polygon winding numbers to stencil buffer
        encoder.setRenderPipelineState(pipelineState)
        encoder.setDepthStencilState(depthState)

        encoder.setCullMode(.none)
        encoder.setVertexBuffer(
            vertexBuffer.buffer,
            offset: vertexBuffer.offset,
            index: 0
        )
        encoder.drawIndexed(indexCount: geometry.indexCount,
                            indexType: .uint32,
                            indexBuffer: indexBuffer.buffer,
                            indexBufferOffset: indexBuffer.offset,
                            instanceCount: 1,
                            baseVertex: 0,
                            baseInstance: 0)
        return true
    }
}
