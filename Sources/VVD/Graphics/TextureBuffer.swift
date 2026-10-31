//
//  File: TextureBuffer.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

/// CPU-writable storage for a two-dimensional sampled image.
///
/// Initialize all bytes, including row padding, and call `flush()` before
/// consuming the image. GPU access is read-only: the buffer is not a storage,
/// vertex, index or copy-destination buffer, and its textures are only valid
/// for sampled shader bindings. Do not modify the contents during a consuming
/// render or compute pass. Order CPU writes and all GPU uses explicitly.
///
/// Textures retain their source buffer. A backend may prepare private sampling
/// storage for each recorded consumer. Bindings retain the captured buffer
/// storage; CPU writes ordered before that consumer remain visible. Different
/// consumers do not share a hidden GPU writer.
///
/// Purge and restoration follow `GPUBuffer`. After discarded contents are
/// restored, obtain `contents()` again, initialize and flush all bytes, and
/// record bindings and commands again. Existing texture objects preserve their
/// identity and shape and may be rebound after restoration.
public protocol TextureBuffer: GPUBuffer {
    var pixelFormat: PixelFormat { get }
    var width: Int { get }
    var height: Int { get }
    var bytesPerRow: Int { get }

    /// Creates a read-only sampled texture, or nil when it cannot be created.
    /// The buffer must have nonvolatile storage. The texture has one mip,
    /// one array layer and one sample. It cannot be an attachment, storage
    /// texture or copy-command operand.
    func makeTexture() -> Texture?
}

extension TextureBuffer {
    static func layout(pixelFormat: PixelFormat, width: Int, height: Int,
                       alignment: Int) -> (row: Int, length: Int)? {
        guard width > 0, height > 0, UInt32(exactly: width) != nil,
              UInt32(exactly: height) != nil, alignment > 0,
              [.r8Unorm, .rg8Unorm, .r16Unorm, .bgra8Unorm,
               .bgra8Unorm_srgb, .rgba8Unorm, .rgba16Float].contains(pixelFormat) else { return nil }
        let (packed, packedOverflow) = width.multipliedReportingOverflow(by: pixelFormat.bytesPerPixel)
        let (rounded, rowOverflow) = packed.addingReportingOverflow(alignment - 1)
        guard !packedOverflow, !rowOverflow else { return nil }
        let row = rounded / alignment * alignment
        let (length, lengthOverflow) = row.multipliedReportingOverflow(by: height)
        guard !lengthOverflow, length > 0 else { return nil }
        return (row, length)
    }
}
