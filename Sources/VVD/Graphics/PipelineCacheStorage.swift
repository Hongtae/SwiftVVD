//
//  File: PipelineCacheStorage.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation

/// Persists opaque pipeline cache snapshots for a selected backend and device.
///
/// The device retains the store. Calls are synchronous and can run on any
/// thread. A shared store must coordinate access across devices. Keep the
/// store independent of the device so it can receive the final snapshot.
public protocol PipelineCacheStorage: Sendable {
    /// Returns intact bytes from a previous save, or nil on a cache miss.
    /// The store owns integrity checks and application-specific invalidation.
    func load(api: GraphicsAPI, deviceID: String) throws -> Data?

    /// Accepts a snapshot at device teardown. The store can retain the data
    /// for later use. Its owner is responsible for flushing deferred writes.
    func save(_ data: Data, api: GraphicsAPI, deviceID: String) throws
}
