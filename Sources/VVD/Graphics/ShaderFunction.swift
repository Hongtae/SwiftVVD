//
//  File: ShaderFunction.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

public struct ShaderFunctionConstant: Sendable {
    public var name: String
    public var type: ShaderDataType
    public var index: Int
    public var required: Bool

    public init(name: String,
                type: ShaderDataType,
                index: Int,
                required: Bool) {
        self.name = name
        self.type = type
        self.index = index
        self.required = required
    }
}

public protocol ShaderFunction: Sendable {
    /// Active input attributes for this function.
    var stageInputAttributes: [ShaderAttribute] { get }
    /// Color attachment slots read by this function.
    var colorAttachmentInputIndices: [Int] { get }
    var functionConstants: [String: ShaderFunctionConstant] { get }
    var functionName: String { get }
    var stage: ShaderStage { get }

    var device: GraphicsDevice { get }
}
