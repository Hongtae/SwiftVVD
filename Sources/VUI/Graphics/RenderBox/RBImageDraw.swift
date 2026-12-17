//
//  File: RBImageDraw.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

// Immutable vertex and uniform storage for an affine bitmap draw. The Item
// retains coverage and paint; the pass retains the sampled GPU bindings.
struct RBImageDraw {
    let vertices: [_Vertex]
    let constants: Data
    let hasInnerMesh: Bool
    let hasHardRectangle: Bool
    let rasterViewport: CGRect?
    let coverageViewport: CGRect?
    let hasPartialCoverage: Bool
    let bounds: CGRect

    init?(coverage: RBCoverage.Primitive, image: RBFill.Image,
          itemTransform: CGAffineTransform, tint: SIMD4<Float>, viewport: CGRect,
          scissor: CGRect, flags: UInt32, depth: Float, coverageOnly: Bool) {
        let pixels = CGAffineTransform(scaleX: CGFloat(coverage.aspect), y: 1).concatenating(itemTransform)
        guard var lowering = coverage.lowering(pixelTransform: pixels, clipBounds: scissor,
            mayDiscardAlpha: !coverageOnly, requiresClipCoverage: coverageOnly) else { return nil }
        // Prepare the view basis from pixel-space operands before narrowing
        // the viewport mapping. Combining both transforms in Double changes
        // nearest sampling at texel boundaries.
        if lowering.pixelTransform == nil { lowering.pixelTransform = pixels }
        let geometry = RBPrimitiveColorDraw(lowering: lowering, color: SIMD4(repeating: 1),
            transform: pixels.concatenating(CGAffineTransform(a: 2 / viewport.width, b: 0, c: 0,
                d: -2 / viewport.height, tx: -1 - 2 * viewport.minX / viewport.width,
                ty: 1 + 2 * viewport.minY / viewport.height)), viewport: viewport)
        var inverse = RBAffineTransform(image.transform) * RBAffineTransform(itemTransform)
        guard inverse.invert() else { return nil }
        let halfSize = SIMD2(Double(viewport.width) * 0.5, Double(viewport.height) * 0.5)
        let x = SIMD2<Float>(inverse.x * halfSize.x)
        let y = SIMD2<Float>(inverse.y * -halfSize.y)
        let origin = SIMD2(Float((inverse.x.x * halfSize.x + inverse.origin.x).addingProduct(inverse.y.x, halfSize.y)),
                           Float((inverse.x.y * halfSize.x + inverse.origin.y).addingProduct(inverse.y.y, halfSize.y)))
        let painted = geometry.vertices.map { vertex in
            let p = vertex.position
            var uv = SIMD2(origin.x.addingProduct(p.1, y.x).addingProduct(p.0, x.x),
                           origin.y.addingProduct(p.1, y.y).addingProduct(p.0, x.y))
            if image.coordinateMode == 2 { uv = (uv - image.window.origin) / image.window.size }
            return _Vertex(position: p, texcoord: vertex.texcoord, color: (uv.x, uv.y, 0, 1))
        }
        // Interpolate the original image coordinates at each cut. A
        // snapped raster position is not an input to the paint transform.
        if coverageOnly,
           let clipped = RBPrimitiveRaster.guardClippedEllipse(painted, for: lowering, in: viewport) {
            vertices = clipped.vertices
            coverageViewport = clipped.viewport
        } else {
            vertices = painted
            coverageViewport = nil
        }
        var constants = geometry.constants
        constants.append(Data(count: max(0, 40 - constants.count)))
        let tiledCoordinates: UInt32 = image.coordinateMode == 2 ? 1 << 5 : 0
        let nearestCoordinates: UInt32 = image.image.interpolation == .none ? 1 << 6 : 0
        // A wider viewport keeps the original triangle endpoints intact.
        // Only then can the scissor alone bound the visible tile.
        rasterViewport = tiledCoordinates != 0 && flags & 128 != 0 && !coverageOnly
            ? RBPrimitiveRaster.tiledImageViewport(for: vertices, in: viewport) : nil
        let tilePlane: RBPrimitiveRaster.ImageTilePlane?
        if tiledCoordinates != 0, [.none, .low].contains(image.image.interpolation),
           !coverageOnly, !geometry.hasInnerMesh {
            tilePlane = RBPrimitiveRaster.sharedImageTilePlane(for: vertices, in: viewport,
                                                               scissor: rasterViewport == nil ? nil : scissor)
        } else {
            tilePlane = nil
        }
        var imageFlags = flags | tiledCoordinates | nearestCoordinates
        if let tilePlane {
            imageFlags |= 1 << 9
            if tilePlane.transposed { imageFlags |= 1 << 10 }
        }
        let imageWords = (tint.x, tint.y, tint.z, tint.w, imageFlags, lowering.alpha, depth)
        withUnsafeBytes(of: imageWords) { constants.append(contentsOf: $0) }
        let window = (image.window.origin.x, image.window.origin.y, image.window.size.x, image.window.size.y)
        withUnsafeBytes(of: window) { constants.append(contentsOf: $0) }
        if !coverageOnly {
            let plane = (tilePlane?.origin ?? .zero, tilePlane?.step ?? .zero,
                         tilePlane?.exponent ?? .zero)
            withUnsafeBytes(of: plane) { constants.append(contentsOf: $0) }
        }
        self.constants = constants
        hasInnerMesh = geometry.hasInnerMesh
        hasHardRectangle = lowering.kind == 2 && lowering.mode == 1
        // Even a hard stroke can submit fragments in the hollow part of
        // its mesh. Zero shape coverage must leave the destination intact.
        hasPartialCoverage = lowering.kind != 1 && (lowering.mode != 1 || lowering.strokeRadius > 0)
        bounds = geometry.bounds
    }

    func encodeCoverage(in pass: RenderCommandPass, backend: RenderBackend,
                        image: RBFill.Image) -> Bool {
        if vertices.isEmpty { return true }
        let resources = backend.deviceResources
        guard case let .texture(resource) = image.image.contents,
              let texture = backend.prepareImageTexture(resource),
              let bindings = resources.makeImageBindingSet(texture.gpuTexture, interpolation: image.image.interpolation),
              let pipeline = backend.pipeline(for: pass, shader: .imageCoverageMask, blendState: .opaque),
              let depth = backend.depthStencilState(.ignore),
              let vertices = backend.upload(vertices) else { return false }
        let frame = backend.renderFrame
        let indexDraws = coverageViewport == nil
            ? frame.device.primitiveIndexDraws(hasInnerMesh: hasInnerMesh)
            : [(region: frame.device.indexRegions[0], count: self.vertices.count)]
        for draw in indexDraws { _ = frame.bufferID(draw.region.resource) }
        let encoder = pass.encoder
        if let coverageViewport { RBPrimitiveRaster.setViewport(coverageViewport, on: encoder) }
        defer { if coverageViewport != nil { RBPrimitiveRaster.setViewport(pass.viewport, on: encoder) } }
        encoder.setRenderPipelineState(pipeline)
        encoder.setDepthStencilState(depth)
        encoder.setCullMode(.none)
        encoder.setResource(bindings, index: 0)
        encoder.pushConstant(stages: .fragment, offset: 0, data: constants)
        encoder.setVertexBuffer(vertices.buffer, offset: vertices.offset, index: 0)
        for draw in indexDraws {
            encoder.drawIndexed(indexCount: draw.count, indexType: .uint16,
                indexBuffer: draw.region.buffer, indexBufferOffset: draw.region.offset,
                instanceCount: 1, baseVertex: 0, baseInstance: 0)
        }
        return true
    }

}
