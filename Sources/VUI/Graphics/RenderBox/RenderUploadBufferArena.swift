//
//  File: RenderUploadBufferArena.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

final class RenderUploadBufferArena {
    // Contexts encoding into one command buffer share this arena. Slices are
    // monotonic so deferred backend encoders never observe overwritten data.
    private static let defaultCapacity = 256 * 1024
    private static let capacityAlignment = 4096
    static let allocationAlignment = 16

    unowned let frame: RBRenderFrame
    private unowned var current: RBBuffer?
    private var endOffset: Int = 0

    init(frame: RBRenderFrame) {
        self.frame = frame
    }

    func copy<T>(_ values: [T]) -> RBBufferRegion? {
        if values.isEmpty { return nil }
        return values.withUnsafeBytes { bytes in
            copy(bytes, alignment: MemoryLayout<T>.alignment)
        }
    }

    func copy(
        _ bytes: UnsafeRawBufferPointer,
        alignment requestedAlignment: Int
    ) -> RBBufferRegion? {
        guard bytes.count > 0, let source = bytes.baseAddress else {
            return nil
        }

        guard let region = allocate(length: bytes.count,
                                    alignment: max(Self.allocationAlignment, requestedAlignment)) else { return nil }
        region.resource.contents.advanced(by: region.offset).copyMemory(from: source, byteCount: bytes.count)
        region.buffer.flush()
        return region
    }

    func allocate(length: Int, alignment: Int) -> RBBufferRegion? {
        precondition(length > 0 && alignment.isPowerOfTwo)
        if let chunk = current {
            let offset = endOffset.alignedUp(
                toMultipleOf: alignment
            )
            if length <= chunk.length,
               offset <= chunk.length - length {
                endOffset = offset + length
                return RBBufferRegion(resource: chunk, offset: offset, size: length)
            }
        }

        let minimumCapacity = max(
            Self.defaultCapacity,
            length
        )
        let capacity = minimumCapacity.alignedUp(
            toMultipleOf: Self.capacityAlignment
        )
        guard let buffer = frame.device.graphicsDevice?.makeBuffer(
            length: capacity,
            storageMode: .shared,
            cpuCacheMode: .writeCombined
        ), let resource = RBBuffer(buffer: buffer) else {
            return nil
        }

        _ = frame.bufferID(resource)
        current = resource
        endOffset = length
        return RBBufferRegion(resource: resource, offset: 0, size: length)
    }
}
