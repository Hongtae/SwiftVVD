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
        let lower: SIMD3<Float> = linear
            ? SIMD3(-0.050872802734375, -0.033111572265625, -0.0100250244140625)
            : SIMD3(-0.25, -0.199951171875, -0.0999755859375)
        let upper: SIMD3<Float> = linear
            ? SIMD3(1.0693359375, 1.1171875, 1.0458984375)
            : SIMD3(1.0302734375, 1.0498046875, 1.01953125)
        func component(_ value: Float) -> Float {
            guard linear else { return Float(Float16(value)) }
            let magnitude = abs(value)
            let decoded = magnitude <= 0.04045 ? magnitude / 12.92 : pow((magnitude + 0.055) / 1.055, 2.4)
            return Float(Float16(value < 0 ? -decoded : decoded))
        }
        let rgb = SIMD3(component(color.x), component(color.y), component(color.z))
        guard (0..<3).contains(where: { rgb[$0] < lower[$0] || rgb[$0] > upper[$0] }) else { return }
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
