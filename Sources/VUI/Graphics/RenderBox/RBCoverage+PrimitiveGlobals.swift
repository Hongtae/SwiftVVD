//
//  File: RBCoverage+PrimitiveGlobals.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation

extension RBShader {
    struct PrimitiveGlobals {
        var viewMatrix = [Float](repeating: 0, count: 6)
        var edges = SIMD2<Float>.zero
        var cornerRadii = SIMD4<Float>.zero
        var innerInsets = SIMD4<Float>.zero
        var unitWidth: Float = 0
        var depth: Float = 0
        var strokeRadius: Float = 0
        var distance = SIMD2<Float16>.zero
        var alpha: Float16 = 1

        var data: Data {
            var bytes = viewMatrix.withUnsafeBytes { Data($0) }
            for values in [[edges.x, edges.y], [cornerRadii.x, cornerRadii.y, cornerRadii.z, cornerRadii.w],
                           [innerInsets.x, innerInsets.y, innerInsets.z, innerInsets.w],
                           [unitWidth, depth, strokeRadius]] {
                bytes.append(values.withUnsafeBytes { Data($0) })
            }
            bytes.append(withUnsafeBytes(of: distance) { Data($0) })
            bytes.append(withUnsafeBytes(of: alpha) { Data($0) })
            bytes.append(Data(count: 2))
            return bytes
        }
    }
}

extension RBCoverage.Primitive {
    func setGlobals(_ globals: inout RBShader.PrimitiveGlobals,
                    transform: CGAffineTransform, in pass: RBRenderPass) -> Lowering? {
        guard let scissor = pass.scissor else { return nil }
        let clip = CGRect(x: Int(scissor.x), y: Int(scissor.y),
                          width: Int(scissor.z), height: Int(scissor.w))
        let pixels = CGAffineTransform(scaleX: CGFloat(aspect), y: 1).concatenating(transform)
        if kind == 1 {
            var plane = Self()
            plane.kind = 2
            plane.mode = 1
            plane.rect = RBRect(clip).applying(pixels.inverted())
            return plane.setGlobals(&globals, transform: pixels, in: pass)
        }
        guard let lowered = lowering(pixelTransform: pixels, clipBounds: clip) else { return nil }
        let matrix = lowered.pixelTransform ?? pixels
        let sx = Float(2 / pass.viewport.width), sy = Float(-2 / pass.viewport.height)
        let x = Float(matrix.tx.addingProduct(matrix.a, lowered.frame.minX)
            .addingProduct(matrix.c, lowered.frame.minY)) - Float(pass.viewport.minX)
        let y = Float(matrix.ty.addingProduct(matrix.b, lowered.frame.minX)
            .addingProduct(matrix.d, lowered.frame.minY)) - Float(pass.viewport.minY)
        globals.viewMatrix = [Float(lowered.frame.width * matrix.a) * sx,
            Float(lowered.frame.width * matrix.b) * sy,
            Float(lowered.frame.height * matrix.c) * sx,
            Float(lowered.frame.height * matrix.d) * sy,
            Float(-1).addingProduct(x, sx), Float(1).addingProduct(y, sy)]
        globals.edges = lowered.edges
        globals.cornerRadii = lowered.cornerRadii
        globals.innerInsets = lowered.innerInsets
        globals.unitWidth = lowered.expandedWidth * lowered.reciprocalHeight
        globals.depth = pass.depth
        globals.strokeRadius = lowered.strokeRadius
        globals.distance = SIMD2(Float16(lowered.distanceScale), 0)
        globals.alpha = Float16(lowered.alpha)
        return lowered
    }

    func setCoverageState(_ state: inout UInt32) {
        precondition(flags == 0 && blurDistance == 0 && mode <= 1)
        state = (state & 15) | (mode == 1 ? 16 : 0)
        if !(6...8).contains(kind), strokeWidth > 0 { state |= 64 }
    }
}
