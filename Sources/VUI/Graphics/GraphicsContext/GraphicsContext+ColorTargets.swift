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

    func prepareGradientColorFunctionTarget(_ info: RBColorInfo?) -> Bool {
        // The prepared stops determine whether an automatic target needs
        // extended storage. Supplied targets keep their receiving format.
        if drawingBackend.usesSuppliedColorFormat { return true }
        if let info, info.flags & 2 == 0 { return true }
        return preserveExtendedColor()
    }

    @discardableResult
    func preserveExtendedColor() -> Bool {
        guard drawingBackend.preserveExtendedColor() else { return contentBoundsState.rejectPaint() }
        return true
    }
}
