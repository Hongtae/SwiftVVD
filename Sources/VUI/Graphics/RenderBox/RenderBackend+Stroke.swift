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
        switch paint {
        case let .gradient(value, geometry):
            encodeGradient(renderPass: input, paint: value, geometry: geometry,
                stencil: .ignore, blendState: .opaque, bounds: .null, coordinates: coordinates)
        case let .constantGradient(vertices):
            encodeDrawCommand(renderPass: input, shader: .solidColor, stencil: .ignore,
                vertices: vertices, texture: nil, blendState: .opaque)
        case .color:
            preconditionFailure("Solid stroke paint uses its direct coverage pass.")
        }
        input.end()
        guard let pass = beginRenderPass(viewport: viewport,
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
        let pixelBasis = transform.concatenating(viewTransform).concatenating(
            CGAffineTransform(a: viewport.width * 0.5, b: 0,
                              c: 0, d: -viewport.height * 0.5,
                              tx: viewport.midX, ty: viewport.midY))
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
              let depth = deviceResources.depthStencilState(smooth ? .ignore : .makeStroke),
              let linesState = deviceResources.renderState(frame: renderFrame,
                shader: smooth ? .strokeLinesSmooth : .strokeLines, colorFormat: renderPass.colorFormat,
                depthFormat: renderPass.depthFormat,
                blendState: smooth ? .lighten : BlendState(writeMask: []),
                sampleCount: 1) else { return false }
        let hasJoins = points.contains { $0.join == 0 || $0.join == 2 || $0.join == -2 }
        let joinsState = hasJoins ? deviceResources.renderState(frame: renderFrame,
                shader: smooth ? .strokeJoinsSmooth : .strokeJoins, colorFormat: renderPass.colorFormat,
                depthFormat: renderPass.depthFormat,
                blendState: smooth ? .lighten : BlendState(writeMask: []),
                sampleCount: 1) : nil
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
        let joinBuffer = hasJoins ? uploadBufferArena.copy(joins) : nil
        guard !hasJoins || joinBuffer != nil,
              let lineBuffer = uploadBufferArena.copy(lines) else { return false }
        let frame = renderFrame
        let indexBuffer = frame.device.indexRegions[2]
        _ = frame.bufferID(indexBuffer.resource)
        let cap: UInt32 = lineCap == .butt ? 2 : (lineCap == .square ? 1 : 0)
        let basis = transform.concatenating(viewTransform)
        let constants: (Float2, Float2, Float2, Float, UInt32) = smooth ? (
            (Float(basis.a), Float(basis.b)), (Float(basis.c), Float(basis.d)),
            (Float(basis.tx), Float(basis.ty)), Float(1 / (transform.a * contentScaleFactor)), cap) : (
            (Float(2 / viewport.width), 0), (0, Float(-2 / viewport.height)), (-1, 1), 1, cap)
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
        let minVisibleDashes = 1.0 / pixelScale

        let lineWidth = style.lineWidth
        let halfWidth = lineWidth * 0.5
        let roundSegments = max(2, lineWidth * pixelScale)

        let dash = style.dash.map { $0.magnitude }
        let numDashes = dash.count
        let dashPatternLength = dash.reduce(0, +)
//        let dashesLength = stride(from: 0, to: dash.count, by: 2).map { dash[$0] }.reduce(0, +)
//        let gapsLength = stride(from: 1, to: dash.count, by: 2).map { dash[$0] }.reduce(0, +)

        let dashLength = { index in dash[index % numDashes] }
        let dashAvailable = (numDashes > 0 && (dashPatternLength / CGFloat(numDashes)) >= minVisibleDashes)

        var dashIndex: Int = 0      // even: dash, odd: gap
        var dashRemain: CGFloat = 0 // remaining length of the current dash(gap)
        if dash.isEmpty == false && dashPatternLength > .ulpOfOne {
            let fullCycleLength = dash.count.isMultiple(of: 2)
                ? dashPatternLength
                : dashPatternLength * 2
            var phase = style.dashPhase.truncatingRemainder(dividingBy: fullCycleLength)
            if phase < 0 { phase += fullCycleLength }
            dashRemain = dashLength(dashIndex)
            if phase > .ulpOfOne {
                while phase > dashRemain {
                    dashIndex += 1
                    dashRemain += dashLength(dashIndex)
                }
                dashRemain -= phase
            }
            while dashRemain < .ulpOfOne
                && !(dashIndex % 2 == 0
                    && style.dash[dashIndex % numDashes] == 0)
            {
                dashIndex += 1
                dashRemain += dashLength(dashIndex)
            }
        }
        let _initialDashIndex = dashIndex
        let _initialDashRemain = dashRemain
        let resetDashPhase = {
            dashIndex = _initialDashIndex
            dashRemain = _initialDashRemain
        }
        let continuesPaintedDash = {
            !dashAvailable || (dashIndex % 2 == 0 && dashRemain > .ulpOfOne)
        }

        var vertexData: [Float2] = []
        // Borrow only CPU capacity; all exits return it after any upload has copied the bytes.
        pathGeometryScratch.swapVertices(with: &vertexData)
        vertexData.removeAll(keepingCapacity: true)
        defer { pathGeometryScratch.swapVertices(with: &vertexData) }

        let transform = coordinates.transform.concatenating(coordinates.viewTransform)
        let drawLineSegment = { (start: CGPoint, end: CGPoint, dir0: CGPoint, dir1: CGPoint) in
            let t0 = CGAffineTransform(a: dir0.x, b: dir0.y,
                                       c: -lineWidth * dir0.y,
                                       d: lineWidth * dir0.x,
                                       tx: start.x, ty: start.y)

            let t1 = CGAffineTransform(a: dir1.x, b: dir1.y,
                                       c: -lineWidth * dir1.y,
                                       d: lineWidth * dir1.x,
                                       tx: end.x, ty: end.y)

            let p0 = Vector2(0, -0.5).applying(t0).applying(transform).float2
            let p1 = Vector2(0, -0.5).applying(t1).applying(transform).float2
            let p2 = Vector2(0,  0.5).applying(t0).applying(transform).float2
            let p3 = Vector2(0,  0.5).applying(t1).applying(transform).float2

            vertexData.append(p2)
            vertexData.append(p0)
            vertexData.append(p3)
            vertexData.append(p3)
            vertexData.append(p0)
            vertexData.append(p1)
        }

        let addStrokeCap = { (p: CGPoint, d: CGPoint) in
            switch style.lineCap {
            case .round:
                let trans = CGAffineTransform(a: d.x, b: d.y,
                                              c: -d.y, d: d.x,
                                              tx: p.x, ty: p.y)
                    .concatenating(transform)

                let step = CGFloat.pi / roundSegments
                var progress = CGFloat.zero

                let center = Vector2(p).applying(transform)
                var pt0 = Vector2(0, -halfWidth).applying(trans)
                while progress < .pi {
                    let pt1 = Vector2(0, -halfWidth).applying(
                            CGAffineTransform(rotationAngle: progress)
                                .concatenating(trans))

                    vertexData.append(center.float2)
                    vertexData.append(pt0.float2)
                    vertexData.append(pt1.float2)
                    pt0 = pt1
                    progress += step
                }
                let pt1 = Vector2(0, halfWidth).applying(trans)
                vertexData.append(center.float2)
                vertexData.append(pt0.float2)
                vertexData.append(pt1.float2)
            case .square:
                let trans = CGAffineTransform(a: lineWidth * d.x,
                                              b: lineWidth * d.y,
                                              c: lineWidth * -d.y,
                                              d: lineWidth * d.x,
                                              tx: p.x, ty: p.y)
                    .concatenating(transform)

                let p0 = Vector2(0.0,  0.5).applying(trans).float2
                let p1 = Vector2(0.0, -0.5).applying(trans).float2
                let p2 = Vector2(0.5,  0.5).applying(trans).float2
                let p3 = Vector2(0.5, -0.5).applying(trans).float2
                vertexData.append(p0)
                vertexData.append(p1)
                vertexData.append(p2)
                vertexData.append(p2)
                vertexData.append(p1)
                vertexData.append(p3)
            default:
                return
            }
        }

        let addStrokeLine = { (p0: CGPoint, p1: CGPoint, d0: CGPoint, d1: CGPoint) in
            let d = p1 - p0
            let length = d.magnitude
            if length < .ulpOfOne { return }
            if dashAvailable {
                var drawn: CGFloat = 0
                var start = p0
                var dir0 = d0
                var drawLineCap = false
                while drawn < length {

                    while dashRemain < .ulpOfOne {
                        // A zero-length painted dash still has two caps. Keep
                        // it at the current point before advancing to its gap.
                        if dashIndex % 2 == 0
                            && style.dash[dashIndex % numDashes] == 0
                        {
                            addStrokeCap(start, -dir0)
                            addStrokeCap(start, dir0)
                        }
                        dashIndex += 1
                        dashRemain += dashLength(dashIndex)
                        drawLineCap = true
                    }

                    let remains = length - drawn
                    let len = min(remains, dashRemain)

                    if len > .ulpOfOne {
                        let t = (drawn + len) / length
                        let end = lerp(p0, p1, t)
                        let dir1 = lerp(d0, d1, t)

                        if dashIndex % 2 == 0 {
                            if drawLineCap {
                                addStrokeCap(start, -dir1)
                                drawLineCap = false
                            }
                            drawLineSegment(start, end, dir0, dir1)
                            if len == dashRemain {
                                addStrokeCap(end, dir1)
                            }
                        }
                        start = end
                        dir0 = dir1
                    }
                    drawn += len
                    dashRemain -= len
                }
            } else {
                drawLineSegment(p0, p1, d0, d1)
            }
        }
        let addStrokeJoin = { (p: CGPoint, dir0: CGPoint, dir1: CGPoint) in

            if 1.0 - CGPoint.dot(dir0, dir1) < .ulpOfOne { return }
            // Normalization can leave parallel forward tangents just below
            // unit length. They still have no join; intersecting their offset
            // lines would divide by a zero cross product.
            if dir0.x * dir1.y == dir0.y * dir1.x && CGPoint.dot(dir0, dir1) > 0 {
                return
            }

            var join = style.lineJoin
            if join == .miter {
                let dot = CGPoint.dot(-dir0, dir1)
                let angle = acos(dot)
                let s = sin(angle * 0.5)
                if s > .ulpOfOne {
                    let miterLength = lineWidth / s
                    if miterLength > style.miterLimit * lineWidth {
                        join = .bevel
                    }
                } else {
                    join = .bevel
                }
            }

            let angle = { (d: CGPoint) -> CGFloat in
                if d.y < 0 {
                    return .pi * 2 - acos(d.x)
                }
                return acos(d.x)
            }
            var r1 = angle(dir0)
            var r2 = angle(dir1)
            if (r1 - r2).magnitude > .pi {
                if r1 > r2 { r2 += .pi * 2 }
                else { r1 += .pi * 2}
            }

            switch join {
            case .bevel:
                let t0 = CGAffineTransform(a: dir0.x, b: dir0.y,
                                           c: -lineWidth * dir0.y,
                                           d: lineWidth * dir0.x,
                                           tx: p.x, ty: p.y)

                let t1 = CGAffineTransform(a: dir1.x, b: dir1.y,
                                           c: -lineWidth * dir1.y,
                                           d: lineWidth * dir1.x,
                                           tx: p.x, ty: p.y)
                if r1 > r2 {
                    let p0 = Vector2(p).applying(transform).float2
                    let p1 = Vector2(0,  0.5).applying(t0).applying(transform).float2
                    let p2 = Vector2(0,  0.5).applying(t1).applying(transform).float2
                    vertexData.append(p0)
                    vertexData.append(p2)
                    vertexData.append(p1)

                } else {
                    let p0 = Vector2(p).applying(transform).float2
                    let p1 = Vector2(0, -0.5).applying(t0).applying(transform).float2
                    let p2 = Vector2(0, -0.5).applying(t1).applying(transform).float2
                    vertexData.append(p0)
                    vertexData.append(p1)
                    vertexData.append(p2)
                }
            case .round:
                let step = 1.0 / roundSegments
                var progress: CGFloat = step
                // Adjacent triangles share their transformed center and endpoint.
                let p0 = Vector2(p)
                let center = p0.applying(transform)
                if r1 > r2 {
                    var p1 = (Vector2(0, halfWidth).rotated(by: r1) + p0)
                        .applying(transform)
                    while progress < 1.0 {
                        let r = lerp(r1, r2, progress)
                        let p2 = (Vector2(0, halfWidth).rotated(by: r) + p0)
                            .applying(transform)
                        vertexData.append(center.float2)
                        vertexData.append(p2.float2)
                        vertexData.append(p1.float2)
                        progress += step
                        p1 = p2
                    }
                    let p2 = (Vector2(0, halfWidth).rotated(by: r2) + p0)
                        .applying(transform)
                    vertexData.append(center.float2)
                    vertexData.append(p2.float2)
                    vertexData.append(p1.float2)
                } else {
                    var p1 = (Vector2(0, -halfWidth).rotated(by: r1) + p0)
                        .applying(transform)
                    while progress < 1.0 {
                        let r = lerp(r1, r2, progress)
                        let p2 = (Vector2(0, -halfWidth).rotated(by: r) + p0)
                            .applying(transform)
                        vertexData.append(center.float2)
                        vertexData.append(p1.float2)
                        vertexData.append(p2.float2)
                        progress += step
                        p1 = p2
                    }
                    let p2 = (Vector2(0, -halfWidth).rotated(by: r2) + p0)
                        .applying(transform)
                    vertexData.append(center.float2)
                    vertexData.append(p1.float2)
                    vertexData.append(p2.float2)
                }
            case .miter:
                let t0 = CGAffineTransform(a: dir0.x, b: dir0.y,
                                           c: -lineWidth * dir0.y,
                                           d: lineWidth * dir0.x,
                                           tx: p.x, ty: p.y)

                let t1 = CGAffineTransform(a: dir1.x, b: dir1.y,
                                           c: -lineWidth * dir1.y,
                                           d: lineWidth * dir1.x,
                                           tx: p.x, ty: p.y)
                let dir0 = Vector2(dir0)
                let dir1 = Vector2(dir1)
                if r1 > r2 {
                    let pt0 = Vector2(0, 0.5).applying(t0)
                    let pt1 = Vector2(0, 0.5).applying(t1)

                    let p0 = Vector2(p)
                    let s = Vector2.cross(dir0, dir1)
                    let t = Vector2.cross(pt1 - pt0, dir1) / s
                    let p1 = pt0 + dir0 * t

                    let v0 = p0.applying(transform).float2
                    let v1 = p1.applying(transform).float2
                    let v2 = pt0.applying(transform).float2
                    let v3 = pt1.applying(transform).float2
                    vertexData.append(v0)
                    vertexData.append(v1)
                    vertexData.append(v2)
                    vertexData.append(v0)
                    vertexData.append(v3)
                    vertexData.append(v1)
                } else {
                    let pt0 = Vector2(0, -0.5).applying(t0)
                    let pt1 = Vector2(0, -0.5).applying(t1)

                    let p0 = Vector2(p)
                    let s = Vector2.cross(dir0, dir1)
                    let t = Vector2.cross(pt1 - pt0, dir1) / s
                    let p1 = pt0 + dir0 * t

                    let v0 = p0.applying(transform).float2
                    let v1 = p1.applying(transform).float2
                    let v2 = pt0.applying(transform).float2
                    let v3 = pt1.applying(transform).float2
                    vertexData.append(v0)
                    vertexData.append(v2)
                    vertexData.append(v1)
                    vertexData.append(v0)
                    vertexData.append(v1)
                    vertexData.append(v3)
                }
            @unknown default:
                fatalError("Unknown value")
            }
        }

        var initialPoint: CGPoint? = nil
        var currentPoint: CGPoint? = nil
        var initialDir: CGPoint? = nil
        var currentDir: CGPoint? = nil
        var hasStrokeSegment = false

        func addDegenerateContour() {
            // A move alone has no ink. A contour with only zero-length
            // segments has round-cap ink, independent of a closing edge.
            if hasStrokeSegment, currentDir == nil, style.lineCap == .round,
               _initialDashIndex % 2 == 0, let point = initialPoint {
                addStrokeCap(point, CGPoint(x: 1, y: 0))
                addStrokeCap(point, CGPoint(x: -1, y: 0))
            }
        }
        path.forEach { element in
            switch element {
            case .move(let to):
                addDegenerateContour()
                if let p0 = initialPoint, let d0 = initialDir,
                   let p1 = currentPoint, let d1 = currentDir {

                    if dashIndex % 2 == 0 {
                        // line cap current point
                        addStrokeCap(p1, d1)
                    }
                    resetDashPhase()
                    if dashIndex % 2 == 0 {
                        // line cap initial point
                        addStrokeCap(p0, -d0)
                    }
                }

                initialPoint = to
                currentPoint = to
                initialDir = nil
                currentDir = nil
                hasStrokeSegment = false
                resetDashPhase()
            case .line(let p1):
                if let p0 = currentPoint {
                    hasStrokeSegment = true
                    let d = p1 - p0
                    let length = d.magnitude
                    if length > .ulpOfOne {
                        let d1 = d / length
                        // A consumed dash ends at this point even before the
                        // next segment advances the pattern into its gap.
                        if let d0 = currentDir, continuesPaintedDash() {
                            addStrokeJoin(p0, d0, d1)
                        }
                        addStrokeLine(p0, p1, d1, d1)
                        currentDir = d1
                        initialDir = initialDir ?? currentDir
                    }
                }
                currentPoint = p1
            case .quadCurve(let p2, let p1):
                if let p0 = currentPoint {
                    hasStrokeSegment = true
                    let curve = QuadraticBezier(p0: p0, p1: p1, p2: p2)
                    let length = curve.approximateLength()
                    if length > .ulpOfOne {
                        // Keep curve sampling in pixels while stroke width,
                        // tangents and dash lengths remain in user space.
                        let step = 1.0 / (length * pixelScale)
                        var t = step
                        var pt0 = p0
                        let startDir = curve.startDirection
                        if let previousDir = currentDir, continuesPaintedDash() {
                            addStrokeJoin(p0, previousDir, startDir)
                        }
                        initialDir = initialDir ?? startDir
                        var d0 = startDir
                        while t < 1.0 {
                            let pt1 = curve.interpolate(t)
                            let d1 = curve.tangent(t).normalized()
                            addStrokeLine(pt0, pt1, d0, d1)
                            pt0 = pt1
                            d0 = d1
                            t += step
                        }
                        let d1 = curve.endDirection
                        addStrokeLine(pt0, p2, d0, d1)
                        currentDir = d1
                    }
                }
                currentPoint = p2
            case .curve(let p3, let p1, let p2):
                if let p0 = currentPoint {
                    hasStrokeSegment = true
                    let curve = CubicBezier(p0: p0, p1: p1, p2: p2, p3: p3)
                    let length = curve.approximateLength()
                    if length > .ulpOfOne {
                        let step = 1.0 / (length * pixelScale)
                        var t = step
                        var pt0 = p0
                        let startDir = curve.startDirection
                        if let previousDir = currentDir, continuesPaintedDash() {
                            addStrokeJoin(p0, previousDir, startDir)
                        }
                        initialDir = initialDir ?? startDir
                        var d0 = startDir
                        while t < 1.0 {
                            let pt1 = curve.interpolate(t)
                            let d1 = curve.tangent(t).normalized()
                            addStrokeLine(pt0, pt1, d0, d1)
                            pt0 = pt1
                            d0 = d1
                            t += step
                        }
                        let d1 = curve.endDirection
                        addStrokeLine(pt0, p3, d0, d1)
                        currentDir = d1
                    }
                }
                currentPoint = p3
            case .closeSubpath:
                addDegenerateContour()
                if let p0 = currentPoint, let p1 = initialPoint {
                    let diff = p1 - p0
                    let length = diff.magnitude
                    if length > .ulpOfOne {
                        let d = diff / length
                        if let d0 = currentDir, continuesPaintedDash() {
                            addStrokeJoin(p0, d0, d)
                        }
                        addStrokeLine(p0, p1, d, d)
                        if let d1 = initialDir {
                            if dashIndex % 2 == 0 {
                                resetDashPhase()
                                if dashIndex % 2 == 0 {
                                    // join with initial point
                                    addStrokeJoin(p1, d, d1)
                                } else {
                                    // line cap current point
                                    addStrokeCap(p1, d)
                                }
                            } else {
                                resetDashPhase()
                                if dashIndex % 2 == 0 {
                                    // line cap initial point
                                    addStrokeCap(p1, -d1)
                                }
                            }
                        }
                    } else if let d0 = currentDir, let d1 = initialDir {
                        resetDashPhase()
                        if dashIndex % 2 == 0 {
                            addStrokeJoin(p1, d0, d1)
                        }
                    }
                }
                currentPoint = initialPoint
                initialDir = nil
                currentDir = nil
                hasStrokeSegment = false
                resetDashPhase()
            }
        }
        addDegenerateContour()
        if let p0 = initialPoint, let d0 = initialDir,
           let p1 = currentPoint, let d1 = currentDir {
            if dashIndex % 2 == 0 {
                addStrokeCap(p1, d1)
            }
            resetDashPhase()
            if dashIndex % 2 == 0 {
                addStrokeCap(p0, -d0)
            }
        }

        if vertexData.count < 3 { return false }

        guard let vertexBuffer = self.uploadBufferArena.copy(vertexData) else {
            Log.err("GraphicsContext error: _makeBuffer failed.")
            return false
        }

        // pipeline states for generate polygon winding numbers
        guard let pipelineState = deviceResources.renderState(frame: renderFrame,
            shader: .stencil,
            colorFormat: renderPass.colorFormat,
            depthFormat: renderPass.depthFormat,
            blendState: BlendState(writeMask: []),
            sampleCount: renderPass.sampleCount) else {
            Log.err("GraphicsContext error: deviceResources.renderState failed.")
            return false
        }
        guard let depthState = deviceResources.depthStencilState(.makeStroke) else {
            Log.err("GraphicsContext error: deviceResources.depthStencilState failed.")
            return false
        }

        let encoder = renderPass.encoder

        // pass1: Generate polygon winding numbers to stencil buffer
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
                     vertexCount: vertexData.count,
                     instanceCount: 1,
                     baseInstance: 0)
        return true
    }
}
