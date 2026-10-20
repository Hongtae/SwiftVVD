//
//  File: StaticTrueTypeOutlineSource.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation

struct StaticTrueTypeOutlineSource: Sendable {
    let glyphs: TrueTypeGlyphData
    let horizontalMetrics: OutlineData
    let metricCount: Int

    init(head: OutlineData, maxp: OutlineData, loca: OutlineData, glyf: OutlineData,
         hhea: OutlineData, hmtx: OutlineData) throws {
        glyphs = try TrueTypeGlyphData(head: head, maxp: maxp, loca: loca, glyf: glyf)
        metricCount = try Int(hhea.u16(34))
        guard metricCount > 0, metricCount <= glyphs.glyphCount else { throw OutlineError.invalidData }
        try hmtx.check(0, metricCount * 4 + (glyphs.glyphCount - metricCount) * 2)
        horizontalMetrics = hmtx
    }

    private func bearing(_ glyph: Int) throws -> Int {
        let offset = glyph < metricCount ? glyph * 4 + 2 : metricCount * 4 + (glyph - metricCount) * 2
        return try Int(horizontalMetrics.i16(offset))
    }

    func idealBounds(at glyph: Int) throws -> CGRect {
        let data = try glyphs.data(at: glyph)
        if try data.isEmpty || data.i16(0) == 0 { return .zero }
        let xmin = try Int(data.i16(2)), ymin = try Int(data.i16(4))
        let xmax = try Int(data.i16(6)), ymax = try Int(data.i16(8))
        return try CGRect(x: bearing(glyph), y: ymin, width: xmax - xmin, height: ymax - ymin)
    }

    private struct Transform {
        // Kind preserves the arithmetic and buffering boundary even when the
        // coefficients happen to describe an identity transform.
        var kind = 0
        var a = 1.0, b = 0.0, c = 0.0, d = 1.0, tx = 0.0, ty = 0.0

        func apply(_ p: CGPoint) -> CGPoint {
            switch kind {
            case 0: return p
            case 1: return CGPoint(x: tx + p.x, y: ty + p.y)
            case 2: return CGPoint(x: tx.addingProduct(a, p.x), y: ty.addingProduct(d, p.y))
            default:
                return CGPoint(x: (c * p.y).addingProduct(a, p.x) + tx,
                               y: (d * p.y).addingProduct(b, p.x) + ty)
            }
        }

        func followed(by parent: Self) -> Self {
            var result = self
            result.kind = max(kind, parent.kind)
            guard parent.kind != 0 else { return result }
            switch result.kind {
            case 1:
                result.tx += parent.tx
                result.ty += parent.ty
            case 2:
                result.a *= parent.a
                result.d *= parent.d
                result.tx = parent.tx.addingProduct(parent.a, tx)
                result.ty = parent.ty.addingProduct(parent.d, ty)
            default:
                result.a = (parent.c * b).addingProduct(parent.a, a)
                result.b = (parent.d * b).addingProduct(parent.b, a)
                result.c = (parent.c * d).addingProduct(parent.a, c)
                result.d = (parent.d * d).addingProduct(parent.b, c)
                result.tx = (parent.c * ty).addingProduct(parent.a, tx) + parent.tx
                result.ty = (parent.d * ty).addingProduct(parent.b, tx) + parent.ty
            }
            return result
        }
    }

    private func contours(_ glyph: Int, _ program: TrueTypeGlyphData.Program) throws -> [[GlyphOutlineSource.Point]] {
        if program.tags.isEmpty { return [] }
        let data = try glyphs.data(at: glyph)
        let offset = try bearing(glyph) - Int(data.i16(2))
        var result: [[GlyphOutlineSource.Point]] = []
        var start = 0
        for end in program.ends {
            result.append((start...end).map {
                .init(position: CGPoint(x: program.x[$0] + offset, y: program.y[$0]), onCurve: program.tags[$0])
            })
            start = end + 1
        }
        return result
    }

    private func append(_ contours: [[GlyphOutlineSource.Point]], transform: Transform,
                        to output: inout [GlyphOutlineSource.Element]) {
        for contour in contours {
            let first = contour[0], last = contour[contour.count - 1]
            let start: CGPoint
            if first.onCurve { start = first.position }
            else if last.onCurve { start = last.position }
            else {
                start = CGPoint(x: ((first.position.x + last.position.x) / 2).rounded(.towardZero),
                                y: ((first.position.y + last.position.y) / 2).rounded(.towardZero))
            }
            output.append(.move(transform.apply(start)))
            var control: CGPoint? = first.onCurve ? nil : first.position
            for point in contour.dropFirst() {
                if let previous = control {
                    let end = point.onCurve ? point.position : CGPoint(
                        x: (previous.x + point.position.x) / 2, y: (previous.y + point.position.y) / 2)
                    output.append(.quad(transform.apply(end), transform.apply(previous)))
                } else if point.onCurve { output.append(.line(transform.apply(point.position))) }
                control = point.onCurve ? nil : point.position
            }
            if let control { output.append(.quad(transform.apply(start), transform.apply(control))) }
            if contour.count > 1 { output.append(.close) }
        }
    }

    private func render(_ glyph: Int, transform: Transform, ancestors: [Int],
                        remaining: inout Int, output: inout [GlyphOutlineSource.Element]) throws {
        guard ancestors.count <= 16, !ancestors.contains(glyph) else { throw OutlineError.invalidData }
        let program = try glyphs.program(glyph)
        remaining -= program.tags.count + program.components.count
        guard remaining >= 0 else { throw OutlineError.invalidData }
        if program.components.isEmpty {
            append(try contours(glyph, program), transform: transform, to: &output)
            return
        }
        let matched = program.components.contains { $0.flags & 2 == 0 }
        if matched && !ancestors.isEmpty { throw OutlineError.unsupportedProgram }
        var buffered: [CGPoint] = []
        func short(_ value: CGFloat) throws -> Int {
            guard let integer = Int32(exactly: value) else { throw OutlineError.invalidData }
            return Int(Int16(truncatingIfNeeded: integer))
        }
        for record in program.components {
            let child = try glyphs.program(record.glyph)
            if matched && (!child.components.isEmpty || child.ends.enumerated().contains(where: { i, _ in
                !child.tags[i == 0 ? 0 : child.ends[i - 1] + 1]
            })) { throw OutlineError.unsupportedProgram }
            var dx = record.args.x, dy = record.args.y
            if record.flags & 2 == 0 {
                guard dx >= 0, child.x.indices.contains(dy) else { throw OutlineError.invalidData }
                let parent = buffered.indices.contains(dx) ? buffered[dx] : .zero
                dx = try short(parent.x) - Int(Int16(truncatingIfNeeded: child.x[dy]))
                dy = try short(parent.y) - Int(Int16(truncatingIfNeeded: child.y[dy]))
            }
            let m = record.matrix.map { Double($0) / 65536 }
            var local = Transform(kind: 1, a: m[0], b: m[1], c: m[2], d: m[3], tx: Double(dx), ty: Double(dy))
            if record.flags & 0xc8 != 0 {
                local.kind = record.flags & 128 != 0 ? 3 : 2
                if record.flags & 0x1800 == 0x800 {
                    let horizontal: Double
                    let vertical: Double
                    if record.flags & 128 != 0 {
                        horizontal = m[0] == 0 ? abs(m[1]) : m[1] == 0 ? abs(m[0]) : sqrt((m[1] * m[1]).addingProduct(m[0], m[0]))
                        guard horizontal != 0 else { throw OutlineError.unsupportedProgram }
                        vertical = abs((m[1] * m[2]).addingProduct(m[0], m[3]) / horizontal)
                    } else {
                        horizontal = abs(m[0])
                        guard m[0] != 0 else { throw OutlineError.unsupportedProgram }
                        vertical = abs((m[0] * m[3]) / m[0])
                    }
                    local.tx *= horizontal
                    local.ty *= vertical
                }
            } else if record.flags & 2 != 0 ? (dx == 0 && dy == 0) : dx == dy { local.kind = 0 }
            // Buffered point records are populated by direct simple children.
            // A transformed child has its own context and leaves them untouched.
            if matched && local.kind == 0 {
                buffered.append(contentsOf: try contours(record.glyph, child).flatMap { $0.map(\.position) })
            }
            try render(record.glyph, transform: local.followed(by: transform), ancestors: ancestors + [glyph],
                       remaining: &remaining, output: &output)
        }
    }

    func outline(at glyph: Int) throws -> GlyphOutlineSource.Outline {
        var elements: [GlyphOutlineSource.Element] = []
        var remaining = 1_000_000
        try render(glyph, transform: Transform(), ancestors: [], remaining: &remaining, output: &elements)
        return .init(elements: elements, quadraticContours: nil)
    }
}
