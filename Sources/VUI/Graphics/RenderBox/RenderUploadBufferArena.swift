//
//  File: RenderUploadBufferArena.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

final class RenderUploadBufferArena {
    // Typed copying and portable flush stay here; Frame owns region allocation.
    static let allocationAlignment = 16

    unowned let frame: RBRenderFrame

    init(frame: RBRenderFrame) {
        self.frame = frame
    }

    func copy<T>(_ values: [T]) -> RBBufferRegion? {
        if values.isEmpty { return nil }
        return values.withUnsafeBytes { bytes in
            copy(bytes, alignment: MemoryLayout<T>.alignment)
        }
    }

    func copyTransport<T>(_ values: [T]) -> RBBufferRegion? {
        values.withUnsafeBytes { copyTransport($0, alignment: MemoryLayout<T>.alignment) }
    }

    func copyTransport(_ bytes: UnsafeRawBufferPointer, alignment: Int) -> RBBufferRegion? {
        copy(bytes, alignment: alignment, transport: true)
    }

    func copy(
        _ bytes: UnsafeRawBufferPointer,
        alignment requestedAlignment: Int
    ) -> RBBufferRegion? {
        copy(bytes, alignment: requestedAlignment, transport: false)
    }

    private func copy(_ bytes: UnsafeRawBufferPointer, alignment requestedAlignment: Int,
                      transport: Bool) -> RBBufferRegion? {
        guard bytes.count > 0, let source = bytes.baseAddress else {
            return nil
        }

        let alignment = max(Self.allocationAlignment, requestedAlignment)
        let allocation = transport
            ? frame.allocateTransportBufferRegion(length: bytes.count, alignment: alignment)
            : allocate(length: bytes.count, alignment: alignment)
        guard let region = allocation else { return nil }
        region.resource.contents.advanced(by: region.offset).copyMemory(from: source, byteCount: bytes.count)
        region.buffer.flush()
        return region
    }

    func allocate(length: Int, alignment: Int) -> RBBufferRegion? {
        frame.allocateBufferRegion(length: length, alignment: alignment)
    }
}
