//
//  File: RenderBackend+ImagePaint.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

extension RenderBackend {
    // The frontend resolves vector content and environment colors. Tiling
    // needs only the source window, its paint transform and sample operands.
    struct TiledImagePaint {
        let sourceRect: CGRect
        let imageToUser: CGAffineTransform
        let interpolation: Image.Interpolation
        let mapping: ImageTextureMapping?
        let tint: SIMD4<Float>
        let usesImageAlpha: Bool
        let isOrdinaryImage: Bool

        init(image: GraphicsImage, origin: CGPoint, sourceRect: CGRect, scale: CGFloat,
             tint: Float4?, prepared: RBFill.Image?) {
            self.sourceRect = sourceRect
            // Preserve the window origin in both the translation and the
            // normalized coordinates of each periodic sample.
            imageToUser = prepared?.transform ?? RBFill.Image.orientedTransform(
                RBFill.Image.tiledTransform(image, origin: origin, sourceRect: sourceRect, scale: scale),
                orientation: image.orientation)
            interpolation = image.interpolation
            // A recorded tile carries a transform and window, but still wraps
            // before sampling. Only ordinary image paint selects cap mapping.
            let ordinary = prepared?.coordinateMode == 2 ? nil : prepared
            mapping = ordinary?.destinationRect.map {
                ImageTextureMapping(image: image,
                    destinationSize: SIMD2(Float($0.size.width), Float($0.size.height)),
                    usesImageAlpha: ordinary?.usesImageAlpha == true)
            }
            let color = tint ?? (1, 1, 1, 1)
            self.tint = ordinary?.prepareTint(in: .sRGB) ?? SIMD4(
                color.0 * color.3, color.1 * color.3, color.2 * color.3, color.3)
            usesImageAlpha = ordinary?.usesImageAlpha ?? (tint != nil)
            isOrdinaryImage = ordinary != nil
        }
    }

    private static func imageQuad(transform: CGAffineTransform?, tint: SIMD4<Float>) -> [_Vertex] {
        func vertex(_ x: CGFloat, _ y: CGFloat) -> _Vertex {
            let uv = transform.map { CGPoint(x: x, y: y).applying($0) } ?? .zero
            return _Vertex(position: (Float(x), Float(y)),
                           texcoord: (Float(uv.x), Float(uv.y)),
                           color: (tint.x, tint.y, tint.z, tint.w))
        }
        return [vertex(-1, -1), vertex(-1, 1), vertex(1, -1),
                vertex(1, -1), vertex(-1, 1), vertex(1, 1)]
    }

    func encodeImagePaint(renderPass: RenderCommandPass, image: RBFill.Image,
                          source: RBTexture, stencil: _Stencil, blendState: BlendState,
                          coordinates: DrawingCoordinates) -> Bool {
        let texture = source.gpuTexture
        let mapping = image.destinationRect.map {
            ImageTextureMapping(image: image.image,
                destinationSize: SIMD2(Float($0.size.width), Float($0.size.height)),
                usesImageAlpha: image.usesImageAlpha)
        }
        let vertices = Self.imageQuad(transform: coordinates.imagePaintTransform(image.transform),
                                      tint: image.prepareTint(in: .sRGB))
        bindingSet1.setSamplerState(image.image.interpolation == .none
            ? deviceResources.nearestSampler : deviceResources.defaultSampler, binding: 0)
        defer { bindingSet1.setSamplerState(deviceResources.defaultSampler, binding: 0) }
        if let mapping {
            return withUnsafeBytes(of: mapping) {
                encodeDrawCommand(renderPass: renderPass, shader: .resizableImage,
                    stencil: stencil, vertices: vertices, texture: texture,
                    blendState: blendState, fragmentConstants: $0, bindsTexture: true)
            }
        }
        return encodeDrawCommand(renderPass: renderPass,
            shader: image.usesImageAlpha ? .imageAlpha : .image,
            stencil: stencil, vertices: vertices, texture: texture, blendState: blendState, bindsTexture: true)
    }

    private static func tileVertices(lowering: FilledPrimitive.Lowering, matrix: CGAffineTransform,
                                     viewport: CGRect, sourceRect: CGRect,
                                     viewportToImage: CGAffineTransform) -> [_PrimitiveGradientVertex] {
        let width = Float(sourceRect.size.width), height = Float(sourceRect.size.height)
        let sx = Float(2 / viewport.width), sy = Float(-2 / viewport.height)
        let x = Float(matrix.tx.addingProduct(matrix.a, lowering.frame.minX)
            .addingProduct(matrix.c, lowering.frame.minY)) - Float(viewport.minX)
        let y = Float(matrix.ty.addingProduct(matrix.b, lowering.frame.minX)
            .addingProduct(matrix.d, lowering.frame.minY)) - Float(viewport.minY)
        let origin = SIMD2(Float(-1).addingProduct(x, sx), Float(1).addingProduct(y, sy))
        let axisX = SIMD2(Float(lowering.frame.width * matrix.a) * sx,
                          Float(lowering.frame.width * matrix.b) * sy)
        let axisY = SIMD2(Float(lowering.frame.height * matrix.c) * sx,
                          Float(lowering.frame.height * matrix.d) * sy)
        let unitWidth = lowering.expandedWidth * lowering.reciprocalHeight
        func corner(_ u: Float, _ v: Float, _ local: SIMD2<Float>? = nil) -> _PrimitiveGradientVertex {
            let position = SIMD2(origin.x.addingProduct(v, axisY.x).addingProduct(u, axisX.x),
                                 origin.y.addingProduct(v, axisY.y).addingProduct(u, axisX.y))
            let paint = SIMD2(Float(viewportToImage.tx)
                .addingProduct(position.y, Float(viewportToImage.c))
                .addingProduct(position.x, Float(viewportToImage.a)),
                Float(viewportToImage.ty)
                .addingProduct(position.y, Float(viewportToImage.d))
                .addingProduct(position.x, Float(viewportToImage.b)))
            // Periodic coordinates are normalized before interpolation;
            // wrapping and source-window reconstruction happen per fragment.
            let window = SIMD2(Float(sourceRect.minX), Float(sourceRect.minY))
            let size = SIMD2(width, height)
            return _PrimitiveGradientVertex(position: position,
                coordinate: (paint - window) / size,
                primitivePosition: local ?? SIMD2((u - 0.5) * unitWidth, v - 0.5))
        }
        var vertices = [corner(0, 0), corner(1, 0), corner(1, 1), corner(0, 1)]
        if lowering.innerInsets != .zero {
            let insets = lowering.innerInsets
            let halfWidth = unitWidth * 0.5
            vertices += [
                corner(insets.x / unitWidth, insets.x,
                       SIMD2(-halfWidth + insets.x, -0.5 + insets.x)),
                corner(1 - insets.y / unitWidth, insets.y,
                       SIMD2(halfWidth - insets.y, -0.5 + insets.y)),
                corner(1 - insets.z / unitWidth, 1 - insets.z,
                       SIMD2(halfWidth - insets.z, 0.5 - insets.z)),
                corner(insets.w / unitWidth, 1 - insets.w,
                       SIMD2(-halfWidth + insets.w, 0.5 - insets.w)),
            ]
        }
        return vertices
    }

    // An axis-aligned repeat has one paint origin for every receiving
    // primitive, even when a sample lies exactly on a tile boundary.
    private static func repeatPlane(viewport: CGRect, sourceRect: CGRect,
                                    viewportToImage: CGAffineTransform)
        -> (origin: SIMD2<Float>, x: SIMD2<Float>, y: SIMD2<Float>, offset: SIMD2<Float>)? {
        guard (viewportToImage.b == 0 && viewportToImage.c == 0) ||
                (viewportToImage.a == 0 && viewportToImage.d == 0),
              RBDisplayList.Style.isFiniteInvertible(viewportToImage) else { return nil }
        let xScale = 2 / viewport.width
        let yScale = -2 / viewport.height
        let origin = SIMD2(Float(viewport.midX), Float(viewport.midY))
        let xSlope = SIMD2(Float(viewportToImage.a * xScale / sourceRect.width),
                           Float(viewportToImage.b * xScale / sourceRect.height))
        let ySlope = SIMD2(Float(viewportToImage.c * yScale / sourceRect.width),
                           Float(viewportToImage.d * yScale / sourceRect.height))
        let offset = SIMD2(Float((viewportToImage.tx - sourceRect.minX) / sourceRect.width),
                           Float((viewportToImage.ty - sourceRect.minY) / sourceRect.height))
        guard [origin.x, origin.y, xSlope.x, xSlope.y, ySlope.x, ySlope.y, offset.x, offset.y]
            .allSatisfy(\.isFinite) else { return nil }
        return (origin, xSlope, ySlope, offset)
    }

    private struct TileRaster {
        let origin: SIMD2<Float>
        let secondPlane: RBPrimitiveRaster.ImagePaintPlane?
    }

    private static func configureTileMapping(_ mapping: inout ImageTextureMapping?,
                                             vertices: [_PrimitiveGradientVertex],
                                             viewport: CGRect, sourceRect: CGRect,
                                             viewportToImage: CGAffineTransform,
                                             hasInnerMesh: Bool) -> TileRaster? {
        guard var resized = mapping, resized.mode <= 2 else { return nil }
        let center = SIMD2(Float(viewport.midX), Float(viewport.midY))
        let plane: (origin: SIMD2<Float>, x: SIMD2<Float>, y: SIMD2<Float>, offset: SIMD2<Float>)
        var second: RBPrimitiveRaster.ImagePaintPlane?
        if !hasInnerMesh, let planes = RBPrimitiveRaster.obliqueImagePaintPlanes(
            for: vertices, in: viewport, origin: center) {
            plane = (center, planes.first.xSlope, planes.first.ySlope, planes.first.offset)
            second = planes.second
        } else if resized.mode == 1 {
            guard let repeatPlane = repeatPlane(viewport: viewport, sourceRect: sourceRect,
                                                viewportToImage: viewportToImage) else { return nil }
            plane = repeatPlane
        } else {
            // Stretch caps and whole-image repeats can be discontinuous
            // at the center. Keep vertex rounding before the lookup.
            guard !hasInnerMesh, let exact = RBPrimitiveRaster.exactImageTilePlane(
                for: vertices, in: viewport) else { return nil }
            plane = exact
        }
        resized.orientationX = plane.x
        resized.orientationY = plane.y
        resized.orientationOffset = plane.offset
        mapping = resized
        return TileRaster(origin: plane.origin, secondPlane: second)
    }

    func encodeRepeatedImage(renderPass: RenderCommandPass, paint: TiledImagePaint,
                             source: RBTexture, stencil: _Stencil, blendState: BlendState,
                             primitive: FilledPrimitive?, coordinates: DrawingCoordinates) -> PaintResult {
        let texture = source.gpuTexture
        guard texture != nil || deviceResources.device.features.contains(.nullResourceBindings)
        else { return .failed }

        let viewport = coordinates.viewport
        let sourceRect = paint.sourceRect
        let width = Float(sourceRect.size.width), height = Float(sourceRect.size.height)
        let valid = paint.isOrdinaryImage || RBDisplayList.Style.isFiniteInvertible(paint.imageToUser)
        let viewportToImage = coordinates.imagePaintTransform(paint.imageToUser)
        var mapping = paint.mapping
        var raster: TileRaster?
        var primitiveIndexDraws: [(region: RBBufferRegion, count: Int)] = []
        var primitiveLowering: FilledPrimitive.Lowering?
        var capsulePlane: RBCapsuleCoveragePlane?
        let shader: _Shader
        var vertices: [_Vertex] = []
        var primitiveVertices: [_PrimitiveGradientVertex] = []
        if let primitive {
            // A singular tile uses the origin sample of the full-quad pass.
            guard valid else { return .unsupported }
            let pixels = CGAffineTransform(scaleX: CGFloat(primitive.aspect), y: 1)
                .concatenating(coordinates.transform)
                .concatenating(CGAffineTransform(translationX: coordinates.contentOffset.x,
                                                y: coordinates.contentOffset.y))
                .concatenating(CGAffineTransform(scaleX: coordinates.contentScaleFactor,
                                                y: coordinates.contentScaleFactor))
                .concatenating(CGAffineTransform(translationX: viewport.minX, y: viewport.minY))
            guard let lowering = primitive.lowering(pixelTransform: pixels, clipBounds: viewport),
                  (1...11).contains(lowering.kind), lowering.mode <= 1 else { return .unsupported }
            if lowering.drawBounds.isEmpty { return .empty }
            primitiveLowering = lowering
            primitiveVertices = Self.tileVertices(lowering: lowering, matrix: lowering.pixelTransform ?? pixels,
                                                  viewport: viewport, sourceRect: sourceRect,
                                                  viewportToImage: viewportToImage)
            if primitive.strokeLine?.cap == .round, lowering.kind == 3, lowering.mode == 1,
               !primitive.isAntialiased, lowering.innerInsets == .zero, renderPass.sampleCount == 1 {
                capsulePlane = RBCapsuleCoveragePlane.prepare(primitiveVertices.map(\.position),
                                                              viewport: viewport)
            }
            if paint.interpolation == .low {
                raster = Self.configureTileMapping(&mapping, vertices: primitiveVertices,
                    viewport: viewport, sourceRect: sourceRect, viewportToImage: viewportToImage,
                    hasInnerMesh: !lowering.extraIndices.isEmpty)
            }
            primitiveIndexDraws = renderFrame.device.primitiveIndexDraws(
                hasInnerMesh: !lowering.extraIndices.isEmpty)
            shader = capsulePlane == nil ? .tiledImagePrimitive : .tiledImageCapsule
        } else {
            vertices = Self.imageQuad(transform: valid ? viewportToImage : nil, tint: .init(repeating: 1))
            shader = .tiledImage
        }
        guard let renderState = pipeline(for: renderPass, shader: shader, blendState: blendState),
              let depth = depthStencilState(stencil),
              let vertexBuffer = primitive == nil ? upload(vertices) : upload(primitiveVertices)
        else { return .failed }
        for draw in primitiveIndexDraws {
            _ = renderFrame.bufferID(draw.region.resource)
        }
        let preparedTint = paint.tint
        let flags: UInt32 = (paint.usesImageAlpha ? 1 : 0)
            | (paint.isOrdinaryImage ? 2 : 0)
            | (primitive?.isAntialiased == true ? 4 : 0)
            | (mapping.map { 8 | ($0.mode << 4) } ?? 0)
            | (raster != nil ? 64 : 0)
        let window = mapping.map { SIMD4($0.firstCaps.x, $0.firstCaps.y, $0.lastCaps.x, $0.lastCaps.y) }
            ?? SIMD4(Float(sourceRect.origin.x), Float(sourceRect.origin.y), width, height)
        let constants = (window.x, window.y, window.z, window.w,
                         preparedTint.x, preparedTint.y, preparedTint.z, preparedTint.w, flags)
        let encoder = renderPass.encoder
        encoder.setRenderPipelineState(renderState)
        encoder.setDepthStencilState(depth)
        bindingSet1.setSamplerState(paint.interpolation == .none
            ? deviceResources.nearestSampler : deviceResources.defaultSampler, binding: 0)
        defer { bindingSet1.setSamplerState(deviceResources.defaultSampler, binding: 0) }
        bindingSet1.setTexture(texture, binding: 0)
        encoder.setResource(bindingSet1, index: 0)
        withUnsafeBytes(of: constants) {
            encoder.pushConstant(stages: .fragment, offset: 0, data: $0)
        }
        if let samples = capsulePlane?.samples {
            guard let slice = samples.withUnsafeBytes({
                upload($0, alignment: 256, transport: true)
            }), let binding = deviceResources.device.makeShaderBindingSet(layout: .init(bindings: [
                .init(binding: 0, type: .storageBuffer, arrayLength: 1)
            ])) else { return .failed }
            binding.setBuffer(slice.buffer, offset: slice.offset,
                              length: samples.count * MemoryLayout<UInt32>.stride, binding: 0)
            encoder.setResource(binding, index: 1)
        }
        if let lowering = primitiveLowering {
            let constants = (lowering.edges.x, lowering.edges.y,
                             lowering.cornerRadii.x, capsulePlane?.first ?? lowering.cornerRadii.y,
                             capsulePlane?.last ?? lowering.cornerRadii.z, lowering.cornerRadii.w,
                             lowering.alpha, lowering.kind)
            withUnsafeBytes(of: constants) {
                encoder.pushConstant(stages: .fragment, offset: 36, data: $0)
            }
            let origin = raster?.origin ?? .zero
            let adjustment = (mapping?.trailingOffset.x ?? 0, mapping?.trailingOffset.y ?? 0,
                              mapping?.centerScale.x ?? 0, mapping?.centerScale.y ?? 0,
                              mapping?.centerOffset.x ?? 0, mapping?.centerOffset.y ?? 0,
                              mapping?.orientationX.x ?? 1, mapping?.orientationX.y ?? 0,
                              mapping?.orientationY.x ?? 0, mapping?.orientationY.y ?? 1,
                              mapping?.orientationOffset.x ?? 0, mapping?.orientationOffset.y ?? 0,
                              origin.x, origin.y)
            withUnsafeBytes(of: adjustment) {
                encoder.pushConstant(stages: .fragment, offset: 68, data: $0)
            }
        }
        encoder.setCullMode(.none)
        encoder.setVertexBuffer(vertexBuffer.buffer, offset: vertexBuffer.offset, index: 0)
        if let main = primitiveIndexDraws.first {
            encoder.drawIndexed(indexCount: raster?.secondPlane == nil ? main.count : 3, indexType: .uint16,
                indexBuffer: main.region.buffer, indexBufferOffset: main.region.offset,
                instanceCount: 1, baseVertex: 0, baseInstance: 0)
            if let plane = raster?.secondPlane {
                // Only the six mapping coefficients differ across the diagonal.
                let coefficients = (plane.xSlope, plane.ySlope, plane.offset)
                withUnsafeBytes(of: coefficients) {
                    encoder.pushConstant(stages: .fragment, offset: 92, data: $0)
                }
                encoder.drawIndexed(indexCount: 3, indexType: .uint16, indexBuffer: main.region.buffer,
                    indexBufferOffset: main.region.offset + MemoryLayout<UInt16>.stride,
                    instanceCount: 1, baseVertex: 0, baseInstance: 0)
            } else if primitiveIndexDraws.count > 1 {
                let interior = primitiveIndexDraws[1]
                var planeKind: UInt32 = 1
                withUnsafeBytes(of: &planeKind) {
                    encoder.pushConstant(stages: .fragment, offset: 64, data: $0)
                }
                encoder.drawIndexed(indexCount: interior.count,
                    indexType: .uint16, indexBuffer: interior.region.buffer,
                    indexBufferOffset: interior.region.offset,
                    instanceCount: 1, baseVertex: 0, baseInstance: 0)
            }
        } else {
            encoder.draw(vertexStart: 0, vertexCount: vertices.count,
                         instanceCount: 1, baseInstance: 0)
        }
        return .encoded
    }
}

extension RenderBackend.DrawingCoordinates {
    func imagePaintTransform(_ imageToUser: CGAffineTransform) -> CGAffineTransform {
        let clipToPixel = RBAffineTransform.clipToPixels(in: viewport)
        let pixelTransform = transform.concatenating(viewTransform.concatenating(clipToPixel))
        let value = imageToUser.concatenating(pixelTransform)
        let determinant = value.a * value.d - value.b * value.c
        let inverse: CGAffineTransform
        if determinant != 0 {
            let reciprocal = 1 / determinant
            let a = value.d * reciprocal, b = value.b * reciprocal
            let c = value.c * reciprocal, d = value.a * reciprocal
            inverse = CGAffineTransform(a: a, b: -b, c: -c, d: d,
                tx: (-value.tx * a).addingProduct(c, value.ty),
                ty: (-value.ty * d).addingProduct(b, value.tx))
        } else {
            // A singular paint keeps its complete matrix, including translation.
            inverse = value
        }
        return clipToPixel.concatenating(inverse)
    }
}
