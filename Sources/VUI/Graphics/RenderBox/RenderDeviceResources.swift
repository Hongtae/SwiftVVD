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

    struct ShaderFunctions {
        let vertexFunction: VVD.ShaderFunction
        let fragmentFunction: VVD.ShaderFunction?
        var layerFragmentFunction: VVD.ShaderFunction? = nil
    }

    let device: GraphicsDevice
    let renderDevice: RBDevice
    let primitiveOutputUsesFloat16: Bool
    private let shaderFunctions: [_Shader: ShaderFunctions]

    let bindingLayout1: ShaderBindingSetLayout  // 1 texture layout
    let bindingLayout2: ShaderBindingSetLayout  // 2 textures layout
    let defaultSampler: SamplerState
    let pixelSampler: SamplerState
    let nearestSampler: SamplerState
    let defaultMaskTexture: Texture // 2x2 r8
    let gradientNoiseBuffer: GPUBuffer
    let colorTransferBuffer: GPUBuffer?

    struct RenderStateDescriptor: Hashable {
        let shader: _Shader
        let colorFormat: PixelFormat
        let depthFormat: PixelFormat
        let blendState: BlendState
        let sampleCount: Int
        let hasPassAttachments: Bool
        let layerFormat: PixelFormat
        let colorOutput: Int

        init(shader: _Shader, colorFormat: PixelFormat, depthFormat: PixelFormat,
             blendState: BlendState, sampleCount: Int, hasPassAttachments: Bool = false, layerFormat: PixelFormat = .rgba8Unorm, colorOutput: Int = 0) {
            self.shader = shader
            self.colorFormat = colorFormat
            self.depthFormat = depthFormat
            self.blendState = blendState
            self.sampleCount = sampleCount
            self.hasPassAttachments = hasPassAttachments
            self.layerFormat = layerFormat
            self.colorOutput = colorOutput
        }
    }
    private var renderStates: [RenderStateDescriptor: RenderPipelineState] = [:]
    private struct TaskDepthKey: Hashable {
        let depth: RBDepthState
        let stencil: RBStencilState
    }
    private var taskDepthStates: [TaskDepthKey: DepthStencilState] = [:]
    private var depthStencilStates: [DepthStencilState?] =
        Array(repeating: nil, count: _Stencil.allCases.count)

    func renderState(shader: _Shader,
                     colorFormat: PixelFormat,
                     depthFormat: PixelFormat,
                     blendState: BlendState,
                     sampleCount: Int, hasPassAttachments: Bool = false,
                     layerFormat: PixelFormat = .rgba8Unorm, colorOutput: Int = 0) -> RenderPipelineState? {
        renderState(RenderStateDescriptor(shader: shader,
                                          colorFormat: colorFormat,
                                          depthFormat: depthFormat,
                                          blendState: blendState,
                                          sampleCount: sampleCount,
                                          hasPassAttachments: hasPassAttachments, layerFormat: layerFormat,
                                          colorOutput: colorOutput))
    }

    func renderState(_ rs: RenderStateDescriptor) -> RenderPipelineState? {

        assert(rs.sampleCount.isPowerOfTwo,
               "sampleCount must be a power of two and greater than zero.")

        return Self.lock.withLock { _ in
            if let state = renderStates[rs] { return state }

            guard let shader = shaderFunctions[rs.shader] else { return nil }

            var pipelineDescriptor = RenderPipelineDescriptor()
            let positionedDepth = rs.hasPassAttachments && rs.depthFormat.isDepthFormat &&
                !rs.shader.isPathTask && !rs.shader.isPathPaint && !rs.shader.isStrokeTask && !rs.shader.isGlyphTask && !rs.shader.isPathCoverageTask && rs.shader != .primitiveGradientTask
            pipelineDescriptor.vertexFunction = positionedDepth
                ? shaderFunctions[.projectiveImage]?.vertexFunction : shader.vertexFunction
            precondition(rs.colorOutput == 0 || rs.colorOutput == 2 && rs.shader.supportsLayerOutput)
            if rs.colorOutput == 2 {
                guard let fragment = shader.layerFragmentFunction else { return nil }
                pipelineDescriptor.fragmentFunction = fragment
            } else {
                pipelineDescriptor.fragmentFunction = shader.fragmentFunction
            }
            pipelineDescriptor.colorAttachments = [
                .init(index: 0, pixelFormat: rs.colorFormat, blendState: rs.blendState)
            ]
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
                        blendState: (rs.shader == .layerSpill || rs.shader == .layerSpillMasked) ? .premultipliedAlphaBlend
                            : rs.colorOutput == 2 || rs.shader == .layerPlane || rs.shader == .layerThreshold || rs.shader.isPrimitiveCoverage ? disabled : rs.blendState),
                    .init(
                        index: 1, pixelFormat: .rg16Float,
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
                pipelineDescriptor.colorAttachments[1].blendState = rs.shader == .pathEdgesTask ? disabled
                    : BlendState(sourceBlendFactor: .one, destinationBlendFactor: .one,
                                 blendOperation: .add, writeMask: .green)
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
            } else if rs.shader == .pathExterior || rs.shader == .pathResolve || rs.shader.isPathTask || rs.shader.isPathPaint || rs.shader.isStrokeTask || rs.shader.isGlyphTask || rs.shader.isPathCoverageTask || rs.shader == .primitiveGradientTask {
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
            } else if rs.shader.isPrimitiveGradient || rs.shader == .tiledImagePrimitive {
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
                    rs.shader == .primitiveColorHard ||
                    rs.shader == .primitiveColorStroke ||
                    rs.shader == .primitiveColorInverse ||
                    rs.shader == .primitiveMaskedColor ||
                    rs.shader == .planeScalarColor ||
                    rs.shader == .primitiveScalarColor ||
                    rs.shader == .primitiveScalarColorHard ||
                    rs.shader == .primitiveMaskedScalarColor ||
                    rs.shader.isPrimitiveCoverage ||
                    rs.shader.isPrimitiveGradient ||
                    rs.shader == .imageClipInverse ||
                    rs.shader == .imagePrimitive ||
                    rs.shader == .imagePrimitiveBlend ||
                    rs.shader == .taskImage ||
                    rs.shader == .layerImage || rs.shader == .layerImageMasked || rs.shader == .layerImageFiltered ||
                    rs.shader == .taskBlur ||
                    rs.shader == .taskColorMatrix || rs.shader == .taskThreshold || rs.shader == .textureThreshold || rs.shader == .textureThresholdMasked ||
                    rs.shader == .imageCoverageMask ||
                    rs.shader == .tiledImagePrimitive ||
                    rs.shader == .passPlane ||
                    rs.shader == .layerPlane ||
                    rs.shader == .layerThreshold ||
                    (rs.shader == .layerSpill || rs.shader == .layerSpillMasked) ||
                    rs.shader == .strokeLines ||
                    rs.shader == .strokeJoins ||
                    rs.shader == .strokeLinesSmooth ||
                    rs.shader == .strokeJoinsSmooth ||
                    rs.shader == .pathExterior ? .triangleStrip : .triangle
            if rs.shader == .pathEdgesTask { pipelineDescriptor.primitiveTopology = .line }
            if rs.shader == .pathExteriorTask || rs.shader.isPathPaint || rs.shader.isStrokeTask || rs.shader.isGlyphTask || rs.shader.isPathCoverageTask || rs.shader == .primitiveGradientTask {
                pipelineDescriptor.primitiveTopology = .triangleStrip
            }
            pipelineDescriptor.triangleFillMode = .fill
            pipelineDescriptor.rasterSampleCount = rs.sampleCount

            var reflection = PipelineReflection()
            if let state = device.makeRenderPipelineState(descriptor: pipelineDescriptor,
                                                          reflection: &reflection) {
                Log.debug("RenderPipelineState (_Shader.\(rs.shader)) Reflection: \(reflection)")
                renderStates[rs] = state
                return renderStates[rs]
            }
            return nil
        }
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
                .init(index: 1, pixelFormat: .rg16Float, blendState: colorOutput == 1 ? coverageBlend : accumulatorCoverage ? accumulator : disabled),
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
         shaderFunctions: [_Shader: ShaderFunctions],
         bindingLayout1: ShaderBindingSetLayout,
         bindingLayout2: ShaderBindingSetLayout,
         defaultSampler: SamplerState,
         pixelSampler: SamplerState,
         nearestSampler: SamplerState,
         defaultMaskTexture: Texture,
         gradientNoiseBuffer: GPUBuffer,
         colorTransferBuffer: GPUBuffer? = nil,
         primitiveOutputUsesFloat16: Bool = false) {
        self.device = device
        // Standalone destinations keep a scoped owner. Application rendering
        // supplies its shared logical owner at the drawing entry instead.
        self.renderDevice = RBDevice(device: device)
        self.primitiveOutputUsesFloat16 = primitiveOutputUsesFloat16
        self.shaderFunctions = shaderFunctions
        self.bindingLayout1 = bindingLayout1
        self.bindingLayout2 = bindingLayout2
        self.defaultSampler = defaultSampler
        self.pixelSampler = pixelSampler
        self.nearestSampler = nearestSampler
        self.defaultMaskTexture = defaultMaskTexture
        self.gradientNoiseBuffer = gradientNoiseBuffer
        self.colorTransferBuffer = colorTransferBuffer
        self.renderStates = [:]
    }

    private static let lock = Mutex(())
    nonisolated(unsafe) private static var sharedInstances: [WeakObject<RenderDeviceResources>] = []

    static func sharedInstance(commandQueue: CommandQueue) -> RenderDeviceResources? {
        return lock.withLock { _ in
            let device = commandQueue.device
            sharedInstances.removeAll { $0.value == nil }
            // Pipeline resources and their shader variants belong to one device.
            if let instance = sharedInstances.compactMap({ $0.value }).first(where: {
                ($0.device as AnyObject) === (device as AnyObject)
            }) {
                return instance
            }
            do {
                struct LoadError: Error {
                    let message: String
                }

                let loadShader = { (name: String) throws -> VVD.ShaderFunction in
                    if let url = Bundle.module.url(forResource: name,
                                                   withExtension: "spv",
                                                   subdirectory: "SPIRV") {
                        do {
                            let d = try Data(contentsOf: url, options: [])
                            if let shader = VVD.SPIRVModule(data: d, name: name), shader.validate() {
                                Log.debug("GraphicsPipeline Shader loaded: \(shader)")
                                if let module = device.makeShaderModule(from: shader) {
                                    if let entry = module.functionNames.first,
                                       let fn = module.makeFunction(name: entry.name, stage: entry.stage) {
                                        return fn
                                    }
                                }
                            } else {
                                throw LoadError(message: "Failed to load shader: \(name)")
                            }
                        } catch {
                            Log.error("URL(\(url)) error: \(error)")
                            throw error
                        }
                    }
                    throw LoadError(message: "Unable to load shader: \(name)")
                }

                let vertexFunction = try loadShader("default.vert")
                let projectiveVertexFunction = try loadShader("projective.vert")

                var shaderFunctions: [_Shader: ShaderFunctions] = [:]
                shaderFunctions[.customPosition] = ShaderFunctions(
                    vertexFunction: try loadShader("custom_position.vert"),
                    fragmentFunction: nil)
                shaderFunctions[.customLine] = ShaderFunctions(
                    vertexFunction: try loadShader("custom_line.vert"),
                    fragmentFunction: nil)

                shaderFunctions[.taskCustom] = ShaderFunctions(
                    vertexFunction: try loadShader("task_custom.vert"), fragmentFunction: nil)

                //NOTE - Vulkan does not allow nil-fragment shader, unless rasterizer discard is enabled.
                // The Vulkan spec states: The pipeline must be created with a complete set of state
                // [VUID-VkGraphicsPipelineCreateInfo-None-06573]
                // https://registry.khronos.org/vulkan/specs/1.3/html/chap10.html#pipelines-graphics-subsets-complete
                shaderFunctions[.stencil] = ShaderFunctions(
                    vertexFunction: try loadShader("stencil.vert"),
                    fragmentFunction: try loadShader("stencil.frag"))
                shaderFunctions[.strokeLines] = ShaderFunctions(
                    vertexFunction: try loadShader("stroke_lines.vert"),
                    fragmentFunction: try loadShader("stroke_lines.frag"))
                shaderFunctions[.strokeJoins] = ShaderFunctions(
                    vertexFunction: try loadShader("stroke_joins.vert"),
                    fragmentFunction: try loadShader("stroke_joins.frag"))
                shaderFunctions[.strokeLinesSmooth] = ShaderFunctions(
                    vertexFunction: try loadShader("stroke_lines.vert"),
                    fragmentFunction: try loadShader("stroke_lines_smooth.frag"))
                shaderFunctions[.strokeJoinsSmooth] = ShaderFunctions(
                    vertexFunction: try loadShader("stroke_joins.vert"),
                    fragmentFunction: try loadShader("stroke_joins_smooth.frag"))
                for (kind, name, smooth) in [(_Shader.strokeLinesTask, "lines", false),
                                            (.strokeJoinsTask, "joins", false),
                                            (.strokeLinesTaskSmooth, "lines", true),
                                            (.strokeJoinsTaskSmooth, "joins", true)] {
                    shaderFunctions[kind] = ShaderFunctions(
                        vertexFunction: try loadShader("stroke_\(name)_task.vert"),
                        fragmentFunction: try loadShader("stroke_\(name)_task\(smooth ? "_smooth" : "").frag"))
                }
                shaderFunctions[.pathExterior] = ShaderFunctions(
                    vertexFunction: try loadShader("path_exterior.vert"),
                    fragmentFunction: try loadShader("path_exterior.frag"))
                shaderFunctions[.pathEdgesTask] = ShaderFunctions(
                    vertexFunction: try loadShader("path_edges_task.vert"), fragmentFunction: nil)
                shaderFunctions[.pathInteriorTask] = ShaderFunctions(
                    vertexFunction: try loadShader("path_interior_task.vert"),
                    fragmentFunction: try loadShader("path_interior_task.frag"))
                shaderFunctions[.pathExteriorTask] = ShaderFunctions(
                    vertexFunction: try loadShader("path_exterior.vert"),
                    fragmentFunction: try loadShader("path_exterior_task.frag"))
                shaderFunctions[.pathColorTask] = ShaderFunctions(
                    vertexFunction: try loadShader("path_paint_task.vert"),
                    fragmentFunction: try loadShader("path_color_task.frag"))
                shaderFunctions[.glyphMaskTask] = ShaderFunctions(
                    vertexFunction: try loadShader("glyph_mask_task.vert"),
                    fragmentFunction: try loadShader("glyph_mask_task.frag"))
                shaderFunctions[.glyphColorMaskTask] = ShaderFunctions(
                    vertexFunction: try loadShader("glyph_mask_task.vert"),
                    fragmentFunction: try loadShader("glyph_color_mask_task.frag"))
                shaderFunctions[.glyphColorPlaneTask] = ShaderFunctions(
                    vertexFunction: try loadShader("path_paint_task.vert"),
                    fragmentFunction: try loadShader("glyph_color_plane_task.frag"))
                for (kind, name) in [(_Shader.glyphCoverageTask, "glyph_coverage_task"),
                                     (.glyphCoverageDepthTask, "glyph_coverage_depth_task"),
                                     (.pathCoverageTask, "path_coverage_task"),
                                     (.pathCoverageDepthTask, "path_coverage_depth_task")] {
                    shaderFunctions[kind] = ShaderFunctions(
                        vertexFunction: try loadShader("path_paint_task.vert"),
                        fragmentFunction: try loadShader("\(name).frag"))
                }
                shaderFunctions[.primitiveGradientTask] = ShaderFunctions(
                    vertexFunction: try loadShader("primitive_gradient_task.vert"),
                    fragmentFunction: try loadShader("primitive_gradient_task.frag"))
                shaderFunctions[.pathImageTask] = ShaderFunctions(
                    vertexFunction: try loadShader("path_image_task.vert"),
                    fragmentFunction: try loadShader("path_image_task.frag"))
                shaderFunctions[.pathGradientTask] = ShaderFunctions(
                    vertexFunction: try loadShader("path_gradient_task.vert"),
                    fragmentFunction: try loadShader("path_gradient_task.frag"))
                shaderFunctions[.pathEvenOddColorTask] = ShaderFunctions(
                    vertexFunction: try loadShader("path_paint_task.vert"),
                    fragmentFunction: try loadShader("path_even_odd_color_task.frag"))
                shaderFunctions[.pathResolve] = ShaderFunctions(
                    vertexFunction: try loadShader("path_plane.vert"),
                    fragmentFunction: try loadShader("path_resolve.frag"))

                let loadFragmentFunction = { (name: String) in
                    ShaderFunctions(vertexFunction: vertexFunction,
                                    fragmentFunction: try loadShader(name))
                }

                shaderFunctions[.vertexColor] = try loadFragmentFunction("vertex_color.frag")
                shaderFunctions[.passPlane] = shaderFunctions[.vertexColor]
                shaderFunctions[.vertexColorLinear] = try loadFragmentFunction("vertex_color_linear.frag")
                shaderFunctions[.solidColor] = ShaderFunctions(
                    vertexFunction: try loadShader("solid_color.vert"),
                    fragmentFunction: try loadShader("solid_color.frag"))
                shaderFunctions[.linearGradient] = try loadFragmentFunction("draw_linear_gradient.frag")
                shaderFunctions[.radialGradient] = try loadFragmentFunction("draw_radial_gradient.frag")
                shaderFunctions[.radial2Gradient] = try loadFragmentFunction("draw_radial2_gradient.frag")
                shaderFunctions[.conicGradient] = try loadFragmentFunction("draw_conic_gradient.frag")
                let primitiveOutputUsesFloat16 = device.features.isSuperset(of: [
                    .float16Arithmetic, .float16InputOutput
                ])
                let primitiveGradientVertex = try loadShader("primitive_gradient.vert")
                for (shader, name) in [
                    (_Shader.primitiveLinearGradient, "primitive_linear_gradient"),
                    (.primitiveRadialGradient, "primitive_radial_gradient"),
                    (.primitiveRadial2Gradient, "primitive_radial2_gradient"),
                    (.primitiveConicGradient, "primitive_conic_gradient")
                ] {
                    shaderFunctions[shader] = ShaderFunctions(
                        vertexFunction: primitiveGradientVertex,
                        fragmentFunction: try loadShader(name + (primitiveOutputUsesFloat16
                            ? "_half.frag" : ".frag")))
                }
                shaderFunctions[.planeColor] = try loadFragmentFunction(primitiveOutputUsesFloat16
                    ? "plane_color_half.frag" : "plane_color.frag")
                shaderFunctions[.primitiveColor] = try loadFragmentFunction(primitiveOutputUsesFloat16
                    ? "primitive_color_half.frag" : "primitive_color.frag")
                shaderFunctions[.primitiveColorHard] = try loadFragmentFunction(primitiveOutputUsesFloat16
                    ? "primitive_color_hard_half.frag" : "primitive_color_hard.frag")
                shaderFunctions[.primitiveColorStroke] = try loadFragmentFunction(primitiveOutputUsesFloat16
                    ? "primitive_color_stroke_half.frag" : "primitive_color_stroke.frag")
                shaderFunctions[.primitiveColorInverse] = try loadFragmentFunction(primitiveOutputUsesFloat16
                    ? "primitive_color_inverse_half.frag" : "primitive_color_inverse.frag")
                for (shader, name) in [
                    (_Shader.primitiveMaskedColor, "primitive_masked_color"),
                    (.primitiveCoverage, "primitive_coverage"),
                    (.primitiveCoverageInverse, "primitive_coverage_inverse"),
                    (.imageMaskCoverage, "image_mask_coverage"),
                    (.primitiveCoverageDepth, "primitive_coverage_depth"),
                    (.primitiveCoverageInverseDepth, "primitive_coverage_inverse_depth"),
                    (.imageMaskCoverageDepth, "image_mask_coverage_depth"),
                    (.taskImage, "task_image"),
                    (.taskImageCoverage, "task_image_coverage"),
                    (.imageCoverageMask, "image_coverage_mask"),
                    (.taskImageCoverageDepth, "task_image_coverage_depth")
                ] {
                    shaderFunctions[shader] = try loadFragmentFunction(name +
                        (primitiveOutputUsesFloat16 ? "_half.frag" : ".frag"))
                }
                for (shader, name) in [
                    (_Shader.planeScalarColor, "plane_scalar_color"),
                    (.primitiveScalarColor, "primitive_scalar_color"),
                    (.primitiveScalarColorHard, "primitive_scalar_color_hard"),
                    (.primitiveMaskedScalarColor, "primitive_masked_scalar_color")
                ] {
                    shaderFunctions[shader] = try loadFragmentFunction(name +
                        (primitiveOutputUsesFloat16 ? "_half.frag" : ".frag"))
                }
                shaderFunctions[.primitiveGroup] = try loadFragmentFunction(primitiveOutputUsesFloat16
                    ? "primitive_group_half.frag" : "primitive_group.frag")
                shaderFunctions[.image] = try loadFragmentFunction("draw_image.frag")
                shaderFunctions[.imageQuadratic] = try loadFragmentFunction("draw_image_quadratic.frag")
                shaderFunctions[.imageAlpha] = try loadFragmentFunction("draw_image_alpha.frag")
                shaderFunctions[.imagePrimitive] = try loadFragmentFunction("primitive_image.frag")
                shaderFunctions[.imagePrimitiveBlend] = try loadFragmentFunction("primitive_image_blend.frag")
                shaderFunctions[.imageClipInverse] = try loadFragmentFunction("clip_image_inverse.frag")
                shaderFunctions[.tiledImage] = try loadFragmentFunction("draw_tiled_image.frag")
                shaderFunctions[.tiledImagePrimitive] = ShaderFunctions(
                    vertexFunction: try loadShader("primitive_image_line.vert"),
                    fragmentFunction: try loadShader("primitive_image_line.frag"))
                shaderFunctions[.resizableImage] = try loadFragmentFunction(
                    "draw_resizable_image.frag")
                shaderFunctions[.projectiveImage] = ShaderFunctions(
                    vertexFunction: projectiveVertexFunction,
                    fragmentFunction: try loadShader("draw_image.frag")
                )
                shaderFunctions[.rcImage] = try loadFragmentFunction("draw_r8_opacity_image.frag")
                shaderFunctions[.resolveMask] = try loadFragmentFunction("resolve_mask.frag")

                // load filters
                shaderFunctions[.filterProjectionTransform] = try loadFragmentFunction("filter_projection_transform.frag")
                shaderFunctions[.filterColorMatrix] = try loadFragmentFunction("filter_color_matrix.frag")
                shaderFunctions[.filterColorMatrixLinear] = try loadFragmentFunction("filter_color_matrix_linear.frag")
                shaderFunctions[.filterColorMatrixNormalized] = try loadFragmentFunction("filter_color_matrix_normalized.frag")
                shaderFunctions[.filterColorMatrixLinearNormalized] = try loadFragmentFunction("filter_color_matrix_linear_normalized.frag")
                shaderFunctions[.applyMaskHalf] = try loadFragmentFunction("apply_mask_half.frag")
                shaderFunctions[.filterAlphaThreshold] = try loadFragmentFunction("filter_alpha_threshold.frag")
                shaderFunctions[.filterBlur] = try loadFragmentFunction("filter_blur.frag")
                shaderFunctions[.taskBlur] = try loadFragmentFunction("task_blur.frag")
                shaderFunctions[.taskColorMatrix] = try loadFragmentFunction("task_color_matrix.frag")
                shaderFunctions[.layerImage] = try loadFragmentFunction("layer_image.frag")
                shaderFunctions[.layerImageMasked] = try loadFragmentFunction("layer_image_masked.frag")
                shaderFunctions[.layerImageFiltered] = try loadFragmentFunction("layer_image_filtered.frag")
                shaderFunctions[.filterSrgbToLinear] = try loadFragmentFunction("filter_srgb_to_linear.frag")
                shaderFunctions[.filterLinearToSrgb] = try loadFragmentFunction("filter_linear_to_srgb.frag")
                shaderFunctions[.filterResolveLinear] =
                    try loadFragmentFunction("filter_resolve_linear.frag")
                shaderFunctions[.layerPlane] = try loadFragmentFunction(
                    "layer_plane.frag")
                shaderFunctions[.layerThreshold] = try loadFragmentFunction(
                    "layer_threshold.frag")
                shaderFunctions[.layerSpill] = try loadFragmentFunction(primitiveOutputUsesFloat16
                    ? "layer_spill_half.frag" : "layer_spill.frag")

                shaderFunctions[.layerSpillMasked] = try loadFragmentFunction(primitiveOutputUsesFloat16
                    ? "layer_spill_masked_half.frag" : "layer_spill_masked.frag")

                // Color output is part of the pipeline identity. Coverage-only
                // functions keep attachment one regardless of the current layer.
                for (shader, name, halfOutput) in [
                    (_Shader.primitiveColor, "primitive_color", true),
                    (.primitiveColorHard, "primitive_color_hard", true),
                    (.primitiveColorStroke, "primitive_color_stroke", true),
                    (.primitiveColorInverse, "primitive_color_inverse", true),
                    (.primitiveMaskedColor, "primitive_masked_color", true),
                    (.taskImage, "task_image", true),
                    (.pathColorTask, "path_color_task", true),
                    (.glyphColorMaskTask, "glyph_color_mask_task", false),
                    (.glyphColorPlaneTask, "glyph_color_plane_task", false),
                    (.pathEvenOddColorTask, "path_even_odd_color_task", true),
                    (.primitiveGradientTask, "primitive_gradient_task", false),
                    (.pathGradientTask, "path_gradient_task", false),
                    (.pathImageTask, "path_image_task", false),
                    (.taskColorMatrix, "task_color_matrix", false),
                    (.layerImage, "layer_image", false),
                    (.layerImageMasked, "layer_image_masked", false),
                    (.layerImageFiltered, "layer_image_filtered", false)
                ] {
                    shaderFunctions[shader]?.layerFragmentFunction = try loadShader(
                        name + "_layer" + (halfOutput && primitiveOutputUsesFloat16 ? "_half.frag" : ".frag"))
                }

                shaderFunctions[.textureThreshold] = ShaderFunctions(vertexFunction: vertexFunction,
                    fragmentFunction: try loadShader("texture_threshold.frag"),
                    layerFragmentFunction: try loadShader("texture_threshold_layer.frag"))

                shaderFunctions[.textureThresholdMasked] = ShaderFunctions(vertexFunction: vertexFunction,
                    fragmentFunction: try loadShader("texture_threshold_masked.frag"),
                    layerFragmentFunction: try loadShader("texture_threshold_masked_layer.frag"))

                shaderFunctions[.taskThreshold] = ShaderFunctions(vertexFunction: vertexFunction,
                    fragmentFunction: try loadShader("task_threshold.frag"),
                    layerFragmentFunction: try loadShader("layer_threshold.frag"))

                // load blend functions
                shaderFunctions[.blendNormal] = try loadFragmentFunction("blend_normal.frag")
                shaderFunctions[.blendNormalExtended] = try loadFragmentFunction("blend_normal_extended.frag")
                shaderFunctions[.blendNormalNormalized] = try loadFragmentFunction("blend_normal_normalized.frag")
                shaderFunctions[.blendNormalZeroAlpha] = try loadFragmentFunction("blend_normal_zero_alpha.frag")
                shaderFunctions[.blendZeroSource] = try loadFragmentFunction("blend_zero_source.frag")
                shaderFunctions[.blendMultiply] = try loadFragmentFunction("blend_multiply.frag")
                shaderFunctions[.blendScreen] = try loadFragmentFunction("blend_screen.frag")
                shaderFunctions[.blendOverlay] = try loadFragmentFunction("blend_overlay.frag")
                shaderFunctions[.blendDarken] = try loadFragmentFunction("blend_darken.frag")
                shaderFunctions[.blendLighten] = try loadFragmentFunction("blend_lighten.frag")
                shaderFunctions[.blendColorDodge] = try loadFragmentFunction("blend_color_dodge.frag")
                shaderFunctions[.blendGradientCoverage] = try loadFragmentFunction("blend_gradient_coverage.frag")
                shaderFunctions[.blendColorBurn] = try loadFragmentFunction("blend_color_burn.frag")
                shaderFunctions[.blendSoftLight] = try loadFragmentFunction("blend_soft_light.frag")
                shaderFunctions[.blendHardLight] = try loadFragmentFunction("blend_hard_light.frag")
                shaderFunctions[.blendDifference] = try loadFragmentFunction("blend_difference.frag")
                shaderFunctions[.blendExclusion] = try loadFragmentFunction("blend_exclusion.frag")
                shaderFunctions[.blendHue] = try loadFragmentFunction("blend_hue.frag")
                shaderFunctions[.blendSaturation] = try loadFragmentFunction("blend_saturation.frag")
                shaderFunctions[.blendColor] = try loadFragmentFunction("blend_color.frag")
                shaderFunctions[.blendLuminosity] = try loadFragmentFunction("blend_luminosity.frag")
                shaderFunctions[.blendClear] = try loadFragmentFunction("blend_clear.frag")
                shaderFunctions[.blendCopy] = try loadFragmentFunction("blend_copy.frag")
                shaderFunctions[.blendSourceIn] = try loadFragmentFunction("blend_source_in.frag")
                shaderFunctions[.blendSourceOut] = try loadFragmentFunction("blend_source_out.frag")
                shaderFunctions[.blendSourceAtop] = try loadFragmentFunction("blend_source_atop.frag")
                shaderFunctions[.blendDestinationOver] = try loadFragmentFunction("blend_destination_over.frag")
                shaderFunctions[.blendDestinationIn] = try loadFragmentFunction("blend_destination_in.frag")
                shaderFunctions[.blendDestinationOut] = try loadFragmentFunction("blend_destination_out.frag")
                shaderFunctions[.blendDestinationAtop] = try loadFragmentFunction("blend_destination_atop.frag")
                shaderFunctions[.blendXor] = try loadFragmentFunction("blend_xor.frag")
                shaderFunctions[.blendPlusDarker] = try loadFragmentFunction("blend_plus_darker.frag")
                shaderFunctions[.blendPlusLighter] = try loadFragmentFunction("blend_plus_lighter.frag")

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
                commandBuffer.commit()

                let instance = RenderDeviceResources(
                    device: device,
                    shaderFunctions: shaderFunctions,
                    bindingLayout1: bindingLayout1,
                    bindingLayout2: bindingLayout2,
                    defaultSampler: defaultSampler,
                    pixelSampler: pixelSampler,
                    nearestSampler: nearestSampler,
                    defaultMaskTexture: defaultMaskTexture,
                    gradientNoiseBuffer: gradientNoiseBuffer,
                    colorTransferBuffer: colorTransferBuffer,
                    primitiveOutputUsesFloat16: primitiveOutputUsesFloat16)

                sharedInstances.append(WeakObject(instance))
                Log.info("\(Self.self).\(#function): instance created.")
                return instance
            } catch {
                fatalError("\(Self.self).\(#function) Error: \(error)")
            }
        }
    }

    @discardableResult
    static func cache(in deviceContext: GraphicsDeviceContext) -> Bool {
        if let queue = deviceContext.renderQueue() {
            if let state = sharedInstance(commandQueue: queue) {
                deviceContext.cachedDeviceResources["VUI.RenderDeviceResources"] = state
                return true
            }
        }
        return false
    }
}


extension RenderDeviceResources {
    func makeImageBindingSet(_ texture: Texture, interpolation: Image.Interpolation) -> ShaderBindingSet? {
        guard let tables = colorTransferBuffer,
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
