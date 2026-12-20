//
//  File: MeshRenderer.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

struct MeshRenderer: ViewportRenderer {
    let url: URL
    var label: String { url.lastPathComponent }
    var supportsShading: Bool { true }

    func makeDrawable(in context: ViewportRenderContext) throws -> any ViewportDrawable {
        try MeshDrawable(url: url, context: context)
    }
}

private struct MeshDrawable: ViewportDrawable {
    private let parts: [PreviewMesh]
    let bounds: AABB

    init(url: URL, context: ViewportRenderContext) throws {
        let device = context.queue.device
        func function(_ name: String, stage: ShaderStage) throws -> MaterialShaderMap.Function {
            guard let url = Bundle.module.url(forResource: name,
                                              withExtension: "spv",
                                              subdirectory: "MeshPreview"),
                  let module = SPIRVModule(data: try Data(contentsOf: url), name: name),
                  module.validate(),
                  let entry = module.functions.first(where: { $0.name == "main" && $0.stage == stage }),
                  let shader = device.makeShaderModule(from: module),
                  let function = shader.makeFunction(name: entry.name, stage: stage) else {
                throw ViewportCompositor.Failure.missingShader(name)
            }
            let descriptors = entry.declaredDescriptors.map { module.descriptors[$0] }
            return MaterialShaderMap.Function(function: function, descriptors: descriptors)
        }

        let shader = MaterialShaderMap(
            functions: [try function("preview_mesh.vert", stage: .vertex),
                        try function("preview_mesh.frag", stage: .fragment)],
            resourceSemantics: [
                .location(set: 0, binding: 1, offset: 0): .material(.baseColorTexture),
                .pushConstant(offset: 0): .uniform(.modelViewProjectionMatrix),
            ],
            inputAttributeSemantics: [0: .position, 1: .normal, 2: .textureCoordinates]
        )
        parts = try PreviewMesh.load(from: url, shader: shader, queue: context.queue)
        var bounds = AABB()
        for part in parts {
            let mesh = part.mesh
            guard let material = mesh.material, !material.attachments.isEmpty else {
                throw ViewportCompositor.Failure.invalidPipeline
            }
            material.attachments[0].format = context.colorFormat
            material.depthFormat = context.depthFormat
            guard mesh.buildPipelineState(device: device),
                  mesh.initResources(device: device, bufferPolicy: .singleBuffer) else {
                throw ViewportCompositor.Failure.invalidPipeline
            }
            let box = mesh.aabb.applying(part.transform)
            if !box.isNull {
                bounds.expand(box.min, box.max)
            }
        }
        self.bounds = bounds
    }

    // The key light stays above and to the left of the camera.
    private static let keyLight = Vector4(Vector3(-1, 1, 1).normalized(), 0.7)

    func draw(encoder: RenderCommandEncoder, scene: SceneState,
              size: ViewportSize, shading: ViewportShading) throws {
        var state = scene
        for part in parts {
            guard let material = part.mesh.material else {
                throw ViewportCompositor.Failure.commandEncoding
            }
            state.model = part.transform.concatenating(scene.model)
            let model = AffineTransform3(matrix4: state.model).matrix3
            let normal = shading == .lit
                ? model.concatenating(scene.view.matrix3).inverted()?.transposed() : nil
            // A collapsed axis has no inverse. Keep the base color visible.
            let light = normal == nil ? Vector4.zero : Self.keyLight
            let basis = normal ?? .identity

            // Each row occupies one 16-byte column in the shader's mat3.
            let columns = (Vector4(basis.row1, 0).float4,
                           Vector4(basis.row2, 0).float4,
                           Vector4(basis.row3, 0).float4)
            material.userDefinedProperties[.pushConstant(offset: 64)] =
                withUnsafeBytes(of: columns) { MaterialProperty.data($0) }
            material.userDefinedProperties[.pushConstant(offset: 112)] = .vector(light)
            part.mesh.updateShadingProperties(sceneState: state)
            guard part.mesh.encodeRenderCommand(encoder: encoder) else {
                throw ViewportCompositor.Failure.commandEncoding
            }
        }
    }
}
