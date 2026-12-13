//
//  File: RenderBackend+Primitive.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

extension RenderBackend {
    @discardableResult
    func encodePrimitiveGroup(renderPass: RenderCommandPass, opacity: Float) -> Bool {
        let color: Float4 = (opacity, opacity, opacity, opacity)
        let tl = _Vertex(position: (-1, 1), texcoord: (0, 0), color: color)
        let tr = _Vertex(position: (1, 1), texcoord: (0, 0), color: color)
        let bl = _Vertex(position: (-1, -1), texcoord: (0, 0), color: color)
        let br = _Vertex(position: (1, -1), texcoord: (0, 0), color: color)
        return encodeDrawCommand(renderPass: renderPass, shader: .primitiveGroup, stencil: .ignore,
            vertices: [bl, tl, br, br, tl, tr], texture: renderTargets.source, blendState: .premultipliedAlphaBlend)
    }

    func encodePrimitive(renderPass: RenderCommandPass, primitive: FilledPrimitive,
                         transform: CGAffineTransform, blendState: BlendState? = nil,
                         clipBounds: CGRect? = nil, mayDiscardAlpha: Bool = true,
                         coversMesh: Bool = false, requiresClipCoverage: Bool = false,
                         coordinates: DrawingCoordinates) -> Bool {
        let viewTransform = coordinates.viewTransform
        let viewport = coordinates.viewport
        let contentOffset = coordinates.contentOffset
        let contentScaleFactor = coordinates.contentScaleFactor
        let pixels = CGAffineTransform(translationX: contentOffset.x, y: contentOffset.y)
            .concatenating(CGAffineTransform(scaleX: contentScaleFactor, y: contentScaleFactor))
            .concatenating(CGAffineTransform(translationX: viewport.minX, y: viewport.minY))
        let pixelTransform = CGAffineTransform(scaleX: CGFloat(primitive.aspect), y: 1)
            .concatenating(transform).concatenating(pixels)
        var pixelClip = clipBounds.map { $0.applying(pixels) } ?? viewport
        if requiresClipCoverage {
            // Mask geometry receives the same integer domain as its scissor.
            pixelClip = pixelClip.integral
        }
        pixelClip = pixelClip.intersectionBounds(viewport)
        guard var lowering = primitive.lowering(pixelTransform: pixelTransform,
            clipBounds: pixelClip, mayDiscardAlpha: mayDiscardAlpha,
            requiresClipCoverage: requiresClipCoverage) else { return false }
        // Empty draw bounds consume the command without submitting geometry.
        // Keep semantic bounds and the original signed primitive intact.
        if lowering.drawBounds.isEmpty { return true }
        if requiresClipCoverage {
            lowering.pixelTransform = pixelTransform
        } else if lowering.mode == 2 {
            // Normalize the blurred primitive after its frame reaches pixels.
            // The receiving viewport scale is a Float operand of each axis.
            let clipToPixels = CGAffineTransform(a: viewport.width * 0.5, b: 0,
                c: 0, d: -viewport.height * 0.5, tx: viewport.midX, ty: viewport.midY)
            lowering.pixelTransform = CGAffineTransform(scaleX: CGFloat(primitive.aspect), y: 1)
                .concatenating(transform).concatenating(viewTransform.concatenating(clipToPixels))
        }
        let matrix = CGAffineTransform(scaleX: CGFloat(primitive.aspect), y: 1)
            .concatenating(transform).concatenating(viewTransform)
        let rasterViewport: CGRect?
        let usesPixelCenterCoordinates: Bool
        if lowering.kind == 3, lowering.mode == 1, !primitive.inverted, !coversMesh {
            // Line lowering includes the capsule's rotation in its pixel transform.
            let rasterMatrix = lowering.pixelTransform ?? pixelTransform
            let axisAligned = (rasterMatrix.b == 0 && rasterMatrix.c == 0) ||
                (rasterMatrix.a == 0 && rasterMatrix.d == 0)
            rasterViewport = axisAligned ? nil : RBPrimitiveRaster.viewport(for: lowering, in: viewport)
            usesPixelCenterCoordinates = axisAligned && renderPass.sampleCount == 1
        } else if renderPass.colorFormat == .rgba16Float &&
                    lowering.kind == 5 && lowering.mode == 0 && lowering.strokeRadius == 0 {
            // Sample the floating ellipse source before its color filter stores it.
            rasterViewport = viewport
            usesPixelCenterCoordinates = false
        } else {
            rasterViewport = nil
            usesPixelCenterCoordinates = false
        }
        let draw = RBPrimitiveColorDraw(lowering: lowering, color: primitive.color,
            transform: matrix, viewport: viewport, inverted: primitive.inverted,
            coversMesh: coversMesh, rasterViewport: rasterViewport)
        let clipsInverseRectangle = requiresClipCoverage && primitive.inverted && !coversMesh &&
            lowering.kind == 2 && lowering.mode == 1
        return draw.encode(in: renderPass, backend: self, blendState: blendState,
                           clipsInverseRectangle: clipsInverseRectangle,
                           usesPixelCenterCoordinates: usesPixelCenterCoordinates)
    }
}
