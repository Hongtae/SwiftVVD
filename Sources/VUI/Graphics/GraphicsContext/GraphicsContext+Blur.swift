//
//  File: GraphicsContext+Blur.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

extension GraphicsContext {
    @discardableResult
    func applyBlur(
        radii: SIMD2<Float>, options: BlurOptions, outputBounds: CGRect?,
        linearColor: Bool = false
    ) -> Bool {
        let encoded = drawingBackend.applyBlur(radii: radii, options: options, viewport: viewport,
            outputScissor: outputBounds.map { filterScissorRect(bounds: $0) },
            linearColor: linearColor)
        if !encoded {
            contentBoundsState.hasFailedPaint = true
            drawingBackend.renderFrame.invalidateResults()
        }
        return encoded
    }
}
