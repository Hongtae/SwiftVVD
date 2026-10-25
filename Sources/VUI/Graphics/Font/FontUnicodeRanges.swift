//
//  File: FontUnicodeRanges.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation

// Range classification is separate from usable character coverage. In
// particular, delta segments and zero-glyph groups can still classify a range.
struct FontUnicodeRanges {
    enum Failure: Error { case unsupported, malformed }

    struct Range: Equatable {
        let first: UInt32
        let count: UInt32
    }

    struct CharacterOperation: Equatable {
        let range: Range
        let removal: Bool
    }

    let selectedSubtable: Int
    let format: UInt16
    let ranges: [Range]
    let characterOperations: [CharacterOperation]
    let words: SIMD4<UInt32>

    init(cmap: Data, glyphLimit: UInt16) throws {
        let table = FontTableBytes(cmap)
        guard try table.u16(0) == 0 else { throw Failure.unsupported }
        let count = Int(try table.u16(2))
        try table.require(4, count * 8)
        var selection: (weight: Int, index: Int, offset: Int)?
        for index in 0..<count {
            let record = 4 + index * 8
            let platform = try table.u16(record)
            let encoding = try table.u16(record + 2)
            let offset = Int(try table.u32(record + 4))
            let weight: Int
            if platform == 0, encoding <= 6 {
                weight = [7, 6, 5, 4, 2, 10, 1][Int(encoding)]
            } else if platform == 3 {
                switch encoding {
                case 0: weight = 8
                case 1: weight = 3
                case 10: weight = 0
                default: continue
                }
            } else { continue }
            if weight == 10 {
                // Nonempty variation-selector maps require their own receiver.
                guard try table.u16(offset) == 14,
                      try table.u32(offset + 2) == 10,
                      try table.u32(offset + 6) == 0 else { throw Failure.unsupported }
            } else if selection == nil || weight < selection!.weight {
                selection = (weight, index, offset)
            }
        }
        guard let selection else { throw Failure.unsupported }
        let format = try table.u16(selection.offset)
        let length: Int
        switch format {
        case 4, 6: length = Int(try table.u16(selection.offset + 2))
        case 12, 13: length = Int(try table.u32(selection.offset + 4))
        default: throw Failure.unsupported
        }
        let bytes = try table.subtable(selection.offset, length)
        var ranges: [Range] = []
        var characterOperations: [CharacterOperation] = []
        func append(_ first: UInt32, _ count: UInt32) {
            if count > 0 {
                let range = Range(first: first, count: count)
                ranges.append(range)
                characterOperations.append(CharacterOperation(range: range, removal: false))
            }
        }
        func array(first: UInt32, count: Int, offset: Int) throws {
            try bytes.require(offset, count * 2)
            var start: UInt32 = 0
            var length: UInt32 = 0
            for index in 0..<count {
                let glyph = try bytes.u16(offset + index * 2)
                // An invalid glyph is skipped without closing or extending
                // the pending range. A zero glyph closes it.
                if glyph >= glyphLimit { continue }
                if glyph != 0 {
                    if length == 0 { start = first + UInt32(index) }
                    length += 1
                } else {
                    append(start, length)
                    length = 0
                }
            }
            append(start, length)
        }
        switch format {
        case 4:
            let segmentBytes = Int(try bytes.u16(6))
            guard segmentBytes > 0, segmentBytes % 2 == 0 else { throw Failure.malformed }
            let count = segmentBytes / 2
            try bytes.require(0, 16 + 8 * count)
            for index in 0..<count {
                let first = UInt32(try bytes.u16(16 + 2 * count + 2 * index))
                let last = UInt32(try bytes.u16(14 + 2 * index))
                guard first <= last else { throw Failure.malformed }
                if first == 0xffff && last == 0xffff { continue }
                let address = 16 + 6 * count + 2 * index
                let distance = Int(try bytes.u16(address))
                if distance == 0 {
                    append(first, last - first + 1)
                    let delta = UInt32(try bytes.u16(16 + 4 * count + 2 * index))
                    let zero = first + ((0x10000 - ((first + delta) & 0xffff)) & 0xffff)
                    if zero <= last {
                        characterOperations.append(CharacterOperation(
                            range: Range(first: zero, count: 1), removal: true))
                    }
                } else {
                    try array(first: first, count: Int(last - first + 1), offset: address + distance)
                }
            }
        case 6:
            let first = UInt32(try bytes.u16(6))
            let count = Int(try bytes.u16(8))
            guard first + UInt32(count) <= 0x10000 else { throw Failure.malformed }
            try array(first: first, count: count, offset: 10)
        case 12, 13:
            let count = Int(try bytes.u32(12))
            try bytes.require(16, count * 12)
            for index in 0..<count {
                let address = 16 + 12 * index
                let first = try bytes.u32(address)
                let last = try bytes.u32(address + 4)
                let glyph = try bytes.u32(address + 8)
                guard first <= last, last <= 0x10ffff else { throw Failure.malformed }
                if glyph < glyphLimit {
                    let length = last - first + 1
                    append(first, format == 12 ? min(length, UInt32(glyphLimit) - glyph) : length)
                }
            }
        default: throw Failure.unsupported
        }
        var words = SIMD4<UInt32>.zero
        func lookup(_ codepoint: UInt32) -> Int {
            Self.blocks.first { $0.first <= codepoint && codepoint <= $0.last }?.bit ?? -1
        }
        func set(_ bit: Int) {
            if bit >= 0 { words[bit / 32] |= 1 << (bit % 32) }
        }
        for range in ranges {
            let first = lookup(range.first)
            let last = range.count >= 2 ? lookup(range.first + range.count - 1) : first
            set(first)
            set(last)
            let distance = UInt32(truncatingIfNeeded: last - first)
            if (3...128).contains(distance) {
                // Interior values are block indices passed through the
                // codepoint lookup, not an interval of bits to set directly.
                for bit in (first + 1)..<last { set(lookup(UInt32(bit))) }
            }
        }
        self.selectedSubtable = selection.index
        self.format = format
        self.ranges = ranges
        self.characterOperations = characterOperations
        self.words = words
    }

    var hasConnectedRange: Bool {
        [13, 16, 15, 17, 81, 14, 53, 71].contains { words[$0 / 32] & (1 << ($0 % 32)) != 0 }
    }
}

// Bounds checked table access shared by the font range and source classifiers.
struct FontTableBytes {
    private let bytes: [UInt8]

    init(_ data: Data) { bytes = Array(data) }

    func require(_ offset: Int, _ count: Int) throws {
        guard offset >= 0, count >= 0, offset <= bytes.count,
              count <= bytes.count - offset else { throw FontUnicodeRanges.Failure.malformed }
    }

    func u16(_ offset: Int) throws -> UInt16 {
        try require(offset, 2)
        return UInt16(bytes[offset]) << 8 | UInt16(bytes[offset + 1])
    }

    func u32(_ offset: Int) throws -> UInt32 {
        try require(offset, 4)
        return UInt32(try u16(offset)) << 16 | UInt32(try u16(offset + 2))
    }

    func subtable(_ offset: Int, _ count: Int) throws -> Self {
        try require(offset, count)
        return Self(Data(bytes[offset..<(offset + count)]))
    }
}

extension FontUnicodeRanges {
    private static let blocks: [(bit: Int, first: UInt32, last: UInt32)] = {
        guard let url = Bundle.module.url(forResource: "font_unicode_ranges", withExtension: "bin",
                                          subdirectory: "Data"),
              let data = try? Data(contentsOf: url), data.count == 171 * 12 else {
            preconditionFailure("Font Unicode range data is unavailable.")
        }
        let bytes = FontTableBytes(data)
        return stride(from: 0, to: data.count, by: 12).map { offset in
            // The resource has a fixed big-endian three-word record layout.
            let bit = Int(try! bytes.u32(offset))
            let first = try! bytes.u32(offset + 4)
            let last = try! bytes.u32(offset + 8)
            precondition(bit < 128 && first <= last)
            return (bit, first, last)
        }
    }()
}
