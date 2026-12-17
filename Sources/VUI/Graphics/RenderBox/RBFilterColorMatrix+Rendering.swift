//
//  File: RBFilterColorMatrix+Rendering.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation

extension RBFilter.ColorMatrix {
    var canRenderPrepared: Bool {
        guard options.subtracting(.linearColor).isEmpty else { return false }
        if isPremultiplied {
            // Color operands have additional premultiplied materialization.
            // Admit only explicit matrices until that receiver is connected.
            var node: RBColorMatrixFn? = function
            while let value = node {
                guard value is RBColorStyle.MatrixFn<RBColorStyle.Matrix> else { return false }
                node = value.next
            }
        }
        return function.materialize(options: options).isFinite
    }

    // Custom paint receivers support these leading functions. Each receiver
    // selects its own supported chain before materializing the matrix.
    var canRenderPreparedCustomPaint: Bool {
        let supported = function is RBColorStyle.MatrixFn<RBColorStyle.Matrix> ||
            function is RBColorStyle.MatrixFn<RBColorStyle.Brightness> ||
            function is RBColorStyle.MatrixFn<RBColorStyle.Saturation> ||
            function is RBColorStyle.MatrixFn<RBColorStyle.Contrast> ||
            function is RBColorStyle.MatrixFn<RBColorStyle.HueRotation> ||
            function is RBColorStyle.MatrixFn<RBColorStyle.AlphaMultiply> ||
            function is RBColorStyle.MatrixFn<RBColorStyle.ColorMultiply>
        return supported && canRenderPrepared
    }

    // Both input attachments and sampled layers consume the same five
    // Half4 columns, operation word and receiving color space.
    func globals(in colorSpace: RBColorSpace) -> (
        matrix: RBColorMatrix, state: UInt32, linear: UInt32
    ) {
        var matrix = function.materialize(options: options)
        let kind: UInt32
        // Recover straight components when crossing operation spaces. The
        // pass determines which transfer table is read before the matrix.
        let linear = colorSpace == .linearSRGB
        var flags: UInt32 = options.contains(.linearColor) != linear ? 3 : 0
        if matrix.isDiagonal {
            kind = 0
            matrix.c0 = SIMD4(matrix.c0.x, matrix.c1.y, matrix.c2.z, matrix.c3.w)
        } else if matrix.isAlphaMultiply(premultiplied: isPremultiplied) {
            kind = 1
            matrix.c0 = isPremultiplied ? matrix.c3 :
                SIMD4(matrix.bias.x, matrix.bias.y, matrix.bias.z, matrix.c3.w)
        } else if !matrix.hasAlpha && matrix.bias == .zero {
            kind = 2
        } else if !matrix.hasAlpha && !isPremultiplied {
            kind = 3
        } else {
            kind = 4
            flags |= isPremultiplied ? (flags & 1) << 2 : ((flags & 1) << 3) ^ 8
        }
        if kind < 2 {
            if isPremultiplied {
                flags |= (flags & 1) << 2
            } else if flags & 5 != 1 && flags & 8 == 0 {
                for i in 0..<3 { matrix.c0[i] *= matrix.c0.w }
            }
        }
        let state = 28 | kind << 21 | flags << 16
        return (matrix, state, linear ? 1 : 0)
    }

    func render(_ state: RBDisplayList.RenderState, in pass: RBRenderPass,
                group: RBFilter.RenderGroup, offset: SIMD2<Int32>) -> Bool {
        precondition(canRenderPrepared && (pass.colorSpace == .sRGB || pass.colorSpace == .linearSRGB))
        guard let bindings = state.params?.deviceResources.imageTransferBindings else { return false }
        let globals = globals(in: pass.colorSpace)
        guard let scissor = pass.scissor else { return true }
        let bounds = CGRect(x: Int(pass.bounds.origin.x), y: Int(pass.bounds.origin.y),
                            width: Int(pass.bounds.size.x), height: Int(pass.bounds.size.y))
        return pass.append(shader: .taskColorMatrix,
                vertices: pass.planeVertices(bounds, transform: pass.pixelToClip, color: SIMD4(repeating: 1)),
                blend: .opaque, constants: withUnsafeBytes(of: globals) { Data($0) },
                state: SIMD2(globals.state, pass.blendStateBits(opaque: true)),
                bounds: bounds, scissor: scissor,
                read: pass.outputAttachment == 2 ? 4 : 2, write: pass.outputAttachment == 2 ? 4 : 2,
                bindings: bindings)
    }
}
