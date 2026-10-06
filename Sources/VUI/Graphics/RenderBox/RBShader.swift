//
//  File: RBShader.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

final class RBShader: Equatable {
    enum AccumulatorCoverageState: UInt32 {
        case stroke = 0
        case nonZero = 1
        case evenOdd = 17
    }

    let library: RBShaderLibrary
    let options: Shader.Options
    var type: Shader.UsageType?
    private(set) var closure: RBCustomShader.Closure

    var function: ShaderFunction { ShaderFunction(library: ShaderLibrary(rbLibrary: library), name: closure.function.name) }
    var arguments: [RBCustomShader.Value] { closure.arguments }

    init(function: ShaderFunction, options: Shader.Options) {
        self.library = function.library.rbLibrary
        self.options = options
        self.closure = RBCustomShader.Closure(library: library.library, name: function.name)
    }

    private init(library: RBShaderLibrary, options: Shader.Options, closure: RBCustomShader.Closure) {
        self.library = library
        self.options = options
        self.closure = closure
    }

    func copy() -> RBShader {
        let copy = RBShader(library: library, options: options, closure: closure)
        copy.type = type
        return copy
    }

    func setArgument(_ value: RBCustomShader.Value, at index: Int) {
        precondition(index >= 0)
        if !isKnownUniquelyReferenced(&closure) { closure = closure.copy() }
        if index >= closure.arguments.count {
            closure.arguments += Array(repeating: RBCustomShader.Value(), count: index + 1 - closure.arguments.count)
        }
        closure.arguments[index] = value
    }

    static func == (lhs: RBShader, rhs: RBShader) -> Bool {
        lhs.library === rhs.library && lhs.options == rhs.options && lhs.type == rhs.type &&
            lhs.closure.function.identifier == rhs.closure.function.identifier && lhs.arguments == rhs.arguments
    }
}

extension Shader {
    func makeRBShader(in environment: EnvironmentValues?, context: GraphicsContext? = nil) -> RBShader {
        let result = RBShader(function: function, options: options)
        for (index, argument) in arguments.enumerated() {
            var value: RBCustomShader.Value
            switch argument.storage {
            case let .float(x): value = .init(type: .float, floats: [x])
            case let .float2(x, y): value = .init(type: .float2, floats: [x, y])
            case let .float3(x, y, z): value = .init(type: .float3, floats: [x, y, z])
            case let .float4(x, y, z, w): value = .init(type: .float4, floats: [x, y, z, w])
            case let .floatArray(values): value = .init(type: .float, floats: values, count: values.count, flags: 3)
            case let .color(color):
                if let environment {
                    value = Self.colorArgument(color.resolveHDR(in: environment))
                } else {
                    value = .init(type: .color, floats: [0, 0, 0, 0])
                    value.colorSpace = .linearSRGB
                }
            case let .resolvedColor(color): value = Self.colorArgument(color)
            case let .colorArray(colors):
                let values = environment.map { environment in
                    colors.flatMap { color -> [Float] in
                        let color = color.resolve(in: environment)
                        return [color.linearRed, color.linearGreen, color.linearBlue, color.opacity]
                    }
                } ?? []
                value = .init(type: .color, floats: values, count: values.count / 4, flags: 3)
                if environment != nil { value.colorSpace = .linearSRGB }
            case let .data(data):
                value = .init()
                if environment != nil {
                    value.data = data
                    value.count = data.count
                }
                value.flags = 3
            case .boundsRect:
                value = .init()
                value.type = .boundsRect
                value.count = 1
            case let .image(image):
                value = .init()
                value.type = .image
                value.count = 1
                guard let environment else { break }
                // Image resolution completes before publishing the shader. Its
                // resource is independent of the provider and drawing context.
                var drawing: GraphicsContext
                if let context {
                    drawing = context
                } else {
                    let host = _AGGraph.current.flatMap { AGGraphGetContext($0) as? ViewGraph }
                    let resources = host?.rendererHost?.sceneResources ?? SceneResources()
                    drawing = GraphicsContext(recording: RBDisplayList(viewport: .zero),
                        environment: environment, inputs: .init(sceneResources: resources,
                            viewport: .zero, contentScaleFactor: 1,
                            resourceCommandQueue: appContext?.graphicsDeviceContext?.renderQueue()))
                }
                drawing.environment = environment
                let resolved = drawing.resolve(image).resolved
                guard let resource = resolved.render(at: resolved.size, prefersMask: false, in: drawing) else { continue }
                value.image = resource
            }
            result.setArgument(value, at: index)
        }
        return result
    }

    private static func colorArgument(_ color: Color.ResolvedHDR) -> RBCustomShader.Value {
        var value = RBCustomShader.Value(type: .color,
            floats: [color.linearRed, color.linearGreen, color.linearBlue, color.opacity])
        value.colorSpace = .linearSRGB
        if let headroom = color.headroom { value.headroom = Float16(headroom) }
        return value
    }
}

extension ShaderVectorData {
    init(rbShader: RBShader?) {
        elements = rbShader?.arguments.map { value in
            let values: [Float]
            switch value.type {
            case .float, .float2, .float3, .float4, .color: values = value.floats
            default: return .zero
            }
            guard value.count == 1 else { return .array(values) }
            switch value.type {
            case .float: return .float(values[0])
            case .float2: return .float2(values[0], values[1])
            case .float3: return .float3(values[0], values[1], values[2])
            case .float4, .color: return .float4(values[0], values[1], values[2], values[3])
            default: return .zero
            }
        } ?? []
    }

    func updating(rbShader: RBShader?) -> RBShader? {
        guard let rbShader else { return nil }
        let result = rbShader.copy()
        for (index, element) in elements.enumerated() {
            precondition(index < rbShader.arguments.count, "Shader argument index out of range.")
            var argument = rbShader.arguments[index]
            let values: [Float]
            let count: Int
            switch (argument.type, element) {
            case let (.float, .float(a)):
                values = [a]
                count = 1
            case let (.float2, .float2(a, b)):
                values = [a, b]
                count = 1
            case let (.float3, .float3(a, b, c)):
                values = [a, b, c]
                count = 1
            case let (.color, .float4(a, b, c, d)):
                values = [a, b, c, d]
                count = 1
            case let (.float, .float4(a, _, _, _)):
                values = [a]
                count = 1
            case let (.float, .array(array)):
                values = array
                count = array.count
            case let (.color, .array(array)):
                count = array.count / 4
                values = Array(array.prefix(count * 4))
            default: continue
            }
            argument.data = values.withUnsafeBytes { Data($0) }
            argument.count = count
            result.setArgument(argument, at: index)
        }
        return result
    }
}
