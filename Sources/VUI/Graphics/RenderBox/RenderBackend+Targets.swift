//
//  File: RenderBackend+Targets.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

extension RenderBackend {
    static func makeRoot(renderTargets: RenderTargetSet,
                         commandBuffer: CommandBuffer,
                         usesSuppliedColorFormat: Bool = true,
                         renderFrame: RBRenderFrame? = nil,
                         uploadBufferArena: RenderUploadBufferArena? = nil,
                         pathGeometryScratch: StencilPathGeometryScratch? = nil,
                         colorInfo: RenderColorInfo? = nil) -> RenderBackend? {
        let device: RBDevice.Device?
        if renderFrame == nil,
           let applicationDevice = appContext?.graphicsDeviceContext?.device,
           (applicationDevice as AnyObject) === (commandBuffer.device as AnyObject) {
            device = RBDevice.sharedDevice(applicationDevice).rbDevice
        } else {
            device = nil
        }
        // Target reuse does not reuse a submission's Frame, bindings or color
        // tracking. An explicit Frame keeps its own logical device identity.
        return RenderBackend(renderTargets: renderTargets,
                             commandBuffer: commandBuffer, renderFrame: renderFrame,
                             device: device, usesSuppliedColorFormat: usesSuppliedColorFormat,
                             uploadBufferArena: uploadBufferArena,
                             pathGeometryScratch: pathGeometryScratch, colorInfo: colorInfo)
    }

    static func makeRoot(resolution: CGSize,
                         commandBuffer: CommandBuffer,
                         renderFrame: RBRenderFrame? = nil,
                         uploadBufferArena: RenderUploadBufferArena? = nil,
                         pathGeometryScratch: StencilPathGeometryScratch? = nil,
                         colorFormat: PixelFormat = .rgba8Unorm,
                         colorSpace: RBColorSpace? = nil,
                         colorInfo: RenderColorInfo? = nil) -> RenderBackend? {
        guard let targets = RenderTargetSet(device: commandBuffer.device,
                                            resolution: resolution, colorFormat: colorFormat,
                                            colorSpace: colorSpace) else {
            Log.error("Failed to make root render targets.")
            return nil
        }
        return makeRoot(renderTargets: targets, commandBuffer: commandBuffer, usesSuppliedColorFormat: false,
                        renderFrame: renderFrame, uploadBufferArena: uploadBufferArena,
                        pathGeometryScratch: pathGeometryScratch, colorInfo: colorInfo)
    }

    func makeChild(resolution: CGSize, colorFormat: PixelFormat) -> RenderBackend? {
        guard let targets = RenderTargetSet(device: commandBuffer.device,
            resolution: resolution, colorFormat: colorFormat,
            colorSpace: renderTargets.colorSpace) else {
            Log.error("Failed to make child render targets.")
            return nil
        }
        // A destination owns its targets, bindings and pending pass. Resource
        // IDs, uploads and submission remain in the receiving frame, even when
        // another logical device uses the same physical GPU.
        return RenderBackend(renderTargets: targets,
                             commandBuffer: commandBuffer, renderFrame: renderFrame,
                             usesSuppliedColorFormat: usesSuppliedColorFormat, uploadBufferArena: uploadBufferArena,
                             pathGeometryScratch: pathGeometryScratch, colorInfo: colorInfo)
    }

    // Color operations can leave the display range before later filters or
    // draws bring the result back. Keep that range for the target's lifetime,
    // including destination aliases and compositing into a parent layer.
    @discardableResult
    func preserveExtendedColor() -> Bool {
        let targets = renderTargets
        if targets.colorFormat == .rgba16Float { return true }
        guard let extended = RenderTargetSet(device: commandBuffer.device,
            width: targets.width, height: targets.height, colorFormat: .rgba16Float,
            colorSpace: targets.colorSpace) else { return false }
        for (source, destination) in [(targets.source, extended.source), (targets.backdrop, extended.backdrop)] {
            guard let pass = beginRenderPass(viewport: CGRect(x: 0, y: 0, width: targets.width, height: targets.height),
                renderTarget: destination, loadAction: .dontCare, clearColor: .clear,
                useStencil: false, useMSAA: false) else { return false }
            let copied = encodeMaskQuad(renderPass: pass, texture: source, shader: .image,
                                        opacity: 1, blendState: .opaque)
            pass.end()
            guard copied else { return false }
        }
        // Publish only after both live inputs have copied successfully. The
        // stencil attachments belong to the target and remain unchanged.
        targets.source = extended.source
        targets.backdrop = extended.backdrop
        targets.composited = extended.composited
        targets.temporary = extended.temporary
        targets.renderTargetMSAA = nil
        return true
    }
}
