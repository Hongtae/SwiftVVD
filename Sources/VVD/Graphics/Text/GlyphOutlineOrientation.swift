//
//  File: GlyphOutlineOrientation.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation

enum GlyphOutlineOrientation {
    typealias Element = GlyphOutlineSource.Element

    // Orientation is selected for the entire path, preserving holes and the
    // relative winding of its contours. Open contours contribute their closure.
    static func orient(_ path: [Element]) -> [Element] {
        var start = CGPoint.zero
        var current = CGPoint.zero
        var closed = true
        var area = 0.0
        func lineArea(_ end: CGPoint) -> Double {
            ((end.x - current.x) * (current.y + end.y)) * 0.5
        }
        for element in path {
            switch element {
            case .move(let p):
                if !closed { area += lineArea(start) }
                start = p
                current = p
                closed = true
            case .line(let p):
                area += lineArea(p)
                current = p
                closed = false
            case .quad(let p, let c):
                let a = CGPoint(x: current.x.addingProduct(c.x, 2) / 3,
                                y: current.y.addingProduct(c.y, 2) / 3)
                let b = CGPoint(x: p.x.addingProduct(c.x, 2) / 3,
                                y: p.y.addingProduct(c.y, 2) / 3)
                area = cubicArea(current, a, b, p, area)
                current = p
                closed = false
            case .cubic(let p, let a, let b):
                area = cubicArea(current, a, b, p, area)
                current = p
                closed = false
            case .close:
                area += lineArea(start)
                current = start
                closed = true
            }
        }
        if !closed { area += lineArea(start) }
        guard area > 0 else { return path }

        var result: [Element] = []
        var saved: [Element] = []
        current = .zero
        func flush(closing: Bool) {
            guard !saved.isEmpty else { return }
            result.append(.move(current))
            result.append(contentsOf: saved.reversed())
            saved.removeAll(keepingCapacity: true)
            if closing { result.append(.close) }
        }
        for element in path {
            switch element {
            case .move(let p):
                flush(closing: false)
                current = p
            case .line(let p):
                saved.append(.line(current))
                current = p
            case .quad(let p, let c):
                saved.append(.quad(current, c))
                current = p
            case .cubic(let p, let a, let b):
                saved.append(.cubic(current, b, a))
                current = p
            case .close:
                flush(closing: true)
            }
        }
        flush(closing: false)
        return result
    }

    private static func cubicArea(_ p0: CGPoint, _ p1: CGPoint,
                                  _ p2: CGPoint, _ p3: CGPoint, _ total: Double) -> Double {
        var total = total
        let line = ((p3.x - p0.x) * (p0.y + p3.y)) * 0.5
        if p0 != p1 && p1 == p3 && p2 == p3 { return total + line }
        if p0 == p1 && (p0 == p2 || p2 == p3) { total += line }
        let a = (p2.y * 6).addingProduct(p3.y, 10).addingProduct(p1.y, 3) + p0.y
        let b = (p1.y * 6).addingProduct(p0.y, 10).addingProduct(p2.y, 3) + p3.y
        var value = (-(b * p0.x)).addingProduct(p3.x, a)
        value = value.addingProduct(p1.x * 3, (-p2.y).addingProduct(p0.y, 2) - p3.y)
        value = value.addingProduct(p2.x * -3, (-p1.y).addingProduct(p3.y, 2) - p0.y)
        return total + value / 20
    }
}
