//
//  File: GraphicsContext+BlurInput.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

extension GraphicsContext {
    func drawWithBlurInput(
        bounds: CGRect,
        style: RBDisplayList.FilterStyle<RBFilter.GaussianBlur>,
        minimumScale: Float,
        layerScale: Float? = nil,
        requiresInputLayer: Bool = false,
        content: (GraphicsContext) -> Void
    ) -> Bool {
        let axes = RBDisplayList.Style.axisScales(style.transform)
        let density = (axes.x + axes.y) * 0.5 * Float(contentScaleFactor)
        let scale = layerScale ?? style.filter.layerScale(density, minimum: minimumScale)
        guard scale.isFinite, scale > 0, scale <= 1 else { return false }
        // Reduced inputs sample on a viewport-local grid. Padding in the
        // destination must not shift that grid by a fraction of a texel.
        let inputViewport = scale == 1 ? viewport : CGRect(origin: .zero, size: viewport.size)
        let clipToPixels = RBAffineTransform.clipToPixels(in: inputViewport)
        let worldToPixels = viewTransform.concatenating(clipToPixels)
        let worldToInput = worldToPixels.concatenating(
            CGAffineTransform(scaleX: CGFloat(scale), y: CGFloat(scale)))
        let inputBounds = bounds.applying(transform).applying(worldToInput)
        let radii = axes * (Float(contentScaleFactor) * scale * style.filter.radii)
        let margin = RBFilter.GaussianBlur.pixelMargins(radii)
        let outputBounds = inputBounds.insetBy(dx: -CGFloat(margin.x), dy: -CGFloat(margin.y))
        let clip = style.clipBoundingRect.applying(worldToInput)
            .intersectionBounds(
                inputViewport.applying(
                    CGAffineTransform(scaleX: CGFloat(scale), y: CGFloat(scale))
                ))
        if !requiresInputLayer, !drawingBackend.discardsColor, scale == 1, clip.contains(outputBounds) { return false }
        let output = outputBounds.integral.intersectionBounds(clip.integral)
        guard !output.isNull, !output.isEmpty else { return true }
        // Region adjustment keeps bilinear taps in transparent surrounding
        // pixels. Tasks that sample the transparent exterior, reduce the
        // input or discard color share one additional border pixel.
        // Only source pixels within the backwards-expanded receiving ROI can
        // contribute. A large offscreen source must not size the input target.
        let requiredSource = inputBounds.intersectionBounds(
            output.insetBy(dx: -CGFloat(margin.x), dy: -CGFloat(margin.y)))
        // The integer receiving ROI does not replace the fractional layer
        // bounds consumed by the filter's bilinear-margin adjustment.
        let adjustedOutput = output.intersectionBounds(outputBounds)
            .insetBy(dx: -1.5, dy: -1.5)
        var extent = requiredSource.union(adjustedOutput).integral
        if needsSourceCoverage || scale != 1 || drawingBackend.discardsColor {
            extent = extent.insetBy(dx: -1, dy: -1)
        }
        guard [extent.minX, extent.minY, extent.width, extent.height]
            .allSatisfy(\.isFinite),
              extent.width > 0, extent.height > 0,
              extent.width < CGFloat(Int32.max), extent.height < CGFloat(Int32.max)
        else {
            contentBoundsState.hasFailedPaint = true
            Log.error("GraphicsContext blur input extent is invalid.")
            return true
        }
        let frame = extent.applying(worldToInput.inverted())
        guard
            let backend = drawingBackend.makeChild(resolution: extent.size, colorFormat: colorFormat),
            var input = GraphicsContext(
                sceneResources: sceneResources,
                environment: environment,
                viewport: CGRect(origin: .zero, size: extent.size),
                contentOffset: CGPoint(
                    x: (worldToInput.tx - extent.minX) /
                    (contentScaleFactor * CGFloat(scale)),
                    y: (worldToInput.ty - extent.minY) /
                    (contentScaleFactor * CGFloat(scale))),
                contentScaleFactor: contentScaleFactor * CGFloat(scale),
                backend: backend)
        else {
            contentBoundsState.hasFailedPaint = true
            return true
        }
        input.viewTransform =
            worldToInput
            .concatenating(
                CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
            .concatenating(
                CGAffineTransform(a: 2 / extent.width, b: 0,
                                  c: 0, d: -2 / extent.height,
                                  tx: -1, ty: 1))
        input.transform = transform
        input.deviceClipBoundingRect = deviceClipBoundingRect
        // The receiving composition owns context opacity. Filtering must see
        // unattenuated input, including pixels outside the receiving clip.
        input.opacity = 1
        input.blendMode = .normal
        input.symbols = symbols
        // Resampling precedes the receiving clip. Masking the reduced texture
        // first would interpolate transparent clip-edge texels into its output.
        let inputStyle = style.copy(using: input.storage.destinationList.builder)
        inputStyle.transform = style.transform
        inputStyle.hasClip = style.hasClip
        inputStyle.clip = nil
        inputStyle.clipBoundingRect = frame
        input.storage.state.pointee.installPreparedStyle(inputStyle)
        input.drawingBackend.discardsColor = drawingBackend.discardsColor
        input.drawingBackend.hasExtendedFilterInput = true
        input.drawingBackend.copiesLayerContents = drawingBackend.copiesLayerContents
        if scale == 1 {
            // Unit-scale padding changes the target origin, not the final
            // Image's receiving pixel basis.
            input.drawingBackend.fragmentOutputOffset = drawingBackend.fragmentOutputOffset +
                CGPoint(x: extent.minX - viewport.minX, y: extent.minY - viewport.minY)
        }
        guard input.clear(with: .clear) else {
            contentBoundsState.hasFailedPaint = true
            return true
        }
        if hasRecordedClips {
            guard let clipped = input.resolvingClips(recordedClipValues) else {
                return true
            }
            input = clipped
        }
        content(input)
        guard let texture = layerOutput(input),
              input.contentBoundsState.hasFilterInput || input.drawingBackend.hasQueuedFilterInput
        else { return true }
        if input.colorFormat == .rgba16Float && !preserveExtendedColor() {
            return true
        }
        var destination = self
        destination.transform = .identity
        // The input mask limits the source. Its blur extends beyond that
        // mask and is clipped only by the filter's receiving clip.
        destination.deviceClipBoundingRect = style.clipBoundingRect
        guard let destination = destination.resolvingClips(style.clipValues,
            primitiveBounds: destination.deviceClipBoundingRect, solidFillCoverage: true)
        else { return true }
        let encoded = destination.drawingBackend.copyTexture(texture,
            to: destination.renderTargets.source, viewport: destination.viewport,
            frame: frame, transform: CGAffineTransform.identity.concatenating(destination.viewTransform),
            textureFrame: CGRect(origin: .zero, size: extent.size),
            scissor: destination.sourceScissorRect,
            quadraticSamplingBounds: scale == 1 ? nil :
                output.offsetBy(dx: -extent.minX, dy: -extent.minY)
                    .insetBy(dx: -0.5, dy: -0.5))
        if encoded && destination.applyBlendMode(applyMask: true) {
            recordContentBounds(bounds)
        } else {
            contentBoundsState.hasFailedPaint = true
        }
        return true
    }
}
