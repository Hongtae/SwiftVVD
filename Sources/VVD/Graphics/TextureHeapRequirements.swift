//
//  File: TextureHeapRequirements.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

/// Device-specific requirements for a private texture in a GPU heap.
///
/// The result retains its device and original descriptor. Size and alignment
/// describe backing requirements, not a guarantee that a heap allocation will
/// succeed. Backend compatibility information remains owned by the result.
public protocol TextureHeapRequirements: AnyObject, Sendable {
    var device: GraphicsDevice { get }
    var descriptor: TextureDescriptor { get }
    var size: Int { get }
    var alignment: Int { get }
    /// Whether the resource can use shared heap backing on this device.
    var supportsHeapAllocation: Bool { get }
}
