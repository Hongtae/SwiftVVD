//
//  File: GraphicsContext+Stroke.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

extension GraphicsContext {
    func analyticStrokePoints(_ path: Path, style: StrokeStyle,
                              smooth: Bool = false) -> [RBStroke.LinePoint]? {
        drawingBackend.analyticStrokePoints(path, style: style, smooth: smooth,
                                           coordinates: drawingCoordinates)
    }

    func encodeSmoothStrokeSource(_ path: Path, style: StrokeStyle,
                                  shading: Shading) -> RenderBackend.PaintResult {
        guard viewport.origin == .zero, viewport.size == resolution,
              recordedClips.isEmpty, storage.state.pointee.maskTexture == nil,
              !hasFilters, blendMode == .normal, let property = shading.singleProperty
        else { return .unsupported }

        let paint: RenderBackend.SmoothStrokePaint
        switch property {
        case let .color(value):
            let color = value.resolve(in: environment)
            paint = .color(Color(color).backendColor(in: environment).float4)
        case let .linearGradient(gradient, start, end, options) where options.isEmpty:
            var resolved = gradient.resolve(in: environment)
            resolved.colorSpace = .device
            switch resolvedGradientPaint(resolved, options: options) {
            case let .color(color):
                let value = Color(Color(color).resolve(in: environment))
                paint = .constantGradient(solidColorVertices(solidShadingColor(value), bounds: nil))
            case let .gradient(value):
                paint = .gradient(value, .axial(start, end))
            case nil:
                return .unsupported
            }
        default:
            return .unsupported
        }
        guard let points = analyticStrokePoints(path, style: style, smooth: true),
              points.count >= 4 else { return .unsupported }
        guard let mask = drawingBackend.makeSmoothStrokeCoverage(
            points: points, lineCap: style.lineCap, coordinates: drawingCoordinates)
        else { return .failed }
        return drawingBackend.paintSmoothStroke(mask: mask, paint: paint,
            coordinates: drawingCoordinates, scissor: sourceScissorRect) ? .encoded : .failed
    }

    func encodeAnalyticStroke(renderPass: RenderCommandPass,
                              points: [RBStroke.LinePoint], lineCap: CGLineCap,
                              smooth: Bool = false) -> Bool {
        drawingBackend.encodeAnalyticStroke(renderPass: renderPass, points: points,
            lineCap: lineCap, smooth: smooth, coordinates: drawingCoordinates)
    }
}

extension GraphicsContext {
    func stroke(_ path: Path, with shading: Shading, style: StrokeStyle,
                isAntialiased: Bool, primitiveIsAntialiased: Bool,
                preparesShading: Bool = true, preparesGeometry: Bool = true) {
        if shading.properties.isEmpty { return }
        let halfWidth = style.lineWidth * 0.5
        // Selection and offscreen inputs must include caps and joins, not just
        // the centerline. Dash subdivision does not narrow this geometry bound.
        var boundsStyle = style
        boundsStyle.dash = []
        boundsStyle.dashPhase = 0
        let strokeBounds = path.boundingBoxOfPath.insetBy(dx: -halfWidth, dy: -halfWidth)
            .union(path.strokedPath(boundsStyle).boundingBoxOfPath)
        var shading = shading
        if isAntialiased, let resolvedStyle = pathStyle(&shading) {
            resolvedStyle.draw(path, style: .stroke(style), in: self, bounds: nil)
            return
        }
        if preparesGeometry {
            // Direct/replay adapters carry a captured mode. Restore that input
            // before constructing geometry instead of reading later scratch.
            storage.shared.shape.setRenderingMode(
                style: .init(antialiased: primitiveIsAntialiased), shapeDistance: storage.shapeDistance)
            storage.shared.shape.setStrokedPath(path, style: style)
        }
        if preparesShading { shading = storage.shared.setShading(shading, in: self) }
        if shading.properties.isEmpty { return }
        if recording != nil, record(bounds: strokeBounds,
                                    .stroke(path, shading, style, isAntialiased: isAntialiased,
                                            primitiveIsAntialiased: primitiveIsAntialiased),
                                    source: storage.shared.shape) { return }
        drawingBackend.device.withQueueContext {
            drawPreparedStroke(path, shading: shading, style: style,
                               isAntialiased: isAntialiased,
                               primitiveIsAntialiased: primitiveIsAntialiased, bounds: strokeBounds)
        }
    }

    // Keep prepared image owners stable until their consuming passes register
    // Frame references, including immediate execution and recorded fallback.
    private func drawPreparedStroke(_ path: Path, shading: Shading, style: StrokeStyle,
                                    isAntialiased: Bool, primitiveIsAntialiased: Bool,
                                    bounds strokeBounds: CGRect) {
        if drawStrokeRoot(path, shading: shading, style: style, isAntialiased: isAntialiased,
                          primitiveIsAntialiased: primitiveIsAntialiased, bounds: strokeBounds) { return }
        if isAntialiased {
            switch encodeSmoothStrokeSource(path, style: style, shading: shading) {
            case .unsupported:
                break
            case .failed:
                contentBoundsState.hasFailedPaint = true
                return
            case .empty:
                return
            case .encoded:
                guard drawSource() else { return }
                recordContentBounds(strokeBounds, transparent: isTransparentNormalSource(shading))
                return
            }
        }
        if drawWithGradientColorFunctions(shading: shading, content: {
            $0.stroke(path, with: $1, style: style, isAntialiased: isAntialiased,
                      primitiveIsAntialiased: primitiveIsAntialiased)
        }) { return }
        if case let .backdrop(color) = shading.properties.first {
            drawBackdrop(color, coverage: .stroke(path, style, antialiased: isAntialiased),
                bounds: strokeBounds)
            return
        }
        if storage.state.pointee.style != nil,
           isSourceBoundsOutsideDestination(strokeBounds) {
            return
        }
        let hasLine = !isAntialiased && FilledPrimitive.StrokeLine(path: path, style: style)
            .map { $0.length > 0.00001 } == true
        let imageLine = hasLine ? lineStrokeImage(shading) : nil
        let shaderLine = hasLine ? lineStrokeShader(shading) : nil
        let needsLineInput = imageLine != nil || shaderLine != nil
        if storage.state.pointee.style != nil {
            // The direct rectangle adapter also receives strokes outside the
            // prepared primitive's coordinate range. A hard color stroke keeps
            // its minimum scale even there, so consecutive blurs share input.
            var minimumScale: Float? = needsLineInput ? 1 : nil
            if !isAntialiased, FilledPrimitive.supportsRectangularStroke(path, style: style) {
                switch shading.singleProperty {
                case .color?, .resolved(.fillColor)?: minimumScale = 1
                default: break
                }
            }
            if drawWithExtendedFilterInput(bounds: strokeBounds, minimumScale: minimumScale,
                                           requiresInputLayer: needsLineInput, content: {
                $0.stroke(path, with: shading, style: style, isAntialiased: isAntialiased,
                          primitiveIsAntialiased: primitiveIsAntialiased)
            }) { return }
        }
        guard prepareColorFilterInput() else { return }

        if !isAntialiased, let gradient = lineStrokeGradient(shading),
           var primitive = FilledPrimitive(stroke: path, style: style,
                                           color: Color.white.resolve(in: environment)),
           let line = primitive.strokeLine, line.length > 0.00001 {
            guard var output = recordedClips.isEmpty ? self
                : resolvingClips(recordedClipValues, roundingRectangles: true,
                                 primitiveBounds: strokeBounds.applying(transform)) else { return }
            if output.storage.state.pointee.maskTexture != nil {
                guard applyLineScissor(strokeBounds, to: &output) else { return }
            }
            // Rectangular clips remain a draw-scoped scissor. A mask instead
            // retains analytic edge coverage even for the hard line entry.
            primitive.isAntialiased = output.storage.state.pointee.maskTexture != nil &&
                output.recordedClips.contains {
                    if case let .path(path, style, options) = $0.contents,
                       style.isAntialiased, !options.contains(.inverse) {
                        switch path.storage {
                        case .rect, .ellipse: return true
                        default: break
                        }
                    }
                    return false
                }
            // A hard plane with opaque paint replaces its mesh domain even
            // when minimum-width geometry attenuates its output alpha. Keep
            // that receiving path separate from source-over composition.
            let replacesPlane = line.cap != .round && !gradient.gradient.stops.isEmpty &&
                gradient.gradient.stops.allSatisfy { Float16($0.color.opacity) == 1 } &&
                opacity == 1 && blendMode == .normal &&
                output.storage.state.pointee.style == nil &&
                output.storage.state.pointee.maskTexture == nil
            let pass = replacesPlane ? output.beginRenderPassBackdropTarget()
                : output.beginRenderPass(enableStencil: false, enableMSAA: false)
            guard let pass else { return }
            if replacesPlane {
                pass.encoder.setScissorRect(output.clippedSourceScissor(ScissorRect(
                    x: Int(viewport.minX), y: Int(viewport.minY),
                    width: Int(viewport.width), height: Int(viewport.height))))
            }
            let result = output.encodeGradient(renderPass: pass, gradient: gradient.gradient,
                geometry: gradient.geometry, options: gradient.options, stencil: .ignore,
                blendState: .opaque, bounds: .null, primitive: primitive,
                constantColor: gradient.constantColor)
            pass.end()
            if result == .encoded {
                if !replacesPlane {
                    guard output.drawSource(coverage: .primitive(primitive, coversMesh: !primitive.isAntialiased),
                                            colorOperations: shading.supportsColorOperations,
                                            colorInput: shading.resolvedColorInput,
                                            sourceBounds: strokeBounds.applying(transform)) else { return }
                }
                recordContentBounds(strokeBounds, transparent: isTransparentNormalSource(shading))
            }
            if result != .unsupported { return }
        }

        if !isAntialiased, let image = imageLine,
           var primitive = FilledPrimitive(stroke: path, style: style,
                                           color: Color.white.resolve(in: environment)),
           let line = primitive.strokeLine, line.length > 0.00001 {
            guard let output = recordedClips.isEmpty ? self
                : resolvingClips(recordedClipValues, roundingRectangles: true,
                                 primitiveBounds: strokeBounds.applying(transform)) else { return }
            if output.storage.state.pointee.maskTexture == nil {
                guard let pass = output.beginRenderPass(enableStencil: false, enableMSAA: false) else { return }
                primitive.isAntialiased = primitiveIsAntialiased
                let result = output.encodeRepeatedImage(renderPass: pass, image: image.image,
                    origin: image.origin, sourceRect: image.sourceRect, scale: image.scale,
                    stencil: .ignore, blendState: .opaque, primitive: primitive, imagePaint: image.paint)
                pass.end()
                if result == .failed { return }
                if result.succeeded {
                    guard output.drawSource(coverage: .primitive(primitive, coversMesh: !primitive.isAntialiased),
                                            sourceBounds: strokeBounds.applying(transform)) else { return }
                    recordContentBounds(strokeBounds, transparent: false)
                    return
                }
            }
        }

        if !isAntialiased, let shader = shaderLine,
           var primitive = FilledPrimitive(stroke: path, style: style,
                                           color: Color.white.resolve(in: environment)) {
            guard var output = recordedClips.isEmpty ? self
                : resolvingClips(recordedClipValues, roundingRectangles: true,
                                 primitiveBounds: strokeBounds.applying(transform),
                                 customLineCoverage: true) else { return }
            let hasMask = output.storage.state.pointee.maskTexture != nil
            if hasMask {
                guard applyLineScissor(strokeBounds, to: &output) else { return }
            }
            // The source shape selected this mode before clip preparation.
            // Removing a covering inverse clip must not reset the line mode.
            primitive.isAntialiased = primitiveIsAntialiased
            let resolvedShader = shader.resolve(output)
            let images = output.drawingBackend.prepareCustomImages(resolvedShader.closure)
            guard let pass = output.beginRenderPass(enableStencil: false, enableMSAA: false) else { return }
            let result = output.encodeCustomShaderShadingCommand(
                renderPass: pass, shader: resolvedShader, preparedImages: images,
                boundingRect: shader.bounds.isNull ? path.boundingBoxOfPath : shader.bounds,
                stencil: .ignore, blendState: .opaque, primitive: primitive)
            pass.end()
            if result == .failed { return }
            if result.succeeded {
                // Smooth line coverage preserves the receiving mesh's uncovered pixels.
                guard output.drawSource(coverage: .primitive(primitive,
                                                     coversMesh: !hasMask && !primitive.isAntialiased,
                                                     includesPlaneAlpha: hasMask),
                    sourceBounds: strokeBounds.applying(transform)) else { return }
                recordContentBounds(strokeBounds, transparent: false)
                return
            }
        }

        // Folding a filter into the paint must preserve the original stroke coverage.
        func solidStroke() -> FilledPrimitive? {
            if case let .resolved(.fillColor(paint)) = shading.storage {
                let rgba = SIMD4<Float>(paint.prepare(in: renderTargets.colorSpace))
                return FilledPrimitive(stroke: path, style: style, premultipliedColor: rgba)
            }
            guard case let .color(color)? = shading.singleProperty else { return nil }
            return FilledPrimitive(stroke: path, style: style, color: color.resolve(in: environment))
        }
        if !isAntialiased, var primitive = solidStroke() {
            guard let pass = beginRenderPass(enableStencil: false, enableMSAA: false) else { return }
            // Preserve the mode selected before replayed clips or offscreen
            // inputs prepare another path in the shared scratch shape.
            primitive.isAntialiased = primitive.isAntialiased && primitiveIsAntialiased
            if primitive.kind == 2, primitive.strokeWidth > 0,
               storage.state.pointee.maskTexture != nil {
                // A masked rectangle stroke receives its own integer bounds.
                // The expanded hard mesh can otherwise paint an extra column
                // outside the stroke when the clip preserves outside pixels.
                let pixels = CGAffineTransform(translationX: contentOffset.x, y: contentOffset.y)
                    .concatenating(CGAffineTransform(scaleX: contentScaleFactor, y: contentScaleFactor))
                    .concatenating(CGAffineTransform(translationX: viewport.minX, y: viewport.minY))
                if let bounds = Self.pathClipBounds(for: Path(strokeBounds),
                    transform: transform.concatenating(pixels), viewport: viewport) {
                    let scissor = bounds.isNull || bounds.isEmpty
                        ? ScissorRect(x: 0, y: 0, width: 0, height: 0)
                        : ScissorRect(x: Int(bounds.minX), y: Int(bounds.minY),
                                      width: Int(bounds.width), height: Int(bounds.height))
                    pass.encoder.setScissorRect(clippedSourceScissor(scissor))
                }
            }
            let result = encodePrimitive(renderPass: pass, primitive: primitive,
                                         transform: transform, blendState: .opaque)
            pass.end()
            if result == .failed { return }
            if result.succeeded {
                let alpha = primitive.color.w
                let color = alpha == 0 ? SIMD4<Float>.zero : SIMD4(
                    primitive.color.x / alpha, primitive.color.y / alpha, primitive.color.z / alpha, alpha)
                guard drawSource(coverage: .primitive(primitive, coversMesh: !primitive.isAntialiased),
                                 colorOperations: true, colorInput: color,
                                 sourceBounds: strokeBounds.applying(transform)) else { return }
                recordContentBounds(strokeBounds,
                                     transparent: isTransparentNormalSource(shading))
                return
            }
        }

        let isAntialiased = self.environment.disableMSAA == false && isAntialiased
        let resolved = resolvedDrawingShading(shading, bounds: path.boundingBoxOfPath)
        let prepared = prepareShadingForDrawing(resolved, bounds: path.boundingBoxOfPath)
        if let renderPass = self.beginRenderPass(enableStencil: true, enableMSAA: isAntialiased) {
            if encodeStencilPathStrokeCommand(renderPass: renderPass, path: path, style: style),
               encodeShadingBoxCommand(renderPass: renderPass,
                                       resolvedShading: prepared.shading,
                                       preparedImages: prepared.images,
                                       stencil: .testNonZero,
                                       blendState: .opaque,
                                       bounds: path.boundingBoxOfPath,
                                       coversViewport: true) {
                guard drawingBackend.endSourcePass(renderPass, scissor: sourceScissorRect,
                                                   target: sourceTexture) else { return }
                guard self.drawSource(coverage: .stroke(path, style, antialiased: isAntialiased),
                                      colorOperations: resolved.supportsColorOperations, colorInput: resolved.resolvedColorInput) else { return }
                self.recordContentBounds(strokeBounds,
                                         transparent: isTransparentNormalSource(resolved))
            } else {
                renderPass.end()
            }
        }
    }

    private func applyLineScissor(_ strokeBounds: CGRect, to output: inout GraphicsContext) -> Bool {
        let pixels = viewTransform.concatenating(RBAffineTransform.clipToPixels(in: viewport))
        let bounds = strokeBounds.applying(transform)
            .intersectionBounds(output.deviceClipBoundingRect).applying(pixels).integral
            .intersectionBounds(viewport)
        guard !bounds.isNull, !bounds.isEmpty else { return false }
        output.copyOnWrite()
        output.storage.state.pointee.clipScissorRect =
            output.storage.state.pointee.clipScissorRect.map { $0.intersectionBounds(bounds) } ?? bounds
        return true
    }
}
