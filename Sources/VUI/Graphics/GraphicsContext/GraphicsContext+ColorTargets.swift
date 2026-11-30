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

    func preserveColorFunctionRange(_ color: RecordedColor?) -> Bool {
        // Nonfinite paint is prepared in the receiving color space. Normalized
        // storage converts the source before blending with the backdrop.
        if drawingBackend.usesSuppliedColorFormat, let color,
           color.components.indices.contains(where: { !color.components[$0].isFinite }) {
            return true
        }
        if !drawingBackend.usesSuppliedColorFormat, let color,
           color.components.indices.allSatisfy({ color.components[$0].isFinite }) {
            var info = RBColorInfo()
            info.color(color)
            if info.flags & 2 == 0 { return true }
        }
        return preserveExtendedColor()
    }

    func prepareGradientColorFunctionTarget() -> Bool {
        // Filtered stops can extend the paint range without changing a
        // supplied attachment. The receiving blend handles conversion.
        return drawingBackend.usesSuppliedColorFormat || preserveExtendedColor()
    }

    @discardableResult
    func preserveExtendedColor() -> Bool {
        drawingBackend.preserveExtendedColor()
    }
}
