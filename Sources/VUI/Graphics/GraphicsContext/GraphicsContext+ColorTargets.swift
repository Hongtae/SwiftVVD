//
//  File: GraphicsContext+ColorTargets.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

extension GraphicsContext {
    func prepareColorFilterInput() -> Bool {
        guard colorFormat != .rgba16Float else { return true }
        let styles = storage.state.pointee.style?.executionStyles ?? []
        let changesColor = styles.contains {
            guard let function = $0.colorMatrixFunction else { return false }
            return function.colorMatrix(options: $0.filterOptions) != .identity
        }
        // A later alpha amplification cannot recover color or alpha that
        // was already quantized while rasterizing the original paint.
        return !changesColor || preserveExtendedColor()
    }

    @discardableResult
    func preserveExtendedColor() -> Bool {
        drawingBackend.preserveExtendedColor()
    }
}
