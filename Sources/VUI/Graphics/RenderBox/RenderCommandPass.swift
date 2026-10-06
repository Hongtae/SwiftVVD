//
//  File: RenderCommandPass.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

struct RenderCommandPass {
    // A pass keeps one descriptor across its encoding chunks. The encoder
    // changes its load action after the initial render encoder is created.
    final class Descriptor {
        var value: RenderPassDescriptor
        let colorFormat: PixelFormat
        let layerFormat: PixelFormat
        let depthFormat: PixelFormat

        init(_ value: RenderPassDescriptor) {
            self.value = value
            colorFormat = value.colorAttachments.first?.renderTarget?.pixelFormat ?? .invalid
            layerFormat = value.colorAttachments.count > 2
                ? value.colorAttachments[2].renderTarget?.pixelFormat ?? .invalid : .invalid
            depthFormat = value.depthStencilAttachment.renderTarget?.pixelFormat ?? .invalid
        }
    }

    let encoder: RenderCommandEncoder
    let colorFormat: PixelFormat
    let layerFormat: PixelFormat
    let depthFormat: PixelFormat
    let sampleCount: Int

    init?(commandBuffer: CommandBuffer,
          descriptor: RenderPassDescriptor,
          viewport: CGRect,
          sampleCount: Int = 1) {
        guard let encoder = commandBuffer.makeRenderCommandEncoder(
            descriptor: descriptor) else {
            Log.err("Failed to create render command encoder.")
            return nil
        }
        let viewport = viewport.standardized
        encoder.setViewport(Viewport(x: viewport.origin.x,
                                     y: viewport.origin.y,
                                     width: viewport.width,
                                     height: viewport.height,
                                     nearZ: .zero, farZ: 1))
        encoder.setScissorRect(ScissorRect(x: Int(viewport.origin.x),
                                           y: Int(viewport.origin.y),
                                           width: Int(viewport.width),
                                           height: Int(viewport.height)))
        self.init(encoder: encoder, descriptor: descriptor,
                  sampleCount: sampleCount)
    }

    init(encoder: RenderCommandEncoder,
         descriptor: RenderPassDescriptor,
         sampleCount: Int) {
        self.encoder = encoder
        // Formats stay fixed for this pass. The backend encoder retains
        // the attachments, so draw commands only need their formats.
        self.colorFormat = descriptor.colorAttachments.first?
            .renderTarget?.pixelFormat ?? .invalid
        self.layerFormat = descriptor.colorAttachments.count > 2
            ? descriptor.colorAttachments[2].renderTarget?.pixelFormat ?? .invalid : .invalid
        self.depthFormat = descriptor.depthStencilAttachment
            .renderTarget?.pixelFormat ?? .invalid
        self.sampleCount = sampleCount

        // These values stay fixed for every draw in this pass.
        // Cull mode remains draw-specific for stroke geometry.
        encoder.setFrontFacing(.clockwise)
        if depthFormat.isStencilFormat {
            encoder.setStencilReferenceValue(0)
        }
    }

    func end() {
        if self.encoder.isCompleted == false {
            self.encoder.endEncoding()
        }
    }
}
