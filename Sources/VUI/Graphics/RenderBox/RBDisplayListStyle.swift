//
//  File: RBDisplayListStyle.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation

// The execution adapter supplies the existing backend filter from a recorded
// filter value. It does not own an encoder, texture or persistent resource cache.
protocol RecordedFilter {
    var executionFilter: GraphicsContext.Filter { get }
    var supportsColorOperations: Bool { get }
    func bounds(_ bounds: RBRect, basis: RBAffineTransform) -> RBRect
}

extension RBDisplayList.FilterStyle where Filter == RBFilter.GaussianBlur {
    // The connected Image receiver uses ordinary, unreduced blur passes.
    var canPrepareImage: Bool {
        guard next == nil, clip == nil, filterOptions.isEmpty,
              Self.isFiniteInvertible(transform), filter.canRenderPrepared else { return false }
        let basis = RBAffineTransform(transform)
        var prepared = filter
        prepared.radii *= basis.scale2()
        return filter.layerScale(basis.scale()) == 1 && prepared.canRenderPrepared
    }
}

enum RBFilter {
    struct Custom: RecordedFilter {
        let closure: RBCustomShader.Closure
        let options: Shader.Options

        var executionFilter: GraphicsContext.Filter {
            .init(style: .resolvedShader(closure: closure, options: options, border: .zero))
        }
        var supportsColorOperations: Bool { false }
        func bounds(_ bounds: RBRect, basis: RBAffineTransform) -> RBRect { bounds }
    }

    struct GaussianBlur: RecordedFilter {
        var radii: SIMD2<Float>
        let options: GraphicsContext.BlurOptions

        init(radius: Float, options: GraphicsContext.BlurOptions) {
            radii = SIMD2(repeating: radius)
            self.options = options
        }

        // The recorded command adapter accepts only the original uniform
        // filter. Prepared anisotropic values stay in the typed filter path.
        var radius: Float {
            precondition(radii.x == radii.y || radii.x.isNaN && radii.y.isNaN)
            return radii.x
        }

        var executionFilter: GraphicsContext.Filter {
            .blur(radius: CGFloat(radius), options: options)
        }
        var supportsColorOperations: Bool {
            radii.x == radii.y && radii.x.isFinite && radii.x >= 0 && options.isEmpty
        }

        func bounds(_ bounds: RBRect, basis: RBAffineTransform) -> RBRect {
            var bounds = bounds
            var current = RBAffineTransform.identity
            bounds.move(&current, to: basis)
            dod(&bounds)
            bounds.moveIdentity(&current)
            return bounds
        }

        func layerScale(_ inputScale: Float) -> Float {
            fminf(1, 5.25 / (fmaxf(radii.x, radii.y) * inputScale))
        }

        func layerScale(_ inputScale: Float, minimum: Float) -> Float {
            var scale = layerScale(inputScale)
            for _ in 0..<4 {
                let doubled = scale + scale
                if doubled >= minimum { break }
                scale = doubled
            }
            return scale
        }

        mutating func append(_ other: Self) -> Bool {
            guard options == other.options else { return false }
            radii = SIMD2((other.radii.x * other.radii.x)
                              .addingProduct(radii.x, radii.x).squareRoot(),
                          (other.radii.y * other.radii.y)
                              .addingProduct(radii.y, radii.y).squareRoot())
            return true
        }

    }
}

extension RBDisplayList {
    class Style: RBHeapObject {
        struct Header {
            // Captured Style/Clip chains keep wrapper identities without
            // leasing their arena payloads or rebuilding command arrays.
            var next: Style?
            var transform: CGAffineTransform
            var hasClip: Bool
            var clip: ClipNode?
            var clipBoundingRect: CGRect = .infinite
        }

        struct Record<Value> {
            var header: Header
            var value: Value
            var filterOptions: GraphicsContext.FilterOptions
        }

        private var record: UnsafeMutableRawPointer?
        private let allocationOwner: ObjectIdentifier
        private var registered = false
        private let headerAddress: UnsafeMutablePointer<Header>
        private let optionsAddress: UnsafeMutablePointer<GraphicsContext.FilterOptions>
        private let destroyRecord: (UnsafeMutableRawPointer) -> Void

        // A published chain is immutable. Selection mutates only fresh copies
        // before linking and registering them with the receiving Heap.
        var next: Style? {
            get { header.next }
            set { header.next = newValue }
        }
        var transform: CGAffineTransform {
            get { header.transform }
            set { header.transform = newValue }
        }
        var hasClip: Bool {
            get { header.hasClip }
            set { header.hasClip = newValue }
        }
        var filterOptions: GraphicsContext.FilterOptions {
            precondition(record != nil, "Style payload has retired")
            return optionsAddress.pointee
        }
        var clip: ClipNode? {
            get { header.clip }
            set { header.clip = newValue }
        }
        var clips: [GraphicsContext.DrawingClip] { clip?.commands ?? [] }
        var clipValues: [Clip] { clip?.values ?? [] }
        // Admission for the connected scalar Effect and child texture receivers.
        var canPrepareLayerClip: Bool {
            guard let clip else { return true }
            return clip.isRectangular || clip.next == nil && clip.clip.mode == 0 &&
                clip.clip is GenericClip<RBCoverage.Primitive>
        }

        var clipBoundingRect: CGRect {
            get { header.clipBoundingRect }
            set { header.clipBoundingRect = newValue }
        }

        private var header: Header {
            get {
                precondition(record != nil, "Style payload has retired")
                return headerAddress.pointee
            }
            set {
                precondition(record != nil, "Style payload has retired")
                headerAddress.pointee = newValue
            }
        }

        init<Value>(builder: Builder, value: Value, transform: CGAffineTransform,
                    hasClip: Bool, filterOptions: GraphicsContext.FilterOptions) {
            let heap = builder.heap
            allocationOwner = ObjectIdentifier(heap)
            let pointer = heap.emplace(Record(
                header: Header(transform: transform, hasClip: hasClip),
                value: value, filterOptions: filterOptions))
            let raw = UnsafeMutableRawPointer(pointer)
            record = raw
            headerAddress = raw.advanced(by: MemoryLayout<Record<Value>>.offset(of: \.header)!)
                .assumingMemoryBound(to: Header.self)
            optionsAddress = raw.advanced(by: MemoryLayout<Record<Value>>.offset(of: \.filterOptions)!)
                .assumingMemoryBound(to: GraphicsContext.FilterOptions.self)
            destroyRecord = { $0.assumingMemoryBound(to: Record<Value>.self).deinitialize(count: 1) }
        }

        func value<Value>(as type: Value.Type) -> UnsafeMutablePointer<Value> {
            guard let record else { preconditionFailure("Style payload has retired") }
            return record.advanced(by: MemoryLayout<Record<Value>>.offset(of: \.value)!)
                .assumingMemoryBound(to: Value.self)
        }

        final func registerHeapObject(in heap: RBHeap.Storage) {
            precondition(ObjectIdentifier(heap) == allocationOwner && record != nil)
            precondition(!registered, "Style already belongs to its Heap")
            registered = true
        }

        final func destroyHeapObject() {
            precondition(registered)
            guard let record else { preconditionFailure("Style payload already retired") }
            destroy()
            self.record = nil
            destroyRecord(record)
        }

        deinit {
            precondition(record == nil, "Style must be registered with its receiving Heap")
        }

        var executionFilter: GraphicsContext.Filter { preconditionFailure("Abstract recorded style") }
        var colorMatrixFunction: RBColorMatrixFn? { nil }
        var isPremultipliedColorFilter: Bool { false }
        var isIdentityColorFilter: Bool { false }
        var supportsColorOperations: Bool {
            // Replay can append receiver clips after this style was created.
            Self.isFiniteInvertible(transform) && !hasClip && clips.isEmpty && filterOptions.isEmpty
        }
        func matches(_ predicate: RBDisplayListPredicate) -> UInt16 { 0 }
        func applyPredicate(styleOnly: Bool) {}
        func copy(using builder: Builder) -> Style { preconditionFailure("Abstract recorded style") }
        func applyTransform(_ transform: CachedTransform, applyingOuterState: Bool) {}
        func destroy() {}

        func draw(_ item: Item, in layer: Layer, using builder: Builder) {
            // Styles without prepared owners still execute through the
            // retained command's raster adapter.
            layer.appendItem(item)
        }

        func bounds(_ operations: RBListNode<Style>?, item: Item, flags: BoundsFlags) -> RBRect {
            clippedBounds(nextBounds(operations, item: item, flags: flags))
        }

        func nextBounds(_ operations: RBListNode<Style>?, item: Item, flags: BoundsFlags) -> RBRect {
            if let operations {
                return operations.value.bounds(operations.next, item: item, flags: flags)
            }
            var bounds = item.bounds(flags: flags)
            if let clip = item.clip { bounds.intersect(clip.bounds) }
            return bounds
        }

        func bounds(_ bounds: CGRect) -> CGRect {
            RecordedBoundsItem(bounds).styledBounds(self, flags: []).cgRect
        }

        func clippedBounds(_ bounds: RBRect) -> RBRect {
            var bounds = bounds
            if let clip { bounds.intersect(clip.bounds) }
            return bounds
        }


        var executionStyles: [Style] {
            var result: [Style] = []
            var style: Style? = self
            while let current = style {
                result.append(current)
                style = current.next
            }
            return result
        }

        var executionFilters: [(GraphicsContext.Filter, GraphicsContext.FilterOptions)] {
            executionStyles.map { ($0.executionFilter, $0.filterOptions) }
        }

        static func isFiniteInvertible(_ transform: CGAffineTransform) -> Bool {
            let determinant = transform.a * transform.d - transform.b * transform.c
            return [transform.a, transform.b, transform.c, transform.d, transform.tx, transform.ty,
                    determinant].allSatisfy(\.isFinite) && determinant != 0
        }

        static func axisScales(_ transform: CGAffineTransform) -> SIMD2<Float> {
            SIMD2(Float(transform.a * transform.a + transform.b * transform.b).squareRoot(),
                  Float(transform.c * transform.c + transform.d * transform.d).squareRoot())
        }

        static func outset(_ bounds: CGRect, by amount: Float, offset: CGPoint = .zero) -> CGRect {
            guard !bounds.isNull, !bounds.isEmpty, !bounds.isInfinite else { return bounds }
            return CGRect(x: CGFloat(Float(bounds.minX) - amount + Float(offset.x)),
                          y: CGFloat(Float(bounds.minY) - amount + Float(offset.y)),
                          width: CGFloat(Float(bounds.width) + 2 * amount),
                          height: CGFloat(Float(bounds.height) + 2 * amount))
        }
    }

    final class ShadowStyle: Style {
        struct Payload {
            let color: RecordedColor
            let radius: Float
            let offset: CGPoint
            let blendMode: GraphicsContext.BlendMode
            var options: GraphicsContext.ShadowOptions
        }
        var color: RecordedColor { value(as: Payload.self).pointee.color }
        var radius: Float { value(as: Payload.self).pointee.radius }
        var offset: CGPoint { value(as: Payload.self).pointee.offset }
        var blendMode: GraphicsContext.BlendMode { value(as: Payload.self).pointee.blendMode }
        var options: GraphicsContext.ShadowOptions {
            get { value(as: Payload.self).pointee.options }
            set { value(as: Payload.self).pointee.options = newValue }
        }

        init(builder: Builder, color: RecordedColor, radius: Float, offset: CGPoint,
             blendMode: GraphicsContext.BlendMode, options: GraphicsContext.ShadowOptions,
             transform: CGAffineTransform, hasClip: Bool, filterOptions: GraphicsContext.FilterOptions) {
            super.init(builder: builder,
                       value: Payload(color: color, radius: radius, offset: offset,
                                      blendMode: blendMode, options: options),
                       transform: transform, hasClip: hasClip, filterOptions: filterOptions)
        }

        override var executionFilter: GraphicsContext.Filter {
            .shadow(color: Color(color.resolved), radius: CGFloat(radius), x: offset.x, y: offset.y,
                    blendMode: blendMode, options: options)
        }
        override var supportsColorOperations: Bool {
            super.supportsColorOperations && radius.isFinite && radius >= 0 &&
                offset.x.isFinite && offset.y.isFinite && blendMode == .normal &&
                [UInt32(0), 1, 2, 3, 8, 10].contains(options.rawValue)
        }
        override func matches(_ predicate: RBDisplayListPredicate) -> UInt16 {
            0x100 | (predicate.matches(color) ? 1 : 0)
        }
        override func applyPredicate(styleOnly: Bool) {
            if styleOnly { options.insert(.shadowOnly) }
        }
        var canPrepareLayer: Bool {
            options == .shadowOnly && blendMode == .normal && filterOptions.isEmpty &&
                radius.isFinite && radius > 0 && offset.x.isFinite && offset.y.isFinite &&
                (offset.x != 0 || offset.y != 0) && Self.isFiniteInvertible(transform) &&
                canPrepareLayerClip && color.colorSpace == .sRGB &&
                color.components.indices.allSatisfy { color.components[$0].isFinite && (0...1).contains(color.components[$0]) }
        }

        override func draw(_ source: Item, in layer: Layer, using builder: Builder) {
            guard source is LayerItem, canPrepareLayer else {
                super.draw(source, in: layer, using: builder)
                return
            }
            let basis = RBAffineTransform(transform)
            let blur = GenericFilter(RBFilter.GaussianBlur(radius: radius, options: []))
            guard let blurred = builder.applyLayerFilter(blur, to: source, basis: basis, clip: nil) else { return }
            blurred.blendMode = blendMode
            let matrix = RBColorStyle.AlphaMultiply(color: color).colorMatrix(options: [])
            let function = RBColorStyle.MatrixFn(RBColorStyle.Matrix(matrix: matrix))
            guard let output = builder.applyColorMatrixFunction(function, options: [], to: blurred,
                transform: transform, clip: nil) else { return }
            let offset = SIMD2(Double(Float(offset.x)), Double(Float(offset.y)))
            let translation = SIMD2((basis.x.x * offset.x).addingProduct(basis.y.x, offset.y),
                                    (basis.x.y * offset.x).addingProduct(basis.y.y, offset.y))
            output.applyTransform(CachedTransform(builder: builder,
                transform: CGAffineTransform(translationX: translation.x, y: translation.y)),
                applyingOuterState: false)
            output.style = next
            output.clip = builder.joinClipLists(output.clip, clip)
            builder.draw(output, in: layer)
        }

        override func copy(using builder: Builder) -> Style {
            ShadowStyle(builder: builder, color: color, radius: radius, offset: offset, blendMode: blendMode,
                        options: options, transform: .identity, hasClip: false, filterOptions: filterOptions)
        }
        override func bounds(_ operations: RBListNode<Style>?, item: Item, flags: BoundsFlags) -> RBRect {
            var bounds = nextBounds(operations, item: item, flags: flags)
            if abs(bounds.size.x) < .greatestFiniteMagnitude,
               abs(bounds.size.y) < .greatestFiniteMagnitude {
                var basis = RBAffineTransform.identity
                bounds.move(&basis, to: RBAffineTransform(transform))
                let margin = max(0, radius * 2.8)
                var shadow = bounds
                shadow.outset(by: SIMD2(repeating: margin))
                shadow.origin += SIMD2(Float(offset.x), Float(offset.y))
                if options.contains(.shadowOnly) { bounds = shadow }
                else { bounds.formUnion(shadow) }
                bounds.moveIdentity(&basis)
            }
            return clippedBounds(bounds)
        }
    }

    final class FilterStyle<Filter: RecordedFilter>: Style {
        var filter: Filter { value(as: Filter.self).pointee }

        init(builder: Builder, filter: Filter, transform: CGAffineTransform, hasClip: Bool,
             filterOptions: GraphicsContext.FilterOptions) {
            super.init(builder: builder, value: filter, transform: transform,
                       hasClip: hasClip, filterOptions: filterOptions)
        }
        override var executionFilter: GraphicsContext.Filter { filter.executionFilter }
        override var supportsColorOperations: Bool { super.supportsColorOperations && filter.supportsColorOperations }
        override func draw(_ item: Item, in layer: Layer, using builder: Builder) {
            let image = (item as? GenericItem1<RBCoverage.Path, RBFill.Image>)?.fill.image ??
                (item as? GenericItem1<RBCoverage.Primitive, RBFill.Image>)?.fill.image
            guard item.recording == nil,
                  let style = self as? FilterStyle<RBFilter.GaussianBlur>, style.canPrepareImage,
                  let image, [.none, .low].contains(image.interpolation) else {
                super.draw(item, in: layer, using: builder)
                return
            }
            let output: Item
            if style.filter.radii.x > 0 || style.filter.radii.y > 0 {
                guard let filtered = builder.applyLayerFilter(GenericFilter(style.filter), to: item,
                    basis: RBAffineTransform(transform), clip: clip) else { return }
                output = filtered
            } else {
                output = item
            }
            output.style = next
            builder.draw(output, in: layer)
        }
        override func bounds(_ operations: RBListNode<Style>?, item: Item, flags: BoundsFlags) -> RBRect {
            clippedBounds(filter.bounds(nextBounds(operations, item: item, flags: flags),
                                        basis: RBAffineTransform(transform)))
        }
        override func copy(using builder: Builder) -> Style {
            FilterStyle(builder: builder, filter: filter, transform: .identity, hasClip: false, filterOptions: filterOptions)
        }
    }

    final class AlphaThresholdStyle: Style {
        var effect: RBAlphaThresholdEffect { value(as: RBAlphaThresholdEffect.self).pointee }

        init(builder: Builder, effect: RBAlphaThresholdEffect, transform: CGAffineTransform, hasClip: Bool,
             filterOptions: GraphicsContext.FilterOptions) {
            super.init(builder: builder, value: effect, transform: transform,
                       hasClip: hasClip, filterOptions: filterOptions)
        }
        override var executionFilter: GraphicsContext.Filter {
            .init(style: .alphaThreshold(min: effect.minimum, max: effect.maximum,
                                        color: Color(effect.color.resolved)))
        }
        override var supportsColorOperations: Bool { false }
        override func draw(_ item: Item, in layer: Layer, using builder: Builder) {
            // Standalone paints and compound Style clips retain their command
            // receiver until the complete prepared composition is available.
            guard item is LayerItem, effect.canRenderPrepared, filterOptions.isEmpty,
                  canPrepareLayerClip,
                  Self.isFiniteInvertible(transform) else {
                super.draw(item, in: layer, using: builder)
                return
            }
            let output: Item
            if alphaEffectAppliesAsFilter(item) {
                guard let filtered = builder.applyLayerFilter(GenericFilter(effect), to: item,
                    basis: RBAffineTransform(transform), clip: clip) else { return }
                output = filtered
            } else {
                let wrapper = builder.ensureLayer(item, flags: effect.channel == 3 ? 0x1a0 : 0x180, scale: 0)
                wrapper.clip = builder.joinClipLists(wrapper.clip, clip)
                wrapper.effect = Layer.Effect(GenericEffect(effect, using: builder))
                output = wrapper
            }
            output.style = next
            builder.draw(output, in: layer)
        }
        override func copy(using builder: Builder) -> Style {
            AlphaThresholdStyle(builder: builder, effect: effect, transform: .identity, hasClip: false, filterOptions: filterOptions)
        }
        override func bounds(_ operations: RBListNode<Style>?, item: Item, flags: BoundsFlags) -> RBRect {
            let input = nextBounds(operations, item: item, flags: flags)
            let output: RBRect
            if effect.minimum >= effect.maximum { output = RBRect(.zero) }
            else if effect.minimum < 0 { output = .infinite }
            else { output = input }
            return clippedBounds(output)
        }

        private func alphaEffectAppliesAsFilter(_ item: Item) -> Bool {
            if let item = item as? LayerItem {
                guard item.effect.isEmpty, let layer = item.layer,
                      layer.scale == 0, layer.flags & 0xe == 0 else { return false }
                if let child = layer.singleItem { return alphaEffectAppliesAsFilter(child) }
                return true
            }
            // Only concrete coverage/paint owners have the generic Item
            // contract. Remaining recorded commands keep their raster adapter.
            return item is GenericItem1<RBCoverage.Primitive, RBFill.Color> ||
                item is GenericItem1<RBCoverage.Primitive, RBFill.Image> ||
                item is GenericItem1<RBCoverage.Primitive, RBFill.Gradient> ||
                item is GenericItem1<RBCoverage.Primitive, RBFill.Custom> ||
                item is GenericItem1<RBCoverage.Path, RBFill.Color> ||
                item is GenericItem1<RBCoverage.Path, RBFill.Gradient> ||
                item is GenericItem1<RBCoverage.Path, RBFill.Custom>
        }
    }

    final class CustomEffectStyle: Style {
        struct Payload {
            let closure: RBCustomShader.Closure
            var layer: Layer?
            let options: Shader.Options
            let border: CGSize
            let layerBorder: CGSize
            let rect: RBRect
        }
        var closure: RBCustomShader.Closure { value(as: Payload.self).pointee.closure }
        var layer: Layer? { value(as: Payload.self).pointee.layer }
        var options: Shader.Options { value(as: Payload.self).pointee.options }
        var border: CGSize { value(as: Payload.self).pointee.border }
        var layerBorder: CGSize { value(as: Payload.self).pointee.layerBorder }
        var rect: RBRect { value(as: Payload.self).pointee.rect }

        init(builder: Builder, closure: RBCustomShader.Closure, options: Shader.Options, border: CGSize,
             layer: Layer? = nil, layerBorder: CGSize = .zero, rect: RBRect = RBRect(.zero),
             transform: CGAffineTransform, hasClip: Bool, filterOptions: GraphicsContext.FilterOptions) {
            super.init(builder: builder,
                       value: Payload(closure: closure, layer: layer, options: options, border: border,
                                      layerBorder: layerBorder, rect: rect),
                       transform: transform, hasClip: hasClip, filterOptions: filterOptions)
        }
        override var executionFilter: GraphicsContext.Filter {
            .init(style: .resolvedShader(closure: closure, options: options, border: border))
        }
        override var supportsColorOperations: Bool { false }
        var preparedEffect: RBCustomEffect {
            RBCustomEffect(closure: closure, layer: layer,
                border: RBCustomEffect.transformBorder(SIMD2(Float(border.width), Float(border.height)), by: transform),
                layerBorder: RBCustomEffect.transformBorder(SIMD2(Float(layerBorder.width), Float(layerBorder.height)), by: transform),
                transform: transform, rect: rect, options: options)
        }
        var canPrepareEffect: Bool {
            filterOptions.isEmpty && next == nil && canPrepareLayerClip && preparedEffect.canRenderPrepared
        }
        override func draw(_ item: Item, in layer: Layer, using builder: Builder) {
            guard canPrepareEffect,
                  item is GenericItem1<RBCoverage.Primitive, RBFill.Color> else {
                super.draw(item, in: layer, using: builder)
                return
            }
            let effect = GenericEffect(preparedEffect.copy(using: builder), using: builder)
            let wrapper = builder.ensureLayer(item, flags: 0x300, scale: 0)
            wrapper.style = next
            wrapper.clip = builder.joinClipLists(wrapper.clip, clip)
            wrapper.effect = Layer.Effect(effect)
            builder.draw(wrapper, in: layer)
        }
        override func bounds(_ operations: RBListNode<Style>?, item: Item, flags: BoundsFlags) -> RBRect {
            var bounds = nextBounds(operations, item: item, flags: flags)
            if abs(bounds.size.x) < .greatestFiniteMagnitude,
               abs(bounds.size.y) < .greatestFiniteMagnitude,
               border.width != 0 || border.height != 0 {
                var basis = RBAffineTransform.identity
                bounds.move(&basis, to: RBAffineTransform(transform))
                bounds.outset(by: SIMD2(fmaxf(abs(Float(border.width)), 0),
                                       fmaxf(abs(Float(border.height)), 0)))
                bounds.moveIdentity(&basis)
            }
            return clippedBounds(bounds)
        }
        override func copy(using builder: Builder) -> Style {
            CustomEffectStyle(builder: builder, closure: closure, options: options, border: border,
                layer: layer?.copy(using: builder), layerBorder: layerBorder, rect: rect,
                transform: .identity, hasClip: false, filterOptions: filterOptions)
        }
        override func applyTransform(_ transform: CachedTransform, applyingOuterState: Bool) {
            layer?.applyTransform(transform)
        }
        override func destroy() {
            // The arena retires owned children before releasing the Closure,
            // even when callers still retain the Layer or Style wrapper.
            let payload = value(as: Payload.self)
            let child = payload.pointee.layer
            payload.pointee.layer = nil
            child?.destroy()
        }

        static func outset(_ bounds: CGRect, border: CGSize) -> CGRect {
            guard !bounds.isNull, !bounds.isEmpty, !bounds.isInfinite else { return bounds }
            let x = max(abs(Float(border.width)), 0)
            let y = max(abs(Float(border.height)), 0)
            return CGRect(x: CGFloat(Float(bounds.minX) - x), y: CGFloat(Float(bounds.minY) - y),
                          width: CGFloat(Float(bounds.width) + x * 2),
                          height: CGFloat(Float(bounds.height) + y * 2))
        }
    }

    final class ColorMatrixStyle: Style {
        struct Payload {
            let matrix: ColorMatrix
            let isPremultiplied: Bool
            let usesDefaultColorSpace: Bool
        }
        var matrix: ColorMatrix { value(as: Payload.self).pointee.matrix }
        var isPremultiplied: Bool { value(as: Payload.self).pointee.isPremultiplied }
        var usesDefaultColorSpace: Bool { value(as: Payload.self).pointee.usesDefaultColorSpace }
        init(builder: Builder, matrix: ColorMatrix, transform: CGAffineTransform, hasClip: Bool,
             filterOptions: GraphicsContext.FilterOptions, isPremultiplied: Bool = false,
             usesDefaultColorSpace: Bool = false) {
            super.init(builder: builder,
                       value: Payload(matrix: matrix, isPremultiplied: isPremultiplied,
                                      usesDefaultColorSpace: usesDefaultColorSpace),
                       transform: transform, hasClip: hasClip, filterOptions: filterOptions)
        }
        override var executionFilter: GraphicsContext.Filter { .colorMatrix(matrix, isPremultiplied: isPremultiplied) }
        override var isPremultipliedColorFilter: Bool { isPremultiplied }
        override var isIdentityColorFilter: Bool { matrix.isFilterIdentity }
        override var colorMatrixFunction: RBColorMatrixFn? { RBColorStyle.MatrixFn(RBColorStyle.Matrix(matrix: matrix)) }
        override var supportsColorOperations: Bool { false }
        override func draw(_ item: Item, in layer: Layer, using builder: Builder) {
            let function = colorMatrixFunction!
            guard builder.canApplyColorFunction(function, style: self, to: item) ||
                  builder.canLowerColorMatrix(item, style: self) else {
                super.draw(item, in: layer, using: builder)
                return
            }
            guard let item = builder.applyColorMatrixFunction(function, options: filterOptions,
                to: item, transform: transform, clip: clip, isPremultiplied: isPremultiplied)
            else { return }
            item.style = next
            builder.draw(item, in: layer)
        }
        override func copy(using builder: Builder) -> Style {
            ColorMatrixStyle(builder: builder, matrix: matrix, transform: .identity, hasClip: false,
                             filterOptions: filterOptions, isPremultiplied: isPremultiplied,
                             usesDefaultColorSpace: usesDefaultColorSpace)
        }
    }

    final class ColorFilterStyle<Filter: RBColorStyleValue>: Style {
        var filter: Filter { value(as: Filter.self).pointee }
        init(builder: Builder, filter: Filter, transform: CGAffineTransform, hasClip: Bool,
             filterOptions: GraphicsContext.FilterOptions) {
            super.init(builder: builder, value: filter, transform: transform,
                       hasClip: hasClip, filterOptions: filterOptions)
        }
        override var executionFilter: GraphicsContext.Filter { .colorMatrix(filter.colorMatrix(options: filterOptions)) }
        override var isIdentityColorFilter: Bool { filter.isIdentity }
        override var colorMatrixFunction: RBColorMatrixFn? { RBColorStyle.MatrixFn(filter) }
        override var supportsColorOperations: Bool { false }
        override func draw(_ item: Item, in layer: Layer, using builder: Builder) {
            let function = colorMatrixFunction!
            guard builder.canApplyColorFunction(function, style: self, to: item) else {
                super.draw(item, in: layer, using: builder)
                return
            }
            guard let output = builder.applyColorMatrixFunction(function, options: filterOptions,
                to: item, transform: transform, clip: clip) else { return }
            output.style = next
            builder.draw(output, in: layer)
        }
        override func copy(using builder: Builder) -> Style {
            ColorFilterStyle(builder: builder, filter: filter, transform: .identity, hasClip: false, filterOptions: filterOptions)
        }
    }

    final class CachedTransform {
        private struct Key: Hashable {
            let source: ObjectIdentifier?
            let clipOrStyleOnly: Bool
        }
        private struct CopiedStyle { let style: Style? }
        private var styles: [Key: CopiedStyle] = [:]
        private struct CopiedClip {
            let source: Clip
            let list: ClipList?
        }
        private var clips: [ObjectIdentifier: CopiedClip] = [:]
        private var lastClipSource: ClipNode?
        private var lastClipIncludesOuter = false
        private var lastClipResult: ClipNode?
        private var lastProjectionSource: MutableBox<RBProjectionMatrix>?
        private var lastProjectionResult: MutableBox<RBProjectionMatrix>?
        let builder: Builder
        let heap = RBHeap.Storage.make(inlineCapacity: 1024)
        let predicate: RBDisplayListPredicate?
        private let transform: CGAffineTransform
        private let outerStyle: Style?
        private let outerClipBounds: CGRect
        private let outerClip: ClipNode?
        private var cachedScale: Float = 0

        var clipTransform: CGAffineTransform { transform }

        func transformScale() -> Float {
            if cachedScale == 0 { cachedScale = RBAffineTransform(transform).scale() }
            return cachedScale
        }

        convenience init(_ source: CachedTransform, geometryScale: Float, outputScale: Float) {
            var basis = RBAffineTransform(source.transform)
            basis.x *= Double(geometryScale)
            basis.y *= Double(geometryScale)
            basis.origin *= Double(outputScale)
            // This is a fresh transform cache. Outer state and previous
            // source-to-copy entries belong to the original transform only.
            self.init(builder: source.builder, transform: basis.cgAffineTransform)
        }

        func transformCTM(_ source: CGAffineTransform) -> CGAffineTransform {
            (RBAffineTransform(source) * RBAffineTransform(transform)).cgAffineTransform
        }

        func transformProjection(_ source: MutableBox<RBProjectionMatrix>) -> MutableBox<RBProjectionMatrix> {
            if source === lastProjectionSource, let lastProjectionResult { return lastProjectionResult }
            let basis = RBAffineTransform(transform)
            var inverse = basis
            inverse.invert()
            let result = MutableBox((inverse * source.value) * basis)
            lastProjectionSource = source
            lastProjectionResult = result
            return result
        }

        func makeClipList(value: Clip, next: ClipList?) -> ClipList {
            ClipList(value: value, next: next, heap: heap)
        }

        func makeClipList(from item: Item, alpha: Float, mode: UInt8, next: ClipList?) -> ClipList? {
            var clips = RBVector<4, Clip>()
            item.makeClip(using: builder, alpha: alpha, mode: mode, into: &clips)
            var result = next
            for index in 0..<clips.count {
                result = makeClipList(value: clips[index], next: result)
            }
            return result
        }

        func transformClip(_ source: ClipNode?, includeOuter: Bool = true) -> ClipNode? {
            if source === lastClipSource, includeOuter == lastClipIncludesOuter { return lastClipResult }
            var nodes: [ClipNode] = []
            var current: ClipNode? = source
            while let node = current {
                nodes.append(node)
                current = node.next
            }
            var result = includeOuter ? outerClip : nil
            for node in nodes.reversed() { appendClip(node.clip, to: &result) }
            lastClipSource = source
            lastClipIncludesOuter = includeOuter
            lastClipResult = result
            return result
        }

        // Some execution consumers have one original Clip plus an existing
        // accumulated tail, rather than a source ClipNode head. Reuse the same
        // copy cache, registration and node construction as whole-chain receiving.
        func transformClip(_ source: Clip, tail: ClipNode?) -> ClipNode? {
            var result = tail
            appendClip(source, to: &result)
            return result
        }

        private func appendClip(_ source: Clip, to result: inout ClipNode?) {
            if builder.profile.rawValue != 0,
               ClipNode.elideAppend(&result, clip: source) { return }
            let key = ObjectIdentifier(source)
            let copy: CopiedClip
            if let cached = clips[key] { copy = cached }
            else {
                copy = CopiedClip(source: source, list: source.copy(using: self, tail: nil, inverse: false))
                var owned = copy.list
                while let value = owned {
                    builder.heap.ownObject(value.value)
                    owned = value.next
                }
                clips[key] = copy
            }
            var list = copy.list
            while let node = list {
                result = ClipNode(clip: node.value, next: result, heap: builder.heap)
                list = node.next
            }
        }

        init(builder: Builder, predicate: RBDisplayListPredicate? = nil,
             transform: CGAffineTransform = .identity,
             outerStyle: Style? = nil,
             outerClipBounds: CGRect = .infinite,
             outerClip: ClipNode? = nil) {
            self.predicate = predicate
            self.builder = builder
            self.transform = transform
            self.outerStyle = outerStyle
            self.outerClipBounds = outerClipBounds
            self.outerClip = outerClip
        }

        func transformStyle(_ source: Style?, clip: Bool = true, styleOnly: Bool = false) -> Style? {
            var clip = clip
            return transformStyle(source, clip: &clip, styleOnly: styleOnly)
        }

        func transformStyle(_ source: Style?, clip: inout Bool, styleOnly: Bool = false) -> Style? {
            guard source != nil || (clip && outerStyle != nil) else { return nil }
            // The two flags share one key bit. A chain first copied for a body
            // match can therefore be reused by a later style-only match.
            let key = Key(source: source.map(ObjectIdentifier.init), clipOrStyleOnly: clip || styleOnly)
            if let copy = styles[key] { return copy.style }
            var retained: [Style] = []
            var current: Style? = source
            while let style = current {
                if let predicate {
                    let match = style.matches(predicate)
                    if match & 0x100 != 0 && (match & 1 != 0) == predicate.invertsResult {
                        current = style.next
                        continue
                    }
                }
                retained.append(style)
                current = style.next
            }
            var head = clip ? outerStyle : nil
            for style in retained.reversed() {
                let copy = style.copy(using: builder)
                if predicate != nil { copy.applyPredicate(styleOnly: styleOnly) }
                // Effects keep the coordinates captured when they were added;
                // replay moves those coordinates with the receiving context.
                copy.transform = style.transform.concatenating(transform)
                copy.hasClip = style.hasClip
                copy.clip = transformClip(style.clip, includeOuter: clip)
                copy.clipBoundingRect = style.clipBoundingRect.applying(transform)
                if clip {
                    // Plain replay already has a destination viewport. Only
                    // receiver clips or effects add another style boundary;
                    // cropping here otherwise changes intermediate extents.
                    if outerClip != nil || outerStyle != nil {
                        copy.clipBoundingRect = copy.clipBoundingRect.intersection(outerClipBounds)
                    }
                }
                copy.applyTransform(self, applyingOuterState: clip)
                copy.next = head
                builder.heap.ownObject(copy)
                clip = false
                head = copy
            }
            styles[key] = CopiedStyle(style: head)
            return head
        }
    }
}
