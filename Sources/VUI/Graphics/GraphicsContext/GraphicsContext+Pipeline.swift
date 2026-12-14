//
//  File: GraphicsContext+Pipeline.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

extension GraphicsContext {
    var drawingCoordinates: RenderBackend.DrawingCoordinates {
        .init(transform: transform, viewTransform: viewTransform, viewport: viewport,
              contentOffset: contentOffset, contentScaleFactor: contentScaleFactor,
              userToDeviceScale: userToDeviceScale)
    }

    func beginRenderPass(enableStencil: Bool, enableMSAA: Bool = false) -> RenderCommandPass? {
        let pass = beginRenderPass(viewport: self.viewport,
                                   renderTarget: self.renderTargets.source,
                                   loadAction: .clear,
                                   clearColor: .clear,
                                   useStencil: enableStencil,
                                   useMSAA: enableMSAA)
        if let scissor = sourceScissorRect { pass?.encoder.setScissorRect(scissor) }
        return pass
    }

    var sourceScissorRect: ScissorRect? {
        guard storage.state.pointee.style == nil,
              storage.state.pointee.clipScissorRect != nil else { return nil }
        return clippedSourceScissor(ScissorRect(
            x: Int(viewport.minX), y: Int(viewport.minY),
            width: Int(viewport.width), height: Int(viewport.height)))
    }

    func beginRenderPassCompositionTarget(clear: Bool = false) -> RenderCommandPass? {
        if !clear { return drawingBackend.beginBackdropComposition(viewport: viewport) }
        return beginRenderPass(viewport: self.viewport,
                               renderTarget: self.renderTargets.composited,
                               loadAction: .clear,
                               clearColor: .clear,
                               useStencil: false,
                               useMSAA: false)
    }

    func beginRenderPassBackdropTarget(clear: Bool = false,
                                       clearColor: BackendColor = .clear) -> RenderCommandPass? {
        let loadAction: RenderPassAttachmentLoadAction = clear ? .clear : .load
        return beginRenderPass(viewport: self.viewport,
                               renderTarget: self.renderTargets.backdrop,
                               loadAction: loadAction,
                               clearColor: clearColor,
                               useStencil: false,
                               useMSAA: false)
    }

    func beginRenderPass(viewport: CGRect,
                         renderTarget: Texture,
                         loadAction: RenderPassAttachmentLoadAction,
                         clearColor: BackendColor,
                         useStencil: Bool,
                         useMSAA: Bool) -> RenderCommandPass? {
        drawingBackend.beginRenderPass(viewport: viewport,
                                       renderTarget: renderTarget,
                                       loadAction: loadAction,
                                       clearColor: clearColor,
                                       useStencil: useStencil,
                                       useMSAA: useMSAA)
    }

    func beginRenderPass(descriptor: RenderPassDescriptor,
                         viewport: CGRect,
                         sampleCount: Int = 1) -> RenderCommandPass? {
        drawingBackend.beginRenderPass(descriptor: descriptor,
                                       viewport: viewport,
                                       sampleCount: sampleCount)
    }

    @discardableResult
    func clear(with color: BackendColor) -> Bool {
        drawingBackend.clear(color: color)
    }

    @discardableResult
    func encodeDrawCommand(renderPass: RenderCommandPass, shader: _Shader,
                           stencil: _Stencil, vertices: [_Vertex], texture: Texture?,
                           blendState: BlendState,
                           fragmentConstants: UnsafeRawBufferPointer? = nil,
                           bindsTexture: Bool = false) -> Bool {
        drawingBackend.encodeDrawCommand(renderPass: renderPass, shader: shader,
            stencil: stencil, vertices: vertices, texture: texture,
            blendState: blendState, fragmentConstants: fragmentConstants, bindsTexture: bindsTexture)
    }

    func makeBuffer<T>(_ data: [T]) -> RBBufferRegion? {
        uploadBufferArena.copy(data)
    }

    func makeBuffer(_ data: UnsafeRawBufferPointer) -> RBBufferRegion? {
        uploadBufferArena.copy(
            data,
            alignment: RenderUploadBufferArena.allocationAlignment
        )
    }
}
