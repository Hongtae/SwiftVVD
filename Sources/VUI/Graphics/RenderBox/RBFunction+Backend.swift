//
//  File: RBFunction+Backend.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

extension RBFunction {
    final class Backend: @unchecked Sendable {
        let shader: VVD.SPIRVModule
        let parameterInfo: RBFunction.Info
        let module: any ShaderModule
        let function: any VVD.ShaderFunction
        let entry: VVD.SPIRVModule.Function

        private let lock = NSLock()
        private var outputFunctions: [FragmentOutputKey: FragmentOutputFunction] = [:]

        private struct FragmentOutputKey: Hashable {
            var dithersColor: Bool
            var primitiveKind: UInt32?
            var paintBlend: UInt32?
            var taskMasked: Bool?
            var accumulatorCoverage: RBShader.AccumulatorCoverageState?
            var colorOutput: Int
            var effectFlags: UInt8
        }

        private struct FragmentOutputFunction {
            let shader: VVD.SPIRVModule
            let module: any ShaderModule
            let function: any VVD.ShaderFunction
        }

        init(
            shader: VVD.SPIRVModule,
            parameterInfo: RBFunction.Info,
            module: any ShaderModule,
            function: any VVD.ShaderFunction
        ) {
            self.shader = shader
            self.parameterInfo = parameterInfo
            self.module = module
            self.function = function
            self.entry = shader.functions.first {
                $0.name == function.functionName && $0.stage == function.stage
            }!
        }

        func makeRenderState(
            deviceResources: RenderDeviceResources,
            colorFormat: PixelFormat,
            depthFormat: PixelFormat,
            blendState: BlendState,
            sampleCount: Int,
            dithersColor: Bool = false,
            primitiveKind: UInt32? = nil,
            paintBlend: UInt32? = nil,
            taskMasked: Bool? = nil,
            accumulatorCoverage: RBShader.AccumulatorCoverageState? = nil,
            coverageFormat: PixelFormat = .rg16Float,
            layerFormat: PixelFormat = .invalid,
            colorOutput: Int = 0,
            effectFlags: UInt8 = 0
        ) throws -> RenderPipelineState? {
            precondition(colorOutput == 0 || (colorOutput == 2 || colorOutput == 1 && effectFlags != 0) && taskMasked != nil)
            precondition(paintBlend == nil || (primitiveKind != nil || accumulatorCoverage != nil) && taskMasked != nil &&
                         (colorOutput == 0 || colorOutput == 2))
            return deviceResources.makeCustomRenderState(
                fragmentFunction: try fragmentOutputFunction(
                    dithersColor: dithersColor, primitiveKind: primitiveKind, paintBlend: paintBlend, taskMasked: taskMasked,
                    accumulatorCoverage: accumulatorCoverage, colorOutput: colorOutput, effectFlags: effectFlags,
                    device: function.device),
                colorFormat: colorFormat,
                depthFormat: depthFormat,
                blendState: blendState,
                sampleCount: sampleCount,
                vertexPosition: usesVertexPosition,
                primitiveCoverage: primitiveKind != nil, accumulatorCoverage: accumulatorCoverage != nil,
                hasPassAttachments: taskMasked != nil, coverageFormat: coverageFormat,
                layerFormat: layerFormat, colorOutput: colorOutput,
                effect: effectFlags != 0
            )
        }

        private func fragmentOutputFunction(
            dithersColor: Bool,
            primitiveKind: UInt32?,
            paintBlend: UInt32?,
            taskMasked: Bool?,
            accumulatorCoverage: RBShader.AccumulatorCoverageState?,
            colorOutput: Int,
            effectFlags: UInt8,
            device: GraphicsDevice
        ) throws -> any VVD.ShaderFunction {
            guard colorOutput != 0 || dithersColor || primitiveKind != nil || taskMasked != nil || accumulatorCoverage != nil else { return function }
            lock.lock()
            defer { lock.unlock() }
            let key = FragmentOutputKey(dithersColor: dithersColor, primitiveKind: primitiveKind,
                paintBlend: paintBlend, taskMasked: taskMasked, accumulatorCoverage: accumulatorCoverage, colorOutput: colorOutput, effectFlags: effectFlags)
            if let cached = outputFunctions[key] { return cached.function }
            var words = shader.spirvData
            if taskMasked != nil {
                words = try ShaderFragmentOutput.opacity(words, entryPoint: function.functionName, effectFlags: effectFlags)
            }
            // Noise belongs to paint; geometric coverage consumes that paint
            // before the attachment narrows the result to its storage format.
            if dithersColor {
                words = try ShaderFragmentOutput.dithering(words, entryPoint: function.functionName)
            }
            if let primitiveKind {
                // Task and command receivers qualify arithmetic independently.
                // Their existing taskMasked keys keep both modules separate.
                words = try ShaderFragmentOutput.primitiveCoverage(words, entryPoint: function.functionName,
                    kind: primitiveKind, masked: taskMasked == true, preservesHalf: taskMasked != nil,
                    blend: paintBlend, colorAttachment: UInt32(colorOutput))
            }
            if let accumulatorCoverage {
                words = try ShaderFragmentOutput.accumulatorCoverage(words, entryPoint: function.functionName,
                    masked: taskMasked == true, evenOdd: accumulatorCoverage == .evenOdd,
                    blend: paintBlend, colorAttachment: UInt32(colorOutput))
            }
            if colorOutput != 0 {
                words = try ShaderFragmentOutput.attachment(words, entryPoint: function.functionName, location: UInt32(colorOutput))
            }
            guard let wrapped = VVD.SPIRVModule(words: words, name: shader.name), wrapped.validate() else {
                throw ShaderLibrary.BackendError.invalidSPIRV(shader.name)
            }
            guard let module = device.makeShaderModule(from: wrapped) else {
                throw ShaderLibrary.BackendError.moduleCreationFailed(shader.name)
            }
            guard let function = module.makeFunction(name: function.functionName, stage: function.stage) else {
                throw ShaderLibrary.BackendError.functionCreationFailed(self.function.functionName)
            }
            outputFunctions[key] = FragmentOutputFunction(shader: wrapped, module: module, function: function)
            return function
        }

        var usesVertexPosition: Bool {
            entry.inputAttributes.contains {
                let attribute = shader.inputAttributes[$0]
                return attribute.location == 2 && attribute.type == .float2
            }
        }

        struct RenderStateKey: Hashable {
            var colorFormat: PixelFormat
            var depthFormat: PixelFormat
            var blendState: BlendState
            var sampleCount: Int
            var dithersColor: Bool
            var primitiveKind: UInt32?
            var paintBlend: UInt32?
            var taskMasked: Bool?
            var accumulatorCoverage: RBShader.AccumulatorCoverageState?
            var coverageFormat: PixelFormat
            var layerFormat: PixelFormat
            var colorOutput: Int
            var effectFlags: UInt8
        }

        func makeBindingSets(
            sourceTexture: Texture?,
            imageTextures: [Texture?],
            argumentBuffers: [Int: (slice: RBBufferRegion, length: Int)],
            usage: Shader.UsageType,
            device: GraphicsDevice,
            sampler: SamplerState
        ) throws -> [(set: Int, bindingSet: ShaderBindingSet)] {
            let descriptorsBySet = Dictionary(grouping: entry.declaredDescriptors.map { shader.descriptors[$0] }, by: \.set)
            return try descriptorsBySet.keys.sorted().map { set in
                guard set == 0 || set == 2 else {
                    throw ShaderLibrary.BackendError.unsupportedDescriptorSet(set)
                }
                let descriptors = descriptorsBySet[set]!.sorted { $0.binding < $1.binding }
                let layout = ShaderBindingSetLayout(bindings: descriptors.map {
                    ShaderBinding(
                        binding: $0.binding,
                        type: $0.type,
                        arrayLength: $0.count
                    )
                })
                guard let bindingSet = device.makeShaderBindingSet(layout: layout) else {
                    throw ShaderLibrary.BackendError.bindingSetCreationFailed(set)
                }
                for descriptor in descriptors {
                    if set == 2 {
                        guard case .storageBuffer = descriptor.type,
                              descriptor.count == 1,
                              let buffer = argumentBuffers[descriptor.binding] else {
                            throw ShaderLibrary.BackendError.invalidArgumentBuffer(descriptor.binding)
                        }
                        bindingSet.setBuffer(buffer.slice.buffer, offset: buffer.slice.offset,
                                             length: buffer.length, binding: descriptor.binding)
                        continue
                    }
                    switch descriptor.type {
                    case .texture, .textureSampler:
                        let textures = try (0..<descriptor.count).map { arrayIndex in
                            try texture(
                                binding: descriptor.binding + arrayIndex,
                                sourceTexture: sourceTexture,
                                imageTextures: imageTextures,
                                usage: usage
                            )
                        }
                        guard !textures.contains(where: { $0 == nil }) ||
                              device.features.contains(.nullResourceBindings) else {
                            throw ShaderLibrary.BackendError.bindingSetCreationFailed(set)
                        }
                        bindingSet.setTextureArray(textures, binding: descriptor.binding)
                        if case .textureSampler = descriptor.type {
                            bindingSet.setSamplerStateArray(
                                Array(repeating: sampler, count: descriptor.count),
                                binding: descriptor.binding
                            )
                        }
                    case .sampler:
                        bindingSet.setSamplerStateArray(
                            Array(repeating: sampler, count: descriptor.count),
                            binding: descriptor.binding
                        )
                    case .uniformBuffer,
                         .storageBuffer,
                         .storageTexture,
                         .uniformTexelBuffer,
                         .storageTexelBuffer:
                        throw ShaderLibrary.BackendError.unsupportedDescriptor(
                            descriptor.set,
                            descriptor.binding,
                            String(describing: descriptor.type)
                        )
                    }
                }
                return (set, bindingSet)
            }
        }

        private func texture(
            binding: Int,
            sourceTexture: Texture?,
            imageTextures: [Texture?],
            usage: Shader.UsageType
        ) throws -> Texture? {
            let imageIndex: Int
            if usage == .shapeStyle {
                imageIndex = binding
            } else if binding == 0 {
                guard let sourceTexture else {
                    throw ShaderLibrary.BackendError.missingSourceTexture
                }
                return sourceTexture
            } else {
                imageIndex = binding - 1
            }
            guard imageTextures.indices.contains(imageIndex) else {
                throw ShaderLibrary.BackendError.missingImageTexture(binding)
            }
            return imageTextures[imageIndex]
        }
    }

}
