//
//  File: RBFunctionLibrary.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

final class RBFunctionLibrary {
    struct PreparedSource {
        let shader: VVD.SPIRVModule
        let module: (any ShaderModule)?
    }

    private enum SourceModules {
        case module(PreparedSource)
        case resources(Resources)
    }

    unowned let device: RBDevice.Device
    let sourceIdentifier: UInt32
    private let modules: SourceModules
    private(set) var functions: [RBFunction.Signature: RBFunction] = [:]
    private(set) var isProtected = false
    private(set) var frameID: UInt32 = 0
    private(set) var age: UInt32 = 0

    init(device: RBDevice.Device, source: RBCustomShader.Library,
         name: String, usage: Shader.UsageType) throws {
        self.device = device
        sourceIdentifier = source.identifier
        switch source.backend.source {
        case .data, .url:
            let shader = try source.backend.parsedShader(named: name, usage: usage)
            modules = .module(try Self.prepareSource(shader, device: device.graphicsDevice, name: name))
        case .default:
            modules = .resources(try Resources(bundle: .main, device: device.graphicsDevice))
        case let .bundle(bundle):
            modules = .resources(try Resources(bundle: bundle, device: device.graphicsDevice))
        }
    }

    func source(named name: String, usage: Shader.UsageType) throws -> PreparedSource {
        // Module catalogs are immutable after preparation. Function loading
        // reads them on Encoder while cache membership stays on the Device queue.
        switch modules {
        case let .module(source): return source
        case let .resources(resources): return try resources.source(named: name, usage: usage)
        }
    }

    func function(_ closure: RBCustomShader.Closure, usage: Shader.UsageType) throws -> RBFunction {
        dispatchPrecondition(condition: .onQueue(device.queue))
        let signature = RBFunction.Signature(functionIdentifier: closure.function.identifier,
                                             type: usage.rawValue, variant: 0)
        if let function = functions[signature] { return function }
        var info = RBFunction.Info(name: closure.function.name, usage: usage)
        try info.makeParams(closure.arguments)
        let function = RBFunction(signature: signature, info: info, library: self)
        functions[signature] = function
        return function
    }

    func setFrameID(_ frameID: UInt32, age: UInt32) {
        dispatchPrecondition(condition: .onQueue(device.queue))
        self.frameID = frameID
        self.age = age
    }

    func prune(before threshold: UInt32) {
        dispatchPrecondition(condition: .onQueue(device.queue))
        functions = functions.filter { _, function in
            function.isProtected || function.age > threshold
        }
    }

    static func prepareSource(_ shader: VVD.SPIRVModule, device: GraphicsDevice?,
                              name: String) throws -> PreparedSource {
        guard let device else { return PreparedSource(shader: shader, module: nil) }
        guard let module = device.makeShaderModule(from: shader) else {
            throw ShaderLibrary.BackendError.moduleCreationFailed(name)
        }
        return PreparedSource(shader: shader, module: module)
    }

    static func compileShader(device: RBDevice.Device, closure: RBCustomShader.Closure,
                              usage: Shader.UsageType) throws -> RBFunction {
        let signature = RBFunction.Signature(functionIdentifier: closure.function.identifier,
                                             type: usage.rawValue, variant: 0)
        let name = closure.function.name
        let snapshot: (function: RBFunction?, source: Result<PreparedSource, any Error>?) = device.queue.sync {
            guard let library = device.functionLibrary(closure.function.library, name: name, usage: usage) else {
                return (nil, nil)
            }
            library.isProtected = true
            library.functions[signature]?.protect()
            if let function = library.functions[signature], function.explicitlyCompiled {
                return (function, nil)
            }
            return (nil, Result { try library.source(named: name, usage: usage) })
        }
        if let function = snapshot.function { return function }

        // Parameter construction is independent of source loading and entry
        // lookup. It also runs for a cached unsuccessful source.
        var info = RBFunction.Info(name: name, usage: usage)
        try info.makeParams(closure.arguments)
        guard case let .success(source)? = snapshot.source else {
            throw RBShaderError.unknownFunction(name)
        }
        guard source.shader.functions.contains(where: { $0.stage == .fragment && Array($0.name.utf16) == Array(name.utf16) }) else {
            throw RBShaderError.unknownFunction(name)
        }
        let backend: RBFunction.Backend?
        do {
            try closure.validateArguments(for: source.shader, usage: usage)
            if let module = source.module {
                guard let function = module.makeFunction(name: name, stage: .fragment) else {
                    throw ShaderLibrary.BackendError.functionCreationFailed(name)
                }
                backend = RBFunction.Backend(shader: source.shader, parameterInfo: info,
                                             module: module, function: function)
            } else {
                backend = nil
            }
        } catch {
            throw RBShaderError.compilationFailed(name, underlying: error)
        }

        let (function, previous) = try device.queue.sync {
            () throws -> (RBFunction, RBFunction.Backend?) in
            guard let library = device.functionLibrary(closure.function.library, name: name, usage: usage) else {
                throw RBShaderError.unknownFunction(name)
            }
            if let function = library.functions[signature] {
                return (function, function.publish(backend))
            }
            let function = RBFunction(signature: signature, info: info)
            let previous = function.publish(backend)
            library.functions[signature] = function
            return (function, previous)
        }
        // Release the replaced backend after leaving the publication queue and
        // Function lock; an in-flight consumer may still hold its own reference.
        return withExtendedLifetime(previous) { function }
    }
}
