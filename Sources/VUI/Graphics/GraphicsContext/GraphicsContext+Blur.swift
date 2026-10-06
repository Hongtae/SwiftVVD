//
//  File: GraphicsContext+Blur.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

extension GraphicsContext {
    func applyBlur(
        radii: SIMD2<Float>, options: BlurOptions, outputBounds: CGRect?,
        linearColor: Bool = false
    ) {
        drawingBackend.applyBlur(radii: radii, options: options, viewport: viewport,
            outputScissor: outputBounds.map { filterScissorRect(bounds: $0) },
            linearColor: linearColor)
    }
}
