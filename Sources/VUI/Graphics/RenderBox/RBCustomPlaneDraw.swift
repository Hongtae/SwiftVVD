//
//  File: RBCustomPlaneDraw.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation

// Portable plane transport shared by the distinct Path and Stroke paint scopes.
// It owns values only; recorded resources and their lifetimes belong to Frame.
struct RBCustomPlaneDraw {
    let vertices: [_Vertex]
    let globals: Data

    init(bounds plane: CGRect, coordinates: [SIMD2<Float>], alpha: Float16, in pass: RBRenderPass) {
        let sx = 2 / Float(pass.viewport.width), sy = -2 / Float(pass.viewport.height)
        let x = Float(plane.minX - pass.viewport.minX), y = Float(plane.minY - pass.viewport.minY)
        let width = Float(plane.width) * sx, height = Float(plane.height) * sy
        let origin = SIMD2(Float(-1).addingProduct(x, sx), Float(1).addingProduct(y, sy))
        func vertex(_ u: Float, _ v: Float) -> _Vertex {
            let position = SIMD2(origin.x.addingProduct(u, width), origin.y.addingProduct(v, height))
            let paint = SIMD2(coordinates[2].x.addingProduct(position.y, coordinates[1].x)
                .addingProduct(position.x, coordinates[0].x),
                coordinates[2].y.addingProduct(position.y, coordinates[1].y)
                .addingProduct(position.x, coordinates[0].y))
            return _Vertex(position: (position.x, position.y), texcoord: (0, 0), color: (0, 0, paint.x, paint.y))
        }
        // The logical accumulator packet is the source of the portable
        // vertex/argument transport, with the receiving arguments at 64.
        let planeGlobals: [Float] = [width, -0.0, 0, height, origin.x, origin.y, pass.depth, 0, 0]
        var globals = planeGlobals.withUnsafeBytes { Data($0) }
        globals.append(coordinates.withUnsafeBytes { Data($0) })
        globals.append(withUnsafeBytes(of: alpha) { Data($0) })
        globals.append(Data(count: 64 - globals.count))
        self.vertices = [vertex(0, 0), vertex(1, 0), vertex(1, 1), vertex(0, 1)]
        self.globals = globals
    }
}
