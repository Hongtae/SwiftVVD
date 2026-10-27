//
//  File: RBColorTransferTables.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation

final class RBColorTransferTables: Sendable {
    static let shared = RBColorTransferTables()
    let values: [UInt16]
    let srgb8Transport: Data

    private init() {
        guard let url = Bundle.module.url(forResource: "color_transfer_half", withExtension: "bin",
                                          subdirectory: "Data"),
              let data = try? Data(contentsOf: url), data.count == 16384 else {
            preconditionFailure("Missing or invalid color transfer tables.")
        }
        values = data.withUnsafeBytes { bytes in
            (0..<8192).map { UInt16(littleEndian: bytes.loadUnaligned(fromByteOffset: $0 * 2, as: UInt16.self)) }
        }
        guard let transportURL = Bundle.module.url(forResource: "srgb8_transport", withExtension: "bin",
                                                    subdirectory: "Data"),
              let transport = try? Data(contentsOf: transportURL), transport.count == 4608 else {
            preconditionFailure("Missing or invalid sRGB storage transport tables.")
        }
        srgb8Transport = transport
    }

    func transfer(_ input: Float16, linear: Bool) -> Float16 {
        let bits = input.bitPattern
        let bin = Int((bits & 0x7fff) >> 3)
        return Float16(bitPattern: (values[(linear ? 4096 : 0) + bin] & 0x7fff) | (bits & 0x8000))
    }
}
