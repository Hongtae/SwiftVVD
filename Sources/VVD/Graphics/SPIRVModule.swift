//
//  File: SPIRVModule.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
private import SPIRV_Cross

/// An immutable SPIR-V module with global declarations and entry-point metadata.
public struct SPIRVModule: Sendable, CustomStringConvertible {
    /// The active byte envelope of one block for a particular entry point.
    public struct PushConstantUsage: Sendable {
        /// An index into SPIRVModule.pushConstantLayouts, not a GPU binding number.
        public let layoutIndex: Int
        /// The referenced block's name; names need not be unique.
        public let name: String
        public let offset: Int
        /// The envelope may include unused bytes between active members.
        public let size: Int
    }

    public struct Function: Sendable {
        /// The entry point is identified by its name and stage together.
        public let name: String
        public let stage: ShaderStage

        // Active indices into the corresponding module declaration arrays.
        // These are array indices, not locations, bindings or SPIR-V IDs.
        public let inputAttributes: [Int]
        public let outputAttributes: [Int]
        public let resources: [Int]
        public let descriptors: [Int]
        public let attachmentInputs: [Int]

        // Declared resources, including inactive interface parameters. SPIR-V
        // 1.4+ restricts these to the entry interface; older modules do not
        // encode inactive non-I/O membership and use the module resource view.
        public let declaredResources: [Int]
        public let declaredDescriptors: [Int]

        public let pushConstantUsages: [PushConstantUsage]
        /// The default local size for a compute entry; (1, 1, 1) for other stages.
        /// Zero defaults require specialization before a function can be created.
        public let threadgroupSize: (x: Int, y: Int, z: Int)
        fileprivate let threadgroupSizeExpressions: SPIRVWorkgroupSize?

        func specializedThreadgroupSize(_ constants: [ShaderFunctionConstantValue]) -> (x: Int, y: Int, z: Int)? {
            let size: (x: Int, y: Int, z: Int)
            if !constants.isEmpty, let threadgroupSizeExpressions {
                guard let evaluated = threadgroupSizeExpressions.evaluate(constants: constants) else { return nil }
                size = evaluated
            } else {
                size = threadgroupSize
            }
            guard size.x > 0, size.y > 0, size.z > 0 else { return nil }
            return size
        }
    }

    /// SPIR-V words normalized to host byte order for backend module creation.
    public let spirvData: [UInt32]
    public let functions: [Function]

    // Module declarations include globals unused by any entry point. Distinct
    // declarations remain distinct even when names, locations or bindings match.
    // Function indices address arrays from the same compilation snapshot.
    public let inputAttributes: [ShaderAttribute]
    public let outputAttributes: [ShaderAttribute]
    /// Module declarations with usage aggregated across all entry points.
    /// `enabled` indicates any active use; `stages` unions those users' stages.
    /// Each Function's resource indices retain its individual active usage.
    public let resources: [ShaderResource]
    public let descriptors: [ShaderDescriptor]
    public let pushConstantLayouts: [ShaderPushConstantLayout]
    public let attachmentInputs: [ShaderAttachmentInput]

    public let name: String
    let hasSpecializedArrayLengths: Bool
    private let specializationConstants: [SPIRVSpecializationConstant]

    // Array lengths affect descriptor counts and physical buffer layouts.
    // Reflect a separate default-value snapshot for the requested overrides;
    // the GPU module and this value keep their original words and metadata.
    func specializingLayout(_ values: [ShaderFunctionConstantValue]) -> SPIRVModule? {
        guard hasSpecializedArrayLengths, !values.isEmpty else { return self }
        var words = spirvData
        for constant in specializationConstants {
            guard let value = values.last(where: { $0.index == constant.index }) else { continue }
            let valid = value.data.withUnsafeBytes { bytes in
                let start = constant.words.lowerBound
                if constant.type == .bool {
                    guard value.type == .bool, value.size == 1 || value.size == 4,
                          bytes.count >= value.size else { return false }
                    let truth = bytes.prefix(value.size).contains { $0 != 0 }
                    words[start] = UInt32((3 << 16) | (truth ? SpvOpSpecConstantTrue.rawValue : SpvOpSpecConstantFalse.rawValue))
                    return true
                }
                let size = constant.type.size()
                guard size > 0, value.type.size() == size,
                      value.size == size, bytes.count >= size else { return false }
                switch size {
                case 1: words[start + 3] = UInt32(bytes.loadUnaligned(as: UInt8.self))
                case 2: words[start + 3] = UInt32(bytes.loadUnaligned(as: UInt16.self))
                case 4: words[start + 3] = bytes.loadUnaligned(as: UInt32.self)
                case 8:
                    let bits = bytes.loadUnaligned(as: UInt64.self)
                    words[start + 3] = UInt32(truncatingIfNeeded: bits)
                    words[start + 4] = UInt32(truncatingIfNeeded: bits >> 32)
                default: return false
                }
                return true
            }
            guard valid else { return nil }
        }
        if words == spirvData { return self }
        return SPIRVModule(words: words, name: name, requirePositiveArrayLengths: true)
    }

    // Own the decoded module values after the temporary compiler is destroyed.
    // No SPIRV-Cross handle escapes reflection or is retained by Function.
    public init?(data: Data, name: String? = nil) {
        guard let module = data.withUnsafeBytes({ Self(data: $0, name: name) }) else { return nil }
        self = module
    }

    private init?(data: UnsafeRawBufferPointer, name: String? = nil) {
        guard data.count >= 20, data.count.isMultiple(of: 4) else { return nil }
        var words = stride(from: 0, to: data.count, by: 4).map {
            data.loadUnaligned(fromByteOffset: $0, as: UInt32.self)
        }
        if words[0] == SpvMagicNumber.byteSwapped {
            for index in words.indices {
                words[index] = words[index].byteSwapped
            }
        }
        self.init(words: words, name: name)
    }

    /// Creates a module from SPIR-V words in host byte order.
    public init?(words: [UInt32], name: String? = nil) {
        self.init(words: words, name: name, requirePositiveArrayLengths: false)
    }

    private init?(words: [UInt32], name: String?, requirePositiveArrayLengths: Bool) {
        guard words.count >= 5, words[0] == SpvMagicNumber else { return nil }
        var context: spvc_context?
        guard spvc_context_create(&context) == SPVC_SUCCESS else { return nil }
        defer { spvc_context_destroy(context) }

        func check(_ result: spvc_result) throws {
            if result != SPVC_SUCCESS { throw SPVCError.spvcResult(result) }
        }

        do {
            let moduleInfo = try SPIRVModuleInfo(words: words)
            let entries = moduleInfo.entries
            guard !entries.isEmpty else { return nil }
            func makeCompiler(_ input: [UInt32]) throws -> spvc_compiler {
                var ir: spvc_parsed_ir?
                try check(input.withUnsafeBufferPointer {
                    spvc_context_parse_spirv(context, $0.baseAddress, $0.count, &ir)
                })
                var compiler: spvc_compiler?
                try check(spvc_context_create_compiler(context, SPVC_BACKEND_NONE, ir,
                                                       SPVC_CAPTURE_MODE_TAKE_OWNERSHIP, &compiler))
                return compiler!
            }
            let compilerWords = moduleInfo.compilerWords(from: words)
            let compiler = try makeCompiler(compilerWords)
            if requirePositiveArrayLengths {
                // A specialization can invalidate an otherwise valid module.
                // Check final fixed-array lengths before layout queries or MSL
                // emission; runtime arrays have no OpTypeArray length operand.
                for id in moduleInfo.arrayLengths {
                    guard try evaluateSPIRVConstant(compiler, id: id) > 0 else { return nil }
                }
            }
            var specializationPointer: UnsafePointer<spvc_specialization_constant>?
            var specializationCount = 0
            try check(spvc_compiler_get_specialization_constants(compiler, &specializationPointer,
                                                                 &specializationCount))
            let specializationConstants = try UnsafeBufferPointer(
                start: specializationPointer, count: specializationCount).map { constant in
                guard let range = moduleInfo.scalarConstants[constant.id],
                      let handle = spvc_compiler_get_constant_handle(compiler, constant.id) else {
                    throw SPVCError.spvcResult(SPVC_ERROR_INVALID_SPIRV)
                }
                let type = spvc_compiler_get_type_handle(compiler, spvc_constant_get_type(handle))
                return SPIRVSpecializationConstant(index: Int(constant.constant_id),
                                                   type: dataTypeFromSPVC(type: type), words: range)
            }
            var seenFunctions: Set<UInt32> = []
            let entryCompilers = try entries.map { entry in
                // Reuse the common compiler for each function's first entry.
                // Further aliases need their own name and interface selection.
                if seenFunctions.insert(entry.id).inserted { return compiler }
                return try makeCompiler(moduleInfo.compilerWords(from: words, selecting: entry))
            }
            // WorkgroupSize is a module constant and takes precedence over both
            // execution modes. Its value may itself be a vector expression.
            let workgroupConstant = moduleInfo.constants.first { id in
                spvc_compiler_has_decoration(compiler, id, SpvDecorationBuiltIn) != SPVC_FALSE &&
                    spvc_compiler_get_decoration(compiler, id, SpvDecorationBuiltIn) == SpvBuiltInWorkgroupSize.rawValue
            }

            let resourceTypes = [SPVC_RESOURCE_TYPE_UNIFORM_BUFFER,
                                 SPVC_RESOURCE_TYPE_STORAGE_BUFFER,
                                 SPVC_RESOURCE_TYPE_STORAGE_IMAGE,
                                 SPVC_RESOURCE_TYPE_SAMPLED_IMAGE,
                                 SPVC_RESOURCE_TYPE_SEPARATE_IMAGE,
                                 SPVC_RESOURCE_TYPE_SEPARATE_SAMPLERS]
            func list(_ reflected: spvc_resources?, _ types: [spvc_resource_type]) throws -> [spvc_reflected_resource] {
                var values: [spvc_reflected_resource] = []
                for type in types {
                    var pointer: UnsafePointer<spvc_reflected_resource>?
                    var count = 0
                    try check(spvc_resources_get_resource_list_for_type(reflected, type, &pointer, &count))
                    values.append(contentsOf: UnsafeBufferPointer(start: pointer, count: count))
                }
                return values
            }
            // Preserve SPIRV-Cross naming for declared entry interfaces,
            // including HLSL storage-buffer instance names.
            var reflectedByID: [UInt32: spvc_reflected_resource] = [:]
            for (entry, compiler) in zip(entries, entryCompilers) {
                try check(spvc_compiler_set_entry_point(compiler, entry.name, entry.model))
                var reflected: spvc_resources?
                try check(spvc_compiler_create_shader_resources(compiler, &reflected))
                for resource in try list(reflected,
                                         resourceTypes + [
                                            SPVC_RESOURCE_TYPE_STAGE_INPUT,
                                            SPVC_RESOURCE_TYPE_STAGE_OUTPUT,
                                            SPVC_RESOURCE_TYPE_PUSH_CONSTANT,
                                            SPVC_RESOURCE_TYPE_SUBPASS_INPUT
                                        ]) {
                    reflectedByID[resource.id] = resource
                }
            }

            var inputs: [(id: UInt32, value: ShaderAttribute)] = []
            var outputs: [(id: UInt32, value: ShaderAttribute)] = []
            var resources: [(id: UInt32, value: ShaderResource)] = []
            var descriptors: [(id: UInt32, value: ShaderDescriptor)] = []
            var layouts: [(id: UInt32, value: ShaderPushConstantLayout)] = []
            var attachments: [(id: UInt32, value: ShaderAttachmentInput)] = []

            // Resource reflection is entry-filtered in SPIR-V 1.4 and later.
            // Enumerate module-scope OpVariable IDs so unused declarations are
            // retained too; SPIRV-Cross still owns type and layout decoding.
            var cursor = 5
            while cursor < words.count {
                let count = Int(words[cursor] >> 16)
                let opcode = words[cursor] & 0xffff
                guard count > 0, count <= words.count - cursor else { return nil }
                if opcode == SpvOpFunction.rawValue { break }
                defer { cursor += count }
                guard opcode == SpvOpVariable.rawValue else { continue }
                guard count >= 4 else { return nil }
                let typeID = words[cursor + 1]
                let id = words[cursor + 2]
                // C enum raw values can be signed; preserve the word's bits.
                let storage = SpvStorageClass(rawValue: .init(truncatingIfNeeded: words[cursor + 3]))
                let type = spvc_compiler_get_type_handle(compiler, typeID)
                let baseID = spvc_type_get_base_type_id(type)
                let baseType = spvc_compiler_get_type_handle(compiler, baseID)
                let kind = spvc_type_get_basetype(type)
                func decorated(_ target: UInt32, _ decoration: SpvDecoration) -> Bool {
                    spvc_compiler_has_decoration(compiler, target, decoration) != SPVC_FALSE
                }
                var resource = reflectedByID[id] ?? spvc_reflected_resource(id: id, base_type_id: baseID,
                                                       type_id: typeID,
                                                       name: spvc_compiler_get_name(compiler, id))
                let block = decorated(baseID, SpvDecorationBlock)
                let bufferBlock = decorated(baseID, SpvDecorationBufferBlock)
                if storage == SpvStorageClassInput || storage == SpvStorageClassOutput {
                    let builtin = decorated(id, SpvDecorationBuiltIn) ||
                        (0..<spvc_type_get_num_member_types(baseType)).contains {
                            spvc_compiler_has_member_decoration(compiler, baseID, $0,
                                                               SpvDecorationBuiltIn) != SPVC_FALSE
                        }
                    if builtin { continue }
                    if block && reflectedByID[id] == nil { resource.name = spvc_compiler_get_remapped_declared_block_name(compiler, id) }
                    let attribute = try attributeFromSPVC(compiler: compiler, resource: resource)
                    if storage == SpvStorageClassInput { inputs.append((id, attribute)) }
                    else { outputs.append((id, attribute)) }
                    continue
                }
                if storage == SpvStorageClassPushConstant {
                    var size = 0
                    try check(spvc_compiler_get_declared_struct_size(compiler, baseType, &size))
                    let members = try resourceStructMembersFromSPVC(compiler: compiler, type: baseType)
                    layouts.append((id, ShaderPushConstantLayout(
                        name: String(cString: resource.name), offset: 0, size: size,
                        stages: [], members: members)))
                    continue
                }
                var descriptorType: ShaderDescriptorType?
                var access = ShaderResourceAccess.readOnly
                if storage == SpvStorageClassUniform && block {
                    descriptorType = .uniformBuffer
                } else if storage == SpvStorageClassStorageBuffer ||
                            (storage == SpvStorageClassUniform && bufferBlock) {
                    descriptorType = .storageBuffer
                    access = .readWrite
                } else if storage == SpvStorageClassUniformConstant {
                    if kind == SPVC_BASETYPE_IMAGE || kind == SPVC_BASETYPE_SAMPLED_IMAGE {
                        let dimension = spvc_type_get_image_dimension(type)
                        if dimension == SpvDimSubpassData {
                            let count = try spirvArrayCount(compiler, type: type)
                            let sampled = spvc_compiler_get_type_handle(
                                compiler, spvc_type_get_image_sampled_type(type))
                            let attachmentIndex = decorated(id, SpvDecorationInputAttachmentIndex)
                                ? Int(spvc_compiler_get_decoration(compiler, id, SpvDecorationInputAttachmentIndex)) : -1
                            attachments.append((id, ShaderAttachmentInput(
                                set: Int(spvc_compiler_get_decoration(compiler, id, SpvDecorationDescriptorSet)),
                                binding: Int(spvc_compiler_get_decoration(compiler, id, SpvDecorationBinding)),
                                attachmentIndex: attachmentIndex, dataType: dataTypeFromSPVC(type: sampled),
                                count: count, multisampled: spvc_type_get_image_multisampled(type) != SPVC_FALSE)))
                            continue
                        }
                        if kind == SPVC_BASETYPE_SAMPLED_IMAGE {
                            descriptorType = .textureSampler
                        } else if spvc_type_get_image_is_storage(type) != SPVC_FALSE {
                            descriptorType = dimension == SpvDimBuffer ? .storageTexelBuffer : .storageTexture
                            access = .readWrite
                        } else {
                            descriptorType = dimension == SpvDimBuffer ? .uniformTexelBuffer : .texture
                        }
                    } else if kind == SPVC_BASETYPE_SAMPLER {
                        descriptorType = .sampler
                    }
                }
                if let descriptorType {
                    if (block || bufferBlock) && reflectedByID[id] == nil && String(cString: resource.name).isEmpty {
                        resource.name = spvc_compiler_get_remapped_declared_block_name(compiler, id)
                    }
                    resources.append((id, try resourceFromSPVC(compiler: compiler, resource: resource, access: access)))
                    descriptors.append((id, try descriptorFromSPVC(compiler: compiler, resource: resource, type: descriptorType)))
                }
            }

            inputs.sort { ($0.value.location, $0.id) < ($1.value.location, $1.id) }
            outputs.sort { ($0.value.location, $0.id) < ($1.value.location, $1.id) }
            resources.sort {
                if $0.value.type != $1.value.type { return $0.value.type < $1.value.type }
                return ($0.value.set, $0.value.binding, $0.id) < ($1.value.set, $1.value.binding, $1.id)
            }
            descriptors.sort { ($0.value.set, $0.value.binding, $0.id) < ($1.value.set, $1.value.binding, $1.id) }
            func indexMap<T>(_ rows: [(id: UInt32, value: T)]) -> [UInt32: Int] {
                Dictionary(uniqueKeysWithValues: rows.enumerated().map { ($0.element.id, $0.offset) })
            }
            let inputMap = indexMap(inputs), outputMap = indexMap(outputs)
            let resourceMap = indexMap(resources), descriptorMap = indexMap(descriptors)
            let layoutMap = indexMap(layouts), attachmentMap = indexMap(attachments)
            func indices(_ reflected: [spvc_reflected_resource], _ map: [UInt32: Int]) throws -> [Int] {
                try reflected.map {
                    guard let index = map[$0.id] else { throw SPVCError.spvcResult(SPVC_ERROR_INVALID_SPIRV) }
                    return index
                }.sorted()
            }

            var functions: [SPIRVModule.Function] = []
            for (entry, compiler) in zip(entries, entryCompilers) {
                try check(spvc_compiler_set_entry_point(compiler, entry.name, entry.model))
                let stage = stageFromSPVC(compiler: compiler)
                guard stage != .unknown else { return nil }
                var declared: spvc_resources?
                try check(spvc_compiler_create_shader_resources(compiler, &declared))
                var activeSet: spvc_set?
                try check(spvc_compiler_get_active_interface_variables(compiler, &activeSet))
                var active: spvc_resources?
                try check(spvc_compiler_create_shader_resources_for_active_variables(compiler, &active, activeSet))
                let declaredResources = try list(declared, resourceTypes)
                let activeResources = try list(active, resourceTypes)
                let wholeBuffers = moduleInfo.wholeBuffers(entry: entry.id)
                var usages: [SPIRVModule.PushConstantUsage] = []
                for block in try list(active, [SPVC_RESOURCE_TYPE_PUSH_CONSTANT]) {
                    guard let index = layoutMap[block.id] else { return nil }
                    let layout = layouts[index].value
                    if wholeBuffers.contains(block.id) {
                        let begin = layout.members.map(\.offset).min() ?? 0
                        usages.append(SPIRVModule.PushConstantUsage(layoutIndex: index, name: layout.name,
                                                        offset: begin, size: layout.size - begin))
                        continue
                    }
                    var pointer: UnsafePointer<spvc_buffer_range>?
                    var count = 0
                    try check(spvc_compiler_get_active_buffer_ranges(compiler, block.id, &pointer, &count))
                    let ranges = UnsafeBufferPointer(start: pointer, count: count)
                    if let begin = ranges.map(\.offset).min(), let end = ranges.map({ $0.offset + $0.range }).max() {
                        usages.append(SPIRVModule.PushConstantUsage(layoutIndex: index, name: layouts[index].value.name,
                                                        offset: begin, size: end - begin))
                    }
                }
                var size = (x: 1, y: 1, z: 1)
                var sizeExpressions: SPIRVWorkgroupSize?
                if stage == .compute {
                    let ids = (0..<3).map {
                        spvc_compiler_get_execution_mode_argument_by_index(compiler, SpvExecutionModeLocalSizeId, UInt32($0))
                    }
                    if workgroupConstant != nil || ids.contains(where: { $0 != 0 }) {
                        let source = workgroupConstant.map { SPIRVWorkgroupSize.Source.vector($0) }
                            ?? .dimensions(ids)
                        let expressions = SPIRVWorkgroupSize(words: compilerWords, source: source)
                        size = try expressions.evaluate(compiler: compiler)
                        sizeExpressions = expressions
                    } else {
                        size = (Int(spvc_compiler_get_execution_mode_argument_by_index(compiler, SpvExecutionModeLocalSize, 0)),
                                Int(spvc_compiler_get_execution_mode_argument_by_index(compiler, SpvExecutionModeLocalSize, 1)),
                                Int(spvc_compiler_get_execution_mode_argument_by_index(compiler, SpvExecutionModeLocalSize, 2)))
                        guard size.x > 0, size.y > 0, size.z > 0 else { return nil }
                    }
                }
                functions.append(SPIRVModule.Function(
                    name: entry.name, stage: stage,
                    inputAttributes: try indices(list(active, [SPVC_RESOURCE_TYPE_STAGE_INPUT]), inputMap),
                    outputAttributes: try indices(list(active, [SPVC_RESOURCE_TYPE_STAGE_OUTPUT]), outputMap),
                    resources: try indices(activeResources, resourceMap),
                    descriptors: try indices(activeResources, descriptorMap),
                    attachmentInputs: try indices(list(active, [SPVC_RESOURCE_TYPE_SUBPASS_INPUT]), attachmentMap),
                    declaredResources: try indices(declaredResources, resourceMap),
                    declaredDescriptors: try indices(declaredResources, descriptorMap),
                    pushConstantUsages: usages, threadgroupSize: size, threadgroupSizeExpressions: sizeExpressions))
            }
            for function in functions {
                let stages = ShaderStageFlags(stage: function.stage)
                for index in function.resources {
                    resources[index].value.enabled = true
                    resources[index].value.stages.formUnion(stages)
                }
            }
            // Initialize one immutable snapshot only after every entry succeeds.
            self.name = name ?? ""
            self.inputAttributes = inputs.map(\.value)
            self.outputAttributes = outputs.map(\.value)
            self.resources = resources.map(\.value)
            self.descriptors = descriptors.map(\.value)
            self.pushConstantLayouts = layouts.map(\.value)
            self.attachmentInputs = attachments.map(\.value)
            self.functions = functions
            self.spirvData = words
            self.hasSpecializedArrayLengths = moduleInfo.hasSpecializedArrayLengths
            self.specializationConstants = specializationConstants
        } catch {
            Log.err("SPIRVModule initialization failed: \(String(cString: spvc_context_get_last_error_string(context))) (\(error))")
            return nil
        }
    }

    public func validate() -> Bool {
        !functions.isEmpty && functions.allSatisfy { $0.stage != .unknown }
    }

    public var description: String {
        let byteCount = spirvData.count * MemoryLayout<UInt32>.stride
        var result = "SPIRVModule(name: \"\(name)\"), \(byteCount) bytes."
        for function in functions {
            result += "\nEntry \"\(function.name)\" (stage: \(function.stage), inputs: \(function.inputAttributes), outputs: \(function.outputAttributes))"
        }
        for resource in resources { result += "\n\(resource)" }
        for (index, layout) in pushConstantLayouts.enumerated() {
            result += "\npushConstant[\(index)] \"\(layout.name)\" (declared size: \(layout.size))"
            for member in layout.members { result += "\n" + describeShaderResourceStructMember(member, indent: 1) }
        }
        return result
    }
}

private struct SPIRVSpecializationConstant: Sendable {
    let index: Int
    let type: ShaderDataType
    let words: Range<Int>
}

private func evaluateSPIRVConstant(_ compiler: spvc_compiler, id: UInt32) throws -> UInt32 {
    var value: UInt32 = 0
    let result = spvc_support_evaluate_constant_u32(compiler, id, &value)
    guard result == SPVC_SUCCESS else { throw SPVCError.spvcResult(result) }
    return value
}

private func spirvArrayCount(_ compiler: spvc_compiler, type: spvc_type?) throws -> Int {
    var count = 1
    for index in 0..<spvc_type_get_num_array_dimensions(type) {
        let dimension = spvc_type_get_array_dimension(type, index)
        let length = spvc_type_array_dimension_is_literal(type, index) != SPVC_FALSE
            ? dimension : try evaluateSPIRVConstant(compiler, id: dimension)
        let product = count.multipliedReportingOverflow(by: Int(length))
        guard !product.overflow else { throw SPVCError.spvcResult(SPVC_ERROR_INVALID_SPIRV) }
        count = product.partialValue
    }
    return count
}

// Own only immutable SPIR-V words and result IDs. Each specialization gets its
// own compiler, so creating a function cannot change another function's values.
fileprivate struct SPIRVWorkgroupSize: Sendable {
    enum Source: Sendable {
        case dimensions([UInt32])
        case vector(UInt32)
    }

    let words: [UInt32]
    let source: Source

    fileprivate func evaluate(compiler: spvc_compiler) throws -> (x: Int, y: Int, z: Int) {
        let values: [Int]
        switch source {
        case let .dimensions(ids):
            values = try ids.map { Int(try evaluateSPIRVConstant(compiler, id: $0)) }
        case let .vector(id):
            values = try (0..<3).map { component in
                var value: UInt32 = 0
                let result = spvc_support_evaluate_constant_u32_component(
                    compiler, id, UInt32(component), &value)
                guard result == SPVC_SUCCESS else { throw SPVCError.spvcResult(result) }
                return Int(value)
            }
        }
        // Reflection preserves defaults, including zero. Function creation
        // validates the final dimensions after applying specialization.
        guard values.count == 3 else {
            throw SPVCError.spvcResult(SPVC_ERROR_INVALID_ARGUMENT)
        }
        return (values[0], values[1], values[2])
    }

    func evaluate(constants: [ShaderFunctionConstantValue]) -> (x: Int, y: Int, z: Int)? {
        var context: spvc_context?
        guard spvc_context_create(&context) == SPVC_SUCCESS else { return nil }
        defer { spvc_context_destroy(context) }
        var ir: spvc_parsed_ir?
        guard words.withUnsafeBufferPointer({
            spvc_context_parse_spirv(context, $0.baseAddress, $0.count, &ir)
        }) == SPVC_SUCCESS else { return nil }
        var pointer: spvc_compiler?
        guard spvc_context_create_compiler(context, SPVC_BACKEND_NONE, ir,
                                           SPVC_CAPTURE_MODE_TAKE_OWNERSHIP, &pointer) == SPVC_SUCCESS,
              let compiler = pointer else { return nil }
        var reflected: UnsafePointer<spvc_specialization_constant>?
        var count = 0
        guard spvc_compiler_get_specialization_constants(compiler, &reflected, &count) == SPVC_SUCCESS else {
            return nil
        }
        for item in UnsafeBufferPointer(start: reflected, count: count) {
            guard let value = constants.last(where: { $0.index == Int(item.constant_id) }),
                  let constant = spvc_compiler_get_constant_handle(compiler, item.id) else { continue }
            let type = spvc_compiler_get_type_handle(compiler, spvc_constant_get_type(constant))
            let kind = spvc_type_get_basetype(type)
            // The evaluator accepts scalar 32-bit integers and booleans. Other
            // specialization constants cannot participate in these expressions.
            guard kind == SPVC_BASETYPE_INT32 || kind == SPVC_BASETYPE_UINT32 ||
                    kind == SPVC_BASETYPE_BOOLEAN else { continue }
            let bits: UInt32? = value.data.withUnsafeBytes { bytes in
                if kind == SPVC_BASETYPE_BOOLEAN {
                    guard value.type == .bool, value.size == 1 || value.size == 4,
                          bytes.count >= value.size else { return nil }
                    return bytes.prefix(value.size).contains(where: { $0 != 0 }) ? 1 : 0
                }
                guard value.type == .uint || value.type == .int,
                      value.size == 4, bytes.count >= 4 else { return nil }
                if value.type == .int, case let .dimensions(ids) = source, ids.contains(item.id),
                   bytes.loadUnaligned(as: Int32.self) <= 0 { return nil }
                return bytes.loadUnaligned(as: UInt32.self)
            }
            guard let bits else { return nil }
            spvc_constant_set_scalar_u32(constant, 0, 0, bits)
        }
        return try? evaluate(compiler: compiler)
    }
}

// Supplement the C reflection API with instruction identities it does not
// expose. Type/layout decoding and constant evaluation stay in SPIRV-Cross.
private struct SPIRVModuleInfo {
    struct Entry {
        let name: String
        let model: SpvExecutionModel
        let id: UInt32
        let wordRange: Range<Int>
    }

    var entries: [Entry] = []
    var constants: [UInt32] = []
    var scalarConstants: [UInt32: Range<Int>] = [:]
    private var specializationExpressions: Set<UInt32> = []
    var arrayLengths: Set<UInt32> = []
    var hasSpecializedArrayLengths: Bool {
        !arrayLengths.isDisjoint(with: specializationExpressions)
    }
    private var wholeBufferAccesses: [UInt32: Set<UInt32>] = [:]
    private var calls: [UInt32: Set<UInt32>] = [:]
    private var fusedMultiplyAddFunctions: Set<UInt32> = []

    init(words: [UInt32]) throws {
        var cursor = 5
        var function: UInt32 = 0
        var entryModels: [String: Set<UInt32>] = [:]
        while cursor < words.count {
            let count = Int(words[cursor] >> 16)
            guard count > 0, count <= words.count - cursor else {
                throw SPVCError.spvcResult(SPVC_ERROR_INVALID_SPIRV)
            }
            let operands = Array(words[(cursor + 1)..<(cursor + count)])
            switch SpvOp(rawValue: .init(truncatingIfNeeded: words[cursor] & 0xffff)) {
            case SpvOpSpecConstant, SpvOpSpecConstantTrue, SpvOpSpecConstantFalse:
                if operands.count >= 2 {
                    scalarConstants[operands[1]] = cursor..<(cursor + count)
                    specializationExpressions.insert(operands[1])
                }
            case SpvOpSpecConstantOp where operands.count >= 2:
                specializationExpressions.insert(operands[1])
            case SpvOpTypeArray where operands.count >= 3:
                arrayLengths.insert(operands[2])
            default:
                break
            }
            switch SpvOp(rawValue: .init(truncatingIfNeeded: words[cursor] & 0xffff)) {
            case SpvOpEntryPoint where operands.count >= 3:
                let bytes = operands.dropFirst(2).flatMap { word in
                    (0..<4).map { UInt8(truncatingIfNeeded: word >> ($0 * 8)) }
                }
                guard let terminator = bytes.firstIndex(of: 0) else {
                    throw SPVCError.spvcResult(SPVC_ERROR_INVALID_SPIRV)
                }
                let name = String(decoding: bytes[..<terminator], as: UTF8.self)
                guard entryModels[name, default: []].insert(operands[0]).inserted else {
                    throw SPVCError.spvcResult(SPVC_ERROR_INVALID_SPIRV)
                }
                entries.append(Entry(name: name,
                                     model: SpvExecutionModel(rawValue: .init(truncatingIfNeeded: operands[0])),
                                     id: operands[1],
                                     wordRange: cursor..<(cursor + count)))
            case SpvOpConstant, SpvOpConstantNull, SpvOpConstantTrue, SpvOpConstantFalse,
                 SpvOpSpecConstant, SpvOpSpecConstantTrue, SpvOpSpecConstantFalse,
                 SpvOpConstantComposite, SpvOpSpecConstantComposite, SpvOpSpecConstantOp,
                 SpvOpConstantCompositeReplicateEXT, SpvOpSpecConstantCompositeReplicateEXT:
                if operands.count >= 2 { constants.append(operands[1]) }
            case SpvOpFunction:
                if operands.count >= 2 { function = operands[1] }
            case SpvOpFmaKHR:
                fusedMultiplyAddFunctions.insert(function)
            case SpvOpFunctionEnd:
                function = 0
            case SpvOpFunctionCall where operands.count >= 3:
                calls[function, default: []].insert(operands[2])
                // A whole-block pointer passed to a callee escapes the direct
                // access-chain range analysis; retain its complete layout.
                wholeBufferAccesses[function, default: []].formUnion(operands.dropFirst(3))
            case SpvOpLoad where operands.count >= 3,
                 SpvOpCopyObject where operands.count >= 3:
                wholeBufferAccesses[function, default: []].insert(operands[2])
            case SpvOpCopyMemory where operands.count >= 2,
                 SpvOpCopyMemorySized where operands.count >= 2:
                wholeBufferAccesses[function, default: []].insert(operands[1])
            default:
                break
            }
            cursor += count
        }
    }

    // SPIRV-Cross keys entry points by function ID. Feeding aliases directly
    // loses their names and merges their interfaces (using the first name's
    // encoded length). Keep one original OpEntryPoint per function for each
    // temporary compiler, selecting the requested alias when present.
    // Function bodies, IDs, execution modes and globals remain unchanged.
    // The public module and Vulkan backend retain the original complete words.
    func compilerWords(from words: [UInt32], selecting entry: Entry? = nil) -> [UInt32] {
        var selected: [UInt32: Range<Int>] = [:]
        for candidate in entries where selected[candidate.id] == nil {
            selected[candidate.id] = candidate.wordRange
        }
        guard selected.count != entries.count else { return words }
        if let entry { selected[entry.id] = entry.wordRange }
        var result: [UInt32] = []
        result.reserveCapacity(words.count)
        var cursor = 0
        for candidate in entries where selected[candidate.id] != candidate.wordRange {
            result.append(contentsOf: words[cursor..<candidate.wordRange.lowerBound])
            cursor = candidate.wordRange.upperBound
        }
        result.append(contentsOf: words[cursor...])
        return result
    }

    func usesFusedMultiplyAdd(entry: UInt32) -> Bool {
        var pending = [entry]
        var visited: Set<UInt32> = []
        while let function = pending.popLast() {
            guard visited.insert(function).inserted else { continue }
            if fusedMultiplyAddFunctions.contains(function) { return true }
            pending.append(contentsOf: calls[function] ?? [])
        }
        return false
    }

    func wholeBuffers(entry: UInt32) -> Set<UInt32> {
        var pending = [entry]
        var visited: Set<UInt32> = []
        var buffers: Set<UInt32> = []
        while let function = pending.popLast() {
            guard visited.insert(function).inserted else { continue }
            buffers.formUnion(wholeBufferAccesses[function] ?? [])
            pending.append(contentsOf: calls[function] ?? [])
        }
        return buffers
    }
}

private func dataTypeFromSPVC(type: spvc_type?) -> ShaderDataType {

    let basetype = spvc_type_get_basetype(type)
    let vecsize = spvc_type_get_vector_size(type)
    let columns = spvc_type_get_columns(type)
    let bitwidth = spvc_type_get_bit_width(type)

    switch basetype {
    case SPVC_BASETYPE_UNKNOWN: return .unknown
    case SPVC_BASETYPE_VOID:    return .none
    case SPVC_BASETYPE_BOOLEAN:
        switch vecsize {
        case 1:     return .bool
        case 2:     return .bool2
        case 3:     return .bool3
        case 4:     return .bool4
        default:    break
        }
    case SPVC_BASETYPE_INT8:
        switch vecsize {
        case 1:     return .char
        case 2:     return .char2
        case 3:     return .char3
        case 4:     return .char4
        default:    break
        }
    case SPVC_BASETYPE_UINT8:
        switch vecsize {
        case 1:     return .uchar
        case 2:     return .uchar2
        case 3:     return .uchar3
        case 4:     return .uchar4
        default:    break
        }
    case SPVC_BASETYPE_INT16:
        switch vecsize {
        case 1:     return .short
        case 2:     return .short2
        case 3:     return .short3
        case 4:     return .short4
        default:    break
        }
    case SPVC_BASETYPE_UINT16:
        switch vecsize {
        case 1:     return .ushort
        case 2:     return .ushort2
        case 3:     return .ushort3
        case 4:     return .ushort4
        default:    break
        }
    case SPVC_BASETYPE_INT32:
        switch vecsize {
        case 1:     return .int
        case 2:     return .int2
        case 3:     return .int3
        case 4:     return .int4
        default:    break
        }
    case SPVC_BASETYPE_UINT32:
        switch vecsize {
        case 1:     return .uint
        case 2:     return .uint2
        case 3:     return .uint3
        case 4:     return .uint4
        default:    break
        }
    case SPVC_BASETYPE_INT64:
        switch vecsize {
        case 1:     return .long
        case 2:     return .long2
        case 3:     return .long3
        case 4:     return .long4
        default:    break
        }
    case SPVC_BASETYPE_UINT64:
        switch vecsize {
        case 1:     return .ulong
        case 2:     return .ulong2
        case 3:     return .ulong3
        case 4:     return .ulong4
        default:    break
        }
    case SPVC_BASETYPE_FP16:
        switch (vecsize, columns) {
        case (1, _):    return .half
        case (2, 1):    return .half2
        case (3, 1):    return .half3
        case (4, 1):    return .half4
        case (2, 2):    return .half2x2
        case (3, 2):    return .half3x2
        case (4, 2):    return .half4x2
        case (2, 3):    return .half2x3
        case (3, 3):    return .half3x3
        case (4, 3):    return .half4x3
        case (2, 4):    return .half2x4
        case (3, 4):    return .half3x4
        case (4, 4):    return .half4x4
        default:        break
        }
    case SPVC_BASETYPE_FP32:
        switch (vecsize, columns) {
        case (1, _):    return .float
        case (2, 1):    return .float2
        case (3, 1):    return .float3
        case (4, 1):    return .float4
        case (2, 2):    return .float2x2
        case (3, 2):    return .float3x2
        case (4, 2):    return .float4x2
        case (2, 3):    return .float2x3
        case (3, 3):    return .float3x3
        case (4, 3):    return .float4x3
        case (2, 4):    return .float2x4
        case (3, 4):    return .float3x4
        case (4, 4):    return .float4x4
        default:        break
        }
    case SPVC_BASETYPE_FP64:
        switch (vecsize, columns) {
        case (1, _):    return .double
        case (2, 1):    return .double2
        case (3, 1):    return .double3
        case (4, 1):    return .double4
        case (2, 2):    return .double2x2
        case (3, 2):    return .double3x2
        case (4, 2):    return .double4x2
        case (2, 3):    return .double2x3
        case (3, 3):    return .double3x3
        case (4, 3):    return .double4x3
        case (2, 4):    return .double2x4
        case (3, 4):    return .double3x4
        case (4, 4):    return .double4x4
        default:        break
        }
    case SPVC_BASETYPE_STRUCT:          return .struct
    case SPVC_BASETYPE_IMAGE,
         SPVC_BASETYPE_SAMPLED_IMAGE:   return .texture
    case SPVC_BASETYPE_SAMPLER:         return .sampler
    default:
        break
    }
    Log.err("Unsupported type:\(basetype) (bit-width:\(bitwidth), vector-size:\(vecsize), columns:\(columns))")
    return .unknown
}

private enum SPVCError: Error {
    case spvcResult(spvc_result)
    case runtimeError(String)
    case unknownError
}

private func stageFromSPVC(compiler: spvc_compiler) -> ShaderStage {
    switch spvc_compiler_get_execution_model(compiler) {
    case SpvExecutionModelVertex:
        return .vertex
    case SpvExecutionModelTessellationControl:
        return .tessellationControl
    case SpvExecutionModelTessellationEvaluation:
        return .tessellationEvaluation
    case SpvExecutionModelGeometry:
        return .geometry
    case SpvExecutionModelFragment:
        return .fragment
    case SpvExecutionModelGLCompute:
        return .compute
    default:
        break
    }
    // Log.err("Unknown shader type")
    return .unknown
}

private func descriptorFromSPVC(compiler: spvc_compiler,
                                resource: spvc_reflected_resource,
                                type: ShaderDescriptorType) throws -> ShaderDescriptor {
    let set = spvc_compiler_get_decoration(compiler, resource.id, SpvDecorationDescriptorSet)
    let binding = spvc_compiler_get_decoration(compiler, resource.id, SpvDecorationBinding)

    // get array length
    let spvcType = spvc_compiler_get_type_handle(compiler, resource.type_id)
    let count = try spirvArrayCount(compiler, type: spvcType)
    return ShaderDescriptor(set: Int(set), binding: Int(binding), count: count, type: type)
}

private func resourceStructMembersFromSPVC(compiler: spvc_compiler,
                                           type: spvc_type?) throws -> [ShaderResourceStructMember] {

    var members: [ShaderResourceStructMember] = []
    for i in 0..<spvc_type_get_num_member_types(type) {
        let memberTypeId = spvc_type_get_member_type(type, i)
        let memberType = spvc_compiler_get_type_handle(compiler, memberTypeId)
        let dataType = dataTypeFromSPVC(type: memberType)
        assert(dataType != .unknown)
        assert(dataType != .none)

        let name = String(cString: spvc_compiler_get_member_name(compiler, spvc_type_get_base_type_id(type), i))
        var offset: UInt32 = 0
        var result = spvc_compiler_type_struct_member_offset(compiler, type, i, &offset)
        if result != SPVC_SUCCESS { throw SPVCError.spvcResult(result) }

        var size: Int = 0
        result = spvc_compiler_get_declared_struct_member_size(compiler, type, i, &size)
        if result != SPVC_SUCCESS { throw SPVCError.spvcResult(result) }
        if size == 0 {
            // runtime array
            let dim = spvc_type_get_num_array_dimensions(memberType)
            var isRuntimeArray = false
            if dim > 0 {
                isRuntimeArray = spvc_type_array_dimension_is_literal(memberType, dim-1) == SPVC_TRUE &&
                                 spvc_type_get_array_dimension(memberType, dim-1) == 0
            }
            assert(isRuntimeArray)
        }

        let count = try spirvArrayCount(compiler, type: memberType)

        var stride: UInt32 = 0
        if spvc_type_get_num_array_dimensions(memberType) > 0 {
            result = spvc_compiler_type_struct_member_array_stride(compiler, type, i, &stride)
            if result != SPVC_SUCCESS { throw SPVCError.spvcResult(result) }
        }

        var structMembers: [ShaderResourceStructMember] = []
        if dataType == .struct {
            structMembers = try resourceStructMembersFromSPVC(compiler: compiler, type: memberType)
        }

        members.append(ShaderResourceStructMember(dataType: dataType,
                                                  name: name,
                                                  offset: Int(offset),
                                                  size: size,
                                                  count: Int(count),
                                                  stride: Int(stride),
                                                  members:structMembers))
    }
    return members
}

private func resourceFromSPVC(compiler: spvc_compiler,
                              resource: spvc_reflected_resource,
                              access: ShaderResourceAccess) throws -> ShaderResource {

    let set = spvc_compiler_get_decoration(compiler, resource.id, SpvDecorationDescriptorSet)
    let binding = spvc_compiler_get_decoration(compiler, resource.id, SpvDecorationBinding)
    let name = String(cString: resource.name)

    let stride = spvc_compiler_get_decoration(compiler, resource.id, SpvDecorationArrayStride)
    let spvctype = spvc_compiler_get_type_handle(compiler, resource.type_id)

    // get array length
    let count = try spirvArrayCount(compiler, type: spvctype)

    var type: ShaderResourceType = .buffer
    var bufferTypeInfo: ShaderResourceBuffer? = nil
    var textureTypeInfo : ShaderResourceTexture? = nil

    let textureType = { () -> TextureType in
        switch spvc_type_get_image_dimension(spvctype) {
            case SpvDim1D:  return .type1D
            case SpvDim2D:  return .type2D
            case SpvDim3D:  return .type3D
            case SpvDimCube:    return .typeCube
            default:        return .unknown
        }
    }

    switch spvc_type_get_basetype(spvctype) {
    case SPVC_BASETYPE_IMAGE:
        type = .texture
        textureTypeInfo = ShaderResourceTexture(dataType: .texture, textureType: textureType())
    case SPVC_BASETYPE_SAMPLED_IMAGE:
        type = .textureSampler
        textureTypeInfo = ShaderResourceTexture(dataType: .texture, textureType: textureType())
    case SPVC_BASETYPE_SAMPLER:
        type = .sampler
    case SPVC_BASETYPE_STRUCT:
        type = .buffer
        let alignment = spvc_compiler_get_decoration(compiler, resource.id, SpvDecorationAlignment)
        var size: Int = 0
        let result = spvc_compiler_get_declared_struct_size(compiler, spvctype, &size)
        if result != SPVC_SUCCESS { throw SPVCError.spvcResult(result) }

        bufferTypeInfo = ShaderResourceBuffer(dataType: .struct, alignment: Int(alignment), size: size)
    default:
        assert(false, "Unsupported shader resource type")
    }

    let basetype = spvc_compiler_get_type_handle(compiler, resource.base_type_id)
    let members: [ShaderResourceStructMember] = try resourceStructMembersFromSPVC(compiler: compiler, type: basetype)

    return ShaderResource(
        set: Int(set),
        binding: Int(binding),
        name: name,
        type: type,
        stages: [],
        count: Int(count),
        stride: Int(stride),
        enabled: false,
        access: access,
        bufferTypeInfo: bufferTypeInfo,
        textureTypeInfo: textureTypeInfo,
        threadgroupTypeInfo: nil,
        members: members)
}

private func attributeFromSPVC(compiler: spvc_compiler,
                               resource: spvc_reflected_resource) throws -> ShaderAttribute {
    let location = spvc_compiler_get_decoration(compiler, resource.id, SpvDecorationLocation)
    let name = String(cString: resource.name)
    let spvctype = spvc_compiler_get_type_handle(compiler, resource.type_id)
    let type = dataTypeFromSPVC(type: spvctype)
    assert(type != .unknown)

    return ShaderAttribute(name: name,
                          location: Int(location),
                          type: type)
}

#if ENABLE_METAL
// An owned translation result. Metal library creation does not retain the
// temporary SPIRV-Cross compiler or borrow any of its strings and arrays.
struct SPIRVMSLSource {
    // SPIRV-Cross reserves this descriptor pair for the push-constant block.
    static let pushConstantDescriptorSet = Int(~UInt32(0))
    static let pushConstantBinding = 0

    let source: String
    let entryPoint: String
    let roundingModeRTE: Bool
    let requiresSafeMath: Bool
    let resourceBindings: [MetalResourceBinding]

    init?(words: [UInt32], entry: SPIRVModule.Function, bindings: [MetalResourceBinding], framebufferFetch: Bool) {
        let stage: SpvExecutionModel
        switch entry.stage {
        case .vertex:   stage = SpvExecutionModelVertex
        case .fragment: stage = SpvExecutionModelFragment
        case .compute:  stage = SpvExecutionModelGLCompute
        default:       return nil
        }

        guard let moduleInfo = try? SPIRVModuleInfo(words: words),
              let selected = moduleInfo.entries.first(where: { $0.name == entry.name && $0.model == stage }) else {
            return nil
        }
        let compilerWords = moduleInfo.compilerWords(from: words, selecting: selected)
        var spvcContext: spvc_context? = nil
        if spvc_context_create(&spvcContext) != SPVC_SUCCESS {
            return nil
        }
        defer { spvc_context_destroy(spvcContext) }

        var spvcParsedIR: spvc_parsed_ir? = nil
        if compilerWords.withUnsafeBufferPointer({
            spvc_context_parse_spirv(spvcContext, $0.baseAddress, $0.count, &spvcParsedIR)
        }) != SPVC_SUCCESS {
            return nil
        }

        var spvcCompiler: spvc_compiler? = nil
        if spvc_context_create_compiler(spvcContext,
                                        SPVC_BACKEND_MSL,
                                        spvcParsedIR,
                                        SPVC_CAPTURE_MODE_TAKE_OWNERSHIP,
                                        &spvcCompiler) != SPVC_SUCCESS {
            return nil
        }
        guard spvc_compiler_set_entry_point(spvcCompiler, entry.name, stage) == SPVC_SUCCESS else {
            return nil
        }
        if entry.stage == .compute {
            // SPIRV-Cross's MSL workgroup helper assumes LocalSizeId operands
            // are plain constants. Dispatch uses the evaluated Function
            // size; retain the scalar expressions for the shader body and
            // Metal function-constant specialization.
            spvc_compiler_unset_execution_mode(spvcCompiler, SpvExecutionModeLocalSizeId)
            spvc_compiler_set_execution_mode_with_arguments(
                spvcCompiler, SpvExecutionModeLocalSize,
                UInt32(entry.threadgroupSize.x), UInt32(entry.threadgroupSize.y), UInt32(entry.threadgroupSize.z))
        }
        for var mslBinding in bindings.map({ binding in
            spvc_msl_resource_binding(stage: stage,
                                      desc_set: UInt32(binding.set),
                                      binding: UInt32(binding.binding),
                                      msl_buffer: UInt32(binding.bufferIndex),
                                      msl_texture: UInt32(binding.textureIndex),
                                      msl_sampler: UInt32(binding.samplerIndex))
        }) {
            if spvc_compiler_msl_add_resource_binding(spvcCompiler, &mslBinding) != SPVC_SUCCESS {
                return nil
            }
        }
        var spvcCompilerOptions: spvc_compiler_options? = nil
        if spvc_compiler_create_compiler_options(spvcCompiler, &spvcCompilerOptions) != SPVC_SUCCESS {
            return nil
        }

        // spirv_msl.hpp
        // iOS = 0,
        // macOS = 1
#if os(macOS) || targetEnvironment(macCatalyst)
        spvc_compiler_options_set_uint(spvcCompilerOptions, SPVC_COMPILER_OPTION_MSL_PLATFORM, 1)
#else
        spvc_compiler_options_set_uint(spvcCompilerOptions, SPVC_COMPILER_OPTION_MSL_PLATFORM, 0)
#endif
        let makeMSLVersion = { (major: UInt32, minor: UInt32, patch: UInt32) in
            return (major * 10000) + (minor * 100) + patch
        }
        spvc_compiler_options_set_uint(spvcCompilerOptions, SPVC_COMPILER_OPTION_MSL_VERSION, makeMSLVersion(3, 2, 0))
        spvc_compiler_options_set_bool(spvcCompilerOptions, SPVC_COMPILER_OPTION_MSL_ENABLE_POINT_SIZE_BUILTIN, SPVC_TRUE)
        spvc_compiler_options_set_bool(spvcCompilerOptions, SPVC_COMPILER_OPTION_MSL_FRAMEBUFFER_FETCH_SUBPASS,
                                       framebufferFetch ? SPVC_TRUE : SPVC_FALSE)

        spvc_compiler_install_compiler_options(spvcCompiler, spvcCompilerOptions)

        var compilerOutputSourcePtr: UnsafePointer<CChar>? = nil
        if spvc_compiler_compile(spvcCompiler, &compilerOutputSourcePtr) != SPVC_SUCCESS {
            return nil
        }
        let mslSource = String(cString: compilerOutputSourcePtr!)

        var executionModes: UnsafePointer<SpvExecutionMode>?
        var executionModeCount = 0
        guard spvc_compiler_get_execution_modes(spvcCompiler, &executionModes,
                                               &executionModeCount) == SPVC_SUCCESS,
              let cleansedName = spvc_compiler_get_cleansed_entry_point_name(spvcCompiler, entry.name, stage) else {
            return nil
        }
        let modes = UnsafeBufferPointer(start: executionModes, count: executionModeCount)
        self.source = mslSource
        self.entryPoint = String(cString: cleansedName)
        self.roundingModeRTE = modes.contains(SpvExecutionModeRoundingModeRTE)
        // Float32 FMA is explicit in OpFmaKHR. Its RTE mode must not change
        // unrelated approximate operations by disabling fast math module-wide.
        // Keep the existing safe policy for Half, other widths and legacy code.
        var rteWidths: Set<UInt32> = []
        var cursor = 5
        while cursor < words.count {
            let count = Int(words[cursor] >> 16)
            let opcode = words[cursor] & 0xffff
            guard count > 0, cursor + count <= words.count else { return nil }
            if opcode == SpvOpExecutionMode.rawValue, count >= 4,
               words[cursor + 1] == selected.id,
               words[cursor + 2] == SpvExecutionModeRoundingModeRTE.rawValue {
                rteWidths.insert(words[cursor + 3])
            }
            cursor += count
        }
        self.requiresSafeMath = self.roundingModeRTE &&
            (!moduleInfo.usesFusedMultiplyAdd(entry: selected.id) || rteWidths.isEmpty ||
             rteWidths.contains(where: { $0 != 32 }))
        self.resourceBindings = bindings.filter {
            spvc_compiler_msl_is_resource_used(spvcCompiler, stage, UInt32($0.set), UInt32($0.binding)) != SPVC_FALSE
        }
    }
}
#endif
