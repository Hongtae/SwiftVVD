import Foundation
import VVD
import XCTest
@testable import VUI

final class RBShaderFilenameTests: XCTestCase {
    @MainActor
    func testDefaultCatalogLoadsWithEveryHalfFeatureCombination() async throws {
        try await withGraphicsTestDeviceContext { context in
            let required: GraphicsDeviceFeatures = [.float16Arithmetic, .float16InputOutput]
            let available = context.device.features
            if available.contains(.colorAttachmentInput) {
                let restricted = GraphicsDeviceFeatureMask(context.device,
                    features: available.subtracting([.colorAttachmentInput, .float16InputOutput]))
                try checkNormalizedStores(RBDefaultLibrary(device: restricted), readsColor: false)
            }
            var catalogKeys: Set<_Shader>?
            for features: GraphicsDeviceFeatures in [[], [.float16Arithmetic], [.float16InputOutput], required] {
                let selected = available.subtracting(required).union(available.intersection(features))
                let device = GraphicsDeviceFeatureMask(context.device, features: selected,
                    enforceHalfStageIO: true)
                let library = try RBDefaultLibrary(device: device)
                XCTAssertEqual(library.primitiveOutputUsesFloat16, selected.isSuperset(of: required))
                XCTAssertTrue(device.rejectedHalfStageIOShaders.isEmpty)
                try checkNormalizedStores(library, readsColor: selected.contains(.colorAttachmentInput))
                try checkSolidColorInputs(library)
                XCTAssertFalse(library.shaderFunctions.isEmpty)
                var keys = Set(library.shaderFunctions.keys)
                let usesSourceOverPlane = keys.remove(.passPlaneSourceOver) != nil
                XCTAssertEqual(usesSourceOverPlane,
                    !library.primitiveOutputUsesFloat16 && selected.contains(.colorAttachmentInput))
                let ellipse = keys.remove(.primitiveEllipseLayer) != nil
                XCTAssertEqual(ellipse, usesSourceOverPlane)
                if ellipse {
                    let functions = try XCTUnwrap(library.shaderFunctions[.primitiveEllipseLayer])
                    XCTAssertNil(functions.fragmentFunction)
                    let layer = try XCTUnwrap(functions.layerFragmentFunction)
                    XCTAssertEqual(layer.colorAttachmentInputIndices.sorted(), [2])
                }
                for key: _Shader in [.pathColorTask, .pathEvenOddColorTask] {
                    let functions = try XCTUnwrap(library.shaderFunctions[key])
                    let root = functions.normalizedSourceOverFragmentFunction
                    let layer = functions.layerNormalizedSourceOverFragmentFunction
                    XCTAssertEqual(root != nil, usesSourceOverPlane)
                    XCTAssertEqual(layer != nil, usesSourceOverPlane)
                    if let root, let layer {
                        XCTAssertEqual(root.colorAttachmentInputIndices.sorted(), [0, 1])
                        XCTAssertEqual(layer.colorAttachmentInputIndices.sorted(), [1, 2])
                    }
                }
                if let catalogKeys { XCTAssertEqual(keys, catalogKeys) }
                else { catalogKeys = keys }
                XCTAssertEqual(library.shaderFunctions[.image]?.vertexFunction.functionName, "default_vertex")
                let color = device.loadedShaderOutputs.filter {
                    $0.key.split(separator: ".").first == "primitive_color"
                }
                XCTAssertEqual(color.count, 1)
                XCTAssertEqual(color.values.first, [library.primitiveOutputUsesFloat16 ? .half4 : .float4])
            }
        }
    }

    private func checkSolidColorInputs(_ library: RBDefaultLibrary) throws {
        for projected in [false, true] {
            let state = RenderDeviceResources.RenderStateDescriptor(
                shader: .solidColor, colorFormat: .rgba8Unorm,
                depthFormat: projected ? .depth32Float_stencil8 : .invalid,
                blendState: .opaque, sampleCount: 1, hasPassAttachments: projected)
            let pipeline = try XCTUnwrap(state.pipelineDescriptor(
                functions: library.shaderFunctions, orderedPathAccumulation: false))
            let shader = try XCTUnwrap(pipeline.vertexFunction)
            let descriptor = pipeline.vertexDescriptor
            let locations = projected ? [0, 1, 2] : [0, 2]
            XCTAssertEqual(shader.stageInputAttributes.map(\.location).sorted(), locations)
            XCTAssertEqual(descriptor.attributes.map(\.location), locations)
            XCTAssertEqual(descriptor.attributes.map(\.format),
                           projected ? [.float4, .float2, .float4] : [.float2, .float4])
            XCTAssertEqual(descriptor.attributes.map(\.offset),
                           projected ? [0, 16, 24] : [0, 16])
            XCTAssertEqual(descriptor.layouts.map(\.stride), projected ? [40] : [32])
            XCTAssertTrue(descriptor.attributes.allSatisfy { $0.bufferIndex == 0 })
        }
    }

    private func checkNormalizedStores(_ library: RBDefaultLibrary, readsColor: Bool) throws {
        let wide = readsColor && !library.primitiveOutputUsesFloat16
        let sourceOverCases: [(PixelFormat, Int, BlendState)] = [
            (.rgba8Unorm, 1, .premultipliedAlphaBlend),
            (.rgba16Float, 1, .premultipliedAlphaBlend),
            (.rgba16Float, 4, .premultipliedAlphaBlend),
            (.rgba16Float, 1, .alphaBlend),
            (.rgba16Float, 1, .opaque),
            (.bgra8Unorm, 1, .premultipliedAlphaBlend),
            (.bgra8Unorm_srgb, 1, .premultipliedAlphaBlend),
            (.bgra8Unorm, 4, .premultipliedAlphaBlend),
            (.bgra8Unorm, 1, .opaque),
            (.rgba8Unorm, 1, .opaque),
            (.rgba8Unorm, 4, .opaque),
            (.rgba8Unorm_srgb, 1, .opaque),
            (.rgba8Unorm_srgb, 1, .premultipliedAlphaBlend),
            (.rgba8Unorm, 4, .premultipliedAlphaBlend),
            (.rgba8Unorm, 1, .alphaBlend)
        ]
        for (shader, available, inputs): (_Shader, Bool, [Int]) in [
            (.primitiveColor, readsColor, [0]),
            (.primitiveMaskedColor, readsColor, [0, 1]),
            (.primitiveGroup, readsColor, [0]),
            (.primitiveGradientTask, readsColor, [0, 1]),
            (.passPlane, wide, [0]),
            (.layerImage, wide, [0]),
            (.layerSpill, wide, [0, 2])
        ] {
            let functions = try XCTUnwrap(library.shaderFunctions[shader])
            if shader == .primitiveGradientTask {
                let store = try XCTUnwrap(functions.unorm8FragmentFunction)
                XCTAssertEqual(store.colorAttachmentInputIndices.sorted(), [1])
            }
            let over = functions.normalizedSourceOverFragmentFunction
            XCTAssertEqual(over != nil, available, "\(shader)")
            if let over {
                XCTAssertEqual(over.colorAttachmentInputIndices.sorted(), inputs, "\(shader)")
            }
            let floating = functions.floatingSourceOverFragmentFunction
            let floatingOver = wide && (shader == .primitiveColor || shader == .layerSpill)
            XCTAssertEqual(floating != nil, floatingOver, "\(shader)")
            if let floating {
                XCTAssertEqual(floating.colorAttachmentInputIndices.sorted(), inputs, "\(shader)")
            }
            for (format, samples, blend) in sourceOverCases {
                let state = RenderDeviceResources.RenderStateDescriptor(
                    shader: shader, colorFormat: format, depthFormat: .invalid,
                    blendState: blend, sampleCount: samples, hasPassAttachments: true)
                let request = try XCTUnwrap(state.pipelineDescriptor(
                    functions: library.shaderFunctions, orderedPathAccumulation: false))
                let byteColor = format == .rgba8Unorm || format == .bgra8Unorm
                let sourceOver = samples == 1 && blend == .premultipliedAlphaBlend
                let replaced = sourceOver && (available && byteColor || floatingOver && format == .rgba16Float)
                let store = byteColor && samples == 1 && blend == .opaque
                    ? functions.unorm8FragmentFunction : nil
                let function = replaced ? (byteColor ? over : floating) : store ?? functions.fragmentFunction
                XCTAssertEqual(request.fragmentFunction?.functionName, function?.functionName, "\(shader)")
                XCTAssertEqual(request.colorAttachments[0].blendState, replaced ? .opaque : blend)
                if shader == .layerSpill {
                    XCTAssertEqual(request.colorAttachments[2].blendState, .opaque)
                }
            }
        }
        // Only the unfiltered root Image uses the extra destination read.
        for shader: _Shader in [.layerImage, .layerImageMasked, .layerImageFiltered,
                                .layerImageFilteredMasked] {
            let functions = try XCTUnwrap(library.shaderFunctions[shader])
            XCTAssertNil(functions.layerNormalizedSourceOverFragmentFunction)
            if shader != .layerImage {
                XCTAssertNil(functions.normalizedSourceOverFragmentFunction)
            }
        }
        for shader: _Shader in [.pathImageTask, .pathGradientTask] {
            let functions = try XCTUnwrap(library.shaderFunctions[shader])
            let layer = try XCTUnwrap(functions.layerFragmentFunction)
            let over = functions.layerNormalizedSourceOverFragmentFunction
            XCTAssertEqual(layer.colorAttachmentInputIndices.sorted(), [1])
            XCTAssertEqual(over != nil, wide)
            if let over {
                XCTAssertEqual(over.colorAttachmentInputIndices.sorted(), [1, 2])
            }
            // Select the store by the layer's format, independently of the
            // root. Preserve both the coverage reset and the root write mask.
            for (format, samples, blend) in sourceOverCases {
                let state = RenderDeviceResources.RenderStateDescriptor(
                    shader: shader, colorFormat: .rgba16Float, depthFormat: .invalid,
                    blendState: blend, sampleCount: samples, hasPassAttachments: true,
                    layerFormat: format, colorOutput: 2)
                let request = try XCTUnwrap(state.pipelineDescriptor(
                    functions: library.shaderFunctions, orderedPathAccumulation: false))
                let replaced = wide && (format == .rgba8Unorm || format == .bgra8Unorm) &&
                    samples == 1 && blend == .premultipliedAlphaBlend
                XCTAssertEqual(request.fragmentFunction?.functionName,
                               replaced ? over?.functionName : layer.functionName)
                XCTAssertEqual(request.colorAttachments[0].blendState.writeMask, [])
                XCTAssertEqual(request.colorAttachments[1].blendState.writeMask, .green)
                XCTAssertEqual(request.colorAttachments[2].blendState, replaced ? .opaque : blend)
            }
        }
        var replacements: [_Shader] = [
            .blendNormal, .primitiveLinearGradient, .primitiveRadialGradient,
            .primitiveRadial2Gradient, .primitiveConicGradient
        ]
#if os(Windows) || os(Linux) || os(Android)
        replacements.append(contentsOf: [.primitiveRadial2GradientRaster, .primitiveConicGradientRaster])
#endif
        for shader in replacements {
            let functions = try XCTUnwrap(library.shaderFunctions[shader])
            let store = try XCTUnwrap(functions.unorm8FragmentFunction)
            for (format, samples, blend): (PixelFormat, Int, BlendState) in [
                (.rgba8Unorm, 1, .opaque),
                (.bgra8Unorm, 1, .opaque),
                (.rgba16Float, 1, .opaque),
                (.rgba8Unorm_srgb, 1, .opaque),
                (.rgba8Unorm, 4, .opaque),
                (.rgba8Unorm, 1, .premultipliedAlphaBlend)
            ] {
                let state = RenderDeviceResources.RenderStateDescriptor(
                    shader: shader, colorFormat: format, depthFormat: .invalid,
                    blendState: blend, sampleCount: samples)
                let request = try XCTUnwrap(state.pipelineDescriptor(
                    functions: library.shaderFunctions, orderedPathAccumulation: false))
                let replaced = (format == .rgba8Unorm || format == .bgra8Unorm) &&
                    samples == 1 && blend == .opaque
                XCTAssertEqual(request.fragmentFunction?.functionName,
                               replaced ? store.functionName : functions.fragmentFunction?.functionName)
                XCTAssertEqual(request.colorAttachments[0].blendState, blend)
            }
        }
    }
}
