//
//  File: RBItemFactory.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation

extension RBDisplayList {
    final class ItemFactory: RBShapeDataVisitor {
        unowned let heap: RBHeap.Storage
        let recording: Item.Recording
        private(set) var result: Item?

        init(recording: Item.Recording, heap: RBHeap.Storage) {
            self.recording = recording
            self.heap = heap
        }

        func callAsFunction<Coverage: RBCoverageValue>(_ coverage: Coverage) {
            guard let shading = recording.shading else { return }
            let state = recording.state
            let isStroke: Bool
            if case .stroke = recording.contents { isStroke = true }
            else { isStroke = false }
            // Solid line Color/Gradient execution keeps its existing receiver
            // until its prepared Primitive task is admitted by that executor.
            let line = (coverage as? RBCoverage.Stroke<RBCoverage.StrokeablePath>).map {
                $0.path.dash.isEmpty && $0.path.path.isSingleLine
            } == true
            if case .color? = shading.singleProperty,
               let color = recording.color, !line {
                result = GenericItem(coverage: coverage.copy(in: heap), fill: RBFill.Color(value: color),
                    transform: state.transform, clip: state.clip)
            } else if case let .resolved(.fillColor(paint)) = shading.storage, !line {
                result = GenericItem(coverage: coverage.copy(in: heap), fill: paint,
                    transform: state.transform, clip: state.clip)
            } else if !line, let paint = RBFill.Gradient.recording(shading, in: heap) {
                result = GenericItem(coverage: coverage.copy(in: heap), fill: paint,
                    transform: state.transform, clip: state.clip)
            } else if let paint = RBFill.Image.recording(shading),
                      !isStroke || paint.coordinateMode == 2 && (coverage as? RBCoverage.Primitive)?.kind == 2 {
                // A tiled rectangular stroke keeps the primitive's stroke radius.
                result = GenericItem(coverage: coverage.copy(in: heap), fill: paint,
                    transform: state.transform, clip: state.clip)
            } else if case let .resolved(.shader(resolved, bounds)) = shading.storage,
                      let shader = resolved.rbShader {
                result = GenericItem(coverage: coverage.copy(in: heap),
                    fill: RBFill.Custom(closure: shader.closure,
                        bounds: RBRect(bounds.isNull ? recording.shadingBounds : bounds),
                        flags: shader.options.contains(.dithersColor) ? 1 : 0),
                    transform: state.transform, clip: state.clip)
            }
            if !isStroke, coverage is RBCoverage.Primitive,
               result is GenericItem1<RBCoverage.Primitive, RBFill.Color> {
                result!.headerFlags |= 0x80
            }
        }
    }
}
