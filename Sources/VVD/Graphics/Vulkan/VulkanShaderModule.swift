//
//  File: VulkanShaderModule.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#if ENABLE_VULKAN
import Foundation
import Vulkan

final class VulkanShaderModule: ShaderModule, @unchecked Sendable {
    let device: GraphicsDevice
    let module: VkShaderModule
    private let source: SPIRVModule
    let functionNames: [(name: String, stage: ShaderStage)]
    let functions: [SPIRVModule.Function]
    let inputAttributes: [ShaderAttribute]
    let pushConstantLayouts: [ShaderPushConstantLayout]
    let resources: [ShaderResource]
    let descriptors: [ShaderDescriptor]
    let attachmentInputs: [ShaderAttachmentInput]

    init(device: VulkanGraphicsDevice, module: VkShaderModule, shader: SPIRVModule) {
        self.device = device
        self.module = module
        self.source = shader

        self.functions = shader.functions
        self.functionNames = shader.functions.map { ($0.name, $0.stage) }
        self.pushConstantLayouts = shader.pushConstantLayouts
        self.descriptors = shader.descriptors
        self.inputAttributes = shader.inputAttributes
        self.resources = shader.resources
        self.attachmentInputs = shader.attachmentInputs
    }

    deinit {
        let device = self.device as! VulkanGraphicsDevice
        vkDestroyShaderModule(device.device, module, device.allocationCallbacks)
    }

    func makeFunction(name: String, stage: ShaderStage) -> ShaderFunction? {
        makeFunction(name: name, stage: stage, constantValues: [])
    }

    func makeFunction(name: String, stage: ShaderStage,
                      constantValues: [ShaderFunctionConstantValue]) -> ShaderFunction? {
        guard let entry = functions.first(where: { $0.name == name && $0.stage == stage }),
              let size = entry.specializedThreadgroupSize(constantValues) else { return nil }
        if stage == .compute {
            let limits = (device as! VulkanGraphicsDevice).properties.limits
            guard size.x <= limits.maxComputeWorkGroupSize.0,
                  size.y <= limits.maxComputeWorkGroupSize.1,
                  size.z <= limits.maxComputeWorkGroupSize.2,
                  UInt64(size.x) * UInt64(size.y) * UInt64(size.z) <= limits.maxComputeWorkGroupInvocations else { return nil }
        }
        for value in constantValues {
            guard value.index >= 0, value.size > 0,
                  value.data.withUnsafeBytes({ $0.count >= value.size }) else { return nil }
        }
        guard let specialized = source.specializingLayout(constantValues),
              let function = specialized.functions.first(where: { $0.name == name && $0.stage == stage }) else {
            return nil
        }
        return VulkanShaderFunction(module: self, shader: specialized, entry: function, constantValues: constantValues)
    }
}
#endif //if ENABLE_VULKAN
