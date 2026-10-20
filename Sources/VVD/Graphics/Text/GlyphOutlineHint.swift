//
//  File: GlyphOutlineHint.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation

struct GlyphOutlineHint {
    let values: [Double]

    static func make(size: Double, dilation: Double,
                     metrics: GlyphOutlineRasterizer.Metrics) -> Self? {
        let lower = metrics.lowerTop
        let upper = metrics.upperTop
        guard lower != upper, metrics.unitsPerEm > 0 else { return nil }
        let scale = size / Double(Float(metrics.unitsPerEm))
        let bias = min(size * 0.015125, 0.3)
        let biased = [lower, upper].map { ((bias + bias).addingProduct($0, scale) + 0.5).rounded(.towardZero) }
        let plain = [lower, upper].map { 0.5.addingProduct($0, scale).rounded(.towardZero) }
        func evaluate(_ heights: [Double], _ amount: Double) -> Self {
            Self.evaluate(heights: heights, dilation: amount, scale: scale, metrics: metrics)
        }
        var selected = biased
        if plain[0] != biased[0] {
            func error(_ hint: Self) -> Double {
                abs(hint.values[8] - 1) + abs(hint.values[9] - 1)
            }
            let biasedError = error(evaluate(biased, bias)) + error(evaluate(biased, 0))
            let plainError = error(evaluate(plain, bias)) + error(evaluate(plain, 0))
            if biasedError > plainError { selected = plain }
        }
        let hint = evaluate(selected, dilation)
        if lower / upper > 0.85 && hint.values[9] < 0.33 { return nil }
        return hint
    }

    private static func evaluate(heights: [Double], dilation: Double, scale: Double,
                                 metrics: GlyphOutlineRasterizer.Metrics) -> Self {
        let lower = metrics.lowerTop
        let upper = metrics.upperTop
        var v = [Double](repeating: 0, count: 11)
        v[0] = -dilation
        v[2] = dilation.addingProduct(lower, scale)
        v[3] = Double(Float(heights[0])) - dilation
        v[6] = dilation.addingProduct(upper, scale)
        v[7] = Double(Float(heights[1])) - dilation
        let endpoint = dilation.addingProduct(metrics.fontTop, scale)
        let width = min(metrics.stem == 0 ? upper : metrics.stem,
                        lower * 0.333, (upper - lower) * 0.5)
        let stem = scale * width
        v[1] = dilation + stem
        v[4] = (-stem).addingProduct(upper, scale) - dilation
        v[5] = (v[7] - stem).addingProduct(dilation, -2)
        v[8] = v[2] != v[1] ? (v[3] - v[1]) / (v[2] - v[1]) : 0
        v[9] = v[4] != v[2] ? (v[5] - v[3]) / (v[4] - v[2]) : 0
        v[10] = endpoint != v[6] ? (endpoint - v[7]) / (endpoint - v[6]) : 0
        if v[9] < 0.75 || v[9] - v[8] > 0.3 {
            v[5] = (v[6] - stem).addingProduct(dilation, -2)
            v[9] = v[4] != v[2] ? (v[5] - v[3]) / (v[4] - v[2]) : 0
            v[7] = v[6]
            v[10] = 1
        }
        return Self(values: v)
    }

    func apply(_ p: CGPoint) -> CGPoint {
        let v = values
        let y = p.y
        let result: Double
        if y < v[1] { result = y }
        else if y <= v[2] { result = v[1].addingProduct(y - v[1], v[8]) }
        else if y <= v[4] { result = v[3].addingProduct(y - v[2], v[9]) }
        else if y <= v[6] { result = y + (v[5] - v[4]) }
        else { result = v[7].addingProduct(y - v[6], v[10]) }
        return CGPoint(x: p.x, y: result)
    }
}
