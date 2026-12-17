//
//  File: RBDefaultLibrary.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

// The portable default library groups immutable shader modules/functions.
// Pipelines, bindings and drawing-target allocations have separate owners.
final class RBDefaultLibrary: Sendable {
    struct ShaderFunctions: Sendable {
        let vertexFunction: VVD.ShaderFunction
        let fragmentFunction: VVD.ShaderFunction?
        var layerFragmentFunction: VVD.ShaderFunction? = nil
        var clearStoreFragmentFunction: VVD.ShaderFunction? = nil
        var layerClearStoreFragmentFunction: VVD.ShaderFunction? = nil
        var unorm8FragmentFunction: VVD.ShaderFunction? = nil
        var layerUnorm8FragmentFunction: VVD.ShaderFunction? = nil
        var normalizedSourceOverFragmentFunction: VVD.ShaderFunction? = nil
        var floatingSourceOverFragmentFunction: VVD.ShaderFunction? = nil
        var layerNormalizedSourceOverFragmentFunction: VVD.ShaderFunction? = nil
    }

    let shaderFunctions: [_Shader: ShaderFunctions]
    let primitiveOutputUsesFloat16: Bool

    private struct LoadError: Error {
        let message: String
    }

    init(device: GraphicsDevice) throws {
        let catalog = try CatalogBuilder(device: device)
        var functions = FunctionTable()
        try catalog.registerVertexAndStrokePrograms(in: &functions)
        try catalog.registerPathAndGlyphTasks(in: &functions)
        try catalog.registerPlaneAndGradientPrograms(in: &functions)
        try catalog.registerPrimitiveColors(in: &functions)
        try catalog.registerPrimitiveCoverage(in: &functions)
        try catalog.registerImages(in: &functions)
        try catalog.registerFilters(in: &functions)
        try catalog.registerLayerPrograms(in: &functions)
        try catalog.registerLayerOutputs(in: &functions)
        try catalog.registerBlends(in: &functions)
        shaderFunctions = functions
        primitiveOutputUsesFloat16 = catalog.primitiveOutputUsesFloat16
    }

    // One loader belongs to one synchronous catalog build. Share immutable
    // modules across entries but select and specialize each function separately.
    private final class ShaderLoader {
        private let device: GraphicsDevice
        private var modules: [String: VVD.ShaderModule] = [:]

        init(device: GraphicsDevice) {
            self.device = device
        }

        func loadModule(_ name: String) throws -> VVD.ShaderModule {
            if let module = modules[name] { return module }
            if let url = Bundle.module.url(forResource: name,
                                           withExtension: "spv",
                                           subdirectory: "SPIRV") {
                do {
                    let d = try Data(contentsOf: url, options: [])
                    if let shader = VVD.SPIRVModule(data: d, name: name), shader.validate() {
                        Log.debug("GraphicsPipeline Shader loaded: \(shader)")
                        if let module = device.makeShaderModule(from: shader) {
                            modules[name] = module
                            return module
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

        func loadShader(_ name: String) throws -> VVD.ShaderFunction {
            let module = try loadModule(name)
            guard let entry = module.functionNames.first,
                  let function = module.makeFunction(name: entry.name, stage: entry.stage) else {
                throw LoadError(message: "Unable to load shader: \(name)")
            }
            return function
        }
    }

    private typealias FunctionTable = [_Shader: ShaderFunctions]

    // Build each logical device's catalog in load order. Later passes add
    // attachment variants to existing entries. Publish only a complete table.
    private struct CatalogBuilder {
        let loader: ShaderLoader
        let vertexFunction: VVD.ShaderFunction
        let projectiveVertexFunction: VVD.ShaderFunction
        let primitiveOutputUsesFloat16: Bool
        let pathMathSuffix: String
        let readsColor: Bool
        var supportsWideSourceOver: Bool { readsColor && !primitiveOutputUsesFloat16 }

        init(device: GraphicsDevice) throws {
            loader = ShaderLoader(device: device)
            vertexFunction = try loader.loadShader("default_vertex.vert")
            projectiveVertexFunction = try loader.loadShader("projective.vert")

            let features = device.features
            primitiveOutputUsesFloat16 = features.isSuperset(of: [
                .float16Arithmetic, .float16InputOutput
            ])
            pathMathSuffix = features.contains(.float32FusedMultiplyAdd) ? "_fused" : ""
            readsColor = features.contains(.colorAttachmentInput)
        }

        private func loadFragmentFunction(_ name: String) throws -> ShaderFunctions {
            ShaderFunctions(vertexFunction: vertexFunction,
                            fragmentFunction: try loader.loadShader(name))
        }

        func registerVertexAndStrokePrograms(in shaderFunctions: inout FunctionTable) throws {
            shaderFunctions[.customPosition] = ShaderFunctions(
                vertexFunction: try loader.loadShader("custom_position.vert"),
                fragmentFunction: nil)
            shaderFunctions[.customLine] = ShaderFunctions(
                vertexFunction: try loader.loadShader("custom_line.vert"),
                fragmentFunction: nil)

            shaderFunctions[.taskCustom] = ShaderFunctions(
                vertexFunction: try loader.loadShader("task_custom.vert"), fragmentFunction: nil)

            // A stencil draw still needs a complete Vulkan pipeline
            // (VUID-VkGraphicsPipelineCreateInfo-None-06573).
            shaderFunctions[.stencil] = ShaderFunctions(
                vertexFunction: try loader.loadShader("stencil.vert"),
                fragmentFunction: try loader.loadShader("stencil.frag"))
            shaderFunctions[.strokeLines] = ShaderFunctions(
                vertexFunction: try loader.loadShader("stroke_lines.vert"),
                fragmentFunction: try loader.loadShader("stroke_lines.frag"))
            shaderFunctions[.strokeJoins] = ShaderFunctions(
                vertexFunction: try loader.loadShader("stroke_joins.vert"),
                fragmentFunction: try loader.loadShader("stroke_joins.frag"))
            shaderFunctions[.strokeLinesSmooth] = ShaderFunctions(
                vertexFunction: try loader.loadShader("stroke_lines.vert"),
                fragmentFunction: try loader.loadShader("stroke_lines_smooth.frag"))
            shaderFunctions[.strokeJoinsSmooth] = ShaderFunctions(
                vertexFunction: try loader.loadShader("stroke_joins.vert"),
                fragmentFunction: try loader.loadShader("stroke_joins_smooth.frag"))
            for (kind, name, smooth) in [(_Shader.strokeLinesTask, "lines", false),
                                        (.strokeJoinsTask, "joins", false),
                                        (.strokeLinesTaskSmooth, "lines", true),
                                        (.strokeJoinsTaskSmooth, "joins", true)] {
                shaderFunctions[kind] = ShaderFunctions(
                    vertexFunction: try loader.loadShader("stroke_\(name)_task.vert"),
                    fragmentFunction: try loader.loadShader("stroke_\(name)_task\(smooth ? "_smooth" : "").frag"))
            }
        }

        func registerPathAndGlyphTasks(in shaderFunctions: inout FunctionTable) throws {
            shaderFunctions[.pathExterior] = ShaderFunctions(
                vertexFunction: try loader.loadShader("path_exterior.vert"),
                fragmentFunction: try loader.loadShader(primitiveOutputUsesFloat16
                    ? "path_exterior\(pathMathSuffix).16.frag" : "path_exterior_accumulate\(pathMathSuffix).frag"))
            shaderFunctions[.pathEdgesTask] = ShaderFunctions(
                vertexFunction: try loader.loadShader("path_edges_task.vert"),
                fragmentFunction: try loader.loadShader("path_edges_task.frag"))
            shaderFunctions[.pathInteriorTask] = ShaderFunctions(
                vertexFunction: try loader.loadShader("path_interior_task.vert"),
                fragmentFunction: try loader.loadShader(primitiveOutputUsesFloat16
                    ? "path_interior_task.16.frag" : "path_interior_accumulate_task.frag"))
            shaderFunctions[.pathExteriorTask] = ShaderFunctions(
                vertexFunction: try loader.loadShader("path_exterior.vert"),
                fragmentFunction: try loader.loadShader(primitiveOutputUsesFloat16
                    ? "path_exterior_task\(pathMathSuffix).16.frag" : "path_exterior_accumulate_task\(pathMathSuffix).frag"))
            shaderFunctions[.pathColorTask] = ShaderFunctions(
                vertexFunction: try loader.loadShader("path_paint_task.vert"),
                fragmentFunction: try loader.loadShader(primitiveOutputUsesFloat16
                    ? "path_color_task.16.frag" : "path_color_task.frag"))
            shaderFunctions[.glyphMaskTask] = ShaderFunctions(
                vertexFunction: try loader.loadShader("glyph_mask_task.vert"),
                fragmentFunction: try loader.loadShader("glyph_mask_task.frag"))
            shaderFunctions[.glyphColorMaskTask] = ShaderFunctions(
                vertexFunction: try loader.loadShader("glyph_mask_task.vert"),
                fragmentFunction: try loader.loadShader("glyph_color_mask_task.frag"))
            shaderFunctions[.glyphColorPlaneTask] = ShaderFunctions(
                vertexFunction: try loader.loadShader("path_paint_task.vert"),
                fragmentFunction: try loader.loadShader("glyph_color_plane_task.frag"))
            for (kind, name) in [(_Shader.glyphCoverageTask, "glyph_coverage_task"),
                                 (.glyphCoverageDepthTask, "glyph_coverage_depth_task"),
                                 (.pathCoverageTask, "path_coverage_task"),
                                 (.pathCoverageDepthTask, "path_coverage_depth_task")] {
                shaderFunctions[kind] = ShaderFunctions(
                    vertexFunction: try loader.loadShader("path_paint_task.vert"),
                    fragmentFunction: try loader.loadShader("\(name).frag"))
            }
            shaderFunctions[.primitiveGradientTask] = ShaderFunctions(
                vertexFunction: try loader.loadShader("primitive_gradient_task.vert"),
                fragmentFunction: try loader.loadShader("primitive_gradient_task.rte16.p16c.frag"))
            shaderFunctions[.pathImageTask] = ShaderFunctions(
                vertexFunction: try loader.loadShader("path_image_task.rte16.vert"),
                fragmentFunction: try loader.loadShader("path_image_task.rte16.frag"))
            shaderFunctions[.pathGradientTask] = ShaderFunctions(
                vertexFunction: try loader.loadShader("path_gradient_task.vert"),
                fragmentFunction: try loader.loadShader("path_gradient_task.frag"))
            shaderFunctions[.pathEvenOddColorTask] = ShaderFunctions(
                vertexFunction: try loader.loadShader("path_paint_task.vert"),
                fragmentFunction: try loader.loadShader(primitiveOutputUsesFloat16
                    ? "path_even_odd_color_task.16.frag" : "path_even_odd_color_task.frag"))
            shaderFunctions[.pathResolve] = ShaderFunctions(
                vertexFunction: try loader.loadShader("path_plane.vert"),
                fragmentFunction: try loader.loadShader("path_resolve.frag"))
        }

        func registerPlaneAndGradientPrograms(in shaderFunctions: inout FunctionTable) throws {
            shaderFunctions[.vertexColor] = try loadFragmentFunction("vertex_color.frag")
            shaderFunctions[.passPlane] = try loadFragmentFunction(primitiveOutputUsesFloat16
                ? "pass_plane.16.frag" : "pass_plane.frag")
            shaderFunctions[.passPlane]?.unorm8FragmentFunction = try loader.loadShader("pass_plane_unorm8.frag")
            if supportsWideSourceOver {
                // Threshold inputs can request this function directly. Other
                // planes select it by the format and blend of the active target.
                let plane = try loadFragmentFunction("pass_plane_source_over.frag")
                shaderFunctions[.passPlaneSourceOver] = plane
                shaderFunctions[.passPlane]?.normalizedSourceOverFragmentFunction = plane.fragmentFunction
                // These paints write the coverage accumulator and a separate
                // color output. Read the layer only when it is the destination.
                shaderFunctions[.pathImageTask]?.layerNormalizedSourceOverFragmentFunction =
                    try loader.loadShader("path_image_task_layer_source_over.rte16.frag")
                shaderFunctions[.pathGradientTask]?.layerNormalizedSourceOverFragmentFunction =
                    try loader.loadShader("path_gradient_task_layer_source_over.frag")
                for (shader, name): (_Shader, String) in [
                    (.pathColorTask, "path_color_task"),
                    (.pathEvenOddColorTask, "path_even_odd_color_task")
                ] {
                    shaderFunctions[shader]?.normalizedSourceOverFragmentFunction =
                        try loader.loadShader("\(name)_source_over.frag")
                    shaderFunctions[shader]?.layerNormalizedSourceOverFragmentFunction =
                        try loader.loadShader("\(name)_layer_source_over.frag")
                }
            }
            shaderFunctions[.vertexColorLinear] = try loadFragmentFunction("vertex_color_linear.frag")
            shaderFunctions[.solidColor] = ShaderFunctions(
                vertexFunction: try loader.loadShader("solid_color.vert"),
                fragmentFunction: try loader.loadShader("solid_color.frag"))
            shaderFunctions[.solidColor]?.unorm8FragmentFunction =
                try loader.loadShader("solid_color_unorm8.frag")
            shaderFunctions[.linearGradient] = try loadFragmentFunction("draw_linear_gradient.frag")
            shaderFunctions[.radialGradient] = try loadFragmentFunction("draw_radial_gradient.frag")
            shaderFunctions[.radial2Gradient] = try loadFragmentFunction("draw_radial2_gradient.frag")
            shaderFunctions[.conicGradient] = try loadFragmentFunction("draw_conic_gradient.frag")
            let primitiveGradientVertex = try loader.loadShader("primitive_gradient.vert")
            for (shader, name, halfName) in [
                (_Shader.primitiveLinearGradient, "primitive_linear_gradient.frag",
                 "primitive_linear_gradient.16.frag"),
                (.primitiveRadialGradient, "primitive_radial_gradient.frag",
                 "primitive_radial_gradient.16.frag"),
                (.primitiveRadial2Gradient, "primitive_radial2_gradient.frag",
                 "primitive_radial2_gradient.16.frag"),
                (.primitiveConicGradient, "primitive_conic_gradient.frag",
                 "primitive_conic_gradient.16.frag")
            ] {
                shaderFunctions[shader] = ShaderFunctions(
                    vertexFunction: primitiveGradientVertex,
                    fragmentFunction: try loader.loadShader(primitiveOutputUsesFloat16 ? halfName : name))
            }
            shaderFunctions[.primitiveLinearGradient]?.unorm8FragmentFunction =
                try loader.loadShader("primitive_linear_gradient_unorm8.frag")
#if os(Windows) || os(Linux) || os(Android)
            for (shader, name) in [(_Shader.primitiveRadial2GradientRaster, "primitive_radial2_gradient_raster"),
                                   (.primitiveConicGradientRaster, "primitive_conic_gradient_raster")] {
                shaderFunctions[shader] = ShaderFunctions(
                    vertexFunction: primitiveGradientVertex,
                    fragmentFunction: try loader.loadShader(primitiveOutputUsesFloat16 ? "\(name).16.frag" : "\(name).frag"))
            }
#endif
        }

        func registerPrimitiveColors(in shaderFunctions: inout FunctionTable) throws {
            shaderFunctions[.planeColor] = try loadFragmentFunction(primitiveOutputUsesFloat16
                ? "plane_color.16.frag" : "plane_color.frag")
            if supportsWideSourceOver {
                shaderFunctions[.planeColor]?.clearStoreFragmentFunction =
                    try loader.loadShader("plane_color_clear_store.frag")
            }
            shaderFunctions[.pathBlendColorTask] = ShaderFunctions(
                vertexFunction: try loader.loadShader("path_paint_task.vert"),
                fragmentFunction: try loader.loadShader(primitiveOutputUsesFloat16
                    ? "path_blend_color_task_half.rte16.frag" : "path_blend_color_task.frag"))
            shaderFunctions[.primitiveBlendGradientTask] = ShaderFunctions(
                vertexFunction: try loader.loadShader("primitive_gradient_task.vert"),
                fragmentFunction: try loader.loadShader(primitiveOutputUsesFloat16
                    ? "primitive_blend_gradient_task_half.rte16.p16c.frag" : "primitive_blend_gradient_task.rte16.p16c.frag"))
            shaderFunctions[.pathBlendGradientTask] = ShaderFunctions(
                vertexFunction: try loader.loadShader("path_gradient_task.vert"),
                fragmentFunction: try loader.loadShader(primitiveOutputUsesFloat16
                    ? "path_blend_gradient_task_half.rte16.frag" : "path_blend_gradient_task.frag"))
            shaderFunctions[.pathBlendImageTask] = ShaderFunctions(
                vertexFunction: try loader.loadShader("path_image_task.rte16.vert"),
                fragmentFunction: try loader.loadShader(primitiveOutputUsesFloat16
                    ? "path_blend_image_task_half.rte16.frag" : "path_blend_image_task.frag"))
            shaderFunctions[.primitiveColor] = try loadFragmentFunction(primitiveOutputUsesFloat16
                ? "primitive_color.16.rte16.p16c.frag" : "primitive_color.rte16.p16c.frag")
            if !primitiveOutputUsesFloat16 {
                shaderFunctions[.primitiveColor]?.unorm8FragmentFunction =
                    try loader.loadShader("primitive_color_unorm8.rte16.p16c.frag")
            }
            shaderFunctions[.primitiveColorHard] = try loadFragmentFunction(primitiveOutputUsesFloat16
                ? "primitive_color_hard.16.rte16.p16c.frag" : "primitive_color_hard.rte16.p16c.frag")
            shaderFunctions[.primitiveColorHardAxis] = try loadFragmentFunction(primitiveOutputUsesFloat16
                ? "primitive_color_hard_axis.16.rte16.p16c.frag" : "primitive_color_hard_axis.rte16.p16c.frag")
            shaderFunctions[.primitiveColorStroke] = try loadFragmentFunction(primitiveOutputUsesFloat16
                ? "primitive_color_stroke.16.rte16.p16c.frag" : "primitive_color_stroke.rte16.p16c.frag")
            shaderFunctions[.primitiveColorInverse] = try loadFragmentFunction(primitiveOutputUsesFloat16
                ? "primitive_color_inverse.16.rte16.p16c.frag" : "primitive_color_inverse.rte16.p16c.frag")
            shaderFunctions[.primitiveInverseRect] = try loadFragmentFunction(primitiveOutputUsesFloat16
                ? "primitive_inverse_rect.16.frag" : "primitive_inverse_rect.frag")
        }

        func registerPrimitiveCoverage(in shaderFunctions: inout FunctionTable) throws {
            for (shader, name, halfName) in [
                (_Shader.primitiveMaskedColor, "primitive_masked_color.rte16.p16c.frag",
                 "primitive_masked_color.16.rte16.p16c.frag"),
                (.primitiveBlendColor, "primitive_blend_color.rte16.p16c.frag",
                 "primitive_blend_color_half.rte16.p16c.frag"),
                (.primitiveMaskedBlendColor, "primitive_masked_blend_color.rte16.p16c.frag",
                 "primitive_masked_blend_color_half.rte16.p16c.frag"),
                (.primitiveCoverage, "primitive_coverage.rte16.p16c.frag",
                 "primitive_coverage.16.rte16.p16c.frag"),
                (.primitiveCoverageInverse, "primitive_coverage_inverse.rte16.p16c.frag",
                 "primitive_coverage_inverse.16.rte16.p16c.frag"),
                (.imageMaskCoverage, "image_mask_coverage.frag",
                 "image_mask_coverage.16.frag"),
                (.primitiveCoverageDepth, "primitive_coverage_depth.rte16.p16c.frag",
                 "primitive_coverage_depth.16.rte16.p16c.frag"),
                (.primitiveCoverageInverseDepth, "primitive_coverage_inverse_depth.rte16.p16c.frag",
                 "primitive_coverage_inverse_depth.16.rte16.p16c.frag"),
                (.imageMaskCoverageDepth, "image_mask_coverage_depth.frag",
                 "image_mask_coverage_depth.16.frag"),
                (.imageMaskFilteredCoverage, "image_mask_filtered_coverage.rte16.frag",
                 "image_mask_filtered_coverage.16.rte16.frag"),
                (.imageMaskFilteredCoverageDepth, "image_mask_filtered_coverage_depth.rte16.frag",
                 "image_mask_filtered_coverage_depth.16.rte16.frag"),
                (.taskImage, "task_image.rte16.p16c.frag",
                 "task_image.16.rte16.p16c.frag"),
                (.taskBlendImage, "task_blend_image.rte16.frag",
                 "task_blend_image_half.rte16.frag"),
                (.taskImageCoverage, "task_image_coverage.rte16.p16c.frag",
                 "task_image_coverage.16.rte16.p16c.frag"),
                (.imageCoverageMask, "image_coverage_mask.frag",
                 "image_coverage_mask.16.frag"),
                (.taskImageCoverageDepth, "task_image_coverage_depth.rte16.p16c.frag",
                 "task_image_coverage_depth.16.rte16.p16c.frag")
            ] {
                shaderFunctions[shader] = try loadFragmentFunction(primitiveOutputUsesFloat16 ? halfName : name)
            }
            for (shader, name, halfName) in [
                (_Shader.planeScalarColor, "plane_scalar_color.frag",
                 "plane_scalar_color.16.frag"),
                (.primitiveScalarColor, "primitive_scalar_color.rte16.p16c.frag",
                 "primitive_scalar_color.16.rte16.p16c.frag"),
                (.primitiveScalarColorHard, "primitive_scalar_color_hard.rte16.p16c.frag",
                 "primitive_scalar_color_hard.16.rte16.p16c.frag"),
                (.primitiveMaskedScalarColor, "primitive_masked_scalar_color.rte16.p16c.frag",
                 "primitive_masked_scalar_color.16.rte16.p16c.frag")
            ] {
                shaderFunctions[shader] = try loadFragmentFunction(primitiveOutputUsesFloat16 ? halfName : name)
            }
            shaderFunctions[.primitiveGroup] = try loadFragmentFunction(primitiveOutputUsesFloat16
                ? "primitive_group.16.frag" : "primitive_group.frag")
            if readsColor {
                shaderFunctions[.primitiveGroup]?.normalizedSourceOverFragmentFunction =
                    try loader.loadShader("primitive_group_source_over.frag")
                shaderFunctions[.primitiveGradientTask]?.normalizedSourceOverFragmentFunction =
                    try loader.loadShader("primitive_gradient_task_source_over.rte16.p16c.frag")
                // A clip can replace an integral scissor with coverage. Blend
                // both forms of the fill identically even with native half output.
                shaderFunctions[.primitiveColor]?.normalizedSourceOverFragmentFunction =
                    try loader.loadShader("primitive_color_source_over.rte16.p16c.frag")
                shaderFunctions[.primitiveMaskedColor]?.normalizedSourceOverFragmentFunction =
                    try loader.loadShader("primitive_masked_color_source_over.rte16.p16c.frag")
            }
        }

        func registerImages(in shaderFunctions: inout FunctionTable) throws {
            // Quantize only a single-sample UNORM8 replacement. Blending and
            // floating-point targets still consume the original Half result.
            let image = try loader.loadModule("draw_image.frag")
            let normalized = ShaderFunctionConstantValue(type: .uint,
                data: withUnsafeBytes(of: UInt32(1)) { Data($0) }, index: 0, size: MemoryLayout<UInt32>.size)
            guard let entry = image.functionNames.first,
                  let sample = image.makeFunction(name: entry.name, stage: entry.stage),
                  let store = image.makeFunction(name: entry.name, stage: entry.stage,
                                                 constantValues: [normalized]) else {
                throw LoadError(message: "Unable to load shader: draw_image.frag")
            }
            shaderFunctions[.image] = ShaderFunctions(vertexFunction: vertexFunction,
                                                       fragmentFunction: sample,
                                                       unorm8FragmentFunction: store)
            shaderFunctions[.imageQuadratic] = try loadFragmentFunction("draw_image_quadratic.wout.frag")
            shaderFunctions[.imageAlpha] = try loadFragmentFunction("draw_image_alpha.frag")
            shaderFunctions[.imagePrimitive] = try loadFragmentFunction("primitive_image.rte16.wout.frag")
            shaderFunctions[.imagePrimitive]?.unorm8FragmentFunction =
                try loader.loadShader("primitive_image_unorm8.rte16.frag")
            shaderFunctions[.taskImage]?.unorm8FragmentFunction =
                try loader.loadShader("task_image_unorm8.rte16.p16c.frag")
            if supportsWideSourceOver {
                shaderFunctions[.taskImage]?.layerClearStoreFragmentFunction =
                    try loader.loadShader("task_image_layer_clear_store.rte16.frag")
                shaderFunctions[.taskImage]?.normalizedSourceOverFragmentFunction =
                    try loader.loadShader("task_image_source_over.rte16.p16c.frag")
                shaderFunctions[.imagePrimitive]?.normalizedSourceOverFragmentFunction =
                    try loader.loadShader("primitive_image_source_over.rte16.frag")
            }
            shaderFunctions[.imagePrimitiveBlend] = try loadFragmentFunction("primitive_image_blend.rte16.wout.frag")
            shaderFunctions[.imagePrimitiveQuadratic] = try loadFragmentFunction("primitive_image_quadratic.rte16.wout.frag")
            shaderFunctions[.imagePrimitiveBlendQuadratic] = try loadFragmentFunction("primitive_image_blend_quadratic.rte16.wout.frag")
            shaderFunctions[.imageClipInverse] = try loadFragmentFunction("clip_image_inverse.frag")
            shaderFunctions[.tiledImage] = try loadFragmentFunction("draw_tiled_image.frag")
            shaderFunctions[.tiledImagePrimitive] = ShaderFunctions(
                vertexFunction: try loader.loadShader("primitive_image_line.vert"),
                fragmentFunction: try loader.loadShader("primitive_image_line.frag"))
            shaderFunctions[.tiledImageCapsule] = ShaderFunctions(
                vertexFunction: try loader.loadShader("primitive_image_line.vert"),
                fragmentFunction: try loader.loadShader("primitive_image_capsule.frag"))
            shaderFunctions[.resizableImage] = try loadFragmentFunction(
                "draw_resizable_image.frag")
            shaderFunctions[.projectiveImage] = ShaderFunctions(
                vertexFunction: projectiveVertexFunction,
                fragmentFunction: try loader.loadShader("draw_image.frag")
            )
            shaderFunctions[.rcImage] = try loadFragmentFunction("draw_r8_opacity_image.frag")
            shaderFunctions[.resolveMask] = try loadFragmentFunction("resolve_mask.frag")
        }

        func registerFilters(in shaderFunctions: inout FunctionTable) throws {
            shaderFunctions[.filterProjectionTransform] = try loadFragmentFunction("filter_projection_transform.frag")
            shaderFunctions[.filterColorMatrix] = try loadFragmentFunction("filter_color_matrix.wout.frag")
            shaderFunctions[.filterColorMatrixLinear] = try loadFragmentFunction("filter_color_matrix_linear.wout.frag")
            shaderFunctions[.filterColorMatrixNormalized] = try loadFragmentFunction("filter_color_matrix_normalized.frag")
            shaderFunctions[.filterLayerColorMatrix] = try loadFragmentFunction("filter_layer_color_matrix.rte16.frag")
            shaderFunctions[.filterColorMatrixLinearNormalized] = try loadFragmentFunction("filter_color_matrix_linear_normalized.frag")
            shaderFunctions[.applyMaskUnorm8] = try loadFragmentFunction("apply_mask_unorm8.frag")
            shaderFunctions[.applyMaskHalf] = try loadFragmentFunction("apply_mask_half.frag")
            shaderFunctions[.filterAlphaThreshold] = try loadFragmentFunction("filter_alpha_threshold.p16c.frag")
            shaderFunctions[.filterBlur] = try loadFragmentFunction("filter_blur.frag")
            shaderFunctions[.taskBlur] = try loadFragmentFunction("task_blur.rte16.p16c.frag")
            shaderFunctions[.taskBlurResample] = try loadFragmentFunction("task_blur_resample.rte16.p16c.frag")
            shaderFunctions[.imageLevel] = try loadFragmentFunction("image_level.p16c.frag")
            shaderFunctions[.textureCopy] = try loadFragmentFunction("texture_copy.p16c.frag")
            shaderFunctions[.taskColorMatrix] = try loadFragmentFunction("task_color_matrix.rte16.frag")
            shaderFunctions[.taskResolveAlpha] = try loadFragmentFunction("task_resolve_alpha.rte16.p16c.frag")
            shaderFunctions[.layerImage] = try loadFragmentFunction("layer_image.rte16.p16c.frag")
            shaderFunctions[.layerImageMasked] = try loadFragmentFunction("layer_image_masked.rte16.p16c.frag")
            shaderFunctions[.layerImageFiltered] = try loadFragmentFunction("layer_image_filtered.rte16.p16c.frag")
            shaderFunctions[.layerImageFilteredMasked] = try loadFragmentFunction("layer_image_filtered_masked.rte16.p16c.frag")
            shaderFunctions[.filterSrgbToLinear] = try loadFragmentFunction("filter_srgb_to_linear.frag")
            shaderFunctions[.filterLinearToSrgb] = try loadFragmentFunction("filter_linear_to_srgb.frag")
            shaderFunctions[.filterResolveLinear] =
                try loadFragmentFunction("filter_resolve_linear.frag")
        }

        func registerLayerPrograms(in shaderFunctions: inout FunctionTable) throws {
            shaderFunctions[.layerPlane] = try loadFragmentFunction(
                "layer_plane.frag")
            if readsColor {
                shaderFunctions[.layerPlane]?.clearStoreFragmentFunction =
                    try loader.loadShader("layer_plane_clear_store.frag")
            }
            shaderFunctions[.layerThreshold] = try loadFragmentFunction(
                "layer_threshold.p16c.frag")
            shaderFunctions[.layerSpill] = try loadFragmentFunction(primitiveOutputUsesFloat16
                ? "layer_spill.16.frag" : "layer_spill.frag")
            if supportsWideSourceOver {
                // A stored layer can return through a textured image or an
                // inline spill. Both paths composite after applying opacity.
                shaderFunctions[.layerImage]?.normalizedSourceOverFragmentFunction =
                    try loader.loadShader("layer_image_source_over.rte16.p16c.frag")
                shaderFunctions[.layerSpill]?.normalizedSourceOverFragmentFunction =
                    try loader.loadShader("layer_spill_source_over.frag")
                // A wide fragment output changes the precision of a blend
                // into a floating attachment even for exact Half inputs.
                shaderFunctions[.primitiveColor]?.floatingSourceOverFragmentFunction =
                    try loader.loadShader("primitive_color_float_source_over.rte16.p16c.frag")
                shaderFunctions[.layerSpill]?.floatingSourceOverFragmentFunction =
                    try loader.loadShader("layer_spill_float_source_over.frag")
            }
            shaderFunctions[.layerSpillBlend] = try loadFragmentFunction("layer_spill_blend.rte16.frag")
            shaderFunctions[.layerSpillBlendMasked] = try loadFragmentFunction("layer_spill_blend_masked.rte16.frag")
            shaderFunctions[.layerSpillMasked] = try loadFragmentFunction(primitiveOutputUsesFloat16
                ? "layer_spill_masked.16.frag" : "layer_spill_masked.frag")
        }

        func registerLayerOutputs(in shaderFunctions: inout FunctionTable) throws {
            // Color output is part of the pipeline identity. Coverage-only
            // functions keep attachment one regardless of the current layer.
            if supportsWideSourceOver {
                shaderFunctions[.primitiveEllipseLayer] = ShaderFunctions(
                    vertexFunction: vertexFunction, fragmentFunction: nil,
                    layerFragmentFunction: try loader.loadShader("primitive_ellipse_layer.frag"))
            }
            for (shader, name, halfName) in [
                (_Shader.primitiveColor, "primitive_color_layer.rte16.p16c.frag",
                 "primitive_color_layer.16.rte16.p16c.frag"),
                (.primitiveColorHard, "primitive_color_hard_layer.rte16.p16c.frag",
                 "primitive_color_hard_layer.16.rte16.p16c.frag"),
                (.primitiveColorStroke, "primitive_color_stroke_layer.rte16.p16c.frag",
                 "primitive_color_stroke_layer.16.rte16.p16c.frag"),
                (.primitiveColorInverse, "primitive_color_inverse_layer.rte16.p16c.frag",
                 "primitive_color_inverse_layer.16.rte16.p16c.frag"),
                (.primitiveMaskedColor, "primitive_masked_color_layer.rte16.p16c.frag",
                 "primitive_masked_color_layer.16.rte16.p16c.frag"),
                (.taskImage, "task_image_layer.rte16.frag",
                 "task_image_layer.16.rte16.frag"),
                (.pathColorTask, "path_color_task_layer.frag",
                 "path_color_task_layer.16.frag"),
                (.glyphColorMaskTask, "glyph_color_mask_task_layer.frag",
                 "glyph_color_mask_task_layer.frag"),
                (.glyphColorPlaneTask, "glyph_color_plane_task_layer.frag",
                 "glyph_color_plane_task_layer.frag"),
                (.pathEvenOddColorTask, "path_even_odd_color_task_layer.frag",
                 "path_even_odd_color_task_layer.16.frag"),
                (.pathBlendColorTask, "path_blend_color_task_layer.frag",
                 "path_blend_color_task_layer_half.rte16.frag"),
                (.primitiveGradientTask, "primitive_gradient_task_layer.rte16.p16c.frag",
                 "primitive_gradient_task_layer.rte16.p16c.frag"),
                (.pathGradientTask, "path_gradient_task_layer.frag",
                 "path_gradient_task_layer.frag"),
                (.pathImageTask, "path_image_task_layer.rte16.frag",
                 "path_image_task_layer.rte16.frag"),
                (.taskColorMatrix, "task_color_matrix_layer.rte16.frag",
                 "task_color_matrix_layer.rte16.frag"),
                (.layerImage, "layer_image_layer.rte16.p16c.frag",
                 "layer_image_layer.rte16.p16c.frag"),
                (.layerImageMasked, "layer_image_masked_layer.rte16.p16c.frag",
                 "layer_image_masked_layer.rte16.p16c.frag"),
                (.layerImageFiltered, "layer_image_filtered_layer.rte16.p16c.frag",
                 "layer_image_filtered_layer.rte16.p16c.frag"),
                (.layerImageFilteredMasked, "layer_image_filtered_masked_layer.rte16.p16c.frag",
                 "layer_image_filtered_masked_layer.rte16.p16c.frag")
            ] {
                shaderFunctions[shader]?.layerFragmentFunction = try loader.loadShader(
                    primitiveOutputUsesFloat16 ? halfName : name)
            }

            if readsColor {
                shaderFunctions[.primitiveMaskedColor]?.layerClearStoreFragmentFunction =
                    try loader.loadShader("primitive_masked_color_layer_clear_store.rte16.p16c.frag")
                shaderFunctions[.taskColorMatrix]?.unorm8FragmentFunction =
                    try loader.loadShader("task_color_matrix_unorm8.rte16.frag")
                shaderFunctions[.taskColorMatrix]?.layerUnorm8FragmentFunction =
                    try loader.loadShader("task_color_matrix_layer_unorm8.rte16.frag")
            }

            shaderFunctions[.textureThreshold] = ShaderFunctions(vertexFunction: vertexFunction,
                fragmentFunction: try loader.loadShader("texture_threshold.p16c.frag"),
                layerFragmentFunction: try loader.loadShader("texture_threshold_layer.p16c.frag"))

            shaderFunctions[.textureThresholdMasked] = ShaderFunctions(vertexFunction: vertexFunction,
                fragmentFunction: try loader.loadShader("texture_threshold_masked.p16c.frag"),
                layerFragmentFunction: try loader.loadShader("texture_threshold_masked_layer.p16c.frag"))

            shaderFunctions[.taskThreshold] = ShaderFunctions(vertexFunction: vertexFunction,
                fragmentFunction: try loader.loadShader("task_threshold.p16c.frag"),
                layerFragmentFunction: try loader.loadShader("layer_threshold.p16c.frag"))
            shaderFunctions[.taskThresholdNeighbors] = ShaderFunctions(vertexFunction: vertexFunction,
                fragmentFunction: try loader.loadShader("task_threshold_neighbors.p16c.frag"),
                layerFragmentFunction: try loader.loadShader("inline_threshold.p16c.frag"))
        }

        func registerBlends(in shaderFunctions: inout FunctionTable) throws {
            shaderFunctions[.blendNormal] = try loadFragmentFunction("blend_normal.frag")
            shaderFunctions[.blendNormal]?.unorm8FragmentFunction =
                try loader.loadShader("blend_normal_unorm8.frag")
            shaderFunctions[.blendNormalExtended] = try loadFragmentFunction("blend_normal_extended.frag")
            shaderFunctions[.blendNormalNormalized] = try loadFragmentFunction("blend_normal_normalized.frag")
            shaderFunctions[.blendNormalZeroAlpha] = try loadFragmentFunction("blend_normal_zero_alpha.frag")
            shaderFunctions[.blendZeroSource] = try loadFragmentFunction("blend_zero_source.frag")
            shaderFunctions[.blendMultiply] = try loadFragmentFunction("blend_multiply.frag")
            shaderFunctions[.blendScreen] = try loadFragmentFunction("blend_screen.frag")
            shaderFunctions[.blendOverlay] = try loadFragmentFunction("blend_overlay.frag")
            shaderFunctions[.blendDarken] = try loadFragmentFunction("blend_darken.frag")
            shaderFunctions[.blendLighten] = try loadFragmentFunction("blend_lighten.frag")
            shaderFunctions[.blendColorDodge] = try loadFragmentFunction("blend_color_dodge.wout.frag")
            shaderFunctions[.blendGradientCoverage] = try loadFragmentFunction("blend_gradient_coverage.frag")
            shaderFunctions[.blendColorBurn] = try loadFragmentFunction("blend_color_burn.wout.frag")
            shaderFunctions[.blendSoftLight] = try loadFragmentFunction("blend_soft_light.wout.frag")
            shaderFunctions[.blendHardLight] = try loadFragmentFunction("blend_hard_light.frag")
            shaderFunctions[.blendDifference] = try loadFragmentFunction("blend_difference.frag")
            shaderFunctions[.blendExclusion] = try loadFragmentFunction("blend_exclusion.frag")
            shaderFunctions[.blendHue] = try loadFragmentFunction("blend_hue.frag")
            shaderFunctions[.blendSaturation] = try loadFragmentFunction("blend_saturation.wout.frag")
            shaderFunctions[.blendColor] = try loadFragmentFunction("blend_color.frag")
            shaderFunctions[.blendLuminosity] = try loadFragmentFunction("blend_luminosity.frag")
            shaderFunctions[.blendClear] = try loadFragmentFunction("blend_clear.frag")
            shaderFunctions[.blendCopy] = try loadFragmentFunction("blend_copy.frag")
            shaderFunctions[.blendCopy]?.unorm8FragmentFunction =
                try loader.loadShader("blend_copy_unorm8.frag")
            shaderFunctions[.blendSourceIn] = try loadFragmentFunction("blend_source_in.frag")
            shaderFunctions[.blendSourceOut] = try loadFragmentFunction("blend_source_out.frag")
            shaderFunctions[.blendSourceAtop] = try loadFragmentFunction("blend_source_atop.wout.frag")
            shaderFunctions[.blendDestinationOver] = try loadFragmentFunction("blend_destination_over.wout.frag")
            shaderFunctions[.blendDestinationIn] = try loadFragmentFunction("blend_destination_in.frag")
            shaderFunctions[.blendDestinationOut] = try loadFragmentFunction("blend_destination_out.frag")
            shaderFunctions[.blendDestinationAtop] = try loadFragmentFunction("blend_destination_atop.frag")
            shaderFunctions[.blendXor] = try loadFragmentFunction("blend_xor.frag")
            shaderFunctions[.blendPlusDarker] = try loadFragmentFunction("blend_plus_darker.wout.frag")
            shaderFunctions[.blendPlusLighter] = try loadFragmentFunction("blend_plus_lighter.wout.frag")
        }
    }
}
