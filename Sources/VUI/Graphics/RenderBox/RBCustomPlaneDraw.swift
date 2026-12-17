//
//  File: RBCustomPlaneDraw.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation

// Portable vertices for Custom effects and the Path and Stroke paint scopes.
// It owns values only; recorded resources and their lifetimes belong to Frame.
struct RBCustomPlaneDraw {
    let vertices: [_Vertex]
    let globals: Data

    init(bounds plane: CGRect, coordinates: [SIMD2<Float>], alpha: Float16, in pass: RBRenderPass) {
        let globals = RBRenderPass.PlaneGlobals(paint: plane, viewport: pass.viewport, depth: pass.depth)
        // The logical accumulator packet supplies the argument prefix for
        // Path and Stroke paints. Effects retain their own drawing context.
        var data = globals.data()
        data.append(coordinates.withUnsafeBytes { Data($0) })
        data.append(withUnsafeBytes(of: alpha) { Data($0) })
        data.append(Data(count: 64 - data.count))
        self.vertices = Self.vertices(for: globals, coordinates: coordinates)
        self.globals = data
    }

    static func vertices(for plane: RBRenderPass.PlaneGlobals, coordinates: [SIMD2<Float>]) -> [_Vertex] {
        func vertex(_ u: Float, _ v: Float) -> _Vertex {
            let position = plane.position(u, v)
            let paint = SIMD2(coordinates[2].x.addingProduct(position.y, coordinates[1].x)
                .addingProduct(position.x, coordinates[0].x),
                coordinates[2].y.addingProduct(position.y, coordinates[1].y)
                .addingProduct(position.x, coordinates[0].y))
            return _Vertex(position: (position.x, position.y), texcoord: (0, 0), color: (0, 0, paint.x, paint.y))
        }
        return [vertex(0, 0), vertex(1, 0), vertex(1, 1), vertex(0, 1)]
    }
}

extension RBCustomPlaneDraw {
    struct Inputs: OptionSet, Sendable, Hashable {
        let rawValue: UInt8
        static let position = Self(rawValue: 1)
        static let coverage = Self(rawValue: 2)
    }

    struct Centers {
        let inputs: Inputs
        let words: [UInt32]
    }

    // A separable plane shares its leading corner across both triangles.
    // Its center samples matter at discontinuous selectors and hard edges.
    // Keep only the two axes, including the other lane of a derivative pair.
    static func centers(vertices: [_Vertex], viewport: CGRect,
                        transform: [SIMD2<Float>], usesVertexPaint: Bool,
                        inputs: Inputs) -> Centers? {
        guard !inputs.isEmpty,
              let quad = RBPrimitiveRaster.axisAlignedQuad(vertices, in: viewport) else { return nil }
        let start = quad.start
        let end = quad.end
        let ticks = RBRasterAxis.ticksPerPixel
        let size = end &- start
        let area = RBRasterAxis.normalizedArea(UInt64(size.x * size.y), rounding: .raster)
        func lanes(_ axis: Int) -> Range<Int>? {
            let low = max(0, start[axis] / ticks) & ~1
            let high = ((end[axis] + ticks - 1) / ticks + 1) & ~1
            return low < high ? low..<high : nil
        }
        guard let columns = lanes(0), let rows = lanes(1) else { return nil }
        var words = [UInt32(columns.lowerBound), UInt32(rows.lowerBound),
                     UInt32(columns.count), UInt32(rows.count)]
        words.reserveCapacity(4 + inputs.rawValue.nonzeroBitCount * (columns.count + rows.count))
        var active: Inputs = []
        func append(_ input: Inputs, _ value: (_Vertex) -> SIMD2<Float>) {
            let a = value(vertices[quad.topLeft])
            let b = value(vertices[2])
            let delta = b - a
            guard value(vertices[quad.topRight]) == SIMD2(b.x, a.y),
                  value(vertices[quad.bottomLeft]) == SIMD2(a.x, b.y),
                  vertices.count == 4 || (value(vertices[3]) == b && value(vertices[4]) == a),
                  delta.x.isNormal, delta.y.isNormal,
                  let u = RBRasterAxis.prepare(delta: delta.x, perpendicular: UInt64(size.y), area: area),
                  let v = RBRasterAxis.prepare(delta: delta.y, perpendicular: UInt64(size.x), area: area),
                  let x = u.centerWords(from: a.x, at: start.x, pixels: columns),
                  let y = v.centerWords(from: a.y, at: start.y, pixels: rows) else { return }
            words.append(contentsOf: x)
            words.append(contentsOf: y)
            active.insert(input)
        }
        if inputs.contains(.position) {
            if usesVertexPaint {
                append(.position) { SIMD2($0.color.2, $0.color.3) }
            } else if transform.count >= 3 {
                append(.position) { vertex in
                    let (x, y) = vertex.position
                    return transform[2].addingProduct(SIMD2(repeating: y), transform[1])
                        .addingProduct(SIMD2(repeating: x), transform[0])
                }
            }
        }
        if inputs.contains(.coverage) {
            append(.coverage) { SIMD2($0.color.0, $0.color.1) }
        }
        return active.isEmpty ? nil : Centers(inputs: active, words: words)
    }
}
