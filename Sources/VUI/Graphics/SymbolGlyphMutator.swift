//
//  File: SymbolGlyphMutator.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation

final class SymbolGlyphMutator {
    let pointSize: Double
    let originPath: Path
    let ultralightPath: Path
    let blackPath: Path
    private let originPoints: [SIMD2<Double>]
    private let ultralightDeltas: [SIMD2<Double>]
    private let blackDeltas: [SIMD2<Double>]

    init?(pointSize: Double, regular: Path, ultralight: Path, black: Path) {
        let origin = Self.points(in: regular)
        let ultra = Self.points(in: ultralight)
        let heavy = Self.points(in: black)
        guard origin.count == ultra.count, origin.count == heavy.count else { return nil }
        self.pointSize = pointSize
        self.originPath = regular
        self.ultralightPath = ultralight
        self.blackPath = black
        self.originPoints = origin
        self.ultralightDeltas = zip(ultra, origin).map(-)
        self.blackDeltas = zip(heavy, origin).map(-)
    }

    func path(scalars: SIMD2<Double>, transform: SIMD2<Double>) -> Path {
        let yOffset = transform.y*pointSize
        var points: [SIMD2<Double>] = []
        points.reserveCapacity(originPoints.count)
        for index in originPoints.indices {
            // Outline interpolation adds the combined delta to the origin
            // before applying its transform. Font metrics use a separate path.
            let delta = ultralightDeltas[index]*scalars.x + blackDeltas[index]*scalars.y
            var value = (originPoints[index]+delta)*transform.x
            value.y += yOffset
            points.append(value)
        }
        var index = 0
        func next() -> CGPoint {
            defer { index += 1 }
            return CGPoint(x: points[index].x, y: points[index].y)
        }
        return Path { result in
            originPath.forEach { element in
                switch element {
                case .move: result.move(to: next())
                case .line: result.addLine(to: next())
                case .quadCurve:
                    let control = next()
                    result.addQuadCurve(to: next(), control: control)
                case .curve:
                    let first = next(), second = next()
                    result.addCurve(to: next(), control1: first, control2: second)
                case .closeSubpath: result.closeSubpath()
                }
            }
        }
    }

    private static func points(in path: Path) -> [SIMD2<Double>] {
        var result: [SIMD2<Double>] = []
        func append(_ point: CGPoint) { result.append(SIMD2(Double(point.x), Double(point.y))) }
        path.forEach {
            switch $0 {
            case let .move(to), let .line(to): append(to)
            case let .quadCurve(to, control): append(control); append(to)
            case let .curve(to, control1, control2): append(control1); append(control2); append(to)
            case .closeSubpath: break
            }
        }
        return result
    }

    static func scalars(weight: Double, size: Double) -> SIMD2<Double> {
        let atWeight = table.map { interpolate($0, axis: weights, value: weight, weightAxis: true) }
        return interpolate(atWeight, axis: sizes, value: size, weightAxis: false)
    }

    private static func interpolate(_ values: [SIMD2<Double>], axis: [Double], value: Double,
                                    weightAxis: Bool) -> SIMD2<Double> {
        if let exact = axis.firstIndex(of: value) { return values[exact] }
        let upperIndex = min(max(axis.firstIndex(where: { $0 > value }) ?? axis.count, 1), axis.count-1)
        let lower = axis[upperIndex-1], upper = axis[upperIndex]
        let first = values[upperIndex-1], second = values[upperIndex]
        let span = upper-lower
        if abs(span) < Double.ulpOfOne { return first }
        let base: SIMD2<Double>, delta: SIMD2<Double>, fraction: Double
        if weightAxis && value < lower {
            base = second
            delta = first-second
            fraction = (lower-value)/span+1
        } else {
            base = first
            delta = second-first
            fraction = weightAxis && value > upper ? (value-upper)/span+1 : (value-lower)/span
        }
        return SIMD2(base.x.addingProduct(delta.x, fraction), base.y.addingProduct(delta.y, fraction))
    }

    private static let sizes: [Double] = [0.2, 0.5, 1, 1.276, 1.647, 2]
    private static let weights: [Double] = [-0.8, -0.6, -0.4, 0, 0.23, 0.3, 0.4, 0.56, 0.62]
    private static let table: [[SIMD2<Double>]] = [
        [SIMD2(0.0115, 0.0221), SIMD2(0, 0.0661), SIMD2(0, 0.435), SIMD2(0, 0.6924), SIMD2(0, 0.8145), SIMD2(0, 0.9057), SIMD2(-0.006, 0.9609), SIMD2(0, 1.1061), SIMD2(-0.1324, 1.132)],
        [SIMD2(0.6338, 0), SIMD2(0.2328, 0), SIMD2(-0.0528, 0.2287), SIMD2(-0.0715, 0.4969), SIMD2(-0.0715, 0.6859), SIMD2(-0.0715, 0.7909), SIMD2(-0.0739, 0.8937), SIMD2(-0.076, 1.08), SIMD2(-0.1325, 1.1847)],
        [SIMD2(1, 0), SIMD2(0.7741935483870966, 0), SIMD2(0.3333333333333333, 0), SIMD2(0, 0), SIMD2(0, 0.18), SIMD2(0, 0.318), SIMD2(0, 0.5), SIMD2(0, 0.7639789473684211), SIMD2(0, 1)],
        [SIMD2(1.0680143742402992, 0), SIMD2(0.8679677704534828, 0), SIMD2(0.47740059163160353, 0), SIMD2(0.18209370032725572, 0), SIMD2(0.14843750853532175, 0.1649529780564263), SIMD2(0.12263442816150573, 0.2914169278996865), SIMD2(0.08860427868299477, 0.45820271682340646), SIMD2(0.039241864054824986, 0.7001337513061651), SIMD2(-0.004885142961266188, 0.9164054336468129)],
        [SIMD2(1.1353465978260868, 0), SIMD2(0.9624792734922861, 0), SIMD2(0.624976402173913, 0), SIMD2(0.3697913043478261, 0), SIMD2(0.30034952162225337, 0.13072859799999997), SIMD2(0.24711082153264766, 0.2309538564666666), SIMD2(0.1768974634434575, 0.36313499444444436), SIMD2(0.07504951544595084, 0.5548702715111109), SIMD2(0.01599637746091113, 0.7262699888888887)],
        [SIMD2(1.1162, -0.0495), SIMD2(1.0524, -0.0104), SIMD2(0.7878, 0), SIMD2(0.5464, 0), SIMD2(0.4641, 0.1072), SIMD2(0.3875, 0.2173), SIMD2(0.2925, 0.352), SIMD2(0.1862, 0.5134), SIMD2(0.1176, 0.707)],
    ]
}
