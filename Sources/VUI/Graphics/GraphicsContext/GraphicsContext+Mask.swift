//
//  File: GraphicsContext+Mask.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

extension GraphicsContext {
    public struct ClipOptions: OptionSet, Sendable {
        public let rawValue: UInt32
        public init(rawValue: UInt32) { self.rawValue = rawValue }

        public static var inverse: ClipOptions { .init(rawValue: 1) }
    }

    @discardableResult
    mutating func rejectClip() -> Bool {
        // A failed mask has no trustworthy coverage, even for an inverse clip.
        pushClip(DrawingClip(transform: .identity, contents: .path(Path(), FillStyle(), [])))
        deviceClipBoundingRect = .null
        storage.state.pointee.clipScissorRect = .zero
        storage.state.pointee.maskCoverageRect = .null
        contentBoundsState.hasFailedPaint = true
        drawingBackend.renderFrame.invalidateResults()
        return false
    }

    func _resolveMaskTexture(
        _ texture1: Texture,
        _ texture2: Texture,
        opacity: Double,
        inverse: Bool,
        sourceFrame: CGRect? = nil,
        destination: Texture? = nil
    ) -> Texture? {
        drawingBackend.resolveMaskTexture(
            texture1,
            texture2,
            sourceShader: .resolveMask,
            opacity: opacity,
            inverse: inverse,
            sourceFrame: sourceFrame,
            destination: destination
        )
    }

    func _resolveR8MaskTexture(_ texture1: Texture, _ texture2: Texture,
                               opacity: Double = 1, inverse: Bool = false,
                               sourceFrame: CGRect? = nil) -> Texture? {
        if texture1 === deviceResources.defaultMaskTexture,
           opacity == 1, !inverse, sourceFrame == nil,
           texture2.type == .type2D, texture2.sampleCount == 1,
           texture2.pixelFormat == .r16Float, !texture2.isTransient,
           texture2.width == renderTargets.width, texture2.height == renderTargets.height {
            // A full-coverage destination leaves a full-size scalar clip
            // unchanged. Retain its Half values directly for the next paint.
            return texture2
        }
        return drawingBackend.resolveMaskTexture(
            texture1,
            texture2,
            sourceShader: .rcImage,
            opacity: opacity,
            inverse: inverse,
            sourceFrame: sourceFrame
        )
    }

    func applyMaskToSource() -> Bool {
        applyMask(to: renderTargets.source,
                  scissor: storage.state.pointee.style != nil)
    }

    func applyMask(to texture: Texture, scissor: Bool) -> Bool {
        drawingBackend.applyMask(to: texture, mask: maskTexture, viewport: viewport,
                                 clip: scissor ? storage.state.pointee.clipScissorRect : nil)
    }

    static func _maskIntersectionBlendState(inverse: Bool) -> BlendState {
        RenderBackend.maskIntersectionBlendState(inverse: inverse)
    }

    func _encodeMaskQuad(renderPass: RenderCommandPass, texture: Texture,
                         shader: _Shader, opacity: Double, blendState: BlendState,
                         frame: CGRect? = nil, textureFrame: CGRect? = nil) -> Bool {
        drawingBackend.encodeMaskQuad(renderPass: renderPass, texture: texture,
            shader: shader, opacity: opacity, blendState: blendState,
            frame: frame, textureFrame: textureFrame)
    }
}
