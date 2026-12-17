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
        // The storage buffer uses byte addresses. Word offsets need only
        // 30 bits. The high two bits select the axis and an optional pair
        // of direction coefficients. A 15-bit end pixel leaves one bit
        // in the transverse range for a two-dimensional sample grid.
        private static let directionFlag: UInt32 = 1 << 30
        private static let gridFlag: UInt32 = 1 << 31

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
                let inverse = RBRasterAxis.inverseAxisLength(length, squared: squared)
                let sign = length * inverse
                let projected = squared * inverse
                let magnitude = abs(sign)
                if magnitude != 1 {
                    // Keep the same rounded direction at the vertex even
                    // when the segment cannot carry center samples.
                    if entries.isEmpty { entries = .init(repeating: .zero, count: points.count - 3) }
                    entries[index] = SIMD4(0, projected.bitPattern, magnitude.bitPattern,
                                           (1 / magnitude).bitPattern)
                }
                var span = projected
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
                func extent(_ point: LinePoint, _ cap: Bool, _ adjacent: SIMD2<Float>)
                    -> (along: Float, across: Float)? {
                    let width = radius * magnitude
                    if cap { return (radius, width) }
                    if point.join != 1 { return (0, width) }
                    if adjacent[axis] * sign <= 0 { return (radius, width) }
                    guard adjacent[1 - axis] == 0 else { return nil }
                    return (0.5, radius * (1 / magnitude))
                }
                guard let first = extent(start, firstCap, start.position - previous.position),
                      let last = extent(end, lastCap, following.position - end.position) else { continue }
                let normal = axis == 0 ? sign : -sign
                let u = SIMD2(-first.along, span + last.along)
                let widths = SIMD2(first.across, last.across)
                let a = SIMD2(repeating: origin) + u * sign
                let center = start.position[1 - axis]
                let normalSign: Float = normal < 0 ? -1 : 1
                let b = SIMD2(repeating: center) + SIMD2(-widths.x, widths.x) * normalSign
                let coordinates = SIMD2(-widths.x, widths.x) * magnitude
                guard let along = Axis(a, values: (u * magnitude) * magnitude,
                                       dimension: axis, viewport: viewport, clip: clip),
                      let across = Axis(b, values: coordinates, dimension: 1 - axis,
                                        viewport: viewport, clip: clip) else { continue }
                let area = RBRasterAxis.normalizedArea(along.size * across.size, rounding: .raster)
                let us: [UInt32]
                let vs: [UInt32]
                var range = across.range
                if widths.x == widths.y {
                    // Only the ends use longitudinal distance. Even when
                    // normalization changes the direction, equal widths
                    // still need only a single row of transverse samples.
                    let tail = Int(ceil(radius)) + 1
                    guard let x = along.samples(perpendicular: across.size, area: area, ends: tail),
                          let y = across.samples(perpendicular: along.size, area: area) else { continue }
                    us = x
                    vs = y
                } else {
                    // A mixed join and cap require two planes. Both ends
                    // must still snap to the same framebuffer grid.
                    let other = SIMD2(repeating: center) + SIMD2(-widths.y, widths.y) * normalSign
                    guard let opposite = Axis(other, values: coordinates, dimension: 1 - axis,
                                              viewport: viewport, clip: clip),
                          opposite.start == across.start, opposite.size == across.size,
                          let y = Self.crossSamples(along: along, across: across,
                              vertical: axis == 1, direction: sign, normal: normal,
                              widths: widths * magnitude, area: area),
                          let x = along.samples(perpendicular: across.size, area: area) else { continue }
                    us = x
                    vs = y
                    range |= Self.gridFlag
                }
                if entries.isEmpty { entries = .init(repeating: .zero, count: points.count - 3) }
                let startWord = points.count * 4 + entries.count * 4 + samples.count
                guard startWord < Self.directionFlag else { return }
                var offset = UInt32(startWord) | (UInt32(axis) << 31)
                if magnitude != 1 {
                    offset |= Self.directionFlag
                    samples.append(magnitude.bitPattern)
                    samples.append((1 / magnitude).bitPattern)
                }
                entries[index] = SIMD4(offset, projected.bitPattern, along.range, range)
                samples.append(contentsOf: us)
                samples.append(contentsOf: vs)
            }
        }

        // At an axis-aligned bisector one end may use the reciprocal
        // direction, while the cap uses the direction twice. The center
        // then depends on both axes. Keep the two triangles separate.
        private static func crossSamples(along: Axis, across: Axis, vertical: Bool,
                                         direction: Float, normal: Float,
                                         widths: SIMD2<Float>, area: RBRasterAxis.AreaReciprocal)
            -> [UInt32]? {
            let ticks = RBRasterAxis.ticksPerPixel
            let tile = RBRasterAxis.tileWidth
            let u = along.pixels.lowerBound / tile * tile
            let v = across.pixels.lowerBound / tile * tile
            guard along.pixels.upperBound <= u + tile, across.pixels.upperBound <= v + tile
            else { return nil }
            let width = Int(along.size)
            let height = Int(across.size)
            let left = along.start, right = left + (direction < 0 ? -width : width)
            let top = across.start, bottom = top + (normal < 0 ? -height : height)
            let a = -widths.x, b = -widths.y
            let corners = [(left, top, a), (right, top, b), (right, bottom, -b), (left, bottom, -a)]
            func plane(_ first: Bool) -> RBRasterAxis.Plane? {
                let indices = first ? [0, 1, 2] : [0, 2, 3]
                let leading = indices.map { corners[$0] }.min { p, q in
                    vertical ? (p.0, p.1) < (q.0, q.1) : (p.1, p.0) < (q.1, q.0)
                }!
                let offset = SIMD2(u * ticks - leading.0, v * ticks - leading.1)
                guard let x = RBRasterAxis.difference(first ? b : -b, first ? a : -a,
                    from: leading.2, direction: direction.sign == .minus ? -1 : 1,
                    perpendicular: across.size, area: area),
                    let y = RBRasterAxis.difference(first ? -b : -a, first ? b : a,
                        from: leading.2, direction: normal.sign == .minus ? -1 : 1,
                        perpendicular: along.size, area: area) else { return nil }
                return RBRasterAxis.Plane(a: x, b: y, offset: offset, first: leading.2)
            }
            guard let upper = plane(true), let lower = plane(false) else { return nil }
            var samples: [UInt32] = []
            samples.reserveCapacity(along.pixels.count * across.pixels.count)
            for j in across.pixels {
                let y = (j * ticks + ticks / 2 - top) * (normal < 0 ? -width : width)
                for i in along.pixels {
                    let x = (i * ticks + ticks / 2 - left) * (direction < 0 ? -height : height)
                    let first = x > y || (x == y && direction > 0)
                    samples.append((first ? upper : lower).sample(i - u, j - v))
                }
            }
            return samples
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
                guard let source = bytes.baseAddress, !bytes.isEmpty else { return }
                target.copyMemory(from: source, byteCount: bytes.count)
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
