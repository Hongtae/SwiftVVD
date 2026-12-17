//
//  File: RenderStateDescriptor.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import VVD

extension RenderDeviceResources {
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
}

extension RenderDeviceResources.RenderStateDescriptor {
    // The fixed-function blend is replaced only for a fragment that
    // consumes its own target. Other attachments keep their write masks.
    private struct Fragment {
        let function: (any VVD.ShaderFunction)?
        var readsTarget = false
    }

    private func fragment(_ functions: RBDefaultLibrary.ShaderFunctions) -> Fragment? {
        // Both byte layouts expose logical RGBA values to fragment stages.
        // The transfer function and the active attachment still matter.
        let normalized = colorFormat == .rgba8Unorm || colorFormat == .bgra8Unorm
        let sourceOver = sampleCount == 1 && blendState == .premultipliedAlphaBlend
        let opaque = sampleCount == 1 && blendState == .opaque
        if colorOutput == 2 {
            if layerFormat == .rgba8Unorm || layerFormat == .bgra8Unorm {
                if sourceOver {
                    if let over = functions.layerNormalizedSourceOverFragmentFunction {
                        return Fragment(function: over, readsTarget: true)
                    }
                    if let clear = functions.layerClearStoreFragmentFunction {
                        return Fragment(function: clear)
                    }
                } else if opaque, let store = functions.layerUnorm8FragmentFunction {
                    return Fragment(function: store)
                }
            }
            guard let layer = functions.layerFragmentFunction else { return nil }
            return Fragment(function: layer)
        }

        if sourceOver, colorFormat == .rgba16Float,
           let over = functions.floatingSourceOverFragmentFunction {
            return Fragment(function: over, readsTarget: true)
        }
        if sourceOver, normalized,
           let over = functions.normalizedSourceOverFragmentFunction {
            return Fragment(function: over, readsTarget: true)
        }
        // A solid replacement has the same value for every covered sample.
        // Round the source at the store, before a multisample resolve.
        if blendState == .opaque, sampleCount == 1 || shader == .solidColor,
           normalized,
           let store = functions.unorm8FragmentFunction {
            return Fragment(function: store)
        }
        let storeFormat = shader == .layerPlane ? layerFormat : colorFormat
        if sourceOver, storeFormat == .rgba8Unorm || storeFormat == .bgra8Unorm,
           let clear = functions.clearStoreFragmentFunction {
            return Fragment(function: clear)
        }
        // A stencil-only pipeline has no fragment stage.
        return Fragment(function: functions.fragmentFunction)
    }

    private func attachments(orderedPathAccumulation: Bool, readsTarget: Bool)
        -> [RenderPipelineColorAttachmentDescriptor] {
        let spill = shader == .layerSpill || shader == .layerSpillMasked ||
            shader == .layerSpillBlend || shader == .layerSpillBlendMasked
        let writesLayer = colorOutput == 2 || shader == .layerPlane
        let needsPass = hasPassAttachments || shader == .passPlane || shader == .layerPlane ||
            shader == .layerThreshold || spill
        var slots = RenderAttachmentBlends()
        if !needsPass {
            slots.color = shader == .pathExterior && orderedPathAccumulation
                ? .overwrite(.green) : blendState
        } else {
            if spill || (!writesLayer && shader != .layerThreshold && !shader.isPrimitiveCoverage) {
                slots.color = blendState
            }
            if writesLayer {
                slots.layer = blendState
            } else if shader == .layerThreshold || spill {
                slots.layer = .opaque
            }
            if shader.isPrimitiveCoverage {
                slots.coverage = blendState.writing(.red)
            }
            if shader.isPathTask {
                slots.color = .overwrite([])
                if shader != .pathEdgesTask {
                    slots.coverage = orderedPathAccumulation ? .overwrite(.green) :
                        BlendState(sourceBlendFactor: .one, destinationBlendFactor: .one,
                                   blendOperation: .add, writeMask: .green)
                }
            } else if shader.isPathPaint || shader == .glyphColorPlaneTask {
                slots.coverage = .overwrite(.green)
            } else if shader.isGlyphCoverageTask || shader.isPathCoverageTask {
                slots.color = .overwrite([])
                slots.layer = .overwrite([])
                slots.coverage = shader == .glyphMaskTask ? .maximumCoverage :
                    BlendState(sourceBlendFactor: .one, destinationBlendFactor: .zero,
                               blendOperation: .add, writeMask: [.red, .green])
            } else if shader.isStrokeTask {
                slots.color = .overwrite([])
                slots.coverage = .maximumCoverage
            }
        }
        if readsTarget {
            if colorOutput == 2 { slots.layer = .opaque }
            else { slots.color = .opaque }
        }
        return slots.descriptors(color: colorFormat,
                                 coverage: needsPass ? coverageFormat : .invalid,
                                 layer: needsPass ? layerFormat : .invalid)
    }

    func pipelineDescriptor(functions: [_Shader: RBDefaultLibrary.ShaderFunctions],
                            orderedPathAccumulation: Bool) -> RenderPipelineDescriptor? {
        guard let stages = functions[shader] else { return nil }
        precondition(colorOutput == 0 || colorOutput == 2 && shader.supportsLayerOutput)
        guard let fragment = fragment(stages) else { return nil }
        let projected = hasPassAttachments && depthFormat.isDepthFormat && !shader.usesTaskVertices
        let vertex = projected ? functions[.projectiveImage]?.vertexFunction : stages.vertexFunction
        return RenderPipelineDescriptor(
            vertexFunction: vertex,
            fragmentFunction: fragment.function,
            vertexDescriptor: shader.vertexDescriptor(positionedDepth: projected),
            colorAttachments: attachments(orderedPathAccumulation: orderedPathAccumulation,
                                          readsTarget: fragment.readsTarget),
            depthStencilAttachmentPixelFormat: depthFormat,
            primitiveTopology: shader.primitiveTopology,
            rasterSampleCount: sampleCount)
    }
}

// Attachment numbers are shader locations. Omitting coverage must never
// shift the layer from location two into location one.
struct RenderAttachmentBlends {
    var color = BlendState.overwrite([])
    var coverage = BlendState.overwrite([])
    var layer = BlendState.overwrite([])

    static func custom(blend: BlendState, output: Int, accumulator: Bool) -> Self {
        var slots = Self()
        if output == 0 { slots.color = blend }
        if output == 2 { slots.layer = blend }
        if output == 1 {
            slots.coverage = blend.writing(.red)
        } else if accumulator {
            slots.coverage = .overwrite(.green)
        }
        return slots
    }

    func descriptors(color: PixelFormat, coverage: PixelFormat, layer: PixelFormat)
        -> [RenderPipelineColorAttachmentDescriptor] {
        var result = [RenderPipelineColorAttachmentDescriptor(
            index: 0, pixelFormat: color, blendState: self.color)]
        if coverage != .invalid {
            result.append(.init(index: 1, pixelFormat: coverage, blendState: self.coverage))
        }
        if layer != .invalid {
            result.append(.init(index: 2, pixelFormat: layer, blendState: self.layer))
        }
        return result
    }
}

private extension BlendState {
    static var maximumCoverage: BlendState {
        BlendState(sourceBlendFactor: .one, destinationBlendFactor: .one,
                   blendOperation: .max, writeMask: .green)
    }

    static func overwrite(_ mask: ColorWriteMask) -> BlendState {
        opaque.writing(mask)
    }

    func writing(_ mask: ColorWriteMask) -> BlendState {
        var state = self
        state.writeMask = mask
        return state
    }
}
