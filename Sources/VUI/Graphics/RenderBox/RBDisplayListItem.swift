//
//  File: RBDisplayListItem.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation

protocol RBFillTransform {
    func copy(in heap: RBHeap.Storage) -> Self
    mutating func concat(_ transform: RBAffineTransform, in heap: RBHeap.Storage)
    var clipAlpha: Float? { get }
    mutating func replaceColor(_ color: RecordedColor)
    func minScale(transform: CGAffineTransform) -> Float
}

extension RBFillTransform {
    func copy(in heap: RBHeap.Storage) -> Self { self }
    var clipAlpha: Float? { nil }
    mutating func replaceColor(_ color: RecordedColor) {}
}

extension RBFill.Color: RBFillTransform {
    func minScale(transform: CGAffineTransform) -> Float { 0 }
    mutating func concat(_ transform: RBAffineTransform, in heap: RBHeap.Storage) {}
    var clipAlpha: Float? { Float(Float16(value.components.w)) }
    mutating func replaceColor(_ color: RecordedColor) { value = color }
}

extension RBFill.Gradient: RBFillTransform {
    func minScale(transform: CGAffineTransform) -> Float { 0 }
}

extension RBDisplayList {
    struct BoundsFlags: OptionSet {
        let rawValue: UInt8
    }

    class Item {
        enum Contents {
            case shading(GraphicsContext.Shading, CGRect)
            case fill(Path, GraphicsContext.Shading, FillStyle)
            case stroke(Path, GraphicsContext.Shading, StrokeStyle, isAntialiased: Bool,
                        primitiveIsAntialiased: Bool)
            case image(ImageDrawing, CGRect, FillStyle)
            case text(GraphicsContext.TextDrawing, GraphicsContext.Shading)
            case layer(any RBLayerExecutionContents, frame: CGRect?)
            case projectiveLayer(any RBLayerExecutionContents, ProjectionTransform, CGRect)
            case shaderLayer(any RBLayerExecutionContents, Shader.ResolvedShader, CGRect)
        }

        // Recorded commands are the execution adapter while individual payloads
        // move to typed coverage and paint. Prepared immediate items need no
        // command snapshot; both paths share the same clip/style ownership.
        struct Recording {
            var state: GraphicsContext.DrawingState
            var contents: Contents?
            var geometryBounds: CGRect
            var color: RecordedColor?
            // Consuming a color Style must preserve the command executor's
            // floating-point target requirement until the prepared task owns it.
            var preservesColorFunctionRange = false

            func retainImageResources(in heap: RBHeap.Storage) {
                // Recorded commands carry ready sources beside typed payloads.
                // Their receiving Contents owns the source independently.
                if case let .image(image, _, _) = contents, let source = image.texture {
                    heap.ownResource(source)
                } else if case let .resolved(shading) = shading?.storage,
                          let source = RBFill.imageResource(shading) {
                    heap.ownResource(source)
                }
            }
        }
        private var recordedCommand: Recording?
        var recording: Recording? {
            get { recordedCommand }
            set {
                // Factory inputs carry the complete state, but installed
                // commands use the Item header. Keeping those links here
                // would retain replaced source objects after receiving a copy.
                recordedCommand = newValue
                recordedCommand?.state.style = nil
                recordedCommand?.state.clip = nil
            }
        }
        var next: Item?
        var clip: ClipNode?
        var style: Style?
        var headerFlags: UInt16 = 0
        var alpha: Float16 = 1
        var blendMode: GraphicsContext.BlendMode = .normal

        var state: GraphicsContext.DrawingState {
            get {
                guard var state = recording?.state else {
                    preconditionFailure("This item has no recorded drawing state.")
                }
                state.clip = clip
                state.style = style
                state.blendMode = blendMode
                return state
            }
            set {
                precondition(recording != nil)
                recording!.state = newValue
                clip = newValue.clip
                style = newValue.style
                alpha = Float16(newValue.opacity)
                blendMode = newValue.blendMode
                updateRecording()
            }
        }
        var contents: Contents {
            get {
                guard let contents = recording?.contents else {
                    preconditionFailure("This item has no recorded command.")
                }
                return contents
            }
            set {
                recording!.contents = newValue
                updateRecording()
            }
        }
        var geometryBounds: CGRect {
            get { recording!.geometryBounds }
            set { recording!.geometryBounds = newValue }
        }
        var bounds: CGRect { styledBounds(style, flags: .init(rawValue: 5)).cgRect }
        var color: RecordedColor? {
            get { recording?.color }
            set {
                recording!.color = newValue
                updateRecording()
            }
        }

        init(clip: ClipNode? = nil) { self.clip = clip }

        init(state: GraphicsContext.DrawingState, contents: Contents, geometryBounds: CGRect) {
            recording = Recording(state: state, contents: contents, geometryBounds: geometryBounds)
            clip = state.clip
            style = state.style
            alpha = Float16(state.opacity)
            blendMode = state.blendMode
        }

        func bounds(flags: BoundsFlags) -> RBRect {
            // Recorded coverage families retain their command geometry until
            // their concrete coverage owner supplies the raw bounds virtual.
            precondition(recording != nil, "Bounds require a coverage owner or a recorded command.")
            if geometryBounds.isNull { return RBRect(.zero) }
            if geometryBounds.isInfinite { return .infinite }
            return RBRect(geometryBounds).applying(recording!.state.transform)
        }

        func render(_ state: RenderState, in pass: RBRenderPass, offset: SIMD2<Int32>,
                    masked: Bool, blend: RBBlendFunction) -> Bool {
            preconditionFailure("A prepared item requires its concrete render implementation.")
        }

        func prepare(_ state: RenderState) -> Bool { true }

        func hasNoEffect() -> Bool { false }

        // Unknown command metadata prevents whole-chain admission. It must
        // never be interpreted as an ordinary, zero-headroom paint.
        var colorInfo: RBColorInfo? { nil }

        func minScale() -> Float {
            preconditionFailure("Minimum scale requires a concrete item coverage and paint owner.")
        }

        @discardableResult
        func simplify(using builder: Builder) -> Item? { self }

        // Primitive items have no owned children. Concrete owners retire
        // children here; paint, header and resource storage are separate.
        func destroy() {}

        func styledBounds(_ style: Style?, flags: BoundsFlags) -> RBRect {
            if var style {
                var operations: RBListNode<Style>?
                while let next = style.next {
                    operations = RBListNode(value: style, next: operations)
                    style = next
                }
                return style.bounds(operations, item: self, flags: flags)
            }
            var bounds = bounds(flags: flags)
            if let clip { bounds.intersect(clip.bounds) }
            return bounds
        }

        static func make(recording: Recording, using heap: RBHeap.Storage) -> Item {
            let state = recording.state
            let typedPaintStyle = state.style == nil || state.style is ColorMatrixStyle
            let typedImageStyle = typedPaintStyle || state.style is FilterStyle<RBFilter.GaussianBlur>
            let item: Item
            if case let .text(drawing, shading) = recording.contents,
               case .glyphs = drawing.contents, let source = drawing.glyphSource,
               shading.properties.count == 1, case .color = shading.properties[0],
               let color = recording.color {
                let sourceHeap = RBHeap.Storage.make(inlineCapacity: 256)
                let coverage = source.makeCoverage(in: sourceHeap)
                item = GenericItem(coverage: coverage.copy(in: heap), fill: RBFill.Color(value: color),
                    transform: source.transform.concatenating(state.transform), clip: state.clip)
                withExtendedLifetime(sourceHeap) {}
            } else if case let .layer(contents, frame: nil) = recording.contents,
               contents.rootLayer != nil {
                item = LayerItem(contents: contents)
            } else if case let .stroke(path, shading, strokeStyle, isAntialiased, _) = recording.contents,
                      shading.properties.count == 1, case .color = shading.properties[0],
                      let color = recording.color,
                      let coverage = RBCoverage.Stroke<RBCoverage.StrokeablePath>(
                        path: path, style: strokeStyle, mode: isAntialiased ? 0 : 1, heap: heap),
                      !coverage.path.dash.isEmpty || !coverage.path.path.isSingleLine {
                item = GenericItem(coverage: coverage, fill: RBFill.Color(value: color),
                                   transform: state.transform, clip: state.clip)
            } else if case let .stroke(path, shading, strokeStyle, isAntialiased, primitiveIsAntialiased) = recording.contents,
                      case let .resolved(.shader(resolved, bounds)) = shading.storage,
                      let shader = resolved.rbShader,
                      var coverage = RBCoverage.Stroke<RBCoverage.StrokeablePath>(
                        path: path, style: strokeStyle, mode: isAntialiased ? 0 : 1, heap: heap) {
                // Line execution admission is separate from the shape mode
                // that its receiving Primitive must preserve.
                if coverage.path.path.isSingleLine { coverage.mode = primitiveIsAntialiased ? 0 : 1 }
                item = GenericItem(coverage: coverage,
                    fill: RBFill.Custom(closure: shader.closure,
                        bounds: RBRect(bounds.isNull ? path.boundingBoxOfPath : bounds),
                        flags: shader.options.contains(.dithersColor) ? 1 : 0),
                    transform: state.transform, clip: state.clip)
            } else if case let .shading(shading, _) = recording.contents, state.style == nil,
                      let paint = RBFill.Gradient.recording(shading, in: heap) {
                var coverage = RBCoverage.Primitive()
                coverage.kind = 1
                coverage.mode = 1
                coverage.rect = .infinite
                item = GenericItem(coverage: coverage, fill: paint,
                                   transform: state.transform, clip: state.clip)
            } else if case .shading = recording.contents, state.style == nil, let color = recording.color {
                var coverage = RBCoverage.Primitive()
                coverage.kind = 1
                coverage.mode = 1
                coverage.rect = .infinite
                item = GenericItem(coverage: coverage, fill: RBFill.Color(value: color),
                                   transform: state.transform, clip: state.clip)
            } else if case let .fill(path, shading, fillStyle) = recording.contents,
               shading.properties.count == 1, case .color = shading.properties[0],
               let color = recording.color, var coverage = RBCoverage.Primitive(path: path) {
                coverage.mode = fillStyle.isAntialiased ? 0 : 1
                item = GenericItem(coverage: coverage, fill: RBFill.Color(value: color),
                                   transform: state.transform, clip: state.clip)
            } else if case let .fill(path, shading, fillStyle) = recording.contents,
                      case .path = path.storage,
                      shading.properties.count == 1, case .color = shading.properties[0],
                      let color = recording.color {
                item = GenericItem(coverage: RBCoverage.Path(path: path, style: fillStyle),
                    fill: RBFill.Color(value: color), transform: state.transform, clip: state.clip)
            } else if case let .fill(path, shading, fillStyle) = recording.contents,
                      case .path = path.storage,
                      case let .resolved(.fillColor(paint)) = shading.storage {
                item = GenericItem(coverage: RBCoverage.Path(path: path, style: fillStyle),
                    fill: paint, transform: state.transform, clip: state.clip)
            } else if case let .fill(path, shading, fillStyle) = recording.contents, typedPaintStyle,
                      var coverage = RBCoverage.Primitive(path: path),
                      let paint = RBFill.Gradient.recording(shading, in: heap) {
                coverage.mode = fillStyle.isAntialiased ? 0 : 1
                item = GenericItem(coverage: coverage, fill: paint, transform: state.transform, clip: state.clip)
            } else if case let .fill(path, shading, fillStyle) = recording.contents, typedPaintStyle,
                      case .path = path.storage,
                      let paint = RBFill.Gradient.recording(shading, in: heap) {
                item = GenericItem(coverage: RBCoverage.Path(path: path, style: fillStyle),
                    fill: paint, transform: state.transform, clip: state.clip)
            } else if case let .fill(path, shading, fillStyle) = recording.contents, typedImageStyle,
                      case let .resolved(.fillImage(paint)) = shading.storage,
                      var coverage = RBCoverage.Primitive(path: path) {
                coverage.mode = fillStyle.isAntialiased ? 0 : 1
                item = GenericItem(coverage: coverage, fill: paint, transform: state.transform, clip: state.clip)
            } else if case let .fill(path, shading, fillStyle) = recording.contents, typedImageStyle,
                      case .path = path.storage,
                      let paint = RBFill.Image.recording(shading) {
                item = GenericItem(coverage: RBCoverage.Path(path: path, style: fillStyle),
                    fill: paint, transform: state.transform, clip: state.clip)
            } else if case let .fill(path, shading, fillStyle) = recording.contents,
                      case let .resolved(.shader(resolved, bounds)) = shading.storage,
                      let shader = resolved.rbShader,
                      var coverage = RBCoverage.Primitive(path: path) {
                coverage.mode = fillStyle.isAntialiased ? 0 : 1
                item = GenericItem(coverage: coverage,
                    fill: RBFill.Custom(closure: shader.closure,
                        bounds: RBRect(bounds.isNull ? path.boundingBoxOfPath : bounds),
                        flags: shader.options.contains(.dithersColor) ? 1 : 0),
                    transform: state.transform, clip: state.clip)
            } else if case let .fill(path, shading, fillStyle) = recording.contents,
                      case .path = path.storage,
                      case let .resolved(.shader(resolved, bounds)) = shading.storage,
                      let shader = resolved.rbShader {
                item = GenericItem(coverage: RBCoverage.Path(path: path, style: fillStyle),
                    fill: RBFill.Custom(closure: shader.closure,
                        bounds: RBRect(bounds.isNull ? path.boundingBoxOfPath : bounds),
                        flags: shader.options.contains(.dithersColor) ? 1 : 0),
                    transform: state.transform, clip: state.clip)
            } else if case let .image(image, rect, fillStyle) = recording.contents, typedImageStyle,
                      image.texture != nil, rect.width > 0, rect.height > 0,
                      image.shading == nil || image.shading.map({ if case .color = $0.storage { true } else { false } }) == true,
                      var coverage = RBCoverage.Primitive(path: Path(rect)) {
                coverage.rect = RBRect(rect)
                coverage.mode = fillStyle.isAntialiased ? 0 : 1
                let tint = image.tintColor(in: state.environment).float4
                let paint = RBFill.Image(image: image.image,
                    transform: RBFill.Image.imageTransform(image.image, in: rect),
                    tint: SIMD4(tint.0, tint.1, tint.2, tint.3), usesImageAlpha: image.shading != nil,
                    destinationRect: image.image.resizingInfo.map {
                        $0.mode == .tile || $0.capInsets != EdgeInsets()
                    } == true ? CGRect(x: 0, y: 0, width: rect.width / image.size.width,
                                      height: rect.height / image.size.height) : nil)
                item = GenericItem(coverage: coverage, fill: paint, transform: state.transform, clip: state.clip)
            } else {
                item = Item(clip: state.clip)
            }
            item.recording = recording
            if item is GenericItem1<RBCoverage.Glyphs, RBFill.Color>,
               case let .text(value, shading) = item.recording!.contents {
                var drawing = value
                drawing.glyphSource = nil
                item.recording!.contents = .text(drawing, shading)
            }
            if item is LayerItem {
                // The retained owner supplies the execution view. Do not keep
                // another command payload that can disagree with its layer.
                item.recording!.contents = nil
            }
            item.clip = state.clip
            item.style = state.style
            item.alpha = Float16(state.opacity)
            item.blendMode = state.blendMode
            recording.retainImageResources(in: heap)
            return item
        }

        func canAppendColorFunction(_ function: RBColorMatrixFn, flags: RBColorFilterFlags) -> Bool { false }

        func appendColorFunction(_ function: RBColorMatrixFn, flags: RBColorFilterFlags,
                                 using builder: Builder) -> Float {
            preconditionFailure("This item has no color function receiver.")
        }

        func updateRecording() {}

        func copy(using builder: Builder) -> Item {
            let copy = Item(state: state, contents: contents, geometryBounds: geometryBounds)
            copy.recording = recording
            copy.clip = clip
            copy.style = style
            copy.alpha = alpha
            copy.blendMode = blendMode
            recording?.retainImageResources(in: builder.heap)
            return copy
        }

        func applyTransform(_ transform: CachedTransform, applyingOuterState: Bool) {
            var includeOuter = applyingOuterState
            if includeOuter || style != nil { style = transform.transformStyle(style, clip: &includeOuter) }
            if includeOuter || clip != nil {
                clip = transform.transformClip(clip, includeOuter: includeOuter)
            }
            if recording != nil {
                // Layer children carry their own coordinates. Applying the
                // basis to the outer command too would transform them twice.
                if !(self is LayerItem) {
                    recording!.state.transform = transform.transformCTM(recording!.state.transform)
                }
                recording!.state.deviceClipBoundingRect = recording!.state.deviceClipBoundingRect
                    .applying(transform.clipTransform)
            }
        }

        var canMakeClip: Bool { false }

        var hasPrimitiveColorFilterInput: Bool {
            recording != nil && self is GenericItem1<RBCoverage.Primitive, RBFill.Color>
        }

        var hasSampledColorFilterInput: Bool {
            guard recording != nil else { return false }
            switch contents {
            case let .image(image, rect, _):
                return image.texture != nil && rect.width > 0 && rect.height > 0
            case let .shading(shading, _):
                switch shading.storage {
                case .gradient, .resolved(.gradient), .resolved(.fillGradient): break
                default: return false
                }
                guard let clip, clip.next == nil,
                      let imageClip = clip.clip as? LayerClip,
                      imageClip.mode == 0, imageClip.opacity == 1, imageClip.effect.isEmpty,
                      let source = imageClip.contents.singleItem,
                      source.style == nil, source.recording != nil,
                      case .image = source.contents else { return false }
                return source.hasSampledColorFilterInput
            default: return false
            }
        }

        func makeClip(using builder: Builder, alpha: Float, mode: UInt8,
                      into clips: inout RBVector<4, Clip>) {
            clips.append(ItemClip(heap: builder.heap, item: self, alpha: alpha, mode: mode))
        }
    }

    final class LayerItem: Item {
        private(set) var layer: Layer?
        var effect = Layer.Effect()
        private var executionContents: any RBLayerExecutionContents

        override func canAppendColorFunction(_ function: RBColorMatrixFn, flags: RBColorFilterFlags) -> Bool {
            // Projection and other tagged effects retain their separate receiver.
            guard effect.isEmpty, let layer else { return false }
            if let filter = layer.firstFilter {
                guard filter.next == nil, let color = filter as? GenericFilter<RBFilter.ColorMatrix>
                else { return false }
                return color.filter.colorFlags.rawValue & 7 == flags.rawValue & 7
            }
            guard layer.flags & 1 == 0 else { return false }
            if layer.flags & 12 != 0, flags.rawValue & 3 != 0 {
                let space: RBColorSpace = layer.flags & 4 != 0 ? .linearSRGB : .sRGB
                guard flags.colorSpace(space) == space else { return false }
            }
            return Builder.canLowerColorFunction(function, flags: flags.union(.extractAlpha), in: layer)
        }

        override func appendColorFunction(_ function: RBColorMatrixFn, flags: RBColorFilterFlags,
                                          using builder: Builder) -> Float {
            precondition(effect.isEmpty && layer != nil)
            let layer = layer!
            if let filter = layer.firstFilter {
                precondition(filter.next == nil)
                let color = filter as! GenericFilter<RBFilter.ColorMatrix>
                precondition(color.filter.colorFlags.rawValue & 7 == flags.rawValue & 7)
                color.filter.function = function.copy().append(color.filter.function)
                return 1
            }
            let factor = builder.lowerColorFunction(function, flags: flags.union(.extractAlpha), in: layer)
            if flags.contains(.extractAlpha) { return factor }
            alpha = Float16(Float(alpha) * factor)
            if recording != nil { recording!.state.opacity = Double(alpha) }
            return 1
        }

        override func minScale() -> Float { layer?.minScale() ?? 0 }

        override var colorInfo: RBColorInfo? {
            guard effect.isEmpty else { return nil }
            return layer?.colorInfo
        }

        override func prepare(_ state: RenderState) -> Bool {
            effect.layerEffect?.prepare(state) ?? true
        }

        override func render(_ state: RenderState, in pass: RBRenderPass, offset: SIMD2<Int32>,
                             masked: Bool, blend: RBBlendFunction) -> Bool {
            guard let context = state.context else {
                preconditionFailure("A layer item requires its receiving task context.")
            }
            let key = UInt(bitPattern: Unmanaged.passUnretained(self).toOpaque())
            guard let child = context.pointee.task.findTask(key: key, serial: 0) else { return true }
            return child.render(state, in: pass, offset: offset, bounds: child.outputBounds,
                effect: effect, masked: masked, alpha: Float(alpha), blend: blend)
        }

        init(layer: Layer?, profile: RBDisplayList.Contents.Profile) {
            self.layer = layer
            executionContents = RBLayerExecutionView(layer: layer, profile: profile)
            super.init()
            headerFlags = (layer?.flags ?? 0) & 0x1001 != 0 ? 0x21 : 1
        }

        init(contents: any RBLayerExecutionContents) {
            self.layer = contents.rootLayer
            executionContents = contents
            super.init()
            headerFlags = (layer?.flags ?? 0) & 0x1001 != 0 ? 0x21 : 1
        }

        deinit { destroy() }

        override func destroy() {
            guard let child = layer else { return }
            layer = nil
            let contents = executionContents
            executionContents = RBLayerExecutionView(layer: nil, profile: contents.profile)
            // A transferred list has its own Contents retirement authority.
            // Child views instead borrow this Item's directly owned Layer.
            if !(contents is RBMovedDisplayListContents) { child.destroy() }
            withExtendedLifetime(contents) {}
        }

        override var contents: Item.Contents {
            get { .layer(executionContents, frame: nil) }
            set {
                guard case let .layer(contents, frame: nil) = newValue,
                      let layer = contents.rootLayer else {
                    preconditionFailure("A retained layer item requires a layer owner.")
                }
                self.layer = layer
                executionContents = contents
            }
        }

        override func copy(using builder: Builder) -> Item {
            let item = LayerItem(layer: layer?.copy(using: builder), profile: builder.profile)
            item.effect = effect.copy(using: builder)
            item.recording = recording
            if item.recording != nil { item.recording!.geometryBounds = item.layer?.boundingRect ?? .null }
            item.clip = clip
            item.style = style
            item.alpha = alpha
            item.blendMode = blendMode
            return item
        }

        override func applyTransform(_ transform: CachedTransform, applyingOuterState: Bool) {
            super.applyTransform(transform, applyingOuterState: applyingOuterState)
            layer?.applyTransform(transform)
            effect.applyTransform(transform)
            if recording != nil { recording!.geometryBounds = layer?.boundingRect ?? .null }
        }

        override var canMakeClip: Bool { true }

        override func makeClip(using builder: Builder, alpha: Float, mode: UInt8,
                               into clips: inout RBVector<4, Clip>) {
            precondition(layer != nil)
            if builder.profile.rawValue != 0, effect.isEmpty,
               !(executionContents is RBMovedDisplayListContents),
               let layer, layer.firstFilter == nil, layer.flags & 0x100d == 0,
               layer.scale == 0, let child = layer.singleItem, child.canMakeClip,
               let blend = RBBlendFunction(blendMode: child.blendMode)?.function,
               blend == 2 || blend == 24,
               alpha == 1 || child.clip == nil,
               mode == 0 || (child.clip == nil && child.headerFlags & 3 != 2) {
                if let firstClip = child.clip {
                    // List nodes belong to this temporary cache; copied Clip
                    // payloads belong to the receiving Contents. Publish every
                    // copy before the cache retires and the child is consumed.
                    let cache = CachedTransform(builder: builder)
                    var node: ClipNode? = firstClip
                    while let current = node {
                        var result = current.clip.copy(using: cache, tail: nil, inverse: mode == 1)
                        while let value = result {
                            clips.append(value.value)
                            result = value.next
                        }
                        node = current.next
                    }
                    withExtendedLifetime(cache) {}
                }
                child.makeClip(using: builder, alpha: alpha, mode: mode, into: &clips)
                layer.clearConsumedSingleItem(child)
                return
            }
            let contents = executionContents
            if contents.profile.rawValue != 0, effect.layerEffect?.permitsAlphaOnlyInput != false { layer?.discardColor() }
            self.layer = nil
            executionContents = RBLayerExecutionView(layer: nil, profile: contents.profile)
            let opacity = alpha * Float(self.alpha)
            let command = GraphicsContext.DrawingClip(
                transform: .identity, contents: .layer(contents, Double(opacity), mode == 1 ? .inverse : []),
                effect: effect)
            clips.append(LayerClip(heap: builder.heap, contents: contents, effect: effect,
                                   opacity: opacity, mode: mode, command: command,
                                   ownsPrimaryLayer: !(contents is RBMovedDisplayListContents)))
        }

        override func bounds(flags: BoundsFlags) -> RBRect {
            if flags.rawValue & 4 == 0, !blendMode.mayDiscardAlpha { return .infinite }
            precondition(layer != nil, "A transferred layer has no source bounds.")
            var bounds = RBRect(layer!.boundingRect)
            effect.apply(to: &bounds)
            return bounds
        }
    }

    // Immediate admission can precede construction of a concrete recorded
    // item. This adapter supplies only its already computed source rectangle.
    final class RecordedBoundsItem: Item {
        let sourceBounds: RBRect

        init(_ bounds: CGRect) {
            sourceBounds = bounds.isNull ? RBRect(.zero) : bounds.isInfinite ? .infinite : RBRect(bounds)
            super.init()
        }

        override func bounds(flags: BoundsFlags) -> RBRect { sourceBounds }
    }

    class GenericItem1<Coverage: RBCoverageValue, Fill: RBFillTransform>: Item {
        var coverage: Coverage
        var fill: Fill
        var transform: CGAffineTransform

        init(coverage: Coverage, fill: Fill, transform: CGAffineTransform, clip: ClipNode?) {
            self.coverage = coverage
            self.fill = fill
            self.transform = transform
            super.init(clip: clip)
        }

        override func bounds(flags: BoundsFlags) -> RBRect {
            coverage.bounds(transform: transform, flags: flags)
        }

        override func destroy() {
            coverage.destroy()
            recording = nil
        }

        override func minScale() -> Float {
            let coverage = coverage.minScale(transform: transform)
            let fill = fill.minScale(transform: transform)
            return fill > coverage ? fill : coverage
        }

        override var colorInfo: RBColorInfo? {
            guard let color = fill as? RBFill.Color else { return nil }
            var result = RBColorInfo()
            result.color(color.value)
            return result
        }

        override func hasNoEffect() -> Bool {
            let transparentPaint = (fill as? RBFill.Color).map {
                !($0.value.components.w > 0)
            } ?? false
            return (alpha == 0 || transparentPaint) && blendMode.mayDiscardAlpha
        }

        override func render(_ state: RenderState, in pass: RBRenderPass, offset: SIMD2<Int32>,
                             masked: Bool, blend: RBBlendFunction) -> Bool {
            // Select the admitted generic specialization here; the task calls
            // the item virtual without knowing its concrete coverage or paint.
            if let item = self as? GenericItem1<RBCoverage.Glyphs, RBFill.Color> {
                return item.renderGlyphs(state, in: pass, offset: offset, masked: masked, blend: blend)
            }
            if let item = self as? GenericItem1<RBCoverage.Primitive, RBFill.Color> {
                return item.renderPrimitive(state, in: pass, offset: offset, masked: masked, blend: blend)
            }
            if let item = self as? GenericItem1<RBCoverage.Stroke<RBCoverage.StrokeablePath>, RBFill.Color> {
                return item.renderStroke(state, in: pass, offset: offset, masked: masked, blend: blend)
            }
            if let item = self as? GenericItem1<RBCoverage.Path, RBFill.Color> {
                return item.renderPath(state, in: pass, offset: offset, masked: masked, blend: blend)
            }
            if let item = self as? GenericItem1<RBCoverage.Primitive, RBFill.Gradient> {
                return item.renderGradient(state, in: pass, offset: offset, masked: masked, blend: blend)
            }
            if let item = self as? GenericItem1<RBCoverage.Path, RBFill.Gradient> {
                return item.renderGradient(state, in: pass, offset: offset, masked: masked, blend: blend)
            }
            if let item = self as? GenericItem1<RBCoverage.Path, RBFill.Image> {
                return item.renderImage(state, in: pass, offset: offset, masked: masked, blend: blend)
            }
            if let item = self as? GenericItem1<RBCoverage.Primitive, RBFill.Image> {
                return item.renderImage(state, in: pass, offset: offset, masked: masked, blend: blend)
            }
            if let item = self as? GenericItem1<RBCoverage.Primitive, RBFill.Custom> {
                return item.renderCustom(state, in: pass, offset: offset, masked: masked, blend: blend)
            }
            if let item = self as? GenericItem1<RBCoverage.Stroke<RBCoverage.StrokeablePath>, RBFill.Custom> {
                return item.renderCustom(state, in: pass, offset: offset, masked: masked, blend: blend)
            }
            if let item = self as? GenericItem1<RBCoverage.Path, RBFill.Custom> {
                return item.renderCustom(state, in: pass, offset: offset, masked: masked, blend: blend)
            }
            preconditionFailure("This coverage and paint have no prepared render implementation.")
        }

        override func prepare(_ state: RenderState) -> Bool {
            if let paint = fill as? RBFill.Custom {
                state.prepareCustomImages(paint.closure, for: self)
                return true
            }
            guard let image = fill as? RBFill.Image else { return true }
            return state.prepareImage(image, for: self)
        }

        override func canAppendColorFunction(_ function: RBColorMatrixFn, flags: RBColorFilterFlags) -> Bool { fill is RBFill.Color }

        override func appendColorFunction(_ function: RBColorMatrixFn, flags: RBColorFilterFlags,
                                          using builder: Builder) -> Float {
            guard var paint = fill as? RBFill.Color else {
                preconditionFailure("This paint has no color function receiver.")
            }
            let factor = paint.appendColorFunction(function, flags: flags)
            fill = paint as! Fill
            if recording != nil {
                // The command adapter replays the same prepared paint. Updating
                // the snapshot directly must not replace the typed geometry.
                recording!.color = paint.value
                recording!.preservesColorFunctionRange = true
                recording!.replaceShading(.init(storage: .resolved(.fillColor(paint))))
            }
            return factor
        }

        override func updateRecording() {
            if let recording {
                if coverage is RBCoverage.Glyphs,
                   case let .text(drawing, _) = recording.contents, let basis = drawing.glyphBasis {
                    transform = basis.concatenating(recording.state.transform)
                } else {
                    transform = recording.state.transform
                }
                if let color = recording.color { fill.replaceColor(color) }
            }
        }

        override func applyTransform(_ transform: CachedTransform, applyingOuterState: Bool) {
            super.applyTransform(transform, applyingOuterState: applyingOuterState)
            self.transform = transform.transformCTM(self.transform)
        }

        override var canMakeClip: Bool {
            if coverage is RBCoverage.Path, fill is RBFill.Color, fill.clipAlpha != nil,
               style == nil, let recording, case .fill = recording.contents { return true }
            if coverage is RBCoverage.Glyphs, fill is RBFill.Color, fill.clipAlpha != nil,
               style == nil, let recording, case .text = recording.contents { return true }
            if coverage is RBCoverage.Stroke<RBCoverage.StrokeablePath>, fill is RBFill.Color,
               fill.clipAlpha != nil,
               let recording, case .stroke = recording.contents { return true }
            if self is GenericItem1<RBCoverage.Stroke<RBCoverage.StrokeablePath>, RBFill.Custom>,
               style == nil, recording != nil { return true }
            if self is GenericItem1<RBCoverage.Primitive, RBFill.Image>, style == nil, recording != nil { return true }
            if self is GenericItem1<RBCoverage.Primitive, RBFill.Gradient>, style == nil, let recording {
                // Infinite paint retains its attached coverage. It cannot be
                // converted by the finite fill's direct Primitive clip path.
                if case .shading = recording.contents { return false }
                return true
            }
            guard coverage is RBCoverage.Primitive, fill.clipAlpha != nil, let recording,
                  case .fill = recording.contents else { return false }
            return true
        }

        override func makeClip(using builder: Builder, alpha: Float, mode: UInt8,
                               into clips: inout RBVector<4, Clip>) {
            if let coverage = coverage as? RBCoverage.Path,
               fill is RBFill.Color, let paintAlpha = fill.clipAlpha,
               style == nil, let recording, case let .fill(path, _, style) = recording.contents {
                let command = GraphicsContext.DrawingClip(transform: transform,
                    contents: .path(path, style, mode == 1 ? .inverse : []))
                let clip = GenericClip(heap: builder.heap, coverage: coverage, transform: transform,
                                       alpha: (alpha * paintAlpha) * Float(self.alpha), mode: mode, command: command)
                clips.append(clip)
                destroy()
                return
            }
            if (self is GenericItem1<RBCoverage.Stroke<RBCoverage.StrokeablePath>, RBFill.Custom> ||
                self is GenericItem1<RBCoverage.Primitive, RBFill.Image> ||
                self is GenericItem1<RBCoverage.Primitive, RBFill.Gradient> && fill.clipAlpha == nil),
               style == nil, recording != nil {
                super.makeClip(using: builder, alpha: alpha, mode: mode, into: &clips)
                return
            }
            if let stroke = coverage as? RBCoverage.Stroke<RBCoverage.StrokeablePath>,
               fill is RBFill.Color, let paintAlpha = fill.clipAlpha, let recording,
               case let .stroke(path, _, style, _, _) = recording.contents {
                let command = GraphicsContext.DrawingClip(transform: transform,
                    contents: .path(path.strokedPath(style), .init(antialiased: stroke.mode == 0),
                                    mode == 1 ? .inverse : []))
                let clip = GenericClip(heap: builder.heap, coverage: stroke, transform: transform,
                                       alpha: (alpha * paintAlpha) * Float(self.alpha), mode: mode, command: command)
                clips.append(clip)
                destroy()
                return
            }
            if let glyphs = coverage as? RBCoverage.Glyphs,
               fill is RBFill.Color, let paintAlpha = fill.clipAlpha,
               style == nil, let recording, case .text = recording.contents {
                var maskRecording = recording
                maskRecording.state.opacity = Double(self.alpha)
                let clip = GenericClip<RBCoverage.Glyphs>(heap: builder.heap,
                    coverage: glyphs, transform: transform,
                    alpha: (alpha * paintAlpha) * Float(self.alpha), mode: mode,
                    glyphMask: RBRecordedGlyphMask(recording: maskRecording, layerAlpha: alpha))
                clips.append(clip)
                destroy()
                return
            }
            guard let coverage = coverage as? RBCoverage.Primitive,
                  let paintAlpha = fill.clipAlpha, let recording,
                  case let .fill(path, _, style) = recording.contents else {
                preconditionFailure("Direct conversion requires retained fill coverage.")
            }
            let command = GraphicsContext.DrawingClip(transform: transform,
                contents: .path(path, style, mode == 1 ? .inverse : []))
            let clip = GenericClip(heap: builder.heap, coverage: coverage, transform: transform,
                                   alpha: (alpha * paintAlpha) * Float(self.alpha), mode: mode, command: command)
            clips.append(clip)
            destroy()
        }
    }

    final class GenericItem<Coverage: RBCoverageValue, Fill: RBFillTransform>: GenericItem1<Coverage, Fill> {
        @discardableResult
        override func simplify(using builder: Builder) -> Item? {
            (self as? GenericItem<RBCoverage.Primitive, Fill>)?.simplifyPrimitive(using: builder)
            return self
        }

        override func copy(using builder: Builder) -> Item {
            if builder.profile.rawValue != 0, headerFlags & 0x80 == 0,
               coverage is RBCoverage.Path || coverage is RBCoverage.Stroke<RBCoverage.StrokeablePath> {
                // Scoped read-only snapshots keep the two borrowed operands
                // independent of the source Item and its concrete coverage.
                let replacement = withUnsafePointer(to: fill) { paint in
                    withUnsafePointer(to: transform) { basis in
                        let visitor = GenericItemCopyVisitor(source: self, paint: paint,
                            basis: basis, heap: builder.heap)
                        if let path = coverage as? RBCoverage.Path {
                            path.simplify(using: visitor)
                        } else if let stroke = coverage as? RBCoverage.Stroke<RBCoverage.StrokeablePath> {
                            stroke.simplify(using: visitor)
                        }
                        return visitor.result
                    }
                }
                if let result = replacement {
                    result.headerFlags |= 0x80
                    return result
                }
            }
            let copy = GenericItem(coverage: coverage.copy(in: builder.heap),
                                   fill: fill.copy(in: builder.heap),
                                   transform: transform,
                                   clip: clip)
            copy.recording = recording
            copy.style = style
            copy.alpha = alpha
            copy.blendMode = blendMode
            // Keep constructor-owned kind bits separate from copied metadata.
            copy.headerFlags |= headerFlags & 0x0fc0
            if builder.profile.rawValue != 0,
               coverage is RBCoverage.Path || coverage is RBCoverage.Stroke<RBCoverage.StrokeablePath> {
                copy.headerFlags |= 0x80
            }
            return copy
        }
    }
}

extension RBDisplayList.GenericItem where Coverage == RBCoverage.Primitive {
    fileprivate func simplifyPrimitive(using builder: RBDisplayList.Builder) {
        guard let clip else { return }
        // Recorded gradient/custom paint still uses its command coordinate
        // carrier. Color and Image can carry the reduced coverage there.
        guard recording == nil || fill is RBFill.Color || fill is RBFill.Image else { return }
        let originalCoverage = coverage
        var transform = self.transform
        let remaining = clip.simplifyCoverage(&coverage, transform: &transform)
        guard remaining !== clip else { return }
        self.clip = remaining
        let changedCoverage = coverage != originalCoverage || transform != self.transform
        if transform != self.transform {
            var inverse = RBAffineTransform(transform)
            inverse.invert()
            fill.concat(RBAffineTransform(self.transform) * inverse, in: builder.heap)
            self.transform = transform
        }
        if changedCoverage, var recording {
            // Reuse the consumed Clip's original path rather than rebuilding
            // it from normalized Float geometry. The fallback command must
            // draw the same coverage and compensated paint as the typed item.
            var current: RBDisplayList.ClipNode? = clip
            var command: GraphicsContext.DrawingClip?
            while let node = current, node !== remaining {
                if let primitive = node.clip as? RBDisplayList.GenericClip<RBCoverage.Primitive>,
                   primitive.coverage == coverage, primitive.transform == transform {
                    command = primitive.drawingCommand
                }
                current = node.next
            }
            guard let command, case let .path(path, style, _) = command.contents else {
                preconditionFailure("Reduced recorded coverage requires its source path.")
            }
            let shading: GraphicsContext.Shading
            if let image = fill as? RBFill.Image {
                shading = .init(storage: .resolved(.fillImage(image)))
            } else {
                guard let original = recording.shading else {
                    preconditionFailure("Recorded Color coverage requires its paint.")
                }
                shading = original
            }
            recording.contents = .fill(path, shading, style)
            recording.geometryBounds = coverage.bounds(transform: .identity).cgRect
            recording.state.transform = transform
            self.recording = recording
        }
    }
}
