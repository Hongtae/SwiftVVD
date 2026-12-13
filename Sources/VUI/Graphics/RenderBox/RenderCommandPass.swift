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
        var colorFormat: PixelFormat {
            value.colorAttachments.first?.renderTarget?.pixelFormat ?? .invalid
        }
        var coverageFormat: PixelFormat {
            value.colorAttachments.count > 1
                ? value.colorAttachments[1].renderTarget?.pixelFormat ?? .invalid : .invalid
        }
        // A layer target can be installed after pass construction.
        var layerFormat: PixelFormat {
            value.colorAttachments.count > 2
                ? value.colorAttachments[2].renderTarget?.pixelFormat ?? .invalid : .invalid
        }
        var depthFormat: PixelFormat {
            value.depthStencilAttachment.renderTarget?.pixelFormat ?? .invalid
        }

        init(_ value: RenderPassDescriptor) {
            self.value = value
        }
    }

    let encoder: RenderCommandEncoder
    let viewport: CGRect
    let colorFormat: PixelFormat
    let coverageFormat: PixelFormat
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
        self.init(encoder: encoder, descriptor: descriptor, viewport: viewport,
                  sampleCount: sampleCount)
    }

    init(encoder: RenderCommandEncoder,
         descriptor: RenderPassDescriptor,
         viewport: CGRect,
         sampleCount: Int) {
        self.encoder = encoder
        self.viewport = viewport
        // Formats stay fixed for this pass. The backend encoder retains
        // the attachments, so draw commands only need their formats.
        self.colorFormat = descriptor.colorAttachments.first?
            .renderTarget?.pixelFormat ?? .invalid
        self.coverageFormat = descriptor.colorAttachments.count > 1
            ? descriptor.colorAttachments[1].renderTarget?.pixelFormat ?? .invalid : .invalid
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

    func drawTriangles(_ vertices: RBBufferRegion, count: Int) {
        encoder.setCullMode(.none)
        encoder.setVertexBuffer(vertices.buffer, offset: vertices.offset, index: 0)
        encoder.draw(vertexStart: 0, vertexCount: count, instanceCount: 1, baseInstance: 0)
    }

    func end() {
        if self.encoder.isCompleted == false {
            self.encoder.endEncoding()
        }
    }
}
