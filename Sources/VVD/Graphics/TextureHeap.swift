//
//  File: TextureHeap.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

/// Whether a heap's contents must be preserved or may be discarded.
public typealias TextureHeapPurgeableState = TexturePurgeableState

/// Device-local backing shared by independently owned textures.
/// Textures and their views keep the heap alive. Allocation may fail because
/// of incompatible requirements, fragmentation or native resource limits.
public protocol TextureHeap: AnyObject, Sendable {
    var device: GraphicsDevice { get }
    /// Actual capacity in bytes, which may exceed the requested size.
    var size: Int { get }
    var usedSize: Int { get }

    /// Returns the previous state, or the current state for `keepCurrent`.
    /// A volatile heap may become empty immediately. Restore nonvolatile state
    /// before allocating or accessing its textures, then query the state to
    /// check whether restoration succeeded. After an empty state, replace all
    /// previously allocated textures before any further GPU access. Restoring
    /// the heap does not restore its old texture handles or discarded contents.
    ///
    /// The caller must synchronize transitions with allocation and all CPU/GPU
    /// uses of the heap's resources. Discarding contents does not end retained
    /// image, view or command ownership of their backing storage.
    @discardableResult
    func setPurgeableState(_ state: TextureHeapPurgeableState) -> TextureHeapPurgeableState

    /// Uses the original descriptor in a requirement result from this device.
    /// Requires a nonvolatile heap. Live textures retain their backing ranges
    /// until their final use ends or they are explicitly made aliasable.
    func makeTexture(requirements: TextureHeapRequirements) -> Texture?
}
