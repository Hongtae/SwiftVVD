//
//  File: RBPrimitiveColorDraw.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

// Backend vertex/uniform/index representation. Coverage and paint remain
// separate semantic owners; this value owns no drawing state or GPU resource.
struct RBPrimitiveColorDraw {
    let shader: _Shader
    let vertices: [_Vertex]
    let constants: Data
    let rasterViewport: CGRect?
    let hasInnerMesh: Bool
    let usesClippedStrip: Bool
    private let isRectangleStroke: Bool
    let bounds: CGRect

    init(lowering: RBCoverage.Primitive.Lowering, color: SIMD4<Float>,
         transform matrix: CGAffineTransform, viewport: CGRect,
         inverted: Bool = false, coversMesh: Bool = false,
         separateCoverageAlpha: Bool = false, rasterViewport: CGRect? = nil,
         clipCoverage: Bool = false) {
        // Float words keep the uniform layout portable without requiring
        // native 16-bit storage support from the graphics device.
        let hardCoverage = lowering.mode == 1 && !inverted
        let smoothStrokeCoverage = lowering.mode == 0 && lowering.strokeRadius > 0 && !inverted
        // The plane payload contains only its transform and paint. Geometry
        // alpha belongs to the distance-coverage payload, not to plane paint.
        let alpha = coversMesh || lowering.kind == 1 ? 1 : lowering.alpha
        let color = color * SIMD4(repeating: separateCoverageAlpha ? 1 : alpha)
        let roundedColor = SIMD4(Float(Float16(color.x)), Float(Float16(color.y)),
                                Float(Float16(color.z)), Float(Float16(color.w)))
        let origin: Float2
        let axisX: Float2
        let axisY: Float2
        if let matrix = lowering.pixelTransform {
            let sx = Float(2 / viewport.width), sy = Float(-2 / viewport.height)
            let x = Float(matrix.tx.addingProduct(matrix.a, lowering.frame.origin.x)
                .addingProduct(matrix.c, lowering.frame.origin.y)) - Float(viewport.minX)
            let y = Float(matrix.ty.addingProduct(matrix.b, lowering.frame.origin.x)
                .addingProduct(matrix.d, lowering.frame.origin.y)) - Float(viewport.minY)
            origin = (Float(-1).addingProduct(x, sx), Float(1).addingProduct(y, sy))
            axisX = (Float(lowering.frame.size.width * matrix.a) * sx,
                     Float(lowering.frame.size.width * matrix.b) * sy)
            axisY = (Float(lowering.frame.size.height * matrix.c) * sx,
                     Float(lowering.frame.size.height * matrix.d) * sy)
        } else {
            origin = Vector2(lowering.frame.origin.x, lowering.frame.origin.y).applying(matrix).float2
            axisX = (Float(lowering.frame.size.width * matrix.a), Float(lowering.frame.size.width * matrix.b))
            axisY = (Float(lowering.frame.size.height * matrix.c), Float(lowering.frame.size.height * matrix.d))
        }
        let makeVertex = { (x: Float, y: Float, u: Float, v: Float) in
            let position = (origin.0.addingProduct(y, axisY.0).addingProduct(x, axisX.0),
                            origin.1.addingProduct(y, axisY.1).addingProduct(x, axisX.1))
            let rasterPosition = rasterViewport != nil || lowering.kind == 2 && lowering.strokeRadius > 0 && !coversMesh
                ? RBPrimitiveRaster.position(position, viewport: viewport, rasterViewport: rasterViewport) : position
            return _Vertex(position: rasterPosition,
                texcoord: (u, v), color: (roundedColor.x, roundedColor.y, roundedColor.z, roundedColor.w))
        }
        let unitWidth = lowering.expandedWidth * lowering.reciprocalHeight
        let halfWidth = unitWidth * 0.5
        let tl = makeVertex(0, 0, -halfWidth, -0.5)
        let tr = makeVertex(1, 0, halfWidth, -0.5)
        let bl = makeVertex(0, 1, -halfWidth, 0.5)
        let br = makeVertex(1, 1, halfWidth, 0.5)
        var vertices = [tl, tr, br, bl]
        if lowering.innerInsets != .zero {
            let topLeft = lowering.innerInsets.x
            let topRight = lowering.innerInsets.y
            let bottomRight = lowering.innerInsets.z
            let bottomLeft = lowering.innerInsets.w
            vertices += [
                makeVertex(topLeft / unitWidth, topLeft,
                           -halfWidth + topLeft, -0.5 + topLeft),
                makeVertex(1 - topRight / unitWidth, topRight,
                           halfWidth - topRight, -0.5 + topRight),
                makeVertex(1 - bottomRight / unitWidth, 1 - bottomRight,
                           halfWidth - bottomRight, 0.5 - bottomRight),
                makeVertex(bottomLeft / unitWidth, 1 - bottomLeft,
                           -halfWidth + bottomLeft, 0.5 - bottomLeft),
            ]
        }
        if clipCoverage, !coversMesh, rasterViewport == nil,
           let clipped = RBPrimitiveRaster.guardClippedEllipse(vertices, for: lowering, in: viewport) {
            self.vertices = clipped.vertices
            self.rasterViewport = clipped.viewport
            usesClippedStrip = true
        } else {
            self.vertices = vertices
            self.rasterViewport = rasterViewport
            usesClippedStrip = false
        }
        self.isRectangleStroke = lowering.kind == 2 && lowering.strokeRadius > 0 && !coversMesh
        self.shader = inverted ? .primitiveColorInverse :
            hardCoverage ? .primitiveColorHard :
            smoothStrokeCoverage ? .primitiveColorStroke : .primitiveColor
        let corners = coversMesh ? lowering.cornerRadii : RBPrimitiveRaster.cornerParameters(
            lowering, vertices: vertices, halfWidth: halfWidth, viewport: rasterViewport ?? viewport)
        self.constants = Self.coverageParameters(
            edges: lowering.edges, corners: corners, distanceScale: lowering.distanceScale,
            kind: coversMesh ? 1 : lowering.kind, mode: lowering.mode,
            strokeRadius: hardCoverage || smoothStrokeCoverage || separateCoverageAlpha
                ? lowering.strokeRadius : nil,
            coverageAlpha: separateCoverageAlpha ? alpha : nil)
        self.hasInnerMesh = !lowering.extraIndices.isEmpty
        self.bounds = CGRect(x: Int(lowering.drawBounds.origin.x), y: Int(lowering.drawBounds.origin.y),
                             width: Int(lowering.drawBounds.size.x), height: Int(lowering.drawBounds.size.y))
    }

    // The primitive shader returns the vertex color immediately for a
    // plane. Keep the full coverage payload before the optional depth word.
    static let planeCoverage = coverageParameters(
        edges: .zero, corners: .zero, distanceScale: 0, kind: 1,
        mode: 1, strokeRadius: 0, coverageAlpha: nil)

    private static func coverageParameters(
        edges: SIMD2<Float>, corners: SIMD4<Float>, distanceScale: Float,
        kind: UInt32, mode: UInt32, strokeRadius: Float?, coverageAlpha: Float?
    ) -> Data {
        let constants = (edges.x, edges.y, corners.x, corners.y, corners.z, corners.w,
                         distanceScale, kind, mode, strokeRadius ?? 0)
        var payload = withUnsafeBytes(of: constants) { bytes in
            Data(bytes.prefix(strokeRadius == nil ? 36 : 40))
        }
        if let coverageAlpha {
            withUnsafeBytes(of: coverageAlpha) { payload.append(contentsOf: $0) }
        }
        return payload
    }

    func axisCoverage(in viewport: CGRect) -> RBPrimitiveRaster.AxisCoverage? {
        guard !hasInnerMesh, vertices.count == 4 else { return nil }
        return RBPrimitiveRaster.axisCoverage(in: rasterViewport ?? viewport,
            unitWidth: vertices[1].texcoord.0 - vertices[0].texcoord.0,
            position: { vertices[$0].position })
    }

    func appendCoverageCoordinates(to constants: inout Data, shader: _Shader, viewport: CGRect) {
        if shader == .primitiveColorStroke {
            let axis = axisCoverage(in: viewport) ?? .init()
            withUnsafeBytes(of: axis) { constants.append(contentsOf: $0) }
        } else if shader == .primitiveColorHard {
            // Hard strokes compare the signed distance with a rounded derivative.
            // A single interpolation bit can change that comparison at a corner.
            let plane = isRectangleStroke
                ? RBPrimitiveRaster.strokeTilePlane(for: vertices, in: rasterViewport ?? viewport) : nil
            let coordinates = (plane?.origin ?? .zero, plane?.step ?? .zero, plane?.exponent ?? .zero)
            withUnsafeBytes(of: coordinates) { constants.append(contentsOf: $0) }
        }
    }

    func encode(in pass: RenderCommandPass, backend: RenderBackend,
                blendState: BlendState? = nil, clipsInverseRectangle: Bool = false,
                usesPixelCenterCoordinates: Bool = false) -> Bool {
        let frame = backend.renderFrame
        var shader = self.shader
        var vertices = self.vertices
        var constants = self.constants
        var rasterViewport = self.rasterViewport
        var indexDraws = frame.device.primitiveIndexDraws(hasInnerMesh: hasInnerMesh)
        if usesPixelCenterCoordinates, let axis = axisCoverage(in: pass.viewport) {
            shader = .primitiveColorHardAxis
            withUnsafeBytes(of: axis) { constants.append(contentsOf: $0) }
        } else {
            appendCoverageCoordinates(to: &constants, shader: shader, viewport: pass.viewport)
        }
        if usesClippedStrip {
            if vertices.isEmpty { return true }
            indexDraws = [(frame.device.indexRegions[0], vertices.count)]
        } else if clipsInverseRectangle, !hasInnerMesh, rasterViewport == nil,
           let clipped = RBPrimitiveRaster.guardClippedQuad(vertices, in: pass.viewport) {
            // Keep the hard-mask interpolants through guard clipping.
            // The original scissor continues to bound the inverse draw.
            if pass.sampleCount == 1,
               let prepared = prepareInverseRectangle(clipped, in: pass.viewport) {
                shader = .primitiveInverseRect
                vertices = prepared.vertices
                constants = prepared.constants
            } else {
                vertices = clipped.vertices
            }
            if vertices.isEmpty { return true }
            rasterViewport = clipped.viewport
            indexDraws = [(frame.device.indexRegions[0], vertices.count)]
        }
        let blend = blendState ?? (backend.deviceResources.primitiveOutputUsesFloat16
            ? .premultipliedAlphaBlend : .opaque)
        guard let pipelineState = backend.pipeline(for: pass, shader: shader, blendState: blend),
              let depth = backend.depthStencilState(.ignore),
              let vertexBuffer = backend.upload(vertices) else { return false }
        for draw in indexDraws { _ = frame.bufferID(draw.region.resource) }
        let encoder = pass.encoder
        if let rasterViewport { RBPrimitiveRaster.setViewport(rasterViewport, on: encoder) }
        defer { if rasterViewport != nil { RBPrimitiveRaster.setViewport(pass.viewport, on: encoder) } }
        encoder.setRenderPipelineState(pipelineState)
        encoder.setDepthStencilState(depth)
        encoder.pushConstant(stages: .fragment, offset: 0, data: constants)
        encoder.setCullMode(.none)
        encoder.setVertexBuffer(vertexBuffer.buffer, offset: vertexBuffer.offset, index: 0)
        for draw in indexDraws {
            encoder.drawIndexed(indexCount: draw.count, indexType: .uint16,
                indexBuffer: draw.region.buffer, indexBufferOffset: draw.region.offset,
                instanceCount: 1, baseVertex: 0, baseInstance: 0)
        }
        return true
    }

    private func prepareInverseRectangle(_ quad: RBPrimitiveRaster.GuardClippedQuad,
                                         in viewport: CGRect) -> (vertices: [_Vertex], constants: Data)? {
        let sampleOrigin = SIMD2(Float(viewport.minX) + 0.5, Float(viewport.minY) + 0.5)
        var triangles: [[_Vertex]] = []
        triangles.reserveCapacity(quad.triangles.count)
        for triangle in quad.triangles {
            guard let (origin, gradients) = quad.coveragePlane(triangle, relativeTo: sampleOrigin) else {
                continue
            }
            guard origin.x.isFinite, origin.y.isFinite,
                  gradients.indices.allSatisfy({ gradients[$0].isFinite }) else { return nil }
            triangles.append(triangle.map {
                _Vertex(position: $0.position,
                        texcoord: (origin.x, origin.y),
                        color: (gradients.x, gradients.y, gradients.z, gradients.w))
            })
        }
        // The first two Float words of the primitive payload are its edges.
        // The mask color is uniform, leaving the vertex color lanes available
        // for the two derivatives of the local coordinate.
        var payload = Data(constants.prefix(MemoryLayout<Float2>.size))
        withUnsafeBytes(of: sampleOrigin) { payload.append(contentsOf: $0) }
        withUnsafeBytes(of: vertices[0].color) { payload.append(contentsOf: $0) }
        return (RBPrimitiveRaster.triangleStrip(for: triangles), payload)
    }
}
