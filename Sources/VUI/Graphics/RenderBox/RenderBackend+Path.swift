//
//  File: RenderBackend+Path.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

extension RenderBackend {
    struct PathSource {
        let coverage: RBCoverage.Path
        let color: RecordedColor
    }

    func renderPathSource(_ coverage: RBCoverage.Path, color: RecordedColor,
                          coordinates: DrawingCoordinates) -> Bool {
        let target = renderTargets.source
        guard target.pixelFormat == .rgba8Unorm, renderTargets.colorSpace == .sRGB,
              target.width <= Int(Int32.max), target.height <= Int(Int32.max) else { return false }
        let viewport = coordinates.viewport
        let pixels = coordinates.transform.concatenating(coordinates.viewTransform)
            .concatenating(CGAffineTransform(a: viewport.width * 0.5, b: 0,
                c: 0, d: -viewport.height * 0.5, tx: viewport.midX, ty: viewport.midY))
        let item = RBDisplayList.GenericItem(coverage: coverage,
            fill: RBFill.Color(value: color), transform: .identity, clip: nil)
        let options = RBDisplayList.RenderingOptions(transform: .identity, pixels: pixels,
            opacity: 1, viewport: viewport)
        guard item.canRenderPath(options: options) else { return false }
        let layer = RBDisplayList.Layer(flags: 0x100)
        layer.appendItem(item)
        finish()
        guard let pass = beginRenderPass(viewport: viewport, renderTarget: target,
            loadAction: .clear, clearColor: .clear, useStencil: false, useMSAA: false) else { return false }
        pass.end()
        let bounds = RBBounds(RBRect(viewport))
        let params = RBRenderParams(frame: renderFrame, commandBuffer: commandBuffer,
            deviceResources: deviceResources, uploadBufferArena: uploadBufferArena,
            format: target.pixelFormat, size: SIMD2(Int32(target.width), Int32(target.height)),
            colorSpace: renderTargets.colorSpace, workingColorSpace: renderTargets.colorSpace)
        let renderable = RBDisplayList.Renderable(layer: layer, options: options,
            bounds: bounds, origin: bounds.origin)
        // Coverage and premultiplied paint meet in the task's Color draw;
        // storing the unmasked paint first would quantize it before coverage.
        return RBDisplayList.render(renderable, params: params, textureFactory: { target }) == .rendered
    }

    func renderPathLayerPaint(_ source: PathSource, coordinates: DrawingCoordinates,
                              target: Texture) -> Bool {
        device.withQueueContext {
            guard target.pixelFormat == .rgba8Unorm,
                  let backdrop = commandBuffer.device.makeTexture(descriptor: TextureDescriptor(
                    textureType: .type2D, pixelFormat: target.pixelFormat,
                    width: target.width, height: target.height, usage: [.renderTarget])),
                  let pass = RBRenderPass(frame: renderFrame, commandBuffer: commandBuffer,
                    backdrop: backdrop, viewport: coordinates.viewport,
                    deviceResources: deviceResources, uploadBufferArena: uploadBufferArena,
                    initialState: .clear, extraAttachments: [.coverage, .stencil],
                    colorSpace: renderTargets.colorSpace) else { return false }
            // The grouped Color draw targets the layer attachment, whose
            // Half fragment output also determines fixed-function blend rounding.
            let layerTarget = RBTexture(texture: target, colorSpace: renderTargets.colorSpace)
            layerTarget.ownerContext = device
            pass.setAttachment(.layer, texture: layerTarget)
            pass.descriptor.value.colorAttachments[2].loadAction = .load
            // Loading an external target preserves pixels outside this paint.
            pass.readMask |= 0x04
            pass.descriptor.value.colorAttachments[2].storeAction = .store
            pass.pushLayer()
            pass.scale = 1
            defer {
                pass.popLayer()
                pass.finish()
            }
            let viewport = coordinates.viewport
            let pixels = coordinates.transform.concatenating(coordinates.viewTransform)
                .concatenating(CGAffineTransform(a: viewport.width * 0.5, b: 0,
                    c: 0, d: -viewport.height * 0.5, tx: viewport.midX, ty: viewport.midY))
            let params = RBRenderParams(frame: renderFrame, commandBuffer: commandBuffer,
                deviceResources: deviceResources, uploadBufferArena: uploadBufferArena,
                format: target.pixelFormat, size: SIMD2(Int32(target.width), Int32(target.height)),
                colorSpace: renderTargets.colorSpace, workingColorSpace: renderTargets.colorSpace)
            guard let renderer = RBPathImmediateRenderer(coverage: source.coverage, transform: pixels,
                pass: pass, arena: uploadBufferArena) else { return false }
            return renderer.render(RBFill.Color(value: source.color), params: params)
        }
    }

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
        guard let pipelineState = deviceResources.renderState(frame: renderFrame,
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
