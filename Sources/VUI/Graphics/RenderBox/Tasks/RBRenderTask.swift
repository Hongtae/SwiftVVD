//
//  File: RBRenderTask.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

class RBRenderTask {
    struct ChildFlag: OptionSet {
        let rawValue: UInt64
        static let tagged = Self(rawValue: 1)
        static let preserveParent = Self(rawValue: 2)
    }

    final class ChildNode {
        private struct Payload {
            var task: RBRenderTask?
            var next: ChildNode?
            var flags: ChildFlag = []
        }
        private let heap: RBHeap.Storage
        private let payload: UnsafeMutablePointer<Payload>

        var task: RBRenderTask? {
            get { payload.pointee.task }
            set { payload.pointee.task = newValue }
        }
        var next: ChildNode? {
            get { payload.pointee.next }
            set { payload.pointee.next = newValue }
        }
        var flags: ChildFlag {
            get { payload.pointee.flags }
            set { payload.pointee.flags = newValue }
        }

        init(task: RBRenderTask) {
            heap = task.heap
            payload = heap.emplace(Payload(task: task))
        }

        deinit { payload.deinitialize(count: 1) }
    }

    struct Storage {
        let size: SIMD2<Int32>
        let format: PixelFormat
        let colorSpace: RBColorSpace
        let mipLevels: UInt32
        var origin = SIMD2<Int32>.zero
        var texture: RBRenderTaskTexture?
        weak var parent: RBRenderTask?
        var children: ChildNode?
        var continuation: RBRenderTask?
        var level: UInt32 = 0
        var baseFlags: UInt8 = 0
        var needsPostprocess = false
        weak var nextTextureTask: RBRenderTask?
    }

    let heap: RBHeap.Storage
    private let storage: UnsafeMutablePointer<Storage>
    private let ownsStorage: Bool

    var size: SIMD2<Int32> { storage.pointee.size }
    var format: PixelFormat { storage.pointee.format }
    var colorSpace: RBColorSpace { storage.pointee.colorSpace }
    var mipLevels: UInt32 { storage.pointee.mipLevels }
    var needsPostprocess: Bool {
        get { storage.pointee.needsPostprocess }
        set { storage.pointee.needsPostprocess = newValue }
    }
    private(set) var origin: SIMD2<Int32> {
        get { storage.pointee.origin }
        set { storage.pointee.origin = newValue }
    }
    private(set) var texture: RBRenderTaskTexture? {
        get { storage.pointee.texture }
        set { storage.pointee.texture = newValue }
    }
    private(set) var parent: RBRenderTask? {
        get { storage.pointee.parent }
        set { storage.pointee.parent = newValue }
    }
    private(set) var children: ChildNode? {
        get { storage.pointee.children }
        set { storage.pointee.children = newValue }
    }
    private(set) var continuation: RBRenderTask? {
        get { storage.pointee.continuation }
        set { storage.pointee.continuation = newValue }
    }
    private(set) var level: UInt32 {
        get { storage.pointee.level }
        set { storage.pointee.level = newValue }
    }
    private(set) var baseFlags: UInt8 {
        get { storage.pointee.baseFlags }
        set { storage.pointee.baseFlags = newValue }
    }
    var nextTextureTask: RBRenderTask? {
        get { storage.pointee.nextTextureTask }
        set { storage.pointee.nextTextureTask = newValue }
    }

    init(heap: RBHeap.Storage, size: SIMD2<Int32>, format: PixelFormat = .rgba8Unorm,
         colorSpace: RBColorSpace = .sRGB, mipLevels: UInt32 = 1) {
        precondition(mipLevels > 0)
        self.heap = heap
        storage = heap.emplace(Storage(size: size, format: format,
                                       colorSpace: colorSpace, mipLevels: mipLevels))
        ownsStorage = true
    }

    // A concrete task embeds this base in its own arena payload and finishes
    // its fields after draining the base's child chain.
    init(heap: RBHeap.Storage, storage: UnsafeMutablePointer<Storage>) {
        self.heap = heap
        self.storage = storage
        ownsStorage = false
    }

    func addChild(_ node: ChildNode, flags: ChildFlag = []) {
        guard let task = node.task else {
            preconditionFailure("A new dependency node requires its task.")
        }
        if !flags.contains(.preserveParent) { task.parent = self }
        node.next = children
        node.flags = flags.intersection(.tagged)
        children = node
        task.level &+= 1
    }

    func moveChildren(from source: RBRenderTask) {
        precondition(source !== self)
        while let node = source.children {
            guard let task = node.task else {
                preconditionFailure("A moved dependency node requires its task.")
            }
            source.children = node.next
            if task.parent === source { task.parent = self }
            node.next = children
            children = node
        }
    }

    func setContinuation(_ preceding: RBRenderTask) {
        baseFlags |= 1
        preceding.continuation = self
        if let texture {
            preceding.texture = texture
            preceding.origin = origin
        }
        level &+= 1
    }

    func assign(to texture: RBRenderTaskTexture, origin: SIMD2<Int32>) {
        var task: RBRenderTask? = self
        while let current = task {
            current.texture = texture
            current.origin = origin
            task = current.continuation
        }
    }

    // The dependency counter becomes the task's level before placement.
    // A child's last incoming edge inserts it at the next level's head.
    static func schedule(_ roots: [RBRenderTask], maximum: SIMD2<Int32>,
                         state: RBDisplayList.RenderState) {
        var head: RBRenderTask?
        for task in roots {
            task.nextTextureTask = head
            head = task
        }
        var levels: [RBRenderTask] = []
        while let first = head {
            var ready: RBRenderTask?
            var task: RBRenderTask? = first
            func release(_ child: RBRenderTask) {
                precondition(child.level > 0)
                child.level &-= 1
                if child.level == 0 {
                    child.nextTextureTask = ready
                    ready = child
                }
            }
            while let current = task {
                current.level = UInt32(levels.count)
                var child = current.children
                while let node = child {
                    if let task = node.task { release(task) }
                    child = node.next
                }
                if let continuation = current.continuation { release(continuation) }
                task = current.nextTextureTask
            }
            levels.append(first)
            head = ready
        }
        for first in levels {
            let packer = RBBinPacker(maximum: maximum)
            var task: RBRenderTask? = first
            while let current = task {
                let next = current.nextTextureTask
                if let texture = current.texture {
                    current.nextTextureTask = texture.tasks
                    texture.tasks = current
                } else {
                    let mask = (UInt32(1) << (min(current.mipLevels, 7) - 1)) - 1
                    packer.add(size: current.size, alignmentMask: mask,
                               payload: current, key: current.packingKey)
                }
                task = next
            }
            packer.pack()
            withExtendedLifetime(packer) {
                var bin = packer.bins
                while let current = bin {
                    guard let first = current.items,
                          let task = first.payload as? RBRenderTask else {
                        preconditionFailure("A task bin requires its typed payload.")
                    }
                    var mipLevels: UInt32 = 1
                    var packed: RBBinPacker.PackedItem? = first
                    while let item = packed {
                        mipLevels = max(mipLevels, (item.payload as! RBRenderTask).mipLevels)
                        packed = item.next
                    }
                    let texture = task.makeTexture(size: current.size, mipLevels: mipLevels, state: state)
                    packed = first
                    while let item = packed {
                        let task = item.payload as! RBRenderTask
                        task.assign(to: texture, origin: item.origin)
                        task.nextTextureTask = texture.tasks
                        texture.tasks = task
                        packed = item.next
                    }
                    bin = current.next
                }
            }
        }
    }

    private var packingKey: UInt64 {
        // These portable format identifiers only partition incompatible bins.
        // Their numeric values never select a backend pixel format.
        let identifier: UInt64
        switch format {
        case .r16Float: identifier = 1
        case .rgba8Unorm: identifier = 2
        case .bgra8Unorm: identifier = 3
        case .rgba16Float: identifier = 4
        case .bgra8Unorm_srgb: identifier = 5
        default: preconditionFailure("The task format requires an explicit packing identifier.")
        }
        return identifier ^ (UInt64(colorSpace.rawValue) << 16) ^ (mipLevels > 1 ? 0x1000000 : 0)
    }

    func makeTexture(size: SIMD2<Int32>, mipLevels: UInt32,
                     state: RBDisplayList.RenderState) -> RBRenderTaskTexture {
        preconditionFailure("A render task requires its concrete texture owner.")
    }

    func render(in pass: RBRenderPass, state: RBDisplayList.RenderState) -> Bool {
        preconditionFailure("A render task requires its concrete executor.")
    }

    func postprocess(in pass: RBRenderPass, group: RBFilter.RenderGroup,
                     state: RBDisplayList.RenderState) -> Bool {
        preconditionFailure("A render task requires its concrete postprocessor.")
    }

    func removeAllChildren() {
        while let child = children {
            children = child.next
            child.next = nil
        }
    }

    deinit {
        if ownsStorage {
            removeAllChildren()
            storage.deinitialize(count: 1)
        }
    }
}
