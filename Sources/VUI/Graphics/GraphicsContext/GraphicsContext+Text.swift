//
//  File: GraphicsContext+Text.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

extension GraphicsContext {
    public struct ResolvedText {
        let resolved: ResolvedStyledText
        let shared: Storage.Shared
        public var shading: Shading = .foreground

        public func measure(in size: CGSize) -> CGSize {
            resolved.size(in: size)
        }

        public func measure(maxWidth: CGFloat? = nil, maxHeight: CGFloat? = nil) -> CGSize {
            measure(in: CGSize(width: maxWidth ?? .infinity, height: maxHeight ?? .infinity))
        }

        public func firstBaseline(in size: CGSize) -> CGFloat {
            resolved.firstBaseline(in: size)
        }

        public func lastBaseline(in size: CGSize) -> CGFloat {
            resolved.lastBaseline(in: size)
        }
    }

    public func draw(_ text: ResolvedText, in rect: CGRect) {
        guard !rect.isNull,
              let prepared = text.resolved.prepareDrawing(in: rect, with: rect.size,
                                                           applyingMarginOffsets: false) else { return }
        let drawing = prepared.source.makeDrawing(lineGlyphs: prepared.lines, layout: prepared.layout)
        draw(drawing, in: prepared.bounds, shading: text.shading, clipBounds: false)
    }

    func draw(_ text: ResolvedTextSource, in rect: CGRect) {
        draw(text, in: rect, shading: text.shading)
    }

    func draw(
        _ text: ResolvedTextSource,
        in rect: CGRect,
        shading: Shading,
        layoutProperties: TextLayoutProperties? = nil
    ) {
        let rect = rect.standardized
        if rect.isEmpty || rect.isNull { return }
        if shading.properties.isEmpty {
            fatalError("Invalid shading property!")
        }
        let drawing = text.makeDrawing(
            in: rect.size,
            layoutProperties: layoutProperties
        )
        draw(drawing, in: rect, shading: shading, clipBounds: false)
    }

    func draw(
        _ drawing: ResolvedTextSource.Drawing,
        in rect: CGRect,
        shading: Shading,
        snapOrigin: Bool = true,
        snappingOrigin: CGPoint? = nil,
        clipBounds: Bool = true,
        captureBackdrop: ((TextDrawing) -> Void)? = nil
    ) {
        let rect = rect.standardized
        if rect.isEmpty && clipBounds { return }
        if rect.isNull { return }

        if shading.properties.isEmpty {
            fatalError("Invalid shading property!")
        }
        if drawing.isEmpty { return }
        if captureBackdrop == nil, case let .backdrop(color) = shading.properties.first {
            var group = self
            if drawing.layout != nil && clipBounds { group.clip(to: Path(rect)) }
            group.drawBackdropText(color) { layer in
                var components: [TextDrawing] = []
                layer.draw(drawing, in: rect, shading: shading, snapOrigin: snapOrigin,
                           snappingOrigin: snappingOrigin, clipBounds: drawing.layout == nil && clipBounds,
                           captureBackdrop: { components.append($0) })
                return components
            }
            return
        }
        if let layout = drawing.layout {
            let layout = layout.placed(at: CGPoint(x: rect.minX + drawing.origin.x,
                                                  y: rect.minY + drawing.origin.y), shading: shading)
            var context = self
            if clipBounds { context.clip(to: Path(rect)) }
            for line in layout { context.draw(line, options: [], captureBackdrop: captureBackdrop) }
            return
        }
        func runShading(_ color: Color?) -> Shading {
            guard let color else { return shading }
            let resolved = color.resolve(in: environment)
            // Foreground placeholders select the caller's shading without
            // changing explicit run colors or decoration colors.
            if resolved.linearRed == -1 && resolved.linearGreen == -1 && resolved.linearBlue == -1 {
                return shading
            }
            return .color(color)
        }

        func drawComponent(_ contents: TextDrawing.Contents, shading: Shading,
                           glyphSource: RBGlyphSource? = nil) {
            // Decoration paths retain fractional line placement through rasterization.
            let componentSnapOrigin: Bool
            if case .decoration = contents { componentSnapOrigin = false }
            else { componentSnapOrigin = snapOrigin }
            var component = TextDrawing(contents: contents, origin: drawing.origin,
                scale: 1 / drawing.source.scaleFactor, frame: rect,
                snapOrigin: componentSnapOrigin, snappingOrigin: snappingOrigin,
                clipBounds: clipBounds)
            // The glyph service quantizes subpixel placement itself. Snapping
            // this affine first loses the fractional phase of subsequent glyphs.
            if let glyphSource, let placement = textDrawingPlacement(frame: rect, origin: drawing.origin,
                snapOrigin: false, snappingOrigin: snappingOrigin,
                clipBounds: clipBounds && recording == nil) {
                let basis = CGAffineTransform(translationX: placement.rect.minX + drawing.origin.x,
                    y: placement.rect.minY + drawing.origin.y)
                    .scaledBy(x: component.scale, y: component.scale)
                let source = RBGlyphSource(font: glyphSource.font, glyphs: glyphSource.glyphs,
                    positions: glyphSource.positions, transform: glyphSource.transform.concatenating(basis),
                    dilationVector: glyphSource.dilationVector,
                    shouldDrawBitmapRuns: glyphSource.shouldDrawBitmapRuns)
                component.glyphSource = source
                component.glyphBasis = source.transform
            }
            if let captureBackdrop, case .backdrop = shading.properties.first {
                captureBackdrop(component)
            } else {
                self.draw(component, shading: shading)
            }
        }
        for background in drawing.backgrounds {
            drawComponent(.background(background.frame), shading: .color(background.color))
        }
        for (lineIndex, line) in drawing.lineRanges.enumerated() {
            for batch in drawing.vectorBatches[line.vectorBatches] {
                drawComponent(.vectorGlyphs(batch.paths), shading: runShading(batch.foregroundColor))
            }
            var firstBatch = line.batches.lowerBound
            var submittedGlyphRuns: Set<Int> = []
            while firstBatch < line.batches.upperBound {
                let first = drawing.batches[firstBatch]
                if first.colorGlyphs {
                    firstBatch += 1
                    continue
                }
                var endBatch = firstBatch + 1
                while endBatch < line.batches.upperBound,
                      !drawing.batches[endBatch].colorGlyphs,
                      drawing.batches[endBatch].runIndex == first.runIndex,
                      drawing.batches[endBatch].foregroundColor == first.foregroundColor {
                    endBatch += 1
                }
                drawComponent(.glyphs(Array(drawing.batches[firstBatch..<endBatch])),
                    shading: runShading(first.foregroundColor),
                    glyphSource: drawing.glyphRuns[.init(line: lineIndex, run: first.runIndex)]?.source)
                submittedGlyphRuns.insert(first.runIndex)
                firstBatch = endBatch
            }
            for key in drawing.glyphRuns.keys.filter({ $0.line == lineIndex && !submittedGlyphRuns.contains($0.run) })
                .sorted(by: { $0.run < $1.run }) {
                let run = drawing.glyphRuns[key]!
                drawComponent(.glyphs([]), shading: runShading(run.foregroundColor), glyphSource: run.source)
            }
            let colorGlyphs = drawing.batches[line.batches].filter { $0.colorGlyphs }
            if !colorGlyphs.isEmpty || !line.attachments.isEmpty {
                drawComponent(.images(colorGlyphs, Array(drawing.attachments[line.attachments])), shading: .color(.white))
            }
            if !line.customAttachments.isEmpty,
               let placement = textDrawingPlacement(frame: rect, origin: drawing.origin,
                   snapOrigin: false, snappingOrigin: nil,
                   clipBounds: clipBounds && recording == nil) {
                // Attachments receive logical coordinates. Their emitted text
                // commands snap in the receiving coordinate space.
                for item in drawing.customAttachments[line.customAttachments] {
                    var context = self
                    if clipBounds { context.clip(to: Path(placement.rect)) }
                    var bounds = item.bounds
                    bounds.origin += placement.rect.origin + drawing.origin
                    item.attachment.draw(with: bounds, in: &context)
                }
            }
            for decoration in drawing.decorations[line.decorations] {
                drawComponent(.decoration(decoration), shading: runShading(decoration.foregroundColor))
            }
        }
        // Keep the layout frame even for offscreen text. Executed components
        // already account for their ink, including partial or failed paints.
        recordContentBounds(rect, transparent: recording == nil)
    }

    private func drawBackdropText(_ color: Color.ResolvedHDR,
                                  drawingFixedContent: (GraphicsContext) -> [TextDrawing]) {
        // Fixed-color runs and attachments form the text layer. The remaining
        // runs share a glyph mask before the caller's opacity and blend apply.
        drawLayer { layer in
            let components = drawingFixedContent(layer)
            guard !components.isEmpty else { return }
            layer.clipToLayer { mask in
                for component in components { mask.draw(component, shading: .color(.white)) }
            }
            layer.draw(shading: Shading(storage: .backdrop(color)), bounds: layer.clipBoundingRect)
        }
    }

    func draw(_ decorations: Text.Layout.Decorations, shading: Shading,
              captureBackdrop: ((TextDrawing) -> Void)? = nil) {
        for segment in decorations.segments {
            let color = segment.color
            let foreground = color.linearRed == -1 && color.linearGreen == -1 && color.linearBlue == -1
            for fragment in segment.fragments {
                let decoration = ResolvedTextSource.Drawing.Decoration(start: fragment.start, end: fragment.end,
                    lineWidth: segment.thickness, lineStyle: .single, dashes: segment.dashes,
                    dashPhase: fragment.start.x)
                let component = TextDrawing(contents: .decoration(decoration), origin: .zero, scale: 1,
                    frame: .zero, snapOrigin: false, snappingOrigin: nil, clipBounds: false)
                if foreground, let captureBackdrop, case .backdrop = shading.properties.first {
                    captureBackdrop(component)
                } else {
                    draw(component, shading: foreground ? shading : .color(Color(color)))
                }
            }
        }
    }

    // A component owns only the geometry/resources needed for its draw command.
    struct TextDrawing {
        enum Contents {
            case background(CGRect)
            case vectorGlyphs([Path])
            case glyphs([ResolvedTextSource.Drawing.Batch])
            case images([ResolvedTextSource.Drawing.Batch], [ResolvedTextSource.Drawing.Attachment])
            case decoration(ResolvedTextSource.Drawing.Decoration)
        }
        let contents: Contents
        let origin: CGPoint
        let scale: CGFloat
        let frame: CGRect
        let snapOrigin: Bool
        let snappingOrigin: CGPoint?
        let clipBounds: Bool
        var glyphSource: RBGlyphSource? = nil
        // Legacy batches keep their pixel placement; the typed Item stores
        // the corresponding font-space affine independently.
        var glyphBasis: CGAffineTransform? = nil

        var shadingBounds: CGRect {
            guard case let .decoration(decoration) = contents else { return frame }
            let transform = CGAffineTransform(translationX: frame.minX + origin.x,
                y: frame.minY + origin.y).scaledBy(x: scale, y: scale)
            let start = decoration.start.applying(transform)
            let end = decoration.end.applying(transform)
            return CGRect(x: min(start.x, end.x), y: min(start.y, end.y),
                width: abs(start.x - end.x), height: abs(start.y - end.y))
        }

        var bounds: CGRect { bounds(in: frame) }

        func bounds(in frame: CGRect) -> CGRect {
            var bounds = CGRect.null
            var clipped = true
            func include(_ batches: [ResolvedTextSource.Drawing.Batch]) {
                for batch in batches {
                    for vertex in batch.vertices {
                        let point = vertex.position
                        bounds = bounds.union(CGRect(origin: point, size: .zero))
                    }
                }
            }
            switch contents {
            case let .background(rect):
                bounds = rect
                clipped = false
            case let .vectorGlyphs(paths):
                for path in paths { bounds = bounds.union(path.boundingBoxOfPath) }
            case let .glyphs(batches):
                include(batches)
            case let .images(batches, attachments):
                include(batches)
                for attachment in attachments { bounds = bounds.union(attachment.frame) }
            case let .decoration(decoration):
                let start = decoration.start
                let end = decoration.end
                bounds = CGRect(x: min(start.x, end.x), y: min(start.y, end.y),
                    width: abs(start.x - end.x), height: abs(start.y - end.y))
                    .insetBy(dx: -decoration.lineWidth / 2, dy: -decoration.lineWidth / 2)
                clipped = false
            }
            bounds = bounds.applying(CGAffineTransform(translationX: frame.minX + origin.x,
                y: frame.minY + origin.y).scaledBy(x: scale, y: scale))
            return clipped && clipBounds ? bounds.intersectionBounds(frame) : bounds
        }
    }

    private func textDrawingPlacement(frame: CGRect, origin: CGPoint,
        snapOrigin: Bool, snappingOrigin: CGPoint?, clipBounds: Bool
    ) -> (rect: CGRect, scissor: ScissorRect?)? {
        var rect = frame
        var scissorRect: ScissorRect? = nil
        if snapOrigin || clipBounds {
            let transform = self.transform
                .concatenating(CGAffineTransform(
                    translationX: self.contentOffset.x,
                    y: self.contentOffset.y))
                .concatenating(CGAffineTransform(
                    scaleX: self.contentScaleFactor,
                    y: self.contentScaleFactor))

            if snapOrigin {
                let anchor = snappingOrigin ?? (rect.origin + origin)
                let relativeOffset = rect.origin + origin - anchor
                var pixelOrigin = anchor.applying(transform)
                pixelOrigin.x.round()
                pixelOrigin.y.round()
                rect.origin = pixelOrigin.applying(transform.inverted()) + relativeOffset - origin
            }
            if clipBounds {
                let tl = CGPoint(x: rect.minX, y: rect.minY).applying(transform)
                let tr = CGPoint(x: rect.maxX, y: rect.minY).applying(transform)
                let bl = CGPoint(x: rect.minX, y: rect.maxY).applying(transform)
                let br = CGPoint(x: rect.maxX, y: rect.maxY).applying(transform)
                let minX = min(tl.x, tr.x, bl.x, br.x)
                let maxX = max(tl.x, tr.x, bl.x, br.x)
                let minY = min(tl.y, tr.y, bl.y, br.y)
                let maxY = max(tl.y, tr.y, bl.y, br.y)
                
                if minX >= self.viewport.maxX { return nil }
                if minY >= self.viewport.maxY { return nil }
                if maxX <= self.viewport.minX { return nil }
                if maxY <= self.viewport.minY { return nil }
                
                let x1 = max(Int(floor(minX)), Int(self.viewport.minX))
                let y1 = max(Int(floor(minY)), Int(self.viewport.minY))
                let x2 = min(Int(ceil(maxX)), Int(self.viewport.maxX))
                let y2 = min(Int(ceil(maxY)), Int(self.viewport.maxY))
                if x1 >= x2 || y1 >= y2 { return nil }
                
                scissorRect = ScissorRect(x: x1, y: y1,
                                          width: x2 - x1, height: y2 - y1)
            }
        }

        return (rect, scissorRect)
    }

    // Resolve a single antialiased rectangle against the outline. Compound
    // clips, effects and other masks keep their existing coverage.
    var vectorGlyphClip: RBDisplayList.ClipNode? {
        guard blendMode == .normal, storage.state.pointee.style == nil,
              storage.state.pointee.maskTexture != nil,
              let clip = storage.state.pointee.clip, clip.next == nil,
              let primitive = clip.clip as? RBDisplayList.GenericClip<RBCoverage.Primitive>,
              primitive.mode == 0, primitive.alpha == 1,
              primitive.coverage.kind == 2, primitive.coverage.mode == 0 else { return nil }
        return clip
    }

    func draw(_ drawing: TextDrawing, shading: Shading) {
        var shading = shading
        if drawing.glyphSource != nil, case .foreground = shading.storage,
           case let .color(color)? = shading.resolve(in: storage, levels: 1) {
            // Resolve the receiving paint without replacing the run's coverage.
            shading = .color(Color(color))
        }
        if case let .backdrop(color) = shading.properties.first {
            switch drawing.contents {
            case .glyphs, .vectorGlyphs:
                drawBackdropText(color) { _ in [drawing] }
                return
            default:
                break
            }
        }
        if drawGradientGlyphRoot(drawing, shading: shading) { return }
        if recording != nil, record(bounds: drawing.bounds, .text(drawing, shading)) { return }
        if storage.state.pointee.style != nil, drawWithExtendedFilterInput(bounds: drawing.bounds,
            content: { $0.draw(drawing, shading: shading) }) { return }
        if drawGlyphRoot(drawing, shading: shading) { return }
        guard let placement = textDrawingPlacement(frame: drawing.frame, origin: drawing.origin,
            snapOrigin: drawing.snapOrigin, snappingOrigin: drawing.snappingOrigin,
            clipBounds: drawing.clipBounds) else { return }
        let rect = placement.rect
        let scale = drawing.scale
        let offset = rect.origin + drawing.origin
        let transform = CGAffineTransform(translationX: offset.x, y: offset.y)
            .scaledBy(x: scale, y: scale)
        var glyphContext = self
        if case .vectorGlyphs = drawing.contents, let clip = vectorGlyphClip {
            // Layer.append tests the original outline bounds before clipping.
            // A mask over an already contained edge would attenuate it twice.
            let ink = RBRect(drawing.bounds(in: rect)).applying(self.transform)
            let retained = clip.clip.contains(ink) ? nil : clip
            guard let receiver = resolvingClips(retained, primitiveBounds: ink.cgRect) else { return }
            glyphContext = receiver
        }
        var glyphShading = shading
        var glyphColor: Color.Resolved?
        switch drawing.contents {
        case .glyphs, .vectorGlyphs:
            if storage.state.pointee.style == nil,
               glyphContext.storage.state.pointee.maskTexture == nil,
               blendMode == .normal, opacity.isFinite, (0...1).contains(opacity),
               case let .color(color) = resolvedDrawingShading(shading, bounds: rect).properties.first {
                var resolved = color.resolve(in: environment)
                if resolved.opacity.isFinite, (0...1).contains(resolved.opacity) {
                    // Resolve command opacity with the fill before rasterization.
                    // Applying it to a quantized intermediate changes overlap edges.
                    resolved.opacity *= Float(opacity)
                    glyphColor = resolved
                    glyphShading = .color(Color(resolved))
                    if opacity != 1 { glyphContext.opacity = 1 }
                }
            }
        default:
            break
        }
        var hasDrawnGlyphs = false
        switch drawing.contents {
        case let .background(frame):
            fill(Path(frame.applying(transform)), with: shading)
        case let .vectorGlyphs(paths):
            func drawPath(_ path: Path) -> Bool {
                let geometry = glyphContext.pathGeometryScratch.makeGeometry(
                    path: path,
                    transform: glyphContext.transform.concatenating(glyphContext.viewTransform),
                    pathTransform: transform,
                    viewport: glyphContext.viewport)
                if glyphContext.isSourceGeometryOutsideDestination(geometry.vertices) { return true }
                let prepared = glyphContext.prepareShadingForDrawing(glyphShading, bounds: rect)
                guard let pass = glyphContext.beginRenderPass(enableStencil: true,
                    enableMSAA: !environment.disableMSAA) else { return false }
                let placementScissor = placement.scissor.map(glyphContext.clippedSourceScissor)
                if let placementScissor { pass.encoder.setScissorRect(placementScissor) }
                if glyphContext.drawingBackend.encodeStencilPathFillCommand(renderPass: pass, geometry: geometry),
                   glyphContext.encodeShadingBoxCommand(
                       renderPass: pass, resolvedShading: prepared.shading,
                       preparedImages: prepared.images,
                       stencil: .testNonZero, blendState: .opaque, bounds: rect) {
                    guard glyphContext.drawingBackend.endSourcePass(
                        pass, scissor: placementScissor ?? glyphContext.sourceScissorRect,
                        target: glyphContext.sourceTexture) else { return false }
                    let coverage = SourceCoverage.fill(path.applying(transform),
                        FillStyle(antialiased: !environment.disableMSAA), scissor: placement.scissor)
                    guard glyphContext.drawSource(coverage: coverage) else { return false }
                    hasDrawnGlyphs = true
                    return true
                } else {
                    pass.end()
                    return false
                }
            }
            if glyphColor?.opacity == 1 {
                // Opaque glyph edges composite in submission order, including
                // coincident outlines. Translucent fills retain one coverage group.
                var failed = false
                for path in paths {
                    if !drawPath(path) { failed = true }
                }
                if failed && !hasDrawnGlyphs { return }
            } else {
                var path = Path()
                for glyph in paths { path.addPath(glyph) }
                guard drawPath(path) else { return }
            }
        case let .glyphs(batches):
            let color: BackendColor
            if let glyphColor, glyphColor.opacity == 1 {
                color = Color(glyphColor).backendColor(in: environment)
            } else {
                color = .white
            }
            let vertices = glyphContext.textVertices(batches: batches, transform: transform, color: color)
            // The full-target fill must preserve transparent mask pixels. Keep
            // unknown paints and extended/nonfinite colors on the existing path.
            if case let .color(color) = glyphShading.properties.first,
               let constant = color.provider.as(ResolvedColorProvider.self),
               [constant.color.linearRed, constant.color.linearGreen,
                constant.color.linearBlue, constant.color.opacity].allSatisfy({ (0...1).contains($0) }),
               glyphContext.isSourceGeometryOutsideDestination(vertices.flatMap { $0.map(\.position) }) {
                break
            }
            if let glyphColor, glyphColor.opacity == 1 {
                guard let pass = glyphContext.beginRenderPassBackdropTarget() else { return }
                // A pixel-aligned clip can restrict the original draw without
                // quantizing glyph coverage through an intermediate texture.
                if let scissor = placement.scissor.map(glyphContext.clippedSourceScissor) ?? glyphContext.sourceScissorRect {
                    pass.encoder.setScissorRect(scissor)
                }
                hasDrawnGlyphs = glyphContext.encodeDrawTextCommand(
                    renderPass: pass, batches: batches, vertices: vertices, colorGlyphs: false) > 0
                pass.end()
            } else {
                let prepared = glyphContext.prepareShadingForDrawing(glyphShading, bounds: rect)
                guard let pass = glyphContext.beginRenderPass(enableStencil: false) else { return }
                if let scissor = placement.scissor { pass.encoder.setScissorRect(glyphContext.clippedSourceScissor(scissor)) }
                let coverageBlend: BlendState? = glyphColor == nil ? nil : BlendState(
                    sourceBlendFactor: .one, destinationBlendFactor: .one,
                    blendOperation: .max, writeMask: .alpha)
                let encoded = glyphContext.encodeDrawTextCommand(renderPass: pass, batches: batches, vertices: vertices,
                    colorGlyphs: false, blendState: coverageBlend)
                let fillBlend = glyphColor == nil ? BlendState.multiply : BlendState(
                    sourceRGBBlendFactor: .destinationAlpha, sourceAlphaBlendFactor: .destinationAlpha)
                // The white coverage mask is not a source until every batch
                // and its paint have encoded successfully.
                let painted = encoded > 0 && encoded == batches.count && glyphContext.encodeShadingBoxCommand(
                    renderPass: pass, resolvedShading: prepared.shading,
                    preparedImages: prepared.images,
                    stencil: .ignore, blendState: fillBlend, bounds: rect,
                    solidColorBounds: glyphContext.bitmapShadingBounds(vertices, color: glyphColor))
                pass.end()
                guard painted,
                      glyphContext.drawSource(coverage: .glyphs(batches, vertices, placement.scissor)) else { return }
                hasDrawnGlyphs = true
            }
        case let .images(batches, attachments):
            var vertices = textVertices(batches: batches,
                                        transform: transform,
                                        color: .white)
            guard let pass = beginRenderPass(enableStencil: false) else { return }
            if let scissor = placement.scissor { pass.encoder.setScissorRect(clippedSourceScissor(scissor)) }
            let encoded = encodeDrawTextCommand(renderPass: pass, batches: batches,
                                                vertices: vertices, colorGlyphs: true)
            guard encoded == batches.count else {
                pass.end()
                return
            }
            var hasImages = encoded > 0
            for attachment in attachments {
                let texture: Texture
                if let resource = attachment.resource {
                    guard let ready = drawingBackend.renderFrame.withQueueContext({
                        resource.texture(for: pass.encoder)
                    }) else { continue }
                    texture = ready
                } else {
                    guard let ready = attachment.texture else { continue }
                    texture = ready
                }
                guard encodeDrawTextureCommand(renderPass: pass, texture: texture,
                    frame: attachment.frame, transform: transform, textureFrame: attachment.textureFrame,
                    textureTransform: .identity, blendState: .opaque, color: .white) else { continue }
                hasImages = true
                if needsSourceCoverage {
                    let rect = attachment.frame
                    let mapping = transform.concatenating(self.transform).concatenating(viewTransform)
                    let points = [CGPoint(x: rect.minX, y: rect.maxY), CGPoint(x: rect.minX, y: rect.minY),
                        CGPoint(x: rect.maxX, y: rect.maxY), CGPoint(x: rect.maxX, y: rect.maxY),
                        CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY)]
                    vertices.append(points.map {
                        _Vertex(position: Vector2($0).applying(mapping).float2,
                                texcoord: (0, 0),
                                color: (1, 1, 1, 1))
                    })
                }
            }
            pass.end()
            guard hasImages, drawSource(coverage: .quads(vertices, placement.scissor)) else { return }
        case let .decoration(decoration):
            var path = Path()
            path.move(to: decoration.start.applying(transform))
            path.addLine(to: decoration.end.applying(transform))
            let width = decoration.lineWidth * scale
            stroke(path, with: shading, style: StrokeStyle(lineWidth: width, lineCap: .butt,
                dash: decoration.dashPattern(lineWidth: width), dashPhase: decoration.dashPhase * scale))
        }
        switch drawing.contents {
        case .glyphs, .vectorGlyphs:
            // Direct drawing reports the placed frame. An isolated layer
            // receives the actual ink, including overhangs and zero advances.
            let bounds = (drawingBackend.copiesLayerContents || rect.isEmpty) ? drawing.bounds(in: rect) : rect
            recordContentBounds(bounds, transparent: !hasDrawnGlyphs ||
                glyphColor?.opacity == 0 || isTransparentNormalSource(glyphShading))
        case .images:
            let bounds = (drawingBackend.copiesLayerContents || rect.isEmpty) ? drawing.bounds(in: rect) : rect
            recordContentBounds(bounds)
        case .background, .decoration:
            // Their fill/stroke command already classified its contribution.
            recordContentBounds(rect, transparent: true)
        }
    }

    func bitmapShadingBounds(_ batches: [[_Vertex]], color: Color.Resolved?) -> CGRect? {
        guard let color, color.opacity < 1,
              [color.linearRed, color.linearGreen, color.linearBlue, color.opacity]
                .allSatisfy({ (0...1).contains($0) }),
              viewport.width > 0, viewport.height > 0,
              [viewport.minX, viewport.minY, viewport.maxX, viewport.maxY]
                .allSatisfy(\.isFinite) else { return nil }
        var minX = Float.infinity
        var minY = Float.infinity
        var maxX = -Float.infinity
        var maxY = -Float.infinity
        for vertices in batches {
            for vertex in vertices {
                let (x, y) = vertex.position
                guard x.isFinite, y.isFinite else { return nil }
                minX = min(minX, x)
                minY = min(minY, y)
                maxX = max(maxX, x)
                maxY = max(maxY, y)
            }
        }
        guard minX <= maxX, minY <= maxY else { return nil }

        // Bound the complete uploaded coverage group, never its logical frame.
        // Round outwards in device space and retain a pixel for raster edges.
        // The source was cleared in full; zero-coverage pixels stay zero without
        // shading, including hidden RGB. Coverage draws and quantization remain.
        let x0 = max(viewport.minX, floor((CGFloat(minX) + 1) * viewport.width * 0.5 + viewport.minX) - 1)
        let x1 = min(viewport.maxX, ceil((CGFloat(maxX) + 1) * viewport.width * 0.5 + viewport.minX) + 1)
        let y0 = max(viewport.minY, floor((1 - CGFloat(maxY)) * viewport.height * 0.5 + viewport.minY) - 1)
        let y1 = min(viewport.maxY, ceil((1 - CGFloat(minY)) * viewport.height * 0.5 + viewport.minY) + 1)
        guard x0 < x1, y0 < y1 else { return nil }
        return CGRect(x: (x0 - viewport.minX) * 2 / viewport.width - 1,
            y: 1 - (y1 - viewport.minY) * 2 / viewport.height,
            width: (x1 - x0) * 2 / viewport.width,
            height: (y1 - y0) * 2 / viewport.height)
    }

    public func resolve(_ text: Text) -> ResolvedText {
        guard let resolved = text._resolveStyledText(
            context: self, referenceDate: Date(), archiveOptions: .init(),
            features: [], sizeFitting: false, options: .foregroundKeyColor
        ) else {
            fatalError("A graphics text context must resolve every attachment.")
        }
        resolved.layoutProperties.sizeFitting = false
        if let alignment = resolved.resolvedText?.resolvedProperties?.multilineTextAlignment {
            resolved.layoutProperties.multilineTextAlignment = alignment
        }
        return ResolvedText(resolved: resolved, shared: storage.shared)
    }

    public func draw(_ text: ResolvedText,
                     at point: CGPoint,
                     anchor: UnitPoint = .center) {
        let size = text.measure()
        let origin = CGPoint(x: point.x - size.width * anchor.x,
                             y: point.y - size.height * anchor.y)
        draw(text, in: CGRect(origin: origin, size: size))
    }

    public func draw(_ text: Text, in rect: CGRect) {
        draw(resolve(text), in: rect)
    }
    
    public func draw(_ text: Text, at point: CGPoint, anchor: UnitPoint = .center) {
        draw(resolve(text), at: point, anchor: anchor)
    }

    // This method takes a glyph and frame in the pixel space coordinate system
    // as parameters to the closure.
    func forEachGlyph(in lineGlyphs: [ResolvedTextSource.LineGlyphs],
                      callback: (_: ResolvedTextSource.Glyph, _:CGPoint)->Void) {
        ResolvedTextSource.forEachGlyph(in: lineGlyphs, callback: callback)
    }

    func encodeDrawTextCommand(renderPass: RenderCommandPass,
                               batches: [ResolvedTextSource.Drawing.Batch],
                               transform: CGAffineTransform,
                               color: BackendColor,
                               colorGlyphs: Bool,
                               blendState: BlendState? = nil) -> Int {
        encodeDrawTextCommand(renderPass: renderPass, batches: batches,
            vertices: textVertices(batches: batches, transform: transform, color: color),
            colorGlyphs: colorGlyphs, blendState: blendState)
    }

    func textVertices(batches: [ResolvedTextSource.Drawing.Batch],
                      transform: CGAffineTransform, color: BackendColor) -> [[_Vertex]] {
        let c = color.float4
        let transform = transform
            .concatenating(self.transform)
            .concatenating(self.viewTransform)

        return batches.map { batch in
            batch.vertices.map { vertex in
                _Vertex(
                    position: Vector2(vertex.position).applying(transform).float2,
                    texcoord: vertex.texcoord,
                    color: c
                )
            }
        }
    }

    func encodeDrawTextCommand(renderPass: RenderCommandPass,
                               batches: [ResolvedTextSource.Drawing.Batch],
                               vertices: [[_Vertex]], colorGlyphs: Bool,
                               blendState: BlendState? = nil) -> Int {
        assert(batches.count == vertices.count)
        var encoded = 0
        for (batch, vertices) in zip(batches, vertices) {
            let shader: _Shader = colorGlyphs ? .image : .rcImage
            let blendState: BlendState = blendState ?? (colorGlyphs
                ? .premultipliedAlphaBlend
                : .alphaBlend)
            if encodeDrawCommand(
                renderPass: renderPass,
                shader: shader,
                stencil: .ignore,
                vertices: vertices,
                texture: batch.texture,
                blendState: blendState
            ) {
                encoded += 1
            }
        }
        return encoded
    }
}
