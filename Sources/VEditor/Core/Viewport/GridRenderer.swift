//
//  File: GridRenderer.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

struct GridRenderer: ViewportRenderer {
    let columns: Int
    let rows: Int

    init(_ columns: Int, _ rows: Int) {
        self.columns = columns
        self.rows = rows
    }

    var label: String { "\(columns) × \(rows) grid" }
    var needsDepth: Bool { false }

    func makeDrawable(in context: ViewportRenderContext) throws -> any ViewportDrawable {
        try GridDrawable(grid: self, context: context)
    }
}

private struct GridDrawable: ViewportDrawable {
    private let grid: GridRenderer
    private let pipeline: RenderPipelineState

    init(grid: GridRenderer, context: ViewportRenderContext) throws {
        self.grid = grid
        let device = context.queue.device

        func function(_ name: String, stage: ShaderStage) throws -> ShaderFunction {
            guard let url = Bundle.module.url(forResource: name,
                                              withExtension: "spv",
                                              subdirectory: "Shaders"),
                  let module = SPIRVModule(data: try Data(contentsOf: url), name: name),
                  let shader = device.makeShaderModule(from: module),
                  let entry = shader.makeFunction(name: "main", stage: stage) else {
                throw ViewportCompositor.Failure.missingShader(name)
            }
            return entry
        }

        let descriptor = RenderPipelineDescriptor(
            vertexFunction: try function("viewport_grid.vert", stage: .vertex),
            fragmentFunction: try function("viewport_grid.frag", stage: .fragment),
            colorAttachments: [.init(index: 0, pixelFormat: context.colorFormat, blendState: .opaque)],
            depthStencilAttachmentPixelFormat: context.depthFormat,
            primitiveTopology: .triangleStrip
        )
        guard let pipeline = device.makeRenderPipelineState(descriptor: descriptor) else {
            throw ViewportCompositor.Failure.invalidPipeline
        }
        self.pipeline = pipeline
    }

    func draw(encoder: RenderCommandEncoder, scene: SceneState,
              size: ViewportSize, shading: ViewportShading) throws {
        guard grid.columns > 0, grid.rows > 0 else { return }
        // Four row vectors in memory are the four columns of the shader's
        // transposed matrix. The shader multiplies it by a column vector.
        let transform = scene.model.concatenating(scene.view.matrix4)
            .concatenating(scene.projection.matrix)
        var constants = [Float]()
        constants.reserveCapacity(19)
        for row in 0..<4 {
            for column in 0..<4 {
                constants.append(Float(transform[row, column]))
            }
        }
        constants.append(Float(size.width) / Float(size.points.width))
        constants.append(Float(grid.columns) * 0.5)
        constants.append(Float(grid.rows) * 0.5)
        encoder.setRenderPipelineState(pipeline)
        encoder.setCullMode(.none)
        encoder.pushConstant(stages: .vertex, offset: 0, data: constants.withUnsafeBytes { Data($0) })
        encoder.draw(vertexStart: 0, vertexCount: 4, instanceCount: 1, baseInstance: 0)
    }
}
