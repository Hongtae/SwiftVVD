//
//  File: RBCustomShader+Arguments.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

extension RBShader {
    // Backend-only implicit inputs are kept separate from public arguments.
    // The eight vectors match the portable custom_shader.hlsli declaration.
    struct DrawingContext {
        var vectors: [SIMD2<Float>]

        private static let names = ["positionX", "positionY", "positionOrigin", "layerX", "layerY", "layerOrigin",
                                    "layerMinimum", "layerMaximum"]

        static func validateLayout(_ member: ShaderResourceStructMember) throws {
            guard member.dataType == .struct, member.count == 1, member.size == 64,
                  member.members.count == names.count else {
                throw ShaderLibrary.BackendError.invalidDrawingContext
            }
            for index in names.indices {
                let field = member.members[index]
                guard field.name == names[index], field.dataType == .float2,
                      field.offset == index * 8, field.size == 8, field.count == 1 else {
                    throw ShaderLibrary.BackendError.invalidDrawingContext
                }
            }
        }

        func write(to member: ShaderResourceStructMember, data: inout Data) throws {
            try Self.validateLayout(member)
            guard vectors.count == Self.names.count else {
                throw ShaderLibrary.BackendError.invalidDrawingContext
            }
            for index in Self.names.indices {
                let bytes = withUnsafeBytes(of: vectors[index]) { Data($0) }
                let start = member.offset + member.members[index].offset
                guard start >= 0, start + bytes.count <= data.count else {
                    throw ShaderLibrary.BackendError.invalidDrawingContext
                }
                data.replaceSubrange(start..<(start + bytes.count), with: bytes)
            }
        }
    }

    struct BackendArguments {
        var pushConstants: Data
        var pushConstantLayouts: [ShaderPushConstantLayout]
        var images: [ImageTexture]
        var buffers: [Int: Data]
    }

    func backendArguments(
        for backendShader: VVD.SPIRVModule,
        boundingRect: CGRect,
        drawingContext: DrawingContext? = nil
    ) throws -> BackendArguments {
        try closure.marshalArguments(for: backendShader,
                                     boundingRect: boundingRect,
                                     drawingContext: drawingContext)
    }
}

extension RBFunction.Info {
    fileprivate struct ArgumentBuffer {
        let element: ShaderResourceStructMember
        let widensColor: Bool
    }

    // This layout describes the portable module's physical transport. It is
    // separate from the logical Function.Info parameter plan.
    fileprivate struct ArgumentLayout {
        let layouts: [ShaderPushConstantLayout]
        let descriptors: [ShaderDescriptor]
        let allMembers: [ShaderResourceStructMember]
        let members: [ShaderResourceStructMember]
        let fixedIndices: [Int]
        let bufferElements: [Int: ArgumentBuffer]
        let countMembers: [Int: ShaderResourceStructMember]
    }

    fileprivate func argumentLayout(for backendShader: VVD.SPIRVModule) throws -> ArgumentLayout {
        let entry = try ShaderLibrary.Storage.entryPoint(named: name, in: backendShader)
        let layouts = entry.pushConstantUsages.map { usage in
            var layout = backendShader.pushConstantLayouts[usage.layoutIndex]
            layout.offset = usage.offset
            layout.size = usage.size
            layout.stages = ShaderStageFlags(stage: entry.stage)
            return layout
        }
        let descriptors = entry.declaredDescriptors.map { backendShader.descriptors[$0] }
        let resources = entry.declaredResources.map { backendShader.resources[$0] }
        guard layouts.count <= 1 else {
            throw ShaderLibrary.BackendError.pushConstantBlockCount(layouts.count)
        }
        let allMembers = layouts.first?.members ?? []
        // Variable resources use the original public argument index, including
        // preceding image arguments. Their count fields are encoder metadata,
        // not additional values supplied by the caller.
        var buffers: [Int: ArgumentBuffer] = [:]
        for descriptor in descriptors where descriptor.set == 2 {
            let index = descriptor.binding
            guard params.indices.contains(index),
                  descriptor.type == .storageBuffer, descriptor.count == 1,
                  buffers[index] == nil,
                  let resource = resources.first(where: {
                      $0.set == 2 && $0.binding == index
                  }), resource.type == .buffer, resource.members.count == 1 else {
                throw ShaderLibrary.BackendError.invalidArgumentBuffer(index)
            }
            let argument = params[index]
            let element = resource.members[0]
            guard argument.isPointer,
                  element.offset == 0, element.count == 0, element.members.isEmpty else {
                throw ShaderLibrary.BackendError.invalidArgumentBuffer(index)
            }
            let widensColor = element.dataType == .float4 && resource.name.hasPrefix("_color_")
            buffers[index] = ArgumentBuffer(element: element, widensColor: widensColor)
        }
        var countMembers: [Int: ShaderResourceStructMember] = [:]
        for member in allMembers where member.name.hasPrefix("_argument") && member.name.hasSuffix("Count") {
            let number = member.name.dropFirst(9).dropLast(5)
            guard let index = Int(number), member.name == "_argument\(index)Count",
                  buffers[index] != nil, member.dataType == .uint, member.count == 1,
                  countMembers[index] == nil else {
                throw ShaderLibrary.BackendError.invalidArgumentBuffer(Int(number) ?? -1)
            }
            countMembers[index] = member
        }
        let countNames = Set(countMembers.values.map(\.name))
        let members = allMembers.filter {
            $0.name != "_drawingContext" && !countNames.contains($0.name)
        }
        let fixedIndices = params.indices.filter { params[$0].type != .texture && buffers[$0] == nil }
        guard members.count == fixedIndices.count else {
            throw ShaderLibrary.BackendError.argumentCountMismatch(
                expected: members.count,
                actual: fixedIndices.count
            )
        }

        return ArgumentLayout(layouts: layouts, descriptors: descriptors, allMembers: allMembers, members: members,
                              fixedIndices: fixedIndices, bufferElements: buffers, countMembers: countMembers)
    }

    func validateArguments(for backendShader: VVD.SPIRVModule) throws {
        let layout = try argumentLayout(for: backendShader)
        let imageBindings = layout.descriptors.filter {
            $0.set == 0 && ($0.type == .texture || $0.type == .textureSampler)
        }.flatMap { descriptor in
            (0..<descriptor.count).map { descriptor.binding + $0 }
        }
        // Binding zero is the backend's implicit filter source. User images
        // retain the same indices used by the drawing texture transport.
        let imageIndices = usage == .shapeStyle ? imageBindings : imageBindings.filter { $0 > 0 }.map { $0 - 1 }
        let expectedImages = (imageIndices.max() ?? -1) + 1
        let imageCount = params.filter { $0.type == .texture }.count
        guard imageCount == expectedImages else {
            throw ShaderLibrary.BackendError.argumentCountMismatch(expected: expectedImages, actual: imageCount)
        }
        for member in layout.allMembers where member.name == "_drawingContext" {
            try RBShader.DrawingContext.validateLayout(member)
        }
        for (index, member) in zip(layout.fixedIndices, layout.members) {
            let argument = params[index]
            if argument.isPointer {
                guard member.stride > 0 || member.name.hasPrefix("_data_") else {
                    throw ShaderLibrary.BackendError.argumentTypeMismatch(index: index,
                        expected: "pointer/count parameter", actual: String(describing: member.dataType))
                }
                // Buffer pointers share the compile interface. Element bytes
                // and conversion belong to invocation preparation.
                continue
            }
            let expected: RBFunction.Param.`Type`? = switch member.dataType {
            case .float: .float
            case .float2: .float2
            case .float3: .float3
            case .float4: member.name.hasPrefix("_color_") ? .half4 : .float4
            case .half4: .half4
            default: nil
            }
            guard argument.type == expected, member.count == 1, member.stride == 0 else {
                throw ShaderLibrary.BackendError.argumentTypeMismatch(index: index,
                    expected: expected.map { String(describing: $0) } ?? String(describing: member.dataType),
                    actual: String(describing: argument.type))
            }
        }
    }

}

extension RBCustomShader.Closure {
    // Logical receiving bytes are independent of a compiled backend interface.
    // The portable transport projects these bytes into its push constants and
    // storage buffers; it must not reinterpret the caller's argument plan.
    struct ArgumentStorage {
        let values: Data
        let pointers: Data
        let pointerRanges: [Int: Range<Int>]
    }

    func marshalArguments(info: RBFunction.Info, boundingRect: CGRect) throws -> ArgumentStorage {
        try info.prepareArguments(arguments)
        var values = Data(count: Int(info.byteCount))
        var pointers = Data()
        var ranges: [Int: Range<Int>] = [:]
        for (index, pair) in zip(info.params, arguments).enumerated() {
            let (param, argument) = pair
            if param.type == .texture { continue }
            let bytes: Data
            switch argument.type {
            case .color:
                bytes = Self.backendColorValues(argument).flatMap { $0.map(Float16.init) }
                    .withUnsafeBytes { Data($0) }
            case .boundsRect:
                bytes = [Float(boundingRect.minX), Float(boundingRect.minY),
                         Float(boundingRect.width), Float(boundingRect.height)].withUnsafeBytes { Data($0) }
            default:
                bytes = argument.data
            }
            let offset = Int(param.byteOffset)
            if param.isPointer {
                let start = pointers.count.alignedUp(toMultipleOf: 16)
                guard let pointer = UInt32(exactly: start), let count = UInt32(exactly: argument.count) else {
                    throw ShaderLibrary.BackendError.invalidArgumentBuffer(index)
                }
                pointers.append(Data(count: start - pointers.count))
                pointers.append(bytes)
                ranges[index] = start..<pointers.count
                try withUnsafeBytes(of: pointer) {
                    try Self.writeRaw(Data($0), offset: offset, capacity: 4, index: index, data: &values)
                }
                if param.hasCount {
                    try withUnsafeBytes(of: count) {
                        try Self.writeRaw(Data($0), offset: offset + 4, capacity: 4, index: index, data: &values)
                    }
                }
            } else {
                try Self.writeRaw(bytes, offset: offset, capacity: Int(param.type.size), index: index, data: &values)
            }
        }
        return ArgumentStorage(values: values, pointers: pointers, pointerRanges: ranges)
    }

    func prepare(_ params: RBRenderParams) -> [Result<RBTexture.Owner, any Error>] {
        dispatchPrecondition(condition: .onQueue(params.frame.device.queue))
        return arguments.compactMap(\.image).enumerated().map { index, image in
            Result {
                let graphics = GraphicsImage(contents: .texture(image), scale: 1,
                                             unrotatedPixelSize: image.pixelSize)
                let paint = RBFill.Image(image: graphics, transform: .identity,
                                         tint: SIMD4(repeating: 1), usesImageAlpha: false)
                guard let texture = paint.prepare(params, receiving: .identity, conversion: 3) else {
                    throw ShaderLibrary.BackendError.imageResolutionFailed(index)
                }
                return texture
            }
        }
    }

    func validateArguments(for backendShader: VVD.SPIRVModule, usage: Shader.UsageType) throws {
        var info = RBFunction.Info(name: function.name, usage: usage)
        try info.makeParams(arguments)
        try info.validateArguments(for: backendShader)
    }

    func marshalArguments(
        for backendShader: VVD.SPIRVModule,
        boundingRect: CGRect,
        drawingContext: RBShader.DrawingContext? = nil,
        info preparedInfo: RBFunction.Info? = nil,
        interface: RBFunction.Info? = nil,
        storage: ArgumentStorage? = nil
    ) throws -> RBShader.BackendArguments {
        let info: RBFunction.Info
        if let preparedInfo {
            info = preparedInfo
            try info.prepareArguments(arguments)
        } else {
            var initial = RBFunction.Info(name: function.name, usage: .shapeStyle)
            try initial.makeParams(arguments)
            info = initial
        }
        let layout = try (interface ?? info).argumentLayout(for: backendShader)
        let layouts = layout.layouts
        let allMembers = layout.allMembers
        let members = layout.members
        let fixedIndices = layout.fixedIndices
        let countMembers = layout.countMembers
        var buffers: [Int: Data] = [:]
        for (index, buffer) in layout.bufferElements {
            let element = buffer.element
            let argument = arguments[index]
            let supported = switch (element.dataType, element.stride) {
            case (.float, 4), (.float4, 16), (.half4, 8), (.uint, 4): true
            default: false
            }
            guard supported,
                  !buffer.widensColor || (element.dataType == .float4 && element.stride == 16),
                  argument.type == .color || argument.type == .float || argument.type == .data else {
                throw ShaderLibrary.BackendError.invalidArgumentBuffer(index)
            }
            // The source chooses conversion and bytes. A pointer declaration
            // interprets that payload without changing its logical count.
            var bytes: Data
            if let storage {
                guard let range = storage.pointerRanges[index] else {
                    throw ShaderLibrary.BackendError.invalidArgumentBuffer(index)
                }
                bytes = storage.pointers.subdata(in: range)
            } else {
                bytes = argument.type == .color ?
                    Self.backendColorValues(argument).flatMap { $0.map(Float16.init) }
                        .withUnsafeBytes { Data($0) } : argument.data
            }
            if buffer.widensColor {
                // Tagged portable modules carry Half4 values in Float4
                // storage. Decode the same receiving bytes for every source,
                // including float/data passed to a logical Half4 pointer.
                let size = bytes.count.alignedUp(toMultipleOf: 8)
                bytes.append(contentsOf: repeatElement(UInt8(0), count: size - bytes.count))
                let channels = bytes.withUnsafeBytes { raw in
                    stride(from: 0, to: raw.count, by: 2).map {
                        Float(raw.loadUnaligned(fromByteOffset: $0, as: Float16.self))
                    }
                }
                bytes = channels.withUnsafeBytes { Data($0) }
            }
            // Empty arguments still bind valid storage; the logical count stays
            // zero. Raw byte loads may read the last complete four-byte word.
            let size = max(element.stride, bytes.count.alignedUp(toMultipleOf: 4))
            bytes.append(contentsOf: repeatElement(UInt8(0), count: size - bytes.count))
            buffers[index] = bytes
        }
        let byteCount = max(
            layouts.map { $0.offset + $0.size }.max() ?? 0,
            allMembers.map { $0.offset + $0.size }.max() ?? 0
        )
        var pushConstants = Data(repeating: 0, count: byteCount)
        for member in allMembers where member.name == "_drawingContext" {
            guard let drawingContext else { throw ShaderLibrary.BackendError.invalidDrawingContext }
            try drawingContext.write(to: member, data: &pushConstants)
        }
        for (index, member) in countMembers {
            let count: UInt32
            if let storage {
                let param = info.params[index]
                guard param.hasCount else { throw ShaderLibrary.BackendError.invalidArgumentBuffer(index) }
                count = storage.values.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: Int(param.byteOffset) + 4, as: UInt32.self) }
            } else {
                guard let sourceCount = UInt32(exactly: arguments[index].count) else {
                    throw ShaderLibrary.BackendError.invalidArgumentBuffer(index)
                }
                count = sourceCount
            }
            try withUnsafeBytes(of: count) {
                try Self.writeRaw(Data($0), to: member, index: index, data: &pushConstants)
            }
        }
        // The first ordinary plan owns receiving offsets. A later explicit
        // compilation can use a different interface without replacing that
        // plan; project the receiving bytes through the compiled offsets.
        var scalarBytes = storage?.values ?? Data(repeating: 0, count: Int(info.byteCount))
        if preparedInfo != nil && storage == nil {
            for (param, argument) in zip(info.params, arguments) where !param.isPointer && param.type != .texture {
                let bytes: Data
                switch argument.type {
                case .color:
                    bytes = Self.backendColorValues(argument)[0].map(Float16.init).withUnsafeBytes { Data($0) }
                case .boundsRect:
                    bytes = [Float(boundingRect.origin.x), Float(boundingRect.origin.y),
                             Float(boundingRect.width), Float(boundingRect.height)].withUnsafeBytes { Data($0) }
                default:
                    bytes = argument.data
                }
                try Self.writeRaw(bytes, offset: Int(param.byteOffset), capacity: Int(param.type.size),
                                  index: -1, data: &scalarBytes)
            }
        }
        for (index, member) in zip(fixedIndices, members) {
            if preparedInfo != nil, (interface ?? info).params.indices.contains(index),
               !(interface ?? info).params[index].isPointer {
                let param = (interface ?? info).params[index]
                let start = Int(param.byteOffset)
                let length = min(Int(param.type.size), member.size)
                guard start >= 0, start + length <= scalarBytes.count else {
                    throw ShaderLibrary.BackendError.argumentDataTooLarge(index: index,
                        size: start + length, capacity: scalarBytes.count)
                }
                var bytes = scalarBytes.subdata(in: start..<(start + length))
                if param.type == .half4 && member.dataType == .float4 {
                    bytes = bytes.withUnsafeBytes { raw in
                        (0..<4).map { Float(raw.loadUnaligned(fromByteOffset: $0 * 2, as: Float16.self)) }
                    }.withUnsafeBytes { Data($0) }
                }
                try Self.writeRaw(bytes, to: member, index: index, data: &pushConstants)
                continue
            }
            if let storage, let range = storage.pointerRanges[index] {
                let argument = arguments[index]
                let bytes = storage.pointers.subdata(in: range)
                if argument.type == .data {
                    try Self.writeRaw(bytes, to: member, index: index, data: &pushConstants)
                } else {
                    let type: ShaderDataType = argument.type == .color ?
                        (member.dataType == .half4 ? .half4 : .float4) : .float
                    try Self.require(member, type: type, count: argument.count, isArray: true, index: index)
                    let sourceStride = argument.type == .color ? 8 : 4
                    for element in 0..<argument.count {
                        var value = bytes.subdata(in: element * sourceStride..<(element + 1) * sourceStride)
                        if argument.type == .color && member.dataType == .float4 {
                            value = value.withUnsafeBytes { raw in
                                (0..<4).map { Float(raw.loadUnaligned(fromByteOffset: $0 * 2, as: Float16.self)) }
                            }.withUnsafeBytes { Data($0) }
                        }
                        try Self.writeRaw(value, offset: member.offset + element * member.stride,
                            capacity: member.dataType.size(), index: index, data: &pushConstants)
                    }
                }
                continue
            }
            try Self.write(
                argument: arguments[index],
                to: member,
                index: index,
                boundingRect: boundingRect,
                data: &pushConstants
            )
        }
        return RBShader.BackendArguments(
            pushConstants: pushConstants,
            pushConstantLayouts: layouts,
            images: arguments.compactMap(\.image),
            buffers: buffers
        )
    }

    private static func requireScalar(_ argument: RBCustomShader.Value,
                                      to member: ShaderResourceStructMember, index: Int) throws {
        let expected: RBCustomShader.ValueType? = switch member.dataType {
        case .float: .float
        case .float2: .float2
        case .float3: .float3
        case .float4: member.name.hasPrefix("_color_") ? .color : .float4
        case .half4: .color
        default: nil
        }
        let actual: RBCustomShader.ValueType = argument.type == .boundsRect ? .float4 : argument.type
        guard expected == actual, member.count == 1, member.stride == 0 else {
            throw ShaderLibrary.BackendError.argumentTypeMismatch(index: index,
                expected: expected.map { String(describing: $0) } ?? String(describing: member.dataType),
                actual: String(describing: actual))
        }
    }

    private static func backendColorValues(_ argument: RBCustomShader.Value) -> [[Float]] {
        // Resolved colors stay unassociated for interpolation. Convert to the
        // receiving non-linear RGB space before Half association.
        let values = argument.floats
        return (0..<argument.count).map { index in
            let offset = index * 4
            var color = RBFill.Color(value: RecordedColor(
                SIMD4(values[offset], values[offset + 1], values[offset + 2], values[offset + 3]),
                colorSpace: argument.colorSpace ?? .sRGB))
            color.convert(to: .sRGB, usingHalfTransfer: true)
            let components = SIMD4<Float16>(color.value.components)
            return (0..<3).map { Float(components[$0] * components.w) } + [Float(components.w)]
        }
    }

    private static func write(
        argument: RBCustomShader.Value,
        to member: ShaderResourceStructMember,
        index: Int,
        boundingRect: CGRect,
        data: inout Data
    ) throws {
        if argument.flags & 3 == 0 {
            try Self.requireScalar(argument, to: member, index: index)
        } else if member.stride == 0 && !member.name.hasPrefix("_data_") {
            throw ShaderLibrary.BackendError.argumentTypeMismatch(index: index,
                expected: "pointer/count parameter", actual: String(describing: member.dataType))
        }
        let type: ShaderDataType
        let width: Int
        switch argument.type {
        case .float:
            type = .float
            width = 1
        case .float2:
            type = .float2
            width = 2
        case .float3:
            type = .float3
            width = 3
        case .float4:
            type = .float4
            width = 4
        case .color:
            type = member.dataType == .half4 ? .half4 : .float4
            width = 4
        case .data:
            try writeRaw(argument.data, to: member, index: index, data: &data)
            return
        case .boundsRect:
            try require(member, type: .float4, index: index)
            try write([Float(boundingRect.origin.x), Float(boundingRect.origin.y),
                       Float(boundingRect.width), Float(boundingRect.height)],
                      to: member, index: index, data: &data)
            return
        case .image:
            preconditionFailure("Image arguments are descriptor resources, not push constants.")
        }
        try require(member, type: type, count: argument.count,
                    isArray: argument.flags & 3 != 0, index: index)
        if argument.type == .color {
            let colors = Self.backendColorValues(argument)
            if argument.flags & 3 != 0 {
                try writeArray(colors, to: member, index: index, data: &data)
            } else {
                try write(colors[0], to: member, index: index, data: &data)
            }
            return
        }
        if argument.flags & 3 != 0 {
            let values = argument.floats
            try writeArray((0..<argument.count).map { index in
                Array(values[(index * width)..<((index + 1) * width)])
            }, to: member, index: index, data: &data)
        } else {
            try writeRaw(argument.data, to: member, index: index, data: &data)
        }
    }

    private static func require(
        _ member: ShaderResourceStructMember,
        type: ShaderDataType,
        count: Int = 1,
        isArray: Bool = false,
        index: Int
    ) throws {
        let matchingType = switch (member.dataType, type) {
        case (.float, .float),
             (.float2, .float2),
             (.float3, .float3),
             (.half4, .half4),
             (.float4, .float4):
            true
        default:
            false
        }
        // A singleton array is still an array parameter. Equal element type
        // and count must not erase the caller's argument shape.
        guard matchingType, member.count == count, (member.stride > 0) == isArray else {
            let expected = isArray ? "\(type)[\(count)]" : "\(type)"
            let actual = member.stride > 0
                ? "\(member.dataType)[\(member.count)]"
                : "\(member.dataType)"
            throw ShaderLibrary.BackendError.argumentTypeMismatch(
                index: index,
                expected: expected,
                actual: actual
            )
        }
    }

    private static func write(
        _ values: [Float],
        to member: ShaderResourceStructMember,
        index: Int,
        data: inout Data
    ) throws {
        let bytes = member.dataType == .half4
            ? values.map { Float16($0) }.withUnsafeBytes { Data($0) }
            : values.withUnsafeBytes { Data($0) }
        try writeRaw(bytes, offset: member.offset, capacity: member.size, index: index, data: &data)
    }

    private static func writeArray(
        _ values: [[Float]],
        to member: ShaderResourceStructMember,
        index: Int,
        data: inout Data
    ) throws {
        let elementCapacity = member.dataType.size()
        let stride = member.stride > 0 ? member.stride : elementCapacity
        for (arrayIndex, value) in values.enumerated() {
            let bytes = member.dataType == .half4
                ? value.map { Float16($0) }.withUnsafeBytes { Data($0) }
                : value.withUnsafeBytes { Data($0) }
            try writeRaw(
                bytes,
                offset: member.offset + arrayIndex * stride,
                capacity: elementCapacity,
                index: index,
                data: &data
            )
        }
    }

    private static func writeRaw(
        _ bytes: Data,
        to member: ShaderResourceStructMember,
        index: Int,
        data: inout Data
    ) throws {
        try writeRaw(
            bytes,
            offset: member.offset,
            capacity: member.size,
            index: index,
            data: &data
        )
    }

    private static func writeRaw(
        _ bytes: Data,
        offset: Int,
        capacity: Int,
        index: Int,
        data: inout Data
    ) throws {
        guard bytes.count <= capacity else {
            throw ShaderLibrary.BackendError.argumentDataTooLarge(
                index: index,
                size: bytes.count,
                capacity: capacity
            )
        }
        guard offset >= 0, offset + bytes.count <= data.count else {
            throw ShaderLibrary.BackendError.argumentDataTooLarge(
                index: index,
                size: bytes.count,
                capacity: max(data.count - offset, 0)
            )
        }
        data.replaceSubrange(offset..<(offset + bytes.count), with: bytes)
    }

}
