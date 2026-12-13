//
//  File: RBDisplayListItem+CustomRendering.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

extension RBDisplayList.GenericItem1 where Coverage == RBCoverage.Primitive, Fill == RBFill.Custom {
    func canRenderCustom(options: RBDisplayList.RenderingOptions) -> Bool {
        guard style == nil,
              blendMode == .normal ||
                blendMode == .multiply ||
                coverage.kind == 7 && coverage.strokeWidth > 0 && blendMode == .copy ||
                coverage.kind == 2 && coverage.strokeWidth > 0 &&
                    (blendMode == .copy || blendMode == .clear) &&
                    (clip == nil || clip!.isRectangular) &&
                    (options.receiverClip == nil || options.receiverClip!.isRectangular),
              coverage.flags == 0,
              (coverage.kind == 0 || (2...8).contains(coverage.kind)), coverage.mode <= 1,
              coverage.strokeWidth.isFinite, coverage.strokeWidth >= 0, coverage.blurDistance == 0,
              alpha.isFinite, (0...1).contains(alpha),
              canRenderClips(options: options, allowsPath: coverage.mode == 1) else { return false }
        let pixels = transform.concatenating(options.transform).concatenating(options.pixels)
        guard RBDisplayList.Style.isFiniteInvertible(pixels) else { return false }
        if coverage.kind == 0 { return true }
        let geometry = CGAffineTransform(scaleX: CGFloat(coverage.aspect), y: 1).concatenating(pixels)
        guard let lowering = coverage.lowering(pixelTransform: geometry, clipBounds: options.viewport) else { return false }
        // Copy keeps the concrete distance receiver selected after lowering.
        // Small-area and unequal-corner variants retain their own executors.
        return blendMode == .normal || blendMode == .multiply || coverage.kind == 2 ||
            lowering.kind == 3 && lowering.innerInsets == .zero
    }

    func renderCustom(_ state: RBDisplayList.RenderState, in pass: RBRenderPass,
                      offset: SIMD2<Int32>, masked: Bool, blend: RBBlendFunction) -> Bool {
        precondition(blend == .normal || blend == .multiply ||
            (coverage.kind == 2 && coverage.strokeWidth > 0 && blend.function <= 1 && !masked ||
             coverage.kind == 7 && coverage.strokeWidth > 0 && blend.function == 0) &&
            coverage.mode <= 1)
        if coverage.kind == 0 { return true }
        guard let context = state.context, let params = state.params else {
            preconditionFailure("A Custom item requires its active task and rendering parameters.")
        }
        guard pass.scissor != nil else { return true }
        let options = context.pointee.task.options
        var pixels = transform.concatenating(options.transform).concatenating(options.pixels)
        pixels.tx += CGFloat(offset.x)
        pixels.ty += CGFloat(offset.y)
        let geometry = CGAffineTransform(scaleX: CGFloat(coverage.aspect), y: 1).concatenating(pixels)
        let region = CGRect(x: Int(pass.scissor!.x), y: Int(pass.scissor!.y),
                            width: Int(pass.scissor!.z), height: Int(pass.scissor!.w))
        guard let lowering = coverage.lowering(pixelTransform: geometry, clipBounds: region) else { return false }
        if lowering.drawBounds.isEmpty { return true }
        guard let width = Int32(exactly: pass.viewport.width),
              let height = Int32(exactly: pass.viewport.height) else { return false }
        let receiving = RBAffineTransform(pixels) * RBAffineTransform(
            CGAffineTransform(translationX: -pass.viewport.minX, y: -pass.viewport.minY))
        let coordinates = fill.setCustom(passSize: SIMD2(width, height), transform: receiving)
        let paintAlpha = alpha * Float16(options.opacity)
        let blendBits = blend == .normal ? pass.blendStateBits(opaque: false) :
            (blend == .plusLighter ? 11 : blend.function) << 16 |
            (pass.outputAttachment == 2 ? 32768 : 0)
        let commandState = SIMD2<UInt32>(0,
                                        blendBits | (masked ? 16384 : 0))
        let draw = RBCustomPrimitiveDraw(lowering: lowering, transform: geometry,
                                        coordinates: coordinates, viewport: pass.viewport,
                                        snapsButtLine: coverage.kind == 6 && lowering.kind <= 2,
                                        reconstructsLineY: coverage.kind == 7 && !masked)
        // Smooth copy/clear mixes the unmodified paint and destination using
        // geometry coverage. Hard coverage retains its fixed blend factors.
        let factors = blend == .normal ? pass.colorBlend :
            blend.colorBlendState(partialCoverage: masked || lowering.mode != 1 && lowering.kind != 1)
        return pass.frame.recordCustomShader(taskPass: pass,
            deviceResources: params.deviceResources, uploadBufferArena: params.uploadBufferArena,
            preparedImages: state.preparedCustomImages(for: self),
            taskAlpha: paintAlpha, taskMasked: masked,
            closure: fill.closure, dithersColor: fill.dithersColor, usage: .shapeStyle,
            boundingRect: draw.bounds, sourceTexture: nil, stencil: .ignore,
            vertices: draw.vertices, blendState: factors ?? .opaque,
            drawingContext: .init(vectors: coordinates + [.zero, .zero, .zero, .zero, SIMD2(repeating: 1)]),
            primitiveCoverage: draw.constants, rasterViewport: draw.rasterViewport, paintBlend: factors == nil ? blend.function : nil,
            primitiveIndexDraws: pass.device.primitiveIndexDraws(hasInnerMesh: draw.hasInnerMesh),
            customFill: fill, primitiveSource: (coverage, pixels), preparedState: commandState).handled
    }
}

// Vertex and uniform transport for the portable Custom primitive pipeline.
// The paint's coordinates and alpha remain independent of geometry coverage.
private struct RBCustomPrimitiveDraw {
    let vertices: [_Vertex]
    let constants: [SIMD4<Float>]
    let rasterViewport: CGRect?
    let hasInnerMesh: Bool
    let bounds: CGRect

    init(lowering: RBCoverage.Primitive.Lowering, transform: CGAffineTransform,
         coordinates: [SIMD2<Float>], viewport: CGRect, snapsButtLine: Bool,
         reconstructsLineY: Bool) {
        let matrix = lowering.pixelTransform ?? transform
        let sx = 2 / Float(viewport.width), sy = -2 / Float(viewport.height)
        let x = Float(matrix.tx.addingProduct(matrix.a, lowering.frame.minX)
            .addingProduct(matrix.c, lowering.frame.minY)) - Float(viewport.minX)
        let y = Float(matrix.ty.addingProduct(matrix.b, lowering.frame.minX)
            .addingProduct(matrix.d, lowering.frame.minY)) - Float(viewport.minY)
        let origin = SIMD2(Float(-1).addingProduct(x, sx), Float(1).addingProduct(y, sy))
        let axisX = SIMD2(Float(lowering.frame.width * matrix.a) * sx, Float(lowering.frame.width * matrix.b) * sy)
        let axisY = SIMD2(Float(lowering.frame.height * matrix.c) * sx, Float(lowering.frame.height * matrix.d) * sy)
        let unitWidth = lowering.expandedWidth * lowering.reciprocalHeight
        let rasterViewport = RBPrimitiveRaster.viewport(for: lowering, in: viewport)
        self.rasterViewport = rasterViewport
        func corner(_ u: Float, _ v: Float, _ x: Float, _ y: Float) -> _Vertex {
            let point = SIMD2(origin.x.addingProduct(v, axisY.x).addingProduct(u, axisX.x),
                              origin.y.addingProduct(v, axisY.y).addingProduct(u, axisX.y))
            let paint = SIMD2(coordinates[2].x.addingProduct(point.y, coordinates[1].x)
                .addingProduct(point.x, coordinates[0].x),
                coordinates[2].y.addingProduct(point.y, coordinates[1].y).addingProduct(point.x, coordinates[0].y))
            let position = (point.x, point.y)
            // Attribute interpolation uses the framebuffer grid. Evaluate the
            // paint first so snapping the vertex preserves its paint value.
            let rasterPosition = rasterViewport != nil || snapsButtLine ||
                lowering.kind == 2 && lowering.strokeRadius > 0
                ? RBPrimitiveRaster.position(position, viewport: viewport, rasterViewport: rasterViewport) : position
            return _Vertex(position: rasterPosition,
                texcoord: ((point.x + 1) * 0.5, (1 - point.y) * 0.5), color: (x, y, paint.x, paint.y))
        }
        let halfWidth = unitWidth * 0.5
        var mesh = [corner(0, 0, -halfWidth, -0.5), corner(1, 0, halfWidth, -0.5),
                    corner(1, 1, halfWidth, 0.5), corner(0, 1, -halfWidth, 0.5)]
        let inset = lowering.innerInsets
        if inset != .zero {
            mesh += [corner(inset.x / unitWidth, inset.x, -halfWidth + inset.x, -0.5 + inset.x),
                     corner(1 - inset.y / unitWidth, inset.y, halfWidth - inset.y, -0.5 + inset.y),
                     corner(1 - inset.z / unitWidth, 1 - inset.z, halfWidth - inset.z, 0.5 - inset.z),
                     corner(inset.w / unitWidth, 1 - inset.w, -halfWidth + inset.w, 0.5 - inset.w)]
        }
        vertices = mesh
        var inverseHeight: Float = 0
        var corners = lowering.cornerRadii
        if reconstructsLineY, lowering.kind == 3, lowering.mode == 1,
           inset == .zero, let rasterViewport,
           mesh[0].position.1 == mesh[1].position.1, mesh[2].position.1 == mesh[3].position.1,
           mesh[0].position.0 == mesh[3].position.0, mesh[1].position.0 == mesh[2].position.0 {
            // Use the snapped quad's framebuffer endpoints for the hard
            // coverage coordinate. Paint keeps its submitted vertex values.
            let halfViewportHeight = -0.5 * Float(rasterViewport.height)
            let originY = Float(rasterViewport.midY)
            let y0 = originY.addingProduct(mesh[0].position.1, halfViewportHeight)
            let y1 = originY.addingProduct(mesh[3].position.1, halfViewportHeight)
            let height = y1 - y0
            let scale = 1 / height
            if height.isFinite, scale.isFinite, scale != 0 {
                corners.w = y0.addingProduct(0.5, height)
                inverseHeight = scale
            }
        }
        // Round coverage uses only the first radius. The fourth mode and
        // radius components carry the signed Y scale and center for a line.
        var payload = [SIMD4(lowering.edges.x, lowering.edges.y, lowering.cornerRadii.x, lowering.alpha),
                       SIMD4(Float(lowering.kind), Float(lowering.mode), lowering.strokeRadius, inverseHeight),
                       corners]
        if reconstructsLineY, lowering.kind == 3, lowering.mode == 1, inset == .zero,
           let plane = RBCapsuleCoveragePlane.prepare(mesh.map { SIMD2($0.position.0, $0.position.1) },
                                                       viewport: rasterViewport ?? viewport) {
            plane.append(to: &payload)
        }
        constants = payload
        hasInnerMesh = inset != .zero
        bounds = CGRect(x: Int(lowering.drawBounds.origin.x), y: Int(lowering.drawBounds.origin.y),
                        width: Int(lowering.drawBounds.size.x), height: Int(lowering.drawBounds.size.y))
    }
}

extension RBDisplayList.GenericItem1 where Coverage == RBCoverage.Path, Fill == RBFill.Custom {
    func canRenderCustom(options: RBDisplayList.RenderingOptions) -> Bool {
        guard style == nil, blendMode == .normal || blendMode == .multiply,
              coverage.rule <= 1, coverage.mode <= 1,
              alpha.isFinite, (0...1).contains(alpha), canRenderClips(options: options) else { return false }
        let pixels = transform.concatenating(options.transform).concatenating(options.pixels)
        let basis = coverage.transform.map { $0.concatenating(pixels) } ?? pixels
        return RBPathAccumulator.buffer(for: coverage.path, transform: basis, clip: options.viewport) != nil
    }

    func renderCustom(_ state: RBDisplayList.RenderState, in pass: RBRenderPass,
                      offset: SIMD2<Int32>, masked: Bool, blend: RBBlendFunction) -> Bool {
        precondition(blend == .normal || blend == .multiply)
        guard let context = state.context, let params = state.params else {
            preconditionFailure("A Custom Path requires its active task and parameters.")
        }
        let options = context.pointee.task.options
        var pixels = transform.concatenating(options.transform).concatenating(options.pixels)
        pixels.tx += CGFloat(offset.x)
        pixels.ty += CGFloat(offset.y)
        guard let immediate = RBPathImmediateRenderer(coverage: coverage, transform: pixels,
                pass: pass, arena: params.uploadBufferArena),
              let width = Int32(exactly: pass.viewport.width), let height = Int32(exactly: pass.viewport.height)
        else { return false }
        let receiving = RBAffineTransform(pixels) * RBAffineTransform(
            CGAffineTransform(translationX: -pass.viewport.minX, y: -pass.viewport.minY))
        let coordinates = fill.setCustom(passSize: SIMD2(width, height), transform: receiving)
        return immediate.render(fill, coordinates: coordinates,
            alpha: alpha * Float16(options.opacity), masked: masked,
            blend: blend, images: state.preparedCustomImages(for: self), params: params)
    }
}

extension RBDisplayList.GenericItem1 where Coverage == RBCoverage.Stroke<RBCoverage.StrokeablePath>, Fill == RBFill.Custom {
    func canRenderCustom(options: RBDisplayList.RenderingOptions) -> Bool {
        guard style == nil, blendMode == .normal, coverage.kind == 0, coverage.flags == 15,
              coverage.mode <= 1, alpha.isFinite, (0...1).contains(alpha),
              canRenderClips(options: options), clip == nil || clip!.isRectangular else { return false }
        let pixels = transform.concatenating(options.transform).concatenating(options.pixels)
        guard RBDisplayList.Style.isFiniteInvertible(pixels) else { return false }
        return coverage.lines(transform: pixels, clip: RBRect(options.viewport)) != nil
    }

    func renderCustom(_ state: RBDisplayList.RenderState, in pass: RBRenderPass,
                      offset: SIMD2<Int32>, masked: Bool, blend: RBBlendFunction) -> Bool {
        precondition(!masked && blend == .normal)
        guard let context = state.context, let params = state.params else {
            preconditionFailure("A Custom Stroke requires its active task and parameters.")
        }
        let options = context.pointee.task.options
        var pixels = transform.concatenating(options.transform).concatenating(options.pixels)
        pixels.tx += CGFloat(offset.x)
        pixels.ty += CGFloat(offset.y)
        return RBStroke.render(coverage: coverage, transform: pixels, custom: fill,
            alpha: alpha * Float16(options.opacity), masked: masked,
            images: state.preparedCustomImages(for: self), in: pass, params: params)
    }
}
