//
//  File: RenderBackend+Blur.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

extension RenderBackend {
    func applyBlur(
        radii: SIMD2<Float>, options: GraphicsContext.BlurOptions, viewport: CGRect,
        outputScissor: ScissorRect?,
        linearColor: Bool = false
    ) {
        let renderer = RBFilter.BlurRenderer(
            radii: radii,
            size: SIMD2(renderTargets.width, renderTargets.height))
        let format: PixelFormat = linearColor ? .rgba8Unorm_srgb : renderTargets.colorFormat
        var input = renderTargets.source
        if linearColor {
            guard
                let texture = commandBuffer.device.makeTexture(
                    descriptor: TextureDescriptor(
                        textureType: .type2D,
                        pixelFormat: format,
                        width: renderTargets.width,
                        height: renderTargets.height,
                        usage: [.renderTarget, .sampled])),
                let pass = beginRenderPass(viewport: viewport,
                                           renderTarget: texture,
                                           loadAction: .clear,
                                           clearColor: .clear,
                                           useStencil: false,
                                           useMSAA: false)
            else { return }
            let encoded = encodeDrawCommand(
                renderPass: pass,
                shader: .filterSrgbToLinear,
                stencil: .ignore,
                vertices: blurFrameVertices(),
                texture: input,
                blendState: .opaque)
            pass.end()
            guard encoded else { return }
            input = texture
        }
        while let step = renderer.nextPass() {
            let target: Texture
            if step.completes && !linearColor {
                target = renderTargets.composited
            } else {
                guard
                    let scratch = commandBuffer.device.makeTexture(
                        descriptor: TextureDescriptor(
                            textureType: .type2D,
                            pixelFormat: format,
                            width: step.size.x,
                            height: step.size.y,
                            usage: [.renderTarget, .sampled]))
                else { return }
                target = scratch
            }
            let passViewport = CGRect(
                x: 0, y: 0, width: step.size.x, height: step.size.y)
            guard
                let pass = beginRenderPass(viewport: passViewport,
                                           renderTarget: target,
                                           loadAction: .clear,
                                           clearColor: .clear,
                                           useStencil: false,
                                           useMSAA: false)
            else { return }
            if step.completes, let outputScissor {
                pass.encoder.setScissorRect(outputScissor)
            }
            let textureFrame = CGRect(
                x: 0, y: 0,
                width: CGFloat(step.size.x) * CGFloat(step.sampleScale),
                height: CGFloat(step.size.y) * CGFloat(step.sampleScale))
            let encoded = encodeBlurFilter(
                renderPass: pass,
                texture: input,
                textureFrame: textureFrame,
                variance: 0,
                options: step.completes ? options : [],
                blurPass: step.axis,
                blendState: .opaque,
                color: .white,
                resampling: step.resampling,
                preparedKernel: step.kernel,
                pixelSampleScale: step.sampleScale)
            pass.end()
            guard encoded else { return }
            input = target
        }
        if linearColor {
            guard
                let encodedView = input.makeTextureView(
                    pixelFormat: .rgba8Unorm),
                let pass = beginRenderPass(
                    viewport: viewport,
                    renderTarget: renderTargets.composited,
                    loadAction: .clear,
                    clearColor: .clear,
                    useStencil: false,
                    useMSAA: false)
            else { return }
            if let outputScissor { pass.encoder.setScissorRect(outputScissor) }
            let encoded = encodeDrawCommand(
                renderPass: pass,
                shader: .filterResolveLinear,
                stencil: .ignore,
                vertices: blurFrameVertices(),
                texture: encodedView,
                blendState: .opaque)
            pass.end()
            guard encoded else { return }
        }
        renderTargets.switchSourceToComposited()
    }

    private func blurFrameVertices() -> [_Vertex] {
        [
            .init(position: (-1, -1), texcoord: (0, 1), color: (1, 1, 1, 1)),
            .init(position: (-1, 1), texcoord: (0, 0), color: (1, 1, 1, 1)),
            .init(position: (1, -1), texcoord: (1, 1), color: (1, 1, 1, 1)),
            .init(position: (1, -1), texcoord: (1, 1), color: (1, 1, 1, 1)),
            .init(position: (-1, 1), texcoord: (0, 0), color: (1, 1, 1, 1)),
            .init(position: (1, 1), texcoord: (1, 0), color: (1, 1, 1, 1))
        ]
    }

    func encodeBlurFilter(
        renderPass: RenderCommandPass,
        texture: Texture,
        textureFrame: CGRect,
        variance: Float,
        options: GraphicsContext.BlurOptions,
        blurPass: Int,
        blendState: BlendState,
        color: BackendColor,
        linearOutput: Bool = false,
        resampling: UInt32 = 0,
        preparedKernel: RBFilter.NarrowBlurKernel? = nil,
        pixelSampleScale: Float = 0
    ) -> Bool {
        struct PushConstant {
            var offsets0: SIMD4<Float>
            var offsets1: SIMD4<Float>
            var weights0: SIMD4<Float>
            var weights1: SIMD4<Float>
            var resolution: Float2
            var direction: Float2
            var pairCount: UInt32
            var outputOptions: UInt32
            var noiseOffset: Float2
            var pixelSampleScale: Float
        }
        var cachedKernel = RBFilter.NarrowBlurKernel()
        let kernel =
            preparedKernel
            ?? (resampling == 0 ? cachedKernel.get(variance) : cachedKernel)
        let blurDirection: Float2 = blurPass % 2 == 0 ? (1, 0) : (0, 1)
        let blurParameters = PushConstant(
            offsets0: kernel.offsets.lowHalf,
            offsets1: kernel.offsets.highHalf,
            weights0: kernel.weights.lowHalf,
            weights1: kernel.weights.highHalf,
            resolution: (Float(texture.width), Float(texture.height)),
            direction: blurDirection,
            pairCount: kernel.pairCount,
            outputOptions: (linearOutput ? 1 : 0)
                | (options.contains(.opaque) ? 2 : 0)
                | (options.contains(.dithersResult) ? 4 : 0) | (resampling << 8),
            noiseOffset: (Float(fragmentOutputOffset.x),
                          Float(fragmentOutputOffset.y)),
            pixelSampleScale: pixelSampleScale)

        let invW = 1.0 / CGFloat(texture.width)
        let invH = 1.0 / CGFloat(texture.height)
        let uvMinX = Float(textureFrame.minX * invW)
        let uvMaxX = Float(textureFrame.maxX * invW)
        let uvMinY = Float(textureFrame.minY * invH)
        let uvMaxY = Float(textureFrame.maxY * invH)
        let color = color.float4
        let makeVertex = { x, y, u, v in
            _Vertex(position: (x, y), texcoord: (u, v), color: color)
        }
        // Reuse corners without changing the six-vertex triangle order.
        let bottomLeft = makeVertex(-1, -1, uvMinX, uvMaxY)
        let topLeft = makeVertex(-1,  1, uvMinX, uvMinY)
        let bottomRight = makeVertex( 1, -1, uvMaxX, uvMaxY)
        let topRight = makeVertex( 1,  1, uvMaxX, uvMinY)
        let vertices = [
            bottomLeft, topLeft, bottomRight,
            bottomRight, topLeft, topRight
        ]

        guard let renderState = deviceResources.renderState(
            shader: .filterBlur,
            colorFormat: renderPass.colorFormat,
            depthFormat: renderPass.depthFormat,
            blendState: blendState,
            sampleCount: renderPass.sampleCount) else {
            Log.err("RenderBackend error: deviceResources.renderState failed.")
            return false
        }
        guard let depthState = deviceResources.depthStencilState(.ignore) else {
            Log.err("RenderBackend error: deviceResources.depthStencilState failed.")
            return false
        }
        guard let vertexBuffer = uploadBufferArena.copy(vertices) else {
            Log.err("RenderBackend error: _makeBuffer failed.")
            return false
        }

        let encoder = renderPass.encoder
        encoder.setRenderPipelineState(renderState)
        encoder.setDepthStencilState(depthState)

        guard let bindings = commandBuffer.device.makeShaderBindingSet(
            layout: ShaderBindingSetLayout(bindings: [
                ShaderBinding(binding: 0, type: .textureSampler, arrayLength: 1),
                ShaderBinding(binding: 1, type: .storageBuffer, arrayLength: 1)
            ])) else { return false }
        bindings.setSamplerState(deviceResources.pixelSampler, binding: 0)
        bindings.setTexture(texture, binding: 0)
        let noise = deviceResources.gradientNoiseBuffer
        bindings.setBuffer(noise, offset: 0, length: noise.length, binding: 1)
        encoder.setResource(bindings, index: 0)

        withUnsafeBytes(of: blurParameters) {
            encoder.pushConstant(stages: .fragment, offset: 0, data: $0)
        }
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
