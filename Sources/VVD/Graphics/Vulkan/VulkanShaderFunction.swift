//
//  File: VulkanShaderFunction.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#if ENABLE_VULKAN
import Foundation
import Vulkan

final class VulkanShaderFunction: ShaderFunction, @unchecked Sendable {
    let module: VulkanShaderModule
    var device: GraphicsDevice { self.module.device }
    let stage: ShaderStage
    let functionName: String
    let functionConstants: [String: ShaderFunctionConstant]
    let stageInputAttributes: [ShaderAttribute]
    let colorAttachmentInputIndices: [Int]
    let resources: [ShaderResource]
    let descriptors: [ShaderDescriptor]
    let pushConstantLayouts: [ShaderPushConstantLayout]
    let attachmentInputs: [ShaderAttachmentInput]

    let specializationInfo: VkSpecializationInfo
    private let specializationData: UnsafeMutableRawPointer?

    init(module: VulkanShaderModule, shader: SPIRVModule, entry: SPIRVModule.Function,
         constantValues: [ShaderFunctionConstantValue]) {
        self.module = module
        self.functionName = entry.name
        self.stage = entry.stage
        self.stageInputAttributes = entry.inputAttributes.map { shader.inputAttributes[$0] }
        self.attachmentInputs = entry.attachmentInputs.map { shader.attachmentInputs[$0] }
        self.colorAttachmentInputIndices = self.attachmentInputs.map(\.attachmentIndex)
        let activeResources = Set(entry.resources)
        self.resources = entry.declaredResources.map { index in
            var resource = shader.resources[index]
            resource.enabled = activeResources.contains(index)
            resource.stages = ShaderStageFlags(stage: entry.stage)
            return resource
        }
        self.descriptors = entry.declaredDescriptors.map { shader.descriptors[$0] }
        self.pushConstantLayouts = entry.pushConstantUsages.map { usage in
            var layout = shader.pushConstantLayouts[usage.layoutIndex]
            layout.offset = usage.offset
            layout.size = usage.size
            layout.stages = ShaderStageFlags(stage: entry.stage)
            return layout
        }
        var specializationData: UnsafeMutableRawPointer? = nil
        var specializationInfo = VkSpecializationInfo()
        self.functionConstants = [:]

        if constantValues.isEmpty == false {
            var size = 0
            for sp in constantValues {
                size += Int(sp.size)
            }

            if size > 0 {
                typealias MemLayout = MemoryLayout<VkSpecializationMapEntry>
                let mapEntrySizeInBytes = MemLayout.stride * constantValues.count
                specializationData = .allocate(
                    byteCount: mapEntrySizeInBytes + size,
                    alignment: MemLayout.alignment)
                let mapEntry = specializationData!.bindMemory(to: VkSpecializationMapEntry.self, capacity: constantValues.count)
                var data = specializationData!.advanced(by: mapEntrySizeInBytes)

                specializationInfo.mapEntryCount = UInt32(constantValues.count)
                specializationInfo.pMapEntries = UnsafePointer(mapEntry)
                specializationInfo.pData = UnsafeRawPointer(data)
                specializationInfo.dataSize = size

                var offset = 0
                for (i, sp) in constantValues.enumerated() {
                    mapEntry[i].constantID = UInt32(sp.index)
                    mapEntry[i].offset = UInt32(offset)
                    mapEntry[i].size = sp.size

                    sp.data.withUnsafeBytes {
                        data.copyMemory(from: $0.baseAddress!, byteCount: sp.size)
                    }
                    offset += sp.size
                    data = data.advanced(by: sp.size)
                }
            }
        }
        self.specializationData = specializationData
        self.specializationInfo = specializationInfo
    }

    deinit {
        self.specializationData?.deallocate()
    }
}
#endif //if ENABLE_VULKAN
