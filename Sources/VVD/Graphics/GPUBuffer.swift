//
//  File: GPUBuffer.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

public enum StorageMode: UInt, Sendable {
    case shared     // accessible to both the CPU and the GPU
    case `private`  // only accessible to the GPU
}

/// Whether buffer storage must be preserved or may be discarded.
public typealias BufferPurgeableState = TexturePurgeableState

public protocol GPUBuffer: AnyObject, Sendable {
    func contents() -> UnsafeMutableRawPointer?
    func flush()
    var length: Int { get }
    var device: GraphicsDevice { get }

    /// Returns the previous state, or the current state for `keepCurrent`.
    /// A backend may retain nonvolatile storage despite a purge request; query
    /// the resulting state instead of assuming the request took effect.
    ///
    /// Synchronize transitions with all CPU/GPU uses. Volatile storage may be
    /// discarded immediately. Restore nonvolatile state and query for success
    /// before further use. After an empty state, obtain `contents()` again,
    /// initialize the data and record bindings and commands again. Restoration
    /// preserves identity and length, but not discarded data, mapped pointers
    /// or native handles. Retained commands can delay physical reclamation.
    @discardableResult
    func setPurgeableState(_ state: BufferPurgeableState) -> BufferPurgeableState
}

extension GPUBuffer {
    @discardableResult
    public func setPurgeableState(_ state: BufferPurgeableState) -> BufferPurgeableState {
        .nonVolatile
    }
}
