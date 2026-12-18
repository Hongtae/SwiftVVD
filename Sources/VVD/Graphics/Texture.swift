//
//  File: Texture.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Synchronization

public enum TextureType: Sendable {
    case unknown
    case type1D
    case type2D
    case type3D
    case typeCube
}

public struct TextureUsage: OptionSet, Sendable {
    public let rawValue: UInt
    public init(rawValue: UInt) { self.rawValue = rawValue }

    public static let unknown: TextureUsage = []
    public static let copySource        = TextureUsage(rawValue: 1)
    public static let copyDestination   = TextureUsage(rawValue: 1<<1)
    public static let sampled           = TextureUsage(rawValue: 1<<2)
    public static let storage           = TextureUsage(rawValue: 1<<3)
    public static let shaderRead        = TextureUsage(rawValue: 1<<4)
    public static let shaderWrite       = TextureUsage(rawValue: 1<<5)
    public static let renderTarget      = TextureUsage(rawValue: 1<<6)
    public static let pixelFormatView   = TextureUsage(rawValue: 1<<7)
}

/// Whether texture storage must be preserved or may be discarded.
public enum TexturePurgeableState: Equatable, Sendable {
    case keepCurrent
    case nonVolatile
    case volatile
    case empty
}

/// A process-local identity for a texture or view. Allocate one per object
/// and keep it across content changes, even when its storage is restored.
public struct TextureID: Equatable, Sendable {
    private static let counter = Atomic<UInt64>(0)
    private let value: UInt64

    /// Creates a fresh identity. Copying an existing ID preserves its identity.
    public init() {
        value = Self.counter.wrappingAdd(1, ordering: .relaxed).oldValue
    }
}

/// An opaque snapshot of a texture's identity and published contents.
/// Compare snapshots for equality. They retain no GPU resources.
public struct TextureRevision: Equatable, Sendable {
    /// Identifies the texture or view independently of content changes.
    /// Views that share storage still have distinct identities.
    public let textureID: TextureID
    private let generation: UInt64

    private init(textureID: TextureID, generation: UInt64) {
        self.textureID = textureID
        self.generation = generation
    }

    /// Creates the initial revision for this identity.
    public init(textureID: TextureID) {
        self.init(textureID: textureID, generation: 0)
    }

    /// Copies the source's current generation under a view's own identity.
    /// Read the source revision again each time the view's revision is queried.
    public init(textureID: TextureID, sharingGenerationOf source: Self) {
        self.init(textureID: textureID, generation: source.generation)
    }

    /// Returns the successor of this snapshot without publishing a change.
    /// Concurrent publishers must synchronize the entire read-modify-write.
    public func nextRevision() -> Self {
        Self(textureID: textureID, generation: generation &+ 1)
    }
}

public protocol Texture: AnyObject, Sendable {
    typealias Revision = TextureRevision

    /// A stable snapshot until a content change is published. Distinct views
    /// have distinct identities, even when they share the same storage.
    var revision: Revision { get }

    /// Publishes one content change to this texture and all views of its storage.
    /// Call once per result, including after reinitializing discarded contents.
    /// GPU writes and buffer flushes do not advance the revision automatically.
    /// The caller must order writes and subsequent reads separately. This call
    /// neither synchronizes GPU work nor requests a redraw.
    func markContentChanged()

    var width: Int { get }
    var height: Int { get }
    var depth: Int { get }
    var mipmapCount: Int { get }
    var arrayLength: Int { get }
    var sampleCount: Int { get }

    var type: TextureType { get }
    var pixelFormat: PixelFormat { get }

    var isTransient: Bool { get }

    /// Backend-reported bytes occupied by this texture's storage. Views and
    /// aliases can report shared backing, so these values are not additive.
    /// Memoryless or externally owned storage may report zero.
    var allocatedSize: Int { get }

    /// Returns the previous state, or the current state for `keepCurrent`.
    /// Applies to ordinary textures and their views as one storage resource.
    /// Heap, transient and externally owned textures remain controlled by their
    /// owners. A backend may retain nonvolatile storage despite a purge request;
    /// query the resulting state instead of assuming the request took effect.
    ///
    /// Synchronize transitions with all CPU/GPU uses. Volatile storage may be
    /// discarded immediately. Restore nonvolatile state and query for success
    /// before further use. After an empty state, initialize the contents and
    /// record bindings and commands again. Restoration preserves texture/view
    /// identity and shape, but not discarded data or previous native handles.
    /// Retained commands can delay physical memory reclamation.
    @discardableResult
    func setPurgeableState(_ state: TexturePurgeableState) -> TexturePurgeableState

    /// Whether future heap allocations may reuse this texture's backing range.
    var isAliasable: Bool { get }

    /// Irreversibly makes a heap allocation available for reuse. Views share
    /// their base texture's aliasing state. Ordinary textures are unaffected.
    /// The texture and its heap remain alive; this operation does not wait for
    /// GPU completion. Order all uses of the old allocation before uses of its
    /// replacement, within an encoder sequence or one queue's submission order.
    /// Between queues, establish that order with GPU events or semaphores.
    /// Overlapping aliases must not be used simultaneously in one render or
    /// compute pass. Initialize replacement contents before reading them.
    func makeAliasable()

    var device: GraphicsDevice { get }

    func makeTextureView(pixelFormat: PixelFormat) -> Texture?

    /// Creates a live, read-only view for sampled shader bindings. The source
    /// must support sampling. Order source writes before the consuming pass;
    /// do not write the source during that render or compute pass. The result
    /// must not be used for storage, attachments or copy commands.
    /// Materialized views require a compute-capable consuming command queue.
    ///
    /// A backend may materialize a sampling representation at each recorded
    /// consumer. Recorded bindings retain their captured source storage, while
    /// source writes ordered before the pass remain visible. Purge/restore and
    /// aliasing retain the source texture's synchronization requirements.
    func makeSampledTextureView(pixelFormat: PixelFormat) -> Texture?

    /// Creates a live sampled view with component selection relative to this
    /// view's logical channels. Identity preserves its current mapping; nested
    /// selections compose in order. The view retains its source and shares
    /// its purgeability, restoration and recorded-storage lifetime contract.
    /// Restore nonvolatile source storage before creating the view.
    /// Use the result only for sampled shader bindings, with the same write
    /// ordering requirements as the pixel-format-only sampled view.
    /// Returns nil for unsupported formats, mappings or source capabilities.
    func makeSampledTextureView(pixelFormat: PixelFormat, swizzle: TextureSwizzle) -> Texture?
}

extension Texture {
    public func makeSampledTextureView(pixelFormat: PixelFormat) -> Texture? {
        makeTextureView(pixelFormat: pixelFormat)
    }

    public func makeSampledTextureView(pixelFormat: PixelFormat, swizzle: TextureSwizzle) -> Texture? {
        guard swizzle == .identity else { return nil }
        return makeSampledTextureView(pixelFormat: pixelFormat)
    }

    public var dimensions: (Int, Int, Int) { (self.width, self.height, self.depth) }
    public var isAliasable: Bool { false }
    public func makeAliasable() {}
    @discardableResult
    public func setPurgeableState(_ state: TexturePurgeableState) -> TexturePurgeableState {
        .nonVolatile
    }
}

public struct TextureDescriptor: Sendable {
    public var textureType: TextureType
    public var pixelFormat: PixelFormat

    public var width: Int
    public var height: Int
    public var depth: Int
    public var mipmapLevels: Int
    public var sampleCount: Int
    public var arrayLength: Int
    public var usage: TextureUsage

    public init(textureType: TextureType,
                pixelFormat: PixelFormat,
                width: Int,
                height: Int,
                depth: Int = 1,
                mipmapLevels: Int = 1,
                sampleCount: Int = 1,
                arrayLength: Int = 1,
                usage: TextureUsage) {
        self.textureType = textureType
        self.pixelFormat = pixelFormat
        self.width = width
        self.height = height
        self.depth = depth
        self.mipmapLevels = mipmapLevels
        self.sampleCount = sampleCount
        self.arrayLength = arrayLength
        self.usage = usage
    }
}

extension TextureDescriptor {
    // Structural constraints shared by the supported texture backends. Device
    // format and sample capabilities are checked by each native descriptor path.
    var hasValidShape: Bool {
        guard width > 0, height > 0, depth > 0, arrayLength > 0,
              mipmapLevels > 0, sampleCount > 0, sampleCount <= 64,
              sampleCount.isPowerOfTwo,
              UInt32(exactly: width) != nil, UInt32(exactly: height) != nil,
              UInt32(exactly: depth) != nil, UInt32(exactly: arrayLength) != nil else {
            return false
        }
        let dimension = max(width, max(height, depth))
        guard mipmapLevels <= Int.bitWidth - dimension.leadingZeroBitCount else { return false }
        switch textureType {
        case .type1D:
            return height == 1 && depth == 1 && sampleCount == 1
        case .type2D:
            return depth == 1 && (sampleCount == 1 || mipmapLevels == 1)
        case .type3D:
            return arrayLength == 1 && sampleCount == 1
        case .typeCube:
            return width == height && depth == 1 && sampleCount == 1 &&
                arrayLength <= Int(UInt32.max / 6)
        case .unknown:
            return false
        }
    }
}
