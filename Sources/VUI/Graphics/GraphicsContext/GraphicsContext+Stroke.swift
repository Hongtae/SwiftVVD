//
//  File: GraphicsContext+Stroke.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
import VVD

extension GraphicsContext {
    func analyticStrokePoints(_ path: Path, style: StrokeStyle,
                              smooth: Bool = false) -> [RBStroke.LinePoint]? {
        drawingBackend.analyticStrokePoints(path, style: style, smooth: smooth,
                                           coordinates: drawingCoordinates)
    }

    func drawSmoothStroke(_ path: Path, style: StrokeStyle,
                          shading: Shading) -> Bool {
        guard shading.properties.count == 1 else { return false }
        let color: Color.Resolved?
        switch shading.properties[0] {
        case let .color(value): color = value.resolve(in: environment)
        case let .linearGradient(_, _, _, options) where options.isEmpty: color = nil
        default: return false
        }
        guard viewport.origin == .zero, viewport.size == resolution,
              recordedClips.isEmpty, storage.state.pointee.maskTexture == nil,
              filters.isEmpty, blendMode == .normal,
              let points = analyticStrokePoints(path, style: style, smooth: true),
              let mask = drawingBackend.makeSmoothStrokeCoverage(points: points,
                  lineCap: style.lineCap, coordinates: drawingCoordinates)
        else { return false }
        let paint: RenderBackend.SmoothStrokePaint
        if let color {
            paint = .color(Color(color).backendColor(in: environment).float4)
        } else if case let .linearGradient(gradient, start, end, options) = shading.properties[0] {
            var gradient = gradient.resolve(in: environment)
            gradient.colorSpace = .device
            switch resolvedGradientPaint(gradient, options: options) {
            case let .color(color):
                let resolved = Color(Color(color).resolve(in: environment))
                paint = .constantGradient(solidColorVertices(solidShadingColor(resolved), bounds: nil))
            case let .gradient(value):
                paint = .gradient(value, .axial(start, end))
            case nil:
                paint = .constantGradient([])
            }
        } else { return false }
        guard drawingBackend.paintSmoothStroke(mask: mask, paint: paint,
            coordinates: drawingCoordinates, scissor: sourceScissorRect) else { return false }
        drawSource()
        return true
    }

    func encodeAnalyticStroke(renderPass: RenderCommandPass,
                              points: [RBStroke.LinePoint], lineCap: CGLineCap,
                              smooth: Bool = false) -> Bool {
        drawingBackend.encodeAnalyticStroke(renderPass: renderPass, points: points,
            lineCap: lineCap, smooth: smooth, coordinates: drawingCoordinates)
    }
}
