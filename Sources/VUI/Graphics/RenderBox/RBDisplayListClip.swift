//
//  File: RBDisplayListClip.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation

// Swift constraints for the coverage operations used by clip templates.
protocol RBCoverageValue {
    mutating func bounds(transform: CGAffineTransform, flags: RBDisplayList.BoundsFlags) -> RBRect
    func minScale(transform: CGAffineTransform) -> Float
    func copy(in heap: RBHeap.Storage) -> Self
    mutating func destroy()
}

extension RBCoverageValue {
    func copy(in heap: RBHeap.Storage) -> Self { self }
    mutating func destroy() {}
}

protocol RBClipCoverageValue: RBCoverageValue {
    static var supportsClipSimplification: Bool { get }
    func simplify(using visitor: RBCoverage.Visitor)
    func contains(_ bounds: RBRect, transform: CGAffineTransform) -> Bool
    func rectangular(transform: CGAffineTransform) -> Bool
    func simplify(transform: CGAffineTransform, coverage: inout RBCoverage.Primitive,
                  coverageTransform: inout CGAffineTransform) -> Bool
}

extension RBClipCoverageValue {
    static var supportsClipSimplification: Bool { false }
    func simplify(using visitor: RBCoverage.Visitor) {}
    func contains(_ bounds: RBRect, transform: CGAffineTransform) -> Bool { false }
}

extension RBCoverage.Primitive: RBClipCoverageValue {
    func minScale(transform: CGAffineTransform) -> Float { kind >= 2 && mode == 1 ? 1 : 0 }
}
extension RBCoverage.Path: RBClipCoverageValue {
    static var supportsClipSimplification: Bool { true }
    func minScale(transform: CGAffineTransform) -> Float { mode == 1 ? 1 : 0 }
    mutating func destroy() { path.release() }
    func rectangular(transform: CGAffineTransform) -> Bool { false }
    func simplify(transform: CGAffineTransform, coverage: inout RBCoverage.Primitive,
                  coverageTransform: inout CGAffineTransform) -> Bool { false }
}

extension RBCoverage.Stroke: RBClipCoverageValue where Path == RBCoverage.StrokeablePath {
    static var supportsClipSimplification: Bool { true }
    func rectangular(transform: CGAffineTransform) -> Bool { false }
    func simplify(transform: CGAffineTransform, coverage: inout RBCoverage.Primitive,
                  coverageTransform: inout CGAffineTransform) -> Bool { false }
}

extension RBCoverage.Glyphs: RBClipCoverageValue {
    func rectangular(transform: CGAffineTransform) -> Bool { false }
    func simplify(transform: CGAffineTransform, coverage: inout RBCoverage.Primitive,
                  coverageTransform: inout CGAffineTransform) -> Bool { false }
}

extension RBDisplayList {
    class Clip: RBHeapObject {
        enum Execution {
            case command(GraphicsContext.DrawingClip)
            case glyphs(RBRecordedGlyphMask)
        }

        struct Header {
            var bounds: RBRect
            var mode: UInt8
            var flags: UInt8
            fileprivate var execution: Execution?
        }

        struct Record<Value> {
            var header: Header
            var value: Value
        }

        private var record: UnsafeMutableRawPointer?
        private let allocation: UnsafeMutableRawPointer
        private let allocationOwner: ObjectIdentifier?
        private let destroyRecord: (UnsafeMutableRawPointer) -> Void
        private let headerAddress: UnsafeMutablePointer<Header>
        private var registered = false

        var isRetired: Bool { record == nil }
        var ownsScopedPayload: Bool { allocationOwner == nil }

        private var header: UnsafeMutablePointer<Header> {
            precondition(record != nil, "Clip payload has retired")
            return headerAddress
        }

        fileprivate(set) var bounds: RBRect {
            get { header.pointee.bounds }
            set { header.pointee.bounds = newValue }
        }
        var mode: UInt8 { header.pointee.mode }
        var flags: UInt8 {
            get { header.pointee.flags }
            set { header.pointee.flags = newValue }
        }

        var command: GraphicsContext.DrawingClip {
            switch header.pointee.execution {
            case let .command(command):
                return command
            case .glyphs:
                guard let clip = self as? GenericClip<RBCoverage.Glyphs> else {
                    preconditionFailure("A Glyph execution input requires its typed Clip.")
                }
                return GraphicsContext.DrawingClip(transform: .identity, contents: .glyphs(clip))
            case nil:
                preconditionFailure("A concrete Clip must provide its execution command.")
            }
        }

        var recordedGlyphMask: RBRecordedGlyphMask? {
            if case let .glyphs(mask) = header.pointee.execution { return mask }
            return nil
        }

        var drawingCommand: GraphicsContext.DrawingClip { command }

        func minScale() -> Float {
            preconditionFailure("Minimum scale requires a concrete clip coverage owner.")
        }

        init<Value>(heap: RBHeap.Storage?, bounds: RBRect, mode: UInt8, flags: UInt8,
                    command: GraphicsContext.DrawingClip? = nil, execution: Execution? = nil, value: Value) {
            let value = Record(header: Header(bounds: bounds, mode: mode, flags: flags,
                                              execution: execution ?? command.map(Execution.command)), value: value)
            let pointer: UnsafeMutablePointer<Record<Value>>
            if let heap {
                allocationOwner = ObjectIdentifier(heap)
                pointer = heap.emplace(value)
            } else {
                // Reconstructed commands own their storage outside the arena.
                // The fields use private typed storage.
                allocationOwner = nil
                pointer = .allocate(capacity: 1)
                pointer.initialize(to: value)
            }
            let raw = UnsafeMutableRawPointer(pointer)
            record = raw
            allocation = raw
            headerAddress = raw.advanced(by: MemoryLayout<Record<Value>>.offset(of: \.header)!)
                .assumingMemoryBound(to: Header.self)
            destroyRecord = { $0.assumingMemoryBound(to: Record<Value>.self).deinitialize(count: 1) }
        }

        convenience init(heap: RBHeap.Storage? = nil, bounds: RBRect, mode: UInt8, flags: UInt8,
                         command: GraphicsContext.DrawingClip? = nil) {
            self.init(heap: heap, bounds: bounds, mode: mode, flags: flags, command: command, value: ())
        }

        func value<Value>(as type: Value.Type) -> UnsafeMutablePointer<Value> {
            guard let record else { preconditionFailure("Clip payload has retired") }
            return record.advanced(by: MemoryLayout<Record<Value>>.offset(of: \.value)!)
                .assumingMemoryBound(to: Value.self)
        }

        final func registerHeapObject(in heap: RBHeap.Storage) {
            precondition(allocationOwner == ObjectIdentifier(heap), "Clip must register with its allocating Heap")
            precondition(!registered && !isRetired, "Clip already belongs to a Heap")
            registered = true
        }

        final func destroyHeapObject() {
            precondition(registered && !isRetired, "Clip payload already retired")
            release()
        }

        final func release() {
            guard let record else { preconditionFailure("Clip payload already retired") }
            destroy()
            header.pointee.execution = nil
            self.record = nil
            destroyRecord(record)
        }

        func destroy() {}

        // Command-only adapters keep their prior containment admission until
        // their concrete coverage operation is connected.
        func contains(_ bounds: RBRect) -> Bool { false }

        deinit {
            if let record {
                precondition(ownsScopedPayload, "Clip must be registered or released before its allocating Heap retires")
                destroyRecord(record)
            }
            if ownsScopedPayload { allocation.deallocate() }
        }

        func simplifyCoverage(_ coverage: inout RBCoverage.Primitive,
                              transform: inout CGAffineTransform) -> Bool {
            false
        }

        func copy(using transform: CachedTransform, tail: ClipList?, inverse: Bool) -> ClipList? {
            let command = GraphicsContext.DrawingClip(
                transform: transform.transformCTM(command.transform), contents: command.contents, alpha: command.alpha, effect: command.effect)
            let copy = Clip(heap: transform.builder.heap, bounds: bounds.applying(transform.clipTransform),
                            mode: inverse ? (mode == 0 ? 1 : 0) : mode,
                            flags: flags | (transform.builder.profile.rawValue == 0 ? 0 : 4),
                            command: command)
            return transform.makeClipList(value: copy, next: tail)
        }

        static func make(_ command: GraphicsContext.DrawingClip, heap: RBHeap.Storage? = nil,
                         prepared: Bool = false, source: RBShapeData? = nil) -> Clip {
            switch command.contents {
            case let .path(path, style, options):
                let mode: UInt8 = options.contains(.inverse) ? 1 : 0
                if let source, let heap {
                    let factory = ClipFactory(heap: heap, alpha: command.alpha, mode: mode,
                        transform: command.transform, prepared: prepared, command: command)
                    source.apply(factory)
                    if let result = factory.result { return result }
                }
                if var primitive = RBCoverage.Primitive(path: path) {
                    primitive.mode = style.isAntialiased ? 0 : 1
                    return make(coverage: primitive, command: command, heap: heap, prepared: prepared, mode: mode)
                }
                if case .path = path.storage {
                    return make(coverage: RBCoverage.Path(path: path, style: style), command: command,
                                heap: heap, prepared: prepared, mode: mode)
                }
                return Clip(heap: heap, bounds: mode == 1 ? .infinite : RBRect(path.boundingBoxOfPath).applying(command.transform),
                            mode: mode, flags: 0, command: command)
            case let .layer(contents, opacity, options):
                let mode: UInt8 = options.contains(.inverse) ? 1 : 0
                return LayerClip(heap: heap, contents: contents, effect: command.effect, opacity: Float(opacity), mode: mode,
                                 command: command, ownsPrimaryLayer: heap != nil && !(contents is RBMovedDisplayListContents))
            case let .item(clip):
                return clip
            case let .glyphs(clip):
                return clip
            }
        }

        private static func make<Coverage: RBClipCoverageValue>(
            coverage: Coverage,
            command: GraphicsContext.DrawingClip, heap: RBHeap.Storage?, prepared: Bool, mode: UInt8) -> Clip {
            if let heap {
                let factory = ClipFactory(heap: heap, alpha: command.alpha, mode: mode,
                    transform: command.transform, prepared: prepared, command: command)
                factory(coverage)
                return factory.result!
            }
            return GenericClip(coverage: coverage, transform: command.transform, alpha: command.alpha,
                               mode: mode, command: command, additionalFlags: prepared ? 4 : 0)
        }
    }

    final class GenericClip<Coverage: RBClipCoverageValue>: Clip {
        struct Value {
            var coverage: Coverage
            var transform: CGAffineTransform
            var alpha: Float
        }

        var coverage: Coverage { value(as: Value.self).pointee.coverage }
        var transform: CGAffineTransform { value(as: Value.self).pointee.transform }
        var alpha: Float { value(as: Value.self).pointee.alpha }

        override func minScale() -> Float { coverage.minScale(transform: transform) }

        override var drawingCommand: GraphicsContext.DrawingClip {
            var command = self.command
            command.alpha = alpha
            return command
        }

        convenience init(heap: RBHeap.Storage? = nil, coverage: Coverage, transform: CGAffineTransform, alpha: Float,
                         mode: UInt8, command: GraphicsContext.DrawingClip, additionalFlags: UInt8 = 0) {
            self.init(heap: heap, coverage: coverage, transform: transform, alpha: alpha,
                      mode: mode, execution: .command(command), additionalFlags: additionalFlags)
        }

        fileprivate init(heap: RBHeap.Storage?, coverage: Coverage, transform: CGAffineTransform, alpha: Float,
                         mode: UInt8, execution: Execution, additionalFlags: UInt8 = 0) {
            var coverage = heap.map { coverage.copy(in: $0) } ?? coverage
            let bounds: RBRect
            var flags: UInt8 = 0
            if mode == 1 { bounds = .infinite }
            else if mode != 0 || alpha == 0 { bounds = RBRect(.zero) }
            else {
                bounds = coverage.bounds(transform: transform, flags: [])
                if alpha == 1, coverage.rectangular(transform: transform) { flags |= 1 }
            }
            super.init(heap: heap, bounds: bounds, mode: mode, flags: flags | additionalFlags, execution: execution,
                       value: Value(coverage: coverage, transform: transform, alpha: alpha))
        }

        override func contains(_ bounds: RBRect) -> Bool {
            switch mode {
            case 0:
                return alpha == 1 && coverage.contains(bounds, transform: self.transform)
            case 1:
                return alpha == 0 || !value(as: Value.self).pointee.coverage
                    .bounds(transform: self.transform, flags: []).intersects(bounds)
            default:
                return false
            }
        }

        override func copy(using transform: CachedTransform, tail: ClipList?, inverse: Bool) -> ClipList? {
            let basis = transform.transformCTM(self.transform)
            let mode: UInt8 = inverse ? (self.mode == 0 ? 1 : 0) : self.mode
            let prepared = transform.builder.profile.rawValue != 0
            var result: Clip?
            if Coverage.supportsClipSimplification, flags & 4 == 0, prepared {
                let visitor = GenericClipCopyVisitor(source: self, heap: transform.builder.heap,
                    mode: mode, transform: basis)
                coverage.simplify(using: visitor)
                result = visitor.result
            }
            if result == nil {
                let execution: Execution
                if let mask = recordedGlyphMask {
                    execution = .glyphs(mask.copy(using: transform))
                } else {
                    execution = .command(GraphicsContext.DrawingClip(transform: basis, contents: command.contents))
                }
                result = GenericClip(heap: transform.builder.heap, coverage: coverage, transform: basis,
                                     alpha: alpha, mode: mode, execution: execution)
            }
            let clip = result!
            clip.flags |= (flags & 4) | (prepared ? 4 : 0)
            return transform.makeClipList(value: clip, next: tail)
        }

        override func destroy() {
            value(as: Value.self).pointee.coverage.destroy()
        }

        override func simplifyCoverage(_ value: inout RBCoverage.Primitive,
                                       transform: inout CGAffineTransform) -> Bool {
            guard mode == 0, alpha == 1 else { return false }
            return coverage.simplify(transform: self.transform, coverage: &value,
                                     coverageTransform: &transform)
        }
    }

    typealias ClipList = RBListNode<Clip>

    final class LayerClip: Clip {
        struct Value {
            var contents: any RBLayerExecutionContents
            var effect: Layer.Effect
            var opacity: Float
            var ownsPrimaryLayer: Bool
        }

        private var payload: UnsafeMutablePointer<Value> { value(as: Value.self) }
        private(set) var contents: any RBLayerExecutionContents {
            get { payload.pointee.contents }
            set { payload.pointee.contents = newValue }
        }
        var effect: Layer.Effect { payload.pointee.effect }
        var opacity: Float { payload.pointee.opacity }

        override func minScale() -> Float { contents.rootLayer?.minScale() ?? 0 }

        init(heap: RBHeap.Storage? = nil, contents: any RBLayerExecutionContents, effect: Layer.Effect = .init(), opacity: Float, mode: UInt8,
             command: GraphicsContext.DrawingClip, ownsPrimaryLayer: Bool = false) {
            var bounds = contents.clipBounds
            if mode != 1 { effect.apply(to: &bounds) }
            super.init(heap: heap, bounds: mode == 1 ? .infinite : bounds.applying(command.transform),
                       mode: mode, flags: 2, command: command,
                       value: Value(contents: contents, effect: effect, opacity: opacity, ownsPrimaryLayer: ownsPrimaryLayer))
        }

        deinit { if ownsScopedPayload && !isRetired { destroy() } }

        override func destroy() {
            guard !isRetired else { return }
            let ownsPrimaryLayer = payload.pointee.ownsPrimaryLayer
            let contents = self.contents
            self.contents = RBLayerExecutionView(layer: nil, profile: contents.profile)
            // Direct and copied children belong to the Clip. Embedded moved
            // Contents keep their own retirement authority.
            if ownsPrimaryLayer { contents.rootLayer?.destroy() }
            withExtendedLifetime(contents) {}
        }

        override func contains(_ query: RBRect) -> Bool {
            guard mode == 1 else { return false }
            guard opacity != 0, contents.rootLayer != nil else { return true }
            var bounds = contents.clipBounds
            effect.apply(to: &bounds)
            return !bounds.intersects(query)
        }

        override func copy(using transform: CachedTransform, tail: ClipList?, inverse: Bool) -> ClipList? {
            let builder = transform.builder
            if builder.profile.rawValue != 0, opacity == 0 { return tail }
            // Select clip conversion after preparing the receiving layer.
            // A recorded wrapper can reduce to the same primitive that an
            // immediate builder already installed before constructing its clip.
            if builder.profile.rawValue != 0, !inverse, mode == 0,
               opacity.isFinite, opacity > 0, opacity <= 1, effect.isEmpty,
               Style.isFiniteInvertible(command.transform),
               Style.isFiniteInvertible(transform.clipTransform),
               let source = contents.rootLayer, source.firstFilter == nil,
               let wrapper = source.singleItem as? LayerItem,
               wrapper.style == nil, wrapper.blendMode == .normal,
               wrapper.alpha.isFinite, (0...1).contains(wrapper.alpha),
               let child = wrapper.layer,
               builder.canMergeLayerItem(child, effect: wrapper.effect, flags: 0),
               let input = child.singleItem as? GenericItem<RBCoverage.Primitive, RBFill.Color>,
               input.recording != nil, input.canMakeClip,
               input.alpha.isFinite, (0...1).contains(input.alpha),
               (0...1).contains(input.fill.value.components.w),
               Style.isFiniteInvertible(input.transform),
               input.state.deviceClipBoundingRect.contains(input.bounds(flags: []).cgRect) {
                let layer = source.copy(using: builder)
                if let item = builder.mergeLayerItem(layer, inverse: false) {
                    layer.destroy()
                    let basis = layerTransform(using: transform)
                    let result = transferClips(from: item, using: basis, tail: tail, inverse: false)
                    return transform.makeClipList(from: item, alpha: opacity, mode: mode, next: result)
                }
            }
            if builder.profile.rawValue != 0, !inverse, mode <= 1, effect.isEmpty,
               opacity.isFinite, opacity > 0, opacity <= 1,
               let source = contents.rootLayer, source.firstFilter == nil,
               let wrapper = source.singleItem as? LayerItem, wrapper.effect.isEmpty,
               let child = wrapper.layer, child.firstFilter == nil, child.hasMultipleItems,
               child.linkedItems.allSatisfy({ $0 is GenericItem1<RBCoverage.Primitive, RBFill.Color> }),
               Style.isFiniteInvertible(command.transform), Style.isFiniteInvertible(transform.clipTransform) {
                let layer = source.copy(using: builder)
                // Preparation may flatten a recorded group. Only the resulting
                // color primitives can enter this alpha-only mask task.
                if layer.firstFilter == nil, !layer.isEmpty,
                   layer.linkedItems.allSatisfy({ $0 is GenericItem1<RBCoverage.Primitive, RBFill.Color> && $0.style == nil }) {
                    layer.applyTransform(layerTransform(using: transform))
                    layer.discardColor()
                    let contents = RBLayerExecutionView(layer: layer, profile: builder.profile)
                    let command = GraphicsContext.DrawingClip(transform: .identity,
                        contents: .layer(contents, Double(opacity), mode == 1 ? .inverse : []))
                    let copy = LayerClip(heap: builder.heap, contents: contents, opacity: opacity,
                        mode: mode, command: command, ownsPrimaryLayer: true)
                    return transform.makeClipList(value: copy, next: tail)
                }
                layer.destroy()
            }
            let preparesCustom: Bool
            if let input = contents.rootLayer?.singleItem,
               let style = input.style as? CustomEffectStyle {
                preparesCustom = style.canPrepareEffect &&
                    input is GenericItem1<RBCoverage.Primitive, RBFill.Color>
            } else {
                preparesCustom = (contents.rootLayer?.singleItem as? LayerItem)?.effect.layerEffect
                    is GenericEffect<RBCustomEffect>
            }
            if builder.profile.rawValue == 0, preparesCustom, effect.isEmpty,
               let source = contents.rootLayer {
                let layer = source.copy(using: builder)
                layer.applyTransform(layerTransform(using: transform))
                let contents = RBLayerExecutionView(layer: layer, profile: builder.profile)
                let copiedMode: UInt8 = inverse ? (mode == 0 ? 1 : 0) : mode
                let command = GraphicsContext.DrawingClip(transform: .identity,
                    contents: .layer(contents, Double(opacity), copiedMode == 1 ? .inverse : []))
                return transform.makeClipList(value: LayerClip(heap: builder.heap, contents: contents, opacity: opacity,
                    mode: copiedMode, command: command, ownsPrimaryLayer: true), next: tail)
            }
            let preparesColorStroke = contents.rootLayer?.singleItem
                is GenericItem1<RBCoverage.Stroke<RBCoverage.StrokeablePath>, RBFill.Color> ||
                (contents.rootLayer?.singleItem as? LayerItem)?.layer?.singleItem
                    is GenericItem1<RBCoverage.Stroke<RBCoverage.StrokeablePath>, RBFill.Color>
            let preparesGlyphs = contents.rootLayer?.singleItem is GenericItem1<RBCoverage.Glyphs, RBFill.Color> ||
                (contents.rootLayer?.singleItem as? LayerItem)?.layer?.singleItem
                    is GenericItem1<RBCoverage.Glyphs, RBFill.Color>
            let preparesColorPath = contents.rootLayer?.singleItem is GenericItem1<RBCoverage.Path, RBFill.Color> ||
                (contents.rootLayer?.singleItem as? LayerItem)?.layer?.singleItem
                    is GenericItem1<RBCoverage.Path, RBFill.Color>
            let preparesPrimitiveThreshold: Bool
            if !inverse, mode == 0, opacity == 1, effect.isEmpty,
               command.transform == .identity,
               transform.clipTransform.b == 0, transform.clipTransform.c == 0,
               transform.clipTransform.a == transform.clipTransform.d,
               transform.clipTransform.a > 0,
               transform.clipTransform.tx == 0, transform.clipTransform.ty == 0,
               Style.isFiniteInvertible(transform.clipTransform),
               let source = contents.rootLayer, source.scale == 0,
               let input = source.singleItem as? GenericItem1<RBCoverage.Primitive, RBFill.Color>,
               input.alpha == 1, input.blendMode == .normal {
                if let filter = source.firstFilter as? GenericFilter<RBAlphaThresholdEffect> {
                    preparesPrimitiveThreshold = filter.next == nil && filter.canRenderPrepared &&
                        input.style == nil
                } else if source.firstFilter == nil, let style = input.style as? AlphaThresholdStyle {
                    preparesPrimitiveThreshold = style.next == nil && style.canPrepareLayerClip &&
                        style.effect.canRenderPrepared && style.filterOptions.isEmpty &&
                        Style.isFiniteInvertible(style.transform) &&
                        (input.recording == nil || !builder.preservesExecutionCommands)
                } else {
                    preparesPrimitiveThreshold = false
                }
            } else {
                preparesPrimitiveThreshold = false
            }
            if let source = contents.rootLayer,
               effect.layerEffect is GenericEffect<RBCustomEffect> ||
                builder.profile.rawValue != 0 && effect.isEmpty &&
                (preparesCustom || preparesColorStroke || preparesGlyphs || preparesColorPath ||
                    preparesPrimitiveThreshold) {
                let layer = source.copy(using: builder)
                let basis = layerTransform(using: transform)
                let copiedMode: UInt8 = inverse ? (mode == 0 ? 1 : 0) : mode
                if effect.isEmpty {
                    let simplified = builder.simplifyClipLayer(layer, inverse: copiedMode == 1)
                    if let item = simplified.item {
                        let result = transferClips(from: item, using: basis, tail: tail, inverse: false)
                        return transform.makeClipList(from: item, alpha: opacity, mode: copiedMode, next: result)
                    }
                }
                var copiedEffect = effect.copy(using: builder)
                layer.applyTransform(basis)
                copiedEffect.applyTransform(basis)
                layer.discardColor(copiedEffect)
                let contents = RBLayerExecutionView(layer: layer, profile: builder.profile)
                let command = GraphicsContext.DrawingClip(transform: .identity,
                    contents: .layer(contents, Double(opacity), copiedMode == 1 ? .inverse : []), effect: copiedEffect)
                return transform.makeClipList(value: LayerClip(heap: builder.heap, contents: contents, effect: copiedEffect,
                    opacity: opacity, mode: copiedMode, command: command, ownsPrimaryLayer: true), next: tail)
            }
            let preparesProjection = (contents.singleItem as? LayerItem).map {
                $0.effect.projection != nil || $0.style is GeometryMatrixStyle<RBGeometryStyle.Projection>
            } ?? false
            if let source = contents.rootLayer,
               effect.projection != nil || preparesProjection {
                let layer = source.copy(using: builder)
                let basis = layerTransform(using: transform)
                let copiedMode = inverse ? (mode == 0 ? UInt8(1) : 0) : mode
                // An isolated prepared projection group transfers its owned
                // input and Effect to the clip. Other style/filter reductions
                // keep their existing execution path.
                if builder.profile.rawValue != 0, effect.isEmpty,
                   layer.flags == 0, let item = layer.singleItem as? LayerItem,
                   item.effect.projection != nil, item.layer?.flags == 0,
                   let extracted = builder.mergeLayerItem(layer, inverse: copiedMode == 1) {
                    let result = transferClips(from: extracted, using: basis, tail: tail, inverse: inverse)
                    return transform.makeClipList(from: extracted, alpha: opacity, mode: copiedMode, next: result)
                }
                if effect.projection != nil {
                    var effect = effect.copy(using: builder)
                    layer.applyTransform(basis)
                    effect.applyTransform(basis)
                    if builder.profile.rawValue != 0 { layer.discardColor(effect) }
                    let contents = RBLayerExecutionView(layer: layer, profile: builder.profile)
                    let command = GraphicsContext.DrawingClip(transform: .identity,
                        contents: .layer(contents, Double(opacity), copiedMode == 1 ? .inverse : []),
                        effect: effect)
                    return transform.makeClipList(value: LayerClip(heap: builder.heap, contents: contents, effect: effect,
                        opacity: opacity, mode: copiedMode, command: command, ownsPrimaryLayer: true), next: tail)
                }
            }
            if builder.profile.rawValue != 0, !inverse, mode <= 1,
               opacity.isFinite, opacity > 0, opacity <= 1, effect.isEmpty,
               Style.isFiniteInvertible(command.transform),
               Style.isFiniteInvertible(transform.clipTransform),
               let source = contents.rootLayer, source.canPrepareImageGaussianMaskGroup {
                // Keep sibling filters independent and copy their clips through
                // one transform cache. Normal conversion retains this group too.
                let layer = source.copy(using: builder)
                layer.applyTransform(layerTransform(using: transform))
                layer.discardColor()
                // A previously scalar root can acquire new filtered children
                // when source Styles are consumed by the receiving copy.
                for item in layer.linkedItems { (item as? LayerItem)?.layer?.discardColor() }
                let contents = RBLayerExecutionView(layer: layer, profile: builder.profile)
                let command = GraphicsContext.DrawingClip(transform: .identity,
                    contents: .layer(contents, Double(opacity), mode == 1 ? .inverse : []))
                return transform.makeClipList(value: LayerClip(heap: builder.heap, contents: contents,
                    opacity: opacity, mode: mode, command: command, ownsPrimaryLayer: true), next: tail)
            }
            let preparesPrimitiveGaussian: Bool = {
                guard let input = contents.rootLayer?.singleItem as? GenericItem1<RBCoverage.Primitive, RBFill.Color>,
                      let style = input.style as? FilterStyle<RBFilter.GaussianBlur> else { return false }
                return style.canPreparePrimitiveLayerFilter || style.canPreparePrimitiveColor(input)
            }()
            if builder.profile.rawValue != 0, !inverse, mode <= 1,
               opacity.isFinite, opacity > 0, opacity <= 1, effect.isEmpty,
               let source = contents.rootLayer, source.firstFilter == nil,
               source.scale == 0, source.flags & 0x144d == 0,
               let input = source.singleItem, input.clip == nil, input.blendMode == .normal,
               input.alpha.isFinite, input.alpha > 0, input.alpha <= 1,
               let basis = (input as? GenericItem1<RBCoverage.Primitive, RBFill.Image>)?.transform ??
                (input as? GenericItem1<RBCoverage.Path, RBFill.Image>)?.transform ??
                (input as? GenericItem1<RBCoverage.Primitive, RBFill.Color>)?.transform,
               Style.isFiniteInvertible(basis),
               Style.isFiniteInvertible(command.transform),
               Style.isFiniteInvertible(transform.clipTransform),
               let style = input.style as? FilterStyle<RBFilter.GaussianBlur>,
               preparesPrimitiveGaussian || style.canPrepareImageLayerFilter,
               preparesPrimitiveGaussian ||
                ((input as? GenericItem1<RBCoverage.Primitive, RBFill.Image>)?.fill ??
                 (input as? GenericItem1<RBCoverage.Path, RBFill.Image>)?.fill).map({
                    $0.destinationRect == nil && [.none, .low].contains($0.image.interpolation)
                }) == true {
                let layer = source.copy(using: builder)
                let simplified = builder.simplifyClipLayer(layer, inverse: mode == 1)
                if let item = simplified.item {
                    let basis = layerTransform(using: transform)
                    if !preparesPrimitiveGaussian {
                        // The image Style owns its captured clips until this copy.
                        // Installation prepends each entry, so the transferred
                        // geometry follows the filtered layer in the temporary list.
                        let next = transferClips(from: item, using: basis, tail: tail, inverse: false)
                        return transform.makeClipList(from: item, alpha: opacity, mode: mode, next: next)
                    }
                    let clips = item.clip
                    item.clip = nil
                    item.applyTransform(basis, applyingOuterState: false)
                    var result = transform.makeClipList(from: item, alpha: opacity, mode: mode, next: tail)
                    // A primitive's rectangular tail only bounds its scissor.
                    var node = clips
                    while let current = node {
                        result = current.clip.copy(using: basis, tail: result, inverse: false)
                        node = current.next
                    }
                    return result
                }
                if let layer = simplified.layer {
                    layer.applyTransform(layerTransform(using: transform))
                    // Style preparation can create a child beneath an already
                    // alpha-only source. Visit that newly prepared child too.
                    if layer.flags & 2 != 0, let wrapper = layer.singleItem as? LayerItem {
                        wrapper.layer?.discardColor(wrapper.effect)
                    }
                    layer.discardColor()
                    let contents = RBLayerExecutionView(layer: layer, profile: builder.profile)
                    let command = GraphicsContext.DrawingClip(transform: .identity,
                        contents: .layer(contents, Double(opacity), mode == 1 ? .inverse : []))
                    return transform.makeClipList(value: LayerClip(heap: builder.heap, contents: contents,
                        opacity: opacity, mode: mode, command: command, ownsPrimaryLayer: true), next: tail)
                }
                guard mode == 0 else { return tail }
                let command = GraphicsContext.DrawingClip(transform: .identity,
                    contents: .path(Path(), FillStyle(), []))
                let clip = GenericClip(heap: builder.heap, coverage: RBCoverage.Primitive(),
                    transform: .identity, alpha: 1, mode: 0, command: command)
                return transform.makeClipList(value: clip, next: tail)
            }
            if let copy = colorMatrixCopy(using: transform, tail: tail, inverse: inverse) {
                return copy
            }
            if let source = contents.rootLayer,
               let input = source.singleItem as? GenericItem<RBCoverage.Primitive, RBFill.Gradient> {
                let layer = source.copy(using: builder)
                let basis = layerTransform(using: transform)
                if !inverse, mode <= 1, (1...2).contains(builder.profile.rawValue),
                   opacity.isFinite, opacity > 0, opacity <= 1, effect.isEmpty,
                   Style.isFiniteInvertible(command.transform),
                   Style.isFiniteInvertible(transform.clipTransform),
                   source.firstFilter == nil, input.style == nil, input.clip == nil,
                   input.blendMode == .normal, input.alpha.isFinite, (0...1).contains(input.alpha),
                   Style.isFiniteInvertible(input.transform),
                   input.state.deviceClipBoundingRect.contains(input.bounds(flags: []).cgRect),
                   let item = builder.mergeLayerItem(layer, inverse: mode == 1) {
                    layer.destroy()
                    item.applyTransform(basis, applyingOuterState: false)
                    return transform.makeClipList(from: item, alpha: opacity, mode: mode, next: tail)
                }
                layer.applyTransform(basis)
                let contents = RBLayerExecutionView(layer: layer, profile: builder.profile)
                let command = GraphicsContext.DrawingClip(transform: .identity,
                    contents: .layer(contents, Double(opacity), mode == 1 ? .inverse : []), effect: effect)
                return transform.makeClipList(value: LayerClip(heap: builder.heap, contents: contents, effect: effect, opacity: opacity,
                    mode: mode, command: command, ownsPrimaryLayer: true), next: tail)
            }
            // Recording copies preserve the Layer shape and its opacity, even
            // when either alpha is zero. The receiver must own the copied Item
            // and resource independently of the source Contents.
            if builder.profile.rawValue == 0, !inverse, mode <= 1,
               opacity.isFinite, (0...1).contains(opacity), effect.isEmpty,
               Style.isFiniteInvertible(command.transform),
               Style.isFiniteInvertible(transform.clipTransform),
               let source = contents.rootLayer, source.firstFilter == nil,
               let input = source.singleItem as? GenericItem1<RBCoverage.Primitive, RBFill.Image>,
               input.style == nil, input.clip?.next == nil,
               input.clip == nil || input.clip?.clip is GenericClip<RBCoverage.Primitive>,
               input.blendMode == .normal,
               input.alpha.isFinite, (0...1).contains(input.alpha),
               Style.isFiniteInvertible(input.transform) {
                let layer = source.copy(using: builder)
                let basis = layerTransform(using: transform)
                layer.applyTransform(basis)
                let contents = RBLayerExecutionView(layer: layer, profile: builder.profile)
                let command = GraphicsContext.DrawingClip(transform: .identity,
                    contents: .layer(contents, Double(opacity), mode == 1 ? .inverse : []))
                return transform.makeClipList(value: LayerClip(heap: builder.heap, contents: contents, opacity: opacity,
                    mode: mode, command: command, ownsPrimaryLayer: true), next: tail)
            }
            // A single bitmap retains its paint owner when reduced to an item clip.
            if builder.profile.rawValue != 0,
               mode <= 1, opacity.isFinite, opacity > 0, opacity <= 1,
               effect.isEmpty, let source = contents.rootLayer,
               source.firstFilter == nil, source.singleItem?.style == nil,
               source.singleItem is GenericItem1<RBCoverage.Primitive, RBFill.Image> {
                let layer = source.copy(using: builder)
                let basis = layerTransform(using: transform)
                let simplified = builder.simplifyClipLayer(layer, inverse: inverse || mode == 1)
                if let item = simplified.item {
                    let result = transferClips(from: item, using: basis, tail: tail, inverse: false)
                    return transform.makeClipList(
                        from: item,
                        alpha: opacity,
                        mode: inverse ? (mode == 0 ? 1 : 0) : mode,
                        next: result)
                }
                if simplified.layer == nil {
                    let copiedMode: UInt8 = inverse ? (mode == 0 ? 1 : 0) : mode
                    guard copiedMode == 0 else { return tail }
                    let command = GraphicsContext.DrawingClip(transform: .identity,
                        contents: .path(Path(), FillStyle(), []))
                    let clip = GenericClip(heap: builder.heap, coverage: RBCoverage.Primitive(), transform: .identity,
                                           alpha: 1, mode: 0, command: command)
                    return transform.makeClipList(value: clip, next: tail)
                }
                if let layer = simplified.layer {
                    layer.applyTransform(basis)
                    layer.discardColor()
                    let mode: UInt8 = inverse ? (mode == 0 ? 1 : 0) : mode
                    let contents = RBLayerExecutionView(layer: layer, profile: builder.profile)
                    let command = GraphicsContext.DrawingClip(transform: .identity,
                        contents: .layer(contents, Double(opacity), mode == 1 ? .inverse : []))
                    return transform.makeClipList(value: LayerClip(heap: builder.heap, contents: contents, opacity: opacity,
                        mode: mode, command: command, ownsPrimaryLayer: true), next: tail)
                }
            }
            // Color primitive conversion is available in this execution path.
            guard mode <= 1, !inverse, opacity > 0, opacity <= 1,
                  contents.rootLayer?.firstFilter == nil, let item = contents.singleItem,
                  item.recording != nil,
                  (mode == 0 && builder.profile.rawValue != 0) ||
                    (builder.profile.rawValue <= 2 && item.clip == nil &&
                     Style.isFiniteInvertible(command.transform) &&
                     Style.isFiniteInvertible(transform.clipTransform)),
                  item.state.style == nil, item.state.blendMode == .normal,
                  (0...1).contains(item.state.opacity),
                  case let .fill(path, shading, _) = item.contents,
                  case let .color(color)? = shading.singleProperty,
                  RBCoverage.Primitive(path: path) != nil,
                  RBDisplayList.Style.isFiniteInvertible(item.state.transform)
            else { return retainedCopy(using: transform, tail: tail, inverse: inverse) }
            let covered = path.boundingBoxOfPath.applying(item.state.transform)
                .intersectionBounds(item.state.clip?.bounds.cgRect ?? .infinite)
            guard item.state.deviceClipBoundingRect.contains(covered) else {
                return retainedCopy(using: transform, tail: tail, inverse: inverse)
            }
            let alpha = Float(color.resolve(in: item.state.environment).opacity)
            guard (0...1).contains(alpha) else { return retainedCopy(using: transform, tail: tail, inverse: inverse) }
            guard let sourceLayer = contents.rootLayer else {
                return retainedCopy(using: transform, tail: tail, inverse: inverse)
            }
            let layer = sourceLayer.copy(using: builder)
            let childTransform = layerTransform(using: transform)
            if builder.profile.rawValue == 0 {
                layer.applyTransform(childTransform)
                let contents = RBLayerExecutionView(layer: layer, profile: builder.profile)
                let command = GraphicsContext.DrawingClip(transform: .identity,
                    contents: .layer(contents, Double(opacity), mode == 1 ? .inverse : []))
                return transform.makeClipList(value: LayerClip(heap: builder.heap, contents: contents, opacity: opacity,
                    mode: mode, command: command, ownsPrimaryLayer: true), next: tail)
            }
            guard let copiedItem = builder.mergeLayerItem(layer, inverse: mode == 1) as?
                GenericItem<RBCoverage.Primitive, RBFill.Color> else {
                return retainedCopy(using: transform, tail: tail, inverse: inverse)
            }
            layer.destroy()
            let result = transferClips(from: copiedItem, using: childTransform, tail: tail, inverse: false)
            return transform.makeClipList(from: copiedItem, alpha: opacity, mode: mode, next: result)
        }

        // Transfer only the receiving copy's clips. Detach them before
        // transforming the item so their geometry is transformed exactly once.
        private func transferClips(from item: Item, using basis: CachedTransform,
                                   tail: ClipList?, inverse: Bool) -> ClipList? {
            var result = tail
            var child = item.clip
            while let node = child {
                result = node.clip.copy(using: basis, tail: result, inverse: inverse)
                child = node.next
            }
            item.clip = nil
            item.applyTransform(basis, applyingOuterState: false)
            return result
        }

        private func layerTransform(using transform: CachedTransform) -> CachedTransform {
            // Child Style, Clip and Effect owners share the incoming cache.
            // A legacy command basis changes their coordinates and therefore
            // needs a separate cache for that combined transform.
            if command.transform == .identity { return transform }
            return CachedTransform(builder: transform.builder,
                                   transform: transform.transformCTM(command.transform))
        }

        private func colorMatrixCopy(using transform: CachedTransform,
                                     tail: ClipList?, inverse: Bool) -> ClipList? {
            let builder = transform.builder
            guard !inverse, mode <= 1, builder.profile.rawValue <= 2,
                  opacity.isFinite, opacity > 0, opacity <= 1,
                  effect.isEmpty,
                  Style.isFiniteInvertible(command.transform),
                  Style.isFiniteInvertible(transform.clipTransform),
                  let source = contents.rootLayer, let input = source.singleItem,
                  input.recording != nil,
                  input.hasPrimitiveColorFilterInput || input.hasSampledColorFilterInput,
                  input.blendMode == .normal, input.clip == nil else { return nil }
            if let style = input.style as? ColorMatrixStyle {
                guard source.firstFilter == nil else { return nil }
                if !builder.canLowerColorMatrix(input, style: style) {
                    guard builder.profile.rawValue == 2, style.next == nil,
                          input is GenericItem1<RBCoverage.Primitive, RBFill.Image>,
                          let function = style.colorMatrixFunction else { return nil }
                    // A matrix that reads RGB to produce the mask alpha
                    // keeps its color input and transfers opacity to the Clip.
                    let flags = RBColorFilterFlags(options: style.filterOptions,
                                                   isPremultiplied: style.isPremultipliedColorFilter)
                    guard function.test(.alphaColorDependent, flags: flags),
                          builder.canApplyColorFunction(function, style: style, to: input) else { return nil }
                }
            } else if builder.profile.rawValue == 2,
                      input is GenericItem1<RBCoverage.Primitive, RBFill.Image>,
                      let style = input.style as? ColorFilterStyle<RBColorStyle.ColorMultiply>,
                      let function = style.colorMatrixFunction {
                // The filtered mask owns its source alpha. Move the
                // Image item's opacity into the receiving Clip before storage.
                let flags = RBColorFilterFlags(options: style.filterOptions,
                                               isPremultiplied: style.isPremultipliedColorFilter)
                guard source.firstFilter == nil, style.next == nil,
                      !function.test(.alphaIdentity, flags: flags),
                      builder.canApplyColorFunction(function, style: style, to: input) else { return nil }
            } else {
                guard input.style == nil, source.flags == 0x82,
                      source.singleOperationColorMatrixFilter?.filter.function.hasAlphaOffset == true
                else { return nil }
            }
            let layer = source.copy(using: builder)
            let basis = layerTransform(using: transform)
            if builder.profile.rawValue != 0, layer.firstFilter == nil,
               let item = builder.mergeLayerItem(layer, inverse: mode == 1) as? LayerItem {
                // The extracted item transfers its filtered child to the Clip.
                // Retire only the emptied outer layer, before that transfer.
                layer.destroy()
                item.applyTransform(basis, applyingOuterState: false)
                return transform.makeClipList(from: item, alpha: opacity, mode: mode, next: tail)
            }
            layer.applyTransform(basis)
            if builder.profile.rawValue != 0 { layer.discardColor() }
            let contents = RBLayerExecutionView(layer: layer, profile: builder.profile)
            let command = GraphicsContext.DrawingClip(transform: .identity,
                contents: .layer(contents, Double(opacity), mode == 1 ? .inverse : []))
            return transform.makeClipList(value: LayerClip(heap: builder.heap, contents: contents, opacity: opacity,
                mode: mode, command: command, ownsPrimaryLayer: true), next: tail)
        }

        private func canCopyRecordingStyle(_ item: Item) -> Bool {
            guard item.hasPrimitiveColorFilterInput, item.style != nil else { return false }
            func hasPrimitiveClips(_ head: ClipNode?) -> Bool {
                var node = head
                while let current = node {
                    guard current.clip is GenericClip<RBCoverage.Primitive> else { return false }
                    node = current.next
                }
                return true
            }
            guard hasPrimitiveClips(item.clip) else { return false }
            var current = item.style
            while let style = current {
                guard Style.isFiniteInvertible(style.transform), hasPrimitiveClips(style.clip) else { return false }
                switch style {
                case is FilterStyle<RBFilter.GaussianBlur>,
                     is ShadowStyle,
                     is ColorFilterStyle<RBColorStyle.ColorMultiply>,
                     is ColorFilterStyle<RBColorStyle.AlphaMultiply>,
                     is ColorMatrixStyle,
                     is ColorFilterStyle<RBColorStyle.Brightness>,
                     is ColorFilterStyle<RBColorStyle.Contrast>,
                     is ColorFilterStyle<RBColorStyle.Saturation>,
                     is ColorFilterStyle<RBColorStyle.HueRotation>,
                     is AlphaThresholdStyle,
                     is GeometryMatrixStyle<RBGeometryStyle.Projection>,
                     is FilterStyle<RBFilter.Custom>,
                     is CustomEffectStyle:
                    current = style.next
                default:
                    return false
                }
            }
            return true
        }

        private func retainedCopy(using transform: CachedTransform, tail: ClipList?, inverse: Bool) -> ClipList {
            let builder = transform.builder
            let filteredSource: Layer?
            if !inverse, mode == 1, let source = contents.rootLayer,
               source.flags == 2, source.scale == 0, source.firstFilter == nil,
               let wrapper = source.singleItem as? LayerItem,
               wrapper.style == nil, wrapper.effect.isEmpty, wrapper.blendMode == .normal,
               let clips = wrapper.clip,
               (clips.containsOnlyCoverageClips(allowingInverse:
                    wrapper.layer?.singleItem is GenericItem1<RBCoverage.Primitive, RBFill.Image> ||
                    wrapper.layer?.singleItem is GenericItem1<RBCoverage.Path, RBFill.Image>,
                    allowingPaths:
                    wrapper.layer?.singleItem is GenericItem1<RBCoverage.Primitive, RBFill.Image> ||
                    wrapper.layer?.singleItem is GenericItem1<RBCoverage.Path, RBFill.Image>) &&
               (clips.next == nil ||
                wrapper.layer?.singleItem is GenericItem1<RBCoverage.Primitive, RBFill.Image> ||
                wrapper.layer?.singleItem is GenericItem1<RBCoverage.Path, RBFill.Image>)) ||
                wrapper.layer?.canPreparePrimitiveColorGaussian == true &&
                    clips.containsOnlyColorGaussianClips() {
                filteredSource = wrapper.layer
            } else {
                filteredSource = contents.rootLayer
            }
            if builder.profile.rawValue != 0, effect.isEmpty,
               let source = contents.rootLayer, let filteredSource,
               let blur = filteredSource.firstFilter as? GenericFilter<RBFilter.GaussianBlur>,
               blur.next == nil, blur.canRenderPrepared,
               filteredSource.scale.isFinite, filteredSource.scale >= 0, filteredSource.scale <= 1,
               filteredSource.singleItem is GenericItem1<RBCoverage.Primitive, RBFill.Color> ||
                filteredSource.singleItem is GenericItem1<RBCoverage.Primitive, RBFill.Image> ||
                filteredSource.singleItem is GenericItem1<RBCoverage.Path, RBFill.Image> {
                let layer = source.copy(using: builder)
                layer.applyTransform(layerTransform(using: transform))
                layer.discardColor()
                let mode: UInt8 = inverse ? (mode == 0 ? 1 : 0) : mode
                let contents = RBLayerExecutionView(layer: layer, profile: builder.profile)
                let command = GraphicsContext.DrawingClip(transform: .identity,
                    contents: .layer(contents, Double(opacity), mode == 1 ? .inverse : []))
                return transform.makeClipList(value: LayerClip(heap: builder.heap, contents: contents,
                    opacity: opacity, mode: mode, command: command, ownsPrimaryLayer: true), next: tail)
            }
            if let source = contents.rootLayer, source.hasArenaGradientPaint {
                // The command fallback may retain the Layer shape, but cannot
                // borrow stop storage from the source Contents after it retires.
                let layer = source.copy(using: builder)
                let basis = layerTransform(using: transform)
                layer.applyTransform(basis)
                let contents = RBLayerExecutionView(layer: layer, profile: builder.profile)
                let command = GraphicsContext.DrawingClip(transform: .identity,
                    contents: .layer(contents, Double(opacity), mode == 1 ? .inverse : []), effect: effect)
                return transform.makeClipList(value: LayerClip(heap: builder.heap, contents: contents, effect: effect, opacity: opacity,
                    mode: mode, command: command, ownsPrimaryLayer: true), next: tail)
            }
            if !inverse,
               builder.profile.rawValue <= 2,
               opacity.isFinite, opacity > 0, opacity <= 1, effect.isEmpty,
               Style.isFiniteInvertible(command.transform),
               Style.isFiniteInvertible(transform.clipTransform),
               let source = contents.rootLayer,
               source.hasMultipleItems || (builder.profile.rawValue == 0 && source.firstFilter == nil &&
                   source.singleItem.map { canCopyRecordingStyle($0) } == true),
               source.linkedItems.allSatisfy({ item in
                   let primitive = item is GenericItem1<RBCoverage.Primitive, RBFill.Color> ||
                       item is GenericItem1<RBCoverage.Primitive, RBFill.Image>
                   // A generated shadow already owns its coverage and Color.
                   // Only its foreground retains the originating command.
                   if item.recording == nil, item.style == nil, item.clip == nil,
                      item.blendMode == .normal,
                      let shadow = item as? GenericItem1<RBCoverage.Primitive, RBFill.Color> {
                       return shadow.coverage.kind == 3 && shadow.coverage.flags == 6 &&
                           shadow.coverage.blurDistance.isFinite && shadow.coverage.blurDistance > 0
                   }
                   guard item.recording != nil, item.blendMode == .normal else { return false }
                   if primitive {
                       guard let style = item.style else { return true }
                       if builder.profile.rawValue == 0, source.firstFilter == nil,
                          canCopyRecordingStyle(item) {
                           // Copy the concrete chain and captured clips through
                           // one receiving cache, preserving sibling sharing.
                           return true
                       }
                       guard let matrix = style as? ColorMatrixStyle else { return false }
                       return builder.profile.rawValue == 0 ||
                           (item.hasPrimitiveColorFilterInput && builder.canLowerColorMatrix(item, style: matrix))
                   }
                   guard item.style == nil, let item = item as? LayerItem,
                         item.effect.isEmpty, let child = item.layer,
                         child.flags == 0x80 || child.flags == 0x82,
                         let filter = child.firstFilter as? GenericFilter<RBFilter.ColorMatrix>,
                         filter.next == nil, filter.filter.function.hasAlphaOffset,
                         let input = child.singleItem,
                         input.style == nil, input.hasPrimitiveColorFilterInput else { return false }
                   return true
               }) {
                let layer = source.copy(using: builder)
                let basis = layerTransform(using: transform)
                let contents = RBLayerExecutionView(layer: layer, profile: builder.profile)
                // Children own the baked receiving basis. The command adapter
                // must carry that same layer without applying it a second time.
                let command = GraphicsContext.DrawingClip(transform: .identity,
                    contents: .layer(contents, Double(opacity), mode == 1 ? .inverse : []))
                let copy = LayerClip(heap: builder.heap, contents: contents, opacity: opacity,
                    mode: mode, command: command, ownsPrimaryLayer: true)
                layer.applyTransform(basis)
                if builder.profile.rawValue != 0 { layer.discardColor() }
                copy.bounds = mode == 1 ? .infinite : RBRect(layer.boundingRect)
                return transform.makeClipList(value: copy, next: tail)
            }
            let command = GraphicsContext.DrawingClip(
                transform: transform.transformCTM(command.transform), contents: command.contents, effect: effect)
            return transform.makeClipList(value: LayerClip(heap: builder.heap, contents: contents, effect: effect, opacity: opacity, mode: mode,
                                           command: command), next: tail)
        }
    }

    final class ClipNode {
        struct Value {
            let next: UnsafeMutablePointer<Value>?
            let clip: Unmanaged<Clip>
            let bounds: RBRect
            let isRectangular: Bool
        }

        private let storage: UnsafeMutablePointer<Value>
        private weak var heap: RBHeap.Storage?
        private let isScoped: Bool
        // Swift identities outlive borrowed arena fields without leasing their
        // Heap. Scoped command adapters still need their concrete Clip owner.
        private let retainedClip: Clip
        private let retainedNext: ClipNode?

        // A node and its prefix are immutable. A new head may replace or
        // discard a prefix, so derive the count from the actual link.
        let count: Int

        var value: UnsafeMutablePointer<Value> {
            precondition(isScoped || heap != nil, "ClipNode arena has retired")
            return storage
        }
        var next: ClipNode? {
            guard let next = value.pointee.next else { return nil }
            precondition(retainedNext?.storage == next, "ClipNode prefix identity changed")
            return retainedNext
        }
        var clip: Clip { value.pointee.clip.takeUnretainedValue() }
        var bounds: RBRect { value.pointee.bounds }
        var isRectangular: Bool { value.pointee.isRectangular }
        var isGlyphClipWithRectangularTail: Bool {
            clip is GenericClip<RBCoverage.Glyphs> && next?.isRectangular != false
        }

        // Both paints consume the captured list. A retained alpha mask
        // still has to pass its own task and child checks after copying.
        var canReceivePrimitiveShadow: Bool {
            var node: ClipNode? = self
            while let current = node {
                guard current.clip.mode == 0 else { return false }
                if let primitive = current.clip as? GenericClip<RBCoverage.Primitive> {
                    let coverage = primitive.coverage
                    guard primitive.alpha == 1, Style.isFiniteInvertible(primitive.transform),
                          (2...5).contains(coverage.kind), coverage.mode <= 1, coverage.flags == 0,
                          coverage.aspect.isFinite, coverage.aspect > 0, coverage.strokeWidth == 0,
                          coverage.blurDistance == 0 else { return false }
                } else if let path = current.clip as? GenericClip<RBCoverage.Path> {
                    guard path.alpha == 1, path.coverage.rule <= 1,
                          path.coverage.mode <= 1, path.coverage.scalar == 0,
                          Style.isFiniteInvertible(path.transform) else { return false }
                } else if let mask = current.clip as? LayerClip {
                    guard mask.effect.isEmpty, mask.opacity == 1,
                          Style.isFiniteInvertible(mask.command.transform),
                          let layer = mask.contents.rootLayer, layer.firstFilter == nil,
                          layer.hasMultipleItems,
                          layer.linkedItems.allSatisfy({
                              $0 is GenericItem1<RBCoverage.Primitive, RBFill.Color> &&
                                  $0.style == nil && $0.blendMode == .normal && $0.clip == nil
                          }) else { return false }
                } else {
                    return false
                }
                node = current.next
            }
            return true
        }

        func containsOnlyCoverageClips(allowingInverse: Bool = false, allowingPaths: Bool = false) -> Bool {
            var node: ClipNode? = self
            while let current = node {
                guard current.clip.mode <= (allowingInverse ? 1 : 0),
                      current.clip is GenericClip<RBCoverage.Primitive> ||
                        allowingPaths && current.clip is GenericClip<RBCoverage.Path> else { return false }
                node = current.next
            }
            return true
        }

        func containsOnlyColorGaussianClips(transform: CGAffineTransform? = nil) -> Bool {
            var node: ClipNode? = self
            while let current = node {
                if let path = current.clip as? GenericClip<RBCoverage.Path> {
                    guard path.mode <= 1, path.alpha == 1, path.coverage.rule <= 1,
                          path.coverage.mode <= 1, path.coverage.scalar == 0,
                          Style.isFiniteInvertible(path.transform),
                          transform == nil || path.transform == transform else { return false }
                } else if let rectangle = current.clip as? GenericClip<RBCoverage.Primitive> {
                    let coverage = rectangle.coverage
                    guard rectangle.mode == 0, rectangle.alpha == 1,
                          coverage.kind == 2, coverage.mode <= 1, coverage.flags == 0,
                          coverage.aspect == 1, coverage.cornerRadii == .zero,
                          coverage.strokeWidth == 0, coverage.blurDistance == 0,
                          Style.isFiniteInvertible(rectangle.transform),
                          transform == nil || rectangle.transform == transform else { return false }
                } else { return false }
                node = current.next
            }
            return true
        }

        init(clip: Clip, next: ClipNode?, heap: RBHeap.Storage? = nil) {
            self.heap = heap
            isScoped = heap == nil
            retainedClip = clip
            retainedNext = next
            count = (next?.count ?? 0) + 1
            var bounds = clip.bounds
            if let next { bounds.intersect(next.bounds) }
            let value = Value(next: next?.storage,
                              clip: .passUnretained(clip), bounds: bounds,
                              isRectangular: clip.flags & 1 != 0 && (next?.isRectangular ?? true))
            if let heap { storage = heap.emplace(value) }
            else {
                storage = .allocate(capacity: 1)
                storage.initialize(to: value)
            }
        }

        deinit {
            if isScoped {
                storage.deinitialize(count: 1)
                storage.deallocate()
            }
        }

        static func elideAppend(_ tail: inout ClipNode?, clip: Clip) -> Bool {
            if let tail, tail.clip.bounds.isEmpty { return true }
            if clip.bounds.isEmpty { tail = nil }
            return false
        }

        func simplifyCoverage(_ coverage: inout RBCoverage.Primitive,
                              transform: inout CGAffineTransform) -> ClipNode? {
            var node: ClipNode? = self
            while let current = node {
                if !current.clip.simplifyCoverage(&coverage, transform: &transform) { return current }
                node = current.next
            }
            return nil
        }

        var values: [Clip] {
            var values: [Clip] = []
            values.reserveCapacity(count)
            var current: ClipNode? = self
            while let node = current {
                values.append(node.clip)
                current = node.next
            }
            values.reverse()
            return values
        }

        var commands: [GraphicsContext.DrawingClip] { values.map(\.drawingCommand) }

    }
}

// List nodes keep values separately from accumulated clip bounds. Prepared
// chains and Clip copy lists use distinct arena owners and borrowed values.
// Scoped command/fixture lists still retain their values through Swift wrappers.
final class RBListNode<Value> {
    private struct Storage {
        let value: Value
        var next: UnsafeMutablePointer<Storage>?
    }

    struct ClipValue {
        var next: UnsafeMutablePointer<ClipValue>?
        let value: Unmanaged<RBDisplayList.Clip>
    }

    private var clipStorage: UnsafeMutablePointer<ClipValue>? = nil
    private weak var clipHeap: RBHeap.Storage?
    private var clipIsScoped = false
    var clipValue: UnsafeMutablePointer<ClipValue>? {
        guard let clipStorage else { return nil }
        precondition(clipIsScoped || clipHeap != nil, "Clip copy list arena has retired")
        return clipStorage
    }

    private let heap: RBHeap.Storage?
    private let storage: UnsafeMutablePointer<Storage>?
    private let retainedValue: Value?
    private var retainedNext: RBListNode?

    var value: Value {
        if let clipValue { return clipValue.pointee.value.takeUnretainedValue() as! Value }
        return storage.map { $0.pointee.value } ?? retainedValue!
    }
    var next: RBListNode? {
        get {
            if let clipValue {
                guard let next = clipValue.pointee.next else { return nil }
                precondition(retainedNext?.clipStorage == next, "Clip copy-list tail identity changed")
                return retainedNext
            }
            guard let storage else { return retainedNext }
            return storage.pointee.next.map { RBListNode(storage: $0, heap: heap!) }
        }
        set {
            if let clipValue {
                precondition(newValue == nil || newValue!.clipStorage != nil)
                clipValue.pointee.next = newValue?.clipStorage
                retainedNext = newValue
            } else if let storage {
                precondition(newValue == nil || newValue!.heap === heap && newValue!.storage != nil)
                storage.pointee.next = newValue?.storage
            }
            else { retainedNext = newValue }
        }
    }

    var values: AnySequence<Value> {
        if let storage, let heap {
            return AnySequence {
                var cursor: UnsafeMutablePointer<Storage>? = storage
                return AnyIterator<Value> {
                    withExtendedLifetime(heap) {
                        guard let current = cursor else { return nil }
                        cursor = current.pointee.next
                        return current.pointee.value
                    }
                }
            }
        }
        return AnySequence {
            var cursor: RBListNode? = self
            return AnyIterator<Value> {
                guard let current = cursor else { return nil }
                cursor = current.next
                return current.value
            }
        }
    }

    init(value: Value, next: RBListNode?) {
        heap = nil
        storage = nil
        retainedValue = value
        retainedNext = next
        if let clip = value as? RBDisplayList.Clip {
            clipIsScoped = true
            clipStorage = .allocate(capacity: 1)
            clipStorage!.initialize(to: ClipValue(next: next?.clipStorage, value: .passUnretained(clip)))
        }
    }

    deinit {
        if clipIsScoped {
            clipStorage!.deinitialize(count: 1)
            clipStorage!.deallocate()
        }
    }

    init(value: RBDisplayList.Clip, next: RBListNode?, heap: RBHeap.Storage)
        where Value == RBDisplayList.Clip {
        self.heap = nil
        storage = nil
        clipHeap = heap
        clipStorage = heap.emplace(ClipValue(next: next?.clipStorage,
                                            value: .passUnretained(value)))
        // Preserve the Swift wrappers through construction/registration, while
        // their initialized payloads still retire with their own Heap.
        retainedValue = value
        retainedNext = next
    }

    // Arena chains contain borrowed references and pointer links only. Their
    // trivial fields live until Heap retirement; releasing a cursor must not
    // destroy nodes or unlink a tail shared by another prepared task.
    init<Object: AnyObject>(value: Unmanaged<Object>, next: RBListNode?, heap: RBHeap.Storage)
        where Value == Unmanaged<Object> {
        precondition(next == nil || next!.heap === heap && next!.storage != nil)
        self.heap = heap
        storage = heap.emplace(Storage(value: value, next: next?.storage))
        retainedValue = nil
        retainedNext = nil
    }

    init(value: RBDisplayList.ItemReference, next: RBListNode?, heap: RBHeap.Storage)
        where Value == RBDisplayList.ItemReference {
        precondition(next == nil || next!.heap === heap && next!.storage != nil)
        self.heap = heap
        storage = heap.emplace(Storage(value: value, next: next?.storage))
        retainedValue = nil
        retainedNext = nil
    }

    private init(storage: UnsafeMutablePointer<Storage>, heap: RBHeap.Storage) {
        self.heap = heap
        self.storage = storage
        retainedValue = nil
        retainedNext = nil
    }
}

extension RBDisplayList.GenericClip where Coverage == RBCoverage.Glyphs {
    convenience init(heap: RBHeap.Storage, coverage: Coverage, transform: CGAffineTransform,
                     alpha: Float, mode: UInt8, glyphMask: RBRecordedGlyphMask) {
        self.init(heap: heap, coverage: coverage, transform: transform, alpha: alpha,
                  mode: mode, execution: .glyphs(glyphMask))
    }
}
