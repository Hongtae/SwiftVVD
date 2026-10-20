//
//  File: TrueTypeOutlineSource.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation

struct TrueTypeOutlineSource: Sendable {
    let glyphs: TrueTypeGlyphData
    let gvar: OutlineData
    let coordinates: [Int16]
    let shared: [[Int16]]
    let variationBase: Int
    let wideVariations: Bool

    init(head: OutlineData, maxp: OutlineData, loca: OutlineData,
         glyf: OutlineData, gvar: OutlineData, coordinates: [Int16]) throws {
        guard try gvar.u16(0) == 1, try Int(gvar.u16(4)) == coordinates.count,
              try Int(gvar.u16(12)) == Int(maxp.u16(4)) else { throw OutlineError.invalidData }
        glyphs = try TrueTypeGlyphData(head: head, maxp: maxp, loca: loca, glyf: glyf)
        self.gvar = gvar
        self.coordinates = coordinates
        wideVariations = try gvar.u16(14) & 1 != 0
        variationBase = try Int(gvar.u32(16))
        try gvar.check(20, (glyphs.glyphCount + 1) * (wideVariations ? 4 : 2))
        let count = try Int(gvar.u16(6))
        let offset = try Int(gvar.u32(8))
        try gvar.check(offset, count * coordinates.count * 2)
        shared = try (0..<count).map { tuple in
            try (0..<coordinates.count).map { try gvar.i16(offset + (tuple * coordinates.count + $0) * 2) }
        }
    }

    private func varied(_ glyph: Int, _ program: TrueTypeGlyphData.Program) throws -> [Float] {
        let composite = !program.components.isEmpty
        let n = (composite ? program.components.count : program.x.count) + 4
        let original = composite ? [Float](repeating: 0, count: n * 2) :
            program.x.map(Float.init) + [Float](repeating: 0, count: 4) + program.y.map(Float.init) + [Float](repeating: 0, count: 4)
        // The default instance does not enter the variation interpreter.
        if coordinates.allSatisfy({ $0 == 0 }) { return original }
        func offset(_ i: Int) throws -> Int {
            try variationBase + (wideVariations ? Int(gvar.u32(20 + i * 4)) : Int(gvar.u16(20 + i * 2)) * 2)
        }
        let start = try offset(glyph)
        let end = try offset(glyph + 1)
        guard start <= end else { throw OutlineError.invalidData }
        try gvar.check(start, end - start)
        if start == end { return original }
        return try TrueTypeVariations.apply(data: gvar.slice(start), coordinates: coordinates,
                                           shared: shared, original: original,
                                           ends: program.ends, count: n)
    }

    private func contours(_ glyph: Int, root: Bool, ancestors: [Int]) throws -> [[GlyphOutlineSource.Point]] {
        guard ancestors.count < 64, !ancestors.contains(glyph) else { throw OutlineError.invalidData }
        let program = try glyphs.program(glyph)
        let values = try varied(glyph, program)
        let n = values.count / 2
        if program.components.isEmpty {
            var result: [[GlyphOutlineSource.Point]] = []
            var start = 0
            for end in program.ends {
                var contour: [GlyphOutlineSource.Point] = []
                for i in start...end {
                    func rounded(_ value: Float) throws -> CGFloat {
                        let rounded = (value * (root ? 64 : 1)).rounded(.toNearestOrAwayFromZero)
                        guard let integer = Int32(exactly: rounded) else { throw OutlineError.invalidData }
                        return root ? CGFloat(integer) / 64 : CGFloat(Int16(truncatingIfNeeded: integer))
                    }
                    contour.append(try .init(position: CGPoint(x: rounded(values[i]), y: rounded(values[i + n])),
                                             onCurve: program.tags[i]))
                }
                result.append(contour)
                start = end + 1
            }
            return result
        }
        var result: [[GlyphOutlineSource.Point]] = []
        func wrap(_ value: Int64) -> Int64 { Int64(Int16(truncatingIfNeeded: value)) }
        func product(_ value: Int64, _ coefficient: Int64) -> Int64 { (value * coefficient + 32768) >> 16 }
        for (i, record) in program.components.enumerated() {
            var child = try contours(record.glyph, root: false, ancestors: ancestors + [glyph])
            let m = record.matrix
            child = child.map { contour in contour.map { point in
                let x = Int64(point.position.x)
                let y = Int64(point.position.y)
                return .init(position: CGPoint(x: Double(wrap(product(x, m[0]) + product(y, m[2]))),
                                               y: Double(wrap(product(x, m[1]) + product(y, m[3])))),
                             onCurve: point.onCurve)
            } }
            var dx: Int64
            var dy: Int64
            if record.flags & 2 != 0 {
                func offset(_ arg: Int, _ variation: Float) -> Int64 {
                    let value = (Float(arg) + variation).rounded(.toNearestOrAwayFromZero)
                    return Int64(min(max(value, -32768), 32767))
                }
                dx = offset(record.args.x, values[i])
                dy = offset(record.args.y, values[i + n])
                if record.flags & 0x1800 == 0x800 && record.flags & 0xc8 != 0 {
                    let horizontal = Int64(sqrt(Double(m[0] * m[0] + m[1] * m[1])))
                    guard horizontal != 0 else { throw OutlineError.invalidData }
                    let vertical = abs(m[0] * m[3] / horizontal - m[1] * m[2] / horizontal)
                    dx = wrap(product(dx, horizontal))
                    dy = wrap(product(dy, vertical))
                }
            } else {
                let parentPoints = result.flatMap { $0 }
                let childPoints = child.flatMap { $0 }
                guard parentPoints.indices.contains(record.args.x), childPoints.indices.contains(record.args.y) else {
                    throw OutlineError.invalidData
                }
                let a = parentPoints[record.args.x].position
                let b = childPoints[record.args.y].position
                dx = wrap(Int64(a.x - b.x))
                dy = wrap(Int64(a.y - b.y))
            }
            for contour in child {
                result.append(contour.map { point in
                    .init(position: CGPoint(x: Double(wrap(Int64(point.position.x) + dx)),
                                            y: Double(wrap(Int64(point.position.y) + dy))), onCurve: point.onCurve)
                })
            }
        }
        return result
    }

    func outline(at glyph: Int) throws -> GlyphOutlineSource.Outline {
        let contours = try contours(glyph, root: true, ancestors: [])
        var elements: [GlyphOutlineSource.Element] = []
        func midpoint(_ a: CGPoint, _ b: CGPoint) -> CGPoint {
            CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
        }
        for contour in contours where !contour.isEmpty {
            let first = contour[0]
            let last = contour[contour.count - 1]
            let start = first.onCurve ? first.position : last.onCurve ? last.position : midpoint(last.position, first.position)
            elements.append(.move(start))
            let points = first.onCurve ? Array(contour.dropFirst()) : last.onCurve ? Array(contour.dropLast()) : contour
            var control: CGPoint?
            for point in points {
                if point.onCurve {
                    if let previous = control { elements.append(.quad(point.position, previous)) }
                    else { elements.append(.line(point.position)) }
                    control = nil
                } else {
                    if let previous = control { elements.append(.quad(midpoint(previous, point.position), previous)) }
                    control = point.position
                }
            }
            if let control { elements.append(.quad(start, control)) }
            elements.append(.close)
        }
        return .init(elements: elements, quadraticContours: contours)
    }
}
