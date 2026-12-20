//
//  File: GraphicsContext+RenderBox.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

extension GraphicsContext {
    // Bridge resolved frontend state to a prepared root. Other coverage,
    // paint, clipping and Style families retain their command executor until
    // they have a task implementation; no target roles may change in a root.
    func drawPreparedRoot(_ layer: RBDisplayList.Layer, recordsContentBounds: Bool = true,
                          sourceProfile: RBDisplayList.Contents.Profile? = nil,
                          fromSingleColorFunctionSource: Bool = false,
                          preparedLayerContents: Bool = false) -> RBDisplayList.RenderResult {
        let receiverClip = storage.state.pointee.clip
        // An explicitly reset raster mask supersedes the retained clip.
        guard recording == nil, layer.firstFilter == nil, storage.state.pointee.style == nil,
              storage.state.pointee.maskTexture !== deviceResources.defaultMaskTexture,
              storage.state.pointee.maskTexture == nil || receiverClip != nil,
              storage.state.pointee.clipScissorRect == nil || receiverClip != nil,
              RBDrawingStateGetDefaultColorSpace(storage.state) == .sRGB,
              blendMode == .normal, !drawingBackend.discardsColor else { return .rejected }
        // A mixed layer can fall back to command replay. Preserve coverage
        // for glyphs and dashed lines, including text decorations. General
        // paths keep the child pass that owns their smooth stroke mask.
        if drawingBackend.copiesLayerContents {
            guard let item = layer.singleItem else { return .rejected }
            typealias Stroke = RBCoverage.Stroke<RBCoverage.StrokeablePath>
            if let stroke = item as? RBDisplayList.GenericItem1<Stroke, RBFill.Color> {
                let path = stroke.coverage.path
                guard !path.dash.isEmpty, path.path.isSingleLine else { return .rejected }
            } else if !(item is RBDisplayList.GenericItem1<RBCoverage.Glyphs, RBFill.Color>) {
                return .rejected
            }
        }
        let profiledSource = sourceProfile.map { $0.rawValue != 0 } == true
        let singleColorSource = (profiledSource || fromSingleColorFunctionSource) && layer.permitsSingleColorFunctionSource
        let target = renderTargets.backdrop
        // A supplied UNorm target keeps its format when a gradient extends
        // the paint range. Its prepared plane still owns the covered source.
        let fixedGradientPlane = drawingBackend.usesSuppliedColorFormat &&
            [.bgra8Unorm, .rgba8Unorm].contains(target.pixelFormat) &&
            (layer.singleItem as? RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Gradient>)?.coverage.kind == 1
        // A prepared Surface selects its adaptive attachment from the
        // entire layer. Earlier paint must reach the same precision before
        // any part of the layer is encoded.
        let extendedLayer = !drawingBackend.usesSuppliedColorFormat &&
            (layer.colorInfo?.flags ?? 0) & 2 != 0
        guard singleColorSource || fixedGradientPlane || extendedLayer ||
              !layer.linkedItems.contains(where: { $0.requiresCommandColorRange })
        else { return .rejected }
        let receiving = CGRect(x: Int(viewport.minX), y: Int(viewport.minY),
                               width: Int(viewport.width), height: Int(viewport.height))
            .intersectionBounds(CGRect(x: 0, y: 0, width: target.width, height: target.height))
        guard !receiving.isEmpty, !receiving.isNull,
              target.width <= Int(Int32.max), target.height <= Int(Int32.max) else { return .rejected }
        // Keep the integer target placement out of the layer transform.
        // A reduced child must sample on the same grid as an unpadded root.
        // The root task applies the placement once when writing its target.
        let x = viewport.minX.rounded(.towardZero)
        let y = viewport.minY.rounded(.towardZero)
        let localViewport = viewport.offsetBy(dx: -x, dy: -y)
        let localBounds = receiving.offsetBy(dx: -x, dy: -y)
        let logicalSize = viewport.size / contentScaleFactor
        let clipSpace = CGAffineTransform(scaleX: 2, y: -2)
            .concatenating(CGAffineTransform(translationX: -1, y: 1))
        let canonicalView = CGAffineTransform(translationX: contentOffset.x, y: contentOffset.y)
            .concatenating(CGAffineTransform(scaleX: 1 / logicalSize.width, y: 1 / logicalSize.height))
            .concatenating(clipSpace)
        let pixels: CGAffineTransform
        if viewTransform == canonicalView {
            // Keep the exact offset/density basis for the ordinary receiver.
            pixels = CGAffineTransform(translationX: contentOffset.x, y: contentOffset.y)
                .concatenating(CGAffineTransform(scaleX: contentScaleFactor, y: contentScaleFactor))
                .concatenating(CGAffineTransform(translationX: localViewport.minX, y: localViewport.minY))
        } else {
            pixels = viewTransform.concatenating(RBAffineTransform.clipToPixels(in: localViewport))
        }
        let options = RBDisplayList.RenderingOptions(transform: transform, pixels: pixels,
            opacity: opacity, viewport: localBounds, receiverClip: receiverClip)
        let bounds = RBBounds(RBRect(localBounds))
        let targetOrigin = RBBounds(RBRect(receiving)).origin
        finish()
        let backend = drawingBackend
        let params = RBRenderParams(frame: backend.renderFrame, commandBuffer: backend.commandBuffer,
            deviceResources: backend.deviceResources, uploadBufferArena: backend.uploadBufferArena,
            format: target.pixelFormat, size: SIMD2(Int32(target.width), Int32(target.height)),
            colorSpace: renderTargets.colorSpace, workingColorSpace: renderTargets.colorSpace)
        let renderable = RBDisplayList.Renderable(layer: layer, options: options, bounds: bounds, origin: targetOrigin)
        var receivingInfo: RBColorInfo?
        var receivingFormat = target.pixelFormat
        let result = RBDisplayList.render(renderable, params: params,
            sourceProfile: sourceProfile, preparedLayerContents: preparedLayerContents, prepareTarget: { info in
                // Receiving copies rebuild metadata from their prepared paints.
                // Select storage after that copy; allocate only once the task
                // has passed admission and asks for its output texture.
                receivingInfo = info
                if !backend.usesSuppliedColorFormat, let info, info.flags & 2 != 0 {
                    receivingFormat = .rgba16Float
                }
                let receiving = backend.renderTargets.backdrop
                return RBRenderParams(frame: backend.renderFrame, commandBuffer: backend.commandBuffer,
                    deviceResources: backend.deviceResources, uploadBufferArena: backend.uploadBufferArena,
                    format: receivingFormat, size: SIMD2(Int32(receiving.width), Int32(receiving.height)),
                    colorSpace: backend.renderTargets.colorSpace, workingColorSpace: backend.renderTargets.colorSpace)
            }, textureFactory: {
                if receivingFormat == .rgba16Float, !backend.preserveExtendedColor() { return nil }
                return backend.renderTargets.backdrop
            })
        var metadata = self
        switch result {
        case .rejected: return result
        case .failed:
            contentBoundsState.hasFailedPaint = true
            Log.error("Failed to render prepared root layer.")
            return result
        case let .incomplete(encodedBounds):
            contentBoundsState.hasFailedPaint = true
            guard !encodedBounds.isNull else { return result }
            // A later queue can still write the root after a chunk is lost.
            // Limit command geometry to the surviving destination writes.
            metadata.deviceClipBoundingRect = deviceClipBoundingRect.intersectionBounds(
                encodedBounds.offsetBy(dx: -x, dy: -y).applying(pixels.inverted()))
        case .rendered: break
        }
        if let receivingInfo { backend.colorInfo.include(receivingInfo) }
        if result == .rendered && !recordsContentBounds { return result }
        metadata.copyOnWrite()
        for item in layer.linkedItems {
            if sourceProfile?.rawValue == 0, item.hasNoEffect() { continue }
            let bounds: CGRect
            if let recording = item.recording {
                metadata.transform = recording.state.transform.concatenating(transform)
                metadata.opacity = recording.state.opacity * opacity
                bounds = recording.geometryBounds
            } else {
                // Prepared paint has no command snapshot. Its coverage and
                // header own the transformed, clipped contribution bounds.
                metadata.transform = transform
                metadata.opacity = Double(item.alpha) * opacity
                bounds = item.styledBounds(nil, flags: []).cgRect
            }
            // The item owns blending; the root receiver is normalized.
            metadata.blendMode = item.blendMode
            let alpha = item.paintAlpha * (item.alpha * Float16(opacity))
            metadata.recordContentBounds(bounds, transparent: alpha == 0)
        }
        return result
    }

    private func drawPreparedItem(_ item: RBDisplayList.Item, onRendered: () -> Void) -> Bool {
        let layer = RBDisplayList.Layer(flags: 0x100)
        layer.appendItem(item)
        switch drawPreparedRoot(layer, recordsContentBounds: false) {
        case .rejected:
            return false
        case .incomplete, .failed:
            return true
        case .rendered:
            onRendered()
            return true
        }
    }

    // Typed paint remains replayable when the complete-root receiver cannot
    // accept the enclosing precision, Style or backend state.
    func drawPreparedPrimitive(_ item: RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Color>,
                               copyingStylesWith transform: RBDisplayList.CachedTransform) {
        if let recording {
            let builder = recording.builder
            let copy = item.copy(using: builder)
            copy.applyTransform(transform, applyingOuterState: true)
            copy.alpha *= Float16(opacity)
            if copy.blendMode == .normal { copy.blendMode = blendMode }
            builder.append(copy, state: storage.state)
            return
        }
        var context = self
        context.copyOnWrite()
        var state = DrawingState(context)
        state.transform = item.transform
        state.opacity = Double(item.alpha)
        state.blendMode = item.blendMode
        state.style = item.style
        state.clip = item.clip
        state.deviceClipBoundingRect = .infinite
        state.apply(to: &context)
        if state.style == nil {
            context.storage.state.pointee.clip = transform.transformClip(state.clip)
        }
        context.storage.state.pointee.style = transform.transformStyle(state.style)
        guard context.prepareColorFilterInput(),
              let pass = context.beginRenderPass(enableStencil: false, enableMSAA: false) else { return }
        let color = SIMD4<Float>(item.fill.prepare(in: context.renderTargets.colorSpace))
        let primitive = FilledPrimitive(coverage: item.coverage, color: color)
        let encoded = context.encodePrimitive(renderPass: pass, primitive: primitive,
                                              transform: context.transform).succeeded
        pass.end()
        guard encoded else { return }
        let input = color.w == 0 ? SIMD4<Float>.zero : SIMD4(
            color.x / color.w, color.y / color.w, color.z / color.w, color.w)
        guard context.drawSource(primitive: primitive, colorOperations: true,
                                 colorInput: input,
                                 sourceBounds: primitive.bounds(transform: context.transform)) else { return }
        context.recordContentBounds(item.coverage.bounds(transform: .identity).cgRect,
                                    transparent: color.w == 0)
    }

    func drawCustomRoot(_ path: Path, shading: Shading, style: FillStyle) -> Bool {
        guard case .resolved(.shader) = shading.storage else { return false }
        let builder = storage.destinationList.builder
        var state = DrawingState(self)
        state.transform = .identity
        state.opacity = 1
        state.clip = nil
        state.style = nil
        let item = RBDisplayList.Item.make(recording: .init(state: state,
            contents: .fill(path, shading, style), geometryBounds: path.boundingBoxOfPath),
            using: builder.heap)
        guard item is RBDisplayList.GenericItem<RBCoverage.Primitive, RBFill.Custom>
            || item is RBDisplayList.GenericItem<RBCoverage.Path, RBFill.Custom> else { return false }
        let current = storage.state.pointee
        // Keep the Custom paint and its color function on the prepared
        // Layer attachment, where both use the receiver's color precision.
        if current.maskTexture == nil, current.clipScissorRect == nil,
           blendMode == .normal, let colorStyle = current.style,
           colorStyle.next == nil || colorStyle.canPrepareBrightnessContrastChain,
           let function = colorStyle.colorMatrixFunction,
           builder.canApplyColorFunction(function, style: colorStyle, to: item),
           drawWithPreparedStyle(preparesFilteredPaint: true, content: {
               $0.drawPreparedFill(path, shading: shading, style: style)
           }) { return true }
        return drawPreparedItem(item) {
            recordContentBounds(path.boundingBoxOfPath, transparent: Float16(opacity) == 0)
        }
    }

    func drawStrokeRoot(_ path: Path, shading: Shading, style: StrokeStyle,
                        isAntialiased: Bool, primitiveIsAntialiased: Bool, bounds: CGRect) -> Bool {
        let custom: Bool
        if case .resolved(.shader) = shading.storage { custom = true }
        else { custom = false }
        let hasNonrectangularClip = storage.state.pointee.clip?.isRectangular == false
        var state = DrawingState(self)
        state.transform = .identity
        state.opacity = 1
        state.clip = nil
        state.style = nil
        var recording = RBDisplayList.Item.Recording(state: state,
            contents: .stroke(path, shading, style, isAntialiased: isAntialiased,
                              primitiveIsAntialiased: primitiveIsAntialiased), geometryBounds: bounds)
        if case let .color(color)? = shading.singleProperty {
            recording.color = RecordedColor(color.resolveHDR(in: environment))
        } else if case let .resolved(.fillColor(paint)) = shading.storage {
            recording.color = paint.value
        }
        let item = RBDisplayList.Item.make(recording: recording,
            using: storage.destinationList.builder.heap, source: storage.shared.shape)
        let image = item as? RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Image>
        let color = item as? RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Color>
        let gradient = item as? RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Gradient>
        let solid = color != nil ||
            item is RBDisplayList.GenericItem1<RBCoverage.Stroke<RBCoverage.StrokeablePath>, RBFill.Color>
        guard solid || image != nil || gradient != nil ||
            item is RBDisplayList.GenericItem1<RBCoverage.Stroke<RBCoverage.StrokeablePath>, RBFill.Gradient> ||
            item is RBDisplayList.GenericItem1<RBCoverage.Stroke<RBCoverage.StrokeablePath>, RBFill.Custom> ||
            item is RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Custom> else { return false }
        if hasNonrectangularClip, !custom, image == nil, !solid { return false }
        if (image?.coverage.kind ?? color?.coverage.kind ?? gradient?.coverage.kind) == 0 { return true }

        // Preserve the resolved paint. The new context owns the Style and
        // reconstructs the original stroke geometry in its own shape buffer.
        func draw(_ context: GraphicsContext, _ paint: Shading) {
            context.stroke(path, with: paint, style: style, isAntialiased: isAntialiased,
                           primitiveIsAntialiased: primitiveIsAntialiased, preparesShading: false)
        }
        if solid, blendMode == .normal,
           drawWithSolidColorFunctions(path: path, shading: shading, bounds: bounds,
                                      content: { context, paint, _ in draw(context, paint) }) { return true }
        if let image, drawWithTiledImageFilter(image.fill, content: { draw($0, shading) }) {
            return true
        }
        var receiver = self
        if blendMode != .normal,
           storage.state.pointee.clip == nil || storage.state.pointee.clip!.isRectangular ||
            item.hasTiledImagePaint || custom && blendMode == .copy {
            // The Item owns this blend while the receiver submits it once.
            receiver.blendMode = .normal
        }
        return receiver.drawPreparedItem(item) {
            recordContentBounds(item.bounds(flags: []).cgRect,
                transparent: item.paintAlpha * Float16(opacity) == 0)
        }
    }

    func drawGradientGlyphRoot(_ drawing: TextDrawing, shading: Shading) -> Bool {
        guard drawing.glyphSource != nil, !drawing.clipBounds,
              case .glyphs = drawing.contents, storage.state.pointee.style == nil else { return false }
        switch shading.storage {
        case .gradient, .resolved(.gradient), .resolved(.fillGradient): break
        default: return false
        }
        guard let resolved = shading.resolve(in: storage, levels: 1) else { return false }
        let paint = Shading(storage: .resolved(resolved))
        guard RBFill.Gradient.canRecord(paint) else { return false }
        // The layer owns context opacity. The inner retained Color content
        // supplies only coverage and is converted when its Clip is prepared.
        drawLayer { layer in
            layer.clipToLayer { mask in
                mask.draw(drawing, shading: .color(.white))
            }
            layer.draw(shading: paint, bounds: drawing.bounds)
        }
        return true
    }

    func drawGlyphRoot(_ drawing: TextDrawing, shading: Shading,
                       retained: RBDisplayList.GenericItem1<RBCoverage.Glyphs, RBFill.Color>? = nil) -> Bool {
        guard !drawing.clipBounds,
              case .glyphs = drawing.contents, storage.state.pointee.style == nil,
              case let .color(color)? = shading.singleProperty
        else { return false }
        let item: RBDisplayList.GenericItem1<RBCoverage.Glyphs, RBFill.Color>
        if let retained, let basis = drawing.glyphBasis {
            // The replay context already has the recorded state. Borrow the
            // run for this submission without relinking the original item.
            item = RBDisplayList.GenericItem(coverage: retained.coverage, fill: retained.fill,
                                             transform: basis, clip: nil)
        } else {
            guard drawing.glyphSource != nil else { return false }
            var state = DrawingState(self)
            state.transform = .identity
            state.opacity = 1
            state.clip = nil
            state.style = nil
            var command = RBDisplayList.Item.Recording(state: state,
                contents: .text(drawing, shading), geometryBounds: drawing.bounds)
            command.color = RecordedColor(color.resolveHDR(in: environment))
            guard let glyphs = RBDisplayList.Item.make(
                recording: command, using: storage.destinationList.builder.heap
            ) as? RBDisplayList.GenericItem1<RBCoverage.Glyphs, RBFill.Color> else { return false }
            item = glyphs
        }
        return drawPreparedItem(item) {
            recordContentBounds(drawing.bounds, transparent: item.fill.value.components.w * Float(opacity) == 0)
        }
    }

    func drawPathRoot(_ path: Path, shading: Shading, style: FillStyle) -> Bool {
        guard RBShape.usesPathCoverage(path) else { return false }
        switch shading.storage {
        case .resolved(.fillGradient), .resolved(.fillColor), .resolved(.fillImage), .resolved(.tiledImage): break
        default:
            guard case .color? = shading.singleProperty else { return false }
        }
        var state = DrawingState(self)
        state.transform = .identity
        state.opacity = 1
        state.clip = nil
        state.style = nil
        var command = RBDisplayList.Item.Recording(state: state,
            contents: .fill(path, shading, style), geometryBounds: path.boundingBoxOfPath)
        if case let .color(color)? = shading.singleProperty {
            command.color = RecordedColor(color.resolveHDR(in: environment))
        } else if case let .resolved(.fillColor(paint)) = shading.storage {
            command.color = paint.value
        }
        let item = RBDisplayList.Item.make(recording: command, using: storage.destinationList.builder.heap)
        let isImageOrGradient = item is RBDisplayList.GenericItem<RBCoverage.Path, RBFill.Image> ||
            item is RBDisplayList.GenericItem<RBCoverage.Path, RBFill.Gradient>
        guard isImageOrGradient || item is RBDisplayList.GenericItem<RBCoverage.Path, RBFill.Color> else { return false }
        guard item.hasTiledImagePaint ||
            isImageOrGradient && (storage.state.pointee.clip?.isRectangular ?? true) ||
            item.canReceivePath(clip: storage.state.pointee.clip, transform: transform) else { return false }
        var receiver = self
        if blendMode != .normal, storage.state.pointee.clip == nil || item.hasTiledImagePaint {
            // The Item already owns the blend. Submit it to the same ordinary
            // root receiver used by recorded commands without applying it twice.
            receiver.blendMode = .normal
        }
        return receiver.drawPreparedItem(item) {
            recordContentBounds(path.boundingBoxOfPath, transparent: item.paintAlpha * Float16(opacity) == 0)
        }
    }

    func drawPrimitiveRoot(_ path: Path, shading: Shading, style: FillStyle) -> Bool {
        if RBFill.Gradient.canRecord(shading) {
            var state = DrawingState(self)
            state.transform = .identity
            state.opacity = 1
            state.clip = nil
            state.style = nil
            let raw = RBDisplayList.Item.make(recording: .init(state: state,
                contents: .fill(path, shading, style), geometryBounds: path.boundingBoxOfPath),
                using: storage.destinationList.builder.heap)
            guard let item = raw as? RBDisplayList.GenericItem<RBCoverage.Primitive, RBFill.Gradient>
            else { return false }
            var receiver = self
            if blendMode != .normal, storage.state.pointee.clip == nil {
                // The recorded Item retains the blend while the ordinary root
                // receives it without applying the outer blend a second time.
                receiver.blendMode = .normal
            }
            return receiver.drawPreparedItem(item) {
                recordContentBounds(path.boundingBoxOfPath, transparent: item.paintAlpha * Float16(opacity) == 0)
            }
        }
        guard var coverage = RBCoverage.Primitive(path: path) else { return false }
        coverage.mode = style.isAntialiased ? 0 : 1
        let paint: RecordedColor
        if case let .resolved(.fillColor(value)) = shading.storage {
            paint = value.value
        } else if case let .color(color)? = shading.singleProperty {
            paint = RecordedColor(color.resolveHDR(in: environment))
        } else {
            return false
        }
        let item = RBDisplayList.GenericItem(coverage: coverage, fill: RBFill.Color(value: paint),
                                             transform: .identity, clip: nil)
        var receiver = self
        let clip = storage.state.pointee.clip
        if blendMode != .normal, clip == nil || clip?.isGlyphClipWithRectangularTail == true {
            // Apply the blend to the covered primitive once, as in recorded drawing.
            item.blendMode = blendMode
            receiver.blendMode = .normal
        }
        return receiver.drawPreparedItem(item) {
            recordContentBounds(path.boundingBoxOfPath,
                transparent: item.paintAlpha * Float16(opacity) == 0)
        }
    }

    func drawImageRoot(_ path: Path, paint: RBFill.Image, style: FillStyle, imageRect: CGRect? = nil) -> Bool {
        guard var coverage = RBCoverage.Primitive(path: path) else { return false }
        if let imageRect { coverage.rect = RBRect(imageRect) }
        coverage.mode = style.isAntialiased ? 0 : 1
        let item = RBDisplayList.GenericItem(coverage: coverage, fill: paint, transform: .identity, clip: nil)
        let layer = RBDisplayList.Layer(flags: 0x100)
        layer.appendItem(item)
        var receiver = self
        let clip = storage.state.pointee.clip
        if blendMode != .normal, clip == nil || item.hasTiledImagePaint ||
            blendMode == .difference && clip?.isRectangular == true,
           opacity.isFinite, (0...1).contains(opacity) {
            // Blend the image sample with its draw opacity before storing color.
            // An intermediate normalized texture would quantize the sample first.
            item.blendMode = blendMode
            item.alpha = Float16(opacity)
            receiver.blendMode = .normal
            receiver.opacity = 1
        }
        switch receiver.drawPreparedRoot(layer, recordsContentBounds: false) {
        case .incomplete, .failed: return true
        case .rendered: break
        case .rejected:
            // The compensated fill owns publication, including partial failure.
            return drawSimplifiedImage(item, path: path, style: style)
        }
        recordContentBounds(path.boundingBoxOfPath, transparent: paint.paintAlpha * Float16(opacity) == 0)
        return true
    }

    private func drawSimplifiedImage(
        _ item: RBDisplayList.GenericItem<RBCoverage.Primitive, RBFill.Image>,
        path: Path, style: FillStyle) -> Bool {
        guard recording == nil, blendMode == .copy, storage.state.pointee.style == nil,
              storage.state.pointee.clip != nil, colorFormat == .rgba8Unorm,
              RBDrawingStateGetDefaultColorSpace(storage.state) == .sRGB,
              opacity.isFinite, (0...1).contains(opacity),
              RBDisplayList.Style.isFiniteInvertible(transform),
              item.canRenderImage(options: .init(transform: transform, pixels: .identity,
                  opacity: 1, viewport: viewport)) else { return false }
        let builder = storage.destinationList.builder
        let coverage = item.coverage
        item.fill = item.fill.copy(in: builder.heap)
        item.alpha = Float16(opacity)
        item.blendMode = blendMode
        item.transform = transform
        item.clip = RBDisplayList.CachedTransform(builder: builder)
            .transformClip(storage.state.pointee.clip)
        item.recording = .init(state: DrawingState(self),
            contents: .fill(path, .init(storage: .resolved(.fillImage(item.fill))), style),
            geometryBounds: path.boundingBoxOfPath)
        item.simplify(using: builder)
        guard item.coverage != coverage || item.transform != transform else { return false }
        guard case let .fill(path, shading, style) = item.contents else { return false }
        let bounds = item.coverage.bounds(transform: item.transform).cgRect
        guard var receiving = resolvingClips(item.clip, primitiveBounds: bounds) else { return true }
        // Reuse the compensated command when a destructive blend cannot use
        // the prepared root. The consumed coverage must not be masked again.
        receiving.transform = item.transform
        receiving.drawPreparedFill(path, shading: shading, style: style)
        return true
    }

    func drawPlaneRoot(shading: Shading, bounds: CGRect) -> Bool {
        let state = storage.state.pointee
        let preparesGradient = state.style.map { style in
            let flags = RBColorFilterFlags(options: style.filterOptions,
                                           isPremultiplied: style.isPremultipliedColorFilter)
            // The receiving copy can fold a single RGB-only function into
            // the stops without moving the Image clip onto the source paint.
            return style.next == nil && style.colorMatrixFunction?.test(.alphaIdentity, flags: flags) == true
        } ?? true
        if preparesGradient, state.clip != nil,
           state.maskTexture !== deviceResources.defaultMaskTexture,
           RBFill.Gradient.canRecord(shading) {
            // The plane owns the image clip, paint transform, opacity and blend.
            // Submit them together so coverage mixes with the receiving color.
            let command = RBDisplayList.Item.Recording(state: DrawingState(self),
                contents: .shading(shading, bounds), geometryBounds: bounds)
            let item = RBDisplayList.Item.make(recording: command, using: storage.destinationList.builder.heap)
            let source = RBDisplayList.Layer(flags: 0x100)
            source.appendItem(item)
            return layerReplayReceiver().drawPreparedRoot(source, sourceProfile: .init(rawValue: 0)) != .rejected
        }
        guard case let .color(color)? = shading.singleProperty else { return false }
        var coverage = RBCoverage.Primitive()
        coverage.kind = 1
        coverage.mode = 1
        coverage.rect = .infinite
        let paint = RecordedColor(color.resolveHDR(in: environment))
        let item = RBDisplayList.GenericItem(coverage: coverage, fill: RBFill.Color(value: paint),
                                             transform: .identity, clip: nil)
        return drawPreparedItem(item) {
            recordContentBounds(bounds, transparent: item.paintAlpha * Float16(opacity) == 0)
        }
    }
}
