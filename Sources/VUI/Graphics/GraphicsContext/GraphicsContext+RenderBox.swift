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
                          fromSingleColorFunctionSource: Bool = false) -> Bool {
        let receiverClip = storage.state.pointee.clip
        // An explicitly reset raster mask supersedes the retained clip.
        guard recording == nil, layer.firstFilter == nil, storage.state.pointee.style == nil,
              storage.state.pointee.maskTexture !== deviceResources.defaultMaskTexture,
              storage.state.pointee.maskTexture == nil || receiverClip != nil,
              storage.state.pointee.clipScissorRect == nil || receiverClip != nil,
              RBDrawingStateGetDefaultColorSpace(storage.state) == .sRGB,
              blendMode == .normal, !drawingBackend.copiesLayerContents,
              !drawingBackend.discardsColor else { return false }
        // Consumed color Styles retain a per-command target transition. Batch
        // promotion here would change the precision of preceding commands.
        let profiledSource = sourceProfile.map { $0.rawValue != 0 } == true
        let singleColorSource = (profiledSource || fromSingleColorFunctionSource) && layer.permitsSingleColorFunctionSource
        guard singleColorSource || !layer.items.contains(where: { $0.recording?.preservesColorFunctionRange == true })
        else { return false }
        let target = renderTargets.backdrop
        let receiving = CGRect(x: Int(viewport.minX), y: Int(viewport.minY),
                               width: Int(viewport.width), height: Int(viewport.height))
            .intersectionBounds(CGRect(x: 0, y: 0, width: target.width, height: target.height))
        guard !receiving.isEmpty, !receiving.isNull,
              target.width <= Int(Int32.max), target.height <= Int(Int32.max) else { return false }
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
                .concatenating(CGAffineTransform(translationX: viewport.minX, y: viewport.minY))
        } else {
            pixels = viewTransform.concatenating(CGAffineTransform(
                a: viewport.width * 0.5, b: 0, c: 0, d: -viewport.height * 0.5,
                tx: viewport.midX, ty: viewport.midY))
        }
        let options = RBDisplayList.RenderingOptions(transform: transform, pixels: pixels,
            opacity: opacity, viewport: receiving, receiverClip: receiverClip)
        let bounds = RBBounds(RBRect(receiving))
        finish()
        let backend = drawingBackend
        let params = RBRenderParams(frame: backend.renderFrame, commandBuffer: backend.commandBuffer,
            deviceResources: backend.deviceResources, uploadBufferArena: backend.uploadBufferArena,
            format: target.pixelFormat, size: SIMD2(Int32(target.width), Int32(target.height)),
            colorSpace: renderTargets.colorSpace, workingColorSpace: renderTargets.colorSpace)
        let renderable = RBDisplayList.Renderable(layer: layer, options: options, bounds: bounds, origin: bounds.origin)
        var receivingInfo: RBColorInfo?
        var receivingFormat = target.pixelFormat
        guard let rendered = RBDisplayList.render(renderable, params: params,
            sourceProfile: sourceProfile, prepareTarget: { info in
                // Receiving copies rebuild metadata from their prepared paints.
                // Select storage after that copy; allocate only once the task
                // has passed admission and asks for its output texture.
                receivingInfo = info
                if let info, info.flags & 2 != 0 { receivingFormat = .rgba16Float }
                let receiving = backend.renderTargets.backdrop
                return RBRenderParams(frame: backend.renderFrame, commandBuffer: backend.commandBuffer,
                    deviceResources: backend.deviceResources, uploadBufferArena: backend.uploadBufferArena,
                    format: receivingFormat, size: SIMD2(Int32(receiving.width), Int32(receiving.height)),
                    colorSpace: backend.renderTargets.colorSpace, workingColorSpace: backend.renderTargets.colorSpace)
            }, textureFactory: {
                if receivingFormat == .rgba16Float, !backend.preserveExtendedColor() { return nil }
                return backend.renderTargets.backdrop
            }) else {
            return false
        }
        guard rendered else {
            Log.error("Failed to render prepared root layer.")
            // Encoding can have begun. Replaying it again would duplicate
            // partially submitted translucent commands.
            return true
        }
        if let receivingInfo { backend.colorInfo.include(receivingInfo) }
        if !recordsContentBounds { return true }
        var metadata = self
        metadata.copyOnWrite()
        for item in layer.items {
            if sourceProfile?.rawValue == 0, item.hasNoEffect() { continue }
            let paintAlpha: Float16
            if let item = item as? RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Color> {
                paintAlpha = Float16(item.fill.value.components.w)
            } else if let item = item as? RBDisplayList.GenericItem1<RBCoverage.Stroke<RBCoverage.StrokeablePath>, RBFill.Color> {
                paintAlpha = Float16(item.fill.value.components.w)
            } else if let item = item as? RBDisplayList.GenericItem1<RBCoverage.Glyphs, RBFill.Color> {
                paintAlpha = Float16(item.fill.value.components.w)
            } else if let item = item as? RBDisplayList.GenericItem1<RBCoverage.Path, RBFill.Color> {
                paintAlpha = Float16(item.fill.value.components.w)
            } else if let item = item as? RBDisplayList.GenericItem1<RBCoverage.Path, RBFill.Gradient> {
                paintAlpha = Float16(item.fill.stopStorage.map { $0.color.w }.max() ?? 0)
            } else if let item = item as? RBDisplayList.GenericItem1<RBCoverage.Stroke<RBCoverage.StrokeablePath>, RBFill.Gradient> {
                paintAlpha = Float16(item.fill.stopStorage.map { $0.color.w }.max() ?? 0)
            } else if let item = item as? RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Gradient> {
                paintAlpha = Float16(item.fill.stopStorage.map { $0.color.w }.max() ?? 0)
            } else if let item = item as? RBDisplayList.GenericItem1<RBCoverage.Path, RBFill.Image> {
                paintAlpha = item.fill.tint.w
            } else if let item = item as? RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Image> {
                paintAlpha = Float16(item.fill.tint.w)
            } else if item is RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Custom>
                || item is RBDisplayList.GenericItem1<RBCoverage.Stroke<RBCoverage.StrokeablePath>, RBFill.Custom>
                || item is RBDisplayList.GenericItem1<RBCoverage.Path, RBFill.Custom> {
                paintAlpha = 1
            } else if item is RBDisplayList.LayerItem {
                paintAlpha = 1
            } else {
                preconditionFailure("Prepared content bounds require their admitted paint.")
            }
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
            let alpha = paintAlpha * (item.alpha * Float16(opacity))
            metadata.recordContentBounds(bounds, transparent: alpha == 0)
        }
        return true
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
                                               transform: context.transform)
        pass.end()
        guard encoded else { return }
        let input = color.w == 0 ? SIMD4<Float>.zero : SIMD4(
            color.x / color.w, color.y / color.w, color.z / color.w, color.w)
        context.drawSource(primitive: primitive, colorOperations: true,
                           colorInput: input,
                           sourceBounds: primitive.bounds(transform: context.transform))
        context.recordContentBounds(item.coverage.bounds(transform: .identity).cgRect,
                                    transparent: color.w == 0)
    }

    func drawCustomRoot(_ path: Path, shading: Shading, style: FillStyle) -> Bool {
        guard case .resolved(.shader) = shading.storage else { return false }
        var state = DrawingState(self)
        state.transform = .identity
        state.opacity = 1
        state.clip = nil
        state.style = nil
        let item = RBDisplayList.Item.make(recording: .init(state: state,
            contents: .fill(path, shading, style), geometryBounds: path.boundingBoxOfPath),
            using: storage.destinationList.builder.heap)
        guard item is RBDisplayList.GenericItem<RBCoverage.Primitive, RBFill.Custom>
            || item is RBDisplayList.GenericItem<RBCoverage.Path, RBFill.Custom> else { return false }
        let layer = RBDisplayList.Layer(flags: 0x100)
        layer.appendItem(item)
        guard drawPreparedRoot(layer, recordsContentBounds: false) else { return false }
        recordContentBounds(path.boundingBoxOfPath, transparent: Float16(opacity) == 0)
        return true
    }

    func drawStrokeRoot(_ path: Path, shading: Shading, style: StrokeStyle,
                        isAntialiased: Bool, primitiveIsAntialiased: Bool, bounds: CGRect) -> Bool {
        let custom: Bool
        if case .resolved(.shader) = shading.storage { custom = true }
        else { custom = false }
        if !custom, storage.state.pointee.clip != nil,
           !storage.state.pointee.clip!.isRectangular { return false }
        var state = DrawingState(self)
        state.transform = .identity
        state.opacity = 1
        state.clip = nil
        state.style = nil
        var recording = RBDisplayList.Item.Recording(state: state,
            contents: .stroke(path, shading, style, isAntialiased: isAntialiased,
                              primitiveIsAntialiased: primitiveIsAntialiased), geometryBounds: bounds)
        if shading.properties.count == 1, case let .color(color) = shading.properties[0] {
            recording.color = RecordedColor(color.resolveHDR(in: environment))
        } else if case let .resolved(.fillColor(paint)) = shading.storage {
            recording.color = paint.value
        }
        let item = RBDisplayList.Item.make(recording: recording,
            using: storage.destinationList.builder.heap, source: storage.shared.shape)
        let paintAlpha: Float16
        if let value = item as? RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Color> {
            if value.coverage.kind == 0 { return true }
            paintAlpha = Float16(value.fill.value.components.w)
        } else if let value = item as? RBDisplayList.GenericItem1<RBCoverage.Stroke<RBCoverage.StrokeablePath>, RBFill.Color> {
            paintAlpha = Float16(value.fill.value.components.w)
        } else if let value = item as? RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Gradient> {
            if value.coverage.kind == 0 { return true }
            paintAlpha = value.fill.stopStorage.map { $0.color.w }.max() ?? 0
        } else if let value = item as? RBDisplayList.GenericItem1<RBCoverage.Stroke<RBCoverage.StrokeablePath>, RBFill.Gradient> {
            paintAlpha = value.fill.stopStorage.map { $0.color.w }.max() ?? 0
        } else if item is RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Custom> ||
                    item is RBDisplayList.GenericItem1<RBCoverage.Stroke<RBCoverage.StrokeablePath>, RBFill.Custom> {
            paintAlpha = 1
        } else { return false }
        let layer = RBDisplayList.Layer(flags: 0x100)
        layer.appendItem(item)
        var receiver = self
        if blendMode != .normal,
           storage.state.pointee.clip == nil || storage.state.pointee.clip!.isRectangular ||
            custom && blendMode == .copy {
            // The Item owns this blend while the receiver submits it once.
            receiver.blendMode = .normal
        }
        guard receiver.drawPreparedRoot(layer, recordsContentBounds: false) else { return false }
        recordContentBounds(item.bounds(flags: []).cgRect,
            transparent: paintAlpha * Float16(opacity) == 0)
        return true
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

    func drawGlyphRoot(_ drawing: TextDrawing, shading: Shading) -> Bool {
        guard drawing.glyphSource != nil, !drawing.clipBounds,
              case .glyphs = drawing.contents, storage.state.pointee.style == nil,
              shading.properties.count == 1, case let .color(color) = shading.properties[0]
        else { return false }
        var state = DrawingState(self)
        state.transform = .identity
        state.opacity = 1
        state.clip = nil
        state.style = nil
        var command = RBDisplayList.Item.Recording(state: state,
            contents: .text(drawing, shading), geometryBounds: drawing.bounds)
        command.color = RecordedColor(color.resolveHDR(in: environment))
        let item = RBDisplayList.Item.make(recording: command, using: storage.destinationList.builder.heap)
        guard item is RBDisplayList.GenericItem1<RBCoverage.Glyphs, RBFill.Color> else { return false }
        let layer = RBDisplayList.Layer(flags: 0x100)
        layer.appendItem(item)
        guard drawPreparedRoot(layer, recordsContentBounds: false) else { return false }
        recordContentBounds(drawing.bounds, transparent: command.color!.components.w * Float(opacity) == 0)
        return true
    }

    func drawPathRoot(_ path: Path, shading: Shading, style: FillStyle) -> Bool {
        guard case .path = path.storage else { return false }
        switch shading.storage {
        case .resolved(.fillGradient), .resolved(.fillColor), .resolved(.fillImage), .resolved(.tiledImage): break
        default:
            guard shading.properties.count == 1, case .color = shading.properties[0] else { return false }
        }
        var state = DrawingState(self)
        state.transform = .identity
        state.opacity = 1
        state.clip = nil
        state.style = nil
        var command = RBDisplayList.Item.Recording(state: state,
            contents: .fill(path, shading, style), geometryBounds: path.boundingBoxOfPath)
        if shading.properties.count == 1, case let .color(color) = shading.properties[0] {
            command.color = RecordedColor(color.resolveHDR(in: environment))
        } else if case let .resolved(.fillColor(paint)) = shading.storage {
            command.color = paint.value
        }
        let item = RBDisplayList.Item.make(recording: command, using: storage.destinationList.builder.heap)
        let alpha: Float16
        if let color = item as? RBDisplayList.GenericItem<RBCoverage.Path, RBFill.Color> {
            alpha = Float16(color.fill.value.components.w)
        } else if let gradient = item as? RBDisplayList.GenericItem<RBCoverage.Path, RBFill.Gradient> {
            alpha = gradient.fill.stopStorage.map { $0.color.w }.max() ?? 0
        } else if let image = item as? RBDisplayList.GenericItem<RBCoverage.Path, RBFill.Image> {
            alpha = image.fill.tint.w
        } else { return false }
        guard (item is RBDisplayList.GenericItem<RBCoverage.Path, RBFill.Image> ||
               item is RBDisplayList.GenericItem<RBCoverage.Path, RBFill.Gradient>) &&
            (storage.state.pointee.clip == nil || storage.state.pointee.clip!.isRectangular) ||
            item.canReceivePath(clip: storage.state.pointee.clip, transform: transform) else { return false }
        let layer = RBDisplayList.Layer(flags: 0x100)
        layer.appendItem(item)
        var receiver = self
        if blendMode != .normal, storage.state.pointee.clip == nil {
            // The Item already owns the blend. Submit it to the same ordinary
            // root receiver used by recorded commands without applying it twice.
            receiver.blendMode = .normal
        }
        guard receiver.drawPreparedRoot(layer, recordsContentBounds: false) else { return false }
        recordContentBounds(path.boundingBoxOfPath, transparent: alpha * Float16(opacity) == 0)
        return true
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
            let layer = RBDisplayList.Layer(flags: 0x100)
            layer.appendItem(item)
            var receiver = self
            if blendMode != .normal, storage.state.pointee.clip == nil {
                // The recorded Item retains the blend while the ordinary root
                // receives it without applying the outer blend a second time.
                receiver.blendMode = .normal
            }
            guard receiver.drawPreparedRoot(layer, recordsContentBounds: false) else { return false }
            let alpha = item.fill.stopStorage.map { $0.color.w }.max() ?? 0
            recordContentBounds(path.boundingBoxOfPath, transparent: alpha * Float16(opacity) == 0)
            return true
        }
        guard var coverage = RBCoverage.Primitive(path: path),
              shading.properties.count == 1, case let .color(color) = shading.properties[0] else { return false }
        coverage.mode = style.isAntialiased ? 0 : 1
        let paint = RecordedColor(color.resolveHDR(in: environment))
        let item = RBDisplayList.GenericItem(coverage: coverage, fill: RBFill.Color(value: paint),
                                             transform: .identity, clip: nil)
        var receiver = self
        if blendMode != .normal, storage.state.pointee.clip == nil {
            // Apply the blend to the covered primitive once, as in recorded drawing.
            item.blendMode = blendMode
            receiver.blendMode = .normal
        }
        let layer = RBDisplayList.Layer(flags: 0x100)
        layer.appendItem(item)
        guard receiver.drawPreparedRoot(layer, recordsContentBounds: false) else { return false }
        recordContentBounds(path.boundingBoxOfPath,
            transparent: Float16(paint.components.w) * Float16(opacity) == 0)
        return true
    }

    func drawImageRoot(_ path: Path, paint: RBFill.Image, style: FillStyle, imageRect: CGRect? = nil) -> Bool {
        guard var coverage = RBCoverage.Primitive(path: path) else { return false }
        if let imageRect { coverage.rect = RBRect(imageRect) }
        coverage.mode = style.isAntialiased ? 0 : 1
        let item = RBDisplayList.GenericItem(coverage: coverage, fill: paint, transform: .identity, clip: nil)
        let layer = RBDisplayList.Layer(flags: 0x100)
        layer.appendItem(item)
        if !drawPreparedRoot(layer, recordsContentBounds: false) {
            guard drawSimplifiedImage(item, path: path, style: style) else { return false }
        }
        recordContentBounds(path.boundingBoxOfPath, transparent: Float16(paint.tint.w) * Float16(opacity) == 0)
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
        guard case let .fill(path, shading, style) = item.contents,
              var receiving = resolvingClips(item.clip,
                  primitiveBounds: item.coverage.bounds(transform: item.transform).cgRect)
        else { return false }
        // Reuse the compensated command when a destructive blend cannot use
        // the prepared root. The consumed coverage must not be masked again.
        receiving.transform = item.transform
        receiving.drawPreparedFill(path, shading: shading, style: style)
        return true
    }

    func drawPlaneRoot(shading: Shading, bounds: CGRect) -> Bool {
        guard shading.properties.count == 1, case let .color(color) = shading.properties[0] else { return false }
        var coverage = RBCoverage.Primitive()
        coverage.kind = 1
        coverage.mode = 1
        coverage.rect = .infinite
        let paint = RecordedColor(color.resolveHDR(in: environment))
        let item = RBDisplayList.GenericItem(coverage: coverage, fill: RBFill.Color(value: paint),
                                             transform: .identity, clip: nil)
        let layer = RBDisplayList.Layer(flags: 0x100)
        layer.appendItem(item)
        guard drawPreparedRoot(layer, recordsContentBounds: false) else { return false }
        recordContentBounds(bounds, transparent: Float16(paint.components.w) * Float16(opacity) == 0)
        return true
    }
}
