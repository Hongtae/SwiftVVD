//
//  File: RenderBackend+Coverage.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

extension RenderBackend {
    func makeSourceCoverage(_ coverage: GraphicsContext.SourceCoverage,
                            antialiased: Bool, coordinates: DrawingCoordinates) -> Texture? {
        let transform = coordinates.transform
        let viewport = coordinates.viewport
        let contentOffset = coordinates.contentOffset
        let contentScaleFactor = coordinates.contentScaleFactor
        let stencilRequired: Bool
        switch coverage {
        case .fill, .stroke, .rectangles: stencilRequired = true
        default: stencilRequired = false
        }
        guard let texture = commandBuffer.device.makeTexture(descriptor: TextureDescriptor(
            textureType: .type2D, pixelFormat: .rgba8Unorm,
            width: renderTargets.width, height: renderTargets.height,
            usage: [.renderTarget, .sampled])),
            let pass = beginRenderPass(viewport: viewport, renderTarget: texture,
                loadAction: .clear, clearColor: .clear,
                useStencil: stencilRequired, useMSAA: antialiased) else { return nil }
        defer { pass.end() }

        var stencil: _Stencil = .ignore
        switch coverage {
        case .viewport:
            break
        case let .fill(path, style, scissor, _):
            if let scissor { pass.encoder.setScissorRect(scissor) }
            guard encodeStencilPathFillCommand(renderPass: pass, path: path, coordinates: coordinates) else { return nil }
            stencil = style.isEOFilled ? .testEven : .testNonZero
        case let .stroke(path, style, _):
            guard encodeStencilPathStrokeCommand(renderPass: pass, path: path, style: style, coordinates: coordinates) else { return nil }
            stencil = .testNonZero
        case let .rectangles(rectangles, transform):
            var path = Path()
            for rect in rectangles { path.addPath(Path(rect), transform: transform) }
            guard encodeStencilPathFillCommand(renderPass: pass, path: path, coordinates: coordinates) else { return nil }
            stencil = .testNonZero
        case let .primitive(value, coversMesh, includesPlaneAlpha):
            var primitive = value
            primitive.color = SIMD4(repeating: 1)
            if includesPlaneAlpha {
                let pixels = transform
                    .concatenating(CGAffineTransform(translationX: contentOffset.x, y: contentOffset.y))
                    .concatenating(CGAffineTransform(scaleX: contentScaleFactor, y: contentScaleFactor))
                    .concatenating(CGAffineTransform(translationX: viewport.minX, y: viewport.minY))
                if let lowering = primitive.lowering(pixelTransform: pixels, clipBounds: viewport),
                   lowering.kind == 1 {
                    primitive.color = SIMD4(repeating: lowering.alpha)
                }
            }
            // A hard stroked primitive replaces its entire mesh domain,
            // including the transparent hole and exterior padding. Smooth
            // distance coverage retains those uncovered pixels independently
            // of the source paint's alpha.
            let smoothStroke = primitive.isAntialiased && primitive.blurRadius == 0
            // Line widths lower to filled capsules/rectangles, without an
            // interior stroke hole. Only retained shape strokes use this mesh.
            let requiresMesh = coversMesh || (primitive.strokeLine == nil &&
                primitive.strokeWidth > 0 && !smoothStroke)
            guard encodePrimitive(renderPass: pass, primitive: primitive,
                                  transform: transform, blendState: .opaque,
                                  mayDiscardAlpha: false,
                                  coversMesh: requiresMesh, coordinates: coordinates).succeeded else { return nil }
            return texture
        case let .glyphs(batches, vertices, scissor):
            if let scissor { pass.encoder.setScissorRect(scissor) }
            for (batch, vertices) in zip(batches, vertices) {
                let coverage = vertices.map { _Vertex(position: $0.position,
                    texcoord: $0.texcoord, color: (1, 1, 1, 1)) }
                guard encodeDrawCommand(renderPass: pass, shader: .rcImage, stencil: .ignore,
                    vertices: coverage, texture: batch.texture, blendState: .alphaBlend) else { return nil }
            }
            return texture
        case let .quads(batches, scissor):
            if let scissor { pass.encoder.setScissorRect(scissor) }
            for vertices in batches {
                let vertices = vertices.map { _Vertex(position: $0.position,
                    texcoord: (0, 0), color: (1, 1, 1, 1)) }
                guard encodeDrawCommand(renderPass: pass, shader: .vertexColor, stencil: .ignore,
                    vertices: vertices, texture: nil, blendState: .opaque) else { return nil }
            }
            return texture
        }
        let vertices = [Float2(-1, -1), Float2(-1, 1), Float2(1, -1),
                        Float2(1, -1), Float2(-1, 1), Float2(1, 1)].map {
            _Vertex(position: $0, texcoord: (0, 0), color: (1, 1, 1, 1))
        }
        guard encodeDrawCommand(renderPass: pass, shader: .vertexColor, stencil: stencil,
            vertices: vertices, texture: nil, blendState: .opaque) else { return nil }
        if case let .fill(_, _, scissor, _) = coverage,
           !endSourcePass(pass, scissor: scissor, target: texture) { return nil }
        return texture
    }
}
