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
        let singleColorSource = sourceProfile.map { $0.rawValue != 0 } == true &&
            renderable.layer.permitsSingleColorFunctionSource
        let preparesExtendedTarget = prepareTarget != nil && params.workingColorSpace == .sRGB
        func accepts(_ layer: Layer, target: RBRenderParams, copying: Bool = false) -> Bool {
            let receiving = Receiving(
                format: target.format, workingColorSpace: target.workingColorSpace,
                colorSpace: target.colorSpace, receiverClip: options.receiverClip,
                scalarRoot: renderable.layer.flags & 2 != 0,
                childLayers: .init(in: layer),
                singleColorSource: singleColorSource, preparesExtendedTarget: preparesExtendedTarget,
                preparedLayerContents: preparedLayerContents)
            return receiving.accepts(layer, copying: copying)
        }
        guard accepts(renderable.layer, target: params, copying: sourceProfile != nil) else { return .rejected }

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
                for item in child.linkedItems { discardCommands(item) }
            }
        }
        let logicalLayer = Layer(flags: layer.flags)
        if let sourceProfile {
            // Complete Contents first enter one recording receiver. Its copy
            // prepares children before the outer transform and Style draw.
            for source in renderable.layer.linkedItems {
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
            guard accepts(logicalLayer, target: params) else {
                params.frame.endEncoding()
                return .rejected
            }
        }
        let sourceLayer = sourceProfile == nil ? renderable.layer : logicalLayer
        for source in sourceLayer.linkedItems {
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
        for item in layer.linkedItems { discardCommands(item) }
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
                guard accepts(layer, target: params) else {
                    params.frame.endEncoding()
                    return .rejected
                }
            }
        }
        // The supplied target remains normalized. A resolved color can
        // still carry extended components up to its premultiplication and
        // final attachment write.
        let extendedPaint = singleColorSource || params.format == .rgba16Float ||
            preparesExtendedTarget && (params.format == .bgra8Unorm || params.format == .rgba8Unorm) &&
            (layer.colorInfo?.flags ?? 0) & 2 != 0
        let prepared = Renderable(layer: layer,
            options: RenderingOptions(transform: .identity, pixels: .identity,
                                      opacity: options.opacity, viewport: options.viewport,
                                      permitsExtendedPrimitiveColor: extendedPaint),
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
