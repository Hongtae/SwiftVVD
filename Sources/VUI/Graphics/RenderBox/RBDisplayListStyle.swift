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
    func mapROI(_ bounds: inout RBRect, basis: inout RBAffineTransform,
                transform: RBAffineTransform)
}

extension RBDisplayList.FilterStyle where Filter == RBFilter.GaussianBlur {
    var canPrepareLayerFilter: Bool {
        clip == nil && canPrepareDefaultLayerFilter &&
            (next?.canPrepareLayerFilterChain ?? true)
    }

    var canPreparePrimitiveLayerFilter: Bool {
        guard next == nil, canPrepareDefaultLayerFilter else { return false }
        guard let clip else { return true }
        guard clip.next == nil, clip.clip.mode == 0,
              let primitive = clip.clip as? RBDisplayList.GenericClip<RBCoverage.Primitive> else { return false }
        return primitive.alpha == 1 && primitive.transform == transform &&
            primitive.coverage.kind == 2 && primitive.coverage.mode == 1 &&
            primitive.coverage.flags == 0 && primitive.coverage.aspect == 1 &&
            primitive.coverage.cornerRadii == .zero &&
            primitive.coverage.strokeWidth == 0 && primitive.coverage.blurDistance == 0
    }

    var canPrepareImageLayerFilter: Bool {
        guard next == nil, canPrepareDefaultLayerFilter else { return false }
        if canPrepareLayerClip { return true }
        guard let clip else { return false }
        // A retained mask is checked by its task after receiving the copy.
        if clip.next == nil, let mask = clip.clip as? RBDisplayList.LayerClip {
            return mask.mode <= 1 && mask.effect.isEmpty
        }
        return clip.containsOnlyCoverageClips(allowingInverse: true, allowingPaths: true)
    }

    func canPreparePrimitiveColor(_ paint: RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Color>) -> Bool {
        let coverage = paint.coverage
        let hard = coverage.kind == 2 && coverage.flags == 0 &&
            coverage.blurDistance == 0 && coverage.cornerRadii == .zero
        let shadow = coverage.kind == 3 && coverage.flags == 6 &&
            coverage.blurDistance.isFinite && coverage.blurDistance > 0
        let captured = hard && next == nil && canPrepareDefaultLayerFilter &&
            clip?.containsOnlyColorGaussianClips(transform: transform) == true
        return (canPreparePrimitiveLayerFilter || captured) &&
            paint.alpha == 1 && Self.isFiniteInvertible(paint.transform) &&
            transform.a == paint.transform.a && transform.b == paint.transform.b &&
            transform.c == paint.transform.c && transform.d == paint.transform.d &&
            coverage.mode == 1 && coverage.aspect == 1 && coverage.strokeWidth == 0 &&
            (hard || shadow) && paint.fill.value.colorSpace == .sRGB &&
            paint.fill.value.components.indices.allSatisfy {
                paint.fill.value.components[$0].isFinite &&
                    (0...1).contains(paint.fill.value.components[$0])
            }
    }

    var canPrepareLayerThreshold: Bool {
        guard clip == nil, let threshold = next as? RBDisplayList.AlphaThresholdStyle,
              threshold.next == nil, threshold.effect.canRenderPrepared,
              threshold.filterOptions.isEmpty, threshold.canPrepareLayerClip,
              Self.isFiniteInvertible(threshold.transform) else { return false }
        return canPrepareOrdinaryLayerFilter
    }

    private var canPrepareOrdinaryLayerFilter: Bool {
        let basis = RBAffineTransform(transform)
        let radii = filter.radii * basis.scale2()
        return canPrepareDefaultLayerFilter && filter.layerScale(basis.scale()) == 1 &&
            radii.x <= 5.25 && radii.y <= 5.25
    }

    fileprivate var canPrepareDefaultLayerFilter: Bool {
        guard filterOptions.subtracting(.linearColor).isEmpty,
              Self.isFiniteInvertible(transform), filter.canRenderPrepared else { return false }
        let basis = RBAffineTransform(transform)
        var prepared = filter
        prepared.radii *= basis.scale2()
        let scale = filter.layerScale(basis.scale())
        return scale.isFinite && scale > 0 && prepared.canRenderPrepared
    }
}

extension RBDisplayList.Style {
    var canPrepareBrightnessContrastChain: Bool {
        guard let next, next.next == nil, clip == nil, next.clip == nil,
              filterOptions.isEmpty, next.filterOptions.isEmpty,
              transform == next.transform, Self.isFiniteInvertible(transform) else { return false }
        return self is RBDisplayList.ColorFilterStyle<RBColorStyle.Brightness> &&
                next is RBDisplayList.ColorFilterStyle<RBColorStyle.Contrast> ||
            self is RBDisplayList.ColorFilterStyle<RBColorStyle.Contrast> &&
                next is RBDisplayList.ColorFilterStyle<RBColorStyle.Brightness>
    }

    var canPrepareCustomGaussianChain: Bool {
        guard let next, next.next == nil,
              transform == next.transform, Self.isFiniteInvertible(transform) else { return false }
        let blur = (self as? RBDisplayList.FilterStyle<RBFilter.GaussianBlur>) ??
            (next as? RBDisplayList.FilterStyle<RBFilter.GaussianBlur>)
        let color = self is RBDisplayList.FilterStyle<RBFilter.GaussianBlur> ? next : self
        guard let blur, blur.canPrepareDefaultLayerFilter,
              color is RBDisplayList.ColorFilterStyle<RBColorStyle.Brightness> ||
                color is RBDisplayList.ColorFilterStyle<RBColorStyle.Saturation> ||
                color is RBDisplayList.ColorFilterStyle<RBColorStyle.Contrast> ||
                color is RBDisplayList.ColorFilterStyle<RBColorStyle.HueRotation> ||
                color is RBDisplayList.ColorFilterStyle<RBColorStyle.AlphaMultiply> ||
                color is RBDisplayList.ColorFilterStyle<RBColorStyle.ColorMultiply> ||
                color is RBDisplayList.ColorMatrixStyle,
              color.filterOptions.isEmpty || color.filterOptions == .linearColor,
              let function = color.colorMatrixFunction,
              RBFilter.ColorMatrix(options: color.filterOptions, function: function,
                  isPremultiplied: color.isPremultipliedColorFilter).canRenderPrepared else { return false }
        return [clip, next.clip].allSatisfy { node in
            guard let node else { return true }
            guard node.next == nil, node.clip.mode == 0,
                  let primitive = node.clip as? RBDisplayList.GenericClip<RBCoverage.Primitive> else { return false }
            return primitive.alpha == 1 && primitive.transform == transform &&
                primitive.coverage.kind == 2 && primitive.coverage.mode == 1 &&
                primitive.coverage.flags == 0 && primitive.coverage.aspect == 1 &&
                primitive.coverage.cornerRadii == .zero &&
                primitive.coverage.strokeWidth == 0 && primitive.coverage.blurDistance == 0
        }
    }

    // Admit the complete connected chain before its receiving copy consumes
    // any Style. The retained Layer owns final Image flags across its filters.
    var canPrepareLayerFilterChain: Bool {
        if let blur = self as? RBDisplayList.FilterStyle<RBFilter.GaussianBlur> {
            return blur.canPrepareLayerFilter
        }
        guard let matrix = self as? RBDisplayList.ColorMatrixStyle,
              matrix.clip == nil, !matrix.usesDefaultColorSpace,
              Self.isFiniteInvertible(matrix.transform),
              let function = matrix.colorMatrixFunction,
              RBFilter.ColorMatrix(options: matrix.filterOptions, function: function,
                  isPremultiplied: matrix.isPremultiplied).canRenderPrepared else { return false }
        return next?.canPrepareLayerFilterChain ?? true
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
        func mapROI(_ bounds: inout RBRect, basis: inout RBAffineTransform,
                    transform: RBAffineTransform) {}
    }

    struct GaussianBlur: RecordedFilter {
        var radii: SIMD2<Float>
        let options: GraphicsContext.BlurOptions
        var flags: UInt16 = 0

        // Only the sampled Gaussian support rounds outward to whole pixels.
        static func pixelMargin(_ radius: Float) -> Float {
            (radius * 2.8).rounded(.up)
        }

        static func pixelMargins(_ radii: SIMD2<Float>) -> SIMD2<Float> {
            SIMD2(pixelMargin(radii.x), pixelMargin(radii.y))
        }

        init(radius: Float, options: GraphicsContext.BlurOptions) {
            radii = SIMD2(repeating: radius)
            self.options = options
            flags = (options.contains(.opaque) ? 1 : 0) |
                (options.contains(.dithersResult) ? 8 : 0)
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

        func mapROI(_ bounds: inout RBRect, basis: inout RBAffineTransform,
                    transform: RBAffineTransform) {
            bounds.move(&basis, to: transform)
            roi(&bounds)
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
            guard options == other.options, flags == other.flags else { return false }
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

        var supportsFiniteSourceSelection: Bool { false }

        func roi(_ bounds: inout RBRect, basis: inout RBAffineTransform) {
            var chain = RBVector<64, Style>()
            var current: Style? = self
            while let style = current {
                chain.append(style)
                current = style.next
            }
            for index in stride(from: chain.count - 1, through: 0, by: -1) {
                let style = chain[index]
                if let clip = style.clip {
                    bounds.moveIdentity(&basis)
                    bounds.intersect(clip.bounds)
                }
                style.mapROI(&bounds, basis: &basis)
            }
        }

        func mapROI(_ bounds: inout RBRect, basis: inout RBAffineTransform) {}

        func draw(_ item: Item, in layer: Layer, using builder: Builder) {
            // Styles without prepared owners still execute through the
            // retained command's raster adapter.
            item.style = self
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

        func canPreparePrimitive(_ source: GenericItem<RBCoverage.Primitive, RBFill.Color>) -> Bool {
            let coverage = source.coverage
            let inverseWithoutBlur = radius == 0 && options == [.shadowOnly, .invertsAlpha] &&
                next == nil && clip == nil && coverage.mode <= 1
            let drawsPair = next == nil && options.isEmpty
            let ordinaryBlur = radius > 0 && (options.isEmpty || options == .shadowOnly) &&
                (coverage.mode == 1 || drawsPair && coverage.mode == 0)
            if let next {
                guard options.isEmpty, clip == nil,
                      let blur = next as? FilterStyle<RBFilter.GaussianBlur>,
                      blur.transform == transform, blur.canPreparePrimitiveLayerFilter,
                      blur.filter.radii.x > 0,
                      blur.filter.radii.x == blur.filter.radii.y else { return false }
            }
            if let clip {
                guard clip.canReceivePrimitiveShadow else { return false }
                if !drawsPair, clip.next != nil { return false }
                if !drawsPair, !clip.isRectangular {
                    guard let primitive = clip.clip as? GenericClip<RBCoverage.Primitive>,
                          primitive.coverage.mode == 1 else { return false }
                }
            }
            guard Self.isFiniteInvertible(transform), filterOptions.isEmpty,
                  inverseWithoutBlur || ordinaryBlur, blendMode == .normal, radius.isFinite,
                  offset.x.isFinite, offset.y.isFinite,
                  source.clip == nil, Self.isFiniteInvertible(source.transform),
                  transform.a == source.transform.a, transform.b == source.transform.b,
                  transform.c == source.transform.c, transform.d == source.transform.d,
                  source.alpha == 1, source.blendMode == .normal,
                  source.coverage.kind == 2,
                  source.coverage.flags == 0, source.coverage.aspect == 1,
                  source.coverage.strokeWidth == 0, source.coverage.blurDistance == 0,
                  source.fill.value.colorSpace == .sRGB,
                  drawsPair || source.fill.value.components.w == 1,
                  color.colorSpace == .sRGB else { return false }
            return [color.components, source.fill.value.components].allSatisfy { components in
                components.indices.allSatisfy { components[$0].isFinite && (0...1).contains(components[$0]) }
            }
        }

        func makePrimitive(using builder: Builder, coverage: RBCoverage.Primitive, alpha: Float,
                           transform: CGAffineTransform, itemAlpha: Float,
                           blendMode: GraphicsContext.BlendMode) -> GenericItem<RBCoverage.Primitive, RBFill.Color> {
            var paint = color
            paint.components = SIMD4<Float>(SIMD4<Float16>(paint.components))
            paint.components.w = Float(Float16(paint.components.w) * Float16(alpha))
            let item = GenericItem(coverage: coverage, fill: RBFill.Color(value: paint), transform: transform, clip: nil)
            item.alpha = Float16(itemAlpha)
            item.blendMode = blendMode
            return item
        }

        func canPrepareNormalLayer(_ blur: RBFilter.GaussianBlur?,
                                   source: GenericItem<RBCoverage.Primitive, RBFill.Color>? = nil) -> Bool {
            if let clip {
                guard clip.next == nil, clip.clip.mode == 0,
                      let primitive = clip.clip as? GenericClip<RBCoverage.Primitive> else { return false }
                if !clip.isRectangular {
                    guard let source, primitive.alpha == 1, primitive.transform == transform,
                          primitive.coverage.cornerRadii == .zero,
                          canPreparePrimitive(source) else { return false }
                }
            }
            let gaussianSuccessor = blur == nil && clip == nil &&
                (next as? FilterStyle<RBFilter.GaussianBlur>).map {
                    $0.transform == transform && $0.canPreparePrimitiveLayerFilter &&
                        $0.filter.radii.x > 0 && $0.filter.radii.x == $0.filter.radii.y
                } == true
            guard options.isEmpty, next == nil || gaussianSuccessor, Self.isFiniteInvertible(transform),
                  blendMode == .normal, filterOptions.isEmpty,
                  radius.isFinite, radius > 0, offset.x.isFinite, offset.y.isFinite,
                  offset.x != 0 || offset.y != 0, color.colorSpace == .sRGB,
                  color.components.indices.allSatisfy({
                      color.components[$0].isFinite && (0...1).contains(color.components[$0])
                  }) else { return false }
            var added = RBFilter.GaussianBlur(radius: radius, options: [])
            added.radii *= RBAffineTransform(transform).scale2()
            if var combined = blur {
                guard combined.options.isEmpty, combined.canRenderPrepared,
                      combined.append(added) else { return false }
                return combined.canRenderPrepared && combined.layerScale(1) == 1
            }
            return added.canRenderPrepared && added.layerScale(1) == 1
        }

        func normalLayerPrimitiveSource(_ wrapper: LayerItem)
            -> GenericItem<RBCoverage.Primitive, RBFill.Color>? {
            guard let child = wrapper.layer, child.scale == 0, wrapper.effect.isEmpty,
                  child.flags == 0 || child.flags == 0x400, !child.isEmpty,
                  child.linkedItems.allSatisfy({ item in
                      guard let paint = item as? GenericItem<RBCoverage.Primitive, RBFill.Color>
                      else { return false }
                      return paint.style == nil && canPreparePrimitive(paint)
                  }) else { return nil }
            return child.firstItem as? GenericItem<RBCoverage.Primitive, RBFill.Color>
        }

        override var supportsFiniteSourceSelection: Bool {
            Self.isFiniteInvertible(transform) && radius.isFinite && radius >= 0 &&
                offset.x.isFinite && offset.y.isFinite && !options.contains(.invertsAlpha)
        }

        override func mapROI(_ bounds: inout RBRect, basis: inout RBAffineTransform) {
            guard abs(bounds.size.x) < .greatestFiniteMagnitude,
                  abs(bounds.size.y) < .greatestFiniteMagnitude else { return }
            bounds.move(&basis, to: RBAffineTransform(transform))
            var shadow = bounds
            shadow.outset(by: SIMD2(repeating: fmaxf(0, radius * 2.8)))
            shadow.origin -= SIMD2(Float(offset.x), Float(offset.y))
            if options.contains(.shadowOnly) { bounds = shadow }
            else { bounds.formUnion(shadow) }
        }

        override func draw(_ source: Item, in layer: Layer, using builder: Builder) {
            if let shadow = source.copyShadow(using: builder, style: self) {
                // The captured Clip is installed after translating the shadow;
                // each null-Style draw simplifies its own coverage independently.
                let basis = RBAffineTransform(transform)
                let offset = SIMD2(Double(Float(offset.x)), Double(Float(offset.y)))
                let translation = SIMD2((basis.x.x * offset.x).addingProduct(basis.y.x, offset.y),
                                        (basis.x.y * offset.x).addingProduct(basis.y.y, offset.y))
                shadow.applyTransform(CachedTransform(builder: builder,
                    transform: CGAffineTransform(translationX: translation.x, y: translation.y)),
                    applyingOuterState: false)
                shadow.headerFlags &= ~0x80
                shadow.style = next
                shadow.clip = builder.joinClipLists(shadow.clip, clip)
                builder.draw(shadow, in: layer)
                if !options.contains(.shadowOnly) {
                    source.style = next
                    source.clip = builder.joinClipLists(source.clip, clip)
                    builder.draw(source, in: layer)
                } else {
                    source.destroy()
                }
                return
            }
            let normal: Bool
            if source.alpha == 1, source.blendMode == .normal, source.clip == nil,
               let wrapper = source as? LayerItem, let child = wrapper.layer, child.scale == 0 {
                if let blur = child.firstFilter as? GenericFilter<RBFilter.GaussianBlur> {
                    normal = blur.next == nil && canPrepareNormalLayer(blur.filter,
                        source: (child.singleItem as? GenericItem<RBCoverage.Primitive, RBFill.Color>) ??
                            normalLayerPrimitiveSource(wrapper))
                } else {
                    normal = child.firstFilter == nil && child.flags == 0 &&
                        normalLayerPrimitiveSource(wrapper).map {
                            canPrepareNormalLayer(nil, source: $0)
                        } == true
                }
            } else {
                normal = false
            }
            guard source is LayerItem, canPrepareLayer || normal else {
                super.draw(source, in: layer, using: builder)
                return
            }
            // The foreground retains the original Layer and its filter chain.
            // Only the independent shadow copy receives the added filter chain.
            let shadow = normal ? source.copy(using: builder) : source
            let basis = RBAffineTransform(transform)
            let blur = GenericFilter(RBFilter.GaussianBlur(radius: radius, options: []))
            if let blurred = builder.applyLayerFilter(blur, to: shadow, basis: basis, clip: nil) {
                blurred.blendMode = blendMode
                let matrix = RBColorStyle.AlphaMultiply(color: color).colorMatrix(options: [])
                let function = RBColorStyle.MatrixFn(RBColorStyle.Matrix(matrix: matrix))
                if let output = builder.applyColorMatrixFunction(function, options: [], to: blurred,
                    transform: transform, clip: nil) {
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
            }
            if normal {
                source.style = next
                source.clip = builder.joinClipLists(source.clip, clip)
                builder.draw(source, in: layer)
            }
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
        override var supportsFiniteSourceSelection: Bool {
            guard let blur = filter as? RBFilter.GaussianBlur,
                  Self.isFiniteInvertible(transform) else { return false }
            return blur.radii.x.isFinite && blur.radii.y.isFinite &&
                blur.radii.x >= 0 && blur.radii.y >= 0
        }
        override func mapROI(_ bounds: inout RBRect, basis: inout RBAffineTransform) {
            filter.mapROI(&bounds, basis: &basis, transform: RBAffineTransform(transform))
        }
        override var supportsColorOperations: Bool { super.supportsColorOperations && filter.supportsColorOperations }
        override func draw(_ item: Item, in layer: Layer, using builder: Builder) {
            let paint = (item as? GenericItem1<RBCoverage.Path, RBFill.Image>)?.fill ??
                (item as? GenericItem1<RBCoverage.Primitive, RBFill.Image>)?.fill
            let gaussianStyle = self as? FilterStyle<RBFilter.GaussianBlur>
            let normalShadow = item.alpha == 1 && item.blendMode == .normal && item.clip == nil &&
                Self.isFiniteInvertible(transform) && clip == nil && filterOptions.isEmpty &&
                (next as? ShadowStyle).map { shadow in
                    gaussianStyle.map { gaussian in
                        var mapped = gaussian.filter
                        mapped.radii *= RBAffineTransform(transform).scale2()
                        let primitive = (item as? GenericItem<RBCoverage.Primitive, RBFill.Color>) ??
                            (item as? LayerItem).flatMap { shadow.normalLayerPrimitiveSource($0) }
                        return shadow.transform == transform && shadow.canPrepareNormalLayer(mapped,
                            source: primitive)
                    } == true
                } == true
            let layerShadow: Bool
            if normalShadow, let child = (item as? LayerItem)?.layer,
               child.scale == 0, child.firstFilter == nil, child.firstItem != nil,
               child.linkedItems.allSatisfy({ item in
                   guard let paint = item as? GenericItem1<RBCoverage.Primitive, RBFill.Color> else { return false }
                   return paint.style == nil && paint.clip == nil && paint.alpha == 1 && paint.blendMode == .normal
               }) {
                layerShadow = true
            } else {
                layerShadow = false
            }
            let groupedColor: Bool
            if let style = gaussianStyle, style.canPreparePrimitiveLayerFilter,
               let wrapper = item as? LayerItem, let child = wrapper.layer,
               wrapper.effect.isEmpty, wrapper.alpha == 1, wrapper.blendMode == .normal,
               wrapper.clip == nil, !child.isEmpty {
                let sourceFilters: Bool
                if child.flags == 0, child.scale == 0, child.firstFilter == nil {
                    sourceFilters = true
                } else if child.flags == 0x400, child.scale == 1,
                          let blur = child.firstFilter as? GenericFilter<RBFilter.GaussianBlur>,
                          blur.canRenderPrepared,
                          let matrix = blur.next as? GenericFilter<RBFilter.ColorMatrix>,
                          matrix.next == nil, matrix.canRenderPrepared,
                          !matrix.filter.function.hasAlphaOffset {
                    sourceFilters = true
                } else { sourceFilters = false }
                groupedColor = sourceFilters && child.linkedItems.allSatisfy { source in
                    guard let paint = source as? GenericItem<RBCoverage.Primitive, RBFill.Color>
                    else { return false }
                    let coverage = paint.coverage
                    return paint.style == nil && paint.clip == nil && paint.alpha == 1 &&
                        paint.blendMode == .normal && Self.isFiniteInvertible(paint.transform) &&
                        paint.transform.a == transform.a && paint.transform.b == transform.b &&
                        paint.transform.c == transform.c && paint.transform.d == transform.d &&
                        coverage.kind == 2 && coverage.mode == 1 && coverage.flags == 0 &&
                        coverage.aspect == 1 && coverage.cornerRadii == .zero &&
                        coverage.strokeWidth == 0 && coverage.blurDistance == 0 &&
                        paint.fill.value.colorSpace == .sRGB &&
                        paint.fill.value.components.indices.allSatisfy {
                            paint.fill.value.components[$0].isFinite &&
                            (0...1).contains(paint.fill.value.components[$0])
                        }
                }
            } else { groupedColor = false }
            let capturedPrimitiveColor: Bool
            if let style = gaussianStyle,
               let paint = item as? GenericItem<RBCoverage.Primitive, RBFill.Color> {
                capturedPrimitiveColor = style.canPreparePrimitiveColor(paint)
            } else {
                capturedPrimitiveColor = false
            }
            let primitiveColor = builder.profile.rawValue == 1 && !builder.preservesExecutionCommands &&
                item is GenericItem1<RBCoverage.Primitive, RBFill.Color> &&
                item.blendMode == .normal && item.clip == nil &&
                (next == nil || normalShadow) &&
                (clip == nil || clip!.isRectangular || capturedPrimitiveColor) && filterOptions.isEmpty &&
                Self.isFiniteInvertible(transform) && (self as? FilterStyle<RBFilter.GaussianBlur>).map {
                    let axes = RBAffineTransform(transform).scale2()
                    return $0.filter.radii.x == $0.filter.radii.y &&
                        $0.filter.radii.x.isFinite && $0.filter.radii.x >= 0 &&
                        axes.x.isFinite && axes.y.isFinite && axes.x > 0 && axes.y > 0 &&
                        $0.filter.layerScale(RBAffineTransform(transform).scale()) > 0
                } == true
            let customSource: Item
            if let group = item as? LayerItem, group.style == nil,
               group.clip == nil || group.clip?.next == nil &&
                group.clip?.clip is GenericClip<RBCoverage.Primitive> &&
                group.clip?.containsOnlyColorGaussianClips(transform: transform) == true,
               group.alpha == 1, group.blendMode == .normal, group.effect.isEmpty,
               let child = group.layer, child.scale == 0, child.flags == 0x80,
               let matrix = child.firstFilter as? GenericFilter<RBFilter.ColorMatrix>,
               matrix.next == nil,
               matrix.filter.canRenderPreparedCustomPaint,
               matrix.filter.function.next == nil, let source = child.singleItem {
                customSource = source
            } else {
                customSource = item
            }
            let customPaint: Bool
            if let style = gaussianStyle,
               let paint = customSource as? GenericItem1<RBCoverage.Primitive, RBFill.Custom>,
               style.canPreparePrimitiveLayerFilter || style.canPrepareCustomGaussianChain ||
                style.canPrepareLayerFilter && paint.clip == nil {
                let coverage = paint.coverage
                customPaint = paint.alpha == 1 && paint.blendMode == .normal &&
                    (paint.clip?.containsOnlyCoverageClips(allowingInverse: false, allowingPaths: false) ?? true) &&
                    Self.isFiniteInvertible(paint.transform) &&
                    paint.transform.a == transform.a && paint.transform.b == transform.b &&
                    paint.transform.c == transform.c && paint.transform.d == transform.d &&
                    coverage.kind == 2 && coverage.mode == 1 && coverage.flags == 0 &&
                    coverage.aspect == 1 && coverage.cornerRadii == .zero &&
                    coverage.strokeWidth == 0 && coverage.blurDistance == 0
            } else if let style = gaussianStyle,
                      style.canPreparePrimitiveLayerFilter || style.canPrepareCustomGaussianChain,
                      let paint = customSource as? GenericItem1<RBCoverage.Path, RBFill.Custom> {
                customPaint = paint.alpha == 1 && paint.blendMode == .normal &&
                    (paint.clip?.containsOnlyCoverageClips(allowingInverse: false, allowingPaths: false) ?? true) &&
                    Self.isFiniteInvertible(paint.transform) &&
                    paint.transform.a == transform.a && paint.transform.b == transform.b &&
                    paint.transform.c == transform.c && paint.transform.d == transform.d &&
                    paint.coverage.rule <= 1 && paint.coverage.mode <= 1
            } else {
                customPaint = false
            }
            guard let style = gaussianStyle,
                  primitiveColor || customPaint || capturedPrimitiveColor || layerShadow || groupedColor ||
                    style.canPrepareLayerFilter ||
                    (paint != nil || (item as? LayerItem)?.layer?.canCompositeTiledImage == true) &&
                        style.canPrepareImageLayerFilter ||
                    item is LayerItem && style.canPrepareLayerThreshold,
                  primitiveColor || customPaint ||
                    capturedPrimitiveColor && builder.profile.rawValue != 0 && !builder.preservesExecutionCommands ||
                    item is LayerItem && (item.recording == nil || !builder.preservesExecutionCommands) || paint.map({
                      $0.destinationRect == nil && [.none, .low].contains($0.image.interpolation)
                  }) == true else {
                super.draw(item, in: layer, using: builder)
                return
            }
            let output: Item
            if style.filter.radii.x > 0 || style.filter.radii.y > 0 {
                var filter = style.filter
                if style.filterOptions.contains(.linearColor) { filter.flags |= 2 }
                guard let filtered = builder.applyLayerFilter(GenericFilter(filter), to: item,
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

        override var canPrepareLayerClip: Bool {
            if super.canPrepareLayerClip { return true }
            // The recorded Style can still carry its enclosing rectangle.
            // Keep that owner until Layer.append removes the covering clip.
            guard let clip, clip.clip.mode == 0,
                  clip.clip is GenericClip<RBCoverage.Primitive>,
                  let outer = clip.next, outer.next == nil, outer.isRectangular
            else { return false }
            return outer.clip.contains(clip.clip.bounds)
        }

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
            // A typed Primitive can become the retained filter's child without
            // transferring its original command recording to the new wrapper.
            let typedPrimitive = (item.recording == nil || !builder.preservesExecutionCommands) &&
                item is GenericItem<RBCoverage.Primitive, RBFill.Color>
            guard item is LayerItem || typedPrimitive,
                  effect.canRenderPrepared, filterOptions.isEmpty,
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
        override func mapROI(_ bounds: inout RBRect, basis: inout RBAffineTransform) {
            guard abs(bounds.size.x) < .greatestFiniteMagnitude,
                  abs(bounds.size.y) < .greatestFiniteMagnitude else { return }
            if layer != nil && !options.contains(.ignoresSecondaryDOD) {
                bounds = .infinite
                return
            }
            let border = SIMD2(Float(border.width), Float(border.height))
            if border != .zero {
                bounds.move(&basis, to: RBAffineTransform(transform))
                bounds.outset(by: SIMD2(fmaxf(abs(border.x), 0), fmaxf(abs(border.y), 0)))
            }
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
        override var supportsFiniteSourceSelection: Bool { Self.isFiniteInvertible(transform) }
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
        override var supportsFiniteSourceSelection: Bool { Self.isFiniteInvertible(transform) }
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
                        copy.clipBoundingRect = copy.clipBoundingRect.intersectionBounds(outerClipBounds)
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
