//
//  File: RBGenericItemCopyVisitor.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation

extension RBDisplayList {
    final class GenericItemCopyVisitor<Fill: RBFillTransform>: RBCoverage.Visitor {
        let heap: RBHeap.Storage
        let source: Item
        let paint: UnsafePointer<Fill>
        let basis: UnsafePointer<CGAffineTransform>
        private(set) var result: Item?

        // Paint and basis borrow scoped values from the source copy operation.
        // The visitor must not escape that operation or retain either pointer.
        init(source: Item, paint: UnsafePointer<Fill>, basis: UnsafePointer<CGAffineTransform>,
             heap: RBHeap.Storage) {
            self.source = source
            self.paint = paint
            self.basis = basis
            self.heap = heap
            super.init()
        }

        override func visit(_ coverage: RBCoverage.Primitive) { receive(coverage) }
        override func visit(_ coverage: RBCoverage.Stroke<RBCoverage.StrokeablePath>) { receive(coverage) }

        private func receive<Coverage: RBCoverageValue>(_ coverage: Coverage) {
            let item = GenericItem(coverage: coverage.copy(in: heap), fill: paint.pointee.copy(in: heap),
                                   transform: basis.pointee, clip: source.clip)
            item.recording = source.recording
            item.style = source.style
            item.alpha = source.alpha
            item.blendMode = source.blendMode
            item.headerFlags |= source.headerFlags & 0x0fc0
            result = item
        }
    }
}
