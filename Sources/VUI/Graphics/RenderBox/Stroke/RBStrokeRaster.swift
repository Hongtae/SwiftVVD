//
//  File: RBStrokeRaster.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

extension RBStroke {
    // A hard edge passing through a pixel center must use the same distance
    // on both triangles. A one-ulp change can otherwise flip an entire row.
    struct Raster {
        private var entries: [SIMD4<UInt32>] = []
        private var samples: [UInt32] = []

        init(_ points: [LinePoint], info: RBCoverage.StrokeInfo,
             basis: RBAffineTransform, viewport: CGRect, clip: CGRect) {
            guard info.mode == 1, basis == .identity, points.count >= 4,
                  clip.minX >= 0, clip.minY >= 0, clip.maxX <= 32768, clip.maxY <= 32768 else { return }

            for index in 0..<(points.count - 3) {
                let start = points[index + 1], end = points[index + 2]
                let delta = end.position - start.position
                guard min(start.join, end.join) >= 0, start.radius == end.radius,
                      (delta.x == 0) != (delta.y == 0) else { continue }
                let axis = delta.y == 0 ? 0 : 1
                let length = delta[axis]
                let squared = length * length
                guard squared.isNormal else { continue }
                let inverse = Float(1 / sqrt(Double(squared)))
                let sign = length * inverse
                guard abs(sign) == 1 else { continue }
                var span = squared * inverse
                var origin = start.position[axis]
                let previous = points[index], following = points[index + 3]
                let firstCap = previous.join == -3, lastCap = following.join == -3
                if info.cap == .butt {
                    if firstCap && span > 1 {
                        origin += sign
                        span -= 1
                    }
                    if lastCap && span > 1 { span -= 1 }
                }

                // A forward, smooth continuation uses a bisector. It remains
                // separable only for a collinear continuation.
                let radius = start.radius + 0.5
                guard radius > 0, radius < 32768 else { continue }
                func extent(_ point: LinePoint, _ cap: Bool, _ adjacent: SIMD2<Float>) -> Float? {
                    if cap { return radius }
                    if point.join != 1 { return 0 }
                    if adjacent[axis] * sign <= 0 { return radius }
                    return adjacent[1 - axis] == 0 ? 0.5 : nil
                }
                guard let first = extent(start, firstCap, start.position - previous.position),
                      let last = extent(end, lastCap, following.position - end.position) else { continue }
                let normal = axis == 0 ? sign : -sign
                let u = SIMD2(-first, span + last)
                let v = SIMD2(-radius, radius)
                let a = SIMD2(repeating: origin) + u * sign
                let b = SIMD2(repeating: start.position[1 - axis]) + v * normal
                guard let along = Axis(a, values: u, dimension: axis, viewport: viewport, clip: clip),
                      let across = Axis(b, values: v, dimension: 1 - axis, viewport: viewport, clip: clip) else { continue }
                let area = RBRasterAxis.normalizedArea(along.size * across.size, rounding: .raster)
                // Only the ends use the longitudinal distance. Past the
                // padded caps, all samples share the same side test.
                let tail = Int(ceil(radius)) + 1
                guard let us = along.samples(perpendicular: across.size, area: area, ends: tail),
                      let vs = across.samples(perpendicular: along.size, area: area) else { continue }
                if entries.isEmpty { entries = .init(repeating: .zero, count: points.count - 3) }
                // Offsets count 32-bit words. The high bit selects the major axis.
                let offset = UInt32(points.count * 4 + entries.count * 4 + samples.count)
                entries[index] = SIMD4(offset | (UInt32(axis) << 31), offset + UInt32(us.count),
                                       along.range, across.range)
                samples.append(contentsOf: us)
                samples.append(contentsOf: vs)
            }
        }

        private struct Axis {
            let start: Int
            let size: UInt64
            let first: Float
            let delta: Float
            let pixels: Range<Int>

            var range: UInt32 {
                UInt32(pixels.lowerBound) | UInt32(pixels.upperBound - 1) << 16
            }

            init?(_ coordinates: SIMD2<Float>, values: SIMD2<Float>, dimension: Int,
                  viewport: CGRect, clip: CGRect) {
                let vertical = dimension == 1
                let scale = (vertical ? -2 : 2) / Float(vertical ? viewport.height : viewport.width)
                let offset = (vertical ? 1 : -1) - Float(vertical ? viewport.minY : viewport.minX) * scale
                func pixel(_ x: Float) -> Float {
                    let q = offset.addingProduct(x, scale)
                    let p = RBPrimitiveRaster.snappedFramebufferPosition((q, q), in: viewport)
                    return vertical ? p.1 : p.0
                }
                let a = pixel(coordinates.x), b = pixel(coordinates.y)
                guard abs(a) < 32768, abs(b) < 32768, a != b else { return nil }
                let lo = max(Int(floor(min(a, b))), Int(vertical ? clip.minY : clip.minX))
                let hi = min(Int(ceil(max(a, b))), Int(vertical ? clip.maxY : clip.maxX))
                guard lo < hi else { return nil }
                let ticks = Float(RBRasterAxis.ticksPerPixel)
                start = Int(a * ticks)
                size = UInt64(abs(start - Int(b * ticks)))
                first = values.x
                delta = a < b ? values.y - values.x : values.x - values.y
                pixels = lo..<hi
            }

            func samples(perpendicular: UInt64, area: RBRasterAxis.AreaReciprocal,
                         ends: Int? = nil) -> [UInt32]? {
                guard let axis = RBRasterAxis.prepare(delta: delta, perpendicular: perpendicular, area: area)
                else { return nil }
                if let ends, 2 * ends < pixels.count {
                    guard var leading = axis.centerWords(from: first, at: start, pixels: pixels.prefix(ends)),
                          let trailing = axis.centerWords(from: first, at: start, pixels: pixels.suffix(ends))
                    else { return nil }
                    leading.append(contentsOf: trailing)
                    return leading
                }
                return axis.centerWords(from: first, at: start, pixels: pixels)
            }
        }

        // Keep the original point array contiguous. The optional lookup table
        // follows it in the same frame-owned storage binding.
        var additionalByteCount: Int {
            entries.count * MemoryLayout<SIMD4<UInt32>>.stride + samples.count * MemoryLayout<UInt32>.stride
        }

        func upload(_ points: [LinePoint], in arena: RenderUploadBufferArena) -> (RBBufferRegion, UInt32)? {
            if entries.isEmpty {
                return arena.copy(points).map { ($0, 0) }
            }
            let start = points.count * MemoryLayout<LinePoint>.stride
            let size = start + additionalByteCount
            guard size <= UInt32.max, let region = arena.allocate(length: size, alignment: 16) else { return nil }
            var target = region.resource.contents.advanced(by: region.offset)
            func append(_ bytes: UnsafeRawBufferPointer) {
                target.copyMemory(from: bytes.baseAddress!, byteCount: bytes.count)
                target = target.advanced(by: bytes.count)
            }
            points.withUnsafeBytes(append)
            entries.withUnsafeBytes(append)
            samples.withUnsafeBytes(append)
            region.buffer.flush()
            return (region, UInt32(start))
        }
    }
}
