//
//  File: RBDisplayListClip+Rendering.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

extension RBDisplayList.GenericClip where Coverage == RBCoverage.Path {
    func canRenderCoverage(viewport: CGRect) -> Bool {
        guard mode <= 1, alpha.isFinite, (0...1).contains(alpha),
              coverage.rule <= 1, coverage.mode <= 1, coverage.scalar == 0 else { return false }
        let basis = coverage.transform.map { $0.concatenating(transform) } ?? transform
        return RBPathAccumulator.canAccumulate(coverage.path, transform: basis, clip: viewport)
    }

    func renderCoverage(in pass: RBRenderPass, offset: SIMD2<Int32>, first: Bool,
                        params: RBRenderParams) -> Bool {
        precondition(coverage.rule <= 1 && coverage.mode <= 1)
        var pixels = transform
        pixels.tx += CGFloat(offset.x)
        pixels.ty += CGFloat(offset.y)
        guard let immediate = RBPathImmediateRenderer(coverage: coverage, transform: pixels,
            pass: pass, arena: params.uploadBufferArena) else { return false }
        return immediate.renderCoverage(alpha: alpha, inverse: mode == 1, first: first, params: params)
    }
}

extension RBDisplayList.GenericClip where Coverage == RBCoverage.Primitive {
    func canRenderCoverage(viewport: CGRect) -> Bool {
        guard mode <= 1, alpha.isFinite, (0...1).contains(alpha),
              (2...5).contains(coverage.kind), coverage.mode <= 1,
              coverage.flags == 0, coverage.strokeWidth == 0, coverage.blurDistance == 0,
              RBDisplayList.Style.isFiniteInvertible(transform) else { return false }
        return coverage.lowering(pixelTransform: pixelTransform, clipBounds: viewport,
                                 mayDiscardAlpha: false, requiresClipCoverage: true) != nil
    }

    func renderCoverage(in pass: RBRenderPass, offset: SIMD2<Int32>, first: Bool) -> Bool {
        guard let scissor = pass.scissor else { return true }
        var pixels = pixelTransform
        pixels.tx += CGFloat(offset.x)
        pixels.ty += CGFloat(offset.y)
        let region = CGRect(x: Int(scissor.x), y: Int(scissor.y),
                            width: Int(scissor.z), height: Int(scissor.w))
        let preservesOutside = mode == 1 && !first
        guard var lowering = coverage.lowering(pixelTransform: pixels, clipBounds: region,
            mayDiscardAlpha: preservesOutside, requiresClipCoverage: !preservesOutside) else { return false }
        // Round the transformed rectangle point to Float before viewport projection.
        if lowering.pixelTransform == nil { lowering.pixelTransform = pixels }
        let draw = RBPrimitiveColorDraw(lowering: lowering,
            color: SIMD4(repeating: Float(Float16(alpha))),
            transform: pixels.concatenating(pass.pixelToClip), viewport: pass.viewport,
            rasterViewport: RBPrimitiveRaster.viewport(for: lowering, in: pass.viewport),
            clipCoverage: true)
        var constants = draw.constants
        let blend = first ? BlendState(sourceBlendFactor: .one, destinationBlendFactor: .zero,
                                      blendOperation: .add) : .multiply
        let shader: _Shader = pass.clipDepthState == .write
            ? (mode == 1 ? .primitiveCoverageInverseDepth : .primitiveCoverageDepth)
            : (mode == 1 ? .primitiveCoverageInverse : .primitiveCoverage)
        var vertices = draw.vertices
        var rasterViewport = draw.rasterViewport
        var indexDraws = pass.device.primitiveIndexDraws(hasInnerMesh: draw.hasInnerMesh)
        let axisAligned = (pixels.b == 0 && pixels.c == 0) || (pixels.a == 0 && pixels.d == 0)
        let firstInverse = mode == 1 && first
        if draw.usesClippedStrip {
            if vertices.isEmpty { return true }
            indexDraws = [(pass.device.indexRegions[0], vertices.count)]
        } else if (mode == 0 && !axisAligned) || firstInverse,
           lowering.kind == 2, lowering.mode == 1, !draw.hasInnerMesh, rasterViewport == nil {
            let inverseRectangle = firstInverse && axisAligned
            if inverseRectangle, lowering.strokeRadius == 0,
               let mesh = RBPrimitiveRaster.InverseRectangle.mesh(
                   vertices, edges: lowering.edges, viewport: pass.viewport, scissor: scissor) {
                guard let strip = pass.quadStrip(count: mesh.count / 4) else { return false }
                vertices = mesh
                constants = RBPrimitiveColorDraw.planeCoverage
                indexDraws = [strip]
            } else if let expanded = RBPrimitiveRaster.guardViewport(
                for: vertices, in: pass.viewport, dyadic: inverseRectangle) {
                let polygons = RBPrimitiveRaster.guardClippedPolygons(vertices,
                    triangles: [[1, 0, 2], [2, 0, 3]], viewport: pass.viewport, rasterViewport: expanded,
                    inverseRectangle: inverseRectangle)
                vertices = RBPrimitiveRaster.triangleStrip(for: polygons)
                if vertices.isEmpty { return true }
                indexDraws = [(pass.device.indexRegions[0], vertices.count)]
                rasterViewport = expanded
            }
        }
        constants.append(Data(count: max(0, 40 - constants.count)))
        if pass.clipDepthState == .write {
            withUnsafeBytes(of: pass.depth) { constants.append(contentsOf: $0) }
        }
        return pass.append(shader: shader,
            vertices: vertices, blend: blend, constants: constants,
            state: SIMD2(4, UInt32(mode == 1 ? (first ? 21 : 22) : (first ? 19 : 20)) << 16),
            bounds: draw.bounds, scissor: scissor, read: first ? 0 : 1, write: 1,
            indexDraws: indexDraws,
            depthState: pass.clipDepthState, rasterViewport: rasterViewport)
    }

    private var pixelTransform: CGAffineTransform {
        CGAffineTransform(scaleX: CGFloat(coverage.aspect), y: 1).concatenating(transform)
    }
}
