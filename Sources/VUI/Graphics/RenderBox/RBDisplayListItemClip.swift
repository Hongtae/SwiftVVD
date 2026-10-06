//
//  File: RBDisplayListItemClip.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation

extension RBDisplayList {
    final class ItemClip: Clip {
        struct Value { var item: Item? }

        private(set) var item: Item? {
            get { isRetired ? nil : value(as: Value.self).pointee.item }
            set { value(as: Value.self).pointee.item = newValue }
        }

        override func minScale() -> Float { item?.minScale() ?? 0 }

        init(heap: RBHeap.Storage? = nil, item: Item, alpha: Float, mode: UInt8) {
            item.alpha = Float16(Float(item.alpha) * alpha)
            // Keep the legacy command snapshot at the item's stored Half alpha.
            if item.recording != nil { item.recording!.state.opacity = Double(item.alpha) }
            super.init(heap: heap, bounds: mode == 1 ? .infinite : mode == 0 ? item.bounds(flags: []) : RBRect(.zero),
                       mode: mode, flags: 0, value: Value(item: item))
        }

        deinit { if ownsScopedPayload && !isRetired { destroy() } }

        override func destroy() {
            guard !isRetired else { return }
            let item = self.item
            self.item = nil
            item?.destroy()
        }

        override func contains(_ rect: RBRect) -> Bool {
            guard let item else { preconditionFailure("ItemClip has retired") }
            return mode == 1 && !item.bounds(flags: []).intersects(rect)
        }

        override var command: GraphicsContext.DrawingClip {
            // The executor retains this owner, never a second Layer owning
            // the same Item. Commands are formed on demand to avoid a cycle.
            GraphicsContext.DrawingClip(transform: .identity, contents: .item(self))
        }

        func canRender(options: RenderingOptions) -> Bool {
            guard mode <= 1,
                  let image = item as? GenericItem1<RBCoverage.Primitive, RBFill.Image> else { return false }
            return image.canRenderImage(options: options)
        }

        func prepare(_ state: RenderState) -> Bool {
            guard let item else { preconditionFailure("ItemClip has retired") }
            return item.prepare(state)
        }

        func render(_ state: RenderState, in pass: RBRenderPass, offset: SIMD2<Int32>, first: Bool) -> Bool {
            guard let item else { preconditionFailure("ItemClip has retired") }
            return item.render(state, in: pass, offset: offset, masked: false, blend: .clip(mode: mode, first: first))
        }

        override func copy(using transform: CachedTransform, tail: ClipList?, inverse: Bool) -> ClipList? {
            let builder = transform.builder
            guard let source = item else { preconditionFailure("ItemClip has retired") }
            let item = source.copy(using: builder)
            item.applyTransform(transform, applyingOuterState: false)
            let mode = inverse ? (mode == 0 ? UInt8(1) : 0) : mode
            return transform.makeClipList(value: ItemClip(heap: builder.heap, item: item, alpha: 1, mode: mode), next: tail)
        }
    }
}
