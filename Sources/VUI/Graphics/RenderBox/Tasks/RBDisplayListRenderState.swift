//
//  File: RBDisplayListRenderState.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

extension RBDisplayList {
    struct RenderingOptions {
        let transform: CGAffineTransform
        let pixels: CGAffineTransform
        let opacity: Double
        let viewport: CGRect
        var receiverClip: ClipNode? = nil
        // The receiving format or singleton Color admission permits this range.
        // Preparation can consume a Style and change RGB after early checks.
        var permitsExtendedPrimitiveColor = false

        func pixelTransform(for item: CGAffineTransform) -> CGAffineTransform {
            item.concatenating(transform).concatenating(pixels)
        }

        func pixelTransform(for item: CGAffineTransform, offset: SIMD2<Int32>) -> CGAffineTransform {
            var result = pixelTransform(for: item)
            result.tx += CGFloat(offset.x)
            result.ty += CGFloat(offset.y)
            return result
        }
    }

    struct Renderable {
        let layer: Layer
        let options: RenderingOptions
        let bounds: RBBounds
        let origin: SIMD2<Int32>
        var initialState: RBRenderPass.InitialState = .preserve
    }

    final class RenderState {
        // Stack carrier for the connected task executor. The pointer is valid
        // only during the task call and must never reach a queued GPU closure.
        struct TaskContext {
            let previous: UnsafeMutablePointer<TaskContext>?
            let task: LayerTask
            let rootBounds: RBBounds
            var bounds: RBBounds
            var opaque: UnsafeRawPointer? = nil
        }

        let frame: RBRenderFrame
        let encodingStatus: RBRenderPass.EncodingStatus
        let recordsBackdropBounds: Bool
        var params: RBRenderParams?
        var context: UnsafeMutablePointer<TaskContext>?
        // Portable producer waits may fail independently of argument admission.
        // Keep the prepared wrappers through Frame registration even if a
        // producer completion collects the Device cache in between. Results
        // live only in this task; the recorded paint/Closure remains unchanged.
        private var customImages: [ObjectIdentifier: [Result<RBTexture.Owner, any Error>]] = [:]

        func prepareCustomImages(_ closure: RBCustomShader.Closure, for item: AnyObject) {
            guard let params else {
                preconditionFailure("Custom image preparation requires the active render parameters.")
            }
            customImages[ObjectIdentifier(item)] = frame.withQueueContext { closure.prepare(params) }
        }

        func preparedCustomImages(for item: AnyObject) -> [Result<RBTexture.Owner, any Error>] {
            guard let images = customImages[ObjectIdentifier(item)] else {
                preconditionFailure("Custom image preparation must precede drawing.")
            }
            return images
        }
        // A prepared nil bitmap is distinct from an unprepared item. Its
        // drawing consumer selects the Device default without preparing again.
        private var images: [ObjectIdentifier: RBTexture.Owner?] = [:]

        func prepareImage(_ image: RBFill.Image, receiving: RBAffineTransform, for item: Item) -> Bool {
            guard let params else {
                preconditionFailure("Image preparation requires the active render parameters.")
            }
            let texture = frame.device.withQueueContext { image.prepare(params, receiving: receiving) }
            if texture == nil {
                guard case let .texture(source) = image.image.contents, source.bitmapSource != nil else { return false }
            }
            images.updateValue(texture, forKey: ObjectIdentifier(item))
            return true
        }

        func preparedImage(for item: Item) -> RBTexture? {
            guard let texture = images[ObjectIdentifier(item)] else {
                preconditionFailure("Image preparation must precede drawing.")
            }
            if let texture { return texture.resource }
            guard let params else {
                preconditionFailure("Image drawing requires the active render parameters.")
            }
            return frame.device.withQueueContext { frame.device.invalidTexture(on: params.commandBuffer) }
        }
        private(set) var rootTextures: [RootTexture] = []
        private(set) var rootTasks: [LayerTask] = []
        private var maximum = SIMD2<Int32>.zero
        private var finished = false
        private var arena: RBHeap.Storage? = .make(inlineCapacity: 1024)

        var heap: RBHeap.Storage {
            guard let arena else {
                preconditionFailure("The scoped task arena has already retired.")
            }
            return arena
        }

        init(frame: RBRenderFrame, encodingStatus: RBRenderPass.EncodingStatus = .init(),
             recordsBackdropBounds: Bool = false) {
            self.frame = frame
            self.encodingStatus = encodingStatus
            self.recordsBackdropBounds = recordsBackdropBounds
        }

        @discardableResult
        func addTexture(params: RBRenderParams, factory: @escaping () -> Texture?,
                        renderable: Renderable) -> Bool {
            precondition(!finished && rootTextures.isEmpty && rootTasks.isEmpty)
            precondition(params.frame === frame)
            var filter = renderable.layer.firstFilter
            while let current = filter {
                guard current.canRenderPrepared, params.workingColorSpace == .sRGB,
                      [.rgba8Unorm, .bgra8Unorm].contains(params.format) else { return false }
                filter = current.next
            }
            let previous = self.params
            self.params = params
            defer { self.params = previous }
            let root = RootTexture(heap: heap, params: params, factory: factory,
                initialState: renderable.bounds.size == params.size ? renderable.initialState : .preserve)
            let flags: Layer.TaskFlag = renderable.bounds.size == params.size ? [.root, .preserveInput] : .root
            guard let task = renderable.layer.makeTask(self, input: renderable.bounds,
                output: renderable.bounds, flags: flags, scale: 1,
                options: renderable.options) else { return false }
            task.clearsRegion = renderable.initialState == .clear
            rootTextures.append(root)
            task.assign(to: root, origin: renderable.origin)
            rootTasks.append(task)
            maximum = SIMD2(max(maximum.x, params.size.x), max(maximum.y, params.size.y))
            return true
        }

        // Explicit scope completion keeps encoding independent of Swift ARC's
        // choice of the final release point. GPU resources are retained by the
        // command encoder after the scoped task references have been drained.
        func finish() -> Bool {
            precondition(!finished)
            finished = true
            defer {
                customImages.removeAll()
                images.removeAll()
                rootTasks.removeAll()
                rootTextures.removeAll()
                arena = nil
            }
            RBRenderTask.schedule(rootTasks, maximum: SIMD2(max(maximum.x, 1024), max(maximum.y, 1024)),
                                  state: self)
            for root in rootTextures {
                guard root.render(in: self) else { return false }
            }
            return true
        }

        deinit { precondition(finished && context == nil) }
    }

    enum RenderResult: Equatable {
        case rejected     // Command replay is still possible.
        case rendered
        case incomplete(encodedBounds: CGRect) // Destination pixels covered by surviving commands.
        case failed       // Encoding may have begun. Do not replay.
    }

    // Published image Contents already own their pixel-space preparation.
    // Tasks borrow that root; copying it would prepare its filters again.
    static func render(_ contents: Contents, params: RBRenderParams,
                       textureFactory: @escaping () -> Texture?) -> RenderResult {
        guard contents.profile.rawValue != 0 else { return .rejected }
        let bounds = RBBounds(origin: .zero, size: params.size)
        let viewport = CGRect(x: 0, y: 0, width: Int(params.size.x), height: Int(params.size.y))
        let renderable = Renderable(layer: contents.rootLayer,
            options: RenderingOptions(transform: .identity, pixels: .identity,
                                      opacity: 1, viewport: viewport),
            bounds: bounds, origin: .zero, initialState: .clear)
        defer { withExtendedLifetime(contents) {} }
        return execute(renderable, params: params, recordsBackdropBounds: false, textureFactory: textureFactory)
    }

    static func render(_ renderable: Renderable, params: RBRenderParams,
                       sourceProfile: Contents.Profile? = nil,
                       preparedLayerContents: Bool = false,
                       prepareTarget: ((RBColorInfo?) -> RBRenderParams?)? = nil,
                       textureFactory: @escaping () -> Texture?) -> RenderResult {
        var params = params
        let options = renderable.options
        guard options.opacity.isFinite, (0...1).contains(options.opacity),
              Style.isFiniteInvertible(options.transform), Style.isFiniteInvertible(options.pixels)
        else { return .rejected }
        guard [.bgra8Unorm, .rgba8Unorm, .rgba16Float, .bgra8Unorm_srgb].contains(params.format) ||
            params.format == .r16Float && renderable.layer.flags & 2 != 0
        else { return .rejected }
        var preparesLayers = renderable.layer.items.contains { $0 is LayerItem }
        var preparesUnstyledLayers = renderable.layer.items.contains {
            $0 is LayerItem && $0.style == nil
        }
        func containsPreparedPaint(_ layer: Layer) -> Bool {
            layer.items.contains { item in
                if item is GenericItem<RBCoverage.Path, RBFill.Color> ||
                   item is GenericItem<RBCoverage.Stroke<RBCoverage.StrokeablePath>, RBFill.Color> ||
                   item is GenericItem<RBCoverage.Path, RBFill.Image> ||
                   item is GenericItem<RBCoverage.Primitive, RBFill.Image> ||
                   item is GenericItem<RBCoverage.Stroke<RBCoverage.StrokeablePath>, RBFill.Gradient> ||
                   item is GenericItem<RBCoverage.Path, RBFill.Gradient> ||
                   item is GenericItem<RBCoverage.Primitive, RBFill.Gradient> ||
                   item is GenericItem<RBCoverage.Path, RBFill.Custom> ||
                   item is GenericItem<RBCoverage.Primitive, RBFill.Custom> { return true }
                return (item as? LayerItem)?.layer.map { containsPreparedPaint($0) } ?? false
            }
        }
        func containsThreshold(_ layer: Layer) -> Bool {
            var filter = layer.firstFilter
            while let current = filter {
                if current is GenericFilter<RBAlphaThresholdEffect> { return true }
                filter = current.next
            }
            return false
        }
        let singleColorSource = sourceProfile.map { $0.rawValue != 0 } == true &&
            renderable.layer.permitsSingleColorFunctionSource
        var extendedTarget: Bool { params.format == .rgba16Float && params.workingColorSpace == .sRGB }
        let preparesExtendedTarget = prepareTarget != nil && params.workingColorSpace == .sRGB
        func canReceive(_ source: Item, inChild: Bool = false, allowsChildPaint: Bool = true,
                        allowsInnerPaintFilter: Bool = false) -> Bool {
            guard singleColorSource || extendedTarget || preparesExtendedTarget || source.recording?.preservesColorFunctionRange != true else { return false }
            if let paint = source as? GenericItem1<RBCoverage.Primitive, RBFill.Color>,
               (0..<3).contains(where: { !(0...1).contains(paint.fill.value.components[$0]) }) {
                guard paint.blendMode == .normal, params.workingColorSpace == .sRGB,
                      singleColorSource && [.rgba8Unorm, .bgra8Unorm].contains(params.format) ||
                        (extendedTarget || preparesExtendedTarget) && paint.fill.value.components.indices.allSatisfy({
                            Float16(paint.fill.value.components[$0]).isFinite
                        }) else { return false }
            }
            // The receiver clip belongs to the root Item. A child group
            // applies it when compositing, after its paints have rendered.
            let hasPaintClip = source.clip != nil || !inChild && options.receiverClip != nil
            if source is GenericItem<RBCoverage.Stroke<RBCoverage.StrokeablePath>, RBFill.Gradient> {
                guard !inChild, renderable.layer.flags & 2 == 0 else { return false }
            }
            if let gradient = source as? GenericItem<RBCoverage.Primitive, RBFill.Gradient>,
               gradient.coverage.kind != 1, hasPaintClip {
                guard !inChild, renderable.layer.flags & 2 == 0, params.workingColorSpace == .sRGB,
                      [.rgba8Unorm, .bgra8Unorm].contains(params.format) else { return false }
            }
            if source is GenericItem<RBCoverage.Path, RBFill.Color> ||
                source is GenericItem<RBCoverage.Stroke<RBCoverage.StrokeablePath>, RBFill.Color> ||
                source is GenericItem<RBCoverage.Stroke<RBCoverage.StrokeablePath>, RBFill.Gradient> ||
                source is GenericItem<RBCoverage.Path, RBFill.Gradient> ||
                source is GenericItem<RBCoverage.Path, RBFill.Image>,
               hasPaintClip {
                // Child Path colors use the task's ClipInfo and coverage
                // attachment before the enclosing Layer's filter is applied.
                guard !inChild || source is GenericItem<RBCoverage.Path, RBFill.Color>,
                      renderable.layer.flags & 2 == 0, params.workingColorSpace == .sRGB,
                      [.rgba8Unorm, .bgra8Unorm].contains(params.format) else { return false }
            }
            // A color function can promote the backdrop before the next
            // command copies its converted rectangle and transparent border.
            let floatingCopy: Bool
            if extendedTarget, let group = source as? LayerItem, group.blendMode == .copy,
               group.effect.isEmpty, group.style == nil, group.clip == nil,
               let child = group.layer, child.firstFilter == nil,
               let paint = child.singleItem as? GenericItem1<RBCoverage.Primitive, RBFill.Color> {
                floatingCopy = paint.coverage.kind == 2 && paint.coverage.mode == 1 &&
                    paint.coverage.flags == 0 && paint.coverage.strokeWidth == 0 &&
                    paint.coverage.blurDistance == 0 && paint.style == nil && paint.clip == nil &&
                    paint.blendMode == .normal
            } else { floatingCopy = false }
            if source.blendMode != .normal {
                let customMultiply = source.blendMode == .multiply &&
                    (source is GenericItem1<RBCoverage.Primitive, RBFill.Custom> ||
                     source is GenericItem1<RBCoverage.Path, RBFill.Custom>)
                let customCopy = source.blendMode == .copy &&
                    (source is GenericItem1<RBCoverage.Primitive, RBFill.Custom> ||
                     source is GenericItem1<RBCoverage.Stroke<RBCoverage.StrokeablePath>, RBFill.Custom>)
                let copyLayer = source is LayerItem && source.blendMode == .copy &&
                    (source.style == nil || source.style is AlphaThresholdStyle) &&
                    (source.clip == nil || source.clip!.isRectangular)
                let primitiveColor = source is GenericItem1<RBCoverage.Primitive, RBFill.Color>
                let acceptsRectangularClip = primitiveColor ||
                    source is GenericItem1<RBCoverage.Primitive, RBFill.Gradient> ||
                    source is GenericItem1<RBCoverage.Primitive, RBFill.Custom> ||
                    source.blendMode == .difference && source is GenericItem1<RBCoverage.Primitive, RBFill.Image>
                // Connected paint blends keep their Item and prepared clip in
                // the complete root. Other paints and child targets retain
                // their separate receiving contracts.
                guard RBBlendFunction(blendMode: source.blendMode) != nil, !inChild || customMultiply,
                      copyLayer || customCopy || customMultiply || source is GenericItem<RBCoverage.Primitive, RBFill.Color> ||
                        source is GenericItem<RBCoverage.Primitive, RBFill.Image> ||
                        source is GenericItem<RBCoverage.Primitive, RBFill.Gradient> ||
                        (source as? GenericItem1<RBCoverage.Primitive, RBFill.Custom>).map({
                            $0.blendMode == .copy || $0.blendMode == .clear
                        }) == true ||
                        source is GenericItem<RBCoverage.Path, RBFill.Color> ||
                        source is GenericItem<RBCoverage.Stroke<RBCoverage.StrokeablePath>, RBFill.Color> ||
                        source is GenericItem<RBCoverage.Stroke<RBCoverage.StrokeablePath>, RBFill.Gradient> ||
                        source is GenericItem<RBCoverage.Path, RBFill.Gradient> ||
                        source is GenericItem<RBCoverage.Path, RBFill.Image>,
                      copyLayer || source.style == nil,
                      customCopy || options.receiverClip == nil ||
                        primitiveColor && options.receiverClip?.isGlyphClipWithRectangularTail == true ||
                        acceptsRectangularClip && options.receiverClip?.isRectangular == true,
                      renderable.layer.flags & 2 == 0, params.workingColorSpace == .sRGB,
                      floatingCopy || [.rgba8Unorm, .bgra8Unorm].contains(params.format) else { return false }
            }
            let image = (source as? GenericItem1<RBCoverage.Path, RBFill.Image>)?.fill.image ??
                (source as? GenericItem1<RBCoverage.Primitive, RBFill.Image>)?.fill.image
            if let image, ![.none, .low].contains(image.interpolation) { return false }
            if let style = source.style {
                guard preparesLayers, inChild || source is LayerItem,
                      Style.isFiniteInvertible(style.transform) else { return false }
                if let shadow = style as? ShadowStyle {
                    guard source is LayerItem, shadow.canPrepareLayer,
                          let threshold = shadow.next as? AlphaThresholdStyle,
                          threshold.next == nil, threshold.effect.canRenderPrepared,
                          threshold.filterOptions.isEmpty,
                          threshold.canPrepareLayerClip,
                          Style.isFiniteInvertible(threshold.transform) else { return false }
                } else if let matrix = style as? ColorMatrixStyle {
                    guard style.next == nil || source is LayerItem && style.canPrepareLayerFilterChain,
                          !matrix.usesDefaultColorSpace,
                          !matrix.isPremultiplied || source is LayerItem else { return false }
                } else if let multiply = style as? ColorFilterStyle<RBColorStyle.ColorMultiply> {
                    guard multiply.clip == nil, multiply.filterOptions.isEmpty else { return false }
                    if let threshold = multiply.next as? AlphaThresholdStyle {
                        // The receiving copy lowers RGB into the child paints
                        // and extracts alpha into the wrapper before Threshold.
                        guard source is LayerItem, threshold.next == nil,
                              threshold.effect.canRenderPrepared, threshold.filterOptions.isEmpty,
                              threshold.canPrepareLayerClip,
                              Style.isFiniteInvertible(threshold.transform) else { return false }
                    } else {
                        guard multiply.next == nil,
                              source is GenericItem<RBCoverage.Path, RBFill.Color> else { return false }
                    }
                } else if let blur = style as? FilterStyle<RBFilter.GaussianBlur> {
                    if source is LayerItem {
                        guard blur.canPrepareLayerFilter || blur.canPrepareLayerThreshold else { return false }
                    } else {
                        guard allowsInnerPaintFilter, blur.canPrepareImageLayerFilter,
                              source is GenericItem1<RBCoverage.Path, RBFill.Image> ||
                                source is GenericItem1<RBCoverage.Primitive, RBFill.Image> else { return false }
                    }
                } else if let threshold = style as? AlphaThresholdStyle {
                    guard style.next == nil, source is LayerItem, threshold.effect.canRenderPrepared,
                          threshold.filterOptions.isEmpty,
                          threshold.canPrepareLayerClip else { return false }
                } else { return false }
            }
            if let group = source as? LayerItem, let child = group.layer {
                // An empty child still owns its filters. Inline preparation
                // retains their full output bounds and consumes the cleared
                // layer attachment before the ending Spill composites it.
                // A separate Threshold samples the child texture after its filters.
                // Its outer LayerItem owns the effect even when the child has no Threshold filter.
                let thresholdEffect = group.effect.layerEffect as? GenericEffect<RBAlphaThresholdEffect>
                let customEffect = group.effect.layerEffect as? GenericEffect<RBCustomEffect>
                let hasThreshold = group.style is AlphaThresholdStyle || containsThreshold(child) || thresholdEffect != nil
                // The outer layer owns opacity even when its sole child has
                // already lowered Threshold onto an attachment filter.
                let wrapsPreparedThreshold = preparedLayerContents && child.firstFilter == nil &&
                    (child.singleItem as? LayerItem)?.layer?.hasSingleHardRectangleThreshold == true
                // A connected color filter keeps the complete child target
                // transition, including a plain Primitive source.
                let hasColorFilter = child.firstFilter is GenericFilter<RBFilter.ColorMatrix>
                var connectedFilters = true
                var retainedFilter = child.firstFilter
                while let current = retainedFilter {
                    guard current.canRenderPrepared,
                          current is GenericFilter<RBFilter.GaussianBlur> ||
                            current is GenericFilter<RBFilter.ColorMatrix> else {
                        connectedFilters = false
                        break
                    }
                    retainedFilter = current.next
                }
                let hasPrimitiveBlur: Bool
                if group.style == nil, let blur = child.firstFilter as? GenericFilter<RBFilter.GaussianBlur>,
                   connectedFilters, blur.canRenderPrepared, child.scale.isFinite,
                   child.scale >= 0, child.scale <= 1,
                   child.firstItem != nil, child.items.allSatisfy({ item in
                       guard let paint = item as? GenericItem1<RBCoverage.Primitive, RBFill.Color> else { return false }
                       return paint.style == nil && paint.clip == nil && paint.alpha == 1 && paint.blendMode == .normal
                   }) {
                    hasPrimitiveBlur = true
                } else {
                    hasPrimitiveBlur = false
                }
                if !inChild, group.style == nil, group.blendMode != .copy,
                   !containsPreparedPaint(child), !hasThreshold, !wrapsPreparedThreshold,
                   customEffect == nil {
                    let primitiveColors = child.items.allSatisfy {
                        $0 is GenericItem<RBCoverage.Primitive, RBFill.Color>
                    }
                    guard hasPrimitiveBlur || hasColorFilter && primitiveColors ||
                          child.firstFilter == nil && child.items.count > 1 else { return false }
                }
                // The receiving copy prepares children before applying an
                // outer color function. Alpha-producing matrices stay on
                // that Layer as filters after its child paint is prepared.
                // Connected retained filters preserve their task's target and
                // the wrapper's separate opacity consumer.
                let hasImageBlur: Bool
                if !inChild || allowsInnerPaintFilter,
                   let blur = child.firstFilter as? GenericFilter<RBFilter.GaussianBlur>,
                   blur.next == nil, blur.canRenderPrepared, child.scale.isFinite,
                   child.scale >= 0, child.scale <= 1,
                   child.singleItem is GenericItem1<RBCoverage.Path, RBFill.Image> ||
                    child.singleItem is GenericItem1<RBCoverage.Primitive, RBFill.Image> {
                    hasImageBlur = true
                } else {
                    hasImageBlur = false
                }
                let hasCustomBlur = group.style == nil && child.canPrepareCustomGaussian
                let hasCustomColorFilter: Bool
                if group.style == nil, child.scale == 0,
                   let matrix = child.firstFilter as? GenericFilter<RBFilter.ColorMatrix>,
                   matrix.next == nil,
                   matrix.filter.function.next == nil ||
                    matrix.filter.options.isEmpty && !matrix.filter.isPremultiplied &&
                        matrix.filter.function.isBrightnessContrastPair,
                   matrix.filter.canRenderPreparedCustomPaint,
                   let paint = child.singleItem,
                   paint.style == nil, paint.blendMode == .normal,
                   paint is GenericItem1<RBCoverage.Primitive, RBFill.Custom> ||
                    paint is GenericItem1<RBCoverage.Path, RBFill.Custom> {
                    hasCustomColorFilter = true
                } else {
                    hasCustomColorFilter = false
                }
                let hasThresholdBlur: Bool
                if group.style == nil,
                   let threshold = child.firstFilter as? GenericFilter<RBAlphaThresholdEffect>,
                   threshold.canRenderPrepared, threshold.next != nil,
                   child.scale == 0 || child.scale == 1 {
                    var filter = threshold.next
                    var supported = true
                    while let current = filter {
                        guard let blur = current as? GenericFilter<RBFilter.GaussianBlur>,
                              blur.canRenderPrepared else {
                            supported = false
                            break
                        }
                        filter = current.next
                    }
                    hasThresholdBlur = supported
                } else {
                    hasThresholdBlur = false
                }
                if preparesUnstyledLayers {
                    var filter = child.firstFilter
                    while let current = filter {
                        guard current is GenericFilter<RBFilter.ColorMatrix> ||
                              current is GenericFilter<RBAlphaThresholdEffect> || hasImageBlur || hasPrimitiveBlur ||
                              hasCustomBlur ||
                              hasThresholdBlur && current is GenericFilter<RBFilter.GaussianBlur> else { return false }
                        filter = current.next
                    }
                }
                let ordinaryTarget = params.workingColorSpace == .sRGB &&
                    [.rgba8Unorm, .bgra8Unorm].contains(params.format)
                let floatingImageBlur = hasImageBlur && params.format == .rgba16Float &&
                    params.workingColorSpace == .linearSRGB && params.colorSpace == .linearSRGB
                let floatingPrimitiveBlur = hasPrimitiveBlur && extendedTarget && params.colorSpace == .sRGB
                guard group.effect.isEmpty || thresholdEffect?.canRenderPrepared == true ||
                        customEffect?.canRenderPrepared == true,
                      child.scale == 0 || hasImageBlur || hasThresholdBlur || hasPrimitiveBlur || hasCustomBlur,
                      ordinaryTarget || floatingCopy || floatingImageBlur || floatingPrimitiveBlur else { return false }
                // Multiple filtered paints retain a middle task with separate
                // Spill scopes. A single filtered paint keeps its command
                // receiver until its root target transition is supported.
                let allowsPaint = allowsChildPaint && group.style == nil &&
                    (child.firstFilter == nil || hasImageBlur || hasPrimitiveBlur || hasCustomBlur || hasCustomColorFilter || allowsInnerPaintFilter &&
                        child.firstFilter is GenericFilter<RBFilter.ColorMatrix> &&
                        child.firstFilter?.next == nil)
                let allowsInnerFilter = allowsPaint && child.firstFilter == nil && child.items.count > 1
                return child.items.allSatisfy {
                    canReceive($0, inChild: true, allowsChildPaint: allowsPaint,
                               allowsInnerPaintFilter: allowsInnerFilter)
                }
            }
            let color = source is GenericItem<RBCoverage.Primitive, RBFill.Color> ||
                source is GenericItem<RBCoverage.Glyphs, RBFill.Color> ||
                source is GenericItem<RBCoverage.Path, RBFill.Color> ||
                source is GenericItem<RBCoverage.Stroke<RBCoverage.StrokeablePath>, RBFill.Color>
            if let primitive = source as? GenericItem<RBCoverage.Primitive, RBFill.Color>,
               primitive.coverage.strokeWidth > 0 || primitive.coverage.blurDistance > 0,
               params.workingColorSpace != .sRGB || ![.rgba8Unorm, .bgra8Unorm].contains(params.format) {
                return false
            }
            let childPaintStyle: Bool
            if let matrix = source.style as? ColorMatrixStyle {
                childPaintStyle = allowsInnerPaintFilter && Float16(matrix.matrix.a5) != 0
            } else if let blur = source.style as? FilterStyle<RBFilter.GaussianBlur> {
                childPaintStyle = allowsInnerPaintFilter && blur.canPrepareImageLayerFilter
            } else {
                childPaintStyle = source.style == nil
            }
            guard color || (!inChild || allowsChildPaint && childPaintStyle) && (source is GenericItem<RBCoverage.Primitive, RBFill.Gradient> ||
                source is GenericItem<RBCoverage.Stroke<RBCoverage.StrokeablePath>, RBFill.Gradient> ||
                source is GenericItem<RBCoverage.Path, RBFill.Gradient> ||
                source is GenericItem<RBCoverage.Path, RBFill.Image> ||
                source is GenericItem<RBCoverage.Primitive, RBFill.Image> ||
                source is GenericItem<RBCoverage.Primitive, RBFill.Custom> ||
                source is GenericItem<RBCoverage.Stroke<RBCoverage.StrokeablePath>, RBFill.Custom> ||
                source is GenericItem<RBCoverage.Path, RBFill.Custom>) else { return false }
            if source.style != nil || !(source is GenericItem<RBCoverage.Primitive, RBFill.Color> ||
                source is GenericItem<RBCoverage.Primitive, RBFill.Image>),
                params.workingColorSpace != .sRGB || ![.rgba8Unorm, .bgra8Unorm].contains(params.format) {
                return false
            }
            return true
        }
        if sourceProfile != nil {
            func canCopy(_ item: Item) -> Bool {
                guard singleColorSource || extendedTarget || preparesExtendedTarget || item.recording?.preservesColorFunctionRange != true,
                      item.style?.executionStyles.allSatisfy({
                          Style.isFiniteInvertible($0.transform)
                      }) != false,
                      item.recording != nil || item is LayerItem || canReceive(item)
                else { return false }
                return (item as? LayerItem)?.layer?.items.allSatisfy(canCopy) ?? true
            }
            guard renderable.layer.items.allSatisfy(canCopy) else { return .rejected }
        } else {
            guard renderable.layer.items.allSatisfy({ canReceive($0) }) else { return .rejected }
        }
        // The receiving bridge keeps logical replay and pixel preparation as
        // separate copy stages. The task consumes their owned result, while
        // the source layer remains available for replay and metadata.
        let logicalBuilder = Builder()
        if let sourceProfile {
            logicalBuilder.setProfile(.init(rawValue: 2))
            logicalBuilder.copiesPreparedLayerContents = sourceProfile.rawValue != 0
        }
        let pixelBuilder = Builder()
        pixelBuilder.setProfile(.init(rawValue: 2))
        pixelBuilder.copiesPreparedLayerContents = sourceProfile != nil || preparedLayerContents
        defer { withExtendedLifetime((logicalBuilder, pixelBuilder)) {} }
        let logical = CachedTransform(builder: logicalBuilder, transform: options.transform,
                                      outerClip: options.receiverClip)
        let pixels = CachedTransform(builder: pixelBuilder, transform: options.pixels)
        let layer = Layer(flags: renderable.layer.flags & 0xfffc07ff)
        // Task execution consumes typed coverage/paint and Item headers.
        // The original command metadata remains with the replay source.
        func discardCommands(_ item: Item) {
            item.recording = nil
            if let child = (item as? LayerItem)?.layer {
                for item in child.items { discardCommands(item) }
            }
        }
        let logicalLayer = Layer(flags: layer.flags)
        if let sourceProfile {
            // Complete Contents first enter one recording receiver. Its copy
            // prepares children before the outer transform and Style draw.
            for source in renderable.layer.items {
                if sourceProfile.rawValue == 0, source.hasNoEffect() { continue }
                // A spatial filter receives the selected original group. Preparing
                // a disjoint descendant first can create ink from transparent input.
                if sourceProfile.rawValue == 0, source is LayerItem,
                   source.style is FilterStyle<RBFilter.GaussianBlur>,
                   source.styledBounds(source.style, flags: []).isEmpty { continue }
                let item = source.copy(using: logicalBuilder)
                item.applyTransform(logical, applyingOuterState: true)
                logicalBuilder.draw(item, in: logicalLayer)
            }
            preparesLayers = logicalLayer.items.contains { $0 is LayerItem }
            preparesUnstyledLayers = logicalLayer.items.contains { $0 is LayerItem && $0.style == nil }
            guard logicalLayer.items.allSatisfy({ canReceive($0) }) else {
                params.frame.endEncoding()
                return .rejected
            }
        }
        let sources = sourceProfile == nil ? renderable.layer.items : logicalLayer.items
        for source in sources {
            let replay: Item
            if sourceProfile == nil {
                replay = source.copy(using: logicalBuilder)
                replay.applyTransform(logical, applyingOuterState: true)
            } else {
                replay = source
            }
            // Every admitted paint crosses the final receiving Heap. Child
            // copies simplify inside Layer.copy before their pixel transform;
            // roots simplify in draw after applying that transform.
            discardCommands(replay)
            let item = replay.copy(using: pixelBuilder)
            item.applyTransform(pixels, applyingOuterState: true)
            if item.style == nil {
                var receiving = renderable.bounds
                receiving.intersect(RBBounds(item.bounds(flags: [])))
                if let clip = item.clip { receiving.intersect(RBBounds(clip.bounds)) }
                if receiving.isEmpty { continue }
            }
            // Style drawing can generate output from an empty source. Let it
            // install its retained filter before task bounds select the draw.
            pixelBuilder.draw(item, in: layer)
        }
        // Copying, clip simplification and style lowering may still inspect
        // replay metadata. Once those stages finish, every admitted receiver
        // owns its coverage, paint and header without the source command.
        for item in layer.items { discardCommands(item) }
        if let prepareTarget {
            guard let receiving = prepareTarget(layer.colorInfo),
                  receiving.frame === params.frame,
                  receiving.size == params.size else {
                params.frame.endEncoding()
                return .rejected
            }
            let targetChanged = receiving.format != params.format ||
                receiving.workingColorSpace != params.workingColorSpace || receiving.colorSpace != params.colorSpace
            params = receiving
            if targetChanged {
                // Paint metadata can promote the target after logical admission.
                // Check the pixel items against that format before creating tasks.
                let items = layer.items
                preparesLayers = items.contains { $0 is LayerItem }
                preparesUnstyledLayers = items.contains { $0 is LayerItem && $0.style == nil }
                guard items.allSatisfy({ canReceive($0) }) else {
                    params.frame.endEncoding()
                    return .rejected
                }
            }
        }
        let prepared = Renderable(layer: layer,
            options: RenderingOptions(transform: .identity, pixels: .identity,
                                      opacity: options.opacity, viewport: options.viewport,
                                      permitsExtendedPrimitiveColor: singleColorSource || params.format == .rgba16Float),
            bounds: renderable.bounds, origin: renderable.origin, initialState: renderable.initialState)
        // Cache preparation, binding capture and Frame registration share one
        // Device scope. Collection must not purge a prepared Buffer between
        // these steps while its last-use stamp still belongs to an older Frame.
        return execute(prepared, params: params, recordsBackdropBounds: true, textureFactory: textureFactory)
    }

    private static func execute(_ renderable: Renderable, params: RBRenderParams, recordsBackdropBounds: Bool,
                                textureFactory: @escaping () -> Texture?) -> RenderResult {
        let status = RBRenderPass.EncodingStatus()
        let result: RenderResult = params.frame.device.withQueueContext {
            let state = RenderState(frame: params.frame, encodingStatus: status,
                                    recordsBackdropBounds: recordsBackdropBounds)
            guard state.addTexture(params: params, factory: textureFactory, renderable: renderable) else {
                _ = state.finish()
                return .rejected
            }
            return state.finish() ? .rendered : .failed
        }
        params.frame.endEncoding()
        if result == .rendered, status.droppedCommands {
            return .incomplete(encodedBounds: status.encodedBounds)
        }
        return result
    }
}
