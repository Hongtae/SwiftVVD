//
//  File: RBCoverage+Simplification.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation

extension RBCoverage.Path {
    func simplify(using visitor: RBCoverage.Visitor) {
        var source = path
        var basis = RBAffineTransform(transform ?? .identity)
        var shape: RBPath.Shape?
        source.applyShape { shape = $0 }
        while case let .transformed(nested, matrix) = shape {
            basis = RBAffineTransform(matrix) * basis
            source = nested
            shape = nil
            source.applyShape { shape = $0 }
        }
        guard case let .stroked(nested, style) = shape,
              style.width.isFinite, style.miterLimit.isFinite, style.phase.isFinite,
              style.dash.allSatisfy(\.isFinite) else { return }
        if style.width <= 0 {
            var empty = RBCoverage.Primitive()
            empty.mode = 1
            visitor.visit(empty)
            return
        }
        let scales = basis.scale2()
        guard scales.x.isFinite, scales.y.isFinite,
              abs(scales.x - scales.y) < Float(bitPattern: 0x38d1b717),
              basis.origin.x.isFinite, basis.origin.y.isFinite else { return }
        source = nested
        let scale = (scales.x + scales.y) * 0.5
        guard scale > 0 else { return }
        let width = Float(style.width * Double(scale))
        guard width.isFinite, width > 0 else { return }
        var dash = style.dash.map { abs(Float($0) * scale) }
        if !dash.count.isMultiple(of: 2) { dash += dash }
        let sum = dash.reduce(Float(0), +)
        guard sum.isFinite, dash.allSatisfy(\.isFinite) else { return }
        if !(sum > Float(bitPattern: 0x34000000)) { dash.removeAll() }
        if dash.isEmpty, isPrimitiveStrokeBasis(basis),
           let primitive = primitiveStroke(source, basis: basis, width: width, style: style, mode: mode) {
            visitor.visit(primitive)
            return
        }
        // Primitive refusal does not discard the typed stroke receiver. The
        // fallback owns the original nested path and the outer stroke basis.
        let temporary = RBHeap.Storage.make(inlineCapacity: 512)
        dash.withUnsafeBufferPointer { pattern in
            let path = RBCoverage.StrokeablePath(path: source, transform: basis.cgAffineTransform,
                width: width, phase: Float(style.phase), dash: pattern, heap: temporary)
            visitor.visit(RBCoverage.Stroke(path: path, cap: style.cap,
                join: style.join == .miter && style.miterLimit <= 0 ? .bevel : style.join,
                mode: mode, miterLimit: Float(style.miterLimit)))
        }
    }
}

private func isPrimitiveStrokeBasis(_ basis: RBAffineTransform) -> Bool {
    (basis.x.x == basis.y.y && basis.x.y == 0 && basis.y.x == 0) ||
        (basis.x.x == 0 && basis.y.y == 0 && basis.x.y == basis.y.x)
}

extension RBCoverage.Stroke where Path == RBCoverage.StrokeablePath {
    func simplify(using visitor: RBCoverage.Visitor) {
        if path.width <= 0 {
            var empty = RBCoverage.Primitive()
            empty.mode = 1
            visitor.visit(empty)
            return
        }
        guard path.dash.isEmpty else { return }
        let basis = RBAffineTransform(path.transform?.pointee ?? .identity)
        guard isPrimitiveStrokeBasis(basis) else { return }
        let style = VUI.Path.PathData.Stroke(StrokeStyle(lineWidth: CGFloat(path.width),
            lineCap: cap, lineJoin: join, miterLimit: CGFloat(miterLimit)))
        if let primitive = primitiveStroke(path.path, basis: basis, width: path.width,
                                           style: style, mode: mode) {
            visitor.visit(primitive)
        }
    }
}

private func primitiveStroke(_ path: RBPath, basis: RBAffineTransform,
                             width: Float, style: VUI.Path.PathData.Stroke, mode: UInt8) -> RBCoverage.Primitive? {
    let rectangularJoin = style.width < 1.5 || style.join == .miter &&
        style.miterLimit >= Double(bitPattern: 0x3ff6a09e60000000)
    var result: RBCoverage.Primitive?
    func prepared(_ rect: CGRect, matrix: CGAffineTransform) -> RBCoverage.Primitive? {
        guard [rect.origin.x, rect.origin.y, rect.size.width, rect.size.height]
            .allSatisfy({ $0.isFinite && abs($0) <= 32767 }) else { return nil }
        var primitive = RBCoverage.Primitive()
        primitive.rect = RBRect(origin: SIMD2(Float(rect.origin.x), Float(rect.origin.y)),
            size: SIMD2(Float(rect.size.width), Float(rect.size.height)))
            .standardized.applying(matrix)
        primitive.mode = mode
        primitive.strokeWidth = width
        return primitive
    }
    func rounded(_ rect: CGRect, corner: CGSize, matrix: CGAffineTransform) -> RBCoverage.Primitive? {
        guard var primitive = prepared(rect, matrix: matrix) else { return nil }
        let corner = RBPathMapper.clampedCornerSize(corner, in: rect)
        let rx = Double(max(Float(corner.width), 0))
        let ry = Double(max(Float(corner.height), 0))
        let x = abs(Float((Double(matrix.a) * rx).addingProduct(Double(matrix.c), ry)))
        let y = abs(Float((Double(matrix.b) * rx).addingProduct(Double(matrix.d), ry)))
        primitive.kind = 2
        if x > 0 && y > 0 {
            guard x / y == 1 else { return nil }
            primitive.kind = primitive.rect.size.x == primitive.rect.size.y &&
                x == y && primitive.rect.size.x * 0.5 == x ? 5 : 3
        }
        primitive.cornerRadii = SIMD4(repeating: y)
        return primitive
    }
    path.applyShape { shape in
        switch shape {
        case let .transformed(path, matrix):
            let nested = RBAffineTransform(matrix)
            guard isPrimitiveStrokeBasis(nested) else { return }
            result = primitiveStroke(path, basis: nested * basis, width: width, style: style, mode: mode)
        case let .line(first, last):
            func point(_ p: CGPoint) -> SIMD2<Double> {
                SIMD2(basis.origin.x.addingProduct(basis.x.x, Double(p.x))
                          .addingProduct(basis.y.x, Double(p.y)),
                      basis.origin.y.addingProduct(basis.x.y, Double(p.x))
                          .addingProduct(basis.y.y, Double(p.y)))
            }
            let first = point(first), last = point(last), delta = last - first
            guard [first.x, first.y, last.x, last.y].allSatisfy({ $0.isFinite && abs($0) <= 32767 }) else { return }
            var primitive = RBCoverage.Primitive()
            primitive.rect = RBRect(origin: SIMD2(Float(first.x), Float(first.y)),
                                    size: SIMD2(Float(delta.x), Float(delta.y)))
            primitive.kind = style.cap == .butt ? 6 : style.cap == .round ? 7 : 8
            primitive.mode = mode
            primitive.strokeWidth = width
            result = primitive
        case let .rect(rect, matrix):
            let matrix = RBAffineTransform(matrix)
            guard isPrimitiveStrokeBasis(matrix), rectangularJoin,
                  var primitive = prepared(rect, matrix: (matrix * basis).cgAffineTransform) else { return }
            primitive.kind = 2
            result = primitive
        case let .ellipse(rect, matrix):
            let matrix = RBAffineTransform(matrix)
            guard isPrimitiveStrokeBasis(matrix), rect.size.width == rect.size.height,
                  var primitive = prepared(rect, matrix: (matrix * basis).cgAffineTransform) else { return }
            primitive.kind = 5
            primitive.aspect = primitive.rect.size.x / primitive.rect.size.y
            let inverse: Float = 1 / primitive.aspect
            primitive.rect.origin.x *= inverse
            primitive.rect.size.x *= inverse
            primitive.cornerRadii = SIMD4(repeating: primitive.rect.size.y * 0.5)
            result = primitive
        case let .roundedRect(rect, corner, cornerStyle, matrix):
            let matrix = RBAffineTransform(matrix)
            guard cornerStyle == .circular, isPrimitiveStrokeBasis(matrix) else { return }
            result = rounded(rect, corner: corner, matrix: (matrix * basis).cgAffineTransform)
        case let .unevenRoundedRect(rect, radii, cornerStyle, matrix):
            let matrix = RBAffineTransform(matrix)
            guard cornerStyle == .circular, isPrimitiveStrokeBasis(matrix),
                  rectangularJoin || (0..<4).allSatisfy({ radii[$0] != 0 }) else { return }
            let combined = matrix * basis
            if radii.x == radii.y && radii.y == radii.z && radii.z == radii.w {
                result = rounded(rect, corner: CGSize(width: radii.x, height: radii.x),
                                 matrix: combined.cgAffineTransform)
                return
            }
            guard var primitive = prepared(rect, matrix: combined.cgAffineTransform) else { return }
            let clamped = RBPathMapper.clampedCornerRadii(radii, in: rect)
            let scale = Float(abs(combined.x.y == 0 ? combined.x.x : combined.x.y))
            primitive.kind = 3
            primitive.cornerRadii = SIMD4(Float(clamped.x), Float(clamped.y),
                                          Float(clamped.z), Float(clamped.w)) * scale
            result = primitive
        case .stroked: break
        }
    }
    return result
}
