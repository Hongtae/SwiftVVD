//
//  File: ViewportCompositor.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

struct ViewportRenderContext {
    let queue: CommandQueue
    let colorFormat: PixelFormat
    let depthFormat: PixelFormat
}

/// One worker owns the render pass, its attachments and all prepared draws.
/// Nodes can encode into this pass but never clear or submit it themselves.
final class ViewportCompositor {
    enum Failure: Error {
        case missingRenderQueue
        case missingShader(String)
        case invalidPipeline
        case targetAllocation
        case commandEncoding
    }

    private let queue: CommandQueue
    private let colorFormat = PixelFormat.rgba8Unorm
    private var target: Texture?
    private var depth: Texture?
    private var depthState: DepthStencilState?
    private var content: ViewportGroup?
    private var draws: [(drawable: any ViewportDrawable, model: Matrix4)] = []
    private(set) var home = ViewportCamera()

    init(context: GraphicsDeviceContext) throws {
        guard let queue = context.renderQueue() else { throw Failure.missingRenderQueue }
        self.queue = queue
    }

    private func prepare(_ group: ViewportGroup) throws {
        guard group != content else { return }
        let useDepth = group.items.count > 1 || group.items.contains { $0.renderer.needsDepth }
        let context = ViewportRenderContext(queue: queue,
                                            colorFormat: colorFormat,
                                            depthFormat: useDepth ? .depth32Float : .invalid)
        var reusable: [AnyHashable: any ViewportDrawable] = [:]
        if let content, useDepth == (depthState != nil) {
            for (item, draw) in zip(content.items, draws) {
                reusable[item.renderer.key] = draw.drawable
            }
        }

        var bounds = AABB()
        let prepared = try group.items.map { item in
            let key = item.renderer.key
            let drawable = try reusable[key] ?? item.renderer.makeDrawable(in: context)
            reusable[key] = drawable
            let model = item.transform.matrix4
            let box = drawable.bounds.applying(model)
            if !box.isNull {
                bounds.expand(box.min, box.max)
            }
            return (drawable: drawable, model: model)
        }

        if useDepth {
            if depthState == nil {
                let descriptor = DepthStencilDescriptor(depthCompareFunction: .lessEqual,
                                                         isDepthWriteEnabled: true)
                guard let state = queue.device.makeDepthStencilState(descriptor: descriptor) else {
                    throw Failure.invalidPipeline
                }
                depthState = state
            }
        } else {
            depthState = nil
            depth = nil
        }
        content = group
        draws = prepared
        home = ViewportCamera(framing: bounds)
    }

    private func makePass(size: ViewportSize) throws -> RenderPassDescriptor {
        if target?.width != size.width || target?.height != size.height {
            let descriptor = TextureDescriptor(textureType: .type2D,
                                               pixelFormat: colorFormat,
                                               width: size.width,
                                               height: size.height,
                                               usage: [.renderTarget, .sampled, .copySource])
            guard let texture = queue.device.makeTexture(descriptor: descriptor) else {
                throw Failure.targetAllocation
            }
            target = texture
            depth = nil
        }
        let color = RenderPassColorAttachmentDescriptor(
            renderTarget: target,
            loadAction: .clear,
            storeAction: .store,
            clearColor: AnyColor(0.076, 0.096, 0.129, colorSpace: SRGB.descriptor)
        )
        var pass = RenderPassDescriptor(colorAttachments: [color])
        if depthState != nil {
            if depth == nil {
                depth = queue.device.makeTransientRenderTarget(type: .type2D,
                                                                pixelFormat: .depth32Float,
                                                                width: size.width,
                                                                height: size.height,
                                                                depth: 1)
            }
            guard let depth else { throw Failure.targetAllocation }
            pass.depthStencilAttachment = .init(renderTarget: depth,
                                                 loadAction: .clear,
                                                 storeAction: .dontCare)
        }
        return pass
    }

    nonisolated(nonsending)
    func render(_ group: ViewportGroup, camera: ViewportCamera?, size: ViewportSize,
                shading: ViewportShading = .lit) async throws -> Texture {
        try prepare(group)
        try Task.checkCancellation()
        let pass = try makePass(size: size)
        guard let target, let buffer = queue.makeCommandBuffer(),
              let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else {
            throw Failure.commandEncoding
        }
        do {
            defer { encoder.endEncoding() }
            let camera = camera ?? home
            var scene = SceneState(view: camera.view, projection: camera.projection(for: size), model: .identity)
            if let depthState {
                encoder.setDepthStencilState(depthState)
            }
            for draw in draws {
                scene.model = draw.model
                try draw.drawable.draw(encoder: encoder, scene: scene, size: size, shading: shading)
            }
        }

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
        target.markContentChanged()
        return target
    }
}
