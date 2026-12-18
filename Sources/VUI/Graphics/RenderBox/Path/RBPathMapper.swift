//
//  File: RBPathMapper.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation

final class RBPathMapper: RBPathConsumer {
    typealias Point = SIMD2<Double>
    typealias Command = Path.PathData.Command
    private let destination: any RBPathConsumer
    private var head: StackItem?

    private final class IntermediateConsumer: RBPathConsumer {
        unowned let target: any RBPathConsumer

        init(_ target: any RBPathConsumer) { self.target = target }
        // A scope finishes itself without finishing the enclosing scope.
        func endpath() {}
        func closepath() { target.closepath() }
        func moveto(_ p: SIMD2<Double>) { target.moveto(p) }
        func lineto(_ p: SIMD2<Double>) { target.lineto(p) }
        func quadto(_ c: SIMD2<Double>, _ p: SIMD2<Double>) { target.quadto(c, p) }
        func cubeto(_ a: SIMD2<Double>, _ b: SIMD2<Double>, _ p: SIMD2<Double>) {
            target.cubeto(a, b, p)
        }
    }

    private final class StackItem: RBPathConsumer {
        let previous: StackItem?
        let intermediate: IntermediateConsumer
        let consumer: any RBPathConsumer

        init(previous: StackItem?, root: RBPathMapper,
             makeConsumer: (any RBPathConsumer) -> any RBPathConsumer) {
            self.previous = previous
            intermediate = IntermediateConsumer(previous ?? root as any RBPathConsumer)
            consumer = makeConsumer(intermediate)
        }
        func endpath() { consumer.endpath() }
        func closepath() { consumer.closepath() }
        func moveto(_ p: SIMD2<Double>) { consumer.moveto(p) }
        func lineto(_ p: SIMD2<Double>) { consumer.lineto(p) }
        func quadto(_ c: SIMD2<Double>, _ p: SIMD2<Double>) { consumer.quadto(c, p) }
        func cubeto(_ a: SIMD2<Double>, _ b: SIMD2<Double>, _ p: SIMD2<Double>) {
            consumer.cubeto(a, b, p)
        }
    }

    init(destination: any RBPathConsumer) { self.destination = destination }

    func apply(_ commands: [Command]) {
        for command in commands { append(command) }
        finish()
    }

    func append(_ command: Command) {
        switch command {
        case .element(let element):
            (head ?? self as any RBPathConsumer).append(element)
        case let .primitive(kind, arguments, matrix):
            Self.primitive(kind: kind, arguments: arguments, matrix: matrix) {
                (self.head ?? self as any RBPathConsumer).append($0)
            }
        case .pushAffine(let matrix):
            head = StackItem(previous: head, root: self) {
                RBPathAffineTransformer(matrix: matrix, destination: $0)
            }
        case .pushStroke(let stroke):
            head = StackItem(previous: head, root: self) {
                if stroke.dash.isEmpty {
                    return RBPathStroker(width: stroke.width, cap: stroke.cap, join: stroke.join,
                                         miterLimit: stroke.miterLimit, destination: $0)
                }
                return RBPathDasherStroker(width: Float(stroke.width), cap: stroke.cap,
                                           join: stroke.join, miterLimit: Float(stroke.miterLimit),
                                           dash: stroke.dash, phase: Float(stroke.phase), destination: $0)
            }
        case .pop:
            pop()
        }
    }

    func finish() {
        precondition(head == nil)
        destination.endpath()
    }

    private func pop() {
        guard let removed = head else { preconditionFailure("Unbalanced path scope") }
        head = removed.previous
        // Keep the detached consumer and its output chain alive through finish.
        // Retirement follows all geometry emitted by that finish operation.
        withExtendedLifetime(removed) { removed.consumer.endpath() }
    }

    static func apply(_ commands: [Command], _ body: (Path.Element) -> Void) {
        withoutActuallyEscaping(body) { body in
            let consumer = RBPathElementConsumer(body)
            RBPathMapper(destination: consumer).apply(commands)
        }
    }

    func endpath() { destination.endpath() }
    func closepath() { destination.closepath() }
    func moveto(_ p: Point) { destination.moveto(p) }
    func lineto(_ p: Point) { destination.lineto(p) }
    func quadto(_ c: Point, _ p: Point) { destination.quadto(c, p) }
    func cubeto(_ a: Point, _ b: Point, _ p: Point) { destination.cubeto(a, b, p) }

    static func clampedCornerSize(_ size: CGSize, in rect: CGRect) -> CGSize {
        var rx = max(Double(size.width), 0)
        var ry = max(Double(size.height), 0)
        let halfWidth = abs(Double(rect.size.width)) * 0.5
        let halfHeight = abs(Double(rect.size.height)) * 0.5
        if rx > halfWidth || ry > halfHeight {
            let scale = min(halfWidth / rx, halfHeight / ry)
            rx *= scale
            ry *= scale
        }
        return CGSize(width: rx, height: ry)
    }

    static func clampedCornerRadii(_ radii: SIMD4<Double>, in rect: CGRect) -> SIMD4<Double> {
        let width = abs(Double(rect.width)), height = abs(Double(rect.height))
        let maximum = max(width, height)
        var values = radii
        for i in 0..<4 { values[i] = min(max(values[i], 0), maximum) }
        func fit(_ first: Int, _ second: Int, _ length: Double) {
            var remaining = length - (values[first] + values[second])
            if remaining < 0, values[first] != values[second] {
                let difference = values[second] - values[first]
                let larger = difference > 0 ? second : first
                let adjustment = max(remaining, -abs(difference))
                values[larger] += adjustment
                remaining -= adjustment
            }
            if remaining < 0 {
                let adjustment = (values[first] * remaining) / (values[second] + values[first])
                values[first] += adjustment
                values[second] = (values[second] + remaining) - adjustment
            }
        }
        fit(0, 1, width)
        fit(3, 2, width)
        fit(0, 3, height)
        fit(1, 2, height)
        return values
    }

    // Preserve the fused product order used for transformed ellipse controls.
    private static func concatenate(
        _ first: CGAffineTransform,
        _ second: CGAffineTransform
    ) -> CGAffineTransform {
        let a = Double(first.a), b = Double(first.b)
        let c = Double(first.c), d = Double(first.d)
        let tx = Double(first.tx), ty = Double(first.ty)
        let x = Double(second.a), y = Double(second.b)
        let z = Double(second.c), w = Double(second.d)
        return CGAffineTransform(
            a: (z * b).addingProduct(x, a),
            b: (w * b).addingProduct(y, a),
            c: (z * d).addingProduct(x, c),
            d: (w * d).addingProduct(y, c),
            tx: Double(second.tx) + (z * ty).addingProduct(x, tx),
            ty: Double(second.ty) + (w * ty).addingProduct(y, tx)
        )
    }

    private static func primitive(
        kind: UInt8,
        arguments args: [Double],
        matrix: CGAffineTransform?,
        _ body: (Path.Element) -> Void
    ) {
        let rect = CGRect(x: args[0], y: args[1], width: args[2], height: args[3])
        switch kind {
        case 5:
            apply(rect: rect, matrix: matrix, body)
        case 7:
            apply(ellipseIn: rect, matrix: matrix, body)
        case 8, 9, 10, 11:
            let radii: FixedRoundedRect.Radii
            if kind < 10 {
                radii = .elliptic(width: args[4], height: args[5])
            } else {
                radii = .uneven(topLeft: args[4], topRight: args[5],
                                bottomRight: args[6], bottomLeft: args[7])
            }
            let style: RoundedCornerStyle = kind == 8 || kind == 10 ? .circular : .continuous
            apply(FixedRoundedRect(rect: rect, radii: radii, style: style), matrix: matrix, body)
        default:
            preconditionFailure("Invalid primitive")
        }
    }

    private static func bounds(of rect: CGRect) -> (Double, Double, Double, Double) {
        let x = Double(rect.origin.x), y = Double(rect.origin.y)
        let endX = x + Double(rect.size.width), endY = y + Double(rect.size.height)
        return (min(x, endX), min(y, endY), max(x, endX), max(y, endY))
    }

    private static func point(_ p: Point, _ matrix: CGAffineTransform?) -> CGPoint {
        guard let m = matrix else { return CGPoint(x: p.x, y: p.y) }
        return CGPoint(
            x: Double(m.tx).addingProduct(Double(m.a), p.x).addingProduct(Double(m.c), p.y),
            y: Double(m.ty).addingProduct(Double(m.b), p.x).addingProduct(Double(m.d), p.y)
        )
    }

    static func apply(
        rect: CGRect,
        matrix: CGAffineTransform? = nil,
        _ body: (Path.Element) -> Void
    ) {
        let (x0, y0, x1, y1) = bounds(of: rect)
        body(.move(to: point(Point(x0, y0), matrix)))
        body(.line(to: point(Point(x1, y0), matrix)))
        body(.line(to: point(Point(x1, y1), matrix)))
        body(.line(to: point(Point(x0, y1), matrix)))
        body(.closeSubpath)
    }

    static func apply(
        ellipseIn rect: CGRect,
        matrix transform: CGAffineTransform? = nil,
        _ body: (Path.Element) -> Void
    ) {
        let (x0, y0, _, _) = bounds(of: rect)
        let width = abs(Double(rect.size.width))
        let height = abs(Double(rect.size.height))
        let ellipse = CGAffineTransform(
            a: width * 0.5, b: 0, c: 0, d: height * 0.5,
            tx: x0 + width * 0.5, ty: y0.addingProduct(height, 0.5)
        )
        let matrix = transform.map { concatenate(ellipse, $0) } ?? ellipse
        let k = 0.5522847498
        func cubic(_ first: Point, _ second: Point, _ end: Point) {
            body(.curve(to: point(end, matrix),
                        control1: point(first, matrix),
                        control2: point(second, matrix)))
        }
        body(.move(to: point(Point(1, 0), matrix)))
        cubic(Point(1, k), Point(k, 1), Point(0, 1))
        cubic(Point(-k, 1), Point(-1, k), Point(-1, 0))
        cubic(Point(-1, -k), Point(-k, -1), Point(0, -1))
        cubic(Point(k, -1), Point(1, -k), Point(1, 0))
        body(.closeSubpath)
    }

    static func apply(
        _ rounded: FixedRoundedRect,
        matrix: CGAffineTransform? = nil,
        _ body: (Path.Element) -> Void
    ) {
        let rect = rounded.rect
        let (x0, y0, x1, y1) = bounds(of: rect)
        func move(_ p: Point) { body(.move(to: point(p, matrix))) }
        func line(_ p: Point) { body(.line(to: point(p, matrix))) }
        func cubic(_ first: Point, _ second: Point, _ end: Point) {
            body(.curve(to: point(end, matrix),
                        control1: point(first, matrix),
                        control2: point(second, matrix)))
        }

        let radiiX: SIMD4<Double>, radiiY: SIMD4<Double>
        switch rounded.radii {
        case let .uneven(topLeft, topRight, bottomRight, bottomLeft):
            radiiX = clampedCornerRadii(SIMD4(topLeft, topRight, bottomRight, bottomLeft), in: rect)
            radiiY = radiiX
        case .uniform, .elliptic:
            let corner = clampedCornerSize(rounded.radii.cornerSize!, in: rect)
            radiiX = SIMD4(repeating: Double(corner.width))
            radiiY = SIMD4(repeating: Double(corner.height))
        }
        var rx = radiiX[2], ry = radiiY[2]
        if radiiX == .zero && radiiY == .zero {
            move(Point(x1, (y1 + y0) * 0.5))
            line(Point(x1, y1))
            line(Point(x0, y1))
            line(Point(x0, y0))
            line(Point(x1, y0))
            body(.closeSubpath)
            return
        }
        move(Point(x1, ((y0 + radiiY[1]) + (y1 - radiiY[2])) * 0.5))
        if rounded.style == .circular {
            let k = 0.4477152502
            line(Point(x1, y1 - ry))
            cubic(Point(x1, y1.addingProduct(-ry, k)),
                  Point(x1.addingProduct(-rx, k), y1), Point(x1 - rx, y1))
            rx = radiiX[3]
            ry = radiiY[3]
            line(Point(x0 + rx, y1))
            cubic(Point(x0.addingProduct(rx, k), y1),
                  Point(x0, y1.addingProduct(-ry, k)), Point(x0, y1 - ry))
            rx = radiiX[0]
            ry = radiiY[0]
            line(Point(x0, y0 + ry))
            cubic(Point(x0, y0.addingProduct(ry, k)),
                  Point(x0.addingProduct(rx, k), y0), Point(x0 + rx, y0))
            rx = radiiX[1]
            ry = radiiY[1]
            line(Point(x1 - rx, y0))
            cubic(Point(x1.addingProduct(-rx, k), y0),
                  Point(x1, y0.addingProduct(ry, k)), Point(x1, y0 + ry))
            body(.closeSubpath)
            return
        }
        func edge(_ length: Double, _ first: Double, _ second: Double) -> SIMD3<Double> {
            let sum = Float(first) + Float(second)
            let factor = (abs(Float(length)) - sum) / (sum * Float(0.528665))
            if factor >= 1 {
                return [Double(Float(1.528665)), Double(Float(1.08849)), Double(Float(0.868407))]
            }
            let t = min(max(factor, 0), 1)
            return [Double(Float(1).addingProduct(Float(0.528665), t)),
                    Double(Float(0.96).addingProduct(Float(0.12849003076553345), t)),
                    Double(Float(0.82).addingProduct(Float(0.048407018184661865), t))]
        }
        var ex = edge(rect.size.width, radiiX[3], radiiX[2])
        var ey = edge(rect.size.height, radiiY[1], radiiY[2])
        let a = Double(Float(0.0749114))
        let b = Double(Float(0.631494))
        let c = Double(Float(0.16906))
        let d = Double(Float(0.372824))
        line(Point(x1, y1.addingProduct(-ry, ey[0])))
        cubic(Point(x1, y1.addingProduct(-ry, ey[1])),
              Point(x1, y1.addingProduct(-ry, ey[2])),
              Point(x1.addingProduct(-rx, a), y1.addingProduct(-ry, b)))
        cubic(Point(x1.addingProduct(-rx, c), y1.addingProduct(-ry, d)),
              Point(x1.addingProduct(-rx, d), y1.addingProduct(-ry, c)),
              Point(x1.addingProduct(-rx, b), y1.addingProduct(-ry, a)))
        cubic(Point(x1.addingProduct(-rx, ex[2]), y1),
              Point(x1.addingProduct(-rx, ex[1]), y1),
              Point(x1.addingProduct(-rx, ex[0]), y1))
        rx = radiiX[3]
        ry = radiiY[3]
        ey = edge(rect.size.height, radiiY[0], radiiY[3])
        line(Point(x0.addingProduct(rx, ex[0]), y1))
        cubic(Point(x0.addingProduct(rx, ex[1]), y1),
              Point(x0.addingProduct(rx, ex[2]), y1), Point(x0 + rx * b, y1 - ry * a))
        cubic(Point(x0 + rx * d, y1 - ry * c), Point(x0 + rx * c, y1 - ry * d),
              Point(x0 + rx * a, y1 - ry * b))
        cubic(Point(x0, y1.addingProduct(-ry, ey[2])),
              Point(x0, y1.addingProduct(-ry, ey[1])), Point(x0, y1.addingProduct(-ry, ey[0])))
        rx = radiiX[0]
        ry = radiiY[0]
        ex = edge(rect.size.width, radiiX[0], radiiX[1])
        line(Point(x0, y0.addingProduct(ry, ey[0])))
        cubic(Point(x0, y0.addingProduct(ry, ey[1])),
              Point(x0, y0.addingProduct(ry, ey[2])),
              Point(x0.addingProduct(rx, a), y0.addingProduct(ry, b)))
        cubic(Point(x0.addingProduct(rx, c), y0.addingProduct(ry, d)),
              Point(x0.addingProduct(rx, d), y0.addingProduct(ry, c)),
              Point(x0.addingProduct(rx, b), y0.addingProduct(ry, a)))
        cubic(Point(x0.addingProduct(rx, ex[2]), y0),
              Point(x0.addingProduct(rx, ex[1]), y0), Point(x0.addingProduct(rx, ex[0]), y0))
        rx = radiiX[1]
        ry = radiiY[1]
        ey = edge(rect.size.height, radiiY[1], radiiY[2])
        line(Point(x1.addingProduct(-rx, ex[0]), y0))
        cubic(Point(x1.addingProduct(-rx, ex[1]), y0),
              Point(x1.addingProduct(-rx, ex[2]), y0), Point(x1 - rx * b, y0 + ry * a))
        cubic(Point(x1 - rx * d, y0 + ry * c), Point(x1 - rx * c, y0 + ry * d),
              Point(x1 - rx * a, y0 + ry * b))
        cubic(Point(x1, y0.addingProduct(ry, ey[2])),
              Point(x1, y0.addingProduct(ry, ey[1])), Point(x1, y0.addingProduct(ry, ey[0])))
        body(.closeSubpath)
    }
}
