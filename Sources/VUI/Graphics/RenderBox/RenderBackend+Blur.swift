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
        let dithers = options.contains(.dithersResult)
        let renderer = RBFilter.BlurRenderer(
            radii: radii,
            size: SIMD2(renderTargets.width, renderTargets.height))
        var input = renderTargets.source
        let opaqueLinear = linearColor && options.contains(.opaque) && renderTargets.colorSpace == .sRGB &&
            [.rgba8Unorm, .bgra8Unorm].contains(input.pixelFormat)
        let format: PixelFormat = opaqueLinear && input.pixelFormat == .bgra8Unorm
            ? .bgra8Unorm_srgb : linearColor ? .rgba8Unorm_srgb : renderTargets.colorFormat
        if opaqueLinear {
            // Opaque normalization consumes encoded premultiplied input
            // through the linear view, without an alpha-resolve stage.
            guard let view = input.makeTextureView(pixelFormat: format) else { return }
            input = view
        } else if linearColor {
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
            if step.completes && !linearColor && !dithers {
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
                options: step.completes ? options.subtracting(.dithersResult) : [],
                blurPass: step.axis,
                blendState: .opaque,
                color: .white,
                resampling: step.resampling,
                preparedKernel: step.kernel,
                pixelSampleScale: step.sampleScale,
                usesSRGBTransport: opaqueLinear)
            pass.end()
            guard encoded else { return }
            input = target
        }
        if linearColor {
            guard let encodedView = input.makeTextureView(
                pixelFormat: format == .bgra8Unorm_srgb ? .bgra8Unorm : .rgba8Unorm) else { return }
            if opaqueLinear && dithers {
                input = encodedView
            } else {
                let target: Texture
                if dithers {
                    guard let scratch = commandBuffer.device.makeTexture(descriptor: TextureDescriptor(
                        textureType: .type2D, pixelFormat: renderTargets.colorFormat,
                        width: renderTargets.width, height: renderTargets.height,
                        usage: [.renderTarget, .sampled])) else { return }
                    target = scratch
                } else {
                    target = renderTargets.composited
                }
                guard let pass = beginRenderPass(viewport: viewport, renderTarget: target,
                    loadAction: .clear, clearColor: .clear, useStencil: false, useMSAA: false)
                else { return }
                if let outputScissor { pass.encoder.setScissorRect(outputScissor) }
                let encoded = encodeDrawCommand(renderPass: pass,
                    shader: opaqueLinear ? .image : .filterResolveLinear,
                    stencil: .ignore, vertices: blurFrameVertices(), texture: encodedView,
                    blendState: .opaque)
                pass.end()
                guard encoded else { return }
                input = target
            }
        }
        if dithers {
            // The final Image consumes stored blur pixels, after any alpha
            // resolve, in the receiving pass's pixel coordinates.
            guard let pass = beginRenderPass(viewport: viewport,
                renderTarget: renderTargets.composited, loadAction: .clear,
                clearColor: .clear, useStencil: false, useMSAA: false) else { return }
            if let outputScissor { pass.encoder.setScissorRect(outputScissor) }
            var paint = RBFill.Image(image: GraphicsImage(texture: input, scale: 1),
                transform: .identity, tint: SIMD4(repeating: 1), usesImageAlpha: false)
            paint.flags = 2
            let constants = paint.layerConstants(window: SIMD4(0, 0, 1, 1), alpha: 1,
                sourceFormat: input.pixelFormat, scalarOutput: discardsColor,
                noiseOffset: SIMD2(Float(fragmentOutputOffset.x), Float(fragmentOutputOffset.y)))
            guard let bindings = commandBuffer.device.makeShaderBindingSet(layout: .init(bindings: [
                .init(binding: 0, type: .textureSampler, arrayLength: 1),
                .init(binding: 1, type: .storageBuffer, arrayLength: 1)])) else {
                pass.end()
                return
            }
            bindings.setTexture(input, binding: 0)
            bindings.setSamplerState(deviceResources.nearestSampler, binding: 0)
            let noise = deviceResources.gradientNoiseBuffer
            bindings.setBuffer(noise, offset: 0, length: noise.length, binding: 1)
            let encoded = constants.withUnsafeBytes {
                encodeDrawCommand(renderPass: pass, shader: .layerImage, stencil: .ignore,
                    vertices: blurFrameVertices(), texture: input, blendState: .opaque,
                    fragmentConstants: $0, bindings: bindings)
            }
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
        pixelSampleScale: Float = 0,
        usesSRGBTransport: Bool = false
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
        guard !usesSRGBTransport || deviceResources.srgbTransportBuffer != nil else { return false }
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
                | (options.contains(.dithersResult) ? 4 : 0) | (resampling << 8)
                | (Self.usesRGBA8LinearFiltering(texture) ? 128 : 0)
                | (usesSRGBTransport && [.rgba8Unorm_srgb, .bgra8Unorm_srgb].contains(texture.pixelFormat) ? 2048 : 0)
                | (usesSRGBTransport && [.rgba8Unorm_srgb, .bgra8Unorm_srgb].contains(renderPass.colorFormat) ? 4096 : 0),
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

        guard let renderState = deviceResources.renderState(frame: renderFrame,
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
                ShaderBinding(binding: 1, type: .storageBuffer, arrayLength: 1),
                ShaderBinding(binding: 2, type: .storageBuffer, arrayLength: 1)
            ])) else { return false }
        bindings.setSamplerState(deviceResources.pixelSampler, binding: 0)
        bindings.setTexture(texture, binding: 0)
        let noise = deviceResources.gradientNoiseBuffer
        bindings.setBuffer(noise, offset: 0, length: noise.length, binding: 1)
        let transport = deviceResources.srgbTransportBuffer ?? deviceResources.colorTransferBuffer ?? noise
        bindings.setBuffer(transport, offset: 0, length: transport.length, binding: 2)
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
