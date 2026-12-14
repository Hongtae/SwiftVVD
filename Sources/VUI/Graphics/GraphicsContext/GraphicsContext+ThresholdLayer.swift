//
//  File: GraphicsContext+ThresholdLayer.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

extension GraphicsContext {
    func finish() {
        drawingBackend.finish()
    }

    func drawThresholdLayer(
        _ path: Path, shading: Shading, fillStyle: FillStyle
    ) -> Bool {
        let styles = storage.state.pointee.style?.executionStyles ?? []
        guard styles.count == 1,
            let style = styles[0] as? RBDisplayList.AlphaThresholdStyle,
            style.clips.isEmpty, recordedClips.isEmpty,
            !fillStyle.isEOFilled,
            storage.state.pointee.maskTexture == nil,
            storage.state.pointee.clipScissorRect == nil,
            blendMode == .normal, opacity.isFinite, (0...1).contains(opacity),
            case let .color(color)? = shading.singleProperty
        else { return false }
        if fillStyle.isAntialiased, case .ellipse = path.storage,
           style.effect.minimum > 0, style.effect.canRenderPrepared, style.filterOptions.isEmpty,
           RBDisplayList.Style.isFiniteInvertible(transform),
           RBDisplayList.Style.isFiniteInvertible(style.transform) {
            // The prepared task stores the filtered alpha before composing
            // the group's opacity, just as it does for a recorded ellipse.
            return drawWithPreparedStyle(preparesAlphaThreshold: true) {
                $0.fill(path, with: shading, style: fillStyle)
            }
        }
        guard !fillStyle.isAntialiased, case .rect = path.storage,
              transform.b == 0, transform.c == 0 else { return false }
        let resolved = color.resolve(in: environment)
        guard
            [resolved.red, resolved.green, resolved.blue, resolved.opacity]
                .allSatisfy(\.isFinite),
            let primitive = FilledPrimitive(path: path, color: resolved)
        else { return false }
        if resolved.opacity <= 0 {
            recordContentBounds(path.boundingBoxOfPath, transparent: true)
            return true
        }
        let pixels =
            transform
            .concatenating(CGAffineTransform(translationX: contentOffset.x,
                                             y: contentOffset.y))
            .concatenating(CGAffineTransform(scaleX: contentScaleFactor,
                                             y: contentScaleFactor))
            .concatenating(CGAffineTransform(translationX: viewport.minX,
                                             y: viewport.minY))
        let inputBounds = primitive.bounds(transform: pixels)
        guard FilledPrimitive.hasIntegralBounds(inputBounds),
            [
                inputBounds.minX,
                inputBounds.minY,
                inputBounds.width,
                inputBounds.height
            ].allSatisfy(\.isFinite)
        else { return false }
        let effect = style.effect
        let outputBounds = effect.bounds(inputBounds).intersectionBounds(viewport)
        if outputBounds.isNull || outputBounds.isEmpty {
            recordContentBounds(path.boundingBoxOfPath, transparent: true)
            return true
        }
        // The layer has been selected. An allocation or encoding failure
        // must not retry the draw through a different coverage path.
        guard let frame = drawingBackend.queuedRenderPass(viewport: viewport,
                                                          extraAttachments: .layer) else {
            contentBoundsState.hasFailedPaint = true
            return true
        }
        guard frame.renderThresholdLayer(
            rect: primitive.rect,
            color: primitive.color,
            transform: transform.concatenating(viewTransform),
            inputBounds: inputBounds,
            outputBounds: outputBounds,
            effect: effect,
            opacity: Float16(opacity)) else {
            finish()
            contentBoundsState.hasFailedPaint = true
            return true
        }
        recordContentBounds(path.boundingBoxOfPath, after: frame)
        return true
    }
}
