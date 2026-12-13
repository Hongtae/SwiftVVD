//
//  File: RenderBackend+Gradient.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

extension RenderBackend {
    struct GradientPaint {
        struct Stop {
            var color: SIMD4<Float>
            var coefficients: SIMD4<Float>
        }
        let stops: [Stop]
        let colorSpace: UInt32
        let options: UInt32

        init(gradient: ResolvedGradient, stops: [ResolvedGradient.Stop],
             space: ResolvedGradient.ColorSpace, options: UInt32, paintOpacity: Float) {
            precondition(!stops.isEmpty)
            let first = stops[0], last = stops[stops.count - 1]
            func half(_ value: Float) -> Float { Float(Float16(value)) }
            func color(_ stop: ResolvedGradient.Stop) -> SIMD4<Float> {
                let value = Color.ResolvedHDR(
                    stop.color, headroom: gradient.headroom)
                let alpha = half(half(value.opacity) * paintOpacity)
                var r: Float, g: Float, b: Float
                if space == .device {
                    r = half(value.red)
                    g = half(value.green)
                    b = half(value.blue)
                } else {
                    r = half(value.linearRed)
                    g = half(value.linearGreen)
                    b = half(value.linearBlue)
                    if space == .perceptual {
                        func root(_ value: Float) -> Float {
                            let result = half(pow(abs(value), 1 / 3))
                            return value.sign == .minus ? -result : result
                        }
                        let l = (r * 0.4122214615345001).addingProduct(
                            g, 0.5363325476646423
                        ).addingProduct(b, 0.05144599452614784)
                        let m = (r * 0.21190349757671356).addingProduct(
                            g, 0.6806995272636414
                        ).addingProduct(b, 0.10739696025848389)
                        let s = (r * 0.08830246329307556).addingProduct(
                            g, 0.2817188501358032
                        ).addingProduct(b, 0.6299787163734436)
                        r = root(l)
                        g = root(m)
                        b = root(s)
                    }
                }
                return SIMD4(
                    half(r * alpha), half(g * alpha), half(b * alpha), alpha)
            }
            let data = stops.indices.map { index -> Stop in
                let start = Float(stops[index].location)
                let end =
                    index + 1 < stops.count ? Float(stops[index + 1].location) : 1
                let inverse = 1 / (end - start)
                let scale =
                    inverse.isFinite
                    ? inverse : Float(Float16.greatestFiniteMagnitude)
                let simple =
                    stops.count == 2 && first.location == 0 && last.location == 1
                return Stop(
                    color: color(stops[index]),
                    coefficients: SIMD4(
                        half(scale), half(-start * scale), simple ? 1 : 0, 0))
            }
            self.stops = data
            self.colorSpace = UInt32(space.rawValue)
            self.options = options
        }
    }

    @discardableResult func encodeGradient(
        renderPass: RenderCommandPass, paint: GradientPaint,
        geometry: GraphicsContext.GradientGeometry, stencil: _Stencil,
        blendState: BlendState, bounds: CGRect,
        primitive: FilledPrimitive? = nil, planeBounds: CGRect? = nil,
        coordinates: DrawingCoordinates
    ) -> Bool {
        let transform = coordinates.transform
        let viewTransform = coordinates.viewTransform
        let viewport = coordinates.viewport
        let data = paint.stops
        func refinedInverseLength(_ squared: Float) -> Float {
            guard squared.isNormal, squared > 0 else {
                return 1 / squared.squareRoot()
            }
            // Retain the binned seed and two Float refinement steps. A
            // directly rounded reciprocal differs at periodic seams.
            let bits = squared.bitPattern
            let exponent = Int((bits >> 23) & 255)
            let fraction = bits & 0x7fffff
            let odd = exponent & 1 != 0
            let bin = odd ? 128 + Int(fraction >> 16) : 256 + Int(fraction >> 15)
            let midpoint = odd ? (Double(bin) + 0.5) / 512 : (Double(bin & ~1) + 1) / 512
            let mantissa = UInt32((256 / midpoint.squareRoot()).rounded()) - 256
            var result = Float(bitPattern: UInt32((380 - exponent) / 2) << 23 | mantissa << 15)
            for _ in 0..<2 {
                result *= Float(3).addingProduct(-squared, result * result) * 0.5
            }
            return result
        }
        let viewportToUser = transform.concatenating(viewTransform).inverted()
        let conicFramebufferCoordinates: UInt32 = 1 << 31
        var paintOptions = paint.options
        let shader: _Shader
        var parameters = SIMD4<Float>.zero
        var radial2Transform: CGAffineTransform?
        switch geometry {
        case .axial:
            shader = .linearGradient
        case let .radial(_, start, end):
            var difference = Float(start) - Float(end)
            if abs(difference) < 1 / 128 {
                difference = difference.sign == .minus ? -1 / 128 : 1 / 128
            }
            parameters = SIMD4(-1 / difference, Float(start) / difference, 0, 0)
            shader = .radialGradient
        case let .radial2(start, startRadius, end, endRadius):
            var start = SIMD2(Float(start.x), Float(start.y))
            var end = SIMD2(Float(end.x), Float(end.y))
            if start == end {
                return encodeGradient(renderPass: renderPass, paint: paint,
                               geometry: .radial(CGPoint(x: CGFloat(start.x), y: CGFloat(start.y)),
                                                 CGFloat(Float(startRadius)), CGFloat(Float(endRadius))),
                               stencil: stencil, blendState: blendState,
                               bounds: bounds, primitive: primitive, coordinates: coordinates)
            }
            let flipped = Float(endRadius) == 0
            var r0 = abs(Float(startRadius)), r1 = abs(Float(endRadius))
            if flipped {
                swap(&start, &end)
                swap(&r0, &r1)
            }
            var difference = r0 - r1
            if abs(difference) < 1 / 128 {
                difference = difference.sign == .minus ? -1 / 128 : 1 / 128
            }
            let offset = r0 / difference
            let delta = end - start
            let focal = SIMD2(start.x.addingProduct(delta.x, offset),
                              start.y.addingProduct(delta.y, offset))
            let axis = end - focal
            let inverseLength = refinedInverseLength(axis.x * axis.x + axis.y * axis.y)
            let direction = axis * inverseLength
            var ratio = r1 * inverseLength
            var inverse = transform.concatenating(viewTransform).inverted()
            inverse.tx -= CGFloat(focal.x)
            inverse.ty -= CGFloat(focal.y)
            inverse = inverse.concatenating(CGAffineTransform(
                a: CGFloat(direction.x * inverseLength), b: CGFloat(-direction.y * inverseLength),
                c: CGFloat(direction.y * inverseLength), d: CGFloat(direction.x * inverseLength),
                tx: 0, ty: 0))
            let denominator = Float(-1).addingProduct(ratio, ratio)
            let distance = abs(1 - offset)
            let scale: SIMD2<Float>
            if abs(denominator) < 0.0001 {
                ratio = 1
                scale = SIMD2(repeating: distance * 0.5)
            } else {
                scale = SIMD2(ratio, abs(denominator).squareRoot()) * distance / denominator
            }
            inverse.a *= CGFloat(scale.x)
            inverse.b *= CGFloat(scale.y)
            inverse.c *= CGFloat(scale.x)
            inverse.d *= CGFloat(scale.y)
            inverse.tx *= CGFloat(scale.x)
            inverse.ty *= CGFloat(scale.y)
            radial2Transform = inverse
            parameters = SIMD4(offset, ratio, flipped ? 1 : 0, 0)
            shader = .radial2Gradient
        case let .conic(center, angle):
            let inverseTurn: Float = 0.15915493667125702
            let negativeTurn: Float = -6.2831854820251465
            var radians = Float(angle.radians)
            radians = radians.addingProduct(
                floor(radians * inverseTurn), negativeTurn)
            if radians > 3.1415927410125732 { radians += negativeTurn }
            parameters = SIMD4(radians * -inverseTurn, radians, 0, 0)
            paintOptions &= ~conicFramebufferCoordinates
            if viewportToUser.a == viewport.width * 0.5, viewportToUser.b == 0,
               viewportToUser.c == 0, viewportToUser.d == viewport.height * -0.5 {
                // A translated unit raster can subtract the conic center
                // directly from each pixel. Interpolating the two components
                // separately can move a ray across the angular discontinuity.
                let x = viewport.midX + (center.x - viewportToUser.tx)
                let y = viewport.midY + (center.y - viewportToUser.ty)
                let origin = SIMD2(Float(x), Float(y))
                if x.isFinite, y.isFinite, CGFloat(origin.x) == x, CGFloat(origin.y) == y {
                    parameters.z = origin.x
                    parameters.w = origin.y
                    paintOptions |= conicFramebufferCoordinates
                }
            }
            shader = .conicGradient
        default:
            preconditionFailure(
                "This gradient geometry requires a dedicated raster encoder.")
        }
        var axialTransform = SIMD3<Float>.zero
        if case let .axial(start, end) = geometry {
            let dx = Float(end.x) - Float(start.x),
                dy = Float(end.y) - Float(start.y)
            if dx == 0 && dy == 0 {
                // Keep gradient coverage when coincident Float endpoints make
                // paint spatially constant. Supply its receiving coordinate
                // limit explicitly instead of interpolating nonfinite values.
                axialTransform = SIMD3(0, 0, Float.greatestFiniteMagnitude)
            } else {
                let inverseLength = refinedInverseLength(dx * dx + dy * dy)
                let ax = CGFloat((dx * inverseLength) * inverseLength)
                let ay = CGFloat((dy * inverseLength) * inverseLength)
                axialTransform = SIMD3(
                    Float(
                        (viewportToUser.a * ax).addingProduct(viewportToUser.b, ay)),
                    Float(
                        (viewportToUser.c * ax).addingProduct(viewportToUser.d, ay)),
                    Float(
                        ((viewportToUser.tx - CGFloat(Float(start.x))) * ax)
                            .addingProduct(
                                viewportToUser.ty - CGFloat(Float(start.y)), ay)))
            }
        }
        func vertex(_ x: CGFloat, _ y: CGFloat) -> _Vertex {
            let coordinate: CGPoint
            switch geometry {
            case .axial:
                coordinate = CGPoint(
                    x: CGFloat(
                        axialTransform.z
                            .addingProduct(Float(y), axialTransform.y)
                            .addingProduct(Float(x), axialTransform.x)), y: 0)
            case let .radial(center, _, _), let .conic(center, _):
                let tx = Float(viewportToUser.tx - center.x)
                let ty = Float(viewportToUser.ty - center.y)
                coordinate = CGPoint(
                    x: CGFloat(
                        tx.addingProduct(Float(y), Float(viewportToUser.c))
                            .addingProduct(Float(x), Float(viewportToUser.a))),
                    y: CGFloat(
                        ty.addingProduct(Float(y), Float(viewportToUser.d))
                            .addingProduct(Float(x), Float(viewportToUser.b))))
            case .radial2:
                let inverse = radial2Transform!
                coordinate = CGPoint(
                    x: CGFloat(Float(inverse.tx).addingProduct(Float(y), Float(inverse.c))
                        .addingProduct(Float(x), Float(inverse.a))),
                    y: CGFloat(Float(inverse.ty).addingProduct(Float(y), Float(inverse.d))
                        .addingProduct(Float(x), Float(inverse.b))))
            default:
                preconditionFailure("Unsupported gradient geometry.")
            }
            return _Vertex(
                position: (Float(x), Float(y)),
                texcoord: (Float(coordinate.x), Float(coordinate.y)),
                color: (1, 1, 1, 1))
        }

        let vertices: [_Vertex]
        if let planeBounds {
            // Coverage has already mapped this plane into receiving pixels.
            // Preserve its corners before interpolating gradient coordinates.
            let sx = Float(2 / viewport.width), sy = Float(-2 / viewport.height)
            let origin = SIMD2<Float>(
                Float(-1).addingProduct(Float(planeBounds.minX - viewport.minX), sx),
                Float(1).addingProduct(Float(planeBounds.minY - viewport.minY), sy))
            let width = Float(planeBounds.width) * sx
            let height = Float(planeBounds.height) * sy
            func corner(_ u: Float, _ v: Float) -> _Vertex {
                vertex(CGFloat(origin.x.addingProduct(u, width)),
                       CGFloat(origin.y.addingProduct(v, height)))
            }
            vertices = [
                corner(1, 0), corner(0, 0), corner(1, 1),
                corner(1, 1), corner(0, 0), corner(0, 1)
            ]
        } else if !bounds.isNull, !bounds.isInfinite, !bounds.isEmpty {
            // Round the local frame and pixel-space axes before clip-space
            // conversion. The resulting corner interpolation decides which
            // endpoint is sampled at a conic discontinuity.
            let pixels = transform.concatenating(viewTransform).concatenating(
                CGAffineTransform(
                    a: viewport.width * 0.5, b: 0, c: 0,
                    d: -viewport.height * 0.5,
                    tx: viewport.width * 0.5, ty: viewport.height * 0.5))
            let x = CGFloat(Float(bounds.minX)), y = CGFloat(Float(bounds.minY))
            let w = CGFloat(Float(bounds.width)),
                h = CGFloat(Float(bounds.height))
            let sx = Float(2 / viewport.width), sy = Float(-2 / viewport.height)
            let ox = Float(
                pixels.tx.addingProduct(pixels.a, x).addingProduct(pixels.c, y))
            let oy = Float(
                pixels.ty.addingProduct(pixels.b, x).addingProduct(pixels.d, y))
            let origin = SIMD2<Float>(
                Float(-1).addingProduct(ox, sx), Float(1).addingProduct(oy, sy))
            let axisX = SIMD2<Float>(
                Float(w * pixels.a) * sx, Float(w * pixels.b) * sy)
            let axisY = SIMD2<Float>(
                Float(h * pixels.c) * sx, Float(h * pixels.d) * sy)
            func corner(_ u: Float, _ v: Float) -> _Vertex {
                var result = vertex(
                    CGFloat(
                        origin.x.addingProduct(v, axisY.x).addingProduct(
                            u, axisX.x)),
                    CGFloat(
                        origin.y.addingProduct(v, axisY.y).addingProduct(
                            u, axisX.y)))
                if shader == .linearGradient && primitive == nil {
                    // Keep the original paint coordinate when snapping the
                    // plane's position to the framebuffer grid.
                    result.position = RBPrimitiveRaster.position(
                        result.position, viewport: viewport)
                }
                return result
            }
            vertices = [
                corner(1, 0), corner(0, 0), corner(1, 1),
                corner(1, 1), corner(0, 0), corner(0, 1)
            ]
        } else {
            vertices = [
                vertex(-1, -1), vertex(-1, 1), vertex(1, -1),
                vertex(1, -1), vertex(-1, 1), vertex(1, 1)
            ]
        }
        var selectedShader = shader
        var primitiveVertices: [_PrimitiveGradientVertex] = []
        var primitiveIndexDraws: [(region: RBBufferRegion, count: Int)] = []
        var primitiveConstants: Data?
        var rasterViewport: CGRect?
        if let primitive {
            switch shader {
            case .linearGradient: selectedShader = .primitiveLinearGradient
            case .radialGradient: selectedShader = .primitiveRadialGradient
            case .radial2Gradient: selectedShader = .primitiveRadial2Gradient
            case .conicGradient: selectedShader = .primitiveConicGradient
            default: return false
            }
            let pixels = CGAffineTransform(scaleX: CGFloat(primitive.aspect), y: 1)
                .concatenating(transform)
                .concatenating(viewTransform)
                .concatenating(CGAffineTransform(a: viewport.width * 0.5, b: 0,
                    c: 0, d: -viewport.height * 0.5, tx: viewport.midX, ty: viewport.midY))
            guard let lowering = primitive.lowering(pixelTransform: pixels, clipBounds: viewport),
                  (1...11).contains(lowering.kind),
                  lowering.mode <= 1 else { return false }
            if lowering.drawBounds.isEmpty { return true }
            let matrix = lowering.pixelTransform ?? pixels
            let sx = Float(2 / viewport.width), sy = Float(-2 / viewport.height)
            let x = Float(matrix.tx.addingProduct(matrix.a, lowering.frame.origin.x)
                .addingProduct(matrix.c, lowering.frame.origin.y)) - Float(viewport.minX)
            let y = Float(matrix.ty.addingProduct(matrix.b, lowering.frame.origin.x)
                .addingProduct(matrix.d, lowering.frame.origin.y)) - Float(viewport.minY)
            let origin = SIMD2(Float(-1).addingProduct(x, sx), Float(1).addingProduct(y, sy))
            let axisX = SIMD2(Float(lowering.frame.size.width * matrix.a) * sx,
                              Float(lowering.frame.size.width * matrix.b) * sy)
            let axisY = SIMD2(Float(lowering.frame.size.height * matrix.c) * sx,
                              Float(lowering.frame.size.height * matrix.d) * sy)
            let axisAligned = (matrix.b == 0 && matrix.c == 0) ||
                (matrix.a == 0 && matrix.d == 0)
            let rotatedHardCapsule = lowering.kind == 3 && lowering.mode == 1 &&
                lowering.extraIndices.isEmpty && !axisAligned
            let repeatingAxialMesh = shader == .linearGradient && (paint.options & 3) == 1 &&
                !lowering.extraIndices.isEmpty
            // Snap the capsule's distance interpolants and the repeated
            // strip's paint interpolants through the same framebuffer grid.
            // Only positions are rounded.
            if rotatedHardCapsule || repeatingAxialMesh {
                rasterViewport = RBPrimitiveRaster.viewport(in: viewport)
            }
            let unitWidth = lowering.expandedWidth * lowering.reciprocalHeight
            func corner(_ u: Float, _ v: Float, _ local: SIMD2<Float>? = nil) -> _PrimitiveGradientVertex {
                let position = SIMD2(origin.x.addingProduct(v, axisY.x).addingProduct(u, axisX.x),
                                     origin.y.addingProduct(v, axisY.y).addingProduct(u, axisX.y))
                let paint = vertex(CGFloat(position.x), CGFloat(position.y))
                let rasterPosition = rasterViewport.map { rasterViewport in
                    let snapped = RBPrimitiveRaster.position((position.x, position.y),
                        viewport: viewport, rasterViewport: rasterViewport)
                    return SIMD2(snapped.0, snapped.1)
                }
                return _PrimitiveGradientVertex(
                    position: rasterPosition ?? position,
                    coordinate: SIMD2(paint.texcoord.0, paint.texcoord.1),
                    primitivePosition: local ?? SIMD2((u - 0.5) * unitWidth, v - 0.5))
            }
            primitiveVertices = [corner(0, 0), corner(1, 0), corner(1, 1), corner(0, 1)]
            if lowering.innerInsets != .zero {
                let insets = lowering.innerInsets
                let halfWidth = unitWidth * 0.5
                primitiveVertices += [
                    corner(insets.x / unitWidth, insets.x,
                           SIMD2(-halfWidth + insets.x, -0.5 + insets.x)),
                    corner(1 - insets.y / unitWidth, insets.y,
                           SIMD2(halfWidth - insets.y, -0.5 + insets.y)),
                    corner(1 - insets.z / unitWidth, 1 - insets.z,
                           SIMD2(halfWidth - insets.z, 0.5 - insets.z)),
                    corner(insets.w / unitWidth, 1 - insets.w,
                           SIMD2(-halfWidth + insets.w, 0.5 - insets.w)),
                ]
            }
            primitiveIndexDraws = renderFrame.device.primitiveIndexDraws(
                hasInnerMesh: !lowering.extraIndices.isEmpty)
            let constants: (Float, Float, Float, Float, Float, Float, Float, UInt32, UInt32, Float, Float) = (
                lowering.edges.x, lowering.edges.y,
                lowering.cornerRadii.x, lowering.cornerRadii.y,
                lowering.cornerRadii.z, lowering.cornerRadii.w,
                lowering.distanceScale, lowering.kind, lowering.mode,
                lowering.strokeRadius, lowering.alpha)
            var axis = RBPrimitiveRaster.AxisCoverage()
            if lowering.kind == 3, lowering.mode == 1, axisAligned,
               renderPass.sampleCount == 1, primitiveVertices.count == 4,
               lowering.extraIndices.isEmpty,
               let prepared = RBPrimitiveRaster.axisCoverage(in: viewport, unitWidth: unitWidth,
                   position: { (primitiveVertices[$0].position.x, primitiveVertices[$0].position.y) }) {
                axis = prepared
            }
            primitiveConstants = withUnsafeBytes(of: (constants, axis)) { Data($0) }
        }
        let rasterCoordinates: RBBufferRegion?
#if os(Windows) || os(Linux) || os(Android)
        // On Vulkan the separable plane uses the prepared framebuffer
        // coordinates. Other shapes continue to use their vertex varyings.
        let conicNeedsRaster = selectedShader == .primitiveConicGradient &&
            paintOptions & conicFramebufferCoordinates == 0
        if selectedShader == .primitiveRadial2Gradient || conicNeedsRaster,
           renderPass.sampleCount == 1,
           let coordinates = RBGradientRaster.coordinates(for: primitiveVertices, in: viewport,
                                                          permitsViewportClipping: conicNeedsRaster) {
            guard let buffer = coordinates.withUnsafeBytes({
                uploadBufferArena.copyTransport($0, alignment: 256)
            }) else { return false }
            rasterCoordinates = buffer
            selectedShader = conicNeedsRaster ? .primitiveConicGradientRaster : .primitiveRadial2GradientRaster
        } else {
            rasterCoordinates = nil
        }
#else
        rasterCoordinates = nil
#endif
        var shaderBindings = [
            ShaderBinding(binding: 0, type: .storageBuffer, arrayLength: 1),
            ShaderBinding(binding: 1, type: .storageBuffer, arrayLength: 1)
        ]
        if rasterCoordinates != nil {
            shaderBindings.append(ShaderBinding(binding: 2, type: .storageBuffer, arrayLength: 1))
        }
        guard
            let state = deviceResources.renderState(frame: renderFrame,
                shader: selectedShader,
                colorFormat: renderPass.colorFormat,
                depthFormat: renderPass.depthFormat,
                blendState: blendState, sampleCount: renderPass.sampleCount),
            let depth = deviceResources.depthStencilState(stencil),
            let vertexBuffer = primitive == nil ? uploadBufferArena.copy(vertices) : uploadBufferArena.copy(primitiveVertices),
            let stopBuffer = uploadBufferArena.copy(data),
            let bindings = commandBuffer.device.makeShaderBindingSet(layout: ShaderBindingSetLayout(bindings: shaderBindings))
        else { return false }
        for draw in primitiveIndexDraws {
            _ = renderFrame.bufferID(draw.region.resource)
        }
        bindings.setBuffer(
            stopBuffer.buffer, offset: stopBuffer.offset,
            length: data.count * MemoryLayout<GradientPaint.Stop>.stride, binding: 0)
        let noiseBuffer = deviceResources.gradientNoiseBuffer
        bindings.setBuffer(
            noiseBuffer, offset: 0, length: noiseBuffer.length, binding: 1)
        if let rasterCoordinates {
            bindings.setBuffer(rasterCoordinates.buffer,
                               offset: rasterCoordinates.offset, length: rasterCoordinates.size, binding: 2)
        }
        let constants = (
            UInt32(data.count), paint.colorSpace, paintOptions,
            UInt32(data.allSatisfy { $0.color.w == 1 } ? 1 : 0)
        )
        let encoder = renderPass.encoder
        if let rasterViewport { RBPrimitiveRaster.setViewport(rasterViewport, on: encoder) }
        defer { if rasterViewport != nil { RBPrimitiveRaster.setViewport(viewport, on: encoder) } }
        encoder.setRenderPipelineState(state)
        encoder.setDepthStencilState(depth)
        encoder.setResource(bindings, index: 0)
        withUnsafeBytes(of: constants) {
            encoder.pushConstant(stages: .fragment, offset: 0, data: $0)
        }
        if shader == .radial2Gradient || shader == .conicGradient {
            withUnsafeBytes(of: parameters) {
                encoder.pushConstant(stages: .fragment, offset: 16, data: $0)
            }
        } else if shader != .linearGradient {
            withUnsafeBytes(of: SIMD2(parameters.x, parameters.y)) {
                encoder.pushConstant(stages: .fragment, offset: 16, data: $0)
            }
        }
        if let primitiveConstants {
            // Preserve the existing 16/24/32-byte paint ranges. Shape constants
            // follow at byte 32 without adding uniform-buffer offset alignment
            // requirements to the shared upload arena.
            primitiveConstants.withUnsafeBytes {
                encoder.pushConstant(stages: .fragment, offset: 32, data: $0)
            }
        }
        encoder.setCullMode(.none)
        encoder.setVertexBuffer(
            vertexBuffer.buffer, offset: vertexBuffer.offset, index: 0)
        if let main = primitiveIndexDraws.first {
            encoder.drawIndexed(indexCount: main.count, indexType: .uint16,
                indexBuffer: main.region.buffer, indexBufferOffset: main.region.offset,
                instanceCount: 1, baseVertex: 0, baseInstance: 0)
            if primitiveIndexDraws.count > 1 {
                let interior = primitiveIndexDraws[1]
                // The interior uses the same paint with complete plane coverage.
                withUnsafeBytes(of: UInt32(1)) {
                    encoder.pushConstant(stages: .fragment, offset: 60, data: $0)
                }
                encoder.drawIndexed(indexCount: interior.count,
                    indexType: .uint16, indexBuffer: interior.region.buffer,
                    indexBufferOffset: interior.region.offset,
                    instanceCount: 1, baseVertex: 0, baseInstance: 0)
            }
        } else {
            encoder.draw(vertexStart: 0, vertexCount: vertices.count, instanceCount: 1, baseInstance: 0)
        }
        return true
    }
}
