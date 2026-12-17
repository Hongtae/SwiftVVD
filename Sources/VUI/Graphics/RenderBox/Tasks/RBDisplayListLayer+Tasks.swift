//
//  File: RBDisplayListLayer+Tasks.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

extension RBDisplayList.Layer {
    var hasSingleSmoothEllipseThreshold: Bool {
        guard let threshold = firstFilter as? RBDisplayList.GenericFilter<RBAlphaThresholdEffect>,
              threshold.next == nil, threshold.filter.minimum > 0,
              let paint = singleItem as? RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Color>,
              paint.style == nil, paint.blendMode == .normal, paint.clip == nil
        else { return false }
        let coverage = paint.coverage
        return coverage.kind == 5 && coverage.mode == 0 && coverage.flags == 0 &&
            coverage.strokeWidth == 0 && coverage.blurDistance == 0
    }

    var hasSingleHardRectangleThreshold: Bool {
        // A negative threshold also covers transparent pixels outside the
        // rectangle. Its neighbors are evaluated over the full filter domain.
        guard let threshold = firstFilter as? RBDisplayList.GenericFilter<RBAlphaThresholdEffect>,
              threshold.next == nil, threshold.filter.minimum >= 0,
              let paint = singleItem as? RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Color>,
              paint.style == nil, paint.blendMode == .normal,
              paint.coverage.kind == 2, paint.coverage.mode == 1, paint.coverage.flags == 0,
              paint.coverage.strokeWidth == 0, paint.coverage.blurDistance == 0,
              paint.clip?.isRectangular != false else { return false }
        let transform = paint.transform
        return (transform.b == 0 && transform.c == 0) || (transform.a == 0 && transform.d == 0)
    }

    struct TaskFlag: OptionSet {
        let rawValue: UInt8
        static let preserveInput = Self(rawValue: 1)
        static let outsetInput = Self(rawValue: 2)
        static let root = Self(rawValue: 4)
        static let thresholdColor = Self(rawValue: 8)
    }

    private struct MaskInput {
        let layer: RBDisplayList.Layer
        let effect: Effect
        let serial: UInt32
        var bounds: RBBounds
    }

    static func taskKey(_ layer: RBDisplayList.Layer) -> UInt {
        UInt(bitPattern: Unmanaged.passUnretained(layer).toOpaque())
    }

    func makeTask(_ state: RBDisplayList.RenderState, input: RBBounds,
                  output: RBBounds, flags: TaskFlag, scale: Float,
                  options: RBDisplayList.RenderingOptions,
                  maskStatus: RBRenderPass.EncodingStatus? = nil) -> RBDisplayList.LayerTask? {
        guard let params = state.params else {
            preconditionFailure("Layer preparation requires its receiving parameters.")
        }
        var input = input
        if flags.contains(.outsetInput), !input.isEmpty {
            input.origin &-= SIMD2(repeating: 1)
            input.size &+= SIMD2(repeating: 2)
        }
        let format: PixelFormat = self.flags & 2 == 0 ? params.format : .r16Float
        let colorSpace: RBColorSpace = self.flags & 2 != 0 ? .sRGB :
            flags.contains(.root) ? params.workingColorSpace : params.colorSpace
        guard let task = RBDisplayList.LayerTask(heap: state.heap, layer: self, options: options, bounds: input,
            format: format, outputBounds: output, scale: scale,
            colorSpace: colorSpace, suppliesThresholdColor: flags.contains(.thresholdColor),
            maskStatus: maskStatus) else { return nil }
        let previous = state.params
        state.params = RBRenderParams(frame: params.frame, commandBuffer: params.commandBuffer,
            deviceResources: params.deviceResources, uploadBufferArena: params.uploadBufferArena,
            // Descendants choose their own format from the receiving parameters.
            // An alpha-only target does not convert its color-filtered child.
            format: params.format, size: params.size, colorSpace: task.colorSpace,
            workingColorSpace: params.workingColorSpace)
        defer { state.params = previous }
        task.clearsRegion = !flags.contains(.preserveInput)
        task.outsetsInput = flags.contains(.outsetInput)
        guard task.withTaskContext(state, {
            var itemCount: Int32 = 0
            var tail: RBListNode<RBDisplayList.ItemReference>?
            for item in self.linkedItems {
                guard let context = state.context else {
                    preconditionFailure("Item preparation requires its receiving task context.")
                }
                context.pointee.bounds = context.pointee.rootBounds
                if let clip = item.clip {
                    context.pointee.bounds.intersect(RBBounds(clip.bounds))
                    if !clip.isRectangular {
                        context.pointee.bounds.intersect(RBBounds(item.bounds(flags: [])))
                    }
                }
                if context.pointee.bounds.isEmpty { continue }
                let prepared: RBDisplayList.ItemReference
                if let layer = item as? RBDisplayList.LayerItem {
                    guard let result = task.prepareChild(layer, state: state, tail: &tail, count: &itemCount)
                    else { return false }
                    prepared = result
                } else {
                    prepared = .init(item)
                }
                task.prepareClip(for: prepared, bounds: context.pointee.bounds, index: itemCount,
                                 continuous: prepared.recordedItem != nil)
                guard prepared.prepare(state) else { return false }
                task.appendItem(prepared, tail: &tail)
                itemCount += 1
            }
            var masks: [MaskInput] = []
            guard task.prepareClips(frame: state.frame, { info in
                var bit: UInt64 = 1
                var node: RBDisplayList.ClipNode? = info.head
                while let current = node {
                    if info.mask & bit == 0 {
                        state.context!.pointee.bounds = info.bounds
                        if current.clip.flags & 2 != 0 {
                            guard let clip = current.clip as? RBDisplayList.LayerClip,
                                  let layer = clip.contents.rootLayer,
                                  clip.effect.isEmpty || clip.effect.layerEffect?.canRenderPrepared == true else { return false }
                            guard clip.effect.layerEffect?.prepare(state) ?? true else { return false }
                            if let index = masks.firstIndex(where: { $0.layer === layer }) {
                                let a = masks[index].bounds, b = info.bounds
                                let lower = SIMD2(min(a.origin.x, b.origin.x), min(a.origin.y, b.origin.y))
                                let endA = a.origin &+ a.size, endB = b.origin &+ b.size
                                let upper = SIMD2(max(endA.x, endB.x), max(endA.y, endB.y))
                                masks[index].bounds = RBBounds(origin: lower, size: upper &- lower)
                            } else {
                                masks.append(MaskInput(layer: layer, effect: clip.effect,
                                    serial: info.serial, bounds: info.bounds))
                            }
                        } else if let clip = current.clip as? RBDisplayList.ItemClip,
                                  !clip.prepare(state) {
                            return false
                        }
                    }
                    bit &<<= 1
                    node = current.next
                }
                return true
            }) else { return false }
            for mask in masks {
                var region = mask.bounds
                region.intersect(input)
                var output = RBBounds(origin: .zero, size: .zero)
                var flags: TaskFlag = .outsetInput
                guard mask.layer.computeROI(effect: mask.effect, input: &region, output: &output,
                    flags: &flags, root: input) else { continue }
                let childOptions = RBDisplayList.RenderingOptions(transform: .identity, pixels: .identity,
                    opacity: 1, viewport: options.viewport)
                guard let child = mask.layer.makeTask(state, input: region, output: output,
                    flags: flags, scale: 0, options: childOptions,
                    maskStatus: maskStatus ?? .init()) else { return false }
                task.addTask(state, key: Self.taskKey(mask.layer), serial: UInt64(mask.serial), task: child)
            }
            task.sortTasks()
            return true
        }) else { return nil }
        guard task.prepareFilters(state) else { return nil }
        return task
    }
}

extension RBDisplayList.LayerTask {
    var thresholdPredecessorItem: RBDisplayList.Item? {
        guard clearsRegion,
              let threshold = pendingFilter as? RBDisplayList.GenericFilter<RBAlphaThresholdEffect>,
              threshold === layer.firstFilter, let first = firstItem else { return nil }
        // Threshold reads the source plane in the same task. Subsequent
        // Gaussian passes read the result after that task has completed.
        if threshold.next is RBDisplayList.GenericFilter<RBFilter.GaussianBlur>,
           first.next == nil,
           let plane = first.value.recordedItem as? RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Color>,
           plane.style == nil, plane.clip == nil, plane.blendMode == .normal,
           plane.coverage.kind == 1 || Self.isHardRectangle(plane.coverage) {
            return plane
        }
        // The inline child completes its matrix and Spill before the
        // task's final source-over rectangle.
        guard threshold.next == nil,
              case let .spill(begin) = first.value, begin.pointee.starts,
              let paint = first.next, paint.value.recordedItem != nil,
              let spill = paint.next, case let .spill(end) = spill.value, !end.pointee.starts,
              let matrix = end.pointee.filter?.takeUnretainedValue(),
              matrix is RBDisplayList.GenericFilter<RBFilter.ColorMatrix>, matrix.next == nil,
              let last = spill.next, last.next == nil,
              let plane = last.value.recordedItem as? RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Color>,
              plane.style == nil, plane.blendMode == .normal else { return nil }
        return plane
    }

    var hasHardRectangleThresholdInput: Bool {
        guard clearsRegion, options.opacity == 1,
              let threshold = layer.firstFilter as? RBDisplayList.GenericFilter<RBAlphaThresholdEffect>,
              threshold.next == nil, threshold.filter.minimum > 0, threshold.filter.maximum < 1,
              threshold.filter.color.components.w == 1,
              Self.hasHardRectangleClips(options.receiverClip) else { return false }
        var paintCount = 0
        var allOpaque = true
        // Use the prepared stream so a child that samples a separate
        // texture cannot qualify as a hard rectangle in the receiver.
        for reference in items {
            guard Self.hasHardRectangleClips(reference.clip) else { return false }
            switch reference {
            case let .recorded(item):
                guard let paint = item.takeUnretainedValue() as?
                        RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Color>,
                      paint.alpha == 1, (0...1).contains(paint.fill.value.components.w),
                      paint.style == nil, paint.blendMode == .normal,
                      Self.isHardRectangle(paint.coverage) else { return false }
                paintCount += 1
                allOpaque = allOpaque && paint.fill.value.components.w == 1
            case let .spill(pointer):
                let spill = pointer.pointee
                guard spill.alpha == 1, spill.filter == nil,
                      spill.starts || spill.blend == .normal else { return false }
            }
        }
        // A second translucent plane can make the in-place filter depend
        // on the earlier triangle's store in its derivative helper lanes.
        return paintCount == 1 || (paintCount > 1 && allOpaque)
    }

    private static func hasHardRectangleClips(_ head: RBDisplayList.ClipNode?) -> Bool {
        var node = head
        while let current = node {
            guard let rectangle = current.clip as? RBDisplayList.GenericClip<RBCoverage.Primitive>,
                  rectangle.mode == 0, rectangle.alpha == 1,
                  isHardRectangle(rectangle.coverage) else { return false }
            node = current.next
        }
        return true
    }

    private static func isHardRectangle(_ coverage: RBCoverage.Primitive) -> Bool {
        coverage.kind == 2 && coverage.mode == 1 && coverage.flags == 0 &&
            coverage.strokeWidth == 0 && coverage.blurDistance == 0
    }

    fileprivate func prepareChild(_ item: RBDisplayList.LayerItem,
                                  state: RBDisplayList.RenderState,
                                  tail: inout RBListNode<RBDisplayList.ItemReference>?,
                                  count: inout Int32) -> RBDisplayList.ItemReference? {
        guard let context = state.context, context.pointee.task === self,
              let layer = item.layer else {
            preconditionFailure("A color child requires its source and receiving task.")
        }
        // Item identity and serial zero identify a color dependency. Mask
        // dependencies retain their distinct Layer/clip-serial lookup keys.
        var input = context.pointee.bounds
        var output = RBBounds(origin: .zero, size: .zero)
        var flags: RBDisplayList.Layer.TaskFlag = item.blendMode.mayDiscardAlpha ? [] : .outsetInput
        // A separate threshold effect consumes the child's stored color, including its descendants.
        if suppliesThresholdColor || item.effect.layerEffect is RBDisplayList.GenericEffect<RBAlphaThresholdEffect> {
            flags.insert(.thresholdColor)
        }
        guard layer.computeROI(effect: item.effect, input: &input, output: &output,
            flags: &flags, root: context.pointee.rootBounds) else { return .init(item) }
        let childOptions = RBDisplayList.RenderingOptions(transform: .identity, pixels: .identity,
            opacity: 1, viewport: options.viewport,
            permitsExtendedPrimitiveColor: options.permitsExtendedPrimitiveColor)
        guard let child = layer.makeTask(state, input: input, output: output,
            flags: flags, scale: scale, options: childOptions, maskStatus: maskStatus) else { return nil }
        // The admitted domain has no continuation, explicit color override or
        // format conversion. Preserve the remaining ordered inline decisions.
        let parentEnd = inputOrigin &+ size
        let childEnd = child.inputOrigin &+ child.size
        let contained = child.inputOrigin.x >= inputOrigin.x && child.inputOrigin.y >= inputOrigin.y
            && childEnd.x <= parentEnd.x && childEnd.y <= parentEnd.y
        func canInlineFilters() -> Bool {
            var filter = layer.firstFilter
            while let current = filter {
                if !current.canRenderInline { return false }
                filter = current.next
            }
            return true
        }
        if child.flags & 8 == 0, layer.flags & 0x800 == 0,
           !child.requiresPrimaryOutput,
           layer.flags & 1 == 0 || self.layer.flags & 0x80 == 0,
           child.scale == scale, (layer.flags ^ self.layer.flags) & 2 == 0,
           child.format == format, layer.flags & 0x2000 == 0,
           item.effect.isEmpty, layer.scale == 0, contained, canInlineFilters() {
            var bounds = RBBounds(origin: child.inputOrigin, size: child.size)
            if child.outsetsInput {
                bounds = context.pointee.bounds
                if let clip = item.clip { bounds.intersect(RBBounds(clip.bounds)) }
            }
            let ellipseThreshold = layer.hasSingleSmoothEllipseThreshold
            let begin = state.heap.emplace(RBDisplayList.SpillItem(starts: true, flags: layer.flags,
                alpha: 1, blend: .layerStart(flags: layer.flags), bounds: bounds, clip: nil, filter: nil,
                isolatesThresholdDerivativeQuads: false, snapsEllipseCoverage: ellipseThreshold,
                tracksThresholdPredecessors: layer.firstFilter is RBDisplayList.GenericFilter<RBAlphaThresholdEffect> &&
                    layer.firstFilter?.next == nil))
            let end = state.heap.emplace(RBDisplayList.SpillItem(starts: false, flags: layer.flags,
                alpha: item.alpha, blend: RBBlendFunction(blendMode: item.blendMode)!, bounds: bounds,
                clip: item.clip.map { .passUnretained($0) },
                filter: layer.firstFilter.map { .passUnretained($0) },
                isolatesThresholdDerivativeQuads: ellipseThreshold ||
                    layer.hasSingleHardRectangleThreshold || child.hasHardRectangleThresholdInput,
                snapsEllipseCoverage: false,
                tracksThresholdPredecessors: false))
            appendItem(.spill(begin), tail: &tail)
            count += 1
            appendTask(state, source: child, tail: &tail, count: &count)
            self.flags |= 8
            // Return only the borrowed arena value. The temporary source task
            // retires before the ending item's common clip/prepare/append tail.
            return .spill(end)
        }
        // A non-normal layer blend is consumed by the ending Spill.
        // A separate texture-task receiver only implements source-over.
        guard item.blendMode == .normal else { return nil }
        addTask(state, key: UInt(bitPattern: Unmanaged.passUnretained(item).toOpaque()),
            serial: 0, task: child)
        return .init(item)
    }
}

extension RBDisplayList.LayerClip {
    func canMakeTask(options: RBDisplayList.RenderingOptions) -> Bool {
        guard effect.isEmpty || effect.layerEffect is RBDisplayList.GenericEffect<RBCustomEffect> && effect.layerEffect!.canRenderPrepared,
              mode <= 1, opacity.isFinite,
              opacity > 0 && opacity <= 1, command.transform == .identity,
              let layer = contents.rootLayer, layer.flags & 2 != 0 || effect.layerEffect?.permitsAlphaOnlyInput == false
        else { return false }
        let hasGaussian: Bool
        if let blur = layer.firstFilter as? RBDisplayList.GenericFilter<RBFilter.GaussianBlur>,
           blur.next == nil, blur.canRenderPrepared, layer.scale.isFinite,
           layer.scale >= 0, layer.scale <= 1,
           layer.singleItem is RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Color> ||
            layer.singleItem is RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Image> ||
            layer.singleItem is RBDisplayList.GenericItem1<RBCoverage.Path, RBFill.Image> {
            hasGaussian = true
        } else {
            hasGaussian = false
        }
        let hasPrimitiveThreshold: Bool
        if let threshold = layer.firstFilter as? RBDisplayList.GenericFilter<RBAlphaThresholdEffect>,
           threshold.next == nil, threshold.canRenderPrepared,
           mode == 0, effect.isEmpty, layer.flags & 2 != 0, layer.scale == 0,
           layer.singleItem is RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Color> {
            hasPrimitiveThreshold = true
        } else {
            hasPrimitiveThreshold = false
        }
        guard layer.firstFilter == nil || hasGaussian || hasPrimitiveThreshold else { return false }
        let options = RBDisplayList.RenderingOptions(transform: .identity, pixels: .identity,
            opacity: 1, viewport: options.viewport)
        if effect.isEmpty, layer.canPrepareImageGaussianMaskGroup {
            return layer.linkedItems.allSatisfy {
                ($0 as? RBDisplayList.LayerItem)?.canPrepareChild(options: options) == true
            }
        }
        return layer.linkedItems.allSatisfy { source in
            if let item = source as? RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Color> {
                return item.canRenderPrimitive(options: options)
            }
            if let item = source as? RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Image> {
                return item.canRenderImage(options: options)
            }
            if hasGaussian, let item = source as? RBDisplayList.GenericItem1<RBCoverage.Path, RBFill.Image> {
                return item.canRenderImage(options: options)
            }
            if let item = source as? RBDisplayList.LayerItem {
                if item.effect.layerEffect is RBDisplayList.GenericEffect<RBCustomEffect> {
                    return item.canPrepareChild(options: options)
                }
                // An inverse filtered clip keeps the unfiltered outer mask;
                // its blurred child receives the captured clip first.
                if mode == 1, layer.singleItem === item, layer.firstFilter == nil,
                   layer.flags == 2, layer.scale == 0, item.effect.isEmpty,
                   let child = item.layer, child.flags & 2 != 0,
                   let blur = child.firstFilter as? RBDisplayList.GenericFilter<RBFilter.GaussianBlur>,
                   blur.next == nil, blur.canRenderPrepared,
                   child.singleItem is RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Color> ||
                    child.singleItem is RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Image> ||
                    child.singleItem is RBDisplayList.GenericItem1<RBCoverage.Path, RBFill.Image>,
                   let clips = item.clip,
                   (clips.containsOnlyCoverageClips(allowingInverse:
                    child.singleItem is RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Image> ||
                    child.singleItem is RBDisplayList.GenericItem1<RBCoverage.Path, RBFill.Image>,
                    allowingPaths:
                    child.singleItem is RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Image> ||
                    child.singleItem is RBDisplayList.GenericItem1<RBCoverage.Path, RBFill.Image>) &&
                   (clips.next == nil ||
                    child.singleItem is RBDisplayList.GenericItem1<RBCoverage.Primitive, RBFill.Image> ||
                    child.singleItem is RBDisplayList.GenericItem1<RBCoverage.Path, RBFill.Image>)) ||
                    child.canPreparePrimitiveColorGaussian && clips.containsOnlyColorGaussianClips() {
                    return item.canPrepareChild(options: options)
                }
            }
            return false
        }
    }
}
