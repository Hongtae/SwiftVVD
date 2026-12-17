//
//  File: GraphicsContext+ImagePrimitive.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

extension GraphicsContext {
    func prepareImage(_ image: ImageDrawing, rect: CGRect,
                      paint: RBFill.Image? = nil) -> RBTexture? {
        let paint = paint ?? RBFill.Image(image: image.image,
            transform: RBFill.Image.imageTransform(image.image, in: rect),
            tint: SIMD4(repeating: 1), usesImageAlpha: false)
        let pixels = CGAffineTransform(translationX: contentOffset.x, y: contentOffset.y)
            .concatenating(CGAffineTransform(scaleX: contentScaleFactor, y: contentScaleFactor))
            .concatenating(CGAffineTransform(translationX: viewport.minX, y: viewport.minY))
        return drawingBackend.prepareImageTexture(paint,
            receiving: RBAffineTransform(transform.concatenating(pixels)),
            workingColor: RBDrawingStateGetDefaultColorSpace(storage.state))
    }

    // Image coordinates and rectangle distance have independent interpolants.
    // Clip composition also needs coverage outside the image's original frame.
    func encodeImagePrimitive(renderPass: RenderCommandPass,
                              image: ImageDrawing,
                              source: RBTexture,
                              rect: CGRect,
                              style: FillStyle,
                              color: BackendColor,
                              clipOpacity: Float? = nil,
                              inverse: Bool = false,
                              hasNonrectangularClip: Bool = false,
                              usesImageAlpha: Bool? = nil,
                              compositing: BlendMode? = nil) -> RenderBackend.PaintResult {
        guard var primitive = FilledPrimitive(
            path: Path(rect), color: .init(red: 1, green: 1, blue: 1))
        else { return .failed }
        // Image geometry retains the authored dimensions, including their signs.
        primitive.rect = rect
        primitive.isAntialiased = style.isAntialiased
        let pixels = CGAffineTransform(
            translationX: contentOffset.x, y: contentOffset.y)
            .concatenating(CGAffineTransform(
                scaleX: contentScaleFactor, y: contentScaleFactor))
            .concatenating(CGAffineTransform(
                translationX: viewport.minX, y: viewport.minY))
        let pixelTransform = transform.concatenating(pixels)
        var clip = deviceClipBoundingRect.applying(pixels).intersectionBounds(viewport)
        if clipOpacity != nil && !inverse {
            clip = clip.intersectionBounds(rect.applying(pixelTransform).integral)
        }
        if clipOpacity != nil {
            // Coverage geometry uses the same integer domain as its scissor.
            clip = clip.integral
        }
        guard !clip.isEmpty else { return .empty }
        guard let lowering = primitive.lowering(
            pixelTransform: pixelTransform,
            clipBounds: clip,
            mayDiscardAlpha: clipOpacity == nil,
            requiresClipCoverage: clipOpacity != nil)
        else { return .failed }
        guard !lowering.drawBounds.isEmpty else { return .empty }
        let matrix = transform.concatenating(viewTransform)
        let frame = lowering.frame
        let origin: Float2
        if frame.size.width < 0 || frame.size.height < 0 {
            // A reversed strip starts at the authored origin. Round that
            // endpoint in the framebuffer before converting to clip space.
            let clipToPixel = RBAffineTransform.clipToPixels(in: viewport)
            let pixels = transform.concatenating(viewTransform.concatenating(clipToPixel))
            let x = Float(pixels.tx.addingProduct(pixels.a, frame.origin.x)
                .addingProduct(pixels.c, frame.origin.y)) - Float(viewport.minX)
            let y = Float(pixels.ty.addingProduct(pixels.b, frame.origin.x)
                .addingProduct(pixels.d, frame.origin.y)) - Float(viewport.minY)
            origin = (Float(-1).addingProduct(x, Float(2 / viewport.width)),
                      Float(1).addingProduct(y, Float(-2 / viewport.height)))
        } else {
            origin = Vector2(frame.origin.x, frame.origin.y).applying(matrix).float2
        }
        let axisX = SIMD2(Float(frame.size.width * matrix.a), Float(frame.size.width * matrix.b))
        let axisY = SIMD2(Float(frame.size.height * matrix.c), Float(frame.size.height * matrix.d))
        let imageMatrix = drawingCoordinates.imagePaintTransform(RBFill.Image.imageTransform(image.image, in: rect))
        let unitWidth = lowering.expandedWidth * lowering.reciprocalHeight
        func vertex(_ x: Float, _ y: Float) -> _Vertex {
            let px = origin.0.addingProduct(y, axisY.x).addingProduct(x, axisX.x)
            let py = origin.1.addingProduct(y, axisY.y).addingProduct(x, axisX.y)
            let u = Float(imageMatrix.tx)
                .addingProduct(py, Float(imageMatrix.c))
                .addingProduct(px, Float(imageMatrix.a))
            let v = Float(imageMatrix.ty)
                .addingProduct(py, Float(imageMatrix.d))
                .addingProduct(px, Float(imageMatrix.b))
            return _Vertex(position: (px, py),
                           texcoord: ((x - 0.5) * unitWidth, y - 0.5),
                           color: (u, v, 0, 0))
        }
        let authored = [vertex(1, 0), vertex(0, 0), vertex(1, 1), vertex(0, 1)]
        let softwareCompositing = compositing != nil && compositing != .normal
        let quadraticSampling: Bool
        if image.image.interpolation == .high, image.image.resizingInfo == nil,
           case let .texture(resource) = image.image.contents, resource.sourceKind != .bitmap,
           source.gpuTexture?.pixelFormat == .bgra8Unorm || source.gpuTexture?.pixelFormat == .rgba8Unorm {
            let mapping = RBFill.Image.imageTransform(image.image, in: rect).concatenating(pixelTransform)
            let size = image.image.unrotatedPixelSize
            let aligned = mapping.a == size.width && mapping.d == size.height &&
                mapping.b == 0 && mapping.c == 0 &&
                mapping.tx == mapping.tx.rounded() && mapping.ty == mapping.ty.rounded()
            quadraticSampling = !aligned
        } else {
            quadraticSampling = false
        }
        let shader: _Shader
        if quadraticSampling {
            shader = softwareCompositing ? .imagePrimitiveBlendQuadratic : .imagePrimitiveQuadratic
        } else {
            shader = softwareCompositing ? .imagePrimitiveBlend : .imagePrimitive
        }
        var mapping = ImageTextureMapping(image: image, frame: rect)
        if let usesImageAlpha { mapping.usesImageAlpha = usesImageAlpha ? 1 : 0 }
        let hasCenter = mapping.firstCaps.x < mapping.lastCaps.x && mapping.firstCaps.y < mapping.lastCaps.y
        // When a tilted tiled image meets an existing coverage mask, its
        // paint plane supplies the sample coordinate independently of the
        // expanded mesh used to combine the coverages.
        let isAxisAligned = (imageMatrix.b == 0 && imageMatrix.c == 0) ||
            (imageMatrix.a == 0 && imageMatrix.d == 0)
        let evaluatesPaintPlane = clipOpacity != nil && !inverse && mapping.mode == 1 &&
            hasNonrectangularClip &&
            image.image.interpolation == .low && !isAxisAligned &&
            RBDisplayList.Style.isFiniteInvertible(imageMatrix)
        var vertices = authored
        var rasterViewport: CGRect?
        let paintOrigin = CGPoint(x: clip.midX, y: clip.midY)
        var rasterPaintPlanes: [RBPrimitiveRaster.ImagePaintPlane]?
        // Clip forward masks before snapping coverage endpoints, including
        // stretches whose paint is remapped later. Tiles also need a plane
        // for each triangle to preserve the repeat boundary in either polarity.
        if mapping.mode == 1 || !inverse,
           image.image.interpolation == .low, !evaluatesPaintPlane,
           let expanded = RBPrimitiveRaster.guardViewport(for: authored, in: viewport,
                                                          onlyWithinGuardBand: clipOpacity == nil) {
            let guardedTile = clipOpacity != nil && mapping.mode == 1
            let polygons = clipOpacity != nil
                ? RBPrimitiveRaster.guardClippedImageTile(authored, viewport: viewport, rasterViewport: expanded)
                : RBPrimitiveRaster.guardClippedPolygons(authored, triangles: [[0, 1, 2], [2, 1, 3]],
                    viewport: viewport, rasterViewport: expanded)
            vertices = RBPrimitiveRaster.triangleStrip(for: polygons)
            if vertices.isEmpty { return .empty }
            rasterViewport = expanded
            if guardedTile {
                rasterPaintPlanes = RBPrimitiveRaster.imagePaintPlanes(
                    for: vertices, in: expanded, origin: paintOrigin)
            }
        } else if clipOpacity == nil, image.image.interpolation == .low,
                  authored.allSatisfy({ abs($0.position.0) <= 1 && abs($0.position.1) <= 1 }),
                  let raster = RBPrimitiveRaster.hardRectangleViewport(bounds: viewport, in: viewport) {
            // Snap the position before either backend interpolates the
            // authored distance and paint coordinates.
            vertices = authored.map { vertex in
                var vertex = vertex
                vertex.position = RBPrimitiveRaster.position(vertex.position, viewport: viewport,
                                                              rasterViewport: raster)
                return vertex
            }
            if raster != viewport { rasterViewport = raster }
            // An interior stretch can land exactly between two filter weights.
            // Evaluate its paint on the snapped triangle before applying the
            // caps. A collapsed center requires the original triangle's
            // fixed-point coordinates at the discontinuity.
            if mapping.mode == 0, hasCenter, !softwareCompositing {
                rasterPaintPlanes = RBPrimitiveRaster.imagePaintPlanes(
                    for: vertices, in: raster, origin: paintOrigin)
            }
        }

        let hasUniformScale = abs(pixelTransform.a) + abs(pixelTransform.b) ==
            abs(pixelTransform.c) + abs(pixelTransform.d)
        // Filter color texels in the decoded domain. The transfer into
        // the destination color space occurs after interpolation.
        let linearSRGB8 = RenderBackend.usesSRGB8LinearFiltering(
            source.gpuTexture, interpolation: image.image.interpolation)
        let linearRGBA8 = RenderBackend.usesRGBA8LinearFiltering(
            source.gpuTexture, interpolation: image.image.interpolation)
        var tilePlanes: [RBPrimitiveRaster.ImageTilePlane]?
        let collapsedStretch = mapping.mode == 0 && !hasCenter
        if clipOpacity == nil, mapping.mode == 1 || mapping.mode == 2 || collapsedStretch,
           image.image.interpolation == .low,
           isAxisAligned, !softwareCompositing {
            if mapping.mode == 2, vertices.count != 4, linearRGBA8 {
                // Clipped strips preserve the original mesh. Evaluate each
                // visible triangle before wrapping the paint coordinates.
                rasterPaintPlanes = RBPrimitiveRaster.imagePaintPlanes(
                    for: vertices, in: rasterViewport ?? viewport, origin: paintOrigin)
            } else if mapping.mode == 1, hasUniformScale, image.image.scale == 1 {
                rasterPaintPlanes = RBPrimitiveRaster.imagePaintPlanes(
                    for: vertices, in: rasterViewport ?? viewport, origin: paintOrigin)
            } else if linearRGBA8, authored.allSatisfy({ abs($0.position.0) <= 1 && abs($0.position.1) <= 1 }) {
                // At a cap or repeat boundary, the last bit can select a
                // different texel. Use the original strip and its snapped area.
                tilePlanes = RBPrimitiveRaster.imageTilePlanes(for: vertices, in: rasterViewport ?? viewport)
            }
        }
        let prepared = source
        guard prepared.gpuTexture != nil || deviceResources.device.features.contains(.nullResourceBindings),
              let sourceColorSpace = prepared.colorSpace,
              let transferBindings = quadraticSampling ? deviceResources.imageTransferBindings
                                                       : deviceResources.colorTransportBindings,
              let state = drawingBackend.pipeline(for: renderPass,
                                                  shader: shader,
                                                  blendState: compositing == .normal ? .premultipliedAlphaBlend : .opaque),
              let depth = drawingBackend.depthStencilState(.ignore),
              let buffer = makeBuffer(vertices)
        else { return .failed }
        let encoder = renderPass.encoder
        encoder.setRenderPipelineState(state)
        encoder.setDepthStencilState(depth)
        let bindings = softwareCompositing ? bindingSet2 : bindingSet1
        bindings.setSamplerState(
            image.image.interpolation == .none
            ? deviceResources.nearestSampler : deviceResources.defaultSampler,
            binding: 0)
        defer {
            bindings.setSamplerState(deviceResources.defaultSampler, binding: 0)
        }
        bindings.setTexture(prepared.gpuTexture, binding: 0)
        if softwareCompositing { bindings.setTexture(backdrop, binding: 1) }
        encoder.setResource(bindings, index: 0)
        encoder.setResource(transferBindings, index: 1)
        var viewportToClip = SIMD4<Float>.zero
        if rasterPaintPlanes != nil {
            // A local origin keeps the paint evaluation precise around tile boundaries.
            viewportToClip = SIMD4(1, 1, -Float(paintOrigin.x), -Float(paintOrigin.y))
        } else if evaluatesPaintPlane {
            mapping.orientationX = SIMD2(Float(imageMatrix.a), Float(imageMatrix.b))
            mapping.orientationY = SIMD2(Float(imageMatrix.c), Float(imageMatrix.d))
            mapping.orientationOffset = SIMD2(Float(imageMatrix.tx), Float(imageMatrix.ty))
            let scaleX = 2 / viewport.width
            let scaleY = -2 / viewport.height
            viewportToClip = SIMD4(Float(scaleX), Float(scaleY),
                                   Float(-1 - viewport.minX * scaleX),
                                   Float(1 - viewport.minY * scaleY))
        }
        var tint = clipOpacity.map { BackendColor($0, $0, $0, $0) } ?? color
        if compositing != nil {
            let alpha = Float16(opacity)
            tint = BackendColor(Float(Float16(tint.r) * alpha), Float(Float16(tint.g) * alpha),
                                Float(Float16(tint.b) * alpha), Float(Float16(tint.a) * alpha))
        }
        let conversion: UInt32 = sourceColorSpace == renderTargets.colorSpace ? 0
            : (8 | (renderTargets.colorSpace == .linearSRGB ? 16 : 0))
        let tileFlags: UInt32 = tilePlanes.map { (1 << 17) | ($0[0].transposed ? 1 << 18 : 0) } ?? 0
        // At a shared corner the two lanes of the distance derivative can
        // coincide. Evaluate both edge distances from the same snapped
        // strip before taking the maximum. Plain images do not use caps.
        var coverageFlags: UInt32 = 0
        if mapping.mode == 3, lowering.kind == 2, style.isAntialiased,
           image.image.interpolation == .low, !softwareCompositing,
           let plane = RBPrimitiveRaster.coverageTilePlane(for: vertices, in: rasterViewport ?? viewport) {
            mapping.firstCaps = unsafeBitCast(plane.origin, to: SIMD2<Float>.self)
            mapping.lastCaps = unsafeBitCast(plane.step, to: SIMD2<Float>.self)
            mapping.trailingOffset = unsafeBitCast(plane.exponent, to: SIMD2<Float>.self)
            coverageFlags = (1 << 19) | (plane.transposed ? 1 << 20 : 0)
        }
        let flags: UInt32 = tileFlags | coverageFlags | (style.isAntialiased ? 1 : 0)
            | (clipOpacity != nil ? 2 : 0) | (inverse ? 4 : 0)
            | conversion
            | (linearSRGB8 ? 32 : 0) | (linearRGBA8 ? 128 : 0)
            | (compositing.map { UInt32($0.rawValue) << 8 } ?? 0)
            | (evaluatesPaintPlane || rasterPaintPlanes != nil ? 1 << 16 : 0)
        let constants = (tint.float4, lowering.edges.x, lowering.edges.y,
                         lowering.kind, flags)
        if clipOpacity != nil {
            let minX = floor(clip.minX)
            let minY = floor(clip.minY)
            encoder.setScissorRect(ScissorRect(
                x: Int(minX), y: Int(minY),
                width: Int(ceil(clip.maxX) - minX),
                height: Int(ceil(clip.maxY) - minY)))
        }
        withUnsafeBytes(of: constants) {
            encoder.pushConstant(stages: .fragment, offset: 80, data: $0)
        }
        withUnsafeBytes(of: viewportToClip) {
            encoder.pushConstant(stages: .fragment, offset: 112, data: $0)
        }
        encoder.setCullMode(.none)
        encoder.setVertexBuffer(buffer.buffer, offset: buffer.offset, index: 0)
        if let rasterViewport {
            RBPrimitiveRaster.setViewport(rasterViewport, on: encoder)
        }
        if let tilePlanes {
            // Orientation is already in the vertex UVs. The unused affine
            // slots carry the signed fixed-point plane.
            let shared = tilePlanes[0] == tilePlanes[1]
            for (first, plane) in tilePlanes.prefix(shared ? 1 : 2).enumerated() {
                mapping.orientationX = unsafeBitCast(plane.origin, to: SIMD2<Float>.self)
                mapping.orientationY = unsafeBitCast(plane.step, to: SIMD2<Float>.self)
                mapping.orientationOffset = unsafeBitCast(plane.exponent, to: SIMD2<Float>.self)
                withUnsafeBytes(of: mapping) {
                    encoder.pushConstant(stages: .fragment, offset: 0, data: $0)
                }
                encoder.draw(vertexStart: first, vertexCount: shared ? 4 : 3,
                             instanceCount: 1, baseInstance: 0)
            }
        } else if let rasterPaintPlanes {
            // Coverage still interpolates over the original vertices. A
            // four-vertex strip can keep one draw if both paint planes agree.
            let first = rasterPaintPlanes.first
            let last = rasterPaintPlanes.last
            let sharedPlane = vertices.count == 4 && rasterPaintPlanes.count == 2
                && first?.xSlope == last?.xSlope && first?.ySlope == last?.ySlope
                && first?.offset == last?.offset
            for plane in rasterPaintPlanes.prefix(sharedPlane ? 1 : rasterPaintPlanes.count) {
                mapping.orientationX = plane.xSlope
                mapping.orientationY = plane.ySlope
                mapping.orientationOffset = plane.offset
                withUnsafeBytes(of: mapping) {
                    encoder.pushConstant(stages: .fragment, offset: 0, data: $0)
                }
                encoder.draw(vertexStart: plane.firstVertex, vertexCount: sharedPlane ? 4 : 3,
                             instanceCount: 1, baseInstance: 0)
            }
        } else {
            withUnsafeBytes(of: mapping) {
                encoder.pushConstant(stages: .fragment, offset: 0, data: $0)
            }
            encoder.draw(vertexStart: 0, vertexCount: vertices.count, instanceCount: 1, baseInstance: 0)
        }
        if rasterViewport != nil { RBPrimitiveRaster.setViewport(viewport, on: encoder) }
        return .encoded
    }

    func canCompositeImagePrimitive(blendMode: BlendMode) -> Bool {
        if drawingBackend.discardsColor {
            return [.plusDarker, .plusLighter].contains(blendMode)
        }
        return [.colorDodge, .colorBurn, .softLight, .saturation, .sourceAtop,
                .destinationOver, .plusDarker].contains(blendMode)
    }

    func drawCompositedImage(_ image: ImageDrawing, rect: CGRect,
                             style: FillStyle, paint: RBFill.Image?) -> RenderBackend.PaintResult {
        guard recording == nil, storage.state.pointee.style == nil,
              (blendMode == .normal && !drawingBackend.discardsColor)
                || canCompositeImagePrimitive(blendMode: blendMode),
              maskTexture === deviceResources.defaultMaskTexture,
              storage.state.pointee.clipScissorRect == nil, recordedClips.isEmpty,
              (colorFormat == .rgba8Unorm || drawingBackend.discardsColor),
              RBDrawingStateGetDefaultColorSpace(storage.state) == .sRGB,
              (0...1).contains(opacity), rect.width > 0, rect.height > 0,
              case .texture = image.image.contents
        else { return .unsupported }
        guard let source = prepareImage(image, rect: rect, paint: paint) else { return .failed }
        guard let pass = blendMode == .normal
            ? beginRenderPassBackdropTarget()
            : drawingBackend.beginBackdropComposition(viewport: viewport, copiesBackdrop: true)
        else { return .failed }
        defer { pass.end() }
        let result = encodeImagePrimitive(renderPass: pass, image: image, source: source,
                rect: rect, style: style, color: paint.map {
                    let tint = $0.prepareTint(in: renderTargets.colorSpace)
                    return BackendColor(tint.x, tint.y, tint.z, tint.w)
                } ?? image.premultipliedTintColor(in: environment, colorSpace: renderTargets.colorSpace),
                usesImageAlpha: paint?.usesImageAlpha, compositing: blendMode)
        guard result == .encoded else { return result }
        if blendMode != .normal { renderTargets.switchCompositedToBackdrop() }
        return .encoded
    }
}
