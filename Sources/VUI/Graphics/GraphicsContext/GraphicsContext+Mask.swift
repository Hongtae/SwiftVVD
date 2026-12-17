//
//  File: GraphicsContext+Mask.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

extension RBLayerExecutionContents {
    var isEmptyAlphaMask: Bool {
        if !hasCompositableContent { return true }
        guard rootLayer?.firstFilter == nil, let item = singleItem else { return false }
        if item.style == nil, (0...27).contains(item.blendMode.rawValue),
           item.blendMode.blendingIntoZero == .clear { return true }
        guard let shadow = item.style as? RBDisplayList.ShadowStyle,
              shadow.next == nil,
              shadow.options.contains(.shadowOnly),
              shadow.options.subtracting([.shadowOnly, .shadowAbove, .disablesGroup, .invertsAlpha]).isEmpty,
              (0...27).contains(shadow.blendMode.rawValue)
        else { return false }
        // A mask begins with transparent pixels. An isolated shadow that
        // requires destination alpha contributes no coverage to that mask.
        return shadow.blendMode.blendingIntoZero == .clear
    }
}

extension GraphicsContext {
    public struct ClipOptions: OptionSet, Sendable {
        public let rawValue: UInt32
        public init(rawValue: UInt32) { self.rawValue = rawValue }

        public static var inverse: ClipOptions { .init(rawValue: 1) }
    }

    public mutating func clip(to path: Path,
                              style: FillStyle = FillStyle(),
                              options: ClipOptions = ClipOptions()) {
        storage.shared.shape.setPath(path, style: style, shapeDistance: storage.shapeDistance)
        clip(to: path, style: style, options: options, primitiveBounds: nil,
             source: storage.shared.shape.data)
    }

    @discardableResult
    private mutating func rejectClip() -> Bool {
        // A failed mask has no trustworthy coverage, even for an inverse clip.
        pushClip(DrawingClip(transform: .identity, contents: .path(Path(), FillStyle(), [])))
        deviceClipBoundingRect = .null
        storage.state.pointee.clipScissorRect = .zero
        storage.state.pointee.maskCoverageRect = .null
        contentBoundsState.hasFailedPaint = true
        drawingBackend.renderFrame.invalidateResults()
        return false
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
        let previousCoverage = storage.state.pointee.maskCoverageRect
        let previousScissor = storage.state.pointee.clipScissorRect
        if self.maskTexture === self.deviceResources.defaultMaskTexture {
            self.maskTexture = mask
        } else if let resolved = self._resolveR8MaskTexture(self.maskTexture, mask) {
            self.maskTexture = resolved
        } else {
            Log.err("GraphicsContext error: unable to combine path masks.")
            return rejectClip()
        }
        storage.state.pointee.maskCoverageRect = previousCoverage
        storage.state.pointee.clipScissorRect = previousScissor
        if !options.contains(.inverse),
           RBDisplayList.Style.isFiniteInvertible(transform),
           RBDisplayList.Style.isFiniteInvertible(viewTransform) {
            let bounds = path.boundingBoxOfPath.applying(transform.concatenating(viewTransform))
            if !bounds.isNull,
               [bounds.minX, bounds.minY, bounds.maxX, bounds.maxY].allSatisfy(\.isFinite) {
                // Include a texel for raster and mask-sampling coverage.
                let coverage = bounds.insetBy(dx: -2 / resolution.width, dy: -2 / resolution.height)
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

    private mutating func lowerRectangularClip(_ path: Path, options: ClipOptions,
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

    static func resolvedLayerClipBoundingRect(
        _ current: CGRect,
        layerBounds: CGRect,
        opacity: Double,
        options: ClipOptions
    ) -> CGRect {
        if options.contains(.inverse) { return current }
        if opacity <= 0 || layerBounds.isNull { return .null }
        return current.intersectionBounds(layerBounds)
    }

    public mutating func clipToLayer(opacity: Double = 1,
                                     options: ClipOptions = ClipOptions(),
                                     content: (inout GraphicsContext) throws -> Void) rethrows {
        copyOnWrite()
        let source = recordingLayerContext()
        var layer = source
        // The scope retains its original mask independently of callback value
        // replacement and finalizes submitted commands on either return path.
        defer {
            layer = source
            clip(toLayer: source.finishRecordingLayer(), opacity: opacity, options: options, rasterizeMask: false)
        }
        try content(&layer)
    }

    @discardableResult
    mutating func clip(toLayer contents: any RBLayerExecutionContents,
                       opacity: Double, options: ClipOptions,
                       receivingBounds: CGRect? = nil,
                       effect: RBDisplayList.Layer.Effect = .init(), rasterizeMask: Bool = true,
                       hasNonrectangularPaintClip: Bool = false) -> Bool {
        let contents: any RBLayerExecutionContents = {
            let builder = storage.destinationList.builder
            guard recording == nil, let source = contents.rootLayer,
                  contents.profile.rawValue == 0,
                  source.linkedItems.contains(where: { item in
                      guard let style = item.style as? RBDisplayList.ColorMatrixStyle else { return false }
                      return builder.canLowerColorMatrix(item, style: style)
                  }) else { return contents }
            return RBLayerExecutionView(layer: source.copy(using: builder), profile: builder.profile)
        }()
        if options == .inverse, contents.isEmptyAlphaMask {
            // Retain a recorded primitive with transparent paint. Receiving
            // preparation owns its conversion and subsequent clip elision.
            guard recording != nil, contents.rootLayer?.firstFilter == nil,
                  let item = contents.singleItem,
                  item is RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Color> ||
                    item is RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Gradient> ||
                    item is RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Image>,
                  item.style == nil, item.clip == nil, item.blendMode == .normal
            else { return true }
        }
        let layerBounds = contents.clipBounds.cgRect
        let bounds = contents.hasCompositableContent ? (effect.projection.map {
            Self.projectiveBounds(layerBounds, applying: $0.value.projectionTransform) ?? .infinite
        } ?? layerBounds) : .null
        if recording != nil {
            // Child commands already carry the inherited transform. Replay adds
            // only the receiving transform, including when the closure reset it.
            pushClip(DrawingClip(transform: .identity, contents: .layer(contents, opacity, options), effect: effect))
            deviceClipBoundingRect = Self.resolvedLayerClipBoundingRect(
                deviceClipBoundingRect, layerBounds: bounds,
                opacity: opacity, options: options
            )
            return true
        }
        let preparesFilteredMask: Bool = {
            guard let source = contents.rootLayer else { return false }
            if source.canPrepareImageGaussianMaskGroup { return true }
            let input = source.singleItem
            if let input = input as? RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Color> {
                if let style = input.style as? RBDisplayList.FilterStyle<RBFilter.GaussianBlur> {
                    return style.canPreparePrimitiveLayerFilter || style.canPreparePrimitiveColor(input)
                }
                return source.firstFilter is RBDisplayList.GenericFilter<RBFilter.GaussianBlur>
            }
            if input is RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Image> ||
                input is RBDisplayList.GenericItem1<RBCoverage.Path, RBFill.Image> {
                if let style = input?.style as? RBDisplayList.FilterStyle<RBFilter.GaussianBlur> {
                    return style.canPrepareImageLayerFilter
                }
                return source.firstFilter is RBDisplayList.GenericFilter<RBFilter.GaussianBlur>
            }
            if let wrapper = input as? RBDisplayList.LayerItem, let child = wrapper.layer {
                return child.firstFilter is RBDisplayList.GenericFilter<RBFilter.GaussianBlur> &&
                    (child.singleItem is RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Color> ||
                     child.singleItem is RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Image> ||
                     child.singleItem is RBDisplayList.GenericItem1<RBCoverage.Path, RBFill.Image>)
            }
            return false
        }()
        if !rasterizeMask, effect.isEmpty, options.subtracting(.inverse).isEmpty, preparesFilteredMask {
            let builder = storage.destinationList.builder
            // Consume Styles only in receiving copies. Keep those nodes in
            // the destination Heap and restore source command preservation.
            let preservesCommands = builder.preservesExecutionCommands
            builder.preservesExecutionCommands = false
            defer { builder.preservesExecutionCommands = preservesCommands }
            let command = DrawingClip(transform: .identity,
                contents: .layer(contents, opacity, options), effect: effect)
            let clip = RBDisplayList.Clip.make(command)
            let receiving = RBDisplayList.CachedTransform(builder: builder)
            let copied = receiving.transformClip(RBDisplayList.ClipNode(clip: clip, next: nil))
            let operands = RBDisplayList.RenderingOptions(transform: .identity, pixels: .identity,
                opacity: 1, viewport: viewport)
            let supported = copied?.values.allSatisfy { value in
                if let layer = value as? RBDisplayList.LayerClip { return layer.canMakeTask(options: operands) }
                if let primitive = value as? RBDisplayList.GenericClip<RBCoverage.Primitive> {
                    return primitive.canRenderCoverage(viewport: viewport)
                }
                if let path = value as? RBDisplayList.GenericClip<RBCoverage.Path> {
                    return path.canRenderCoverage(viewport: viewport)
                }
                return false
            } ?? false
            if supported {
                // Preparation transfers only the receiving copy into State.
                // Command replay explicitly requests a raster mask instead.
                storage.state.pointee.append(copied, inverse: false)
                deviceClipBoundingRect = Self.resolvedLayerClipBoundingRect(
                    deviceClipBoundingRect, layerBounds: bounds, opacity: opacity, options: options)
                return true
            }
        }
        let glyphSource = contents.rootLayer?.singleItem is RBDisplayList.GenericItem1<RBCoverage.Glyphs, RBFill.Color> ||
            (contents.rootLayer?.singleItem as? RBDisplayList.LayerItem)?.layer?.singleItem
                is RBDisplayList.GenericItem1<RBCoverage.Glyphs, RBFill.Color>
        if effect.isEmpty, options.subtracting(.inverse).isEmpty, glyphSource {
            let builder = RBDisplayList.Builder()
            builder.setProfile(.init(rawValue: 2))
            let command = DrawingClip(transform: .identity,
                contents: .layer(contents, opacity, options), effect: effect)
            let clip = RBDisplayList.Clip.make(command)
            let receiving = RBDisplayList.CachedTransform(builder: builder)
                .transformClip(RBDisplayList.ClipNode(clip: clip, next: nil))
            if let receiving, receiving.next == nil,
               let glyphs = receiving.clip as? RBDisplayList.GenericClip<RBCoverage.Glyphs> {
                let result = applyGlyphClip(glyphs, layerBounds: bounds)
                withExtendedLifetime(builder) {}
                if result != .unsupported { return result.succeeded }
            }
        }
        if effect.projection == nil, options.subtracting(.inverse).isEmpty {
            let pixels = CGAffineTransform(translationX: contentOffset.x, y: contentOffset.y)
                .concatenating(CGAffineTransform(scaleX: contentScaleFactor, y: contentScaleFactor))
                .concatenating(CGAffineTransform(translationX: viewport.minX, y: viewport.minY))
            switch drawingBackend.preparedImageClipMask(contents, builder: storage.destinationList.builder,
                pixels: pixels, viewport: viewport, opacity: opacity, inverse: options.contains(.inverse)) {
            case .unsupported: break
            case .failed: return rejectClip()
            case let .texture(imageMask):
                guard let combined = _resolveR8MaskTexture(maskTexture, imageMask) else { return rejectClip() }
                installLayerMask(combined, contents: contents, bounds: bounds,
                                 opacity: opacity, options: options, effect: effect)
                return true
            }
        }
        let commandInput = contents.singleItem.flatMap { item in
            item.recording == nil ? nil : item
        }
        // A child bounded by the inherited clip can still supply image alpha
        // directly throughout the receiving domain.
        let removedShadow: Bool = {
            guard let item = commandInput,
                  let shadow = item.state.style as? RBDisplayList.ShadowStyle,
                  shadow.next == nil, shadow.clips.isEmpty,
                  shadow.options.subtracting([.disablesGroup, .invertsAlpha]).isEmpty,
                  shadow.filterOptions.subtracting(.linearColor).isEmpty,
                  shadow.blendMode.blendingIntoZero == .clear,
                  (0...27).contains(shadow.blendMode.rawValue)
            else { return false }
            return true
        }()
        let directShadow: RBDisplayList.ShadowStyle? = {
            guard let item = commandInput,
                  let shadow = item.state.style as? RBDisplayList.ShadowStyle,
                  shadow.next == nil, shadow.radius == 0,
                  shadow.options.contains(.shadowOnly),
                  shadow.options.subtracting([.shadowOnly, .shadowAbove, .disablesGroup]).isEmpty,
                  shadow.filterOptions.subtracting(.linearColor).isEmpty,
                  shadow.blendMode.blendingIntoZero == .normal,
                  (0...27).contains(shadow.blendMode.rawValue),
                  shadow.clips.isEmpty,
                  RBDisplayList.Style.isFiniteInvertible(shadow.transform),
                  shadow.offset.x.isFinite, shadow.offset.y.isFinite
            else { return nil }
            return shadow
        }()
        if effect.projection == nil, contents.rootLayer?.firstFilter == nil,
           options.subtracting(.inverse).isEmpty, (0...1).contains(opacity), let item = commandInput,
           item.state.style == nil || directShadow != nil || removedShadow,
           (item.state.clips.isEmpty || !options.contains(.inverse)),
           item.state.blendMode == .normal,
           (0...1).contains(item.state.opacity),
           RBDisplayList.Style.isFiniteInvertible(item.state.transform),
           case let .image(image, rect, style) = item.contents,
           image.shading == nil || (image.shading?.properties.count == 1 && image.shading?.properties.allSatisfy({
               if case .color = $0 { return true }
               return false
           }) == true),
           let sourceFormat = image.texture?.pixelFormat,
           sourceFormat == .rgba8Unorm || sourceFormat == .rgba16Float,
           rect.width > 0, rect.height > 0,
           (!options.contains(.inverse) || !item.state.clips.isEmpty ||
            item.state.deviceClipBoundingRect.contains(rect.applying(item.state.transform)) ||
            item.state.deviceClipBoundingRect.contains(deviceClipBoundingRect)) {
            var imageContext = self
            imageContext.deviceClipBoundingRect = deviceClipBoundingRect.intersectionBounds(
                item.state.deviceClipBoundingRect)
            var imageTransform = item.state.transform
            var imageAlpha = Float(Float16(image.premultipliedTintColor(in: item.state.environment).a))
            let itemOpacity = directShadow?.blendMode.requiresSourceCoverage == true
                ? 1 : item.state.opacity
            if let shadow = directShadow {
                let offset = CGPoint(
                    x: shadow.transform.a * shadow.offset.x + shadow.transform.c * shadow.offset.y,
                    y: shadow.transform.b * shadow.offset.x + shadow.transform.d * shadow.offset.y)
                imageTransform = imageTransform.concatenating(
                    CGAffineTransform(translationX: offset.x, y: offset.y))
                imageAlpha = Float(Float16(imageAlpha) * Float16(shadow.color.resolved.opacity))
                imageContext.deviceClipBoundingRect = imageContext.deviceClipBoundingRect
                    .intersectionBounds(shadow.clipBoundingRect)
            }
            guard let clipped = imageContext.resolvingClips(item.state.clipValues,
                primitiveBounds: rect.applying(imageTransform), solidFillCoverage: true),
                let imageMask = clipped.makeImageClipMask(
                image,
                rect: rect,
                style: style,
                transform: imageTransform,
                opacity: Float(Float16(Float(Float16(itemOpacity)) * Float(opacity))) * imageAlpha,
                inverse: options.contains(.inverse),
                hasNonrectangularClip: hasNonrectangularPaintClip ||
                    storage.state.pointee.clip?.isRectangular == false),
                let mask = item.state.clips.isEmpty ? imageMask :
                    clipped._resolveR8MaskTexture(clipped.maskTexture, imageMask),
                let combined = _resolveR8MaskTexture(self.maskTexture, mask)
            else {
                return rejectClip()
            }
            installLayerMask(combined, contents: contents, bounds: bounds,
                             opacity: opacity, options: options, effect: effect)
            return true
        }
        let (pixelExtent, discardsColor) = layerMaskInput(contents, commandInput: commandInput,
            bounds: bounds, receivingBounds: receivingBounds, options: options,
            effect: effect, removedShadow: removedShadow)
        guard var context = makeLayerContext(copiesLayerContents: false, pixelExtent: pixelExtent,
                                             discardsColor: discardsColor) else {
            Log.error("GraphicsContext error: failed to create new context.")
            return rejectClip()
        }
        context.deviceClipBoundingRect = deviceClipBoundingRect
        if effect.projection != nil {
            context.drawRecordedLayer(contents, effect: effect, isMaskPlane: true)
        } else {
            contents.draw(in: context)
        }
        // A partial color layer may preserve successful siblings. A mask
        // needs every input before its alpha can be used or inverted.
        let texture = context.backdrop
        guard !context.contentBoundsState.hasFailedPaint,
              !context.drawingBackend.hasDroppedCommands,
              let resolved = _resolveMaskTexture(maskTexture, texture,
                                                  opacity: opacity, inverse: options.contains(.inverse),
                                                  sourceFrame: pixelExtent) else {
            Log.err("GraphicsContext error: unable to resolve mask image.")
            return rejectClip()
        }
        // Child content bounds already use the fixed drawing space.
        let ink = context.contentBoundsState
        installLayerMask(resolved, contents: contents, bounds: ink.hasCompositableContent ? ink.bounds : .null,
                         opacity: opacity, options: options, effect: effect)
        return true
    }

    private mutating func installLayerMask(_ texture: Texture, contents: any RBLayerExecutionContents,
                                           bounds: CGRect, opacity: Double, options: ClipOptions,
                                           effect: RBDisplayList.Layer.Effect) {
        // Publish the combined mask only after resolution succeeds. Multiplication
        // must not widen the existing coverage, even when the layer has extra ink.
        let coverage = storage.state.pointee.maskCoverageRect
        let scissor = storage.state.pointee.clipScissorRect
        maskTexture = texture
        storage.state.pointee.maskCoverageRect = coverage
        storage.state.pointee.clipScissorRect = scissor
        deviceClipBoundingRect = Self.resolvedLayerClipBoundingRect(
            deviceClipBoundingRect, layerBounds: bounds, opacity: opacity, options: options)
        pushClip(DrawingClip(transform: .identity, contents: .layer(contents, opacity, options), effect: effect))
    }

    private func maskColorMatrices(_ item: RBDisplayList.Item) -> [ColorMatrix]? {
        let styles = item.state.style?.executionStyles ?? []
        guard styles.allSatisfy({ $0.colorMatrixFunction != nil }) else { return nil }
        return styles.compactMap { $0.colorMatrixFunction?.colorMatrix(options: $0.filterOptions) }
    }

    private func layerMaskInput(_ contents: any RBLayerExecutionContents, commandInput: RBDisplayList.Item?,
                                bounds: CGRect, receivingBounds: CGRect?, options: ClipOptions,
                                effect: RBDisplayList.Layer.Effect, removedShadow: Bool)
        -> (pixelExtent: CGRect?, discardsColor: Bool) {
        guard effect.projection == nil else { return (nil, false) }
        var pixelExtent: CGRect?
        var discardsColor = false
        let matrixInput: (filters: [RBFilter.ColorMatrix], isPrimitive: Bool)? = {
            if let layer = contents.rootLayer,
               let filter = layer.singleOperationColorMatrixFilter,
               let input = layer.singleItem, input.hasPrimitiveColorFilterInput,
               input.style == nil, filter.filter.function.hasAlphaOffset {
                return ([filter.filter], true)
            }
            let items = contents.items
            var filters: [RBFilter.ColorMatrix] = []
            var isPrimitive = false
            for command in items {
                guard let wrapper = command as? RBDisplayList.LayerItem, let layer = wrapper.layer,
                      let filter = layer.firstFilter as? RBDisplayList.GenericFilter<RBFilter.ColorMatrix>,
                      filter.next == nil, let input = layer.singleItem else { return nil }
                if input.hasPrimitiveColorFilterInput {
                    guard wrapper.effect.projection == nil, input.style == nil,
                          filter.filter.function.hasAlphaOffset else { return nil }
                    isPrimitive = true
                } else if items.count != 1 || !input.hasSampledColorFilterInput {
                    return nil
                }
                filters.append(filter.filter)
            }
            return filters.isEmpty ? nil : (filters, isPrimitive)
        }()
        if let matrixInput {
            let pixels = viewTransform.concatenating(RBAffineTransform.clipToPixels(in: viewport))
            let domain = bounds.intersectionBounds(deviceClipBoundingRect)
                .intersectionBounds(receivingBounds ?? .infinite).applying(pixels)
            // Clip the receiving domain before adding the sampling border.
            // Its resulting origin also fixes the primitive's raster basis.
            let extent = (matrixInput.isPrimitive ? domain.intersectionBounds(viewport) : domain)
                .integral.insetBy(dx: -1, dy: -1)
            if !extent.isNull, !extent.isEmpty,
               [extent.minX, extent.minY, extent.width, extent.height].allSatisfy(\.isFinite),
               extent.width < CGFloat(Int32.max), extent.height < CGFloat(Int32.max) {
                pixelExtent = extent
                discardsColor = matrixInput.filters.allSatisfy { filter in
                    let matrix = filter.function.colorMatrix(options: filter.options)
                    return [matrix.a1, matrix.a2, matrix.a3].allSatisfy { Float16($0) == 0 }
                }
            }
        } else if let item = commandInput, let matrices = maskColorMatrices(item) {
            let sampledPaint: Bool
            switch item.contents {
            case let .image(image, _, _): sampledPaint = image.hasRasterSource
            case .shading:
                // Normal paint coverage stays in the receiving coordinate
                // space; inversion requires a sampled layer operand.
                sampledPaint = options.contains(.inverse) || matrices.contains { $0.a5 != 0 }
            default: sampledPaint = false
            }
            let pixels = viewTransform.concatenating(RBAffineTransform.clipToPixels(in: viewport))
            let extent = bounds.intersectionBounds(deviceClipBoundingRect)
                .intersectionBounds(receivingBounds ?? .infinite).applying(pixels)
                .integral.insetBy(dx: -1, dy: -1)
            // A sampled clip owns its raster basis and one transparent border
            // pixel. Spatial effects retain their separate input-ROI selection.
            if sampledPaint, !extent.isNull, !extent.isEmpty,
               [extent.minX, extent.minY, extent.width, extent.height].allSatisfy(\.isFinite),
               extent.width < CGFloat(Int32.max), extent.height < CGFloat(Int32.max) {
                pixelExtent = extent
                // RGB-dependent alpha functions still require their color
                // input format. Other sampled masks retain unquantized alpha.
                discardsColor = matrices.allSatisfy {
                    $0.a1 == 0 && $0.a2 == 0 && $0.a3 == 0
                }
            } else {
                pixelExtent = nil
            }
        } else {
            pixelExtent = nil
        }
        if let item = commandInput,
           let blur = item.state.style as? RBDisplayList.FilterStyle<RBFilter.GaussianBlur>, blur.next == nil,
           blur.clips.isEmpty {
            switch item.contents {
            case let .image(image, _, _): discardsColor = image.hasRasterSource
            case .shading: discardsColor = true
            default: break
            }
        }
        if let item = commandInput,
           let input = shadowMaskInput(item, contents: contents, receivingBounds: receivingBounds,
                                       options: options, removedShadow: removedShadow) {
            return input
        }
        return (pixelExtent, discardsColor)
    }

    private func shadowMaskInput(_ item: RBDisplayList.Item, contents: any RBLayerExecutionContents,
                                 receivingBounds: CGRect?, options: ClipOptions, removedShadow: Bool)
        -> (pixelExtent: CGRect?, discardsColor: Bool)? {
        if let shadow = item.state.style as? RBDisplayList.ShadowStyle, shadow.next == nil,
           shadow.options.subtracting([.shadowAbove, .shadowOnly, .disablesGroup, .invertsAlpha]).isEmpty,
           shadow.filterOptions.subtracting(.linearColor).isEmpty,
           (0...27).contains(shadow.blendMode.rawValue),
           item.state.blendMode == .normal,
           shadow.radius.isFinite, shadow.radius >= 0,
           shadow.offset.x.isFinite, shadow.offset.y.isFinite,
           item.state.opacity.isFinite, item.state.opacity > 0, item.state.opacity <= 1,
           RBDrawingStateGetDefaultColorSpace(storage.state) == .sRGB,
           RBDisplayList.Style.isFiniteInvertible(shadow.transform),
           RBDisplayList.Style.isFiniteInvertible(item.state.transform),
           RBDisplayList.Style.isFiniteInvertible(viewTransform) {
            let sampledPaint: Bool
            let sourceBounds: CGRect
            let directShadingMask: Bool
            switch item.contents {
            case let .image(image, rect, _):
                sampledPaint = image.hasRasterSource && image.image.interpolation == .low
                sourceBounds = rect
                directShadingMask = false
            case let .shading(_, rect):
                sampledPaint = !item.state.clips.isEmpty && item.state.clips.allSatisfy {
                    $0.sampledInputMinimumScale != nil
                }
                sourceBounds = rect
                directShadingMask = !options.contains(.inverse) &&
                    (removedShadow || (shadow.radius == 0 &&
                        shadow.options.contains(.shadowOnly) &&
                        !shadow.options.contains(.invertsAlpha)))
            default:
                sampledPaint = false
                sourceBounds = .null
                directShadingMask = false
            }
            let axes = RBDisplayList.Style.axisScales(shadow.transform)
            let density = (axes.x + axes.y) * 0.5 * Float(contentScaleFactor)
            let pixels = viewTransform.concatenating(RBAffineTransform.clipToPixels(in: viewport))
            let offset = CGPoint(
                x: shadow.transform.a * shadow.offset.x + shadow.transform.c * shadow.offset.y,
                y: shadow.transform.b * shadow.offset.x + shadow.transform.d * shadow.offset.y)
            let pixelOffset = CGPoint(x: pixels.a * offset.x + pixels.c * offset.y,
                                      y: pixels.b * offset.x + pixels.d * offset.y)
            let source = sourceBounds.applying(item.state.transform).applying(pixels)
            let blur = RBFilter.GaussianBlur(radius: shadow.radius, options: [])
            let layerScale = blur.layerScale(density, minimum: contents.blurInputMinimumScale ?? 1)
            let layerRadii = axes * (Float(contentScaleFactor) * layerScale * shadow.radius)
            let filterScale = min(1, 5.25 / max(layerRadii.x, layerRadii.y))
            let scale = layerScale * filterScale
            let radii = layerRadii * filterScale
            let shadowBounds = source.offsetBy(dx: pixelOffset.x, dy: pixelOffset.y)
                .insetBy(dx: -CGFloat(RBFilter.GaussianBlur.pixelMargin(radii.x) / scale),
                         dy: -CGFloat(RBFilter.GaussianBlur.pixelMargin(radii.y) / scale))
            let boundedByForeground = shadow.options.contains(.shadowAbove) &&
                shadow.options.intersection([.shadowOnly, .disablesGroup]).isEmpty &&
                [.clear, .sourceIn, .sourceAtop, .destinationIn, .destinationOut].contains(shadow.blendMode)
            let outputBounds = boundedByForeground ? source : shadow.options.contains(.invertsAlpha) ? CGRect.infinite
                : (shadow.options.contains(.shadowOnly) ? shadowBounds : shadowBounds.union(source))
            let extent = outputBounds
                .intersectionBounds(shadow.clipBoundingRect.applying(pixels))
                .intersectionBounds(deviceClipBoundingRect.applying(pixels))
                .intersectionBounds((receivingBounds ?? .infinite).applying(pixels))
                .integral.insetBy(dx: -1, dy: -1)
            if sampledPaint, scale.isFinite, scale > 0, scale <= 1,
               !sourceBounds.isNull, !sourceBounds.isEmpty, !sourceBounds.isInfinite,
               !extent.isNull, !extent.isEmpty,
               [extent.minX, extent.minY, extent.width, extent.height].allSatisfy(\.isFinite),
               extent.width < CGFloat(Int32.max), extent.height < CGFloat(Int32.max) {
                // The outer alpha group owns this border; its nested blur
                // input retains the Gaussian region without another border.
                // A single unblurred shaded mask uses the receiving pass's
                // pixel-pair basis. Sampling it from a cropped alpha task can
                // change hard image-edge derivatives.
                return (directShadingMask ? nil : extent, true)
            }
        }
        return nil
    }

    // Bridge a prepared Glyph Clip to paint consumers that still sample masks.
    // The mask pass belongs to the Frame. State owns an independent copy of
    // the typed clip for prepared drawing and command replay.
    mutating func applyGlyphClip(_ clip: RBDisplayList.GenericClip<RBCoverage.Glyphs>,
                                layerBounds: CGRect) -> RenderBackend.PaintResult {
        guard recording == nil else { return .unsupported }
        let pixels = CGAffineTransform(translationX: contentOffset.x, y: contentOffset.y)
            .concatenating(CGAffineTransform(scaleX: contentScaleFactor, y: contentScaleFactor))
            .concatenating(CGAffineTransform(translationX: viewport.minX, y: viewport.minY))
        let logicalSize = viewport.size / contentScaleFactor
        let canonicalView = CGAffineTransform(translationX: contentOffset.x, y: contentOffset.y)
            .concatenating(CGAffineTransform(scaleX: 1 / logicalSize.width, y: 1 / logicalSize.height))
            .concatenating(CGAffineTransform(scaleX: 2, y: -2))
            .concatenating(CGAffineTransform(translationX: -1, y: 1))
        guard viewTransform == canonicalView else { return .unsupported }
        finish()
        let mask: Texture
        switch drawingBackend.preparedGlyphClipMask(clip, pixels: pixels, viewport: viewport) {
        case .unsupported: return .unsupported
        case .failed:
            rejectClip()
            return .failed
        case let .texture(texture): mask = texture
        }
        guard let combined = _resolveR8MaskTexture(maskTexture, mask) else {
            rejectClip()
            return .failed
        }
        let coverage = storage.state.pointee.maskCoverageRect
        let scissor = storage.state.pointee.clipScissorRect
        maskTexture = combined
        storage.state.pointee.maskCoverageRect = coverage
        storage.state.pointee.clipScissorRect = scissor
        deviceClipBoundingRect = Self.resolvedLayerClipBoundingRect(deviceClipBoundingRect,
            layerBounds: layerBounds, opacity: Double(clip.alpha), options: clip.mode == 1 ? .inverse : [])
        storage.state.pointee.clip = RBDisplayList.CachedTransform(builder: storage.destinationList.builder)
            .transformClip(clip, tail: storage.state.pointee.clip)
        return .encoded
    }

    // A single image contributes sampled alpha directly to coverage. Avoid
    // quantizing it through a color layer before the paint consumes the mask.
    private func makeImageClipMask(_ image: ImageDrawing, rect: CGRect,
                                   style: FillStyle, transform: CGAffineTransform, opacity: Float,
                                   inverse: Bool, hasNonrectangularClip: Bool) -> Texture? {
        var drawing = self
        drawing.transform = transform
        guard let source = drawing.prepareImage(image, rect: rect) else { return nil }
        guard let texture = commandBuffer.device.makeTexture(descriptor: TextureDescriptor(
            textureType: .type2D, pixelFormat: .r16Float,
            width: renderTargets.width, height: renderTargets.height,
            usage: [.renderTarget, .sampled])),
            let pass = beginRenderPass(viewport: viewport, renderTarget: texture,
                loadAction: .clear, clearColor: inverse ? .white : .clear, useStencil: false, useMSAA: false)
        else { return nil }
        defer { pass.end() }
        let alpha = Float(Float16(opacity))
        let result = drawing.encodeImagePrimitive(
            renderPass: pass,
            image: image,
            source: source,
            rect: rect,
            style: style,
            color: .white,
            clipOpacity: alpha,
            inverse: inverse,
            hasNonrectangularClip: hasNonrectangularClip)
        // Empty geometry leaves the clear value as the complete mask, zero
        // for a regular clip and one for an inverse clip.
        return result.succeeded ? texture : nil
    }

    func resolvingClips(_ clip: RBDisplayList.ClipNode?,
                        primitiveBounds: CGRect) -> GraphicsContext? {
        func resolveMasks() -> GraphicsContext? {
            let values = clip?.values ?? []
            let alphas = values.map { ($0 as? RBDisplayList.GenericClip<RBCoverage.Primitive>)?.alpha ?? 1 }
            return resolvingClips(values, primitiveBounds: primitiveBounds,
                                  solidFillCoverage: true, clipAlphas: alphas)
        }
        guard let clip, clip.isRectangular else {
            return resolveMasks()
        }
        let pixels = viewTransform.concatenating(RBAffineTransform.clipToPixels(in: viewport))
        var node: RBDisplayList.ClipNode? = clip
        while let current = node {
            guard let primitive = current.clip as? RBDisplayList.GenericClip<RBCoverage.Primitive>,
                  primitive.coverage.rectangular(transform:
                    (RBAffineTransform(primitive.transform) * RBAffineTransform(pixels)).cgAffineTransform)
            else {
                return resolveMasks()
            }
            node = current.next
        }
        var context = self
        context.copyOnWrite()
        context.storage.state.pointee.maskTexture = nil
        context.storage.state.pointee.maskCoverageRect = nil
        context.storage.state.pointee.clip = clip
        // Rectangular clip prefixes are represented entirely by their outward
        // integer scissor. The item's analytic geometry may extend beyond its
        // semantic bounds, so those bounds must not further trim this scissor.
        context.storage.state.pointee.clipScissorRect =
            clip.bounds.applying(pixels).cgRect.integral.intersectionBounds(viewport)
        return context
    }

    // A style owns the clip that preceded it. Rebuild its backend mask in the
    // receiving coordinate space; recorded state never retains GPU resources.
    func resolvingClips(_ clips: [RBDisplayList.Clip], roundingRectangles: Bool = false,
                        primitiveBounds: CGRect? = nil, customLineCoverage: Bool = false,
                        solidFillCoverage: Bool = false, clipAlphas: [Float]? = nil,
                        rasterReceiver: RenderBackend.StyleRasterReceiver? = nil) -> GraphicsContext? {
        func solidPrimitiveLayer(_ clip: DrawingClip) -> (path: Path, style: FillStyle, options: ClipOptions, transform: CGAffineTransform, opacity: Float)? {
            guard clip.effect.projection == nil,
                  case let .layer(contents, opacity, options) = clip.contents,
                  contents.rootLayer?.firstFilter == nil,
                  options.subtracting(.inverse).isEmpty, (0...1).contains(opacity), let item = contents.singleItem, item.recording != nil, item.state.style == nil,
                  item.state.clips.isEmpty, item.state.blendMode == .normal,
                  (0...1).contains(item.state.opacity),
                  RBDisplayList.Style.isFiniteInvertible(item.state.transform),
                  case let .fill(path, shading, style) = item.contents,
                  case let .color(color)? = shading.singleProperty,
                  item.state.deviceClipBoundingRect.contains(path.boundingBoxOfPath.applying(item.state.transform))
            else { return nil }
            switch path.storage {
            case .rect, .ellipse: break
            default: return nil
            }
            let alpha = Float(color.resolve(in: item.state.environment).opacity)
            guard (0...1).contains(alpha) else { return nil }
            let clipAlpha = Float(opacity) * Float(Float16(alpha)) * Float(Float16(item.state.opacity))
            return (path, style, options, item.state.transform.concatenating(clip.transform), clipAlpha)
        }

        var context = self
        context.copyOnWrite()
        let style = context.storage.state.pointee.style
        // Styles retain paint clips while clip rasterization uses neutral state.
        let hasNonrectangularPaintClip = style?.executionStyles.contains {
            $0.clip?.isRectangular == false
        } == true
        context.storage.state.pointee.style = nil
        context.storage.state.pointee.maskTexture = nil
        context.storage.state.pointee.maskCoverageRect = nil
        context.storage.state.pointee.clipScissorRect = nil
        context.storage.state.pointee.clip = nil
        context.clipBoundingRect = .infinite
        for (index, source) in clips.enumerated() {
            let clip = source.drawingCommand
            context.transform = clip.transform
            let count = context.recordedClips.count
            if solidFillCoverage, case let .path(_, _, options) = clip.contents,
               options == .inverse,
               clips.contains(where: {
                   if case .item = $0.drawingCommand.contents { return true }
                   // An immediate bitmap mask can still own its single image
                   // through a LayerClip when replay has reduced it to an ItemClip.
                   guard let layer = $0 as? RBDisplayList.LayerClip, layer.effect.isEmpty,
                         layer.contents.rootLayer?.firstFilter == nil,
                         let image = layer.contents.singleItem as? RBDisplayList.GenericItem<RBCoverage.Primitive, RBFill.Image>
                   else { return false }
                   return image.style == nil && image.clip == nil && image.blendMode == .normal
               }),
               let primitive = source as? RBDisplayList.GenericClip<RBCoverage.Primitive> {
                let pixels = CGAffineTransform(translationX: contentOffset.x, y: contentOffset.y)
                    .concatenating(CGAffineTransform(scaleX: contentScaleFactor, y: contentScaleFactor))
                    .concatenating(CGAffineTransform(translationX: viewport.minX, y: viewport.minY))
                guard let mask = context.drawingBackend.preparedPrimitiveClipMask(primitive, pixels: pixels,
                        viewport: context.viewport, preservesOutside: true),
                      let combined = context._resolveR8MaskTexture(context.maskTexture, mask) else {
                    context.rejectClip()
                    return nil
                }
                context.maskTexture = combined
                context.pushClip(clip)
            } else if roundingRectangles, clip.alpha == 1,
               case let .path(path, fillStyle, options) = clip.contents,
               !fillStyle.isAntialiased,
               context.lowerRectangularClip(path, options: options, roundingOutward: true) {
                context.pushClip(clip)
            } else if let primitiveBounds, case let .path(path, fillStyle, options) = clip.contents {
                let bounds = options.contains(.inverse) ? primitiveBounds
                    : primitiveBounds.intersectionBounds(path.boundingBoxOfPath.applying(clip.transform))
                guard context.clip(to: path, style: fillStyle, options: options, primitiveBounds: bounds,
                             opacity: clipAlphas?[index] ?? clip.alpha,
                             customLineCoverage: customLineCoverage,
                             solidFillCoverage: solidFillCoverage,
                             rasterReceiver: rasterReceiver) else { return nil }
            } else if solidFillCoverage, let primitiveBounds, let layer = solidPrimitiveLayer(clip) {
                context.transform = layer.transform
                let bounds = layer.options.contains(.inverse) ? primitiveBounds
                    : primitiveBounds.intersectionBounds(layer.path.boundingBoxOfPath.applying(context.transform))
                guard context.clip(to: layer.path, style: layer.style, options: layer.options,
                             primitiveBounds: bounds, opacity: layer.opacity, solidFillCoverage: true,
                             rasterReceiver: rasterReceiver) else { return nil }
            } else if customLineCoverage, let primitiveBounds, let layer = clip.hardRectangleLayer {
                context.transform = layer.transform
                let bounds = primitiveBounds.intersectionBounds(layer.path.boundingBoxOfPath.applying(context.transform))
                guard context.clip(to: layer.path, style: layer.style, options: [],
                             primitiveBounds: bounds, opacity: layer.opacity,
                             customLineCoverage: true) else { return nil }
                if context.recordedClips.count > count {
                    context.storage.state.pointee.replaceLastClip(with: source)
                }
            } else {
                guard clip.apply(to: &context, receivingBounds: solidFillCoverage ? primitiveBounds : nil,
                                 hasNonrectangularPaintClip: hasNonrectangularPaintClip) else { return nil }
            }
            if context.recordedClips.count == count {
                if case let .path(path, _, options) = clip.contents,
                   path.boundingBoxOfPath.isEmpty, options.contains(.inverse) { continue }
                if case let .layer(contents, _, options) = clip.contents,
                   options == .inverse, contents.isEmptyAlphaMask { continue }
                return nil
            }
        }
        context.transform = transform
        context.deviceClipBoundingRect = deviceClipBoundingRect
        context.storage.state.pointee.style = style
        if solidFillCoverage, !context.recordedClips.isEmpty, let primitiveBounds {
            let pixels = viewTransform.concatenating(RBAffineTransform.clipToPixels(in: viewport))
            let bounds = primitiveBounds.applying(pixels).integral.intersectionBounds(viewport)
            // Expanded hard geometry still receives clips only in the integer
            // domain of the item being drawn.
            context.storage.state.pointee.clipScissorRect =
                context.storage.state.pointee.clipScissorRect.map { $0.intersectionBounds(bounds) } ?? bounds
        }
        return context
    }

    func _resolveMaskTexture(
        _ texture1: Texture,
        _ texture2: Texture,
        opacity: Double,
        inverse: Bool,
        sourceFrame: CGRect? = nil,
        destination: Texture? = nil
    ) -> Texture? {
        drawingBackend.resolveMaskTexture(
            texture1,
            texture2,
            sourceShader: .resolveMask,
            opacity: opacity,
            inverse: inverse,
            sourceFrame: sourceFrame,
            destination: destination
        )
    }

    func _resolveR8MaskTexture(_ texture1: Texture, _ texture2: Texture,
                               opacity: Double = 1, inverse: Bool = false,
                               sourceFrame: CGRect? = nil) -> Texture? {
        if texture1 === deviceResources.defaultMaskTexture,
           opacity == 1, !inverse, sourceFrame == nil,
           texture2.type == .type2D, texture2.sampleCount == 1,
           texture2.pixelFormat == .r16Float, !texture2.isTransient,
           texture2.width == renderTargets.width, texture2.height == renderTargets.height {
            // A full-coverage destination leaves a full-size scalar clip
            // unchanged. Retain its Half values directly for the next paint.
            return texture2
        }
        return drawingBackend.resolveMaskTexture(
            texture1,
            texture2,
            sourceShader: .rcImage,
            opacity: opacity,
            inverse: inverse,
            sourceFrame: sourceFrame
        )
    }

    func applyMaskToSource() -> Bool {
        applyMask(to: renderTargets.source,
                  scissor: storage.state.pointee.style != nil)
    }

    func applyMask(to texture: Texture, scissor: Bool) -> Bool {
        drawingBackend.applyMask(to: texture, mask: maskTexture, viewport: viewport,
                                 clip: scissor ? storage.state.pointee.clipScissorRect : nil)
    }

    static func _maskIntersectionBlendState(inverse: Bool) -> BlendState {
        RenderBackend.maskIntersectionBlendState(inverse: inverse)
    }

    func _encodeMaskQuad(renderPass: RenderCommandPass, texture: Texture,
                         shader: _Shader, opacity: Double, blendState: BlendState,
                         frame: CGRect? = nil, textureFrame: CGRect? = nil) -> Bool {
        drawingBackend.encodeMaskQuad(renderPass: renderPass, texture: texture,
            shader: shader, opacity: opacity, blendState: blendState,
            frame: frame, textureFrame: textureFrame)
    }

}

extension GraphicsContext.DrawingClip {
    // A single opaque hard rectangle retains primitive coverage and the layer
    // opacity. Complex layer contents continue to own a rendered mask.
    var hardRectangleLayer: (path: Path, style: FillStyle, transform: CGAffineTransform, opacity: Float)? {
        guard effect.projection == nil,
              case let .layer(contents, opacity, options) = self.contents,
              contents.rootLayer?.firstFilter == nil,
              options.isEmpty, (0...1).contains(opacity), let item = contents.singleItem,
              item.recording != nil, item.style == nil,
              item.state.clips.isEmpty, item.state.blendMode == .normal,
              (0...1).contains(item.state.opacity),
              RBDisplayList.Style.isFiniteInvertible(item.state.transform),
              case let .fill(path, shading, style) = item.contents,
              !style.isAntialiased, case .rect = path.storage,
              case let .color(color)? = shading.singleProperty,
              color.resolve(in: item.state.environment).opacity == 1,
              item.state.deviceClipBoundingRect.contains(path.boundingBoxOfPath.applying(item.state.transform))
        else { return nil }
        let alpha = Float(Float16(Float(opacity) * Float(Float16(item.state.opacity))))
        return (path, style, item.state.transform.concatenating(transform), alpha)
    }
}
