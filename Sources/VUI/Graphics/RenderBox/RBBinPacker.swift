//
//  File: RBBinPacker.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation

final class RBBinPacker {
    final class Item {
        let size: SIMD2<Int32>
        let alignmentMask: UInt32
        let payload: AnyObject
        let key: UInt64
        var next: Item?

        init(size: SIMD2<Int32>, alignmentMask: UInt32, payload: AnyObject,
             key: UInt64, next: Item?) {
            self.size = size
            self.alignmentMask = alignmentMask
            self.payload = payload
            self.key = key
            self.next = next
        }
    }

    final class PackedItem {
        let size: SIMD2<Int32>
        let alignmentMask: UInt32
        let payload: AnyObject
        let key: UInt64
        let sourceNext: Item?
        let origin: SIMD2<Int32>
        var next: PackedItem?

        init(_ item: Item, origin: SIMD2<Int32>, next: PackedItem?) {
            self.size = item.size
            self.alignmentMask = item.alignmentMask
            self.payload = item.payload
            self.key = item.key
            self.sourceNext = item.next
            self.origin = origin
            self.next = next
        }
    }

    final class Bin {
        var size = SIMD2<Int32>.zero
        let key: UInt64
        var items: PackedItem?
        var next: Bin?

        init(key: UInt64, next: Bin?) {
            self.key = key
            self.next = next
        }
    }

    let maximum: SIMD2<Int32>
    private(set) var area: Int32 = 0
    private(set) var items: Item?
    private(set) var bins: Bin?
    private(set) var hasMixedKeys = false
    // Sorting relinks nodes. Keep their allocation lifetime scoped to the
    // packer, independently of which node remains at the input head.
    private var allocatedItems: [Item] = []

    init(maximum: SIMD2<Int32>) {
        self.maximum = SIMD2(Self.align(maximum.x, mask: 255),
                             Self.align(maximum.y, mask: 255))
    }

    func add(size: SIMD2<Int32>, alignmentMask: UInt32,
             payload: AnyObject, key: UInt64) {
        let product = Int64(size.x) * Int64(size.y)
        guard let itemArea = Int32(exactly: product) else { return }
        if let items, items.key != key { hasMixedKeys = true }
        let item = Item(size: size, alignmentMask: alignmentMask, payload: payload,
                        key: key, next: items)
        allocatedItems.append(item)
        items = item
        let sum = area.addingReportingOverflow(itemArea)
        area = sum.overflow ? .max : sum.partialValue
    }

    func pack() {
        var current = items
        var previous: Item?
        while let item = current {
            current = item.next
            if item.size.x > maximum.x || item.size.y > maximum.y {
                appendBin(key: item.key)
                appendPacked(item, origin: .zero)
                if let previous { previous.next = current }
                else { items = current }
            } else {
                previous = item
            }
        }
        guard let head = items else { return }
        if !hasMixedKeys {
            pack(head)
            return
        }
        var groups: [(key: UInt64, head: Item?)] = []
        current = head
        while let item = current {
            current = item.next
            let index: Int
            if let found = groups.firstIndex(where: { $0.key == item.key }) {
                index = found
            } else {
                index = groups.count
                groups.append((item.key, nil))
            }
            item.next = groups[index].head
            groups[index].head = item
        }
        items = nil
        for group in groups { pack(group.head) }
    }

    private static func align(_ value: Int32, mask: UInt32) -> Int32 {
        (value &+ Int32(bitPattern: mask)) & ~Int32(bitPattern: mask)
    }

    private func appendBin(key: UInt64) {
        bins = Bin(key: key, next: bins)
    }

    private func appendPacked(_ item: Item, origin: SIMD2<Int32>) {
        guard let bin = bins else {
            preconditionFailure("A packed item requires its current bin.")
        }
        bin.items = PackedItem(item, origin: origin, next: bin.items)
        let end = origin &+ item.size
        bin.size = SIMD2(max(bin.size.x, end.x), max(bin.size.y, end.y))
    }

    private func pack(_ head: Item?) {
        let half = maximum.x >> 1
        var y = maximum.y
        var retained = head
        var current = head
        var previous: Item?
        while let item = current {
            current = item.next
            if item.size.x > half {
                y = Self.align(y, mask: item.alignmentMask)
                if y &+ item.size.y > maximum.y {
                    appendBin(key: item.key)
                    y = 0
                }
                appendPacked(item, origin: SIMD2(0, y))
                y &+= item.size.y
                if let previous { previous.next = current }
                else { retained = current }
            } else {
                previous = item
            }
        }
        guard let retained else { return }
        current = Self.sort(retained)
        if y &+ current!.size.y > maximum.y {
            appendBin(key: current!.key)
            y = 0
        }
        var leftEnd = Self.align(y, mask: current!.alignmentMask) &+ current!.size.y
        var rightEnd: Int32 = 0
        var x: Int32 = 0
        while let item = current {
            x = Self.align(x, mask: item.alignmentMask)
            if x &+ item.size.x > maximum.x { break }
            if rightEnd == 0, x &+ item.size.x > half {
                rightEnd = Self.align(y, mask: item.alignmentMask) &+ item.size.y
            }
            appendPacked(item, origin: SIMD2(x, y))
            x &+= item.size.x
            current = item.next
        }
        while let first = current {
            if Self.align(min(leftEnd, rightEnd), mask: first.alignmentMask) &+ first.size.y > maximum.y {
                appendBin(key: first.key)
                leftEnd = 0
                rightEnd = 0
            }
            let base: Int32
            if leftEnd > rightEnd {
                base = half
                y = rightEnd
                rightEnd = Self.align(y, mask: first.alignmentMask) &+ first.size.y
            } else {
                base = 0
                y = leftEnd
                leftEnd = Self.align(y, mask: first.alignmentMask) &+ first.size.y
            }
            x = 0
            while let item = current {
                let aligned = Self.align(base &+ x, mask: item.alignmentMask)
                if aligned &- base &+ item.size.x > half { break }
                appendPacked(item, origin: SIMD2(aligned, Self.align(y, mask: item.alignmentMask)))
                x = aligned &- base &+ item.size.x
                current = item.next
            }
        }
    }

    private static func sort(_ head: Item) -> Item {
        var count = 0
        var current: Item? = head
        while let item = current {
            count += 1
            current = item.next
        }
        return sort(head, count: count)
    }

    private static func sort(_ head: Item, count: Int) -> Item {
        guard count > 1 else { return head }
        let firstCount = count / 2
        var split = head
        for _ in 1..<firstCount { split = split.next! }
        let second = split.next!
        split.next = nil
        var left: Item? = sort(head, count: firstCount)
        var right: Item? = sort(second, count: count - firstCount)
        var result: Item?
        var tail: Item?
        while left != nil || right != nil {
            let item: Item
            if let first = left, right == nil || first.size.y >= right!.size.y {
                item = first
                left = first.next
            } else {
                item = right!
                right = item.next
            }
            if let tail { tail.next = item }
            else { result = item }
            tail = item
        }
        tail?.next = nil
        return result!
    }

    deinit {
        for item in allocatedItems { item.next = nil }
        items = nil
        while let bin = bins {
            bins = bin.next
            bin.next = nil
            while let item = bin.items {
                bin.items = item.next
                item.next = nil
            }
        }
    }
}
