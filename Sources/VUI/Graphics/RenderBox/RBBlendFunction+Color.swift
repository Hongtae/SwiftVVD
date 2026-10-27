//
//  File: RBBlendFunction+Color.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import VVD

extension RBBlendFunction {
    // Portable pipeline factors for a normalized-color receiver.
    // A nil result requires destination reading followed by a coverage mix.
    func colorBlendState(partialCoverage: Bool) -> BlendState? {
        let code = function == 43 ? 11 : function
        guard code <= 24 else { return nil }
        if partialCoverage && (UInt32(0x1c29b) & (1 << code)) != 0 { return nil }
        let source: BlendFactor
        let destination: BlendFactor
        switch code {
        case 0: return .opaque
        case 1: (source, destination) = (.zero, .zero)
        case 2: (source, destination) = (.one, .oneMinusSourceAlpha)
        case 3: (source, destination) = (.destinationAlpha, .zero)
        case 4: (source, destination) = (.oneMinusDestinationAlpha, .zero)
        case 5: (source, destination) = (.destinationAlpha, .oneMinusSourceAlpha)
        case 6: (source, destination) = (.oneMinusDestinationAlpha, .one)
        case 7: (source, destination) = (.zero, .sourceAlpha)
        case 8: (source, destination) = (.zero, .oneMinusSourceAlpha)
        case 9: (source, destination) = (.oneMinusDestinationAlpha, .sourceAlpha)
        case 10: (source, destination) = (.oneMinusDestinationAlpha, .oneMinusSourceAlpha)
        case 11: (source, destination) = (.one, .one)
        case 12:
            return BlendState(sourceRGBBlendFactor: .one, sourceAlphaBlendFactor: .one,
                              destinationRGBBlendFactor: .oneMinusSourceColor,
                              destinationAlphaBlendFactor: .oneMinusSourceAlpha)
        case 14:
            return BlendState(sourceRGBBlendFactor: .oneMinusDestinationColor, sourceAlphaBlendFactor: .one,
                              destinationRGBBlendFactor: .oneMinusSourceColor,
                              destinationAlphaBlendFactor: .oneMinusSourceAlpha)
        default: return nil
        }
        return BlendState(sourceBlendFactor: source, destinationBlendFactor: destination, blendOperation: .add)
    }
}
