//
//  File: RBShape.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation

// Mutable preparation state belongs to the shared shape, not a recorded item
// or a value-state copy. Geometry consumers remain separate from this mode.
final class RBShape {
    private(set) var renderingMode: UInt32 = 0
    private(set) var renderingModeArgument: CGFloat = 0

    var isAntialiased: Bool { renderingMode != 1 }

    func setRenderingMode(style: FillStyle, shapeDistance: CGFloat) {
        if shapeDistance.isNaN {
            renderingMode = style.isAntialiased ? 0 : 1
        } else {
            renderingMode = shapeDistance >= 0 ? 2 : 3
            renderingModeArgument = abs(shapeDistance)
        }
    }
}
