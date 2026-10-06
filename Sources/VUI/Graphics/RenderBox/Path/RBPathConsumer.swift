//
//  File: RBPathConsumer.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation

protocol RBPathConsumer: AnyObject {
    func endpath()
    func closepath()
    func moveto(_ point: SIMD2<Double>)
    func lineto(_ point: SIMD2<Double>)
    func quadto(_ control: SIMD2<Double>, _ end: SIMD2<Double>)
    func cubeto(_ first: SIMD2<Double>, _ second: SIMD2<Double>, _ end: SIMD2<Double>)
}

extension RBPathConsumer {
    func append(_ element: Path.Element) {
        func point(_ p: CGPoint) -> SIMD2<Double> { SIMD2(Double(p.x), Double(p.y)) }
        switch element {
        case let .move(p): moveto(point(p))
        case let .line(p): lineto(point(p))
        case let .quadCurve(p, c): quadto(point(c), point(p))
        case let .curve(p, a, b): cubeto(point(a), point(b), point(p))
        case .closeSubpath: closepath()
        }
    }
}

final class RBPathElementConsumer: RBPathConsumer {
    let body: (Path.Element) -> Void

    init(_ body: @escaping (Path.Element) -> Void) { self.body = body }

    private func point(_ p: SIMD2<Double>) -> CGPoint { CGPoint(x: p.x, y: p.y) }
    func endpath() {}
    func closepath() { body(.closeSubpath) }
    func moveto(_ p: SIMD2<Double>) { body(.move(to: point(p))) }
    func lineto(_ p: SIMD2<Double>) { body(.line(to: point(p))) }
    func quadto(_ c: SIMD2<Double>, _ p: SIMD2<Double>) {
        body(.quadCurve(to: point(p), control: point(c)))
    }
    func cubeto(_ a: SIMD2<Double>, _ b: SIMD2<Double>, _ p: SIMD2<Double>) {
        body(.curve(to: point(p), control1: point(a), control2: point(b)))
    }
}

final class RBPathAffineTransformer: RBPathConsumer {
    let destination: any RBPathConsumer
    let matrix: CGAffineTransform

    init(matrix: CGAffineTransform, destination: any RBPathConsumer) {
        self.matrix = matrix
        self.destination = destination
    }

    private func map(_ p: SIMD2<Double>) -> SIMD2<Double> {
        SIMD2(Double(matrix.tx).addingProduct(Double(matrix.a), p.x).addingProduct(Double(matrix.c), p.y),
              Double(matrix.ty).addingProduct(Double(matrix.b), p.x).addingProduct(Double(matrix.d), p.y))
    }

    func endpath() { destination.endpath() }
    func closepath() { destination.closepath() }
    func moveto(_ p: SIMD2<Double>) { destination.moveto(map(p)) }
    func lineto(_ p: SIMD2<Double>) { destination.lineto(map(p)) }
    func quadto(_ c: SIMD2<Double>, _ p: SIMD2<Double>) { destination.quadto(map(c), map(p)) }
    func cubeto(_ a: SIMD2<Double>, _ b: SIMD2<Double>, _ p: SIMD2<Double>) {
        destination.cubeto(map(a), map(b), map(p))
    }
}
