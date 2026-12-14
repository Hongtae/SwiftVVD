//
//  File: RBFill+Image.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

extension RBShader {
    struct ImageGlobals {
        // Zero the optional raster-coordinate payload for interpolated draws.
        var data = Data(count: 84)
        var flags: UInt32 = 0
    }
}

extension RBFill.Image {
    static func recording(_ shading: GraphicsContext.Shading) -> Self? {
        switch shading.storage {
        case let .resolved(.fillImage(image)): return image
        case let .resolved(.tiledImage(image, origin, window, scale)):
            var paint = Self(image: image,
                transform: orientedTransform(tiledTransform(image, origin: origin,
                    sourceRect: window, scale: scale), orientation: image.orientation),
                tint: SIMD4(repeating: 1), usesImageAlpha: false)
            paint.window = RBRect(window)
            paint.sourceCoordinateMode = 2
            paint.coordinateMode = 2
            return paint
        default: return nil
        }
    }

    func getImage(size: CGSize, transform receiving: RBAffineTransform,
                  colorSpace: RBColorSpace) -> ImageTexture? {
        guard case let .texture(source) = image.contents, source.sourceKind == .bitmap,
              window.origin == .zero, window.size == SIMD2(repeating: 1),
              sourceCoordinateMode == 0, !usesImageAlpha,
              image.resizingInfo?.capInsets == nil || image.resizingInfo?.capInsets == EdgeInsets(),
              RBFill.Color(value: RecordedColor(SIMD4<Float>(tint), colorSpace: .sRGB))
                .isWhite(in: colorSpace) else { return nil }
        // Source projection lanes are Float; the affine product widens them
        // before multiplying by the Item's Double transform in its own order.
        let projection = RBAffineTransform(
            x: SIMD2(Double(Float(transform.a)), Double(Float(transform.b))),
            y: SIMD2(Double(Float(transform.c)), Double(Float(transform.d))),
            origin: SIMD2(Double(Float(transform.tx)), Double(Float(transform.ty))))
        let product = projection * receiving
        guard product.x == SIMD2(Double(size.width), 0),
              product.y == SIMD2(0, Double(size.height)), product.origin == .zero else { return nil }
        return source
    }

    func prepare(in frame: RBRenderFrame) -> RBTexture.Owner? {
        return frame.withQueueContext {
            guard case let .texture(source) = image.contents,
                  let commands = frame.commandBuffer,
                  let cache = frame.device.textureCache(source, create: true) else { return nil }
            if source.bitmapSource != nil {
                return cache.prepareBitmap(in: frame, commands: commands).map(RBTexture.Owner.init)
            }
            guard let texture = source.texture(for: commands) else { return nil }
            return RBTexture.Owner(cache.prepare(texture))
        }
    }

    func prepare(_ params: RBRenderParams, receiving: RBAffineTransform?,
                 conversion: UInt8 = 0) -> RBTexture.Owner? {
        return params.frame.withQueueContext {
            guard case let .texture(source) = image.contents,
                  let cache = params.frame.device.textureCache(source, create: true) else { return nil }
            if source.bitmapSource != nil {
                let request = cache.makeParams(self, workingColor: params.workingColorSpace,
                                               receiving: receiving, conversion: conversion)
                return cache.prepare(request, params: params).map(RBTexture.Owner.init)
            }
            guard let texture = source.texture(for: params.commandBuffer) else { return nil }
            // Bitmap source production keeps its own conversion boundary. Supplied
            // single-level color textures use the cache's prepared-level receiver.
            guard conversion != 0 || (source.sourceKind != .bitmap &&
                  [.rgba8Unorm, .bgra8Unorm].contains(texture.pixelFormat) &&
                  texture.mipmapCount == 1) else { return RBTexture.Owner(cache.prepare(texture)) }
            let request = cache.makeParams(self, workingColor: params.workingColorSpace,
                                           receiving: receiving, conversion: conversion)
            return cache.prepare(texture, request: request, params: params).map(RBTexture.Owner.init)
        }
    }

    func setImage(_ globals: inout RBShader.ImageGlobals, transform receiving: RBAffineTransform,
                  alpha: Float, texture: RBTexture, in pass: RBRenderPass) -> Bool {
        precondition(coordinateMode == 2 && !usesImageAlpha && pass.colorSpace == .sRGB)
        var inverse = RBAffineTransform(transform) * receiving
        guard inverse.invert() else { return false }
        let width = Double(pass.viewport.width) * 0.5, height = Double(pass.viewport.height) * 0.5
        let matrix: [Float] = [Float(inverse.x.x * width), Float(inverse.x.y * width),
            Float(inverse.y.x * -height), Float(inverse.y.y * -height),
            Float((inverse.x.x * width + inverse.origin.x).addingProduct(inverse.y.x, height)),
            Float((inverse.x.y * width + inverse.origin.y).addingProduct(inverse.y.y, height))]
        func store<T>(_ value: T, at offset: Int) {
            withUnsafeBytes(of: value) { globals.data.replaceSubrange(offset..<(offset + $0.count), with: $0) }
        }
        matrix.withUnsafeBytes { globals.data.replaceSubrange(0..<24, with: $0) }
        let tint = SIMD4<Float16>(prepareTint(in: pass.colorSpace, alpha: Float16(alpha)))
        store(tint, at: 24)
        store(window.origin, at: 32)
        store(window.size, at: 40)
        if RenderBackend.isSingleLevelRGBA8(texture.gpuTexture) {
            // Both samplers need the same pixel-to-image map. Interpolating
            // rounded vertex values can select the preceding texel at a
            // nearest boundary or the opposite edge of a linear repeat.
            let rasterMatrix: [Float] = [
                Float(inverse.x.x), Float(inverse.x.y), Float(inverse.y.x), Float(inverse.y.y),
                Float(inverse.origin.x), Float(inverse.origin.y),
                Float(pass.viewport.minX), Float(pass.viewport.minY)
            ]
            rasterMatrix.withUnsafeBytes { globals.data.replaceSubrange(48..<80, with: $0) }
        }
        globals.flags = coordinateMode | 16 | (tint == SIMD4(repeating: 1) ? 0 : 1024)
        store(globals.flags, at: 80)
        pass.textureBindings[0] = .init(identifier: pass.frame.textureID(texture),
            state: image.interpolation == .none ? 1 : 2)
        return true
    }

    func resetImage(in pass: RBRenderPass) {
        pass.textureBindings[0] = .init(identifier: 0, state: 0)
    }
}

extension RBFill {
    static func setImageGlobals(_ bytes: Data, maximumSize: Int,
                                in pass: RBRenderPass, params: RBRenderParams) -> RBBufferRegion? {
        precondition(bytes.count <= maximumSize)
        // Reserve enough space for either variant, then consume only the bytes
        // initialized by the selected payload.
        guard let allocation = pass.frame.allocateBufferRegion(length: maximumSize, alignment: 4,
                                                               reserve: true) else { return nil }
        bytes.withUnsafeBytes {
            allocation.resource.contents.advanced(by: allocation.offset)
                .copyMemory(from: $0.baseAddress!, byteCount: $0.count)
        }
        allocation.buffer.flush()
        let region = pass.frame.commitBufferRegion(allocation, size: bytes.count)
        pass.bufferBindings[0] = .init(identifier: pass.frame.bufferID(region.resource),
            offset: region.offset, length: region.size)
        return region
    }
}
