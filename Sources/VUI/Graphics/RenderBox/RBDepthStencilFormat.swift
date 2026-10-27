//
//  File: RBDepthStencilFormat.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import VVD

enum RBDepthStencilFormat: UInt32 {
    case none = 0
    case stencil = 1
    case depth = 2
    case depthStencil = 3
}

func depthStencilPixelFormat(_ format: RBDepthStencilFormat) -> PixelFormat {
    switch format {
    case .none: .invalid
    case .stencil: .stencil8
    case .depth: .depth32Float
    case .depthStencil: .depth32Float_stencil8
    }
}
