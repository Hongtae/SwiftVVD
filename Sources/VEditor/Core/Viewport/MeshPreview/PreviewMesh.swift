//
//  File: PreviewMesh.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
private import TinyGLTF
import VVD

/// Disposable GPU resources for the sample workspace's embedded GLB.
struct PreviewMesh {
    let mesh: Mesh
    let transform: Matrix4

    static func load(from url: URL, shader: MaterialShaderMap,
                     queue: CommandQueue) throws -> [PreviewMesh] {
        guard url.isFileURL else { throw PreviewError.invalidModel }
        let data = try Data(contentsOf: url)
        return try data.withUnsafeBytes { bytes in
            var model = tg3_model()
            var errors = tg3_error_stack()
            tg3_error_stack_init(&errors)
            defer {
                tg3_model_free(&model)
                tg3_error_stack_free(&errors)
            }
            // Keep both the input and the parser's arena alive until all
            // vertex, index and image data has been copied to owned storage.
            let result = tg3_parse_glb(&model, &errors,
                                       bytes.bindMemory(to: UInt8.self).baseAddress,
                                       UInt64(bytes.count), nil, 0, nil)
            guard result == TG3_OK else { throw PreviewError.invalidModel }
            let source = try PreviewSource(model: model, shader: shader, queue: queue)
            return try source.parts()
        }
    }
}

private enum PreviewError: Error {
    case invalidModel
    case uploadFailed
}

private func element<T>(_ pointer: UnsafePointer<T>?, _ count: UInt32,
                        at index: Int32) throws -> T {
    guard let pointer, index >= 0, index < count else { throw PreviewError.invalidModel }
    return pointer[Int(index)]
}

/// The bundled preview uses one embedded buffer, indexed triangles and
/// a base color texture. It creates no persistent project assets.
private struct PreviewSource {
    let model: tg3_model
    let shader: MaterialShaderMap
    let queue: CommandQueue
    let bytes: UnsafeRawBufferPointer
    let buffer: GPUBuffer

    init(model: tg3_model, shader: MaterialShaderMap, queue: CommandQueue) throws {
        guard model.buffers_count == 1, let data = model.buffers?.pointee.data,
              let start = data.data, let size = Int(exactly: data.count), size > 0 else {
            throw PreviewError.invalidModel
        }
        self.model = model
        self.shader = shader
        self.queue = queue
        bytes = UnsafeRawBufferPointer(start: start, count: size)

        let device = queue.device
        guard let staging = device.makeBuffer(length: size,
                                              storageMode: .shared,
                                              cpuCacheMode: .writeCombined),
              let address = staging.contents(),
              let buffer = device.makeBuffer(length: size,
                                             storageMode: .private,
                                             cpuCacheMode: .defaultCache),
              let commands = queue.makeCommandBuffer(),
              let copy = commands.makeCopyCommandEncoder() else {
            throw PreviewError.uploadFailed
        }
        address.copyMemory(from: start, byteCount: size)
        staging.flush()
        copy.copy(from: staging, sourceOffset: 0, to: buffer, destinationOffset: 0, size: size)
        copy.endEncoding()
        try commands.commit()
        self.buffer = buffer
    }

    func parts() throws -> [PreviewMesh] {
        let scene = try element(model.scenes, model.scenes_count, at: model.default_scene)
        var parts: [PreviewMesh] = []
        var visited = Set<Int32>()

        func visit(_ index: Int32, parent: Matrix4) throws {
            guard visited.insert(index).inserted else { throw PreviewError.invalidModel }
            let node = try element(model.nodes, model.nodes_count, at: index)
            let transform = node.localTransform.concatenating(parent)
            if node.mesh >= 0 {
                let source = try element(model.meshes, model.meshes_count, at: node.mesh)
                for primitive in UnsafeBufferPointer(start: source.primitives,
                                                     count: Int(source.primitives_count)) {
                    let mesh = try makeMesh(primitive)
                    parts.append(PreviewMesh(mesh: mesh, transform: transform))
                }
            }
            for child in UnsafeBufferPointer(start: node.children, count: Int(node.children_count)) {
                try visit(child, parent: transform)
            }
        }

        for root in UnsafeBufferPointer(start: scene.nodes, count: Int(scene.nodes_count)) {
            try visit(root, parent: .identity)
        }
        guard !parts.isEmpty else { throw PreviewError.invalidModel }
        return parts
    }

    private func view(_ index: Int32) throws -> tg3_buffer_view {
        let view = try element(model.buffer_views, model.buffer_views_count, at: index)
        guard view.buffer == 0,
              view.byte_offset <= bytes.count,
              view.byte_length <= UInt64(bytes.count) - view.byte_offset else {
            throw PreviewError.invalidModel
        }
        return view
    }

    private func accessorLayout(_ accessor: tg3_accessor,
                                elementSize: Int) throws -> (offset: Int, stride: Int, count: Int) {
        let view = try view(accessor.buffer_view)
        let stride = view.byte_stride == 0 ? elementSize : Int(view.byte_stride)
        guard accessor.sparse.is_sparse == 0, accessor.count > 0,
              stride >= elementSize, accessor.byte_offset <= view.byte_length else {
            throw PreviewError.invalidModel
        }
        let available = Int(view.byte_length - accessor.byte_offset)
        guard available >= elementSize,
              accessor.count - 1 <= (available - elementSize) / stride else {
            throw PreviewError.invalidModel
        }
        return (Int(view.byte_offset + accessor.byte_offset), stride, Int(accessor.count))
    }

    private func makeMesh(_ primitive: tg3_primitive) throws -> Mesh {
        guard primitive.mode == TG3_MODE_TRIANGLES || primitive.mode == -1 else {
            throw PreviewError.invalidModel
        }
        let mesh = Mesh()
        let attributes = UnsafeBufferPointer(start: primitive.attributes,
                                             count: Int(primitive.attributes_count))
        func bind(_ name: String, semantic: VertexAttributeSemantic, format: VertexFormat) throws {
            guard let attribute = attributes.first(where: { $0.key.string == name }) else {
                throw PreviewError.invalidModel
            }
            let source = try element(model.accessors, model.accessors_count, at: attribute.value)
            guard source.component_type == TG3_COMPONENT_TYPE_FLOAT,
                  source.type == (format == .float3 ? TG3_TYPE_VEC3 : TG3_TYPE_VEC2) else {
                throw PreviewError.invalidModel
            }
            let size = format == .float3 ? MemoryLayout<Float3>.size : MemoryLayout<Float2>.size
            let layout = try accessorLayout(source, elementSize: size)
            if let first = mesh.vertexBuffers.first, first.vertexCount != layout.count {
                throw PreviewError.invalidModel
            }
            let input = Mesh.VertexAttribute(semantic: semantic, format: format,
                                             offset: 0, name: name)
            mesh.vertexBuffers.append(.init(byteOffset: layout.offset,
                                            byteStride: layout.stride,
                                            vertexCount: layout.count,
                                            buffer: buffer,
                                            attributes: [input]))
            if semantic == .position {
                for i in 0..<layout.count {
                    let offset = layout.offset + layout.stride * i
                    let p = bytes.loadUnaligned(fromByteOffset: offset, as: Float3.self)
                    mesh.aabb.expand(Vector3(p))
                }
            }
        }

        try bind("POSITION", semantic: .position, format: .float3)
        try bind("NORMAL", semantic: .normal, format: .float3)
        try bind("TEXCOORD_0", semantic: .textureCoordinates, format: .float2)

        let indices = try element(model.accessors, model.accessors_count, at: primitive.indices)
        guard indices.type == TG3_TYPE_SCALAR else { throw PreviewError.invalidModel }
        let indexSize: Int
        switch indices.component_type {
        case TG3_COMPONENT_TYPE_UNSIGNED_SHORT:
            mesh.indexType = .uint16
            indexSize = 2
        case TG3_COMPONENT_TYPE_UNSIGNED_INT:
            mesh.indexType = .uint32
            indexSize = 4
        default:
            throw PreviewError.invalidModel
        }
        let layout = try accessorLayout(indices, elementSize: indexSize)
        guard layout.stride == indexSize, layout.offset.isMultiple(of: indexSize) else {
            throw PreviewError.invalidModel
        }
        mesh.indexBuffer = buffer
        mesh.indexBufferByteOffset = layout.offset
        mesh.indexCount = layout.count
        mesh.material = try makeMaterial(primitive.material)
        return mesh
    }

    private func makeMaterial(_ index: Int32) throws -> Material {
        let source = try element(model.materials, model.materials_count, at: index)
        let base = source.pbr_metallic_roughness.base_color_texture
        let texture = try element(model.textures, model.textures_count, at: base.index)
        let image = try element(model.images, model.images_count, at: texture.source)
        let view = try view(image.buffer_view)
        let start = Int(view.byte_offset)
        let end = start + Int(view.byte_length)
        let encoded = UnsafeRawBufferPointer(rebasing: bytes[start..<end])
        let descriptor = SamplerDescriptor(addressModeU: .repeat,
                                           addressModeV: .repeat,
                                           addressModeW: .repeat,
                                           minFilter: .linear,
                                           magFilter: .linear,
                                           mipFilter: .nearest,
                                           lodMaxClamp: 256)
        guard let image = Image(data: encoded),
              let color = image.makeTexture(commandQueue: queue),
              let sampler = queue.device.makeSamplerState(descriptor: descriptor) else {
            throw PreviewError.uploadFailed
        }
        let material = Material(shaderMap: shader, name: source.name.string)
        material.cullMode = .none
        material.frontFace = .counterClockwise
        material.attachments[0].blendState = .opaque
        material.properties[.baseColorTexture] = .combinedTextureSampler((texture: color,
                                                                        sampler: sampler))
        return material
    }
}

private extension tg3_str {
    var string: String {
        guard let data else { return "" }
        return String(decoding: UnsafeRawBufferPointer(start: data, count: Int(len)), as: UTF8.self)
    }
}

private extension tg3_node {
    var localTransform: Matrix4 {
        if has_matrix != 0 {
            var result = Matrix4.identity
            withUnsafeBytes(of: matrix) { bytes in
                // glTF's column-major array supplies the rows for VVD's row vectors.
                for (index, value) in bytes.bindMemory(to: Double.self).enumerated() {
                    result[index / 4, index % 4] = Scalar(value)
                }
            }
            return result
        }
        let orientation = Quaternion(rotation.0, rotation.1, rotation.2, rotation.3)
        return AffineTransform3.identity.scaled(by: Vector3(scale))
            .rotated(by: orientation)
            .translated(by: Vector3(translation))
            .matrix4
    }
}
