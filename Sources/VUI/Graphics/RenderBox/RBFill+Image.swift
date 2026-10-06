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
        // Initialize inactive union storage for transport, without making it
        // part of the image's coordinate or color semantics.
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
            paint.coordinateMode = 2
            return paint
        default: return nil
        }
    }

    func prepare(in frame: RBRenderFrame) -> RBTexture? {
        guard case let .texture(source) = image.contents,
              let commands = frame.commandBuffer,
              let texture = source.texture(for: commands) else { return nil }
        return frame.device.textureCache(texture, create: true)?.resource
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
        // Reserve the largest image payload, but publish only the initialized
        // variant. Monotonic arena storage keeps queued data immutable.
        guard let allocation = params.uploadBufferArena.allocate(length: maximumSize, alignment: 4) else { return nil }
        bytes.withUnsafeBytes {
            allocation.resource.contents.advanced(by: allocation.offset)
                .copyMemory(from: $0.baseAddress!, byteCount: $0.count)
        }
        allocation.buffer.flush()
        let region = RBBufferRegion(resource: allocation.resource, offset: allocation.offset, size: bytes.count)
        pass.bufferBindings[0] = .init(identifier: pass.frame.bufferID(region.resource),
            offset: region.offset, length: region.size)
        return region
    }
}
