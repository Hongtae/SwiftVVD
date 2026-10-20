//
//  File: GlyphOutlineRasterizer.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation

/// CPU outline preparation, independent of a mutable face, device or frame.
/// Inputs and results are values; all rasterizer resources retire before return.
package enum GlyphOutlineRasterizer {
    package struct Metrics: Sendable {
        package let unitsPerEm: Double
        package let lowerTop: Double
        package let upperTop: Double
        package let fontTop: Double
        package let stem: Double

        package init(unitsPerEm: Double, lowerTop: Double, upperTop: Double,
                     fontTop: Double, stem: Double) {
            self.unitsPerEm = unitsPerEm
            self.lowerTop = lowerTop
            self.upperTop = upperTop
            self.fontTop = fontTop
            self.stem = stem
        }
    }

    package struct Bitmap: Sendable {
        package let bytes: [UInt8]
        package let info: Font.BitmapInfo
    }

    typealias Element = GlyphOutlineSource.Element

    /// Maps design units to baseline-relative pixels using em linear terms
    /// (a,b,c,d) and an independent pixel phase. Integer placement is external.
    /// Dilation is expressed in em-relative coverage units. Hint metrics must
    /// describe the same selected source; nil disables autohinting explicitly.
    package static func rasterize(
        _ outline: GlyphOutlineSource.Outline,
        unitsPerEm: Double, linear: SIMD4<Double>, phase: SIMD2<Double>,
        dilation: SIMD2<Double>, hint: Metrics?
    ) -> Bitmap? {
        guard let path = pixelPath(outline, unitsPerEm: unitsPerEm, linear: linear, phase: phase) else {
            return nil
        }
        return rasterizePixels(path, linear: linear, dilation: dilation, hint: hint)
    }

    static func pixelPath(_ outline: GlyphOutlineSource.Outline, unitsPerEm: Double,
                          linear: SIMD4<Double>, phase: SIMD2<Double>) -> [Element]? {
        guard unitsPerEm.isFinite, unitsPerEm > 0,
              linear.indices.allSatisfy({ linear[$0].isFinite }),
              phase.x.isFinite, phase.y.isFinite else { return nil }
        let reciprocal = 1 / unitsPerEm
        let matrix = linear * reciprocal
        let path = outline.elements.map { element in
            element.mapPoints { p in
                CGPoint(x: (matrix.z * p.y).addingProduct(matrix.x, p.x) + phase.x,
                        y: (matrix.w * p.y).addingProduct(matrix.y, p.x) + phase.y)
            }
        }
        guard validPath(path) else { return nil }
        // Decide source emptiness in design space. Shear and dilation must not
        // turn a zero-width or zero-height source into covered pixels.
        return outline.controlBounds.isEmpty ? [] : path
    }

    // Kept internal so callers cannot confuse pixel paths with design units.
    static func rasterizePixels(_ path: [Element], linear: SIMD4<Double>,
                                dilation: SIMD2<Double>, hint: Metrics?) -> Bitmap? {
        guard let polygon = preparePixels(path, linear: linear, dilation: dilation, hint: hint) else {
            return nil
        }
        let points = polygon.flatMap(\.points)
        guard let first = points.first else { return empty }
        var lower = first
        var upper = first
        for p in points.dropFirst() {
            lower = CGPoint(x: min(lower.x, p.x), y: min(lower.y, p.y))
            upper = CGPoint(x: max(upper.x, p.x), y: max(upper.y, p.y))
        }
        if (upper.x - lower.x) * 4096 < 31 || (upper.y - lower.y) * 4096 < 31 { return empty }
        // Polygon coordinates are already quantized to 1/4096. The existing
        // rasterizer's outward allocation is therefore the fixed AA rectangle.
        let commands: [Font.OutlineCommand] = polygon.compactMap {
            switch $0 {
            case .move(let p): return .move(to: p)
            case .line(let p): return .line(to: p)
            default: return nil
            }
        }
        guard let result = GlyphOutlineBitmap.rasterizePolygon(commands) else { return nil }
        return Bitmap(bytes: result.bytes, info: result.info)
    }

    private static var empty: Bitmap {
        Bitmap(bytes: [], info: .init(left: 0, top: 0, width: 0, rows: 0, pixelMode: .gray))
    }

    static func preparePixels(_ path: [Element], linear: SIMD4<Double>,
                              dilation: SIMD2<Double>, hint: Metrics?) -> [Element]? {
        guard linear.indices.allSatisfy({ linear[$0].isFinite }),
              dilation.x.isFinite, dilation.y.isFinite,
              validPath(path) else { return nil }
        let scale = sqrt(abs((linear.y * linear.z).addingProduct(linear.x, linear.w)))
        let factor = Double(Float(0.3))
        let amount = SIMD2(min(dilation.x * factor * scale, factor),
                           min(dilation.y * factor * scale, factor))
        guard Float(amount.x).isFinite, Float(amount.y).isFinite else { return nil }
        var dilator = GlyphOutlineDilation(amount: amount)
        var processed = dilator.apply(GlyphOutlineOrientation.orient(path))
        if let hint, linear.x > 0, linear.x == linear.w, linear.y == 0, linear.z == 0,
           linear.x == linear.x.rounded(.towardZero), (7...18).contains(linear.x) {
            guard [hint.unitsPerEm, hint.lowerTop, hint.upperTop, hint.fontTop, hint.stem]
                .allSatisfy(\.isFinite) else { return nil }
            if let transform = GlyphOutlineHint.make(size: linear.x, dilation: amount.y, metrics: hint) {
                processed = processed.map { $0.mapPoints(transform.apply) }
            }
        }
        guard processed.allSatisfy({ $0.points.allSatisfy(admits) }) else { return nil }
        return polygon(processed)
    }

    private static func validPath(_ path: [Element]) -> Bool {
        guard path.count < Int(UInt16.max) else { return false }
        var hasMove = false
        for element in path {
            if case .move = element { hasMove = true }
            else if !hasMove { return false }
            guard element.points.allSatisfy(admits) else { return false }
        }
        return true
    }

    private static func admits(_ p: CGPoint) -> Bool {
        p.x.isFinite && p.y.isFinite &&
            Int32(exactly: (p.x * 256).rounded()) != nil &&
            Int32(exactly: (p.y * 256).rounded()) != nil
    }

    private static func polygon(_ elements: [Element]) -> [Element]? {
        var output: [Element] = []
        var current = CGPoint.zero
        func fixed(_ p: CGPoint) -> CGPoint {
            CGPoint(x: 0.5.addingProduct(4096, p.x).rounded(.towardZero) / 4096,
                    y: 0.5.addingProduct(4096, p.y).rounded(.towardZero) / 4096)
        }
        func append(_ p: CGPoint, move: Bool = false) -> Bool {
            guard output.count < Int(UInt16.max) - 1 else { return false }
            output.append(move ? .move(fixed(p)) : .line(fixed(p)))
            return true
        }
        func flatten(_ p0: CGPoint, _ p1: CGPoint, _ p2: CGPoint, _ p3: CGPoint, depth: Int = 0) -> Bool {
            let a = SIMD2(Double(p0.x), Double(p0.y))
            let b = SIMD2(Double(p1.x), Double(p1.y))
            let c = SIMD2(Double(p2.x), Double(p2.y))
            let d = SIMD2(Double(p3.x), Double(p3.y))
            let twice1 = b + b
            let twice2 = c + c
            let endSum = a + c
            let startSum = b + d
            let q = endSum - twice1
            let r = startSum - twice2
            let threshold = 0.07111111111111111
            if depth > 22 || (q.x * q.x <= threshold && q.y * q.y <= threshold &&
                              r.x * r.x <= threshold && r.y * r.y <= threshold) {
                return append(p3)
            }
            func point(_ p: SIMD2<Double>) -> CGPoint { CGPoint(x: p.x, y: p.y) }
            let merged = endSum + startSum
            let middle = point((twice2 + (twice1 + merged)) * 0.125)
            return flatten(p0, point((a + b) * 0.5), point((twice1 + endSum) * 0.25),
                           middle, depth: depth + 1) &&
                flatten(middle, point((twice2 + startSum) * 0.25), point((c + d) * 0.5),
                        p3, depth: depth + 1)
        }
        for element in elements {
            let narrowed = element.mapPoints { CGPoint(x: Double(Float($0.x)), y: Double(Float($0.y))) }
            switch narrowed {
            case .move(let p):
                guard append(p, move: true) else { return nil }
                current = p
            case .line(let p):
                guard append(p) else { return nil }
                current = p
            case .cubic(let p, let a, let b):
                guard flatten(current, a, b, p) else { return nil }
                current = p
            case .close: output.append(.close)
            case .quad: return nil
            }
        }
        return output
    }
}

extension GlyphOutlineSource.Element {
    var points: [CGPoint] {
        switch self {
        case .move(let p), .line(let p): return [p]
        case .quad(let p, let c): return [c, p]
        case .cubic(let p, let a, let b): return [a, b, p]
        case .close: return []
        }
    }

    func mapPoints(_ transform: (CGPoint) -> CGPoint) -> Self {
        switch self {
        case .move(let p): return .move(transform(p))
        case .line(let p): return .line(transform(p))
        case .quad(let p, let c): return .quad(transform(p), transform(c))
        case .cubic(let p, let a, let b): return .cubic(transform(p), transform(a), transform(b))
        case .close: return .close
        }
    }
}
