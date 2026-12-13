//
//  File: ShaderFragmentOutput.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation

/// Adds a fragment-output operation without changing the user function's
/// argument layout, control flow, or resource bindings. Owned output resources
/// occupy descriptor sets 1 and 3; user resources remain in sets 0 and 2.
struct ShaderFragmentOutput {
    private enum Op {
        static let extInstImport: UInt32 = 11
        static let extInst: UInt32 = 12
        static let memoryModel: UInt32 = 14
        static let entryPoint: UInt32 = 15
        static let typeBool: UInt32 = 20
        static let typeInt: UInt32 = 21
        static let typeFloat: UInt32 = 22
        static let typeVector: UInt32 = 23
        static let typeImage: UInt32 = 25
        static let typeRuntimeArray: UInt32 = 29
        static let typeStruct: UInt32 = 30
        static let typePointer: UInt32 = 32
        static let constant: UInt32 = 43
        static let constantComposite: UInt32 = 44
        static let function: UInt32 = 54
        static let functionEnd: UInt32 = 56
        static let variable: UInt32 = 59
        static let load: UInt32 = 61
        static let store: UInt32 = 62
        static let accessChain: UInt32 = 65
        static let decorate: UInt32 = 71
        static let memberDecorate: UInt32 = 72
        static let compositeConstruct: UInt32 = 80
        static let compositeExtract: UInt32 = 81
        static let imageRead: UInt32 = 98
        static let convertFToU: UInt32 = 109
        static let convertUToF: UInt32 = 112
        static let bitcast: UInt32 = 124
        static let iAdd: UInt32 = 128
        static let fAdd: UInt32 = 129
        static let iSub: UInt32 = 130
        static let fSub: UInt32 = 131
        static let iMul: UInt32 = 132
        static let fMul: UInt32 = 133
        static let fDiv: UInt32 = 136
        static let fMod: UInt32 = 141
        static let select: UInt32 = 169
        static let iEqual: UInt32 = 170
        static let fOrdEqual: UInt32 = 180
        static let fOrdLessThan: UInt32 = 184
        static let shiftRightLogical: UInt32 = 194
        static let shiftLeftLogical: UInt32 = 196
        static let bitwiseOr: UInt32 = 197
        static let bitwiseAnd: UInt32 = 199
        static let fwidth: UInt32 = 209
        static let functionReturn: UInt32 = 253
    }

    enum Failure: LocalizedError {
        case invalidModule
        case missingEntryPoint(String)
        case unsupportedInterface(String)

        var errorDescription: String? {
            switch self {
            case .invalidModule:
                return "Invalid fragment-output SPIR-V module."
            case .missingEntryPoint(let name):
                return "Fragment-output entry point '\(name)' was not found."
            case .unsupportedInterface(let reason):
                return "Unsupported fragment-output interface: \(reason)."
            }
        }
    }

    private struct Instruction {
        var opcode: UInt32
        var operands: [UInt32]

        var words: [UInt32] {
            [UInt32(operands.count + 1) << 16 | opcode] + operands
        }
    }

    private struct Interface {
        var variable: UInt32
        var member: UInt32?
        var type: UInt32
    }

    private var header: [UInt32]
    private var instructions: [Instruction]
    private var nextID: UInt32
    private var declarations: [Instruction] = []
    private var annotations: [Instruction] = []

    static func dithering(_ words: [UInt32], entryPoint: String) throws -> [UInt32] {
        var output = try Self(words: words)
        return try output.wrap(entryPoint: entryPoint)
    }

    static func primitiveCoverage(_ words: [UInt32], entryPoint: String, kind: UInt32,
                                  masked: Bool = false, preservesHalf: Bool = false, blend: UInt32? = nil,
                                  colorAttachment: UInt32 = 0) throws -> [UInt32] {
        guard (1...11).contains(kind) else {
            throw Failure.unsupportedInterface("unsupported primitive kind")
        }
        var output = try Self(words: words)
        return try output.wrap(entryPoint: entryPoint, primitiveKind: kind, preservesPrimitiveHalf: preservesHalf,
                               masked: masked, paintBlend: blend, primitiveColorAttachment: colorAttachment)
    }

    static func accumulatorCoverage(_ words: [UInt32], entryPoint: String, masked: Bool,
                                    evenOdd: Bool = false, blend: UInt32? = nil,
                                    colorAttachment: UInt32 = 0) throws -> [UInt32] {
        var output = try Self(words: words)
        return try output.wrap(entryPoint: entryPoint, masked: masked, accumulator: true, evenOdd: evenOdd,
                               paintBlend: blend, primitiveColorAttachment: colorAttachment)
    }

    static func opacity(_ words: [UInt32], entryPoint: String, effectFlags: UInt8 = 0) throws -> [UInt32] {
        var output = try Self(words: words)
        return try output.wrap(entryPoint: entryPoint, opacity: true, effectFlags: effectFlags)
    }

    static func attachment(_ words: [UInt32], entryPoint: String, location: UInt32) throws -> [UInt32] {
        var output = try Self(words: words)
        return try output.wrap(entryPoint: entryPoint, attachment: location)
    }

    private init(words: [UInt32]) throws {
        guard words.count >= 5 else {
            throw Failure.invalidModule
        }
        guard words[0] == 0x07230203, words[3] > 0 else { throw Failure.invalidModule }
        header = Array(words.prefix(5))
        nextID = words[3]
        instructions = []
        var offset = 5
        while offset < words.count {
            let count = Int(words[offset] >> 16)
            guard count > 0, count <= words.count - offset else { throw Failure.invalidModule }
            instructions.append(Instruction(opcode: words[offset] & 0xffff,
                operands: Array(words[(offset + 1)..<(offset + count)])))
            offset += count
        }
    }

    private mutating func allocateID() -> UInt32 {
        let id = nextID
        nextID += 1
        return id
    }

    private mutating func declare(_ opcode: UInt32, _ operands: [UInt32]) -> UInt32 {
        let id = allocateID()
        declarations.append(Instruction(opcode: opcode, operands: [id] + operands))
        return id
    }

    private mutating func type(_ opcode: UInt32, _ operands: [UInt32]) -> UInt32 {
        if let existing = (instructions + declarations).first(where: {
            $0.opcode == opcode && Array($0.operands.dropFirst()) == operands
        }) { return existing.operands[0] }
        return declare(opcode, operands)
    }

    private mutating func constant(_ type: UInt32, _ bits: UInt32) -> UInt32 {
        if let existing = (instructions + declarations).first(where: {
            $0.opcode == Op.constant && $0.operands.count == 3 &&
                $0.operands[0] == type && $0.operands[2] == bits
        }) { return existing.operands[1] }
        let id = allocateID()
        declarations.append(Instruction(opcode: Op.constant, operands: [type, id, bits]))
        return id
    }

    private func decoration(_ id: UInt32, _ kind: UInt32, member: UInt32? = nil) -> UInt32? {
        let prefix = member.map { [id, $0, kind] } ?? [id, kind]
        return instructions.first(where: {
            $0.opcode == (member == nil ? Op.decorate : Op.memberDecorate) &&
                $0.operands.count == prefix.count + 1 &&
                Array($0.operands.prefix(prefix.count)) == prefix
        })?.operands.last
    }

    private func interface(storage: UInt32, decoration kind: UInt32, value: UInt32,
                           ids: Set<UInt32>) -> Interface? {
        for variable in instructions where variable.opcode == Op.variable && variable.operands.count >= 3 {
            guard variable.operands[2] == storage, ids.contains(variable.operands[1]),
                  let pointer = instructions.first(where: {
                      $0.opcode == Op.typePointer && $0.operands.count == 3 &&
                          $0.operands[0] == variable.operands[0]
                  }) else { continue }
            let id = variable.operands[1]
            let pointee = pointer.operands[2]
            if decoration(id, kind) == value {
                return Interface(variable: id, member: nil, type: pointee)
            }
            if let structure = instructions.first(where: {
                $0.opcode == Op.typeStruct && $0.operands.first == pointee
            }) {
                for (index, type) in structure.operands.dropFirst().enumerated() {
                    if decoration(pointee, kind, member: UInt32(index)) == value {
                        return Interface(variable: id, member: UInt32(index), type: type)
                    }
                }
            }
        }
        return nil
    }

    private func isFloat4(_ id: UInt32) -> Bool {
        guard let vector = instructions.first(where: {
            $0.opcode == Op.typeVector && $0.operands.count == 3 && $0.operands[0] == id && $0.operands[2] == 4
        }) else { return false }
        return instructions.contains {
            $0.opcode == Op.typeFloat && $0.operands == [vector.operands[1], 32]
        }
    }

    private mutating func fragmentPosition(function: UInt32, interfaces: Set<UInt32>,
                                           float4: UInt32, pointer: UInt32) throws -> Interface {
        if let existing = interface(storage: 1, decoration: 11, value: 15, ids: interfaces) {
            guard isFloat4(existing.type) else {
                throw Failure.unsupportedInterface("fragment coordinates must contain a float4")
            }
            return existing
        }
        let id = allocateID()
        declarations.append(Instruction(opcode: Op.variable, operands: [pointer, id, 1]))
        annotations.append(Instruction(opcode: Op.decorate, operands: [id, 11, 15]))
        appendEntryInterfaces([id], function: function)
        return Interface(variable: id, member: nil, type: float4)
    }

    private mutating func appendEntryInterfaces(_ variables: [UInt32], function: UInt32) {
        // The body is shared by every declaration of this function, including aliases.
        for index in instructions.indices where instructions[index].opcode == Op.entryPoint &&
            instructions[index].operands.count >= 2 && instructions[index].operands[1] == function {
            instructions[index].operands += variables
        }
    }

    private mutating func wrap(entryPoint: String, primitiveKind: UInt32? = nil, preservesPrimitiveHalf: Bool = false,
                               masked: Bool = false, opacity: Bool = false, accumulator: Bool = false,
                               evenOdd: Bool = false, attachment: UInt32? = nil, effectFlags: UInt8 = 0,
                               paintBlend: UInt32? = nil, primitiveColorAttachment: UInt32 = 0) throws -> [UInt32] {
        func entryName(_ operands: [UInt32]) -> (name: String, end: Int)? {
            guard operands.count >= 3 else { return nil }
            var bytes: [UInt8] = []
            for index in 2..<operands.count {
                let word = operands[index]
                for shift in stride(from: 0, to: 32, by: 8) {
                    let byte = UInt8(truncatingIfNeeded: word >> shift)
                    if byte == 0 { return (String(decoding: bytes, as: UTF8.self), index + 1) }
                    bytes.append(byte)
                }
            }
            return nil
        }
        guard let entryIndex = instructions.firstIndex(where: {
            $0.opcode == Op.entryPoint && $0.operands.first == 4 && entryName($0.operands)?.name == entryPoint
        }), let name = entryName(instructions[entryIndex].operands) else {
            throw Failure.missingEntryPoint(entryPoint)
        }
        let function = instructions[entryIndex].operands[1]
        let interfaces = Set(instructions[entryIndex].operands.dropFirst(name.end))
        guard let color = interface(storage: 3, decoration: 30, value: 0, ids: interfaces),
              isFloat4(color.type) else {
            throw Failure.unsupportedInterface("location 0 must contain a float4 color")
        }
        // Reject packed components rather than changing another output field.
        if decoration(color.variable, 31).map({ $0 != 0 }) == true {
            throw Failure.unsupportedInterface("location 0 has a nonzero component")
        }
        if let attachment {
            if attachment == 0 { return header + instructions.flatMap(\.words) }
            guard interface(storage: 3, decoration: 30, value: attachment, ids: interfaces) == nil else {
                throw Failure.unsupportedInterface("color attachment is already occupied")
            }
            let target: UInt32
            if let member = color.member {
                guard let variable = instructions.first(where: {
                    $0.opcode == Op.variable && $0.operands.count >= 3 && $0.operands[1] == color.variable
                }), let pointer = instructions.first(where: {
                    $0.opcode == Op.typePointer && $0.operands.count == 3 && $0.operands[0] == variable.operands[0]
                }) else { throw Failure.invalidModule }
                target = pointer.operands[2]
                guard decoration(target, 31, member: member).map({ $0 != 0 }) != true else {
                    throw Failure.unsupportedInterface("color member has a nonzero component")
                }
            } else {
                target = color.variable
            }
            let operands: [UInt32] = color.member.map { [target, $0, 30, 0] } ?? [target, 30, 0]
            let opcode = color.member == nil ? Op.decorate : Op.memberDecorate
            guard let index = instructions.firstIndex(where: { $0.opcode == opcode && $0.operands == operands }) else {
                throw Failure.unsupportedInterface("color attachment has no location decoration")
            }
            // Each wrapped module belongs to one Function/output variant.
            // Relocation leaves coverage outputs and user resource layouts intact.
            instructions[index].operands[operands.count - 1] = attachment
            return header + instructions.flatMap(\.words)
        }
        if accumulator {
            guard interface(storage: 3, decoration: 30, value: 1, ids: interfaces) == nil else {
                throw Failure.unsupportedInterface("location 1 is reserved for coverage")
            }
            return try wrapAccumulator(function: function, color: color,
                masked: masked, evenOdd: evenOdd, blend: paintBlend, colorAttachment: primitiveColorAttachment)
        }
        if let primitiveKind {
            return try wrapPrimitive(function: function,
                                  interfaces: interfaces, color: color, kind: primitiveKind, masked: masked,
                                  preservesHalf: preservesPrimitiveHalf, blend: paintBlend,
                                  colorAttachment: primitiveColorAttachment)
        }
        if opacity {
            return try wrapOpacity(function: function, color: color, effectFlags: effectFlags)
        }
        let float = type(Op.typeFloat, [32])
        let uint = type(Op.typeInt, [32, 0])
        let float2 = type(Op.typeVector, [float, 2])
        let float4 = type(Op.typeVector, [float, 4])
        let outputPointer = type(Op.typePointer, [3, float4])
        let inputPointer = type(Op.typePointer, [1, float4])
        let position = try fragmentPosition(function: function, interfaces: interfaces,
                                            float4: float4, pointer: inputPointer)
        var importID: UInt32
        if let existing = instructions.first(where: {
            $0.opcode == Op.extInstImport && String(decoding: $0.operands.dropFirst().flatMap { word in
                (0..<4).map { UInt8(truncatingIfNeeded: word >> ($0 * 8)) }
            }.prefix(while: { $0 != 0 }), as: UTF8.self) == "GLSL.std.450"
        }) {
            importID = existing.operands[0]
        } else {
            importID = allocateID()
            let text: [UInt32] = [0x4c534c47, 0x6474732e, 0x3035342e, 0]
            guard let memoryModel = instructions.firstIndex(where: { $0.opcode == Op.memoryModel }) else {
                throw Failure.invalidModule
            }
            instructions.insert(Instruction(opcode: Op.extInstImport, operands: [importID] + text), at: memoryModel)
        }
        // StorageBuffer became core in SPIR-V 1.3. Older modules use the
        // equivalent Uniform/BufferBlock representation of the same layout.
        let storage: UInt32 = header[1] >= 0x00010300 ? 12 : 2
        let samples = declare(Op.typeRuntimeArray, [uint])
        let block = declare(Op.typeStruct, [samples])
        let blockPointer = type(Op.typePointer, [storage, block])
        let samplePointer = type(Op.typePointer, [storage, uint])
        let noise = allocateID()
        declarations.append(Instruction(opcode: Op.variable, operands: [blockPointer, noise, storage]))
        let coordinateBlock = declare(Op.typeStruct, [float4])
        let coordinatePointer = type(Op.typePointer, [storage, coordinateBlock])
        let vectorPointer = type(Op.typePointer, [storage, float4])
        let coordinateOrigin = allocateID()
        declarations.append(Instruction(opcode: Op.variable, operands: [coordinatePointer, coordinateOrigin, storage]))
        annotations += [
            Instruction(opcode: Op.decorate, operands: [samples, 6, 4]),
            Instruction(opcode: Op.decorate, operands: [block, storage == 12 ? 2 : 3]),
            Instruction(opcode: Op.memberDecorate, operands: [block, 0, 35, 0]),
            Instruction(opcode: Op.decorate, operands: [noise, 34, 1]),
            Instruction(opcode: Op.decorate, operands: [noise, 33, 0]),
            Instruction(opcode: Op.decorate, operands: [noise, 24]),
            Instruction(opcode: Op.decorate, operands: [coordinateBlock, storage == 12 ? 2 : 3]),
            Instruction(opcode: Op.memberDecorate, operands: [coordinateBlock, 0, 35, 0]),
            Instruction(opcode: Op.decorate, operands: [coordinateOrigin, 34, 1]),
            Instruction(opcode: Op.decorate, operands: [coordinateOrigin, 33, 1]),
            Instruction(opcode: Op.decorate, operands: [coordinateOrigin, 24]),
        ]
        if header[1] >= 0x00010400 {
            appendEntryInterfaces([noise, coordinateOrigin], function: function)
        }
        let zero = constant(uint, 0)
        let mask = constant(uint, 31)
        let rowStride = constant(uint, 32)
        let byteMask = constant(uint, 255)
        let shifts = [constant(uint, 16), constant(uint, 8), zero]
        let zeroFloat = constant(float, Float(0).bitPattern)
        let divisor = constant(float, Float(255).bitPattern)
        let period = constant(float, Float(32).bitPattern)
        let scale = constant(float, Float(Float16(bitPattern: 0x2004)).bitPattern)
        let bias = constant(float, Float(Float16(bitPattern: 0x9c04)).bitPattern)
        let colorMember = color.member.map { constant(uint, $0) }
        let positionMember = position.member.map { constant(uint, $0) }

        func instruction(_ opcode: UInt32, _ operands: [UInt32]) -> Instruction {
            Instruction(opcode: opcode, operands: operands)
        }
        var functionID: UInt32?
        var wrapped: [Instruction] = []
        var returnCount = 0
        for item in instructions {
            if item.opcode == Op.function, item.operands.count >= 2 { functionID = item.operands[1] }
            if item.opcode == Op.functionReturn, functionID == function {
                returnCount += 1
                var body: [Instruction] = []
                func emit(_ opcode: UInt32, _ resultType: UInt32, _ operands: [UInt32]) -> UInt32 {
                    let id = allocateID()
                    body.append(instruction(opcode, [resultType, id] + operands))
                    return id
                }
                func half(_ value: UInt32) -> UInt32 {
                    let pair = emit(Op.compositeConstruct, float2, [value, zeroFloat])
                    let packed = emit(Op.extInst, uint, [importID, 58, pair])
                    // Masking keeps half rounding observable during translation
                    // to backends whose arithmetic uses full-width floats.
                    let low = emit(Op.bitwiseAnd, uint, [packed, constant(uint, 0xffff)])
                    let unpacked = emit(Op.extInst, float2, [importID, 62, low])
                    return emit(Op.compositeExtract, float, [unpacked, 0])
                }
                let colorAddress = colorMember.map {
                    emit(Op.accessChain, outputPointer, [color.variable, $0])
                } ?? color.variable
                let positionAddress = positionMember.map {
                    emit(Op.accessChain, inputPointer, [position.variable, $0])
                } ?? position.variable
                let result = emit(Op.load, float4, [colorAddress])
                let coordinates = emit(Op.load, float4, [positionAddress])
                let originAddress = emit(Op.accessChain, vectorPointer, [coordinateOrigin, zero])
                let origin = emit(Op.load, float4, [originAddress])
                let x = emit(Op.fAdd, float, [emit(Op.compositeExtract, float, [coordinates, 0]), emit(Op.compositeExtract, float, [origin, 0])])
                let y = emit(Op.fAdd, float, [emit(Op.compositeExtract, float, [coordinates, 1]), emit(Op.compositeExtract, float, [origin, 1])])
                let pixelX = emit(Op.bitwiseAnd, uint, [emit(Op.convertFToU, uint, [emit(Op.fMod, float, [x, period])]), mask])
                let pixelY = emit(Op.bitwiseAnd, uint, [emit(Op.convertFToU, uint, [emit(Op.fMod, float, [y, period])]), mask])
                let index = emit(Op.iAdd, uint, [emit(Op.iMul, uint, [pixelY, rowStride]), pixelX])
                let sampleAddress = emit(Op.accessChain, samplePointer, [noise, zero, index])
                let packed = emit(Op.load, uint, [sampleAddress])
                let alpha = emit(Op.compositeExtract, float, [result, 3])
                let halfAlpha = half(alpha)
                var channels: [UInt32] = []
                for component in 0..<3 {
                    let byte = emit(Op.bitwiseAnd, uint, [emit(Op.shiftRightLogical, uint, [packed, shifts[component]]), byteMask])
                    let normalized = emit(Op.fDiv, float, [emit(Op.convertUToF, float, [byte]), divisor])
                    let offset = half(emit(Op.extInst, float, [importID, 50, half(normalized), scale, bias]))
                    let channel = half(emit(Op.compositeExtract, float, [result, UInt32(component)]))
                    channels.append(half(emit(Op.extInst, float, [importID, 50, offset, halfAlpha, channel])))
                }
                let dithered = emit(Op.compositeConstruct, float4, channels + [alpha])
                body.append(instruction(Op.store, [colorAddress, dithered]))
                wrapped += body
            }
            wrapped.append(item)
            if item.opcode == Op.functionEnd { functionID = nil }
        }
        guard returnCount > 0 else {
            throw Failure.unsupportedInterface("fragment entry point has no normal return")
        }
        return try finish(wrapped)
    }

    private mutating func wrapOpacity(function: UInt32, color: Interface, effectFlags: UInt8) throws -> [UInt32] {
        let float = type(Op.typeFloat, [32])
        let uint = type(Op.typeInt, [32, 0])
        let float2 = type(Op.typeVector, [float, 2])
        let float4 = type(Op.typeVector, [float, 4])
        let outputPointer = type(Op.typePointer, [3, float4])
        let storage: UInt32 = header[1] >= 0x00010300 ? 12 : 2
        let block = declare(Op.typeStruct, [float])
        let pointer = type(Op.typePointer, [storage, block])
        let scalarPointer = type(Op.typePointer, [storage, float])
        let opacity = allocateID()
        declarations.append(Instruction(opcode: Op.variable, operands: [pointer, opacity, storage]))
        annotations += [
            Instruction(opcode: Op.decorate, operands: [block, storage == 12 ? 2 : 3]),
            Instruction(opcode: Op.memberDecorate, operands: [block, 0, 35, 0]),
            Instruction(opcode: Op.decorate, operands: [opacity, 34, 3]),
            Instruction(opcode: Op.decorate, operands: [opacity, 33, 3]),
            Instruction(opcode: Op.decorate, operands: [opacity, 24]),
        ]
        if header[1] >= 0x00010400 { appendEntryInterfaces([opacity], function: function) }
        let importID: UInt32
        if let existing = instructions.first(where: {
            $0.opcode == Op.extInstImport && String(decoding: $0.operands.dropFirst().flatMap { word in
                (0..<4).map { UInt8(truncatingIfNeeded: word >> ($0 * 8)) }
            }.prefix(while: { $0 != 0 }), as: UTF8.self) == "GLSL.std.450"
        }) {
            importID = existing.operands[0]
        } else {
            importID = allocateID()
            guard let index = instructions.firstIndex(where: { $0.opcode == Op.memoryModel }) else {
                throw Failure.invalidModule
            }
            instructions.insert(Instruction(opcode: Op.extInstImport,
                operands: [importID, 0x4c534c47, 0x6474732e, 0x3035342e, 0]), at: index)
        }
        let zero = constant(uint, 0)
        let zeroFloat = constant(float, 0)
        let mask = constant(uint, 0xffff)
        let member = color.member.map { constant(uint, $0) }
        let clip: (image: UInt32, variable: UInt32, coordinate: UInt32)?
        if effectFlags & 2 != 0 {
            let image = type(Op.typeImage, [float, 6, 0, 0, 0, 2, 0])
            let pointer = type(Op.typePointer, [0, image])
            let variable = allocateID()
            declarations.append(Instruction(opcode: Op.variable, operands: [pointer, variable, 0]))
            annotations += [
                Instruction(opcode: Op.decorate, operands: [variable, 34, 3]),
                Instruction(opcode: Op.decorate, operands: [variable, 33, 2]),
                Instruction(opcode: Op.decorate, operands: [variable, 43, 1]),
            ]
            let int = type(Op.typeInt, [32, 1])
            let int2 = type(Op.typeVector, [int, 2])
            let origin = constant(int, 0)
            let coordinate = allocateID()
            declarations.append(Instruction(opcode: Op.constantComposite,
                operands: [int2, coordinate, origin, origin]))
            // InputAttachment capability is required even when the driver
            // lowers the load to a framebuffer-fetch argument.
            if !instructions.contains(where: { $0.opcode == 17 && $0.operands == [40] }) {
                instructions.insert(Instruction(opcode: 17, operands: [40]), at: 0)
            }
            if header[1] >= 0x00010400 { appendEntryInterfaces([variable], function: function) }
            clip = (image, variable, coordinate)
        } else {
            clip = nil
        }
        let oneFloat = constant(float, Float(1).bitPattern)
        var functionID: UInt32?
        var wrapped: [Instruction] = []
        var returns = 0
        for instruction in instructions {
            if instruction.opcode == Op.function { functionID = instruction.operands[1] }
            if instruction.opcode == Op.functionReturn, functionID == function {
                returns += 1
                var body: [Instruction] = []
                func emit(_ opcode: UInt32, _ resultType: UInt32, _ operands: [UInt32]) -> UInt32 {
                    let id = allocateID()
                    body.append(Instruction(opcode: opcode, operands: [resultType, id] + operands))
                    return id
                }
                func half(_ value: UInt32) -> UInt32 {
                    let pair = emit(Op.compositeConstruct, float2, [value, zeroFloat])
                    let packed = emit(Op.extInst, uint, [importID, 58, pair])
                    let low = emit(Op.bitwiseAnd, uint, [packed, mask])
                    let unpacked = emit(Op.extInst, float2, [importID, 62, low])
                    return emit(Op.compositeExtract, float, [unpacked, 0])
                }
                let alpha = half(emit(Op.load, float, [emit(Op.accessChain, scalarPointer, [opacity, zero])]))
                let address = member.map { emit(Op.accessChain, outputPointer, [color.variable, $0]) }
                    ?? color.variable
                let result = emit(Op.load, float4, [address])
                var channels = (0..<4).map { index in
                    half(emit(Op.fMul, float, [half(emit(Op.compositeExtract, float, [result, UInt32(index)])), alpha]))
                }
                if let clip {
                    let input = emit(Op.imageRead, float4, [emit(Op.load, clip.image, [clip.variable]), clip.coordinate])
                    let coverage = half(emit(Op.compositeExtract, float, [input, 0]))
                    channels = channels.map { half(emit(Op.fMul, float, [$0, coverage])) }
                }
                if effectFlags & 4 != 0 {
                    var coverage = channels[3]
                    if effectFlags & 8 != 0 { coverage = half(emit(Op.fSub, float, [oneFloat, coverage])) }
                    channels = Array(repeating: coverage, count: 4)
                }
                let scaled = emit(Op.compositeConstruct, float4, channels)
                body.append(Instruction(opcode: Op.store, operands: [address, scaled]))
                wrapped += body
            }
            wrapped.append(instruction)
            if instruction.opcode == Op.functionEnd { functionID = nil }
        }
        guard returns > 0 else { throw Failure.unsupportedInterface("fragment entry point has no normal return") }
        return try finish(wrapped)
    }

    private mutating func wrapAccumulator(function: UInt32, color: Interface,
                                         masked: Bool, evenOdd: Bool, blend: UInt32?,
                                         colorAttachment: UInt32) throws -> [UInt32] {
        guard blend == nil || blend == 25 && (colorAttachment == 0 || colorAttachment == 2) else {
            throw Failure.unsupportedInterface("unsupported accumulator blend")
        }
        let float = type(Op.typeFloat, [32])
        let uint = type(Op.typeInt, [32, 0])
        let float2 = type(Op.typeVector, [float, 2])
        let float4 = type(Op.typeVector, [float, 4])
        let outputPointer = type(Op.typePointer, [3, float4])
        let image = type(Op.typeImage, [float, 6, 0, 0, 0, 2, 0])
        let imagePointer = type(Op.typePointer, [0, image])
        let coverage = allocateID()
        declarations.append(Instruction(opcode: Op.variable, operands: [imagePointer, coverage, 0]))
        annotations += [
            Instruction(opcode: Op.decorate, operands: [coverage, 34, 3]),
            Instruction(opcode: Op.decorate, operands: [coverage, 33, 2]),
            Instruction(opcode: Op.decorate, operands: [coverage, 43, 1]),
        ]
        let resetPointer = type(Op.typePointer, [3, float4])
        let reset = allocateID()
        declarations.append(Instruction(opcode: Op.variable, operands: [resetPointer, reset, 3]))
        annotations.append(Instruction(opcode: Op.decorate, operands: [reset, 30, 1]))
        appendEntryInterfaces([reset], function: function)
        if header[1] >= 0x00010400 { appendEntryInterfaces([coverage], function: function) }
        if !instructions.contains(where: { $0.opcode == 17 && $0.operands == [40] }) {
            instructions.insert(Instruction(opcode: 17, operands: [40]), at: 0)
        }
        let int = type(Op.typeInt, [32, 1])
        let int2 = type(Op.typeVector, [int, 2])
        let origin = constant(int, 0)
        let coordinate = allocateID()
        declarations.append(Instruction(opcode: Op.constantComposite,
            operands: [int2, coordinate, origin, origin]))
        let destination: UInt32?
        if blend != nil {
            let variable = allocateID()
            declarations.append(Instruction(opcode: Op.variable, operands: [imagePointer, variable, 0]))
            annotations += [
                Instruction(opcode: Op.decorate, operands: [variable, 34, 3]),
                Instruction(opcode: Op.decorate, operands: [variable, 33, 4]),
                Instruction(opcode: Op.decorate, operands: [variable, 43, colorAttachment]),
            ]
            if header[1] >= 0x00010400 { appendEntryInterfaces([variable], function: function) }
            destination = variable
        } else {
            destination = nil
        }
        let importID: UInt32
        if let existing = instructions.first(where: {
            $0.opcode == Op.extInstImport && String(decoding: $0.operands.dropFirst().flatMap { word in
                (0..<4).map { UInt8(truncatingIfNeeded: word >> ($0 * 8)) }
            }.prefix(while: { $0 != 0 }), as: UTF8.self) == "GLSL.std.450"
        }) {
            importID = existing.operands[0]
        } else {
            importID = allocateID()
            guard let index = instructions.firstIndex(where: { $0.opcode == Op.memoryModel }) else {
                throw Failure.invalidModule
            }
            instructions.insert(Instruction(opcode: Op.extInstImport,
                operands: [importID, 0x4c534c47, 0x6474732e, 0x3035342e, 0]), at: index)
        }
        let oneFloat = constant(float, Float(1).bitPattern)
        let zeroFloat = constant(float, 0)
        let mask = constant(uint, 0xffff)
        let member = color.member.map { constant(uint, $0) }
        var functionID: UInt32?
        var wrapped: [Instruction] = []
        var returns = 0
        for instruction in instructions {
            if instruction.opcode == Op.function { functionID = instruction.operands[1] }
            if instruction.opcode == Op.functionReturn, functionID == function {
                returns += 1
                var body: [Instruction] = []
                func emit(_ opcode: UInt32, _ resultType: UInt32, _ operands: [UInt32]) -> UInt32 {
                    let id = allocateID()
                    body.append(Instruction(opcode: opcode, operands: [resultType, id] + operands))
                    return id
                }
                func half(_ value: UInt32) -> UInt32 {
                    let pair = emit(Op.compositeConstruct, float2, [value, zeroFloat])
                    let packed = emit(Op.extInst, uint, [importID, 58, pair])
                    let low = emit(Op.bitwiseAnd, uint, [packed, mask])
                    let unpacked = emit(Op.extInst, float2, [importID, 62, low])
                    return emit(Op.compositeExtract, float, [unpacked, 0])
                }
                let input = emit(Op.imageRead, float4, [emit(Op.load, image, [coverage]), coordinate])
                let winding = half(emit(Op.compositeExtract, float, [input, 1]))
                let magnitude = emit(Op.extInst, float, [importID, 4, winding])
                var alpha: UInt32
                if evenOdd {
                    let fraction = half(emit(Op.extInst, float, [importID, 10, magnitude]))
                    let integral = half(emit(Op.fSub, float, [magnitude, fraction]))
                    let parity = emit(Op.bitwiseAnd, uint, [emit(Op.convertFToU, uint, [integral]), constant(uint, 1)])
                    let isEven = emit(Op.iEqual, type(Op.typeBool, []), [parity, constant(uint, 0)])
                    let inverse = half(emit(Op.fSub, float, [oneFloat, fraction]))
                    alpha = emit(Op.select, float, [isEven, fraction, inverse])
                } else {
                    alpha = emit(Op.extInst, float, [importID, 43, magnitude, zeroFloat, oneFloat])
                }
                if masked {
                    let clip = half(emit(Op.compositeExtract, float, [input, 0]))
                    alpha = half(emit(Op.fMul, float, [alpha, clip]))
                }
                let address = member.map { emit(Op.accessChain, outputPointer, [color.variable, $0]) }
                    ?? color.variable
                let result = emit(Op.load, float4, [address])
                let channels: [UInt32]
                if let destination {
                    // Accumulator shape stays in the final mix coverage.
                    // Clip scales that coverage without changing the paint.
                    let target = emit(Op.imageRead, float4, [emit(Op.load, image, [destination]), coordinate])
                    func source(_ index: UInt32) -> UInt32 {
                        half(emit(Op.compositeExtract, float, [result, index]))
                    }
                    let inverseSourceAlpha = half(emit(Op.fSub, float, [oneFloat, source(3)]))
                    let inverseTargetAlpha = half(emit(Op.fSub, float,
                        [oneFloat, half(emit(Op.compositeExtract, float, [target, 3]))]))
                    channels = (0..<4).map { index in
                        let destination = half(emit(Op.compositeExtract, float, [target, UInt32(index)]))
                        let paint = source(UInt32(index))
                        let outside = half(emit(Op.fMul, float, [paint, inverseTargetAlpha]))
                        let combined = half(emit(Op.extInst, float,
                            [importID, 50, destination, inverseSourceAlpha, outside]))
                        let composed = half(emit(Op.extInst, float,
                            [importID, 50, destination, paint, combined]))
                        return half(emit(Op.extInst, float, [importID, 46, destination, composed, alpha]))
                    }
                } else {
                    channels = (0..<4).map { index in
                        half(emit(Op.fMul, float,
                            [half(emit(Op.compositeExtract, float, [result, UInt32(index)])), alpha]))
                    }
                }
                let scaled = emit(Op.compositeConstruct, float4, channels)
                body.append(Instruction(opcode: Op.store, operands: [address, scaled]))
                let cleared = emit(Op.compositeConstruct, float4, [zeroFloat, zeroFloat, zeroFloat, zeroFloat])
                body.append(Instruction(opcode: Op.store, operands: [reset, cleared]))
                wrapped += body
            }
            wrapped.append(instruction)
            if instruction.opcode == Op.functionEnd { functionID = nil }
        }
        guard returns > 0 else { throw Failure.unsupportedInterface("fragment entry point has no normal return") }
        return try finish(wrapped)
    }

    private mutating func wrapPrimitive(function: UInt32,
                                     interfaces: Set<UInt32>, color: Interface, kind: UInt32,
                                     masked: Bool, preservesHalf: Bool, blend: UInt32?,
                                     colorAttachment: UInt32) throws -> [UInt32] {
        guard blend == nil || (colorAttachment == 0 || colorAttachment == 2) &&
                (blend == 25 || kind == 2 && !masked && blend! <= 1 || kind == 3 && blend == 0) else {
            throw Failure.unsupportedInterface("unsupported primitive blend")
        }
        guard interface(storage: 1, decoration: 30, value: 3, ids: interfaces) == nil else {
            throw Failure.unsupportedInterface("location 3 is reserved for primitive coverage")
        }
        let float = type(Op.typeFloat, [32])
        let uint = type(Op.typeInt, [32, 0])
        let boolean = type(Op.typeBool, [])
        let float2 = type(Op.typeVector, [float, 2])
        let float4 = type(Op.typeVector, [float, 4])
        let outputPointer = type(Op.typePointer, [3, float4])
        let inputPointer = type(Op.typePointer, [1, float2])
        let position = allocateID()
        declarations.append(Instruction(opcode: Op.variable, operands: [inputPointer, position, 1]))
        annotations += [Instruction(opcode: Op.decorate, operands: [position, 30, 3]),
                        Instruction(opcode: Op.decorate, operands: [position, 13])]
        appendEntryInterfaces([position], function: function)
        let pixelPosition: (input: Interface, pointer: UInt32)?
        if kind == 3, !masked {
            let pointer = type(Op.typePointer, [1, float4])
            let input = try fragmentPosition(function: function, interfaces: interfaces,
                                             float4: float4, pointer: pointer)
            pixelPosition = (input, pointer)
        } else {
            pixelPosition = nil
        }

        let importID: UInt32
        if let existing = instructions.first(where: {
            $0.opcode == Op.extInstImport && String(decoding: $0.operands.dropFirst().flatMap { word in
                (0..<4).map { UInt8(truncatingIfNeeded: word >> ($0 * 8)) }
            }.prefix(while: { $0 != 0 }), as: UTF8.self) == "GLSL.std.450"
        }) {
            importID = existing.operands[0]
        } else {
            importID = allocateID()
            guard let memoryModel = instructions.firstIndex(where: { $0.opcode == Op.memoryModel }) else {
                throw Failure.invalidModule
            }
            instructions.insert(Instruction(opcode: Op.extInstImport,
                operands: [importID, 0x4c534c47, 0x6474732e, 0x3035342e, 0]), at: memoryModel)
        }
        // Prepared task coverage retains explicit binary16 conversion
        // boundaries, including the hard distance threshold. The separate
        // command receiver keeps its preceding compiler policy.
        if preservesHalf {
            if !instructions.contains(where: { $0.opcode == 17 && $0.operands == [4467] }) {
                instructions.insert(Instruction(opcode: 17, operands: [4467]), at: 0)
            }
            if header[1] < 0x00010400 {
                var bytes = Array("SPV_KHR_float_controls".utf8) + [0]
                while bytes.count % 4 != 0 { bytes.append(0) }
                let words = stride(from: 0, to: bytes.count, by: 4).map { offset in
                    (0..<4).reduce(UInt32(0)) { $0 | UInt32(bytes[offset + $1]) << ($1 * 8) }
                }
                if !instructions.contains(where: { $0.opcode == 10 && $0.operands == words }),
                   let index = instructions.firstIndex(where: { $0.opcode != 17 }) {
                    instructions.insert(Instruction(opcode: 10, operands: words), at: index)
                }
            }
            let rounding = Instruction(opcode: 16, operands: [function, 4462, 16])
            if !instructions.contains(where: { $0.opcode == rounding.opcode && $0.operands == rounding.operands }),
               let index = instructions.lastIndex(where: { $0.opcode == Op.entryPoint || $0.opcode == 16 }) {
                instructions.insert(rounding, at: index + 1)
            }
        }
        let storage: UInt32 = header[1] >= 0x00010300 ? 12 : 2
        let rowArray: UInt32?
        let block: UInt32
        if pixelPosition != nil {
            let array = declare(Op.typeRuntimeArray, [float])
            annotations.append(Instruction(opcode: Op.decorate, operands: [array, 6, 4]))
            rowArray = array
            block = declare(Op.typeStruct, [float4, float4, float4, float4, array])
            annotations.append(Instruction(opcode: Op.memberDecorate, operands: [block, 3, 35, 48]))
            annotations.append(Instruction(opcode: Op.memberDecorate, operands: [block, 4, 35, 64]))
        } else {
            rowArray = nil
            block = declare(Op.typeStruct, [float4, float4, float4])
        }
        let rowPointer = rowArray.map { _ in type(Op.typePointer, [storage, float]) }
        let pointer = type(Op.typePointer, [storage, block])
        let vectorPointer = type(Op.typePointer, [storage, float4])
        let geometry = allocateID()
        declarations.append(Instruction(opcode: Op.variable, operands: [pointer, geometry, storage]))
        annotations += [
            Instruction(opcode: Op.decorate, operands: [block, storage == 12 ? 2 : 3]),
            Instruction(opcode: Op.memberDecorate, operands: [block, 0, 35, 0]),
            Instruction(opcode: Op.memberDecorate, operands: [block, 1, 35, 16]),
            Instruction(opcode: Op.memberDecorate, operands: [block, 2, 35, 32]),
            Instruction(opcode: Op.decorate, operands: [geometry, 34, 3]),
            Instruction(opcode: Op.decorate, operands: [geometry, 33, 1]),
            Instruction(opcode: Op.decorate, operands: [geometry, 24]),
        ]
        if header[1] >= 0x00010400 { appendEntryInterfaces([geometry], function: function) }
        let zero = constant(uint, 0), one = constant(uint, 1), two = constant(uint, 2)
        let zeroFloat = constant(float, Float(0).bitPattern)
        let oneFloat = constant(float, Float(1).bitPattern)
        let halfFloat = constant(float, Float(0.5).bitPattern)
        let negativeTwo = constant(float, Float(-2).bitPattern)
        let threeFloat = constant(float, Float(3).bitPattern)
        let mask = constant(uint, 0xffff)
        let member = color.member.map { constant(uint, $0) }
        let clip: (image: UInt32, variable: UInt32, coordinate: UInt32)?
        if masked {
            let image = type(Op.typeImage, [float, 6, 0, 0, 0, 2, 0])
            let pointer = type(Op.typePointer, [0, image])
            let variable = allocateID()
            declarations.append(Instruction(opcode: Op.variable, operands: [pointer, variable, 0]))
            annotations += [
                Instruction(opcode: Op.decorate, operands: [variable, 34, 3]),
                Instruction(opcode: Op.decorate, operands: [variable, 33, 2]),
                Instruction(opcode: Op.decorate, operands: [variable, 43, 1]),
            ]
            let int = type(Op.typeInt, [32, 1])
            let int2 = type(Op.typeVector, [int, 2])
            let origin = constant(int, 0)
            let coordinate = allocateID()
            declarations.append(Instruction(opcode: Op.constantComposite,
                operands: [int2, coordinate, origin, origin]))
            // InputAttachment capability is required even when the driver
            // lowers the load to a framebuffer-fetch argument.
            if !instructions.contains(where: { $0.opcode == 17 && $0.operands == [40] }) {
                instructions.insert(Instruction(opcode: 17, operands: [40]), at: 0)
            }
            if header[1] >= 0x00010400 { appendEntryInterfaces([variable], function: function) }
            clip = (image, variable, coordinate)
        } else {
            clip = nil
        }
        let destination: (image: UInt32, variable: UInt32, coordinate: UInt32)?
        if blend != nil {
            let image = type(Op.typeImage, [float, 6, 0, 0, 0, 2, 0])
            let pointer = type(Op.typePointer, [0, image])
            let variable = allocateID()
            declarations.append(Instruction(opcode: Op.variable, operands: [pointer, variable, 0]))
            annotations += [
                Instruction(opcode: Op.decorate, operands: [variable, 34, 3]),
                Instruction(opcode: Op.decorate, operands: [variable, 33, 4]),
                Instruction(opcode: Op.decorate, operands: [variable, 43, colorAttachment]),
            ]
            let int = type(Op.typeInt, [32, 1])
            let int2 = type(Op.typeVector, [int, 2])
            let origin = constant(int, 0)
            let coordinate = allocateID()
            declarations.append(Instruction(opcode: Op.constantComposite,
                operands: [int2, coordinate, origin, origin]))
            if !instructions.contains(where: { $0.opcode == 17 && $0.operands == [40] }) {
                instructions.insert(Instruction(opcode: 17, operands: [40]), at: 0)
            }
            if header[1] >= 0x00010400 { appendEntryInterfaces([variable], function: function) }
            destination = (image, variable, coordinate)
        } else {
            destination = nil
        }
        var functionID: UInt32?
        var wrapped: [Instruction] = []
        var returns = 0
        for item in instructions {
            if item.opcode == Op.function, item.operands.count >= 2 { functionID = item.operands[1] }
            if item.opcode == Op.functionReturn, functionID == function {
                returns += 1
                var body: [Instruction] = []
                func emit(_ opcode: UInt32, _ resultType: UInt32, _ operands: [UInt32]) -> UInt32 {
                    let id = allocateID()
                    body.append(Instruction(opcode: opcode, operands: [resultType, id] + operands))
                    return id
                }
                func half(_ value: UInt32) -> UInt32 {
                    let pair = emit(Op.compositeConstruct, float2, [value, zeroFloat])
                    let packed = emit(Op.extInst, uint, [importID, 58, pair])
                    let low = emit(Op.bitwiseAnd, uint, [packed, mask])
                    let unpacked = emit(Op.extInst, float2, [importID, 62, low])
                    if preservesHalf {
                        annotations.append(Instruction(opcode: Op.decorate, operands: [unpacked, 42]))
                    }
                    return emit(Op.compositeExtract, float, [unpacked, 0])
                }
                func component(_ value: UInt32, _ index: UInt32) -> UInt32 {
                    emit(Op.compositeExtract, float, [value, index])
                }
                let shapeAddress = emit(Op.accessChain, vectorPointer, [geometry, zero])
                let shape = emit(Op.load, float4, [shapeAddress])
                let modeAddress = emit(Op.accessChain, vectorPointer, [geometry, one])
                let mode = emit(Op.load, float4, [modeAddress])
                let cornersAddress = emit(Op.accessChain, vectorPointer, [geometry, two])
                let corners = emit(Op.load, float4, [cornersAddress])
                var coordinates = emit(Op.load, float2, [position])
                if let pixelPosition, let rowPointer {
                    let input = pixelPosition.input
                    let address = input.member.map {
                        emit(Op.accessChain, pixelPosition.pointer, [input.variable, constant(uint, $0)])
                    } ?? input.variable
                    let pixel = emit(Op.load, float4, [address])
                    let fragY = component(pixel, 1)
                    var y = component(coordinates, 1)
                    if preservesHalf {
                        let scale = component(mode, 3)
                        let center = component(corners, 3)
                        let relativeY = emit(Op.fSub, float, [fragY, center])
                        let pixelY = emit(Op.fMul, float, [relativeY, scale])
                        let useVarying = emit(Op.fOrdEqual, boolean, [scale, zeroFloat])
                        y = emit(Op.select, float, [useVarying, y, pixelY])
                    }
                    let three = constant(uint, 3)
                    let four = constant(uint, 4)
                    let rowInfo = emit(Op.load, float4, [emit(Op.accessChain, vectorPointer, [geometry, three])])
                    let row = emit(Op.fSub, float, [fragY, component(rowInfo, 0)])
                    let clamped = emit(Op.extInst, float, [importID, 43, row, zeroFloat, component(rowInfo, 1)])
                    let index = emit(Op.convertFToU, uint, [clamped])
                    let prepared = emit(Op.load, float, [emit(Op.accessChain, rowPointer, [geometry, four, index])])
                    let usePrepared = emit(Op.fOrdEqual, boolean, [component(rowInfo, 2), oneFloat])
                    y = emit(Op.select, float, [usePrepared, prepared, y])
                    coordinates = emit(Op.compositeConstruct, float2, [component(coordinates, 0), y])
                }
                let absolute = emit(Op.extInst, float2, [importID, 4, coordinates])
                let edges = emit(Op.compositeConstruct, float2, [component(shape, 0), component(shape, 1)])
                let q = emit(Op.fSub, float2, [absolute, edges])
                let zeroPair = emit(Op.compositeConstruct, float2, [zeroFloat, zeroFloat])
                func scalar(_ value: Float) -> UInt32 { constant(float, value.bitPattern) }
                func add(_ x: UInt32, _ y: UInt32) -> UInt32 { emit(Op.fAdd, float, [x, y]) }
                func subtract(_ x: UInt32, _ y: UInt32) -> UInt32 { emit(Op.fSub, float, [x, y]) }
                func multiply(_ x: UInt32, _ y: UInt32) -> UInt32 { emit(Op.fMul, float, [x, y]) }
                func minimum(_ x: UInt32, _ y: UInt32) -> UInt32 { emit(Op.extInst, float, [importID, 37, x, y]) }
                func maximum(_ x: UInt32, _ y: UInt32) -> UInt32 { emit(Op.extInst, float, [importID, 40, x, y]) }
                func fused(_ x: UInt32, _ y: UInt32, _ z: UInt32) -> UInt32 {
                    emit(Op.extInst, float, [importID, 50, x, y, z])
                }
                func choose(_ condition: UInt32, _ yes: UInt32, _ no: UInt32) -> UInt32 {
                    emit(Op.select, float, [condition, yes, no])
                }
                func below(_ x: UInt32, _ y: UInt32) -> UInt32 { emit(Op.fOrdLessThan, boolean, [x, y]) }
                func pair(_ x: UInt32, _ y: UInt32) -> UInt32 { emit(Op.compositeConstruct, float2, [x, y]) }
                func length(_ value: UInt32) -> UInt32 { emit(Op.extInst, float, [importID, 66, value]) }
                func continuousLength(_ value: UInt32, _ radius: UInt32) -> UInt32 {
                    let l = length(value)
                    let absolute = emit(Op.extInst, float2, [importID, 4, value])
                    let x = component(absolute, 0), y = component(absolute, 1)
                    let a = minimum(x, y)
                    let b = fused(maximum(subtract(radius, l), zeroFloat), scalar(0.25), maximum(x, y))
                    let denominator = add(multiply(a, scalar(0.361)), multiply(b, scalar(0.639)))
                    let t = choose(emit(Op.fOrdEqual, boolean, [denominator, zeroFloat]), zeroFloat,
                                   emit(Op.fDiv, float, [a, denominator]))
                    let polynomial = multiply(multiply(multiply(t, t), t),
                        fused(t, fused(t, scalar(-0.538410), scalar(1.346025)), scalar(-0.897350)))
                    return fused(polynomial, radius, l)
                }
                func boxDistance(_ offset: UInt32, _ radius: UInt32, continuous: Bool) -> UInt32 {
                    let outer = emit(Op.extInst, float2, [importID, 40, offset, zeroPair])
                    let inner = minimum(maximum(component(offset, 0), component(offset, 1)), zeroFloat)
                    let distance = continuous ? continuousLength(outer, radius) : length(outer)
                    return subtract(add(distance, inner), radius)
                }
                func cornerDistance(_ point: UInt32, _ radius: UInt32, continuous: Bool) -> UInt32 {
                    let x = component(point, 0), y = component(point, 1)
                    let dx = subtract(x, radius), dy = subtract(y, radius)
                    let distance = continuous ? continuousLength(pair(dx, dy), radius) : length(pair(dx, dy))
                    let selected = choose(below(dx, zeroFloat),
                        choose(below(dy, zeroFloat), subtract(distance, radius), subtract(zeroFloat, x)),
                        choose(below(dy, zeroFloat), subtract(zeroFloat, y), subtract(zeroFloat, maximum(x, y))))
                    return choose(emit(Op.fOrdEqual, boolean, [radius, zeroFloat]),
                                  maximum(subtract(zeroFloat, x), subtract(zeroFloat, y)), selected)
                }
                let radius = component(corners, 0)
                var distance: UInt32
                switch kind {
                case 3, 4:
                    distance = boxDistance(q, radius, continuous: kind == 4)
                case 5:
                    distance = subtract(length(coordinates), radius)
                case 6, 7:
                    let px = component(coordinates, 0), py = component(coordinates, 1)
                    let quadrantRadius = choose(below(py, zeroFloat),
                        choose(below(px, zeroFloat), radius, component(corners, 1)),
                        choose(below(px, zeroFloat), component(corners, 3), component(corners, 2)))
                    let rounded = emit(Op.fSub, float2,
                        [emit(Op.fAdd, float2, [absolute, pair(quadrantRadius, quadrantRadius)]), edges])
                    distance = boxDistance(rounded, quadrantRadius, continuous: kind == 7)
                case 8, 9:
                    let px = component(coordinates, 0), py = component(coordinates, 1)
                    let ex = component(edges, 0), ey = component(edges, 1)
                    let tl = cornerDistance(pair(add(px, ex), add(py, ey)), radius, continuous: kind == 9)
                    let tr = cornerDistance(pair(subtract(ex, px), add(py, ey)), component(corners, 1), continuous: kind == 9)
                    let br = cornerDistance(pair(subtract(ex, px), subtract(ey, py)), component(corners, 2), continuous: kind == 9)
                    let bl = cornerDistance(pair(add(px, ex), subtract(ey, py)), component(corners, 3), continuous: kind == 9)
                    distance = maximum(maximum(maximum(tl, tr), br), bl)
                case 10:
                    let continuousVector = emit(Op.extInst, float2, [importID, 40,
                        emit(Op.fAdd, float2, [q, pair(radius, radius)]), zeroPair])
                    let continuous = subtract(continuousLength(continuousVector, radius), radius)
                    let secondRadius = component(corners, 1)
                    let circularVector = emit(Op.fAdd, float2, [q, pair(secondRadius, secondRadius)])
                    let circular = subtract(length(emit(Op.extInst, float2, [importID, 40, circularVector, zeroPair])), secondRadius)
                    let cx = component(circularVector, 0), cy = component(circularVector, 1)
                    let inverseLength = emit(Op.extInst, float, [importID, 32, add(multiply(cx, cx), multiply(cy, cy))])
                    let weight = emit(Op.extInst, float, [importID, 43,
                        add(multiply(multiply(cx, inverseLength), component(corners, 2)),
                            multiply(multiply(cy, inverseLength), component(corners, 3))), zeroFloat, oneFloat])
                    distance = emit(Op.extInst, float, [importID, 46, continuous, circular, multiply(weight, weight)])
                default:
                    distance = maximum(component(q, 0), component(q, 1))
                }
                let strokeRadius = component(mode, 2)
                distance = choose(below(zeroFloat, strokeRadius),
                    subtract(emit(Op.extInst, float, [importID, 4, distance]), strokeRadius), distance)
                let factor: UInt32
                if kind == 1 {
                    factor = oneFloat
                } else if kind == 11 {
                    let footprint = emit(Op.fwidth, float2, [coordinates])
                    let halfPair = emit(Op.compositeConstruct, float2, [halfFloat, halfFloat])
                    let negativeFootprint = emit(Op.fSub, float2, [zeroPair, footprint])
                    let negativeEdges = emit(Op.fSub, float2, [zeroPair, edges])
                    let lower = emit(Op.extInst, float2, [importID, 40,
                        emit(Op.extInst, float2, [importID, 50, negativeFootprint, halfPair, coordinates]),
                        negativeEdges])
                    let upper = emit(Op.extInst, float2, [importID, 37,
                        emit(Op.extInst, float2, [importID, 50, footprint, halfPair, coordinates]), edges])
                    let overlap = emit(Op.extInst, float2,
                        [importID, 40, emit(Op.fSub, float2, [upper, lower]), zeroPair])
                    let area = half(emit(Op.extInst, float, [importID, 43,
                        emit(Op.fDiv, float, [emit(Op.fMul, float, [component(overlap, 0), component(overlap, 1)]),
                            emit(Op.fMul, float, [component(footprint, 0), component(footprint, 1)])]),
                        zeroFloat, oneFloat]))
                    factor = area
                } else {
                    let width = emit(Op.fwidth, float, [distance])
                    let threshold = half(emit(Op.fMul, float, [half(width), halfFloat]))
                    var hardThreshold = threshold
                    if kind == 3, !masked {
                        // Scaling the packed derivative retains the first Half
                        // rounding through the strict prepared-coverage test.
                        let pair = emit(Op.compositeConstruct, float2, [width, zeroFloat])
                        let packed = emit(Op.extInst, uint, [importID, 58, pair])
                        let magnitude = emit(Op.bitwiseAnd, uint, [packed, constant(uint, 0x7fff)])
                        let exponent = emit(Op.shiftRightLogical, uint, [magnitude, constant(uint, 10)])
                        let special = emit(Op.iEqual, boolean, [exponent, constant(uint, 31)])
                        let isTiny = emit(Op.iEqual, boolean,
                            [emit(Op.shiftRightLogical, uint, [exponent, one]), zero])
                        let truncated = emit(Op.shiftRightLogical, uint, [magnitude, one])
                        // Subnormal results round to nearest-even. A finite
                        // normal result only needs an exponent decrement.
                        let tieOdd = emit(Op.iEqual, boolean,
                            [emit(Op.bitwiseAnd, uint, [magnitude, constant(uint, 3)]), constant(uint, 3)])
                        let tiny = emit(Op.iAdd, uint, [truncated, emit(Op.select, uint, [tieOdd, one, zero])])
                        let normal = emit(Op.iSub, uint, [magnitude, constant(uint, 1024)])
                        let scaled = emit(Op.select, uint, [special, magnitude,
                            emit(Op.select, uint, [isTiny, tiny, normal])])
                        let scaledExponent = emit(Op.shiftRightLogical, uint, [scaled, constant(uint, 10)])
                        let isSubnormal = emit(Op.iEqual, boolean, [scaledExponent, zero])
                        let mantissa = emit(Op.bitwiseAnd, uint, [scaled, constant(uint, 1023)])
                        let subnormal = emit(Op.fMul, float, [emit(Op.convertUToF, float, [mantissa]),
                            constant(float, Float(0x1p-24).bitPattern)])
                        let exponentOffset = emit(Op.select, uint,
                            [special, constant(uint, 224 << 10), constant(uint, 112 << 10)])
                        let normalBits = emit(Op.shiftLeftLogical, uint,
                            [emit(Op.iAdd, uint, [scaled, exponentOffset]), constant(uint, 13)])
                        let unsignedBits = emit(Op.select, uint,
                            [isSubnormal, emit(Op.bitcast, uint, [subnormal]), normalBits])
                        let sign = emit(Op.shiftLeftLogical, uint,
                            [emit(Op.bitwiseAnd, uint, [packed, constant(uint, 0x8000)]), constant(uint, 16)])
                        hardThreshold = emit(Op.bitcast, float, [emit(Op.bitwiseOr, uint, [unsignedBits, sign])])
                    }
                    let inside = emit(Op.fOrdLessThan, boolean, [distance, hardThreshold])
                    let hard = emit(Op.select, float, [inside, oneFloat, zeroFloat])
                    let t = half(emit(Op.extInst, float, [importID, 43,
                        half(emit(Op.fDiv, float, [half(emit(Op.fSub, float, [threshold, half(distance)])),
                            half(emit(Op.fAdd, float, [threshold, threshold]))])), zeroFloat, oneFloat]))
                    let smooth = half(emit(Op.fMul, float, [half(emit(Op.fMul, float, [t, t])),
                        half(emit(Op.extInst, float, [importID, 50, t, negativeTwo, threeFloat]))]))
                    let isHard = emit(Op.fOrdEqual, boolean, [component(mode, 1), oneFloat])
                    let distanceCoverage = emit(Op.select, float, [isHard, hard, smooth])
                    factor = distanceCoverage
                }
                let shapeAlpha = half(emit(Op.fMul, float, [half(component(shape, 3)), factor]))
                var alpha = shapeAlpha
                if let clip {
                    let image = emit(Op.load, clip.image, [clip.variable])
                    let input = emit(Op.imageRead, float4, [image, clip.coordinate])
                    let coverage = half(component(input, 0))
                    alpha = blend == 25 ? coverage : half(emit(Op.fMul, float, [coverage, alpha]))
                }
                let address = member.map { emit(Op.accessChain, outputPointer, [color.variable, $0]) }
                    ?? color.variable
                let result = emit(Op.load, float4, [address])
                let channels: [UInt32]
                if let destination {
                    // A masked multiply applies geometry to paint, then mixes
                    // the composed result using independent clip coverage.
                    func paintComponent(_ index: UInt32) -> UInt32 {
                        let value = half(component(result, index))
                        return blend == 25 && masked ? half(emit(Op.fMul, float, [value, shapeAlpha])) : value
                    }
                    let image = emit(Op.load, destination.image, [destination.variable])
                    let input = emit(Op.imageRead, float4, [image, destination.coordinate])
                    let inverseSourceAlpha = blend == 25 ? half(emit(Op.fSub, float,
                        [oneFloat, paintComponent(3)])) : zeroFloat
                    let inverseTargetAlpha = blend == 25 ? half(emit(Op.fSub, float,
                        [oneFloat, half(component(input, 3))])) : zeroFloat
                    channels = (0..<4).map { index in
                        let target = half(component(input, UInt32(index)))
                        let source = blend == 1 ? zeroFloat : paintComponent(UInt32(index))
                        let composed: UInt32
                        if blend == 25 {
                            let sourceOutside = half(emit(Op.fMul, float, [source, inverseTargetAlpha]))
                            let outside = half(emit(Op.extInst, float,
                                [importID, 50, target, inverseSourceAlpha, sourceOutside]))
                            composed = half(emit(Op.extInst, float, [importID, 50, target, source, outside]))
                        } else {
                            composed = source
                        }
                        return half(emit(Op.extInst, float, [importID, 46, target, composed, alpha]))
                    }
                } else {
                    channels = (0..<4).map { index in
                        half(emit(Op.fMul, float, [half(component(result, UInt32(index))), alpha]))
                    }
                }
                let covered = emit(Op.compositeConstruct, float4, channels)
                body.append(Instruction(opcode: Op.store, operands: [address, covered]))
                wrapped += body
            }
            wrapped.append(item)
            if item.opcode == Op.functionEnd { functionID = nil }
        }
        guard returns > 0 else {
            throw Failure.unsupportedInterface("fragment entry point has no normal return")
        }
        return try finish(wrapped)
    }

    private mutating func finish(_ body: [Instruction]) throws -> [UInt32] {
        var wrapped = body
        // Annotations precede type/global declarations; newly allocated types
        // and constants precede every function, including all injected uses.
        guard let firstDeclaration = wrapped.firstIndex(where: { (19...39).contains($0.opcode) }),
              let firstFunction = wrapped.firstIndex(where: { $0.opcode == Op.function }) else {
            throw Failure.invalidModule
        }
        wrapped.insert(contentsOf: declarations, at: firstFunction)
        wrapped.insert(contentsOf: annotations, at: firstDeclaration)
        header[3] = nextID
        return header + wrapped.flatMap(\.words)
    }
}
