//
//  File: GridRenderer.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

/// Owned by a single viewport's render loop. All frames use the same
/// graphics queue as the host window, including when reusing the target.
struct GridRenderer: Sendable {
    enum Failure: Error {
        case missingRenderQueue
        case missingShader(String)
        case invalidPipeline
        case targetAllocation
        case commandEncoding
    }

    private static let format = PixelFormat.rgba8Unorm
    private let queue: CommandQueue
    private let pipeline: RenderPipelineState
    private var target: Texture?

    init(context: GraphicsDeviceContext) throws {
        guard let queue = context.renderQueue() else { throw Failure.missingRenderQueue }
        self.queue = queue

        func function(_ name: String, stage: ShaderStage) throws -> ShaderFunction {
            guard let url = Bundle.module.url(forResource: name,
                                              withExtension: "spv",
                                              subdirectory: "Shaders"),
                  let module = SPIRVModule(data: try Data(contentsOf: url), name: name),
                  let shader = context.device.makeShaderModule(from: module),
                  let entry = shader.makeFunction(name: "main", stage: stage) else {
                throw Failure.missingShader(name)
            }
            return entry
        }

        let descriptor = RenderPipelineDescriptor(
            vertexFunction: try function("viewport_grid.vert", stage: .vertex),
            fragmentFunction: try function("viewport_grid.frag", stage: .fragment),
            colorAttachments: [.init(index: 0, pixelFormat: Self.format, blendState: .opaque)],
            primitiveTopology: .triangleStrip
        )
        guard let pipeline = context.device.makeRenderPipelineState(descriptor: descriptor) else {
            throw Failure.invalidPipeline
        }
        self.pipeline = pipeline
    }

    mutating func render(camera: ViewportCamera, size: ViewportSize) async throws -> Texture {
        let surface: Texture
        if let target, target.width == size.width, target.height == size.height {
            surface = target
        } else {
            let descriptor = TextureDescriptor(textureType: .type2D,
                                               pixelFormat: Self.format,
                                               width: size.width,
                                               height: size.height,
                                               usage: [.renderTarget, .sampled, .copySource])
            guard let texture = queue.device.makeTexture(descriptor: descriptor) else {
                throw Failure.targetAllocation
            }
            surface = texture
        }

        let color = RenderPassColorAttachmentDescriptor(
            renderTarget: surface,
            loadAction: .clear,
            storeAction: .store,
            clearColor: AnyColor(0.076, 0.096, 0.129, colorSpace: SRGB.descriptor)
        )
        let pass = RenderPassDescriptor(colorAttachments: [color])
        guard let buffer = queue.makeCommandBuffer(),
              let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else {
            throw Failure.commandEncoding
        }

        // Four row vectors in memory are the four columns of the shader's
        // transposed matrix. The shader multiplies it by a column vector.
        let transform = camera.viewProjection(for: size)
        var constants = [Float]()
        constants.reserveCapacity(17)
        for row in 0..<4 {
            for column in 0..<4 {
                constants.append(Float(transform[row, column]))
            }
        }
        constants.append(Float(size.width) / Float(size.points.width))
        encoder.setRenderPipelineState(pipeline)
        encoder.setCullMode(.none)
        encoder.pushConstant(stages: .vertex, offset: 0, data: constants.withUnsafeBytes { Data($0) })
        encoder.draw(vertexStart: 0, vertexCount: 4, instanceCount: 1, baseInstance: 0)
        encoder.endEncoding()

        // A rejected submission never calls the handler. A successful
        // submission can still fail during execution.
        try await withCheckedThrowingContinuation { (completion: CheckedContinuation<Void, Error>) in
            buffer.addCompletedHandler { _, error in
                if let error {
                    completion.resume(throwing: error)
                } else {
                    completion.resume()
                }
            }
            do {
                try buffer.commit()
            } catch {
                completion.resume(throwing: error)
            }
        }
        surface.markContentChanged()
        target = surface
        return surface
    }
}
