//
//  File: MetalBuffer.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#if ENABLE_METAL
import Foundation
import Metal

class MetalBuffer: GPUBuffer, @unchecked Sendable {
    let device: GraphicsDevice
    var length: Int { buffer.length }

    let buffer: MTLBuffer

    init(device: MetalGraphicsDevice, buffer: MTLBuffer) {
        self.device = device
        self.buffer = buffer
    }

    func contents() -> UnsafeMutableRawPointer? {
        guard self.buffer.storageMode != .private else { return nil }
        return self.buffer.contents()
    }

    func flush() {}

    func setPurgeableState(_ state: BufferPurgeableState) -> BufferPurgeableState {
        let requested: MTLPurgeableState
        switch state {
        case .keepCurrent: requested = .keepCurrent
        case .nonVolatile: requested = .nonVolatile
        case .volatile: requested = .volatile
        case .empty: requested = .empty
        }
        switch buffer.setPurgeableState(requested) {
        case .nonVolatile: return .nonVolatile
        case .volatile: return .volatile
        case .empty: return .empty
        case .keepCurrent:
            preconditionFailure("A buffer state query must return a concrete state.")
        @unknown default:
            preconditionFailure("Unrecognized buffer purgeability state.")
        }
    }
}
#endif //if ENABLE_METAL
