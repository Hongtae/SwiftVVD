//
//  File: RBDisplayListLayer+ROI.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation

extension RBDisplayList.Layer {
    @discardableResult
    func computeROI(effect: Effect, input: inout RBBounds, output: inout RBBounds,
                    flags: inout TaskFlag, root: RBBounds?) -> Bool {
        var root = self.flags & 0x1001 != 0 ? root : nil
        if let projection = effect.projection {
            var rect = input.rect
            input = rect.unapply(projection.value) ? RBBounds(rect) : .infinite
            root = nil
            flags.insert(.outsetInput)
        }
        if let effect = effect.layerEffect {
            var rect = input.rect
            effect.roi(&rect)
            input = RBBounds(rect)
            flags.insert(.outsetInput)
        }
        if self.flags & 1 != 0 { flags.insert(.outsetInput) }
        let scale = self.scale == 0 ? 1 : self.scale
        if scale != 1 {
            func scaled(_ bounds: RBBounds) -> RBBounds {
                let rect = bounds.rect
                return RBBounds(RBRect(origin: rect.origin * scale, size: rect.size * scale))
            }
            input = scaled(input)
            root = root.map(scaled)
            flags.insert(.outsetInput)
        }
        let layerBounds = root.map { computeBounds(root: $0) } ?? RBRect(boundingRect)
        input.intersect(RBBounds(layerBounds))
        guard input.size.x > 0, input.size.y > 0 else { return false }
        // An empty request must leave the caller's output storage untouched.
        output = input
        guard let firstFilter else { return true }

        // The arena owns this temporary reverse walk. Its values borrow the
        // Layer's filters and never escape into a render command or GPU closure.
        struct FilterLink {
            let filter: Unmanaged<RBDisplayList.LayerFilter>
            let previous: UnsafeMutablePointer<FilterLink>?
        }
        let heap = RBHeap.Storage.make(inlineCapacity: 512)
        var head: UnsafeMutablePointer<FilterLink>?
        var filter: RBDisplayList.LayerFilter? = firstFilter
        while let current = filter {
            head = heap.emplace(FilterLink(filter: .passUnretained(current), previous: head))
            filter = current.next
        }
        var rect = output.rect
        var clip = layerBounds
        while let node = head {
            let current = node.pointee.filter.takeUnretainedValue()
            rect.intersect(clip)
            var adjusted = rect
            current.adjustROI(&adjusted)
            input.formUnion(RBBounds(adjusted))
            current.roi(&rect)
            clip = current.inputBounds
            head = node.pointee.previous
        }
        rect.intersect(clip)
        input.formUnion(RBBounds(rect))
        withExtendedLifetime(heap) {}
        return input.size.x > 0 && input.size.y > 0
    }
}
