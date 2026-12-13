//
//  File: RenderColorInfo.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

// All commands in a frame sample the same range decision. The shared
// buffer is finalized by CPU recording before command-buffer submission,
// so later colors also select the precision of earlier filter commands.
final class RenderColorInfo {
    private(set) var hasExtendedColor = false
    private var buffer: GPUBuffer?

    func include(_ info: RBColorInfo) {
        guard info.flags & 2 != 0 else { return }
        includeExtendedRange()
    }

    func include(_ color: SIMD4<Float>, linear: Bool = false) {
        guard !hasExtendedColor else { return }
        // Range classification uses half-precision components in the
        // color function's output space. These limits include the small
        // excursion that still fits the normalized rendering path.
        func component(_ value: Float) -> Float16 {
            guard linear else { return Float16(value) }
            let magnitude = abs(value)
            let decoded = magnitude <= 0.04045 ? magnitude / 12.92 : pow((magnitude + 0.055) / 1.055, 2.4)
            return Float16(value < 0 ? -decoded : decoded)
        }
        let rgb = SIMD3(component(color.x), component(color.y), component(color.z))
        guard RBColorInfo.exceedsStandardRange(rgb, linear: linear) else { return }
        includeExtendedRange()
    }

    private func includeExtendedRange() {
        guard !hasExtendedColor else { return }
        hasExtendedColor = true
        if let buffer, let contents = buffer.contents() {
            contents.storeBytes(of: UInt32(1), as: UInt32.self)
            buffer.flush()
        }
    }

    func makeBuffer(device: GraphicsDevice) -> GPUBuffer? {
        if let buffer { return buffer }
        guard let buffer = device.makeBuffer(length: 256, storageMode: .shared, cpuCacheMode: .writeCombined),
              let contents = buffer.contents() else { return nil }
        contents.initializeMemory(as: UInt8.self, repeating: 0, count: 256)
        contents.storeBytes(of: UInt32(hasExtendedColor ? 1 : 0), as: UInt32.self)
        buffer.flush()
        self.buffer = buffer
        return buffer
    }
}
