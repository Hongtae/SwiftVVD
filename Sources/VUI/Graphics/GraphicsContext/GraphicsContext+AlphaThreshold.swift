//
//  File: GraphicsContext+AlphaThreshold.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

extension GraphicsContext {
    @discardableResult
    func applyAlphaThresholdFilter(_ effect: RBAlphaThresholdEffect, sourceBounds: CGRect? = nil,
                                   normalized: Bool = true) -> Bool {
        let frame = CGRect(x: -contentOffset.x, y: -contentOffset.y,
            width: viewport.width / contentScaleFactor, height: viewport.height / contentScaleFactor)
        guard let pass = beginRenderPass(viewport: viewport, renderTarget: renderTargets.composited,
            loadAction: .clear, clearColor: .clear, useStencil: false, useMSAA: false) else { return false }
        let bounds = effect.bounds(sourceBounds ?? frame).intersectionBounds(frame).intersectionBounds(deviceClipBoundingRect)
        if bounds.isNull || bounds.isEmpty {
            pass.end()
            renderTargets.switchSourceToComposited()
            return true
        }
        let pixels = bounds.offsetBy(dx: contentOffset.x, dy: contentOffset.y)
            .applying(CGAffineTransform(scaleX: contentScaleFactor, y: contentScaleFactor)).integral
            .intersectionBounds(viewport)
        pass.encoder.setScissorRect(ScissorRect(x: Int(pixels.minX), y: Int(pixels.minY),
            width: Int(pixels.width), height: Int(pixels.height)))
        let encoded = encodeAlphaThresholdFilter(renderPass: pass, frame: frame,
            texture: sourceTexture, textureFrame: viewport, effect: effect,
            blendState: .opaque, color: .white, normalized: normalized)
        pass.end()
        guard encoded else { return false }
        renderTargets.switchSourceToComposited()
        return true
    }

    func encodeAlphaThresholdFilter(renderPass: RenderCommandPass,
                                 frame: CGRect,
                                 texture: Texture,
                                 textureFrame: CGRect,
                                 effect: RBAlphaThresholdEffect,
                                 blendState: BlendState,
                                 color: BackendColor,
                                 normalized: Bool = false,
                                 sampler: SamplerState? = nil) -> Bool {
        let invW = 1.0 / CGFloat(texture.width)
        let invH = 1.0 / CGFloat(texture.height)
        let uvMinX = Float(textureFrame.minX * invW)
        let uvMaxX = Float(textureFrame.maxX * invW)
        let uvMinY = Float(textureFrame.minY * invH)
        let uvMaxY = Float(textureFrame.maxY * invH)

        let color = color.float4
        let makeVertex = { (x: Scalar, y: Scalar, u: Float, v: Float) in
            _Vertex(position: Vector2(x, y).applying(self.viewTransform).float2,
                    texcoord: (u, v),
                    color: color)
        }
        let frame = frame.standardized
        // Reuse corners without changing the six-vertex triangle order.
        let bottomLeft = makeVertex(frame.minX, frame.maxY, uvMinX, uvMaxY)
        let topLeft = makeVertex(frame.minX, frame.minY, uvMinX, uvMinY)
        let bottomRight = makeVertex(frame.maxX, frame.maxY, uvMaxX, uvMaxY)
        let topRight = makeVertex(frame.maxX, frame.minY, uvMaxX, uvMinY)
        let vertices = [
            bottomLeft, topLeft, bottomRight,
            bottomRight, topLeft, topRight
        ]

        let shader: _Shader = .filterAlphaThreshold
        guard let renderState = deviceResources.renderState(frame: drawingBackend.renderFrame,
            shader: shader,
            colorFormat: renderPass.colorFormat,
            depthFormat: renderPass.depthFormat,
            blendState: blendState,
            sampleCount: renderPass.sampleCount)
        else {
            Log.err("GraphicsContext error: deviceResources.renderState failed.")
            return false
        }
        guard let depthState = deviceResources.depthStencilState(.ignore) else {
            Log.err("GraphicsContext error: deviceResources.depthStencilState failed.")
            return false
        }
        guard let vertexBuffer = self.makeBuffer(vertices) else {
            Log.err("GraphicsContext error: _makeBuffer failed.")
            return false
        }

        let encoder = renderPass.encoder
        encoder.setRenderPipelineState(renderState)
        encoder.setDepthStencilState(depthState)

        if drawingBackend.colorMatrixBindings == nil {
            drawingBackend.colorMatrixBindings = deviceResources.makeColorMatrixBindings()
        }
        guard let bindings = drawingBackend.colorMatrixBindings,
              let buffer = drawingBackend.colorInfo.makeBuffer(device: commandBuffer.device) else { return false }
        bindings.setBuffer(buffer, offset: 0, length: 16, binding: 1)
        if let sampler { bindings.setSamplerState(sampler, binding: 0) }
        defer {
            if sampler != nil {
                bindings.setSamplerState(deviceResources.defaultSampler, binding: 0)
            }
        }
        bindings.setTexture(texture, binding: 0)
        encoder.setResource(bindings, index: 0)

        let rgba = effect.color.components
        let alpha = Float(Float16(rgba.w))
        let tint = SIMD4(Float(Float16(Float(Float16(rgba.x)) * alpha)),
                         Float(Float16(Float(Float16(rgba.y)) * alpha)),
                         Float(Float16(Float(Float16(rgba.z)) * alpha)), alpha)
        let data = (tint, effect.scale, effect.bias, UInt32(effect.maximum == .infinity ? 1 : 0), UInt32(normalized ? 1 : 0))
        withUnsafeBytes(of: data) { encoder.pushConstant(stages: .fragment, offset: 0, data: $0) }
        encoder.setCullMode(.none)
        encoder.setVertexBuffer(
            vertexBuffer.buffer,
            offset: vertexBuffer.offset,
            index: 0
        )
        encoder.draw(vertexStart: 0,
                     vertexCount: vertices.count,
                     instanceCount: 1,
                     baseInstance: 0)
        return true
    }
}
