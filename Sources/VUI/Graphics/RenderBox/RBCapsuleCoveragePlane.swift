//
//  File: RBCapsuleCoveragePlane.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation

// The transverse coordinate of a horizontal hard capsule depends on both
// snapped spans. Keep the paint varying and the longitudinal coordinate
// on the original indexed quad.
struct RBCapsuleCoveragePlane {
    let first: Float
    let samples: [UInt32]
    var last: Float { Float(samples.count - 1) }

    static func prepare(_ corners: [SIMD2<Float>], viewport: CGRect) -> Self? {
        guard corners.count == 4 else { return nil }
        let ticks = RBRasterAxis.ticksPerPixel
        let tile = RBRasterAxis.tileWidth
        let points = corners.map {
            let p = RBPrimitiveRaster.snappedFramebufferPosition(($0.x, $0.y), in: viewport)
            return SIMD2(p.0, p.1) * Float(ticks)
        }
        let a = points[0], c = points[2]
        guard points[1] == SIMD2(c.x, a.y), points[3] == SIMD2(a.x, c.y),
              a.x < c.x, a.y < c.y, abs(a.x) < 32768 * Float(ticks), abs(a.y) < 32768 * Float(ticks),
              abs(c.x) < 32768 * Float(ticks), abs(c.y) < 32768 * Float(ticks),
              viewport.minY >= 0, viewport.maxY <= 32768 else { return nil }
        let width = UInt64(Int(c.x) - Int(a.x))
        let height = UInt64(Int(c.y) - Int(a.y))
        let area = RBRasterAxis.normalizedArea(width * height, rounding: .raster)
        guard let axis = RBRasterAxis.prepare(delta: 1, perpendicular: width, area: area) else { return nil }
        // Include the helper lanes used by the fragment derivative. A whole
        // tile also preserves the original tile origin for clipped draws.
        let top = max(viewport.minY, CGFloat(a.y) / CGFloat(ticks))
        let bottom = min(viewport.maxY, CGFloat(c.y) / CGFloat(ticks))
        guard top < bottom else { return nil }
        let lower = Int(top) / tile * tile
        let upper = (Int(ceil(bottom)) + tile - 1) / tile * tile
        guard let rows = axis.centerWords(from: -0.5, at: Int(a.y), pixels: lower..<upper) else { return nil }
        return Self(first: Float(lower), samples: rows)
    }

    func append(to constants: inout [SIMD4<Float>]) {
        constants.reserveCapacity(constants.count + 1 + samples.count / 4)
        constants.append(SIMD4(first, last, 1, 0))
        for i in stride(from: 0, to: samples.count, by: 4) {
            constants.append(SIMD4(Float(bitPattern: samples[i]), Float(bitPattern: samples[i + 1]),
                                   Float(bitPattern: samples[i + 2]), Float(bitPattern: samples[i + 3])))
        }
    }
}
