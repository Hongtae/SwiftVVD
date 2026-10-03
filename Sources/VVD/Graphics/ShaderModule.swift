//
//  File: ShaderModule.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation

public struct ShaderFunctionConstantValue {
    public var type: ShaderDataType
    public var data: ContiguousBytes
    public var index: Int
    public var size: Int

    public init(type: ShaderDataType,
                data: ContiguousBytes,
                index: Int,
                size: Int) {
        self.type = type
        self.data = data
        self.index = index
        self.size = size
    }
}

public protocol ShaderModule: Sendable {
    /// Selects an entry point by its original name and execution stage.
    func makeFunction(name: String, stage: ShaderStage) -> ShaderFunction?
    func makeFunction(name: String,
                      stage: ShaderStage,
                      constantValues: [ShaderFunctionConstantValue]) -> ShaderFunction?

    /// Entry identities; a name may occur more than once with different stages.
    var functionNames: [(name: String, stage: ShaderStage)] { get }
    var device: GraphicsDevice { get }
}
