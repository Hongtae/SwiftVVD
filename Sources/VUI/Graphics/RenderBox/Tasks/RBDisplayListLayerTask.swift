//
//  File: RBDisplayListLayerTask.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

extension RBDisplayList {
    final class LayerTask: RBRenderTask {
        private struct Payload {
            var base: RBRenderTask.Storage
            let layer: Layer
            let inputOrigin: SIMD2<Int32>
            let options: RenderingOptions
            let scale: Float
            let outputBounds: RBBounds
            var pendingFilter: Unmanaged<LayerFilter>? = nil
            var thresholdPredecessor: RBThresholdNeighborCoverage.Plane? = nil
            let suppliesThresholdColor: Bool
            // The mask and its filter inputs must all finish encoding before
            // the receiver can use their coverage, especially when inverted.
            let maskStatus: RBRenderPass.EncodingStatus?
            var flags: UInt8 = 0
            var requiresPrimaryOutput = false
            var firstItem: RBListNode<ItemReference>?
            var clipInfos: [ClipInfo] = []
            var itemClips: [ItemClipIndex] = []
            var taskMap: [TaskIndex] = []
        }

        private let payload: UnsafeMutablePointer<Payload>
        var layer: Layer { payload.pointee.layer }
        var inputOrigin: SIMD2<Int32> { payload.pointee.inputOrigin }
        var options: RenderingOptions { payload.pointee.options }
        var scale: Float { payload.pointee.scale }
        var outputBounds: RBBounds { payload.pointee.outputBounds }
        var maskStatus: RBRenderPass.EncodingStatus? { payload.pointee.maskStatus }
        var suppliesThresholdColor: Bool { payload.pointee.suppliesThresholdColor }
        // The retained Layer owns the chain; this cursor does not acquire a
        // second filter owner. Its source remains alive with the scoped task.
        var pendingFilter: LayerFilter? { payload.pointee.pendingFilter?.takeUnretainedValue() }
        var thresholdPredecessor: RBThresholdNeighborCoverage.Plane? { payload.pointee.thresholdPredecessor }

        var requiresPrimaryOutput: Bool { payload.pointee.requiresPrimaryOutput }

        var flags: UInt8 {
            get { payload.pointee.flags }
            set { payload.pointee.flags = newValue }
        }

        private(set) var firstItem: RBListNode<ItemReference>? {
            get { payload.pointee.firstItem }
            set { payload.pointee.firstItem = newValue }
        }

        // Heap owns prepared nodes and Spill values; the retained source Layer
        // owns recording Items. Item.next belongs to recording and is never relinked
        // by preparation or task transfer.
        var items: AnySequence<ItemReference> {
            guard let first = firstItem else { return AnySequence([]) }
            return first.values
        }

        func appendItem(_ item: Item, tail: inout RBListNode<ItemReference>?) {
            appendItem(ItemReference(item), tail: &tail)
        }

        func appendItem(_ item: ItemReference, tail: inout RBListNode<ItemReference>?) {
            // Blending a sampled paint reads the active destination. The
            // secondary attachment of a spliced layer cannot supply it.
            if let source = item.recordedItem, source.blendMode != .normal, source.hasTiledImagePaint {
                payload.pointee.requiresPrimaryOutput = true
            }
            let node = RBListNode(value: item, next: nil, heap: heap)
            if let tail { tail.next = node }
            else {
                precondition(firstItem == nil)
                firstItem = node
            }
            tail = node
        }

        func appendTask(_ state: RenderState, source: LayerTask,
                        tail: inout RBListNode<ItemReference>?, count: inout Int32) {
            precondition(source !== self && heap === state.heap && source.heap === state.heap)
            precondition(source.flags & 0x20 == 0,
                         "Clip-owner transfers require their receiving registry.")
            let itemBase = count
            if let tail { tail.next = source.firstItem }
            else {
                precondition(firstItem == nil)
                firstItem = source.firstItem
            }
            var node = source.firstItem
            while let current = node {
                tail = current
                count &+= 1
                node = current.next
            }
            // The lookup table identifies the owned dependency set. Its
            // entries remain borrowed while the existing child nodes move.
            if !source.taskMap.isEmpty {
                moveChildren(from: source)
                taskMap.append(contentsOf: source.taskMap)
            }
            let clipBase = UInt32(clipInfos.count)
            itemClips.append(contentsOf: source.itemClips.map {
                ItemClipIndex(key: $0.key, index: $0.index &+ clipBase)
            })
            clipInfos.append(contentsOf: source.clipInfos.map {
                var info = $0
                info.first &+= itemBase
                info.last &+= itemBase
                return info
            })
            flags |= source.flags & 0x10
        }

        var clearsRegion: Bool {
            get { flags & 2 != 0 }
            set { flags = (flags & ~2) | (newValue ? 2 : 0) }
        }
        var outsetsInput: Bool {
            get { flags & 1 != 0 }
            set { flags = (flags & ~1) | (newValue ? 1 : 0) }
        }
        private(set) var clipInfos: [ClipInfo] {
            _read { yield payload.pointee.clipInfos }
            _modify { yield &payload.pointee.clipInfos }
        }
        private var itemClips: [ItemClipIndex] {
            _read { yield payload.pointee.itemClips }
            _modify { yield &payload.pointee.itemClips }
        }
        private var taskMap: [TaskIndex] {
            _read { yield payload.pointee.taskMap }
            _modify { yield &payload.pointee.taskMap }
        }

        private struct TaskIndex {
            let key: UInt
            let serial: UInt64
            weak var task: LayerTask?
        }

        func addTask(_ state: RenderState, key: UInt, serial: UInt64,
                     task: LayerTask?, flags: ChildFlag = []) {
            guard let task else { return }
            taskMap.append(TaskIndex(key: key, serial: serial, task: task))
            addChild(ChildNode(task: task), flags: flags)
        }

        func sortTasks() {
            taskMap.sort { $0.key == $1.key ? $0.serial < $1.serial : $0.key < $1.key }
            itemClips.sort { $0.key < $1.key }
        }

        func findTask(key: UInt, serial: UInt64) -> LayerTask? {
            var first = 0
            var count = taskMap.count
            while count > 0 {
                let half = count >> 1
                let middle = first + half
                let entry = taskMap[middle]
                if entry.key < key || entry.key == key && entry.serial < serial {
                    first = middle + 1
                    count -= half + 1
                } else {
                    count = half
                }
            }
            guard first < taskMap.count, taskMap[first].key == key,
                  taskMap[first].serial == serial else { return nil }
            return taskMap[first].task
        }


        private struct ItemClipIndex {
            // Layer retains the items; lookup keys do not extend their
            // lifetime or reorder the rendering list.
            let key: UInt
            let index: UInt32
        }

        struct ClipInfo {
            let head: ClipNode
            var mask: UInt64 = .max
            var bounds: RBBounds
            var serial: UInt32 = 0
            var first: Int32
            var last: Int32
            let cost: UInt8
            var barrier = false
            var prepared = false
            var continuous = true

            init(head: ClipNode, bounds: RBBounds, index: Int32) {
                self.head = head
                self.bounds = bounds
                self.first = index
                self.last = index
                var cost: UInt8 = 0
                var node: ClipNode? = head
                while let current = node {
                    if current.clip.flags & 2 != 0 {
                        precondition(((current.clip as? LayerClip)?.contents.rootLayer?.flags ?? 0) & 2 != 0 ||
                            (current.clip as? LayerClip)?.effect.layerEffect is GenericEffect<RBCustomEffect>)
                        cost &+= 1
                    }
                    node = current.next
                }
                self.cost = cost
            }
        }

        init?(heap: RBHeap.Storage, layer: Layer, options: RenderingOptions, bounds: RBBounds,
              format: PixelFormat = .rgba8Unorm, outputBounds: RBBounds? = nil,
              scale: Float = 1, colorSpace: RBColorSpace? = nil, suppliesThresholdColor: Bool = false,
              maskStatus: RBRenderPass.EncodingStatus? = nil) {
            guard options.opacity.isFinite, (0...1).contains(options.opacity),
                  Style.isFiniteInvertible(options.transform),
                  Style.isFiniteInvertible(options.pixels) else { return nil }
            let space = colorSpace ?? RBRenderParams.defaultColorSpace(for: format)
            for source in layer.linkedItems {
                guard source.canRenderPrepared(options: options) else { return nil }
                if let child = source as? LayerItem, child.layer?.scale == 0 {
                    guard [.rgba8Unorm, .bgra8Unorm, .rgba16Float].contains(format) ||
                            format == .r16Float && child.effect.layerEffect is GenericEffect<RBCustomEffect>,
                          space == .sRGB ||
                            space == .linearSRGB && format == .rgba16Float && child.canReceiveLinearColorMatrix
                    else { return nil }
                }
            }
            let base = RBRenderTask.Storage(size: bounds.size, format: format,
                colorSpace: space, mipLevels: 1)
            payload = heap.emplace(Payload(base: base, layer: layer,
                inputOrigin: bounds.origin, options: options, scale: scale,
                outputBounds: outputBounds ?? bounds, suppliesThresholdColor: suppliesThresholdColor,
                maskStatus: maskStatus))
            let offset = MemoryLayout<Payload>.offset(of: \.base)!
            super.init(heap: heap, storage: UnsafeMutableRawPointer(payload)
                .advanced(by: offset).assumingMemoryBound(to: RBRenderTask.Storage.self))
        }

        deinit {
            removeAllChildren()
            payload.deinitialize(count: 1)
        }

        func withTaskContext(_ state: RenderState, _ body: () -> Bool) -> Bool {
            let bounds = RBBounds(origin: inputOrigin, size: size)
            var context = RenderState.TaskContext(previous: state.context, task: self,
                                                  rootBounds: bounds, bounds: bounds)
            return withUnsafeMutablePointer(to: &context) { current in
                state.context = current
                defer { state.context = current.pointee.previous }
                return body()
            }
        }

        func prepareFilters(_ state: RenderState) -> Bool {
            precondition(pendingFilter == nil)
            guard let first = layer.firstFilter else { return true }
            return withTaskContext(state) {
                var filter: LayerFilter? = first
                while let current = filter {
                    guard current.prepare(state) else { return false }
                    filter = current.next
                }
                payload.pointee.pendingFilter = .passUnretained(first)
                return true
            }
        }

        override func postprocess(in pass: RBRenderPass, group: RBFilter.RenderGroup,
                                  state: RenderState) -> Bool {
            precondition(!needsPostprocess && mipLevels == 1)
            defer { payload.pointee.thresholdPredecessor = nil }
            return withTaskContext(state) {
                let previousScale = pass.scale
                var restoresScale = true
                pass.scale = scale
                defer { if restoresScale { pass.scale = previousScale } }
                pass.bounds = RBBounds(origin: origin, size: size)
                let offset = origin &- inputOrigin
                var filter = pendingFilter
                while let current = filter {
                    group.currentFilter = .passUnretained(current)
                    let rendered = current.render(state, in: pass, group: group, offset: offset)
                    group.currentFilter = nil
                    guard rendered else { return false }
                    pass.depth += 1
                    if group.entries.last?.source?.takeUnretainedValue() === current {
                        payload.pointee.pendingFilter = current.next.map { .passUnretained($0) }
                        needsPostprocess = true
                        restoresScale = false
                        return true
                    }
                    filter = current.next
                }
                payload.pointee.pendingFilter = nil
                return true
            }
        }

        override func makeTexture(size: SIMD2<Int32>, mipLevels: UInt32,
                                  state: RenderState) -> RBRenderTaskTexture {
            RenderState.PackedTexture(heap: state.heap, format: format, colorSpace: colorSpace,
                                      size: size, mipLevels: mipLevels)
        }

        // The clip range is recorded before the Item's prepare virtual and
        // before its node is appended. Transferred prepared ranges keep their
        // own indices and must not be rebuilt by traversing the combined list.
        func prepareClip(for item: Item, bounds: RBBounds, index: Int32) {
            prepareClip(for: ItemReference(item), bounds: bounds, index: index)
        }

        func prepareClip(for item: ItemReference, bounds: RBBounds, index: Int32, continuous: Bool = true) {
            guard let head = item.clip, !head.isRectangular, !bounds.isEmpty else { return }
            let query = RBRect(origin: SIMD2(Float(bounds.origin.x), Float(bounds.origin.y)),
                               size: SIMD2(Float(bounds.size.x), Float(bounds.size.y)))
            var mask = UInt64.max
            var bit: UInt64 = 1
            var node: ClipNode? = head
            while let current = node {
                if current.clip.flags & 1 == 0 {
                    let contains: Bool
                    if let clip = current.clip as? GenericClip<RBCoverage.Primitive> {
                        contains = clip.contains(query)
                    } else if let clip = current.clip as? GenericClip<RBCoverage.Path> {
                        contains = clip.contains(query)
                    } else if current.clip is GenericClip<RBCoverage.Glyphs> {
                        contains = false
                    } else if let clip = current.clip as? ItemClip {
                        contains = clip.contains(query)
                    } else if let clip = current.clip as? LayerClip {
                        contains = clip.contains(query)
                    } else {
                        preconditionFailure("The admitted clip requires its containment executor.")
                    }
                    if !contains { mask &= ~bit }
                }
                bit &<<= 1
                node = current.next
            }
            if mask == .max { return }
            let infoIndex: Int
            let position = index
            if var info = clipInfos.last, info.head === head, !info.barrier {
                let lower = SIMD2(min(info.bounds.origin.x, bounds.origin.x),
                                  min(info.bounds.origin.y, bounds.origin.y))
                let a = info.bounds.origin &+ info.bounds.size, b = bounds.origin &+ bounds.size
                let upper = SIMD2(max(a.x, b.x), max(a.y, b.y))
                info.bounds = RBBounds(origin: lower, size: upper &- lower)
                if info.last != position - 1 { info.continuous = false }
                info.last = position
                infoIndex = clipInfos.count - 1
                clipInfos[infoIndex] = info
            } else {
                infoIndex = clipInfos.count
                clipInfos.append(ClipInfo(head: head, bounds: bounds, index: position))
            }
            clipInfos[infoIndex].mask &= mask
            if !continuous { clipInfos[infoIndex].continuous = false }
            itemClips.append(ItemClipIndex(key: item.identity, index: UInt32(infoIndex)))
        }

        // One receiving preparation advances the frame serial, including a
        // list containing only imported records. Only new records receive it;
        // an imported serial still identifies its existing mask dependencies.
        func prepareClips(frame: RBRenderFrame, _ prepare: (ClipInfo) -> Bool) -> Bool {
            guard !clipInfos.isEmpty else { return true }
            let serial = frame.nextClipSerial()
            for index in clipInfos.indices where clipInfos[index].serial == 0 {
                clipInfos[index].serial = serial
                guard prepare(clipInfos[index]) else { return false }
            }
            return true
        }

        func findClipIndex(_ item: Item) -> Int? {
            findClipIndex(ItemReference(item))
        }

        func findClipIndex(_ item: ItemReference) -> Int? {
            let key = item.identity
            var start = 0
            var count = itemClips.count
            while count != 0 {
                let half = count >> 1
                let middle = start + half
                if itemClips[middle].key < key {
                    start = middle + 1
                    count -= half + 1
                } else {
                    count = half
                }
            }
            guard start < itemClips.count, itemClips[start].key == key else { return nil }
            return Int(itemClips[start].index)
        }

        private func hasIncompleteMask(_ info: ClipInfo) -> Bool {
            var bit: UInt64 = 1
            var node: ClipNode? = info.head
            while let current = node {
                if info.mask & bit == 0, let clip = current.clip as? LayerClip,
                   let layer = clip.contents.rootLayer,
                   let task = findTask(key: Layer.taskKey(layer), serial: UInt64(info.serial)),
                   task.maskStatus?.droppedCommands == true {
                    return true
                }
                bit &<<= 1
                node = current.next
            }
            return false
        }

        private func renderClip(_ index: Int, in pass: RBRenderPass, state: RenderState,
                                offset: SIMD2<Int32>) -> Bool {
            let info = clipInfos[index]
            let depth = pass.depth
            let continuous = info.continuous && pass.depthFormat.isDepthFormat
            if continuous { pass.clipDepthState = .write }
            else { pass.depth += Float(info.last - info.first) }
            defer {
                pass.depth = depth
                if continuous { pass.clipDepthState = .none }
            }
            pass.bounds = RBBounds(origin: info.bounds.origin &+ offset, size: info.bounds.size)
            var first = true
            // Normal clips establish coverage before inverse clips consume it.
            for mode in [UInt8(0), 1] {
                var bit: UInt64 = 1
                var node: ClipNode? = info.head
                while let current = node {
                    if info.mask & bit == 0, current.clip.flags & 1 == 0, current.clip.mode == mode {
                        if let clip = current.clip as? GenericClip<RBCoverage.Primitive> {
                            guard clip.renderCoverage(in: pass, offset: offset, first: first) else { return false }
                        } else if let clip = current.clip as? GenericClip<RBCoverage.Path> {
                            guard let params = state.params,
                                  clip.renderCoverage(in: pass, offset: offset, first: first, params: params)
                            else { return false }
                        } else if let clip = current.clip as? GenericClip<RBCoverage.Glyphs> {
                            guard let params = state.params,
                                  clip.renderCoverage(in: pass, offset: offset, first: first, params: params)
                            else { return false }
                        } else if let clip = current.clip as? ItemClip {
                            guard clip.render(state, in: pass, offset: offset, first: first) else { return false }
                        } else if let clip = current.clip as? LayerClip,
                                  let layer = clip.contents.rootLayer,
                                  let task = findTask(key: Layer.taskKey(layer), serial: UInt64(info.serial)) {
                            if clip.effect.layerEffect != nil {
                                guard task.render(state, in: pass, offset: offset, bounds: task.outputBounds,
                                    effect: clip.effect, masked: false, alpha: clip.opacity,
                                    blend: .clip(mode: mode, first: first)) else { return false }
                            } else {
                                guard task.renderMask(in: pass, offset: offset, alpha: clip.opacity,
                                    inverse: mode == 1, first: first) else { return false }
                            }
                        } else {
                            preconditionFailure("A retained mask requires its prepared child task.")
                        }
                        first = false
                    }
                    bit &<<= 1
                    node = current.next
                }
            }
            clipInfos[index].prepared = true
            return true
        }

        private var containsAlphaThreshold: Bool {
            var filter = pendingFilter
            while let current = filter {
                if current is GenericFilter<RBAlphaThresholdEffect> { return true }
                filter = current.next
            }
            return false
        }

        override func render(in pass: RBRenderPass, state: RenderState) -> Bool {
            payload.pointee.thresholdPredecessor = nil
            let inputBounds = RBBounds(origin: inputOrigin, size: size)
            var context = RenderState.TaskContext(previous: state.context, task: self,
                                                  rootBounds: inputBounds, bounds: inputBounds)
            return withUnsafeMutablePointer(to: &context) { current in
                state.context = current
                defer { state.context = current.pointee.previous }

                let offset = origin &- inputOrigin
                pass.bounds = RBBounds(origin: origin, size: size)
                guard let scissor = pass.scissor else { return true }
                if clearsRegion {
                    let region = RBBounds(origin: SIMD2(Int32(scissor.x), Int32(scissor.y)),
                                          size: SIMD2(Int32(scissor.z), Int32(scissor.w)))
                    guard pass.fill(.zero, bounds: region) else { return false }
                    pass.depth += 1
                }
                let previousScale = pass.scale
                pass.scale = scale
                // A one-byte blend difference in the source can cross the threshold.
                // Limit attachment reads to this task when a native Half output is unavailable.
                let previousBlend = pass.blendsThresholdInput
                pass.blendsThresholdInput = (pass.colorFormat == .rgba8Unorm || pass.colorFormat == .bgra8Unorm)
                    && pass.deviceResources.hasSourceOverPlane && (suppliesThresholdColor || containsAlphaThreshold)
                defer {
                    pass.scale = previousScale
                    pass.blendsThresholdInput = previousBlend
                }

                let predecessor = thresholdPredecessorItem
                var countdown: Int32 = 1
                for item in items {
                    var bounds = current.pointee.bounds
                    var masked = false
                    if let clip = item.clip {
                        bounds.intersect(RBBounds(clip.bounds))
                        if bounds.isEmpty { continue }
                        if !clip.isRectangular {
                            bounds.intersect(RBBounds(item.bounds(flags: [])))
                            if bounds.isEmpty { continue }
                            if let index = findClipIndex(item) {
                                if !clipInfos[index].prepared {
                                    // Check before writing any part of a compound clip.
                                    if state.encodingStatus.droppedCommands,
                                       hasIncompleteMask(clipInfos[index]) { continue }
                                    guard renderClip(index, in: pass, state: state, offset: offset) else { return false }
                                    if clipInfos[index].continuous && pass.depthFormat.isDepthFormat {
                                        countdown += clipInfos[index].last - clipInfos[index].first
                                    }
                                }
                                masked = true
                            }
                        }
                    }
                    pass.bounds = RBBounds(origin: bounds.origin &+ offset, size: bounds.size)
                    let blend = item.blend
                    if let predecessor, item.recordedItem === predecessor, !masked, pass.outputAttachment == 0 {
                        let (rendered, plane) = pass.captureThresholdPredecessor {
                            item.render(state, in: pass, offset: offset, masked: masked, blend: blend)
                        }
                        guard rendered else { return false }
                        payload.pointee.thresholdPredecessor = plane
                    } else {
                        guard item.render(state, in: pass, offset: offset, masked: masked, blend: blend)
                        else { return false }
                    }
                    countdown -= 1
                    if countdown == 0 {
                        pass.depth += 1
                        countdown = 1
                    }
                }
                if pendingFilter != nil || mipLevels > 1 { needsPostprocess = true }
                return true
            }
        }
    }
}
