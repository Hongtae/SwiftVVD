//
//  File: RBRenderFrame+Texture.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

extension RBRenderFrame {
    // A full-size conversion can preserve storage through a sampled view.
    // A rendered conversion owns separate storage and is stable in the cache.
    func copyTexture(_ source: RBTexture, bounds: RBBounds, colorSpace: RBColorSpace?,
                     flags: UInt8, reusable: RBTexture.Owner?, params: RBRenderParams) -> RBTexture.Owner? {
        precondition(params.frame === self)
        let input = source.texture
        let fullSize = SIMD2(Int32(input.width), Int32(input.height))
        let changesColor = source.colorSpace != nil && colorSpace != nil && source.colorSpace != colorSpace
        var format = input.pixelFormat
        if changesColor, let viewFormat = Self.viewFormat(format, colorSpace: colorSpace!) {
            format = viewFormat
        }
        if flags & 2 == 0, bounds.origin == .zero, bounds.size == fullSize,
           flags & 1 == 0 || input.mipmapCount > 1,
           !changesColor || format != input.pixelFormat {
            // Existing owners retain their mip levels and swizzle metadata.
            if format == input.pixelFormat { return RBTexture.Owner(source) }
            if source.isView, let parent = source.parent as? RBTexture,
               parent.texture.pixelFormat == format { return RBTexture.Owner(parent) }
            if flags & 1 == 0, source.swizzle == 0,
               let texture = input.makeSampledTextureView(pixelFormat: format) {
                let result = RBTexture(texture: texture, colorSpace: colorSpace,
                                       parent: source, usage: source.usage)
                result.ownerContext = device
                return RBTexture.Owner(result)
            }
        }
        // Mipmap generation and swizzled copies have separate receivers.
        guard flags & 1 == 0, source.swizzle == 0 else { return nil }
        let output: RBTexture.Owner
        if let reusable, reusable.resource.texture.pixelFormat == format,
           reusable.resource.texture.width == Int(bounds.size.x),
           reusable.resource.texture.height == Int(bounds.size.y),
           reusable.resource.texture.mipmapCount == 1, reusable.resource.usage == 1 {
            // The result has its own lease, independent of the supplied owner.
            output = RBTexture.Owner(reusable.resource)
            output.resource.prepareForReuse(colorSpace: colorSpace ?? source.colorSpace)
        } else {
            guard let descriptor = RBTexture.makeTaskDescriptor(format: format,
                size: bounds.size, mipLevels: 1),
                  let texture = params.commandBuffer.device.makeTexture(descriptor: descriptor) else { return nil }
            let resource = RBTexture(texture: texture, colorSpace: colorSpace ?? source.colorSpace, usage: 1)
            resource.ownerContext = device
            output = RBTexture.Owner(resource)
        }
        let target = output.resource
        let preparation = target.setPreparation(on: params.commandBuffer, source: source)
        let viewport = CGRect(x: 0, y: 0, width: Int(bounds.size.x), height: Int(bounds.size.y))
        guard let pass = RBRenderPass(frame: self, commandBuffer: params.commandBuffer,
            backdrop: target.texture, viewport: viewport, deviceResources: params.deviceResources,
            uploadBufferArena: params.uploadBufferArena, initialState: .clear,
            allocatesOptionalAttachments: false, colorSpace: target.colorSpace,
            backdropResource: target, encodingStatus: preparation.encodingStatus),
              let bindings = params.deviceResources.makeImageBindingSet(input, interpolation: .low) else {
            preparation.encodingStatus.failEncoding()
            return nil
        }
        // Transfer operates on the encoding seen by the sampler. An sRGB view
        // has already decoded its stored components before this shader runs.
        let sampledColor = Self.isSRGBFormat(input.pixelFormat) ? RBColorSpace.linearSRGB : source.colorSpace
        let outputColor = Self.isSRGBFormat(format) ? RBColorSpace.linearSRGB : target.colorSpace
        let transfer: UInt32 = sampledColor == outputColor || sampledColor == nil || outputColor == nil
            ? 0 : outputColor == .linearSRGB ? 1 : 2
        let constants = (bounds.origin, transfer, UInt32(input.pixelFormat == .rgba32Float ? 1 : 0),
                         UInt32(format == .rgba32Float ? 1 : 0), UInt32(format == .rgba16Unorm ? 1 : 0))
        let encoded = pass.append(shader: .textureCopy,
            vertices: pass.planeVertices(viewport, transform: pass.pixelToClip, color: SIMD4(repeating: 1)),
            blend: .opaque, constants: withUnsafeBytes(of: constants) { Data($0) },
            state: SIMD2(33, 0), bounds: viewport, scissor: nil, read: 0, write: 2,
            bindings: bindings, depthState: .none,
            textures: [.init(identifier: textureID(source), state: 0)])
        pass.finish()
        guard encoded else {
            preparation.encodingStatus.failEncoding()
            return nil
        }
        return output
    }

    private static func isSRGBFormat(_ format: PixelFormat) -> Bool {
        [.r8Unorm_srgb, .rg8Unorm_srgb, .rgba8Unorm_srgb, .bgra8Unorm_srgb].contains(format)
    }

    private static func viewFormat(_ format: PixelFormat, colorSpace: RBColorSpace) -> PixelFormat? {
        switch (format, colorSpace) {
        case (.r8Unorm, .linearSRGB): .r8Unorm_srgb
        case (.rg8Unorm, .linearSRGB): .rg8Unorm_srgb
        case (.rgba8Unorm, .linearSRGB): .rgba8Unorm_srgb
        case (.bgra8Unorm, .linearSRGB): .bgra8Unorm_srgb
        case (.r8Unorm_srgb, .sRGB): .r8Unorm
        case (.rg8Unorm_srgb, .sRGB): .rg8Unorm
        case (.rgba8Unorm_srgb, .sRGB): .rgba8Unorm
        case (.bgra8Unorm_srgb, .sRGB): .bgra8Unorm
        default: nil
        }
    }
}
