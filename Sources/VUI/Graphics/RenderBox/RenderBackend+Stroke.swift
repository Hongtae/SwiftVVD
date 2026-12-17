//
//  File: RenderBackend+Stroke.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

extension RenderBackend {
    enum SmoothStrokePaint {
        case color(Float4)
        case gradient(GradientPaint, GraphicsContext.GradientGeometry)
        case constantGradient([_Vertex])
    }

    func makeSmoothStrokeCoverage(points: [RBStroke.LinePoint], lineCap: CGLineCap,
                                  coordinates: DrawingCoordinates) -> Texture? {
        guard let mask = commandBuffer.device.makeTexture(descriptor: TextureDescriptor(
            textureType: .type2D, pixelFormat: .r16Float,
            width: renderTargets.width, height: renderTargets.height,
            usage: [.renderTarget, .sampled])),
            let pass = beginRenderPass(viewport: coordinates.viewport, renderTarget: mask,
                loadAction: .clear, clearColor: .clear, useStencil: false, useMSAA: false)
        else { return nil }
        let encoded = encodeAnalyticStroke(renderPass: pass, points: points,
            lineCap: lineCap, smooth: true, coordinates: coordinates)
        pass.end()
        return encoded ? mask : nil
    }

    func paintSmoothStroke(mask: Texture, paint: SmoothStrokePaint,
                           coordinates: DrawingCoordinates, scissor: ScissorRect?) -> Bool {
        let viewport = coordinates.viewport
        if case let .color(tint) = paint {
            guard let pass = beginRenderPass(viewport: viewport,
                renderTarget: renderTargets.source, loadAction: .clear,
                clearColor: .clear, useStencil: false, useMSAA: false) else { return false }
            if let scissor { pass.encoder.setScissorRect(scissor) }
            // Coverage supplies alpha; the blend premultiplies straight tint once.
            let vertices: [_Vertex] = [
                .init(position: (-1, 1), texcoord: (0, 0), color: tint),
                .init(position: (-1, -1), texcoord: (0, 1), color: tint),
                .init(position: (1, 1), texcoord: (1, 0), color: tint),
                .init(position: (1, 1), texcoord: (1, 0), color: tint),
                .init(position: (-1, -1), texcoord: (0, 1), color: tint),
                .init(position: (1, -1), texcoord: (1, 1), color: tint)
            ]
            let encoded = encodeDrawCommand(renderPass: pass, shader: .rcImage,
                stencil: .ignore, vertices: vertices, texture: mask, blendState: .alphaBlend)
            pass.end()
            return encoded
        }
        // Keep paint separate from overlapping line/join coverage. Quantize the
        // covered paint only after multiplication in the Half target.
        guard let texture = commandBuffer.device.makeTexture(descriptor: TextureDescriptor(
            textureType: .type2D, pixelFormat: .rgba16Float,
            width: renderTargets.width, height: renderTargets.height,
            usage: [.renderTarget, .sampled])),
            let input = beginRenderPass(viewport: viewport, renderTarget: texture,
                loadAction: .clear, clearColor: .clear, useStencil: false, useMSAA: false)
        else { return false }
        let painted: Bool
        switch paint {
        case let .gradient(value, geometry):
            painted = encodeGradient(renderPass: input, paint: value, geometry: geometry,
                stencil: .ignore, blendState: .opaque, bounds: .null, coordinates: coordinates) == .encoded
        case let .constantGradient(vertices):
            painted = encodeDrawCommand(renderPass: input, shader: .solidColor, stencil: .ignore,
                vertices: vertices, texture: nil, blendState: .opaque)
        case .color:
            preconditionFailure("Solid stroke paint uses its direct coverage pass.")
        }
        input.end()
        guard painted, let pass = beginRenderPass(viewport: viewport,
            renderTarget: renderTargets.source, loadAction: .clear,
            clearColor: .clear, useStencil: false, useMSAA: false) else { return false }
        if let scissor { pass.encoder.setScissorRect(scissor) }
        let encoded = encodeBlendTexturesCommand(renderPass: pass, source: texture,
            backdrop: mask, textureFrame: viewport,
            shader: .applyMaskHalf, color: BackendColor.white.float4)
        pass.end()
        return encoded
    }

    func analyticStrokePoints(_ path: Path, style: StrokeStyle,
                              smooth: Bool = false,
                              coordinates: DrawingCoordinates) -> [RBStroke.LinePoint]? {
        let transform = coordinates.transform
        let viewTransform = coordinates.viewTransform
        let viewport = coordinates.viewport
        let contentOffset = coordinates.contentOffset
        let contentScaleFactor = coordinates.contentScaleFactor
        if smooth {
            guard [CGFloat(1), 2].contains(contentScaleFactor),
                  transform.a.isFinite, transform.a > 0, transform.d == transform.a,
                  transform.b == 0, transform.c == 0,
                  transform.tx == 0, transform.ty == 0, contentOffset == .zero else { return nil }
            let bounds: CGRect?
            if style.dash.isEmpty {
                bounds = nil
            } else {
                bounds = CGRect(x: 0, y: 0,
                    width: CGFloat(renderTargets.width) / (transform.a * contentScaleFactor),
                    height: CGFloat(renderTargets.height) / (transform.a * contentScaleFactor))
            }
            return RBStroke.polyline(path, style: style, nonlinear: true,
                                     pixelScale: Float(transform.a * contentScaleFactor),
                                     dashBounds: bounds)
        }
        guard contentScaleFactor == 1,
              transform.a == 1, transform.b == 0,
              transform.c == 0, transform.d == 1,
              viewport.width.isFinite, viewport.height.isFinite,
              viewport.width > 0, viewport.height > 0 else { return nil }
        let pixelBasis = transform.concatenating(viewTransform).concatenating(RBAffineTransform.clipToPixels(in: viewport))
        guard pixelBasis.a == 1, pixelBasis.b == 0,
              pixelBasis.c == 0, pixelBasis.d == 1,
              pixelBasis.tx.isFinite, pixelBasis.ty.isFinite else { return nil }
        let offset = SIMD2(Float(pixelBasis.tx - viewport.minX),
                           Float(pixelBasis.ty - viewport.minY))
        return RBStroke.polyline(path, style: style, offset: offset)
    }

    func encodeAnalyticStroke(renderPass: RenderCommandPass,
                              points: [RBStroke.LinePoint], lineCap: CGLineCap,
                              smooth: Bool = false,
                              coordinates: DrawingCoordinates) -> Bool {
        let transform = coordinates.transform
        let viewTransform = coordinates.viewTransform
        let viewport = coordinates.viewport
        let contentScaleFactor = coordinates.contentScaleFactor
        guard renderPass.sampleCount == 1, points.count >= 4,
              let depth = depthStencilState(smooth ? .ignore : .makeStroke),
              let linesState = pipeline(for: renderPass,
                                        shader: smooth ? .strokeLinesSmooth : .strokeLines,
                                        blendState: smooth ? .lighten : BlendState(writeMask: [])) else { return false }
        let hasJoins = points.contains { $0.join == 0 || $0.join == 2 || $0.join == -2 }
        let joinsState = hasJoins ? pipeline(for: renderPass,
                                             shader: smooth ? .strokeJoinsSmooth : .strokeJoins,
                                             blendState: smooth ? .lighten : BlendState(writeMask: [])) : nil
        guard !hasJoins || joinsState != nil else { return false }
        func packed(_ point: RBStroke.LinePoint) -> SIMD4<Float> {
            SIMD4(point.position.x, point.position.y, point.radius, Float(point.join))
        }
        let lines = (0..<(points.count - 3)).map { index in
            StrokeInstance(previous: packed(points[index]), anchor: packed(points[index + 1]),
                           next: packed(points[index + 2]), following: packed(points[index + 3]))
        }
        let joins = hasJoins ? (0..<(points.count - 2)).map { index in
            StrokeInstance(previous: packed(points[index]), anchor: packed(points[index + 1]),
                           next: packed(points[index + 2]), following: .zero)
        } : []
        let joinBuffer = hasJoins ? upload(joins) : nil
        guard !hasJoins || joinBuffer != nil,
              let lineBuffer = upload(lines) else { return false }
        let frame = renderFrame
        let indexBuffer = frame.device.indexRegions[2]
        _ = frame.bufferID(indexBuffer.resource)
        let cap: UInt32 = lineCap == .butt ? 2 : (lineCap == .square ? 1 : 0)
        let basis = transform.concatenating(viewTransform)
        let stroke: (Float2, Float2, Float2, Float, UInt32) = smooth ? (
            (Float(basis.a), Float(basis.b)), (Float(basis.c), Float(basis.d)),
            (Float(basis.tx), Float(basis.ty)), Float(1 / (transform.a * contentScaleFactor)), cap) : (
            (Float(2 / viewport.width), 0), (0, Float(-2 / viewport.height)), (-1, 1), 1, cap)
        let constants = (stroke, SIMD4(Float(viewport.width), Float(viewport.height),
                                       Float(viewport.minX), Float(viewport.minY)))
        let encoder = renderPass.encoder
        encoder.setDepthStencilState(depth)
        encoder.setCullMode(.none)
        encoder.setRenderPipelineState(linesState)
        func pushConstants() {
            withUnsafeBytes(of: constants) {
                // Both pipeline stages declare the same globals block.
                // Overlapping push constant ranges must be updated together.
                encoder.pushConstant(stages: [.vertex, .fragment], offset: 0, data: $0)
            }
        }
        pushConstants()
        encoder.setVertexBuffer(lineBuffer.buffer, offset: lineBuffer.offset, index: 0)
        encoder.drawIndexed(indexCount: 4, indexType: .uint16,
                            indexBuffer: indexBuffer.buffer, indexBufferOffset: indexBuffer.offset,
                            instanceCount: lines.count, baseVertex: 0, baseInstance: 0)
        if let joinsState, let joinBuffer {
            encoder.setRenderPipelineState(joinsState)
            pushConstants()
            encoder.setVertexBuffer(joinBuffer.buffer, offset: joinBuffer.offset, index: 0)
            encoder.drawIndexed(indexCount: 4, indexType: .uint16,
                                indexBuffer: indexBuffer.buffer, indexBufferOffset: indexBuffer.offset,
                                instanceCount: joins.count, baseVertex: 0, baseInstance: 0)
        }
        return true
    }

    func encodeStencilPathStrokeCommand(renderPass: RenderCommandPass,
                                        path: Path,
                                        style: StrokeStyle,
                                        coordinates: DrawingCoordinates) -> Bool {
        if renderPass.sampleCount == 1, let points = analyticStrokePoints(path, style: style, coordinates: coordinates) {
            return encodeAnalyticStroke(renderPass: renderPass, points: points, lineCap: style.lineCap, coordinates: coordinates)
        }
        return encodeTessellatedPathStrokeCommand(renderPass: renderPass, path: path, style: style, coordinates: coordinates)
    }

    func encodeTessellatedPathStrokeCommand(renderPass: RenderCommandPass,
                                           path: Path,
                                           style: StrokeStyle,
                                           coordinates: DrawingCoordinates) -> Bool {
        if path.isEmpty { return false }
        if style.lineWidth < .ulpOfOne { return false }

        // Stroke lengths are in user space. Apply the effective pixel density
        // before choosing dash visibility and round cap/join tessellation.
        let pixelScale = coordinates.userToDeviceScale
        guard pixelScale.isFinite, pixelScale > 0 else { return false }
        let transform = coordinates.transform.concatenating(coordinates.viewTransform)
        var geometry = StencilPathStrokeGeometryBuilder(
            style: style, pixelScale: pixelScale, transform: transform)
        // Upload copies the vertices. Return the borrowed CPU capacity on every exit.
        pathGeometryScratch.swapVertices(with: &geometry.vertices)
        defer { pathGeometryScratch.swapVertices(with: &geometry.vertices) }
        geometry.tessellate(path)
        guard geometry.vertices.count >= 3 else { return false }

        guard let vertexBuffer = self.upload(geometry.vertices) else {
            Log.err("GraphicsContext error: _makeBuffer failed.")
            return false
        }

        guard let pipelineState = pipeline(for: renderPass,
                                           shader: .stencil,
                                           blendState: BlendState(writeMask: [])) else {
            Log.err("GraphicsContext error: deviceResources.renderState failed.")
            return false
        }
        guard let depthState = depthStencilState(.makeStroke) else {
            Log.err("GraphicsContext error: deviceResources.depthStencilState failed.")
            return false
        }

        let encoder = renderPass.encoder

        encoder.setRenderPipelineState(pipelineState)
        encoder.setDepthStencilState(depthState)

        // Reflections reverse the stroke triangles after conversion to clip space.
        let determinant = transform.a * transform.d - transform.b * transform.c
        encoder.setCullMode(determinant > 0 ? .front : .back)
        encoder.setVertexBuffer(
            vertexBuffer.buffer,
            offset: vertexBuffer.offset,
            index: 0
        )
        encoder.draw(vertexStart: 0,
                     vertexCount: geometry.vertices.count,
                     instanceCount: 1,
                     baseInstance: 0)
        return true
    }
}
