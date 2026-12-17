//
//  File: RenderBackend+Mask.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

extension RenderBackend {
    func receivingPrimitiveClipMask(_ primitive: FilledPrimitive, bounds: CGRect,
                                    inverse: Bool, coordinates: DrawingCoordinates,
                                    receiver: StyleRasterReceiver) -> Texture? {
        let original = receiver.coordinates
        let raster = DrawingCoordinates(transform: coordinates.transform,
            viewTransform: original.viewTransform, viewport: original.viewport,
            contentOffset: original.contentOffset,
            contentScaleFactor: original.contentScaleFactor,
            userToDeviceScale: original.userToDeviceScale)
        guard let mask = commandBuffer.device.makeTexture(descriptor: TextureDescriptor(
            textureType: .type2D, pixelFormat: .r16Float,
            width: receiver.size.x, height: receiver.size.y,
            usage: [.renderTarget, .sampled])),
              let pass = beginRenderPass(viewport: original.viewport, renderTarget: mask,
                loadAction: .clear, clearColor: inverse ? .white : .clear,
                useStencil: false, useMSAA: false) else { return nil }
        let pixels = CGAffineTransform(translationX: original.contentOffset.x,
                                      y: original.contentOffset.y)
            .concatenating(CGAffineTransform(scaleX: original.contentScaleFactor,
                                              y: original.contentScaleFactor))
            .concatenating(CGAffineTransform(translationX: original.viewport.minX,
                                              y: original.viewport.minY))
        let region = bounds.applying(pixels).integral.intersectionBounds(original.viewport)
        if !region.isNull, !region.isEmpty {
            pass.encoder.setScissorRect(ScissorRect(x: Int(region.minX), y: Int(region.minY),
                width: Int(region.width), height: Int(region.height)))
        }
        let encoded = encodePrimitive(renderPass: pass, primitive: primitive,
            transform: coordinates.transform,
            blendState: inverse ? Self.maskIntersectionBlendState(inverse: true) : .opaque,
            clipBounds: bounds, mayDiscardAlpha: false, requiresClipCoverage: true,
            coordinates: raster).succeeded
        pass.end()
        guard encoded,
              let target = commandBuffer.device.makeTexture(descriptor: TextureDescriptor(
                textureType: .type2D, pixelFormat: .r16Float,
                width: renderTargets.width, height: renderTargets.height,
                usage: [.renderTarget, .sampled])) else { return nil }
        // Rasterize in the receiving pass first. Moving the distance shader
        // into a padded allocation would change its derivative quad partners.
        let frame = CGRect(origin: -original.contentOffset,
            size: original.viewport.size / original.contentScaleFactor)
        return copyTexture(mask, to: target, viewport: coordinates.viewport,
            frame: frame, transform: coordinates.viewTransform,
            textureFrame: original.viewport) ? target : nil
    }

    // A hard scissor owns complete pixels. Apply it to resolved color or
    // coverage before either texture is consumed by filters or composition.
    func endSourcePass(_ pass: RenderCommandPass, scissor: ScissorRect?,
                       target: Texture) -> Bool {
        pass.end()
        guard pass.sampleCount > 1, let scissor else { return true }
        let clip = CGRect(x: scissor.x, y: scissor.y, width: scissor.width, height: scissor.height)
        if clip.contains(pass.viewport) { return true }
        return applyMask(to: target, mask: deviceResources.defaultMaskTexture,
                         viewport: pass.viewport, clip: clip)
    }

    func applyMask(to texture: Texture, mask: Texture, viewport: CGRect,
                   clip: CGRect?) -> Bool {
        var hasMask = mask !== self.deviceResources.defaultMaskTexture
        var texture = texture
        if !hasMask && clip == nil {
            return true
        }
        // Keep the mask at its original precision through multiplication.
        // A normalized attachment can quantize a blend factor before applying it.
        let normalized = texture.pixelFormat == .rgba8Unorm &&
            viewport == CGRect(x: 0, y: 0, width: texture.width, height: texture.height) &&
            mask.dimensions == texture.dimensions
        if hasMask, mask.pixelFormat == .r16Float, texture === renderTargets.source,
           texture.pixelFormat == .rgba16Float || normalized {
            guard let pass = beginRenderPass(viewport: viewport,
                renderTarget: renderTargets.composited, loadAction: .dontCare,
                clearColor: .clear, useStencil: false, useMSAA: false) else { return false }
            let encoded = encodeBlendTexturesCommand(renderPass: pass,
                source: texture, backdrop: mask, textureFrame: viewport,
                shader: normalized ? .applyMaskUnorm8 : .applyMaskHalf, color: BackendColor.white.float4)
            pass.end()
            guard encoded else { return false }
            renderTargets.switchSourceToComposited()
            texture = renderTargets.source
            hasMask = false
            if clip == nil { return true }
        }
        let width = self.renderTargets.width
        let height = self.renderTargets.height
        let fullViewport = CGRect(x: 0, y: 0, width: width, height: height)
        guard let renderPass = self.beginRenderPass(
            viewport: fullViewport,
            renderTarget: texture,
            loadAction: .load,
            clearColor: .clear,
            useStencil: false,
            useMSAA: false
        ) else {
            return false
        }
        defer { renderPass.end() }
        if hasMask {
            guard self.encodeMaskQuad(
                renderPass: renderPass,
                texture: mask,
                shader: .rcImage,
                opacity: 1,
                blendState: Self.maskIntersectionBlendState(inverse: false)
            ) else { return false }
        }
        if let clip {
            // Clear rejected source pixels before destination-dependent blending.
            let extent = CGRect(x: 0, y: 0, width: width, height: height)
            let intersection = clip.intersectionBounds(extent)
            let rejected: [CGRect]
            if intersection.isNull || intersection.isEmpty {
                rejected = [extent]
            } else {
                rejected = [CGRect(x: 0, y: 0, width: extent.width, height: intersection.minY),
                    CGRect(x: 0, y: intersection.maxY, width: extent.width, height: extent.height - intersection.maxY),
                    CGRect(x: 0, y: intersection.minY, width: intersection.minX, height: intersection.height),
                    CGRect(x: intersection.maxX, y: intersection.minY, width: extent.width - intersection.maxX, height: intersection.height)]
            }
            let vertices = [Float2(-1, -1), Float2(-1, 1), Float2(1, -1),
                            Float2(1, -1), Float2(-1, 1), Float2(1, 1)].map {
                _Vertex(position: $0, texcoord: (0, 0), color: (0, 0, 0, 0))
            }
            for rect in rejected where !rect.isEmpty {
                renderPass.encoder.setScissorRect(ScissorRect(x: Int(rect.minX), y: Int(rect.minY),
                    width: Int(rect.width), height: Int(rect.height)))
                guard encodeDrawCommand(renderPass: renderPass, shader: .vertexColor, stencil: .ignore,
                    vertices: vertices, texture: nil, blendState: .opaque) else { return false }
            }
        }
        return true
    }

    // A mask may be replayed only when the prepared renderer declined its
    // input. Failed allocation or encoding must not expose unclipped content.
    enum PreparedMask {
        case unsupported
        case texture(Texture)
        case failed
    }

    // The command executor consumes the same coverage and paint payload as a
    // prepared bitmap ItemClip. Its single-channel attachment is an adapter
    // for callers whose color operation still uses command replay.
    func preparedImageClipMask(_ contents: any RBLayerExecutionContents,
                               builder: RBDisplayList.Builder, pixels: CGAffineTransform,
                               viewport: CGRect, opacity: Double, inverse: Bool) -> PreparedMask {
        guard let input = contents.singleItem as? RBDisplayList.GenericItem<RBCoverage.Primitive, RBFill.Image>,
              contents.rootLayer?.firstFilter == nil, input.style == nil,
              input.blendMode == .normal, input.clip?.next == nil,
              input.clip == nil || input.clip?.clip is RBDisplayList.GenericClip<RBCoverage.Primitive>,
              (0...1).contains(opacity), opacity.isFinite,
              input.canRenderImage(options: .init(transform: .identity, pixels: .identity,
                opacity: 1, viewport: viewport)) else { return .unsupported }
        let reduced: Bool
        if case .fill = input.contents { reduced = true }
        else { reduced = false }
        guard input.clip != nil || reduced else { return .unsupported }
        let item = input.copy(using: builder) as! RBDisplayList.GenericItem<RBCoverage.Primitive, RBFill.Image>
        item.applyTransform(RBDisplayList.CachedTransform(builder: builder), applyingOuterState: false)
        item.simplify(using: builder)
        let retainedLayer = inverse && item.clip != nil

        if retainedLayer {
            return retainedImageClipMask(item, pixels: pixels, viewport: viewport, opacity: opacity)
        }
        let alpha = Float16(Float(item.alpha) * Float(opacity))
        let tint = item.fill.prepareTint(in: .sRGB, alpha: alpha)
        let scissor = inverse ? viewport : item.bounds(flags: []).cgRect.applying(pixels)
            .integral.intersectionBounds(viewport)
        let draw: RBImageDraw?
        if scissor.isEmpty || scissor.isNull {
            draw = nil
        } else {
            guard let prepared = RBImageDraw(coverage: item.coverage, image: item.fill,
                itemTransform: item.transform.concatenating(pixels), tint: tint,
                viewport: viewport, scissor: scissor,
                flags: inverse ? 16 : 0, depth: 0, coverageOnly: true) else { return .unsupported }
            draw = prepared
        }
        guard let texture = commandBuffer.device.makeTexture(descriptor: TextureDescriptor(
            textureType: .type2D, pixelFormat: .r16Float,
            width: renderTargets.width, height: renderTargets.height,
            usage: [.renderTarget, .sampled])),
              let pass = beginRenderPass(viewport: viewport, renderTarget: texture,
                loadAction: .clear, clearColor: inverse ? .white : .clear,
                useStencil: false, useMSAA: false) else { return .failed }
        guard let draw else {
            pass.end()
            return .texture(texture)
        }
        pass.encoder.setScissorRect(ScissorRect(x: Int(scissor.minX), y: Int(scissor.minY),
            width: Int(scissor.width), height: Int(scissor.height)))
        let encoded = draw.encodeCoverage(in: pass, backend: self, image: item.fill)
        pass.end()
        guard encoded else { return .failed }
        var mask: Texture = texture
        if let node = item.clip {
            guard let clip = node.clip as? RBDisplayList.GenericClip<RBCoverage.Primitive>,
                  let child = preparedPrimitiveClipMask(clip, pixels: pixels, viewport: viewport,
                    preservesOutside: clip.mode == 1),
                  let combined = resolveMaskTexture(mask, child, sourceShader: .rcImage, opacity: 1, inverse: false)
            else { return .failed }
            mask = combined
        }
        return .texture(mask)
    }

    private func retainedImageClipMask(
        _ item: RBDisplayList.GenericItem<RBCoverage.Primitive, RBFill.Image>,
        pixels: CGAffineTransform, viewport: CGRect, opacity: Double) -> PreparedMask {
        var region = RBBounds(item.bounds(flags: []).applying(pixels))
        if let clip = item.clip { region.intersect(RBBounds(clip.bounds.applying(pixels))) }
        region.intersect(RBBounds(RBRect(viewport)))
        guard !region.isEmpty else { return .texture(deviceResources.defaultMaskTexture) }
        region.origin &-= SIMD2(repeating: 1)
        region.size &+= SIMD2(repeating: 2)
        let frame = CGRect(x: Int(region.origin.x), y: Int(region.origin.y),
            width: Int(region.size.x), height: Int(region.size.y))
        let layer = RBDisplayList.Layer(flags: 2)
        layer.appendItem(item)
        let params = RBRenderParams(frame: renderFrame, commandBuffer: commandBuffer,
            deviceResources: deviceResources, uploadBufferArena: uploadBufferArena,
            format: .r16Float, size: region.size, colorSpace: .sRGB, workingColorSpace: .sRGB)
        guard let texture = commandBuffer.device.makeTexture(descriptor: TextureDescriptor(
            textureType: .type2D, pixelFormat: .r16Float,
            width: Int(region.size.x), height: Int(region.size.y), usage: [.renderTarget, .sampled]))
        else { return .failed }
        let input = RBDisplayList.Renderable(layer: layer,
            options: .init(transform: .identity, pixels: pixels, opacity: 1, viewport: viewport),
            bounds: region, origin: .zero, initialState: .clear)
        switch RBDisplayList.render(input, params: params, textureFactory: { texture }) {
        case .rejected: return .unsupported
        case .incomplete, .failed: return .failed
        case .rendered: break
        }
        guard let mask = resolveMaskTexture(deviceResources.defaultMaskTexture, texture,
            sourceShader: .rcImage, opacity: opacity, inverse: true, sourceFrame: frame) else { return .failed }
        return .texture(mask)
    }

    // Command paint consumers still take a sampled scalar mask. Prepare that
    // transport with the typed Glyph Clip renderer, keeping raw font coverage
    // and Frame bitmap ownership out of the legacy text-batch executor.
    func preparedGlyphClipMask(_ clip: RBDisplayList.GenericClip<RBCoverage.Glyphs>,
                               pixels: CGAffineTransform, viewport: CGRect) -> PreparedMask {
        let builder = RBDisplayList.Builder()
        builder.setProfile(.init(rawValue: 2))
        let transform = RBDisplayList.CachedTransform(builder: builder, transform: pixels)
        guard let node = transform.transformClip(RBDisplayList.ClipNode(clip: clip, next: nil)),
              node.next == nil,
              let glyphs = node.clip as? RBDisplayList.GenericClip<RBCoverage.Glyphs>,
              glyphs.canRenderCoverage(),
              var coverage = RBCoverage.Primitive(path: Path(viewport)) else { return .unsupported }
        guard let texture = commandBuffer.device.makeTexture(descriptor: TextureDescriptor(
                textureType: .type2D, pixelFormat: .r16Float,
                width: renderTargets.width, height: renderTargets.height,
                usage: [.renderTarget, .sampled])) else { return .failed }
        coverage.mode = 1
        let item = RBDisplayList.GenericItem(coverage: coverage,
            fill: RBFill.Color(value: RecordedColor(SIMD4(repeating: 1), colorSpace: .sRGB)),
            transform: .identity, clip: node)
        let layer = RBDisplayList.Layer(flags: 2)
        layer.appendItem(item)
        let params = RBRenderParams(frame: renderFrame, commandBuffer: commandBuffer,
            deviceResources: deviceResources, uploadBufferArena: uploadBufferArena,
            format: .r16Float, size: SIMD2(Int32(renderTargets.width), Int32(renderTargets.height)),
            colorSpace: .sRGB, workingColorSpace: .sRGB)
        let input = RBDisplayList.Renderable(layer: layer,
            options: .init(transform: .identity, pixels: .identity, opacity: 1, viewport: viewport),
            bounds: RBBounds(RBRect(viewport)), origin: .zero, initialState: .clear)
        defer { withExtendedLifetime(builder) {} }
        switch RBDisplayList.render(input, params: params, textureFactory: { texture }) {
        case .rejected: return .unsupported
        case .incomplete, .failed: return .failed
        case .rendered: break
        }
        return .texture(texture)
    }

    func preparedPrimitiveClipMask(_ clip: RBDisplayList.GenericClip<RBCoverage.Primitive>,
                                   pixels: CGAffineTransform, viewport: CGRect,
                                   preservesOutside: Bool) -> Texture? {
        let transform = CGAffineTransform(scaleX: CGFloat(clip.coverage.aspect), y: 1)
            .concatenating(clip.transform).concatenating(pixels)
        guard let lowering = clip.coverage.lowering(pixelTransform: transform, clipBounds: viewport,
                mayDiscardAlpha: preservesOutside, requiresClipCoverage: !preservesOutside),
              let texture = commandBuffer.device.makeTexture(descriptor: TextureDescriptor(
                textureType: .type2D, pixelFormat: .r16Float,
                width: renderTargets.width, height: renderTargets.height,
                usage: [.renderTarget, .sampled])),
              let pass = beginRenderPass(viewport: viewport, renderTarget: texture,
                loadAction: .clear, clearColor: clip.mode == 1 ? .white : .clear,
                useStencil: false, useMSAA: false) else { return nil }
        defer { pass.end() }
        let toClip = CGAffineTransform(a: 2 / viewport.width, b: 0, c: 0,
            d: -2 / viewport.height, tx: -1 - 2 * viewport.minX / viewport.width,
            ty: 1 + 2 * viewport.minY / viewport.height)
        let draw = RBPrimitiveColorDraw(lowering: lowering,
            color: SIMD4(repeating: Float(Float16(clip.alpha))),
            transform: transform.concatenating(toClip), viewport: viewport, clipCoverage: true)
        let blend = clip.mode == 1 ? Self.maskIntersectionBlendState(inverse: true) : .opaque
        return draw.encode(in: pass, backend: self, blendState: blend) ? texture : nil
    }

    func resolveMaskTexture(
        _ texture1: Texture,
        _ texture2: Texture,
        sourceShader: _Shader,
        opacity: Double,
        inverse: Bool,
        sourceFrame: CGRect? = nil,
        destination: Texture? = nil
    ) -> Texture? {
        let width = self.renderTargets.width
        let height = self.renderTargets.height
        guard let result = destination ?? self.commandBuffer.device.makeTexture(
            descriptor: TextureDescriptor(
                textureType: .type2D,
                pixelFormat: texture1.pixelFormat == .r16Float ||
                    texture2.pixelFormat == .r16Float || texture2.pixelFormat == .rgba16Float
                    ? .r16Float : .r8Unorm,
                width: width,
                height: height,
                usage: [.renderTarget, .sampled]
            )
        ) else {
            return nil
        }
        let viewport = CGRect(x: 0, y: 0, width: width, height: height)
        guard let renderPass = self.beginRenderPass(
            viewport: viewport,
            renderTarget: result,
            loadAction: .clear,
            clearColor: .clear,
            useStencil: false,
            useMSAA: false
        ) else {
            return nil
        }
        defer { renderPass.end() }
        guard self.encodeMaskQuad(
            renderPass: renderPass,
            texture: texture1,
            shader: .image,
            opacity: 1,
            blendState: .opaque,
            frame: inverse ? nil : sourceFrame,
            textureFrame: inverse ? nil : sourceFrame
        ) else { return nil }
        guard self.encodeMaskQuad(
            renderPass: renderPass,
            texture: texture2,
            shader: sourceShader,
            opacity: opacity,
            blendState: Self.maskIntersectionBlendState(inverse: inverse),
            frame: sourceFrame
        ) else { return nil }
        return result
    }

    static func maskIntersectionBlendState(inverse: Bool) -> BlendState {
        let destinationFactor: BlendFactor = inverse ? .oneMinusSourceAlpha : .sourceAlpha
        return BlendState(
            sourceRGBBlendFactor: .zero,
            sourceAlphaBlendFactor: .zero,
            destinationRGBBlendFactor: destinationFactor,
            destinationAlphaBlendFactor: destinationFactor,
            rgbBlendOperation: .add,
            alphaBlendOperation: .add
        )
    }

    func encodeMaskQuad(
        renderPass: RenderCommandPass,
        texture: Texture,
        shader: _Shader,
        opacity: Double,
        blendState: BlendState,
        frame: CGRect? = nil,
        textureFrame: CGRect? = nil
    ) -> Bool {
        let color = BackendColor(white: 1, opacity: opacity).float4
        let makeVertex = { (x: Float, y: Float, u: Float, v: Float) in
            _Vertex(
                position: (x, y),
                texcoord: (u, v),
                color: color
            )
        }
        let left = frame.map { Float($0.minX / CGFloat(renderTargets.width) * 2 - 1) } ?? -1
        let right = frame.map { Float($0.maxX / CGFloat(renderTargets.width) * 2 - 1) } ?? 1
        let top = frame.map { Float(1 - $0.minY / CGFloat(renderTargets.height) * 2) } ?? 1
        let bottom = frame.map { Float(1 - $0.maxY / CGFloat(renderTargets.height) * 2) } ?? -1
        let minU = textureFrame.map { Float($0.minX / CGFloat(texture.width)) } ?? 0
        let maxU = textureFrame.map { Float($0.maxX / CGFloat(texture.width)) } ?? 1
        let minV = textureFrame.map { Float($0.minY / CGFloat(texture.height)) } ?? 0
        let maxV = textureFrame.map { Float($0.maxY / CGFloat(texture.height)) } ?? 1
        let vertices: [_Vertex] = [
            makeVertex(left, bottom, minU, maxV),
            makeVertex(left, top, minU, minV),
            makeVertex(right, bottom, maxU, maxV),
            makeVertex(right, bottom, maxU, maxV),
            makeVertex(left, top, minU, minV),
            makeVertex(right, top, maxU, minV),
        ]
        return self.encodeDrawCommand(
            renderPass: renderPass,
            shader: shader,
            stencil: .ignore,
            vertices: vertices,
            texture: texture,
            blendState: blendState
        )
    }
}
