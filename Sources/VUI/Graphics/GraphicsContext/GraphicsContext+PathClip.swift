//
//  File: GraphicsContext+PathClip.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

extension GraphicsContext {
    public mutating func clip(to path: Path,
                              style: FillStyle = FillStyle(),
                              options: ClipOptions = ClipOptions()) {
        storage.shared.shape.setPath(path, style: style, shapeDistance: storage.shapeDistance)
        clip(to: path, style: style, options: options, primitiveBounds: nil,
             source: storage.shared.shape.data)
    }

    @discardableResult
    mutating func clip(to path: Path, style: FillStyle,
                       options: ClipOptions, primitiveBounds: CGRect?, opacity: Float = 1,
                       customLineCoverage: Bool = false, solidFillCoverage: Bool = false,
                       rasterReceiver: RenderBackend.StyleRasterReceiver? = nil,
                       source: RBShapeData? = nil) -> Bool {
        let pathBounds = path.boundingBoxOfPath
        if pathBounds.isEmpty && options.contains(.inverse) { return true }

        if recording != nil {
            pushClip(DrawingClip(transform: transform, contents: .path(path, style, options), alpha: opacity), source: source)
            deviceClipBoundingRect = Self.resolvedClipBoundingRect(
                deviceClipBoundingRect, pathBounds: pathBounds.applying(transform), options: options
            )
            return true
        }
        if opacity == 1, lowerRectangularClip(path, options: options) {
            pushClip(DrawingClip(transform: transform, contents: .path(path, style, options)), source: source)
            return true
        }
        var primitive = primitiveBounds.flatMap { _ in
            switch path.storage {
            case .rect where customLineCoverage || solidFillCoverage ||
                (style.isAntialiased && !options.contains(.inverse)) ||
                (!style.isAntialiased && options.contains(.inverse)):
                return FilledPrimitive(path: path, color: Color.white.resolve(in: environment), opacity: opacity)
            case .ellipse where customLineCoverage || solidFillCoverage ||
                (style.isAntialiased && !options.contains(.inverse)):
                return FilledPrimitive(path: path, color: Color.white.resolve(in: environment), opacity: opacity)
            default:
                return nil
            }
        }
        primitive?.isAntialiased = style.isAntialiased
        // Layer opacity scales coverage before its inverse is taken. Inverting
        // the distance first would also dim pixels outside the mask.
        let invertsSolidCoverage = solidFillCoverage && primitive != nil && options.contains(.inverse)
        primitive?.inverted = options.contains(.inverse) && !invertsSolidCoverage
        if customLineCoverage, primitive == nil,
           viewport.origin == .zero, viewport.size == resolution,
           resolution.width <= 32767, resolution.height <= 32767 {
            let pixelTransform = transform.concatenating(viewTransform).concatenating(
                CGAffineTransform(a: resolution.width * 0.5, b: 0,
                                  c: 0, d: -resolution.height * 0.5,
                                  tx: resolution.width * 0.5, ty: resolution.height * 0.5))
            let pixelViewport = CGRect(origin: .zero, size: resolution)
            let mappedBounds = path.boundingRect.applying(pixelTransform)
            let preparedBounds = Self.pathClipBounds(for: path, transform: pixelTransform,
                                                    viewport: pixelViewport)
            let tightBounds = preparedBounds ?? .null
            let determinant = pixelTransform.a * pixelTransform.d -
                pixelTransform.b * pixelTransform.c
            let finiteMap = [pixelTransform.a, pixelTransform.b, pixelTransform.c,
                             pixelTransform.d, pixelTransform.tx, pixelTransform.ty]
                .allSatisfy(\.isFinite) && determinant.isFinite && determinant != 0
            if finiteMap, opacity == 1, options.contains(.inverse), let primitiveBounds {
                let receivingMap = viewTransform.concatenating(CGAffineTransform(
                    a: resolution.width * 0.5, b: 0, c: 0, d: -resolution.height * 0.5,
                    tx: resolution.width * 0.5, ty: resolution.height * 0.5))
                let receivingBounds = primitiveBounds.applying(receivingMap)
                let clipOrigin = SIMD2(Float(mappedBounds.minX), Float(mappedBounds.minY))
                let clipSize = SIMD2(Float(mappedBounds.width), Float(mappedBounds.height))
                let receivingOrigin = SIMD2(Float(receivingBounds.minX), Float(receivingBounds.minY))
                let receivingSize = SIMD2(Float(receivingBounds.width), Float(receivingBounds.height))
                let clipMaximum = clipOrigin + clipSize
                let receivingMaximum = receivingOrigin + receivingSize
                let finiteBounds = [clipOrigin.x, clipOrigin.y, clipMaximum.x, clipMaximum.y,
                                    receivingOrigin.x, receivingOrigin.y,
                                    receivingMaximum.x, receivingMaximum.y].allSatisfy(\.isFinite)
                let intersects = min(clipMaximum.x, receivingMaximum.x) >
                    max(clipOrigin.x, receivingOrigin.x) &&
                    min(clipMaximum.y, receivingMaximum.y) > max(clipOrigin.y, receivingOrigin.y)
                if finiteBounds, clipSize.x > 0, clipSize.y > 0,
                   receivingSize.x > 0, receivingSize.y > 0, !intersects {
                    // A disjoint inverse clip contains the receiving geometry.
                    // Keep its hard/smooth mode, but do not narrow the expanded
                    // receiving mesh or create a sampled mask for this draw.
                    pushClip(DrawingClip(transform: transform,
                        contents: .path(path, style, options)), source: source)
                    return true
                }
            }
            if finiteMap, opacity == 1, preparedBounds != nil, tightBounds.isNull,
               [mappedBounds.minX, mappedBounds.minY,
                mappedBounds.maxX, mappedBounds.maxY].allSatisfy(\.isFinite) {
                // An outside inverse clip retains line mode without a mask input.
                // An ordinary outside clip leaves no receiving draw to resolve.
                if options.contains(.inverse) {
                    pushClip(DrawingClip(transform: transform,
                        contents: .path(path, style, options)), source: source)
                    deviceClipBoundingRect = Self.resolvedClipBoundingRect(
                        deviceClipBoundingRect, pathBounds: pathBounds.applying(transform),
                        options: options)
                }
                return true
            }
            let supportedBounds = style.isAntialiased && finiteMap
            if supportedBounds, !tightBounds.isNull, !tightBounds.isEmpty {
                let clipBounds = options.contains(.inverse) ? pixelViewport : tightBounds
                if let buffer = RBPathAccumulator.buffer(for: path, transform: pixelTransform,
                                                          clip: clipBounds) {
                    guard let mask = RBPathMaskRenderer(context: self).renderCoverage(
                        buffer, style: style, inverse: options.contains(.inverse), opacity: opacity)
                    else {
                        Log.err("GraphicsContext error: unable to render path coverage.")
                        return rejectClip()
                    }
                    return installPathMask(mask, path: path, style: style, options: options, alpha: opacity, source: source)
                }
            }
        }
        if solidFillCoverage, let primitive, let primitiveBounds, let rasterReceiver {
            guard let mask = drawingBackend.receivingPrimitiveClipMask(
                primitive, bounds: primitiveBounds, inverse: invertsSolidCoverage,
                coordinates: drawingCoordinates, receiver: rasterReceiver) else { return rejectClip() }
            return installPathMask(mask, path: path, style: style, options: options, alpha: opacity, source: source)
        }
        let antialiased = primitive == nil && style.isAntialiased && !environment.disableMSAA
        let weightedInverse = primitive == nil && opacity != 1 && options.contains(.inverse)
        let resolution = self.resolution
        let width = Int(resolution.width.rounded())
        let height = Int(resolution.height.rounded())
        let device = self.commandBuffer.device
        if let maskTexture = device.makeTexture(
            descriptor: TextureDescriptor(textureType: .type2D,
                                          pixelFormat: opacity != 1 || solidFillCoverage && primitive != nil ? .r16Float
                                              : antialiased ? .rgba8Unorm : .r8Unorm,
                                          width: width,
                                          height: height,
                                          usage: [.renderTarget, .sampled])) {
            // Geometry uses the drawing viewport's clip space. Only the
            // attachment and the scissor are expressed in target pixels.
            let targetBounds = CGRect(x: 0, y: 0, width: width, height: height)
            if let renderPass = self.beginRenderPass(viewport: viewport,
                                                     renderTarget: maskTexture,
                                                     loadAction: .clear,
                                                     clearColor: invertsSolidCoverage || weightedInverse ? .white : .clear,
                                                     useStencil: true,
                                                     useMSAA: antialiased) {
                // An empty normal clip consumes the cleared mask without a draw.
                if solidFillCoverage, let primitiveBounds {
                    let pixels = CGAffineTransform(translationX: contentOffset.x, y: contentOffset.y)
                        .concatenating(CGAffineTransform(scaleX: contentScaleFactor, y: contentScaleFactor))
                        .concatenating(CGAffineTransform(translationX: self.viewport.minX, y: self.viewport.minY))
                    let bounds = primitiveBounds.applying(pixels).integral
                        .intersectionBounds(viewport).intersectionBounds(targetBounds)
                    if !bounds.isNull, !bounds.isEmpty {
                        renderPass.encoder.setScissorRect(ScissorRect(x: Int(bounds.minX), y: Int(bounds.minY),
                            width: Int(bounds.width), height: Int(bounds.height)))
                    }
                }
                var didDrawMask = pathBounds.isEmpty
                if !didDrawMask, let primitive, let primitiveBounds {
                    didDrawMask = encodePrimitive(renderPass: renderPass, primitive: primitive,
                        transform: transform,
                        blendState: invertsSolidCoverage ? Self._maskIntersectionBlendState(inverse: true) : .opaque,
                        clipBounds: primitiveBounds, mayDiscardAlpha: false,
                        requiresClipCoverage: true).succeeded
                }
                if !didDrawMask {
                    let geometry = pathGeometryScratch.makeGeometry(
                        path: path, transform: transform.concatenating(viewTransform),
                        viewport: self.viewport)
                    // An empty tessellation leaves stencil at zero. The same
                    // stencil test below handles both normal and inverse clips.
                    if !geometry.triangleIndices.isEmpty,
                       !drawingBackend.encodeStencilPathFillCommand(renderPass: renderPass, geometry: geometry) {
                        renderPass.end()
                        return rejectClip()
                    }
                    // A reduced Layer clip retains its opacity on the path
                    // command. Preserve that Half weight before later filters
                    // can amplify alpha or consume premultiplied RGB.
                    let weight = Float(Float16(opacity))
                    let color: Float4 = (weight, weight, weight, weight)
                    let makeVertex = { (x: Float, y: Float) in
                        _Vertex(position: (x, y),
                                texcoord: (0, 0),
                                color: color)
                    }
                    let vertices: [_Vertex] = [
                        makeVertex(-1, -1), makeVertex(-1, 1), makeVertex(1, -1),
                        makeVertex(1, -1), makeVertex(-1, 1), makeVertex(1, 1)
                    ]

                    let stencil: _Stencil
                    if options.contains(.inverse) && !weightedInverse {
                        stencil = style.isEOFilled ? .testOdd : .testZero
                    } else {
                        stencil = style.isEOFilled ? .testEven : .testNonZero
                    }
                    didDrawMask = self.encodeDrawCommand(renderPass: renderPass,
                                           shader: .vertexColor,
                                           stencil: stencil,
                                           vertices: vertices,
                                           texture: nil,
                                           blendState: weightedInverse
                                               ? Self._maskIntersectionBlendState(inverse: true)
                                               : .premultipliedAlphaBlend)
                }
                renderPass.end()
                if didDrawMask {
                    return installPathMask(maskTexture, path: path, style: style, options: options, alpha: opacity, source: source)
                }
            } else {
                Log.error("GraphicsContext.makeEncoder failed.")
            }
        } else {
            Log.err("GraphicsContext error: makeTexture failed.")
        }
        return rejectClip()
    }

    private mutating func installPathMask(_ mask: Texture, path: Path,
                                         style: FillStyle, options: ClipOptions, alpha: Float,
                                         source: RBShapeData?) -> Bool {
        if self.maskTexture === self.deviceResources.defaultMaskTexture {
            setMaskPreservingClipBounds(mask)
        } else if let resolved = self._resolveR8MaskTexture(self.maskTexture, mask) {
            setMaskPreservingClipBounds(resolved)
        } else {
            Log.err("GraphicsContext error: unable to combine path masks.")
            return rejectClip()
        }
        if !options.contains(.inverse),
           RBDisplayList.Style.isFiniteInvertible(transform),
           RBDisplayList.Style.isFiniteInvertible(viewTransform) {
            let bounds = path.boundingBoxOfPath.applying(transform.concatenating(viewTransform))
            if !bounds.isNull,
               [bounds.minX, bounds.minY, bounds.maxX, bounds.maxY].allSatisfy(\.isFinite) {
                // Include a texel for raster and mask-sampling coverage.
                let coverage = bounds.insetBy(dx: -2 / resolution.width, dy: -2 / resolution.height)
                let previousCoverage = storage.state.pointee.maskCoverageRect
                storage.state.pointee.maskCoverageRect = previousCoverage.map {
                    $0.intersectionBounds(coverage)
                } ?? coverage
            }
        }
        self.deviceClipBoundingRect = Self.resolvedClipBoundingRect(
            self.deviceClipBoundingRect, pathBounds: path.boundingBoxOfPath.applying(transform),
            options: options)
        pushClip(DrawingClip(transform: transform, contents: .path(path, style, options), alpha: alpha), source: source)
        return true
    }

    mutating func lowerRectangularClip(_ path: Path, options: ClipOptions,
                                       roundingOutward: Bool = false) -> Bool {
        guard options.isEmpty, case let .rect(rect) = path.storage,
              !rect.isEmpty, !rect.isNull, !rect.isInfinite,
              storage.state.pointee.maskTexture == nil,
              viewport.origin.x == viewport.origin.x.rounded(),
              viewport.origin.y == viewport.origin.y.rounded(),
              CGRect(origin: .zero, size: resolution).contains(viewport),
              RBDisplayList.Style.isFiniteInvertible(transform),
              transform.b == 0, transform.c == 0 else { return false }
        let scale = viewport.size / contentScaleFactor
        let clipSpace = CGAffineTransform(scaleX: 2, y: -2)
            .concatenating(CGAffineTransform(translationX: -1, y: 1))
        let expectedView = CGAffineTransform(translationX: contentOffset.x, y: contentOffset.y)
            .concatenating(CGAffineTransform(scaleX: 1 / scale.width, y: 1 / scale.height))
            .concatenating(clipSpace)
        guard viewTransform == expectedView else { return false }
        let pixels = transform
            .concatenating(CGAffineTransform(translationX: contentOffset.x, y: contentOffset.y))
            .concatenating(CGAffineTransform(scaleX: contentScaleFactor, y: contentScaleFactor))
        var bounds = rect.applying(pixels)
        guard [bounds.minX, bounds.minY, bounds.maxX, bounds.maxY].allSatisfy(\.isFinite) else { return false }
        if roundingOutward { bounds = bounds.integral }
        guard [bounds.minX, bounds.minY, bounds.maxX, bounds.maxY].allSatisfy({
            $0.isFinite && $0 == $0.rounded()
        }), CGRect(origin: .zero, size: viewport.size).contains(bounds) else { return false }
        if !roundingOutward {
            // The stencil path uploads float clip-space vertices. Keep the mask
            // path if that conversion can move an edge near another pixel center.
            let matrix = transform.concatenating(viewTransform)
            let first = CGPoint(x: rect.minX, y: rect.minY).applying(matrix)
            let last = CGPoint(x: rect.maxX, y: rect.maxY).applying(matrix)
            let x1 = (CGFloat(Float(first.x)) + 1) * viewport.width * 0.5
            let x2 = (CGFloat(Float(last.x)) + 1) * viewport.width * 0.5
            let y1 = (1 - CGFloat(Float(first.y))) * viewport.height * 0.5
            let y2 = (1 - CGFloat(Float(last.y))) * viewport.height * 0.5
            guard [abs(min(x1, x2) - bounds.minX), abs(max(x1, x2) - bounds.maxX),
                   abs(min(y1, y2) - bounds.minY), abs(max(y1, y2) - bounds.maxY)].allSatisfy({
                $0.isFinite && $0 < 0.25
            }) else { return false }
        }
        bounds = bounds.offsetBy(dx: viewport.minX, dy: viewport.minY)
        let current = storage.state.pointee.clipScissorRect ?? viewport
        copyOnWrite()
        storage.state.pointee.clipScissorRect = current.intersectionBounds(bounds)
        deviceClipBoundingRect = Self.resolvedClipBoundingRect(
            deviceClipBoundingRect, pathBounds: rect.applying(transform), options: options)
        return true
    }

    func clippedSourceScissor(_ scissor: ScissorRect) -> ScissorRect {
        guard let clip = storage.state.pointee.clipScissorRect else { return scissor }
        let bounds = clip.intersectionBounds(CGRect(x: scissor.x, y: scissor.y,
                                              width: scissor.width, height: scissor.height))
        guard !bounds.isNull, !bounds.isEmpty else { return ScissorRect(x: 0, y: 0, width: 0, height: 0) }
        return ScissorRect(x: Int(bounds.minX), y: Int(bounds.minY),
                           width: Int(bounds.width), height: Int(bounds.height))
    }

    static func resolvedClipBoundingRect(
        _ current: CGRect,
        pathBounds: CGRect,
        options: ClipOptions
    ) -> CGRect {
        if options.contains(.inverse) { return current }
        let bounds = current.intersectionBounds(pathBounds)
        return bounds.isEmpty ? .null : bounds
    }

    static func pathClipBounds(for path: Path, transform: CGAffineTransform,
                               viewport: CGRect) -> CGRect? {
        let mapped = path.boundingRect.applying(transform)
        if mapped.isNull || mapped.isEmpty { return .null }
        let origin = SIMD2(Float(mapped.minX), Float(mapped.minY))
        let size = SIMD2(Float(mapped.width), Float(mapped.height))
        let maximum = origin + size
        guard [origin.x, origin.y, size.x, size.y, maximum.x, maximum.y]
            .allSatisfy(\.isFinite) else { return nil }
        // Narrow origin and extent independently, then round their Float sum.
        // Materializing a transformed path instead changes the cached bounds.
        let minimum = SIMD2(origin.x.rounded(.down), origin.y.rounded(.down))
        let rounded = CGRect(x: CGFloat(minimum.x), y: CGFloat(minimum.y),
            width: CGFloat(maximum.x.rounded(.up) - minimum.x),
            height: CGFloat(maximum.y.rounded(.up) - minimum.y))
        return rounded.intersectionBounds(viewport)
    }
}
