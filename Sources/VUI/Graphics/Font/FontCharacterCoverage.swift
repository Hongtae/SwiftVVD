//
//  File: FontCharacterCoverage.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

// Ordered range receiving for immutable font metadata. Its range and bitmap
// states have distinct supplementary-plane membership and publication rules.
struct FontCharacterCoverage {
    private let root: Node

    init(operations: [FontUnicodeRanges.CharacterOperation]) throws {
        let root = Node()
        for operation in operations {
            let range = operation.range
            guard range.count > 0 else { continue }
            guard range.first <= 0x10ffff,
                  range.count <= 0x110000 - range.first else {
                throw FontUnicodeRanges.Failure.malformed
            }
            var first = range.first
            var last = first + range.count - 1
            if (0xd800...0xdfff).contains(first) { first = 0xe000 }
            if (0xd800...0xdfff).contains(last) { last = 0xd7ff }
            if first <= last { root.apply(first...last, removal: operation.removal) }
        }
        self.root = root
    }

    func contains(_ codepoint: UInt32) -> Bool {
        codepoint <= 0x10ffff && root.contains(codepoint)
    }

    private final class Node {
        var range: ClosedRange<UInt32>?
        var words: [UInt64] = []
        var planes: [UInt32: Node] = [:]

        var isEmpty: Bool {
            range == nil && planes.isEmpty && !words.contains { $0 != 0 }
        }

        static func isScalar(_ value: UInt32) -> Bool {
            !(0xd800...0xdfff).contains(value)
        }

        func makeBitmap() {
            guard let range else { return }
            self.range = nil
            modifyBMP(range, removal: false)
            visitPlanes(range) { plane, fragment in
                if Self.isScalar(fragment.lowerBound), Self.isScalar(fragment.upperBound) {
                    let child = planes[plane] ?? Node()
                    child.apply(fragment, removal: false)
                    planes[plane] = child
                }
            }
        }

        func apply(_ input: ClosedRange<UInt32>, removal: Bool) {
            if removal {
                if isEmpty { return }
            } else if isEmpty {
                range = input
                words = []
                return
            } else if let range,
                      range.lowerBound <= input.upperBound + 1,
                      input.lowerBound <= range.upperBound + 1 {
                self.range = min(range.lowerBound, input.lowerBound)...max(range.upperBound, input.upperBound)
                return
            }
            makeBitmap()
            visitPlanes(input) { plane, fragment in
                if removal && planes[plane] == nil { return }
                let child = planes[plane] ?? Node()
                if Self.isScalar(fragment.lowerBound), Self.isScalar(fragment.upperBound) {
                    child.apply(fragment, removal: removal)
                } else {
                    // This endpoint branch changes representation while
                    // retaining the child bitmap's prior contents.
                    child.makeBitmap()
                }
                planes[plane] = child.isEmpty ? nil : child
            }
            modifyBMP(input, removal: removal)
        }

        private func visitPlanes(_ range: ClosedRange<UInt32>,
                                 _ visit: (UInt32, ClosedRange<UInt32>) -> Void) {
            let first = max(1, range.lowerBound >> 16)
            let last = range.upperBound >> 16
            guard first <= last else { return }
            for plane in first...last {
                let lower = plane == range.lowerBound >> 16 ? range.lowerBound & 0xffff : 0
                let upper = plane == last ? range.upperBound & 0xffff : 0xffff
                visit(plane, lower...upper)
            }
        }

        private func modifyBMP(_ range: ClosedRange<UInt32>, removal: Bool) {
            let first = range.lowerBound
            let last = min(range.upperBound, 0xffff)
            guard first <= last else { return }
            if words.isEmpty {
                if removal { return }
                words = [UInt64](repeating: 0, count: 1024)
            }
            let firstWord = Int(first >> 6)
            let lastWord = Int(last >> 6)
            for index in firstWord...lastWord {
                let lower = index == firstWord ? first & 63 : 0
                let upper = index == lastWord ? last & 63 : 63
                let mask = (UInt64.max << lower) & (UInt64.max >> (63 - upper))
                if removal { words[index] &= ~mask }
                else { words[index] |= mask }
            }
        }

        func contains(_ value: UInt32) -> Bool {
            if let range { return range.contains(value) }
            if value < 0x10000 {
                return !words.isEmpty && words[Int(value >> 6)] & (1 << (value & 63)) != 0
            }
            guard let child = planes[value >> 16] else { return false }
            let value = value & 0xffff
            if child.range != nil && !Self.isScalar(value) { return false }
            return child.contains(value)
        }
    }
}
