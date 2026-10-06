//
//  File: RBShaderLibrary.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation

final class RBShaderLibrary: @unchecked Sendable {
    let library: RBCustomShader.Library

    init(source: ShaderLibrary.Storage.Source) {
        library = RBCustomShader.Library(source: source)
    }

    deinit {
        library.release()
    }
}
