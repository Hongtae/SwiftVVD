import Foundation
import XCTest
// Internal access is limited to backend setup and Vulkan service teardown.
// SPIRVModule behavior is verified through its public reflection and GPU interfaces.
@testable import VVD

final class ShaderEntryPointTests: XCTestCase {
    private func shader(_ name: String = "mixed", swapped: Bool = false) throws -> SPIRVModule {
        let data = try XCTUnwrap(Data(base64Encoded: Self.fixtures[name]!))
        return try XCTUnwrap(SPIRVModule(data: swapped ? swappingWordBytes(data) : data))
    }

    private func swappingWordBytes(_ data: Data) -> Data {
        let bytes = Array(data)
        return Data(stride(from: 0, to: bytes.count, by: 4).flatMap {
            bytes[$0..<($0 + 4)].reversed()
        })
    }

    func testByteOrderPreservesReflectionAndNormalizedData() throws {
        for name in Self.fixtures.keys.sorted() {
            let original = try shader(name)
            let swapped = try shader(name, swapped: true)
            XCTAssertEqual(swapped.spirvData, original.spirvData)
            XCTAssertEqual(swapped.description, original.description)
            XCTAssertEqual(swapped.functions.count, original.functions.count)
            for (a, b) in zip(swapped.functions, original.functions) {
                XCTAssertEqual(a.resources, b.resources)
                XCTAssertEqual(a.descriptors, b.descriptors)
                XCTAssertEqual(a.attachmentInputs, b.attachmentInputs)
                XCTAssertEqual(a.declaredResources, b.declaredResources)
                XCTAssertEqual(a.declaredDescriptors, b.declaredDescriptors)
                XCTAssertEqual(a.pushConstantUsages.map(\.layoutIndex), b.pushConstantUsages.map(\.layoutIndex))
                XCTAssertEqual(a.pushConstantUsages.map(\.name), b.pushConstantUsages.map(\.name))
                XCTAssertEqual(a.pushConstantUsages.map(\.offset), b.pushConstantUsages.map(\.offset))
                XCTAssertEqual(a.pushConstantUsages.map(\.size), b.pushConstantUsages.map(\.size))
                XCTAssertEqual(a.threadgroupSize.x, b.threadgroupSize.x)
                XCTAssertEqual(a.threadgroupSize.y, b.threadgroupSize.y)
                XCTAssertEqual(a.threadgroupSize.z, b.threadgroupSize.z)
            }
            var corrupt = swapped.spirvData
            corrupt[0] = 0
            XCTAssertNil(SPIRVModule(words: corrupt))
            XCTAssertNil(SPIRVModule(data: corrupt.withUnsafeBytes { Data($0) }))
            XCTAssertEqual(swapped.spirvData, original.spirvData)
            XCTAssertEqual(swapped.description, original.description)
        }
    }

    func testWordInitializationPreservesInputSnapshot() throws {
        let original = try shader()
        var words = original.spirvData
        let copy = try XCTUnwrap(SPIRVModule(words: words))
        let named = try XCTUnwrap(SPIRVModule(words: words, name: "words"))
        XCTAssertTrue(copy.validate())
        XCTAssertEqual(copy.spirvData, words)
        XCTAssertEqual(copy.description, original.description)
        XCTAssertEqual(named.name, "words")
        XCTAssertEqual(named.spirvData, words)
        let byteCount = try XCTUnwrap(Data(base64Encoded: Self.fixtures["mixed"]!)).count
        XCTAssertEqual(words.count * MemoryLayout<UInt32>.stride, byteCount)
        XCTAssertTrue(copy.description.hasPrefix("SPIRVModule(name: \"\"), \(byteCount) bytes."))

        XCTAssertNil(SPIRVModule(words: []))
        XCTAssertNil(SPIRVModule(words: Array(words.prefix(4))))
        XCTAssertNil(SPIRVModule(words: words.map(\.byteSwapped)))
        words[0] = 0
        XCTAssertNil(SPIRVModule(words: words))
        XCTAssertEqual(copy.spirvData, original.spirvData)
        XCTAssertEqual(copy.description, original.description)
        XCTAssertEqual(named.spirvData, original.spirvData)
    }

    func testGlobalDeclarationsAndEntryUsageHaveSeparateIdentities() throws {
        let shader = try shader()
        XCTAssertEqual(shader.functions.map(\.name).sorted(), ["main", "main", "main", "wide"])
        XCTAssertEqual(shader.functions.filter { $0.stage == .compute }.count, 2)
        XCTAssertEqual(shader.resources.count, 4)
        XCTAssertEqual(shader.descriptors.count, 4)
        XCTAssertEqual(shader.resources.filter { $0.binding == 0 }.count, 2)
        XCTAssertEqual(shader.resources.filter { $0.name == "output" }.count, 2)
        let small = try XCTUnwrap(shader.functions.first { $0.name == "main" && $0.stage == .compute })
        let wide = try XCTUnwrap(shader.functions.first { $0.name == "wide" })
        XCTAssertEqual(small.resources.map { shader.resources[$0].binding }, [0])
        XCTAssertEqual(small.declaredResources.map { shader.resources[$0].binding }, [0, 2])
        XCTAssertEqual(small.declaredDescriptors.map { shader.descriptors[$0].binding }, [0, 2])
        XCTAssertEqual(wide.resources.map { shader.resources[$0].binding }, [1])
        XCTAssertFalse(shader.functions.flatMap(\.declaredResources).contains(
            try XCTUnwrap(shader.resources.firstIndex { $0.name == "outside" })))
        XCTAssertEqual(shader.pushConstantLayouts.count, 3)
        let vertex = try XCTUnwrap(shader.functions.first { $0.stage == .vertex }?.pushConstantUsages.first)
        let fragment = try XCTUnwrap(shader.functions.first { $0.stage == .fragment }?.pushConstantUsages.first)
        XCTAssertNotEqual(vertex.layoutIndex, fragment.layoutIndex)
        XCTAssertEqual(vertex.offset, fragment.offset)
        XCTAssertEqual(vertex.size, fragment.size)
        XCTAssertEqual(shader.pushConstantLayouts[vertex.layoutIndex].members.first?.dataType, .float4)
        XCTAssertEqual(shader.pushConstantLayouts[fragment.layoutIndex].members.first?.dataType, .uint4)
        let compute = try XCTUnwrap(small.pushConstantUsages.first)
        XCTAssertEqual(compute.offset, 16)
        XCTAssertEqual(compute.size, 4)
        XCTAssertEqual(shader.pushConstantLayouts[compute.layoutIndex].size, 20)
        XCTAssertEqual(compute.name, shader.pushConstantLayouts[compute.layoutIndex].name)
        XCTAssertEqual(small.threadgroupSize.x, 2)
        XCTAssertEqual(wide.threadgroupSize.x, 4)
        XCTAssertTrue(shader.functions.filter { $0.stage != .compute }.allSatisfy { $0.threadgroupSize.x == 1 })
    }

    func testGlobalResourcesAggregateOnlyActiveEntryUsage() throws {
        let shader = try shader("shared")
        XCTAssertEqual(shader.resources.count, 4)
        let shared = try XCTUnwrap(shader.resources.first { $0.name == "shared" })
        XCTAssertTrue(shared.enabled)
        XCTAssertEqual(shared.stages, [.vertex, .fragment])
        let vertexOnly = try XCTUnwrap(shader.resources.first { $0.name == "vertexOnly" })
        XCTAssertTrue(vertexOnly.enabled)
        XCTAssertEqual(vertexOnly.stages, .vertex)
        for name in ["unused", "outside"] {
            let resource = try XCTUnwrap(shader.resources.first { $0.name == name })
            XCTAssertFalse(resource.enabled)
            XCTAssertEqual(resource.stages, [])
        }
        XCTAssertEqual(shader.resources.filter { $0.binding == shared.binding }.count, 2)
        let idle = try XCTUnwrap(shader.functions.first { $0.name == "idle" })
        XCTAssertEqual(idle.declaredResources.map { shader.resources[$0].binding }, [0, 1, 2])
        XCTAssertTrue(idle.resources.isEmpty)
    }

    func testAttributesRetainGlobalsButExposeOnlyActiveEntryIndices() throws {
        let shader = try shader("attributes")
        XCTAssertEqual(shader.inputAttributes.count, 3)
        XCTAssertEqual(shader.inputAttributes.map(\.name), ["value", "value", "value"])
        XCTAssertEqual(try XCTUnwrap(shader.functions.first { $0.name == "first" }).inputAttributes.map { shader.inputAttributes[$0].location }, [0])
        XCTAssertEqual(try XCTUnwrap(shader.functions.first { $0.name == "second" }).inputAttributes.map { shader.inputAttributes[$0].location }, [1])
        XCTAssertTrue(shader.outputAttributes.isEmpty, "Built-ins are not vertex attributes")
    }

    func testInitializationCreatesIndependentModuleSnapshots() throws {
        let original = try shader()
        XCTAssertNil(SPIRVModule(data: Data([3, 2, 35, 7])))
        let data = try XCTUnwrap(Data(base64Encoded: Self.fixtures["attributes"]!))
        let attributes = try XCTUnwrap(SPIRVModule(data: data, name: "attributes"))
        XCTAssertEqual(attributes.name, "attributes")
        XCTAssertTrue(attributes.validate())
        XCTAssertEqual(attributes.functions.map(\.name).sorted(), ["first", "second"])
        XCTAssertTrue(attributes.resources.isEmpty)
        XCTAssertTrue(attributes.descriptors.isEmpty)
        XCTAssertTrue(attributes.pushConstantLayouts.isEmpty)
        XCTAssertEqual(attributes.inputAttributes.count, 3)
        XCTAssertEqual(original.name, "")
        XCTAssertEqual(original.functions.count, 4)
        XCTAssertEqual(original.resources.count, 4)
    }

    func testWorkgroupExpressionsHaveEntrySpecificDefaults() throws {
        for fixture in ["expressions", "workgroup", "vector_expressions", "vector_gpu"] {
            let shader = try shader(fixture)
            let main = try XCTUnwrap(shader.functions.first { $0.name == "main" })
            let twice = try XCTUnwrap(shader.functions.first { $0.name == "twice" })
            XCTAssertEqual(main.threadgroupSize.x, 3)
            XCTAssertEqual(twice.threadgroupSize.x, fixture == "workgroup" ? 3 : 6)
            XCTAssertEqual(main.threadgroupSize.y, 1)
            XCTAssertEqual(main.threadgroupSize.z, 1)
            XCTAssertEqual(twice.threadgroupSize.y, 1)
            XCTAssertEqual(twice.threadgroupSize.z, 1)
        }
    }

    func testZeroDefaultWorkgroupSizeRemainsAvailableForSpecialization() throws {
        for name in ["zero_local_size", "zero_local_expression", "zero_workgroup"] {
            for swapped in [false, true] {
                let source = try shader(name, swapped: swapped)
                let entry = try XCTUnwrap(source.functions.first)
                XCTAssertEqual(entry.threadgroupSize.x, 0, name)
                XCTAssertEqual(entry.threadgroupSize.y, 1, name)
                XCTAssertEqual(entry.threadgroupSize.z, 1, name)
                XCTAssertTrue(source.validate())
            }
        }
    }

    func testVectorWorkgroupExpressionTakesPrecedenceOverLiteralLocalSize() throws {
        let fixtures = [("vector_workgroup", 3, 2, 2), ("vector_workgroup_composite", 2, 3, 1)]
        for (name, x, y, z) in fixtures {
            for swapped in [false, true] {
                for function in try shader(name, swapped: swapped).functions {
                    XCTAssertEqual(function.threadgroupSize.x, x, name)
                    XCTAssertEqual(function.threadgroupSize.y, y, name)
                    XCTAssertEqual(function.threadgroupSize.z, z, name)
                }
            }
        }
    }

    func testWholePushConstantLoadIncludesAllMembersOnlyInReachableFunctions() throws {
        let shader = try shader("expressions")
        let whole = try XCTUnwrap(shader.functions.first { $0.name == "main" }?.pushConstantUsages.first)
        XCTAssertEqual(whole.offset, 16)
        XCTAssertEqual(whole.size, 20)
        let member = try XCTUnwrap(shader.functions.first { $0.name == "twice" }?.pushConstantUsages.first)
        XCTAssertEqual(member.layoutIndex, whole.layoutIndex)
        XCTAssertEqual(member.offset, 32)
        XCTAssertEqual(member.size, 4)
        XCTAssertEqual(shader.pushConstantLayouts[whole.layoutIndex].size, 36)
    }

    func testSpecializationArrayLengthsUseValues() throws {
        let shader = try shader("arrays")
        XCTAssertEqual(shader.descriptors.map(\.count), [2])
        XCTAssertEqual(shader.resources.map(\.count), [2])
        XCTAssertEqual(shader.resources.first?.members.first?.count, 3)
        XCTAssertEqual(shader.resources.first?.members.first?.size, 12)
        XCTAssertEqual(shader.resources.first?.bufferTypeInfo?.size, 12)
    }

    func testFailedExpressionEvaluationRejectsInitialization() throws {
        XCTAssertNil(SPIRVModule(data: try XCTUnwrap(Data(base64Encoded: Self.invalidExpression))))
        let shader = try shader("expressions")
        XCTAssertEqual(shader.functions.first?.threadgroupSize.x, 3)
    }

#if ENABLE_METAL
    func testMetalSpecializedArrayLayouts() throws {
        try validateSpecializedArrayLayouts(XCTUnwrap(MetalGraphicsDevice()))
    }

    func testMetalZeroDefaultWorkgroupSpecialization() throws {
        let device = try XCTUnwrap(MetalGraphicsDevice())
        for swapped in [false, true] {
            try validateZeroDefaultWorkgroups(device, swapped: swapped,
                                             fixtures: ["zero_local_size", "zero_local_expression", "zero_workgroup"])
        }
    }

    func testMetalEntrySelectionReflectionAndExecution() throws {
        let device = try XCTUnwrap(MetalGraphicsDevice())
        try validateDevice(device)
        try validateDevice(device, swapped: true)
        try validateExpressions(device, swapped: false, fixtures: ["expressions", "workgroup", "vector_gpu"])
        try validateExpressions(device, swapped: true, fixtures: ["expressions", "workgroup", "vector_gpu"])
    }
#endif
#if ENABLE_VULKAN
    @MainActor
    func testVulkanSpecializedArrayLayouts() async throws {
        try await withVulkanDevice { device in
            try validateSpecializedArrayLayouts(device)
        }
    }

    @MainActor
    func testVulkanZeroDefaultWorkgroupSpecialization() async throws {
        try await withVulkanDevice { device in
            for swapped in [false, true] {
                // Expression execution has its own strict backend guard below.
                try validateZeroDefaultWorkgroups(device, swapped: swapped,
                                                 fixtures: ["zero_local_size", "zero_workgroup"])
            }
        }
    }

    @MainActor
    func testVulkanEntrySelectionReflectionAndExecution() async throws {
        try await withVulkanDevice { device in
            try validateDevice(device)
            try validateDevice(device, swapped: true)
        }
    }

    @MainActor
    func testVulkanLocalSizeExpressionExecution() async throws {
        try await withVulkanDevice { device in
            try validateExpressions(device, swapped: false, fixtures: ["expressions"])
            try validateExpressions(device, swapped: true, fixtures: ["expressions"])
        }
    }

    @MainActor
    func testVulkanWorkgroupExpressionExecution() async throws {
        try await withVulkanDevice { device in
            try validateExpressions(device, swapped: false, fixtures: ["workgroup"])
            try validateExpressions(device, swapped: true, fixtures: ["workgroup"])
        }
    }

    @MainActor
    private func withVulkanDevice(_ body: (GraphicsDevice) throws -> Void) async throws {
        let existing = Set(detachedServiceTasks.keys)
        var device: VulkanGraphicsDevice? = try {
#if os(macOS)
            let extensions = ["VK_KHR_portability_enumeration"]
#else
            let extensions: [String] = []
#endif
            let instance = try XCTUnwrap(VulkanInstance(requiredExtensions: extensions,
                enableValidation: true, enableDebugUtils: true))
            return try XCTUnwrap(VulkanGraphicsDevice(instance: instance,
                physicalDevice: XCTUnwrap(instance.physicalDevices.first),
                requiredExtensions: [], optionalExtensions: []))
        }()
        let registrationDeadline = ContinuousClock.now.advanced(by: .seconds(3))
        while Set(detachedServiceTasks.keys).subtracting(existing).isEmpty && ContinuousClock.now < registrationDeadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        let tasks = Set(detachedServiceTasks.keys).subtracting(existing)
        XCTAssertFalse(tasks.isEmpty)
        let result = Result {
            try body(XCTUnwrap(device))
        }
        device = nil
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while !Set(detachedServiceTasks.keys).isDisjoint(with: tasks) && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(Set(detachedServiceTasks.keys).isDisjoint(with: tasks))
        try result.get()
    }
#endif

    func testAliasedEntryPointsPreserveInterfacesAndOriginalWords() throws {
        for swapped in [false, true] {
            let source = try shader("aliases", swapped: swapped)
            XCTAssertEqual(source.functions.map(\.name), ["s", "other", "alias_with_a_long_name", "other_alias"])
            XCTAssertTrue(source.functions.allSatisfy { $0.stage == .compute })
            XCTAssertEqual(source.resources.map(\.name), ["output", "unusedA", "unusedB", "outside"])
            XCTAssertEqual(source.resources.map(\.enabled), [true, false, false, false])
            XCTAssertEqual(source.resources.map(\.stages), [.compute, [], [], []])
            for entry in source.functions {
                XCTAssertEqual(entry.resources, [0])
                XCTAssertEqual(entry.descriptors, [0])
                let declared: [Int] = entry.name == "s" ? [0, 1] :
                    entry.name == "alias_with_a_long_name" ? [0, 2] : [0]
                XCTAssertEqual(entry.declaredResources, declared, entry.name)
                XCTAssertEqual(entry.declaredDescriptors, declared, entry.name)
                if entry.name.hasPrefix("other") {
                    XCTAssertEqual(entry.threadgroupSize.x, 1)
                    XCTAssertTrue(entry.pushConstantUsages.isEmpty)
                } else {
                    XCTAssertEqual(entry.threadgroupSize.x, 2)
                    let usage = try XCTUnwrap(entry.pushConstantUsages.first)
                    XCTAssertEqual(usage.layoutIndex, 0)
                    XCTAssertEqual(usage.offset, 16)
                    XCTAssertEqual(usage.size, 4)
                }
            }
            let original = try XCTUnwrap(Data(base64Encoded: Self.fixtures["aliases"]!))
            XCTAssertEqual(source.spirvData.map(\.littleEndian).withUnsafeBytes { Data($0) }, original)
        }
    }

#if ENABLE_METAL
    func testMetalAliasedEntryPointExecution() throws {
        let device = try XCTUnwrap(MetalGraphicsDevice())
        for swapped in [false, true] {
            try validateAliasedEntries(device, swapped: swapped)
        }
    }
#endif
#if ENABLE_VULKAN
    @MainActor
    func testVulkanAliasedEntryPointExecution() async throws {
        try await withVulkanDevice { device in
            for swapped in [false, true] {
                try validateAliasedEntries(device, swapped: swapped)
            }
        }
    }
#endif

    private func validateAliasedEntries(_ device: GraphicsDevice, swapped: Bool) throws {
        let (module, entries, descriptors) = try {
            let source = try shader("aliases", swapped: swapped)
            return (try XCTUnwrap(device.makeShaderModule(from: source)), source.functions, source.descriptors)
        }()
        XCTAssertEqual(module.functionNames.map(\.name), entries.map(\.name))
        XCTAssertNil(module.makeFunction(name: "missing", stage: .compute))
        XCTAssertNil(module.makeFunction(name: "s", stage: .fragment))
        let queue = try XCTUnwrap(device.makeCommandQueue(flags: .compute))
        for entry in entries {
            let sizes = entry.name.hasPrefix("other") ? [1] : [2, 8, 2]
            for width in sizes {
                let constants = width == 8 ? [sizeConstant(8)] : []
                let function = try XCTUnwrap(module.makeFunction(name: entry.name, stage: .compute,
                                                                 constantValues: constants))
                XCTAssertEqual(function.functionName, entry.name)
                XCTAssertEqual(function.stage, .compute)
                var reflection = PipelineReflection()
                let pipeline = try XCTUnwrap(device.makeComputePipelineState(
                    descriptor: .init(computeFunction: function), reflection: &reflection))
                XCTAssertEqual(reflection.resources.map(\.binding), [0])
                XCTAssertEqual(reflection.resources.map(\.stages), [.compute])
                XCTAssertEqual(reflection.pushConstantLayouts.count, entry.pushConstantUsages.count)
                let buffer = try XCTUnwrap(device.makeBuffer(length: 256, storageMode: .shared,
                                                             cpuCacheMode: .defaultCache))
                let words = try XCTUnwrap(buffer.contents()).assumingMemoryBound(to: UInt32.self)
                words.initialize(repeating: 0xdeadbeef, count: 64)
                buffer.flush()
                let bindings = try XCTUnwrap(device.makeShaderBindingSet(layout: .init(bindings:
                    entry.declaredDescriptors.map { descriptors[$0] }.map {
                        .init(binding: $0.binding, type: $0.type, arrayLength: $0.count)
                    })))
                for index in entry.declaredDescriptors {
                    bindings.setBuffer(buffer, offset: 0, length: 256, binding: descriptors[index].binding)
                }
                let command = try XCTUnwrap(queue.makeCommandBuffer())
                let compute = try XCTUnwrap(command.makeComputeCommandEncoder())
                compute.setComputePipelineState(pipeline)
                compute.setResource(bindings, index: 0)
                if !entry.pushConstantUsages.isEmpty {
                    compute.pushConstant(stages: .compute, offset: 16,
                                         data: withUnsafeBytes(of: UInt32(17)) { Data($0) })
                }
                compute.dispatch(numGroupX: 1, numGroupY: 1, numGroupZ: 1)
                compute.endEncoding()
                try submit(command)
                let base: UInt32 = entry.name.hasPrefix("other") ? 200 : 117
                XCTAssertEqual(Array(UnsafeBufferPointer(start: words, count: 64)),
                               (0..<64).map { $0 < width ? base + UInt32($0) : 0xdeadbeef }, entry.name)
            }
        }
    }

    private func sizeConstant(_ value: UInt32) -> ShaderFunctionConstantValue {
        .init(type: .uint, data: withUnsafeBytes(of: value) { Data($0) }, index: 7, size: 4)
    }

    private func validateZeroDefaultWorkgroups(_ device: GraphicsDevice, swapped: Bool,
                                              fixtures: [String]) throws {
        let queue = try XCTUnwrap(device.makeCommandQueue(flags: .compute))
        func constants(_ dimensions: [UInt32]) -> [ShaderFunctionConstantValue] {
            dimensions.enumerated().map { index, value in
                .init(type: .uint, data: withUnsafeBytes(of: value) { Data($0) }, index: 7 + index, size: 4)
            }
        }
        for fixture in fixtures {
            let source = try shader(fixture, swapped: swapped)
            let module = try XCTUnwrap(device.makeShaderModule(from: source), fixture)
            XCTAssertNil(module.makeFunction(name: "main", stage: .compute), fixture)
            XCTAssertNil(module.makeFunction(name: "main", stage: .compute, constantValues: []), fixture)
            // A nonempty override list must still validate the unresolved zero.
            XCTAssertNil(module.makeFunction(name: "main", stage: .compute, constantValues: [
                .init(type: .uint, data: withUnsafeBytes(of: UInt32(2)) { Data($0) }, index: 8, size: 4)]), fixture)
            for dimensions: [UInt32] in [[0, 1, 1], [8, 0, 1], [8, 1, 0]] {
                XCTAssertNil(module.makeFunction(name: "main", stage: .compute,
                                                  constantValues: constants(dimensions)), fixture)
            }
            for dimensions: [UInt32] in [[8, 1, 1], [2, 2, 2]] {
                let function = try XCTUnwrap(module.makeFunction(name: "main", stage: .compute,
                                                                 constantValues: constants(dimensions)), fixture)
                let pipeline = try XCTUnwrap(device.makeComputePipelineState(
                    descriptor: .init(computeFunction: function)), fixture)
                let buffer = try XCTUnwrap(device.makeBuffer(length: 256, storageMode: .shared,
                                                             cpuCacheMode: .defaultCache))
                let words = try XCTUnwrap(buffer.contents()).assumingMemoryBound(to: UInt32.self)
                words.initialize(repeating: 0xdeadbeef, count: 64)
                buffer.flush()
                let bindings = try XCTUnwrap(device.makeShaderBindingSet(layout: .init(bindings: [
                    .init(binding: 0, type: .storageBuffer, arrayLength: 1)])))
                bindings.setBuffer(buffer, offset: 0, length: 256, binding: 0)
                let command = try XCTUnwrap(queue.makeCommandBuffer())
                let compute = try XCTUnwrap(command.makeComputeCommandEncoder())
                compute.setComputePipelineState(pipeline)
                compute.setResource(bindings, index: 0)
                compute.dispatch(numGroupX: 1, numGroupY: 1, numGroupZ: 1)
                compute.endEncoding()
                try submit(command)
                let count = Int(dimensions.reduce(1, *))
                XCTAssertEqual(Array(UnsafeBufferPointer(start: words, count: 64)),
                               (0..<64).map { $0 < count ? 1000 + UInt32($0) : 0xdeadbeef },
                               "\(fixture), size \(dimensions)")
            }
            // Specializing functions must not change the module's defaults.
            XCTAssertEqual(source.functions.first?.threadgroupSize.x, 0)
            XCTAssertNil(module.makeFunction(name: "main", stage: .compute), fixture)
        }
    }

    private func validateDevice(_ device: GraphicsDevice, swapped: Bool = false) throws {
        try validateSelectedResourceUsage(device, swapped: swapped)
        try validateArrayLengths(device, swapped: swapped)
        // Retain only the backend module and metadata after the source scope ends.
        let (module, entries, descriptors) = try {
            let source = try shader(swapped: swapped)
            return (try XCTUnwrap(device.makeShaderModule(from: source)),
                    source.functions, source.descriptors)
        }()
        XCTAssertEqual(module.functionNames.filter { $0.stage == .compute }.count, 2)
        XCTAssertNil(module.makeFunction(name: "wide", stage: .fragment))
        XCTAssertNil(module.makeFunction(name: "missing", stage: .compute))
        XCTAssertNil(module.makeFunction(name: "wide", stage: .compute, constantValues: [sizeConstant(0)]))
        XCTAssertNil(module.makeFunction(name: "wide", stage: .compute, constantValues: [
            .init(type: .int, data: withUnsafeBytes(of: Int32(-1)) { Data($0) }, index: 7, size: 4)]))
        XCTAssertNil(module.makeFunction(name: "wide", stage: .compute,
            constantValues: [.init(type: .uint, data: Data(), index: 7, size: 4)]))
        let attributes = try XCTUnwrap(device.makeShaderModule(from: shader("attributes")))
        for (name, location) in [("first", 0), ("second", 1)] {
            let function = try XCTUnwrap(attributes.makeFunction(name: name, stage: .vertex))
            XCTAssertEqual(function.stageInputAttributes.map(\.location), [location])
        }
        let queue = try XCTUnwrap(device.makeCommandQueue(flags: [.render, .compute]))
        let vertex = try XCTUnwrap(module.makeFunction(name: "main", stage: .vertex))
        let fragment = try XCTUnwrap(module.makeFunction(name: "main", stage: .fragment, constantValues: []))
        XCTAssertEqual(vertex.stage, .vertex)
        XCTAssertEqual(fragment.stage, .fragment)
        var reflection = PipelineReflection()
        let pipeline = try XCTUnwrap(device.makeRenderPipelineState(descriptor: .init(
            vertexFunction: vertex, fragmentFunction: fragment,
            colorAttachments: [.init(index: 0, pixelFormat: .rgba8Unorm, blendState: .opaque)],
            primitiveTopology: .triangle), reflection: &reflection))
        XCTAssertEqual(reflection.pushConstantLayouts.count, 2)
        XCTAssertEqual(Set(reflection.pushConstantLayouts.flatMap(\.members).map(\.dataType)), [.float4, .uint4])
        let output = try XCTUnwrap(device.makeTexture(descriptor: .init(textureType: .type2D,
            pixelFormat: .rgba8Unorm, width: 4, height: 1, usage: [.renderTarget, .copySource])))
        let command = try XCTUnwrap(queue.makeCommandBuffer())
        let render = try XCTUnwrap(command.makeRenderCommandEncoder(descriptor: .init(colorAttachments: [
            .init(renderTarget: output, loadAction: .clear, storeAction: .store)])))
        render.setRenderPipelineState(pipeline)
        let parameters: [Float] = [1, 0, 0, 1]
        render.pushConstant(stages: [.vertex, .fragment], offset: 0, data: parameters.withUnsafeBytes { Data($0) })
        render.draw(vertexStart: 0, vertexCount: 3, instanceCount: 1, baseInstance: 0)
        render.endEncoding()
        let readback = try XCTUnwrap(device.makeBuffer(length: 256, storageMode: .shared, cpuCacheMode: .defaultCache))
        let copy = try XCTUnwrap(command.makeCopyCommandEncoder())
        copy.copy(from: output, sourceOffset: .init(layer: 0, level: 0, x: 0, y: 0, z: 0),
            to: readback, destinationOffset: .init(offset: 0, imageWidth: 16, imageHeight: 1),
            size: .init(width: 4, height: 1, depth: 1))
        copy.endEncoding()
        try submit(command)
        XCTAssertEqual(Array(UnsafeBufferPointer(start: try XCTUnwrap(readback.contents()).assumingMemoryBound(to: UInt8.self), count: 16)),
                       Array(repeating: [UInt8(255), 0, 0, 255], count: 4).flatMap { $0 })

        for (name, width, specialized) in [("main", 2, false), ("wide", 4, false), ("wide", 8, true)] {
            let entry = try XCTUnwrap(entries.first { $0.name == name && $0.stage == .compute })
            let function = try XCTUnwrap(module.makeFunction(name: entry.name, stage: .compute,
                constantValues: specialized ? [sizeConstant(UInt32(width))] : []))
            var reflection = PipelineReflection()
            let pipeline = try XCTUnwrap(device.makeComputePipelineState(descriptor: .init(computeFunction: function),
                reflection: &reflection))
            XCTAssertEqual(reflection.pushConstantLayouts.first?.offset, 16)
            XCTAssertEqual(reflection.pushConstantLayouts.first?.size, 4)
            let buffer = try XCTUnwrap(device.makeBuffer(length: 256, storageMode: .shared, cpuCacheMode: .defaultCache))
            let words = try XCTUnwrap(buffer.contents()).assumingMemoryBound(to: UInt32.self)
            words.initialize(repeating: 0xdeadbeef, count: 64)
            buffer.flush()
            let bindings = try XCTUnwrap(device.makeShaderBindingSet(layout: .init(bindings:
                entry.declaredDescriptors.map { descriptors[$0] }.map {
                    .init(binding: $0.binding, type: $0.type, arrayLength: $0.count)
                })))
            for index in entry.declaredDescriptors {
                bindings.setBuffer(buffer, offset: 0, length: 256, binding: descriptors[index].binding)
            }
            let command = try XCTUnwrap(queue.makeCommandBuffer())
            let compute = try XCTUnwrap(command.makeComputeCommandEncoder())
            compute.setComputePipelineState(pipeline)
            compute.setResource(bindings, index: 0)
            compute.pushConstant(stages: .compute, offset: 16, data: withUnsafeBytes(of: UInt32(7)) { Data($0) })
            compute.dispatch(numGroupX: 1, numGroupY: 1, numGroupZ: 1)
            compute.endEncoding()
            try submit(command)
            XCTAssertEqual(Array(UnsafeBufferPointer(start: words, count: 12)),
                (0..<12).map { $0 < width ? UInt32((name == "main" ? 107 : 207) + $0) : 0xdeadbeef })
        }
    }

    private func validateSelectedResourceUsage(_ device: GraphicsDevice, swapped: Bool) throws {
        let module = try XCTUnwrap(device.makeShaderModule(from: shader("shared", swapped: swapped)))
        let vertex = try XCTUnwrap(module.makeFunction(name: "main", stage: .vertex))
        for name in ["main", "idle"] {
            let fragment = try XCTUnwrap(module.makeFunction(name: name, stage: .fragment))
            var reflection = PipelineReflection()
            _ = try XCTUnwrap(device.makeRenderPipelineState(descriptor: .init(
                vertexFunction: vertex, fragmentFunction: fragment,
                colorAttachments: [.init(index: 0, pixelFormat: .rgba8Unorm, blendState: .opaque)],
                primitiveTopology: .triangle), reflection: &reflection))
            XCTAssertEqual(reflection.resources.count, 2)
            XCTAssertTrue(reflection.resources.allSatisfy(\.enabled))
            let shared = try XCTUnwrap(reflection.resources.first { $0.binding == 0 })
            XCTAssertEqual(shared.stages, name == "main" ? [.vertex, .fragment] : .vertex)
            let vertexOnly = try XCTUnwrap(reflection.resources.first { $0.binding == 1 })
            XCTAssertEqual(vertexOnly.stages, .vertex)
        }
    }

    private func validateExpressions(_ device: GraphicsDevice, swapped: Bool,
                                     fixtures: [String]) throws {
        let queue = try XCTUnwrap(device.makeCommandQueue(flags: .compute))
        for fixture in fixtures {
            // Specialization below uses inputs retained beyond the source scope.
            let (module, entries) = try {
                let source = try shader(fixture, swapped: swapped)
                return (try XCTUnwrap(device.makeShaderModule(from: source)), source.functions)
            }()
            XCTAssertNil(module.makeFunction(name: "main", stage: .compute,
                                              constantValues: [sizeConstant(UInt32.max)]))
            for base in [UInt32(2), 8, 2] {
                for name in ["main", "twice"] {
                    let constants = base == 2 ? [] : [sizeConstant(base)]
                    let function = try XCTUnwrap(module.makeFunction(name: name, stage: .compute,
                                                                     constantValues: constants))
                    var reflection = PipelineReflection()
                    let pipeline = try XCTUnwrap(device.makeComputePipelineState(
                        descriptor: .init(computeFunction: function), reflection: &reflection))
                    XCTAssertEqual(reflection.pushConstantLayouts.first?.offset, name == "main" ? 16 : 32)
                    XCTAssertEqual(reflection.pushConstantLayouts.first?.size, name == "main" ? 20 : 4)
                    let buffer = try XCTUnwrap(device.makeBuffer(length: 256, storageMode: .shared,
                                                                 cpuCacheMode: .defaultCache))
                    let words = try XCTUnwrap(buffer.contents()).assumingMemoryBound(to: UInt32.self)
                    words.initialize(repeating: 0xdeadbeef, count: 64)
                    buffer.flush()
                    let bindings = try XCTUnwrap(device.makeShaderBindingSet(layout: .init(bindings: [
                        .init(binding: 0, type: .storageBuffer, arrayLength: 1)])))
                    bindings.setBuffer(buffer, offset: 0, length: 256, binding: 0)
                    let command = try XCTUnwrap(queue.makeCommandBuffer())
                    let compute = try XCTUnwrap(command.makeComputeCommandEncoder())
                    compute.setComputePipelineState(pipeline)
                    compute.setResource(bindings, index: 0)
                    let push: [UInt32] = [10, 0, 0, 0, 20]
                    compute.pushConstant(stages: .compute, offset: 16, data: push.withUnsafeBytes { Data($0) })
                    compute.dispatch(numGroupX: 1, numGroupY: 1, numGroupZ: 1)
                    compute.endEncoding()
                    try submit(command)
                    let expression = (base + 1) * (name == "main" ? 1 : 2)
                    let width = fixture == "workgroup" ? base + 1 : expression
                    let value = expression * 100 + (name == "main" ? 30 : 20)
                    XCTAssertEqual(Array(UnsafeBufferPointer(start: words, count: 64)),
                                   (0..<64).map { $0 < width ? value + UInt32($0) : 0xdeadbeef },
                                   "\(fixture)/\(name), base \(base)")
                }
            }
            XCTAssertEqual(entries.first { $0.name == "main" }?.threadgroupSize.x, 3)
            XCTAssertEqual(entries.first { $0.name == "twice" }?.threadgroupSize.x,
                           fixture == "workgroup" ? 3 : 6)
        }
    }

    private func validateSpecializedArrayLayouts(_ device: GraphicsDevice) throws {
        let queue = try XCTUnwrap(device.makeCommandQueue(flags: .compute))
        for swapped in [false, true] {
            let source = try shader("array_layouts", swapped: swapped)
            let module = try XCTUnwrap(device.makeShaderModule(from: source))
            XCTAssertNil(module.makeFunction(name: "main", stage: .compute,
                                              constantValues: [sizeConstant(0)]))
            XCTAssertNil(module.makeFunction(name: "main", stage: .compute,
                                              constantValues: [sizeConstant(.max)]))
            XCTAssertNil(module.makeFunction(name: "main", stage: .compute, constantValues: [
                .init(type: .uint, data: Data(), index: 7, size: 4)]))
            // Keep differently specialized functions alive together, then use
            // each snapshot after the module has created all the others.
            let functions = try [2, 4, 1, 2].map { count in
                let constants = count == 2 ? [] : [sizeConstant(UInt32(count))]
                let function = try XCTUnwrap(module.makeFunction(name: "main", stage: .compute,
                                                                 constantValues: constants))
                return (count, function)
            }
            for (count, function) in functions {
                var reflection = PipelineReflection()
                let pipeline = try XCTUnwrap(device.makeComputePipelineState(
                    descriptor: .init(computeFunction: function), reflection: &reflection))
                let resource = try XCTUnwrap(reflection.resources.first { $0.binding == 0 })
                XCTAssertEqual(resource.count, count)
                XCTAssertEqual(resource.members.first?.count, count + 1)
                XCTAssertEqual(resource.members.first?.size, (count + 1) * 4)
                XCTAssertEqual(resource.bufferTypeInfo?.size, (count + 1) * 4)
                XCTAssertEqual(reflection.resources.first { $0.binding == 1 }?.count, 1)
                XCTAssertEqual(reflection.pushConstantLayouts.first?.offset, 0)
                XCTAssertEqual(reflection.pushConstantLayouts.first?.size, count * 4)
                XCTAssertEqual(reflection.pushConstantLayouts.first?.members.first?.count, count)
                let buffers = try (0...count).map { _ in
                    try XCTUnwrap(device.makeBuffer(length: 256, storageMode: .shared,
                                                   cpuCacheMode: .defaultCache))
                }
                for buffer in buffers {
                    try XCTUnwrap(buffer.contents()).assumingMemoryBound(to: UInt32.self)
                        .initialize(repeating: 0xdeadbeef, count: 64)
                    buffer.flush()
                }
                let bindings = try XCTUnwrap(device.makeShaderBindingSet(layout: .init(bindings: [
                    .init(binding: 0, type: .storageBuffer, arrayLength: resource.count),
                    .init(binding: 1, type: .storageBuffer, arrayLength: 1)])))
                bindings.setBufferArray(buffers.prefix(count).map {
                    .init(buffer: $0, offset: 0, length: 256)
                }, binding: 0)
                bindings.setBuffer(buffers[count], offset: 0, length: 256, binding: 1)
                let command = try XCTUnwrap(queue.makeCommandBuffer())
                let compute = try XCTUnwrap(command.makeComputeCommandEncoder())
                compute.setComputePipelineState(pipeline)
                compute.setResource(bindings, index: 0)
                let parameters = (0..<count).map { UInt32(100 + $0) }
                compute.pushConstant(stages: .compute, offset: 0,
                                     data: parameters.withUnsafeBytes { Data($0) })
                compute.dispatch(numGroupX: 1, numGroupY: 1, numGroupZ: 1)
                compute.endEncoding()
                try submit(command)
                for (index, buffer) in buffers.enumerated() {
                    let words = try XCTUnwrap(buffer.contents()).assumingMemoryBound(to: UInt32.self)
                    let expected: [UInt32] = (0..<64).map { word in
                        if index == count - 1 && word == count {
                            return UInt32(count * 10) + parameters[count - 1]
                        }
                        if index == count && word == 0 { return UInt32(count) }
                        return 0xdeadbeef
                    }
                    XCTAssertEqual(Array(UnsafeBufferPointer(start: words, count: 64)), expected,
                                   "array count \(count), buffer \(index), swapped \(swapped)")
                }
            }
            XCTAssertEqual(source.resources.first?.count, 2)
            XCTAssertEqual(source.resources.first?.members.first?.count, 3)
            XCTAssertEqual(source.pushConstantLayouts.first?.size, 8)
        }
    }

    private func validateArrayLengths(_ device: GraphicsDevice, swapped: Bool) throws {
        let source = try shader("arrays", swapped: swapped)
        let module = try XCTUnwrap(device.makeShaderModule(from: source))
        let function = try XCTUnwrap(module.makeFunction(name: "main", stage: .compute))
        var reflection = PipelineReflection()
        let pipeline = try XCTUnwrap(device.makeComputePipelineState(
            descriptor: .init(computeFunction: function), reflection: &reflection))
        XCTAssertEqual(reflection.resources.first?.count, 2)
        let buffers = try (0..<2).map { _ in
            try XCTUnwrap(device.makeBuffer(length: 256, storageMode: .shared, cpuCacheMode: .defaultCache))
        }
        for buffer in buffers {
            try XCTUnwrap(buffer.contents()).assumingMemoryBound(to: UInt32.self)
                .initialize(repeating: 0xdeadbeef, count: 64)
            buffer.flush()
        }
        let bindings = try XCTUnwrap(device.makeShaderBindingSet(layout: .init(bindings: [
            .init(binding: 0, type: .storageBuffer, arrayLength: source.descriptors[0].count)])))
        bindings.setBufferArray(buffers.map { .init(buffer: $0, offset: 0, length: 256) }, binding: 0)
        let queue = try XCTUnwrap(device.makeCommandQueue(flags: .compute))
        let command = try XCTUnwrap(queue.makeCommandBuffer())
        let compute = try XCTUnwrap(command.makeComputeCommandEncoder())
        compute.setComputePipelineState(pipeline)
        compute.setResource(bindings, index: 0)
        compute.dispatch(numGroupX: 1, numGroupY: 1, numGroupZ: 1)
        compute.endEncoding()
        try submit(command)
        for (index, buffer) in buffers.enumerated() {
            let words = try XCTUnwrap(buffer.contents()).assumingMemoryBound(to: UInt32.self)
            XCTAssertEqual(Array(UnsafeBufferPointer(start: words, count: 64)),
                           (0..<64).map { index == 1 && $0 == 2 ? 23 : 0xdeadbeef })
        }
    }

    private func submit(_ command: CommandBuffer) throws {
        let completed = DispatchSemaphore(value: 0)
        command.addCompletedHandler { _ in completed.signal() }
        XCTAssertNoThrow(try command.commit())
        XCTAssertEqual(completed.wait(timeout: .now() + 30), .success)
    }
}

private extension ShaderEntryPointTests {
    // The expressions fixture with size = base / zero.
    static let invalidExpression = "AwIjBwAGAQAAAAcALwAAAAAAAAARAAIAAQAAAA4AAwAAAAAAAQAAAA8ACAAFAAAAAQAAAG1haW4AAAAAAgAAAAMAAAAEAAAADwAIAAUAAAAFAAAAdHdpY2UAAAACAAAAAwAAAAQAAABLAQYAAQAAACYAAAAGAAAABwAAAAcAAABLAQYABQAAACYAAAAIAAAABwAAAAcAAAAFAAQAAwAAAG91dHB1dAAARwAEAAkAAAABAAAABwAAAEcABAACAAAACwAAAB0AAABHAAQACgAAAAYAAAAEAAAARwADAAsAAAACAAAASAAFAAsAAAAAAAAAIwAAAAAAAABHAAQAAwAAACIAAAAAAAAARwAEAAMAAAAhAAAAAAAAAEcAAwAMAAAAAgAAAEgABQAMAAAAAAAAACMAAAAQAAAASAAFAAwAAAABAAAAIwAAACAAAAATAAIADQAAACEAAwAOAAAADQAAABUABAAPAAAAIAAAAAAAAAArAAQADwAAABAAAAAAAAAAKwAEAA8AAAAHAAAAAQAAACsABAAPAAAAEQAAAAIAAAArAAQADwAAABIAAABkAAAAMgAEAA8AAAAJAAAAAgAAADQABgAPAAAABgAAAIYAAAAJAAAAEAAAADQABgAPAAAACAAAAIQAAAAGAAAAEQAAAB0AAwAKAAAADwAAAB4AAwALAAAACgAAAB4ABAAMAAAADwAAAA8AAAAhAAMAEwAAAAwAAAAgAAQAFAAAAAEAAAAPAAAAIAAEABUAAAAMAAAACwAAACAABAAWAAAADAAAAA8AAAAgAAQAFwAAAAkAAAAMAAAAIAAEABgAAAAJAAAADwAAADsABAAUAAAAAgAAAAEAAAA7AAQAFQAAAAMAAAAMAAAAOwAEABcAAAAEAAAACQAAADYABQAMAAAAGQAAAAAAAAATAAAA+AACABoAAAA9AAQADAAAABsAAAAEAAAA/gACABsAAAA4AAEANgAFAA0AAAABAAAAAAAAAA4AAAD4AAIAHAAAADkABAAMAAAAHQAAABkAAABRAAUADwAAAB4AAAAdAAAAAAAAAEEABQAYAAAAHwAAAAQAAAAHAAAAPQAEAA8AAAAgAAAAHwAAAIAABQAPAAAAIQAAAB4AAAAgAAAAPQAEAA8AAAAiAAAAAgAAAIQABQAPAAAAIwAAAAYAAAASAAAAgAAFAA8AAAAkAAAAIwAAACEAAACAAAUADwAAACUAAAAkAAAAIgAAAEEABgAWAAAAJgAAAAMAAAAQAAAAIgAAAD4AAwAmAAAAJQAAAP0AAQA4AAEANgAFAA0AAAAFAAAAAAAAAA4AAAD4AAIAJwAAAEEABQAYAAAAKAAAAAQAAAAHAAAAPQAEAA8AAAApAAAAKAAAAD0ABAAPAAAAKgAAAAIAAACEAAUADwAAACsAAAAIAAAAEgAAAIAABQAPAAAALAAAACsAAAApAAAAgAAFAA8AAAAtAAAALAAAACoAAABBAAYAFgAAAC4AAAADAAAAEAAAACoAAAA+AAMALgAAAC0AAAD9AAEAOAABAA=="

    // Assembled with spirv-as --target-env vulkan1.3; spirv-val accepts all modules.
    // array_layouts uses SpecId 7 (N, default 2) for blocks[N], each block's
    // values[N + 1], and push values[N]. It writes the last block element and
    // a later buffer binding, exercising MSL slot shifts as N changes.
    static let fixtures: [String: String] = [
        "array_layouts": "AwIjBwAGAQALAA0AJQAAAAAAAAARAAIAAQAAAAsABgABAAAAR0xTTC5zdGQuNDUwAAAAAA4AAwAAAAAAAQAAAA8ACAAFAAAABAAAAG1haW4AAAAADgAAABcAAAAhAAAAEAAGAAQAAAARAAAAAQAAAAEAAAABAAAAAwADAAIAAADCAQAABAAKAEdMX0dPT0dMRV9jcHBfc3R5bGVfbGluZV9kaXJlY3RpdmUAAAQACABHTF9HT09HTEVfaW5jbHVkZV9kaXJlY3RpdmUABQAEAAQAAABtYWluAAAAAAUAAwAHAAAATgAAAAUABAALAAAAQmxvY2sAAAAGAAUACwAAAAAAAAB2YWx1ZXMAAAUABAAOAAAAYmxvY2tzAAAFAAUAFQAAAFBhcmFtZXRlcnMAAAYABQAVAAAAAAAAAHZhbHVlcwAABQAFABcAAABwYXJhbWV0ZXJzAAAFAAQAHwAAAFN1bW1hcnkABgAFAB8AAAAAAAAAdmFsdWUAAAAFAAQAIQAAAHN1bW1hcnkARwAEAAcAAAABAAAABwAAAEcABAAKAAAABgAAAAQAAABHAAMACwAAAAIAAABIAAUACwAAAAAAAAAjAAAAAAAAAEcABAAOAAAAIQAAAAAAAABHAAQADgAAACIAAAAAAAAARwAEABQAAAAGAAAABAAAAEcAAwAVAAAAAgAAAEgABQAVAAAAAAAAACMAAAAAAAAARwADAB8AAAACAAAASAAFAB8AAAAAAAAAIwAAAAAAAABHAAQAIQAAACEAAAABAAAARwAEACEAAAAiAAAAAAAAABMAAgACAAAAIQADAAMAAAACAAAAFQAEAAYAAAAgAAAAAAAAADIABAAGAAAABwAAAAIAAAArAAQABgAAAAgAAAABAAAANAAGAAYAAAAJAAAAgAAAAAcAAAAIAAAAHAAEAAoAAAAGAAAACQAAAB4AAwALAAAACgAAABwABAAMAAAACwAAAAcAAAAgAAQADQAAAAwAAAAMAAAAOwAEAA0AAAAOAAAADAAAADQABgAGAAAADwAAAIIAAAAHAAAACAAAABUABAAQAAAAIAAAAAEAAAArAAQAEAAAABEAAAAAAAAAKwAEAAYAAAASAAAACgAAADQABgAGAAAAEwAAAIQAAAAHAAAAEgAAABwABAAUAAAABgAAAAcAAAAeAAMAFQAAABQAAAAgAAQAFgAAAAkAAAAVAAAAOwAEABYAAAAXAAAACQAAADQABgAGAAAAGAAAAIIAAAAHAAAACAAAACAABAAZAAAACQAAAAYAAAAgAAQAHQAAAAwAAAAGAAAAHgADAB8AAAAGAAAAIAAEACAAAAAMAAAAHwAAADsABAAgAAAAIQAAAAwAAAAXAAQAIwAAAAYAAAADAAAALAAGACMAAAAkAAAACAAAAAgAAAAIAAAANgAFAAIAAAAEAAAAAAAAAAMAAAD4AAIABQAAAEEABgAZAAAAGgAAABcAAAARAAAAGAAAAD0ABAAGAAAAGwAAABoAAACAAAUABgAAABwAAAATAAAAGwAAAEEABwAdAAAAHgAAAA4AAAAPAAAAEQAAAAcAAAA+AAMAHgAAABwAAABBAAUAHQAAACIAAAAhAAAAEQAAAD4AAwAiAAAABwAAAP0AAQA4AAEA",
        "aliases": "AwIjBwAGAQAAAAcAJAAAAAAAAAARAAIAAQAAAA4AAwAAAAAAAQAAAA8ACAAFAAAAAQAAAHMAAAACAAAAAwAAAAQAAAAFAAAADwAHAAUAAAAGAAAAb3RoZXIAAAACAAAAAwAAAA8ADQAFAAAAAQAAAGFsaWFzX3dpdGhfYV9sb25nX25hbWUAAAIAAAADAAAABAAAAAcAAAAPAAgABQAAAAYAAABvdGhlcl9hbGlhcwACAAAAAwAAAEsBBgABAAAAJgAAAAgAAAAJAAAACQAAABAABgAGAAAAEQAAAAEAAAABAAAAAQAAAAUABAADAAAAb3V0cHV0AAAFAAQABQAAAHVudXNlZEEABQAEAAcAAAB1bnVzZWRCAAUABAAKAAAAb3V0c2lkZQAFAAUABAAAAHBhcmFtZXRlcnMAAEcABAACAAAACwAAAB0AAABHAAQACAAAAAEAAAAHAAAARwAEAAsAAAAGAAAABAAAAEcAAwAMAAAAAgAAAEgABQAMAAAAAAAAACMAAAAAAAAARwAEAAMAAAAiAAAAAAAAAEcABAADAAAAIQAAAAAAAABHAAQABQAAACIAAAAAAAAARwAEAAUAAAAhAAAAAQAAAEcABAAHAAAAIgAAAAAAAABHAAQABwAAACEAAAACAAAARwAEAAoAAAAiAAAAAAAAAEcABAAKAAAAIQAAAAMAAABHAAMADQAAAAIAAABIAAUADQAAAAAAAAAjAAAAEAAAABMAAgAOAAAAIQADAA8AAAAOAAAAFQAEABAAAAAgAAAAAAAAACsABAAQAAAAEQAAAAAAAAArAAQAEAAAAAkAAAABAAAAKwAEABAAAAASAAAAZAAAACsABAAQAAAAEwAAAMgAAAAyAAQAEAAAAAgAAAACAAAAHQADAAsAAAAQAAAAHgADAAwAAAALAAAAHgADAA0AAAAQAAAAIAAEABQAAAABAAAAEAAAACAABAAVAAAADAAAAAwAAAAgAAQAFgAAAAwAAAAQAAAAIAAEABcAAAAJAAAADQAAACAABAAYAAAACQAAABAAAAA7AAQAFAAAAAIAAAABAAAAOwAEABUAAAADAAAADAAAADsABAAVAAAABQAAAAwAAAA7AAQAFQAAAAcAAAAMAAAAOwAEABUAAAAKAAAADAAAADsABAAXAAAABAAAAAkAAAA2AAUADgAAAAEAAAAAAAAADwAAAPgAAgAZAAAAPQAEABAAAAAaAAAAAgAAAEEABQAYAAAAGwAAAAQAAAARAAAAPQAEABAAAAAcAAAAGwAAAIAABQAQAAAAHQAAABIAAAAcAAAAgAAFABAAAAAeAAAAHQAAABoAAABBAAYAFgAAAB8AAAADAAAAEQAAABoAAAA+AAMAHwAAAB4AAAD9AAEAOAABADYABQAOAAAABgAAAAAAAAAPAAAA+AACACAAAAA9AAQAEAAAACEAAAACAAAAgAAFABAAAAAiAAAAEwAAACEAAABBAAYAFgAAACMAAAADAAAAEQAAACEAAAA+AAMAIwAAACIAAAD9AAEAOAABAA==",
        "zero_local_size": "AwIjBwAGAQAAAAcAHQAAAAAAAAARAAIAAQAAAA4AAwAAAAAAAQAAAA8ABwAFAAAAAQAAAG1haW4AAAAAAgAAAAMAAABLAQYAAQAAACYAAAAEAAAABQAAAAYAAABHAAQABAAAAAEAAAAHAAAARwAEAAUAAAABAAAACAAAAEcABAAGAAAAAQAAAAkAAABHAAQAAgAAAAsAAAAcAAAARwAEAAcAAAAGAAAABAAAAEcAAwAIAAAAAgAAAEgABQAIAAAAAAAAACMAAAAAAAAARwAEAAMAAAAiAAAAAAAAAEcABAADAAAAIQAAAAAAAAATAAIACQAAACEAAwAKAAAACQAAABUABAALAAAAIAAAAAAAAAAXAAQADAAAAAsAAAADAAAAKwAEAAsAAAANAAAAAAAAACsABAALAAAADgAAAOgDAAAyAAQACwAAAAQAAAAAAAAAMgAEAAsAAAAFAAAAAQAAADIABAALAAAABgAAAAEAAAAdAAMABwAAAAsAAAAeAAMACAAAAAcAAAAgAAQADwAAAAEAAAAMAAAAIAAEABAAAAAMAAAACAAAACAABAARAAAADAAAAAsAAAA7AAQADwAAAAIAAAABAAAAOwAEABAAAAADAAAADAAAADYABQAJAAAAAQAAAAAAAAAKAAAA+AACABIAAAA9AAQADAAAABMAAAACAAAAUQAFAAsAAAAUAAAAEwAAAAAAAABRAAUACwAAABUAAAATAAAAAQAAAFEABQALAAAAFgAAABMAAAACAAAAhAAFAAsAAAAXAAAAFgAAAAUAAACAAAUACwAAABgAAAAXAAAAFQAAAIQABQALAAAAGQAAABgAAAAEAAAAgAAFAAsAAAAaAAAAGQAAABQAAACAAAUACwAAABsAAAAOAAAAGgAAAEEABgARAAAAHAAAAAMAAAANAAAAGgAAAD4AAwAcAAAAGwAAAP0AAQA4AAEA",
        "zero_local_expression": "AwIjBwAGAQAAAAcAHgAAAAAAAAARAAIAAQAAAA4AAwAAAAAAAQAAAA8ABwAFAAAAAQAAAG1haW4AAAAAAgAAAAMAAABLAQYAAQAAACYAAAAEAAAABQAAAAYAAABHAAQABwAAAAEAAAAHAAAARwAEAAUAAAABAAAACAAAAEcABAAGAAAAAQAAAAkAAABHAAQAAgAAAAsAAAAcAAAARwAEAAgAAAAGAAAABAAAAEcAAwAJAAAAAgAAAEgABQAJAAAAAAAAACMAAAAAAAAARwAEAAMAAAAiAAAAAAAAAEcABAADAAAAIQAAAAAAAAATAAIACgAAACEAAwALAAAACgAAABUABAAMAAAAIAAAAAAAAAAXAAQADQAAAAwAAAADAAAAKwAEAAwAAAAOAAAAAAAAACsABAAMAAAADwAAAOgDAAAyAAQADAAAAAcAAAAAAAAAMgAEAAwAAAAFAAAAAQAAADIABAAMAAAABgAAAAEAAAA0AAYADAAAAAQAAACAAAAABwAAAA4AAAAdAAMACAAAAAwAAAAeAAMACQAAAAgAAAAgAAQAEAAAAAEAAAANAAAAIAAEABEAAAAMAAAACQAAACAABAASAAAADAAAAAwAAAA7AAQAEAAAAAIAAAABAAAAOwAEABEAAAADAAAADAAAADYABQAKAAAAAQAAAAAAAAALAAAA+AACABMAAAA9AAQADQAAABQAAAACAAAAUQAFAAwAAAAVAAAAFAAAAAAAAABRAAUADAAAABYAAAAUAAAAAQAAAFEABQAMAAAAFwAAABQAAAACAAAAhAAFAAwAAAAYAAAAFwAAAAUAAACAAAUADAAAABkAAAAYAAAAFgAAAIQABQAMAAAAGgAAABkAAAAEAAAAgAAFAAwAAAAbAAAAGgAAABUAAACAAAUADAAAABwAAAAPAAAAGwAAAEEABgASAAAAHQAAAAMAAAAOAAAAGwAAAD4AAwAdAAAAHAAAAP0AAQA4AAEA",
        "zero_workgroup": "AwIjBwAGAQAAAAcAHgAAAAAAAAARAAIAAQAAAA4AAwAAAAAAAQAAAA8ABwAFAAAAAQAAAG1haW4AAAAAAgAAAAMAAAAQAAYAAQAAABEAAAABAAAAAQAAAAEAAABHAAQABAAAAAEAAAAHAAAARwAEAAUAAAABAAAACAAAAEcABAAGAAAAAQAAAAkAAABHAAQABwAAAAsAAAAZAAAARwAEAAIAAAALAAAAHAAAAEcABAAIAAAABgAAAAQAAABHAAMACQAAAAIAAABIAAUACQAAAAAAAAAjAAAAAAAAAEcABAADAAAAIgAAAAAAAABHAAQAAwAAACEAAAAAAAAAEwACAAoAAAAhAAMACwAAAAoAAAAVAAQADAAAACAAAAAAAAAAFwAEAA0AAAAMAAAAAwAAACsABAAMAAAADgAAAAAAAAArAAQADAAAAA8AAADoAwAAMgAEAAwAAAAEAAAAAAAAADIABAAMAAAABQAAAAEAAAAyAAQADAAAAAYAAAABAAAAMwAGAA0AAAAHAAAABAAAAAUAAAAGAAAAHQADAAgAAAAMAAAAHgADAAkAAAAIAAAAIAAEABAAAAABAAAADQAAACAABAARAAAADAAAAAkAAAAgAAQAEgAAAAwAAAAMAAAAOwAEABAAAAACAAAAAQAAADsABAARAAAAAwAAAAwAAAA2AAUACgAAAAEAAAAAAAAACwAAAPgAAgATAAAAPQAEAA0AAAAUAAAAAgAAAFEABQAMAAAAFQAAABQAAAAAAAAAUQAFAAwAAAAWAAAAFAAAAAEAAABRAAUADAAAABcAAAAUAAAAAgAAAIQABQAMAAAAGAAAABcAAAAFAAAAgAAFAAwAAAAZAAAAGAAAABYAAACEAAUADAAAABoAAAAZAAAABAAAAIAABQAMAAAAGwAAABoAAAAVAAAAgAAFAAwAAAAcAAAADwAAABsAAABBAAYAEgAAAB0AAAADAAAADgAAABsAAAA+AAMAHQAAABwAAAD9AAEAOAABAA==",
        "vector_workgroup_composite": "AwIjBwAGAQAAAAcAPwAAAAAAAAARAAIAAQAAAA4AAwAAAAAAAQAAAA8ACAAFAAAAAQAAAG1haW4AAAAAAgAAAAMAAAAEAAAADwAIAAUAAAAFAAAAdHdpY2UAAAACAAAAAwAAAAQAAAAQAAYAAQAAABEAAAABAAAAAQAAAAEAAAAQAAYABQAAABEAAAABAAAAAQAAAAEAAAAFAAQAAwAAAG91dHB1dAAARwAEAAYAAAABAAAABwAAAEcABAAHAAAACwAAABkAAABHAAQAAgAAAAsAAAAdAAAARwAEAAgAAAAGAAAABAAAAEcAAwAJAAAAAgAAAEgABQAJAAAAAAAAACMAAAAAAAAARwAEAAMAAAAiAAAAAAAAAEcABAADAAAAIQAAAAAAAABHAAMACgAAAAIAAABIAAUACgAAAAAAAAAjAAAAEAAAAEgABQAKAAAAAQAAACMAAAAgAAAAEwACAAsAAAAhAAMADAAAAAsAAAAVAAQADQAAACAAAAAAAAAAKwAEAA0AAAAOAAAAAAAAACsABAANAAAADwAAAAEAAAArAAQADQAAABAAAAACAAAAKwAEAA0AAAARAAAAZAAAADIABAANAAAABgAAAAIAAAAXAAQAEgAAAA0AAAADAAAAFAACABMAAAAXAAQAFAAAABMAAAADAAAAKQADABMAAAAVAAAAKgADABMAAAAWAAAALAAGABQAAAAXAAAAFQAAABUAAAAWAAAAMwAGABIAAAAYAAAABgAAAA8AAAAPAAAALAAGABIAAAAZAAAADwAAAA8AAAAPAAAANAAGABIAAAAaAAAAgAAAABgAAAAZAAAANAAHABIAAAAbAAAAUgAAAAYAAAAaAAAAAgAAADQACQASAAAAHAAAAE8AAAAbAAAAGQAAAAIAAAAAAAAABAAAADQABwASAAAABwAAAKkAAAAXAAAAHAAAABkAAAAeAAQAHQAAAA0AAAASAAAAMwAFAB0AAAAeAAAADwAAAAcAAAAcAAQAHwAAAB0AAAAQAAAAMwAFAB8AAAAgAAAAHgAAAB4AAAA0AAgADQAAACEAAABRAAAAIAAAAAEAAAABAAAAAQAAADQABgANAAAAIgAAAIQAAAAhAAAAEAAAAB0AAwAIAAAADQAAAB4AAwAJAAAACAAAAB4ABAAKAAAADQAAAA0AAAAhAAMAIwAAAAoAAAAgAAQAJAAAAAEAAAANAAAAIAAEACUAAAAMAAAACQAAACAABAAmAAAADAAAAA0AAAAgAAQAJwAAAAkAAAAKAAAAIAAEACgAAAAJAAAADQAAADsABAAkAAAAAgAAAAEAAAA7AAQAJQAAAAMAAAAMAAAAOwAEACcAAAAEAAAACQAAADYABQAKAAAAKQAAAAAAAAAjAAAA+AACACoAAAA9AAQACgAAACsAAAAEAAAA/gACACsAAAA4AAEANgAFAAsAAAABAAAAAAAAAAwAAAD4AAIALAAAADkABAAKAAAALQAAACkAAABRAAUADQAAAC4AAAAtAAAAAAAAAEEABQAoAAAALwAAAAQAAAAPAAAAPQAEAA0AAAAwAAAALwAAAIAABQANAAAAMQAAAC4AAAAwAAAAPQAEAA0AAAAyAAAAAgAAAIQABQANAAAAMwAAACEAAAARAAAAgAAFAA0AAAA0AAAAMwAAADEAAACAAAUADQAAADUAAAA0AAAAMgAAAEEABgAmAAAANgAAAAMAAAAOAAAAMgAAAD4AAwA2AAAANQAAAP0AAQA4AAEANgAFAAsAAAAFAAAAAAAAAAwAAAD4AAIANwAAAEEABQAoAAAAOAAAAAQAAAAPAAAAPQAEAA0AAAA5AAAAOAAAAD0ABAANAAAAOgAAAAIAAACEAAUADQAAADsAAAAiAAAAEQAAAIAABQANAAAAPAAAADsAAAA5AAAAgAAFAA0AAAA9AAAAPAAAADoAAABBAAYAJgAAAD4AAAADAAAADgAAADoAAAA+AAMAPgAAAD0AAAD9AAEAOAABAA==",
        "vector_gpu": "AwIjBwAGAQAAAAcAOwAAAAAAAAARAAIAAQAAAA4AAwAAAAAAAQAAAA8ACAAFAAAAAQAAAG1haW4AAAAAAgAAAAMAAAAEAAAADwAIAAUAAAAFAAAAdHdpY2UAAAACAAAAAwAAAAQAAABLAQYAAQAAACYAAAAGAAAABwAAAAcAAABLAQYABQAAACYAAAAIAAAABwAAAAcAAAAFAAQAAwAAAG91dHB1dAAARwAEAAkAAAABAAAABwAAAEcABAACAAAACwAAAB0AAABHAAQACgAAAAYAAAAEAAAARwADAAsAAAACAAAASAAFAAsAAAAAAAAAIwAAAAAAAABHAAQAAwAAACIAAAAAAAAARwAEAAMAAAAhAAAAAAAAAEcAAwAMAAAAAgAAAEgABQAMAAAAAAAAACMAAAAQAAAASAAFAAwAAAABAAAAIwAAACAAAAATAAIADQAAACEAAwAOAAAADQAAABUABAAPAAAAIAAAAAAAAAArAAQADwAAABAAAAAAAAAAKwAEAA8AAAAHAAAAAQAAACsABAAPAAAAEQAAAAIAAAArAAQADwAAABIAAABkAAAAMgAEAA8AAAAJAAAAAgAAABcABAATAAAADwAAAAMAAAAUAAIAFAAAABcABAAVAAAAFAAAAAMAAAApAAMAFAAAABYAAAAqAAMAFAAAABcAAAAsAAYAFQAAABgAAAAXAAAAFgAAABcAAAAzAAYAEwAAABkAAAAJAAAABwAAAAcAAAAsAAYAEwAAABoAAAAHAAAABwAAAAcAAAA0AAcAEwAAABsAAABSAAAACQAAABkAAAACAAAANAAGABMAAAAcAAAAgAAAABsAAAAaAAAANAAJABMAAAAdAAAATwAAABwAAAAaAAAAAgAAAAAAAAAEAAAANAAHABMAAAAeAAAAqQAAABgAAAAdAAAAGgAAADQABgAPAAAABgAAAFEAAAAeAAAAAQAAADQABgAPAAAACAAAAIQAAAAGAAAAEQAAAB0AAwAKAAAADwAAAB4AAwALAAAACgAAAB4ABAAMAAAADwAAAA8AAAAhAAMAHwAAAAwAAAAgAAQAIAAAAAEAAAAPAAAAIAAEACEAAAAMAAAACwAAACAABAAiAAAADAAAAA8AAAAgAAQAIwAAAAkAAAAMAAAAIAAEACQAAAAJAAAADwAAADsABAAgAAAAAgAAAAEAAAA7AAQAIQAAAAMAAAAMAAAAOwAEACMAAAAEAAAACQAAADYABQAMAAAAJQAAAAAAAAAfAAAA+AACACYAAAA9AAQADAAAACcAAAAEAAAA/gACACcAAAA4AAEANgAFAA0AAAABAAAAAAAAAA4AAAD4AAIAKAAAADkABAAMAAAAKQAAACUAAABRAAUADwAAACoAAAApAAAAAAAAAEEABQAkAAAAKwAAAAQAAAAHAAAAPQAEAA8AAAAsAAAAKwAAAIAABQAPAAAALQAAACoAAAAsAAAAPQAEAA8AAAAuAAAAAgAAAIQABQAPAAAALwAAAAYAAAASAAAAgAAFAA8AAAAwAAAALwAAAC0AAACAAAUADwAAADEAAAAwAAAALgAAAEEABgAiAAAAMgAAAAMAAAAQAAAALgAAAD4AAwAyAAAAMQAAAP0AAQA4AAEANgAFAA0AAAAFAAAAAAAAAA4AAAD4AAIAMwAAAEEABQAkAAAANAAAAAQAAAAHAAAAPQAEAA8AAAA1AAAANAAAAD0ABAAPAAAANgAAAAIAAACEAAUADwAAADcAAAAIAAAAEgAAAIAABQAPAAAAOAAAADcAAAA1AAAAgAAFAA8AAAA5AAAAOAAAADYAAABBAAYAIgAAADoAAAADAAAAEAAAADYAAAA+AAMAOgAAADkAAAD9AAEAOAABAA==",
        "vector_expressions": "AwIjBwAGAQAAAAcAPwAAAAAAAAARAAIAAQAAAA4AAwAAAAAAAQAAAA8ACAAFAAAAAQAAAG1haW4AAAAAAgAAAAMAAAAEAAAADwAIAAUAAAAFAAAAdHdpY2UAAAACAAAAAwAAAAQAAABLAQYAAQAAACYAAAAGAAAABwAAAAcAAABLAQYABQAAACYAAAAIAAAABwAAAAcAAAAFAAQAAwAAAG91dHB1dAAARwAEAAkAAAABAAAABwAAAEcABAACAAAACwAAAB0AAABHAAQACgAAAAYAAAAEAAAARwADAAsAAAACAAAASAAFAAsAAAAAAAAAIwAAAAAAAABHAAQAAwAAACIAAAAAAAAARwAEAAMAAAAhAAAAAAAAAEcAAwAMAAAAAgAAAEgABQAMAAAAAAAAACMAAAAQAAAASAAFAAwAAAABAAAAIwAAACAAAAATAAIADQAAACEAAwAOAAAADQAAABUABAAPAAAAIAAAAAAAAAArAAQADwAAABAAAAAAAAAAKwAEAA8AAAAHAAAAAQAAACsABAAPAAAAEQAAAAIAAAArAAQADwAAABIAAABkAAAAMgAEAA8AAAAJAAAAAgAAABcABAATAAAADwAAAAMAAAAUAAIAFAAAABcABAAVAAAAFAAAAAMAAAApAAMAFAAAABYAAAAqAAMAFAAAABcAAAAsAAYAFQAAABgAAAAXAAAAFgAAABcAAAAzAAYAEwAAABkAAAAJAAAABwAAAAcAAAAsAAYAEwAAABoAAAAHAAAABwAAAAcAAAA0AAYAEwAAABsAAACAAAAAGQAAABoAAAA0AAcAEwAAABwAAABSAAAACQAAABsAAAACAAAANAAJABMAAAAdAAAATwAAABwAAAAaAAAAAgAAAAAAAAAEAAAANAAHABMAAAAeAAAAqQAAABgAAAAdAAAAGgAAAB4ABAAfAAAADwAAABMAAAAzAAUAHwAAACAAAAAHAAAAHgAAABwABAAhAAAAHwAAABEAAAAzAAUAIQAAACIAAAAgAAAAIAAAADQACAAPAAAABgAAAFEAAAAiAAAAAQAAAAEAAAABAAAANAAGAA8AAAAIAAAAhAAAAAYAAAARAAAAHQADAAoAAAAPAAAAHgADAAsAAAAKAAAAHgAEAAwAAAAPAAAADwAAACEAAwAjAAAADAAAACAABAAkAAAAAQAAAA8AAAAgAAQAJQAAAAwAAAALAAAAIAAEACYAAAAMAAAADwAAACAABAAnAAAACQAAAAwAAAAgAAQAKAAAAAkAAAAPAAAAOwAEACQAAAACAAAAAQAAADsABAAlAAAAAwAAAAwAAAA7AAQAJwAAAAQAAAAJAAAANgAFAAwAAAApAAAAAAAAACMAAAD4AAIAKgAAAD0ABAAMAAAAKwAAAAQAAAD+AAIAKwAAADgAAQA2AAUADQAAAAEAAAAAAAAADgAAAPgAAgAsAAAAOQAEAAwAAAAtAAAAKQAAAFEABQAPAAAALgAAAC0AAAAAAAAAQQAFACgAAAAvAAAABAAAAAcAAAA9AAQADwAAADAAAAAvAAAAgAAFAA8AAAAxAAAALgAAADAAAAA9AAQADwAAADIAAAACAAAAhAAFAA8AAAAzAAAABgAAABIAAACAAAUADwAAADQAAAAzAAAAMQAAAIAABQAPAAAANQAAADQAAAAyAAAAQQAGACYAAAA2AAAAAwAAABAAAAAyAAAAPgADADYAAAA1AAAA/QABADgAAQA2AAUADQAAAAUAAAAAAAAADgAAAPgAAgA3AAAAQQAFACgAAAA4AAAABAAAAAcAAAA9AAQADwAAADkAAAA4AAAAPQAEAA8AAAA6AAAAAgAAAIQABQAPAAAAOwAAAAgAAAASAAAAgAAFAA8AAAA8AAAAOwAAADkAAACAAAUADwAAAD0AAAA8AAAAOgAAAEEABgAmAAAAPgAAAAMAAAAQAAAAOgAAAD4AAwA+AAAAPQAAAP0AAQA4AAEA",
        "vector_workgroup": "AwIjBwAGAQAAAAcADAAAAAAAAAARAAIAAQAAAA4AAwAAAAAAAQAAAA8ABQAFAAAAAQAAAG1haW4AAAAAEAAGAAEAAAARAAAAAQAAAAEAAAABAAAARwAEAAIAAAALAAAAGQAAABMAAgADAAAAIQADAAQAAAADAAAAFQAEAAUAAAAgAAAAAAAAABcABAAGAAAABQAAAAMAAAArAAQABQAAAAcAAAABAAAAKwAEAAUAAAAIAAAAAgAAACwABgAGAAAACQAAAAcAAAAHAAAABwAAACwABgAGAAAACgAAAAgAAAAHAAAABwAAADQABgAGAAAAAgAAAIAAAAAJAAAACgAAADYABQADAAAAAQAAAAAAAAAEAAAA+AACAAsAAAD9AAEAOAABAA==",

        "expressions": "AwIjBwAGAQAAAAcALwAAAAAAAAARAAIAAQAAAA4AAwAAAAAAAQAAAA8ACAAFAAAAAQAAAG1haW4AAAAAAgAAAAMAAAAEAAAADwAIAAUAAAAFAAAAdHdpY2UAAAACAAAAAwAAAAQAAABLAQYAAQAAACYAAAAGAAAABwAAAAcAAABLAQYABQAAACYAAAAIAAAABwAAAAcAAAAFAAQAAwAAAG91dHB1dAAARwAEAAkAAAABAAAABwAAAEcABAACAAAACwAAAB0AAABHAAQACgAAAAYAAAAEAAAARwADAAsAAAACAAAASAAFAAsAAAAAAAAAIwAAAAAAAABHAAQAAwAAACIAAAAAAAAARwAEAAMAAAAhAAAAAAAAAEcAAwAMAAAAAgAAAEgABQAMAAAAAAAAACMAAAAQAAAASAAFAAwAAAABAAAAIwAAACAAAAATAAIADQAAACEAAwAOAAAADQAAABUABAAPAAAAIAAAAAAAAAArAAQADwAAABAAAAAAAAAAKwAEAA8AAAAHAAAAAQAAACsABAAPAAAAEQAAAAIAAAArAAQADwAAABIAAABkAAAAMgAEAA8AAAAJAAAAAgAAADQABgAPAAAABgAAAIAAAAAJAAAABwAAADQABgAPAAAACAAAAIQAAAAGAAAAEQAAAB0AAwAKAAAADwAAAB4AAwALAAAACgAAAB4ABAAMAAAADwAAAA8AAAAhAAMAEwAAAAwAAAAgAAQAFAAAAAEAAAAPAAAAIAAEABUAAAAMAAAACwAAACAABAAWAAAADAAAAA8AAAAgAAQAFwAAAAkAAAAMAAAAIAAEABgAAAAJAAAADwAAADsABAAUAAAAAgAAAAEAAAA7AAQAFQAAAAMAAAAMAAAAOwAEABcAAAAEAAAACQAAADYABQAMAAAAGQAAAAAAAAATAAAA+AACABoAAAA9AAQADAAAABsAAAAEAAAA/gACABsAAAA4AAEANgAFAA0AAAABAAAAAAAAAA4AAAD4AAIAHAAAADkABAAMAAAAHQAAABkAAABRAAUADwAAAB4AAAAdAAAAAAAAAEEABQAYAAAAHwAAAAQAAAAHAAAAPQAEAA8AAAAgAAAAHwAAAIAABQAPAAAAIQAAAB4AAAAgAAAAPQAEAA8AAAAiAAAAAgAAAIQABQAPAAAAIwAAAAYAAAASAAAAgAAFAA8AAAAkAAAAIwAAACEAAACAAAUADwAAACUAAAAkAAAAIgAAAEEABgAWAAAAJgAAAAMAAAAQAAAAIgAAAD4AAwAmAAAAJQAAAP0AAQA4AAEANgAFAA0AAAAFAAAAAAAAAA4AAAD4AAIAJwAAAEEABQAYAAAAKAAAAAQAAAAHAAAAPQAEAA8AAAApAAAAKAAAAD0ABAAPAAAAKgAAAAIAAACEAAUADwAAACsAAAAIAAAAEgAAAIAABQAPAAAALAAAACsAAAApAAAAgAAFAA8AAAAtAAAALAAAACoAAABBAAYAFgAAAC4AAAADAAAAEAAAACoAAAA+AAMALgAAAC0AAAD9AAEAOAABAA==",
        "workgroup": "AwIjBwAGAQAAAAcAMgAAAAAAAAARAAIAAQAAAA4AAwAAAAAAAQAAAA8ACAAFAAAAAQAAAG1haW4AAAAAAgAAAAMAAAAEAAAADwAIAAUAAAAFAAAAdHdpY2UAAAACAAAAAwAAAAQAAAAQAAYAAQAAABEAAAABAAAAAQAAAAEAAAAQAAYABQAAABEAAAABAAAAAQAAAAEAAAAFAAQAAwAAAG91dHB1dAAARwAEAAYAAAABAAAABwAAAEcABAAHAAAACwAAABkAAABHAAQAAgAAAAsAAAAdAAAARwAEAAgAAAAGAAAABAAAAEcAAwAJAAAAAgAAAEgABQAJAAAAAAAAACMAAAAAAAAARwAEAAMAAAAiAAAAAAAAAEcABAADAAAAIQAAAAAAAABHAAMACgAAAAIAAABIAAUACgAAAAAAAAAjAAAAEAAAAEgABQAKAAAAAQAAACMAAAAgAAAAEwACAAsAAAAhAAMADAAAAAsAAAAVAAQADQAAACAAAAAAAAAAFwAEAA4AAAANAAAAAwAAACsABAANAAAADwAAAAAAAAArAAQADQAAABAAAAABAAAAKwAEAA0AAAARAAAAAgAAACsABAANAAAAEgAAAGQAAAAyAAQADQAAAAYAAAACAAAANAAGAA0AAAATAAAAgAAAAAYAAAAQAAAANAAGAA0AAAAUAAAAhAAAABMAAAARAAAAMwAGAA4AAAAHAAAAEwAAABAAAAAQAAAAHQADAAgAAAANAAAAHgADAAkAAAAIAAAAHgAEAAoAAAANAAAADQAAACEAAwAVAAAACgAAACAABAAWAAAAAQAAAA0AAAAgAAQAFwAAAAwAAAAJAAAAIAAEABgAAAAMAAAADQAAACAABAAZAAAACQAAAAoAAAAgAAQAGgAAAAkAAAANAAAAOwAEABYAAAACAAAAAQAAADsABAAXAAAAAwAAAAwAAAA7AAQAGQAAAAQAAAAJAAAANgAFAAoAAAAbAAAAAAAAABUAAAD4AAIAHAAAAD0ABAAKAAAAHQAAAAQAAAD+AAIAHQAAADgAAQA2AAUACwAAAAEAAAAAAAAADAAAAPgAAgAeAAAAOQAEAAoAAAAfAAAAGwAAAFEABQANAAAAIAAAAB8AAAAAAAAAQQAFABoAAAAhAAAABAAAABAAAAA9AAQADQAAACIAAAAhAAAAgAAFAA0AAAAjAAAAIAAAACIAAAA9AAQADQAAACQAAAACAAAAUQAFAA0AAAAlAAAABwAAAAAAAACEAAUADQAAACYAAAAlAAAAEgAAAIAABQANAAAAJwAAACYAAAAjAAAAgAAFAA0AAAAoAAAAJwAAACQAAABBAAYAGAAAACkAAAADAAAADwAAACQAAAA+AAMAKQAAACgAAAD9AAEAOAABADYABQALAAAABQAAAAAAAAAMAAAA+AACACoAAABBAAUAGgAAACsAAAAEAAAAEAAAAD0ABAANAAAALAAAACsAAAA9AAQADQAAAC0AAAACAAAAhAAFAA0AAAAuAAAAFAAAABIAAACAAAUADQAAAC8AAAAuAAAALAAAAIAABQANAAAAMAAAAC8AAAAtAAAAQQAGABgAAAAxAAAAAwAAAA8AAAAtAAAAPgADADEAAAAwAAAA/QABADgAAQA=",
        "arrays": "AwIjBwAGAQALAA0AGwAAAAAAAAARAAIAAQAAAAsABgABAAAAR0xTTC5zdGQuNDUwAAAAAA4AAwAAAAAAAQAAAA8ABgAFAAAABAAAAG1haW4AAAAADgAAABAABgAEAAAAEQAAAAEAAAABAAAAAQAAAAMAAwACAAAAwgEAAAQACgBHTF9HT09HTEVfY3BwX3N0eWxlX2xpbmVfZGlyZWN0aXZlAAAEAAgAR0xfR09PR0xFX2luY2x1ZGVfZGlyZWN0aXZlAAUABAAEAAAAbWFpbgAAAAAFAAMABwAAAE4AAAAFAAQACwAAAEJsb2NrAAAABgAFAAsAAAAAAAAAdmFsdWVzAAAFAAQADgAAAGJsb2NrcwAARwAEAAcAAAABAAAABwAAAEcABAAKAAAABgAAAAQAAABHAAMACwAAAAIAAABIAAUACwAAAAAAAAAjAAAAAAAAAEcABAAOAAAAIQAAAAAAAABHAAQADgAAACIAAAAAAAAAEwACAAIAAAAhAAMAAwAAAAIAAAAVAAQABgAAACAAAAAAAAAAMgAEAAYAAAAHAAAAAgAAACsABAAGAAAACAAAAAEAAAA0AAYABgAAAAkAAACAAAAABwAAAAgAAAAcAAQACgAAAAYAAAAJAAAAHgADAAsAAAAKAAAAHAAEAAwAAAALAAAABwAAACAABAANAAAADAAAAAwAAAA7AAQADQAAAA4AAAAMAAAAFQAEAA8AAAAgAAAAAQAAACsABAAPAAAAEAAAAAEAAAArAAQADwAAABEAAAAAAAAAKwAEAA8AAAASAAAAAgAAACsABAAGAAAAEwAAAAoAAAA0AAYABgAAABQAAACEAAAABwAAABMAAAArAAQABgAAABUAAAADAAAANAAGAAYAAAAWAAAAgAAAABQAAAAVAAAAIAAEABcAAAAMAAAABgAAABcABAAZAAAABgAAAAMAAAAsAAYAGQAAABoAAAAIAAAACAAAAAgAAAA2AAUAAgAAAAQAAAAAAAAAAwAAAPgAAgAFAAAAQQAHABcAAAAYAAAADgAAABAAAAARAAAAEgAAAD4AAwAYAAAAFgAAAP0AAQA4AAEA",
        "shared": "AwIjBwAGAQAAAAcAIAAAAAAAAAARAAIAAQAAAA4AAwAAAAAAAQAAAA8ACQAAAAAAAQAAAG1haW4AAAAAAgAAAAMAAAAEAAAABQAAAA8ACQAEAAAABgAAAG1haW4AAAAABwAAAAMAAAAEAAAABQAAAA8ACQAEAAAACAAAAGlkbGUAAAAABwAAAAMAAAAEAAAABQAAABAAAwAGAAAABwAAABAAAwAIAAAABwAAAAUABAADAAAAc2hhcmVkAAAFAAUABAAAAHZlcnRleE9ubHkAAAUABAAFAAAAdW51c2VkAAAFAAQACQAAAG91dHNpZGUARwAEAAIAAAALAAAAAAAAAEcABAAHAAAAHgAAAAAAAABHAAMACgAAAAIAAABIAAUACgAAAAAAAAAjAAAAAAAAAEcABAADAAAAIgAAAAAAAABHAAQAAwAAACEAAAAAAAAARwAEAAQAAAAiAAAAAAAAAEcABAAEAAAAIQAAAAEAAABHAAQABQAAACIAAAAAAAAARwAEAAUAAAAhAAAAAgAAAEcABAAJAAAAIgAAAAAAAABHAAQACQAAACEAAAAAAAAAEwACAAsAAAAhAAMADAAAAAsAAAAVAAQADQAAACAAAAAAAAAAKwAEAA0AAAAOAAAAAAAAABYAAwAPAAAAIAAAACsABAAPAAAAEAAAAAAAgD8XAAQAEQAAAA8AAAAEAAAALAAHABEAAAASAAAAEAAAABAAAAAQAAAAEAAAAB4AAwAKAAAAEQAAACAABAATAAAAAgAAAAoAAAAgAAQAFAAAAAIAAAARAAAAIAAEABUAAAADAAAAEQAAADsABAATAAAAAwAAAAIAAAA7AAQAEwAAAAQAAAACAAAAOwAEABMAAAAFAAAAAgAAADsABAATAAAACQAAAAIAAAA7AAQAFQAAAAIAAAADAAAAOwAEABUAAAAHAAAAAwAAADYABQALAAAAAQAAAAAAAAAMAAAA+AACABYAAABBAAUAFAAAABcAAAADAAAADgAAAD0ABAARAAAAGAAAABcAAABBAAUAFAAAABkAAAAEAAAADgAAAD0ABAARAAAAGgAAABkAAACBAAUAEQAAABsAAAAYAAAAGgAAAD4AAwACAAAAGwAAAP0AAQA4AAEANgAFAAsAAAAGAAAAAAAAAAwAAAD4AAIAHAAAAEEABQAUAAAAHQAAAAMAAAAOAAAAPQAEABEAAAAeAAAAHQAAAD4AAwAHAAAAHgAAAP0AAQA4AAEANgAFAAsAAAAIAAAAAAAAAAwAAAD4AAIAHwAAAD4AAwAHAAAAEgAAAP0AAQA4AAEA",
        "mixed": "AwIjBwAGAQAAAAcAUwAAAAAAAAARAAIAAQAAAA4AAwAAAAAAAQAAAA8ACAAAAAAAAQAAAG1haW4AAAAAAgAAAAMAAAAEAAAADwAHAAQAAAAFAAAAbWFpbgAAAAAGAAAABwAAAA8ACQAFAAAACAAAAG1haW4AAAAACQAAAAoAAAALAAAADAAAAA8ACAAFAAAADQAAAHdpZGUAAAAACQAAAA4AAAAMAAAAEAADAAUAAAAHAAAAEAAGAAgAAAARAAAAAgAAAAEAAAABAAAASwEGAA0AAAAmAAAADwAAABAAAAAQAAAABQAHAAQAAAB2ZXJ0ZXhQYXJhbWV0ZXJzAAAAAAUABwAHAAAAZnJhZ21lbnRQYXJhbWV0ZXJzAAAFAAcADAAAAGNvbXB1dGVQYXJhbWV0ZXJzAAAABQAEAAoAAABvdXRwdXQAAAUABAAOAAAAb3V0cHV0AAAFAAUACwAAAGluYWN0aXZlAAAAAAUABAARAAAAb3V0c2lkZQAFAAQADwAAAHdpZHRoAAAABgAFABIAAAAAAAAAc2NhbGUAAAAGAAUAEwAAAAAAAABiaXRzAAAAAAYABQAUAAAAAAAAAHVudXNlZAAABgAFABQAAAABAAAAYmFzZQAAAABHAAQAAgAAAAsAAAAqAAAARwAEAAkAAAALAAAAHAAAAEcABAADAAAACwAAAAAAAABHAAQABgAAAB4AAAAAAAAARwADABIAAAACAAAARwADABMAAAACAAAARwADABQAAAACAAAASAAFABIAAAAAAAAAIwAAAAAAAABIAAUAEwAAAAAAAAAjAAAAAAAAAEgABQAUAAAAAAAAACMAAAAAAAAASAAFABQAAAABAAAAIwAAABAAAABHAAQAFQAAAAYAAAAEAAAARwADABYAAAACAAAASAAFABYAAAAAAAAAIwAAAAAAAABHAAQACgAAACIAAAAAAAAARwAEAAoAAAAhAAAAAAAAAEcABAAOAAAAIgAAAAAAAABHAAQADgAAACEAAAABAAAARwAEAAsAAAAiAAAAAAAAAEcABAALAAAAIQAAAAIAAABHAAQAEQAAACIAAAAAAAAARwAEABEAAAAhAAAAAAAAAEcABAAPAAAAAQAAAAcAAAATAAIAFwAAACEAAwAYAAAAFwAAABQAAgAZAAAAFQAEABoAAAAgAAAAAAAAABYAAwAbAAAAIAAAABcABAAcAAAAGgAAAAMAAAAXAAQAHQAAABoAAAAEAAAAFwAEAB4AAAAbAAAABAAAACsABAAaAAAAHwAAAAAAAAArAAQAGgAAABAAAAABAAAAKwAEABoAAAAgAAAAAgAAACsABAAaAAAAIQAAAGQAAAArAAQAGgAAACIAAADIAAAAMgAEABoAAAAPAAAABAAAACsABAAbAAAAIwAAAAAAAAArAAQAGwAAACQAAAAAAIA/KwAEABsAAAAlAAAAAACAvysABAAbAAAAJgAAAAAAQEAsAAcAHgAAACcAAAAlAAAAJQAAACMAAAAkAAAALAAHAB4AAAAoAAAAJgAAACUAAAAjAAAAJAAAACwABwAeAAAAKQAAACUAAAAmAAAAIwAAACQAAAAeAAMAEgAAAB4AAAAeAAMAEwAAAB0AAAAeAAQAFAAAABoAAAAaAAAAHQADABUAAAAaAAAAHgADABYAAAAVAAAAIAAEACoAAAABAAAAGgAAACAABAArAAAAAQAAABwAAAAgAAQALAAAAAMAAAAeAAAAIAAEAC0AAAAJAAAAEgAAACAABAAuAAAACQAAABMAAAAgAAQALwAAAAkAAAAUAAAAIAAEADAAAAAJAAAAHgAAACAABAAxAAAACQAAAB0AAAAgAAQAMgAAAAkAAAAaAAAAIAAEADMAAAAMAAAAFgAAACAABAA0AAAADAAAABoAAAA7AAQAKgAAAAIAAAABAAAAOwAEACsAAAAJAAAAAQAAADsABAAsAAAAAwAAAAMAAAA7AAQALAAAAAYAAAADAAAAOwAEAC0AAAAEAAAACQAAADsABAAuAAAABwAAAAkAAAA7AAQALwAAAAwAAAAJAAAAOwAEADMAAAAKAAAADAAAADsABAAzAAAADgAAAAwAAAA7AAQAMwAAAAsAAAAMAAAAOwAEADMAAAARAAAADAAAADYABQAXAAAAAQAAAAAAAAAYAAAA+AACADUAAAA9AAQAGgAAADYAAAACAAAAqgAFABkAAAA3AAAANgAAAB8AAACqAAUAGQAAADgAAAA2AAAAEAAAAKkABgAeAAAAOQAAADgAAAAoAAAAKQAAAKkABgAeAAAAOgAAADcAAAAnAAAAOQAAAEEABQAwAAAAOwAAAAQAAAAfAAAAPQAEAB4AAAA8AAAAOwAAAFEABQAbAAAAPQAAADwAAAAAAAAAjgAFAB4AAAA+AAAAOgAAAD0AAAA+AAMAAwAAAD4AAAD9AAEAOAABADYABQAXAAAABQAAAAAAAAAYAAAA+AACAD8AAABBAAUAMQAAAEAAAAAHAAAAHwAAAD0ABAAdAAAAQQAAAEAAAAB8AAQAHgAAAEIAAABBAAAAPgADAAYAAABCAAAA/QABADgAAQA2AAUAFwAAAAgAAAAAAAAAGAAAAPgAAgBDAAAAPQAEABwAAABEAAAACQAAAFEABQAaAAAARQAAAEQAAAAAAAAAQQAFADIAAABGAAAADAAAABAAAAA9AAQAGgAAAEcAAABGAAAAgAAFABoAAABIAAAARwAAACEAAACAAAUAGgAAAEkAAABIAAAARQAAAEEABgA0AAAASgAAAAoAAAAfAAAARQAAAD4AAwBKAAAASQAAAP0AAQA4AAEANgAFABcAAAANAAAAAAAAABgAAAD4AAIASwAAAD0ABAAcAAAATAAAAAkAAABRAAUAGgAAAE0AAABMAAAAAAAAAEEABQAyAAAATgAAAAwAAAAQAAAAPQAEABoAAABPAAAATgAAAIAABQAaAAAAUAAAAE8AAAAiAAAAgAAFABoAAABRAAAAUAAAAE0AAABBAAYANAAAAFIAAAAOAAAAHwAAAE0AAAA+AAMAUgAAAFEAAAD9AAEAOAABAA==",
        "attributes": "AwIjBwAGAQAAAAcAEQAAAAAAAAARAAIAAQAAAA4AAwAAAAAAAQAAAA8ACAAAAAAAAQAAAGZpcnN0AAAAAgAAAAMAAAAEAAAADwAHAAAAAAAFAAAAc2Vjb25kAAADAAAABAAAAAUABAACAAAAdmFsdWUAAAAFAAQAAwAAAHZhbHVlAAAABQAEAAYAAAB2YWx1ZQAAAEcABAACAAAAHgAAAAAAAABHAAQAAwAAAB4AAAABAAAARwAEAAYAAAAeAAAAAAAAAEcABAAEAAAACwAAAAAAAAATAAIABwAAACEAAwAIAAAABwAAABYAAwAJAAAAIAAAABcABAAKAAAACQAAAAQAAAAgAAQACwAAAAEAAAAKAAAAIAAEAAwAAAADAAAACgAAADsABAALAAAAAgAAAAEAAAA7AAQACwAAAAMAAAABAAAAOwAEAAsAAAAGAAAAAQAAADsABAAMAAAABAAAAAMAAAA2AAUABwAAAAEAAAAAAAAACAAAAPgAAgANAAAAPQAEAAoAAAAOAAAAAgAAAD4AAwAEAAAADgAAAP0AAQA4AAEANgAFAAcAAAAFAAAAAAAAAAgAAAD4AAIADwAAAD0ABAAKAAAAEAAAAAMAAAA+AAMABAAAABAAAAD9AAEAOAABAA==",
    ]

    // Source for the shared-resource module.
    static let sharedAssembly = """
    OpCapability Shader
    OpMemoryModel Logical GLSL450
    OpEntryPoint Vertex %vert "main" %position %shared %vertexOnly %unused
    OpEntryPoint Fragment %frag "main" %color %shared %vertexOnly %unused
    OpEntryPoint Fragment %idle "idle" %color %shared %vertexOnly %unused
    OpExecutionMode %frag OriginUpperLeft
    OpExecutionMode %idle OriginUpperLeft
    OpName %shared "shared"
    OpName %vertexOnly "vertexOnly"
    OpName %unused "unused"
    OpName %outside "outside"
    OpDecorate %position BuiltIn Position
    OpDecorate %color Location 0
    OpDecorate %Block Block
    OpMemberDecorate %Block 0 Offset 0
    OpDecorate %shared DescriptorSet 0
    OpDecorate %shared Binding 0
    OpDecorate %vertexOnly DescriptorSet 0
    OpDecorate %vertexOnly Binding 1
    OpDecorate %unused DescriptorSet 0
    OpDecorate %unused Binding 2
    OpDecorate %outside DescriptorSet 0
    OpDecorate %outside Binding 0
    %void = OpTypeVoid
    %fn = OpTypeFunction %void
    %uint = OpTypeInt 32 0
    %zero = OpConstant %uint 0
    %float = OpTypeFloat 32
    %one = OpConstant %float 1
    %vec4 = OpTypeVector %float 4
    %white = OpConstantComposite %vec4 %one %one %one %one
    %Block = OpTypeStruct %vec4
    %ptrBlock = OpTypePointer Uniform %Block
    %ptrValue = OpTypePointer Uniform %vec4
    %out = OpTypePointer Output %vec4
    %shared = OpVariable %ptrBlock Uniform
    %vertexOnly = OpVariable %ptrBlock Uniform
    %unused = OpVariable %ptrBlock Uniform
    %outside = OpVariable %ptrBlock Uniform
    %position = OpVariable %out Output
    %color = OpVariable %out Output
    %vert = OpFunction %void None %fn
    %vl = OpLabel
    %vp0 = OpAccessChain %ptrValue %shared %zero
    %v0 = OpLoad %vec4 %vp0
    %vp1 = OpAccessChain %ptrValue %vertexOnly %zero
    %v1 = OpLoad %vec4 %vp1
    %sum = OpFAdd %vec4 %v0 %v1
    OpStore %position %sum
    OpReturn
    OpFunctionEnd
    %frag = OpFunction %void None %fn
    %fl = OpLabel
    %fp = OpAccessChain %ptrValue %shared %zero
    %f = OpLoad %vec4 %fp
    OpStore %color %f
    OpReturn
    OpFunctionEnd
    %idle = OpFunction %void None %fn
    %il = OpLabel
    OpStore %color %white
    OpReturn
    OpFunctionEnd
    """

    // Source for the mixed module.
    static let mixedAssembly = """
    OpCapability Shader
    OpMemoryModel Logical GLSL450
    OpEntryPoint Vertex %vert "main" %vertexIndex %position %vertexPC
    OpEntryPoint Fragment %frag "main" %color %fragmentPC
    OpEntryPoint GLCompute %small "main" %globalID %outputA %inactive %computePC
    OpEntryPoint GLCompute %wide "wide" %globalID %outputB %computePC
    OpExecutionMode %frag OriginUpperLeft
    OpExecutionMode %small LocalSize 2 1 1
    OpExecutionModeId %wide LocalSizeId %width %one %one
    OpName %vertexPC "vertexParameters"
    OpName %fragmentPC "fragmentParameters"
    OpName %computePC "computeParameters"
    OpName %outputA "output"
    OpName %outputB "output"
    OpName %inactive "inactive"
    OpName %outside "outside"
    OpName %width "width"
    OpMemberName %VPC 0 "scale"
    OpMemberName %FPC 0 "bits"
    OpMemberName %CPC 0 "unused"
    OpMemberName %CPC 1 "base"
    OpDecorate %vertexIndex BuiltIn VertexIndex
    OpDecorate %globalID BuiltIn GlobalInvocationId
    OpDecorate %position BuiltIn Position
    OpDecorate %color Location 0
    OpDecorate %VPC Block
    OpDecorate %FPC Block
    OpDecorate %CPC Block
    OpMemberDecorate %VPC 0 Offset 0
    OpMemberDecorate %FPC 0 Offset 0
    OpMemberDecorate %CPC 0 Offset 0
    OpMemberDecorate %CPC 1 Offset 16
    OpDecorate %array ArrayStride 4
    OpDecorate %Buffer Block
    OpMemberDecorate %Buffer 0 Offset 0
    OpDecorate %outputA DescriptorSet 0
    OpDecorate %outputA Binding 0
    OpDecorate %outputB DescriptorSet 0
    OpDecorate %outputB Binding 1
    OpDecorate %inactive DescriptorSet 0
    OpDecorate %inactive Binding 2
    OpDecorate %outside DescriptorSet 0
    OpDecorate %outside Binding 0
    OpDecorate %width SpecId 7
    %void = OpTypeVoid
    %fn = OpTypeFunction %void
    %bool = OpTypeBool
    %uint = OpTypeInt 32 0
    %float = OpTypeFloat 32
    %v3u = OpTypeVector %uint 3
    %v4u = OpTypeVector %uint 4
    %v4f = OpTypeVector %float 4
    %zero = OpConstant %uint 0
    %one = OpConstant %uint 1
    %two = OpConstant %uint 2
    %hundred = OpConstant %uint 100
    %twoHundred = OpConstant %uint 200
    %width = OpSpecConstant %uint 4
    %f0 = OpConstant %float 0
    %f1 = OpConstant %float 1
    %fm1 = OpConstant %float -1
    %f3 = OpConstant %float 3
    %p0 = OpConstantComposite %v4f %fm1 %fm1 %f0 %f1
    %p1 = OpConstantComposite %v4f %f3 %fm1 %f0 %f1
    %p2 = OpConstantComposite %v4f %fm1 %f3 %f0 %f1
    %VPC = OpTypeStruct %v4f
    %FPC = OpTypeStruct %v4u
    %CPC = OpTypeStruct %uint %uint
    %array = OpTypeRuntimeArray %uint
    %Buffer = OpTypeStruct %array
    %ptrInputU = OpTypePointer Input %uint
    %ptrInputV3 = OpTypePointer Input %v3u
    %ptrOutputV4 = OpTypePointer Output %v4f
    %ptrVPC = OpTypePointer PushConstant %VPC
    %ptrFPC = OpTypePointer PushConstant %FPC
    %ptrCPC = OpTypePointer PushConstant %CPC
    %ptrPCF4 = OpTypePointer PushConstant %v4f
    %ptrPCU4 = OpTypePointer PushConstant %v4u
    %ptrPCU = OpTypePointer PushConstant %uint
    %ptrBuffer = OpTypePointer StorageBuffer %Buffer
    %ptrBufferU = OpTypePointer StorageBuffer %uint
    %vertexIndex = OpVariable %ptrInputU Input
    %globalID = OpVariable %ptrInputV3 Input
    %position = OpVariable %ptrOutputV4 Output
    %color = OpVariable %ptrOutputV4 Output
    %vertexPC = OpVariable %ptrVPC PushConstant
    %fragmentPC = OpVariable %ptrFPC PushConstant
    %computePC = OpVariable %ptrCPC PushConstant
    %outputA = OpVariable %ptrBuffer StorageBuffer
    %outputB = OpVariable %ptrBuffer StorageBuffer
    %inactive = OpVariable %ptrBuffer StorageBuffer
    %outside = OpVariable %ptrBuffer StorageBuffer
    %vert = OpFunction %void None %fn
    %vl = OpLabel
    %vi = OpLoad %uint %vertexIndex
    %is0 = OpIEqual %bool %vi %zero
    %is1 = OpIEqual %bool %vi %one
    %v12 = OpSelect %v4f %is1 %p1 %p2
    %vpos = OpSelect %v4f %is0 %p0 %v12
    %vp = OpAccessChain %ptrPCF4 %vertexPC %zero
    %scales = OpLoad %v4f %vp
    %scale = OpCompositeExtract %float %scales 0
    %scaled = OpVectorTimesScalar %v4f %vpos %scale
    OpStore %position %scaled
    OpReturn
    OpFunctionEnd
    %frag = OpFunction %void None %fn
    %fl = OpLabel
    %fp = OpAccessChain %ptrPCU4 %fragmentPC %zero
    %bits = OpLoad %v4u %fp
    %rgba = OpBitcast %v4f %bits
    OpStore %color %rgba
    OpReturn
    OpFunctionEnd
    %small = OpFunction %void None %fn
    %sl = OpLabel
    %sgid = OpLoad %v3u %globalID
    %sx = OpCompositeExtract %uint %sgid 0
    %sbasep = OpAccessChain %ptrPCU %computePC %one
    %sbase = OpLoad %uint %sbasep
    %sv = OpIAdd %uint %sbase %hundred
    %sv2 = OpIAdd %uint %sv %sx
    %sp = OpAccessChain %ptrBufferU %outputA %zero %sx
    OpStore %sp %sv2
    OpReturn
    OpFunctionEnd
    %wide = OpFunction %void None %fn
    %wl = OpLabel
    %wgid = OpLoad %v3u %globalID
    %wx = OpCompositeExtract %uint %wgid 0
    %wbasep = OpAccessChain %ptrPCU %computePC %one
    %wbase = OpLoad %uint %wbasep
    %wv = OpIAdd %uint %wbase %twoHundred
    %wv2 = OpIAdd %uint %wv %wx
    %wp = OpAccessChain %ptrBufferU %outputB %zero %wx
    OpStore %wp %wv2
    OpReturn
    OpFunctionEnd
    """

    // Source for the attributes module.
    static let attributesAssembly = """
    OpCapability Shader
    OpMemoryModel Logical GLSL450
    OpEntryPoint Vertex %first "first" %a %b %position
    OpEntryPoint Vertex %second "second" %b %position
    OpName %a "value"
    OpName %b "value"
    OpName %outside "value"
    OpDecorate %a Location 0
    OpDecorate %b Location 1
    OpDecorate %outside Location 0
    OpDecorate %position BuiltIn Position
    %void = OpTypeVoid
    %fn = OpTypeFunction %void
    %float = OpTypeFloat 32
    %vec4 = OpTypeVector %float 4
    %in = OpTypePointer Input %vec4
    %out = OpTypePointer Output %vec4
    %a = OpVariable %in Input
    %b = OpVariable %in Input
    %outside = OpVariable %in Input
    %position = OpVariable %out Output
    %first = OpFunction %void None %fn
    %l0 = OpLabel
    %v0 = OpLoad %vec4 %a
    OpStore %position %v0
    OpReturn
    OpFunctionEnd
    %second = OpFunction %void None %fn
    %l1 = OpLabel
    %v1 = OpLoad %vec4 %b
    OpStore %position %v1
    OpReturn
    OpFunctionEnd
    """
}

/*
Expression fixture (spirv-as --target-env vulkan1.3):
OpCapability Shader
OpMemoryModel Logical GLSL450
OpEntryPoint GLCompute %main "main" %index %output %pc
OpEntryPoint GLCompute %twice "twice" %index %output %pc
OpExecutionModeId %main LocalSizeId %size %one %one
OpExecutionModeId %twice LocalSizeId %double %one %one
OpName %output "output"
OpDecorate %base SpecId 7
OpDecorate %index BuiltIn LocalInvocationIndex
OpDecorate %array ArrayStride 4
OpDecorate %Buffer Block
OpMemberDecorate %Buffer 0 Offset 0
OpDecorate %output DescriptorSet 0
OpDecorate %output Binding 0
OpDecorate %Block Block
OpMemberDecorate %Block 0 Offset 16
OpMemberDecorate %Block 1 Offset 32
%void = OpTypeVoid
%fn = OpTypeFunction %void
%uint = OpTypeInt 32 0
%zero = OpConstant %uint 0
%one = OpConstant %uint 1
%two = OpConstant %uint 2
%hundred = OpConstant %uint 100
%base = OpSpecConstant %uint 2
%size = OpSpecConstantOp %uint IAdd %base %one
%double = OpSpecConstantOp %uint IMul %size %two
%array = OpTypeRuntimeArray %uint
%Buffer = OpTypeStruct %array
%Block = OpTypeStruct %uint %uint
%helperType = OpTypeFunction %Block
%ptrInput = OpTypePointer Input %uint
%ptrBuffer = OpTypePointer StorageBuffer %Buffer
%ptrOutput = OpTypePointer StorageBuffer %uint
%ptrBlock = OpTypePointer PushConstant %Block
%ptrPush = OpTypePointer PushConstant %uint
%index = OpVariable %ptrInput Input
%output = OpVariable %ptrBuffer StorageBuffer
%pc = OpVariable %ptrBlock PushConstant
%helper = OpFunction %Block None %helperType
%helperLabel = OpLabel
%whole = OpLoad %Block %pc
OpReturnValue %whole
OpFunctionEnd
%main = OpFunction %void None %fn
%label = OpLabel
%block = OpFunctionCall %Block %helper
%first = OpCompositeExtract %uint %block 0
%secondPtr = OpAccessChain %ptrPush %pc %one
%second = OpLoad %uint %secondPtr
%sum = OpIAdd %uint %first %second
%i = OpLoad %uint %index
%scaled = OpIMul %uint %size %hundred
%v = OpIAdd %uint %scaled %sum
%result = OpIAdd %uint %v %i
%dst = OpAccessChain %ptrOutput %output %zero %i
OpStore %dst %result
OpReturn
OpFunctionEnd
%twice = OpFunction %void None %fn
%twiceLabel = OpLabel
%p = OpAccessChain %ptrPush %pc %one
%second2 = OpLoad %uint %p
%i2 = OpLoad %uint %index
%scaled2 = OpIMul %uint %double %hundred
%v2 = OpIAdd %uint %scaled2 %second2
%result2 = OpIAdd %uint %v2 %i2
%dst2 = OpAccessChain %ptrOutput %output %zero %i2
OpStore %dst2 %result2
OpReturn
OpFunctionEnd

Vector expressions fixture: replace the size IAdd in the expressions fixture with:
%v3 = OpTypeVector %uint 3
%bool = OpTypeBool
%b3 = OpTypeVector %bool 3
%true = OpConstantTrue %bool
%false = OpConstantFalse %bool
%condition = OpConstantComposite %b3 %false %true %false
%lhs = OpSpecConstantComposite %v3 %base %one %one
%rhs = OpConstantComposite %v3 %one %one %one
%sumVector = OpSpecConstantOp %v3 IAdd %lhs %rhs
%inserted = OpSpecConstantOp %v3 CompositeInsert %base %sumVector 2
%shuffled = OpSpecConstantOp %v3 VectorShuffle %inserted %rhs 2 0 4
%selected = OpSpecConstantOp %v3 Select %condition %shuffled %rhs
%Pair = OpTypeStruct %uint %v3
%packed = OpSpecConstantComposite %Pair %one %selected
%Pairs = OpTypeArray %Pair %two
%packedArray = OpSpecConstantComposite %Pairs %packed %packed
%size = OpSpecConstantOp %uint CompositeExtract %packedArray 1 1 1

Vector WorkgroupSize composite fixture: use the vector expressions source above,
replace both execution modes with LocalSize 1 1 1, decorate %selected with
BuiltIn WorkgroupSize, and change %condition to (true, true, false).
Both entries must report (2,3,1): this observes the inserted component, an
untouched component and the other Select arm through all three vector API calls.

Vector GPU fixture: use the vector expressions source above, but insert into
%lhs first, then compute %sumVector = IAdd %inserted %rhs and shuffle %sumVector.
Replace the Pair/packed/Pairs/packedArray declarations and size extraction with
%size = OpSpecConstantOp %uint CompositeExtract %selected 1.
The CPU fixture retains two backend limits: the upstream MSL emitter rejects
CompositeInsert into an OpSpecConstantOp result, and Metal rejects the emitted
specialized aggregate-array global initializer.

Vector WorkgroupSize fixture (spirv-as --target-env vulkan1.3):
OpCapability Shader
OpMemoryModel Logical GLSL450
OpEntryPoint GLCompute %main "main"
OpExecutionMode %main LocalSize 1 1 1
OpDecorate %sum BuiltIn WorkgroupSize
%void = OpTypeVoid
%fn = OpTypeFunction %void
%uint = OpTypeInt 32 0
%v3 = OpTypeVector %uint 3
%one = OpConstant %uint 1
%two = OpConstant %uint 2
%a = OpConstantComposite %v3 %one %one %one
%b = OpConstantComposite %v3 %two %one %one
%sum = OpSpecConstantOp %v3 IAdd %a %b
%main = OpFunction %void None %fn
%label = OpLabel
OpReturn
OpFunctionEnd

Workgroup fixture: replace both LocalSizeId modes with LocalSize 1 1 1,
add uint3 type and a BuiltIn WorkgroupSize OpSpecConstantComposite of size/one/one,
and read its x component instead of size in main.

Array fixture (glslc --target-env=vulkan1.3 -O0):
#version 450
layout(local_size_x = 1) in;
layout(constant_id = 7) const uint N = 2;
layout(set = 0, binding = 0, std430) buffer Block { uint values[N + 1]; } blocks[N];
void main() { blocks[1].values[2] = N * 10 + 3; }
*/

/*
Zero-default fixtures (spirv-as / spirv-val --target-env vulkan1.3):
zero_local_size uses the complete source below. For zero_local_expression,
replace the LocalSizeId x operand with %width and add
    %width = OpSpecConstantOp %uint IAdd %base %zero
after %depth. For zero_workgroup, replace LocalSizeId with LocalSize 1 1 1,
decorate %workgroup BuiltIn WorkgroupSize and add
    %workgroup = OpSpecConstantComposite %uint3 %base %height %depth
after %depth. Both scalar-expression and direct variants use their x operand
in the shader body when calculating %offset.

OpCapability Shader
OpMemoryModel Logical GLSL450
OpEntryPoint GLCompute %main "main" %gid %output
OpExecutionModeId %main LocalSizeId %base %height %depth
OpDecorate %base SpecId 7
OpDecorate %height SpecId 8
OpDecorate %depth SpecId 9

OpDecorate %gid BuiltIn GlobalInvocationId
OpDecorate %array ArrayStride 4
OpDecorate %block Block
OpMemberDecorate %block 0 Offset 0
OpDecorate %output DescriptorSet 0
OpDecorate %output Binding 0
%void = OpTypeVoid
%fn = OpTypeFunction %void
%uint = OpTypeInt 32 0
%uint3 = OpTypeVector %uint 3
%zero = OpConstant %uint 0
%tag = OpConstant %uint 1000
%base = OpSpecConstant %uint 0
%height = OpSpecConstant %uint 1
%depth = OpSpecConstant %uint 1

%array = OpTypeRuntimeArray %uint
%block = OpTypeStruct %array
%input_ptr = OpTypePointer Input %uint3
%buffer_ptr = OpTypePointer StorageBuffer %block
%word_ptr = OpTypePointer StorageBuffer %uint
%gid = OpVariable %input_ptr Input
%output = OpVariable %buffer_ptr StorageBuffer
%main = OpFunction %void None %fn
%label = OpLabel
%id = OpLoad %uint3 %gid
%x = OpCompositeExtract %uint %id 0
%y = OpCompositeExtract %uint %id 1
%z = OpCompositeExtract %uint %id 2
%row = OpIMul %uint %z %height
%plane = OpIAdd %uint %row %y
%offset = OpIMul %uint %plane %base
%index = OpIAdd %uint %offset %x
%value = OpIAdd %uint %tag %index
%ptr = OpAccessChain %word_ptr %output %zero %index
OpStore %ptr %value
OpReturn
OpFunctionEnd
*/

/*
Aliased entry fixture (spirv-as / spirv-val --target-env vulkan1.3):
OpCapability Shader
OpMemoryModel Logical GLSL450
OpEntryPoint GLCompute %shared "s" %index %output %parameters %unusedA
OpEntryPoint GLCompute %other "other" %index %output
OpEntryPoint GLCompute %shared "alias_with_a_long_name" %index %output %parameters %unusedB
OpEntryPoint GLCompute %other "other_alias" %index %output
OpExecutionModeId %shared LocalSizeId %width %one %one
OpExecutionMode %other LocalSize 1 1 1
OpName %output "output"
OpName %unusedA "unusedA"
OpName %unusedB "unusedB"
OpName %outside "outside"
OpName %parameters "parameters"
OpDecorate %index BuiltIn LocalInvocationIndex
OpDecorate %width SpecId 7
OpDecorate %array ArrayStride 4
OpDecorate %Buffer Block
OpMemberDecorate %Buffer 0 Offset 0
OpDecorate %output DescriptorSet 0
OpDecorate %output Binding 0
OpDecorate %unusedA DescriptorSet 0
OpDecorate %unusedA Binding 1
OpDecorate %unusedB DescriptorSet 0
OpDecorate %unusedB Binding 2
OpDecorate %outside DescriptorSet 0
OpDecorate %outside Binding 3
OpDecorate %Parameters Block
OpMemberDecorate %Parameters 0 Offset 16
%void = OpTypeVoid
%fn = OpTypeFunction %void
%uint = OpTypeInt 32 0
%zero = OpConstant %uint 0
%one = OpConstant %uint 1
%hundred = OpConstant %uint 100
%twoHundred = OpConstant %uint 200
%width = OpSpecConstant %uint 2
%array = OpTypeRuntimeArray %uint
%Buffer = OpTypeStruct %array
%Parameters = OpTypeStruct %uint
%ptrInput = OpTypePointer Input %uint
%ptrBuffer = OpTypePointer StorageBuffer %Buffer
%ptrValue = OpTypePointer StorageBuffer %uint
%ptrParameters = OpTypePointer PushConstant %Parameters
%ptrParameter = OpTypePointer PushConstant %uint
%index = OpVariable %ptrInput Input
%output = OpVariable %ptrBuffer StorageBuffer
%unusedA = OpVariable %ptrBuffer StorageBuffer
%unusedB = OpVariable %ptrBuffer StorageBuffer
%outside = OpVariable %ptrBuffer StorageBuffer
%parameters = OpVariable %ptrParameters PushConstant
%shared = OpFunction %void None %fn
%sharedLabel = OpLabel
%i = OpLoad %uint %index
%parameterPointer = OpAccessChain %ptrParameter %parameters %zero
%parameter = OpLoad %uint %parameterPointer
%base = OpIAdd %uint %hundred %parameter
%value = OpIAdd %uint %base %i
%pointer = OpAccessChain %ptrValue %output %zero %i
OpStore %pointer %value
OpReturn
OpFunctionEnd
%other = OpFunction %void None %fn
%otherLabel = OpLabel
%j = OpLoad %uint %index
%otherValue = OpIAdd %uint %twoHundred %j
%otherPointer = OpAccessChain %ptrValue %output %zero %j
OpStore %otherPointer %otherValue
OpReturn
OpFunctionEnd
*/
