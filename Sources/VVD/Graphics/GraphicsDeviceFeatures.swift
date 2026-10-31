//
//  File: GraphicsDeviceFeatures.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

/// Optional features enabled on a graphics device.
public struct GraphicsDeviceFeatures: OptionSet, Sendable {
    public let rawValue: UInt
    public init(rawValue: UInt) { self.rawValue = rawValue }

    /// Shader arithmetic using 16-bit floating-point types.
    public static let float16Arithmetic = GraphicsDeviceFeatures(rawValue: 0x1)
    /// 16-bit floating-point types in shader stage inputs and outputs.
    /// This does not imply support for 16-bit arithmetic or buffer storage.
    public static let float16InputOutput = GraphicsDeviceFeatures(rawValue: 0x2)

    /// Specialized memory is available for unprotected attachments whose
    /// contents do not need to survive a render pass. Individual allocations
    /// may still fail or use regular device-local backing. This does not
    /// imply support for private texture heaps or guarantee zero backing size.
    public static let transientAttachmentMemory = GraphicsDeviceFeatures(rawValue: 0x4)

    /// Explicitly empty buffer and sampled/storage texture slots in binding sets.
    /// Does not include samplers or define shader access to an empty resource.
    public static let nullResourceBindings = GraphicsDeviceFeatures(rawValue: 0x8)

    /// Color attachment writes are visible to fragment attachment-input reads
    /// in primitive order within a render pass, including within one draw.
    /// Applies to supported attachment-input pipelines; does not define helper
    /// invocations, neighboring-pixel reads, or depth/stencil attachment access.
    public static let rasterOrderColorAttachmentAccess = GraphicsDeviceFeatures(rawValue: 0x10)

    /// Correctly rounded Float32 fused multiply-add through the guaranteed
    /// shader operation, with round-to-nearest-even available. Rounding and
    /// subnormal handling follow shader float controls. Legacy GLSL Fma is
    /// unchanged; this does not imply Float16 or Float64 fused arithmetic.
    public static let float32FusedMultiplyAdd = GraphicsDeviceFeatures(rawValue: 0x20)

    /// A fragment shader can read the current pixel of a single-sample color attachment.
    public static let colorAttachmentInput = GraphicsDeviceFeatures(rawValue: 0x40)
}
