//
//  File: RenderDeviceResources.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import Synchronization
import VVD

class RenderDeviceResources {

    typealias ShaderFunctions = RBDefaultLibrary.ShaderFunctions

    let device: GraphicsDevice
    let renderDevice: RBDevice.Device
    private let scopedDevice: RBDevice?
    let primitiveOutputUsesFloat16: Bool
    var usesOrderedPathAccumulation: Bool {
        !device.features.isSuperset(of: [.float16Arithmetic, .float16InputOutput])
    }
    var hasSourceOverPlane: Bool { shaderFunctions[.passPlaneSourceOver] != nil }
    var hasPrimitiveEllipseLayer: Bool { shaderFunctions[.primitiveEllipseLayer] != nil }
    private let shaderFunctions: [_Shader: ShaderFunctions]

    let bindingLayout1: ShaderBindingSetLayout  // 1 texture layout
    let bindingLayout2: ShaderBindingSetLayout  // 2 textures layout
    let defaultSampler: SamplerState
    let pixelSampler: SamplerState
    let nearestSampler: SamplerState
    let defaultMaskTexture: Texture // 2x2 r8
    private let defaultMaskUpload: RBTexture.Upload?
    let gradientNoiseBuffer: GPUBuffer
    let colorTransferBuffer: GPUBuffer?
    let srgbTransportBuffer: GPUBuffer?
    let imageTransferBindings: ShaderBindingSet?
    let alphaTransferBindings: ShaderBindingSet?

    struct RenderStateDescriptor: Hashable {
        let shader: _Shader
        let colorFormat: PixelFormat
        let depthFormat: PixelFormat
        let blendState: BlendState
        let sampleCount: Int
        let hasPassAttachments: Bool
        let coverageFormat: PixelFormat
        let layerFormat: PixelFormat
        let colorOutput: Int

        init(shader: _Shader, colorFormat: PixelFormat, depthFormat: PixelFormat,
             blendState: BlendState, sampleCount: Int, hasPassAttachments: Bool = false,
             coverageFormat: PixelFormat = .rg16Float,
             layerFormat: PixelFormat = .rgba8Unorm, colorOutput: Int = 0) {
            self.shader = shader
            self.colorFormat = colorFormat
            self.depthFormat = depthFormat
            self.blendState = blendState
            self.sampleCount = sampleCount
            self.hasPassAttachments = hasPassAttachments
            self.coverageFormat = coverageFormat
            self.layerFormat = layerFormat
            self.colorOutput = colorOutput
        }
    }
    private struct TaskDepthKey: Hashable {
        let depth: RBDepthState
        let stencil: RBStencilState
    }
    private var taskDepthStates: [TaskDepthKey: DepthStencilState] = [:]
    private var depthStencilStates: [DepthStencilState?] =
        Array(repeating: nil, count: _Stencil.allCases.count)

    func renderState(frame: RBRenderFrame? = nil, shader: _Shader,
                     colorFormat: PixelFormat,
                     depthFormat: PixelFormat,
                     blendState: BlendState,
                     sampleCount: Int, hasPassAttachments: Bool = false,
                     coverageFormat: PixelFormat = .rg16Float,
                     layerFormat: PixelFormat = .rgba8Unorm, colorOutput: Int = 0) -> RenderPipelineState? {
        renderState(RenderStateDescriptor(shader: shader,
                                          colorFormat: colorFormat,
                                          depthFormat: depthFormat,
                                          blendState: blendState,
                                          sampleCount: sampleCount,
                                          hasPassAttachments: hasPassAttachments,
                                          coverageFormat: coverageFormat,
                                          layerFormat: layerFormat,
                                          colorOutput: colorOutput), frame: frame)
    }

    func renderState(_ rs: RenderStateDescriptor, frame: RBRenderFrame? = nil) -> RenderPipelineState? {

        assert(rs.sampleCount.isPowerOfTwo,
               "sampleCount must be a power of two and greater than zero.")

        precondition(frame == nil || frame!.device === renderDevice)
        return renderDevice.withEncoderContext {
            renderDevice.renderPipelineState(key: .builtin(rs), frameID: frame?.frameID ?? 0,
                age: frame?.age ?? 0, make: { makeRenderState(rs) })
        }
    }

    private func makeRenderState(_ rs: RenderStateDescriptor) -> RenderPipelineState? {
        guard let shader = shaderFunctions[rs.shader] else { return nil }

        var pipelineDescriptor = RenderPipelineDescriptor()
        let positionedDepth = rs.hasPassAttachments && rs.depthFormat.isDepthFormat &&
            !rs.shader.isPathTask && !rs.shader.isPathPaint && !rs.shader.isStrokeTask && !rs.shader.isGlyphTask && !rs.shader.isPathCoverageTask && rs.shader != .primitiveGradientTask && rs.shader != .primitiveBlendGradientTask
        pipelineDescriptor.vertexFunction = positionedDepth
            ? shaderFunctions[.projectiveImage]?.vertexFunction : shader.vertexFunction
        precondition(rs.colorOutput == 0 || rs.colorOutput == 2 && rs.shader.supportsLayerOutput)
        let isSingleSampleSourceOver = rs.sampleCount == 1 && rs.blendState == .premultipliedAlphaBlend
        let normalizedSourceOver: VVD.ShaderFunction?
        if rs.colorOutput == 2 {
            normalizedSourceOver = isSingleSampleSourceOver && rs.layerFormat == .rgba8Unorm
                ? shader.layerNormalizedSourceOverFragmentFunction : nil
        } else {
            normalizedSourceOver = isSingleSampleSourceOver && rs.colorFormat == .rgba8Unorm
                ? shader.normalizedSourceOverFragmentFunction : nil
        }
        if let normalizedSourceOver {
            pipelineDescriptor.fragmentFunction = normalizedSourceOver
        } else if rs.colorOutput == 2 {
            let clearStore = isSingleSampleSourceOver && rs.layerFormat == .rgba8Unorm
                ? shader.layerClearStoreFragmentFunction : nil
            let unorm8Store = rs.sampleCount == 1 && rs.layerFormat == .rgba8Unorm &&
                rs.blendState == .opaque ? shader.layerUnorm8FragmentFunction : nil
            guard let fragment = unorm8Store ?? clearStore ?? shader.layerFragmentFunction else {
                return nil
            }
            pipelineDescriptor.fragmentFunction = fragment
        } else if let fragment = shader.unorm8FragmentFunction,
                  rs.sampleCount == 1, rs.blendState == .opaque,
                  rs.colorFormat == .rgba8Unorm || rs.colorFormat == .bgra8Unorm {
            pipelineDescriptor.fragmentFunction = fragment
        } else if let fragment = shader.clearStoreFragmentFunction,
                  isSingleSampleSourceOver,
                  (rs.shader == .layerPlane ? rs.layerFormat : rs.colorFormat) == .rgba8Unorm {
            pipelineDescriptor.fragmentFunction = fragment
        } else {
            pipelineDescriptor.fragmentFunction = shader.fragmentFunction
        }
        pipelineDescriptor.colorAttachments = [
            .init(index: 0, pixelFormat: rs.colorFormat, blendState: rs.blendState)
        ]
        if rs.shader == .pathExterior && usesOrderedPathAccumulation {
            var overwrite = BlendState.opaque
            overwrite.writeMask = .green
            pipelineDescriptor.colorAttachments[0].blendState = overwrite
        }
        if rs.shader == .passPlane || rs.shader == .layerPlane || rs.shader == .layerThreshold
            || (rs.shader == .layerSpill || rs.shader == .layerSpillMasked) || rs.hasPassAttachments
        {
            var disabled = BlendState.opaque
            disabled.writeMask = []
            var coverage = rs.blendState
            coverage.writeMask = .red
            pipelineDescriptor.colorAttachments = [
                .init(
                    index: 0, pixelFormat: rs.colorFormat,
                    blendState: (rs.shader == .layerSpill || rs.shader == .layerSpillMasked) ? rs.blendState
                        : rs.colorOutput == 2 || rs.shader == .layerPlane || rs.shader == .layerThreshold || rs.shader.isPrimitiveCoverage ? disabled : rs.blendState),
                .init(
                    index: 1, pixelFormat: rs.coverageFormat,
                    blendState: rs.shader.isPrimitiveCoverage ? coverage : disabled),
                .init(
                    index: 2, pixelFormat: rs.layerFormat,
                    blendState: rs.colorOutput == 2 || rs.shader == .layerPlane ? rs.blendState
                        : rs.shader == .layerThreshold || (rs.shader == .layerSpill || rs.shader == .layerSpillMasked) ? .opaque : disabled)
            ]
        }
        if rs.shader.isPathTask {
            var disabled = BlendState.opaque
            disabled.writeMask = []
            pipelineDescriptor.colorAttachments[0].blendState = disabled
            var accumulate = BlendState(sourceBlendFactor: .one, destinationBlendFactor: .one,
                                        blendOperation: .add, writeMask: .green)
            if usesOrderedPathAccumulation {
                accumulate = .opaque
                accumulate.writeMask = .green
            }
            pipelineDescriptor.colorAttachments[1].blendState = rs.shader == .pathEdgesTask ? disabled : accumulate
        }
        if rs.shader.isPathPaint || rs.shader == .glyphColorPlaneTask {
            var reset = BlendState.opaque
            reset.writeMask = .green
            pipelineDescriptor.colorAttachments[1].blendState = reset
        }
        if rs.shader.isGlyphCoverageTask || rs.shader.isPathCoverageTask {
            var disabled = BlendState.opaque
            disabled.writeMask = []
            pipelineDescriptor.colorAttachments[0].blendState = disabled
            pipelineDescriptor.colorAttachments[2].blendState = disabled
            pipelineDescriptor.colorAttachments[1].blendState = rs.shader == .glyphMaskTask
                ? BlendState(sourceBlendFactor: .one, destinationBlendFactor: .one,
                             blendOperation: .max, writeMask: .green)
                : BlendState(sourceBlendFactor: .one, destinationBlendFactor: .zero,
                             blendOperation: .add, writeMask: [.red, .green])
        }
        if rs.shader.isStrokeTask {
            var disabled = BlendState.opaque
            disabled.writeMask = []
            pipelineDescriptor.colorAttachments[0].blendState = disabled
            pipelineDescriptor.colorAttachments[1].blendState = BlendState(
                sourceBlendFactor: .one, destinationBlendFactor: .one,
                blendOperation: .max, writeMask: .green)
        }
        pipelineDescriptor.depthStencilAttachmentPixelFormat = rs.depthFormat
        if rs.shader == .stencil {
            pipelineDescriptor.vertexDescriptor.attributes = [
                .init(format: .float2, offset: 0, bufferIndex: 0, location: 0 ),
            ]
            pipelineDescriptor.vertexDescriptor.layouts = [
                .init(stepRate: .vertex, stride: MemoryLayout<Float2>.stride)
            ]
        } else if rs.shader == .pathExterior || rs.shader == .pathResolve || rs.shader.isPathTask || rs.shader.isPathPaint || rs.shader.isStrokeTask || rs.shader.isGlyphTask || rs.shader.isPathCoverageTask || rs.shader == .primitiveGradientTask || rs.shader == .primitiveBlendGradientTask {
            pipelineDescriptor.vertexDescriptor.attributes = []
            pipelineDescriptor.vertexDescriptor.layouts = []
        } else if rs.shader == .strokeLines || rs.shader == .strokeJoins ||
            rs.shader == .strokeLinesSmooth || rs.shader == .strokeJoinsSmooth {
            let attributeCount = rs.shader == .strokeLines || rs.shader == .strokeLinesSmooth ? 4 : 3
            pipelineDescriptor.vertexDescriptor.attributes = (0..<attributeCount).map { index in
                .init(format: .float4, offset: index * MemoryLayout<SIMD4<Float>>.stride,
                      bufferIndex: 0, location: index)
            }
            pipelineDescriptor.vertexDescriptor.layouts = [
                .init(stepRate: .instance, stride: MemoryLayout<StrokeInstance>.stride)
            ]
        } else if rs.shader.isPrimitiveGradient || rs.shader == .tiledImagePrimitive || rs.shader == .tiledImageCapsule {
            pipelineDescriptor.vertexDescriptor.attributes = (0..<3).map { index in
                .init(format: .float2, offset: index * MemoryLayout<SIMD2<Float>>.stride,
                      bufferIndex: 0, location: index)
            }
            pipelineDescriptor.vertexDescriptor.layouts = [
                .init(stepRate: .vertex, stride: MemoryLayout<_PrimitiveGradientVertex>.stride)
            ]
        } else if rs.shader == .projectiveImage || positionedDepth {
            pipelineDescriptor.vertexDescriptor.attributes = [
                .init(format: .float4, offset: 0, bufferIndex: 0, location: 0),
                .init(
                    format: .float2,
                    offset: MemoryLayout<_ProjectiveVertex>.offset(of: \.texcoord)!,
                    bufferIndex: 0,
                    location: 1
                ),
                .init(
                    format: .float4,
                    offset: MemoryLayout<_ProjectiveVertex>.offset(of: \.color)!,
                    bufferIndex: 0,
                    location: 2
                ),
            ]
            pipelineDescriptor.vertexDescriptor.layouts = [
                .init(
                    stepRate: .vertex,
                    stride: MemoryLayout<_ProjectiveVertex>.stride
                )
            ]
        } else {
            pipelineDescriptor.vertexDescriptor.attributes = [
                .init(format: .float2, offset: 0, bufferIndex: 0, location: 0 ),
                .init(format: .float2, offset: MemoryLayout<_Vertex>.offset(of: \.texcoord)!, bufferIndex: 0, location: 1 ),
                .init(format: .float4, offset: MemoryLayout<_Vertex>.offset(of: \.color)!, bufferIndex: 0, location: 2 ),
            ]
            pipelineDescriptor.vertexDescriptor.layouts = [
                .init(stepRate: .vertex, stride: MemoryLayout<_Vertex>.stride)
            ]
        }
        pipelineDescriptor.primitiveTopology =
                rs.shader == .primitiveColor ||
                rs.shader == .primitiveEllipseLayer ||
                rs.shader == .primitiveColorHard ||
                rs.shader == .primitiveColorHardAxis ||
                rs.shader == .primitiveColorStroke ||
                rs.shader == .primitiveColorInverse ||
                rs.shader == .primitiveInverseRect ||
                rs.shader == .primitiveMaskedColor ||
                rs.shader == .primitiveBlendColor ||
                rs.shader == .primitiveMaskedBlendColor ||
                rs.shader == .planeScalarColor ||
                rs.shader == .primitiveScalarColor ||
                rs.shader == .primitiveScalarColorHard ||
                rs.shader == .primitiveMaskedScalarColor ||
                rs.shader.isPrimitiveCoverage ||
                rs.shader.isPrimitiveGradient ||
                rs.shader == .imageClipInverse ||
                rs.shader == .imagePrimitive ||
                rs.shader == .imagePrimitiveBlend ||
                rs.shader == .imagePrimitiveQuadratic ||
                rs.shader == .imagePrimitiveBlendQuadratic ||
                rs.shader == .taskImage ||
                rs.shader == .taskBlendImage ||
                rs.shader == .layerImage || rs.shader == .layerImageMasked || rs.shader == .layerImageFiltered ||
                rs.shader == .layerImageFilteredMasked ||
                rs.shader == .taskBlur || rs.shader == .taskBlurResample ||
                rs.shader == .imageLevel || rs.shader == .textureCopy ||
                rs.shader == .taskColorMatrix || rs.shader == .taskResolveAlpha || rs.shader == .taskThreshold || rs.shader == .taskThresholdNeighbors || rs.shader == .textureThreshold || rs.shader == .textureThresholdMasked ||
                rs.shader == .imageCoverageMask ||
                rs.shader == .tiledImagePrimitive ||
                rs.shader == .tiledImageCapsule ||
                rs.shader == .passPlane || rs.shader == .passPlaneSourceOver ||
                rs.shader == .layerPlane ||
                rs.shader == .layerThreshold ||
                (rs.shader == .layerSpill || rs.shader == .layerSpillMasked) ||
                rs.shader == .strokeLines ||
                rs.shader == .strokeJoins ||
                rs.shader == .strokeLinesSmooth ||
                rs.shader == .strokeJoinsSmooth ||
                rs.shader == .pathExterior ? .triangleStrip : .triangle
        if rs.shader == .pathEdgesTask || rs.shader == .pathExteriorTask || rs.shader.isPathPaint || rs.shader.isStrokeTask || rs.shader.isGlyphTask || rs.shader.isPathCoverageTask || rs.shader == .primitiveGradientTask || rs.shader == .primitiveBlendGradientTask {
            pipelineDescriptor.primitiveTopology = .triangleStrip
        }
        pipelineDescriptor.triangleFillMode = .fill
        pipelineDescriptor.rasterSampleCount = rs.sampleCount

        if normalizedSourceOver != nil {
            // The fragment reads its own color attachment before the store.
            // The accumulator still uses its separate reset blend state.
            pipelineDescriptor.colorAttachments[rs.colorOutput].blendState = .opaque
        }
        if rs.coverageFormat == .invalid {
            pipelineDescriptor.colorAttachments.removeAll { $0.index == 1 }
        }
        if rs.layerFormat == .invalid {
            // An absent target has no pipeline format. Unused outputs drop.
            pipelineDescriptor.colorAttachments.removeAll { $0.index == 2 }
        }
        var reflection = PipelineReflection()
        if let state = device.makeRenderPipelineState(descriptor: pipelineDescriptor,
                                                      reflection: &reflection) {
            Log.debug("RenderPipelineState (_Shader.\(rs.shader)) Reflection: \(reflection)")
            return state
        }
        return nil
    }

    func makeCustomRenderState(
        fragmentFunction: any VVD.ShaderFunction,
        colorFormat: PixelFormat,
        depthFormat: PixelFormat,
        blendState: BlendState,
        sampleCount: Int,
        vertexPosition: Bool = false,
        primitiveCoverage: Bool = false,
        accumulatorCoverage: Bool = false,
        hasPassAttachments: Bool = false,
        coverageFormat: PixelFormat = .rg16Float,
        layerFormat: PixelFormat = .invalid,
        colorOutput: Int = 0,
        effect: Bool = false
    ) -> RenderPipelineState? {
        precondition(colorOutput == 0 || (colorOutput == 1 || colorOutput == 2) && hasPassAttachments)
        let positionedDepth = hasPassAttachments && depthFormat.isDepthFormat
        let vertexShader: _Shader = positionedDepth ? .taskCustom : primitiveCoverage ? .customLine
            : vertexPosition ? .customPosition : .vertexColor
        guard sampleCount.isPowerOfTwo,
              let vertexFunction = shaderFunctions[vertexShader]?.vertexFunction else {
            return nil
        }

        var descriptor = RenderPipelineDescriptor()
        descriptor.vertexFunction = vertexFunction
        descriptor.fragmentFunction = fragmentFunction
        var disabled = BlendState.opaque
        disabled.writeMask = []
        descriptor.colorAttachments = [
            .init(index: 0, pixelFormat: colorFormat, blendState: colorOutput == 0 ? blendState : disabled)
        ]
        if hasPassAttachments {
            var coverageBlend = blendState
            coverageBlend.writeMask = .red
            var accumulator = BlendState.opaque
            accumulator.writeMask = .green
            descriptor.colorAttachments += [
                .init(index: 1, pixelFormat: coverageFormat, blendState: colorOutput == 1 ? coverageBlend : accumulatorCoverage ? accumulator : disabled),
                .init(index: 2, pixelFormat: layerFormat, blendState: colorOutput == 2 ? blendState : disabled)
            ]
        }
        descriptor.depthStencilAttachmentPixelFormat = depthFormat
        descriptor.vertexDescriptor.attributes = [
            .init(format: positionedDepth ? .float4 : .float2, offset: 0, bufferIndex: 0, location: 0),
            .init(
                format: .float2,
                offset: (positionedDepth ? MemoryLayout<_ProjectiveVertex>.offset(of: \.texcoord)! : MemoryLayout<_Vertex>.offset(of: \.texcoord)!),
                bufferIndex: 0,
                location: 1
            ),
            .init(
                format: .float4,
                offset: (positionedDepth ? MemoryLayout<_ProjectiveVertex>.offset(of: \.color)! : MemoryLayout<_Vertex>.offset(of: \.color)!),
                bufferIndex: 0,
                location: 2
            ),
        ]
        descriptor.vertexDescriptor.layouts = [
            .init(stepRate: .vertex, stride: positionedDepth ? MemoryLayout<_ProjectiveVertex>.stride : MemoryLayout<_Vertex>.stride)
        ]
        descriptor.primitiveTopology = primitiveCoverage || accumulatorCoverage || effect ? .triangleStrip : .triangle
        descriptor.triangleFillMode = .fill
        descriptor.rasterSampleCount = sampleCount

        if coverageFormat == .invalid {
            descriptor.colorAttachments.removeAll { $0.index == 1 }
        }
        if layerFormat == .invalid {
            descriptor.colorAttachments.removeAll { $0.index == 2 }
        }
        var reflection = PipelineReflection()
        let state = device.makeRenderPipelineState(
            descriptor: descriptor,
            reflection: &reflection
        )
        if state != nil {
            Log.debug("Custom shader pipeline reflection: \(reflection)")
        }
        return state
    }

    func depthStencilState(depth: RBDepthState, stencil: RBStencilState = .none) -> DepthStencilState? {
        Self.lock.withLock { _ in
            let key = TaskDepthKey(depth: depth, stencil: stencil)
            if let state = taskDepthStates[key] { return state }
            var descriptor = DepthStencilDescriptor(
                depthCompareFunction: depth == .none ? .always : .greaterEqual,
                isDepthWriteEnabled: depth == .write)
            switch stencil {
            case .none: break
            case .pathMark:
                descriptor.frontFaceStencil = StencilDescriptor(depthStencilPassOperation: .replace)
            case .pathClear:
                descriptor.frontFaceStencil = StencilDescriptor(depthStencilPassOperation: .zero)
            case .pathTest:
                descriptor.frontFaceStencil = StencilDescriptor(stencilCompareFunction: .equal,
                    depthStencilPassOperation: .replace, readMask: 1, writeMask: 2)
            case .pathReset:
                descriptor.frontFaceStencil = StencilDescriptor(stencilCompareFunction: .notEqual,
                    depthStencilPassOperation: .zero)
            }
            descriptor.backFaceStencil = descriptor.frontFaceStencil
            guard let state = device.makeDepthStencilState(descriptor: descriptor) else { return nil }
            taskDepthStates[key] = state
            return state
        }
    }

    func depthStencilState(_ ds: _Stencil) -> DepthStencilState? {
        return Self.lock.withLock { _ in
            let index = ds.rawValue
            if let state = depthStencilStates[index] { return state }

            var descriptor = DepthStencilDescriptor()
            descriptor.depthCompareFunction = .always
            descriptor.isDepthWriteEnabled = false

            switch ds {
            case .makeFill:
                descriptor.frontFaceStencil.depthStencilPassOperation = .incrementWrap
                descriptor.backFaceStencil.depthStencilPassOperation = .decrementWrap
            case .makeStroke:
                descriptor.frontFaceStencil.depthStencilPassOperation = .incrementClamp
                descriptor.backFaceStencil.depthStencilPassOperation = .incrementClamp
            case .testNonZero:
                // filled using the non-zero rule. (reference stencil value: 0)
                descriptor.frontFaceStencil.stencilCompareFunction = .notEqual
                descriptor.backFaceStencil.stencilCompareFunction = .notEqual
            case .testEven:
                // even-odd winding rule. (reference stencil value: 0)
                descriptor.frontFaceStencil.stencilCompareFunction = .notEqual
                descriptor.backFaceStencil.stencilCompareFunction = .notEqual
                descriptor.frontFaceStencil.readMask = 1
                descriptor.backFaceStencil.readMask = 1
            case .testZero:
                // inverse of non-zero rule
                descriptor.frontFaceStencil.stencilCompareFunction = .equal
                descriptor.backFaceStencil.stencilCompareFunction = .equal
            case .testOdd:
                // inverse of even-odd rule
                descriptor.frontFaceStencil.stencilCompareFunction = .equal
                descriptor.backFaceStencil.stencilCompareFunction = .equal
                descriptor.frontFaceStencil.readMask = 1
                descriptor.backFaceStencil.readMask = 1
            case .ignore:
                break
            }

            if let depthStencilState = device.makeDepthStencilState(descriptor: descriptor) {
                depthStencilStates[index] = depthStencilState
                return depthStencilState
            }
            return nil
        }
    }

    func makeBindingSet1() -> ShaderBindingSet? {
        let bindings = device.makeShaderBindingSet(layout: bindingLayout1)
        // Draw commands replace textures but keep the fixed shaders' sampler.
        bindings?.setSamplerState(defaultSampler, binding: 0)
        return bindings
    }

    func makeBindingSet2() -> ShaderBindingSet? {
        let bindings = device.makeShaderBindingSet(layout: bindingLayout2)
        bindings?.setSamplerState(defaultSampler, binding: 0)
        bindings?.setSamplerState(defaultSampler, binding: 1)
        return bindings
    }

    func makeColorMatrixBindings() -> ShaderBindingSet? {
        let bindings = device.makeShaderBindingSet(layout: ShaderBindingSetLayout(bindings: [
            ShaderBinding(binding: 0, type: .textureSampler, arrayLength: 1),
            ShaderBinding(binding: 1, type: .uniformBuffer, arrayLength: 1)
        ]))
        bindings?.setSamplerState(defaultSampler, binding: 0)
        return bindings
    }

    init(device: GraphicsDevice,
         renderDevice: RBDevice.Device? = nil,
         scopedDevice: RBDevice? = nil,
         shaderFunctions: [_Shader: ShaderFunctions],
         bindingLayout1: ShaderBindingSetLayout,
         bindingLayout2: ShaderBindingSetLayout,
         defaultSampler: SamplerState,
         pixelSampler: SamplerState,
         nearestSampler: SamplerState,
         defaultMaskTexture: Texture,
         defaultMaskUpload: RBTexture.Upload? = nil,
         gradientNoiseBuffer: GPUBuffer,
         colorTransferBuffer: GPUBuffer? = nil,
         srgbTransportBuffer: GPUBuffer? = nil,
         primitiveOutputUsesFloat16: Bool = false) {
        self.device = device
        // Standalone destinations keep a scoped owner. Application rendering
        // supplies its shared logical owner at the drawing entry instead.
        let scopedDevice = scopedDevice ?? (renderDevice == nil ? RBDevice(device: device) : nil)
        self.scopedDevice = scopedDevice
        self.renderDevice = renderDevice ?? scopedDevice!.rbDevice
        self.primitiveOutputUsesFloat16 = primitiveOutputUsesFloat16
        self.shaderFunctions = shaderFunctions
        self.bindingLayout1 = bindingLayout1
        self.bindingLayout2 = bindingLayout2
        self.defaultSampler = defaultSampler
        self.pixelSampler = pixelSampler
        self.nearestSampler = nearestSampler
        self.defaultMaskTexture = defaultMaskTexture
        self.defaultMaskUpload = defaultMaskUpload
        self.gradientNoiseBuffer = gradientNoiseBuffer
        self.colorTransferBuffer = colorTransferBuffer
        self.srgbTransportBuffer = srgbTransportBuffer
        if let colorTransferBuffer,
           let bindings = device.makeShaderBindingSet(layout: .init(bindings: [
               .init(binding: 0, type: .storageBuffer, arrayLength: 1)])) {
            bindings.setBuffer(colorTransferBuffer, offset: 0,
                               length: colorTransferBuffer.length, binding: 0)
            self.imageTransferBindings = bindings
        } else {
            self.imageTransferBindings = nil
        }
        if let colorTransferBuffer, let srgbTransportBuffer,
           let bindings = device.makeShaderBindingSet(layout: .init(bindings: [
               .init(binding: 0, type: .storageBuffer, arrayLength: 1),
               .init(binding: 1, type: .storageBuffer, arrayLength: 1)])) {
            bindings.setBuffer(colorTransferBuffer, offset: 0, length: colorTransferBuffer.length, binding: 0)
            bindings.setBuffer(srgbTransportBuffer, offset: 0, length: srgbTransportBuffer.length, binding: 1)
            self.alphaTransferBindings = bindings
        } else {
            self.alphaTransferBindings = nil
        }
    }

    func prepareDefaultMask(on commands: CommandBuffer) -> Bool {
        defaultMaskUpload?.prepare(defaultMaskTexture, on: commands, beforeNextPass: true) ?? true
    }

    struct LoadError: Error {
        let message: String
    }

    private static let lock = Mutex(())
    nonisolated(unsafe) private static var sharedInstances: [WeakObject<RenderDeviceResources>] = []
    nonisolated(unsafe) private static var scopedDevices: [WeakObject<RBDevice>] = []

    static func sharedInstance(commandQueue: CommandQueue,
                               renderDevice: RBDevice.Device? = nil,
                               requiredForWindow: Bool = false) -> RenderDeviceResources? {
        let device = commandQueue.device
        if let renderDevice {
            guard let selectedGPU = renderDevice.graphicsDevice,
                  selectedGPU as AnyObject === device as AnyObject else { return nil }
        }

        func cachedInstance() -> RenderDeviceResources? {
            sharedInstances.removeAll { $0.value == nil || $0.value?.defaultMaskUpload?.failed == true }
            // Physical GPU identity does not select another logical Device's library.
            return sharedInstances.compactMap(\.value).first { instance in
                (instance.device as AnyObject) === (device as AnyObject) &&
                    (renderDevice.map { instance.renderDevice === $0 } ?? (instance.scopedDevice != nil))
            }
        }

        var scopedDevice: RBDevice?
        let cached = lock.withLock { _ -> RenderDeviceResources? in
            if let instance = cachedInstance() { return instance }
            if renderDevice == nil {
                // Publish the owner before its asynchronous preload finishes. Concurrent
                // callers join its queue without extending the offscreen device's lifetime.
                scopedDevices.removeAll { $0.value == nil }
                scopedDevice = scopedDevices.lazy.compactMap(\.value).first {
                    ($0.rbDevice.graphicsDevice as AnyObject?) === (device as AnyObject)
                }
                if scopedDevice == nil {
                    let owner = RBDevice(device: device)
                    scopedDevices.append(WeakObject(owner))
                    scopedDevice = owner
                }
            }
            return nil
        }
        if let cached { return cached }

        // The device queue can itself enter sharedInstance while we wait for its library.
        let logicalDevice = renderDevice ?? scopedDevice!.rbDevice
        let preparation = logicalDevice.withQueueContext {
            Result { try logicalDevice.acquireDrawingLibrary(on: device) }
        }

        return lock.withLock { _ in
            if let instance = cachedInstance() { return instance }
            do {
                let library = try preparation.get()
                let shaderFunctions = library.shaderFunctions
                let primitiveOutputUsesFloat16 = library.primitiveOutputUsesFloat16

                guard let noiseURL = Bundle.module.url(
                    forResource: "gradient_noise", withExtension: "bin",
                    subdirectory: "Data")
                else {
                    throw LoadError(message: "Missing Data/gradient_noise.bin")
                }
                let noiseData = try Data(contentsOf: noiseURL)
                // Row-major 32 x 32 samples. Each little-endian UInt32 stores
                // B, G, R, then an unused byte, preserving the shader's packing.
                let noiseSampleCount = 32 * 32
                let noiseStride = MemoryLayout<UInt32>.stride
                let noiseLength = noiseSampleCount * noiseStride
                guard noiseData.count == noiseLength else {
                    throw LoadError(message:
                        "Invalid gradient_noise.bin size: \(noiseData.count), " +
                        "expected \(noiseLength) bytes")
                }
                guard let gradientNoiseBuffer = device.makeBuffer(
                    length: noiseLength, storageMode: .shared,
                    cpuCacheMode: .writeCombined),
                    let noiseContents = gradientNoiseBuffer.contents()
                else {
                    throw LoadError(message: "Unable to create gradient noise buffer")
                }
                noiseData.withUnsafeBytes { bytes in
                    for index in 0..<noiseSampleCount {
                        let offset = index * noiseStride
                        let value = UInt32(littleEndian: bytes.loadUnaligned(
                            fromByteOffset: offset, as: UInt32.self))
                        noiseContents.storeBytes(
                            of: value, toByteOffset: offset, as: UInt32.self)
                    }
                }
                gradientNoiseBuffer.flush()

                let tableValues = RBColorTransferTables.shared.values
                guard let colorTransferBuffer = device.makeBuffer(
                    length: tableValues.count * 2, storageMode: .shared, cpuCacheMode: .writeCombined),
                    let tableContents = colorTransferBuffer.contents() else {
                    throw LoadError(message: "Unable to create color transfer buffer")
                }
                tableValues.withUnsafeBytes { tableContents.copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
                colorTransferBuffer.flush()
                let transport = RBColorTransferTables.shared.srgb8Transport
                guard let srgbTransportBuffer = device.makeBuffer(length: transport.count,
                    storageMode: .shared, cpuCacheMode: .writeCombined),
                      let transportContents = srgbTransportBuffer.contents() else {
                    throw LoadError(message: "Unable to create sRGB storage transport buffer")
                }
                transport.withUnsafeBytes {
                    transportContents.copyMemory(from: $0.baseAddress!, byteCount: $0.count)
                }
                srgbTransportBuffer.flush()

                let bindingLayout1 = ShaderBindingSetLayout(
                    bindings: [
                        ShaderBinding(binding: 0, type: .textureSampler, arrayLength: 1),
                    ])

                let bindingLayout2 = ShaderBindingSetLayout(
                    bindings: [
                        ShaderBinding(binding: 0, type: .textureSampler, arrayLength: 1),
                        ShaderBinding(binding: 1, type: .textureSampler, arrayLength: 1),
                    ])

                let samplerDesc = SamplerDescriptor(minFilter: .linear,
                                                    magFilter: .linear)
                guard let defaultSampler = device.makeSamplerState(descriptor: samplerDesc),
                      let pixelSampler = device.makeSamplerState(descriptor: SamplerDescriptor(
                          minFilter: .linear, magFilter: .linear, normalizedCoordinates: false)),
                      let nearestSampler = device.makeSamplerState(descriptor: SamplerDescriptor())
                else {
                    throw LoadError(message: "makeSampler failed.")
                }

                guard let defaultMaskTexture = device.makeTexture(
                    descriptor: TextureDescriptor(textureType: .type2D,
                                                  pixelFormat: .r8Unorm,
                                                  width: 2,
                                                  height: 2,
                                                  usage: [.copyDestination, .sampled]))
                else {
                    throw LoadError(message: "makeTexture failed.")
                }

                let texWidth = defaultMaskTexture.width
                let texHeight = defaultMaskTexture.height
                let bufferLength = texWidth * texHeight
                guard let stgBuffer = device.makeBuffer(length: bufferLength,
                                                        storageMode: .shared,
                                                        cpuCacheMode: .writeCombined)
                else {
                    throw LoadError(message: "makeBuffer failed.")
                }
                if let ptr = stgBuffer.contents() {
                    let pixelData = [UInt8](repeating: 255, count: bufferLength)
                    pixelData.withUnsafeBytes {
                        assert($0.count == bufferLength)
                        ptr.copyMemory(from: $0.baseAddress!, byteCount: $0.count)
                    }
                    stgBuffer.flush()
                } else {
                    throw LoadError(message: "buffer.contents() failed.")
                }

                guard let ready = device.makeSemaphore() else {
                    throw LoadError(message: "Unable to create the default mask semaphore")
                }
                guard let commandBuffer = commandQueue.makeCommandBuffer() else {
                    throw LoadError(message: "makeCommandBuffer failed.")
                }
                guard let encoder = commandBuffer.makeCopyCommandEncoder() else {
                    throw LoadError(message: "makeCopyCommandEncoder failed.")
                }
                encoder.copy(from: stgBuffer,
                             sourceOffset: BufferImageOrigin(
                                offset: 0,
                                imageWidth: texWidth,
                                imageHeight: texHeight),
                             to: defaultMaskTexture,
                             destinationOffset: TextureOrigin(layer: 0, level: 0,
                                                              x: 0, y: 0, z: 0),
                             size: TextureSize(width: texWidth,
                                               height: texHeight,
                                               depth: 1))

                encoder.endEncoding()
                let upload = RBTexture.Upload(ready: ready, producer: commandBuffer.commandQueue)
                commandBuffer.encodeSignalSemaphore(ready, value: 1)
                commandBuffer.addCompletedHandler { _, error in upload.complete(error: error) }
                try commandBuffer.commit()
                let instance = RenderDeviceResources(
                    device: device,
                    renderDevice: logicalDevice,
                    scopedDevice: scopedDevice,
                    shaderFunctions: shaderFunctions,
                    bindingLayout1: bindingLayout1,
                    bindingLayout2: bindingLayout2,
                    defaultSampler: defaultSampler,
                    pixelSampler: pixelSampler,
                    nearestSampler: nearestSampler,
                    defaultMaskTexture: defaultMaskTexture,
                    defaultMaskUpload: upload,
                    gradientNoiseBuffer: gradientNoiseBuffer,
                    colorTransferBuffer: colorTransferBuffer,
                    srgbTransportBuffer: srgbTransportBuffer,
                    primitiveOutputUsesFloat16: primitiveOutputUsesFloat16)

                sharedInstances.append(WeakObject(instance))
                logicalDevice.consecutiveWindowResourceFailures = 0
                Log.info("\(Self.self).\(#function): instance created.")
                return instance
            } catch {
                guard requiredForWindow else {
                    Log.error("Unable to initialize RenderDeviceResources: \(error)")
                    return nil
                }
                let retryLimit = 3
                logicalDevice.consecutiveWindowResourceFailures += 1
                let failures = logicalDevice.consecutiveWindowResourceFailures
                let message = "Unable to initialize RenderDeviceResources (\(failures)/\(retryLimit)): \(error)"
                if failures < retryLimit {
                    Log.error(message)
                    return nil
                }
                fatalError(message)
            }
        }
    }

    @discardableResult
    static func cache(in deviceContext: GraphicsDeviceContext, requiredForWindow: Bool = false) -> Bool {
        if let queue = deviceContext.renderQueue() {
            // Application frames and shader compilation select this logical
            // owner. Retain its resources across frames in the device context.
            let device = RBDevice.sharedDevice(deviceContext.device).rbDevice
            if let state = sharedInstance(commandQueue: queue, renderDevice: device,
                                          requiredForWindow: requiredForWindow) {
                deviceContext.cachedDeviceResources["VUI.RenderDeviceResources"] = state
                return true
            }
        }
        return false
    }
}


extension RenderDeviceResources {
    func makeImageBindingSet(_ texture: Texture?, interpolation: Image.Interpolation) -> ShaderBindingSet? {
        guard texture != nil || device.features.contains(.nullResourceBindings),
              let tables = colorTransferBuffer,
              let bindings = device.makeShaderBindingSet(layout: .init(bindings: [
                .init(binding: 0, type: .textureSampler, arrayLength: 1),
                .init(binding: 1, type: .storageBuffer, arrayLength: 1)])) else { return nil }
        bindings.setTexture(texture, binding: 0)
        bindings.setSamplerState(interpolation == .none ? nearestSampler : defaultSampler,
                         binding: 0)
        bindings.setBuffer(tables, offset: 0, length: tables.length, binding: 1)
        return bindings
    }
}
