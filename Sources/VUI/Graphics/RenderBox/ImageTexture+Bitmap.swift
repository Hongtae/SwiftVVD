//
//  File: ImageTexture+Bitmap.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

extension ImageTexture {
    convenience init?(bitmap: VVD.Image, encodedData: Data) {
        guard let info = bitmap.colorInformation else { return nil }
        guard info.iccProfile == nil else { return nil }
        guard info.model != .monochrome || info.chromaticities == nil else { return nil }
        let formats: [ImagePixelFormat] = info.model == .monochrome
            ? [.r8,.rg8,.r16,.rg16] : [.rgb8,.rgba8,.rgb16,.rgba16]
        guard formats.contains(bitmap.pixelFormat) else { return nil }
        let color: RBColorSpace
        if info.sRGBRenderingIntent != nil || info.gamma == nil {
            color = .sRGB
        } else if let gamma = info.gamma, gamma.isFinite, gamma > 0 {
            // Metadata stores the divided fixed-point declaration. Restore its
            // integer units before evaluating and narrowing the reciprocal.
            let declaration = (gamma * 100000).rounded()
            let fileGamma = declaration * 0.00001
            if info.model == .rgb, let c = info.chromaticities {
                // Chromaticity declarations take the calibrated path before
                // testing gamma alone. Narrow each input before matching.
                let coordinates = [c.white.x, c.white.y, c.red.x, c.red.y,
                                   c.green.x, c.green.y, c.blue.x, c.blue.y]
                let primaries = [0.3127, 0.329, 0.64, 0.33, 0.3, 0.6, 0.15, 0.06]
                guard zip(coordinates, primaries).allSatisfy({ value, nominal in
                    value.isFinite && value > 0 &&
                        abs(Double(Float((value * 100000).rounded() * 0.00001)) - nominal) < 0.0005
                }) else { return nil }
            }
            if info.model == .rgb && info.chromaticities == nil && abs(fileGamma - 2.2) < 0.00003 {
                color = .sRGB
            } else {
                let exponent = Double(Float(1 / fileGamma))
                if abs(exponent - 2.2) < 0.0005 {
                    color = .sRGB
                } else if abs(exponent - 1) < 0.0005 {
                    color = .linearSRGB
                } else {
                    return nil
                }
            }
        } else {
            return nil
        }
        // Parsed declarations alone do not cover every PNG color specification.
        // Keep unsupported color/HDR chunks out of this source receiver.
        let bytes = encodedData
        var offset = 8
        while offset + 12 <= bytes.count {
            let count = bytes.withUnsafeBytes { Int(UInt32(bigEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self))) }
            guard count <= bytes.count - offset - 12 else { return nil }
            let name = String(decoding: bytes[(offset+4)..<(offset+8)], as: UTF8.self)
            if ["cICP", "mDCv", "cLLi", "iCCP"].contains(name) { return nil }
            offset += count + 12
        }
        let component: UInt8 = [.r8, .rg8, .rgb8, .rgba8].contains(bitmap.pixelFormat) ? 1 : 2
        self.init(bitmap: bitmap, colorSpace: color,
                  metadataSource: .bitmap(component: component, headroom: SIMD2(1, 0)))
    }
}
