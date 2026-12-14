//
//  File: RBRecordedGlyphMask.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation

// Retained batch execution until raw Glyph mask preparation consumes its font
// and arrays directly. This executor owns no Item, Layer or receiving Heap.
final class RBRecordedGlyphMask {
    private let recording: RBDisplayList.Item.Recording
    private let layerAlpha: Float

    init(recording: RBDisplayList.Item.Recording, layerAlpha: Float) {
        guard case let .text(drawing, _) = recording.contents else {
            preconditionFailure("A Glyph mask requires its recorded text batches.")
        }
        precondition(drawing.glyphSource == nil)
        precondition(recording.state.style == nil && recording.state.clip == nil)
        self.recording = recording
        self.layerAlpha = layerAlpha
    }

    func copy(using transform: RBDisplayList.CachedTransform) -> Self {
        var recording = self.recording
        recording.state.transform = transform.transformCTM(recording.state.transform)
        recording.state.deviceClipBoundingRect = recording.state.deviceClipBoundingRect
            .applying(transform.clipTransform)
        return Self(recording: recording, layerAlpha: layerAlpha)
    }

    func apply(to context: inout GraphicsContext, mode: UInt8, receivingBounds: CGRect?) -> Bool {
        guard case let .text(drawing, shading) = recording.contents else {
            preconditionFailure("A Glyph mask lost its recorded text batches.")
        }
        let size = CGSize(width: context.viewport.width / context.contentScaleFactor,
                          height: context.viewport.height / context.contentScaleFactor)
        var layer = context.recordingContext(size: size)
        layer.transform = context.transform
        layer.deviceClipBoundingRect = context.deviceClipBoundingRect
        recording.state.apply(to: &layer)
        // The raw descriptor has already moved into the typed Clip's Heap.
        // The transient recording uses only the current texture-batch executor.
        layer.draw(drawing, shading: shading)
        return context.clip(toLayer: layer.recording!.moveContents(), opacity: Double(layerAlpha),
                            options: mode == 1 ? .inverse : [], receivingBounds: receivingBounds)
    }
}
