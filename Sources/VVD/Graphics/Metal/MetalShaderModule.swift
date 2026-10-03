//
//  File: MetalShaderModule.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#if ENABLE_METAL
import Foundation
import Metal

struct MetalResourceBinding: Sendable {
    var set: Int
    var binding: Int

    var bufferIndex: Int
    var textureIndex: Int
    var samplerIndex: Int

    var type: ShaderResourceType
    var count: Int
}

struct MetalStageResourceBindingMap: Sendable {
    var resourceBindings: [MetalResourceBinding] // spir-v to msl bind mapping
    var inputAttributeIndexOffset: Int
    var pushConstantIndex: Int
    var pushConstantOffset: Int
    var pushConstantSize: Int
    var pushConstantBufferSize: Int     // buffer size in MSL (not spir-v)
}

extension ShaderResourceStructMember {
    var mtlAlignment: Int {
        let alignment = members.reduce(1) { result, member in
            max(result, member.mtlAlignment)
        }
        return max(alignment, self.dataType.mtlAlignment())
    }
}

final class MetalShaderModule: ShaderModule {
    private struct FunctionKey: Hashable, Sendable {
        let name: String
        let stage: ShaderStage
    }

    struct Entry: Sendable {
        let function: SPIRVModule.Function
        let library: MTLLibrary
        let cleansedName: String
        let bindings: MetalStageResourceBindingMap
        let colorAttachmentInputs: [Int]
    }

    let device: GraphicsDevice
    let functionNames: [(name: String, stage: ShaderStage)]
    private let source: SPIRVModule
    private let entries: [FunctionKey: Entry]

    init(device: MetalGraphicsDevice, source: SPIRVModule, entries: [Entry]) {
        self.device = device
        self.source = source
        self.functionNames = entries.map { ($0.function.name, $0.function.stage) }
        self.entries = Dictionary(uniqueKeysWithValues: entries.map {
            (FunctionKey(name: $0.function.name, stage: $0.function.stage), $0)
        })
    }

    func makeFunction(name: String, stage: ShaderStage) -> ShaderFunction? {
        makeFunction(name: name, stage: stage, constantValues: [])
    }

    func makeFunction(name: String, stage: ShaderStage,
                      constantValues: [ShaderFunctionConstantValue]) -> ShaderFunction? {
        guard var entry = entries[FunctionKey(name: name, stage: stage)],
              let size = entry.function.specializedThreadgroupSize(constantValues) else { return nil }
        if source.hasSpecializedArrayLengths, !constantValues.isEmpty {
            guard let specialized = source.specializingLayout(constantValues),
                  let function = specialized.functions.first(where: { $0.name == name && $0.stage == stage }),
                  let rebuilt = (device as! MetalGraphicsDevice).makeShaderEntry(from: specialized, entry: function) else {
                return nil
            }
            // Array-length constants become compile-time MSL macros. Their
            // overrides require matching library and resource binding layouts.
            entry = rebuilt
        }
        let workgroupSize = MTLSize(width: size.x, height: size.y, depth: size.z)
        if constantValues.isEmpty {
            guard let function = entry.library.makeFunction(name: entry.cleansedName) else { return nil }
            if function.functionConstantsDictionary.isEmpty {
                return MetalShaderFunction(module: self, entry: entry, function: function, workgroupSize: workgroupSize)
            }
            // Optional constants still require a specialized MTLFunction when
            // the caller selects their source defaults.
        }
        let constants = MTLFunctionConstantValues()
        for value in constantValues {
            let valid = value.data.withUnsafeBytes { bytes in
                guard value.index >= 0, value.type.size() > 0,
                      bytes.count >= value.size, value.size >= value.type.size() else { return false }
                constants.setConstantValue(bytes.baseAddress!, type: value.type.mtlDataType(), index: value.index)
                return true
            }
            guard valid else {
                Log.err("Invalid shader function constant: \(value.index)")
                return nil
            }
        }
        do {
            let function = try entry.library.makeFunction(name: entry.cleansedName, constantValues: constants)
            return MetalShaderFunction(module: self, entry: entry, function: function, workgroupSize: workgroupSize)
        } catch {
            Log.err("MTLLibrary.makeFunction failed: \(error.localizedDescription)")
            return nil
        }
    }
}
#endif //if ENABLE_METAL
