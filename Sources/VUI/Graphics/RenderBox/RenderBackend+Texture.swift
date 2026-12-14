//
//  File: RenderBackend+Texture.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

extension RenderBackend {
    // Full-pass draws already use clip coordinates. A destination frame
    // instead supplies corners in drawing space, including the Y inversion.
    static func textureQuad(_ texture: Texture, source: CGRect, color: Float4,
                            destination: (frame: CGRect, transform: CGAffineTransform)? = nil) -> [_Vertex] {
        let invW = 1.0 / CGFloat(texture.width)
        let invH = 1.0 / CGFloat(texture.height)
        let u0 = Float(source.minX * invW), u1 = Float(source.maxX * invW)
        let v0 = Float(source.minY * invH), v1 = Float(source.maxY * invH)
        let frame = destination?.frame.standardized
        func vertex(right: Bool, bottom: Bool) -> _Vertex {
            let position: Float2
            if let frame, let destination {
                position = Vector2(right ? frame.maxX : frame.minX, bottom ? frame.maxY : frame.minY)
                    .applying(destination.transform).float2
            } else {
                position = (right ? 1 : -1, bottom ? -1 : 1)
            }
            return _Vertex(position: position, texcoord: (right ? u1 : u0, bottom ? v1 : v0), color: color)
        }
        let bottomLeft = vertex(right: false, bottom: true)
        let topLeft = vertex(right: false, bottom: false)
        let bottomRight = vertex(right: true, bottom: true)
        let topRight = vertex(right: true, bottom: false)
        return [bottomLeft, topLeft, bottomRight, bottomRight, topLeft, topRight]
    }

    func fullTextureVertices() -> [_Vertex] {
        [
            .init(position: (-1, -1), texcoord: (0, 1), color: (1, 1, 1, 1)),
            .init(position: (-1, 1), texcoord: (0, 0), color: (1, 1, 1, 1)),
            .init(position: (1, -1), texcoord: (1, 1), color: (1, 1, 1, 1)),
            .init(position: (1, -1), texcoord: (1, 1), color: (1, 1, 1, 1)),
            .init(position: (-1, 1), texcoord: (0, 0), color: (1, 1, 1, 1)),
            .init(position: (1, 1), texcoord: (1, 0), color: (1, 1, 1, 1))
        ]
    }

    // Inputs are resolved before a destination encoder is opened. In
    // particular, a source backend's queued work must finish before sampling.
    func copyTexture(_ texture: Texture, to target: Texture,
                     viewport: CGRect, frame: CGRect, transform: CGAffineTransform,
                     textureFrame: CGRect, loadAction: RenderPassAttachmentLoadAction = .clear,
                     scissor: ScissorRect? = nil,
                     quadraticSamplingBounds: CGRect? = nil) -> Bool {
        guard let pass = beginRenderPass(viewport: viewport, renderTarget: target,
            loadAction: loadAction, clearColor: .clear, useStencil: false, useMSAA: false)
        else { return false }
        defer { pass.end() }
        if let scissor { pass.encoder.setScissorRect(scissor) }
        return encodeTexture(renderPass: pass, texture: texture, frame: frame,
                             transform: transform, textureFrame: textureFrame,
                             blendState: .opaque, color: .white,
                             quadraticSamplingBounds: quadraticSamplingBounds)
    }

    func copyMask(_ texture: Texture, viewport: CGRect, frame: CGRect,
                  transform: CGAffineTransform, textureFrame: CGRect) -> Texture? {
        guard let target = commandBuffer.device.makeTexture(descriptor: TextureDescriptor(
            textureType: .type2D, pixelFormat: .r8Unorm,
            width: renderTargets.width, height: renderTargets.height,
            usage: [.renderTarget, .sampled])),
              copyTexture(texture, to: target, viewport: viewport, frame: frame,
                          transform: transform, textureFrame: textureFrame) else { return nil }
        return target
    }

    func publishBackdrop(_ texture: Texture, viewport: CGRect, frame: CGRect,
                         transform: CGAffineTransform, textureFrame: CGRect) -> Bool {
        guard let pass = beginBackdropComposition(viewport: viewport) else { return false }
        let copied = encodeTexture(renderPass: pass, texture: texture, frame: frame,
                                   transform: transform, textureFrame: textureFrame,
                                   blendState: .opaque, color: .white)
        pass.end()
        guard copied else { return false }
        renderTargets.switchCompositedToBackdrop()
        return true
    }

    func copyProjectiveTexture(_ texture: Texture, viewport: CGRect, sourceBounds: CGRect,
                               projection: ProjectionTransform, affine: CGAffineTransform,
                               viewportTransform: CGAffineTransform, scissor: ScissorRect?) -> Bool {
        guard let pass = beginRenderPass(viewport: viewport, renderTarget: renderTargets.source,
            loadAction: .clear, clearColor: .clear, useStencil: false, useMSAA: false)
        else { return false }
        defer { pass.end() }
        if let scissor { pass.encoder.setScissorRect(scissor) }
        return encodeProjectiveTexture(renderPass: pass, texture: texture,
                                       sourceBounds: sourceBounds, projection: projection,
                                       affine: affine, viewportTransform: viewportTransform)
    }

    @discardableResult
    func encodeTexture(renderPass: RenderCommandPass,
                       texture: Texture,
                       frame: CGRect,
                       transform: CGAffineTransform,
                       textureFrame: CGRect,
                       textureTransform: CGAffineTransform = .identity,
                       blendState: BlendState,
                       color: BackendColor,
                       usesImageAlpha: Bool = false,
                       quadraticSamplingBounds: CGRect? = nil) -> Bool {
        let color = color.float4
        let makeVertex = { (x: Scalar, y: Scalar, u: Scalar, v: Scalar) in
            let position = Vector2(x, y).applying(transform).float2
            // Reconstruct reduced filter inputs from the rasterized quad.
            // Keep its original UVs while placing the corners on the same
            // subpixel grid used for coverage.
            let raster = quadraticSamplingBounds == nil ? position :
                RBPrimitiveRaster.position(position, viewport: renderPass.viewport)
            return _Vertex(position: raster,
                           texcoord: Vector2(u, v).applying(textureTransform).float2,
                           color: color)
        }

        let invW = 1.0 / CGFloat(texture.width)
        let invH = 1.0 / CGFloat(texture.height)

        let uvMinX = textureFrame.minX * invW
        let uvMaxX = textureFrame.maxX * invW
        let uvMinY = textureFrame.minY * invH
        let uvMaxY = textureFrame.maxY * invH

        // Transform each corner once, preserving the original triangle order.
        let bottomLeft = makeVertex(frame.minX, frame.maxY, uvMinX, uvMaxY)
        let topLeft = makeVertex(frame.minX, frame.minY, uvMinX, uvMinY)
        let bottomRight = makeVertex(frame.maxX, frame.maxY, uvMaxX, uvMaxY)
        let topRight = makeVertex(frame.maxX, frame.minY, uvMaxX, uvMinY)
        let vertices = [
            bottomLeft, topLeft, bottomRight,
            bottomRight, topLeft, topRight
        ]

        if let bounds = quadraticSamplingBounds {
            bindingSet1.setSamplerState(deviceResources.pixelSampler, binding: 0)
            defer { bindingSet1.setSamplerState(deviceResources.defaultSampler, binding: 0) }
            let constants = (SIMD4<Float>(Float(bounds.minX), Float(bounds.minY),
                                          Float(bounds.maxX), Float(bounds.maxY)),
                             UInt32(Self.usesRGBA8LinearFiltering(texture) ? 128 : 0))
            return withUnsafeBytes(of: constants) {
                self.encodeDrawCommand(renderPass: renderPass,
                                       shader: .imageQuadratic,
                                       stencil: .ignore,
                                       vertices: vertices,
                                       texture: texture,
                                       blendState: blendState,
                                       fragmentConstants: $0)
            }
        }
        return self.encodeDrawCommand(renderPass: renderPass,
                                      shader: usesImageAlpha ? .imageAlpha : .image,
                                      stencil: .ignore,
                                      vertices: vertices,
                                      texture: texture,
                                      blendState: blendState)
    }

    private func encodeProjectiveTexture(
        renderPass: RenderCommandPass,
        texture: Texture,
        sourceBounds: CGRect,
        projection: ProjectionTransform,
        affine: CGAffineTransform,
        viewportTransform: CGAffineTransform
    ) -> Bool {
        let homogeneousPosition: (CGPoint) -> Float4 = { point in
            let projectedX = point.x * projection.m11
                + point.y * projection.m21
                + projection.m31
            let projectedY = point.x * projection.m12
                + point.y * projection.m22
                + projection.m32
            let projectedW = point.x * projection.m13
                + point.y * projection.m23
                + projection.m33
            let affineX = projectedX * affine.a
                + projectedY * affine.c
                + projectedW * affine.tx
            let affineY = projectedX * affine.b
                + projectedY * affine.d
                + projectedW * affine.ty
            let clipX = affineX * viewportTransform.a
                + affineY * viewportTransform.c
                + projectedW * viewportTransform.tx
            let clipY = affineX * viewportTransform.b
                + affineY * viewportTransform.d
                + projectedW * viewportTransform.ty
            return (
                Float(clipX),
                Float(clipY),
                0,
                Float(projectedW)
            )
        }
        let makeVertex = { (point: CGPoint, uv: Float2) in
            _ProjectiveVertex(
                position: homogeneousPosition(point),
                texcoord: uv,
                color: BackendColor.white.float4
            )
        }
        let topLeft = makeVertex(
            CGPoint(x: sourceBounds.minX, y: sourceBounds.minY),
            (0, 0)
        )
        let topRight = makeVertex(
            CGPoint(x: sourceBounds.maxX, y: sourceBounds.minY),
            (1, 0)
        )
        let bottomLeft = makeVertex(
            CGPoint(x: sourceBounds.minX, y: sourceBounds.maxY),
            (0, 1)
        )
        let bottomRight = makeVertex(
            CGPoint(x: sourceBounds.maxX, y: sourceBounds.maxY),
            (1, 1)
        )
        let vertices = [
            bottomLeft, topLeft, bottomRight,
            bottomRight, topLeft, topRight,
        ]

        guard let renderState = deviceResources.renderState(frame: renderFrame,
            shader: .projectiveImage,
            colorFormat: renderPass.colorFormat,
            depthFormat: renderPass.depthFormat,
            blendState: .opaque,
            sampleCount: renderPass.sampleCount
        ), let depthState = deviceResources.depthStencilState(.ignore),
           let vertexBuffer = uploadBufferArena.copy(vertices) else {
            Log.error("RenderBackend projective layer pipeline creation failed.")
            return false
        }

        let encoder = renderPass.encoder
        encoder.setRenderPipelineState(renderState)
        encoder.setDepthStencilState(depthState)
        bindingSet1.setTexture(texture, binding: 0)
        encoder.setResource(bindingSet1, index: 0)
        encoder.setCullMode(.none)
        encoder.setVertexBuffer(
            vertexBuffer.buffer,
            offset: vertexBuffer.offset,
            index: 0
        )
        encoder.draw(
            vertexStart: 0,
            vertexCount: vertices.count,
            instanceCount: 1,
            baseInstance: 0
        )
        return true
    }
}
