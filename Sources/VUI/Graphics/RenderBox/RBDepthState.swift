//
//  File: RBDepthState.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

enum RBDepthState: UInt8 {
    case none = 0
    case read = 1
    case write = 2
}

// Stencil ownership is independent of the pass depth role.
enum RBStencilState: UInt8 {
    case none = 0
    case pathMark = 1
    case pathClear = 2
    case pathReset = 6
    case pathTest = 7
}
