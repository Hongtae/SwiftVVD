//
//  File: RBFunction.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import Synchronization
import VVD

final class RBFunction {
    struct Signature: Hashable {
        let functionIdentifier: UInt32
        let type: UInt32
        let variant: UInt32
    }

    struct Param: Equatable {
        enum `Type`: UInt32 {
            case void, int, half4, layer, multiLevelLayer, texture
            case float, float2, float3, float4

            var size: UInt32 {
                switch self {
                case .void: 1
                case .int, .float: 4
                case .half4, .float2: 8
                case .float3, .float4: 16
                case .layer: 40
                case .multiLevelLayer: 48
                case .texture: 0
                }
            }
        }

        let rawValue: UInt32
        var type: `Type` { `Type`(rawValue: rawValue & 63)! }
        var isPointer: Bool { rawValue & 64 != 0 }
        var hasCount: Bool { rawValue & 128 != 0 }
        var byteOffset: UInt32 { (rawValue >> 6) & ~3 }

        init(type: `Type`, byteOffset: UInt32, isPointer: Bool = false, hasCount: Bool = false) {
            rawValue = type.rawValue | (byteOffset << 6) |
                (isPointer ? 64 : 0) | (hasCount ? 128 : 0)
        }

        static func type(of value: RBCustomShader.Value) -> `Type` {
            switch value.type {
            case .data: .void
            case .float: .float
            case .float2: .float2
            case .float3: .float3
            case .float4, .boundsRect: .float4
            case .color: .half4
            case .image: .texture
            }
        }
    }

    struct ParamVector: RandomAccessCollection {
        private final class Storage: ManagedBuffer<Int, Param> {
            static func allocate(minimumCapacity: Int) -> Storage {
                create(minimumCapacity: minimumCapacity) { _ in 0 } as! Storage
            }

            func append(_ value: Param) {
                withUnsafeMutablePointerToElements { $0.advanced(by: header).initialize(to: value) }
                header += 1
            }

            deinit {
                _ = withUnsafeMutablePointerToElements { $0.deinitialize(count: header) }
            }
        }

        private var inline: InlineArray<8, Param> = .init { _ in Param(type: .void, byteOffset: 0) }
        private var inlineCount = 0
        private var storage: Storage?

        var startIndex: Int { 0 }
        var endIndex: Int { count }
        var count: Int { storage?.header ?? inlineCount }
        var capacity: Int { storage?.capacity ?? 8 }
        var usesHeap: Bool { storage != nil }

        subscript(index: Int) -> Param {
            precondition(index >= 0 && index < count)
            if let storage {
                return storage.withUnsafeMutablePointerToElements { $0[index] }
            }
            return inline[index]
        }

        mutating func append(_ value: Param) {
            if storage == nil && inlineCount < 8 {
                inline[inlineCount] = value
                inlineCount += 1
                return
            }
            if storage == nil || !isKnownUniquelyReferenced(&storage) || count == capacity {
                let minimum = count == capacity ? Swift.max(count + 1, capacity + capacity / 2) : capacity
                let next = Storage.allocate(minimumCapacity: minimum)
                for previous in self { next.append(previous) }
                storage = next
                inlineCount = 0
            }
            storage!.append(value)
        }
    }

    struct Info {
        let name: String
        let usage: Shader.UsageType
        let variant: UInt32
        let resultType: Param.`Type`
        private(set) var params = ParamVector()
        private(set) var byteCount: UInt32 = 0
        private(set) var textures: InlineArray<3, Int32> = .init { _ in -1 }
        private(set) var layerOffset: UInt32 = 0

        var textureCount: Int {
            (0..<3).reduce(0) { $0 + (textures[$1] >= 0 ? 1 : 0) }
        }

        init(name: String, usage: Shader.UsageType, variant: UInt32 = 0) {
            self.name = name
            self.usage = usage
            self.variant = variant
            resultType = usage == .distortionEffect ? .float2 : .half4
        }

        mutating func makeParams(_ values: [RBCustomShader.Value]) throws {
            precondition(params.isEmpty && byteCount == 0)
            let hasLayer = usage == .layerEffect || usage == .distortionEffect
            if hasLayer { textures[0] = .max }
            for value in values {
                let type = Param.type(of: value)
                byteCount = (byteCount &+ 3) & ~3
                let pointer = value.flags & 1 != 0
                let count = pointer && value.flags & 2 != 0
                params.append(Param(type: type, byteOffset: byteCount, isPointer: pointer, hasCount: count))
                byteCount &+= pointer ? (count ? 8 : 4) : type.size
                if type == .texture {
                    guard let slot = (0..<3).first(where: { textures[$0] < 0 }) else {
                        throw RBShaderError.tooManyTextures(name)
                    }
                    textures[slot] = Int32(params.count - 1)
                }
            }
            if hasLayer {
                byteCount = (byteCount &+ 3) & ~3
                layerOffset = byteCount / 4
                let layer: Param.`Type` = .layer
                byteCount &+= layer.size
            }
        }

        func prepareArguments(_ values: [RBCustomShader.Value]) throws {
            guard values.count == params.count else {
                throw ShaderLibrary.BackendError.argumentCountMismatch(expected: params.count, actual: values.count)
            }
            for (index, pair) in zip(params, values).enumerated() {
                let (param, value) = pair
                guard param.type == Param.type(of: value),
                      param.isPointer == (value.flags & 1 != 0),
                      param.hasCount == (value.flags & 3 == 3) else {
                    throw ShaderLibrary.BackendError.argumentTypeMismatch(index: index,
                        expected: "\(param.type)\(param.isPointer ? " pointer" : "")",
                        actual: "\(Param.type(of: value))\(value.flags & 1 != 0 ? " pointer" : "")")
                }
            }
        }
    }

    private static let identifiers = Atomic<UInt32>(0)
    let identifier: UInt32
    let signature: Signature
    let name: String?
    let info: Info
    unowned let library: RBFunctionLibrary?
    private let lock = NSLock()
    private var normalFunction: RBFunction.Backend?
    private var positionRead: (words: [UInt32], direct: Bool)?
    var backend: RBFunction.Backend? { lock.withLock { normalFunction } }
    private(set) var explicitlyCompiled = false
    private(set) var isProtected = false
    private(set) var frameID: UInt32 = 0
    private(set) var age: UInt32 = 0
    var index: UInt32 = 0

    init(signature: Signature, name: String? = nil, info: Info, library: RBFunctionLibrary? = nil) {
        identifier = Self.identifiers.wrappingAdd(1, ordering: .relaxed).newValue
        self.signature = signature
        self.name = name
        self.info = info
        self.library = library
    }

    func protect() { isProtected = true }

    func setFrameID(_ frameID: UInt32, age: UInt32) {
        guard self.frameID != frameID else { return }
        self.frameID = frameID
        self.age = age
        index = 0
    }

    // A portable module may expose the position through an interface
    // block or a helper function. Check the full set of vector and scalar reads.
    func supportsPositionCenters(shader: VVD.SPIRVModule) -> Bool {
        lock.withLock {
            if let positionRead, positionRead.words == shader.spirvData { return positionRead.direct }
            let supported = ShaderFragmentOutput.readsPosition(shader.spirvData, entryPoint: info.name)
            positionRead = (shader.spirvData, supported)
            return supported
        }
    }

    // The producer reads the portable transport layout without creating a GPU
    // function. An explicitly published interface may have different offsets
    // from the first Info, whose logical argument signature remains unchanged.
    func argumentInterface(on device: RBDevice.Device) throws -> (shader: VVD.SPIRVModule, info: Info) {
        try lock.withLock {
            if let backend = normalFunction { return (backend.shader, backend.parameterInfo) }
            guard let library else { throw RBShaderError.unknownFunction(info.name) }
            precondition(library.device === device)
            let source = try library.source(named: info.name, usage: info.usage)
            try info.validateArguments(for: source.shader)
            return (source.shader, info)
        }
    }

    func publish(_ backend: RBFunction.Backend?) -> RBFunction.Backend? {
        let previous = lock.withLock {
            let previous = normalFunction
            normalFunction = backend
            return previous
        }
        explicitlyCompiled = true
        protect()
        return previous
    }

    func loadFunction(on device: RBDevice.Device) throws -> RBFunction.Backend {
        // Loading and replacement share the Function lock. The prepared source
        // is immutable, so Encoder consumption does not reenter the producer queue.
        try lock.withLock {
            if let backend = normalFunction { return backend }
            guard let library else { throw RBShaderError.unknownFunction(info.name) }
            precondition(library.device === device)
            do {
                let source = try library.source(named: info.name, usage: info.usage)
                try info.validateArguments(for: source.shader)
                let entry = try ShaderLibrary.Storage.entryPoint(named: info.name, in: source.shader)
                guard let module = source.module,
                      let function = module.makeFunction(name: entry.name, stage: entry.stage) else {
                    throw ShaderLibrary.BackendError.functionCreationFailed(info.name)
                }
                let backend = RBFunction.Backend(shader: source.shader, parameterInfo: info,
                                                 module: module, function: function)
                normalFunction = backend
                return backend
            } catch {
                switch error as? ShaderLibrary.BackendError {
                case .functionNotFound?:
                    device.functionLibraryError(sourceIdentifier: library.sourceIdentifier,
                                                error: RBShaderError.unknownFunction(info.name))
                case .argumentTypeMismatch?, .argumentCountMismatch?:
                    device.functionLibraryError(sourceIdentifier: library.sourceIdentifier,
                                                error: RBShaderError.compilationFailed(info.name, underlying: error))
                default:
                    break
                }
                throw error
            }
        }
    }
}

enum RBShaderError {
    private static let domain = "com.apple.RenderBox.RBShaderError"

    static func libraryLoadFailed(underlying: any Error) -> NSError {
        let underlying = underlying as NSError
        return NSError(domain: domain, code: 0,
                       userInfo: [NSLocalizedDescriptionKey: underlying.localizedDescription,
                                  NSUnderlyingErrorKey: underlying])
    }

    static func unknownFunction(_ name: String) -> NSError {
        NSError(domain: domain, code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Unknown Metal function: \(name)"])
    }

    static func compilationFailed(_ name: String, underlying: any Error) -> NSError {
        let underlying = underlying as NSError
        return NSError(domain: domain, code: 2,
                userInfo: [NSLocalizedDescriptionKey:
                    "Function stitching failed: \(name).\n\(underlying.localizedDescription)",
                           NSUnderlyingErrorKey: underlying])
    }

    static func tooManyTextures(_ name: String) -> NSError {
        NSError(domain: domain, code: 3,
                userInfo: [NSLocalizedDescriptionKey: "Too many texture arguments: \(name)"])
    }

    static func invalidArgument(_ name: String, index: Int, expected: String, actual: String) -> NSError {
        NSError(domain: domain, code: 3,
                userInfo: [NSLocalizedDescriptionKey:
                    "Invalid shader argument: \(name), #\(index): \(actual), expected \(expected)"])
    }

    static func invalidArgumentCount(_ name: String, expected: Int, actual: Int) -> NSError {
        NSError(domain: domain, code: 4,
                userInfo: [NSLocalizedDescriptionKey:
                    "Invalid number of shader arguments: \(name): \(actual), expected \(expected)"])
    }

    static func missingType() -> NSError {
        NSError(domain: domain, code: 5,
                userInfo: [NSLocalizedDescriptionKey: "Missing shader type."])
    }
}
