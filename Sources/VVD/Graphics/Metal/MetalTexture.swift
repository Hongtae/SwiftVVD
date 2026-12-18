//
//  File: MetalTexture.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#if ENABLE_METAL
import Foundation
import Metal
import Synchronization

final class MetalTexture: Texture, @unchecked Sendable {
    let device: GraphicsDevice
    let parent: MetalTexture?
    let heap: MetalTextureHeap?
    private let bufferParent: MetalTextureBuffer?

    private let textureID: TextureID
    private let contentRevision: Mutex<Revision>

    // Views keep their identity outside the lock. Only the original texture
    // or buffer needs to lock its current snapshot, even for nested views.
    var revision: Revision {
        if let source = parent?.revision ?? bufferParent?.revision {
            return Revision(textureID: textureID, sharingGenerationOf: source)
        }
        return contentRevision.withLock { $0 }
    }

    func markContentChanged() {
        if let parent {
            parent.markContentChanged()
        } else if let bufferParent {
            bufferParent.markContentChanged()
        } else {
            contentRevision.withLock { $0 = $0.nextRevision() }
        }
    }

    let texture: MTLTexture
    private let swizzle: TextureSwizzle
    private let allowsPurgeability: Bool

    private var componentSource: MTLTexture {
        parent?.componentSource ?? texture
    }

    var width: Int       { texture.width }
    var height: Int      { texture.height }
    var depth: Int       { texture.depth }
    var mipmapCount: Int { texture.mipmapLevelCount }
    var arrayLength: Int { texture.arrayLength }
    var sampleCount: Int { texture.sampleCount }

    var type: TextureType {
        switch texture.textureType {
        case .type1D, .type1DArray:
            return .type1D
        case .type2D, .type2DArray, .type2DMultisample, .type2DMultisampleArray:
            return .type2D
        case .type3D:
            return .type3D
        case .typeCube, .typeCubeArray:
            return .typeCube
        default:
            return .unknown
        }
    }

    var pixelFormat: PixelFormat {
        .from(mtlPixelFormat: texture.pixelFormat)
    }

    var isTransient: Bool {
        texture.storageMode == .memoryless
    }

    var allocatedSize: Int { texture.allocatedSize }

    func setPurgeableState(_ state: TexturePurgeableState) -> TexturePurgeableState {
        if let parent { return parent.setPurgeableState(state) }
        if let bufferParent { return bufferParent.setPurgeableState(state) }
        guard allowsPurgeability else { return .nonVolatile }
        let requested: MTLPurgeableState
        switch state {
        case .keepCurrent: requested = .keepCurrent
        case .nonVolatile: requested = .nonVolatile
        case .volatile: requested = .volatile
        case .empty: requested = .empty
        }
        switch texture.setPurgeableState(requested) {
        case .nonVolatile: return .nonVolatile
        case .volatile: return .volatile
        case .empty: return .empty
        case .keepCurrent:
            preconditionFailure("A texture state query must return a concrete state.")
        @unknown default:
            preconditionFailure("Unrecognized texture purgeability state.")
        }
    }

    var isAliasable: Bool { parent?.isAliasable ?? (heap != nil && texture.isAliasable()) }

    func makeAliasable() {
        if let parent {
            parent.makeAliasable()
        } else if heap != nil {
            texture.makeAliasable()
        }
    }

    func makeTextureView(pixelFormat: PixelFormat) -> Texture? {
        if swizzle != .identity {
            return makeSampledTextureView(pixelFormat: pixelFormat, swizzle: .identity)
        }
        if let texture = self.texture.makeTextureView(pixelFormat: pixelFormat.mtlPixelFormat()) {
            return MetalTexture(device: self.device as! MetalGraphicsDevice,
                                texture: texture,
                                parent: self)
        }
        return nil
    }

    func makeSampledTextureView(pixelFormat: PixelFormat, swizzle: TextureSwizzle) -> Texture? {
        guard pixelFormat != .invalid, pixelFormat.bytesPerPixel == self.pixelFormat.bytesPerPixel,
              setPurgeableState(.keepCurrent) == .nonVolatile else { return nil }
        if swizzle == .identity && self.swizzle == .identity {
            return makeTextureView(pixelFormat: pixelFormat)
        }
        guard pixelFormat.isColorFormat, self.pixelFormat.isColorFormat,
              !isTransient, texture.usage.contains(.shaderRead),
              texture.device.supportsFamily(.apple2) || texture.device.supportsFamily(.apple7) else { return nil }
        let slices = texture.arrayLength * (type == .typeCube ? 6 : 1)
        let combined = self.swizzle.appending(swizzle)
        let channels = MTLTextureSwizzleChannels(red: combined.red.mtlComponent,
            green: combined.green.mtlComponent, blue: combined.blue.mtlComponent,
            alpha: combined.alpha.mtlComponent)
        // Flatten against the storage view so intermediate native views cannot
        // replace or reapply a parent's component selection.
        guard let view = componentSource.makeTextureView(pixelFormat: pixelFormat.mtlPixelFormat(),
            textureType: texture.textureType, levels: 0..<texture.mipmapLevelCount,
            slices: 0..<slices, swizzle: channels) else { return nil }
        return MetalTexture(device: device as! MetalGraphicsDevice, texture: view,
                            parent: self, swizzle: combined)
    }

    init(device: MetalGraphicsDevice, texture: MTLTexture,
         parent: MetalTexture? = nil, heap: MetalTextureHeap? = nil,
         bufferParent: MetalTextureBuffer? = nil,
         allowsPurgeability: Bool = false, swizzle: TextureSwizzle = .identity) {
        let initial = Revision(textureID: TextureID())
        self.textureID = initial.textureID
        self.contentRevision = Mutex(initial)
        self.device = device
        self.texture = texture
        self.swizzle = swizzle
        self.parent = parent
        self.heap = heap
        self.bufferParent = bufferParent
        self.allowsPurgeability = allowsPurgeability
    }
}

private extension TextureSwizzle.Component {
    var mtlComponent: MTLTextureSwizzle {
        switch self {
        case .zero: .zero
        case .one: .one
        case .red: .red
        case .green: .green
        case .blue: .blue
        case .alpha: .alpha
        }
    }
}
#endif //if ENABLE_METAL
