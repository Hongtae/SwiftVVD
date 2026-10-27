//
//  File: RBPrimitiveRaster.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

enum RBPrimitiveRaster {
    static func viewport(for lowering: RBCoverage.Primitive.Lowering,
                         in viewport: CGRect) -> CGRect? {
        guard lowering.innerInsets == .zero,
              lowering.kind == 3 || lowering.kind == 2 && lowering.strokeRadius > 0 else { return nil }
        return self.viewport(in: viewport)
    }

    static func viewport(in viewport: CGRect) -> CGRect {
        // A dyadic extent carries the fixed raster grid through clip space
        // without another division by the semantic viewport's extent.
        return CGRect(origin: viewport.origin,
                      size: CGSize(width: pow(2, ceil(log2(viewport.width))),
                                   height: pow(2, ceil(log2(viewport.height)))))
    }

    static func viewport(containing geometry: CGRect, in viewport: CGRect) -> CGRect {
        let raster = self.viewport(in: viewport)
        let origin = CGPoint(x: min(raster.minX, floor(geometry.minX)),
                             y: min(raster.minY, floor(geometry.minY)))
        let shifted = CGRect(origin: origin, size: raster.size)
        // This viewport is used only while accumulating the Path geometry.
        // Its paint restores the semantic viewport before resolving coverage.
        // Keep the geometry inside the existing raster extent so clipping
        // cannot introduce new rounded edge endpoints.
        guard shifted.intersects(viewport),
              shifted.maxX >= geometry.maxX,
              shifted.maxY >= geometry.maxY else { return raster }
        return shifted
    }

    static func setViewport(_ viewport: CGRect, on encoder: RenderCommandEncoder) {
        encoder.setViewport(Viewport(x: viewport.minX, y: viewport.minY,
                                     width: viewport.width, height: viewport.height,
                                     nearZ: 0, farZ: 1))
    }

    static func position(_ position: Float2, viewport: CGRect,
                         rasterViewport: CGRect? = nil) -> Float2 {
        let scaleX = Float(viewport.width) * 0.5
        let scaleY = Float(viewport.height) * -0.5
        let originX = Float(viewport.minX) + scaleX
        let originY = Float(viewport.minY) - scaleY
        // Quantize framebuffer positions, retaining the original paint and
        // coverage varyings. Ties round away from zero on both axes.
        let x = originX.addingProduct(position.0, scaleX)
        let y = originY.addingProduct(position.1, scaleY)
        let snappedX = abs(x) >= 32768 ? x : (x * 256).rounded(.toNearestOrAwayFromZero) / 256
        let snappedY = abs(y) >= 32768 ? y : (y * 256).rounded(.toNearestOrAwayFromZero) / 256
        let rasterViewport = rasterViewport ?? viewport
        let rasterX = Float(rasterViewport.width) * 0.5
        let rasterY = Float(rasterViewport.height) * -0.5
        return ((snappedX - (Float(rasterViewport.minX) + rasterX)) / rasterX,
                (snappedY - (Float(rasterViewport.minY) - rasterY)) / rasterY)
    }
}
