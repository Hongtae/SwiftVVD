//
//  File: RBRenderParams.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

// Encoding resources are borrowed from the backend. They do not belong to a
// drawing-state copy or to the scoped display-list task storage.
struct RBRenderParams {
    let frame: RBRenderFrame
    let commandBuffer: CommandBuffer
    let deviceResources: RenderDeviceResources
    let uploadBufferArena: RenderUploadBufferArena
    let format: PixelFormat
    let size: SIMD2<Int32>
    let colorSpace: RBColorSpace
    let workingColorSpace: RBColorSpace

    init(frame: RBRenderFrame, commandBuffer: CommandBuffer,
         deviceResources: RenderDeviceResources, uploadBufferArena: RenderUploadBufferArena,
         format: PixelFormat, size: SIMD2<Int32>, colorSpace: RBColorSpace? = nil,
         workingColorSpace: RBColorSpace? = nil) {
        self.frame = frame
        self.commandBuffer = commandBuffer
        self.deviceResources = deviceResources
        self.uploadBufferArena = uploadBufferArena
        self.format = format
        self.size = size
        self.colorSpace = colorSpace ?? Self.defaultColorSpace(for: format)
        self.workingColorSpace = workingColorSpace ?? self.colorSpace
    }

    // Storage precision alone does not determine the encoding of an existing
    // target. Callers that preserve encoded values must supply that space.
    static func defaultColorSpace(for format: PixelFormat) -> RBColorSpace {
        switch format {
        case .rgba16Float, .rgba32Float, .r8Unorm_srgb, .rg8Unorm_srgb,
             .bgra8Unorm_srgb, .rgba8Unorm_srgb: .linearSRGB
        default: .sRGB
        }
    }
}
