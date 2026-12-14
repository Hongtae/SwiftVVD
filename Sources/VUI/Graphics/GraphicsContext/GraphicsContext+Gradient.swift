//
//  File: GraphicsContext+Gradient.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

extension GraphicsContext {
    func lineStrokeGradient(_ shading: Shading)
        -> (gradient: ResolvedGradient, geometry: GradientGeometry,
            options: GradientOptions, constantColor: Color.ResolvedHDR?)? {
        var gradient: ResolvedGradient
        let geometry: GradientGeometry
        let options: GradientOptions
        // Keep paint selection local to drawing. Explicit resolution can
        // produce constant color without replacing the retained shading.
        let constantColor: Color.ResolvedHDR?
        switch shading.storage {
        case let .gradient(value, shape, flags):
            gradient = value.resolve(in: environment)
            if case .gradient = value { gradient.colorSpace = .device }
            geometry = shape
            options = flags
            constantColor = gradient.stops.count <= 1 ? gradient.constantColor : nil
        case let .resolved(.fillGradient(value, shape, flags)):
            gradient = value
            geometry = shape
            options = flags
            constantColor = nil
        case let .resolved(.gradient(value, shape, flags)):
            gradient = value
            geometry = shape
            options = flags
            constantColor = value.constantColor
        default: return nil
        }
        switch geometry {
        case .axial, .radial, .radial2, .conic: return (gradient, geometry, options, constantColor)
        default: return nil
        }
    }

    func encodeLinearGradient(
        renderPass: RenderCommandPass,
        gradient: ResolvedGradient,
        startPoint: CGPoint,
        endPoint: CGPoint,
        options: GradientOptions,
        stencil: _Stencil,
        blendState: BlendState,
        bounds: CGRect
    ) -> Bool {
        encodeGradient(
            renderPass: renderPass,
            gradient: gradient,
            geometry: .axial(startPoint, endPoint),
            options: options,
            stencil: stencil,
            blendState: blendState,
            bounds: bounds) == .encoded
    }

    enum GradientPaint {
        case color(Color.ResolvedHDR)
        case gradient(RenderBackend.GradientPaint)
    }

    // Resolve color semantics before the backend receives scalar stop records.
    func resolvedGradientPaint(_ gradient: ResolvedGradient, options: GradientOptions,
                               constantColor: Color.ResolvedHDR? = nil,
                               paintOpacity: Float = 1) -> GradientPaint? {
        let stops = gradient.stops.sorted { $0.location < $1.location }
        func half(_ value: Float) -> Float { Float(Float16(value)) }
        if var color = constantColor ?? (stops.count <= 1 ? gradient.constantColor : nil) {
            if paintOpacity != 1 { color.opacity = half(half(color.opacity) * paintOpacity) }
            return .color(color)
        }
        guard !stops.isEmpty else { return nil }
        let space: ResolvedGradient.ColorSpace =
            options.contains(.linearColor) ? .linear : gradient.colorSpace
        return .gradient(.init(gradient: gradient, stops: stops, space: space,
                               options: options.rawValue, paintOpacity: paintOpacity))
    }

    @discardableResult func encodeGradient(
        renderPass: RenderCommandPass, gradient: ResolvedGradient,
        geometry: GradientGeometry, options: GradientOptions,
        stencil: _Stencil, blendState: BlendState, bounds: CGRect,
        primitive: FilledPrimitive? = nil, planeBounds: CGRect? = nil,
        constantColor: Color.ResolvedHDR? = nil, paintOpacity: Float = 1
    ) -> RenderBackend.PaintResult {
        guard let paint = resolvedGradientPaint(gradient, options: options,
            constantColor: constantColor, paintOpacity: paintOpacity) else { return .empty }
        switch paint {
        case let .color(color):
            func half(_ value: Float) -> Float { Float(Float16(value)) }
            if var primitive {
                let alpha = half(color.opacity)
                primitive.color = SIMD4(half(half(color.red) * alpha),
                                       half(half(color.green) * alpha),
                                       half(half(color.blue) * alpha), alpha)
                return encodePrimitivePaint(renderPass: renderPass, primitive: primitive,
                                       transform: transform, blendState: blendState,
                                       mayDiscardAlpha: false)
            }
            return encodeShadingBoxCommand(
                renderPass: renderPass,
                shading: .color(Color(color)),
                stencil: stencil,
                blendState: blendState,
                bounds: bounds) ? .encoded : .failed
        case let .gradient(paint):
            let result = drawingBackend.encodeGradient(renderPass: renderPass, paint: paint,
                geometry: geometry, stencil: stencil, blendState: blendState,
                bounds: bounds, primitive: primitive, planeBounds: planeBounds,
                coordinates: drawingCoordinates)
            if result == .failed { contentBoundsState.hasFailedPaint = true }
            return result
        }
    }
}
