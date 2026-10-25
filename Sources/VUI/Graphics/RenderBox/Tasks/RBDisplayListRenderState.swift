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
        var params: RBRenderParams?
        var context: UnsafeMutablePointer<TaskContext>?
        // Portable producer waits may fail independently of argument admission.
        // Keep the prepared wrappers through Frame registration even if a
        // producer completion collects the Device cache in between. Results
        // live only in this task; the recorded paint/Closure remains unchanged.
        private var customImages: [ObjectIdentifier: [Result<RBTexture, any Error>]] = [:]

        func prepareCustomImages(_ closure: RBCustomShader.Closure, for item: AnyObject) {
            customImages[ObjectIdentifier(item)] = frame.device.queue.sync { closure.prepare(in: frame) }
        }

        func preparedCustomImages(for item: AnyObject) -> [Result<RBTexture, any Error>] {
            guard let images = customImages[ObjectIdentifier(item)] else {
                preconditionFailure("Custom image preparation must precede drawing.")
            }
            return images
        }
        private var images: [ObjectIdentifier: RBTexture] = [:]

        func prepareImage(_ image: RBFill.Image, for item: Item) -> Bool {
            guard let texture = frame.device.withQueueContext({ image.prepare(in: frame) }) else { return false }
            images[ObjectIdentifier(item)] = texture
            return true
        }

        func preparedImage(for item: Item) -> RBTexture {
            guard let texture = images[ObjectIdentifier(item)] else {
                preconditionFailure("Image preparation must precede drawing.")
            }
            return texture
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

        init(frame: RBRenderFrame) { self.frame = frame }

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

    // Nil means preparation rejected this command family before any encoding.
    // A false result means encoding failed and must not be replayed a second time.
    static func render(_ renderable: Renderable, params: RBRenderParams,
                       textureFactory: @escaping () -> Texture?) -> Bool? {
        let options = renderable.options
        guard options.opacity.isFinite, (0...1).contains(options.opacity),
              Style.isFiniteInvertible(options.transform), Style.isFiniteInvertible(options.pixels)
        else { return nil }
        guard [.bgra8Unorm, .rgba8Unorm, .rgba16Float, .bgra8Unorm_srgb].contains(params.format) ||
            params.format == .r16Float && renderable.layer.flags & 2 != 0
        else { return nil }
        let preparesLayers = renderable.layer.items.contains { $0 is LayerItem }
        let preparesUnstyledLayers = renderable.layer.items.contains {
            $0 is LayerItem && $0.style == nil
        }
        func containsPreparedPaint(_ layer: Layer) -> Bool {
            layer.items.contains { item in
                if item is GenericItem<RBCoverage.Path, RBFill.Color> ||
                   item is GenericItem<RBCoverage.Stroke<RBCoverage.StrokeablePath>, RBFill.Color> ||
                   item is GenericItem<RBCoverage.Path, RBFill.Image> ||
                   item is GenericItem<RBCoverage.Primitive, RBFill.Image> ||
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
        func canReceive(_ source: Item, inChild: Bool = false, allowsChildPaint: Bool = true,
                        allowsInnerPaintFilter: Bool = false) -> Bool {
            guard source.blendMode == .normal,
                  source.recording?.preservesColorFunctionRange != true else { return false }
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
                    guard style.next == nil, !matrix.isPremultiplied, !matrix.usesDefaultColorSpace else { return false }
                } else if let blur = style as? FilterStyle<RBFilter.GaussianBlur> {
                    guard allowsInnerPaintFilter, blur.canPrepareImage,
                          source is GenericItem1<RBCoverage.Path, RBFill.Image> ||
                            source is GenericItem1<RBCoverage.Primitive, RBFill.Image> else { return false }
                } else if let threshold = style as? AlphaThresholdStyle {
                    guard style.next == nil, source is LayerItem, threshold.effect.canRenderPrepared,
                          threshold.filterOptions.isEmpty,
                          threshold.canPrepareLayerClip else { return false }
                } else { return false }
            }
            if let group = source as? LayerItem, let child = group.layer {
                let hasThreshold = group.style is AlphaThresholdStyle || containsThreshold(child)
                // A connected color filter keeps the complete child target
                // transition, including a plain Primitive source.
                let hasColorFilter = child.firstFilter is GenericFilter<RBFilter.ColorMatrix>
                if !inChild, group.style == nil, !containsPreparedPaint(child), !hasThreshold,
                   !(group.effect.layerEffect is GenericEffect<RBCustomEffect>) {
                    let primitiveColors = child.items.allSatisfy {
                        $0 is GenericItem<RBCoverage.Primitive, RBFill.Color>
                    }
                    guard hasColorFilter && primitiveColors ||
                          child.firstFilter == nil && child.items.count > 1 else { return false }
                }
                // An outer color function must not create alpha here.
                if !inChild, let style = group.style as? ColorMatrixStyle {
                    guard let function = style.colorMatrixFunction,
                          !function.test(.hasAlphaOffset, flags: .init(options: style.filterOptions))
                    else { return false }
                }
                // Connected retained filters preserve their task's target and
                // the wrapper's separate opacity consumer.
                let hasImageBlur: Bool
                if allowsInnerPaintFilter, let blur = child.firstFilter as? GenericFilter<RBFilter.GaussianBlur>,
                   blur.next == nil, blur.canRenderPrepared, child.scale == 0 || child.scale == 1,
                   child.singleItem is GenericItem1<RBCoverage.Path, RBFill.Image> ||
                    child.singleItem is GenericItem1<RBCoverage.Primitive, RBFill.Image> {
                    hasImageBlur = true
                } else {
                    hasImageBlur = false
                }
                if preparesUnstyledLayers {
                    var filter = child.firstFilter
                    while let current = filter {
                        guard current is GenericFilter<RBFilter.ColorMatrix> ||
                              current is GenericFilter<RBAlphaThresholdEffect> || hasImageBlur else { return false }
                        filter = current.next
                    }
                }
                guard group.effect.isEmpty, child.scale == 0 || hasImageBlur,
                      params.workingColorSpace == .sRGB,
                      [.rgba8Unorm, .bgra8Unorm].contains(params.format) else { return false }
                // Multiple filtered paints retain a middle task with separate
                // Spill scopes. A single filtered paint keeps its command
                // receiver until its root target transition is supported.
                let allowsPaint = allowsChildPaint && group.style == nil &&
                    (child.firstFilter == nil || hasImageBlur || allowsInnerPaintFilter &&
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
               primitive.coverage.strokeWidth > 0,
               params.workingColorSpace != .sRGB || ![.rgba8Unorm, .bgra8Unorm].contains(params.format) {
                return false
            }
            let childPaintStyle: Bool
            if let matrix = source.style as? ColorMatrixStyle {
                childPaintStyle = allowsInnerPaintFilter && Float16(matrix.matrix.a5) != 0
            } else if let blur = source.style as? FilterStyle<RBFilter.GaussianBlur> {
                childPaintStyle = allowsInnerPaintFilter && blur.canPrepareImage
            } else {
                childPaintStyle = source.style == nil
            }
            guard color || (!inChild || allowsChildPaint && childPaintStyle) && (source is GenericItem<RBCoverage.Primitive, RBFill.Gradient> ||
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
        guard renderable.layer.items.allSatisfy({ canReceive($0) }) else { return nil }
        // The receiving bridge keeps logical replay and pixel preparation as
        // separate copy stages. The task consumes their owned result, while
        // the source layer remains available for replay and metadata.
        let logicalBuilder = Builder()
        let pixelBuilder = Builder()
        pixelBuilder.setProfile(.init(rawValue: 2))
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
        for source in renderable.layer.items {
            let replay = source.copy(using: logicalBuilder)
            replay.applyTransform(logical, applyingOuterState: true)
            // Every admitted paint crosses the final receiving Heap. Child
            // copies simplify inside Layer.copy before their pixel transform;
            // roots simplify in draw after applying that transform.
            discardCommands(replay)
            let item = replay.copy(using: pixelBuilder)
            item.applyTransform(pixels, applyingOuterState: true)
            var receiving = renderable.bounds
            receiving.intersect(RBBounds(item.bounds(flags: [])))
            if let clip = item.clip { receiving.intersect(RBBounds(clip.bounds)) }
            if receiving.isEmpty { continue }
            pixelBuilder.draw(item, in: layer)
        }
        // Copying, clip simplification and style lowering may still inspect
        // replay metadata. Once those stages finish, every admitted receiver
        // owns its coverage, paint and header without the source command.
        for item in layer.items { discardCommands(item) }
        defer { withExtendedLifetime((logicalBuilder, pixelBuilder)) {} }
        let prepared = Renderable(layer: layer,
            options: RenderingOptions(transform: .identity, pixels: .identity,
                                      opacity: options.opacity, viewport: options.viewport),
            bounds: renderable.bounds, origin: renderable.origin, initialState: renderable.initialState)
        let state = RenderState(frame: params.frame)
        guard state.addTexture(params: params, factory: textureFactory, renderable: prepared) else {
            _ = state.finish()
            return nil
        }
        return state.finish()
    }
}
