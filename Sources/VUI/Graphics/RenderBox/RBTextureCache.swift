//
//  File: RBTextureCache.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

final class RBTextureCache {
    struct Params: Equatable {
        static let discardOnPrune: UInt8 = 1 << 6

        var color: RBColorSpace
        var component: UInt8 = 1
        var level: UInt8 = 0
        var flags: UInt8 = 0
    }

    struct Entry {
        let owner: RBTexture.Owner
        var origin = SIMD2<Int32>.zero
        var params: Params
        var retained = false
    }

    private(set) weak var source: AnyObject?
    private weak var device: RBDevice.Device?
    private let colorSpace: RBColorSpace
    private let usesEncodedBitmapColor: Bool
    var sourceColorSpace: RBColorSpace { colorSpace }
    let size: SIMD2<Int32>
    private var entries = RBVector<1, Entry>()
    private var deferred = RBVector<1, RBTexture.Owner>()
    private var preparedRevision: Texture.Revision?

    var resource: RBTexture? {
        for index in 0..<entries.count where entries[index].retained {
            return entries[index].owner.resource
        }
        return nil
    }

    init(source: Texture, device: RBDevice.Device? = nil, colorSpace: RBColorSpace? = nil) {
        self.source = source
        self.device = device
        self.size = SIMD2(Int32(source.width), Int32(source.height))
        self.usesEncodedBitmapColor = false
        self.colorSpace = colorSpace ?? RBRenderParams.defaultColorSpace(for: source.pixelFormat)
    }

    init(source: ImageTexture, device: RBDevice.Device) {
        precondition(source.sourceKind == .bitmap)
        self.source = source
        self.device = device
        self.size = SIMD2(Int32(source.pixelSize.width), Int32(source.pixelSize.height))
        self.colorSpace = source.colorSpace
        if let bitmap = source.bitmapSource {
            switch bitmap.pixelFormat {
            case .rgb8, .rgba8: usesEncodedBitmapColor = bitmap.colorInformation?.alpha == .straight
            case .r8, .rg8: usesEncodedBitmapColor = bitmap.colorInformation?.model == .monochrome
            default: usesEncodedBitmapColor = false
            }
        } else {
            usesEncodedBitmapColor = false
        }
    }

    deinit {
        deferred.removeAll()
        entries.removeAll()
    }

    // The ready-backing receiver has no conversion request. Bitmap producers
    // and callers without preparation operands keep their existing source role.
    func prepare(_ texture: Texture) -> RBTexture {
        if let resource { return resource }
        return appendSource(texture, flags: 0)
    }

    private func appendSource(_ texture: Texture, flags: UInt8) -> RBTexture {
        let resource = RBTexture(texture: texture, colorSpace: colorSpace)
        resource.ownerContext = device
        let sourceFlags = (texture.mipmapCount > 1 ? 2 : 0) | (flags & Params.discardOnPrune)
        entries.append(Entry(owner: RBTexture.Owner(resource),
            params: Params(color: colorSpace, flags: sourceFlags),
            retained: true))
        return resource
    }

    func makeParams(_ image: RBFill.Image, workingColor: RBColorSpace,
                    receiving: RBAffineTransform?, conversion: UInt8) -> Params {
        // Alpha-only paint is the low Image flag and does not select a
        // Texture conversion. It remains a separate sampling operation.
        var result = Params(color: workingColor,
            flags: ((conversion & 1) << 3) | ((conversion & 2) << 4))
        guard let receiving, image.sourceCoordinateMode != 4,
              image.image.interpolation == .medium || image.image.interpolation == .high else { return result }
        let transform = image.transform
        let projection = RBAffineTransform(
            x: SIMD2(Double(Float(transform.a)), Double(Float(transform.b))),
            y: SIMD2(Double(Float(transform.c)), Double(Float(transform.d))),
            origin: SIMD2(Double(Float(transform.tx)), Double(Float(transform.ty))))
        let scale = (projection * receiving).scale2()
        let mean = (scale.x / Float(size.x) + scale.y / Float(size.y)) * 0.5
        guard !(mean > 0.5) else { return result }
        var exponent: Int32 = 0
        _ = frexpf(mean, &exponent)
        var remaining = size
        while exponent < 0 && remaining.x >= 17 && remaining.y >= 17 {
            remaining = SIMD2(remaining.x >> 1, remaining.y >> 1)
            result.level &+= 1
            exponent += 1
        }
        return result
    }

    // Ordinary bitmap paints can sample encoded texels in a linear working
    // space. Use the sampling space for both cache lookup and allocation.
    private func bitmapRequest(_ request: Params) -> Params {
        guard usesEncodedBitmapColor, request.flags & 8 == 0 else { return request }
        var result = request
        result.color = .sRGB
        return result
    }

    func findEntry(_ request: Params, on commands: CommandBuffer? = nil) -> Int? {
        for index in 0..<entries.count {
            let entry = entries[index]
            let value = entry.params
            let texture = entry.owner.resource
            guard value.level == request.level, (value.flags ^ request.flags) & 0x14 == 0,
                  request.flags & 2 == 0 || value.flags & 2 != 0 else { continue }
            if usesEncodedBitmapColor && texture.colorSpace != request.color { continue }
            if request.flags & 8 != 0 && value.component == 1 && request.component != 0 &&
                value.color != request.color { continue }
            if request.flags & 1 != 0 && (value.flags & 1 == 0 || texture.colorSpace != .linearSRGB) { continue }
            if request.flags & 32 != 0 &&
                (texture.texture.width != Int(size.x) || texture.texture.height != Int(size.y)) { continue }
            if let commands, !texture.canSample(on: commands) { continue }
            return index
        }
        return nil
    }

    private func removeEntry(at index: Int) -> Entry {
        entries.swapAt(index, entries.count - 1)
        return entries.removeLast()
    }

    private func useEntry(at index: Int, request: Params) -> RBTexture? {
        if request.flags & Params.discardOnPrune == 0 {
            entries[index].params.flags &= ~Params.discardOnPrune
        }
        let texture = entries[index].owner.resource
        if texture.isView {
            let parent = texture.parent as! RBTexture
            let resource = parent.parent is RBResourceHeap || parent.parent is RBBuffer ? parent.parent! : parent
            guard !resource.isVolatile else {
                _ = removeEntry(at: index)
                return nil
            }
            return texture
        }
        let resource = texture.parent ?? texture
        switch resource.setVolatile(false) {
        case 0: return texture
        case 1:
            deferred.append(removeEntry(at: index).owner)
        default:
            _ = removeEntry(at: index)
        }
        return nil
    }

    func takeAvailable(format: PixelFormat, size: SIMD2<Int32>,
                       mipLevels: Int, colorSpace: RBColorSpace?, usage: UInt8,
                       swizzle: UInt8, hasParent: Bool) -> RBTexture.Owner? {
        for index in 0..<deferred.count {
            let texture = deferred[index].resource
            guard texture.texture.width == Int(size.x), texture.texture.height == Int(size.y),
                  texture.texture.pixelFormat == format, texture.texture.mipmapCount == mipLevels,
                  texture.usage == usage, texture.swizzle == swizzle,
                  (texture.parent != nil && !texture.isView) == hasParent else { continue }
            texture.prepareForReuse(colorSpace: colorSpace)
            deferred.swapAt(index, deferred.count - 1)
            return deferred.removeLast()
        }
        return nil
    }

    private func refreshPreparedEntries(for texture: Texture, request: Params) {
        // Plain sampling needs no snapshot until the cache can contain a
        // rendered copy or reduced level.
        guard preparedRevision != nil || request.level != 0 || request.flags != 0 else { return }
        let revision = texture.revision
        guard revision != preparedRevision else { return }

        // The source and its sampled views still see the new bytes. Release
        // only the cache's ownership of copies. Earlier frames may still use them.
        for index in (0..<entries.count).reversed() {
            let entry = entries[index]
            if entry.retained { continue }
            if let parent = entry.owner.resource.parent as? RBTexture,
               parent.gpuTexture === texture { continue }
            _ = removeEntry(at: index)
        }
        preparedRevision = revision
    }

    func prepare(_ texture: Texture, request: Params, params: RBRenderParams) -> RBTexture? {
        refreshPreparedEntries(for: texture, request: request)
        var dependencyFailed = false
        if let selected = prepareFromCache(request, params: params, dependencyFailed: &dependencyFailed) {
            return selected.prepareForSampling(on: params.commandBuffer) ? selected : nil
        }
        guard !dependencyFailed else { return nil }
        _ = appendSource(texture, flags: request.flags)
        guard let selected = prepareFromCache(request, params: params, dependencyFailed: &dependencyFailed) else { return nil }
        return selected.prepareForSampling(on: params.commandBuffer) ? selected : nil
    }

    func prepare(_ request: Params, params: RBRenderParams) -> RBTexture? {
        let request = bitmapRequest(request)
        var dependencyFailed = false
        if let selected = prepareFromCache(request, params: params, dependencyFailed: &dependencyFailed) {
            return selected.prepareForSampling(on: params.commandBuffer) ? selected : nil
        }
        guard !dependencyFailed else { return nil }
        return prepareBitmap(request, frame: params.frame, commands: params.commandBuffer)
    }

    func prepareBitmap(in frame: RBRenderFrame, commands: CommandBuffer) -> RBTexture? {
        let request = bitmapRequest(Params(color: colorSpace))
        if let index = findEntry(request, on: commands), let selected = useEntry(at: index, request: request) {
            return selected.prepareForSampling(on: commands) ? selected : nil
        }
        return prepareBitmap(request, frame: frame, commands: commands)
    }

    private func prepareBitmap(_ request: Params, frame: RBRenderFrame,
                               commands: CommandBuffer) -> RBTexture? {
        guard let bitmap = (source as? ImageTexture)?.bitmapSource,
              let owner = makeBitmapTexture(bitmap, request: request, frame: frame, commands: commands),
              owner.resource.prepareForSampling(on: commands) else { return nil }
        entries.append(Entry(owner: owner, params: request))
        return owner.resource
    }

    private func prepareFromCache(_ request: Params, params: RBRenderParams,
                                  dependencyFailed: inout Bool) -> RBTexture? {
        if let index = findEntry(request, on: params.commandBuffer), let texture = useEntry(at: index, request: request) {
            return texture
        }
        var index = 0
        while index < entries.count {
            let entry = entries[index]
            guard entry.params.level == request.level,
                  (entry.params.flags ^ request.flags) & 16 == 0,
                  entry.owner.resource.canSample(on: params.commandBuffer) else {
                index += 1
                continue
            }
            var candidate = request
            candidate.flags &= 0xd7
            guard let source = useEntry(at: index, request: candidate) else { continue }
            // A failed portable dependency is not a cache miss. Keep the
            // prepared owner and stop rather than retrying this same entry.
            guard source.prepareForSampling(on: params.commandBuffer) else {
                dependencyFailed = true
                return nil
            }
            let color = entry.params.component == 1 && request.component != 0
                ? request.color : source.colorSpace
            let copyFlags = ((entry.params.flags >> 1) & 2) | ((request.flags >> 1) & 1)
            let available = takeAvailable(format: source.texture.pixelFormat,
                size: SIMD2(Int32(source.texture.width), Int32(source.texture.height)),
                mipLevels: 1, colorSpace: color, usage: 1, swizzle: 0, hasParent: false)
            if let copied = params.frame.copyTexture(source,
                bounds: RBBounds(origin: entry.origin, size: size), colorSpace: color,
                flags: copyFlags, reusable: available, params: params), copied.resource !== source {
                entries.append(Entry(owner: copied, params: request))
                return copied.resource
            }
            index += 1
        }
        guard request.flags & 0x3f == 0, request.level > 0 else { return nil }
        var candidate = request
        candidate.flags &= 0xdd
        while candidate.level > 0 {
            candidate.level -= 1
            if let index = findEntry(candidate, on: params.commandBuffer), let texture = useEntry(at: index, request: request) {
                guard texture.prepareForSampling(on: params.commandBuffer) else {
                    dependencyFailed = true
                    return nil
                }
                let origin = candidate.level == 0 ? entries[index].origin : .zero
                let bounds = RBBounds(origin: origin, size: candidate.level == 0 ? size :
                    SIMD2(Int32(texture.texture.width), Int32(texture.texture.height)))
                guard prepareFromBaseLevel(texture, level: candidate.level, bounds: bounds,
                    request: request, params: params), let selected = findEntry(request, on: params.commandBuffer) else { return nil }
                return useEntry(at: selected, request: request)
            }
        }
        return nil
    }

    private func prepareFromBaseLevel(_ base: RBTexture, level: UInt8, bounds: RBBounds,
                                      request: Params, params: RBRenderParams) -> Bool {
        guard bounds.origin == .zero,
              bounds.size == SIMD2(Int32(base.texture.width), Int32(base.texture.height)) else { return false }
        var source = base
        var level = level
        var prepared = request
        prepared.flags &= ~2
        if source.colorSpace != request.color { prepared.component = 0 }
        while level < request.level {
            let step = min(2, Int(request.level - level))
            level += UInt8(step)
            let size = SIMD2(max(self.size.x >> level, 1), max(self.size.y >> level, 1))
            let color = source.colorSpace
            let allocation: RBTexture.Owner
            if let available = takeAvailable(format: source.texture.pixelFormat, size: size,
                mipLevels: 1, colorSpace: color, usage: 1, swizzle: 0, hasParent: false) {
                allocation = available
            } else {
                guard let descriptor = RBTexture.makeTaskDescriptor(format: source.texture.pixelFormat,
                    size: size, mipLevels: 1),
                      let texture = params.commandBuffer.device.makeTexture(descriptor: descriptor) else { return false }
                let resource = RBTexture(texture: texture, colorSpace: color, usage: 1)
                resource.ownerContext = params.frame.device
                allocation = RBTexture.Owner(resource)
            }
            let output = allocation.resource
            let preparation = output.setPreparation(on: params.commandBuffer, source: source)
            let viewport = CGRect(x: 0, y: 0, width: Int(size.x), height: Int(size.y))
            guard let pass = RBRenderPass(frame: params.frame, commandBuffer: params.commandBuffer,
                backdrop: output.texture, viewport: viewport, deviceResources: params.deviceResources,
                uploadBufferArena: params.uploadBufferArena, initialState: .clear,
                allocatesOptionalAttachments: false, colorSpace: color,
                backdropResource: output, encodingStatus: preparation.encodingStatus) else {
                preparation.encodingStatus.failEncoding()
                return false
            }
            let sourceSize = SIMD2(Float(source.texture.width), Float(source.texture.height))
            let constants = (SIMD2<Float>(repeating: step == 1 ? 2 : 4),
                SIMD2<Float>.zero, SIMD2<Float>.zero, sourceSize, UInt32(step))
            let textureID = params.frame.textureID(source)
            let encoded = pass.imageBindings(source.texture, pixelCoordinates: true).map { bindings in
                pass.append(shader: .imageLevel,
                    vertices: pass.planeVertices(viewport, transform: pass.pixelToClip, color: SIMD4(repeating: 1)),
                    blend: .opaque, constants: withUnsafeBytes(of: constants) { Data($0) },
                    state: SIMD2(step == 1 ? 0x03c0001e : 0x03c2001e, 0),
                    bounds: viewport, scissor: nil, read: 0, write: 2, bindings: bindings,
                    depthState: .none, textures: [.init(identifier: textureID, state: 2)])
            } ?? false
            pass.finish()
            guard encoded else {
                preparation.encodingStatus.failEncoding()
                return false
            }
            prepared.level = level
            entries.append(Entry(owner: allocation, params: prepared))
            source = output
        }
        return true
    }

    func prune(completed: UInt32, recent: UInt32, expired: UInt32,
               volatile: UInt32? = nil, nextCollection: inout UInt32) -> Bool {
        var index = 0
        while index < entries.count {
            let entry = entries[index]
            let texture = entry.owner.resource
            if Int32(bitPattern: texture.frameID &- completed) > 0 {
                index += 1
                continue
            }
            if source == nil || entry.params.flags & Params.discardOnPrune != 0 ||
                texture.age <= expired || texture.hasFailedUpload {
                _ = removeEntry(at: index)
                continue
            }
            if texture.isView || texture.usage == 6 {
                if texture.age <= recent {
                    _ = removeEntry(at: index)
                    continue
                }
                nextCollection = min(nextCollection, texture.age &- recent)
            } else {
                let resource = texture.parent ?? texture
                if !resource.isVolatile {
                    let threshold = volatile ?? recent
                    if texture.age <= threshold { resource.makeVolatileIfUnrecorded() }
                    else { nextCollection = min(nextCollection, texture.age &- threshold) }
                }
            }
            index += 1
        }
        deferred.removeAll()
        return entries.count == 0
    }
}
