//
//  File: RBRenderTaskTexture.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

class RBRenderTaskTexture {
    struct Storage {
        var owner: RBTexture.Owner?
        weak var tasks: RBRenderTask?
    }

    let heap: RBHeap.Storage
    private let storage: UnsafeMutablePointer<Storage>
    private let ownsStorage: Bool

    var resource: RBTexture? { storage.pointee.owner?.resource }
    var texture: Texture? { resource?.texture }
    // Scoped task storage owns the tasks. Their texture links retain this
    // owner; the intrusive list must not introduce a reference cycle.
    var tasks: RBRenderTask? {
        get { storage.pointee.tasks }
        set { storage.pointee.tasks = newValue }
    }

    init(heap: RBHeap.Storage) {
        self.heap = heap
        storage = heap.emplace(Storage())
        ownsStorage = true
    }

    init(heap: RBHeap.Storage, storage: UnsafeMutablePointer<Storage>) {
        self.heap = heap
        self.storage = storage
        ownsStorage = false
    }

    deinit {
        if ownsStorage {
            retireResource()
            storage.deinitialize(count: 1)
        }
    }

    func retireResource() {
        storage.pointee.owner?.resource.makeAliasable()
        storage.pointee.owner = nil
    }

    func install(_ owner: RBTexture.Owner) {
        precondition(resource == nil)
        // Preserve the allocator's identity and metadata for every packed task
        // and subsequent receiving draw.
        storage.pointee.owner = owner
    }

    func render(in state: RBDisplayList.RenderState, minimumLevel: UInt32 = 0) -> Bool {
        preconditionFailure("A task texture requires its concrete executor.")
    }

    func extraAttachments(collectMask: (RBRenderPass.EncodingStatus) -> Void = { _ in })
        -> RBRenderPass.ExtraAttachments {
        guard let head = tasks else { return [] }
        let minimumLevel = head.level
        var attachments = RBRenderPass.ExtraAttachments(rawValue: 5)
        var current: RBRenderTask? = head
        while let task = current, task.level >= minimumLevel {
            if let layer = task as? RBDisplayList.LayerTask {
                if let status = layer.maskStatus { collectMask(status) }
                attachments.formUnion(.init(rawValue:
                    ((layer.flags >> 1) & 8) | ((layer.flags >> 2) & 2)))
            }
            current = task.nextTextureTask
        }
        return attachments
    }

    func renderDependencies(in state: RBDisplayList.RenderState, minimumLevel: UInt32) -> Bool {
        var current = tasks
        while let task = current, task.level >= minimumLevel {
            var child = task.children
            while let node = child {
                if let source = node.task, let texture = source.texture,
                   !texture.render(in: state, minimumLevel: source.level) { return false }
                child = node.next
            }
            current = task.nextTextureTask
        }
        return true
    }

    func renderTasks(in pass: RBRenderPass, state: RBDisplayList.RenderState,
                     minimumLevel: UInt32) -> Bool {
        let first = tasks
        var current = tasks
        var pending = false
        while let task = current, task.level >= minimumLevel {
            guard task.render(in: pass, state: state) else { return false }
            pending = pending || task.needsPostprocess
            var child = task.children
            while let node = child {
                if !node.flags.contains(.tagged) { node.task = nil }
                child = node.next
            }
            current = task.nextTextureTask
        }
        let end = current
        while pending {
            guard let params = state.params else {
                preconditionFailure("Postprocessing requires its receiving parameters.")
            }
            let group = RBFilter.RenderGroup(params: params)
            defer { group.destroy() }
            pending = false
            current = first
            while let task = current, task !== end {
                if task.needsPostprocess {
                    task.needsPostprocess = false
                    guard task.postprocess(in: pass, group: group, state: state) else { return false }
                    if task.needsPostprocess {
                        pending = true
                    } else {
                        var child = task.children
                        while let node = child {
                            node.task = nil
                            child = node.next
                        }
                    }
                }
                current = task.nextTextureTask
            }
            guard group.resolve(in: pass, state: state) else { return false }
        }
        tasks = end
        return true
    }
}

extension RBDisplayList.RenderState {
    final class PackedTexture: RBRenderTaskTexture {
        private struct Payload {
            var base = RBRenderTaskTexture.Storage()
            let format: PixelFormat
            let colorSpace: RBColorSpace
            let size: SIMD2<Int32>
            let mipLevels: UInt32
        }

        private let payload: UnsafeMutablePointer<Payload>
        var format: PixelFormat { payload.pointee.format }
        var colorSpace: RBColorSpace { payload.pointee.colorSpace }
        var size: SIMD2<Int32> { payload.pointee.size }
        var mipLevels: UInt32 { payload.pointee.mipLevels }

        init(heap: RBHeap.Storage, format: PixelFormat, colorSpace: RBColorSpace,
             size: SIMD2<Int32>, mipLevels: UInt32) {
            payload = heap.emplace(Payload(format: format, colorSpace: colorSpace,
                                           size: size, mipLevels: mipLevels))
            let offset = MemoryLayout<Payload>.offset(of: \.base)!
            super.init(heap: heap, storage: UnsafeMutableRawPointer(payload)
                .advanced(by: offset).assumingMemoryBound(to: RBRenderTaskTexture.Storage.self))
        }

        deinit {
            retireResource()
            payload.deinitialize(count: 1)
        }

        override func render(in state: RBDisplayList.RenderState, minimumLevel: UInt32 = 0) -> Bool {
            while let first = tasks, first.level >= minimumLevel {
                let level = first.level
                guard renderDependencies(in: state, minimumLevel: level) else { return false }
                guard let params = state.params else {
                    preconditionFailure("A packed texture requires its receiving parameters.")
                }
                let initializesTexture = texture == nil
                if initializesTexture {
                    guard let target = state.frame.allocateTaskTexture(
                        format: format, size: size, mipLevels: mipLevels, colorSpace: colorSpace,
                        commandBuffer: params.commandBuffer) else { return false }
                    install(target)
                }
                // Regional task clears do not initialize derivative helper
                // inputs outside their bounds. Initialize a new attachment
                // once; later levels must retain previously rendered regions.
                let initialState: RBRenderPass.InitialState = initializesTexture ? .clear : .preserve
                // A packed attachment can be reused by unrelated task levels.
                // Only the mask inputs submitted in this pass depend on its result.
                var masks: [RBRenderPass.EncodingStatus] = []
                let attachments = extraAttachments { masks.append($0) }
                let status = masks.isEmpty ? state.encodingStatus : RBRenderPass.EncodingStatus()
                let viewport = CGRect(x: 0, y: 0, width: Int(size.x), height: Int(size.y))
                guard let pass = RBRenderPass(frame: state.frame, commandBuffer: params.commandBuffer,
                    backdrop: texture!, viewport: viewport, deviceResources: params.deviceResources,
                    uploadBufferArena: params.uploadBufferArena, initialState: initialState,
                    extraAttachments: attachments, colorSpace: colorSpace,
                    backdropResource: resource, encodingStatus: status) else { return false }
                let rendered = renderTasks(in: pass, state: state, minimumLevel: level)
                pass.finish()
                if !masks.isEmpty {
                    state.frame.endEncoding()
                    if status.droppedCommands {
                        state.encodingStatus.failEncoding()
                        for mask in masks { mask.failEncoding() }
                    }
                }
                if !rendered { return false }
            }
            return true
        }
    }

    final class RootTexture: RBRenderTaskTexture {
        private struct Payload {
            var base = RBRenderTaskTexture.Storage()
            let params: RBRenderParams
            let factory: () -> Texture?
            var initialState: RBRenderPass.InitialState
        }

        private let payload: UnsafeMutablePointer<Payload>
        var params: RBRenderParams { payload.pointee.params }
        var factory: () -> Texture? { payload.pointee.factory }
        private(set) var initialState: RBRenderPass.InitialState {
            get { payload.pointee.initialState }
            set { payload.pointee.initialState = newValue }
        }

        init(heap: RBHeap.Storage, params: RBRenderParams, factory: @escaping () -> Texture?,
             initialState: RBRenderPass.InitialState) {
            payload = heap.emplace(Payload(params: params, factory: factory,
                                           initialState: initialState))
            let offset = MemoryLayout<Payload>.offset(of: \.base)!
            super.init(heap: heap, storage: UnsafeMutableRawPointer(payload)
                .advanced(by: offset).assumingMemoryBound(to: RBRenderTaskTexture.Storage.self))
        }

        deinit {
            retireResource()
            payload.deinitialize(count: 1)
        }

        override func render(in state: RBDisplayList.RenderState, minimumLevel: UInt32 = 0) -> Bool {
            if texture == nil {
                guard let target = factory() else { return false }
                precondition(target.pixelFormat == params.format)
                precondition(target.width == Int(params.size.x) && target.height == Int(params.size.y))
                let resource = RBTexture(texture: target)
                resource.ownerContext = params.frame.device
                install(RBTexture.Owner(resource))
            }
            let previous = state.params
            state.params = params
            defer { state.params = previous }
            while let first = tasks, first.level >= minimumLevel {
                let level = first.level
                guard renderDependencies(in: state, minimumLevel: level) else { return false }
                let viewport = CGRect(x: 0, y: 0, width: Int(params.size.x), height: Int(params.size.y))
                guard let pass = RBRenderPass(frame: params.frame, commandBuffer: params.commandBuffer,
                    backdrop: texture!, viewport: viewport, deviceResources: params.deviceResources,
                    uploadBufferArena: params.uploadBufferArena, initialState: initialState,
                    extraAttachments: extraAttachments(),
                    colorSpace: params.workingColorSpace, backdropResource: resource,
                    encodingStatus: state.encodingStatus, recordsBackdropBounds: state.recordsBackdropBounds) else { return false }
                if initialState == .clear {
                    (first as? RBDisplayList.LayerTask)?.clearsRegion = false
                }
                initialState = .preserve
                let rendered = renderTasks(in: pass, state: state, minimumLevel: level)
                pass.finish()
                if !rendered { return false }
            }
            return true
        }
    }
}
