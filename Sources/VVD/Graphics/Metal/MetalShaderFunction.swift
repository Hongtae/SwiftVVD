//
//  File: MetalShaderFunction.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#if ENABLE_METAL
import Foundation
import Metal

final class MetalShaderFunction: ShaderFunction {
    let stageInputAttributes: [ShaderAttribute]
    let colorAttachmentInputIndices: [Int]
    let bindings: MetalStageResourceBindingMap
    let workgroupSize: MTLSize
    let functionConstants: [String : ShaderFunctionConstant]
    let functionName: String
    let stage: ShaderStage

    var device: GraphicsDevice { self.module.device }

    let function: MTLFunction
    let module: MetalShaderModule
    private let library: MTLLibrary

    init(module: MetalShaderModule, entry: MetalShaderModule.Entry, function: MTLFunction, workgroupSize: MTLSize) {
        self.module = module
        self.library = entry.library
        self.function = function
        self.functionName = entry.function.name
        self.bindings = entry.bindings
        self.workgroupSize = workgroupSize
        self.colorAttachmentInputIndices = entry.colorAttachmentInputs

        self.functionConstants = function.functionConstantsDictionary.mapValues {
            ShaderFunctionConstant(name: $0.name,
                                   type: .from(mtlDataType: $0.type),
                                   index: $0.index,
                                   required: $0.required)
        }

        let stageInputAttrs: [AnyObject] = function.stageInputAttributes ?? []
        self.stageInputAttributes = stageInputAttrs.compactMap {
            if let attr = $0 as? MTLAttribute, attr.isActive {
                return ShaderAttribute(name: attr.name,
                                       location: attr.attributeIndex,
                                       type: .from(mtlDataType: attr.attributeType))
            }
            if let attr = $0 as? MTLVertexAttribute, attr.isActive {
                return ShaderAttribute(name: attr.name,
                                       location: attr.attributeIndex,
                                       type: .from(mtlDataType: attr.attributeType))
            }
            return nil
        }

        switch function.functionType {
        case .vertex:
            self.stage = .vertex
        case .fragment:
            self.stage = .fragment
        case .kernel:
            self.stage = .compute
        default:
            Log.err("Unknown shader type: \(function.functionType)")
            self.stage = .unknown
        }
    }
}
#endif //if ENABLE_METAL
