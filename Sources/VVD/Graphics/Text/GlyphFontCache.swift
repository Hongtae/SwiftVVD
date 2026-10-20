//
//  File: GlyphFontCache.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Synchronization

final class GlyphFontStrike: @unchecked Sendable {
    struct Key: Hashable, Sendable {
        let font: UInt32
        let style: UInt32
        let linear: SIMD4<Double>
        let dilation: SIMD2<Double>
    }
    final class Entry {
        let bitmap: GlyphBitmap
        var next: Entry?
        init(_ bitmap: GlyphBitmap, next: Entry?) {
            self.bitmap = bitmap
            self.next = next
        }
    }
    final class Page {
        var glyphs = [Entry?](repeating: nil, count: 256)
    }
    let key: Key
    // Age belongs to the cache lock; entries belong to the strike lock.
    var age: UInt32 = 0
    let pages = Mutex<[Page?]>([Page?](repeating: nil, count: 256))
    let size = Atomic<UInt64>(0)
    let growth = Atomic<UInt64>(0)

    init(key: Key) { self.key = key }

    deinit {
        // A glyph can have many phase/duplicate entries. Release each node
        // explicitly so retirement does not recurse through the entire chain.
        pages.withLock { pages in
            for page in pages.compactMap({ $0 }) {
                for index in page.glyphs.indices {
                    var entry = page.glyphs[index]
                    page.glyphs[index] = nil
                    while let current = entry {
                        entry = current.next
                        current.next = nil
                    }
                }
            }
        }
    }

    func lookup(_ identifiers: [UInt32]) -> [GlyphBitmap?] {
        pages.withLock { pages in
            identifiers.map { identifier in
                var entry = pages[Int(identifier >> 8 & 255)]?.glyphs[Int(identifier & 255)]
                while let candidate = entry {
                    if candidate.bitmap.identifier == identifier { return candidate.bitmap }
                    entry = candidate.next
                }
                return nil
            }
        }
    }

    func publish(_ bitmap: GlyphBitmap) {
        pages.withLock { pages in
            let pageIndex = Int(bitmap.identifier >> 8 & 255)
            let glyphIndex = Int(bitmap.identifier & 255)
            if pages[pageIndex] == nil { pages[pageIndex] = Page() }
            let page = pages[pageIndex]!
            // Miss preparation ran outside this lock. Another builder may
            // already have published the same identifier; keep both entries.
            page.glyphs[glyphIndex] = Entry(bitmap, next: page.glyphs[glyphIndex])
            size.wrappingAdd(bitmap.cacheSize, ordering: .relaxed)
            growth.wrappingAdd(bitmap.cacheSize, ordering: .relaxed)
        }
    }
}

final class GlyphFontCache: @unchecked Sendable {
    static let shared = GlyphFontCache()
    final class Node {
        let strike: GlyphFontStrike
        var next: Node?
        init(_ strike: GlyphFontStrike, next: Node?) {
            self.strike = strike
            self.next = next
        }
    }
    struct State {
        var strikes: [GlyphFontStrike.Key: GlyphFontStrike] = [:]
        var first: Node?
        var age: UInt32 = 0
    }
    let state = Mutex(State())
    let size = Atomic<UInt64>(0)
    let maximum = Atomic<UInt64>(16_000_000)

    private init() {}

    func select(_ key: GlyphFontStrike.Key) -> GlyphFontStrike {
        state.withLock { state in
            let strike: GlyphFontStrike
            if let cached = state.strikes[key] {
                strike = cached
            } else {
                strike = GlyphFontStrike(key: key)
                state.strikes[key] = strike
                state.first = Node(strike, next: state.first)
            }
            strike.age = state.age
            state.age &+= 1
            return strike
        }
    }

    func finish(_ strike: inout GlyphFontStrike?) {
        let added = state.withLock { _ in
            let added = strike?.growth.exchange(0, ordering: .relaxed) ?? 0
            strike = nil
            return added
        }
        guard added != 0 else { return }
        let accumulated = size.wrappingAdd(added, ordering: .relaxed).newValue
        guard accumulated > maximum.load(ordering: .relaxed) else { return }
        state.withLock { state in
            var total: UInt64 = 0
            var count = 0
            var node = state.first
            while let current = node {
                total &+= current.strike.size.load(ordering: .relaxed)
                count += 1
                node = current.next
            }
            let limit = maximum.load(ordering: .relaxed)
            if total >= limit {
                state.first = Self.sort(state.first, count: count)
                let target = (limit &* 7) / 10
                total = 0
                var previous: Node?
                node = state.first
                while let current = node {
                    let nextTotal = total &+ current.strike.size.load(ordering: .relaxed)
                    if nextTotal > target { break }
                    total = nextTotal
                    previous = current
                    node = current.next
                }
                if let previous { previous.next = nil }
                else { state.first = nil }
                while let current = node {
                    state.strikes.removeValue(forKey: current.strike.key)
                    node = current.next
                    current.next = nil
                }
            }
            size.store(total, ordering: .relaxed)
        }
    }

    func reset() {
        state.withLock { state in
            var node = state.first
            state.first = nil
            while let current = node {
                node = current.next
                current.next = nil
            }
            state.strikes.removeAll()
            state.age = 0
            size.store(0, ordering: .relaxed)
        }
    }

    func removeFont(_ identifier: UInt32) {
        state.withLock { state in
            var previous: Node?
            var node = state.first
            while let current = node {
                node = current.next
                if current.strike.key.font == identifier {
                    state.strikes.removeValue(forKey: current.strike.key)
                    if let previous { previous.next = node }
                    else { state.first = node }
                    current.next = nil
                } else { previous = current }
            }
            // Accumulated growth is reconciled by the next pruning check.
        }
    }

    private static func sort(_ head: Node?, count: Int) -> Node? {
        guard count > 1 else { return head }
        let half = count / 2
        var tail = head!
        for _ in 1..<half { tail = tail.next! }
        let second = tail.next
        tail.next = nil
        var left = sort(head, count: half)
        var right = sort(second, count: count - half)
        var first: Node?
        var last: Node?
        while let a = left, let b = right {
            let selected: Node
            if a.strike.age > b.strike.age {
                selected = a
                left = a.next
            } else {
                selected = b
                right = b.next
            }
            if let last { last.next = selected }
            else { first = selected }
            last = selected
        }
        last!.next = left ?? right
        return first
    }
}
