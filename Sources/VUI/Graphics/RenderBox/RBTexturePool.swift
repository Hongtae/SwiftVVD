//
//  File: RBTexturePool.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

extension RBDevice.Device {
    func allocateSharedTextureView(_ source: RBTexture, format: PixelFormat,
                                   colorSpace: RBColorSpace) -> RBTexture.Owner? {
        dispatchPrecondition(condition: .onQueue(queue))
        if source.texture.pixelFormat == format { return RBTexture.Owner(source) }
        let formats: Set<PixelFormat> = [source.texture.pixelFormat, format]
        guard formats == [.bgra8Unorm, .bgra8Unorm_srgb] ||
              formats == [.rgba8Unorm, .rgba8Unorm_srgb] else { return nil }
        var node = sharedTextureViews.first
        while let entry = node {
            let view = entry.owner!.resource
            if view.texture.pixelFormat == format, view.colorSpace == colorSpace,
               view.viewSource === source.texture {
                return RBTexture.Owner(view)
            }
            node = entry.next
        }
        guard let texture = source.texture.makeTextureView(pixelFormat: format) else { return nil }
        let view = RBTexture(texture: texture, colorSpace: colorSpace, usage: source.usage,
                             viewSource: source)
        view.ownerContext = self
        let owner = RBTexture.Owner(view)
        sharedTextureViews.append(RBTexture.Owner(view))
        return owner
    }

    func pruneSharedTextureViews(now: UInt32, nextCollection: inout UInt32) {
        dispatchPrecondition(condition: .onQueue(queue))
        let retired = RBTexture.Pool(byteSize: { _ in 0 })
        let threshold = now &- 30
        var node = sharedTextureViews.first
        while let entry = node {
            let owner = RBTexture.Owner(entry.owner!.resource)
            node = entry.next
            if owner.resource.age <= threshold {
                retired.append(sharedTextureViews.remove(entry))
            } else {
                nextCollection = min(nextCollection, owner.resource.age &- threshold)
            }
        }
        retired.removeAll()
    }

    func allocateSharedTexture(format: PixelFormat, size: SIMD2<Int32>,
                               mipLevels: UInt32, colorSpace: RBColorSpace,
                               usage: UInt8, exactSize: Bool = false,
                               commandQueue: CommandQueue? = nil) -> RBTexture.Owner? {
        dispatchPrecondition(condition: .onQueue(queue))
        let isAttachment = (3...5).contains(usage)
        guard format != .invalid,
              usage == 1 || (isAttachment && exactSize && mipLevels == 1),
              let graphicsDevice, size.x > 0, size.y > 0 else { return nil }
        let upper = exactSize ? SIMD2(Int(size.x), Int(size.y))
            : SIMD2((Int(size.x) + 63) & ~63, (Int(size.y) + 63) & ~63)
        let queueIdentity = commandQueue.map { $0 as AnyObject }
        while true {
            var node = texturePool.first
            var selected: RBTexture.Pool.Node?
            while let entry = node {
                let resource = entry.owner!.resource
                let texture = resource.texture
                if (resource.reuseQueue == nil || resource.reuseQueue === queueIdentity),
                   resource.sharedUsage == usage, texture.pixelFormat == format,
                   texture.mipmapCount == Int(mipLevels),
                   texture.width >= Int(size.x), texture.width <= upper.x,
                   texture.height >= Int(size.y), texture.height <= upper.y {
                    selected = entry
                    break
                }
                node = entry.next
            }
            guard let selected else {
                let padded = exactSize ? SIMD2(Int(size.x), Int(size.y))
                    : SIMD2((Int(size.x) + 31) & ~31, (Int(size.y) + 31) & ~31)
                guard let width = Int32(exactly: padded.x), let height = Int32(exactly: padded.y) else { return nil }
                let texture: Texture?
                if isAttachment && transientAttachmentMemory {
                    texture = graphicsDevice.makeTransientRenderTarget(type: .type2D, pixelFormat: format,
                        width: Int(width), height: Int(height), depth: 1, sampleCount: 1)
                } else if isAttachment {
                    texture = graphicsDevice.makeTexture(descriptor: .init(textureType: .type2D,
                        pixelFormat: format, width: Int(width), height: Int(height), usage: .renderTarget))
                } else {
                    guard let descriptor = RBTexture.makeTaskDescriptor(format: format, size: SIMD2(width, height),
                                                                        mipLevels: mipLevels) else { return nil }
                    texture = graphicsDevice.makeTexture(descriptor: descriptor)
                }
                guard let texture else { return nil }
                let resource = RBTexture(texture: texture, colorSpace: colorSpace, sharedUsage: usage)
                resource.ownerContext = self
                resource.recyclingDevice = self
                resource.reuseQueue = queueIdentity
                return RBTexture.Owner(resource)
            }
            let owner = texturePool.remove(selected)
            if owner.resource.setVolatile(false) == 2 { continue }
            owner.resource.prepareForReuse(colorSpace: colorSpace)
            owner.resource.recyclingDevice = self
            owner.resource.reuseQueue = queueIdentity
            return owner
        }
    }

    func recycleTexture(_ texture: RBTexture) {
        dispatchPrecondition(condition: .onQueue(queue))
        precondition(texture.ownerCount == 0 && texture.recyclingDevice == nil && texture.sharedUsage != nil)
        texturePool.append(RBTexture.Owner(texture))
    }

    func pruneTextures(completed: UInt32, now: UInt32, nextCollection: inout UInt32) {
        dispatchPrecondition(condition: .onQueue(queue))
        while let node = texturePool.first {
            let texture = node.owner!.resource
            if Int32(bitPattern: texture.frameID &- completed) > 0 { break }
            let threshold = now &- (texture.allocatedSize == 0 || texturePool.bytes > 134_217_728 ? 30 : 600)
            if texture.age > threshold {
                nextCollection = min(nextCollection, texture.age &- threshold)
                break
            }
            _ = texturePool.remove(node)
        }
        let threshold = now &- 2
        var node = texturePool.first
        while let entry = node {
            let texture = entry.owner!.resource
            if Int32(bitPattern: texture.frameID &- completed) > 0 { break }
            if texture.age <= threshold { texture.makeVolatileIfUnrecorded() }
            else { nextCollection = min(nextCollection, texture.age &- threshold) }
            node = entry.next
        }
    }
}
